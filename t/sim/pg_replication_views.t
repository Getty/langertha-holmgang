#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( clone run_command );

# Replikation und WAL im PostgreSQL-Simulator. Behauptet wird:
# pg_stat_replication zeigt je aktivem Slot einen walsender mit den Werten,
# die der Zustand beschreibt oder die aus ihm sicher folgen (flush_lsn = Slot,
# state streaming, async ohne synchronous_standby_names); was der Zustand
# nicht hergibt, ist eine Simulationslücke. pg_wal_lsn_diff rechnet mit
# seinen Argumenten; * / % rechnen wie PostgreSQL; eine unbekannte Spalte ist
# zuerst "column … does not exist". pg_stat_wal_receiver (Primärserver),
# pg_stat_archiver und pg_ls_waldir() antworten, soweit die Ausgabe feststeht.
# Erwartete Ausgaben stammen aus einem postgres:15-Container.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();
my $F = JSON::MaybeXS::false();
my $initial = {
    db => {
        type     => 'linux',
        users    => { postgres => { uid => 105, groups => ['postgres'] } },
        services => { 'postgresql@15-main' => { active => $T } },
        files    => { '/var/lib/postgresql/15/main/pg_wal' => { size => '44G', owner => 'postgres', group => 'postgres', mode => '0700', content => '' } },
        postgres => {
            service    => 'postgresql@15-main',
            cluster    => '15/main',
            port       => 5432,
            wal        => '/var/lib/postgresql/15/main/pg_wal',
            hba_loaded => ['local all all peer'],
            roles      => { postgres => { superuser => $T, login => $T }, viewer => { login => $T }, watcher => { login => $T },
                repl => { login => $T, replication => $T } },
            members    => { pg_monitor => ['watcher'] },
            slots      => {
                standby_a => { type => 'physical', active => $T, active_pid => 3121, retained => '64M',
                    walsender => { usename => 'repl', application_name => 'standby_a', client_addr => '10.1.0.12',
                        write_lag => '00:00:00.0012', flush_lag => '00:00:00.0024', replay_lag => '00:00:00.0048' } },
                old_b     => { type => 'physical', active => $F, retained => '40G' },
            },
        },
    },
};
for my $u (qw( viewer watcher )) { $initial->{db}{users}{$u} = { uid => 1000 + length $u } }

sub pq {
    my ( $sql, %o ) = @_;
    my $flags = $o{flags} // '-At';
    my $who = $o{user} // 'postgres';
    my $q = $sql =~ s/"/\\"/gr;
    my @r = run_command( $o{state} // clone($initial), 'db', qq{sudo -u $who psql -d postgres $flags -c "$q"} );
    return wantarray ? @r : $r[0];
}

subtest 'pg_stat_replication: ein walsender je aktivem Slot' => sub {
    my ( $o, $ok, $gap ) = pq('select count(*) from pg_stat_replication');
    is( $o, '1', 'ein aktiver Slot: eine Zeile' ) or diag $gap;
    ok( $ok && !defined $gap, '… keine Lücke' );
    ( $o, $ok, $gap ) = pq('select pid, usename, application_name, client_addr, state, sync_priority, sync_state, write_lag, flush_lag, replay_lag from pg_stat_replication');
    is( $o, '3121|repl|standby_a|10.1.0.12|streaming|0|async|00:00:00.0012|00:00:00.0024|00:00:00.0048', 'Werte aus dem Zustand, state streaming, async' )
        or diag $gap;
    is( scalar pq('select flush_lsn = restart_lsn, pg_wal_lsn_diff(pg_current_wal_lsn(), flush_lsn) from pg_stat_replication r join pg_replication_slots s on s.active_pid = r.pid'),
        't|67108864', 'flush_lsn ist die Position des Slots: 64 MB hinter dem Primärserver' );
    ( $o, $ok, $gap ) = pq('select sent_lsn from pg_stat_replication');
    ok( defined $gap, 'sent_lsn eines nachhängenden Standbys ohne Angabe im Zustand: Lücke' );
    unlike( $o, qr/\d\/[0-9A-F]/, '… keine erfundene Position' );

    my $s = clone($initial);
    $s->{db}{postgres}{slots}{standby_a}{active} = $F;
    is( scalar pq( 'select count(*) from pg_stat_replication', state => $s ), '0', 'ohne aktiven Slot: keine Zeile' );

    ( $o, $ok, $gap ) = pq( 'select pid, usename, application_name, client_addr, state from pg_stat_replication', user => 'viewer' );
    is( $o, '3121|repl|standby_a||', 'ohne pg_read_all_stats: nur pid, usename, application_name' ) or diag $gap;
    is( scalar pq( 'select state from pg_stat_replication', user => 'watcher' ), 'streaming', 'pg_monitor sieht alles' );
};

subtest 'pg_wal_lsn_diff und Rechenzeichen' => sub {
    is( scalar pq(q{select pg_wal_lsn_diff('0/3000000', '0/1000000'), pg_wal_lsn_diff('0/3000000', '0/1000000') / 1024 / 1024, pg_wal_lsn_diff('0/1000000', '0/3000000')}),
        '33554432|32.0000000000000000|-33554432', 'Differenz der Argumente, numeric-Division' );
    my ( $o, $ok, $gap ) = pq(q{select pg_wal_lsn_diff('foo', '0/0')}, flags => '');
    is( $o, qq{ERROR:  invalid input syntax for type pg_lsn: "foo"\nLINE 1: select pg_wal_lsn_diff('foo', '0/0')\n                               ^}, 'ungültige LSN' );
    is( scalar pq('select slot_name, pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn) / 1024 / 1024 from pg_replication_slots order by 1'),
        "old_b|40960.000000000000\nstandby_a|64.0000000000000000", 'zurückgehaltenes WAL je Slot über LSNs' );
    is( scalar pq('select 7 * 2, 7 / 2, -7 / 2, 7 % 3, 2 + 3 * 4, (2 + 3) * 4, 8 / 2 / 2'), '14|3|-3|1|14|20|2', '* / % mit Vorrang, Ganzzahldivision' );
    ( $o, $ok, $gap ) = pq('select nosuch * 2 from pg_replication_slots');
    is( $o, qq{ERROR:  column "nosuch" does not exist\nLINE 1: select nosuch * 2 from pg_replication_slots\n               ^}, 'unbekannte Spalte: zuerst der Spaltenfehler, mit LINE-Zeile' );
    ok( !$ok && !defined $gap, '… keine Lücke' );
    ( $o, $ok, $gap ) = pq('select nosuch from pg_stat_wal_receiver');
    is( $o, qq{ERROR:  column "nosuch" does not exist\nLINE 1: select nosuch from pg_stat_wal_receiver\n               ^}, '… auch ohne Zeilen' );
};

subtest 'pg_stat_wal_receiver, pg_stat_archiver, pg_ls_waldir()' => sub {
    my ( $o, $ok, $gap ) = pq('select count(*) from pg_stat_wal_receiver');
    is( $o, '0', 'Primärserver: kein WAL-Empfänger' ) or diag $gap;
    is( scalar pq('select pg_is_in_recovery()'), 'f', 'pg_is_in_recovery()' );
    ( $o, $ok, $gap ) = pq('select archived_count, last_archived_wal, failed_count, last_failed_wal from pg_stat_archiver');
    is( $o, '0||0|', 'archive_mode aus: nichts archiviert' ) or diag $gap;
    ( $o, $ok, $gap ) = pq('select stats_reset from pg_stat_archiver');
    ok( defined $gap, 'stats_reset: Zeitpunkt nicht im Zustand, Lücke' );
    ( $o, $ok, $gap ) = pq('select count(*), sum(size), pg_size_pretty(sum(size)) from pg_ls_waldir()');
    is( $o, '2816|47244640256|44 GB', 'pg_ls_waldir(): Segmente zu 16 MB' ) or diag $gap;
    ( $o, $ok, $gap ) = pq('select name from pg_ls_waldir() limit 1');
    ok( defined $gap, 'Segmentnamen stehen nicht im Zustand: Lücke' );
    ( $o, $ok, $gap ) = pq( 'select count(*) from pg_ls_waldir()', user => 'viewer' );
    is( $o, 'ERROR:  permission denied for function pg_ls_waldir', 'ohne pg_monitor: abgewiesen' );
    is( scalar pq( 'select count(*) from pg_ls_waldir()', user => 'watcher' ), '2816', 'pg_monitor darf' );
};

done_testing;
