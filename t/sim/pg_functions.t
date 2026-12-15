#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( clone run_command );

# Aggregate und Skalarfunktionen im PostgreSQL-Simulator. Behauptet wird:
# die gängigen Funktionen rechnen mit der Semantik von PostgreSQL 15 (Typen,
# Nachkommastellen, NULL); ein echtes, nicht nachgebildetes Built-in ist eine
# Simulationslücke, nie "does not exist"; eine wirklich unbekannte Funktion
# antwortet wie der echte Server mit Argumenttypen, LINE-Zeile und HINT.
# Erwartete Ausgaben stammen aus einem postgres:15-Container.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();
my $initial = {
    db => {
        type     => 'linux',
        users    => { postgres => { uid => 105, groups => ['postgres'] } },
        services => { 'postgresql@15-main' => { active => $T } },
        postgres => {
            service    => 'postgresql@15-main',
            cluster    => '15/main',
            port       => 5432,
            hba_loaded => ['local all all peer'],
            roles      => { postgres => { superuser => $T, login => $T } },
            databases  => { shop => { owner => 'postgres' } },
            schemas    => { 'shop.sales' => { owner => 'postgres' } },
            tables     => {
                'shop.sales.orders' => { owner => 'postgres', n_live_tup => 1200,    n_dead_tup => 30,       size => '80M' },
                'shop.sales.events' => { owner => 'postgres', n_live_tup => 2100000, n_dead_tup => 38000000, size => '41G' },
            },
            activity => [ { pid => 4001, count => 3, usename => 'web', datname => 'shop', client_addr => '10.1.0.7', application_name => 'web', state => 'idle' } ],
        },
    },
};

sub pq {
    my ( $sql, %o ) = @_;
    my $flags = $o{flags} // '-At';
    my $q = $sql =~ s/"/\\"/gr;
    my @r = run_command( clone($initial), 'db', qq{sudo -u postgres psql -d shop $flags -c "$q"} );
    return wantarray ? @r : $r[0];
}

subtest 'Aggregate: sum, max, min, avg, count, string_agg' => sub {
    my ( $o, $ok, $gap ) = pq('SELECT sum(n_dead_tup), max(n_dead_tup), min(n_dead_tup), coalesce(NULL, 1) FROM pg_stat_user_tables');
    is( $o, '38000030|38000000|30|1', 'sum, max, min, coalesce' ) or diag $gap;
    ok( $ok && !defined $gap, '… gelungen, keine Lücke' );

    is( scalar pq('SELECT avg(n_dead_tup), avg(n_live_tup) FROM pg_stat_user_tables'), '19000015.000000000000|1050600.000000000000',
        'avg(bigint): numeric, Nachkommastellen wie der echte Server' );
    is( scalar pq('SELECT pg_typeof(sum(n_dead_tup)), sum(n_dead_tup) / count(*) FROM pg_stat_user_tables'), 'numeric|19000015.000000000000',
        'sum(bigint) ist numeric, die Division danach numerisch' );
    is( scalar pq('SELECT round(avg(n_live_tup), 2), count(*), count(DISTINCT schemaname) FROM pg_stat_user_tables'), '1050600.00|2|1',
        'round(numeric, 2), count(*), count(DISTINCT …)' );
    is( scalar pq(q{SELECT string_agg(relname, ',') FROM pg_stat_user_tables}), 'events,orders', 'string_agg verbindet in Zeilenfolge' );
    is( scalar pq(q{SELECT sum(n_dead_tup), max(relname), count(*), string_agg(relname, ',') FROM pg_stat_user_tables WHERE relname = 'none'}),
        '||0|', 'ohne Zeilen: NULL, count 0' );
    is( scalar pq(q{SELECT coalesce(sum(n_dead_tup), 0) FROM pg_stat_user_tables WHERE relname = 'none'}), '0', 'coalesce(sum(…), 0)' );
};

subtest 'GROUP BY, HAVING, ORDER BY über Aggregate, DISTINCT' => sub {
    is( scalar pq('SELECT usename, count(*) FROM pg_stat_activity GROUP BY 1 ORDER BY count(*) DESC, 1'), "web|3\npostgres|1",
        'GROUP BY Position, ORDER BY count(*) DESC' );
    is( scalar pq('SELECT usename FROM pg_stat_activity GROUP BY usename HAVING count(*) > 1'), 'web', 'HAVING' );
    is( scalar pq('SELECT DISTINCT usename FROM pg_stat_activity ORDER BY usename'), "postgres\nweb", 'SELECT DISTINCT' );
    my ( $o, $ok, $gap ) = pq('SELECT usename, state, count(*) FROM pg_stat_activity GROUP BY usename', flags => '');
    is( $o, join( "\n",
        'ERROR:  column "pg_stat_activity.state" must appear in the GROUP BY clause or be used in an aggregate function',
        'LINE 1: SELECT usename, state, count(*) FROM pg_stat_activity GROUP ...',
        '                        ^' ), 'Spalte ausserhalb von GROUP BY: echter Fehler' );
    ok( !$ok && !defined $gap, '… gescheitert, keine Lücke' );
    ( $o, $ok, $gap ) = pq('SELECT sum(count(*)) FROM pg_stat_activity', flags => '');
    is( $o, "ERROR:  aggregate function calls cannot be nested\nLINE 1: SELECT sum(count(*)) FROM pg_stat_activity\n                   ^",
        'verschachtelte Aggregate' );
};

subtest 'Skalarfunktionen' => sub {
    is( scalar pq(q{SELECT upper(relname), lower('ABC'), left(relname, 3), left('abcdef', -2), right('abcdef', 2), length(relname) FROM pg_stat_user_tables ORDER BY 1}),
        "EVENTS|abc|eve|abcd|ef|6\nORDERS|abc|ord|abcd|ef|6", 'upper, lower, left, right, length' );
    is( scalar pq(q{SELECT round(2.5), round(-2.5), round(2.5::float8), round(1.234, 2), round(7, 1), trunc(-1.99, 1), abs(-1.50)}),
        '3|-3|2|1.23|7.0|-1.9|1.50', 'round/trunc/abs: numeric vom Null weg, double zur geraden Zahl' );
    is( scalar pq(q{SELECT coalesce(NULL, 1.50), nullif(1, 1), greatest(1, 2.5), least('a', 'b')}), '1.50||2.5|a', 'coalesce, nullif, greatest, least' );
    is( scalar pq(q{SELECT concat('a', 1, NULL, true), concat_ws('-', 'a', NULL, 'b'), replace('aXbX', 'X', '-'), split_part('a.b.c', '.', 2), substr('abcdef', 2, 3)}),
        'a1t|a-b|a-b-|b|bcd', 'concat, concat_ws, replace, split_part, substr' );
    is( scalar pq(q{SELECT 7 / 2, -7 / 2, 7 % 3, 7.0 / 2, 2 * 3.50, 1 / 3::numeric}), '3|-3|1|3.5000000000000000|7.00|0.33333333333333333333',
        'Ganzzahl- und numeric-Division' );
    is( scalar pq(q{SELECT 1.5::int, 2.5::float8::int, '42'::int, 20::numeric(10,2), 0.1::float8 + 0.2::float8, 1e15::float8}),
        '2|2|42|20.00|0.30000000000000004|1e+15', 'Casts und float8-Ausgabe' );
    is( scalar pq(q{SELECT extract(epoch FROM now() - state_change), date_part('epoch', now() - state_change) FROM pg_stat_activity WHERE usename = 'web' LIMIT 1}),
        '180.000000|180', 'extract liefert numeric (seit PostgreSQL 14), date_part double precision' );
};

subtest 'Tabellenausgabe: Spaltenköpfe und Ausrichtung' => sub {
    my ( $o2 ) = pq('SELECT sum(n_dead_tup), avg(n_dead_tup) AS mean, count(*)::int FROM pg_stat_user_tables', flags => '');
    is( $o2, join( "\n",
        '   sum    |         mean          | count ',
        '----------+-----------------------+-------',
        ' 38000030 | 19000015.000000000000 |     2',
        '(1 row)' ), 'Köpfe sum, Alias, Cast einer Funktion; Zahlen rechtsbündig' );
    is( scalar pq(q{SELECT 1::int, pid::text, -1 FROM pg_stat_activity WHERE usename = 'web' LIMIT 1}, flags => '-A'), "int4|pid|?column?\n1|4001|-1\n(1 row)",
        'Kopf eines Casts: Spaltenname, sonst der Typname' );
};

subtest 'Fehler und Lücken: wie der echte Server' => sub {
    my ( $o, $ok, $gap ) = pq('select foo(1)', flags => '');
    is( $o, join( "\n",
        'ERROR:  function foo(integer) does not exist',
        'LINE 1: select foo(1)',
        '               ^',
        'HINT:  No function matches the given name and argument types. You might need to add explicit type casts.' ),
        'unbekannte Funktion: Argumenttypen, LINE, HINT' );
    ok( !$ok && !defined $gap, '… gescheitert, keine Lücke' );

    ( $o, $ok, $gap ) = pq(q{select foo('a', 1.5, now(), true, null, 2147483648)}, flags => '');
    like( $o, qr/\AERROR:  function foo\(unknown, numeric, timestamp with time zone, boolean, unknown, bigint\) does not exist\n/, 'Typen der Literale' );

    ( $o, $ok, $gap ) = pq('select foo(usename, pid, state, client_addr, backend_start) from pg_stat_activity', flags => '');
    is( $o, join( "\n",
        'ERROR:  function foo(name, integer, text, inet, timestamp with time zone) does not exist',
        'LINE 1: select foo(usename, pid, state, client_addr, backend_start) ...',
        '               ^',
        'HINT:  No function matches the given name and argument types. You might need to add explicit type casts.' ),
        'Spaltentypen, lange Zeile rechts gekürzt' );

    ( $o, $ok, $gap ) = pq('select 1, foo(pid) from pg_stat_activity;', flags => '');
    like( $o, qr/\nLINE 1: select 1, foo\(pid\) from pg_stat_activity;\n                  \^\n/, 'Zeile mit Semikolon, Zeiger unter dem Namen' );

    ( $o, $ok, $gap ) = pq('select round(1.5::float8, 2)', flags => '');
    like( $o, qr/\AERROR:  function round\(double precision, integer\) does not exist\nLINE 1: /, 'round(double precision, integer) gibt es wirklich nicht' );
    ok( !defined $gap, '… keine Lücke' );
    ( $o, $ok, $gap ) = pq('select sum(state) from pg_stat_activity', flags => '');
    like( $o, qr/\AERROR:  function sum\(text\) does not exist\n/, 'sum(text)' );
    ( $o, $ok, $gap ) = pq('select upper(pid) from pg_stat_activity', flags => '');
    like( $o, qr/\AERROR:  function upper\(integer\) does not exist\n/, 'upper(integer)' );
    ( $o, $ok, $gap ) = pq(q{select coalesce(state, 0) from pg_stat_activity}, flags => '');
    is( $o, "ERROR:  COALESCE types text and integer cannot be matched\nLINE 1: select coalesce(state, 0) from pg_stat_activity\n                               ^",
        'COALESCE ohne gemeinsamen Typ' );
    ( $o, $ok, $gap ) = pq(q{select 'abc'::int}, flags => '');
    is( $o, qq{ERROR:  invalid input syntax for type integer: "abc"\nLINE 1: select 'abc'::int\n               ^}, 'ungültige Eingabe eines Literals' );
    ( $o, $ok, $gap ) = pq('select 2147483647 + 1', flags => '');
    is( $o, 'ERROR:  integer out of range', 'Überlauf' );
    ( $o, $ok, $gap ) = pq('select 1 / 0', flags => '');
    is( $o, 'ERROR:  division by zero', 'Division durch null' );

    ( $o, $ok, $gap ) = pq('select foo(nosuch) from pg_stat_activity', flags => '');
    like( $o, qr/\AERROR:  column "nosuch" does not exist/, 'unbekannte Spalte im Argument: zuerst die Spalte' );
    ( $o, $ok, $gap ) = pq('select foo(1), nosuch from pg_stat_activity', flags => '');
    like( $o, qr/\AERROR:  function foo\(integer\) does not exist/, '… in Reihenfolge: erst die Funktion' );

    # echte Built-ins ohne Nachbildung: Lücke, keine erfundene Antwort
    for my $sql ( q{select to_char(now(), 'YYYY')}, 'select array_agg(pid) from pg_stat_activity', 'select pg_postmaster_start_time()',
        'select (select count(*) from pg_stat_activity)', 'select now()::time(0)', q{select date_trunc('hour', now())} ) {
        ( $o, $ok, $gap ) = pq($sql);
        ok( defined $gap, "Lücke: $sql" );
        unlike( $o, qr/does not exist/, '… kein "does not exist"' );
    }
};

done_testing;
