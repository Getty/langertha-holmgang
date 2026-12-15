#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone );

# Redis-Lesebefehle auf dem Linux-Simulator, wie Redis 7.0.15 (die Version, die
# der Simulator meldet) antwortet.
# Behauptet wird: KEYS, SCAN und redis-cli --scan sehen denselben Bestand (Glob
# wie Redis, gross/klein unterschieden); die Lesebefehle je Typ antworten aus
# dem Bestand und mit WRONGTYPE auf dem falschen Typ; ein Bestand, der die
# Datenbank nicht ganz kennt, macht Aufzaehlungen zur Luecke statt zu einer
# falschen Antwort; redis-server mit einer Datei prueft sie wie Redis.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $data = {
  greeting  => 'hello',
  counter   => '42',
  'sess:1'  => 'a',
  'sess:2'  => 'b',
  'Sess:3'  => 'c',
  queue     => [qw( a b c )],
  'user:1'  => { name => 'alice', age => '30' },
  tags      => { set  => [qw( y x z )] },
  nums      => { set  => [qw( 3 1 2 )] },
  board     => { zset => { alice => 10, bob => 5, carol => 7.5, dave => 0.1 } },
};
my $start = {
  cache => {
    type     => 'linux',
    files    => { '/etc/redis/redis.conf' => { content => "bind 127.0.0.1 -::1\nport 6379\nsave \"\"\n" } },
    services => { 'redis-server' => { active => JSON::MaybeXS::true(), exec => 'redis-server' } },
    redis    => { service => 'redis-server', conf => '/etc/redis/redis.conf', keys => { db0 => 10 }, saved => { db0 => 10 }, data => $data },
  },
};

my $state;
sub fresh { $state = clone($start) }
sub sh {
  my ($cmd) = @_;
  my ( $o, $ok, $gap ) = run_command( $state, 'cache', $cmd );
  return wantarray ? ( $o, $ok, $gap ) : $o;
}
sub gap_ok {
  my ( $cmd, $name ) = @_;
  my ( $o, $ok, $gap ) = sh($cmd);
  ok( $gap && !$ok && $o eq '', $name ) or diag explain [ $o, $ok, $gap ];
}
my $WRONGTYPE = '(error) WRONGTYPE Operation against a key holding the wrong kind of value';

# --- KEYS, SCAN, --scan -------------------------------------------------------
subtest 'KEYS, SCAN und --scan' => sub {
  fresh();
  is( sh(q{redis-cli KEYS 'sess:*'}), qq{1) "sess:1"\n2) "sess:2"}, 'KEYS mit Muster, gross/klein unterschieden' );
  is( sh(q{redis-cli --scan --pattern 'sess:*'}), "sess:1\nsess:2", '--scan --pattern: dieselben Schluessel, einer je Zeile' );
  is( sh('redis-cli --scan'), join( "\n", sort keys %$data ), '--scan ohne Muster: alle' );
  is( sh(q{redis-cli KEYS 'nomatch*'}), '(empty array)', 'kein Treffer' );
  is( sh(q{redis-cli KEYS 's[e]ss:?'}), qq{1) "sess:1"\n2) "sess:2"}, 'Zeichenklasse und ?' );
  is( sh('redis-cli KEYS'), q{(error) ERR wrong number of arguments for 'keys' command}, 'KEYS ohne Muster' );
  is( sh(q{redis-cli --raw KEYS 'sess:*'}), "sess:1\nsess:2", 'KEYS --raw' );
  my @all = sort keys %$data;
  my $i = 0;
  is( sh(q{redis-cli KEYS '*'}), join( "\n", map { $i++; sprintf( '%2d) "%s"', $i, $_ ) } @all ),
    'ab zehn Eintraegen ist die Nummer rechtsbuendig' );

  is( sh('redis-cli SCAN 0 COUNT 3'), join( "\n", '1) "3"', map( {"${_}"} qq{2) 1) "$all[0]"}, qq{   2) "$all[1]"}, qq{   3) "$all[2]"} ) ),
    'SCAN: Cursor und verschachtelte Liste' );
  is( sh('redis-cli SCAN 3 COUNT 100'), join( "\n", '1) "0"', qq{2) 1) "$all[3]"}, map { sprintf( '   %d) "%s"', $_ - 2, $all[$_] ) } 4 .. $#all ),
    'SCAN mit dem Cursor setzt fort und endet mit 0' );
  is( sh(q{redis-cli SCAN 0 MATCH 'sess:*' COUNT 100}), qq{1) "0"\n2) 1) "sess:1"\n   2) "sess:2"}, 'SCAN MATCH' );
  is( sh(q{redis-cli SCAN 0 MATCH 'zz*' COUNT 2}), qq{1) "2"\n2) (empty array)}, 'MATCH filtert nach dem Holen: leere Seite mit Cursor' );
  is( sh('redis-cli SCAN 0 TYPE list COUNT 100'), qq{1) "0"\n2) 1) "queue"}, 'SCAN TYPE' );
  is( sh(q{redis-cli --raw SCAN 0 MATCH 'sess:*' COUNT 100}), "0\nsess:1\nsess:2", 'SCAN --raw' );
  is( sh('redis-cli SCAN abc'), '(error) ERR invalid cursor', 'kein Cursor' );
  is( sh('redis-cli SCAN 0 COUNT 0'), '(error) ERR syntax error', 'COUNT 0' );
  is( sh('redis-cli SCAN 0 FOO 1'), '(error) ERR syntax error', 'unbekannte Option' );
  is( sh('redis-cli SCAN 99'), qq{1) "0"\n2) (empty array)}, 'Cursor hinter dem Ende' );

  is( sh('redis-cli --scan --count 2'), q{Unrecognized option or bad number of args for: '--count'}, '--count kennt redis-cli 7.0 nicht' );
  my ( undef, $ok ) = sh('redis-cli --foo ping');
  ok( !$ok, '... unbekannte Option: Exit 1' );
};

subtest 'RANDOMKEY nur, wenn es nur eine Antwort gibt' => sub {
  fresh();
  gap_ok( 'redis-cli RANDOMKEY', 'mehrere Schluessel: Luecke (Zufall)' );
  is( sh('redis-cli RANDOMKEY x'), q{(error) ERR wrong number of arguments for 'randomkey' command}, 'Stelligkeit' );
  $state->{cache}{redis}{data} = { only => 'one' };
  $state->{cache}{redis}{keys} = { db0 => 1 };
  is( sh('redis-cli RANDOMKEY'), '"only"', 'ein Schluessel' );
  $state->{cache}{redis}{data} = {};
  $state->{cache}{redis}{keys} = { db0 => 0 };
  is( sh('redis-cli RANDOMKEY'), '(nil)', 'leer' );
  is( sh(q{redis-cli KEYS '*'}), '(empty array)', 'KEYS auf leerer Datenbank' );
};

subtest 'unvollstaendiger Bestand: Aufzaehlen ist eine Luecke' => sub {
  fresh();
  $state->{cache}{redis}{keys} = { db0 => 182344 };
  gap_ok( q{redis-cli KEYS 'sess:*'}, 'KEYS' );
  gap_ok( 'redis-cli SCAN 0', 'SCAN' );
  gap_ok( 'redis-cli --scan', '--scan' );
  gap_ok( 'redis-cli LLEN other', 'Lesebefehl auf einem unbekannten Schluessel' );
  is( sh('redis-cli LLEN queue'), '(integer) 3', 'bekannter Schluessel antwortet' );
  gap_ok( 'redis-cli GET other', 'GET auf einen unbekannten Schluessel ebenso' );
  is( sh(q{redis-cli -n 1 KEYS '*'}), '(empty array)', 'leere andere Datenbank' );
};

# --- Lesebefehle je Typ -------------------------------------------------------
subtest 'Strings und TYPE' => sub {
  fresh();
  is( sh('redis-cli STRLEN greeting'), '(integer) 5', 'STRLEN' );
  is( sh('redis-cli STRLEN missing'), '(integer) 0', 'STRLEN ohne Schluessel' );
  is( sh('redis-cli STRLEN queue'), $WRONGTYPE, 'STRLEN auf Liste' );
  is( sh('redis-cli STRLEN a b'), q{(error) ERR wrong number of arguments for 'strlen' command}, 'Stelligkeit' );
  is( sh('redis-cli GET queue'), $WRONGTYPE, 'GET auf Liste' );
  is( sh("redis-cli TYPE $_->[0]"), $_->[1], "TYPE $_->[1]" )
    for [ greeting => 'string' ], [ queue => 'list' ], [ 'user:1' => 'hash' ], [ tags => 'set' ], [ board => 'zset' ], [ missing => 'none' ];
  is( sh('redis-cli EXISTS queue'), '(integer) 1', 'EXISTS auf Liste' );
};

subtest 'Listen' => sub {
  fresh();
  is( sh('redis-cli LLEN queue'), '(integer) 3', 'LLEN' );
  is( sh('redis-cli LLEN greeting'), $WRONGTYPE, 'LLEN auf String: WRONGTYPE' );
  is( sh('redis-cli LLEN missing'), '(integer) 0', 'LLEN ohne Schluessel' );
  is( sh('redis-cli LLEN'), q{(error) ERR wrong number of arguments for 'llen' command}, 'Stelligkeit' );
  is( sh('redis-cli LRANGE queue 0 -1'), qq{1) "a"\n2) "b"\n3) "c"}, 'LRANGE 0 -1' );
  is( sh('redis-cli LRANGE queue -2 10'), qq{1) "b"\n2) "c"}, 'negativer Anfang, Ende hinter der Liste' );
  is( sh('redis-cli LRANGE queue 5 10'), '(empty array)', 'ausserhalb' );
  is( sh('redis-cli LRANGE queue x 1'), '(error) ERR value is not an integer or out of range', 'keine Zahl' );
  is( sh('redis-cli --raw LRANGE queue 0 -1'), "a\nb\nc", 'LRANGE --raw' );
  is( sh('redis-cli LINDEX queue 1'), '"b"', 'LINDEX' );
  is( sh('redis-cli LINDEX queue -1'), '"c"', 'LINDEX negativ' );
  is( sh('redis-cli LINDEX queue 9'), '(nil)', 'LINDEX ausserhalb' );
};

subtest 'Hashes' => sub {
  fresh();
  is( sh('redis-cli HGET user:1 name'), '"alice"', 'HGET' );
  is( sh('redis-cli HGET user:1 nope'), '(nil)', 'HGET ohne Feld' );
  is( sh('redis-cli HGET user:1'), q{(error) ERR wrong number of arguments for 'hget' command}, 'Stelligkeit' );
  is( sh('redis-cli HGETALL user:1'), qq{1) "age"\n2) "30"\n3) "name"\n4) "alice"}, 'HGETALL' );
  is( sh('redis-cli HGETALL missing'), '(empty array)', 'HGETALL ohne Schluessel' );
  is( sh('redis-cli HLEN user:1'), '(integer) 2', 'HLEN' );
  is( sh('redis-cli HKEYS user:1'), qq{1) "age"\n2) "name"}, 'HKEYS' );
  is( sh('redis-cli HVALS user:1'), qq{1) "30"\n2) "alice"}, 'HVALS' );
  is( sh('redis-cli HEXISTS user:1 name'), '(integer) 1', 'HEXISTS' );
  is( sh('redis-cli HEXISTS user:1 nope'), '(integer) 0', 'HEXISTS ohne Feld' );
  is( sh('redis-cli HGET queue x'), $WRONGTYPE, 'HGET auf Liste' );
};

subtest 'Mengen und sortierte Mengen' => sub {
  fresh();
  is( sh('redis-cli SMEMBERS nums'), qq{1) "1"\n2) "2"\n3) "3"}, 'SMEMBERS' );
  is( sh('redis-cli SCARD tags'), '(integer) 3', 'SCARD' );
  is( sh('redis-cli SISMEMBER tags x'), '(integer) 1', 'SISMEMBER' );
  is( sh('redis-cli SISMEMBER tags q'), '(integer) 0', 'SISMEMBER nein' );
  is( sh('redis-cli SCARD queue'), $WRONGTYPE, 'SCARD auf Liste' );
  is( sh('redis-cli ZRANGE board 0 -1'), qq{1) "dave"\n2) "bob"\n3) "carol"\n4) "alice"}, 'ZRANGE nach Punktzahl' );
  is( sh('redis-cli ZRANGE board 0 -1 WITHSCORES'),
    qq{1) "dave"\n2) "0.10000000000000001"\n3) "bob"\n4) "5"\n5) "carol"\n6) "7.5"\n7) "alice"\n8) "10"}, 'WITHSCORES wie Redis' );
  is( sh('redis-cli ZRANGE board 0 1 REV WITHSCORES'), qq{1) "alice"\n2) "10"\n3) "carol"\n4) "7.5"}, 'REV' );
  is( sh('redis-cli ZRANGE board 0'), q{(error) ERR wrong number of arguments for 'zrange' command}, 'Stelligkeit' );
  gap_ok( 'redis-cli ZRANGE board 0 6 BYSCORE', 'BYSCORE: Luecke' );
  is( sh('redis-cli ZCARD board'), '(integer) 4', 'ZCARD' );
  is( sh('redis-cli ZSCORE board carol'), '"7.5"', 'ZSCORE' );
  is( sh('redis-cli ZSCORE board nobody'), '(nil)', 'ZSCORE ohne Mitglied' );
  is( sh('redis-cli --raw ZSCORE board nobody'), '', 'ZSCORE --raw ohne Mitglied' );
};

subtest 'OBJECT ENCODING' => sub {
  fresh();
  $state->{cache}{redis}{data}{long} = 'x' x 45;
  $state->{cache}{redis}{data}{fill} = 'x' x 44;
  $state->{cache}{redis}{data}{z007} = '007';
  $state->{cache}{redis}{keys}{db0} = 13;
  is( sh("redis-cli OBJECT ENCODING $_->[0]"), qq{"$_->[1]"}, "$_->[0]: $_->[1]" ) for [ greeting => 'embstr' ], [ counter => 'int' ],
    [ long => 'raw' ], [ fill => 'embstr' ], [ z007 => 'embstr' ], [ queue => 'quicklist' ], [ 'user:1' => 'listpack' ],
    [ tags => 'hashtable' ], [ nums => 'intset' ], [ board => 'listpack' ];
  is( sh('redis-cli OBJECT ENCODING missing'), '(nil)', 'ohne Schluessel' );
  is( sh('redis-cli OBJECT ENCODING'), q{(error) ERR wrong number of arguments for 'object|encoding' command}, 'Stelligkeit' );
  is( sh('redis-cli OBJECT FOO x'), q{(error) ERR unknown subcommand 'FOO'. Try OBJECT HELP.}, 'unbekannter Unterbefehl' );
  gap_ok( 'redis-cli OBJECT IDLETIME greeting', 'IDLETIME: Luecke' );
};

subtest 'Schreiben auf typisierte Werte' => sub {
  fresh();
  is( sh('redis-cli INCR queue'), $WRONGTYPE, 'INCR auf Liste' );
  is( sh('redis-cli LPUSH greeting x'), $WRONGTYPE, 'LPUSH auf String' );
  is( sh('redis-cli RPUSH queue d e'), '(integer) 5', 'RPUSH haengt an' );
  is( sh('redis-cli LPUSH fresh a b c'), '(integer) 3', 'LPUSH legt eine Liste an' );
  is( sh('redis-cli LRANGE fresh 0 -1'), qq{1) "c"\n2) "b"\n3) "a"}, '... in Redis-Reihenfolge' );
  is( sh('redis-cli HSET user:1 name bob city x'), '(integer) 1', 'HSET zaehlt neue Felder' );
  is( sh('redis-cli HGET user:1 name'), '"bob"', '... und ueberschreibt' );
  is( sh('redis-cli HSET user:1 a'), q{(error) ERR wrong number of arguments for 'hset' command}, 'HSET ungerade' );
  is( sh('redis-cli SET queue str'), 'OK', 'SET ersetzt jeden Typ' );
  is( sh('redis-cli TYPE queue'), 'string', '... TYPE danach' );
  is( $state->{cache}{redis}{keys}{db0}, 11, 'neuer Schluessel zaehlt' );
};

# --- COMMAND, EVAL, Optionen -------------------------------------------------
subtest 'COMMAND, EVAL, redis-cli-Optionen' => sub {
  fresh();
  is( sh('redis-cli COMMAND COUNT'), '(integer) 240', 'COMMAND COUNT wie Redis 7.0.15' );
  gap_ok( 'redis-cli COMMAND INFO get', 'COMMAND INFO: Luecke' );
  gap_ok( q{redis-cli EVAL 'return 1' 0}, 'EVAL: Luecke' );
  gap_ok( 'redis-cli FUNCTION LIST', 'FUNCTION ist ein echter Befehl: Luecke' );
  like( sh('redis-cli FROBNICATE x'), qr/\A\(error\) ERR unknown command 'frobnicate'/, 'unbekannter Befehl' );

  is( sh(q{echo hello | redis-cli -x SET piped}), 'OK', '-x: letztes Argument von stdin' );
  is( sh('redis-cli GET piped'), q{"hello\n"}, '... mit dem Zeilenende, wie redis-cli es zeigt' );
  is( sh('redis-cli --raw STRLEN piped'), '6', '... sechs Bytes' );
  is( sh('redis-cli -r 3 INCR hits'), "(integer) 1\n(integer) 2\n(integer) 3", '-r 3' );
  is( sh('redis-cli -r 2 -i 0.1 PING'), "PONG\nPONG", '-i mit -r' );
  is( sh('redis-cli -i 1 PING'), 'PONG', '-i ohne -r: einmal' );
  is( sh('redis-cli -r 0 PING'), '', '-r 0' );
  gap_ok( 'redis-cli -r -1 PING', '-r -1 (endlos): Luecke' );
  gap_ok( 'redis-cli --bigkeys', '--bigkeys bleibt Luecke' );
  gap_ok( 'redis-cli --csv PING', 'echte, nicht nachgebildete Option: Luecke' );
  is( sh('redis-cli -v'), 'redis-cli 7.0.15', '-v' );
  is( sh('redis-cli -c PING'), 'PONG', '-c am Einzelserver: wie ohne' );
  is( sh(q{redis-cli SET u 'ä"q'}), 'OK', 'SET mit Umlaut und Anfuehrungszeichen' );
  is( sh('redis-cli GET u'), q{"\xc3\xa4\"q"}, '... GET zeigt Bytes und Escapes wie redis-cli' );
  like( sh('redis-cli CONFIG GET *'), qr/\A 1\) "/, 'CONFIG GET * mit mehr als neun Eintraegen: Nummern rechtsbuendig' );
  fresh();    # ein Neustart ohne Sicherung verwirft das eben Geschriebene samt Bestand
  $state->{cache}{files}{'/etc/redis/redis.conf'}{content} .= "requirepass s3cret\n";
  sh('systemctl restart redis-server');
  my ( $so, $sok ) = sh('redis-cli --scan');
  is( $so, 'SCAN error: NOAUTH Authentication required.', '--scan ohne Passwort' );
  ok( !$sok, '... Exit 1' );
  is( sh('redis-cli -a s3cret --no-auth-warning --scan --pattern greet*'), 'greeting', '--scan mit Passwort' );
  my ( $o, $ok ) = sh('redis-cli -h');
  is( $o, q{Unrecognized option or bad number of args for: '-h'}, 'Option ohne Wert' );
  ok( !$ok, '... Exit 1' );
  my $gap;
  ( $o, $ok, $gap ) = sh('redis-cli -as3cret --no-auth-warning PING');
  is( $o, q{Unrecognized option or bad number of args for: '-as3cret'}, '-a mit angehaengtem Passwort kennt redis-cli 7.0 nicht' );
  ok( !$ok && !$gap, '... Exit 1, keine Luecke' );
  is( sh('redis-cli --pass s3cret --no-auth-warning PING'), 'PONG', '--pass' );
  is( sh('redis-cli --user default --pass s3cret --no-auth-warning PING'), 'PONG', '--user mit --pass' );
};

# --- redis-server DATEI -------------------------------------------------------
subtest 'redis-server mit einer Konfigurationsdatei' => sub {
  my $fatal = sub {
    my ( $n, $line, $why ) = @_;
    return join "\n", '', '*** FATAL CONFIG FILE ERROR (Redis 7.0.15) ***', "Reading the configuration file, at line $n", ">>> '$line'", $why;
  };
  my $try = sub {
    my ($text) = @_;
    fresh();
    $state->{cache}{files}{'/tmp/test.conf'} = $text;
    return sh('redis-server /tmp/test.conf');
  };
  my ( $o, $ok ) = $try->("# test\nport 6380\nmaxmemory-polcy allkeys-lru\n");
  is( $o, $fatal->( 3, 'maxmemory-polcy allkeys-lru', 'Bad directive or wrong number of arguments' ), 'unbekannte Direktive' );
  ok( !$ok, '... Exit 1' );
  is( ( $try->("   bind 127.0.0.1\n\tunknownthing  a b\n") )[0], $fatal->( 2, 'unknownthing  a b', 'Bad directive or wrong number of arguments' ),
    'Zeile ohne fuehrenden Leerraum' );
  is( ( $try->("port\n") )[0], $fatal->( 1, 'port', 'wrong number of arguments' ), 'Direktive ohne Wert' );
  is( ( $try->("hz 10 20\n") )[0], $fatal->( 1, 'hz 10 20', 'wrong number of arguments' ), 'zu viele Werte' );
  is( ( $try->("save 900\n") )[0], $fatal->( 1, 'save 900', 'Invalid save parameters' ), 'save ungerade' );
  is( ( $try->("port abc\n") )[0], $fatal->( 1, 'port abc', q{argument couldn't be parsed into an integer} ), 'keine Zahl' );
  is( ( $try->("MaxMemory 1gb\nPORT 70000\n") )[0], $fatal->( 2, 'PORT 70000', 'argument must be between 0 and 65535 inclusive' ),
    'Bereich, Direktiven ohne Gross/klein' );
  is( ( $try->("maxmemory-policy foo\n") )[0],
    $fatal->( 1, 'maxmemory-policy foo',
      'argument(s) must be one of the following: volatile-lru, volatile-lfu, volatile-random, volatile-ttl, allkeys-lru, allkeys-lfu, allkeys-random, noeviction' ),
    'Werteliste in der Reihenfolge von Redis' );
  is( ( $try->("loglevel nothing\n") )[0], $fatal->( 1, 'loglevel nothing', 'argument(s) must be one of the following: debug, verbose, notice, warning' ),
    'loglevel nothing gibt es in 7.0 nicht' );
  my ( undef, undef, $gap ) = $try->("hz 10\nlua-time-limit 5000\nslave-read-only yes\nrename-command FLUSHALL \"\"\nport 6390\n");
  ok( $gap, 'gueltige Datei: Redis startet (Vordergrund) - Luecke' );
  fresh();
  ( undef, undef, $gap ) = sh('redis-server /tmp/nope.conf');
  ok( $gap, 'fehlende Datei: Luecke (Meldung mit PID und Zeit)' );
  ( undef, undef, $gap ) = $try->("include /etc/redis/other.conf\nfoo bar\n");
  ok( $gap, 'Datei mit include: Luecke (Zeilen zaehlen mit der anderen Datei)' );

  fresh();
  $state->{cache}{files}{'/etc/redis/redis.conf'}{content} .= "hz 10\nlatency-monitor-threshold 0\n";
  ( undef, $ok ) = sh('systemctl restart redis-server');
  ok( $ok, 'bekannte, nicht nachgebildete Direktiven verhindern den Start nicht' );
};

done_testing;
