#!/usr/bin/env perl
# t/acceptance_dsl.t itself (k81), on an invented suite (ADR 0003): the acceptance
# test runs only against real suites kept outside the checkout, so here it runs in
# a child process against a DSL suite written for this test and format 2 originals
# beside it in temporary search directories.
# Claims: the acceptance test passes, without skipping, when the original is the
# DSL suite's own export (same digest -- before k81 it demanded different digests
# and failed here) and when the original is the same data in other bytes (other
# digest); it fails when the search directories of the originals hold the DSL
# suite itself, so it never compares a DSL suite with itself. The suite carries
# JSON::PP booleans, which the format 2 original holds as YAML true/false (k81).
# Network-free: the acceptance test's mock runs use Langertha::Engine::Virtual.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Path::Tiny qw( path );
use Test::More;

use Holmgang::Child qw( perl_child );
use Langertha::Holmgang::Loader;

my $acceptance = path( $FindBin::Bin, '..', 'acceptance_dsl.t' );
plan skip_all => 'no t/acceptance_dsl.t' unless -f $acceptance;

my $tmp = Path::Tiny->tempdir;
my $dsl = $tmp->child( 'dsl', 'accept-mini' );
$dsl->mkpath;
$dsl->child('suite.pl')->spew_utf8(<<'P');
use Langertha::Holmgang;
use JSON::PP ();

suite 'accept-mini' => sub {
  title   'Acceptance: a mini suite';
  version 1;
  topic   'probe';
  system_prompt 'Use the tool.';
  tool switch => (
    description => 'Switch the feature on or off.',
    parameters  => { type => 'object', required => [qw( on confirm )], properties => {
      on      => { type => 'string', enum => [qw( yes no )] },
      confirm => { type => 'boolean' },
    } },
    handlers => [
      handler( match => { on => '^yes$' }, apply => [ { set => 'cfg.enabled', value => JSON::PP::true } ], output => 'on' ),
      handler( match => { on => '^no$' },  apply => [ { set => 'cfg.enabled', value => JSON::PP::false } ], output => 'off' ),
    ],
  );
  for my $n ( 1, 2 ) {
    case 'flag-'.$n => sub {
      title 'Switch the feature on, variant '.$n;
      ask 'Switch the feature on.';
      world cfg => { enabled => JSON::PP::false, n => $n };
      rule 'feature on'   => at 'cfg.enabled', equals => JSON::PP::true;
      rule 'nothing else' => unchanged_except ['cfg.enabled'];
      solution call switch => { on => 'yes', confirm => JSON::PP::true };
      alternative 'off first' =>
        call( switch => { on => 'no', confirm => JSON::PP::true } ), call( switch => { on => 'yes', confirm => JSON::PP::true } );
      wrong 'switched off' => call switch => { on => 'no', confirm => JSON::PP::true };
    };
  }
};
P

# the original as the DSL suite's export, byte for byte
my $loader = Langertha::Holmgang::Loader->new;
my $same   = $tmp->child('same');
ok( eval { $loader->export( "$dsl", "$same" ) }, 'the mini suite exports' ) or diag $@;

# the same data in other bytes: a comment in front of every file
my $other = $tmp->child( 'other', 'accept-mini' );
$other->child('cases')->mkpath;
for my $f ( 'suite.yaml', map { 'cases/'.$_->basename } $same->child( 'accept-mini', 'cases' )->children ) {
  $other->child($f)->spew_raw( "# written by hand\n".$same->child( 'accept-mini', $f )->slurp_raw );
}

my @inc = map { path($_)->absolute->stringify } grep { !ref && -d } @INC;

sub acceptance {
  my ( $roots ) = @_;
  local $ENV{HOLMGANG_ACCEPTANCE_DSL}    = $dsl->parent->stringify;
  local $ENV{HOLMGANG_ACCEPTANCE_SUITES} = $roots;
  return perl_child( ( map { '-I'.$_ } @inc ), $acceptance->stringify );
}

sub digests {
  my ( $root ) = @_;
  return ( $loader->load("$dsl")->digest, $loader->load( path( $root, 'accept-mini' )->stringify )->digest );
}

{
  my ( $dsl_digest, $orig_digest ) = digests($same);
  is( $orig_digest, $dsl_digest, 'precondition: the export as original has the DSL suite\'s digest' );
  my ( $status, $out ) = acceptance( $same->stringify );
  is( $status, 0, 'the original is the export: the acceptance test passes' ) or diag $out;
  unlike( $out, qr/^1\.\.0 # SKIP/m, '... without skipping' );
  unlike( $out, qr/^\s*not ok/m, '... no failed claim' );
  like( $out, qr/^\s+ok \d+ - \(e\) the digests agree exactly when the original is the export byte for byte$/m,
    '... the digest claim ran and held' );
  like( $out, qr/^\s+ok \d+ - \(b\) flag-1: rules identical$/m, '... the JSON::PP booleans equal the YAML ones' );
}

{
  my ( $dsl_digest, $orig_digest ) = digests( $other->parent );
  isnt( $orig_digest, $dsl_digest, 'precondition: the original in other bytes has another digest' );
  my ( $status, $out ) = acceptance( $other->parent->stringify );
  is( $status, 0, 'the original in other bytes: the acceptance test passes' ) or diag $out;
  unlike( $out, qr/^\s*not ok/m, '... no failed claim' );
  like( $out, qr/^\s+ok \d+ - \(e\) the digests agree exactly when the original is the export byte for byte$/m,
    '... the digest claim ran and held' );
}

{
  my ( $status, $out ) = acceptance( $dsl->parent->stringify );
  isnt( $status, 0, 'the DSL suite as its own original: the acceptance test fails' );
  like( $out, qr/^\s+not ok \d+ - \(e\) the original is format 2, not the DSL suite itself$/m, '... on the self-comparison' );
}

done_testing;
