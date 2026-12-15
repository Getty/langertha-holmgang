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

# /routing ospf neighbor print auf dem RouterOS-Simulator. Behauptet wird: die
# Nachbarn aus dem Zustand erscheinen wie in RouterOS 7 (Flag D, k=v in fester
# Reihenfolge, state in Anfuehrungszeichen, Umbruch vor 80 Zeichen mit vier
# Leerzeichen Einzug, Leerzeile zwischen den Nachbarn), auch mit where und in
# allen Schreibweisen des Pfads, ohne den Zustand zu aendern. Ohne Nachbarn im
# Zustand, mit anderen print-Optionen und in allen anderen /routing-Menues bleibt
# es eine Luecke.

my $R = 'Langertha::Holmgang::Sim::RouterOS';

sub nb {
    my (%o) = @_;
    return { instance => 'ospf-v2', 'state-changes' => 6, timeout => '40s', state => 'Full', %o };
}

sub dev {
    my (@n) = @_;
    return { type => 'routeros', menus => { '/routing ospf neighbor' => \@n } };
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

sub gap_ok {
    my ( $d, $cmd, $name ) = @_;
    my $orig = clone($d);
    my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
    ok $ok, "ok: $name" or diag $out;
    is $out, '', "... neutrale (leere) Antwort: $name";
    ok defined $gap && length $gap, "... Luecke: $name";
    is_deeply $d, $orig, "... Zustand unveraendert: $name";
}

# Die Ausgabe steht so in der RouterOS-Dokumentation (manual.mikrotik.com, OSPF);
# der Zustand ist fuer den Test geschrieben.
my $v2 = dev(
    nb( area => 'area1', interface => 'ether2', address => '10.0.12.1', priority => 128,
        'router-id' => '10.255.255.1', dr => '10.0.12.2', bdr => '10.0.12.1', adjacency => '15s' ),
    nb( area => 'backbone', interface => 'ether3', address => '10.0.23.2', 'router-id' => '10.255.255.3',
        adjacency => '50s', timeout => '30s' ),
);
my $v2_out = join( "\n",
    'Flags: D - DYNAMIC',
    '0 D instance=ospf-v2 area=area1 interface=ether2 address=10.0.12.1 priority=128',
    '    router-id=10.255.255.1 dr=10.0.12.2 bdr=10.0.12.1 state="Full"',
    '    state-changes=6 adjacency=15s timeout=40s',
    '',
    '1 D instance=ospf-v2 area=backbone interface=ether3 address=10.0.23.2',
    '    router-id=10.255.255.3 state="Full" state-changes=6 adjacency=50s',
    '    timeout=30s' );

subtest 'neighbor print' => sub {
    out_is( $v2, '/routing/ospf/neighbor/print', $v2_out, 'wie RouterOS 7' );
    out_is( $v2, '/routing ospf neighbor print', $v2_out, 'mit Leerzeichen' );
    out_is( $v2, '/rou os ne pr', $v2_out, 'Abkuerzungen' );
    out_is( $v2, "/routing ospf neighbor\nprint", $v2_out, 'relativ zum Menue der Sitzung' );
};

subtest 'where, Zustaende' => sub {
    my $d = dev(
        nb( instance => 'ospf-v3', area => 'area1-v3', interface => 'ether2', address => 'fe80::ff:fe00:104',
            priority => 128, 'router-id' => '10.255.255.1', dr => '10.255.255.2', bdr => '10.255.255.1',
            adjacency => '16s' ),
        nb( instance => 'ospf-v3', area => 'backbone-v3', interface => 'ether3', address => 'fe80::ff:fe00:310',
            'router-id' => '10.255.255.3', adjacency => '51s' ),
        nb( area => 'area1', interface => 'ether2', address => '10.0.12.1', 'router-id' => '10.255.255.1',
            state => 'ExStart', adjacency => '0s' ),
    );
    out_is( $d, '/routing/ospf/neighbor/print where instance=ospf-v3', join( "\n",
        'Flags: D - DYNAMIC',
        '0 D instance=ospf-v3 area=area1-v3 interface=ether2 address=fe80::ff:fe00:104',
        '    priority=128 router-id=10.255.255.1 dr=10.255.255.2 bdr=10.255.255.1',
        '    state="Full" state-changes=6 adjacency=16s timeout=40s',
        '',
        '1 D instance=ospf-v3 area=backbone-v3 interface=ether3',
        '    address=fe80::ff:fe00:310 router-id=10.255.255.3 state="Full"',
        '    state-changes=6 adjacency=51s timeout=40s' ), 'where, Umbruch vor 80 Zeichen' );
    out_is( $d, '/routing ospf neighbor print where state!="Full"', join( "\n",
        'Flags: D - DYNAMIC',
        '2 D instance=ospf-v2 area=area1 interface=ether2 address=10.0.12.1',
        '    router-id=10.255.255.1 state="ExStart" state-changes=6 adjacency=0s',
        '    timeout=40s' ), 'Zustand ExStart, Nummer ueber die ganze Liste' );
    out_is( $d, '/routing ospf neighbor print count-only', '3', 'count-only' );
};

subtest 'Luecken' => sub {
    gap_ok( { type => 'routeros', menus => {} }, '/routing ospf neighbor print', 'ohne Nachbarn im Zustand' );
    gap_ok( dev(), '/routing ospf neighbor print', 'leere Liste' );
    gap_ok( $v2, '/routing ospf neighbor print detail', 'print detail' );
    gap_ok( $v2, '/routing ospf neighbor print terse', 'print terse' );
    gap_ok( $v2, '/routing ospf neighbor print stats', 'print stats' );
    gap_ok( $v2, '/routing ospf instance print', 'anderes OSPF-Menue' );
    gap_ok( $v2, '/routing/ospf/interface-template/print', 'interface-template' );
    gap_ok( $v2, '/rou os inst pr', 'anderes OSPF-Menue, abgekuerzt' );
    gap_ok( $v2, '/routing bgp session print', 'BGP' );
    gap_ok( $v2, '/routing', 'nur der Pfad /routing' );
    my ( $out, $ok ) = $R->run( $v2, '/routing ospf neighbor add instance=x' );
    ok !$ok, 'Nachbarn sind nicht von Hand anzulegen';
};

done_testing;
