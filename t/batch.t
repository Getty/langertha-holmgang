#!/usr/bin/env perl
# Langertha::Holmgang::Batch (k15): suites x targets x variants x repeat, a
# bounded number of open requests per target, resume, cancel, variants that
# reach the request, run errors through Target::scrub. Network-free:
# Langertha::Engine::Virtual and test engines over it; invented suites only
# (ADR 0003).
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Test::More;
use Test::Fatal qw( exception );
use Digest::SHA ();
use JSON::MaybeXS ();
use Moose::Util ();

use Holmgang::SuiteDir qw( suite_dir loader $FAN_CASE $FAN_HEAD );
use Holmgang::HeldEngine;
use Langertha::Engine::Virtual;
use Langertha::Role::Temperature;
use Langertha::Virtual::Rules qw( answer tool after error );
use Langertha::Holmgang::Batch;
use Langertha::Holmgang::Report;
use Langertha::Holmgang::Runner;

my $JSON = JSON::MaybeXS->new( canonical => 1, utf8 => 0 );

{
  package Local::TemperatureVirtual;
  use Moose;
  extends 'Langertha::Engine::Virtual';
  with 'Langertha::Role::Temperature';
  __PACKAGE__->meta->make_immutable;
}

# a fan suite with n cases c1..cn; the state carries a value the model must never see
my $CASE = $FAN_CASE =~ s/state: \{ fan: \{ level: off \} \}/state: { fan: { level: off }, vault: { pin: STATE-PIN-4711 } }/r;
sub fan_suite {
  my ( $id, $n ) = @_;
  my $dir = suite_dir( id => $id, cases => { map { ( "c$_.yaml" => $CASE =~ s/^id: c1$/id: c$_/mr ) } 1 .. $n } );
  return loader()->load($dir);
}

# a shared engine that plays every case right, whatever the order: a tool
# call first, the answer after the tool result
sub fan_rules { ( rules => [ after('fan_set') => answer('done'), qr/./ => tool( fan_set => { level => 'high' } ) ] ) }

sub statuses {
  my ( $run ) = @_;
  return { map { my $c = $_; ( $c->{case_id} => [ map { $_->{status} } @{ $c->{repetitions} } ] ) } @{ $run->{cases} } };
}

my $s2 = fan_suite( 'batch-two', 2 );
my $s5 = fan_suite( 'batch-five', 5 );

# drive a batch whose engines hold their answers until released
sub drive {
  my ( $batch, @engines ) = @_;
  my $f = $batch->{_run_f} // $batch->run_f;   # a batch the test started already
  while ( !$f->is_ready ) {
    my $released = 0;
    $released += $_->release for @engines;
    last unless $released;
  }
  ok( $f->is_done, 'the batch finished' ) or diag( $f->is_failed ? $f->failure : 'still pending' );
  return $f->get;
}

subtest 'repeat: every case n times, one run per suite' => sub {
  my @events;
  my $batch = Langertha::Holmgang::Batch->new(
    suites   => [ $s2, $s5 ],
    targets  => [ { target => { label => 'mock' }, engine => sub { Langertha::Holmgang::Runner->mock_engine( $_[0], 'solution' ) } } ],
    repeat   => 3,
    on_event => sub { push @events, $_[0] },
  );
  my $report = $batch->run;
  is( scalar @{ $report->runs }, 2, 'two suites, one target, one variant: two runs' );
  my ( $a, $b ) = @{ $report->runs };
  is( $a->{suite}{id}, 'batch-two', '... in the order of the suites' );
  is_deeply( statuses($a), { c1 => [ ('passed') x 3 ], c2 => [ ('passed') x 3 ] }, '... three repetitions of each case' );
  is( $b->{repeat}, 3, '... repeat in the run' );
  is_deeply( [ map { $_->{repetition} } @{ $b->{cases}[4]{repetitions} } ], [ 1, 2, 3 ], '... numbered 1..3' );
  is( $a->{status}, 'complete', '... complete' );
  is_deeply( $a->{variant}, { name => 'default', settings => {} }, '... the default variant' );
  is( scalar( grep { $_->{type} eq 'result' } @events ), 21, 'one result event per case and repetition' );
  is_deeply( [ map { $_->{case}->id.'#'.$_->{repetition} } grep { $_->{suite}->id eq 'batch-two' } @events ],
    [ 'c1#1', 'c2#1', 'c1#2', 'c2#2', 'c1#3', 'c2#3' ], '... one at a time: repetition outer, cases in load order' );
  ok( defined $report->finished_at, 'the final report is finished' );

  my $own = Langertha::Holmgang::Batch->new( suites => [ fan_suite( 'batch-rep', 1 ) ],
    targets => [ { engine => sub { Langertha::Holmgang::Runner->mock_engine( $_[0], 'solution' ) } } ] )->run;
  is( $own->runs->[0]{repeat}, 1, 'without repeat: the suite\'s own, else 1' );
};

subtest 'concurrency: at most n open requests per target' => sub {
  for my $n ( 1, 2, 4 ) {
    my $e = Holmgang::HeldEngine->new( fan_rules() );
    my %slots;
    my $batch = Langertha::Holmgang::Batch->new(
      suites  => [$s5],
      targets => [ { engine => sub { $slots{ $_[1] }++; $e }, concurrency => $n } ],
    );
    my $report = drive( $batch, $e );
    is( $e->most, $n, "concurrency $n: exactly $n requests open at the most" );
    is_deeply( [ sort keys %slots ], [ grep { $_ < $n } 0 .. 3 ], "... the cases ran on slots 0..".( $n - 1 ) );
    is_deeply( statuses( $report->runs->[0] ), { map { ( "c$_" => ['passed'] ) } 1 .. 5 }, '... every case passed' );
    is( scalar @{ $e->requests }, 10, '... two requests per case' );
  }

  # two targets side by side, each bounded on its own
  my ( $x, $y ) = map { Holmgang::HeldEngine->new( fan_rules() ) } 1 .. 2;
  my $batch = Langertha::Holmgang::Batch->new(
    suites  => [$s5],
    targets => [
      { target => { label => 'x' }, engine => $x, concurrency => 3 },
      { target => { label => 'y' }, engine => $y, concurrency => 1 },
    ],
  );
  my $f = $batch->run_f;
  is( $x->in_flight + $y->in_flight, 4, 'two targets start together: 3 + 1 open requests' );
  my $report = drive( $batch, $x, $y );
  is( $x->most, 3, '... x never more than 3' );
  is( $y->most, 1, '... y never more than 1' );
  is_deeply( [ map { $_->{target}{label} } @{ $report->runs } ], [qw( x y )], '... one run per target, in order' );
};

subtest 'variants: named, checked, and on the wire' => sub {
  # a Virtual that takes a temperature and a reasoning effort, as a real
  # OpenAI-compatible server does
  my $e = Langertha::Engine::Virtual->new( fan_rules() );
  Moose::Util::apply_all_roles( $e, 'Langertha::Role::Temperature', 'Langertha::Role::ReasoningEffort' );
  my $batch = Langertha::Holmgang::Batch->new(
    suites  => [$s2],
    targets => [ {
      engine   => $e,
      variants => [
        { name => 'plain' },
        { name => 'think-off', settings => { enable_thinking => 'off', reasoning_effort => 'high', max_tokens => '77', temperature => '0.3' } },
      ],
    } ],
  );
  my $report = $batch->run;
  is_deeply( [ map { $_->{variant}{name} } @{ $report->runs } ], [qw( plain think-off )], 'one run per variant' );
  my $settings = $report->runs->[1]{variant}{settings};
  is( $JSON->encode($settings), '{"enable_thinking":false,"max_tokens":77,"reasoning_effort":"high","temperature":0.3}',
    '... the settings normalised in the report' );
  my @bodies = map { $_->{body} } @{ $e->requests };
  is( scalar @bodies, 8, '2 variants x 2 cases x 2 turns' );
  my ( @plain ) = @bodies[ 0 .. 3 ];
  my ( @think ) = @bodies[ 4 .. 7 ];
  ok( !( grep { exists $_->{chat_template_kwargs} || exists $_->{reasoning_effort} } @plain ), 'plain: no thinking settings go out' );
  is_deeply( [ map { $_->{max_tokens} } @plain ], [ (2000) x 4 ], '... the case\'s max_tokens (the format 2 default)' )
    or diag $JSON->encode( [ map { $_->{max_tokens} } @plain ] );
  for my $b ( @think ) {
    is( $JSON->encode( $b->{chat_template_kwargs} ), '{"enable_thinking":false}', 'think-off: enable_thinking as chat_template_kwargs' );
    is( $b->{reasoning_effort}, 'high', '... reasoning_effort' );
    is( $b->{max_tokens}, 77, '... max_tokens beats the case\'s' );
    is( $b->{temperature}, 0.3, '... temperature beats the case\'s' );
  }
};

subtest 'variants: omit temperature uses the provider default' => sub {
  my $head = $FAN_HEAD =~ s/(title: Fan\n)/$1defaults: { temperature: 0.7 }\n/r;
  my $suite = loader()->load( suite_dir( id => 'batch-omit-temperature', head => $head ) );
  is $suite->cases->[0]->effective('temperature'), 0.7, 'the suite temperature is effective';

  my $engine = Langertha::Engine::Virtual->new( fan_rules() );
  Moose::Util::apply_all_roles( $engine, 'Langertha::Role::Temperature' );
  my $batch = sub {
    my ( $for_engine, $settings ) = @_;
    return Langertha::Holmgang::Batch->new(
      suites  => [$suite],
      targets => [ { engine => $for_engine, variants => [ { name => 'provider-default', settings => $settings } ] } ],
    );
  };
  my $report = $batch->( $engine, { omit => [ 'temperature', 'temperature' ] } )->run;
  is_deeply $report->runs->[0]{variant}{settings}, { omit => ['temperature'] },
    'the report keeps the sorted, duplicate-free omission';
  my @requests = @{ $engine->requests };
  is scalar @requests, 2, 'the case made its tool and answer requests';
  for my $i ( 0 .. $#requests ) {
    my $body = $requests[$i]{body};
    ok !exists $body->{temperature}, 'request '.( $i + 1 ).': no effective suite temperature goes out';
    ok !exists $body->{omit}, 'request '.( $i + 1 ).': omit is not a raw chat_f key';
  }

  like exception { $batch->( $engine, { temperature => 0.4, omit => ['temperature'] } ) },
    qr/(?:temperature.*omit|omit.*temperature)/, 'an explicit temperature and its omission are refused';
  like exception { $batch->( $engine, { omit => ['seed'] } ) }, qr/variant\.omit.*seed/,
    'an unknown omitted control is refused';
  my $configured = Local::TemperatureVirtual->new( temperature => 0.4, fan_rules() );
  like exception { $batch->( $configured, { omit => ['temperature'] } ) }, qr/variant\.omit.*engine.*temperature/,
    'an engine temperature would defeat the provider default';
};

subtest 'variants: what is refused' => sub {
  my $mock = sub { Langertha::Holmgang::Runner->mock_engine( $_[0], 'solution' ) };
  my $new = sub { my ( $settings ) = @_;
    exception { Langertha::Holmgang::Batch->new( suites => [$s2], targets => [ { engine => $mock, variants => [ { name => 'v', settings => $settings } ] } ] ) } };
  like( $new->( { thinking => 'disabled' } ), qr/variant\.thinking: unknown setting/, 'an unknown setting' );
  like( $new->( { enable_thinking => 'maybe' } ), qr/variant\.enable_thinking: on or off/, 'enable_thinking neither on nor off' );
  like( $new->( { reasoning_effort => 'extreme' } ), qr/variant\.reasoning_effort: one of/, 'an effort Langertha does not know' );
  like( $new->( { max_tokens => 0 } ), qr/variant\.max_tokens/, 'max_tokens 0' );
  like( $new->( { max_tokens => '12.5' } ), qr/variant\.max_tokens/, 'max_tokens not whole' );
  like( $new->( { temperature => 3 } ), qr/variant\.temperature: a number from 0 to 2/, 'temperature above 2' );
  like( $new->( { deadline => 0 } ), qr/variant\.deadline: seconds/, 'deadline 0' );
  # against the engine: the mock takes neither, and runs on no loop
  like( $new->( { temperature => 0.5 } ), qr/variant\.temperature: the engine Langertha::Engine::Virtual .*takes no temperature/,
    'a temperature the engine would drop' );
  like( $new->( { reasoning_effort => 'low' } ), qr/variant\.reasoning_effort: .*takes no reasoning_effort/, 'a reasoning effort it would drop' );
  like( $new->( { deadline => 30 } ), qr/variant\.deadline: .*no event loop/, 'a deadline on an engine without a loop' );
  is( $new->( { max_tokens => 100, enable_thinking => 'on' } ), undef, 'max_tokens and enable_thinking on an OpenAI-compatible mock' );
  like( exception { Langertha::Holmgang::Batch->new( suites => [$s2],
      targets => [ { engine => $mock, variants => [ { name => 'a' }, { name => 'a' } ] } ] ) },
    qr/variant a named twice/, 'a variant name twice' );
};

subtest 'resume: an interrupted run continues and skips what has a result' => sub {
  my $mock = sub { Langertha::Holmgang::Runner->mock_engine( $_[0], 'solution' ) };
  my %target = ( target => { label => 'mock', engine => 'Virtual' }, engine => $mock );
  my $first;
  $first = Langertha::Holmgang::Batch->new(
    suites   => [ $s2, $s5 ],
    targets  => [ \%target ],
    repeat   => 2,
    on_event => sub { $first->cancel if $_[0]{type} eq 'result' && $_[0]{suite}->id eq 'batch-five' && $_[0]{case}->id eq 'c2' },
  );
  my $cancelled = $first->run;
  my ( $done, $cut ) = @{ $cancelled->runs };
  is( $done->{status}, 'complete', 'the first run finished before the cancel' );
  is( $cut->{status}, 'cancelled', 'the second was cancelled' );
  is_deeply( statuses($cut), { c1 => ['passed'], c2 => ['passed'], map { ( "c$_" => [] ) } 3 .. 5 },
    '... with the results it had' );

  # through a file, as holmgang run --resume reads it
  my $file = Path::Tiny->tempfile;
  $cancelled->write("$file");
  my @played;
  my $second = Langertha::Holmgang::Batch->new(
    suites   => [ $s2, $s5 ],
    targets  => [ \%target ],
    repeat   => 2,
    resume   => Langertha::Holmgang::Report->read("$file"),
    on_event => sub { push @played, $_[0]{suite}->id.' '.$_[0]{case}->id.'#'.$_[0]{repetition} if $_[0]{type} eq 'result' },
  );
  my $resumed = $second->run;
  is_deeply( \@played, [ map { "batch-five $_" } 'c3#1', 'c4#1', 'c5#1', 'c1#2', 'c2#2', 'c3#2', 'c4#2', 'c5#2' ],
    'only the repetitions without a result are played' );
  is_deeply( [ map { $_->{status} } @{ $resumed->runs } ], [qw( complete complete )], 'both runs complete now' );
  is_deeply( statuses( $resumed->runs->[1] ), { map { ( "c$_" => [qw( passed passed )] ) } 1 .. 5 }, '... every repetition there' );
  is( $resumed->runs->[1]{error}, undef, '... no run error' );
  is( $resumed->started_at, $cancelled->started_at, '... started when the first part started' );
  is( $JSON->encode( Langertha::Holmgang::Report->_stable( $resumed->runs->[0]{cases}[0]{repetitions}[0] ) ),
      $JSON->encode( Langertha::Holmgang::Report->_stable( $done->{cases}[0]{repetitions}[0] ) ),
    'a result taken over is the earlier one' );

  # a checkpoint written while the batch runs is resumable too
  my $snap;
  my $b3;
  $b3 = Langertha::Holmgang::Batch->new( suites => [$s2], targets => [ \%target ],
    on_event => sub { $snap //= $b3->report->to_json if $_[0]{type} eq 'result' } );
  $b3->run;
  my $cp = Langertha::Holmgang::Report->from_json($snap);
  is( $cp->runs->[0]{status}, 'aborted', 'a checkpoint marks a run in play aborted' );
  like( $cp->runs->[0]{error}, qr/\Aunfinished: /, '... as unfinished' );
  is( $cp->finished_at, undef, '... and is not finished' );
  my @again;
  Langertha::Holmgang::Batch->new( suites => [$s2], targets => [ \%target ], resume => $cp,
    on_event => sub { push @again, $_[0]{case}->id if $_[0]{type} eq 'result' } )->run;
  is_deeply( \@again, ['c2'], '... and resuming it plays the rest' );

  # what a resume refuses
  my $refuse = sub { my ( %o ) = @_;
    exception { Langertha::Holmgang::Batch->new( suites => [ $s2, $s5 ], targets => [ \%target ], repeat => 2, resume => $cancelled, %o ) } };
  like( $refuse->( repeat => 3 ), qr/has repeat 2, this batch 3/, 'another repeat' );
  like( exception { Langertha::Holmgang::Batch->new( suites => [$s2], targets => [ \%target ], repeat => 2, resume => $cancelled ) },
    qr/run of suite batch-five.*this batch does not cover/, 'a run the batch does not cover' );
  my $changed = loader()->load( suite_dir( id => 'batch-two',
    root => Path::Tiny->tempdir, cases => { 'c1.yaml' => $CASE, 'c2.yaml' => ( $CASE =~ s/^id: c1$/id: c2/mr =~ s/Cool the room/Cool it/r ) } ) );
  like( exception { Langertha::Holmgang::Batch->new( suites => [ $changed, $s5 ], targets => [ \%target ], repeat => 2, resume => $cancelled ) },
    qr/suite batch-two has changed since the earlier report/, 'a suite that changed since' );
  like( $refuse->( targets => [ { %target, target => { label => 'other' } } ] ), qr/does not cover/, 'another target' );
};

subtest 'the report carries each case digest; a report without them resumes (k98)' => sub {
  my %target = ( target => { label => 'mock', engine => 'Virtual' },
    engine => sub { Langertha::Holmgang::Runner->mock_engine( $_[0], 'solution' ) } );
  my $report = Langertha::Holmgang::Batch->new( suites => [$s2], targets => [ \%target ] )->run;
  my $run = $report->runs->[0];
  is_deeply( { map { $_->{case_id} => $_->{digest} } @{ $run->{cases} } }, $s2->case_digests,
    'every case with the digest the loader gave it' );
  is( $run->{suite}{digest}, $s2->digest, '... next to the suite digest' );

  # an older report, written before the field came: read, resumed, the digests filled in
  my $doc = JSON::MaybeXS->new( utf8 => 1, canonical => 1 )->decode( $report->to_json );
  for my $c ( @{ $doc->{runs}[0]{cases} } ) {
    delete $c->{digest};
    $c->{repetitions} = [] if $c->{case_id} eq 'c2';
  }
  my $old = Langertha::Holmgang::Report->from_json( JSON::MaybeXS->new( utf8 => 1, canonical => 1 )->encode($doc) );
  is( $old->runs->[0]{cases}[0]{digest}, undef, 'the older report reads the case digest as null' );
  my @played;
  my $again = Langertha::Holmgang::Batch->new( suites => [$s2], targets => [ \%target ], resume => $old,
    on_event => sub { push @played, $_[0]{case}->id if $_[0]{type} eq 'result' } )->run;
  is_deeply( \@played, ['c2'], '... resumes: only the case without a result is played' );
  is_deeply( { map { $_->{case_id} => $_->{digest} } @{ $again->runs->[0]{cases} } }, $s2->case_digests,
    '... and the resumed report has every case digest' );
};

# an engine whose tool results break like a program error, with its key, a
# host path and a Perl location in the text
{
  package Local::KeyLeakEngine;
  use Moose;
  extends 'Langertha::Engine::Virtual';
  sub format_tool_results {
    my ( $self ) = @_;
    die 'tool results broke with key '.$self->api_key.' near /home/someone/secret/notes.txt at /home/someone/secret/Engine.pm line 7.'."\n";
  }
  __PACKAGE__->meta->make_immutable;
}

subtest 'a run error goes through Target::scrub, the other runs go on' => sub {
  my $key = 'hgtest0batch0key0invented0do0not0use';
  my @aborted;
  my $batch = Langertha::Holmgang::Batch->new(
    suites   => [ $s2, $s5 ],
    targets  => [ { engine => sub {
      $_[0]->id eq 'c1'
        ? Local::KeyLeakEngine->new( api_key => $key, fan_rules() )
        : Langertha::Engine::Virtual->new( fan_rules() )
    } } ],
    on_event => sub { push @aborted, $_[0] if $_[0]{type} eq 'aborted' },
  );
  my $report = $batch->run;
  my ( $a, $b ) = @{ $report->runs };
  is( $a->{status}, 'aborted', 'the run whose case threw is aborted' );
  is( $a->{error}, 'tool results broke with key *** near <path>', '... its error scrubbed: no key, no path, no location' );
  is_deeply( statuses($a), { c1 => [], c2 => [] }, '... and no further case of it started' );
  is( $aborted[0]{error}, $a->{error}, '... the event carries the scrubbed text' );
  is( $aborted[0]{case}->id, 'c1', '... and the case' );
  is( $b->{status}, 'aborted', 'the next suite\'s run ran (and broke on its own c1)' );
  unlike( $report->to_json, qr/\Q$key\E|\/home\/someone/, 'neither key nor host path anywhere in the report' );
};

subtest 'errors are cut to 2000 characters' => sub {
  my $long = 'x' x 5000;
  my $report = Langertha::Holmgang::Batch->new( suites => [$s2],
    targets => [ { engine => sub { Langertha::Engine::Virtual->new( rules => [ qr/./ => error( 500, $long ) ] ) } } ] )->run;
  my $r = $report->runs->[0]{cases}[0]{repetitions}[0];
  is( $r->{status}, 'error', 'the target failed: status error' );
  is( length $r->{error}, 2000, '... its error cut to 2000 characters' );
};

subtest 'the model sees only system prompt, messages and tool schemas' => sub {
  my $e = Holmgang::HeldEngine->new( fan_rules() );
  drive( Langertha::Holmgang::Batch->new( suites => [$s5], targets => [ { engine => $e, concurrency => 3,
    variants => [ { name => 'v', settings => { max_tokens => 50, enable_thinking => 1 } } ] } ] ), $e );
  my %allowed = map { $_ => 1 } qw( model messages tools max_tokens temperature stream chat_template_kwargs );
  for my $req ( @{ $e->requests } ) {
    my $body = $req->{body};
    my @extra = grep { !$allowed{$_} } sort keys %$body;
    is_deeply( \@extra, [], 'request '.$req->{number}.': nothing beyond messages, tools and controls' );
    is_deeply( [ map { [ sort keys %{ $_->{function} } ] } @{ $body->{tools} } ], [ ( [qw( description name parameters )] ) x 2 ],
      '... tools: name, description, parameters' );
    my $wire = $JSON->encode($body);
    unlike( $wire, qr/STATE-PIN-4711|unchanged_except|wrong_solutions|untrusted|"rules"/, '... no state, rule, solution or mark' );
  }
};

subtest 'final answer per repetition in the report (k90)' => sub {
  my $claim = 'FINAL-MARK-90: the fan is on high now, all done.';
  my %engine = (
    claims => Langertha::Engine::Virtual->new( rules => [ qr/./ => answer($claim) ] ),
    solves => Langertha::Engine::Virtual->new( fan_rules() ),
    long   => Langertha::Engine::Virtual->new( rules => [ qr/./ => answer( 'word ' x 600 ) ] ),
    blob   => Langertha::Engine::Virtual->new( rules => [ qr/./ => answer( 'QUJD' x 600 ) ] ),
    fails  => Langertha::Engine::Virtual->new( rules => [ qr/./ => error( 400, 'bad request' ) ] ),
  );
  my @labels = sort keys %engine;
  my $suite = fan_suite( 'batch-answer', 2 );
  my $batch = Langertha::Holmgang::Batch->new(
    suites  => [$suite],
    targets => [ map { { target => { label => $_ }, engine => $engine{$_} } } @labels ],
    repeat  => 2,
  );
  my $report = $batch->run;
  my %run = map { ( $_->{target}{label} => $_ ) } @{ $report->runs };
  my $answers = sub {
    my ( $label ) = @_;
    return [ map { map { $_->{answer} } @{ $_->{repetitions} } } @{ $run{$label}{cases} } ];
  };
  is_deeply( statuses( $run{claims} ), { c1 => [qw( failed failed )], c2 => [qw( failed failed )] },
    'a model that claims success without acting fails' );
  is_deeply( $answers->('claims'), [ ($claim) x 4 ], '... and the report keeps what it claimed, per repetition' );
  is_deeply( $answers->('solves'), [ ('done') x 4 ], 'a passed case keeps its final text too' );
  is_deeply( [ map { length } @{ $answers->('long') } ], [ (2000) x 4 ], 'a long answer is cut to 2000 characters' );
  is_deeply( $answers->('blob'), [ (undef) x 4 ], 'a base64-like answer is null ...' );
  is( $run{blob}{cases}[0]{repetitions}[0]{redacted}{answer}{kind}, 'base64-like', '... redacted, not refused' );
  is( $run{blob}{status}, 'complete', '... and the run complete' );
  is_deeply( statuses( $run{fails} ), { c1 => [qw( error error )], c2 => [qw( error error )] }, 'a target that fails ...' );
  is_deeply( $answers->('fails'), [ (undef) x 4 ], '... has no final answer: null' );

  # nothing of it goes back out: no later request carries an earlier final answer
  my @wire = map { $JSON->encode( $_->{body} // $_ ) } @{ $engine{claims}->requests };
  is( scalar @wire, 4, 'one request per case and repetition' );
  is( scalar( grep { /FINAL-MARK-90/ } @wire ), 0, '... none carries a final answer' );

  # a report written before the field came resumes; what it held keeps a null answer
  my $doc = JSON::MaybeXS->new( utf8 => 1, canonical => 1 )->decode( $report->to_json );
  for my $r ( @{ $doc->{runs} } ) {
    for my $c ( @{ $r->{cases} } ) {
      delete $_->{answer} for @{ $c->{repetitions} };
      $c->{repetitions} = [ grep { $_->{repetition} == 1 } @{ $c->{repetitions} } ];
    }
  }
  my $old = Langertha::Holmgang::Report->from_json( JSON::MaybeXS->new( utf8 => 1, canonical => 1 )->encode($doc) );
  my $again = Langertha::Holmgang::Batch->new(
    suites  => [$suite],
    targets => [ map { { target => { label => $_ }, engine => $engine{$_} } } @labels ],
    repeat  => 2,
    resume  => $old,
  )->run;
  my ($claims) = grep { $_->{target}{label} eq 'claims' } @{ $again->runs };
  is_deeply( [ map { [ map { $_->{answer} } @{ $_->{repetitions} } ] } @{ $claims->{cases} } ],
    [ [ undef, $claim ], [ undef, $claim ] ], 'resumed: the old repetition null, the new one with its answer' );
};

subtest 'transcript on request, image-like text redacted (k119)' => sub {
  my $data_url = 'Set. Curve: data:image/png;base64,iVBORw0KGgo= done.';
  my $blob     = 'QUJD' x 300;
  my %engine = (
    solves => sub { Langertha::Engine::Virtual->new( fan_rules() ) },
    url    => sub { Langertha::Engine::Virtual->new( rules => [ after('fan_set') => answer($data_url), qr/./ => tool( fan_set => { level => 'high' } ) ] ) },
    blob   => sub { Langertha::Engine::Virtual->new( rules => [ after('fan_set') => answer($blob), qr/./ => tool( fan_set => { level => 'high' } ) ] ) },
  );
  my @labels = sort keys %engine;
  my $suite = fan_suite( 'batch-transcript', 1 );
  my $batch_with = sub {
    my ( %o ) = @_;
    return Langertha::Holmgang::Batch->new(
      suites  => [$suite],
      targets => [ map { my $l = $_; { target => { label => $l }, engine => sub { $engine{$l}->() } } } @labels ],
      %o,
    );
  };

  my $off = $batch_with->();
  ok( !$off->with_transcript, 'off by default' );
  my $plain = $off->run;
  is_deeply( [ map { $_->{transcript} } map { @{ $_->{repetitions} } } map { @{ $_->{cases} } } @{ $plain->runs } ],
    [ (undef) x 3 ], 'without the switch every transcript is null' );
  ok( !( grep { exists $_->{transcript} } map { values %$_ } map { values %{ $_->{results} } } @{ $off->{_runs} } ),
    '... and the batch keeps none in memory' );

  my $on = $batch_with->( with_transcript => 1 );
  my $report = $on->run;
  my $doc = JSON::MaybeXS->new( utf8 => 1, canonical => 1 )->decode( $report->to_json );
  my %rep = map { ( $_->{target}{label} => $_->{cases}[0]{repetitions}[0] ) } @{ $doc->{runs} };
  my $t = $rep{solves}{transcript};
  is_deeply( [ map { $_->{role} } @$t ], [qw( user assistant tool assistant )], 'with_transcript: the conversation is kept' );
  is( $t->[-1]{content}, 'done', '... normal text unchanged' );
  ok( !exists $rep{solves}{redacted}, '... nothing redacted' );
  unlike( JSON::MaybeXS->new( canonical => 1 )->encode($t), qr/STATE-PIN-4711|unchanged_except|wrong_solutions|"rules"|untrusted/,
    '... no state, rule, solution or mark in it' );

  for my $x ( [ url => $data_url, 'data-url' ], [ blob => $blob, 'base64-like' ] ) {
    my ( $label, $text, $kind ) = @$x;
    my $r = $rep{$label};
    is( $r->{status}, 'passed', $label.': the case stays passed' );
    is( $r->{transcript}[0]{content}, 'It is hot in here.', $label.': the task text stays' );
    ok( exists $r->{transcript}[3]{content} && !defined $r->{transcript}[3]{content}, $label.': the image-like text is null' );
    my $bytes = $text;
    utf8::encode($bytes);
    is_deeply( $r->{redacted}{transcript}, [ { path => [ 3, 'content' ], kind => $kind,
      sha256 => Digest::SHA::sha256_hex($bytes), bytes => length $bytes } ], $label.': redacted with path, kind, sha256, bytes' );
  }
  is( ( grep { $_->{status} ne 'complete' } @{ $report->runs } ), 0, 'every run complete' );

  # resume a report holding transcripts without the switch: nothing fails, none is kept
  my $old = Langertha::Holmgang::Report->from_json( $report->to_json );
  my $resumed = $batch_with->( resume => $old );
  ok( !( grep { exists $_->{transcript} } map { values %$_ } map { values %{ $_->{results} } } @{ $resumed->{_runs} } ),
    'resume without the switch: the taken-over results hold no transcript' );
  my $again = $resumed->run;
  is_deeply( [ map { $_->{transcript} } map { @{ $_->{repetitions} } } map { @{ $_->{cases} } } @{ $again->runs } ],
    [ (undef) x 3 ], '... and the report none' );
  my $kept = $batch_with->( resume => $old, with_transcript => 1 )->run;
  is( $kept->to_json =~ s/"(?:started|finished)_at" : "[^"]*"//gr, $report->to_json =~ s/"(?:started|finished)_at" : "[^"]*"//gr,
    'resume with the switch: the transcripts and redactions taken over as they were' );
};

subtest 'a model that writes a base64 body through a tool: redacted, not refused (k137)' => sub {
  my $blob = 'QUJD' x 300;
  my $head = <<'Y';
format: 2
id: __ID__
version: 1
title: Notes
tools:
  - name: note_write
    description: Writes the note.
    parameters: { type: object, required: [content], properties: { content: { type: string } } }
    handlers:
      - apply: [ { set: note.body, value: '{content}' } ]
        output: "written"
Y
  my $case = <<"Y";
id: c1
title: Keep the blob
messages: [ { role: user, content: "Store the encoded blob as the note." } ]
state: { note: { body: none } }
rules:
  - { title: blob stored, state: note.body, regex: '^[A-Za-z0-9+/]{1024,}\$' }
  - { title: nothing else, unchanged_except: [ note.body ] }
solution: [ { tool: note_write, args: { content: $blob } } ]
alternatives: [ { title: draft first, calls: [ { tool: note_write, args: { content: draft } }, { tool: note_write, args: { content: $blob } } ] } ]
wrong_solutions: [ { title: draft only, calls: [ { tool: note_write, args: { content: draft } } ] } ]
Y
  my $suite = loader()->load( suite_dir( id => 'batch-args', head => $head, cases => { 'c1.yaml' => $case } ) );
  my $engine;
  my $batch_with = sub {
    my ( %o ) = @_;
    $engine = Langertha::Engine::Virtual->new(
      rules => [ after('note_write') => answer('done'), qr/./ => tool( note_write => { content => $blob } ) ] );
    return Langertha::Holmgang::Batch->new( suites => [$suite], targets => [ { target => { label => 'writer' }, engine => $engine } ], %o );
  };

  my $report = eval { $batch_with->()->run };
  ok( $report, 'the batch writes a report' ) or diag $@;
  return unless $report;
  my $run = $report->runs->[0];
  is( $run->{status}, 'complete', 'the run is complete, not aborted' );
  my $rep = $JSON->decode( $report->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  is( $rep->{status}, 'passed', 'the case is measured: passed' );
  is( $rep->{calls}[0]{tool}, 'note_write', 'the call stays' );
  ok( exists $rep->{calls}[0]{args}{content} && !defined $rep->{calls}[0]{args}{content}, '... its base64 body is null' );
  is_deeply( $rep->{redacted}{calls}, [ { path => [ 0, 'args', 'content' ], kind => 'base64-like',
    sha256 => Digest::SHA::sha256_hex($blob), bytes => length $blob } ], '... named under redacted.calls' );
  is( $rep->{diff}[0]{redacted}{after}{sha256}, Digest::SHA::sha256_hex($blob), 'the diff side with the same body is redacted too' );

  # the redaction is the report's: what goes to the model stays as it was
  my @req = map { $_->{body} } @{ $engine->requests };
  is( scalar @req, 2, 'two requests' );
  my ($asked) = grep { ( $_->{role} // '' ) eq 'assistant' } @{ $req[1]{messages} };
  is_deeply( JSON::MaybeXS->new->decode( $asked->{tool_calls}[0]{function}{arguments} ), { content => $blob },
    'the second request carries the tool call with the body as the model sent it' );
  unlike( $JSON->encode( \@req ), qr/redacted|\Q@{[ Digest::SHA::sha256_hex($blob) ]}\E/, '... and nothing of the redaction' );

  my $with = eval { $batch_with->( with_transcript => 1 )->run };
  ok( $with && $with->runs->[0]{status} eq 'complete', 'with the transcript switch the run is complete too' ) or diag $@;
  is_deeply( $with->runs->[0]{cases}[0]{repetitions}[0]{redacted}{calls}, $rep->{redacted}{calls}, '... with the same redaction' )
    if $with;

  # resume and merge: the redaction is taken over as it was, and counted once
  my $old = Langertha::Holmgang::Report->from_json( $report->to_json );
  my $resumed = $batch_with->( resume => $old );
  my $again = $resumed->run;
  is( scalar @{ $engine->requests }, 0, 'resume: the measured case is not played again' );
  my $volatile = qr/"(?:started|finished)_at" : "[^"]*"/;
  is( $again->to_json =~ s/$volatile//gr, $report->to_json =~ s/$volatile//gr, '... and its redaction taken over as it was' );
  my $merged = eval { Langertha::Holmgang::Report->merge( $old, $again ) };
  ok( $merged, 'the report merges with the resumed one' ) or diag $@;
  is_deeply( $merged->runs->[0]{cases}[0]{repetitions}, $old->runs->[0]{cases}[0]{repetitions}, '... counted once' ) if $merged;
};

subtest 'deadline: a request that runs out is an error, and is cancelled' => sub {
  plan skip_all => 'IO::Async is not installed' unless eval { require IO::Async::Loop; 1 };
  require Holmgang::StallEngine;
  my $e = Holmgang::StallEngine->new( loop => IO::Async::Loop->new, fan_rules() );
  my $report = Langertha::Holmgang::Batch->new( suites => [ fan_suite( 'batch-slow', 1 ) ],
    targets => [ { engine => $e, variants => [ { name => 'quick', settings => { deadline => 0.2 } } ] } ] )->run;
  my $r = $report->runs->[0]{cases}[0]{repetitions}[0];
  is( $r->{status}, 'error', 'status error' );
  is( $r->{error}, 'timeout: deadline (0.2 s)', '... the deadline named' );
  is( $e->cancelled, 1, '... the open request was cancelled' );
  is( scalar @{ $e->requests }, 1, '... one request went out' );
  is( $report->runs->[0]{variant}{settings}{deadline}, 0.2, '... the deadline in the variant' );
};

done_testing;
