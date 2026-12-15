#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( clone run_command );

# PostgreSQL-Simulator: Ausgabeform und Kataloge. Behauptet wird: psql setzt
# nach jeder Tabelle (ausgerichtet, auch -t und -x) eine Leerzeile, wenn danach
# noch etwas kommt, -A nicht; \dx, \df, pg_available_extensions,
# information_schema.columns/role_table_grants, pg_policy, pg_db_role_setting,
# pg_locks und pg_proc antworten aus dem Zustand, was er nicht hergibt
# (Systemrelationen, fremde Sperren, Ueberladungen) ist eine Luecke;
# SET SESSION AUTHORIZATION meldet den Wortlaut von 15.8, pg_settings zeigt
# sourcefile nur mit Leserecht auf die Einstellungen; psql -f prueft das
# Leserecht der Datei; ORDER BY ueber OIDs ohne bekannte Zahl ist eine Luecke;
# psql ueber den Pooler-Port ist eine Luecke.
# Erwartete Ausgaben stammen aus postgres:15.8- und postgres:15-Containern.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();
my $initial = {
    db => {
        type     => 'linux',
        users    => { postgres => { uid => 105, groups => ['postgres'] } },
        services => { 'postgresql@15-main' => { active => $T } },
        files    => {
            '/etc/postgresql/15/main/postgresql.conf' => "max_connections = 100\nshared_buffers = 128MB\n",
            '/root/secret.sql' => { content => "select 1 as x;\n", owner => 'root', group => 'root', mode => '0600' },
            '/tmp/ok.sql'      => { content => "select 2 as y;\n", owner => 'root', group => 'root', mode => '0644' },
        },
        postgres => {
            service     => 'postgresql@15-main',
            cluster     => '15/main',
            port        => 5432,
            pooler_port => 6432,
            conf        => '/etc/postgresql/15/main/postgresql.conf',
            hba_loaded  => ['local all all trust'],
            settings    => { max_connections => 100, shared_buffers => '128MB' },
            roles       => {
                postgres  => { superuser => $T, login => $T },
                app_owner => { login => $T, oid => 16386 },
                report    => { login => $T, oid => 16387 },
                alice     => { login => $T },
            },
            databases => { appdb => { owner => 'app_owner', oid => 16384 } },
            schemas   => { 'appdb.app' => { owner => 'app_owner', oid => 16385 } },
            tables    => {
                'appdb.app.orders' => { owner => 'app_owner', n_live_tup => 10,
                    columns => [ 'id bigint', 'email character varying(200)', 'created_at timestamp with time zone', 'total numeric(10,2)' ] },
                'appdb.app.notes' => { owner => 'app_owner', n_live_tup => 0 },
            },
            grants => { 'table:appdb.app.orders' => { report => ['SELECT'] }, 'schema:appdb.app' => { report => ['USAGE'] },
                'database:appdb' => { PUBLIC => ['CONNECT'] } },
            activity => [ { pid => 4001, usename => 'report', datname => 'appdb', client_addr => '10.1.0.7', application_name => 'psql', state => 'idle' } ],
        },
    },
};

sub pq {
    my ( $cmd, %o ) = @_;
    my @r = run_command( clone( $o{state} // $initial ), 'db', $cmd );
    return wantarray ? @r : $r[0];
}

sub lines { return join "\n", @_ }

subtest 'Leerzeile nach jeder Tabelle' => sub {
    my $two = lines( ' x ', '---', ' 1', '(1 row)', '', ' y ', '---', ' 2', '(1 row)' );
    is( scalar pq(q{psql -U postgres -c "select 1 as x; select 2 as y"}), $two, 'ein -c mit zwei Ergebnissen' );
    is( scalar pq(q{psql -U postgres -c "select 1 as x" -c "select 2 as y"}), $two, 'zwei -c' );
    is( scalar pq(q{psql -U postgres -c "select 1 as x" -c "vacuum" -c "select 2 as y"}),
        lines( ' x ', '---', ' 1', '(1 row)', '', 'VACUUM', ' y ', '---', ' 2', '(1 row)' ), 'nach der Tabelle, nicht nach dem Befehlsetikett' );
    is( scalar pq(q{psql -U postgres -c "set work_mem = '8MB'" -c "show work_mem"}),
        lines( 'SET', ' work_mem ', '----------', ' 8MB', '(1 row)' ), 'SET vor der Tabelle: keine Leerzeile' );
    is( scalar pq(q{psql -U postgres -t -c "select 1 as x; select 2 as y"}), lines( ' 1', '', ' 2' ), '-t' );
    is( scalar pq(q{psql -U postgres -t -c "select 1 as x where 1 = 0" -c "select 3 as y"}), lines( '', ' 3' ), '-t ohne Zeilen: nur die Leerzeile' );
    is( scalar pq(q{psql -U postgres -tx -c "select 1 as x; select 2 as y"}), lines( 'x | 1', '', 'y | 2' ), '-x' );
    is( scalar pq(q{psql -U postgres -A -c "select 1 as x; select 2 as y"}), lines( 'x', '1', '(1 row)', 'y', '2', '(1 row)' ), '-A: keine Leerzeile' );
    is( scalar pq(q{psql -U postgres -At -c "select 1 as x; select 2 as y"}), lines( '1', '2' ), '-At' );
    my ( $o, $ok ) = pq(q{psql -U postgres -c "select 1 as x; select nosuch"});
    is( $o, lines( ' x ', '---', ' 1', '(1 row)', '', 'ERROR:  column "nosuch" does not exist', 'LINE 1: select 1 as x; select nosuch',
        '                              ^' ), 'Fehler nach der Tabelle' );
    ok( !$ok, '... Fehlerstatus' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\dx' -c "select 1 as x"}), lines(
        '                 List of installed extensions',
        '  Name   | Version |   Schema   |         Description          ',
        '---------+---------+------------+------------------------------',
        ' plpgsql | 1.0     | pg_catalog | PL/pgSQL procedural language',
        '(1 row)', '', ' x ', '---', ' 1', '(1 row)' ), 'nach einer Meta-Liste' );
};

subtest '\dx und \df' => sub {
    my $dx = lines(
        '                 List of installed extensions',
        '  Name   | Version |   Schema   |         Description          ',
        '---------+---------+------------+------------------------------',
        ' plpgsql | 1.0     | pg_catalog | PL/pgSQL procedural language',
        '(1 row)' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\dx'}), $dx, '\dx: plpgsql' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\dx plpgsql'}), $dx, '\dx mit Muster' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\dx pg_trgm'}), lines(
        '     List of installed extensions',
        ' Name | Version | Schema | Description ',
        '------+---------+--------+-------------',
        '(0 rows)' ), '\dx: nicht installiert' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\dx+'}), lines(
        '      Objects in extension "plpgsql"',
        '            Object description             ',
        '-------------------------------------------',
        ' function plpgsql_call_handler()',
        ' function plpgsql_inline_handler(internal)',
        ' function plpgsql_validator(oid)',
        ' language plpgsql',
        '(4 rows)' ), '\dx+' );
    is( scalar pq(q{psql -U postgres -d appdb -A -c '\dx'}),
        lines( 'List of installed extensions', 'Name|Version|Schema|Description', 'plpgsql|1.0|pg_catalog|PL/pgSQL procedural language', '(1 row)' ), '\dx -A' );
    is( scalar pq(q{psql -U postgres -d appdb -t -c '\dx'}), ' plpgsql | 1.0     | pg_catalog | PL/pgSQL procedural language', '\dx -t' );

    my $df = lines(
        '                       List of functions',
        ' Schema | Name | Result data type | Argument data types | Type ',
        '--------+------+------------------+---------------------+------',
        '(0 rows)' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\df'}), $df, '\df: keine eigenen Funktionen' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\df app_*'}), $df, '\df mit Muster ohne Treffer' );
    is( scalar pq(q{psql -U postgres -d appdb -c '\df+'}), lines(
        ( ' ' x 74 ) . 'List of functions',
        ' Schema | Name | Result data type | Argument data types | Type | Volatility | Parallel | Owner | Security | Access privileges | Language | Source code | Description ',
        '--------+------+------------------+---------------------+------+------------+----------+-------+----------+-------------------+----------+-------------+-------------',
        '(0 rows)' ), '\df+' );
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -c '\df now'});
    ok( !$ok && $gap, '\df mit Muster auf eine eingebaute Funktion: Luecke' );
};

subtest 'pg_available_extensions, pg_policy, pg_db_role_setting, pg_proc' => sub {
    is( scalar pq(q{psql -U postgres -d appdb -A -c "select name, default_version, installed_version from pg_available_extensions where name in ('plpgsql', 'pg_trgm', 'uuid-ossp') order by name"}),
        lines( 'name|default_version|installed_version', 'pg_trgm|1.6|', 'plpgsql|1.0|1.0', 'uuid-ossp|1.1|', '(3 rows)' ), 'pg_available_extensions' );
    is( scalar pq(q{psql -U alice -d appdb -At -c "select count(*) from pg_available_extensions"}), '47', '... 47 Erweiterungen' );
    is( scalar pq(q{psql -U postgres -d appdb -c "select * from pg_policy"}), lines(
        ' oid | polname | polrelid | polcmd | polpermissive | polroles | polqual | polwithcheck ',
        '-----+---------+----------+--------+---------------+----------+---------+--------------',
        '(0 rows)' ), 'pg_policy: keine Richtlinien' );
    is( scalar pq(q{psql -U postgres -c "select * from pg_db_role_setting"}), lines(
        ' setdatabase | setrole | setconfig ',
        '-------------+---------+-----------',
        '(0 rows)' ), 'pg_db_role_setting: leer' );
    is( scalar pq(q{psql -U postgres -c "select proname from pg_proc where proname = 'no_such_fn'"}),
        lines( ' proname ', '---------', '(0 rows)' ), 'pg_proc: Funktion gibt es nicht' );
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -At -c "select count(*) from pg_proc where proname = 'now'"});
    ok( !$ok && $gap, 'pg_proc: eingebaute Funktion (Ueberladungen unbekannt): Luecke' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -At -c "select count(*) from pg_proc where proname = '_pg_expandarray'"});
    ok( !$ok && $gap, '... auch in information_schema' );
};

subtest 'information_schema.columns und role_table_grants' => sub {
    is( scalar pq(q{psql -U postgres -d appdb -A -c "select table_schema, table_name, column_name, ordinal_position, data_type, udt_name, character_maximum_length, numeric_precision, numeric_scale, datetime_precision, is_nullable, column_default from information_schema.columns where table_name = 'orders' order by ordinal_position"}),
        lines( 'table_schema|table_name|column_name|ordinal_position|data_type|udt_name|character_maximum_length|numeric_precision|numeric_scale|datetime_precision|is_nullable|column_default',
            'app|orders|id|1|bigint|int8||64|0||YES|',
            'app|orders|email|2|character varying|varchar|200||||YES|',
            'app|orders|created_at|3|timestamp with time zone|timestamptz||||6|YES|',
            'app|orders|total|4|numeric|numeric||10|2||YES|',
            '(4 rows)' ), 'Spalten aus columns des Zustands' );
    is( scalar pq(q{psql -U postgres -d appdb -c "select column_name, ordinal_position from information_schema.columns where table_name = 'orders' and ordinal_position < 3 order by 2"}),
        lines( ' column_name | ordinal_position ', '-------------+------------------', ' id          |                1', ' email       |                2', '(2 rows)' ),
        'cardinal_number rechtsbuendig' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "select pg_typeof(table_name), pg_typeof(ordinal_position), pg_typeof(is_nullable), pg_typeof(data_type) from information_schema.columns where table_name = 'orders' limit 1"}),
        'information_schema.sql_identifier|information_schema.cardinal_number|information_schema.yes_or_no|information_schema.character_data', 'Domaenen' );
    is( scalar pq(q{psql -U report -d appdb -At -c "select count(*) from information_schema.columns where table_name = 'orders'"}), '4', 'mit SELECT sichtbar' );
    is( scalar pq(q{psql -U alice -d appdb -At -c "select count(*) from information_schema.columns where table_name = 'orders'"}), '0', 'ohne Recht unsichtbar' );
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select count(*) from information_schema.columns"});
    ok( !$ok && $gap, 'ungefiltert (Systemrelationen): Luecke' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select count(*) from information_schema.columns where table_schema = 'app'"});
    ok( !$ok && $gap, 'Tabelle ohne columns im Zustand: Luecke' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select table_name from information_schema.columns where column_name = 'email'"});
    ok( !$ok && $gap, 'Spaltenname ohne Tabelle: Luecke' );

    is( scalar pq(q{psql -U report -d appdb -A -c "select * from information_schema.role_table_grants"}),
        lines( 'grantor|grantee|table_catalog|table_schema|table_name|privilege_type|is_grantable|with_hierarchy', 'app_owner|report|appdb|app|orders|SELECT|NO|YES', '(1 row)' ),
        'role_table_grants: eigene Rechte' );
    my $own = lines( 'app_owner|INSERT|YES|NO', 'app_owner|SELECT|YES|YES', 'app_owner|UPDATE|YES|NO', 'app_owner|DELETE|YES|NO', 'app_owner|TRUNCATE|YES|NO',
        'app_owner|REFERENCES|YES|NO', 'app_owner|TRIGGER|YES|NO', 'report|SELECT|NO|YES' );
    is( scalar pq(q{psql -U app_owner -d appdb -At -c "select grantee, privilege_type, is_grantable, with_hierarchy from information_schema.role_table_grants where table_name = 'orders'"}),
        $own, '... Eigentuemer: alle Rechte und die vergebenen' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "select grantee, privilege_type, is_grantable, with_hierarchy from information_schema.role_table_grants where table_name = 'orders'"}),
        $own, '... Superuser sieht alle' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select count(*) from information_schema.role_table_grants"});
    ok( !$ok && $gap, '... Superuser ungefiltert (Kataloge): Luecke' );
};

subtest 'pg_locks' => sub {
    is( scalar pq(q{psql -U postgres -d appdb -A -c "select locktype, database, relation::regclass, mode, granted, fastpath from pg_locks"}),
        lines( 'locktype|database|relation|mode|granted|fastpath', 'relation|16384|pg_locks|AccessShareLock|t|t', 'virtualxid|||ExclusiveLock|t|t', '(2 rows)' ),
        'nur die eigenen Sperren (andere Sitzungen idle)' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "select relation from pg_locks where locktype = 'relation'"}), '12073', 'OID von pg_locks' );
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -c "select * from pg_locks"});
    ok( !$ok && $gap, 'virtualxid unbekannt: Luecke' );
    my $s = clone($initial);
    push @{ $s->{db}{postgres}{activity} }, { pid => 4002, usename => 'report', datname => 'appdb', state => 'active', query => 'select 1' };
    ( $o, $ok, $gap ) = pq( q{psql -U postgres -d appdb -At -c "select count(*) from pg_locks where not granted"}, state => $s );
    ok( !$ok && $gap, 'aktive Sitzung: ihre Sperren sind unbekannt' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select a.pid from pg_locks l join pg_stat_activity a on a.pid = l.pid where not l.granted"});
    ok( !$ok && $gap, 'mit einer zweiten Quelle: weitere eigene Sperren, Luecke' );
};

subtest 'Sitzung, pg_settings, psql -f' => sub {
    is( scalar pq(q{psql -U alice -d appdb -c "set session authorization report"}), 'ERROR:  permission denied to set session authorization', 'Wortlaut 15.8' );
    is( scalar pq(q{psql -U alice -d appdb -A -c "select name, source, sourcefile, sourceline from pg_settings where name = 'max_connections'"}),
        lines( 'name|source|sourcefile|sourceline', 'max_connections|configuration file||', '(1 row)' ), 'sourcefile ohne pg_read_all_settings: NULL' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "select source, sourcefile, sourceline from pg_settings where name = 'max_connections'"}),
        'configuration file|/etc/postgresql/15/main/postgresql.conf|1', '... Superuser sieht sie' );
    my $s = clone($initial);
    $s->{db}{postgres}{members} = { pg_read_all_settings => ['alice'] };
    is( scalar pq( q{psql -U alice -d appdb -At -c "select sourcefile from pg_settings where name = 'max_connections'"}, state => $s ),
        '/etc/postgresql/15/main/postgresql.conf', '... ebenso pg_read_all_settings' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set work_mem = '8MB'" -c "select source, sourcefile, sourceline from pg_settings where name = 'work_mem'"}),
        lines( 'SET', 'session||' ), 'source session: sourcefile NULL' );

    my ( $o, $ok ) = pq(q{sudo -u postgres psql -f /root/secret.sql});
    is( $o, 'psql: error: /root/secret.sql: Permission denied', '-f ohne Leserecht' );
    ok( !$ok, '... Fehler' );
    ( $o, $ok ) = pq(q{sudo -u postgres psql -c "select 1 as x" -f /root/secret.sql});
    is( $o, lines( ' x ', '---', ' 1', '(1 row)', '', '/root/secret.sql: Permission denied' ), '... nach einer anderen Aktion ohne psql: error:' );
    ok( !$ok, '... Fehler' );
    is( scalar pq(q{sudo -u postgres psql -c "select 1 as x" -f /tmp/nosuch.sql}), lines( ' x ', '---', ' 1', '(1 row)', '', '/tmp/nosuch.sql: No such file or directory' ),
        'fehlende Datei nach einer anderen Aktion' );
    is( scalar pq(q{sudo -u postgres psql -f /tmp/ok.sql}), lines( ' y ', '---', ' 2', '(1 row)' ), 'lesbare Datei' );
    is( scalar pq(q{psql -U postgres -f /root/secret.sql}), lines( ' x ', '---', ' 1', '(1 row)' ), 'root liest alles' );
};

subtest 'ORDER BY ueber OIDs, Pooler-Port' => sub {
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -At -c "select rolname from pg_roles order by oid"});
    ok( !$ok && $gap, 'Rolle ohne oid: Reihenfolge unbekannt, Luecke' );
    is( scalar pq(q{psql -U postgres -At -c "select rolname from pg_roles where rolname <> 'alice' order by oid desc"}), lines(qw( report app_owner postgres )),
        'alle Zahlen bekannt: nach Zahl' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -At -c "select rolname from pg_roles where oid > 16000"});
    ok( !$ok && $gap, 'Vergleich < > mit unbekannter Zahl: Luecke' );
    is( scalar pq(q{psql -U postgres -At -c "select rolname from pg_roles where rolname <> 'alice' and oid > 16000 order by 1"}), lines(qw( app_owner report )),
        '... bekannte Zahlen' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select relname from pg_class order by relowner::regrole"});
    ok( !$ok && $gap, 'ORDER BY ::regrole ordnet nach OID: Luecke' );

    ( $o, $ok, $gap ) = pq(q{psql -U postgres -p 6432 -c "select 1"});
    ok( !$ok, 'Pooler-Port: kein Ergebnis' );
    like( $gap // '', qr/pgbouncer/, '... benannte Luecke' );
};

done_testing;
