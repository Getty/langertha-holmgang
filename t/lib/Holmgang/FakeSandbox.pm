package Holmgang::FakeSandbox;
# A stand-in for Langertha::Holmgang::Sandbox::Docker in the CLI tests: no runtime,
# `available` is set by the test, the constructor arguments are kept.
use strict;
use warnings;

our ( $AVAILABLE, $ID, $WHY, @NEW );   # set by the test; @NEW = the arguments of each new

sub new {
  my ( $class, %a ) = @_;
  push @NEW, {%a};
  return bless { %a }, $class;
}

sub image  { return $_[0]{image} // 'fake-image:1' }
sub docker { return $_[0]{docker} }
sub available { return $AVAILABLE ? ( 1, $ID // 'sha256:cafe' ) : ( 0, $WHY // 'no runtime' ) }
sub run { return ( undef, 'the fake sandbox runs nothing' ) }
sub take_log { return }

1;
