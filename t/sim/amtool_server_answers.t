#!/usr/bin/env perl
# amtool against amtool and Alertmanager 0.28.1: --duration read like Prometheus'
# model.ParseDuration (y, w, d, h, m, s, ms, biggest unit first) with its error texts,
# what only the server refuses (an end in the past, start equal to end), silence expire
# (404 for an unknown ID, 422 for one that is no UUID, the expiry time as the new end),
# silence query -q in the order of the API, config routes without --config.file and
# without a URL, and the connection of config routes and config show. Every expected
# text was taken from the real tools in a throwaway container.
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( clone run_command );

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $url  = 'http://localhost:9093';
my $main = '/etc/alertmanager/alertmanager.yml';
my $config = "route:\n  receiver: team\n  routes:\n    - receiver: dba\n      matchers:\n        - team=\"db\"\nreceivers:\n  - name: team\n  - name: dba\n";
my $tree   = "Routing tree:\n.\n└── default-route  receiver: team\n    └── {team=\"db\"}  receiver: dba";
my $initial = {
    mon => {
        type     => 'linux',
        clock    => 'Oct 24 09:12',
        files    => { $main => $config },
        services => {
            alertmanager => {
                active        => JSON::MaybeXS::true(),
                config_check  => 'alertmanager',
                config_main   => $main,
                running       => { $main => $config },
                alert_targets => { db1 => { instance => 'db1:9100', team => 'db' } },
                alerts        => [ { alertname => 'DiskFull', target => 'db1', since => '2026-10-24 06:58:12 UTC' } ],
            },
        },
    },
};

sub fresh { return clone($initial) }

sub stopped {
    my $state = fresh();
    $state->{mon}{services}{alertmanager}{active} = JSON::MaybeXS::false();
    return $state;
}

sub run_ok {
    my ( $state, $command, $name ) = @_;
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );
    ok( $ok, "$name: gelingt" ) or diag $out;
    is( $gap, undef, "$name: keine Simulationslücke" );
    return $out;
}

sub run_err {
    my ( $state, $command, $error, $name ) = @_;
    my $before = clone($state);
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );
    ok( !$ok, "$name: scheitert" );
    is( $out, $error, "$name: echte Fehlermeldung" );
    is( $gap, undef, "$name: keine Simulationslücke" );
    is_deeply( $state, $before, "$name: Zustand unverändert" );
}

sub run_gap {
    my ( $state, $command, $name ) = @_;
    my $before = clone($state);
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );
    is( $out, '', "$name: neutrale Antwort" );
    like( $gap // '', qr/\Aamtool /, "$name: Simulationslücke" );
    is_deeply( $state, $before, "$name: Zustand unverändert" );
}

sub silences { return $_[0]{mon}{services}{alertmanager}{silences} }

# --- 1. --duration: Prometheus' ParseDuration, seine Einheiten und Meldungen ----------------
{
    for my $bad (
        [ '-d 5x',                        'unknown unit "x" in duration "5x"' ],
        [ '-d 1.5h',                      'unknown unit "." in duration "1.5h"' ],
        [ '-d 1us',                       'unknown unit "us" in duration "1us"' ],
        [ '-d 1H',                        'unknown unit "H" in duration "1H"' ],
        [ '-d 1hm',                       'unknown unit "hm" in duration "1hm"' ],
        [ q{-d '1h '},                    'unknown unit "h " in duration "1h "' ],
        [ '-d 2ü',                        'unknown unit "ü" in duration "2ü"' ],
        [ q{-d '5"x'},                    'unknown unit "\"x" in duration "5\"x"' ],
        [ '-d 5',                         'not a valid duration string: "5"' ],
        [ '-d abc',                       'not a valid duration string: "abc"' ],
        [ '-d x5',                        'not a valid duration string: "x5"' ],
        [ '--duration=-1h',               'not a valid duration string: "-1h"' ],
        [ '-d 2h1d',                      'not a valid duration string: "2h1d"' ],
        [ '-d 1d1d',                      'not a valid duration string: "1d1d"' ],
        [ '-d 1m1h',                      'not a valid duration string: "1m1h"' ],
        [ '-d 1ms5s',                     'not a valid duration string: "1ms5s"' ],
        [ '-d 99999999999999999999999h',  'not a valid duration string: "99999999999999999999999h"' ],
        [ '--duration=',                  'empty duration string' ],
        [ '-d 293y',                      'duration out of range' ],
        [ '-d 2562048h',                  'duration out of range' ],
        [ '-d 0',                         'silence duration must be greater than 0' ],
        [ '-d 0s',                        'silence duration must be greater than 0' ],
        [ '-d 0h0m',                      'silence duration must be greater than 0' ],
    ) {
        my ( $flag, $error ) = @$bad;
        run_err( fresh(), "amtool silence add -c x a=b $flag --alertmanager.url=$url", "amtool: error: $error", "silence add $flag" );
    }
    # die Dauer wird vor dem Kommentar und vor der Verbindung geprüft
    run_err( fresh(), "amtool silence add a=b -d 5x --alertmanager.url=$url", 'amtool: error: unknown unit "x" in duration "5x"', 'falsche Dauer ohne Kommentar' );
    run_err( stopped(), "amtool silence add -c x a=b -d 5x --alertmanager.url=$url", 'amtool: error: unknown unit "x" in duration "5x"', 'falsche Dauer, gestoppt' );

    # Tage, Wochen, Jahre (365 Tage) und Kombinationen, die größte Einheit zuerst
    for my $good (
        [ '1d',       '2026-10-25T07:12:00Z' ],
        [ '1w',       '2026-10-31T07:12:00Z' ],
        [ '1y',       '2027-10-24T07:12:00Z' ],
        [ '1d2h',     '2026-10-25T09:12:00Z' ],
        [ '1h30m',    '2026-10-24T08:42:00Z' ],
        [ '90m',      '2026-10-24T08:42:00Z' ],
        [ '1h500ms',  '2026-10-24T08:12:00Z' ],
        [ '1y2w3d4h5m6s7ms', '2027-11-10T11:17:06Z' ],
    ) {
        my ( $d, $end ) = @$good;
        my $state = fresh();
        run_ok( $state, "amtool silence add -c x a=b -d $d --alertmanager.url=$url", "silence add -d $d" );
        is( silences($state)->[0]{ends}, $end, "silence add -d $d: Ende" );
    }
    for my $d (qw( 292y 2562047h )) {
        my $state = fresh();
        run_ok( $state, "amtool silence add -c x a=b -d $d --alertmanager.url=$url", "silence add -d $d: gerade noch im Bereich" );
        is( scalar @{ silences($state) }, 1, "silence add -d $d: angelegt" );
    }
    # mit --end zählt --duration nicht, auch eine falsche nicht
    my $state = fresh();
    run_ok( $state, "amtool silence add -c x a=b --end=2026-10-24T12:00:00Z -d 5x --alertmanager.url=$url", '--end mit falscher Dauer' );
    is( silences($state)->[0]{ends}, '2026-10-24T12:00:00Z', '--end mit falscher Dauer: Ende aus --end' );
    # unter einer Sekunde entscheidet die Laufzeit der Anfrage: eine Lücke
    run_gap( fresh(), "amtool silence add -c x a=b -d 500ms --alertmanager.url=$url", 'silence add -d 500ms' );
}

# --- 2. was erst der Server ablehnt -------------------------------------------------------
{
    my $past = 'amtool: error: [POST /silences][400] postSilencesBadRequest  Failed to create silence: end time can\'t be in the past';
    my $same = 'amtool: error: [POST /silences][400] postSilencesBadRequest  Failed to create silence: start time must be before end time';
    run_err( fresh(), "amtool silence add -c x a=b --start=2019-01-01T00:00:00Z --end=2020-01-01T00:00:00Z --alertmanager.url=$url", $past, 'Ende in der Vergangenheit' );
    run_err( fresh(), "amtool silence add -c x a=b --start=2019-01-01T00:00:00Z -d 1h --alertmanager.url=$url", $past, 'Ende in der Vergangenheit über --duration' );
    run_err( fresh(), "amtool silence add -c x a=b --start=2026-10-24T12:00:00Z --end=2026-10-24T12:00:00Z --alertmanager.url=$url", $same, 'Beginn gleich Ende' );
    run_err( fresh(), "amtool silence add -c x a=b --start=2020-01-01T00:00:00Z --end=2020-01-01T00:00:00Z --alertmanager.url=$url", $same, 'Beginn gleich Ende in der Vergangenheit' );
    # amtool selbst lehnt Beginn gleich Ende nicht ab: die Anfrage geht hinaus
    run_err( stopped(), "amtool silence add -c x a=b --start=2026-10-24T12:00:00Z --end=2026-10-24T12:00:00Z --alertmanager.url=$url",
        qq{amtool: error: Post "$url/api/v2/silences": dial tcp [::1]:9093: connect: connection refused}, 'Beginn gleich Ende, gestoppt' );
    run_err( fresh(), "amtool silence add -c x a=b --end=2020-01-01T00:00:00Z --alertmanager.url=$url", 'amtool: error: silence cannot start after it ends', 'Ende vor Beginn' );
}

# --- 3. silence expire: 404, 422 und das Ende ist der Zeitpunkt des Ablaufs ---------------
{
    my $nf  = 'amtool: error: [DELETE /silence/{silenceID}][404] deleteSilenceNotFound ';
    my $bad = 'amtool: error: [DELETE /silence/{silenceID}] deleteSilence (status 422): {}';
    my $state = fresh();
    my $a1 = run_ok( $state, "amtool silence add -c c1 n=a1 -d 3h --alertmanager.url=$url", 'aktive Silence 1' );
    my $a2 = run_ok( $state, "amtool silence add -c c2 n=a2 -d 1h --alertmanager.url=$url", 'aktive Silence 2' );
    my $p1 = run_ok( $state, "amtool silence add -c p1 n=p1 --start=2026-10-24T09:12:00Z -d 1h --alertmanager.url=$url", 'wartende Silence' );

    run_err( clone($state), "amtool silence expire 00000000-0000-0000-0000-000000000000 --alertmanager.url=$url", $nf, 'expire unbekannte ID' );
    run_err( clone($state), 'amtool silence expire ' . uc($a1) . " --alertmanager.url=$url", $nf, 'expire mit Großbuchstaben' );
    run_err( clone($state), 'amtool silence expire ' . ( $a1 =~ tr/-//dr ) . " --alertmanager.url=$url", $nf, 'expire ohne Bindestriche' );
    run_err( clone($state), "amtool silence expire '{$a1}' --alertmanager.url=$url", $nf, 'expire in geschweiften Klammern' );
    run_err( clone($state), "amtool silence expire urn:uuid:$a1 --alertmanager.url=$url", $nf, 'expire als URN' );
    run_err( clone($state), "amtool silence expire URN:UUID:00000000-0000-0000-0000-000000000000 --alertmanager.url=$url", $nf, 'expire als URN in Großbuchstaben' );
    run_err( clone($state), "amtool silence expire a/b --alertmanager.url=$url", $bad, 'expire mit Schrägstrich' );
    run_err( clone($state), "amtool silence expire 0000000-00000-0000-0000-000000000000 --alertmanager.url=$url", $bad, 'expire mit verschobenem Bindestrich' );
    run_err( clone($state), "amtool silence expire abc --alertmanager.url=$url", $bad, 'expire mit einer ID, die keine UUID ist' );
    run_err( clone($state), "amtool silence expire 00000000-0000-0000-0000-00000000000g --alertmanager.url=$url", $bad, 'expire mit einem Zeichen außerhalb von Hex' );
    run_err( clone($state), "amtool silence expire abc $a1 --alertmanager.url=$url", $bad, 'expire: die erste ID scheitert, die zweite bleibt' );
    run_err( clone($state), "amtool silence expire 00000000-0000-0000-0000-000000000000 abc --alertmanager.url=$url", $nf, 'expire: die erste Meldung zählt' );

    # der Reihe nach: was vor dem Fehler kommt, ist abgelaufen, was danach kommt, nicht
    my $part = clone($state);
    my ( $out, $ok ) = run_command( $part, 'mon', "amtool silence expire $a1 00000000-0000-0000-0000-000000000000 $a2 --alertmanager.url=$url" );
    ok( !$ok, 'expire mit unbekannter ID in der Mitte scheitert' );
    is( $out, $nf, 'expire mit unbekannter ID in der Mitte: 404' );
    is_deeply( [ map { $_->{state} } @{ silences($part) } ], [qw( expired active pending )], 'expire der Reihe nach' );

    # das Ende einer abgelaufenen Silence ist der Zeitpunkt des Ablaufs, bei einer wartenden auch der Beginn
    run_ok( $state, "amtool silence expire $a1 $p1 --alertmanager.url=$url", 'expire aktiv und wartend' );
    my ( $s1, undef, $s3 ) = @{ silences($state) };
    is_deeply( [ @{$s1}{qw( starts ends state )} ], [ '2026-10-24T07:12:00Z', '2026-10-24T07:12:00Z', 'expired' ], 'aktive: Ende ist jetzt' );
    is_deeply( [ @{$s3}{qw( starts ends state )} ], [ '2026-10-24T07:12:00Z', '2026-10-24T07:12:00Z', 'expired' ], 'wartende: Beginn und Ende sind jetzt' );

    # eine abgelaufene noch einmal: gelingt, ändert nichts
    $state->{mon}{clock} = 'Oct 24 09:40';
    my $before = clone( silences($state) );
    run_ok( $state, "amtool silence expire $a1 --alertmanager.url=$url", 'expire einer abgelaufenen' );
    is_deeply( [ map { @{$_}{qw( id starts ends state )} } @{ silences($state) } ], [ map { @{$_}{qw( id starts ends state )} } @$before ],
        'expire einer abgelaufenen: unverändert' );

    is( run_ok( clone($state), "amtool silence query --expired --alertmanager.url=$url", 'query --expired' ), join( "\n",
        'ID                                    Matchers  Ends At                  Created By  Comment  ',
        "$a1  n=\"a1\"    2026-10-24 07:12:00 UTC  root        c1       ",
        "$p1  n=\"p1\"    2026-10-24 07:12:00 UTC  root        p1       ",
    ), 'query --expired: Ende ist der Ablauf' );
}

# --- 4. silence query -q: die Reihenfolge der API ----------------------------------------
{
    my $state = fresh();
    my %id;
    $id{a1} = run_ok( $state, "amtool silence add -c c n=a1 -d 3h --alertmanager.url=$url", 'a1' );
    $id{a2} = run_ok( $state, "amtool silence add -c c n=a2 -d 1h --alertmanager.url=$url", 'a2' );
    $id{a3} = run_ok( $state, "amtool silence add -c c n=a3 -d 2h --alertmanager.url=$url", 'a3' );
    $id{p1} = run_ok( $state, "amtool silence add -c c n=p1 --start=2026-10-24T09:12:00Z -d 1h --alertmanager.url=$url", 'p1' );
    $id{p2} = run_ok( $state, "amtool silence add -c c n=p2 --start=2026-10-24T08:12:00Z -d 5h --alertmanager.url=$url", 'p2' );
    $id{x1} = run_ok( $state, "amtool silence add -c c n=x1 -d 4h --alertmanager.url=$url", 'x1' );
    $id{x2} = run_ok( $state, "amtool silence add -c c n=x2 -d 4h --alertmanager.url=$url", 'x2' );

    # aktive nach Ende, dann wartende nach Beginn
    is( run_ok( clone($state), "amtool silence query -q --alertmanager.url=$url", 'query -q' ), join( "\n", @id{qw( a2 a3 a1 x1 x2 p2 p1 )} ), '-q: Reihenfolge der API' );
    # die Tabelle sortiert amtool selbst nach dem Ende
    my $table = run_ok( clone($state), "amtool silence query --alertmanager.url=$url", 'query' );
    is_deeply( [ map { (split)[0] } grep { !/\AID\s/ } split /\n/, $table ], [ @id{qw( a2 a3 a1 p1 x1 x2 p2 )} ], 'Tabelle: nach Ende' );

    # abgelaufene: das späteste Ende zuerst
    run_ok( $state, "amtool silence expire $id{x1} --alertmanager.url=$url", 'expire x1' );
    $state->{mon}{clock} = 'Oct 24 09:20';
    run_ok( $state, "amtool silence expire $id{x2} --alertmanager.url=$url", 'expire x2' );
    is( run_ok( clone($state), "amtool silence query -q --expired --alertmanager.url=$url", 'query -q --expired' ), join( "\n", @id{qw( x2 x1 )} ), '-q --expired: spätestes Ende zuerst' );
}

# --- 5. config routes: ohne --config.file und URL, und die Verbindung ---------------------
{
    my $none = 'amtool: error: You have to specify one of --config.file or --alertmanager.url flags.';
    run_err( fresh(), 'amtool config routes', $none, 'config routes ohne Datei und URL' );
    run_err( fresh(), 'amtool config routes show', $none, 'config routes show ohne Datei und URL' );
    run_err( fresh(), 'amtool config routes test team=db', $none, 'config routes test ohne Datei und URL' );
    my $bare = fresh();
    delete $bare->{mon}{services}{alertmanager};
    run_err( $bare, 'amtool config routes', $none, 'config routes ohne Alertmanager, ohne Datei und URL' );

    my $refused = qq{amtool: error: Get "$url/api/v2/status": dial tcp [::1]:9093: connect: connection refused};
    run_err( stopped(), "amtool config routes --alertmanager.url=$url", $refused, 'config routes, gestoppt' );
    run_err( stopped(), "amtool config routes test --alertmanager.url=$url team=db", $refused, 'config routes test, gestoppt' );
    run_err( $bare, "amtool config routes --alertmanager.url=$url", $refused, 'config routes ohne Alertmanager' );
    run_err( fresh(), 'amtool config routes --alertmanager.url=http://localhost:9999',
        'amtool: error: Get "http://localhost:9999/api/v2/status": dial tcp [::1]:9999: connect: connection refused', 'config routes, anderer Port' );
    run_err( stopped(), "amtool config routes --alertmanager.url=$url/", $refused, 'config routes mit Schrägstrich, gestoppt' );

    is( run_ok( fresh(), "amtool config routes --alertmanager.url=$url/", 'config routes mit Schrägstrich' ), $tree, 'config routes mit Schrägstrich: Baum' );
    is( run_ok( fresh(), 'amtool config routes --alertmanager.url=', 'config routes mit leerer URL' ), $tree, 'config routes mit leerer URL: Vorgabe' );
    is( run_ok( fresh(), "amtool config routes test --alertmanager.url=$url team=db", 'config routes test mit URL' ), 'dba', 'config routes test mit URL' );
    my $cf = fresh();
    $cf->{mon}{files}{'/etc/amtool/config.yml'} = "alertmanager.url: $url\n";
    is( run_ok( $cf, 'amtool config routes', 'config routes mit URL aus der Konfigurationsdatei' ), $tree, 'URL aus /etc/amtool/config.yml' );
    # die Datei geht vor, ohne Verbindung
    is( run_ok( stopped(), "amtool config routes --config.file=$main --alertmanager.url=$url", 'config routes mit Datei, gestoppt' ), $tree, '--config.file vor der URL' );
    run_gap( fresh(), 'amtool config routes --alertmanager.url=http://alertmanager.example.test:9093', 'config routes gegen einen anderen Rechner' );
}

# --- 6. config show: der Schrägstrich am Ende der URL ------------------------------------
{
    run_err( stopped(), "amtool config show --alertmanager.url=$url/",
        qq{amtool: error: Get "$url/api/v2/status": dial tcp [::1]:9093: connect: connection refused}, 'config show mit Schrägstrich, gestoppt' );
    run_err( fresh(), 'amtool config show --alertmanager.url=http://127.0.0.1:9999/',
        'amtool: error: Get "http://127.0.0.1:9999/api/v2/status": dial tcp 127.0.0.1:9999: connect: connection refused', 'config show 127.0.0.1 mit Schrägstrich' );
}

done_testing;
