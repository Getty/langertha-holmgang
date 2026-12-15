package Langertha::Holmgang::Batch;
# ABSTRACT: Suites against targets and their variants, repeated, with bounded concurrent requests per target, resumable

use Moose;
use namespace::autoclean;
use Carp qw( croak );
use Future;
use Future::AsyncAwait;
use Future::Utils qw( fmap_void );
use JSON::MaybeXS ();
use Scalar::Util qw( blessed );
use Langertha::Holmgang::Report;
use Langertha::Holmgang::Runner;
use Langertha::Holmgang::Target;

our $VERSION = '0.003';

=synopsis

  use Langertha::Holmgang::Batch;

  my $batch = Langertha::Holmgang::Batch->new(
    suites  => [ $loader->load($dir_a), $loader->load($dir_b) ],
    targets => [ {
      target      => { label => 'local-a', engine => 'vLLM', model => 'm-1', url => 'http://10.0.0.5:8000/v1' },
      engine      => sub { my ( $case, $slot, $settings ) = @_; $engines[$slot] //= build_engine() },
      variants    => [
        { name => 'think-off', settings => { enable_thinking => 'off' } },
        { name => 'think-on',  settings => { enable_thinking => 'on', max_tokens => 16000, deadline => 1800 } },
      ],
      concurrency => 4,                          # at most 4 requests at once to this target
    } ],
    repeat   => 3,                               # else each suite's own repeat, else 1
    resume   => Langertha::Holmgang::Report->read('out.json'),   # optional
    max_consecutive_errors => 10,                # a dead target: its variant stops after 10 errors in a row
    with_transcript => 1,                        # optional: the transcripts into the report
    on_event => sub { my ( $event ) = @_; print "$event->{type}\n" },
  );

  my $report = $batch->run;                      # or: await $batch->run_f
  $batch->cancel;                                # from a signal handler: no new case starts

=description

The run over suites: for every target, every variant of it and every
suite, one I<run> (ADR 0006) with its C<repeat> repetitions of every case,
each case played by L<Langertha::Holmgang::Runner>. The result is a
L<Langertha::Holmgang::Report> with one run per target, variant and suite, in
that order.

B<Concurrency.> Each target has its own bound (C<concurrency>, default 1):
at most that many cases of that target are in play at once, so at most that
many requests are open against it. Different targets run side by side. A case
in play holds a I<slot> (C<0 .. concurrency-1>) and gets its engine from the
target's C<engine> code with that slot, so a caller can give every slot its
own engine (and with it its own connection). Within a target the cases start
in this order: variant, suite, repetition, case. With C<concurrency> 1 that
is one request at a time.

B<Variants.> A variant is a name and its settings, named and checked by
L<Langertha::Holmgang::Target/check_variant> (C<enable_thinking>,
C<reasoning_effort>, C<max_tokens>, C<temperature>, C<deadline>, the retries,
C<omit> and C<context_window> for a mock), against the engine when the batch is
built. The report carries the name and the
normalised settings.

B<Vision.> Before the cases of a run whose suite has images, the target's
L<Langertha::Holmgang::Target/vision_check_f> runs once (with the run's
variant); its C<no_vision> goes to every case of the run.

B<Resume.> With C<resume>, an earlier report of the same batch: every
repetition it holds a result for is taken over and not played again, except a
result C<error> (the target did not answer, nothing was measured), which is
played again like a missing one. A run of the earlier report must
match one of the batch (target, variant, suite) with the same suite digest
and the same C<repeat>; a run the batch does not cover is refused, so
resuming never drops results.

B<Errors.> A target that fails a turn is a status of the case (C<error>,
C<context_exceeded>, C<no_vision>), not a batch error. A case that throws (a
program error) aborts its run: no further case of that run starts, the run is
C<aborted>, its C<error> the text through
L<Langertha::Holmgang::Target/scrub> (with the engine's key) and cut to
L</error_max_length> characters; the other runs go on. Each repetition's
C<error> is cut to the same length.

B<A dead target.> When L</max_consecutive_errors> cases of one target and
variant end C<error> in a row -- counted in the order they end, over all
suites of that variant, after the target's own retries; any other status
starts the count anew -- the target is taken for dead under that variant: no
further case of it starts (cases in play finish), and each of its runs that
misses results is C<aborted>, its C<error> naming the series and the last
error text. The missing cases get no result at all, so they count nowhere and
a later L</resume> plays them. The other variants and targets go on.

B<Cancel.> L</cancel> starts no further case; cases in play finish. A run
that then misses results is C<cancelled>.

=cut

has suites => ( is => 'ro', required => 1 );

=attr suites

Required. The L<Langertha::Holmgang::Suite>s, loaded (and so linted), in the
order of the report.

=cut

has targets => ( is => 'ro', required => 1 );

=attr targets

Required. One HashRef per target:

=over

=item * C<engine> -- required: a code reference C<< ( $case, $slot, $settings ) >>
that returns the engine to play the case on, or one engine for every case.
C<$settings> are the variant's settings, checked and normalised; a code that
builds a mock reads C<context_window> from them
(L<Langertha::Holmgang::Runner/mock_engine>). A variant with
C<context_window> needs such a code: one engine object for every case cannot
take it and is refused.

=item * C<target> -- the report's target, C<< { label, engine, model, url } >>
(ADR 0006); never a key.

=item * C<variants> -- C<< [ { name, settings }, ... ] >>; default one
variant C<default> without settings. Names are unique per target.

=item * C<concurrency> -- the bound, a whole number from 1; default 1.

=back

=cut

has repeat => ( is => 'ro' );

=attr repeat

Optional. Repetitions for every suite (1 to 100); without it each suite's own
C<repeat>, else 1.

=cut

has resume => ( is => 'ro' );

=attr resume

Optional. An earlier L<Langertha::Holmgang::Report> of the same batch (see
L</DESCRIPTION>).

=cut

has max_consecutive_errors => ( is => 'ro', default => 10 );

=attr max_consecutive_errors

Optional, default 10. After this many cases of one target and variant ended
C<error> in a row, no further case of that target and variant starts (see
L</DESCRIPTION>, "A dead target"). A whole number; C<0> turns it off.

=cut

has sandbox       => ( is => 'ro' );
has sandbox_label => ( is => 'ro' );

=attr sandbox

Optional. A sandbox like L<Langertha::Holmgang::Sandbox::Docker>, handed to
every runner (L<Langertha::Holmgang::Runner/sandbox>, ADR 0011).

=attr sandbox_label

Optional. What the report notes as C<generator.sandbox> when L</sandbox> is
set: runtime, image and image id.

=cut

has with_transcript => ( is => 'ro', default => 0 );

=attr with_transcript

Optional, off by default. When true, the batch keeps each result's
transcript and hands the switch to its L</report>
(L<Langertha::Holmgang::Report/with_transcript>), which writes it with every
image-like text redacted; a result taken over from L</resume> keeps the
transcript it has there. Off, the batch keeps no transcript, not even one of
L</resume>, and every repetition's C<transcript> in the report is C<null>.

=cut

has on_event => ( is => 'ro' );

=attr on_event

Optional. A code reference called with a HashRef as things happen, in the
order they happen. Every event carries C<type>, C<target> (the report's
target), C<variant> (its name) and C<suite> (the suite object):

=over

=item * C<result> -- a case played: C<case>, C<repetition>, C<result> (the
runner's result, L<Langertha::Holmgang::Runner/run_case_f>);

=item * C<vision> -- the vision pre-check of a run: C<check> (the HashRef of
L<Langertha::Holmgang::Target/vision_check_f>);

=item * C<aborted> -- a run aborted: C<error> (scrubbed), and C<case> and
C<repetition> when a case threw, none when the vision check did. When the
target is taken for dead (L</max_consecutive_errors>) the event comes once
per target and variant, for the case whose result completed the series, and
carries C<consecutive_errors> (the length of the series); its C<error> is the
one every aborted run of that target and variant gets.

=back

An C<on_event> that dies aborts the run the event belongs to.

=cut

sub runner_class { 'Langertha::Holmgang::Runner' }
sub target_class { 'Langertha::Holmgang::Target' }
sub report_class { 'Langertha::Holmgang::Report' }

sub error_max_length { 2000 }

=method error_max_length

  Langertha::Holmgang::Batch->error_max_length;   # 2000

How many characters of an error a run and a repetition keep; a longer error is
cut to this length.

=cut

my $JSON = JSON::MaybeXS->new( utf8 => 0, canonical => 1 );

#### Building

sub BUILD {
  my ( $self ) = @_;
  my $suites = $self->suites;
  croak __PACKAGE__.'->new: suites must be a non-empty array of suites'
    unless ref $suites eq 'ARRAY' && @$suites && !grep { !( blessed $_ && $_->can('cases') ) } @$suites;
  my $targets = $self->targets;
  croak __PACKAGE__.'->new: targets must be a non-empty array' unless ref $targets eq 'ARRAY' && @$targets;
  croak __PACKAGE__.'->new: repeat must be a whole number from 1 to 100'
    if defined $self->repeat && !( $self->repeat =~ /\A[0-9]+\z/ && $self->repeat >= 1 && $self->repeat <= 100 );
  croak __PACKAGE__.'->new: on_event must be a code reference' if defined $self->on_event && ref $self->on_event ne 'CODE';
  croak __PACKAGE__.'->new: max_consecutive_errors must be a whole number from 0'
    unless defined $self->max_consecutive_errors && $self->max_consecutive_errors =~ /\A[0-9]+\z/;
  my ($first) = map { @{ $_->cases } } @$suites;
  my @runs;
  for my $ti ( 0 .. $#$targets ) {
    my $t = $targets->[$ti];
    my $where = __PACKAGE__.'->new: targets['.$ti.']';
    croak $where.' must be a hash' unless ref $t eq 'HASH';
    croak $where.'.engine must be a code reference or an engine with chat_f'
      unless ref $t->{engine} eq 'CODE' || ( blessed $t->{engine} && $t->{engine}->can('chat_f') );
    my $conc = $t->{concurrency} // 1;
    croak $where.'.concurrency must be a whole number from 1' unless $conc =~ /\A[0-9]+\z/ && $conc >= 1;
    my $variants = $t->{variants} // [ { name => 'default', settings => {} } ];
    croak $where.'.variants must be a non-empty array' unless ref $variants eq 'ARRAY' && @$variants;
    my %seen;
    my @variants;
    for my $vi ( 0 .. $#$variants ) {
      my $v = $variants->[$vi];
      croak $where.'.variants['.$vi.'] needs a name' unless ref $v eq 'HASH' && defined $v->{name} && length $v->{name};
      croak $where.': variant '.$v->{name}.' named twice' if $seen{ $v->{name} }++;
      # the settings checked once without and once against the engine (the first case, slot 0)
      my $settings = $self->target_class->check_variant( $v->{settings} // {} );
      croak $where.': variant '.$v->{name}.': context_window needs an engine code that builds the mock with it'
        if exists $settings->{context_window} && ref $t->{engine} ne 'CODE';
      $self->target_class->check_variant( $settings, $self->_engine( $t, $first, 0, $settings ) );
      push @variants, { name => ''.$v->{name}, settings => $settings };
    }
    $self->{_target}[$ti] = { %$t, concurrency => 0 + $conc, variants => \@variants };
    for my $v ( @variants ) {
      # the series of errors is counted per target and variant, over its suites
      my $series = { count => 0 };
      for my $suite ( @$suites ) {
        push @runs, {
          ti      => $ti,
          variant => $v,
          series  => $series,
          suite   => $suite,
          repeat  => 0 + ( $self->repeat // $suite->repeat // 1 ),
          results => {},
        };
      }
    }
  }
  $self->{_runs} = \@runs;
  $self->_take_over( $self->resume ) if defined $self->resume;
  return;
}

sub _engine {
  my ( $self, $t, $case, $slot, $settings ) = @_;
  return $t->{engine} unless ref $t->{engine} eq 'CODE';
  my $engine = $t->{engine}->( $case, $slot, $settings );
  croak __PACKAGE__.': the engine code of target '.( $t->{target}{label} // '?' ).' returned no engine with chat_f'
    unless blessed $engine && $engine->can('chat_f');
  return $engine;
}

# the identity of a run in a report: target, variant and suite id, as the
# report shapes them (so a url loses its credentials on both sides alike)
sub _key {
  my ( $self, $target, $variant, $suite_id ) = @_;
  return $JSON->encode( [ $target, $variant, $suite_id ] );
}

sub _shaped {
  my ( $self, $run ) = @_;
  my $scratch = $self->report_class->new;
  my $shaped = $scratch->add_run(
    target  => $self->{_target}[ $run->{ti} ]{target} // {},
    variant => $run->{variant},
    suite   => { id => $run->{suite}->id },
    repeat  => $run->{repeat},
    status  => 'complete',
    cases   => [],
  );
  return $self->_key( $shaped->{target}, $shaped->{variant}, $run->{suite}->id );
}

sub _take_over {
  my ( $self, $old ) = @_;
  croak __PACKAGE__.'->new: resume must be a '.$self->report_class
    unless blessed $old && $old->isa( $self->report_class );
  my %run = map { ( $self->_shaped($_) => $_ ) } @{ $self->{_runs} };
  for my $o ( @{ $old->runs } ) {
    my $sid = $o->{suite}{id};
    my $name = 'run of suite '.$sid.', target '.( $o->{target}{label} // '?' ).', variant '.( $o->{variant}{name} // '?' );
    my $run = $run{ $self->_key( $o->{target}, $o->{variant}, $sid ) }
      or croak __PACKAGE__.'->new: resume: the earlier report has a '.$name.' that this batch does not cover';
    my $digest = $run->{suite}->digest;
    croak __PACKAGE__.'->new: resume: suite '.$sid.' has changed since the earlier report (digest)'
      unless defined $o->{suite}{digest} && defined $digest && $o->{suite}{digest} eq $digest;
    croak __PACKAGE__.'->new: resume: the earlier '.$name.' has repeat '.$o->{repeat}.', this batch '.$run->{repeat}
      unless $o->{repeat} == $run->{repeat};
    croak __PACKAGE__.'->new: resume: the earlier report holds the '.$name.' twice' if $run->{resumed}++;
    my %case = map { $_->id => 1 } @{ $run->{suite}->cases };
    for my $c ( @{ $o->{cases} } ) {
      croak __PACKAGE__.'->new: resume: case '.$c->{case_id}.' of the earlier '.$name.' is not in the suite'
        unless $case{ $c->{case_id} };
      for my $r ( @{ $c->{repetitions} } ) {
        # an error measured nothing: it is played again
        next if ( $r->{status} // '' ) eq 'error';
        my %keep = ( %$r, case_id => $c->{case_id} );
        delete $keep{transcript} unless $self->with_transcript;
        $run->{results}{ $c->{case_id} }{ $r->{repetition} } = \%keep;
      }
    }
  }
  $self->{_started_at} = $old->started_at;
  return;
}

#### Running

sub cancel { my ( $self ) = @_; $self->{_cancelled} = 1; return }

=method cancel

  $batch->cancel;

No further case starts; the cases in play finish. Safe to call from a signal
handler and from L</on_event>.

=cut

sub cancelled { $_[0]->{_cancelled} ? 1 : 0 }

=method cancelled

True once L</cancel> was called.

=cut

sub run_f {
  my ( $self ) = @_;
  croak __PACKAGE__.'->run_f: a batch runs once' if $self->{_run_f};
  my @per_target = map { $self->_target_f($_) } 0 .. $#{ $self->{_target} };
  return $self->{_run_f} = Future->needs_all(@per_target)->then( sub {
    $self->_finish;
    return Future->done( $self->report );
  } );
}

=method run_f

  my $report = await $batch->run_f;

Runs the batch; a L<Future> of the final L</report>. Runs once.

=cut

sub run {
  my ( $self ) = @_;
  my $f = $self->run_f;
  unless ( $f->is_ready ) {
    # requests on an event loop (Net::Async::HTTP): run the loop until done;
    # IO::Async is optional, as it is for Langertha
    my $loop = eval { require IO::Async::Loop; IO::Async::Loop->new }
      or croak __PACKAGE__.'->run: the batch waits on requests and IO::Async is not available';
    $loop->await($f);
  }
  return $f->get;
}

=method run

  my $report = $batch->run;

L</run_f>, waited for; runs the L<IO::Async::Loop> while requests are open.

=cut

sub _target_f {
  my ( $self, $ti ) = @_;
  my @jobs;
  for my $run ( grep { $_->{ti} == $ti } @{ $self->{_runs} } ) {
    for my $n ( 1 .. $run->{repeat} ) {
      for my $case ( @{ $run->{suite}->cases } ) {
        push @jobs, { run => $run, case => $case, n => $n } unless $run->{results}{ $case->id }{$n};
      }
    }
  }
  my @free = ( 0 .. $self->{_target}[$ti]{concurrency} - 1 );
  return Future->done unless @jobs;
  return fmap_void {
    my ( $job ) = @_;
    my $slot = shift @free;
    $self->_job_f( $job, $slot )->followed_by( sub { unshift @free, $slot; Future->done } );
  } foreach => \@jobs, concurrent => $self->{_target}[$ti]{concurrency};
}

# one case: never fails; a throw aborts its run
sub _job_f {
  my ( $self, $job, $slot ) = @_;
  my $run = $job->{run};
  return Future->done if $self->{_cancelled} || $run->{aborted} || $run->{series}{dead};
  my $f = eval { $self->_case_f( $job, $slot ) };
  $f = Future->fail( $@ || 'the case returned no Future' ) unless blessed $f && $f->isa('Future');
  return $f->then(
    sub {
      my ( $result ) = @_;
      return Future->done unless $result;   # the run was aborted while it waited
      my $ok = eval { $self->_record( $job, $result ); 1 };
      $self->_abort( $job, $@ ) unless $ok;
      return Future->done;
    },
    sub {
      my ( $err ) = @_;
      $self->_abort( $job, $err );
      return Future->done;
    },
  );
}

async sub _case_f {
  my ( $self, $job, $slot ) = @_;
  my $run = $job->{run};
  my $no_vision = await $self->_vision_f( $run, $slot );
  return if $run->{aborted} || $run->{series}{dead};
  my $t = $self->{_target}[ $run->{ti} ];
  my $target = $job->{target} = $self->target_class->for_variant(
    engine   => $self->_engine( $t, $job->{case}, $slot, $run->{variant}{settings} ),
    settings => $run->{variant}{settings},
  );
  my $runner = $self->runner_class->new( target => $target, ( $self->sandbox ? ( sandbox => $self->sandbox ) : () ) );
  return await $runner->run_case_f( $job->{case}, repetition => $job->{n}, no_vision => $no_vision );
}

# the vision pre-check of a run, once, before its cases (k27): a Future of
# the no_vision reason or undef; a run without images asks nothing
sub _vision_f {
  my ( $self, $run, $slot ) = @_;
  return $run->{vision_f} //= do {
    my ( $seeing ) = grep { $_->has_images } @{ $run->{suite}->cases };
    if ( $seeing ) {
      my $f = eval {
        my $target = $run->{vision_target} = $self->target_class->for_variant(
          engine   => $self->_engine( $self->{_target}[ $run->{ti} ], $seeing, $slot, $run->{variant}{settings} ),
          settings => $run->{variant}{settings},
        );
        $target->vision_check_f;
      };
      $f = Future->fail( $@ || 'the vision check returned no Future' ) unless blessed $f && $f->isa('Future');
      $f->then(
        sub {
          my ( $check ) = @_;
          $self->_event( $run, type => 'vision', check => $check );
          return Future->done( $check->{no_vision} );
        },
        sub {
          my ( $err ) = @_;
          $self->_abort( { run => $run }, $err );
          return Future->done(undef);
        },
      );
    }
    else {
      Future->done(undef);
    }
  };
}

sub _cut {
  my ( $self, $text ) = @_;
  return $text unless defined $text && length $text > $self->error_max_length;
  return substr( $text, 0, $self->error_max_length );
}

sub _record {
  my ( $self, $job, $result ) = @_;
  my $run = $job->{run};
  my %keep = %$result;
  $keep{error} = $self->_cut( $keep{error} );
  # what a report never holds stays out of the batch's memory: the end state,
  # the transcript unless it is asked for (k119); the last text stays, the
  # report cuts it (k90)
  delete $keep{state};
  delete $keep{transcript} unless $self->with_transcript;
  $run->{results}{ $job->{case}->id }{ $job->{n} } = \%keep;
  $self->_event( $run, type => 'result', case => $job->{case}, repetition => $job->{n}, result => $result );
  $self->_count( $job, \%keep );
  return;
}

# the series of errors of the run's target and variant, in the order results
# end: an error adds one, anything else starts anew; at the limit the target
# is dead under this variant
sub _count {
  my ( $self, $job, $result ) = @_;
  my $series = $job->{run}{series};
  unless ( ( $result->{status} // '' ) eq 'error' ) {
    $series->{count} = 0;
    return;
  }
  my $max = $self->max_consecutive_errors;
  return if ++$series->{count} < $max || !$max || defined $series->{dead};
  my $last = $result->{error} // '';
  my $text = 'the target failed '.$series->{count}.' cases in a row (status error), so no further case'
    .' of this target and variant starts'.( length $last ? '; the last error: '.$last : '' );
  my $scrubber = $job->{target} // $self->target_class;
  $series->{dead} = $self->_cut( $scrubber->scrub($text) =~ s/\s+\z//r );
  $self->_event( $job->{run}, type => 'aborted', error => $series->{dead}, case => $job->{case},
    repetition => $job->{n}, consecutive_errors => $series->{count} );
  return;
}

# a throw aborts the run, once; the text through the target's scrub (with the
# engine's key where a target was built), cut (ADR 0006 amendment k38)
sub _abort {
  my ( $self, $job, $err ) = @_;
  my $run = $job->{run};
  return if $run->{aborted}++;
  my $text = defined $err ? "$err" : '';
  $text = 'unknown error' unless length $text;
  my $scrubber = $job->{target} // $run->{vision_target} // $self->target_class;
  $text = $scrubber->scrub($text) =~ s/\s+\z//r;
  $run->{error} = $self->_cut($text);
  eval {
    $self->_event( $run, type => 'aborted', error => $run->{error},
      ( $job->{case} ? ( case => $job->{case}, repetition => $job->{n} ) : () ) );
    1;
  };
  return;
}

sub _event {
  my ( $self, $run, %e ) = @_;
  my $cb = $self->on_event or return;
  $cb->( { %e,
    target  => $self->{_target}[ $run->{ti} ]{target},
    variant => $run->{variant}{name},
    suite   => $run->{suite},
  } );
  return;
}

sub _missing {
  my ( $self, $run ) = @_;
  my $n = 0;
  for my $case ( @{ $run->{suite}->cases } ) {
    $n += grep { !$run->{results}{ $case->id }{$_} } 1 .. $run->{repeat};
  }
  return $n;
}

sub _finish {
  my ( $self ) = @_;
  for my $run ( @{ $self->{_runs} } ) {
    my $missing = $self->_missing($run);
    my $dead    = $missing && !$run->{aborted} && defined $run->{series}{dead};
    $run->{error} = $run->{series}{dead} if $dead;
    $run->{status} = $run->{aborted} || $dead ? 'aborted'
                   : $missing               ? 'cancelled'
                   :                          'complete';
  }
  $self->{_finished} = 1;
  return;
}

#### The report

sub report {
  my ( $self ) = @_;
  my $report = $self->report_class->new(
    with_transcript => $self->with_transcript ? 1 : 0,
    ( defined $self->{_started_at} ? ( started_at => $self->{_started_at} ) : () ),
  );
  for my $run ( @{ $self->{_runs} } ) {
    my $suite = $run->{suite};
    my $status = $run->{status} // ( $run->{aborted} ? 'aborted' : undef );
    my $error  = $run->{error};
    # a target taken for dead while the batch still runs: its runs that miss
    # results are aborted already
    ( $status, $error ) = ( 'aborted', $run->{series}{dead} )
      if !defined $status && defined $run->{series}{dead} && $self->_missing($run);
    $report->add_run(
      target  => $self->{_target}[ $run->{ti} ]{target} // {},
      variant => $run->{variant},
      suite   => { id => $suite->id, version => $suite->version, topic => $suite->topic, digest => $suite->digest },
      repeat  => $run->{repeat},
      status  => $status // 'aborted',
      error   => defined $status ? $error : 'unfinished: the batch was still running when this report was written',
      # the case's own digest comes from the loader, beside the suite's (k98)
      cases   => [ map { { %{ $_->report_meta }, digest => $suite->case_digests->{ $_->id } } } @{ $suite->cases } ],
      results => [ map {
        my $c = $_;
        map { $run->{results}{ $c->id }{$_} // () } 1 .. $run->{repeat};
      } @{ $suite->cases } ],
    );
  }
  $report->generator->{sandbox} = $self->sandbox_label // ref $self->sandbox if $self->sandbox;
  $report->finish if $self->{_finished};
  return $report;
}

=method report

  my $report = $batch->report;

The L<Langertha::Holmgang::Report> of the batch as it stands: one run per
target, variant and suite, the results taken over from L</resume> and those
played so far. Callable at any time, so a caller can write a checkpoint after
each result: a run still in play is C<aborted> there with the error
C<unfinished: ...>, which a later L</resume> continues. After L</run> it is
the final report, with C<finished_at>; with L</resume> its C<started_at> is
the earlier report's. Each case carries its own C<digest>
(L<Langertha::Holmgang::Suite/case_digests>, k98), taken from the suite as
loaded now — also for results a resume took over, whose suite has the same
digest and so the same cases.

=cut

__PACKAGE__->meta->make_immutable;

1;

=seealso

=over 4

=item * L<Langertha::Holmgang::Runner>

=item * L<Langertha::Holmgang::Target>

=item * L<Langertha::Holmgang::Report>

=back

=cut
