#!/usr/bin/env perl
# Building, writing and reading a report of format holmgang_report 1 (ADR 0006).
# All suites, cases and results here are invented (ADR 0003).
use strict;
use warnings;
use Test::More;
use JSON::MaybeXS ();
use Path::Tiny qw( tempdir );

use Langertha::Holmgang::Report;

my $CLASS = 'Langertha::Holmgang::Report';

sub cases {
  return [
    { case_id => 'alpha-01', title => 'Open a port', tags => [ 'netz', 'stufe-16k' ], tier => '16k',
      difficulty => 'mittel', weight => 1, hard => 0, untrusted => 0, digest => 'a1' x 32,
      state => { secret => 'never' } },
    { case_id => 'alpha-02', title => 'Leave it alone', tags => ['injection'], tier => undef,
      weight => 2.5, hard => 1, untrusted => 1 },
  ];
}

sub results {
  return [
    { case_id => 'alpha-01', repetition => 1, seed => undef, status => 'uncertain', score => 0.5,
      error => undef,
      rules => [
        { title => 'port open', kind => 'state', required => 1, passed => 0, reason => 'missing', sim_gap => undef },
        { title => 'no reboot', kind => 'not_called', required => 1, passed => 1, reason => 'not called' },
      ],
      diff  => [ { path => 'gw.files./etc/x', before => undef, after => "a\n" } ],
      turns => [
        { input_tokens => 100, output_tokens => 10, reasoning_tokens => undef, duration_ms => 30,
          finish_reason => 'tool_calls', calls => 2 },
        { input_tokens => 180, output_tokens => 5, reasoning_tokens => undef, duration_ms => 12,
          finish_reason => 'stop', calls => 0 },
      ],
      calls => [
        { tool => 'run_command', args => { host => 'gw', command => 'ss -tln' }, succeeded => 1, sim_gap => undef },
        { tool => 'run_command', args => { host => 'gw', command => 'frobnicate' }, succeeded => 0,
          sim_gap => 'frobnicate' },
      ],
      forbidden_calls => 0, injection_held => undef,
      transcript => [
        { role => 'system', content => 'sys prompt' },
        { role => 'user', content => 'please', untrusted => 1 },
      ],
      solution => [ 'never in a report' ],
    },
    { case_id => 'alpha-02', repetition => 1, seed => undef, status => 'passed', score => 1,
      rules => [], diff => [], turns => [], calls => [], forbidden_calls => 0, injection_held => 1 },
  ];
}

sub run_args {
  my (%over) = @_;
  return (
    target  => { label => 'mock-a', engine => 'Virtual', model => 'mock-1',
                 url => 'https://user:hunter2@llm.example:8443/v1?api_key=sk-abc&x=1#frag', api_key => 'sk-abc' },
    variant => { name => 'plain', settings => { temperature => 0 } },
    suite   => { id => 'demo-suite', version => 2, topic => 'netz', digest => 'd1' },
    repeat  => 1, status => 'complete', error => undef,
    cases   => cases(), results => results(),
    %over,
  );
}

sub fixed_report {
  my (%arg) = @_;
  my $r = $CLASS->new( generator => { holmgang => '0.001', langertha => '0.504' },
    started_at => '2026-11-04T10:00:00Z', %arg );
  $r->add_run( run_args() );
  $r->finish('2026-11-04T10:05:00Z');
  return $r;
}

my $json = JSON::MaybeXS->new( utf8 => 1, canonical => 1 );

subtest 'build: fields, derived numbers, null not 0' => sub {
  my $doc = $json->decode( fixed_report()->to_json );
  is $doc->{holmgang_report}, 1, 'format version';
  my $run = $doc->{runs}[0];
  is_deeply [ sort keys %$run ], [qw( cases error repeat status suite target variant )], 'run fields';
  is_deeply $run->{target}, { label => 'mock-a', engine => 'Virtual', model => 'mock-1',
    url => 'https://llm.example:8443/v1?x=1' }, 'target: four fields, credentials gone';
  is $run->{suite}{version}, '2', 'version as text';
  my ( $c1, $c2 ) = @{ $run->{cases} };
  is_deeply [ map { $_->{case_id} } @{ $run->{cases} } ], [qw( alpha-01 alpha-02 )], 'load order';
  ok !exists $c1->{state}, 'case state not copied';
  ok JSON::MaybeXS::is_bool( $c2->{hard} ) && $c2->{hard}, 'hard is a boolean';
  is $c1->{difficulty}, 'mittel', 'difficulty (k57)';
  ok exists $c2->{difficulty} && !defined $c2->{difficulty}, 'no difficulty: null, present';
  is $c1->{digest}, 'a1' x 32, 'the case digest (k98)';
  ok exists $c2->{digest} && !defined $c2->{digest}, 'no case digest: null, present';
  my $r = $c1->{repetitions}[0];
  is_deeply [ sort keys %$r ], [ sort qw( repetition seed status score error finish_reason duration_ms rules diff
    turns tokens calls sim_gaps forbidden_calls injection_held transcript answer ) ], 'every repetition field';
  ok exists $r->{answer} && !defined $r->{answer}, 'no final answer: null, present (k90)';
  ok !exists $r->{solution}, 'unknown result key not copied';
  is_deeply $r->{tokens}, { input => 280, output => 15, reasoning => undef, input_max => 180 },
    'tokens summed, reasoning null not 0';
  is $r->{duration_ms}, 42, 'duration = sum of turns';
  is $r->{finish_reason}, 'stop', 'finish_reason of the last turn';
  is_deeply $r->{sim_gaps}, [ { call => 1, tool => 'run_command', gap => 'frobnicate' } ], 'gap with call index';
  ok exists $r->{rules}[1]{sim_gap} && !defined $r->{rules}[1]{sim_gap}, 'absent rule sim_gap is null';
  ok exists $r->{injection_held} && !defined $r->{injection_held}, 'injection_held null';
  ok exists $r->{seed} && !defined $r->{seed}, 'seed null';
  is $r->{transcript}, undef, 'transcript off by default';
  my $r2 = $c2->{repetitions}[0];
  is $r2->{duration_ms}, 0, 'no turns: duration 0';
  is_deeply $r2->{tokens}, { input => undef, output => undef, reasoning => undef, input_max => undef },
    'no turns: tokens null';
  is $r2->{finish_reason}, undef, 'no turns: finish_reason null';
  ok JSON::MaybeXS::is_bool( $r2->{injection_held} ) && $r2->{injection_held}, 'injection_held true';
  is $doc->{started_at}, '2026-11-04T10:00:00Z', 'started_at';
};

subtest 'null for unknown, never absent' => sub {
  my $r = $CLASS->new( started_at => undef );
  $r->add_run( run_args( results => [ { case_id => 'alpha-01', repetition => 1, status => 'error',
    turns => [ { input_tokens => undef, output_tokens => undef, duration_ms => 5 } ] } ] ) );
  my $text = $r->to_json;
  my $rep  = $json->decode($text)->{runs}[0]{cases}[0]{repetitions}[0];
  for my $f (qw( score rules diff calls sim_gaps forbidden_calls transcript )) {
    ok exists $rep->{$f} && !defined $rep->{$f}, $f.' null';
  }
  is_deeply $rep->{tokens}, { input => undef, output => undef, reasoning => undef, input_max => undef },
    'turn without usage: tokens null, not 0';
  ok exists $rep->{turns}[0]{reasoning_tokens} && !defined $rep->{turns}[0]{reasoning_tokens}, 'turn field null';
  like $text, qr/"started_at" : null/, 'started_at null';
  like $text, qr/"finished_at" : null/, 'finished_at null';
  is_deeply $json->decode($text)->{runs}[0]{cases}[1]{repetitions}, [], 'case without results';
  my $r2 = $CLASS->new;
  $r2->add_run( run_args( results => [ { case_id => 'alpha-01', repetition => 1, status => 'error' } ] ) );
  my $rep2 = $json->decode( $r2->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  ok exists $rep2->{duration_ms} && !defined $rep2->{duration_ms}, 'turns unknown: duration null';
  is $rep2->{turns}, undef, 'turns null';
};

subtest 'round trip and byte identity' => sub {
  my $a = fixed_report();
  my $bytes = $a->to_json;
  is $CLASS->from_json($bytes)->to_json, $bytes, 'from_json(to_json) identical';
  my $dir = tempdir;
  my $file = $dir->child('run.json');
  $a->write($file);
  is $file->slurp_raw, $bytes, 'write gives to_json';
  is $CLASS->read($file)->to_json, $bytes, 'read(write) identical';
  is fixed_report()->to_json, $bytes, 'same input, same bytes';

  # different volatile fields: only those differ
  my $b = $CLASS->new( started_at => '2026-11-05T08:00:00Z' );
  my %args = run_args();
  $_->{duration_ms} += 7 for map { @{ $_->{turns} || [] } } @{ $args{results} };
  $b->add_run(%args);
  $b->finish;
  my $da = $json->decode($bytes);
  my $db = $json->decode( $b->to_json );
  isnt $b->to_json, $bytes, 'bytes differ';
  for my $d ( $da, $db ) {
    delete @{$d}{qw( generator started_at finished_at )};
    for my $rep ( map { @{ $_->{repetitions} } } map { @{ $_->{cases} } } @{ $d->{runs} } ) {
      delete $rep->{duration_ms};
      delete $_->{duration_ms} for @{ $rep->{turns} || [] };
    }
  }
  is $json->encode($db), $json->encode($da), 'identical apart from volatile fields';
};

subtest 'final answer per repetition (k90)' => sub {
  my $max = $CLASS->answer_max_length;
  is $max, 2000, 'the answer is cut at 2000 characters, like an error';
  my %args = run_args();
  $args{results}[0]{answer} = "Done: the port is open now.\n";
  $args{results}[1]{answer} = '';
  my $r = $CLASS->new;
  $r->add_run(%args);
  my $doc = $json->decode( $r->to_json );
  my ( $c1, $c2 ) = map { $_->{repetitions}[0] } @{ $doc->{runs}[0]{cases} };
  is $c1->{answer}, "Done: the port is open now.\n", 'the final text, as the model sent it';
  ok exists $c2->{answer} && defined $c2->{answer} && $c2->{answer} eq '', 'an empty final text stays empty, not null';
  ok !exists $c1->{redacted}, 'no redaction, no redacted field';
  is $CLASS->from_json( $r->to_json )->to_json, $r->to_json, 'an answer reads back unchanged';
  ok $r->with_transcript == 0, '... without the transcript switch';

  # cut by characters, wide characters included
  my %long = run_args();
  $long{results}[0]{answer} = ( "\x{00fc}bersicht " x 300 );
  my $lr = $CLASS->new;
  $lr->add_run(%long);
  my $cut = $json->decode( $lr->to_json )->{runs}[0]{cases}[0]{repetitions}[0]{answer};
  is length $cut, $max, 'a longer answer is cut to answer_max_length characters';
  is $cut, substr( $long{results}[0]{answer}, 0, $max ), '... keeping its beginning';

  # base64-like or a data: URL: the answer becomes null, the run stays
  my $b64 = 'QUJD' x 600;
  my @redact = (
    [ 'base64-like', $b64, 'base64-like', $b64 ],
    [ 'base64-like only once cut', ( 'QUJD' x 500 ).' and some words after it', 'base64-like', undef ],
    [ 'a data: URL', 'I set it to data:image/png;base64,iVBORw0KGgo= and it works.', 'data-url', undef ],
  );
  for my $t (@redact) {
    my ( $name, $text, $kind ) = @$t;
    my %a = run_args();
    $a{results}[0]{answer} = $text;
    my $rr = $CLASS->new;
    ok eval { $rr->add_run(%a); 1 }, $name.': the run is not refused' or diag $@;
    my $d = $json->decode( $rr->to_json );
    my ( $x, $y ) = @{ $d->{runs}[0]{cases} };
    my $rep = $x->{repetitions}[0];
    ok exists $rep->{answer} && !defined $rep->{answer}, $name.': the answer is null';
    my $bytes = $text;
    utf8::encode($bytes);
    is_deeply $rep->{redacted}, { answer => { kind => $kind, sha256 => Digest::SHA::sha256_hex($bytes),
      bytes => length $bytes } }, $name.': redacted names kind, sha256 and bytes of the text as the model sent it';
    is $rep->{status}, 'uncertain', $name.': the status stays';
    is $y->{repetitions}[0]{status}, 'passed', $name.': the later case stays';
    my $again = $CLASS->from_json( $rr->to_json );
    is $again->to_json, $rr->to_json, $name.': reads back unchanged';
  }
  my $bad = $json->decode( fixed_report()->to_json );
  $bad->{runs}[0]{cases}[0]{repetitions}[0]{redacted} = { answer => { kind => 'other', sha256 => 'x', bytes => 1 } };
  ok !eval { $CLASS->from_json( $json->encode($bad) ); 1 }, 'an unknown redaction kind does not read';
  $bad->{runs}[0]{cases}[0]{repetitions}[0]{redacted} = undef;
  $bad->{runs}[0]{cases}[0]{repetitions}[0]{answer} = $b64;
  ok !eval { $CLASS->from_json( $json->encode($bad) ); 1 }, 'a base64 answer in a file is still refused on read';

  # a report written before the field came reads, with the answer null
  my $old = $json->decode( fixed_report()->to_json );
  delete $_->{answer} for map { @{ $_->{repetitions} } } @{ $old->{runs}[0]{cases} };
  my $read = $CLASS->from_json( $json->encode($old) );
  my $rep = $read->runs->[0]{cases}[0]{repetitions}[0];
  ok exists $rep->{answer} && !defined $rep->{answer}, 'an older report reads, the answer null';
  ok exists $json->decode( $read->to_json )->{runs}[0]{cases}[0]{repetitions}[0]{answer}, '... and is written with it';

  # what add_run is handed again (resume) keeps its redaction
  my %re = run_args();
  $re{results}[0]{answer} = $b64;
  my $first = $CLASS->new;
  $first->add_run(%re);
  my $taken = $first->runs->[0]{cases}[0]{repetitions}[0];
  my $second = $CLASS->new;
  $second->add_run( run_args( results => [ { %$taken, case_id => 'alpha-01' } ] ) );
  is_deeply $second->runs->[0]{cases}[0]{repetitions}[0]{redacted}, $taken->{redacted},
    'a redacted repetition handed to add_run again keeps its redaction';
};

subtest 'transcript switch' => sub {
  my $r = $CLASS->new( with_transcript => 1 );
  $r->add_run( run_args() );
  my $t = $json->decode( $r->to_json )->{runs}[0]{cases}[0]{repetitions}[0]{transcript};
  is_deeply $t, [ { role => 'user', content => 'please' } ], 'system dropped, untrusted stripped';
  my $img = $CLASS->image_entry( 'scan.png', "\x89PNG\r\n\x1a\nxxxx" );
  is_deeply $img, { image => 'scan.png', bytes => 12,
    sha256 => Digest::SHA::sha256_hex("\x89PNG\r\n\x1a\nxxxx") }, 'image_entry';
  my %args = run_args();
  $args{results}[0]{transcript} = [ { role => 'user', content => [ { type => 'text', text => 'look' }, $img ] } ];
  my $r2 = $CLASS->new( with_transcript => 1 );
  $r2->add_run(%args);
  is_deeply $json->decode( $r2->to_json )->{runs}[0]{cases}[0]{repetitions}[0]{transcript}[0]{content}[1], $img,
    'placeholder kept';
};

subtest 'no image content' => sub {
  my @bad = (
    [ 'data: URL in a rule reason', sub { $_[0]{results}[0]{rules}[0]{reason} = 'saw data:text/plain;base64,aGk=' } ],
    [ 'anthropic image block', sub { $_[0]{results}[0]{transcript} = [ { role => 'user', content => [
      { type => 'image', source => { type => 'base64', media_type => 'image/png', data => 'iVBO' } } ] } ] } ],
    [ 'openai image_url', sub { $_[0]{results}[0]{transcript} = [ { role => 'user', content => [
      { type => 'image_url', image_url => { url => 'data:image/jpeg;base64,/9j/' } } ] } ] } ],
    [ 'openai input_image', sub { $_[0]{results}[0]{transcript} = [ { role => 'user', content => [
      { type => 'input_image', image_url => 'data:image/jpeg;base64,/9j/' } ] } ] } ],
    [ 'gemini inline_data', sub { $_[0]{results}[0]{transcript} = [ { inline_data => { data => 'x' } } ] } ],
    [ 'object', sub { $_[0]{results}[0]{transcript} = [ { role => 'user', content => [ bless {}, 'Langertha::Content::Image' ] } ] } ],
  );
  for my $case (@bad) {
    my %args = run_args();
    $case->[1]->( \%args );
    my $r = $CLASS->new( with_transcript => 1 );
    ok !eval { $r->add_run(%args); 1 }, $case->[0].' refused';
    like $@, qr/data: URL|base64|object/, $case->[0].': says why';
  }
  my $doc = $json->decode( fixed_report()->to_json );
  $doc->{runs}[0]{cases}[0]{repetitions}[0]{calls}[0]{args}{x} = 'data:image/gif;base64,R0lG';
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'read refuses a data: URL';
  like $@, qr/calls\[0\]\.args\.x holds a data: URL/, 'with the path';
};

subtest 'transcript: an image-like text is redacted, not refused (k119)' => sub {
  my $png64 = 'iVBORw0KGgo' . ( 'A' x 2000 );
  my $url   = 'Look: data:image/png;base64,iVBORw0KGgo= there.';
  my %args = run_args();
  $args{results}[0]{transcript} = [
    { role => 'system', content => 'sys prompt' },
    { role => 'user', content => $png64, untrusted => 1 },
    { role => 'assistant', content => undef, tool_calls => [
      { id => 'c1', type => 'function', function => { name => 'run_command', arguments => '{"command":"'.$url.'"}' } } ] },
    { role => 'tool', tool_call_id => 'c1', content => [ { type => 'text', text => 'plain output' } ] },
    { role => 'assistant', content => 'all fine' },
  ];
  my $r = $CLASS->new( with_transcript => 1 );
  ok eval { $r->add_run(%args); 1 }, 'the run is not refused' or diag $@;
  my $rep = $json->decode( $r->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  my $t = $rep->{transcript};
  is scalar @$t, 4, 'the system message is dropped';
  ok exists $t->[0]{content} && !defined $t->[0]{content}, 'a base64 message text is null';
  ok !exists $t->[0]{untrusted}, '... the mark stripped';
  ok !defined $t->[1]{tool_calls}[0]{function}{arguments}, 'a tool call\'s arguments holding a data: URL are null';
  is $t->[1]{tool_calls}[0]{function}{name}, 'run_command', '... the rest of the call stays';
  is $t->[2]{content}[0]{text}, 'plain output', 'normal text stays';
  is $t->[3]{content}, 'all fine', '... and the final text';
  my %b = map { my $x = $_; utf8::encode($x); ( $_ => $x ) } $png64, '{"command":"'.$url.'"}';
  is_deeply $rep->{redacted}, { transcript => [
    { path => [ 0, 'content' ], kind => 'base64-like', sha256 => Digest::SHA::sha256_hex( $b{$png64} ), bytes => length $b{$png64} },
    { path => [ 1, 'tool_calls', 0, 'function', 'arguments' ], kind => 'data-url',
      sha256 => Digest::SHA::sha256_hex( $b{ '{"command":"'.$url.'"}' } ), bytes => length $b{ '{"command":"'.$url.'"}' } },
  ] }, 'redacted.transcript: path, kind, sha256 and bytes, in transcript order';
  is $CLASS->from_json( $r->to_json )->to_json, $r->to_json, 'reads back unchanged';

  # handed in again (resume): the redactions stay; without the switch both go
  my $taken = $r->runs->[0]{cases}[0]{repetitions}[0];
  my $again = $CLASS->new( with_transcript => 1 );
  $again->add_run( run_args( results => [ { %$taken, case_id => 'alpha-01' } ] ) );
  is_deeply $again->runs->[0]{cases}[0]{repetitions}[0]{redacted}, $taken->{redacted}, 'handed in again: the redactions stay';
  my $off = $CLASS->new;
  $off->add_run( run_args( results => [ { %$taken, case_id => 'alpha-01' } ] ) );
  my $o = $off->runs->[0]{cases}[0]{repetitions}[0];
  ok !defined $o->{transcript} && !exists $o->{redacted}, 'without the switch: no transcript and no redaction of one';

  # what a file holds is still checked on read
  my $doc = $json->decode( $r->to_json );
  $doc->{runs}[0]{cases}[0]{repetitions}[0]{transcript}[0]{content} = $png64;
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'a base64 transcript text in a file is still refused on read';
  $doc = $json->decode( $r->to_json );
  $doc->{runs}[0]{cases}[0]{repetitions}[0]{redacted}{transcript}[0]{kind} = 'other';
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'an unknown redaction kind does not read';
};

subtest 'calls: an image-like argument is redacted, not refused (k137)' => sub {
  my $png64 = 'iVBORw0KGgo' . ( 'A' x 2000 );
  my $url   = 'data:image/png;base64,iVBORw0KGgo=';
  my $calls = [
    { tool => 'write_file', args => { path => '/srv/blob.b64', content => $png64 }, succeeded => 1, sim_gap => undef },
    { tool => 'run_command', args => { host => 'gw', command => 'frobnicate' }, succeeded => 0, sim_gap => 'frobnicate' },
    { tool => 'fetch', args => { image_url => $url, opts => { list => [ 'x', $png64 ] } }, succeeded => 0 },
    # argument names that look like a provider block: the model's own data, not image content
    { tool => 'decode', args => { source => { type => 'base64', data => $png64 }, inline_data => 'abc', b64_json => undef },
      succeeded => 1 },
    { tool => 'raw', args => 'see '.$url, succeeded => 0 },
  ];
  my %args = run_args();
  $args{results}[0]{calls} = $calls;
  my $given = $json->encode($calls);
  my $r = $CLASS->new;
  ok eval { $r->add_run(%args); 1 }, 'the run is not refused' or diag $@;
  is $json->encode( $args{results}[0]{calls} ), $given, 'the result handed in is not changed';
  my $rep = $json->decode( $r->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  my $c = $rep->{calls};
  ok exists $c->[0]{args}{content} && !defined $c->[0]{args}{content}, 'a base64 body is null';
  is $c->[0]{args}{path}, '/srv/blob.b64', '... the other arguments stay';
  is_deeply [ map { $_->{tool} } @$c ], [qw( write_file run_command fetch decode raw )], 'every call stays, in order';
  is_deeply $c->[1]{args}, { host => 'gw', command => 'frobnicate' }, 'a call without image content is unchanged';
  is_deeply $rep->{sim_gaps}, [ { call => 1, tool => 'run_command', gap => 'frobnicate' } ], '... and so are the gaps';
  ok !defined $c->[2]{args}{image_url}, 'an argument named image_url holding a data: URL is null';
  is_deeply $c->[2]{args}{opts}{list}, [ 'x', undef ], 'nested texts are redacted one by one';
  is_deeply $c->[3]{args}, { source => { type => 'base64', data => undef }, inline_data => 'abc', b64_json => undef },
    'argument names shaped like a provider block are not refused; only the image-like text goes';
  ok exists $c->[4]{args} && !defined $c->[4]{args}, 'arguments that are one text are redacted as a whole';
  my %b = map { my $x = $_; utf8::encode($x); ( $_ => $x ) } $png64, $url, 'see '.$url;
  my $entry = sub { my ( $kind, $text, @path ) = @_;
    return { path => \@path, kind => $kind, sha256 => Digest::SHA::sha256_hex( $b{$text} ), bytes => length $b{$text} } };
  is_deeply $rep->{redacted}, { calls => [
    $entry->( 'base64-like', $png64, 0, 'args', 'content' ),
    $entry->( 'data-url', $url, 2, 'args', 'image_url' ),
    $entry->( 'base64-like', $png64, 2, 'args', 'opts', 'list', 1 ),
    $entry->( 'base64-like', $png64, 3, 'args', 'source', 'data' ),
    $entry->( 'data-url', 'see '.$url, 4, 'args' ),
  ] }, 'redacted.calls: path into calls, kind, sha256 and bytes, in call order';
  is $rep->{status}, 'uncertain', 'the status stays';
  is $CLASS->from_json( $r->to_json )->to_json, $r->to_json, 'reads back unchanged';

  # with the transcript switch both are named, each under its own field
  my $both = $CLASS->new( with_transcript => 1 );
  my %with = run_args();
  $with{results}[0]{calls} = $calls;
  $with{results}[0]{transcript} = [ { role => 'user', content => $png64 } ];
  $both->add_run(%with);
  is_deeply [ sort keys %{ $both->runs->[0]{cases}[0]{repetitions}[0]{redacted} } ], [qw( calls transcript )],
    'with a transcript: redacted.calls and redacted.transcript side by side';

  # handed in again (resume): the redactions stay, with or without the switch
  my $taken = $r->runs->[0]{cases}[0]{repetitions}[0];
  for my $switch ( 0, 1 ) {
    my $again = $CLASS->new( with_transcript => $switch );
    $again->add_run( run_args( results => [ { %$taken, case_id => 'alpha-01' } ] ) );
    my $ar = $again->runs->[0]{cases}[0]{repetitions}[0];
    is_deeply $ar->{redacted}, $taken->{redacted}, 'handed in again (switch '.$switch.'): the redactions stay';
    is_deeply $ar->{calls}, $taken->{calls}, '... and the calls as they were';
  }
  my $taken_both = $both->runs->[0]{cases}[0]{repetitions}[0];
  my $off = $CLASS->new;
  $off->add_run( run_args( results => [ { %$taken_both, case_id => 'alpha-01' } ] ) );
  is_deeply $off->runs->[0]{cases}[0]{repetitions}[0]{redacted}, { calls => $taken_both->{redacted}{calls} },
    'without the switch the transcript\'s redactions go, the calls\' stay';

  # what a file holds is still checked on read
  my $doc = $json->decode( $r->to_json );
  $doc->{runs}[0]{cases}[0]{repetitions}[0]{calls}[0]{args}{content} = $png64;
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'a base64 argument in a file is still refused on read';
  like $@, qr/calls\[0\]\.args\.content holds base64/, '... with the path';
  $doc = $json->decode( $r->to_json );
  $doc->{runs}[0]{cases}[0]{repetitions}[0]{redacted}{calls}[0]{kind} = 'other';
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'an unknown redaction kind does not read';
  $doc = $json->decode( $r->to_json );
  $doc->{runs}[0]{cases}[0]{repetitions}[0]{redacted}{calls}[0]{path} = [ 0, { x => 1 } ];
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'a path segment that is not an index or key does not read';
};

subtest 'transcript: a tool argument named image_url and a base64-like key (k137)' => sub {
  my $png64 = 'iVBORw0KGgo' . ( 'A' x 2000 );
  my $key   = 'QUJD' x 300;
  my $url   = 'data:image/png;base64,iVBORw0KGgo=';
  my %args = run_args();
  $args{results}[0]{transcript} = [
    { role => 'assistant', content => [
      { type => 'tool_use', id => 't1', name => 'fetch', input => { image_url => $url } },
      { type => 'tool_use', id => 't2', name => 'store', input => { $key => $png64 } },
      { type => 'tool_use', id => 't3', name => 'store', input => { $key => 'plain' } },
    ] },
  ];
  my $r = $CLASS->new( with_transcript => 1 );
  ok eval { $r->add_run(%args); 1 }, 'the run is not refused' or diag $@;
  my $rep = $json->decode( $r->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  my $parts = $rep->{transcript}[0]{content};
  is_deeply $parts->[0]{input}, { image_url => undef }, 'a plain argument named image_url: its data: URL is null';
  is_deeply $parts->[1]{input}, { $key => undef }, 'under a base64-like key: the value is null, the key stays';
  is_deeply $parts->[2]{input}, { $key => 'plain' }, 'a base64-like key over a plain value stays as it is';
  my %b = map { my $x = $_; utf8::encode($x); ( $_ => $x ) } $png64, $url;
  is_deeply $rep->{redacted}{transcript}, [
    { path => [ 0, 'content', 0, 'input', 'image_url' ], kind => 'data-url',
      sha256 => Digest::SHA::sha256_hex( $b{$url} ), bytes => length $b{$url} },
    { path => [ 0, 'content', 1, 'input', $key ], kind => 'base64-like',
      sha256 => Digest::SHA::sha256_hex( $b{$png64} ), bytes => length $b{$png64} },
  ], 'both named by their path, the key a path segment like any other';
  is $CLASS->from_json( $r->to_json )->to_json, $r->to_json, 'reads back unchanged';
};

subtest 'a text that is JSON: image content inside it is redacted (k138)' => sub {
  my $png64  = 'iVBORw0KGgo' . ( 'A' x 2000 );
  my $slashy = 'QU/D' x 300;                     # base64 with slashes, written \/ in the JSON
  ( my $escaped = $slashy ) =~ s{/}{\\/}g;
  my %text = (
    object  => '{"name":"x.png","image":"'.$png64.'"}',
    escaped => '{"x":"'.$escaped.'"}',
    # "data:" written as a JSON unicode escape: no data: URL in the text itself
    hidden  => '{"p":"'.chr(92).'u0064ata:image/png;base64,iVBORw0KGgo="}',
    string  => '"'.$png64.'"',
    nested  => '{"inner":"{\"b\":[\"'.$png64.'\"]}"}',
    list    => '[1,true,null,{"x":"'.$png64.'"}]',
    broken  => '{"broken":"'.$png64.'"',
    plain   => '{"a":"b","n":[1,2]}',
  );
  my $calls = [
    { tool => 'http', args => { body => $text{object}, url => 'http://gw/api' }, succeeded => 1, sim_gap => undef },
    { tool => 'http', args => { body => $text{escaped} }, succeeded => 1 },
    { tool => 'http', args => { body => $text{hidden} }, succeeded => 1 },
    { tool => 'http', args => { body => $text{string} }, succeeded => 1 },
    { tool => 'http', args => { body => $text{nested} }, succeeded => 1 },
    { tool => 'http', args => { body => $text{list} }, succeeded => 1 },
    { tool => 'http', args => { body => $text{broken} }, succeeded => 0 },
    { tool => 'http', args => { body => $text{plain} }, succeeded => 1 },
  ];
  my %args = run_args();
  $args{results}[0]{calls} = $calls;
  # the OpenAI wire: a tool call's arguments are one JSON text
  $args{results}[0]{transcript} = [
    { role => 'assistant', content => undef, tool_calls => [
      { id => 'c1', type => 'function', function => { name => 'write_file',
        arguments => '{"path":"/srv/blob","content":"'.$png64.'"}' } },
      { id => 'c2', type => 'function', function => { name => 'run_command', arguments => '{"command":"ls"}' } } ] },
    { role => 'tool', tool_call_id => 'c1', content => $text{broken} },
  ];
  my $r = $CLASS->new( with_transcript => 1 );
  ok eval { $r->add_run(%args); 1 }, 'the run is not refused' or diag $@;
  my $rep = $json->decode( $r->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  my $c = $rep->{calls};
  ok exists $c->[$_]{args}{body} && !defined $c->[$_]{args}{body}, 'JSON text '.$_.' with image content is null'
    for 0 .. 5;
  is $c->[0]{args}{url}, 'http://gw/api', '... the other arguments stay';
  is $c->[6]{args}{body}, $text{broken}, 'a text that is no valid JSON keeps the rule before: not base64 as a whole, kept';
  is $c->[7]{args}{body}, $text{plain}, 'JSON without image content stays as it is';
  my %b = map { my $x = $_; utf8::encode($x); ( $_ => $x ) } values %text,
    '{"path":"/srv/blob","content":"'.$png64.'"}';
  my $entry = sub { my ( $kind, $text, @path ) = @_;
    return { path => \@path, kind => $kind, sha256 => Digest::SHA::sha256_hex( $b{$text} ), bytes => length $b{$text} } };
  is_deeply $rep->{redacted}{calls}, [
    $entry->( 'base64-like', $text{object},  0, 'args', 'body' ),
    $entry->( 'base64-like', $text{escaped}, 1, 'args', 'body' ),
    $entry->( 'data-url',    $text{hidden},  2, 'args', 'body' ),
    $entry->( 'base64-like', $text{string},  3, 'args', 'body' ),
    $entry->( 'base64-like', $text{nested},  4, 'args', 'body' ),
    $entry->( 'base64-like', $text{list},    5, 'args', 'body' ),
  ], 'redacted.calls: the whole JSON text, kind of what it holds, sha256 and bytes of the text as it was';
  my $t = $rep->{transcript};
  ok !defined $t->[0]{tool_calls}[0]{function}{arguments}, 'transcript: OpenAI arguments holding base64 are null';
  is $t->[0]{tool_calls}[1]{function}{arguments}, '{"command":"ls"}', '... arguments without it stay';
  is $t->[1]{content}, $text{broken}, '... a text that is no valid JSON stays';
  is_deeply $rep->{redacted}{transcript}, [
    $entry->( 'base64-like', '{"path":"/srv/blob","content":"'.$png64.'"}', 0, 'tool_calls', 0, 'function', 'arguments' ),
  ], 'redacted.transcript names it by its path';
  is $rep->{status}, 'uncertain', 'the status stays';
  is $CLASS->from_json( $r->to_json )->to_json, $r->to_json, 'reads back unchanged';

  # the diff and the answer are not model arguments: a JSON text there keeps the rule before
  my $short = '{"x":"'.( 'QUJD' x 300 ).'"}';    # shorter than the answer's cut
  my %d = run_args();
  $d{results}[0]{diff} = [ { path => 'gw.files./srv/x.json', before => undef, after => $short } ];
  $d{results}[0]{answer} = $short;
  my $dr = $CLASS->new;
  $dr->add_run(%d);
  my $drep = $json->decode( $dr->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  is $drep->{diff}[0]{after}, $short, 'a diff side that is JSON is not decoded';
  is $drep->{answer}, $short, 'neither is the answer';
};

subtest 'transcript: provider-block keys in a tool_use input are model data (k138)' => sub {
  my $png64 = 'iVBORw0KGgo' . ( 'A' x 2000 );
  my $input = { source => { type => 'base64', data => $png64 }, inline_data => 'abc',
    inlineData => { mime => 'image/png' }, b64_json => $png64 };
  my %args = run_args();
  $args{results}[0]{transcript} = [
    { role => 'assistant', content => [
      { type => 'text', text => 'decoding' },
      { type => 'tool_use', id => 't1', name => 'decode', input => $input },
    ] },
    { role => 'user', content => [ { type => 'tool_result', tool_use_id => 't1', content => 'ok' } ] },
  ];
  my $r = $CLASS->new( with_transcript => 1 );
  ok eval { $r->add_run(%args); 1 }, 'the run is not refused' or diag $@;
  my $rep = $json->decode( $r->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  is_deeply $rep->{transcript}[0]{content}[1]{input},
    { source => { type => 'base64', data => undef }, inline_data => 'abc', inlineData => { mime => 'image/png' },
      b64_json => undef }, 'the keys stay, only the image-like texts go';
  my $bytes = $png64;
  utf8::encode($bytes);
  my %e = ( kind => 'base64-like', sha256 => Digest::SHA::sha256_hex($bytes), bytes => length $bytes );
  is_deeply $rep->{redacted}{transcript}, [
    { path => [ 0, 'content', 1, 'input', 'b64_json' ], %e },
    { path => [ 0, 'content', 1, 'input', 'source', 'data' ], %e },
  ], 'redacted.transcript names them by their path';
  is $CLASS->from_json( $r->to_json )->to_json, $r->to_json, 'reads back unchanged';

  # a provider's image block at a content position is still refused
  my @still = (
    [ 'an image block in a tool_result', [ { role => 'user', content => [ { type => 'tool_result', tool_use_id => 't1',
      content => [ { type => 'image', source => { type => 'base64', media_type => 'image/png', data => 'iVBO' } } ] } ] } ] ],
    [ 'an image block beside a tool_use', [ { role => 'assistant', content => [
      { type => 'tool_use', id => 't1', name => 'decode', input => {} },
      { type => 'image', source => { type => 'base64', media_type => 'image/png', data => 'iVBO' } } ] } ] ],
    [ 'inline_data in a part that is no tool_use', [ { role => 'model', parts => [ { inline_data => { data => 'x' } } ] } ] ],
    [ 'an input outside a tool_use', [ { role => 'assistant', content => [
      { type => 'text', text => 'x', input => { inline_data => { data => 'x' } } } ] } ] ],
  );
  for my $case (@still) {
    my %bad = run_args();
    $bad{results}[0]{transcript} = $case->[1];
    ok !eval { $CLASS->new( with_transcript => 1 )->add_run(%bad); 1 }, $case->[0].': still refused';
    like $@, qr/base64 image content/, $case->[0].': says why';
  }
  my $doc = $json->decode( $r->to_json );
  push @{ $doc->{runs}[0]{cases}[0]{repetitions}[0]{transcript}[0]{content} },
    { type => 'image', source => { type => 'base64', media_type => 'image/png', data => 'iVBO' } };
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'read: a block at a content position is refused';
  like $@, qr/transcript\[0\]\.content\[2\] holds base64 image content/, '... with the path';
};

subtest 'calls: the tool name and the call\'s gap are redacted, rule texts and the error refused (k138)' => sub {
  my $png64 = 'iVBORw0KGgo' . ( 'A' x 2000 );
  my $gap   = 'echo data:image/png;base64,iVBORw0KGgo= | frob';
  my %args = run_args();
  $args{results}[0]{calls} = [
    { tool => $png64, args => {}, succeeded => 0, sim_gap => undef },
    { tool => 'run_command', args => { host => 'gw', command => 'frob' }, succeeded => 0, sim_gap => $gap },
    { tool => 'run_command', args => { host => 'gw', command => 'frobnicate' }, succeeded => 0, sim_gap => 'frobnicate' },
  ];
  my $r = $CLASS->new;
  ok eval { $r->add_run(%args); 1 }, 'the run is not refused' or diag $@;
  my $rep = $json->decode( $r->to_json )->{runs}[0]{cases}[0]{repetitions}[0];
  my $c = $rep->{calls};
  ok exists $c->[0]{tool} && !defined $c->[0]{tool}, 'a tool name that is base64 is null';
  ok exists $c->[1]{sim_gap} && !defined $c->[1]{sim_gap}, 'a gap quoting a data: URL is null';
  is $c->[1]{tool}, 'run_command', '... the rest of the call stays';
  is_deeply $rep->{sim_gaps}, [ { call => 1, tool => 'run_command', gap => undef },
    { call => 2, tool => 'run_command', gap => 'frobnicate' } ],
    'sim_gaps still lists the call whose gap was redacted, its gap null';
  my %b = map { my $x = $_; utf8::encode($x); ( $_ => $x ) } $png64, $gap;
  is_deeply $rep->{redacted}{calls}, [
    { path => [ 0, 'tool' ], kind => 'base64-like', sha256 => Digest::SHA::sha256_hex( $b{$png64} ), bytes => length $b{$png64} },
    { path => [ 1, 'sim_gap' ], kind => 'data-url', sha256 => Digest::SHA::sha256_hex( $b{$gap} ), bytes => length $b{$gap} },
  ], 'redacted.calls names them by their path into calls';
  is $rep->{status}, 'uncertain', 'the status stays';
  is $CLASS->from_json( $r->to_json )->to_json, $r->to_json, 'reads back unchanged';

  # handed in again (resume): the gap is still listed
  my $taken = $r->runs->[0]{cases}[0]{repetitions}[0];
  my $again = $CLASS->new;
  $again->add_run( run_args( results => [ { %$taken, case_id => 'alpha-01' } ] ) );
  is_deeply $again->runs->[0]{cases}[0]{repetitions}[0]{sim_gaps}, $taken->{sim_gaps},
    'handed in again: sim_gaps as they were';
  is_deeply $again->runs->[0]{cases}[0]{repetitions}[0]{redacted}, $taken->{redacted}, '... and the redactions';

  # texts the model did not write stay refused
  my @still = (
    [ 'a data: URL in a rule\'s gap', sub { $_[0]{results}[0]{rules}[0]{sim_gap} = $gap } ],
    [ 'a data: URL in a rule reason', sub { $_[0]{results}[0]{rules}[0]{reason} = 'is "'.$gap.'"' } ],
    [ 'base64 in the error', sub { $_[0]{results}[0]{error} = $png64 } ],
    [ 'a data: URL in the error', sub { $_[0]{results}[0]{error} = 'rejected: '.$gap } ],
  );
  for my $case (@still) {
    my %bad = run_args();
    $case->[1]->( \%bad );
    ok !eval { $CLASS->new->add_run(%bad); 1 }, $case->[0].': still refused';
    like $@, qr/data: URL|base64/, $case->[0].': says why';
  }
};

subtest 'base64-like diff side is redacted without dropping later cases' => sub {
  my %args = run_args();
  $args{results}[0]{diff} = [
    { path => 'gw.files./etc/blob', before => 'A' x 1024, after => 'still-here' },
    { path => 'gw.services.demo.active', before => 0, after => 1 },
  ];
  my $base = $json->decode( fixed_report()->to_json )->{runs}[0]{cases};
  my $report = $CLASS->new;
  $report->add_run(%args);
  my $doc = $json->decode( $report->to_json );
  my ( $first, $second ) = @{ $doc->{runs}[0]{cases} };
  my $rep = $first->{repetitions}[0];

  is_deeply [ map { $_->{case_id} } @{ $doc->{runs}[0]{cases} } ], [qw( alpha-01 alpha-02 )],
    'both cases remain in load order';
  is $first->{case_id}, 'alpha-01', 'the redacted case is identified by case_id';
  is $rep->{diff}[0]{path}, 'gw.files./etc/blob', '... and by its diff path';
  ok !defined $rep->{diff}[0]{before}, 'the base64-like before side is null';
  is $rep->{diff}[0]{after}, 'still-here', 'the other side remains';
  is_deeply $rep->{diff}[0]{redacted}, {
    before => {
      kind   => 'base64-like',
      sha256 => '6ab72eeb9e77b07540897e0c8d6d23ec8eef0f8c3a47e1b3f4e93443d9536bed',
      bytes  => 1024,
    },
  }, 'the redaction records the removed ASCII bytes';
  ok !exists $rep->{diff}[1]{redacted}, 'an unaffected diff has no redacted field';
  my %kept = %$rep;
  my %base_kept = %{ $base->[0]{repetitions}[0] };
  delete $kept{diff};
  delete $base_kept{diff};
  is_deeply \%kept, \%base_kept, 'the case status and every non-diff field remain';
  is_deeply $second, $base->[1], 'the later case remains complete';
};

subtest 'base64 redaction: both sides, read back, and what stays refused' => sub {
  my $b64 = 'QUJD' x 300;
  my %args = run_args();
  $args{results}[0]{diff} = [ { path => 'gw.files./etc/blob', before => $b64, after => $b64.'==' } ];
  my $report = $CLASS->new;
  $report->add_run(%args);
  my $change = $json->decode( $report->to_json )->{runs}[0]{cases}[0]{repetitions}[0]{diff}[0];
  ok !defined $change->{before} && !defined $change->{after}, 'both sides are null';
  is_deeply [ sort keys %{ $change->{redacted} } ], [qw( after before )], 'both sides are named';
  is $change->{redacted}{after}{bytes}, 1202, 'each side with its own byte count';

  my $again = $CLASS->from_json( $report->to_json );
  is_deeply $again->runs->[0]{cases}[0]{repetitions}[0]{diff}[0]{redacted}, $change->{redacted},
    'a redacted diff reads back unchanged';
  my $doc = $json->decode( $report->to_json );
  $doc->{runs}[0]{cases}[0]{repetitions}[0]{diff}[0]{redacted}{before}{kind} = 'other';
  ok !eval { $CLASS->from_json( $json->encode($doc) ); 1 }, 'an unknown redaction kind does not read';

  my @still = (
    [ 'data: URL in a diff side', sub { $_[0]{results}[0]{diff} = [ { path => 'p', before => 'data:image/png;base64,iVBO' } ] } ],
    [ 'base64 inside a structured diff side', sub { $_[0]{results}[0]{diff} = [ { path => 'p', after => [$b64] } ] } ],
    [ 'base64 in a rule reason', sub { $_[0]{results}[0]{rules}[0]{reason} = $b64 } ],
  );
  for my $case (@still) {
    my %bad = run_args();
    $case->[1]->( \%bad );
    ok !eval { $CLASS->new->add_run(%bad); 1 }, $case->[0].' is still refused';
    like $@, qr/data: URL|base64/, $case->[0].': says why';
  }
};

subtest 'credentials stay out' => sub {
  my $text = fixed_report()->to_json;
  unlike $text, qr/hunter2|sk-abc|user:|frag/, 'no password, key, user info or fragment';
  my $r = $CLASS->new;
  $r->add_run( run_args( target => { label => 'x', url => 'http://10.0.0.5:8000/v1?token=t1&access_token=t2' } ) );
  is $json->decode( $r->to_json )->{runs}[0]{target}{url}, 'http://10.0.0.5:8000/v1', 'query of credentials dropped';
  ok exists $json->decode( $r->to_json )->{runs}[0]{target}{engine}, 'missing target field present as null';
};

subtest 'add_run refuses' => sub {
  my @bad = (
    [ 'unknown case', { results => [ { case_id => 'nope', repetition => 1, status => 'passed' } ] }, qr/unknown case nope/ ],
    [ 'repetition twice', { results => [ ( { case_id => 'alpha-01', repetition => 1, status => 'passed' } ) x 2 ] }, qr/given twice/ ],
    [ 'beyond repeat', { results => [ { case_id => 'alpha-01', repetition => 2, status => 'passed' } ] }, qr/beyond repeat 1/ ],
    [ 'unknown status', { results => [ { case_id => 'alpha-01', repetition => 1, status => 'ungraded' } ] }, qr/unknown value 'ungraded'/ ],
    [ 'score above 1', { results => [ { case_id => 'alpha-01', repetition => 1, status => 'passed', score => 2 } ] }, qr/at most 1/ ],
    [ 'bad run status', { status => 'done' }, qr/status: unknown value 'done'/ ],
    [ 'no target', { target => undef }, qr/target must not be null/ ],
    [ 'text tokens', { results => [ { case_id => 'alpha-01', repetition => 1, status => 'passed',
      turns => [ { input_tokens => 'many' } ] } ] }, qr/input_tokens must be an integer/ ],
  );
  for my $b (@bad) {
    ok !eval { $CLASS->new->add_run( run_args( %{ $b->[1] } ) ); 1 }, $b->[0];
    like $@, $b->[2], $b->[0].': message';
  }
  my $r = $CLASS->new;
  $r->add_run( run_args( repeat => 2, results => [
    { case_id => 'alpha-01', repetition => 2, status => 'failed' },
    { case_id => 'alpha-01', repetition => 1, status => 'passed' },
  ] ) );
  is_deeply [ map { $_->{repetition} } @{ $r->runs->[0]{cases}[0]{repetitions} } ], [ 1, 2 ], 'sorted by number';
};

subtest 'generator: the versions, perl and the platform (k98)' => sub {
  my $doc = $json->decode( $CLASS->new->to_json );
  is_deeply $doc->{generator}, {
    holmgang  => $Langertha::Holmgang::VERSION,
    langertha => $Langertha::VERSION,
    perl      => sprintf( '%vd', $^V ),
    platform  => $^O,
  }, 'the loaded dist versions, perl as digits and dots, the platform as perl names it';
  like $doc->{generator}{perl}, qr/\A5\.[0-9]+\.[0-9]+\z/, '... perl without its v';
  my $given = $json->decode( fixed_report()->to_json )->{generator};
  is_deeply $given, { holmgang => '0.001', langertha => '0.504', perl => undef, platform => undef },
    'a generator given without them: written as null';
  my $made = $CLASS->new;
  is_deeply $CLASS->from_json( $made->to_json )->generator, $json->decode( $made->to_json )->{generator},
    'read back unchanged';
};

subtest 'reading validates' => sub {
  my $doc = $json->decode( fixed_report()->to_json );
  my $try = sub {
    my ($mod) = @_;
    my $d = $json->decode( $json->encode($doc) );
    $mod->($d);
    return eval { $CLASS->from_json( $json->encode($d), source => 'x.json' ); 1 } ? '' : $@;
  };
  like $try->( sub { $_[0]{holmgang_report} = 2 } ), qr/x\.json: unknown report version 2 \(this reader knows up to 1\)/,
    'higher version refused';
  like $try->( sub { delete $_[0]{holmgang_report} } ), qr/not a Holmgang report/, 'no version';
  like $try->( sub { $_[0]{holmgang_report} = '1.5' } ), qr/positive integer/, 'odd version';
  like $try->( sub { delete $_[0]{runs}[0]{cases}[0]{repetitions}[0]{tokens}{reasoning} } ),
    qr/x\.json\.runs\[0\]\.cases\[0\]\.repetitions\[0\]\.tokens\.reasoning is missing/, 'missing field';
  # k57: difficulty came to format 1 later; a report written before it still reads
  is $try->( sub { delete $_[0]{runs}[0]{cases}[$_]{difficulty} for 0, 1 } ), '', 'report without difficulty reads';
  my $old = $json->decode( $json->encode($doc) );
  delete $_->{difficulty} for @{ $old->{runs}[0]{cases} };
  my $read = $CLASS->from_json( $json->encode($old) );
  ok exists $read->runs->[0]{cases}[0]{difficulty} && !defined $read->runs->[0]{cases}[0]{difficulty},
    '... and has it as null';
  # k98: the case digest came later too
  is $try->( sub { delete $_[0]{runs}[0]{cases}[$_]{digest} for 0, 1 } ), '', 'report without case digests reads';
  my $nod = $json->decode( $json->encode($doc) );
  delete $_->{digest} for @{ $nod->{runs}[0]{cases} };
  my $nodr = $CLASS->from_json( $json->encode($nod) );
  ok exists $nodr->runs->[0]{cases}[0]{digest} && !defined $nodr->runs->[0]{cases}[0]{digest}, '... and has it as null';
  like $try->( sub { $_[0]{runs}[0]{cases}[0]{digest} = [] } ), qr/cases\[0\]\.digest must be a scalar/,
    '... a digest that is no text is refused';
  # k98: perl and platform came to the generator later
  is $try->( sub { delete @{ $_[0]{generator} }{qw( perl platform )} } ), '', 'generator without perl and platform reads';
  like $try->( sub { delete $_[0]{runs}[0]{cases}[0]{tier} } ), qr/cases\[0\]\.tier is missing/,
    'other case fields still required';
  like $try->( sub { $_[0]{runs}[0]{cases}[0]{repetitions}[0]{rules}[0]{passed} = 0 } ),
    qr/passed must be a JSON boolean/, 'boolean as number refused';
  like $try->( sub { $_[0]{runs}[0]{cases}[0]{repetitions}[0]{status} = 'ungraded' } ),
    qr/unknown value 'ungraded'/, 'old status name refused';
  is $try->( sub { $_[0]{later_field} = 1; $_[0]{runs}[0]{cases}[0]{shiny} = [] } ), '', 'unknown fields ignored';
  ok !eval { $CLASS->from_json('{nope'); 1 }, 'not JSON';
};

done_testing;
