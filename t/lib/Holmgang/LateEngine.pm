package Holmgang::LateEngine;
# Test engine for the error body under a real event loop (k113): a
# Langertha::Engine::Virtual that runs a request -- and so builds its error
# text -- only when the test calls release, after chat_f has returned, the
# way Net::Async::HTTP answers later. A local around chat_f has ended by then.
use Moose;
use Future;
extends 'Langertha::Engine::Virtual';

has held => ( is => 'ro', default => sub { [] } );

around chat_f => sub {
  my ( $orig, $self, @args ) = @_;
  my $pending = Future->new;
  push @{ $self->held }, sub { $self->$orig(@args)->on_ready($pending) };
  return $pending;
};

# runs the oldest held request; false when none is held
sub release {
  my ( $self ) = @_;
  my $run = shift @{ $self->held } or return 0;
  $run->();
  return 1;
}

__PACKAGE__->meta->make_immutable;

1;
