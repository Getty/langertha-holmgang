#!/usr/bin/env perl
# Merging reports without counting anything twice (ADR 0006). Invented data only.
use strict;
use warnings;
use Test::More;
use JSON::MaybeXS ();

use Langertha::Holmgang::Report;

my $CLASS = 'Langertha::Holmgang::Report';

sub report {
  my (%o) = @_;
  my $r = $CLASS->new( started_at => $o{started_at} // '2026-11-04T10:00:00Z' );
  $r->add_run(
    target  => { label => $o{label} // 'mock-a', engine => 'Virtual', model => 'mock-1', url => undef },
    variant => { name => 'plain', settings => {} },
    suite   => { id => 'demo-suite', version => '1', topic => 'netz', digest => 'd1' },
    repeat  => 3, status => $o{status} // 'complete', error => $o{error},
    cases   => [ map { { case_id => $_, title => 'T '.$_, tags => [], weight => 1 } } @{ $o{cases} // ['c-1'] } ],
    results => [ map { my ( $c, $n, $st, $ms ) = @$_;
      { case_id => $c, repetition => $n, status => $st,
        turns => [ { input_tokens => 10, duration_ms => $ms // 5, calls => 0 } ] } } @{ $o{results} } ],
  );
  $r->finish( $o{finished_at} // '2026-11-04T11:00:00Z' );
  return $r;
}

sub reps {
  my ( $r, $case ) = @_;
  my ($c) = grep { $_->{case_id} eq $case } @{ $r->runs->[0]{cases} };
  return [ map { "$_->{repetition}:$_->{status}" } @{ $c->{repetitions} } ];
}

subtest 'repetitions from two files join' => sub {
  my $a = report( results => [ [ 'c-1', 1, 'passed' ] ], status => 'cancelled', error => 'stopped' );
  my $b = report( results => [ [ 'c-1', 2, 'failed' ], [ 'c-1', 3, 'passed' ] ],
    started_at => '2026-11-04T09:00:00Z', finished_at => '2026-11-04T12:00:00Z' );
  my $m = $CLASS->merge( $a, $b );
  is scalar @{ $m->runs }, 1, 'one run';
  is_deeply reps( $m, 'c-1' ), [ '1:passed', '2:failed', '3:passed' ], 'repetitions 1..3';
  is $m->runs->[0]{status}, 'cancelled', 'worst status';
  is $m->runs->[0]{error}, 'stopped', 'first error';
  is $m->started_at, '2026-11-04T09:00:00Z', 'earliest start';
  is $m->finished_at, '2026-11-04T12:00:00Z', 'latest finish';
  my $again = $CLASS->from_json( $m->to_json );
  is $again->to_json, $m->to_json, 'merged report round-trips';
};

subtest 'same file twice counts once' => sub {
  my $a = report( results => [ [ 'c-1', 1, 'passed' ], [ 'c-1', 2, 'failed' ] ] );
  my $m = $CLASS->merge( $a, $CLASS->from_json( $a->to_json ) );
  is_deeply reps( $m, 'c-1' ), [ '1:passed', '2:failed' ], 'no double repetitions';
  my $v = report( results => [ [ 'c-1', 1, 'passed', 99 ] ] );
  is_deeply reps( $CLASS->merge( $a, $v ), 'c-1' ), [ '1:passed', '2:failed' ], 'differing only in volatile duration: kept once';
};

subtest 'conflicts croak' => sub {
  my $a = report( results => [ [ 'c-1', 1, 'passed' ] ] );
  my $b = report( results => [ [ 'c-1', 1, 'failed' ] ] );
  ok !eval { $CLASS->merge( $a, $b ); 1 }, 'same repetition, different result';
  like $@, qr/case c-1 repetition 1 of suite demo-suite is in two reports with different results/, 'message';
  my $c = report( results => [] );
  $c->runs->[0]{cases}[0]{title} = 'Other title';
  ok !eval { $CLASS->merge( $a, $c ); 1 }, 'case meta differs';
  like $@, qr/case c-1 of suite demo-suite differs/, 'message';
  my $d = report( results => [] );
  $d->runs->[0]{cases}[0]{difficulty} = 'schwer';
  my $e = report( results => [] );
  $e->runs->[0]{cases}[0]{difficulty} = 'leicht';
  ok !eval { $CLASS->merge( $d, $e ); 1 }, 'different difficulties differ';
};

subtest 'a report without difficulty merges with one that has it (k57)' => sub {
  my $old = report( results => [ [ 'c-1', 1, 'passed' ] ] );
  my $new = report( results => [ [ 'c-1', 2, 'failed' ] ] );
  $new->runs->[0]{cases}[0]{difficulty} = 'mittel';
  for my $pair ( [ $old, $new ], [ $new, $old ] ) {
    my $m = $CLASS->merge(@$pair);
    is $m->runs->[0]{cases}[0]{difficulty}, 'mittel', 'the known difficulty holds';
    is_deeply reps( $m, 'c-1' ), [ '1:passed', '2:failed' ], 'repetitions joined';
  }
  is $old->runs->[0]{cases}[0]{difficulty}, undef, 'the inputs stay as they were';
};

subtest 'a report without case digests merges with one that has them (k98)' => sub {
  my $old = report( results => [ [ 'c-1', 1, 'passed' ] ] );
  my $new = report( results => [ [ 'c-1', 2, 'failed' ] ] );
  $new->runs->[0]{cases}[0]{digest} = 'c1' x 32;
  for my $pair ( [ $old, $new ], [ $new, $old ] ) {
    my $m = eval { $CLASS->merge(@$pair) };
    ok $m, 'merges' or diag $@;
    is $m && $m->runs->[0]{cases}[0]{digest}, 'c1' x 32, '... the known case digest holds';
  }
  is $old->runs->[0]{cases}[0]{digest}, undef, 'the inputs stay as they were';
  my $other = report( results => [ [ 'c-1', 3, 'passed' ] ] );
  $other->runs->[0]{cases}[0]{digest} = 'c2' x 32;
  ok !eval { $CLASS->merge( $new, $other ); 1 }, 'two different case digests differ';
  like $@, qr/case c-1 of suite demo-suite differs/, '... as case meta';
};

subtest 'a report without the final answer merges with one that has it (k90)' => sub {
  my $new = report( results => [ [ 'c-1', 1, 'failed' ], [ 'c-1', 2, 'passed' ] ] );
  $_->{answer} = 'All done.' for @{ $new->runs->[0]{cases}[0]{repetitions} };
  my $doc = JSON::MaybeXS->new( utf8 => 1, canonical => 1 )->decode( $new->to_json );
  delete $_->{answer} for @{ $doc->{runs}[0]{cases}[0]{repetitions} };
  my $old = $CLASS->from_json( JSON::MaybeXS->new( utf8 => 1, canonical => 1 )->encode($doc) );
  is $old->runs->[0]{cases}[0]{repetitions}[0]{answer}, undef, 'the older report reads the answer as null';
  for my $pair ( [ $old, $new ], [ $new, $old ] ) {
    my $m = eval { $CLASS->merge(@$pair) };
    ok $m, 'the same repetitions merge' or diag $@;
    next unless $m;
    is_deeply reps( $m, 'c-1' ), [ '1:failed', '2:passed' ], 'kept once';
    is_deeply [ map { $_->{answer} } @{ $m->runs->[0]{cases}[0]{repetitions} } ], [ 'All done.', 'All done.' ],
      'the known answer holds';
  }
  is $old->runs->[0]{cases}[0]{repetitions}[0]{answer}, undef, 'the inputs stay as they were';
  my $other = report( results => [ [ 'c-1', 1, 'failed' ] ] );
  $other->runs->[0]{cases}[0]{repetitions}[0]{answer} = 'Something else.';
  ok !eval { $CLASS->merge( $new, $other ); 1 }, 'two different answers still differ';
};

subtest 'a report without transcripts merges with one that has them (k119)' => sub {
  my $bare = report( results => [ [ 'c-1', 1, 'failed' ], [ 'c-1', 2, 'passed' ] ] );
  my $with = report( results => [ [ 'c-1', 1, 'failed' ], [ 'c-1', 2, 'passed' ] ] );
  my $redaction = { path => [ 1, 'content' ], kind => 'base64-like', sha256 => 'ab' x 32, bytes => 1200 };
  for my $r ( @{ $with->runs->[0]{cases}[0]{repetitions} } ) {
    $r->{transcript} = [ { role => 'user', content => 'Fix it.' }, { role => 'assistant', content => undef } ];
    $r->{redacted}   = { transcript => [$redaction] };
  }
  $with = $CLASS->from_json( $with->to_json );
  for my $pair ( [ $bare, $with ], [ $with, $bare ] ) {
    my $m = eval { $CLASS->merge(@$pair) };
    ok $m, 'the same repetitions merge' or diag $@;
    next unless $m;
    is_deeply reps( $m, 'c-1' ), [ '1:failed', '2:passed' ], 'kept once';
    is_deeply [ map { $_->{transcript}[0]{content} } @{ $m->runs->[0]{cases}[0]{repetitions} } ], [ ('Fix it.') x 2 ],
      'the kept transcript holds';
    is_deeply [ map { $_->{redacted} } @{ $m->runs->[0]{cases}[0]{repetitions} } ], [ ( { transcript => [$redaction] } ) x 2 ],
      '... with its redactions';
    is $CLASS->from_json( $m->to_json )->to_json, $m->to_json, '... and round-trips';
  }
  ok !defined $bare->runs->[0]{cases}[0]{repetitions}[0]{transcript}, 'the inputs stay as they were';
  my $other = $CLASS->from_json( $with->to_json );
  $other->runs->[0]{cases}[0]{repetitions}[0]{transcript}[0]{content} = 'Something else.';
  ok !eval { $CLASS->merge( $with, $other ); 1 }, 'two different transcripts still differ';
};

subtest 'redacted tool arguments merge like the rest of a repetition (k137)' => sub {
  my $blob = 'QUJD' x 300;
  my $built = sub {
    my ( %o ) = @_;
    my $r = $CLASS->new( started_at => '2026-11-04T10:00:00Z', with_transcript => $o{transcript} ? 1 : 0 );
    $r->add_run(
      target  => { label => 'mock-a', engine => 'Virtual', model => 'mock-1', url => undef },
      variant => { name => 'plain', settings => {} },
      suite   => { id => 'demo-suite', version => '1', topic => 'netz', digest => 'd1' },
      repeat  => 3, status => 'complete', error => undef,
      cases   => [ { case_id => 'c-1', title => 'T c-1', tags => [], weight => 1 } ],
      results => [ map { +{ case_id => 'c-1', repetition => $_, status => 'passed',
        turns => [ { input_tokens => 10, duration_ms => 5, calls => 1 } ],
        calls => [ { tool => 'write_file', args => { path => '/srv/b', content => $o{body} // $blob }, succeeded => 1 } ],
        transcript => [ { role => 'user', content => 'Store it.' }, { role => 'assistant', content => $blob } ] } } @{ $o{reps} } ],
    );
    return $CLASS->from_json( $r->finish('2026-11-04T11:00:00Z')->to_json );
  };
  my $bare = $built->( reps => [ 1, 2 ] );
  my $with = $built->( reps => [ 1, 2 ], transcript => 1 );
  my $later = $built->( reps => [3] );
  is_deeply [ map { [ sort keys %{ $_->{redacted} } ] } @{ $with->runs->[0]{cases}[0]{repetitions} } ],
    [ ( [qw( calls transcript )] ) x 2 ], 'the input carries both redactions';

  my $twice = $CLASS->merge( $bare, $bare );
  is $twice->to_json, $bare->to_json, 'the same file twice counts once, the redaction once';
  for my $pair ( [ $bare, $with ], [ $with, $bare ] ) {
    my $m = eval { $CLASS->merge(@$pair) };
    ok $m, 'with and without transcript merge' or diag $@;
    next unless $m;
    is_deeply [ map { $_->{redacted} } @{ $m->runs->[0]{cases}[0]{repetitions} } ],
      [ ( $with->runs->[0]{cases}[0]{repetitions}[0]{redacted} ) x 2 ], '... the calls\' and the transcript\'s redactions both kept';
    is $CLASS->from_json( $m->to_json )->to_json, $m->to_json, '... and round-trips';
  }
  my $all = $CLASS->merge( $bare, $later );
  is_deeply reps( $all, 'c-1' ), [qw( 1:passed 2:passed 3:passed )], 'repetitions from two files join';
  is_deeply [ map { $_->{redacted}{calls}[0]{path} } @{ $all->runs->[0]{cases}[0]{repetitions} } ],
    [ ( [ 0, 'args', 'content' ] ) x 3 ], '... each with its redaction';
  my $other = $built->( reps => [1], body => 'QUJE' x 300 );
  ok !eval { $CLASS->merge( $bare, $other ); 1 }, 'two different redacted bodies still differ (by sha256)';
};

subtest 'different targets stay apart' => sub {
  my $a = report( results => [ [ 'c-1', 1, 'passed' ] ] );
  my $b = report( label => 'mock-b', results => [ [ 'c-1', 1, 'failed' ] ], cases => [ 'c-1', 'c-2' ] );
  my $m = $CLASS->merge( $a, $b );
  is_deeply [ map { $_->{target}{label} } @{ $m->runs } ], [ 'mock-a', 'mock-b' ], 'two runs, in order';
  is_deeply [ map { $_->{case_id} } @{ $m->runs->[1]{cases} } ], [ 'c-1', 'c-2' ], 'cases kept';
};

subtest 'cases from a later file are appended' => sub {
  my $a = report( results => [ [ 'c-1', 1, 'passed' ] ] );
  my $b = report( results => [ [ 'c-2', 1, 'passed' ] ], cases => ['c-2'] );
  is_deeply [ map { $_->{case_id} } @{ $CLASS->merge( $a, $b )->runs->[0]{cases} } ], [ 'c-1', 'c-2' ], 'union';
};

done_testing;
