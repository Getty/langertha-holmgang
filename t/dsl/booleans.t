#!/usr/bin/env perl
# Booleans in a DSL suite take the form the format 2 loader gives them (k81), on an
# invented suite (ADR 0003) written twice -- suite.pl with JSON::PP::true/false and
# suite.yaml with true/false.
# Claims: the DSL stores a JSON::PP::Boolean (any boolean JSON::MaybeXS::is_bool
# knows) as the Perl boolean YAML::XS loads for true/false, wherever it stands -- a
# tool's handler, the state, a rule's expectation, a solution's arguments; the two
# suites have the same structure (suite head, every case's own keys, initial state,
# what the model is sent) and identical mock runs, requests included; the export
# of the DSL suite loads back into the same structure with the same digest and
# still writes true/false. Before k81 the DSL kept the JSON::PP::Boolean object:
# the same in truth, not in structure -- and `equals => JSON::PP::true` did not
# load at all (an object is a reference, refused as an expectation value).
# Network-free: Langertha::Engine::Virtual.
use strict;
use warnings;
use Path::Tiny qw( path );
use Test::More;
use JSON::MaybeXS ();

use Langertha::Holmgang::Loader;
use Langertha::Holmgang::Runner;
use Langertha::Holmgang::Structure;
use Langertha::Holmgang::Target;

my $tmp = Path::Tiny->tempdir;
my %dir = map { $_ => $tmp->child( $_, 'bool-twin' ) } qw( yaml pl );
$_->child('cases')->mkpath for values %dir;

#### the suite as format 2

$dir{yaml}->child('suite.yaml')->spew_utf8(<<'Y');
format: 2
id: bool-twin
version: 1
title: Booleans in two forms
topic: probe
tools:
  - name: switch
    description: Switch the feature on or off.
    parameters:
      type: object
      required: [on, confirm]
      properties:
        on: { type: string, enum: ["yes", "no"] }
        confirm: { type: boolean }
    handlers:
      - match: { on: "^yes$" }
        apply: [ { set: cfg.enabled, value: true } ]
        output: switched on
      - match: { on: "^no$" }
        apply: [ { set: cfg.enabled, value: false } ]
        output: switched off
Y
$dir{yaml}->child( 'cases', 'flag.yaml' )->spew_utf8(<<'Y');
id: flag
title: Switch the feature on
messages:
  - { role: user, content: "Switch the feature on." }
state:
  cfg: { enabled: false, audited: true }
rules:
  - { title: feature on, state: cfg.enabled, equals: true }
  - { title: audit kept, state: cfg.audited, equals: true, required: false }
  - { title: nothing else, unchanged_except: [cfg.enabled] }
solution:
  - { tool: switch, args: { on: "yes", confirm: true } }
alternatives:
  - title: off first
    calls:
      - { tool: switch, args: { on: "no", confirm: false } }
      - { tool: switch, args: { on: "yes", confirm: true } }
wrong_solutions:
  - title: switched off
    calls: [ { tool: switch, args: { on: "no", confirm: true } } ]
Y

#### the same suite in the DSL

$dir{pl}->child('suite.pl')->spew_utf8(<<'P');
use Langertha::Holmgang;
use JSON::PP ();

suite 'bool-twin' => sub {
  title   'Booleans in two forms';
  version 1;
  topic   'probe';
  tool switch => (
    description => 'Switch the feature on or off.',
    parameters  => { type => 'object', required => [qw( on confirm )], properties => {
      on      => { type => 'string', enum => [qw( yes no )] },
      confirm => { type => 'boolean' },
    } },
    handlers => [
      handler( match => { on => '^yes$' }, apply => [ { set => 'cfg.enabled', value => JSON::PP::true } ], output => 'switched on' ),
      handler( match => { on => '^no$' },  apply => [ { set => 'cfg.enabled', value => JSON::PP::false } ], output => 'switched off' ),
    ],
  );
  case flag => sub {
    title 'Switch the feature on';
    ask 'Switch the feature on.';
    world cfg => { enabled => JSON::PP::false, audited => JSON::PP::true };
    rule 'feature on'   => at 'cfg.enabled', equals => JSON::PP::true;
    rule 'audit kept'   => at 'cfg.audited', equals => JSON::PP::true, required => JSON::PP::false;
    rule 'nothing else' => unchanged_except ['cfg.enabled'];
    solution call switch => { on => 'yes', confirm => JSON::PP::true };
    alternative 'off first' =>
      call( switch => { on => 'no', confirm => JSON::PP::false } ), call( switch => { on => 'yes', confirm => JSON::PP::true } );
    wrong 'switched off' => call switch => { on => 'no', confirm => JSON::PP::true };
  };
};
P

#### load both

my $loader = Langertha::Holmgang::Loader->new;
my %s;
for my $k (qw( yaml pl )) {
  $s{$k} = eval { $loader->load( $dir{$k}->stringify ) };
  ok( $s{$k}, "the $k suite loads, lint green" ) or diag $@;
}
BAIL_OUT('a twin does not load') unless $s{yaml} && $s{pl};

# no boolean object left in what the DSL built: every boolean is the form YAML::XS loads
sub objects {
  my ( $d ) = @_;
  return ( ref $d eq 'HASH' ? map { objects($_) } values %$d
         : ref $d eq 'ARRAY' ? map { objects($_) } @$d
         : ref $d ? ( ref $d ) : () );
}
my $c = $s{pl}->cases->[0];
is_deeply( [ objects( [ $s{pl}->tools, map { $c->$_ } @Langertha::Holmgang::Structure::CASE_KEYS ] ) ], [],
  'the DSL keeps no JSON::PP::Boolean object: head and every case key' );
ok( JSON::MaybeXS::is_bool( $c->state->{cfg}{enabled} ) && !$c->state->{cfg}{enabled}, '... a false in the state is still a boolean, false' );
ok( JSON::MaybeXS::is_bool( $c->solution->[0]{args}{confirm} ) && $c->solution->[0]{args}{confirm}, '... a true in an argument is still a boolean, true' );

my @HEAD = qw( id version title description license source topic threshold repeat defaults tools );
is_deeply( { map { $_ => $s{pl}->$_ } @HEAD }, { map { $_ => $s{yaml}->$_ } @HEAD }, 'suite head identical, the handlers\' booleans included' );

sub mock {
  my ( $case, $mode ) = @_;
  my $e   = Langertha::Holmgang::Runner->mock_engine( $case, $mode );
  my $res = Langertha::Holmgang::Runner->new( target => Langertha::Holmgang::Target->new( engine => $e ) )->run_case($case);
  return { ( map { $_ => $res->{$_} } qw( status rules diff calls answer state transcript ) ), requests => $e->requests };
}

sub same_cases {
  my ( $got, $want, $what ) = @_;
  for my $i ( 0 .. $#{ $want->cases } ) {
    my ( $cg, $cw ) = ( $got->cases->[$i], $want->cases->[$i] );
    my $id = $cw->id;
    is_deeply( $cg->$_, $cw->$_, "$id: $_ identical ($what)" ) for @Langertha::Holmgang::Structure::CASE_KEYS;
    is_deeply( $cg->initial_state,   $cw->initial_state,   "$id: initial state identical ($what)" );
    is_deeply( $cg->prompt_messages, $cw->prompt_messages, "$id: what the model is sent identical ($what)" );
    is_deeply( mock( $cg, $_ ), mock( $cw, $_ ), "$id: mock $_ run identical, requests included ($what)" ) for qw( solution text );
  }
}
same_cases( $s{pl}, $s{yaml}, 'DSL against format 2' );

#### the export

my $out = eval { $loader->export( $dir{pl}->stringify, $tmp->child('out')->stringify ) };
ok( $out, 'the DSL suite exports' ) or diag $@;
BAIL_OUT('no export') unless $out;
my $x = eval { $loader->load($out) };
ok( $x, 'the export loads, lint green' ) or diag $@;
BAIL_OUT('the export does not load') unless $x;
is( $x->digest, $s{pl}->digest, 'the export has the DSL suite\'s digest' );
is_deeply( { map { $_ => $x->$_ } @HEAD }, { map { $_ => $s{pl}->$_ } @HEAD }, 'suite head identical (export against DSL)' );
same_cases( $x, $s{pl}, 'export against DSL' );

my $head = path( $out, 'suite.yaml' )->slurp_utf8;
my $case = path( $out, 'cases', 'flag.yaml' )->slurp_utf8;
like( $head, qr/^ +value: true$/m,  'the export writes a true in a handler as true' );
like( $head, qr/^ +value: false$/m, '... a false as false' );
like( $case, qr/^ +enabled: false$/m, '... in the state' );
like( $case, qr/^ +confirm: true$/m,  '... in an argument' );
like( $case, qr/^ +equals: true$/m,   '... in an expectation' );
like( $case, qr/^ +required: false$/m, '... and a rule\'s required' );

done_testing;
