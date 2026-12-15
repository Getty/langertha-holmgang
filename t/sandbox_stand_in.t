#!/usr/bin/env perl
# Langertha::Holmgang::Sandbox::Docker without a container: the runtime is a
# stand-in script (t/lib/holmgang-fake-runtime.pl) that answers with fixed
# replies and records its arguments. Claimed: `available` is true with the image
# id and false with the real reason; `run` hands back the stand-in's output and
# exit status and the reason of a failed container; the arguments carry the
# promises of ADR 0011 -- no network, no capabilities beyond unpacking, no new
# privileges, no host mount, no host environment. No docker is ever called.
use strict;
use warnings;
use FindBin;
use Test::More;
use JSON::PP ();
use Archive::Tar ();
use Path::Tiny qw( path );

use Langertha::Holmgang::Sandbox::Docker;

my $fake = "$FindBin::Bin/lib/holmgang-fake-runtime.pl";
my $root = Path::Tiny->tempdir;
my $n = 0;

# a fresh log directory and mode per case; returns the sandbox and the directory
sub sandbox {
  my ( $mode, %opt ) = @_;
  my $dir = $root->child( 'c' . ++$n );
  $dir->mkpath;
  $ENV{HG_FAKE_DIR}  = "$dir";
  $ENV{HG_FAKE_MODE} = $mode;
  return ( Langertha::Holmgang::Sandbox::Docker->new( docker => [ $^X, $fake ], %opt ), $dir );
}

sub calls {
  my ( $dir ) = @_;
  return [ map { JSON::PP::decode_json($_)->{argv} } $dir->child('calls.jsonl')->lines( { chomp => 1 } ) ];
}

{
  my ( $s, $dir ) = sandbox('ok');
  my ( $ok, $id ) = $s->available;
  ok( $ok, 'available: true when the runtime knows the image' );
  is( $id, 'sha256:fake1d', '... with the image id the runtime printed' );
  is_deeply( calls($dir), [ [ 'image', 'inspect', '--format', '{{.Id}}', 'langertha-holmgang-sandbox:1' ] ],
    '... asked as `image inspect --format {{.Id}} IMAGE`' );
}

{
  my ( $s ) = sandbox( 'no-image', image => 'nothing:0' );
  my ( $ok, $why ) = $s->available;
  ok( !$ok, 'available: false when the runtime reports an error' );
  is( $why, 'the image nothing:0 is not there: Error: No such image: nothing:0', '... with the image named and the runtime\'s own message' );
}

{
  my $s = Langertha::Holmgang::Sandbox::Docker->new( docker => ['/nonexistent/holmgang-no-runtime'] );
  my ( $ok, $why ) = $s->available;
  ok( !$ok, 'available: false when the runtime is not installed' );
  is( $why, '/nonexistent/holmgang-no-runtime is not installed', '... saying so' );
}

{
  my ( $s, $dir ) = sandbox('ok');
  my ( $r, $why ) = $s->run(
    argv  => [ 'python3', '-c', 'print(1)' ],
    files => { '/etc/app.conf' => { content => "debug = on\n", mode => 0644 } },
    host  => 'app1',
    env   => { SECRET_FOR_THE_TEST => 'x' },
  );
  ok( $r, 'run: a result' ) or diag $why;
  is( $r->{output}, "STAND-IN OUTPUT\n", '... the output of the stand-in' );
  is( $r->{exit}, 0, '... its exit status' );
  is_deeply( $r->{changed}, {}, '... nothing changed' );
  my @log = $s->take_log;
  is( scalar @log, 1, '... one log entry' );
  is_deeply( $log[0]{argv}, [ 'python3', '-c', 'print(1)' ], '... naming the program' );
  is( $log[0]{host}, 'app1', '... and the host' );
  is_deeply( [ $s->take_log ], [], 'take_log empties the log' );

  my @run = grep { $_->[0] eq 'run' } @{ calls($dir) };
  is( scalar @run, 1, 'the runtime got one `run`' );
  my @a = @{ $run[0] };
  my $joined = join ' ', @a;
  like( $joined, qr/(?:\A| )--network none(?: |\z)/, 'ADR 0011: --network none' );
  like( $joined, qr/--cap-drop ALL/, '... all capabilities dropped' );
  is_deeply( [ map { $a[$_ + 1] } grep { $a[$_] eq '--cap-add' } 0 .. $#a ], [qw( CHOWN DAC_OVERRIDE FOWNER )],
    '... only what unpacking files as root needs added back' );
  like( $joined, qr/--security-opt no-new-privileges/, '... no new privileges' );
  like( $joined, qr/--rm /, '... the container is removed after the call' );
  is( ( grep { /\A(?:-v|--volume|--mount|--volumes-from|--env|-e|--env-file|--privileged|--network=host|--pid|--device)\b/ } @a ), 0,
    '... no mount, no env, no privileged, no host namespace in the arguments' );
  unlike( $joined, qr/SECRET_FOR_THE_TEST|\Q$root\E/, '... neither the case environment nor a host path' );
  my ( $img ) = map { $a[$_ + 1] } grep { $a[$_] eq '--entrypoint' } 0 .. $#a;
  is( $img, 'sh', '... the entrypoint is sh' );
  is( $a[-3], 'langertha-holmgang-sandbox:1', '... followed by the image and its command' );
  like( $a[-1], qr/\Acd \/ && tar --overwrite -xf - && exec perl \/\.hg\/driver\z/, '... the files come in on standard input as tar' );

  # the files that went in are exactly those handed over, plus the job of the driver
  my @names = sort map { $_->full_path } grep { $_->is_file } Archive::Tar->new( "$dir/in.tar" )->get_files;
  is_deeply( \@names, [ '.hg/driver', '.hg/job', '.hg/stdin', 'etc/app.conf' ], 'the input archive holds the handed files and the job, nothing of the host' );
}

{
  my ( $s ) = sandbox('exit3');
  my ( $r ) = $s->run( argv => ['perl'] );
  is( $r->{exit}, 3, 'run: the exit status of the program comes back' );
  my ( $e ) = $s->take_log;
  is( $e->{exit}, 3, '... and into the log' );
}

{
  my ( $s ) = sandbox('broken');
  my ( $r, $why ) = $s->run( argv => ['perl'] );
  ok( !defined $r, 'run: nothing when the container failed' );
  is( $why =~ s{\s+\z}{}r, 'the container failed (3): docker: Cannot connect to the daemon', '... with its exit status and message' );
  is_deeply( [ $s->take_log ], [], '... and no log entry' );
}

{
  my ( $s ) = sandbox('unavailable');
  my ( $r, $why ) = $s->run( argv => ['python3'] );
  ok( !defined $r, 'run: nothing when the driver says the program is not there' );
  is( $why, 'python3 is not in the image', '... with the driver\'s reason' );
}

{
  my ( $s ) = sandbox('ok');
  my ( $r, $why ) = $s->run( argv => [ "a\0b" ] );
  ok( !defined $r && $why =~ /NUL/, 'run: an argument with a NUL byte is refused before any runtime call' );
  ok( !-e $root->child("c$n")->child('calls.jsonl'), '... the runtime was not called' );
}

done_testing;
