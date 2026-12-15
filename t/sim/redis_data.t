#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone );

# Der Bestand (data) des Redis-Simulators, wie Redis 7.0.15 antwortet.
# Behauptet wird: DEL zaehlt jeden vorhandenen Schluessel als geloescht, auch
# einen mit dem Wert "0" oder ""; jede Datenbank (redis-cli -n N, -u …/N) hat
# ihren eigenen Bestand - was in einer geschrieben wird, liest keine andere.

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

done_testing;
