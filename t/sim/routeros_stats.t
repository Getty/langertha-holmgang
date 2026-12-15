#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Langertha::Holmgang::Sim::RouterOS ();
use Holmgang::TestSim qw( clone );

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

# print stats auf dem RouterOS-Simulator. Behauptet wird: in den Firewall-Menues
# (filter, nat, mangle, raw) und in /interface zeigt print stats die Zaehler aus
# dem Zustand als Tabelle wie RouterOS 7 (Zeile Flags: nur mit gesetzten Flags,
# Zeile Columns:, Kopf, Kommentar als ;;; vor der Zeile, Zahlen rechtsbuendig mit
# Leerzeichen als Tausendertrenner, Nummern ueber die ganze Liste) und aendert
# den Zustand nicht; die Zaehler erscheinen in keinem anderen print und in
# keinem export. Fehlen die Zaehler im Zustand, bleibt die Zeile eine Luecke
# wie bisher (leere Antwort, ganze Zeile, nichts davon laeuft).

my $R = 'Langertha::Holmgang::Sim::RouterOS';

sub dev { my (%menus) = @_; return { type => 'routeros', menus => \%menus } }

sub fw {
    my ( $chain, $action, $bytes, $packets, %o ) = @_;
    return { chain => $chain, action => $action, bytes => $bytes, packets => $packets, %o };
}

sub out_is {
    my ( $d, $cmd, $want, $name ) = @_;
    my $orig = clone($d);
    my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
    ok $ok, "ok: $cmd" or diag $out;
    is $out, $want, $name;
    is $gap, undef, "... keine Luecke: $cmd";
    is_deeply $d, $orig, "... Zustand unveraendert: $cmd";
}

sub gap_line {
    my ( $d, $cmd, $name ) = @_;
    my $orig = clone($d);
    my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
    ok $ok, "ok: $name" or diag $out;
    is $out, '', "... neutrale (leere) Antwort: $name";
    is $gap, $cmd, "... Luecke ist die ganze Zeile: $name";
    is_deeply $d, $orig, "... Zustand unveraendert: $name";
}

# Die Ausgaben der ersten Faelle stehen so in der RouterOS-Dokumentation
# (manual.mikrotik.com, Firewall-Seiten); der Zustand ist fuer den Test geschrieben.
subtest 'Firewall: Spalten CHAIN, ACTION, BYTES, PACKETS' => sub {
    my $d = dev(
        '/ip firewall filter' => [
            fw( forward => accept => 0, 0, comment => 'defconf: accept in ipsec policy' ),
            fw( forward => accept => 0, 0, comment => 'defconf: accept out ipsec policy' ),
            fw( forward => 'fasttrack-connection' => 2457, 15, comment => 'defconf: fasttrack' ),
            fw( forward => accept => 2457, 15, comment => 'defconf: accept established,related, untracked' ),
            fw( forward => drop => 0, 0, comment => 'defconf: drop invalid' ),
            fw( forward => drop => 112, 2, comment => 'defconf: drop all from WAN not DSTNATed' ),
        ],
    );
    out_is( $d, '/ip/firewall/filter/print stats static where chain=forward', join( "\n",
        'Columns: CHAIN, ACTION, BYTES, PACKETS',
        '# CHAIN    ACTION                BYTES  PACKETS',
        ';;; defconf: accept in ipsec policy',
        '0 forward  accept                    0        0',
        ';;; defconf: accept out ipsec policy',
        '1 forward  accept                    0        0',
        ';;; defconf: fasttrack',
        '2 forward  fasttrack-connection  2 457       15',
        ';;; defconf: accept established,related, untracked',
        '3 forward  accept                2 457       15',
        ';;; defconf: drop invalid',
        '4 forward  drop                      0        0',
        ';;; defconf: drop all from WAN not DSTNATed',
        '5 forward  drop                    112        2' ), 'filter: print stats static where' );

    $d = dev(
        '/ip firewall mangle' => [
            fw( forward => 'change-mss' => 60, 1, comment => 'Clamp MSS' ),
            fw( forward => 'mark-connection' => 60, 1, comment => 'Mark the connections of the client' ),
            fw( forward => 'mark-packet' => 1270796, 1006, comment => 'Mark the packets of the client' ),
        ],
    );
    out_is( $d, '/ip/firewall/mangle/print stats where comment~"client"', join( "\n",
        'Columns: CHAIN, ACTION, BYTES, PACKETS',
        '# CHAIN    ACTION               BYTES  PACKETS',
        ';;; Mark the connections of the client',
        '1 forward  mark-connection         60        1',
        ';;; Mark the packets of the client',
        '2 forward  mark-packet      1 270 796    1 006' ), 'mangle: Nummern ueber die ganze Liste, Tausender' );

    $d = dev(
        '/ip firewall nat' => [ fw( srcnat => masquerade => 56, 1 ), fw( dstnat => 'dst-nat' => 60, 1 ) ],
    );
    out_is( $d, '/ip/firewall/nat/print stats', join( "\n",
        'Columns: CHAIN, ACTION, BYTES, PACKETS',
        '# CHAIN   ACTION      BYTES  PACKETS',
        '0 srcnat  masquerade     56        1',
        '1 dstnat  dst-nat        60        1' ), 'nat: ohne Kommentar keine ;;;-Zeile' );

    $d = dev(
        '/ip firewall raw' => [
            fw( prerouting => drop => 168, 3, comment => 'defconf: drop non global from WAN' ),
            fw( prerouting => drop => 168, 3, comment => 'defconf: drop forward to local lan from WAN' ),
            fw( prerouting => drop => 0, 0 ),
            fw( prerouting => accept => 900, 9 ),
        ],
    );
    out_is( $d, '/ip/firewall/raw/print stats where action=drop and packets>0', join( "\n",
        'Columns: CHAIN, ACTION, BYTES, PACKETS',
        '# CHAIN       ACTION  BYTES  PACKETS',
        ';;; defconf: drop non global from WAN',
        '0 prerouting  drop      168        3',
        ';;; defconf: drop forward to local lan from WAN',
        '1 prerouting  drop      168        3' ), 'raw: where ueber den Zaehler packets' );
};

subtest 'Firewall: Flags, zweistellige Nummern, Schreibweisen' => sub {
    my $d = dev(
        '/ip firewall filter' => [
            fw( input => accept => 100, 2 ),
            fw( input => drop => 0, 0, disabled => 'yes', comment => 'alt' ),
            fw( forward => passthrough => 5, 1, dynamic => 'yes' ),
        ],
    );
    my $want = join( "\n",
        'Flags: X - DISABLED; D - DYNAMIC',
        'Columns: CHAIN, ACTION, BYTES, PACKETS',
        '#    CHAIN    ACTION       BYTES  PACKETS',
        '0    input    accept         100        2',
        ';;; alt',
        '1 X  input    drop             0        0',
        '2  D forward  passthrough      5        1' );
    out_is( $d, '/ip firewall filter print stats', $want, 'Flags: je Flag eine feste Stelle' );
    out_is( $d, '/ip fi fi pr stats', $want, 'Abkuerzungen' );
    out_is( $d, "/ip firewall filter\nprint stats", $want, 'relativ zum Menue der Sitzung' );
    out_is( $d, '/ip firewall filter print stats static', join( "\n",
        'Flags: X - DISABLED',
        'Columns: CHAIN, ACTION, BYTES, PACKETS',
        '#   CHAIN  ACTION  BYTES  PACKETS',
        '0   input  accept    100        2',
        ';;; alt',
        '1 X input  drop        0        0' ), 'static laesst dynamische Regeln weg' );

    $d = dev( '/ip firewall filter' => [ map { fw( input => accept => $_, 1 ) } 0 .. 10 ] );
    my ( $out ) = $R->run( $d, '/ip firewall filter print stats' );
    my @l = split /\n/, $out;
    is $l[1], ' # CHAIN  ACTION  BYTES  PACKETS', 'Kopf: # rechtsbuendig ueber zwei Stellen';
    is $l[2], ' 0 input  accept      0        1', 'Nummer 0 rechtsbuendig';
    is $l[-1], '10 input  accept     10        1', 'Nummer 10';
};

subtest 'Zaehler nur in print stats' => sub {
    my $d = dev( '/ip firewall filter' => [ fw( input => accept => 100, 2 ) ] );
    my ($out) = $R->run( $d, '/ip firewall filter print' );
    unlike $out, qr/bytes|packets/, 'print zeigt keine Zaehler';
    ($out) = $R->run( $d, '/ip firewall filter print detail' );
    unlike $out, qr/bytes|packets/, 'print detail zeigt keine Zaehler';
    ($out) = $R->run( $d, '/ip firewall filter print terse' );
    unlike $out, qr/bytes|packets/, 'print terse zeigt keine Zaehler';
    ($out) = $R->run( $d, '/ip firewall filter export' );
    unlike $out, qr/bytes|packets/, 'export zeigt keine Zaehler';
    ($out) = $R->run( $d, '/ip firewall filter print count-only where packets>1' );
    is $out, '1', 'where kennt den Zaehler';
    my $ok;
    ( $out, $ok ) = $R->run( $d, '/ip firewall filter set 0 packets=0' );
    ok !$ok, 'Zaehler sind nicht schreibbar';
    is $d->{menus}{'/ip firewall filter'}[0]{packets}, 2, '... Zustand unveraendert';
};

subtest 'reset-counters setzt die Zaehler im Zustand auf 0' => sub {
    my $d = dev(
        '/ip firewall filter' => [ fw( input => accept => 100, 2 ), fw( forward => accept => 300, 4 ) ],
        '/ip firewall nat'    => [ fw( srcnat => masquerade => 56, 1 ), { chain => 'dstnat', action => 'dst-nat' } ],
    );
    my ( $out, $ok, $gap ) = $R->run( $d, '/ip firewall filter reset-counters 1' );
    ok $ok, 'reset-counters 1' or diag $out;
    is $gap, undef, '... keine Luecke';
    is_deeply [ map { [ @$_{qw( bytes packets )} ] } @{ $d->{menus}{'/ip firewall filter'} } ],
        [ [ 100, 2 ], [ 0, 0 ] ], '... nur Regel 1 auf 0';
    ( $out, $ok ) = $R->run( $d, '/ip firewall nat reset-counters-all' );
    ok $ok, 'reset-counters-all' or diag $out;
    is_deeply $d->{menus}{'/ip firewall nat'},
        [ fw( srcnat => masquerade => 0, 0 ), { chain => 'dstnat', action => 'dst-nat' } ],
        '... alle Regeln mit Zaehlern auf 0, Regeln ohne Zaehler bleiben ohne';
    ($out) = $R->run( $d, '/ip firewall filter reset-counters' );
    is_deeply [ map { $_->{packets} } @{ $d->{menus}{'/ip firewall filter'} } ], [ 2, 0 ],
        'reset-counters ohne Nummer aendert nichts (wie bisher)';
};

subtest '/interface print stats' => sub {
    my $d = dev(
        '/interface' => [
            { name => 'ether1', type => 'ether', running => 'yes', 'rx-byte' => 28805078, 'tx-byte' => 8117511,
              'rx-packet' => 221798, 'tx-packet' => 17287, 'tx-queue-drop' => 0 },
            { name => 'ether2', type => 'ether', disabled => 'yes', 'rx-byte' => 0, 'tx-byte' => 0,
              'rx-packet' => 0, 'tx-packet' => 0, 'tx-queue-drop' => 0 },
        ],
    );
    my $want = join( "\n",
        'Flags: X - DISABLED; R - RUNNING',
        'Columns: NAME, RX-BYTE, TX-BYTE, RX-PACKET, TX-PACKET, RX-DROP, TX-DROP,',
        '         TX-QUEUE-DROP, RX-ERROR, TX-ERROR',
        '#    NAME       RX-BYTE    TX-BYTE  RX-PACKET  TX-PACKET  RX-DROP  T  T  R  T',
        '0  R ether1  28 805 078  8 117 511    221 798     17 287              0',
        '1 X  ether2           0          0          0          0              0' );
    out_is( $d, '/interface print stats', $want, 'Spalten, die nicht in 80 Zeichen passen, schrumpfen auf ein Zeichen' );
    out_is( $d, '/interface/print stats', $want, 'v7-Schreibweise' );
    out_is( $d, '/interface print stats where running', join( "\n",
        'Flags: R - RUNNING',
        'Columns: NAME, RX-BYTE, TX-BYTE, RX-PACKET, TX-PACKET, RX-DROP, TX-DROP,',
        '         TX-QUEUE-DROP, RX-ERROR, TX-ERROR',
        '#   NAME       RX-BYTE    TX-BYTE  RX-PACKET  TX-PACKET  RX-DROP  T  T  R  T',
        '0 R ether1  28 805 078  8 117 511    221 798     17 287              0' ), 'where' );

    my ($out) = $R->run( $d, '/interface print' );
    unlike $out, qr/rx-|tx-/, 'print zeigt keine Zaehler';

    my $e = clone($d);
    $e->{menus}{'/interface'}[0]{'tx-queue-drop'} = 12;
    gap_line( $e, '/interface print stats', 'Wert passt nicht in eine geschrumpfte Spalte' );
};

subtest 'ohne Zaehler bleibt es eine Luecke' => sub {
    gap_line( dev( '/ip firewall filter' => [ { chain => 'input', action => 'accept' } ] ),
        '/ip firewall filter print stats', 'Regel ohne Zaehler' );
    gap_line( dev( '/ip firewall filter' => [ fw( input => accept => 1, 1 ), { chain => 'input', action => 'drop' } ] ),
        '/ip firewall filter print stats where chain=forward', 'eine Regel der Liste ohne Zaehler' );
    gap_line( dev(), '/ip firewall nat print stats', 'leere Liste' );
    gap_line( dev( '/interface' => [ { name => 'ether1', 'rx-byte' => 1 } ] ),
        '/interface print stats', 'Schnittstelle ohne alle vier rx/tx-Zaehler' );
    gap_line( dev( '/ip firewall filter' => [ fw( input => accept => 1, 1 ) ] ),
        '/system identity print; /ip firewall filter print stats-detail', 'stats-detail' );
    gap_line( dev( '/ip firewall filter' => [ fw( input => accept => 1, 1 ) ] ),
        '/ip firewall filter print stats interval=1', 'stats mit interval' );
    gap_line( dev( '/interface ethernet' => [ { name => 'ether1' } ] ),
        '/interface ethernet print stats', '/interface ethernet' );
    gap_line( dev( '/ip firewall filter' => [ { chain => 'input', action => 'accept' } ] ),
        '/system identity print; /ip firewall filter print stats; /ip firewall filter print count-only',
        'die ganze Zeile, auch davor und danach' );
};

done_testing;
