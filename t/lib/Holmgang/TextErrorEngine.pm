package Holmgang::TextErrorEngine;
# Test engine for the text path of the error classification (k114): a
# Langertha::Engine::Virtual whose failures arrive as plain text, the way a
# Langertha without Langertha::Error or an engine of its own hands them over.
use Moose;
use Future;
extends 'Langertha::Engine::Virtual';

around chat_f => sub {
  my ( $orig, $self, @args ) = @_;
  return $self->$orig(@args)->else( sub { Future->fail( defined $_[0] ? "$_[0]" : '' ) } );
};

__PACKAGE__->meta->make_immutable;

1;
