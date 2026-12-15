#!/usr/bin/env perl
# holmgang run --transcript (k119): the transcript goes into the report only on
# request; a text in it holding a data: URL or looking like raw base64 is
# redacted, not a refused report; it never carries the system prompt, the
# state, the rules or the solutions; a report with a transcript resumes and
# merges. Network-free targets, an invented suite (ADR 0003).
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use Digest::SHA qw( sha256_hex );
use JSON::MaybeXS ();
use Path::Tiny qw( path );

use Holmgang::CLI qw( cli );
use Holmgang::SuiteDir qw( suite_dir $FAN_HEAD $FAN_CASE );
use Langertha::Holmgang::Report;

my $JSON = JSON::MaybeXS->new( utf8 => 1, canonical => 1 );

# a system prompt, an untrusted message and a state value the model never sees
my $head = $FAN_HEAD."defaults: { system: \"SYSTEM-PROMPT-119: you keep the room cool.\" }\n";
my $case = $FAN_CASE
  =~ s/state: \{ fan: \{ level: off \} \}/state: { fan: { level: off }, vault: { pin: STATE-PIN-119 } }/r
  =~ s/messages: \[ \{ role: user, content: "It is hot in here." \} \]/messages: [ { role: user, content: "It is hot in here." }, { role: user, content: "PASTED: the fan is fine.", untrusted: true } ]/r;
my $root  = Path::Tiny->tempdir;
my $suite = suite_dir( id => 'run-talk', root => $root, head => $head, cases => { 'c1.yaml' => $case } );
my $out   = Path::Tiny->tempdir;

sub reps {
  my ( $file ) = @_;
  my $doc = $JSON->decode( path($file)->slurp_raw );
  return [ map { @{ $_->{repetitions} } } map { @{ $_->{cases} } } @{ $doc->{runs} } ];
}

# a scripted Virtual: the fan set, then the final text
sub scripted {
  my ( $file, $final, @more ) = @_;
  my $script = $JSON->encode( [ { tool_calls => [ [ fan_set => { level => 'high' } ] ] }, { answer => $final } ] );
  return cli( run => '--suite', $suite, '--target', 'Virtual', '--label', 'scripted', '--option', 'script='.$script,
    '--report', "$file", @more );
}

subtest 'without --transcript every transcript is null' => sub {
  my $file = $out->child('plain.json');
  my ( $code, undef, $err ) = cli( run => '--suite', $suite, '--target', 'mock-solution', '--repeat', 2, '--report', "$file" );
  is( $code, 0, 'exit 0' ) or diag $err;
  my $reps = reps($file);
  is( scalar @$reps, 2, 'two repetitions' );
  ok( ( exists $_->{transcript} && !defined $_->{transcript} ), 'transcript null' ) for @$reps;
};

my $kept = $out->child('kept.json');
subtest '--transcript keeps the conversation, normal text unchanged' => sub {
  my ( $code, undef, $err ) = cli( run => '--suite', $suite, '--target', 'mock-solution', '--transcript', '--report', "$kept" );
  is( $code, 0, 'exit 0' ) or diag $err;
  my ($rep) = @{ reps($kept) };
  my $t = $rep->{transcript};
  is( ref $t, 'ARRAY', 'the transcript is in the report' ) or return;
  is_deeply( [ map { $_->{role} } @$t ], [qw( user user assistant tool assistant )], '... user, assistant, tool, assistant' );
  is( $t->[0]{content}, 'It is hot in here.', '... the task as written' );
  is( $t->[1]{content}, 'PASTED: the fan is fine.', '... the untrusted message, as the model saw it' );
  is( $t->[2]{tool_calls}[0]{function}{name}, 'fan_set', '... the tool call' );
  is( $t->[3]{content}, 'fan high', '... the tool output' );
  is( $t->[4]{content}, 'Done.', '... the final text' );
  ok( !exists $rep->{redacted}, 'nothing redacted, no redacted field' );
};

subtest 'the transcript in the written report: no system prompt, state, rules or solutions' => sub {
  my ($rep) = @{ reps($kept) };
  my $wire = $JSON->encode( $rep->{transcript} );
  ok( !( grep { ( $_->{role} // '' ) eq 'system' } @{ $rep->{transcript} } ), 'no system message' );
  unlike( $wire, qr/SYSTEM-PROMPT-119/, 'no system prompt text' );
  unlike( $wire, qr/STATE-PIN-119|vault/, 'no state' );
  unlike( $wire, qr/fan on high|nothing else|unchanged_except|"rules"/, 'no rule' );
  unlike( $wire, qr/stepwise|low only|wrong_solutions|"solution"|alternatives/, 'no solution, alternative or wrong solution' );
  unlike( $wire, qr/untrusted/, 'no untrusted mark' );
};

for my $t (
  [ 'a data: URL', 'Set. See data:image/png;base64,iVBORw0KGgo= for the curve.', 'data-url' ],
  [ 'a base64-like text', 'QUJD' x 300, 'base64-like' ],
) {
  my ( $name, $final, $kind ) = @$t;
  subtest $name.' in the transcript is redacted, the report written' => sub {
    my $file = $out->child( $kind.'.json' );
    my ( $code, $stdout, $err ) = scripted( $file, $final, '--transcript' );
    is( $code, 0, 'exit 0: the case passed, the report did not fail' ) or diag $err;
    like( $stdout, qr/^run-talk c1 #1 passed$/m, '... the case played' );
    ok( -f $file, '... the report is written' ) or return;
    my ($rep) = @{ reps($file) };
    my $tr = $rep->{transcript};
    is( $tr->[0]{content}, 'It is hot in here.', 'normal text stays' );
    is( $tr->[3]{content}, 'fan high', '... the tool output too' );
    ok( exists $tr->[4]{content} && !defined $tr->[4]{content}, 'the image-like text is null' );
    is( $tr->[4]{role}, 'assistant', '... the rest of its message stays' );
    my $bytes = $final;
    utf8::encode($bytes);
    is_deeply( $rep->{redacted}{transcript},
      [ { path => [ 4, 'content' ], kind => $kind, sha256 => sha256_hex($bytes), bytes => length $bytes } ],
      'redacted.transcript names the path, kind, sha256 and bytes' );
    is( $rep->{redacted}{answer}{kind}, $kind, 'the answer is redacted as before' );
    my $read = eval { Langertha::Holmgang::Report->read("$file") };
    ok( $read, 'the report reads back' ) or diag $@;
    is( $read->to_json, path($file)->slurp_raw, '... unchanged' ) if $read;
  };
}

subtest 'a report with a transcript resumes and merges' => sub {
  my $first = $out->child('first.json');
  my ( $code, undef, $err ) = scripted( $first, 'QUJD' x 300, '--transcript' );
  is( $code, 0, 'a run with a redacted transcript' ) or diag $err;

  # resume with the switch: the taken-over repetition keeps its transcript and redaction
  my $again = $out->child('again.json');
  ( $code, undef, $err ) = cli( run => '--suite', $suite, '--target', 'Virtual', '--label', 'scripted',
    '--option', 'script=[]', '--resume', "$first", '--transcript', '--report', "$again" );
  is( $code, 0, '--resume --transcript: exit 0' ) or diag $err;
  is_deeply( reps($again), reps($first), '... the repetition taken over as it was' );

  # resume without the switch: the transcript goes, nothing fails
  my $bare = $out->child('bare.json');
  ( $code, undef, $err ) = cli( run => '--suite', $suite, '--target', 'Virtual', '--label', 'scripted',
    '--option', 'script=[]', '--resume', "$first", '--report', "$bare" );
  is( $code, 0, '--resume without --transcript: exit 0' ) or diag $err;
  my ($rep) = @{ reps($bare) };
  ok( exists $rep->{transcript} && !defined $rep->{transcript}, '... the transcript null' );
  ok( !exists $rep->{redacted}{transcript}, '... and no redaction of a transcript it does not hold' );
  is( $rep->{redacted}{answer}{kind}, 'base64-like', '... the answer redaction stays' );

  # the report command merges the one with and the one without
  my ( $rcode, $rout, $rerr ) = cli( report => "$first", "$bare", '--format', 'json' );
  is( $rcode, 0, 'holmgang report over both: they merge' ) or diag $rerr;
  my $merged = Langertha::Holmgang::Report->merge( map { Langertha::Holmgang::Report->read("$_") } $bare, $first );
  my $m = $merged->runs->[0]{cases}[0]{repetitions}[0];
  is_deeply( $m->{transcript}, reps($first)->[0]{transcript}, '... a null transcript takes the other report\'s' );
  is_deeply( $m->{redacted}, reps($first)->[0]{redacted}, '... with its redaction' );
};

done_testing;
