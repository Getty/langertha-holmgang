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

# Echte RouterOS-Befehle ohne belegtes Ausgabeformat bleiben benannte Luecken:
# ok, leere Antwort, die ganze Zeile als Luecke, der Zustand unveraendert und
# nichts von der Zeile laeuft. Dazu gehoert /ip dhcp-server lease print stats
# genau wie bisher, auch der Parser-Fehler der Abkuerzung pr st.

my $R = 'Langertha::Holmgang::Sim::RouterOS';

sub fresh {
    return {
        type  => 'routeros',
        menus => {
            '/ip dhcp-server lease' => [ { address => '10.1.0.20', 'mac-address' => '02:00:00:00:00:01', server => 'lan' } ],
            '/ip firewall filter'   => [ { chain => 'input', action => 'accept', bytes => 1, packets => 1 } ],
            '/interface'            => [ { name => 'ether1', 'rx-byte' => 1, 'tx-byte' => 1, 'rx-packet' => 1, 'tx-packet' => 1 } ],
        },
    };
}

sub gap_line {
    my ( $cmd, $name ) = @_;
    my $d    = fresh();
    my $orig = clone($d);
    my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
    ok $ok, "ok: $name" or diag $out;
    is $out, '', "... neutrale (leere) Antwort: $name";
    is $gap, $cmd, "... Luecke ist die ganze Zeile: $name";
    is_deeply $d, $orig, "... Zustand unveraendert: $name";
}

subtest 'Menues ohne belegtes Format' => sub {
    gap_line( '/ip firewall connection print',                   '/ip firewall connection' );
    gap_line( '/ip/firewall/connection/print where protocol=tcp', '/ip firewall connection, v7-Schreibweise' );
    gap_line( '/ip service print',                               '/ip service' );
    gap_line( '/ip/service/print',                               '/ip service, v7-Schreibweise' );
    gap_line( '/system/routerboard/print',                       '/system routerboard, v7-Schreibweise' );
    gap_line( '/tool/fetch url="http://example.com/x"',          '/tool fetch, v7-Schreibweise' );
    gap_line( '/interface/ethernet/monitor ether1 once',         '/interface ethernet monitor, v7-Schreibweise' );
    gap_line( '/ip service set ssh port=2222',                   '/ip service set' );
    gap_line( '/system routerboard print',                       '/system routerboard' );
    gap_line( '/tool fetch url="http://example.com/x"',          '/tool fetch' );
    gap_line( '/tool torch ether1',                              '/tool torch' );
    gap_line( '/interface monitor-traffic ether1 once',          'monitor-traffic' );
    gap_line( '/interface ethernet monitor ether1 once',         '/interface ethernet monitor' );
    gap_line( '/interface ethernet print stats',                 '/interface ethernet print stats' );
    gap_line( '/interface print stats-detail',                   'stats-detail' );
};

subtest '/ip dhcp-server lease print stats (k118): unveraendert' => sub {
    gap_line( '/ip dhcp-server lease print stats',                         'lease print stats' );
    gap_line( '/ip/dhcp-server/lease/print/stats',                         'mit /' );
    gap_line( '/ip dhcp-server lease print stats; /system identity print', 'spaetere Befehle der Zeile laufen nicht' );
    gap_line( '/system identity print; /ip dhcp-server lease print stats', 'fruehere Befehle der Zeile auch nicht' );
    my $d = fresh();
    my ( $out, $ok, $gap ) = $R->run( $d, "/ip dhcp-server lease\nprint stats" );
    ok $ok, 'relativ zum Menue: ok';
    is $out, '', '... leer';
    is $gap, 'print stats', '... Luecke';
    ( $out, $ok, $gap ) = $R->run( $d, '/ip dhcp-s le pr st' );
    ok !$ok, 'pr st scheitert wie bisher';
    is $out, 'expected end of command (line 1 column 18)', '... Parser-Fehler';
    is $gap, undef, '... keine Luecke';
};

done_testing;
