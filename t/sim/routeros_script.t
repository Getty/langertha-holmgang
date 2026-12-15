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

# Skriptsprache auf dem RouterOS-Simulator. Behauptet wird: :put gibt ein
# Literal (Text in Anfuehrungszeichen, ganze Zahl) und den Wert von
# [:len [... find ...]] und [... print count-only ...] aus — eine Zahl bzw. der
# Text, ohne den Zustand zu aendern, auch relativ zum Menue der Sitzung; der
# Rest der Skriptsprache (:local, :global, :set, :foreach, :if, Variablen,
# Bloecke in { }, auch ueber mehrere Zeilen) ist eine Luecke mit neutraler
# (leerer) Antwort, nie "bad command name"; ein Befehl, den es nicht gibt,
# bleibt ein Fehler, auch innerhalb von [ ].

my $R = 'Langertha::Holmgang::Sim::RouterOS';

sub fresh {
    return {
        type  => 'routeros',
        menus => {
            '/ip dhcp-server lease' => [
                { address => '10.1.0.20', 'mac-address' => '02:00:00:00:00:01', server => 'lan', dynamic => 'yes' },
                { address => '10.1.0.21', 'mac-address' => '02:00:00:00:00:02', server => 'lan' },
                { address => '10.2.0.20', 'mac-address' => '02:00:00:00:00:03', server => 'gast', dynamic => 'yes' },
            ],
            '/ip firewall filter' => [
                { chain => 'input',   action => 'accept' },
                { chain => 'forward', action => 'drop' },
            ],
        },
    };
}

sub put_is {
    my ( $cmd, $want, $name ) = @_;
    ( my $show = $cmd ) =~ s{\n}{\\n}g;
    my $d    = fresh();
    my $orig = clone($d);
    my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
    ok $ok, "ok: $show" or diag $out;
    is $out, $want, $name;
    is $gap, undef, "... keine Luecke: $show";
    is_deeply $d, $orig, "... Zustand unveraendert: $show";
}

sub gap_ok {
    my ( $cmd, $name ) = @_;
    my $d    = fresh();
    my $orig = clone($d);
    my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
    ok $ok, "ok: $name" or diag $out;
    is $out, '', "... neutrale (leere) Antwort: $name";
    ok defined $gap && length $gap, "... Luecke: $name";
    is_deeply $d, $orig, "... Zustand unveraendert: $name";
    return $gap;
}

subtest ':put mit Literal' => sub {
    put_is( ':put "x"',            'x',            'Text in Anfuehrungszeichen' );
    put_is( ':put "zwei Worte"',   'zwei Worte',   'mit Leerzeichen' );
    put_is( ':put 42',             '42',           'ganze Zahl' );
};

subtest ':put [:len [find]] und [print count-only]' => sub {
    put_is( ':put [:len [/ip dhcp-server lease find]]',                    '3', ':len ueber find' );
    put_is( ':put [:len [/ip dhcp-server lease find where server=lan]]',   '2', ':len ueber find where' );
    put_is( ':put [:len [/ip dhcp-server lease find server="gast"]]',      '1', ':len ueber find k="v"' );
    put_is( ':put [:len [/ip dhcp-server lease find where server=keiner]]', '0', ':len ohne Treffer' );
    put_is( ':put [/ip dhcp-server lease print count-only]',               '3', 'print count-only' );
    put_is( ':put [/ip dhcp-server lease print count-only where dynamic]', '2', 'print count-only where' );
    put_is( ':put [/ip/firewall/filter/print count-only where chain=forward]', '1', 'Pfad mit /' );
    put_is( "/ip dhcp-server lease\n:put [:len [find]]",                  '3', 'relativ zum Menue der Sitzung' );
    put_is( '/ip dhcp-server lease; :put [print count-only where server=gast]', '1', 'nach ; im selben Menue' );
    put_is( "/ip firewall filter print count-only\n:put [:len [/ip dhcp-server lease find]]", "2\n3",
        'zwischen anderen Befehlen' );
};

subtest 'Rest der Skriptsprache: Luecke, nie bad command name' => sub {
    gap_ok( ':local n [/ip dhcp-server lease find]',                           ':local' );
    gap_ok( ':global n 1',                                                     ':global' );
    gap_ok( ':set n 2',                                                        ':set' );
    gap_ok( ':put $n',                                                         ':put mit Variable' );
    gap_ok( ':put "n=$n"',                                                     ':put mit Variable im Text' );
    gap_ok( ':put [/ip dhcp-server lease find]',                               ':put einer Liste (interne IDs)' );
    gap_ok( ':put [/ip dhcp-server lease get 0 address]',                      'get in [ ]' );
    gap_ok( ':put [:pick "abc" 0 1]',                                          'andere Funktion in [ ]' );
    gap_ok( ':put ""',                                                         'leerer Text (Leerzeile)' );
    gap_ok( ':put',                                                            ':put ohne Wert' );
    gap_ok( ':len [/ip dhcp-server lease find]',                               ':len ohne :put' );
    gap_ok( ':local n [/ip dhcp-server lease find]; :put [:len $n]',           ':local und :put $n' );
    gap_ok( ':foreach l in=[/ip dhcp-server lease find] do={ :put [/ip dhcp-server lease get $l address] }',
        ':foreach in einer Zeile' );
    gap_ok( ":foreach l in=[/ip dhcp-server lease find] do={\n  :put [/ip dhcp-server lease get \$l address]\n}",
        ':foreach ueber mehrere Zeilen' );
    gap_ok( ':if ([:len [/ip dhcp-server lease find]] > 2) do={ :put "viele" } else={ :put "wenige" }', ':if' );
    gap_ok( '{ :local x 1; :put $x }', 'Block' );
    gap_ok( '/ip dhcp-server lease remove [:pick [find] 0]', ':pick als Nummer' );

    my $d = fresh();
    my ( $out, $ok, $gap ) = $R->run( $d, ":foreach l in=[/ip dhcp-server lease find] do={\n  :put \$l\n}\n/ip dhcp-server lease print count-only" );
    ok $ok, 'nach dem Block geht es weiter';
    is $out, '3', '... der Befehl nach dem Block laeuft';
};

subtest 'unbekannte Befehle bleiben Fehler' => sub {
    my $d    = fresh();
    my $orig = clone($d);
    for (
        [ ':frobnicate 1',                         qr/\Abad command name :frobnicate \(line 1 column 1\)\z/ ],
        [ ':put [/ip dhcp-server lease bogus]',     qr/\Abad command name bogus \(line 1 column 29\)\z/ ],
        [ ':put [:len [/ip dhcp-server lease bogus]]', qr/\Abad command name bogus \(line 1 column 35\)\z/ ],
        [ ':put [/ip foo print count-only]',        qr/\Abad command name foo \(line 1 column 11\)\z/ ],
    ) {
        my ( $cmd, $re ) = @$_;
        my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
        ok !$ok, "scheitert: $cmd";
        like $out, $re, "... Meldung: $cmd";
        is $gap, undef, "... keine Luecke: $cmd";
    }
    is_deeply $d, $orig, 'kein Fehler hat den Zustand beruehrt';
};

# :put [... print as-value]: die Eintraege als key=value, je Eintrag zuerst .id=*N
# (N hexadezimal, aus der Stelle in der Liste), dann die Eigenschaften, die print
# zeigt, alphabetisch und ohne Flags; Eintraege und Paare durch ; getrennt.
# Ohne :put, in Einstellungs-Menues, ohne Treffer und mit anderen print-Optionen
# bleibt as-value eine Luecke, nur diese Anweisung.
subtest ':put [print as-value]' => sub {
    my $d = {
        type  => 'routeros',
        menus => {
            '/ip address' => [
                { address => '192.168.88.1/24', interface => 'bridge', network => '192.168.88.0', comment => 'defconf' },
                { address => '192.168.69.190/24', interface => 'ether1', network => '192.168.69.0', disabled => 'yes' },
            ],
            '/ip route' => [
                { 'dst-address' => '0.0.0.0/0', gateway => '203.0.113.1' },
                { 'dst-address' => '111.111.111.1/32', gateway => 'ether1', distance => 255, 'pref-src' => '111.111.111.1',
                  dynamic => 'yes' },
            ],
            '/ip firewall filter' => [
                ( map { { chain => 'input', action => 'accept', bytes => 10, packets => 1 } } 1 .. 10 ),
                { chain => 'input', action => 'drop', bytes => 0, packets => 0 },
            ],
        },
        settings => { '/ip dns' => { servers => '9.9.9.9' } },
    };
    my $run = sub {
        my ($cmd) = @_;
        my $orig = clone($d);
        my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
        ok $ok, "ok: $cmd" or diag $out;
        is_deeply $d, $orig, "... Zustand unveraendert: $cmd";
        return ( $out, $gap );
    };
    my ( $out, $gap ) = $run->(':put [/ip address print as-value]');
    is $out, '.id=*1;address=192.168.88.1/24;comment=defconf;interface=bridge;network=192.168.88.0;'
        . '.id=*2;address=192.168.69.190/24;interface=ether1;network=192.168.69.0', 'zwei Eintraege, ohne Flags';
    is $gap, undef, '... keine Luecke';
    ( $out, $gap ) = $run->(':put [/ip/route/print as-value where gateway="ether1"]');
    is $out, '.id=*2;distance=255;dst-address=111.111.111.1/32;gateway=ether1;pref-src=111.111.111.1', 'where';
    is $gap, undef, '... keine Luecke';
    ( $out, $gap ) = $run->(':put [/ip firewall filter print as-value where action=drop]');
    is $out, '.id=*b;action=drop;chain=input', 'Nummer hexadezimal, ohne Zaehler';
    ( $out, $gap ) = $run->("/ip address\n:put [print as-value where interface=bridge]");
    is $out, '.id=*1;address=192.168.88.1/24;comment=defconf;interface=bridge;network=192.168.88.0',
        'relativ zum Menue der Sitzung';
    ( $out, $gap ) = $run->(':put [/ip route print count-only as-value where dynamic]');
    is $out, '1', 'count-only as-value';
    is $gap, undef, '... keine Luecke';

    for my $cmd (
        '/ip address print as-value',
        ':put [/ip dns print as-value]',
        ':put [/ip address print as-value where interface=keine]',
        ':put [/ip address print detail as-value]',
        ':local a [/ip address print as-value]',
    ) {
        ( $out, $gap ) = $run->($cmd);
        is $out, '', "neutrale (leere) Antwort: $cmd";
        ok defined $gap && length $gap, "... Luecke: $cmd";
    }
    ( $out, $gap ) = $run->('/ip address print as-value; /ip route print count-only');
    is $out, '2', 'die Luecke ist nur die Anweisung, die naechste laeuft';
    is $gap, '/ip address print as-value; /ip route print count-only', '... Luecke gemeldet';
};

# get und edit als eigene Befehle: get gibt ohne :put nichts aus (wie RouterOS),
# ein get, das RouterOS ablehnen wuerde, ist eine Luecke (die Meldung ist nicht
# belegt); edit ist der Editor und immer eine Luecke; beide sind nie
# "bad command name", wo es sie gibt, und aendern den Zustand nicht.
subtest 'get und edit' => sub {
    my $d = fresh();
    $d->{settings} = { '/ip dns' => { servers => '9.9.9.9' } };
    $d->{menus}{'/ip firewall filter'}[0]{comment} = 'erste';
    for my $cmd (
        '/ip firewall filter get 0 chain',
        '/ip firewall filter get 1',
        '/ip firewall filter get [find comment="erste"] action',
        '/ip firewall filter get 1 comment',
        '/ip dhcp-server lease get 0 mac-address',
        '/ip dns get servers',
        '/ip dns get',
        '/system identity get name',
        '/system resource get version',
        "/ip firewall filter\nget 0 chain",
    ) {
        my $orig = clone($d);
        my ( $out, $ok, $gap ) = $R->run( $d, $cmd );
        ( my $show = $cmd ) =~ s{\n}{\\n}g;
        ok $ok, "ok: $show" or diag $out;
        is $out, '', "... get ohne Ausgabe: $show";
        is $gap, undef, "... keine Luecke: $show";
        is_deeply $d, $orig, "... Zustand unveraendert: $show";
    }
    my ( $out, $ok, $gap ) = $R->run( $d, '/ip firewall filter get 0 chain; /ip firewall filter print count-only' );
    is $out, '2', 'nach get laeuft die naechste Anweisung';
    is $gap, undef, '... keine Luecke';

    for (
        [ '/ip firewall filter get 9 chain',     'Nummer gibt es nicht' ],
        [ '/ip firewall filter get 0 frobnicate', 'Eigenschaft gibt es nicht' ],
        [ '/ip firewall filter get',             'ohne Nummer' ],
        [ '/ip firewall filter get 0,1 chain',   'zwei Eintraege' ],
        [ '/ip dns get frobnicate',              'Einstellung gibt es nicht' ],
        [ '/ip firewall filter edit 0 comment',  'edit in einer Liste' ],
        [ '/ip dns edit servers',                'edit in einem Einstellungs-Menue' ],
        [ '/system identity edit name',          'edit von identity' ],
    ) {
        my ( $cmd, $name ) = @$_;
        my $g = gap_ok( $cmd, $name );
        is $g, $cmd, "... Luecke ist die Anweisung: $name";
    }

    ( $out, $ok, $gap ) = $R->run( fresh(), '/ip get' );
    ok !$ok, 'get gibt es in /ip nicht';
    like $out, qr/\Abad command name get \(line 1 column 5\)\z/, '... bad command name';
};

done_testing;
