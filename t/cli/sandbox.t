#!/usr/bin/env perl
# holmgang run --sandbox (ADR 0011): the option checks and what the run does with
# the sandbox. The sandbox class is replaced by a stand-in whose `available` the
# test sets (Holmgang::FakeSandbox); no runtime, no container, invented suites only.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use Encode ();
use Path::Tiny qw( path );

use Holmgang::CLI qw( good_suite );
use Holmgang::FakeSandbox;
use Langertha::Holmgang::CLI;
use Langertha::Holmgang::Report;

{
  package Holmgang::TestCLI;
  use parent -norequire, 'Langertha::Holmgang::CLI';
  sub sandbox_class { 'Holmgang::FakeSandbox' }
}

my $root = Path::Tiny->tempdir;
my $good = good_suite( id => 'sbx-fan', root => $root );
my $loader = Langertha::Holmgang::CLI->new->loader;

sub cli {
  my ( @argv ) = @_;
  my ( $out, $err ) = ( '', '' );
  open my $o, '>:encoding(UTF-8)', \$out or die;
  open my $e, '>:encoding(UTF-8)', \$err or die;
  my $code = Holmgang::TestCLI->new( out => $o, err => $e, loader => $loader )->run(@argv);
  close $o;
  close $e;
  return ( $code, Encode::decode( 'UTF-8', $out ), Encode::decode( 'UTF-8', $err ) );
}

my @run = ( run => '--suite', "$good", '--target', 'mock-solution' );

{
  @Holmgang::FakeSandbox::NEW = ();
  my ( $code, $out, $err ) = cli( @run, '--sandbox-image', 'img:2' );
  is( $code, 2, '--sandbox-image without --sandbox: usage error, exit 2' );
  like( $err, qr/^holmgang: --sandbox-image needs --sandbox$/m, '... saying what is missing' );
  is_deeply( \@Holmgang::FakeSandbox::NEW, [], '... no sandbox was built' );
  unlike( $out, qr/passed|sandbox:/, '... and nothing ran' );
}

{
  @Holmgang::FakeSandbox::NEW = ();
  my ( $code, $out, $err ) = cli( @run, '--sandbox', 'foo' );
  is( $code, 2, '--sandbox foo: usage error' );
  like( $err, qr/^holmgang: --sandbox knows docker and podman, not: foo$/m, '... naming the runtimes it knows' );
  is_deeply( \@Holmgang::FakeSandbox::NEW, [], '... no sandbox was built' );
}

{
  local ( $Holmgang::FakeSandbox::AVAILABLE, $Holmgang::FakeSandbox::WHY ) = ( 0, 'the image img:2 is not there: gone' );
  my ( $code, $out, $err ) = cli( @run, '--sandbox', 'docker' );
  is( $code, 2, 'a sandbox that is not available: usage error' );
  like( $err, qr/^holmgang: --sandbox: the image img:2 is not there: gone$/m, '... with the reason the sandbox gave' );
  unlike( $out, qr/sandbox:|passed/, '... nothing printed, nothing ran' );
}

{
  local ( $Holmgang::FakeSandbox::AVAILABLE, $Holmgang::FakeSandbox::ID ) = ( 1, 'sha256:beef' );
  @Holmgang::FakeSandbox::NEW = ();
  my $file = $root->child('report.json');
  my ( $code, $out, $err ) = cli( @run, '--sandbox', 'podman', '--sandbox-image', 'img:2', '--report', "$file" );
  is( $code, 0, 'an available sandbox: the run goes through, exit 0' ) or diag $err;
  like( $out, qr/^sandbox: podman img:2 sha256:beef$/m, '... the line names runtime, image and image id' );
  like( $out, qr/^sbx-fan c1 #1 passed$/m, '... and the case ran' );
  is_deeply( \@Holmgang::FakeSandbox::NEW, [ { docker => ['podman'], image => 'img:2' } ],
    '... the sandbox was built with the runtime and the image asked for' );
  my $gen = Langertha::Holmgang::Report->read("$file")->generator;
  is( $gen->{sandbox}, 'podman img:2 sha256:beef', '... the report names the sandbox it ran with' );
}

{
  local ( $Holmgang::FakeSandbox::AVAILABLE, $Holmgang::FakeSandbox::ID ) = ( 1, 'sha256:beef' );
  @Holmgang::FakeSandbox::NEW = ();
  my ( $code, $out ) = cli( @run, '--sandbox', 'docker' );
  is( $code, 0, '--sandbox docker without an image: runs' );
  is_deeply( \@Holmgang::FakeSandbox::NEW, [ { docker => ['docker'] } ], '... the class default image is left to the class' );
  like( $out, qr/^sandbox: docker fake-image:1 sha256:beef$/m, '... the line carries the image the sandbox reports' );
}

{
  my $file = $root->child('plain.json');
  my ( $code, $out ) = cli( @run, '--report', "$file" );
  is( $code, 0, 'without --sandbox: runs as before' );
  unlike( $out, qr/^sandbox:/m, '... no sandbox line' );
  ok( !exists Langertha::Holmgang::Report->read("$file")->generator->{sandbox}, '... and the report notes no sandbox' );
}

done_testing;
