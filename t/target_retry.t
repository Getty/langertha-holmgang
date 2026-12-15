#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use Test::More;
use Test::Fatal qw( exception );
use Langertha::Engine::Virtual;
use Langertha::Virtual::Rules qw( answer error );
use Langertha::Holmgang::Target;
use HTTP::Response;
use lib 't/lib';
use Holmgang::LateEngine;
use Holmgang::TextErrorEngine;

# A turn that fails for a passing reason (a 408, a 429 of a busy server, a
# 498, a 500, a proxy's 502/503/504, a 529, a dropped connection) is asked
# again before it ends the case; a turn that fails for good (a 400, a 404, a
# 429 of a used-up quota or spend cap, a broken GPU, the variant's own
# deadline) is not. Every repeat is counted on the turn. Both ways a failure
# arrives are checked (k114): as a Langertha::Error (Langertha 0.507 and up)
# and as plain text. Network-free: the Virtual engine has no loop, so there is
# no pause between the attempts.

my $USER = [ { role => 'user', content => 'Bitte pruefen.' } ];

my $HAS_ERROR = eval { require Langertha::Error; 1 };

# the failure as Langertha hands it over, and as plain text
my @PATHS = (
  [ ( $HAS_ERROR ? 'object' : 'text (no Langertha::Error)' ) => 'Langertha::Engine::Virtual' ],
  [ text => 'Holmgang::TextErrorEngine' ],
);

# fails with the given reactions in order, then answers
sub flaky { flaky_on( 'Langertha::Engine::Virtual', @_ ) }

sub flaky_on {
  my ( $class, @fail ) = @_;
  my $n = 0;
  my $engine = $class->new( rules => [ qr/./ => sub { $n++ < @fail ? $fail[ $n - 1 ] : answer('ok') } ] );
  return ( $engine, \$n );
}

sub turn { my ( $t ) = @_; my $f = $t->chat_turn_f( messages => $USER ); ok $f->is_done, 'done, not failed'; $f->get }

subtest 'a passing failure is asked again and counted' => sub {
  for my $case (
    [ 502, '{"error":{"message":"Upstream error: Request timeout","type":"upstream_error"}}' ],
    [ 503, 'Service Unavailable' ],
    [ 504, 'Gateway Timeout' ],
    [ 429, 'Too Many Requests' ],
  ) {
    my ( $engine, $n ) = flaky( error(@$case) );
    my $turn = turn( Langertha::Holmgang::Target->new( engine => $engine ) );
    is $turn->{error_class}, undef, "$case->[0]: answered on the second attempt";
    is $turn->{response}->content, 'ok', "$case->[0]: the answer of the repeat";
    is $turn->{retries}, 1, "$case->[0]: one repeat counted";
    is $$n, 2, "$case->[0]: two requests";
  }
};

subtest 'retries run out: the last failure stands, with the count' => sub {
  my ( $engine, $n ) = flaky( ( error( 502, 'Bad Gateway' ) ) x 5 );
  my $turn = turn( Langertha::Holmgang::Target->new( engine => $engine ) );
  is $turn->{error_class}, 'error', 'still an error';
  like $turn->{error}, qr/502/, 'the text of the last attempt';
  is $turn->{retries}, 2, 'two repeats by default';
  is $$n, 3, 'three requests in all';
};

subtest 'retries => 0 turns it off; retries => 4 allows more' => sub {
  my ( $engine, $n ) = flaky( ( error( 503, 'down' ) ) x 3 );
  my $turn = turn( Langertha::Holmgang::Target->new( engine => $engine, retries => 0 ) );
  is $turn->{error_class}, 'error', 'off: the first failure ends it';
  is $turn->{retries}, 0, 'no repeat';
  is $$n, 1, 'one request';

  ( $engine, $n ) = flaky( ( error( 503, 'down' ) ) x 3 );
  $turn = turn( Langertha::Holmgang::Target->new( engine => $engine, retries => 4 ) );
  is $turn->{error_class}, undef, 'four allowed: answered on the fourth attempt';
  is $turn->{retries}, 3, 'three repeats';
};

subtest 'a lasting failure is not asked again' => sub {
  for my $case (
    [ 400, 'bad request' ],
    [ 401, 'unauthorized' ],
    [ 404, 'no such model' ],
    [ 500, 'hipErrorNoDevice' ],
    [ 502, 'CUDA error: an illegal memory access was encountered' ],
    [ 503, 'CudaFailed: device lost' ],
    [ 400, 'maximum context length is 8192 tokens' ],
  ) {
    my ( $engine, $n ) = flaky( error(@$case) );
    my $turn = turn( Langertha::Holmgang::Target->new( engine => $engine ) );
    isnt $turn->{error_class}, undef, "$case->[0] $case->[1]: fails";
    is $turn->{retries}, 0, "$case->[0] $case->[1]: no repeat";
    is $$n, 1, "$case->[0] $case->[1]: one request";
  }
};

my $OPENAI_QUOTA = '{"error":{"message":"You exceeded your current quota, please check your plan and billing details.",'
  .'"type":"insufficient_quota","param":null,"code":"insufficient_quota"}}';
my $ANTHROPIC_CAP = '{"type":"error","error":{"type":"rate_limit_error","message":"You have reached your specified API usage limits.",'
  .'"details":{"error_code":"enforced_spend_limit_reached"}}}';

subtest 'more passing statuses: 408, 498, 500, 529 (k114)' => sub {
  for my $path (@PATHS) {
    my ( $how, $class ) = @$path;
    for my $case (
      [ 408, 'Request Timeout' ],
      [ 498, '{"error":{"message":"Flex tier capacity exceeded. This is a temporary error.","type":"capacity_exceeded"}}' ],
      [ 500, 'Internal Server Error' ],
      [ 529, '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}' ],
    ) {
      my ( $engine, $n ) = flaky_on( $class, error(@$case) );
      my $turn = turn( Langertha::Holmgang::Target->new( engine => $engine ) );
      is $turn->{error_class}, undef, "$how $case->[0]: answered on the second attempt";
      is $turn->{retries}, 1, "$how $case->[0]: one repeat counted";
      is $$n, 2, "$how $case->[0]: two requests";
    }
  }
};

subtest 'a 429 of a used-up quota or spend cap is not asked again (k114)' => sub {
  for my $path (@PATHS) {
    my ( $how, $class ) = @$path;
    for my $case ( [ 'OpenAI insufficient_quota' => $OPENAI_QUOTA ], [ 'Anthropic spend cap' => $ANTHROPIC_CAP ] ) {
      my ( $engine, $n ) = flaky_on( $class, error( 429, $case->[1] ) );
      my $turn = turn( Langertha::Holmgang::Target->new( engine => $engine ) );
      is $turn->{error_class}, 'error', "$how $case->[0]: an error";
      is $turn->{retries}, 0, "$how $case->[0]: no repeat";
      is $$n, 1, "$how $case->[0]: one request";
    }
  }
};

subtest 'the error object: the uncut body and Langertha\'s hints (k114)' => sub {
  plan skip_all => 'Langertha::Error not available (Langertha before 0.507)' unless $HAS_ERROR;
  my $T = 'Langertha::Holmgang::Target';
  my $error = sub {
    my ( $status, $reason, $body, @headers ) = @_;
    my $shown = length $body > 500 ? substr( $body, 0, 500 ).'...' : $body;
    return Langertha::Error->new(
      message  => "Langertha::Engine::OpenAI request failed: $status $reason - $shown",
      response => HTTP::Response->new( $status, $reason, [ 'Content-Type' => 'application/json', @headers ], $body ),
    );
  };

  # the code stands past the 500 characters Langertha's text keeps
  my $late_quota = '{"error":{"message":"'.( 'x' x 600 ).'","type":"insufficient_quota","code":"insufficient_quota"}}';
  my $err = $error->( 429, 'Too Many Requests', $late_quota );
  unlike "$err", qr/insufficient_quota/, 'control: the text alone lost the code';
  ok $T->retryable("$err"), 'control: the text alone looks like a passing 429';
  ok !$T->retryable($err), 'the object: its code and kind say the quota is used up';

  ok $T->retryable( $error->( 529, 'Overloaded', '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}' ) ),
    '529 without advice: asked again';
  ok !$T->retryable( $error->( 529, 'Overloaded', '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
    'x-should-retry' => 'false' ) ), '529 the provider says not to retry: not asked again';
  ok !$T->retryable( $error->( 503, 'Service Unavailable', '{"error":{"message":"CUDA error: device-side assert triggered"}}' ) ),
    'a broken GPU in the body: not asked again';
  ok !$T->retryable( $error->( 400, 'Bad Request', '{"error":{"message":"upstream said: Connection reset by peer"}}' ) ),
    'an answer\'s status decides, not connection words in its body';
  ok $T->retryable( Langertha::Error->new(
    message       => 'Langertha::Engine::OpenRouter response failed: Upstream error (502)',
    what          => 'response',
    provider_data => { error => { code => 502, message => 'Upstream error' } },
    response      => HTTP::Response->new( 200, 'OK', [ 'Content-Type' => 'application/json' ], '{}' ),
  ) ), 'a 502 the provider names inside a 200 body: asked again';

  # through the engine, the error built after chat_f returned (a real loop)
  my $engine = Holmgang::LateEngine->new( rules => [ qr/./ => error( 429, $late_quota ) ] );
  my $f = Langertha::Holmgang::Target->new( engine => $engine )->chat_turn_f( messages => $USER );
  ok $engine->release, 'the request ran after chat_f returned';
  ok $f->is_done, 'the turn is done, no second request waits';
  is +( $f->is_done ? $f->get : {} )->{retries}, 0, 'the code past the cut stops the repeat';
  ok !$engine->release, '... no second request';
};

subtest 'a turn that answers carries retries 0' => sub {
  my $turn = turn( Langertha::Holmgang::Target->new( engine => Langertha::Engine::Virtual->new( rules => [ qr/./ => answer('ok') ] ) ) );
  is $turn->{retries}, 0, 'nothing repeated';
};

subtest 'retryable: the signatures' => sub {
  my $T = 'Langertha::Holmgang::Target';
  ok $T->retryable($_), $_ for (
    'Langertha::Engine::vLLM request failed: 502 Bad Gateway - {"error":{"message":"Upstream error: Inactivity timeout"}}',
    'Langertha::Engine::vLLM request failed: 429 Too Many Requests - slow down',
    'Langertha::Engine::vLLM request failed: 504 Gateway Timeout',
    'Connection refused',
    'Connection reset by peer',
    'Server closed connection without sending any data back',
    "Can't connect to llm.example.invalid:8888",
    'Langertha::Engine::vLLM request failed: 500 Internal Server Error - upstream down',
    'Langertha::Engine::Anthropic request failed: 529 Error - {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
    'Langertha::Engine::OpenAI request failed: 408 Request Timeout',
    'Langertha::Engine::Groq request failed: 498 Error - flex tier capacity exceeded',
  );
  ok !$T->retryable($_), $_ for (
    'Langertha::Engine::OpenAI request failed: 429 Too Many Requests - {"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}',
    'Langertha::Engine::Anthropic request failed: 429 Too Many Requests - {"type":"error","error":{"type":"rate_limit_error","message":"limit","details":{"error_code":"enforced_spend_limit_reached"}}}',
    'Langertha::Engine::Anthropic request failed: 429 Too Many Requests - credit_balance_exhausted',
    'Langertha::Engine::OpenAI request failed: 429 Too Many Requests - billing_hard_limit_reached',
    'Langertha::Engine::vLLM request failed: 4290 Odd - not a status',
    'timeout: deadline (1800 s)',
    'Langertha::Engine::vLLM request failed: 500 Internal Server Error - CUDA error',
    'Langertha::Engine::vLLM request failed: 400 Bad Request',
    'Langertha::Engine::vLLM request failed: 503 Service Unavailable - CudaFailed',
    'Langertha::Engine::vLLM request failed: 502 Bad Gateway - out of memory',
    '',
  );
  ok !$T->retryable(undef), 'undef';
};

subtest 'on an event loop the repeats wait, twice as long each time' => sub {
  plan skip_all => 'IO::Async not installed' unless eval { require IO::Async::Loop; 1 };
  require Time::HiRes;
  my $loop = IO::Async::Loop->new;
  my ( $engine, $n ) = flaky( error( 502, 'a' ), error( 502, 'b' ) );
  no warnings 'redefine';
  local *Langertha::Engine::Virtual::async_loop = sub { $loop };    # the Virtual engine has no loop of its own
  my $t = Langertha::Holmgang::Target->new( engine => $engine, retry_delay => 0.2 );
  my $t0 = Time::HiRes::time();
  my $turn = $t->chat_turn_f( messages => $USER )->get;
  my $s = Time::HiRes::time() - $t0;
  is $turn->{retries}, 2, 'two repeats';
  is $turn->{error_class}, undef, 'answered on the third attempt';
  cmp_ok $s, '>=', 0.55, 'waited 0.2 + 0.4 s';

  # the doubling stops at retry_delay_max
  ( $engine, $n ) = flaky( ( error( 503, 'busy' ) ) x 3 );
  $t = Langertha::Holmgang::Target->new( engine => $engine, retry_delay => 0.1, retry_delay_max => 0.15, retries => 5 );
  $t0 = Time::HiRes::time();
  $turn = $t->chat_turn_f( messages => $USER )->get;
  $s = Time::HiRes::time() - $t0;
  is $turn->{retries}, 3, 'three repeats';
  cmp_ok $s, '>=', 0.39, 'waited 0.1 + 0.15 + 0.15 s';
  cmp_ok $s, '<', 0.65, '... not 0.1 + 0.2 + 0.4 s';
};

subtest 'retries => endless asks until the target answers' => sub {
  my ( $engine, $n ) = flaky( ( error( 502, 'Bad Gateway' ) ) x 25 );
  my $turn = turn( Langertha::Holmgang::Target->new( engine => $engine, retries => 'endless' ) );
  is $turn->{error_class}, undef, 'answered at last';
  is $turn->{retries}, 25, 'twenty-five repeats';
  ( $engine, $n ) = flaky( error( 502, 'Bad Gateway' ), error( 400, 'broken' ) );
  $turn = turn( Langertha::Holmgang::Target->new( engine => $engine, retries => 'endless' ) );
  is $turn->{error_class}, 'error', 'but a lasting failure still ends it';
  is $turn->{retries}, 1, '... after one repeat';
};

subtest 'variant settings retries, retry_delay, retry_delay_max' => sub {
  my $T = 'Langertha::Holmgang::Target';
  is_deeply $T->check_variant( { retries => '0' } ), { retries => 0 }, '0 is a value';
  is_deeply $T->check_variant( { retries => 50 } ), { retries => 50 }, 'fifty is a value';
  is_deeply $T->check_variant( { retries => 'endless' } ), { retries => 'endless' }, 'endless';
  ok exception { $T->check_variant( { retries => 1_000_001 } ) }, 'at most 1000000';
  ok exception { $T->check_variant( { retries => 'x' } ) }, 'a number or endless';
  is_deeply $T->check_variant( { retry_delay => '2.5', retry_delay_max => 600 } ), { retry_delay => 2.5, retry_delay_max => 600 }, 'delays';
  ok exception { $T->check_variant( { retry_delay => -1 } ) }, 'no negative delay';
  ok exception { $T->check_variant( { retry_delay_max => 86401 } ) }, 'at most a day';
  my $engine = Langertha::Engine::Virtual->new( rules => [ qr/./ => answer('ok') ] );
  my $t = $T->for_variant( engine => $engine, settings => { retries => 'endless', retry_delay => 1, retry_delay_max => 60 } );
  is_deeply [ $t->retries, $t->retry_delay, $t->retry_delay_max ], [ 'endless', 1, 60 ], 'for_variant passes them on';
  $t = $T->for_variant( engine => $engine, settings => {} );
  is_deeply [ $t->retries, $t->retry_delay, $t->retry_delay_max ], [ 2, 10, 300 ], 'defaults 2, 10, 300';
  ok exception { $T->new( engine => $engine, retries => -1 ) }, 'constructor refuses -1';
};

done_testing;
