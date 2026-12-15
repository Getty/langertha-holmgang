package Langertha::Holmgang::Target;
# ABSTRACT: A Langertha engine as a benchmark target: variant settings, one model turn, failed turns classified

use Moose;
use namespace::autoclean;
use Carp qw( croak );
use Compress::Zlib ();
use Future;
use Future::AsyncAwait;
use JSON::MaybeXS ();
use Langertha::Content::Image;
use Langertha::Holmgang::Error;
use Langertha::Role::HTTP ();
use Scalar::Util qw( blessed );

our $VERSION = '0.003';

=synopsis

  use Langertha::Holmgang::Target;
  use Langertha::Engine::Virtual;
  use Langertha::Virtual::Rules qw( answer error );

  my $target = Langertha::Holmgang::Target->new(
    engine  => Langertha::Engine::Virtual->new( rules => [ qr/./ => answer('done') ] ),
    variant => { max_tokens => 4000 },     # chat_f options, passed through unchecked
  );

  my $turn = $target->chat_turn_f(
    messages    => [ { role => 'user', content => 'Fix the route on gw-a.' } ],
    tools       => \@tool_schemas,
    temperature => 0,
  )->get;

  if ( defined $turn->{error_class} ) {
    # 'no_vision', 'context_exceeded' or 'error' -- the case ends with that status
    warn $turn->{error};
  }
  else {
    my $response = $turn->{response};      # Langertha::Response
  }

=description

A target is what a run measures (C<CONTEXT.md>): one Langertha engine -- any
engine, L<Langertha::Engine::Virtual> in tests -- plus the settings of the
variant under which it runs. The runner asks it for one model turn at a
time and gets a normalised result back: either the engine's
L<Langertha::Response>, or the error text and its class.

The class decides the case status of ADR 0006 when the target did not answer:
C<no_vision> (the target cannot see an image of the case), C<context_exceeded>
(the request does not fit its context window) or C<error> (any other failure).
Langertha has no structured request failure yet, only the text of the croak
(C<< <class> request failed: <status line> - <body> >>), so the class is read
off that text with the signatures of the common servers; see
L</classify_error>.

=cut

has engine => (
  is       => 'ro',
  required => 1,
);

=attr engine

Required. The Langertha engine the turns go to -- any object with C<chat_f>
(L<Langertha::Role::Chat>). Its own attributes (model, url, system prompt,
engine-level controls) stay as they are; the target never changes it.

=cut

has variant => (
  is      => 'ro',
  default => sub { {} },
);

=attr variant

Optional, default C<{}>. The variant's settings as C<chat_f> options
(C<max_tokens>, C<temperature>, C<reasoning_effort>, C<chat_template_kwargs>
...). They are added to every turn and win over the turn's own options of the
same name, so a variant's C<max_tokens> beats the case's. A plain
HashRef, passed through unchecked: this is the wire-level form. The named
and checked settings of a variant go through L</for_variant>, which builds
this HashRef from them.

=cut

has omit => (
  is      => 'ro',
  default => sub { [] },
);

=attr omit

Optional, default C<[]>. The canonical per-request controls this target must
not send (ADR 0005, amendment k94); today only C<temperature>
L</chat_turn_f> removes them from every turn after the turn's
own options and L</variant> are combined, so the case's temperature never goes
out and the provider's default applies. L</for_variant> sets it from the
variant setting C<omit>; it is never part of L</variant>.

=cut

has deadline => (
  is        => 'ro',
  predicate => 'has_deadline',
);

=attr deadline

Optional. Seconds one turn may take, a number above 0. When the engine runs
on an event loop (C<async_loop>), L</chat_turn_f> races the request against a
timer on that loop; a turn that runs out fails with C<timeout: deadline (N s)>
(class C<error>) and the request is cancelled. On an engine without a loop
the request has already finished when C<chat_f> returns, so there is nothing
to race; L</check_variant> refuses a deadline for such an engine.

=cut

has retries => (
  is      => 'ro',
  default => 2,
);

=attr retries

Optional, default C<2>. How often L</chat_turn_f> asks again when a turn
fails for a passing reason (L</retryable>): a 408, a 429, a 498, a 500, a
proxy's 502, 503 or 504, a 529, a dropped or refused connection. A whole
number from 0 to 1000000, or C<endless>: ask again until it answers or fails
for good. C<0> turns it off. A failure that lasts -- a 400, a 404, a used-up
quota or spend cap, a broken GPU, the variant's own L</deadline> -- is never
asked again. The repeats are counted on the turn (C<retries>).

=cut

has retry_delay => (
  is      => 'ro',
  default => 10,
);

=attr retry_delay

Optional, default C<10>. Seconds before the first repeat, 0 or more; each
further one waits twice as long (10, 20, 40 ...), up to L</retry_delay_max>.
The pause needs the engine's event loop (C<async_loop>); without one the
repeat follows at once.

=cut

has retry_delay_max => (
  is      => 'ro',
  default => 300,
);

=attr retry_delay_max

Optional, default C<300>. The longest pause between two repeats in seconds;
the doubling stops there (with C<retries=endless> every further attempt waits
this long). Never below L</retry_delay>.

=cut

sub _retries_ok { my ($x) = @_; return !ref $x && ( $x eq 'endless' || ( $x =~ /\A[0-9]{1,7}\z/ && $x <= 1_000_000 ) ) }
sub _seconds_ok { my ($x) = @_; return !ref $x && $x =~ /\A[0-9]+(?:\.[0-9]+)?\z/ && $x <= 86400 }

# The controls a variant may omit (k94): the canonical sampling controls
# Holmgang itself sends from every case.
my @OMITTABLE = qw( temperature );
my %OMITTABLE = map { $_ => 1 } @OMITTABLE;

sub BUILD {
  my ( $self ) = @_;
  croak __PACKAGE__.'->new: engine must be a Langertha engine with chat_f'
    unless blessed $self->engine && $self->engine->can('chat_f');
  croak __PACKAGE__.'->new: variant must be a HashRef'
    unless ref $self->variant eq 'HASH';
  croak __PACKAGE__.'->new: omit must be a list of '.join( ', ', @OMITTABLE )
    unless ref $self->omit eq 'ARRAY' && !grep { !defined $_ || ref $_ || !$OMITTABLE{$_} } @{ $self->omit };
  croak __PACKAGE__.'->new: deadline must be a number of seconds above 0'
    if $self->has_deadline && !( defined $self->deadline && $self->deadline =~ /\A[0-9]+(?:\.[0-9]+)?\z/ && $self->deadline > 0 );
  croak __PACKAGE__.'->new: retries must be a whole number from 0 to 1000000 or endless'
    unless defined $self->retries && _retries_ok( $self->retries );
  for my $k (qw( retry_delay retry_delay_max )) {
    croak __PACKAGE__."->new: $k must be a number of seconds from 0 to 86400"
      unless defined $self->$k && _seconds_ok( $self->$k );
  }
  return;
}

#### Variants

# The settings a variant may name, in the order a message lists them.
my @VARIANT_KEYS = qw( enable_thinking reasoning_effort max_tokens temperature deadline retries retry_delay retry_delay_max
  context_window omit );
my %VARIANT_KEY  = map { $_ => 1 } @VARIANT_KEYS;

# Langertha's reasoning_effort values (Langertha::Role::Chat)
my %EFFORT = map { $_ => 1 } qw( none minimal low medium high xhigh max );

sub variant_keys { @VARIANT_KEYS }

=method variant_keys

  my @keys = Langertha::Holmgang::Target->variant_keys;

The settings a variant may name: C<enable_thinking>, C<reasoning_effort>,
C<max_tokens>, C<temperature>, C<deadline>, C<retries>, C<retry_delay>,
C<retry_delay_max>, C<context_window>, C<omit>.

=cut

sub check_variant {
  my ( $self, $settings, $engine ) = @_;
  my $no = sub { Langertha::Holmgang::Error->throw(@_) };
  $no->( variant => 'not a hash of settings' ) unless ref $settings eq 'HASH';
  my %v;
  for my $k ( sort keys %$settings ) {
    my $x = $settings->{$k};
    $no->( 'variant.'.$k => 'unknown setting (known: '.join( ', ', @VARIANT_KEYS ).')' ) unless $VARIANT_KEY{$k};
    # an empty value names nothing
    next if !defined $x || ( !ref $x && !length $x );
    if ( $k eq 'enable_thinking' ) {
      my $on = JSON::MaybeXS::is_bool($x) ? ( $x ? 1 : 0 )
             : ref $x                     ? undef
             : $x =~ /\A(?:on|true|1)\z/  ? 1
             : $x =~ /\A(?:off|false|0)\z/ ? 0
             :                              undef;
      $no->( 'variant.enable_thinking' => 'on or off (true/false, 1/0)' ) unless defined $on;
      $v{$k} = $on ? JSON::MaybeXS::true() : JSON::MaybeXS::false();
    }
    elsif ( $k eq 'reasoning_effort' ) {
      $no->( 'variant.reasoning_effort' => 'one of '.join( ', ', qw( none minimal low medium high xhigh max ) ) )
        unless !ref $x && $EFFORT{$x};
      $v{$k} = ''.$x;
    }
    elsif ( $k eq 'max_tokens' ) {
      $no->( 'variant.max_tokens' => 'a whole number from 1 to 9999999' ) unless !ref $x && $x =~ /\A[1-9][0-9]{0,6}\z/;
      $v{$k} = 0 + $x;
    }
    elsif ( $k eq 'temperature' ) {
      $no->( 'variant.temperature' => 'a number from 0 to 2' )
        unless !ref $x && $x =~ /\A[0-9]+(?:\.[0-9]+)?\z/ && $x <= 2;
      $v{$k} = 0 + $x;
    }
    elsif ( $k eq 'retries' ) {
      $no->( 'variant.retries' => 'a whole number from 0 to 1000000, or endless' ) unless _retries_ok($x);
      $v{$k} = $x eq 'endless' ? 'endless' : 0 + $x;
    }
    elsif ( $k eq 'context_window' ) {
      $no->( 'variant.context_window' => 'tokens, a whole number from 1 to 9999999' ) unless !ref $x && $x =~ /\A[1-9][0-9]{0,6}\z/;
      $v{$k} = 0 + $x;
    }
    elsif ( $k eq 'omit' ) {
      $no->( 'variant.omit' => 'a list of controls to leave out (allowed: '.join( ', ', @OMITTABLE ).')' )
        unless ref $x eq 'ARRAY' && !blessed $x;
      for my $c ( @$x ) {
        $no->( 'variant.omit' => 'unknown control '.( defined $c && !ref $c ? "'".$c."'" : '(not a name)' )
          .' (allowed: '.join( ', ', @OMITTABLE ).')' ) unless defined $c && !ref $c && $OMITTABLE{$c};
      }
      my %once = map { $_ => 1 } @$x;
      # an empty list names nothing
      next unless %once;
      $v{$k} = [ sort keys %once ];
    }
    elsif ( $k eq 'retry_delay' || $k eq 'retry_delay_max' ) {
      $no->( 'variant.'.$k => 'seconds, a number from 0 to 86400' ) unless _seconds_ok($x);
      $v{$k} = 0 + $x;
    }
    else {   # deadline
      $no->( 'variant.deadline' => 'seconds, a number above 0 and at most 86400' )
        unless !ref $x && $x =~ /\A[0-9]+(?:\.[0-9]+)?\z/ && $x > 0 && $x <= 86400;
      $v{$k} = 0 + $x;
    }
  }
  if ( $v{omit} ) {
    $no->( 'variant.omit' => 'omits '.$_.' and variant.'.$_.' sets it; name one of them' )
      for grep { exists $v{$_} } @{ $v{omit} };
  }
  return \%v unless defined $engine;
  my $name  = ref $engine;
  my $model = $engine->can('chat_model') ? eval { $engine->chat_model } : undef;
  my $of    = 'the engine '.$name.( defined $model ? ' (model '.$model.')' : '' );
  my $takes = sub { !$engine->can('supports') || $engine->supports( $_[0] ) };
  $no->( 'variant.temperature' => $of.' takes no temperature; Langertha would drop it' )
    if exists $v{temperature} && !$takes->('temperature');
  $no->( 'variant.reasoning_effort' => $of.' takes no reasoning_effort; Langertha would drop it' )
    if exists $v{reasoning_effort} && !$takes->('reasoning_effort');
  $no->( 'variant.enable_thinking' => $of.' speaks no OpenAI-compatible wire, so chat_template_kwargs has no place' )
    if exists $v{enable_thinking} && !( $engine->can('does') && $engine->does('Langertha::Role::OpenAICompatible') );
  # a real target's window is the server's; only the mock emulates one (k80)
  $no->( 'variant.context_window' => $of.' is no mock target; a real target\'s context window is its server\'s' )
    if exists $v{context_window} && !$engine->isa('Langertha::Engine::Virtual');
  $no->( 'variant.deadline' => $of.' runs on no event loop (IO::Async and Net::Async::HTTP), so a deadline cannot cut a request' )
    if exists $v{deadline} && !( $engine->can('async_loop') && $engine->async_loop );
  # an engine's own temperature would go out in place of the provider default (k94)
  $no->( 'variant.omit' => $of.' has its own temperature ('.$engine->temperature
      .'); without a request temperature it would send that, not the provider default' )
    if $v{omit} && grep( { $_ eq 'temperature' } @{ $v{omit} } )
      && $engine->can('has_temperature') && $engine->has_temperature;
  return \%v;
}

=method check_variant

  my $settings = Langertha::Holmgang::Target->check_variant( \%settings );
  my $settings = Langertha::Holmgang::Target->check_variant( \%settings, $engine );

Checks the settings of a variant and returns them normalised. A variant names
only these, each checked:

=over

=item * C<enable_thinking> -- C<on>/C<off>, C<true>/C<false>, C<1>/C<0> or a
JSON boolean; normalised to a JSON boolean. Goes out as
C<< chat_template_kwargs => { enable_thinking => ... } >> (Qwen, Nemotron,
Gemma under llama.cpp, vLLM, SGLang).

=item * C<reasoning_effort> -- one of Langertha's values C<none minimal low
medium high xhigh max>.

=item * C<max_tokens> -- a whole number from 1 to 9999999; beats the case's.

=item * C<temperature> -- a number from 0 to 2; beats the case's.

=item * C<deadline> -- seconds per turn, above 0 and at most 86400
(L</deadline>).

=item * C<retries> -- how often a turn that failed for a passing reason is
asked again, a whole number from 0 to 1000000 or C<endless> (L</retries>;
without it 2).

=item * C<retry_delay>, C<retry_delay_max> -- seconds, 0 to 86400: the first
pause and the longest one (L</retry_delay>, L</retry_delay_max>; without them
10 and 300).

=item * C<context_window> -- tokens, a whole number from 1 to 9999999: the
context window of a B<mock> target. It is no request option: whoever builds
the engine for the variant builds the window into it
(L<Langertha::Holmgang::Runner/mock_engine>, which L<Langertha::Holmgang::Batch>
hands the variant's settings), and L</for_variant> leaves it out of
L</variant>.

=item * C<omit> -- a list of controls Holmgang must not send for this target,
only C<temperature> today; normalised to the sorted
list without duplicates, an empty list names nothing. The case's temperature
then stays off the wire and the provider's default applies. Refused together
with a C<temperature> of the same variant. L</for_variant> puts it into
L</omit>, never into L</variant>.

=back

An empty value names nothing and is left out. With an C<$engine> the settings
are also checked against it: C<temperature> and C<reasoning_effort> only where
it C<supports> them (Langertha would drop them with a warning, and the report
would name a setting that never went out), C<enable_thinking> only on an
engine with L<Langertha::Role::OpenAICompatible>, C<deadline> only on an
engine with an event loop, C<context_window> only on a
L<Langertha::Engine::Virtual> (the mock; a real target's window is its
server's), C<< omit => ['temperature'] >> only on an engine without a
temperature of its own (C<has_temperature>: that value would go out instead of
the provider default). Throws a L<Langertha::Holmgang::Error> on the field
C<variant.E<lt>keyE<gt>>.

=cut

sub for_variant {
  my ( $self, %arg ) = @_;
  my $engine = $arg{engine};
  croak __PACKAGE__.'->for_variant: engine must be a Langertha engine with chat_f'
    unless blessed $engine && $engine->can('chat_f');
  my $s = $self->check_variant( $arg{settings} // {}, $engine );
  my %opts = map { exists $s->{$_} ? ( $_ => $s->{$_} ) : () } qw( reasoning_effort max_tokens temperature );
  $opts{chat_template_kwargs} = { enable_thinking => $s->{enable_thinking} } if exists $s->{enable_thinking};
  return ( ref $self || $self )->new(
    engine  => $engine,
    variant => \%opts,
    ( exists $s->{omit} ? ( omit => $s->{omit} ) : () ),
    ( exists $s->{deadline} ? ( deadline => $s->{deadline} ) : () ),
    ( map { exists $s->{$_} ? ( $_ => $s->{$_} ) : () } qw( retries retry_delay retry_delay_max ) ),
  );
}

=method for_variant

  my $target = Langertha::Holmgang::Target->for_variant(
    engine   => $engine,
    settings => { enable_thinking => 'off', max_tokens => 4000, deadline => 1800 },
  );

A target for one variant: the settings checked against the engine
(L</check_variant>) and turned into L</variant> (the C<chat_f> options),
L</omit>, L</deadline>, L</retries>, L</retry_delay> and L</retry_delay_max>.

=cut

# How much of an error body Langertha keeps in its croak while a turn runs.
# Its default ($Langertha::Role::HTTP::error_body_max_length, 500 characters)
# can cut a signature off a long body (a provider error with a long preamble).
sub error_body_max_length { 65536 }

=method error_body_max_length

  Langertha::Holmgang::Target->error_body_max_length;   # 65536

How many characters of a failed response's body the error text keeps, at
least. Langertha cuts the body in its error text at
C<$Langertha::Role::HTTP::error_body_max_length> (500). Two ways keep more:

=over

=item * From Langertha 0.507 on a failure is a L<Langertha::Error> that
keeps the whole body (L<Langertha::Error/body>). L</chat_turn_f> puts it back
into the text in place of the cut one, up to this many characters, and
looks for the signatures (L</classify_error>, L</retryable>) in the whole
body. This holds on every transport, a real event loop included, where
Langertha builds its text after the call has returned.

=item * Around the call L</chat_turn_f> raises Langertha's limit to this
value with C<local> (a higher value already set stays). That covers the
synchronous transports -- L<Langertha::Engine::Virtual> and the LWP fallback
without C<Net::Async::HTTP>, where the request and its text happen inside the
call -- also for a Langertha without L<Langertha::Error>, which then hands
over text only. With a real event loop and such a Langertha the body stays
cut at 500 characters; signatures in that part are still found.

=back

=cut

#### Signatures

# A target that cannot take an image (k27): llama.cpp without an mmproj
# ("image input is not supported - hint: ... provide the mmproj"), vLLM
# ("... is not a multimodal model").
my $NO_VISION_RE = qr{
    image \s+ input \s+ is \s+ not \s+ supported
  | not \s+ a \s+ multimodal \s+ model
}xi;

# The request exceeds the context window: the phrasings of OpenAI, vLLM,
# llama.cpp, SGLang, TGI, LiteLLM, Ollama, Anthropic, and the generic
# "context window" one.
my $CONTEXT_RE = qr{
    context_length_exceeded | exceed_context_size | ContextWindowExceeded
  | maximum \s+ context \s+ length | maximum \s+ model \s+ length | max_model_len
  | exceeds? \s+ the \s+ (?:available \s+)? context \s+ (?:size|length|window)
  | longer \s+ than \s+ the \s+ model'?s? \s+ context \s+ length
  | tokens \s* \+ \s* `?max_new_tokens`? \s+ must \s+ be \s+ <=
  | context \s+ window \s+ (?:exceeded|is \s+ too \s+ small)
  | prompt \s+ is \s+ too \s+ long
  | input \s+ token \s+ count \b .*? \b exceeds \s+ the \s+ maximum \s+ number \s+ of \s+ tokens
  | max_tokens \s+ must \s+ be \s+ at \s+ least \s+ 1, \s+ got \s+ - \d
  | input \s+ length \s+ (?: \( \d+ (?: \s+ tokens )? \) \s+ )? exceeds \s+ the \s+ maximum \s+ allowed \s+ length
}xi;

sub classify_error {
  my ( $self, $error ) = @_;
  my $text = $self->_signature_text($error);
  return 'error' unless length $text;
  my $kind = $self->_is_error_object($error) ? $error->kind : '';
  return $kind eq 'no_vision'        || $text =~ $NO_VISION_RE ? 'no_vision'
       : $kind eq 'context_exceeded' || $text =~ $CONTEXT_RE   ? 'context_exceeded'
       :                                                         'error';
}

=method classify_error

  $target->classify_error($failure);   # 'no_vision' | 'context_exceeded' | 'error'

The class of a failed turn from its failure (also callable on the class): a
L<Langertha::Error> (Langertha 0.507 and up) or an error text. Only ever asked
for a turn that failed: a response that merely mentions one of the phrases is
a response, never one of these classes.

The signatures are looked for in the whole failure: its text and, from an
error object, the whole response body, which Langertha's text cuts at 500
characters under a real event loop (L</error_body_max_length>). The
L<Langertha::Error/kind> an error object names is taken as well: C<no_vision>
and C<context_exceeded> there count like a signature in the text (Langertha
reads them off provider codes the text may not spell out, such as Mistral's
C<3059>). A text alone is classified by the signatures alone.

The first that matches wins, in the order of ADR 0006:

=over

=item * C<no_vision> -- llama.cpp without a projector ("image input is not
supported ... mmproj"), vLLM ("is not a multimodal model").

=item * C<context_exceeded> -- OpenAI (C<context_length_exceeded>), vLLM
("maximum context length", "longer than the maximum model length",
C<max_model_len>, and "max_tokens must be at least 1, got -N" for a prompt
that leaves no room to answer), llama.cpp (C<exceed_context_size_error>,
"exceeds the available context size"), SGLang ("longer than the model's
context length", "Input length (N tokens) exceeds the maximum allowed
length"), TGI ("C<inputs> tokens + C<max_new_tokens> must be <= N"), LiteLLM
(C<ContextWindowExceededError>), Ollama ("input length exceeds the context
length"), Anthropic ("prompt is too long"), Gemini ("The input token count
(N) exceeds the maximum number of tokens allowed"), and "context window
exceeded" / "is too small".

=item * C<error> -- everything else, an empty text included: a 500 without a
hint, a timeout, a refused connection, a croak before the request.

=back

=cut

# A failure as Langertha 0.507 and up hands it over; an older Langertha, an
# engine of its own and the target's own deadline hand over text.
sub _is_error_object {
  my ( $self, $error ) = @_;
  return blessed $error && $error->isa('Langertha::Error') ? 1 : 0;
}

# The text of a failure, without trailing whitespace; from an error object
# with the body Langertha cut put back (_uncut_text, k113).
sub _error_text {
  my ( $self, $error ) = @_;
  return '' unless defined $error;
  my $text = $self->_is_error_object($error) ? $self->_uncut_text($error) // "$error" : "$error";
  $text =~ s/\s+\z//;
  return $text;
}

# Langertha's text of an error object with the cut body replaced by the
# whole one, kept up to error_body_max_length: Langertha builds its text
# "<engine> request failed: <status> - <body>..." with the body
# whitespace-collapsed and cut at $Langertha::Role::HTTP::error_body_max_length,
# under a real event loop after chat_turn_f's local has ended; the object
# keeps the body whole. undef when the text shows no cut body.
sub _uncut_text {
  my ( $self, $error ) = @_;
  my ( $message, $body ) = ( $error->message, $error->body );
  return undef unless defined $message && defined $body && $message =~ /\.\.\.\z/;
  # the body as Langertha shows it
  $body =~ s/\s+/ /g;
  $body =~ s/\A\s+//;
  $body =~ s/\s+\z//;
  my $head = substr( $message, 0, -3 );
  for ( my $at = index( $head, ' - ' ); $at >= 0; $at = index( $head, ' - ', $at + 1 ) ) {
    my $shown = substr( $head, $at + 3 );
    next unless length $shown < length $body && substr( $body, 0, length $shown ) eq $shown;
    my $max = $self->error_body_max_length;
    return substr( $head, 0, $at + 3 ).( length $body > $max ? substr( $body, 0, $max ).'...' : $body ).$error->location;
  }
  return undef;
}

# What the signatures are looked for in: the text of the failure and, from
# an error object, its whole body.
sub _signature_text {
  my ( $self, $error ) = @_;
  my $text = $self->_error_text($error);
  if ( $self->_is_error_object($error) ) {
    my $body = $error->body;
    $text .= "\n".$body if defined $body && length $body;
  }
  return $text;
}

#### Scrubbing

# Query parameters and header/JSON fields whose value is a credential.
my $SECRET_PARAM = qr{ (?: api[_-]?key | key | access[_-]?token | token | auth | secret | password | passwd | sig | signature ) }xi;
my $AUTH_SCHEME  = qr{ (?: Bearer | Basic | Token | Digest ) \s+ }xi;
# What ends a value in a header, a query or a JSON string.
my $VALUE = qr{ [^\s"',;&#]+ }x;
# A path segment: anything but whitespace, a slash and the usual delimiters.
my $SEG = qr{ [^\s/\\"'<>:,;()\[\]{}]+ }x;

# A die or warn location: " at FILE line N", with the line of the last read
# handle (", <FH> line N" or "chunk N") when Perl adds one; FILE is $1. The one
# rule of the dist (k42): World builds its Perl-error line from it, World cuts a
# trailing one with it (k44), the CLI
# cuts relayed errors and warnings with _strip_location (k41).
our $LOCATION = qr/ at (\S+) line \d+(?:, <[^>]*> (?:line|chunk) \d+)?/;

# die and Carp locations anywhere, the closing dot optional ("called at" lines have none)
sub _strip_location { my ( $class, $text ) = @_; return $text =~ s/$LOCATION\.?//gr }

sub scrub {
  my ( $self, $text ) = @_;
  return $text unless defined $text;
  # the engine's own key, of whatever shape
  if ( ref $self ) {
    my $engine = $self->engine;
    my $key = $engine->can('api_key') ? eval { $engine->api_key } : undef;
    $text =~ s/\Q$key\E/***/g if defined $key && !ref $key && length $key >= 4;
  }
  $text = $self->_strip_location($text);
  # credentials in URLs: userinfo and secret query parameters
  $text =~ s{ ( \b [a-z][a-z0-9+.-]* :// ) [^/\s\@"']+ \@ }{$1***\@}gxi;
  $text =~ s{ ( [?&;] $SECRET_PARAM = ) $VALUE }{$1***}gx;
  # credentials in headers and JSON fields
  $text =~ s{ \b ( Authorization ["']? \s* [:=] \s* ["']? $AUTH_SCHEME? ) $VALUE }{$1***}gxi;
  $text =~ s{ \b ( Bearer \s+ ) (?!\*\*\*) $VALUE }{$1***}gxi;
  $text =~ s{ \b ( (?: x- (?: goog- )? )? api[_-]?key ["']? \s* [:=] \s* ["']? ) $VALUE }{$1***}gxi;
  # key shapes of the common providers
  $text =~ s{ \b (?: sk | pplx | gsk | xai | hf ) [-_] [A-Za-z0-9_-]{16,} }{***}gx;
  $text =~ s{ \b AIza [0-9A-Za-z_-]{30,} }{***}gx;
  # absolute host paths: Unix (two segments at least, not inside a URL), home, Windows
  $text =~ s{ (?<! [\w.:/~\\\@-] ) (?: ~ | [A-Za-z]: )? [/\\] (?: $SEG [/\\] )+ $SEG }{<path>}gx;
  return $text;
}

=method scrub

  my $clean = $target->scrub($text);    # also callable on the class, without the key

The text of a failed turn with what must not leave the run removed (ADR
0006: "error texts pass the engine's scrubbing first" -- Langertha has no
scrubber of its own, so the target does it). L</chat_turn_f> scrubs its C<error>; the
class of the failure is read off the raw text before. What goes:

=over

=item * the engine's own C<api_key> (4 characters and up), wherever it stands
-- C<***>; only on an object, the class knows no key;

=item * die and Carp locations (C<at FILE line N.>, C<called at ...>, with
C<< , <FH> line N >> when Perl adds it), dropped;

=item * URL credentials: the userinfo (C<https://***@host/...>) and the value
of a query parameter named C<key>, C<api_key>, C<access_token>, C<token>,
C<auth>, C<secret>, C<password>, C<sig>, C<signature> -- C<***>, the rest of
the URL stays;

=item * header and JSON field values: C<Authorization> (after its scheme),
C<Bearer> tokens, C<x-api-key>, C<x-goog-api-key>, C<api_key>/C<api-key> --
C<***>;

=item * key shapes of the common providers (C<sk->, C<pplx->, C<gsk_>,
C<xai->, C<hf_> with 16 characters and up, C<AIza...>) -- C<***>;

=item * absolute host paths (C</a/b>, C<~/a>, C<C:\a\b>; not the path of a
URL, not a single segment) -- C<< <path> >>.

=back

The status line, the provider's reason and the URL's host and path stay
readable. This is a net for what Langertha's error text can carry, not a
proof: a credential the engine does not hold and that has none of these
shapes passes.

=cut

#### Vision (k27)

# The input tokens an image must add at least before the sight test counts it
# as seen (k27: "Mindestkosten des Bildes, ~200").
sub sight_test_min_tokens { 200 }

=method sight_test_min_tokens

  Langertha::Holmgang::Target->sight_test_min_tokens;   # 200

How many input tokens the sight test image (L</sight_test_image>) must add to
a request before L</vision_check_f> counts it as seen. Common vision models
spend 256 (Gemma 3, InternVL) to over 1000 (Pixtral) on a 512 by 512 image;
a template that drops the image adds next to nothing.

=cut

my $SIGHT_PNG;

sub sight_test_image {
  return $SIGHT_PNG //= do {
    my ( $w, $h ) = ( 512, 512 );
    # 8-bit grey, a checkerboard of 64-pixel squares; filter byte 0 per row
    my $raw = join '', map {
      my $y = $_;
      "\0".join '', map { ( int( $_ / 64 ) + int( $y / 64 ) ) % 2 ? "\xFF" : "\x40" } 0 .. $w - 1;
    } 0 .. $h - 1;
    my $chunk = sub {
      my ( $type, $data ) = @_;
      return pack( 'N', length $data ).$type.$data.pack( 'N', Compress::Zlib::crc32( $type.$data ) );
    };
    "\x89PNG\r\n\x1a\n"
      .$chunk->( 'IHDR', pack( 'NNCCCCC', $w, $h, 8, 0, 0, 0, 0 ) )
      .$chunk->( 'IDAT', Compress::Zlib::compress( $raw, 9 ) )
      .$chunk->( 'IEND', '' );
  };
}

=method sight_test_image

  my $png = Langertha::Holmgang::Target->sight_test_image;   # bytes

The image of the sight test: a 512 by 512 grey PNG with a checkerboard,
built in memory, the same bytes on every call.

=cut

my $SIGHT_TEXT = 'This is a connection check. Reply with the single word OK.';

async sub vision_check_f {
  my ( $self ) = @_;
  my $engine = $self->engine;
  my $name   = ref $engine;
  # 1. the wire: an engine without the role has no image part Langertha vouches for
  return { no_vision => 'the engine '.$name.' takes no image (no Langertha::Role::ImageInput)', check => 'wire' }
    unless $engine->can('does') && $engine->does('Langertha::Role::ImageInput');

  # 2. what the server says about its model, where Langertha can ask (llama.cpp
  # /props, Ollama, LM Studio, OpenRouter ...); elsewhere this asks nothing
  my $learned = $engine->can('probe_model_capabilities_f')
    ? await( $engine->probe_model_capabilities_f->else( sub { Future->done( {} ) } ) )
    : {};
  my $model = $engine->can('chat_model') ? eval { $engine->chat_model } : undef;
  my $fact  = defined $model && ref $learned eq 'HASH' && ref $learned->{$model} eq 'HASH'
    ? $learned->{$model}{image_input} : undef;
  return { no_vision => 'the server\'s model metadata says the model '.$model.' takes no image', check => 'probe' }
    if defined $fact && !$fact;

  # 3. the sight test: the same short request without and with an image; a
  # template that drops the image leaves the input tokens where they were
  my %controls = ( max_tokens => 16 );
  my $plain = await $self->chat_turn_f( messages => [ { role => 'user', content => $SIGHT_TEXT } ], %controls );
  my $image = Langertha::Content::Image->from_data( $self->sight_test_image, media_type => 'image/png' );
  my $seen  = await $self->chat_turn_f( messages => [ { role => 'user', content => [ { type => 'text', text => $SIGHT_TEXT }, $image ] } ], %controls );
  if ( defined $seen->{error_class} && $seen->{error_class} eq 'no_vision' ) {
    return { no_vision => 'the target refused the image: '.$seen->{error}, check => 'sight_test' };
  }
  for my $t ( $plain, $seen ) {
    return { no_vision => undef, check => 'sight_test', note => 'sight test failed: '.$t->{error} }
      if defined $t->{error_class};
  }
  my ( $without, $with ) = map {
    my $r = $_->{response};
    $r && $r->has_usage ? $r->usage->input_tokens : undef;
  } $plain, $seen;
  return { no_vision => undef, check => 'sight_test', note => 'sight test unmeasured: the target reports no input tokens' }
    unless defined $without && defined $with;
  my $added = $with - $without;
  my $min   = $self->sight_test_min_tokens;
  return { no_vision => 'sight test: the image added '.$added.' input tokens, at least '.$min
      .' expected -- the target drops the image', check => 'sight_test', added_tokens => $added }
    if $added < $min;
  return { no_vision => undef, check => 'sight_test', added_tokens => $added };
}

=method vision_check_f

  my $check = await $target->vision_check_f;
  # { no_vision => undef | $reason, check => 'wire' | 'probe' | 'sight_test',
  #   added_tokens => n, note => $text }

The pre-check of a target for a suite whose cases carry images (k27, ADR
0006): can the target see an image? A pre-check, never a graded case. In
this order, the first that decides wins:

=over

=item 1. B<The wire.> An engine that does not compose
L<Langertha::Role::ImageInput> has no image part Langertha vouches for:
C<no_vision>. (L<Langertha::Engine::Virtual> is one; the runner's
L<Langertha::Holmgang::Runner/mock_engine> claims it for a case with images.)

=item 2. B<The server's model metadata.>
L<Langertha::Role::Capabilities/probe_model_capabilities_f> asks the
providers Langertha can ask (llama.cpp C</props>, Ollama, LM Studio,
OpenRouter, Mistral, TSystems; on every other engine it asks nothing). When it
learned C<< image_input => 0 >> for the engine's C<chat_model>: C<no_vision>. A failing probe decides nothing. A static "no claim" (vLLM,
llama.cpp before the probe, gateways) decides nothing either -- the model
behind them is unknown to the client.

=item 3. B<The sight test.> Two short requests through L</chat_turn_f> (the
variant applies): a text, then the same text with
L</sight_test_image>. If the second fails with a C<no_vision> signature
(L</classify_error>): C<no_vision>. If the image added fewer input tokens than
L</sight_test_min_tokens>, the chat template dropped it without a word:
C<no_vision>. A failed request or a target without token usage decides
nothing (C<note> says why); the cases then run and show what they get.

=back

The Future is always done. C<no_vision> is C<undef> when the target may see
the image, else the reason, which the runner gives every case with images of
the suite as its error (L<Langertha::Holmgang::Runner/run_case_f>, option
C<no_vision>).

=cut

#### The turn

# A failure that may pass: a server or proxy that is busy, overloaded, failed
# or timed out upstream (408 timeout, 429, Groq's 498 capacity, 500, 502, 503,
# 504, Anthropic's 529 overloaded), a dropped connection.
my %RETRY_STATUS = map { $_ => 1 } qw( 408 429 498 500 502 503 504 529 );
my $RETRY_STATUS_RE = qr{
  request \s+ failed: \s+ (?: 408 | 429 | 498 | 500 | 502 | 503 | 504 | 529 ) \b
  (?! \s+ read \s+ timeout )     # LWP's own 500 for the engine's timeout
}xi;
my $RETRY_CONNECTION_RE = qr{
    Connection \s+ (?: refused | reset | closed )
  | Server \s+ closed \s+ connection
  | Can't \s+ connect
}xi;
# Never one that names a broken GPU ...
my $BROKEN_RE = qr{ cuda | out \s+ of \s+ memory | device \s+ lost | hipError | rocm \s+ error }xi;
# ... or a 429 that keeps failing until someone pays: a used-up quota, credit
# or spend cap (OpenAI, Anthropic).
my $QUOTA_RE = qr{ \b (?: insufficient_quota | billing_hard_limit_reached | credit_balance_exhausted | enforced_spend_limit_reached ) \b }x;

sub retryable {
  my ( $self, $error ) = @_;
  my $text = $self->_signature_text($error);
  return 0 unless length $text;
  return 0 if $text =~ $BROKEN_RE || $text =~ $QUOTA_RE;
  if ( $self->_is_error_object($error) ) {
    # Langertha's hint, where it names the kind: a failure it is sure will
    # not pass (a used-up quota, the provider's own "do not retry")
    my $kind = $error->kind;
    return 0 if !$error->is_retryable && $kind ne 'unknown' && $kind ne 'transport';
    # no answer at all: only a refused or dropped connection
    return $text =~ $RETRY_CONNECTION_RE ? 1 : 0 if $kind eq 'transport';
    # an answer: its status decides (for a failure inside a 200 body or an
    # open stream the status the provider names there)
    my $status = $error->classification_status;
    return $RETRY_STATUS{$status} ? 1 : 0 if defined $status;
  }
  return $text =~ $RETRY_STATUS_RE || $text =~ $RETRY_CONNECTION_RE ? 1 : 0;
}

=method retryable

  $target->retryable($failure);   # 1 or 0, also callable on the class

Whether a failed turn may pass when asked again (L</retries>). C<$failure> is
a L<Langertha::Error> (Langertha 0.507 and up) or an error text; the text is
looked at as in L</classify_error>, with the whole body of an error object.

Asked again: a status 408, 429, 498 (Groq's capacity), 500, 502, 503, 504 or
529 (Anthropic's overloaded), and a refused, reset or closed connection. For
an error object with a status (L<Langertha::Error/classification_status>: the
HTTP status, or the one the provider names inside a C<200> body or a stream)
that status alone decides; for one of kind C<transport> (no answer at all)
only the connection does; a text is read for C<request failed: E<lt>statusE<gt>>
and the connection.

Never asked again:

=over

=item * a text that names a broken GPU (C<CUDA>, C<CudaFailed>, C<out of
memory>, C<device lost>, C<hipError>, C<ROCm error>): asking a sick machine
again only keeps it busy;

=item * a used-up quota, credit or spend cap (C<insufficient_quota>,
C<billing_hard_limit_reached>, C<credit_balance_exhausted>,
C<enforced_spend_limit_reached>), whatever its status: such a 429 keeps
failing until someone pays;

=item * an error object whose L<Langertha::Error/kind> is named (not
C<unknown>, not C<transport>) and whose L<Langertha::Error/is_retryable> is
false: Langertha read a used-up quota off the provider's code, or the
provider said not to retry (C<x-should-retry: false>). Langertha's hints only
ever stop a repeat here, they never start one;

=item * the variant's own deadline (C<timeout: deadline>), a timeout of the
engine's own (LWP's C<500 read timeout> included) and every other status.

=back

=cut

sub chat_turn_f {
  my ( $self, %opts ) = @_;
  return $self->_attempt_f( 0, %opts );
}

sub _attempt_f {
  my ( $self, $n, %opts ) = @_;
  return $self->_one_turn_f(%opts)->then( sub {
    my ( $turn, $failure ) = @_;
    my $more = $self->retries eq 'endless' || $n < $self->retries;
    if ( defined $turn->{error_class} && $turn->{error_class} eq 'error' && $more && $self->retryable($failure) ) {
      my ( $base, $cap ) = ( $self->retry_delay, $self->retry_delay_max );
      $cap = $base if $cap < $base;
      my $wait = $n >= 30 ? $cap : $base * 2**$n;
      $wait = $cap if $wait > $cap;
      my $loop = $self->engine->can('async_loop') ? $self->engine->async_loop : undef;
      my $pause = $loop && $wait > 0 ? $loop->delay_future( after => $wait ) : Future->done;
      return $pause->then( sub { $self->_attempt_f( $n + 1, %opts ) } );
    }
    $turn->{retries} = $n;
    return Future->done($turn);
  } );
}

sub _one_turn_f {
  my ( $self, %opts ) = @_;
  my $f;
  {
    my $max = $self->error_body_max_length;
    local $Langertha::Role::HTTP::error_body_max_length =
      $Langertha::Role::HTTP::error_body_max_length > $max ? $Langertha::Role::HTTP::error_body_max_length : $max;
    # the variant wins over the turn; what the target omits goes last (k94)
    my %all = ( %opts, %{ $self->variant } );
    delete @all{ @{ $self->omit } };
    $f = eval { $self->engine->chat_f(%all) };
    $f = Future->fail( $@ || ref( $self->engine ).'->chat_f returned no Future' )
      unless blessed $f && $f->isa('Future');
  }
  # the variant's deadline: the request races a timer on the engine's loop
  if ( $self->has_deadline && !$f->is_ready ) {
    my $loop = $self->engine->can('async_loop') ? $self->engine->async_loop : undef;
    if ( $loop ) {
      my $d = $self->deadline;
      $f = Future->wait_any( $f, $loop->delay_future( after => $d )->then_fail( 'timeout: deadline ('.$d.' s)' ) );
    }
  }
  return $f->then(
    sub {
      my ( $response ) = @_;
      return Future->done( { response => $response, error => undef, error_class => undef } );
    },
    sub {
      my ( $failure ) = @_;
      # classified on the raw failure, scrubbed before it leaves (k38)
      my $class = $self->classify_error($failure);
      return Future->done( { response => undef, error => $self->scrub( $self->_error_text($failure) ), error_class => $class }, $failure );
    },
  );
}

=method chat_turn_f

  my $turn = await $target->chat_turn_f(
    messages => \@messages,      # system prompt included as the runner builds it
    tools    => \@tools,         # the suite's tool schemas
    %controls,                   # temperature, max_tokens, seed, ...
  );

One model turn: the options go to the engine's C<chat_f> unchanged, with the
L</variant> settings added on top and the L</omit> controls taken out. Returns a L<Future> that is always
B<done> -- a failed request is a result, not a failed Future -- with a
HashRef:

=over

=item * C<response> -- the L<Langertha::Response> of a turn that succeeded,
C<undef> otherwise. Usage, finish reason, tool calls and timing are read from
it.

=item * C<error> -- the error text of a failed turn (Langertha's croak,
without the trailing whitespace, with the whole body of a
L<Langertha::Error> up to L</error_body_max_length>, through L</scrub>),
C<undef> otherwise.

=item * C<error_class> -- C<undef> for a turn that succeeded, else
C<no_vision>, C<context_exceeded> or C<error> (L</classify_error>, on the
failure itself: the L<Langertha::Error> or the text); the runner ends the
case with that status.

=item * C<retries> -- how often the turn was asked again (L</retries>), C<0>
when the first attempt stood. C<response> or C<error> are those of the last
attempt.

=back

With a L</deadline>, a request still running after that many seconds is
cancelled and the turn fails with C<timeout: deadline (N s)> (class
C<error>); the deadline holds for each attempt, and such a turn is not asked
again.

Anything C<chat_f> throws or fails with counts as a failed turn, including
a croak before the request (a capability exclusion, a malformed tool). What
the model may see is the caller's business: the target strips nothing, so
the runner hands it messages and tools without state, rules or C<untrusted>
marks. The error body is kept up to L</error_body_max_length> characters (see
there for a Langertha without L<Langertha::Error> under a real event loop).

=cut

__PACKAGE__->meta->make_immutable;

1;
