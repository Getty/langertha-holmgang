#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( clone run_command );

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $url = 'http://localhost:9093';
my $config = <<'YAML';
route:
  receiver: primary
receivers:
  - name: primary
YAML
my $initial = {
    mon => {
        type     => 'linux',
        files    => { '/etc/alertmanager/alertmanager.yml' => $config },
        services => {
            alertmanager => {
                active        => JSON::MaybeXS::true(),
                config_check  => 'alertmanager',
                config_main   => '/etc/alertmanager/alertmanager.yml',
                running       => { '/etc/alertmanager/alertmanager.yml' => $config },
                alert_targets => { target_a => { instance => 'node-a.example.test:9100' } },
                alerts         => [ { alertname => 'DiskPressure', target => 'target_a', summary => 'storage is constrained' } ],
            },
        },
    },
};

sub fresh { return clone($initial) }

for my $form (
    [ 'vorn mit Gleichheitszeichen', "amtool --alertmanager.url=$url alert query" ],
    [ 'hinten mit Gleichheitszeichen', "amtool alert query --alertmanager.url=$url" ],
    [ 'vorn mit getrenntem Wert', "amtool --alertmanager.url $url alert query" ],
    [ 'hinten mit getrenntem Wert', "amtool alert query --alertmanager.url $url" ],
) {
    my ( $name, $command ) = @$form;
    my ( $out, $ok, $gap ) = run_command( fresh(), 'mon', $command );

    ok( $ok, "amtool alert query mit globaler URL $name gelingt" ) or diag $out;
    is( $gap, undef, "amtool alert query mit globaler URL $name ist keine Simulationslücke" );
    like( $out, qr/^Alertname\s+Starts At\s+Summary\s+State\s+\nDiskPressure\s+/,
        "amtool alert query mit globaler URL $name gibt den Alert aus" );
}

for my $form (
    [ 'vorn mit Gleichheitszeichen', "amtool --alertmanager.url=$url silence add --comment planned alertname=DiskPressure" ],
    [ 'hinten mit Gleichheitszeichen', "amtool silence add --comment planned alertname=DiskPressure --alertmanager.url=$url" ],
    [ 'vorn mit getrenntem Wert', "amtool --alertmanager.url $url silence add --comment planned alertname=DiskPressure" ],
    [ 'hinten mit getrenntem Wert', "amtool silence add --comment planned alertname=DiskPressure --alertmanager.url $url" ],
) {
    my ( $name, $command ) = @$form;
    my $state = fresh();
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );

    ok( $ok, "amtool silence add mit globaler URL $name gelingt" ) or diag $out;
    is( $gap, undef, "amtool silence add mit globaler URL $name ist keine Simulationslücke" );
    like( $out, qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-a[0-9a-f]{3}-[0-9a-f]{12}\z/,
        "amtool silence add mit globaler URL $name gibt eine Silence-ID zurück" );
    is( scalar @{ $state->{mon}{services}{alertmanager}{silences} }, 1,
        "amtool silence add mit globaler URL $name führt den Zustandsübergang aus" );
    is( $state->{mon}{services}{alertmanager}{silences}[0]{comment}, 'planned',
        "amtool silence add mit globaler URL $name behält den Kommentar" );
}

for my $form (
    [ 'vorn mit Gleichheitszeichen', "amtool --alertmanager.url=$url config routes show" ],
    [ 'hinten mit Gleichheitszeichen', "amtool config routes show --alertmanager.url=$url" ],
    [ 'vorn mit getrenntem Wert', "amtool --alertmanager.url $url config routes show" ],
    [ 'hinten mit getrenntem Wert', "amtool config routes show --alertmanager.url $url" ],
) {
    my ( $name, $command ) = @$form;
    my ( $out, $ok, $gap ) = run_command( fresh(), 'mon', $command );

    ok( $ok, "amtool config routes mit globaler URL $name gelingt" ) or diag $out;
    is( $gap, undef, "amtool config routes mit globaler URL $name ist keine Simulationslücke" );
    like( $out, qr/\ARouting tree:\n\.\n.*receiver: primary\z/s,
        "amtool config routes mit globaler URL $name liest die laufende Konfiguration" );
}

# Ein fehlender Wert oder ein unbekanntes Flag darf nicht als erfolgreiche
# Abfrage oder als erfolgreiches Anlegen einer Silence erscheinen.
for my $invalid (
    [ 'alert query ohne Wert für die globale URL', 'amtool alert query --alertmanager.url' ],
    [ 'silence add ohne Wert für die globale URL', 'amtool silence add --comment planned alertname=DiskPressure --alertmanager.url' ],
    [ 'config routes ohne Wert für die globale URL', 'amtool config routes show --alertmanager.url' ],
    [ 'alert query mit unbekanntem Flag', 'amtool alert query --not-a-real-flag' ],
    [ 'silence add mit unbekanntem Flag', "amtool silence add --alertmanager.url $url --comment planned alertname=DiskPressure --not-a-real-flag" ],
    [ 'config routes mit unbekanntem Flag', 'amtool config routes show --not-a-real-flag' ],
) {
    my ( $name, $command ) = @$invalid;
    my $state = fresh();
    my $before = clone($state);
    my ( $out, $ok ) = run_command( $state, 'mon', $command );

    ok( !$ok, "$name meldet keinen vorgetäuschten Erfolg" ) or diag $out;
    is_deeply( $state, $before, "$name verändert den Zustand nicht" );
}

# Flags gehören zu ihrem Unterbefehl (amtool 0.28): ein fremdes oder unbekanntes
# langes Flag lehnt jeder modellierte silence-Unterbefehl mit der echten Meldung
# ab, ohne den Zustand zu ändern.
{
    my $state = fresh();
    my ( $id, $ok ) = run_command( $state, 'mon', "amtool silence add --comment planned alertname=DiskPressure --alertmanager.url=$url" );
    ok( $ok, 'Ausgangs-Silence für die Flag-Prüfungen angelegt' ) or diag $id;

    for my $bad (
        [ 'silence ohne Unterbefehl', "amtool silence --alertmanager.url=$url --not-a-real-flag", '--not-a-real-flag' ],
        [ 'silence query', "amtool silence query --alertmanager.url=$url --not-a-real-flag", '--not-a-real-flag' ],
        [ 'silence expire', "amtool silence expire $id --alertmanager.url=$url --not-a-real-flag", '--not-a-real-flag' ],
        [ 'silence add', "amtool silence add --comment again alertname=Other --alertmanager.url=$url --not-a-real-flag", '--not-a-real-flag' ],
        [ 'silence query mit einem Flag von add', "amtool silence query --comment=x --alertmanager.url=$url", '--comment' ],
        [ 'silence expire mit einem Flag von query', "amtool silence expire --expired $id --alertmanager.url=$url", '--expired' ],
        [ 'silence add mit einem Flag von query', "amtool silence add --quiet --comment again alertname=Other --alertmanager.url=$url", '--quiet' ],
        [ 'silence query mit verneintem Wert-Flag', "amtool silence query --no-comment --alertmanager.url=$url", '--no-comment' ],
    ) {
        my ( $name, $command, $flag ) = @$bad;
        my $before = clone($state);
        my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );

        ok( !$ok, "$name: unbekanntes Flag scheitert" ) or diag $out;
        is( $out, "amtool: error: unknown long flag '$flag'", "$name: echte Fehlermeldung" );
        is( $gap, undef, "$name: keine Simulationslücke" );
        is_deeply( $state, $before, "$name: Zustand unverändert" );
    }
}

# Ein Wert-Flag ohne Wert (am Ende oder vor dem nächsten Flag) ist ein Fehler
# mit der echten Meldung; nichts wird angelegt.
for my $bad (
    [ 'silence query', 'amtool silence query --alertmanager.url', '--alertmanager.url' ],
    [ 'silence query vor einem Flag', 'amtool silence query --alertmanager.url --expired', '--alertmanager.url' ],
    [ 'alert query', 'amtool alert query --alertmanager.url', '--alertmanager.url' ],
    [ 'silence add ohne Kommentarwert', "amtool silence add alertname=DiskPressure --alertmanager.url=$url --comment", '--comment' ],
    [ 'silence add vor einem Flag', "amtool silence add --comment --alertmanager.url=$url alertname=DiskPressure", '--comment' ],
) {
    my ( $name, $command, $flag ) = @$bad;
    my $state = fresh();
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );

    ok( !$ok, "$name: fehlender Wert scheitert" ) or diag $out;
    is( $out, "amtool: error: expected argument for flag '$flag'", "$name: echte Fehlermeldung" );
    is_deeply( $state, fresh(), "$name: Zustand unverändert" );
}

# Ein leerer Wert ist kein Fehler: amtool spricht dann den Standard-Alertmanager
# http://localhost:9093 an, also genau wie mit dieser URL.
{
    my $state = fresh();
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', 'amtool silence add --comment planned alertname=DiskPressure --alertmanager.url=' );
    ok( $ok, 'leere URL: silence add spricht localhost:9093 an' ) or diag $out;
    is( $gap, undef, 'leere URL: keine Simulationslücke' );
    is( scalar @{ $state->{mon}{services}{alertmanager}{silences} || [] }, 1, 'leere URL: die Silence ist angelegt wie mit der Standard-URL' );

    ( $out, $ok ) = run_command( $state, 'mon', q{amtool silence query --alertmanager.url ''} );
    ok( $ok, 'leerer getrennter Wert: silence query gelingt' ) or diag $out;
    like( $out, qr/alertname="DiskPressure"/, 'leerer getrennter Wert: zeigt die Silence' );
}
{
    my $state = fresh();
    $state->{mon}{services}{alertmanager}{active} = JSON::MaybeXS::false();
    my $before = clone($state);
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', 'amtool silence add --comment planned alertname=DiskPressure --alertmanager.url=' );
    ok( !$ok, 'leere URL bei gestopptem Alertmanager scheitert' );
    like( $out, qr{"http://localhost:9093/api/v2/silences": dial tcp}, 'leere URL: Verbindung zur Standard-URL abgewiesen' );
    is_deeply( $state, $before, 'leere URL bei gestopptem Alertmanager: Zustand unverändert' );
}

# Echte, aber nicht modellierte Flags sind eine Simulationslücke, kein Fehler
# und keine Antwort, die so tut, als gäbe es sie nicht.
for my $form (
    [ 'silence query --within', "amtool silence query --within 1h --alertmanager.url=$url" ],
    [ 'silence query --output', "amtool silence query --output=json --alertmanager.url=$url" ],
    [ 'alert query --inhibited', "amtool alert query --inhibited --alertmanager.url=$url" ],
    [ 'globales Flag vor dem Befehl', "amtool --output json alert query --alertmanager.url=$url" ],
) {
    my ( $name, $command ) = @$form;
    my $state = fresh();
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );

    is( $out, '', "$name: neutrale Antwort" );
    like( $gap // '', qr/\Aamtool /, "$name: als Simulationslücke markiert" );
    is_deeply( $state, fresh(), "$name: Zustand unverändert" );
}

# check-config arbeitet auf der normalisierten Argumentliste: globale Flags samt
# getrenntem Wert sind keine Dateien, eine leere URL stört nicht, ein
# unbekanntes Flag scheitert.
my $cc = qr{\AChecking '/etc/alertmanager/alertmanager\.yml'  SUCCESS\n};
for my $form (
    [ 'URL mit getrenntem Wert', "amtool check-config --alertmanager.url $url /etc/alertmanager/alertmanager.yml" ],
    [ 'URL vor dem Befehl', "amtool --alertmanager.url $url check-config /etc/alertmanager/alertmanager.yml" ],
    [ 'leere URL', 'amtool check-config --alertmanager.url= /etc/alertmanager/alertmanager.yml' ],
    [ 'Timeout mit getrenntem Wert', 'amtool check-config --timeout 5s /etc/alertmanager/alertmanager.yml' ],
) {
    my ( $name, $command ) = @$form;
    my ( $out, $ok, $gap ) = run_command( fresh(), 'mon', $command );

    ok( $ok, "check-config, $name: gelingt" ) or diag $out;
    like( $out, $cc, "check-config, $name: prüft nur die Datei" );
    is( $gap, undef, "check-config, $name: keine Simulationslücke" );
}
{
    my ( $out, $ok, $gap ) = run_command( fresh(), 'mon', 'amtool check-config --not-a-real-flag /etc/alertmanager/alertmanager.yml' );
    ok( !$ok, 'check-config mit unbekanntem Flag scheitert' );
    is( $out, "amtool: error: unknown long flag '--not-a-real-flag'", 'check-config: echte Fehlermeldung' );
    is( $gap, undef, 'check-config mit unbekanntem Flag: keine Simulationslücke' );
}

done_testing;
