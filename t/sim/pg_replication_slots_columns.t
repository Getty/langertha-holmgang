#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( clone run_command );

# Drei absichtlich unterschiedliche Slots: ein vollständig beschriebener
# logischer Slot, ein partieller logischer Slot und ein physischer Slot. Die
# Abfragen prüfen damit Werte gegen SQL-NULL, ohne eine reale Datenbank zu
# benötigen.
my $initial = {
    db => {
        type     => 'linux',
        users    => { postgres => { uid => 26, groups => ['postgres'] } },
        services => { 'postgresql@17-main' => { active => JSON::MaybeXS::true() } },
        postgres => {
            service    => 'postgresql@17-main',
            cluster    => '17/main',
            port       => 5432,
            hba_loaded => ['local all all peer'],
            roles      => { postgres => { superuser => JSON::MaybeXS::true(), login => JSON::MaybeXS::true() } },
            databases  => { postgres => { owner => 'postgres' } },
            slots      => {
                full_logical    => { type => 'logical', plugin => 'pgoutput', datoid => 246813579, database => 'analytics' },
                partial_logical => { type => 'logical' },
                physical        => { type => 'physical' },
            },
        },
    },
};

{
    my $state = clone($initial);
    my ( $out, $ok, $gap ) = run_command(
        $state,
        'db',
        q{sudo -u postgres psql -Atc "select slot_name, plugin, datoid, database from pg_replication_slots order by slot_name"},
    );

    ok( $ok, 'die projektierten Slot-Spalten sind abfragbar' ) or diag $out;
    is( $gap, undef, 'die projektierten Slot-Spalten sind keine Simulationslücke' );
    is( $out, join( "\n",
        'full_logical|pgoutput|246813579|analytics',
        'partial_logical|||',
        'physical|||',
    ), 'Projektion und Reihenfolge zeigen Werte sowie SQL-NULL für alle drei Slot-Arten' );
}

{
    my ( $out, $ok, $gap ) = run_command(
        clone($initial),
        'db',
        q{sudo -u postgres psql -Atc "select slot_name, plugin is null, datoid is null, database is null from pg_replication_slots order by slot_name"},
    );

    ok( $ok, 'SQL-NULL kann für die Slot-Spalten unterschieden werden' ) or diag $out;
    is( $gap, undef, 'die SQL-NULL-Prüfung ist keine Simulationslücke' );
    is( $out, join( "\n",
        'full_logical|f|f|f',
        'partial_logical|t|t|t',
        'physical|t|t|t',
    ), 'vollständige Werte sind nicht NULL, fehlende logische und physische Werte sind SQL-NULL' );
}

{
    my ( $out, $ok, $gap ) = run_command(
        clone($initial),
        'db',
        q{sudo -u postgres psql -Atc "select slot_name, unknown_slot_column from pg_replication_slots"},
    );

    ok( !$ok, 'eine unbekannte Slot-Spalte ist ein SQL-Fehler' );
    is( $gap, undef, 'eine unbekannte Slot-Spalte wird nicht als Simulationslücke ausgegeben' );
    is( $out, qq{ERROR:  column "unknown_slot_column" does not exist\nLINE 1: select slot_name, unknown_slot_column from pg_replication_sl...\n                          ^},
        'die unbekannte Slot-Spalte hat die konkrete SQL-Fehlermeldung, mit LINE-Zeile wie PostgreSQL 15' );
}

done_testing;
