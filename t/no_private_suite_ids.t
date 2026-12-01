#!/usr/bin/env perl
# Nothing in the shipped tree points at the private cai-platform suites (ADR 0003).
#
# (1) No "platform#NNN": cai-platform issue numbers, which a hosting platform links
#     to the issues of this repository. Always checked.
# (2) No suite id of the acceptance copy as a word. The ids are the directory names
#     under HOLMGANG_ACCEPTANCE_SUITES (one search directory, or several separated
#     by ':'), read at runtime, so the list itself never enters this repository;
#     skipped without it. A hit names only file and line, never the id.
#
# A few ids are also ordinary words or file names. Such a line is allowed by file
# and line pattern below, never by id: a new use of the same id elsewhere fails.
#
# An id that is also the device type of a built-in simulator (an answer world named
# like the suite it serves) is a public name of this distribution: format 2 states
# name it as their type and load unchanged (ADR 0004), so it is not scanned for (k58).
# Every other id is still scanned, and the test fails if none is left to scan.
use strict;
use warnings;
use Test::More;
use FindBin ();
use Path::Tiny qw( path );
use Langertha::Holmgang::Simulators ();

my $root = path($FindBin::Bin)->parent;

my @ALLOW = (
  # compose file names docker compose looks for
  [ qr{\Alib/Langertha/Holmgang/Sim/Linux/Docker\.pm\z}, qr{\bcompose\.ya?ml\b} ],
  # the v1 binary, asserted to be absent
  [ qr{\At/sim/docker\.t\z}, qr{compose ps'\), qr/command not found/} ],
);

my @files;
for my $top (qw( lib bin t share docs )) {
  my $dir = $root->child($top);
  next unless $dir->is_dir;
  $dir->visit( sub { push @files, $_[0] if $_[0]->is_file }, { recurse => 1 } );
}
for my $f (qw( README.md Changes CONTEXT.md )) {
  my $p = $root->child($f);
  push @files, $p if $p->is_file;
}
@files = sort @files;
ok( scalar @files, 'shipped files found' );

sub scan {
  my ( $re ) = @_;
  my @hits;
  for my $file ( @files ) {
    my $rel = $file->relative($root)->stringify;
    my $n   = 0;
    for my $line ( $file->lines_raw ) {
      $n++;
      next unless $line =~ $re;
      next if grep { $rel =~ $_->[0] && $line =~ $_->[1] } @ALLOW;
      push @hits, $rel.':'.$n;
    }
  }
  return @hits;
}

my @issue = scan( qr/platform\#\d/ );
ok( !@issue, 'no cai-platform issue number' ) or diag( join "\n", @issue );

SKIP: {
  my $roots = $ENV{HOLMGANG_ACCEPTANCE_SUITES};
  skip 'set HOLMGANG_ACCEPTANCE_SUITES to a copy of the cai-platform suites', 3 unless $roots;
  my %ids;
  for my $r ( grep { length } split /:/, $roots ) {
    $ids{ $_->basename } = 1 for grep { $_->basename !~ /\A\./ && $_->is_dir } path($r)->children;
  }
  ok( scalar keys %ids, 'suite ids read from the acceptance copy' );
  my @types = Langertha::Holmgang::Simulators->new->types;
  my @public = grep { $ids{$_} } @types;
  delete @ids{@public};
  note( scalar(@public).' id(s) are built-in device types, not scanned' );
  ok( scalar keys %ids, 'ids left to scan after the device types' );
  my $alt = join '|', map { quotemeta } sort { length $b <=> length $a } keys %ids;
  my @hits = %ids ? scan( qr/(?<![A-Za-z0-9_])(?:$alt)(?![A-Za-z0-9_])/ ) : ();
  ok( !@hits, 'no suite id of the acceptance copy' ) or diag( join "\n", @hits );
}

done_testing;
