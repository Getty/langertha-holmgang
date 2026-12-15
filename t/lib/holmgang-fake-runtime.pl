#!/usr/bin/env perl
# A stand-in for the container runtime of Langertha::Holmgang::Sandbox::Docker:
# no container, no docker. It answers `image inspect`, `run` and `kill` with fixed
# answers and writes every call's arguments as one JSON line into
# $HG_FAKE_DIR/calls.jsonl. The standard input of `run` (the tar of the files that
# would go into the container) is kept as $HG_FAKE_DIR/in.tar.
#   HG_FAKE_MODE   ok (default) | no-image | broken | unavailable | exit3
use strict;
use warnings;
use Archive::Tar ();
use JSON::PP ();

my $dir  = $ENV{HG_FAKE_DIR} // die "HG_FAKE_DIR is not set\n";
my $mode = $ENV{HG_FAKE_MODE} // 'ok';
open my $log, '>>', "$dir/calls.jsonl" or die "log: $!";
print {$log} JSON::PP->new->canonical->encode( { argv => [@ARGV] } ), "\n";
close $log;

my $sub = $ARGV[0] // '';
if ( $sub eq 'image' && ( $ARGV[1] // '' ) eq 'inspect' ) {
  if ( $mode eq 'no-image' ) { print "Error: No such image: $ARGV[-1]\n"; exit 1 }
  print "sha256:fake1d\n";
  exit 0;
}
if ( $sub eq 'kill' ) { exit 0 }
if ( $sub eq 'run' ) {
  local $/;
  my $in = <STDIN>;
  open my $h, '>:raw', "$dir/in.tar" or die "in.tar: $!";
  print {$h} $in;
  close $h;
  if ( $mode eq 'broken' ) { print STDERR "docker: Cannot connect to the daemon\n"; exit 3 }
  my $hex = sub { unpack 'H*', $_[0] };
  my $tar = Archive::Tar->new;
  if ( $mode eq 'unavailable' ) {
    $tar->add_data( '.hg/result', 'unavailable=' . $hex->('python3 is not in the image') . "\n", { mode => 0600 } );
  }
  else {
    my $rc = $mode eq 'exit3' ? 3 : 0;
    $tar->add_data( '.hg/result',
      'rc=' . $hex->($rc) . "\ndeleted=\nclock=" . $hex->('real') . "\n", { mode => 0600 } );
    $tar->add_data( '.hg/out', "STAND-IN OUTPUT\n", { mode => 0600 } );
  }
  binmode STDOUT;
  $tar->write( \*STDOUT ) or die 'tar: ' . $tar->error;
  exit 0;
}
print STDERR "fake runtime: unknown subcommand: $sub\n";
exit 2;
