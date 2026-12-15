#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( clone run_command );

# PostgreSQL-Simulator: Sitzung, Kataloge, psql -f und stdin. Behauptet wird:
# SET ROLE / SET SESSION AUTHORIZATION / SET param gelten bis zum Ende des
# psql-Aufrufs, current_user und die Rechtepruefung folgen; pg_hba_file_rules
# zeigt netmask, options und error (NULL fuer gueltige Zeilen, der Parse-Fehler
# fuer kaputte); psql -f und SQL auf stdin laufen Anweisung fuer Anweisung
# weiter nach einem Fehler, mit dem Praefix psql:DATEI:ZEILE bei -f;
# Zeitstempeldifferenzen ab 24 h mit Tagen, reltuples als float4, SELECT * in
# Katalogreihenfolge, OIDs als Zahl oder Luecke, fremde Sitzungen in
# pg_stat_activity ohne Rechte nur mit <insufficient privilege>.
# Erwartete Ausgaben stammen aus einem postgres:15-Container.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();
my $hba = <<'EOT';
# comment
local   all             postgres                                peer
local   all             all                                     peer map=omap
host    all             all             127.0.0.1/32            scram-sha-256
host    appdb,other     api,+grp        10.20.0.0/16            md5
host    all             all             10.0.0.0  255.0.0.0     trust
host    all             all             samehost                trust
host    all             all             10.1.0.0/16             md6
host    all             all             10.2.0.0/16             scram-sha-256 clientcert=verify-ca
hostx   all             all             10.3.0.0/16             md5
host    all             all
host    all             all             10.4.0.300/16           md5
host    all             all             10.5.0.0/16
host    all             all             ::1/128                 trust
host    all             all             10.6.0.0/40             md5
local   all             all             md5   extra
host    all             all             all                     reject
EOT
my $initial = {
    db => {
        type     => 'linux',
        users    => { postgres => { uid => 105, groups => ['postgres'] } },
        services => { 'postgresql@15-main' => { active => $T } },
        files    => {
            '/etc/postgresql/15/main/pg_hba.conf' => $hba,
            '/root/f.sql' => "select 1 as x;\nselect nosuch\n  from pg_roles;\nset work_mem = '8MB';\nshow work_mem;\nselect 2 as y;\n",
            '/tmp/big.sql' => { size => '2G' },
        },
        postgres => {
            service    => 'postgresql@15-main',
            cluster    => '15/main',
            port       => 5432,
            hba        => '/etc/postgresql/15/main/pg_hba.conf',
            hba_loaded => ['local all all trust'],
            settings   => { max_connections => 100, fsync => 'on' },
            roles      => { postgres => { superuser => $T, login => $T }, alice => { login => $T }, bob => { login => $T }, grp => {} },
            members    => { grp => ['alice'] },
            databases  => { appdb => { owner => 'postgres', size => '7653 kB' } },
            schemas    => { 'appdb.public' => { owner => 'postgres' } },
            tables     => {
                'appdb.public.t1' => { owner => 'postgres', n_live_tup => 1200000, size => '42M' },
                'appdb.public.t2' => { owner => 'postgres', n_live_tup => 0 },
                'appdb.public.t3' => { owner => 'postgres', n_live_tup => 0 },
            },
            grants   => { 'table:appdb.public.t3' => { grp => ['SELECT'] }, 'database:appdb' => { PUBLIC => ['CONNECT'] },
                'schema:appdb.public' => { PUBLIC => ['USAGE'] } },
            activity => [ { pid => 4001, usename => 'bob', datname => 'appdb', client_addr => '10.1.0.7', application_name => 'psql', state => 'idle' } ],
        },
    },
};

sub pq {
    my ( $cmd, %o ) = @_;
    my @r = run_command( clone( $o{state} // $initial ), 'db', $cmd );
    return wantarray ? @r : $r[0];
}

subtest 'Restbefunde: Intervalle, reltuples, SELECT *, OIDs, Fehler' => sub {
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select timestamptz '2026-10-24 08:00:00+00' - timestamptz '2026-10-23 06:00:00+00', timestamptz '2026-10-23 06:00:00+00' - timestamptz '2026-10-24 08:00:00+00', timestamptz '2026-10-24 08:00:00+00' - timestamptz '2026-10-23 08:00:00+00', timestamptz '2026-10-24 08:00:00+00' - timestamptz '2026-10-24 06:00:00+00'"});
    is( $o, '1 day 02:00:00|-1 days -02:00:00|1 day|02:00:00', 'Zeitstempeldifferenz: volle 24 h als Tage' ) or diag $gap;

    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -c "select relname, reltuples from pg_class where relname = 't1'"});
    is( $o, " relname | reltuples \n---------+-----------\n t1      |   1.2e+06\n(1 row)", 'reltuples ist float4' ) or diag $gap;

    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -c "select * from pg_roles where rolname = 'alice'"});
    ok( !$ok && $gap, 'SELECT * mit unbekannter OID (Rolle ohne oid): Luecke statt Name' );
    my $s = clone($initial);
    $s->{db}{postgres}{roles}{alice}{oid} = 16390;
    ( $o, $ok, $gap ) = pq( q{psql -U postgres -d appdb -c "select * from pg_roles where rolname = 'alice'"}, state => $s );
    is( $o, join( "\n",
        ' rolname | rolsuper | rolinherit | rolcreaterole | rolcreatedb | rolcanlogin | rolreplication | rolconnlimit | rolpassword | rolvaliduntil | rolbypassrls | rolconfig |  oid  ',
        '---------+----------+------------+---------------+-------------+-------------+----------------+--------------+-------------+---------------+--------------+-----------+-------',
        ' alice   | f        | t          | f             | f           | t           | f              |           -1 | ********    |               | f            |           | 16390',
        '(1 row)' ), 'SELECT * in Katalogreihenfolge, OID aus dem Zustand' ) or diag $gap;

    is( scalar pq(q{psql -U postgres -d appdb -At -c "select relowner, relnamespace, relowner::regrole from pg_class where relname = 't1'"}),
        '10|2200|postgres', 'feste OIDs von initdb (postgres, public), ::regrole zeigt den Namen' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select oid from pg_class where relname = 't1'"});
    ok( !$ok && $gap, 'OID einer Tabelle ohne oid im Zustand: Luecke' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "select c.relname from pg_class c join pg_roles r on r.oid = c.relowner where r.rolname = 'postgres' order by 1 limit 1"}),
        't1', 'JOIN ueber OIDs' );

    ( $o, $ok ) = pq(q{psql -U postgres -d appdb -c "select x.foo from pg_roles"});
    is( $o, qq{ERROR:  missing FROM-clause entry for table "x"\nLINE 1: select x.foo from pg_roles\n               ^}, 'unbekannter Qualifier' );
    ( $o, $ok ) = pq(q{psql -U postgres -d appdb -c "select pg_roles.rolname from pg_roles r"});
    is( $o, qq{ERROR:  invalid reference to FROM-clause entry for table "pg_roles"\nLINE 1: select pg_roles.rolname from pg_roles r\n               ^\nHINT:  Perhaps you meant to reference the table alias "r".},
        'Name statt Alias' );

    is( scalar pq(q{psql -U postgres -d appdb -At -c "select pg_database_size('appdb')"}), '7836672', 'pg_database_size aus dem Zustand' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -At -c "select pg_database_size('postgres')"});
    ok( !$ok && $gap && $o eq '', 'pg_database_size ohne Groesse: Luecke statt 0' );
    ( $o, $ok ) = pq(q{psql -U postgres -d appdb -c "select pg_database_size('nosuch')"});
    is( $o, 'ERROR:  database "nosuch" does not exist', 'unbekannte Datenbank' );
};

subtest 'pg_stat_activity: fremde Sitzungen ohne Rechte' => sub {
    is( scalar pq(q{psql -U alice -d appdb -At -c "select usename, application_name, state, client_addr, backend_type, query from pg_stat_activity where usename = 'bob'"}),
        'bob|psql||||<insufficient privilege>', 'fremde Rolle: nur wer und wo' );
    is( scalar pq(q{psql -U alice -d appdb -At -c "select usename, state, backend_type from pg_stat_activity where usename = 'alice'"}),
        'alice|active|client backend', 'eigene Sitzung voll' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "select state from pg_stat_activity where usename = 'bob'"}), 'idle', 'Superuser sieht alles' );
};

subtest 'pg_hba_file_rules: netmask, options, error' => sub {
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -A -c "select line_number, type, database, user_name, address, netmask, auth_method, options, error from pg_hba_file_rules"});
    is( $o, join( "\n",
        'line_number|type|database|user_name|address|netmask|auth_method|options|error',
        '2|local|{all}|{postgres}|||peer||',
        '3|local|{all}|{all}|||peer|{map=omap}|',
        '4|host|{all}|{all}|127.0.0.1|255.255.255.255|scram-sha-256||',
        '5|host|{appdb,other}|{api,+grp}|10.20.0.0|255.255.0.0|md5||',
        '6|host|{all}|{all}|10.0.0.0|255.0.0.0|trust||',
        '7|host|{all}|{all}|samehost||trust||',
        '8||||||||invalid authentication method "md6"',
        '9||||||||clientcert can only be configured for "hostssl" rows',
        '10||||||||invalid connection type "hostx"',
        '11||||||||end-of-line before IP address specification',
        '12||||||||specifying both host name and CIDR mask is invalid: "10.4.0.300/16"',
        '13||||||||end-of-line before authentication method',
        '14|host|{all}|{all}|::1|ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff|trust||',
        '15||||||||invalid CIDR mask in address "10.6.0.0/40"',
        '16||||||||authentication option not in name=value format: extra',
        '17|host|{all}|{all}|all||reject||',
        '(16 rows)' ), 'wie PostgreSQL 15' ) or diag $gap;
    is( scalar pq(q{psql -U postgres -d appdb -At -c "select line_number from pg_hba_file_rules where error is not null order by 1 limit 2"}), "8\n9",
        'Pruefung vor dem reload: Zeilen mit error' );
};

subtest 'SET ROLE, SET SESSION AUTHORIZATION' => sub {
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set role alice" -c "select current_user, session_user"}), "SET\nalice|postgres", 'SET ROLE' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set role grp; select current_user, session_user; select count(*) from t3; reset role; select current_user"}),
        "SET\ngrp|postgres\n0\nRESET\npostgres", 'RESET ROLE' );
    my ( $o, $ok ) = pq(q{psql -U postgres -d appdb -c "set role alice; select count(*) from t2"});
    is( $o, "SET\nERROR:  permission denied for table t2", 'die Rechtepruefung folgt der Rolle' );
    ok( !$ok, '... Fehler' );
    is( scalar pq(q{psql -U alice -d appdb -At -c "set role grp" -c "select current_user"}), "SET\ngrp", 'Mitglied darf die Rolle annehmen' );
    is( scalar pq(q{psql -U alice -d appdb -c "set role bob"}), 'ERROR:  permission denied to set role "bob"', 'fremde Rolle' );
    is( scalar pq(q{psql -U alice -d appdb -c "set role nosuch"}), 'ERROR:  role "nosuch" does not exist', 'unbekannte Rolle' );
    is( scalar pq(q{psql -U alice -d appdb -c "set session authorization bob"}), 'ERROR:  permission denied to set session authorization',
        'SET SESSION AUTHORIZATION ohne Superuser' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set session authorization alice; select current_user, session_user; set role grp; select current_user, session_user"}),
        "SET\nalice|alice\nSET\ngrp|alice", 'SET SESSION AUTHORIZATION, danach SET ROLE' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set session authorization alice" -c "set session authorization bob" -c "select current_user, session_user"}),
        "SET\nSET\nbob|bob", 'der angemeldete Superuser darf weiter wechseln' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set role alice; set role none; select current_user"}), "SET\nSET\npostgres", 'SET ROLE NONE' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "show is_superuser" -c "set role alice" -c "show is_superuser" -c "show role" -c "show session_authorization"}),
        "on\nSET\noff\nalice\npostgres", 'SHOW is_superuser, role, session_authorization' );
};

subtest 'SET param, SHOW, RESET' => sub {
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set work_mem = '64MB'; show work_mem; set work_mem = 65536; show work_mem; set work_mem to '1GB'; show work_mem; set work_mem = 1000; show work_mem; select current_setting('work_mem')"}),
        "SET\n64MB\nSET\n64MB\nSET\n1GB\nSET\n1000kB\n1000kB", 'Speicher: groesste glatte Einheit' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set statement_timeout = 5000; show statement_timeout; set statement_timeout = '5min'; show statement_timeout; set statement_timeout = '90s'; show statement_timeout; reset statement_timeout; show statement_timeout"}),
        "SET\n5s\nSET\n5min\nSET\n90s\nRESET\n0", 'Zeit, RESET auf den Standard' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set work_mem = default; show work_mem"}), "SET\n4MB", 'DEFAULT' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set work_mem = '64MB'; select name, setting, source, reset_val from pg_settings where name = 'work_mem'"}),
        "SET\nwork_mem|65536|session|4096", 'pg_settings zeigt den Wert der Sitzung' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set synchronous_commit = off; show synchronous_commit"}), "SET\noff", 'enum' );
    is( scalar pq(q{psql -U postgres -d appdb -c "set work_mem = 'abc'"}), 'ERROR:  invalid value for parameter "work_mem": "abc"', 'ungueltiger Wert' );
    is( scalar pq(q{psql -U postgres -d appdb -c "set nosuch_param = 1"}), 'ERROR:  unrecognized configuration parameter "nosuch_param"', 'unbekannt' );
    is( scalar pq(q{psql -U postgres -d appdb -c "set max_connections = 10"}),
        'ERROR:  parameter "max_connections" cannot be changed without restarting the server', 'postmaster' );
    is( scalar pq(q{psql -U postgres -d appdb -c "set fsync = off"}), 'ERROR:  parameter "fsync" cannot be changed now', 'sighup' );
    is( scalar pq(q{psql -U alice -d appdb -c "set log_min_duration_statement = 10"}),
        'ERROR:  permission denied to set parameter "log_min_duration_statement"', 'superuser-Kontext' );
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -c "set local work_mem = '64MB'"});
    like( $gap, qr/SET LOCAL/i, 'SET LOCAL (Transaktion): Luecke' );
    is( scalar pq(q{psql -U postgres -d appdb -At -c "set work_mem = '64MB'"}), 'SET', 'nur die Sitzung' );
};

subtest 'psql -f und stdin' => sub {
    my $want = join "\n", ' x ', '---', ' 1', '(1 row)', '', qq{psql:/root/f.sql:3: ERROR:  column "nosuch" does not exist}, 'LINE 1: select nosuch',
        '               ^', 'SET', ' work_mem ', '----------', ' 8MB', '(1 row)', '', ' y ', '---', ' 2', '(1 row)';
    my ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -f /root/f.sql});
    is( $o, $want, '-f: Anweisung fuer Anweisung, Fehler mit psql:DATEI:ZEILE, weiter' ) or diag $gap;
    ok( $ok, '... Exit 0 ohne ON_ERROR_STOP' );
    is( scalar pq(q{cd /root && psql -U postgres -d appdb -f f.sql}) =~ s/psql:f\.sql:3/psql:\/root\/f.sql:3/r, $want, '-f relativ zum Arbeitsverzeichnis' );
    ( $o, $ok ) = pq(q{psql -U postgres -d appdb -v ON_ERROR_STOP=1 -f /root/f.sql});
    is( $o, join( "\n", ' x ', '---', ' 1', '(1 row)', '', qq{psql:/root/f.sql:3: ERROR:  column "nosuch" does not exist}, 'LINE 1: select nosuch', '               ^' ),
        'ON_ERROR_STOP haelt an' );
    ok( !$ok, '... mit Fehlerstatus' );
    ( $o, $ok ) = pq(q{psql -U postgres -d appdb -f /tmp/nosuch.sql});
    is( $o, 'psql: error: /tmp/nosuch.sql: No such file or directory', 'Datei fehlt' );
    ok( !$ok, '... Fehler' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb -f /tmp/big.sql});
    ok( $gap, 'Datei nur mit Groesse: Luecke' );

    ( $o, $ok, $gap ) = pq(qq{psql -U postgres -d appdb <<'EOF'\nselect 1 as x;\nselect nosuch\n  from pg_roles;\nset work_mem = '8MB';\nshow work_mem;\nselect 2 as y;\nEOF});
    is( $o, $want =~ s/psql:\/root\/f\.sql:3: //r, 'stdin (Heredoc): ohne Dateipraefix' ) or diag $gap;
    ok( $ok, '... Exit 0' );
    is( scalar pq(q{echo 'select 5' | psql -U postgres -d appdb -At}), '5', 'Pipe, letzte Anweisung ohne Semikolon' );
    is( scalar pq(q{psql -U postgres -d appdb -At < /root/f.sql}) =~ s/\n.*//sr, '1', 'Umleitung aus einer Datei' );
    ( $o, $ok, $gap ) = pq(q{psql -U postgres -d appdb});
    like( $gap, qr/interaktiv/, 'ohne -c, -f und stdin: interaktiv, Luecke' );
};

done_testing;
