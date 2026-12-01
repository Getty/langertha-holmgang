package Holmgang::Child;
# Test helper: this perl once more in a child process, for what a test can only
# show across processes -- the script in bin/, a result under another hash seed.
use strict;
use warnings;
use Exporter qw( import );
use IPC::Open3 ();

our @EXPORT_OK = qw( perl_child seeded_perl_child );

# perl_child(@argv) -> ( $wait_status, $output ): $^X with @argv, no shell,
# nothing on standard input, standard output and standard error as one text
sub perl_child {
  my ( @argv ) = @_;
  my $pid = IPC::Open3::open3( my $in, my $out, undef, $^X, @argv );
  close $in;
  my $text = do { local $/; <$out> };
  waitpid $pid, 0;
  return ( $?, $text );
}

# the same under the hash seed $seed with perturbed key order: a result that
# must be the same bytes in every process may not depend on either
sub seeded_perl_child {
  my ( $seed, @argv ) = @_;
  local $ENV{PERL_HASH_SEED}    = $seed;
  local $ENV{PERL_PERTURB_KEYS} = 2;
  return perl_child(@argv);
}

1;
