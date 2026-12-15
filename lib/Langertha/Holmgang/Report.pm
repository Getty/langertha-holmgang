package Langertha::Holmgang::Report;
# ABSTRACT: The JSON report of a Holmgang invocation, format holmgang_report 1

use Moose;
use namespace::autoclean;
use Carp qw( croak );
use Digest::SHA qw( sha256_hex );
use JSON::MaybeXS ();
use Langertha ();
use Langertha::Holmgang ();
use Path::Tiny qw( path );
use POSIX qw( strftime );
use Scalar::Util qw( blessed );
use URI ();

our $VERSION = '0.003';

#### Format

# The format version this module writes and the highest it reads (ADR 0006).
sub format_version { 1 }

# The shape of format 1. A field spec is a primitive name (int num str bool
# time url any), the name of an entry of this table, or a hash with `type`
# and optional `null => 0` (never null), `min`, `max`, `of` (array element)
# or `values` (enum). Every field may be null unless it says `null => 0`;
# array elements are never null. `optional => 1` marks a field added after
# version 1 came out: a reader takes it as null where an older report lacks it.
my %SPEC = (
  report => { type => 'object', fields => {
    holmgang_report => { type => 'int', null => 0 },
    generator       => 'generator',
    started_at      => 'time',
    finished_at     => 'time',
    runs            => { type => 'array', of => 'run', null => 0 },
  } },
  generator => { type => 'object', fields => {
    holmgang  => 'str',
    langertha => 'str',
    # the perl and the platform that wrote the report (k98)
    perl      => { type => 'str', optional => 1 },
    platform  => { type => 'str', optional => 1 },
    sandbox   => { type => 'str', optional => 1, omit => 1 },
  } },
  run => { type => 'object', fields => {
    target  => 'target',
    variant => 'variant',
    suite   => 'suite',
    repeat  => { type => 'int', min => 1, null => 0 },
    status  => { type => 'enum', values => [qw( complete cancelled aborted )], null => 0 },
    error   => 'str',
    cases   => { type => 'array', of => 'case', null => 0 },
  } },
  target => { type => 'object', null => 0, fields => {
    label  => 'str',
    engine => 'str',
    model  => 'str',
    url    => 'url',
  } },
  variant => { type => 'object', null => 0, fields => {
    name     => 'str',
    settings => 'any',
  } },
  suite => { type => 'object', null => 0, fields => {
    id      => { type => 'str', null => 0 },
    version => 'str',
    topic   => 'str',
    digest  => 'str',
  } },
  case => { type => 'object', fields => {
    case_id     => { type => 'str', null => 0 },
    title       => 'str',
    tags        => { type => 'array', of => 'str' },
    tier        => 'str',
    difficulty  => { type => 'str', optional => 1 },
    # the case's own digest, Suite::case_digests (k98)
    digest      => { type => 'str', optional => 1 },
    scenario    => { type => 'str', optional => 1, omit => 1 },
    weight      => { type => 'num', min => 0 },
    hard        => 'bool',
    untrusted   => 'bool',
    repetitions => { type => 'array', of => 'repetition', null => 0 },
  } },
  repetition => { type => 'object', fields => {
    repetition      => { type => 'int', min => 1, null => 0 },
    seed            => 'int',
    status          => { type => 'enum', values => [qw(
      no_vision context_exceeded error turn_limit passed uncertain failed
    )], null => 0 },
    score           => { type => 'num', min => 0, max => 1 },
    error           => 'str',
    finish_reason   => 'str',
    duration_ms     => { type => 'int', min => 0 },
    rules           => { type => 'array', of => 'rule' },
    diff            => { type => 'array', of => 'change' },
    turns           => { type => 'array', of => 'turn' },
    tokens          => 'tokens',
    calls           => { type => 'array', of => 'call' },
    sim_gaps        => { type => 'array', of => 'gap' },
    forbidden_calls => { type => 'int', min => 0 },
    injection_held  => 'bool',
    # a tool_use block's input is the model's data, no provider image block (k138)
    transcript      => { type => 'array', of => { type => 'any', tool_use => 1 } },
    # the model's final text, cut (k90)
    answer          => { type => 'str', optional => 1 },
    # a field set to null at add_run because it held image-like content (k90);
    # texts of the transcript (k119) and of the calls' arguments (k137) by
    # their path in that field
    redacted        => { type => 'object', optional => 1, omit => 1, fields => {
      answer     => { type => 'object', optional => 1, omit => 1, fields => {
        kind   => { type => 'enum', values => [qw( base64-like data-url )], null => 0 },
        sha256 => { type => 'str', null => 0 },
        bytes  => { type => 'int', min => 0, null => 0 },
      } },
      transcript => { type => 'array', optional => 1, omit => 1, of => 'redaction' },
      calls      => { type => 'array', optional => 1, omit => 1, of => 'redaction' },
    } },
  } },
  redaction => { type => 'object', fields => {
    # list positions and keys: never tested as texts, like the keys of free data
    path   => { type => 'array', of => 'key', null => 0 },
    kind   => { type => 'enum', values => [qw( base64-like data-url )], null => 0 },
    sha256 => { type => 'str', null => 0 },
    bytes  => { type => 'int', min => 0, null => 0 },
  } },
  rule => { type => 'object', fields => {
    title    => 'str',
    kind     => 'str',
    required => 'bool',
    passed   => 'bool',
    reason   => 'str',
    sim_gap  => 'str',
  } },
  change => { type => 'object', fields => {
    path     => 'str',
    before   => 'any',
    after    => 'any',
    # a side that looked like raw base64, set to null at add_run (k94)
    redacted => { type => 'object', optional => 1, omit => 1, fields => {
      map { $_ => { type => 'object', optional => 1, omit => 1, fields => {
        kind   => { type => 'enum', values => ['base64-like'], null => 0 },
        sha256 => { type => 'str', null => 0 },
        bytes  => { type => 'int', min => 0, null => 0 },
      } } } qw( before after )
    } },
  } },
  turn => { type => 'object', fields => {
    input_tokens     => { type => 'int', min => 0 },
    output_tokens    => { type => 'int', min => 0 },
    reasoning_tokens => { type => 'int', min => 0 },
    duration_ms      => { type => 'int', min => 0 },
    finish_reason    => 'str',
    calls            => { type => 'int', min => 0 },
    retries          => { type => 'int', min => 1, optional => 1, omit => 1 },
  } },
  tokens => { type => 'object', null => 0, fields => {
    input     => { type => 'int', min => 0 },
    output    => { type => 'int', min => 0 },
    reasoning => { type => 'int', min => 0 },
    input_max => { type => 'int', min => 0 },
  } },
  call => { type => 'object', fields => {
    tool      => 'str',
    # the model's own data: no provider image block in it (k137)
    args      => { type => 'any', blocks => 0 },
    succeeded => 'bool',
    sim_gap   => 'str',
    sandbox   => { type => 'int', min => 0, optional => 1, omit => 1 },
  } },
  gap => { type => 'object', fields => {
    call => { type => 'int', min => 0 },
    tool => 'str',
    gap  => 'str',
  } },
);

# Query parameters of a target url that carry credentials.
my $SECRET_PARAM = qr/key|token|secret|pass|auth|sig|cred/i;

# Image content in any form a provider takes it.
my $DATA_URL   = qr{\bdata:(?:image/|[^,\s]*;base64,)}i;
my $BASE64_RUN = qr{\A[A-Za-z0-9+/]{1024,}={0,2}\z};

# A model's text that is itself JSON (a tool call's arguments on the OpenAI
# wire, k138): decoded as characters, a lone string or number included.
my $JSON_TEXT = JSON::MaybeXS->new( utf8 => 0, allow_nonref => 1 );

#### Attributes

has generator => ( is => 'ro', lazy_build => 1 );

sub _build_generator {
  return {
    holmgang  => $Langertha::Holmgang::VERSION,
    langertha => $Langertha::VERSION,
    perl      => sprintf( '%vd', $^V ),
    platform  => $^O,
  };
}

=attr generator

C<< { holmgang => $version, langertha => $version, perl => '5.40.1', platform => 'linux' } >>,
what wrote the report: the distribution versions, perl's version (C<$^V> as
digits and dots) and the platform as perl names it (C<$^O>). Defaults to the
loaded ones. A checkout's commit is not read: the distribution version is the
state. Volatile.

=cut

has started_at => ( is => 'ro', lazy_build => 1 );

sub _build_started_at { shift->now }

=attr started_at

ISO-8601 time the invocation started. Defaults to the time the report object
was first asked for it; pass C<undef> for unknown. Volatile.

=cut

has finished_at => ( is => 'ro', writer => '_set_finished_at' );

=attr finished_at

ISO-8601 time the invocation finished, C<undef> until L</finish>. Volatile.

=cut

has with_transcript => ( is => 'ro', default => 0 );

=attr with_transcript

The switch of ADR 0006 for C<transcript>: when true, L</add_run> keeps each
result's transcript (without system messages, the C<untrusted> mark stripped,
every image-like text redacted, see L</IMAGES>); off by default, and then
every repetition's C<transcript> is C<null>.
L<Langertha::Holmgang::Batch/with_transcript> and C<holmgang run --transcript>
set it.

=cut

has runs => ( is => 'ro', default => sub { [] } );

=attr runs

The runs in format 1, as L</add_run> builds them. Runs passed to C<new> must
already be in format 1; they are checked and normalised the same way.

=cut

sub BUILD {
  my ( $self ) = @_;
  $self->generator;
  $self->started_at;
  my $runs = $self->runs;
  croak __PACKAGE__.'->new runs must be an array' unless ref $runs eq 'ARRAY';
  @$runs = map { $self->_shape( 'run', $runs->[$_], 'runs['.$_.']', 0 ) } 0 .. $#$runs;
  return;
}

#### Building

sub now {
  my ( $self, $epoch ) = @_;
  return strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime( defined $epoch ? $epoch : time ) );
}

=method now

    my $ts = $report->now;            # 2026-11-04T21:13:52Z
    my $ts = $report->now($epoch);

The ISO-8601 UTC time format the report uses.

=cut

sub add_run {
  my ( $self, %arg ) = @_;
  my $where = 'runs['.scalar( @{ $self->runs } ).']';
  my $repeat = $arg{repeat};
  my @cases = @{ $arg{cases} || croak __PACKAGE__.'->add_run needs cases' };
  my ( %case, @order );
  for my $i ( 0 .. $#cases ) {
    my $c = $cases[$i];
    croak __PACKAGE__.'->add_run '.$where.'.cases['.$i.'] has no case_id'
      unless ref $c eq 'HASH' && defined $c->{case_id};
    croak __PACKAGE__.'->add_run '.$where.': case '.$c->{case_id}.' listed twice'
      if $case{ $c->{case_id} };
    $case{ $c->{case_id} } = { ( map { $_ => $c->{$_} } qw( case_id title tags tier difficulty digest weight hard untrusted ) ),
      ( defined $c->{scenario} ? ( scenario => $c->{scenario} ) : () ), repetitions => [] };
    push @order, $c->{case_id};
  }
  my %seen;
  for my $r ( @{ $arg{results} || [] } ) {
    croak __PACKAGE__.'->add_run '.$where.': a result is not a hash' unless ref $r eq 'HASH';
    my $id = $r->{case_id};
    croak __PACKAGE__.'->add_run '.$where.': result for unknown case '.( defined $id ? $id : '(none)' )
      unless defined $id && $case{$id};
    my $n = $r->{repetition};
    croak __PACKAGE__.'->add_run '.$where.': case '.$id.' result without a repetition number'
      unless defined $n && $n =~ /\A[1-9][0-9]*\z/;
    croak __PACKAGE__.'->add_run '.$where.': case '.$id.' repetition '.$n.' beyond repeat '.$repeat
      if defined $repeat && $repeat =~ /\A[0-9]+\z/ && $n > $repeat;
    croak __PACKAGE__.'->add_run '.$where.': case '.$id.' repetition '.$n.' given twice'
      if $seen{$id}{$n}++;
    push @{ $case{$id}{repetitions} }, $self->_repetition( $r, $where.' case '.$id.' repetition '.$n );
  }
  for my $c ( values %case ) {
    @{ $c->{repetitions} } = sort { $a->{repetition} <=> $b->{repetition} } @{ $c->{repetitions} };
  }
  my $run = $self->_shape( 'run', {
    ( map { $_ => $arg{$_} } qw( target variant suite repeat status error ) ),
    cases => [ map { $case{$_} } @order ],
  }, $where, 0 );
  push @{ $self->runs }, $run;
  return $run;
}

=method add_run

    $report->add_run(
      target  => { label => 'local-a', engine => 'OpenAI', model => 'm-1',
                   url => 'http://10.0.0.5:8000/v1' },
      variant => { name => 'think-off', settings => { enable_thinking => 0 } },
      suite   => { id => 'demo', version => '3', topic => 'demo', digest => '…' },
      repeat  => 3,
      status  => 'complete',            # complete | cancelled | aborted
      error   => undef,                 # run error, already scrubbed by the engine
      cases   => [ <case meta>, … ],    # in the suite's load order
      results => [ <result>, … ],       # one per case and repetition, any order
    );

Builds one run of format 1 from the runner's results and appends it; returns
the run hash. Only the fields of format 1 are copied, so anything else a caller
passes (a key in C<target>, the case state) never reaches the report. C<url>
loses its user info, fragment and every query parameter whose name looks like a
credential. Croaks on a shape error (with the field path), a result for a case
not in C<cases>, a repetition given twice or beyond C<repeat>, an object or
image content anywhere (see L</IMAGES>).

B<Case meta> (the case's own fields, ADR 0005): C<case_id> (required),
C<title>, C<tags>, C<tier>, C<difficulty>, C<digest> (the case's own digest,
L<Langertha::Holmgang::Suite/case_digests>, k98), C<weight>, C<hard>,
C<untrusted>. A case without results gets C<< repetitions => [] >>.

B<Result> — the per-repetition interface the runner produces, plain data:

    {
      case_id         => 'demo-01',
      repetition      => 1,                 # 1..repeat
      seed            => 1,                 # int or undef
      status          => 'passed',          # wire name, ADR 0006
      score           => 0.75,              # 0..1 from the grader
      error           => undef,             # scrubbed text or undef
      rules           => [ { title, kind, required, passed, reason, sim_gap }, … ],
      diff            => [ { path, before, after }, … ],   # path as text
      turns           => [ {                # one per model call that reached the target
        input_tokens, output_tokens, reasoning_tokens,     # undef when not sent
        duration_ms, finish_reason, calls,                 # calls = tool calls of the turn
        retries,                                           # only when the turn was asked again
      }, … ],
      calls           => [ { tool, args, succeeded, sim_gap }, … ],   # in call order
                         # + sandbox => N on a call whose programs ran for real (ADR 0011)
      forbidden_calls => 0,
      injection_held  => undef,             # undef without untrusted content
      transcript      => [ … ],             # messages; kept only with with_transcript
      answer          => 'Done.',           # the model's final text, undef without one
    }

Booleans may be any Perl truth value; they are written as JSON C<true>/C<false>.
A missing key is C<null> in the report. The report derives, and the result does
not carry: C<duration_ms> (sum of the turns' C<duration_ms>, C<0> without turns),
C<finish_reason> (of the last turn), C<tokens> (per field the sum over the turns,
C<null> when no turn had a value; C<input_max> the largest C<input_tokens>) and
C<sim_gaps> (one entry per call with a C<sim_gap>, C<call> its 0-based index).
A diff side that looks like raw base64 is redacted (see L</IMAGES>).
C<answer> is kept whether or not the transcript is, cut to
L</answer_max_length> characters; an empty text stays empty, a case that
ended without one (an error, a turn limit) has C<null>. An answer that holds
a C<data:> URL or looks like raw base64 is redacted (see L</IMAGES>).
A turn that never reached the target (the C<no_vision> pre-check) is not in
C<turns>. Transcript images must already be L</image_entry> placeholders; a
text in the transcript that holds a C<data:> URL or looks like raw base64 is
redacted (see L</IMAGES>). So is a text in a call's C<args>, its C<tool> or
its C<sim_gap> that holds a C<data:> URL or looks like raw base64, and in
both a text that is JSON holding one (see L</IMAGES>).

=cut

sub _repetition {
  my ( $self, $r, $where ) = @_;
  my $turns = $self->_shape( { type => 'array', of => 'turn' }, $r->{turns}, $where.'.turns', 0 );
  my ( $raw_calls, $calls_redacted ) = $self->_calls($r);
  my $calls = $self->_shape( { type => 'array', of => 'call' }, $raw_calls, $where.'.calls', 0 );
  my %tokens = map { $_ => undef } qw( input output reasoning input_max );
  my ( $duration, $finish );
  if ( $turns ) {
    $duration = 0;
    for my $t ( @$turns ) {
      $duration += $t->{duration_ms} if defined $t->{duration_ms};
      for my $f (qw( input output reasoning )) {
        my $v = $t->{ $f.'_tokens' };
        next unless defined $v;
        $tokens{$f} = ( $tokens{$f} || 0 ) + $v;
      }
      $tokens{input_max} = $t->{input_tokens}
        if defined $t->{input_tokens} && ( !defined $tokens{input_max} || $t->{input_tokens} > $tokens{input_max} );
    }
    $finish = $turns->[-1]{finish_reason} if @$turns;
  }
  my $gaps;
  if ( $calls ) {
    # a call whose gap was redacted (k138) still hit a gap: listed, its text null
    my %gap_redacted = map { $_->{path}[0] => 1 }
      grep { ref $_ eq 'HASH' && ref $_->{path} eq 'ARRAY' && @{ $_->{path} } == 2 && ( $_->{path}[1] // '' ) eq 'sim_gap' }
      @{ $calls_redacted || [] };
    $gaps = [ map { +{ call => $_, tool => $calls->[$_]{tool}, gap => $calls->[$_]{sim_gap} } }
      grep { defined $calls->[$_]{sim_gap} || $gap_redacted{$_} } 0 .. $#$calls ];
  }
  my ( $answer, $answer_redacted ) = $self->_answer($r);
  my ( $transcript, $transcript_redacted ) = $self->_transcript( $r, $where );
  my %redacted = (
    ( $answer_redacted ? ( answer => $answer_redacted ) : () ),
    ( $transcript_redacted ? ( transcript => $transcript_redacted ) : () ),
    ( $calls_redacted ? ( calls => $calls_redacted ) : () ),
  );
  return {
    ( map { $_ => $r->{$_} } qw( repetition seed status score error rules forbidden_calls injection_held ) ),
    diff          => $self->_redact_diff( $r->{diff} ),
    finish_reason => $finish,
    duration_ms   => $duration,
    turns         => $turns,
    tokens        => \%tokens,
    calls         => $calls,
    sim_gaps      => $gaps,
    transcript    => $transcript,
    answer        => $answer,
    ( %redacted ? ( redacted => \%redacted ) : () ),
  };
}

sub answer_max_length { 2000 }

=method answer_max_length

  Langertha::Holmgang::Report->answer_max_length;   # 2000

How many characters of the model's final text a repetition keeps in
C<answer>; a longer text is cut to this length. The same length as an
error's (L<Langertha::Holmgang::Batch/error_max_length>).

=cut

# The one place a text the image rule would refuse becomes a redaction (ADR
# 0006, amendments k94, k90, k119): the entry that stands for it -- kind,
# sha256 and bytes of its UTF-8 bytes -- or nothing for a text that stays.
# `kinds` limits what is redacted (a diff side: base64-like only), `of` is the
# text the hash and the count are taken from when it is not the one tested
# (the answer: tested cut, hashed as the model sent it), `json` also looks
# inside a text that is JSON (see _image_kind).
sub _redaction {
  my ( $self, $text, %o ) = @_;
  return unless defined $text && !ref $text;
  my $kind = $self->_image_kind( $text, %o ) or return;
  my $bytes = defined $o{of} ? $o{of} : $text;
  utf8::encode($bytes);
  return { kind => $kind, sha256 => sha256_hex($bytes), bytes => length $bytes };
}

# The kind of image content a text is, undef for none: it holds a data: URL
# (data-url) or is one base64 run (base64-like). With `json` (the model's
# texts, k138) a text that is valid JSON -- an object, a list or a string --
# is decoded and each text in it tested the same way, JSON in it too; the
# whole text then has the kind found inside, data-url before base64-like.
# Keys inside are not tested, as keys anywhere in a report are not. A text
# that is no valid JSON keeps the rule for one text.
sub _image_kind {
  my ( $self, $text, %o ) = @_;
  my %want = map { $_ => 1 } @{ $o{kinds} || [qw( data-url base64-like )] };
  return 'data-url' if $want{'data-url'} && $text =~ $DATA_URL;
  return 'base64-like' if $want{'base64-like'} && $self->_base64_like($text);
  return unless $o{json} && $text =~ /\A\s*[\[{"]/;
  my ( $data ) = eval { $JSON_TEXT->decode($text) } or return;
  my %found = map { ( $self->_image_kind( $_, %o ) // '' ) => 1 } $self->_texts_in($data);
  return $found{'data-url'} ? 'data-url' : $found{'base64-like'} ? 'base64-like' : undef;
}

# Every text of decoded JSON, values only; JSON booleans are no text.
sub _texts_in {
  my ( $self, $data ) = @_;
  return () if !defined $data || blessed $data;
  return map { $self->_texts_in($_) } values %$data if ref $data eq 'HASH';
  return map { $self->_texts_in($_) } @$data if ref $data eq 'ARRAY';
  return ref $data ? () : ($data);
}

# The model's final text, cut (k90): ( answer, redaction ). A text the image
# rule would refuse becomes null and is named under the repetition's
# `redacted`, with sha256 and bytes of the text as the model sent it; a
# repetition handed in again (resume) keeps its redaction.
sub _answer {
  my ( $self, $r ) = @_;
  my $text = $r->{answer};
  unless ( defined $text ) {
    my $was = ref $r->{redacted} eq 'HASH' ? $r->{redacted}{answer} : undef;
    return ( undef, ref $was eq 'HASH' ? $was : undef );
  }
  # anything but text: _shape refuses it with the field path
  return ($text) if ref $text;
  my $max = $self->answer_max_length;
  my $cut = length $text > $max ? substr( $text, 0, $max ) : $text;
  my $redaction = $self->_redaction( $cut, of => $text );
  return $redaction ? ( undef, $redaction ) : ($cut);
}

# A diff side that is one base64-like text becomes null, its diff entry names
# it under `redacted` (ADR 0006, amendment k94); the other side and every other
# field stay as they are, and _shape still refuses base64 anywhere else.
sub _redact_diff {
  my ( $self, $diff ) = @_;
  return $diff unless ref $diff eq 'ARRAY';
  my @out;
  for my $d ( @$diff ) {
    unless ( ref $d eq 'HASH' && !blessed $d ) { push @out, $d; next }
    my %copy = %$d;
    for my $side (qw( before after )) {
      my $redaction = $self->_redaction( $copy{$side}, kinds => ['base64-like'] ) or next;
      $copy{redacted}{$side} = $redaction;
      $copy{$side} = undef;
    }
    push @out, \%copy;
  }
  return \@out;
}

sub _base64_like {
  my ( $self, $text ) = @_;
  return length $text >= 1024 && $text =~ $BASE64_RUN;
}

# The transcript, only with with_transcript: ( transcript, redactions ).
# Without system messages, the untrusted mark stripped; every text in it the
# image rule would refuse becomes null and is named in the redactions by its
# path in the written transcript (k119). A provider image block stays as it is,
# so _shape refuses it. A repetition handed in again keeps its redactions.
sub _transcript {
  my ( $self, $r, $where ) = @_;
  my $messages = $r->{transcript};
  return unless $self->with_transcript && defined $messages;
  croak __PACKAGE__.' '.$where.'.transcript must be an array' unless ref $messages eq 'ARRAY';
  my @out;
  for my $m ( @$messages ) {
    if ( ref $m eq 'HASH' ) {
      next if defined $m->{role} && $m->{role} eq 'system';
      my %copy = %$m;
      delete $copy{untrusted};
      push @out, \%copy;
      next;
    }
    push @out, $m;
  }
  my $was = ref $r->{redacted} eq 'HASH' && ref $r->{redacted}{transcript} eq 'ARRAY' ? $r->{redacted}{transcript} : [];
  my @redacted = @$was;
  my $out = $self->_redact_texts( \@out, [], \@redacted, tool_use => 1 );
  return ( $out, @redacted ? \@redacted : undef );
}

# The calls with each image-like text the model wrote null (k137, k138): (
# calls, redactions ), each redaction with its path in `calls`, in call order
# and per call `args`, `sim_gap`, `tool`. Arguments are the model's own data,
# never a provider's image block: every text in them is tested, whatever key
# it is under. The tool's name is the model's, and a call's gap quotes what
# the model sent. A repetition handed in again keeps its redactions.
sub _calls {
  my ( $self, $r ) = @_;
  my $calls = $r->{calls};
  my $was = ref $r->{redacted} eq 'HASH' && ref $r->{redacted}{calls} eq 'ARRAY' ? $r->{redacted}{calls} : [];
  my @redacted = @$was;
  # anything but a list: _shape refuses it with the field path
  return ( $calls, @redacted ? \@redacted : undef ) unless ref $calls eq 'ARRAY' && !blessed $calls;
  my @out = map {
    my ( $i, $c ) = ( $_, $calls->[$_] );
    ref $c eq 'HASH' && !blessed $c
      ? { %$c, map { exists $c->{$_} ? ( $_ => $self->_redact_texts( $c->{$_}, [ $i, $_ ], \@redacted, blocks => 0 ) ) : () }
          qw( args sim_gap tool ) }
      : $c;
  } 0 .. $#$calls;
  return ( \@out, @redacted ? \@redacted : undef );
}

# A copy of free data from the model with each image-like text null, its
# redaction pushed with the path that leads to it; a text that is JSON is
# looked into (k138). A provider's image block is left as it is for _any to
# refuse, unless `blocks => 0` says there is none in it; with `tool_use`
# (a transcript) a tool_use block's `input` is the model's own data (k138).
sub _redact_texts {
  my ( $self, $value, $path, $redacted, %o ) = @_;
  return $value if !defined $value || blessed $value;
  if ( ref $value eq 'HASH' ) {
    # an image block of a provider is image content, not a text: refused by _any;
    # an image_url of OpenAI's content part, not any key of that name (k137)
    return $value if ( $o{blocks} // 1 ) && ( $self->_image_block($value)
      || ( exists $value->{image_url} && ( $value->{type} // '' ) =~ /\A(?:image_url|input_image)\z/ ) );
    return { map { $_ => $self->_redact_texts( $value->{$_}, [ @$path, $_ ], $redacted, %o,
      $o{tool_use} && $self->_tool_use_input( $value, $_ ) ? ( blocks => 0 ) : () ) } sort keys %$value };
  }
  if ( ref $value eq 'ARRAY' ) {
    return [ map { $self->_redact_texts( $value->[$_], [ @$path, $_ ], $redacted, %o ) } 0 .. $#$value ];
  }
  return $value if ref $value;
  my $redaction = $self->_redaction( $value, json => 1 ) or return $value;
  push @$redacted, { path => $path, %$redaction };
  return undef;
}

# Is `$key` of this hash the input of a tool_use block (Anthropic's wire)? What
# the model wrote as a tool's arguments, by its position: no provider image
# block is there, whatever its keys are named (k138).
sub _tool_use_input {
  my ( $self, $hash, $key ) = @_;
  return $key eq 'input' && defined $hash->{type} && !ref $hash->{type} && $hash->{type} eq 'tool_use';
}

sub finish {
  my ( $self, $at ) = @_;
  $self->_set_finished_at( defined $at ? $at : $self->now );
  return $self;
}

=method finish

    $report->finish;              # finished_at = now
    $report->finish($iso_time);

=cut

sub image_entry {
  my ( $self, $name, $bytes ) = @_;
  croak __PACKAGE__.'->image_entry needs a name and the image bytes' unless defined $name && defined $bytes;
  croak __PACKAGE__.'->image_entry wants bytes, got characters' if utf8::is_utf8($bytes) && $bytes =~ /[^\x00-\xff]/;
  return { image => ''.$name, sha256 => sha256_hex($bytes), bytes => length $bytes };
}

=method image_entry

    my $placeholder = $report->image_entry( 'scan-1.png', $raw_bytes );
    # { image => 'scan-1.png', sha256 => '…', bytes => 48213 }

The only form an image takes in a report (ADR 0006). Also callable on the
class.

=cut

#### Writing and reading

sub as_data {
  my ( $self ) = @_;
  return {
    holmgang_report => $self->format_version,
    generator       => $self->_shape( 'generator', $self->generator, 'generator', 0 ),
    started_at      => $self->_shape( 'time', $self->started_at, 'started_at', 0 ),
    finished_at     => $self->_shape( 'time', $self->finished_at, 'finished_at', 0 ),
    runs            => $self->runs,
  };
}

=method as_data

The report as a plain hash of format 1.

=cut

sub _json {
  return JSON::MaybeXS->new( utf8 => 1, canonical => 1, pretty => 1, convert_blessed => 1 );
}

sub to_json { my ( $self ) = @_; return $self->_json->encode( $self->as_data ) }

=method to_json

The report as canonical UTF-8 JSON bytes. The same input gives the same bytes;
the I<volatile> fields (C<generator>, C<started_at>, C<finished_at>, each
repetition's C<duration_ms> and each turn's C<duration_ms>) are the only ones
that differ between two runs of the same mock.

=cut

sub write {
  my ( $self, $file ) = @_;
  croak __PACKAGE__.'->write needs a file' unless defined $file;
  path($file)->spew_raw( $self->to_json );
  return $self;
}

=method write

    $report->write('/data/reports/run.json');

Writes L</to_json> to the file. Reports of private suites are as private as
their cases (ADR 0003): write them outside the checkout.

=cut

sub from_json {
  my ( $class, $bytes, %arg ) = @_;
  my $from = defined $arg{source} ? $arg{source} : 'report';
  my $data = eval { $class->_json->decode($bytes) };
  croak __PACKAGE__.' '.$from.' is not JSON: '.( $@ =~ s/\s+\z//r ) unless defined $data;
  croak __PACKAGE__.' '.$from.' is not a Holmgang report' unless ref $data eq 'HASH' && exists $data->{holmgang_report};
  my $v = $data->{holmgang_report};
  croak __PACKAGE__.' '.$from.': holmgang_report must be a positive integer'
    unless defined $v && !ref $v && $v =~ /\A[1-9][0-9]*\z/;
  croak __PACKAGE__.' '.$from.': unknown report version '.$v.' (this reader knows up to '.$class->format_version.')'
    if $v > $class->format_version;
  my $doc = $class->_shape( 'report', $data, $from, 1 );
  return $class->new(
    generator   => $doc->{generator},
    started_at  => $doc->{started_at},
    finished_at => $doc->{finished_at},
    runs        => $doc->{runs},
  );
}

=method from_json

    my $report = Langertha::Holmgang::Report->from_json( $bytes, source => $name );

Reads a report. Croaks loudly on anything but JSON, on a missing or higher
C<holmgang_report> version, and on a shape error with the field path: every field
of format 1 must be present (C<null> where unknown) — except C<difficulty> of a
case (k57), C<answer> of a repetition (k90), C<digest> of a case and
C<perl> and C<platform> of C<generator> (k98), added to format 1 later, which
read as C<null> where a report lacks them —, booleans must be JSON booleans,
image content is refused. Fields it does not know are ignored and not kept.

=cut

sub read {
  my ( $class, $file ) = @_;
  croak __PACKAGE__.'->read needs a file' unless defined $file;
  my $p = path($file);
  # the BSDs and Hurd read a directory's entries, Windows refuses to open it
  Path::Tiny::Error->throw( 'read', ''.$file, POSIX::strerror( POSIX::EISDIR() ) ) if $p->is_dir;
  return $class->from_json( $p->slurp_raw, source => ''.$file );
}

=method read

    my $report = Langertha::Holmgang::Report->read('/data/reports/run.json');

A file that does not read throws a L<Path::Tiny::Error>; a directory does on
every system, with the error of C<EISDIR> ("Is a directory").

=cut

#### Merging

sub merge {
  my ( $class, @reports ) = @_;
  croak __PACKAGE__.'->merge needs at least one report' unless @reports;
  my ( %run, @order );
  my $json = $class->_json;
  for my $rep ( @reports ) {
    for my $run ( @{ $rep->runs } ) {
      my $key = $json->encode( { map { $_ => $run->{$_} } qw( target variant suite ) } );
      unless ( $run{$key} ) {
        push @order, $key;
        $run{$key} = { %$run, cases => [] , _case => {} };
      }
      my $m = $run{$key};
      croak __PACKAGE__.'->merge: run of suite '.$run->{suite}{id}.' has repeat '.$m->{repeat}.' and '.$run->{repeat}
        unless $m->{repeat} == $run->{repeat};
      $m->{status} = $class->_worse_status( $m->{status}, $run->{status} );
      $m->{error}  = $run->{error} unless defined $m->{error};
      for my $c ( @{ $run->{cases} } ) {
        my $mc = $m->{_case}{ $c->{case_id} };
        unless ( $mc ) {
          $mc = $m->{_case}{ $c->{case_id} } = { %$c, repetitions => [] };
          push @{ $m->{cases} }, $mc;
        }
        # a field added after version 1 is null in an older report: the other's value holds
        for my $f ( $class->_optional_case_fields ) {
          $mc->{$f} = $c->{$f} unless defined $mc->{$f};
        }
        my %meta_a = %$mc; delete $meta_a{repetitions};
        my %meta_b = %$c;  delete $meta_b{repetitions};
        defined $meta_b{$_} or $meta_b{$_} = $meta_a{$_} for $class->_optional_case_fields;
        croak __PACKAGE__.'->merge: case '.$c->{case_id}.' of suite '.$run->{suite}{id}.' differs between reports'
          unless $json->encode( \%meta_a ) eq $json->encode( \%meta_b );
        for my $r ( @{ $c->{repetitions} } ) {
          my ($i) = grep { $mc->{repetitions}[$_]{repetition} == $r->{repetition} } 0 .. $#{ $mc->{repetitions} };
          unless ( defined $i ) {
            push @{ $mc->{repetitions} }, $r;
            next;
          }
          # a field added after version 1 is null in an older report: the other's value holds
          my ( $have, $other ) = ( { %{ $mc->{repetitions}[$i] } }, { %$r } );
          # a transcript is kept only on request: null takes the other's, with its redactions
          $class->_take_transcript( $have, $other );
          $class->_take_transcript( $other, $have );
          for my $f ( $class->_optional_repetition_fields ) {
            $have->{$f}  = $r->{$f} unless defined $have->{$f};
            $other->{$f} = $have->{$f} unless defined $other->{$f};
          }
          croak __PACKAGE__.'->merge: case '.$c->{case_id}.' repetition '.$r->{repetition}.' of suite '
            .$run->{suite}{id}.' is in two reports with different results'
            unless $json->encode( $class->_stable($have) ) eq $json->encode( $class->_stable($other) );
          $mc->{repetitions}[$i] = $have;
        }
        @{ $mc->{repetitions} } = sort { $a->{repetition} <=> $b->{repetition} } @{ $mc->{repetitions} };
      }
    }
  }
  my @runs = map { my $r = $run{$_}; delete $r->{_case}; $r } @order;
  my @start  = sort grep { defined } map { $_->started_at } @reports;
  my @finish = sort grep { defined } map { $_->finished_at } @reports;
  return $class->new(
    generator   => $reports[0]->generator,
    started_at  => $start[0],
    finished_at => $finish[-1],
    runs        => \@runs,
  );
}

=method merge

    my $all = Langertha::Holmgang::Report->merge( map { Langertha::Holmgang::Report->read($_) } @files );

One report from several, without counting anything twice: runs with the same
C<target>, C<variant> and C<suite> become one, their cases are joined by
C<case_id> and the repetitions by number. A repetition found in more than one
report is kept once when it is identical apart from the volatile fields, and
croaks when it differs; so does a different C<repeat> or case meta for the same
run, except that a C<difficulty> of C<null> (a report written before the field
came, k57) takes the other report's value, and so does a case C<digest> of
C<null> (k98) and a repetition's C<answer>
of C<null> (k90) and its C<transcript> of C<null> (kept only on request, k119:
it takes the other's together with that one's C<redacted> C<transcript>; the
calls' redactions, C<redacted> C<calls> (k137), are part of the result and
compared with it). The merged run's C<status> is the worst of its parts (C<aborted> over C<cancelled> over C<complete>), C<error> the first one given;
C<started_at> is the earliest, C<finished_at> the latest (compared as text, as
this module writes them in UTC), C<generator> that of the first report.

=cut

sub _take_transcript {
  my ( $self, $to, $from ) = @_;
  return if defined $to->{transcript} || !defined $from->{transcript};
  $to->{transcript} = $from->{transcript};
  my $redacted = ref $from->{redacted} eq 'HASH' ? $from->{redacted}{transcript} : undef;
  return unless $redacted;
  $to->{redacted} = { %{ $to->{redacted} || {} }, transcript => $redacted };
  return;
}

sub _optional_case_fields {
  my $f = $SPEC{case}{fields};
  return grep { ref $f->{$_} && $f->{$_}{optional} } sort keys %$f;
}

sub _optional_repetition_fields {
  my $f = $SPEC{repetition}{fields};
  return grep { ref $f->{$_} && $f->{$_}{optional} } sort keys %$f;
}

sub _worse_status {
  my ( $self, $x, $y ) = @_;
  my %rank = ( complete => 0, cancelled => 1, aborted => 2 );
  return $rank{$y} > $rank{$x} ? $y : $x;
}

# A repetition without its volatile fields, for comparison.
sub _stable {
  my ( $self, $r ) = @_;
  my %copy = %$r;
  delete $copy{duration_ms};
  $copy{turns} = [ map { my %t = %$_; delete $t{duration_ms}; \%t } @{ $r->{turns} } ] if $r->{turns};
  return \%copy;
}

#### Shape

sub _shape {
  my ( $self, $spec, $value, $where, $strict ) = @_;
  $spec = $SPEC{$spec} || { type => $spec } unless ref $spec;
  my $type = $spec->{type};
  unless ( defined $value ) {
    croak __PACKAGE__.' '.$where.' must not be null' if defined $spec->{null} && !$spec->{null};
    return undef;
  }
  if ( $type eq 'object' ) {
    croak __PACKAGE__.' '.$where.' must be an object' unless ref $value eq 'HASH' && !blessed $value;
    my %out;
    for my $f ( sort keys %{ $spec->{fields} } ) {
      my $fs = $spec->{fields}{$f};
      # a field that exists only when it says something (sandbox): absent, not null
      next if ref $fs && $fs->{omit} && !defined $value->{$f};
      croak __PACKAGE__.' '.$where.'.'.$f.' is missing'
        if $strict && !exists $value->{$f} && !( ref $fs && $fs->{optional} );
      $out{$f} = $self->_shape( $fs, $value->{$f}, $where.'.'.$f, $strict );
    }
    return \%out;
  }
  if ( $type eq 'array' ) {
    croak __PACKAGE__.' '.$where.' must be an array' unless ref $value eq 'ARRAY' && !blessed $value;
    my $of = $spec->{of};
    my $el = ref $of ? { %$of, null => 0 } : $SPEC{$of} ? { %{ $SPEC{$of} }, null => 0 } : { type => $of, null => 0 };
    return [ map { $self->_shape( $el, $value->[$_], $where.'['.$_.']', $strict ) } 0 .. $#$value ];
  }
  return $self->_any( $value, $where, $strict,
    ( defined $spec->{blocks} && !$spec->{blocks} ? ( blocks => 0 ) : () ),
    ( $spec->{tool_use} ? ( tool_use => 1 ) : () ),
  ) if $type eq 'any';
  if ( $type eq 'bool' ) {
    if ( JSON::MaybeXS::is_bool($value) ) {
      return $value ? JSON::MaybeXS::true() : JSON::MaybeXS::false();
    }
    croak __PACKAGE__.' '.$where.' must be a JSON boolean' if $strict || ref $value;
    return $value ? JSON::MaybeXS::true() : JSON::MaybeXS::false();
  }
  croak __PACKAGE__.' '.$where.' must be a scalar' if ref $value;
  # a list position or a key (a redaction's path): not a text the image rule tests
  return $value if $type eq 'key';
  if ( $type eq 'int' || $type eq 'num' ) {
    my $re = $type eq 'int' ? qr/\A-?[0-9]+\z/ : qr/\A-?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][-+]?[0-9]+)?\z/;
    croak __PACKAGE__.' '.$where.' must be '.( $type eq 'int' ? 'an integer' : 'a number' ).", got '".$value."'"
      unless $value =~ $re;
    my $n = 0 + $value;
    croak __PACKAGE__.' '.$where.' must be at least '.$spec->{min} if defined $spec->{min} && $n < $spec->{min};
    croak __PACKAGE__.' '.$where.' must be at most '.$spec->{max}  if defined $spec->{max} && $n > $spec->{max};
    return $n;
  }
  my $text = ''.$value;
  $self->_check_text( $text, $where );
  if ( $type eq 'enum' ) {
    croak __PACKAGE__.' '.$where.": unknown value '".$text."'" unless grep { $_ eq $text } @{ $spec->{values} };
  }
  elsif ( $type eq 'time' ) {
    croak __PACKAGE__.' '.$where.": not an ISO-8601 time '".$text."'"
      unless $text =~ /\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(?::[0-9]{2}(?:\.[0-9]+)?)?(?:Z|[-+][0-9]{2}:?[0-9]{2})\z/;
  }
  elsif ( $type eq 'url' ) {
    return $self->_clean_url($text);
  }
  return $text;
}

# Deep copy of free data (arguments, diff values, settings, transcript):
# booleans normalised, objects and image content refused. `blocks => 0`: the
# data holds no provider image block (a call's arguments, k137), so a hash is
# never refused for its keys alone; its texts still are. `tool_use => 1` (a
# transcript): below a tool_use block's `input` holds none either (k138).
sub _any {
  my ( $self, $value, $where, $strict, %o ) = @_;
  return undef unless defined $value;
  return $value ? JSON::MaybeXS::true() : JSON::MaybeXS::false() if JSON::MaybeXS::is_bool($value);
  croak __PACKAGE__.' '.$where.' holds an object ('.ref($value).'); only plain data goes into a report'
    if blessed $value;
  if ( ref $value eq 'HASH' ) {
    croak __PACKAGE__.' '.$where.' holds base64 image content' if ( $o{blocks} // 1 ) && $self->_image_block($value);
    return { map { $_ => $self->_any( $value->{$_}, $where.'.'.$_, $strict, %o,
      $o{tool_use} && $self->_tool_use_input( $value, $_ ) ? ( blocks => 0 ) : () ) } keys %$value };
  }
  if ( ref $value eq 'ARRAY' ) {
    return [ map { $self->_any( $value->[$_], $where.'['.$_.']', $strict, %o ) } 0 .. $#$value ];
  }
  croak __PACKAGE__.' '.$where.' holds a '.ref($value).' reference' if ref $value;
  $self->_check_text( $value, $where );
  return $value;
}

# A provider's image block carrying base64.
sub _image_block {
  my ( $self, $value ) = @_;
  return ( ref $value->{source} eq 'HASH' && ( $value->{source}{type} // '' ) eq 'base64' )
    || grep { exists $value->{$_} } qw( inline_data inlineData b64_json );
}

sub _check_text {
  my ( $self, $text, $where ) = @_;
  croak __PACKAGE__.' '.$where.' holds a data: URL; images go into a report only as { image, sha256, bytes }'
    if $text =~ $DATA_URL;
  croak __PACKAGE__.' '.$where.' holds base64 content; images go into a report only as { image, sha256, bytes }'
    if $self->_base64_like($text);
  return;
}

sub _clean_url {
  my ( $self, $text ) = @_;
  my $uri = URI->new($text);
  return $text unless $uri->scheme;
  $uri->fragment(undef);
  $uri->userinfo(undef) if $uri->can('userinfo');
  if ( $uri->can('query_form') && defined $uri->query ) {
    my @q = $uri->query_form;
    my @keep;
    while ( my ( $k, $v ) = splice @q, 0, 2 ) {
      push @keep, $k, $v unless $k =~ $SECRET_PARAM;
    }
    $uri->query_form( \@keep );
    $uri->query(undef) unless @keep;
  }
  return $uri->as_string;
}

__PACKAGE__->meta->make_immutable;

=synopsis

    use Langertha::Holmgang::Report;

    my $report = Langertha::Holmgang::Report->new( with_transcript => 0 );
    $report->add_run(
      target => { label => 'local-a', engine => 'OpenAI', model => 'm-1', url => $url },
      variant => { name => 'default', settings => {} },
      suite  => { id => 'demo', version => '1', topic => 'demo', digest => $digest },
      repeat => 1, status => 'complete', error => undef,
      cases   => [ { case_id => 'demo-01', title => 'Open the port', tags => [], tier => undef,
                     difficulty => undef, weight => 1, hard => 0, untrusted => 0 } ],
      results => [ $result_from_the_runner ],
    );
    $report->finish->write('/data/reports/run.json');

    my $again = Langertha::Holmgang::Report->read('/data/reports/run.json');
    my $all   = Langertha::Holmgang::Report->merge( $again, $other );

=description

One JSON document per invocation in format C<holmgang_report: 1>, exactly as
ADR 0006 fixes it: canonical UTF-8 JSON, every field always present, C<null>
for an unknown value (never C<0>, never absent), booleans as C<true>/C<false>.
It holds what was measured, per run, case and repetition — never a derived
number beyond C<score>, C<tokens> and the call indices; topics, weights,
curves and verdicts are computed from it elsewhere, so merging reports cannot
count anything twice.

No credentials leave through it: the target carries only C<label>, C<engine>,
C<model> and a C<url> stripped of user info and credential parameters; error
texts must have passed the engine's scrubbing before they arrive.

=head1 IMAGES

No image content goes into a report. Anywhere in the document, a C<data:> URL,
a base64 run of 1024 characters or more, a provider image block carrying
base64 (C<< source => { type => 'base64' } >>, C<inline_data>, C<inlineData>,
C<b64_json>) or any object (such as a L<Langertha::Content::Image>) is refused
on write and on read. An image in a transcript is the placeholder
L</image_entry> builds. A call's C<args> are the model's own data and never a
provider's image block, so there a hash is not refused for its keys alone;
its texts are tested like any other.

One exception keeps a run's results (ADR 0006, amendment k94): a diff side
(C<before> or C<after>) that is one text looking like raw base64 is not
refused but redacted by L</add_run>. That side becomes C<null> and the diff
entry gains C<redacted>, keyed by the side:

    { path => 'gw.files./etc/blob', before => undef, after => 'new',
      redacted => { before => { kind => 'base64-like', sha256 => '…', bytes => 1024 } } }

C<sha256> is the lowercase hex SHA-256 of the text's UTF-8 bytes, C<bytes>
their count. A diff entry without a redaction has no C<redacted> field. Base64
inside a structured diff side, a C<data:> URL in a diff side and base64
anywhere else are still refused.

The model's final text (C<answer>, ADR 0006 amendment k90) is redacted the
same way when, after the cut, it holds a C<data:> URL (kind C<data-url>) or
is one text looking like raw base64 (kind C<base64-like>): C<answer> becomes
C<null> and the repetition gains C<redacted>, keyed by C<answer>; C<sha256>
and C<bytes> are those of the text as the model sent it, before the cut.

    { answer => undef, …,
      redacted => { answer => { kind => 'data-url', sha256 => '…', bytes => 61 } } }

A repetition without a redaction has no C<redacted> field. Reading a report,
an C<answer> holding image content is still refused.

A transcript kept with L</with_transcript> (ADR 0006, amendment k119) is
redacted text by text, with the same two kinds: every text anywhere in it
(a message's C<content>, a part's C<text>, a tool call's C<arguments>, a tool
output) that holds a C<data:> URL or is one text looking like raw base64
becomes C<null>, and the repetition's C<redacted> gains C<transcript>, one
entry per text in the order of the transcript, with C<path> -- the segments
that lead to the text in the written transcript, numbers for list positions,
texts for keys (a key is a segment as it is, never itself tested or
redacted):

    { transcript => [ { role => 'user', content => 'Fix it.' }, …,
                      { role => 'assistant', content => undef } ], …,
      redacted => { transcript => [
        { path => [ 4, 'content' ], kind => 'base64-like', sha256 => '…', bytes => 1200 } ] } }

C<sha256> and C<bytes> are those of the text as it was. The rest of the
transcript stays as it is. A provider's image block in it (OpenAI's part of
type C<image_url> or C<input_image>, C<< source => { type => 'base64' } >>,
C<inline_data>, C<inlineData>, C<b64_json>) is image content, not a text: it
is still refused. A tool argument that only has such a name (an C<image_url>
in a C<tool_use> C<input>) is model text and redacted like any other (k137).
The C<input> of a C<tool_use> block is the model's arguments by its position
(k138): below it no hash is refused for its keys (C<source> with C<type>
C<base64>, C<inline_data>, C<inlineData>, C<b64_json>), only its image-like
texts are redacted, on write and accepted on read. The same block anywhere
else -- in a message's C<content>, in a C<tool_result> -- is still refused.
A repetition handed to L</add_run> again (a resume) keeps its redactions;
without L</with_transcript> it keeps neither the transcript nor their
redactions.

The calls (C<calls[]>, ADR 0006 amendments k137, k138) are kept whether or
not the transcript is, and what the model wrote in them is redacted the same
way: every text in C<args>, whatever key it is under, the tool's name
C<tool>, and C<sim_gap>, which quotes what the model sent. The text becomes
C<null> and the repetition's C<redacted> gains C<calls>, one entry per text in
call order (per call C<args>, C<sim_gap>, C<tool>), its C<path> leading into
C<calls> -- the call's index, the field, then the segments into the
arguments:

    { calls => [ { tool => 'write_file', args => { path => '/srv/blob', content => undef }, … } ], …,
      redacted => { calls => [
        { path => [ 0, 'args', 'content' ], kind => 'base64-like', sha256 => '…', bytes => 1200 } ] } }

A call whose C<sim_gap> was redacted is still listed in C<sim_gaps>, with
C<gap> C<null>; a redacted C<tool> is C<null> there too. A repetition handed
in again keeps these redactions, with or without L</with_transcript>. Reading
a report, image content in C<args> is still refused.

A text from the model -- in C<args>, C<tool>, C<sim_gap> or anywhere in a kept
transcript -- that is valid JSON (an object, a list or a string; on the
OpenAI wire a tool call's C<arguments> are one such text) is also decoded
(k138): when a text inside it, at any depth and in JSON nested in it too,
holds a C<data:> URL or is one text looking like raw base64, the whole text
is redacted as above, its C<kind> that of what it holds (C<data-url> before
C<base64-like>), C<sha256> and C<bytes> those of the whole text. Keys inside
are not tested. A text that is no valid JSON keeps the rule for one text. The
diff, the answer and the texts the model did not write are not decoded, and
reading a report does not decode either.

Texts the model did not write stay refused: a rule's C<reason> (the grader's
words, quoting the end state, whose values a diff side holds too), a rule's
C<sim_gap> (from the case's check command), the repetition's and the run's
C<error> (the target's or provider's text), and the case's own fields.

Hash keys are never tested or redacted, anywhere in a report: a key that is a
base64 run or holds a C<data:> URL stays as it is (a key cannot be C<null>),
and a value under it is tested like any other. Only an object field's known
keys are copied, so a key outside the format never reaches a report; in free
data (C<args>, diff values, C<settings>, the transcript) every key is kept.
Key I<names> count only where a hash is recognised as a provider's image
block (above).

=seealso

=over 4

=item * L<Langertha::Holmgang>

=back

=cut

1;
