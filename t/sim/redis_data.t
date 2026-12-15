#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone need_parts );

# Der Bestand (data) des Redis-Simulators, wie Redis 7.0.15 antwortet.
# Behauptet wird: DEL zaehlt jeden vorhandenen Schluessel als geloescht, auch
# einen mit dem Wert "0" oder ""; jede Datenbank (redis-cli -n N, -u …/N) hat
# ihren eigenen Bestand - was in einer geschrieben wird, liest keine andere;
# FLUSHALL und FLUSHDB leeren den Bestand mit; INCR, INCRBY, DECR und DECRBY
# rechnen nur mit ganzen Zahlen und melden sonst den Fehler von Redis; kennt
# der Bestand die Datenbank nicht ganz, ist ein Zugriff auf einen Schluessel
# ausserhalb des Bestands eine Luecke - lesend wie schreibend, Fehler in den
# Argumenten bleiben Fehler; redis-cli -n liest die Nummer wie atoi
# und waehlt eine Datenbank ausserhalb von databases nicht (SELECT scheitert,
# der Befehl laeuft auf Datenbank 0); SET NX/XX/GET und die Ablaufzeit wie
# Redis; FLUSHALL/FLUSHDB nehmen nur ASYNC|SYNC, FLUSHALL sichert mit
# Sicherungspunkten sofort; GET/EXISTS/TTL/TYPE pruefen die Stelligkeit, EXISTS
# zaehlt jeden genannten Schluessel; ein gescheitertes AUTH von redis-cli (auch
# der leere Benutzer aus redis://:pw@) meldet den Fehler und der Befehl laeuft
# ohne Anmeldung auf Datenbank 0.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $start = {
  cache => {
    type     => 'linux',
    files    => { '/etc/redis/redis.conf' => { content => "bind 127.0.0.1 -::1\nport 6379\nsave \"\"\n" } },
    services => { 'redis-server' => { active => JSON::MaybeXS::true(), exec => 'redis-server' } },
    redis    => { service => 'redis-server', conf => '/etc/redis/redis.conf', keys => { db0 => 1 }, saved => { db0 => 1 },
      data => { shared => 'zero' } },
  },
};

my $state;
sub fresh { $state = clone($start) }
sub sh {
  my ($cmd) = @_;
  my ( $o, $ok, $gap ) = run_command( $state, 'cache', $cmd );
  return wantarray ? ( $o, $ok, $gap ) : $o;
}
sub R { $state->{cache}{redis} }
sub gap_ok {
  my ( $cmd, $name ) = @_;
  my ( $o, $ok, $gap ) = sh($cmd);
  ok( $gap && !$ok && $o eq '', $name ) or diag explain [ $o, $ok, $gap ];
}
my $NOTINT    = '(error) ERR value is not an integer or out of range';
my $WRONGTYPE = '(error) WRONGTYPE Operation against a key holding the wrong kind of value';
my $NODB      = 'SELECT %s failed: ERR DB index is out of range';

subtest 'DEL: vorhanden ist vorhanden, auch mit dem Wert "0" oder ""' => sub {
  fresh();
  is( sh('redis-cli SET k 0'), 'OK', 'SET k 0' );
  is( sh('redis-cli DEL k'), '(integer) 1', 'DEL zaehlt den Schluessel mit "0"' );
  is( sh('redis-cli GET k'), '(nil)', '... danach ist er weg' );
  is( sh('redis-cli EXISTS k'), '(integer) 0', '... EXISTS sieht das ebenso' );
  is( R()->{keys}{db0}, 1, '... Schluesselzahl wieder wie vorher' );

  is( sh(q{redis-cli SET e ''}), 'OK', 'SET e ""' );
  is( sh('redis-cli EXISTS e'), '(integer) 1', 'leerer Wert existiert' );
  is( sh('redis-cli DEL e'), '(integer) 1', 'DEL zaehlt den Schluessel mit ""' );
  is( sh('redis-cli GET e'), '(nil)', '... danach ist er weg' );

  sh('redis-cli SET z 0');
  is( sh('redis-cli DEL z z missing'), '(integer) 1', 'doppelt genannt und fehlend: einmal geloescht' );
  is( R()->{deleted}, 3, 'deleted zaehlt jeden geloeschten Schluessel' );
  is( R()->{keys}{db0}, 1, 'Schluesselzahl stimmt' );
};

subtest 'GET, EXISTS, TYPE, STRLEN auf "0" und ""' => sub {
  fresh();
  sh('redis-cli SET n 0');
  sh(q{redis-cli SET e ''});
  is( sh('redis-cli GET n'), '"0"', 'GET "0"' );
  is( sh('redis-cli GET e'), '""', 'GET ""' );
  is( sh('redis-cli TYPE n'), 'string', 'TYPE "0"' );
  is( sh('redis-cli TYPE e'), 'string', 'TYPE ""' );
  is( sh('redis-cli EXISTS n'), '(integer) 1', 'EXISTS "0"' );
  is( sh('redis-cli STRLEN e'), '(integer) 0', 'STRLEN ""' );
  is( sh('redis-cli TTL n'), '(integer) -1', 'TTL "0": ohne Ablauf' );
  is( sh('redis-cli INCR n'), '(integer) 1', 'INCR auf "0"' );
};

subtest 'jede Datenbank hat ihren eigenen Bestand' => sub {
  fresh();
  is( sh('redis-cli -n 1 SET k v'), 'OK', 'SET in Datenbank 1' );
  is( sh('redis-cli GET k'), '(nil)', 'Datenbank 0 sieht ihn nicht' );
  is( sh('redis-cli -n 1 GET k'), '"v"', 'Datenbank 1 sieht ihn' );
  is( sh('redis-cli -n 2 GET k'), '(nil)', 'Datenbank 2 sieht ihn nicht' );
  is( sh('redis-cli -n 1 GET shared'), '(nil)', 'ein Schluessel aus Datenbank 0 fehlt in 1' );
  is( sh('redis-cli EXISTS k'), '(integer) 0', 'EXISTS in 0' );
  is( sh('redis-cli -n 1 EXISTS k'), '(integer) 1', 'EXISTS in 1' );
  is( sh('redis-cli -n 1 DBSIZE'), '(integer) 1', 'DBSIZE in 1' );
  is( sh('redis-cli DBSIZE'), '(integer) 1', 'DBSIZE in 0 unveraendert' );
  is( sh(q{redis-cli -n 1 KEYS '*'}), '1) "k"', 'KEYS in 1: nur der eigene' );
  is( sh(q{redis-cli KEYS '*'}), '1) "shared"', 'KEYS in 0: nur der eigene' );
  is( sh('redis-cli -n 1 --scan'), 'k', '--scan in 1' );
  is( sh('redis-cli -u redis://127.0.0.1:6379/1 GET k'), '"v"', '-u mit Datenbank' );
  ok( !exists R()->{data}{k}, 'Zustand: nicht im Bestand von Datenbank 0' );
  is( R()->{data_dbs}{db1}{k}, 'v', 'Zustand: im Bestand von Datenbank 1 (data_dbs.db1)' );

  is( sh('redis-cli -n 1 SET shared one'), 'OK', 'derselbe Name in Datenbank 1' );
  is( sh('redis-cli -n 1 DEL shared'), '(integer) 1', 'DEL in Datenbank 1' );
  is( sh('redis-cli GET shared'), '"zero"', '... laesst Datenbank 0 unberuehrt' );
  is( sh('redis-cli DEL k'), '(integer) 0', 'DEL in 0 findet den Schluessel aus 1 nicht' );
  is( sh('redis-cli -n 1 GET k'), '"v"', '... er bleibt in 1' );

  is( sh('redis-cli -n 1 RPUSH q a b'), '(integer) 2', 'Liste in Datenbank 1' );
  is( sh('redis-cli -n 1 LRANGE q 0 -1'), qq{1) "a"\n2) "b"}, '... liest sich dort' );
  is( sh('redis-cli LLEN q'), '(integer) 0', '... in 0 nicht' );
  is( sh('redis-cli -n 1 OBJECT ENCODING k'), '"embstr"', 'OBJECT ENCODING in 1' );
  is( sh('redis-cli -n 1 SCAN 0 TYPE list'), qq{1) "0"\n2) 1) "q"}, 'SCAN TYPE in 1' );
};

subtest 'Datenbank 1 aus dem Anfangszustand' => sub {
  fresh();
  R()->{data_dbs} = { db1 => { a => '1', b => '2' } };
  R()->{keys}{db1} = 2;
  is( sh(q{redis-cli -n 1 KEYS '*'}), qq{1) "a"\n2) "b"}, 'KEYS liest data_dbs.db1' );
  is( sh('redis-cli -n 1 GET b'), '"2"', 'GET' );
  is( sh('redis-cli GET a'), '(nil)', 'Datenbank 0 kennt ihn nicht' );
  R()->{keys}{db1} = 50;
  my ( $o, $ok, $gap ) = sh(q{redis-cli -n 1 KEYS '*'});
  ok( $gap && !$ok && $o eq '', 'Datenbank 1 groesser als ihr Bestand: Aufzaehlen ist eine Luecke' ) or diag explain [ $o, $ok, $gap ];
};

subtest 'Neustart verwirft Ungesichertes in jeder Datenbank' => sub {
  fresh();    # save "": keine Sicherung beim Herunterfahren
  sh('redis-cli -n 1 SET k v');
  sh('systemctl restart redis-server');
  is( sh('redis-cli -n 1 GET k'), '(nil)', 'nach dem Neustart weg' );
  ok( !exists R()->{data_dbs}, 'Zustand: data_dbs verworfen' );
};

subtest 'FLUSHDB leert den Bestand der gewaehlten Datenbank' => sub {
  fresh();
  sh('redis-cli SET a 1');
  sh('redis-cli -n 1 SET k v');
  is( sh('redis-cli FLUSHDB'), 'OK', 'FLUSHDB' );
  is( sh('redis-cli GET a'), '(nil)', 'GET danach: weg' );
  is( sh('redis-cli GET shared'), '(nil)', '... auch der Schluessel aus dem Anfangszustand' );
  is( sh(q{redis-cli KEYS '*'}), '(empty array)', 'KEYS danach leer' );
  is( sh('redis-cli DBSIZE'), '(integer) 0', 'DBSIZE 0' );
  is( sh('redis-cli -n 1 GET k'), '"v"', 'Datenbank 1 bleibt' );
  ok( !%{ R()->{data} || {} }, 'Zustand: data leer' );
  is( R()->{flushed}, 2, 'flushed zaehlt die geleerten Schluessel' );

  is( sh('redis-cli -n 1 FLUSHDB'), 'OK', 'FLUSHDB in Datenbank 1' );
  is( sh('redis-cli -n 1 GET k'), '(nil)', '... GET dort danach: weg' );
  is( sh(q{redis-cli -n 1 KEYS '*'}), '(empty array)', '... KEYS dort leer' );
  ok( !%{ ( R()->{data_dbs} || {} )->{db1} || {} }, 'Zustand: data_dbs.db1 leer' );
};

subtest 'FLUSHALL leert jeden Bestand' => sub {
  fresh();
  sh('redis-cli -n 1 SET k v');
  sh('redis-cli -n 2 RPUSH q a');
  is( sh('redis-cli FLUSHALL'), 'OK', 'FLUSHALL' );
  is( sh('redis-cli GET shared'), '(nil)', 'Datenbank 0 leer' );
  is( sh('redis-cli -n 1 GET k'), '(nil)', 'Datenbank 1 leer' );
  is( sh('redis-cli -n 2 LLEN q'), '(integer) 0', 'Datenbank 2 leer' );
  is( sh(q{redis-cli KEYS '*'}), '(empty array)', 'KEYS leer' );
  is( sh('redis-cli -n 1 --scan'), '', '--scan in 1 leer' );
  ok( !%{ R()->{data} || {} } && !grep( { %$_ } values %{ R()->{data_dbs} || {} } ), 'Zustand: kein Bestand mehr' );
  is( R()->{flushed}, 3, 'flushed zaehlt alle Datenbanken' );

  fresh();
  R()->{keys}{db0} = 50;    # Bestand unvollstaendig: nach FLUSHALL ist die Datenbank ganz bekannt (leer)
  sh('redis-cli FLUSHALL');
  is( sh('redis-cli GET other'), '(nil)', 'GET auf einen nie bekannten Schluessel: nil' );
  is( sh(q{redis-cli KEYS '*'}), '(empty array)', 'KEYS: leer statt Luecke' );
};

subtest 'INCR, INCRBY, DECR, DECRBY rechnen nur mit ganzen Zahlen' => sub {
  fresh();
  my @warn;
  local $SIG{__WARN__} = sub { push @warn, @_ };
  sh('redis-cli SET s abc');
  is( sh('redis-cli INCR s'), $NOTINT, 'INCR auf Text' );
  is( sh('redis-cli INCRBY s 1'), $NOTINT, 'INCRBY auf Text' );
  is( sh('redis-cli DECR s'), $NOTINT, 'DECR auf Text' );
  is( sh('redis-cli DECRBY s 1'), $NOTINT, 'DECRBY auf Text' );
  is( sh('redis-cli GET s'), '"abc"', '... der Wert bleibt' );
  is_deeply( \@warn, [], 'keine Perl-Warnung' );
  for my $v ( '007', '+5', '-0', ' 5', '' ) {
    sh(qq{redis-cli SET v '$v'});
    is( sh('redis-cli INCR v'), $NOTINT, "INCR auf '$v'" );
  }
  is( sh('redis-cli SET m -0') && sh('redis-cli OBJECT ENCODING m'), '"embstr"', '"-0" ist auch fuer OBJECT ENCODING keine Zahl' );

  sh('redis-cli SET n 5');
  is( sh('redis-cli INCRBY n abc'), $NOTINT, 'INCRBY mit Text' );
  is( sh('redis-cli INCRBY n 1.5'), $NOTINT, 'INCRBY mit Bruch' );
  is( sh('redis-cli INCRBY n +5'), $NOTINT, 'INCRBY mit Pluszeichen' );
  is( sh('redis-cli INCRBY n'), q{(error) ERR wrong number of arguments for 'incrby' command}, 'INCRBY ohne Schritt' );
  is( sh('redis-cli INCR n x'), q{(error) ERR wrong number of arguments for 'incr' command}, 'INCR mit zu vielen' );
  is( sh('redis-cli DECRBY n'), q{(error) ERR wrong number of arguments for 'decrby' command}, 'DECRBY ohne Schritt' );
  is( sh('redis-cli DECRBY n -3'), '(integer) 8', 'DECRBY negativ' );
  is( sh('redis-cli INCRBY n -10'), '(integer) -2', 'INCRBY negativ' );
  is( sh('redis-cli DECR n'), '(integer) -3', 'DECR' );
  is( sh('redis-cli --raw INCRBY n 2'), '-1', '--raw' );
  is( sh('redis-cli GET n'), '"-1"', 'GET danach' );

  my $before = R()->{keys}{db0};
  is( sh('redis-cli INCRBY fresh 7'), '(integer) 7', 'INCRBY legt an' );
  is( sh('redis-cli DECR fresh2'), '(integer) -1', 'DECR legt an' );
  is( R()->{keys}{db0}, $before + 2, '... neue Schluessel zaehlen' );

  sh('redis-cli SET big 9223372036854775807');
  is( sh('redis-cli INCR big'), '(error) ERR increment or decrement would overflow', 'INCR ueber das Maximum' );
  sh('redis-cli SET p 5');
  is( sh('redis-cli INCRBY p 9223372036854775807'), '(error) ERR increment or decrement would overflow', 'INCRBY ueber das Maximum' );
  sh('redis-cli SET small -9223372036854775808');
  is( sh('redis-cli DECR small'), '(error) ERR increment or decrement would overflow', 'DECR unter das Minimum' );
  is( sh('redis-cli DECRBY n -9223372036854775808'), '(error) ERR decrement would overflow', 'DECRBY mit dem Minimum' );
  is( sh('redis-cli INCRBY n 99999999999999999999'), $NOTINT, 'Schritt ausserhalb von 64 Bit' );
  is( sh('redis-cli INCRBY low -9223372036854775808'), '(integer) -9223372036854775808', 'Minimum als Schritt' );

  sh('redis-cli RPUSH l a');
  is( sh('redis-cli INCRBY l 1'), $WRONGTYPE, 'INCRBY auf Liste' );
  is( sh('redis-cli DECR l'), $WRONGTYPE, 'DECR auf Liste' );
  is( sh('redis-cli INCRBY l x'), $NOTINT, 'der Schritt wird vor dem Typ geprueft' );
  is_deeply( \@warn, [], 'keine Perl-Warnung' );

  fresh();
  delete R()->{data};
  R()->{keys} = {};
  is( sh('redis-cli INCRBY x abc'), $NOTINT, 'Fehler auf leerer Datenbank' );
  ok( !exists R()->{data}, '... legt keinen Bestand an' );
};

subtest 'unvollstaendiger Bestand: ein Schluessel ausserhalb ist eine Luecke' => sub {
  fresh();
  R()->{keys}{db0} = 50;
  gap_ok( 'redis-cli GET other', 'GET' );
  gap_ok( 'redis-cli EXISTS other', 'EXISTS' );
  gap_ok( 'redis-cli TTL other', 'TTL' );
  gap_ok( 'redis-cli TYPE other', 'TYPE' );
  gap_ok( 'redis-cli DEL other', 'DEL' );
  gap_ok( 'redis-cli DEL shared other', 'DEL mit einem bekannten und einem unbekannten' );
  is( sh('redis-cli GET shared'), '"zero"', '... der bekannte bleibt' );
  is( R()->{keys}{db0}, 50, '... Schluesselzahl unveraendert' );
  is( sh('redis-cli EXISTS shared'), '(integer) 1', 'EXISTS auf einen bekannten' );
  is( sh('redis-cli TYPE shared'), 'string', 'TYPE auf einen bekannten' );
  is( sh('redis-cli DEL shared'), '(integer) 1', 'DEL auf einen bekannten' );
  is( R()->{keys}{db0}, 49, '... zaehlt' );

  fresh();    # vollstaendiger Bestand: ein fehlender Schluessel fehlt
  is( sh('redis-cli GET other'), '(nil)', 'GET: nil' );
  is( sh('redis-cli EXISTS other'), '(integer) 0', 'EXISTS: 0' );
  is( sh('redis-cli TTL other'), '(integer) -2', 'TTL: -2' );
  is( sh('redis-cli TYPE other'), 'none', 'TYPE: none' );
  is( sh('redis-cli DEL other'), '(integer) 0', 'DEL: 0' );
};

subtest 'redis-cli -n wie redis-cli 7.0' => sub {
  fresh();
  is( sh('redis-cli -n 01 SET k v'), 'OK', '-n 01' );
  is( R()->{data_dbs}{db1}{k}, 'v', '... ist Datenbank 1' );
  ok( !exists R()->{data_dbs}{db01}, '... nicht db01' );
  is( sh('redis-cli -n 001 GET k'), '"v"', '-n 001' );
  is( sh('redis-cli -n 1x GET k'), '"v"', '-n 1x: atoi liest 1' );
  is( sh('redis-cli -u redis://127.0.0.1:6379/01 GET k'), '"v"', '-u …/01' );
  is( sh('redis-cli -n abc GET shared'), '"zero"', '-n abc: atoi liest 0' );
  is( sh('redis-cli -n 15 PING'), 'PONG', '-n 15 gibt es' );

  is( sh('redis-cli -n 16 GET shared'), sprintf( $NODB, 16 ) . qq{\n"zero"}, '-n 16: SELECT scheitert, der Befehl laeuft auf 0' );
  is( sh('redis-cli -n 16 SET x 1'), sprintf( $NODB, 16 ) . "\nOK", '-n 16 SET' );
  is( sh('redis-cli GET x'), '"1"', '... landet in Datenbank 0' );
  ok( !exists( ( R()->{data_dbs} || {} )->{db16} ), '... nicht in db16' );
  is( sh('redis-cli -n 16 DBSIZE'), sprintf( $NODB, 16 ) . "\n(integer) 2", 'DBSIZE von 0' );
  is( sh('redis-cli -n -1 PING'), sprintf( $NODB, -1 ) . "\nPONG", '-n -1' );
  is( sh('redis-cli -n 99999999999 PING'), sprintf( $NODB, 1215752191 ) . "\nPONG", 'atoi kuerzt auf int' );
  is( sh('redis-cli -n 2147483648 PING'), sprintf( $NODB, -2147483648 ) . "\nPONG", '... auch ins Negative' );
  is( sh('redis-cli -u redis://127.0.0.1:6379/16 PING'), sprintf( $NODB, 16 ) . "\nPONG", '-u …/16' );
  is( sh(qq{printf 'GET shared\\nSET y 2\\n' | redis-cli -n 16}), sprintf( $NODB, 16 ) . qq{\n"zero"\nOK}, 'Befehle auf stdin' );
  is( sh('redis-cli GET y'), '"2"', '... in Datenbank 0' );
  my ( $o, $ok, $gap ) = sh('redis-cli -n 16 --scan');
  is( $o, sprintf( $NODB, 16 ), '--scan: nur die Meldung' );
  ok( !$ok && !$gap, '... Exit 1, keine Luecke' );

  $state->{cache}{files}{'/etc/redis/redis.conf'}{content} .= "databases 4\n";
  sh('systemctl restart redis-server');
  is( sh('redis-cli -n 3 PING'), 'PONG', 'databases 4: -n 3 gibt es' );
  is( sh('redis-cli -n 4 PING'), sprintf( $NODB, 4 ) . "\nPONG", '... -n 4 nicht' );

  fresh();
  $state->{cache}{files}{'/etc/redis/redis.conf'}{content} .= "requirepass pw\n";
  sh('systemctl restart redis-server');
  is( sh('redis-cli -n 1 PING'), "SELECT 1 failed: NOAUTH Authentication required.\n(error) NOAUTH Authentication required.",
    'ohne Passwort scheitert SELECT an NOAUTH' );
  is( sh('redis-cli -n 0 PING'), '(error) NOAUTH Authentication required.', '-n 0 waehlt nicht' );
  is( sh('redis-cli -n 16 -a pw --no-auth-warning PING'), sprintf( $NODB, 16 ) . "\nPONG", 'mit Passwort: Bereich' );
  is( sh('redis-cli -n 1 -a pw --no-auth-warning PING'), 'PONG', 'mit Passwort: Datenbank 1' );
};

my $SYNTAX = '(error) ERR syntax error';
sub arity { "(error) ERR wrong number of arguments for '$_[0]' command" }

subtest 'unvollstaendiger Bestand: Schreiben auf einen unbekannten Schluessel ist eine Luecke' => sub {
  fresh();
  R()->{keys}{db0} = 50;
  for my $cmd ( 'SET other 1', 'SETEX other 10 v', 'SET other 1 NX', 'SET other 1 XX', 'SET other 1 GET', 'SET other 1 EX 10',
    'HSET other f v', 'LPUSH other a', 'RPUSH other a', 'INCR other', 'INCRBY other 2', 'DECR other', 'DECRBY other 2',
    'EXPIRE other 10' ) {
    gap_ok( "redis-cli $cmd", $cmd );
  }
  is( R()->{keys}{db0}, 50, '... Schluesselzahl unveraendert' );
  ok( !exists R()->{data}{other}, '... nichts im Bestand' );
  is( R()->{rdb_changes} // 0, 0, '... keine Aenderung gezaehlt' );

  # Fehler, die Redis vor dem Nachschlagen meldet, bleiben Fehler
  is( sh('redis-cli INCRBY other abc'), $NOTINT, 'INCRBY mit Text: der Schritt wird zuerst geprueft' );
  is( sh('redis-cli DECRBY other -9223372036854775808'), '(error) ERR decrement would overflow', 'DECRBY mit dem Minimum' );
  is( sh('redis-cli SET other v NX XX'), $SYNTAX, 'SET NX XX: Syntaxfehler' );
  is( sh('redis-cli SET other v EX 0'), q{(error) ERR invalid expire time in 'set' command}, 'SET EX 0' );
  is( sh('redis-cli HSET other f'), arity('hset'), 'HSET ohne Wert' );

  # ein bekannter Schluessel ist bekannt
  is( sh('redis-cli SET shared 5'), 'OK', 'SET auf einen bekannten' );
  is( sh('redis-cli INCR shared'), '(integer) 6', 'INCR auf einen bekannten' );
  is( sh('redis-cli SET shared 7 GET'), '"6"', 'SET GET auf einen bekannten' );
  is( sh('redis-cli SET shared 8 NX'), '(nil)', 'SET NX auf einen bekannten' );
  is( sh('redis-cli EXPIRE shared 10'), '(integer) 1', 'EXPIRE auf einen bekannten' );
  is( R()->{keys}{db0}, 50, '... Schluesselzahl unveraendert' );

  fresh();    # in einer anderen Datenbank gilt deren Bestand
  R()->{keys}{db1} = 3;
  gap_ok( 'redis-cli -n 1 SET k v', 'Datenbank 1 mit drei Schluesseln ohne Bestand: SET ist eine Luecke' );
  is( sh('redis-cli SET k v'), 'OK', 'Datenbank 0 ist ganz bekannt' );
  is( R()->{keys}{db0}, 2, '... zaehlt dort' );
};

subtest 'SET NX, XX, GET und die Optionen wie Redis 7.0' => sub {
  fresh();
  sh('redis-cli RPUSH l a');
  my $n = R()->{keys}{db0};
  is( sh('redis-cli SET shared x NX'), '(nil)', 'NX auf einen vorhandenen: nil' );
  is( sh('redis-cli GET shared'), '"zero"', '... Wert bleibt' );
  is( sh('redis-cli SET neu x XX'), '(nil)', 'XX auf einen fehlenden: nil' );
  is( sh('redis-cli EXISTS neu'), '(integer) 0', '... nicht angelegt' );
  is( R()->{keys}{db0}, $n, '... Schluesselzahl unveraendert' );
  is( sh('redis-cli SET neu x nx'), 'OK', 'nx (klein) auf einen fehlenden: gesetzt' );
  is( R()->{keys}{db0}, $n + 1, '... zaehlt' );
  is( sh('redis-cli SET shared y XX'), 'OK', 'XX auf einen vorhandenen' );
  is( sh('redis-cli SET shared z GET'), '"y"', 'GET: der alte Wert' );
  is( sh('redis-cli GET shared'), '"z"', '... und gesetzt' );
  is( sh('redis-cli SET shared w NX GET'), '"z"', 'NX GET auf einen vorhandenen: alter Wert, nicht gesetzt' );
  is( sh('redis-cli GET shared'), '"z"', '... Wert bleibt' );
  is( sh('redis-cli SET fehlt v GET'), '(nil)', 'GET auf einen fehlenden: nil' );
  is( sh('redis-cli GET fehlt'), '"v"', '... und gesetzt' );
  is( sh('redis-cli SET neu2 v XX GET'), '(nil)', 'XX GET auf einen fehlenden: nil' );
  is( sh('redis-cli EXISTS neu2'), '(integer) 0', '... nicht angelegt' );
  is( sh('redis-cli SET l x GET'), $WRONGTYPE, 'GET auf einer Liste: WRONGTYPE' );
  is( sh('redis-cli SET l x NX GET'), $WRONGTYPE, 'NX GET auf einer Liste: WRONGTYPE' );
  is( sh('redis-cli TYPE l'), 'list', '... bleibt eine Liste' );
  is( sh('redis-cli SET l x XX'), 'OK', 'XX auf einer Liste ueberschreibt' );
  is( sh('redis-cli TYPE l'), 'string', '... jetzt Text' );
  is( sh('redis-cli SET shared v NX NX'), '(nil)', 'dieselbe Option doppelt ist erlaubt' );
  is( sh('redis-cli SET shared v EX 10 EX 20'), 'OK', '... auch EX doppelt' );

  my $before = $state;
  $state = clone($state);
  is( sh('redis-cli SET shared v NX XX'), $SYNTAX, 'NX und XX' );
  is( sh('redis-cli SET shared v foo'), $SYNTAX, 'unbekannte Option' );
  is( sh('redis-cli SET shared v EX'), $SYNTAX, 'EX ohne Wert' );
  is( sh('redis-cli SET shared v EX 10 PX 10'), $SYNTAX, 'EX und PX' );
  is( sh('redis-cli SET shared v KEEPTTL EX 10'), $SYNTAX, 'KEEPTTL und EX' );
  is( sh('redis-cli SET shared v EX abc'), $NOTINT, 'EX mit Text' );
  is( sh('redis-cli SET shared v EX +5'), $NOTINT, 'EX mit Pluszeichen' );
  is( sh('redis-cli SET shared v EX 0'), q{(error) ERR invalid expire time in 'set' command}, 'EX 0' );
  is( sh('redis-cli SET shared v PX -1'), q{(error) ERR invalid expire time in 'set' command}, 'PX negativ' );
  is( sh('redis-cli SET shared v EX 9223372036854776'), q{(error) ERR invalid expire time in 'set' command}, 'EX ueber 64 Bit in Millisekunden' );
  is( sh('redis-cli SET l v EX 0 GET'), q{(error) ERR invalid expire time in 'set' command}, 'die Ablaufzeit vor dem Typ' );
  is( sh('redis-cli SET'), arity('set'), 'SET ohne Schluessel' );
  is( sh('redis-cli SET k'), arity('set'), 'SET ohne Wert' );
  is_deeply( $state, $before, '... keiner der Fehler aendert den Zustand' );
  $state = $before;

  is( sh('redis-cli SETEX s'), arity('setex'), 'SETEX ohne Zeit' );
  is( sh('redis-cli SETEX s 10'), arity('setex'), 'SETEX ohne Wert' );
  is( sh('redis-cli SETEX s abc v'), $NOTINT, 'SETEX mit Text als Zeit' );
  is( sh('redis-cli SETEX s 0 v'), q{(error) ERR invalid expire time in 'setex' command}, 'SETEX 0' );
  is( sh('redis-cli EXISTS s'), '(integer) 0', '... nichts angelegt' );
  is( sh('redis-cli SETEX s 10 v'), 'OK', 'SETEX' );
  is( sh('redis-cli GET s'), '"v"', '... gesetzt' );
  is( sh('redis-cli EXPIRE s'), arity('expire'), 'EXPIRE ohne Zeit' );
  is( sh('redis-cli EXPIRE s abc'), $NOTINT, 'EXPIRE mit Text als Zeit' );
};

subtest 'FLUSHALL und FLUSHDB nehmen nur ASYNC oder SYNC' => sub {
  fresh();
  sh('redis-cli -n 1 SET k v');
  for my $cmd ( 'FLUSHALL foo', 'FLUSHALL ASYNC SYNC', 'FLUSHALL sync extra', 'FLUSHDB foo', 'FLUSHDB ASYNC SYNC' ) {
    is( sh("redis-cli $cmd"), $SYNTAX, $cmd );
  }
  is( sh('redis-cli GET shared'), '"zero"', '... nichts geleert' );
  is( sh('redis-cli -n 1 GET k'), '"v"', '... auch nicht in Datenbank 1' );
  ok( !R()->{flushed}, '... flushed unveraendert' );
  is( sh('redis-cli FLUSHDB async'), 'OK', 'FLUSHDB async' );
  is( sh('redis-cli GET shared'), '(nil)', '... geleert' );
  is( sh('redis-cli FLUSHALL SYNC'), 'OK', 'FLUSHALL SYNC' );
  is( sh('redis-cli -n 1 GET k'), '(nil)', '... alles geleert' );
};

subtest 'FLUSHALL sichert mit Sicherungspunkten sofort' => sub {
  fresh();
  $state->{cache}{files}{'/etc/redis/redis.conf'}{content} = "bind 127.0.0.1 -::1\nport 6379\nsave 3600 1\n";
  sh('systemctl restart redis-server');
  sh('redis-cli SET a 1');
  sh('redis-cli -n 1 SET b 2');
  my $last = sh('redis-cli LASTSAVE');
  is( sh('redis-cli FLUSHALL'), 'OK', 'FLUSHALL' );
  is_deeply( R()->{saved}, {}, 'Zustand: die Sicherung ist leer' );
  like( sh('redis-cli INFO persistence'), qr/^rdb_changes_since_last_save:0$/m, '... keine ungesicherten Aenderungen' );
  isnt( sh('redis-cli LASTSAVE'), $last, '... LASTSAVE neu' );
  sh('redis-cli SET c 3');
  is( sh('redis-cli SHUTDOWN NOSAVE'), '', 'SHUTDOWN NOSAVE' );
  sh('systemctl start redis-server');
  is( sh('redis-cli DBSIZE'), '(integer) 0', 'nach dem Start: die leere Sicherung, nicht der alte Schluesselzahl' );
  is( sh('redis-cli -n 1 DBSIZE'), '(integer) 0', '... auch in Datenbank 1' );
  is( sh('redis-cli GET shared'), '(nil)', '... der alte Schluessel kommt nicht zurueck' );

  fresh();    # ohne Sicherungspunkte sichert FLUSHALL nicht: der Neustart laedt die alte Sicherung
  is( sh('redis-cli FLUSHALL'), 'OK', 'FLUSHALL mit save ""' );
  is_deeply( R()->{saved}, { db0 => 1 }, 'Zustand: die alte Sicherung bleibt' );
  sh('systemctl restart redis-server');
  is( sh('redis-cli DBSIZE'), '(integer) 1', 'nach dem Neustart: die alte Schluesselzahl' );
};

subtest 'FLUSHALL: scheitert die Sicherung, bleibt die alte, ohne Fehlerstatus' => sub {
  my $why = need_parts('+Expectation');
  plan skip_all => $why if $why;
  fresh();
  $state->{cache}{files}{'/etc/redis/redis.conf'}{content} = "bind 127.0.0.1 -::1\nport 6379\nsave 3600 1\n";
  $state->{cache}{dirs}{'/var/lib/redis'} = { owner => 'root', group => 'root', mode => '0755' };
  R()->{bgsave_needs} = [ { state => [ 'dirs', '/var/lib/redis', 'owner' ], equals => 'redis' } ];
  sh('systemctl restart redis-server');
  is( sh('redis-cli FLUSHALL'), 'OK', 'FLUSHALL antwortet OK' );
  is_deeply( R()->{saved}, { db0 => 1 }, 'Zustand: die alte Sicherung bleibt' );
  like( sh('redis-cli INFO persistence'), qr/^rdb_last_bgsave_status:ok$/m, '... der Status der letzten Sicherung bleibt ok' );
  is( sh('redis-cli SET z 1'), 'OK', '... Schreiben bleibt erlaubt (kein MISCONF)' );
};

subtest 'GET, EXISTS, TTL, TYPE: Stelligkeit wie Redis' => sub {
  fresh();
  is( sh("redis-cli \L$_"), arity( lc $_ ), "$_ ohne Schluessel" ) for qw( GET EXISTS TTL TYPE );
  is( sh("redis-cli $_ shared other"), arity( lc $_ ), "$_ mit zwei Schluesseln" ) for qw( GET TTL TYPE );
  R()->{keys}{db0} = 50;    # auch auf einem unvollstaendigen Bestand ein Fehler, keine Luecke
  is( sh("redis-cli $_"), arity( lc $_ ), "$_ ohne Schluessel, Bestand unvollstaendig" ) for qw( GET EXISTS TTL TYPE );
};

subtest 'EXISTS mit mehreren Schluesseln zaehlt jeden, auch doppelte' => sub {
  fresh();
  sh('redis-cli SET b 2');
  is( sh('redis-cli EXISTS shared b shared nope'), '(integer) 3', 'zwei vorhandene, einer doppelt, einer fehlend' );
  is( sh('redis-cli --raw EXISTS shared shared'), '2', '--raw' );
  R()->{keys}{db0} = 50;
  is( sh('redis-cli EXISTS shared b shared'), '(integer) 3', 'unvollstaendig, alle bekannt: gezaehlt' );
  gap_ok( 'redis-cli EXISTS shared other', 'unvollstaendig, einer unbekannt: Luecke' );
};

my $WARN = q{Warning: Using a password with '-a' or '-u' option on the command line interface may not be safe.};
my $WRONGPASS = 'AUTH failed: WRONGPASS invalid username-password pair or user is disabled.';
my $NOPASS = 'AUTH failed: ERR AUTH <password> called without any password configured for the default user. Are you sure your configuration is correct?';

subtest 'redis-cli -u mit leerem Benutzer und AUTH, das scheitert' => sub {
  fresh();    # ohne requirepass
  is( sh('redis-cli -u redis://:pw@127.0.0.1:6379 PING'), "$WARN\n$WRONGPASS\nPONG", 'leerer Benutzer: WRONGPASS, der Befehl laeuft' );
  is( sh('redis-cli -u redis://:pw@127.0.0.1:6379 --no-auth-warning PING'), "$WRONGPASS\nPONG", '... --no-auth-warning laesst die Meldung' );
  is( sh('redis-cli -u redis://pw@127.0.0.1:6379 PING'), "$WARN\n$NOPASS\nPONG", 'nur Passwort ohne requirepass: ERR AUTH' );
  is( sh('redis-cli -a pw PING'), "$WARN\n$NOPASS\nPONG", '-a ohne requirepass: ebenso' );
  is( sh('redis-cli -u redis://default:pw@127.0.0.1:6379 PING'), "$WARN\nPONG", 'Benutzer default ohne requirepass: angemeldet' );
  sh('redis-cli -n 1 SET k one');
  is( sh('redis-cli -u redis://:pw@127.0.0.1:6379/1 --no-auth-warning GET k'), "$WRONGPASS\n(nil)",
    'nach gescheitertem AUTH waehlt redis-cli die Datenbank nicht: Datenbank 0' );

  $state->{cache}{files}{'/etc/redis/redis.conf'}{content} .= "requirepass pw\n";
  sh('systemctl restart redis-server');
  my $NOAUTH = '(error) NOAUTH Authentication required.';
  is( sh('redis-cli -u redis://:pw@127.0.0.1:6379 PING'), "$WARN\n$WRONGPASS\n$NOAUTH", 'mit requirepass: leerer Benutzer scheitert' );
  is( sh('redis-cli -u redis://:pw@127.0.0.1:6379 SET x 1'), "$WARN\n$WRONGPASS\n$NOAUTH", '... auch ein Schreibbefehl' );
  ok( !exists R()->{data}{x}, '... nichts geschrieben' );
  is( sh('redis-cli -u redis://pw@127.0.0.1:6379 PING'), "$WARN\nPONG", 'nur Passwort: angemeldet' );
  is( sh('redis-cli -u redis://default:pw@127.0.0.1:6379 PING'), "$WARN\nPONG", 'Benutzer default: angemeldet' );
  is( sh('redis-cli -u redis://default:no@127.0.0.1:6379 PING'), "$WARN\n$WRONGPASS\n$NOAUTH", 'falsches Passwort: der Befehl laeuft ohne Anmeldung' );
  is( sh('redis-cli -a wrong -n 1 --no-auth-warning PING'), "$WRONGPASS\n$NOAUTH", '-a falsch mit -n: kein SELECT' );
  is( sh(qq{printf 'PING\\nAUTH pw\\nPING\\n' | redis-cli -u redis://:pw\@127.0.0.1:6379 --no-auth-warning}), "$WRONGPASS\n$NOAUTH\nOK\nPONG",
    'auf stdin: AUTH danach meldet an' );
};

done_testing;
