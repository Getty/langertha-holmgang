#!/usr/bin/env perl
# amtool against amtool 0.28.1's own output: the tables of alert and silence
# query (tabwriter, every column padded by two, State column, quoted matchers,
# sorted by start or end), the URL and the connection of alert query and of
# silence, Go's time.Parse errors of --start/--end, the template count of
# check-config and the parse error of config routes with an argument. Every
# expected text was taken from the real tool in a throwaway container.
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
my $config = "route:\n  receiver: team\nreceivers:\n  - name: team\n";
my $initial = {
    mon => {
        type     => 'linux',
        clock    => 'Oct 24 09:12',
        files    => {
            $main                                    => $config,
            '/etc/alertmanager/tpl.yml'              => $config . "templates:\n  - 'templates/*.tmpl'\n  - '/etc/alertmanager/none/*.tmpl'\n",
            '/etc/alertmanager/templates/a.tmpl'     => qq{{{ define "slack.title" }}{{ .CommonLabels.alertname | toUpper }}{{ end }}\n}
                . qq{{{/* a comment */}}{{- range \$i, \$a := .Alerts -}}{{ \$a.Labels.instance }}{{ else }}none{{ end }}\n},
            '/etc/alertmanager/templates/b.tmpl'     => "plain text\n",
            '/etc/alertmanager/fn.yml'               => $config . "templates:\n  - 'fn/*.tmpl'\n",
            '/etc/alertmanager/fn/a.tmpl'            => qq{{{ define "x" }}{{ nosuchfunc . }}{{ end }}\n},
            '/etc/alertmanager/open.yml'             => $config . "templates:\n  - 'open/*.tmpl'\n",
            '/etc/alertmanager/open/a.tmpl'          => qq{{{ define "x" }}hello\n},
        },
        services => {
            alertmanager => {
                active        => JSON::MaybeXS::true(),
                config_check  => 'alertmanager',
                config_main   => $main,
                running       => { $main => $config },
                alert_targets => {
                    db1  => { instance => 'db1:9100', team => 'db' },
                    db2  => { instance => 'db2:9100', team => 'db' },
                    web1 => { instance => 'web1:9100' },
                },
                alerts => [
                    { alertname => 'DiskFull', target => 'db1',  summary => 'disk-db1-is-full', since => '2026-10-24 06:58:12 UTC' },
                    { alertname => 'LoadHigh', target => 'web1', since => '2026-10-24 07:30:00 UTC' },
                    { alertname => 'DiskFull', target => 'db2',  summary => 'disk-db2', since => '2026-10-24 05:00:00 UTC' },
                ],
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

# --- 1. alert query: State-Spalte, Breite nach Inhalt, nach Beginn sortiert ------------
{
    my $state = fresh();
    run_ok( $state, "amtool silence add -c c1 instance=db1:9100 --alertmanager.url=$url", 'Silence auf db1' );

    is( run_ok( clone($state), "amtool alert query --alertmanager.url=$url", 'alert query' ), join( "\n",
        'Alertname  Starts At                Summary   State   ',
        'DiskFull   2026-10-24 05:00:00 UTC  disk-db2  active  ',
        'LoadHigh   2026-10-24 07:30:00 UTC            active  ',
    ), 'alert query: Tabelle wie amtool 0.28.1' );

    is( run_ok( clone($state), "amtool alert query -a -s --alertmanager.url=$url", 'alert query -a -s' ), join( "\n",
        'Alertname  Starts At                Summary           State       ',
        'DiskFull   2026-10-24 05:00:00 UTC  disk-db2          active      ',
        'DiskFull   2026-10-24 06:58:12 UTC  disk-db1-is-full  suppressed  ',
        'LoadHigh   2026-10-24 07:30:00 UTC                    active      ',
    ), 'alert query -a -s: stummgeschaltete als suppressed' );

    is( run_ok( clone($state), "amtool alert query nosuch --alertmanager.url=$url", 'alert query ohne Treffer' ),
        'Alertname  Starts At  Summary  State  ', 'alert query ohne Treffer: nur der Kopf, nach Inhalt breit' );
}

# --- 1. silence query: Matcher in Anführungszeichen, nach Ende sortiert --------------------
{
    my $state = fresh();
    my @id;
    push @id, run_ok( $state, "amtool silence add -c 'maint db1' -a alice -d 3h instance=db1:9100 --alertmanager.url=$url", 'Silence 3h' );
    push @id, run_ok( $state, qq{amtool silence add -c short -d 1h DiskFull 'team="db"' --alertmanager.url=$url}, 'Silence 1h' );
    push @id, run_ok( $state, qq{amtool silence add -c 'ö mid' -d 2h 'job=~"a.*"' --alertmanager.url=$url}, 'Silence 2h' );

    is( run_ok( clone($state), "amtool silence query --alertmanager.url=$url", 'silence query' ), join( "\n",
        'ID                                    Matchers                        Ends At                  Created By  Comment    ',
        "$id[1]  " . 'alertname="DiskFull" team="db"  2026-10-24 08:12:00 UTC  root        short      ',
        "$id[2]  " . 'job=~"a.*"                      2026-10-24 09:12:00 UTC  root        ö mid      ',
        "$id[0]  " . 'instance="db1:9100"             2026-10-24 10:12:00 UTC  alice       maint db1  ',
    ), 'silence query: Tabelle wie amtool 0.28.1' );

    is( run_ok( fresh(), "amtool silence query --alertmanager.url=$url", 'silence query ohne Silences' ),
        'ID  Matchers  Ends At  Created By  Comment  ', 'silence query ohne Silences: nur der Kopf, nach Inhalt breit' );
}

# --- 2. alert query: URL nötig, ohne laufenden Alertmanager abgewiesen ----------------------
{
    run_err( fresh(), 'amtool alert query', 'amtool: error: required flag --alertmanager.url not provided', 'alert query ohne URL' );
    run_err( fresh(), 'amtool alert', 'amtool: error: required flag --alertmanager.url not provided', 'alert ohne URL' );

    my $refused = 'dial tcp [::1]:9093: connect: connection refused';
    run_err( stopped(), "amtool alert query --alertmanager.url=$url",
        qq{amtool: error: Get "$url/api/v2/alerts?active=true&inhibited=false&silenced=false&unprocessed=false": $refused}, 'alert query, gestoppt' );
    run_err( stopped(), "amtool alert query -s --alertmanager.url=$url/",
        qq{amtool: error: Get "$url/api/v2/alerts?active=false&inhibited=false&silenced=true&unprocessed=false": $refused}, 'alert query -s, gestoppt' );
    run_err( stopped(), q{amtool alert query 'Disk Full' 'instance=~db.*' --alertmanager.url=http://127.0.0.1:9093},
        q{amtool: error: Get "http://127.0.0.1:9093/api/v2/alerts?active=true&filter=alertname%3D%22Disk+Full%22&filter=instance%3D~db.%2A&inhibited=false&silenced=false&unprocessed=false": dial tcp 127.0.0.1:9093: connect: connection refused},
        'alert query mit Filtern, gestoppt' );
    run_err( stopped(), "amtool alert query foo bar --alertmanager.url=$url",
        qq{amtool: error: Get "$url/api/v2/alerts?active=true&filter=alertname%3D%22foo%22&filter=bar&inhibited=false&silenced=false&unprocessed=false": $refused},
        'alert query mit falschem Matcher, gestoppt: erst die Verbindung' );

    my $none = fresh();
    delete $none->{mon}{services}{alertmanager};
    run_err( $none, "amtool alert query --alertmanager.url=$url",
        qq{amtool: error: Get "$url/api/v2/alerts?active=true&inhibited=false&silenced=false&unprocessed=false": $refused}, 'alert query ohne Alertmanager' );

    my $cf = fresh();
    $cf->{mon}{files}{'/etc/amtool/config.yml'} = "alertmanager.url: $url\n";
    like( run_ok( $cf, 'amtool alert query', 'alert query mit URL aus der amtool-Konfiguration' ), qr/\AAlertname  Starts At /, '... gibt die Tabelle' );

    run_gap( fresh(), 'amtool alert query --alertmanager.url=http://alertmanager.example.test:9093', 'alert query gegen einen anderen Rechner' );
}

# --- 3. silence: Präfix und Adresse in der Verbindungsmeldung ------------------------------
{
    my $refused = 'dial tcp [::1]:9093: connect: connection refused';
    run_err( stopped(), "amtool silence query --alertmanager.url=$url",
        qq{amtool: error: Get "$url/api/v2/silences": $refused}, 'silence query, gestoppt' );
    run_err( stopped(), "amtool silence query DiskFull instance=db1:9100 --alertmanager.url=$url",
        qq{amtool: error: Get "$url/api/v2/silences?filter=alertname%3D%22DiskFull%22&filter=instance%3Ddb1%3A9100": $refused}, 'silence query mit Filter, gestoppt' );
    run_err( stopped(), "amtool silence add -c x a=b --alertmanager.url=$url",
        qq{amtool: error: Post "$url/api/v2/silences": $refused}, 'silence add, gestoppt' );
    run_err( stopped(), 'amtool silence add -c x a=b --alertmanager.url=http://127.0.0.1:9093',
        'amtool: error: Post "http://127.0.0.1:9093/api/v2/silences": dial tcp 127.0.0.1:9093: connect: connection refused', 'silence add über 127.0.0.1, gestoppt' );
    run_err( fresh(), 'amtool silence add -c x a=b --alertmanager.url=http://localhost',
        'amtool: error: Post "http://localhost/api/v2/silences": dial tcp [::1]:80: connect: connection refused', 'silence add ohne Port' );
    run_err( stopped(), q{amtool silence expire 'a b' c --alertmanager.url=} . $url,
        qq{amtool: error: Delete "$url/api/v2/silence/a%20b": $refused}, 'silence expire, gestoppt' );
    # die Prüfungen von silence add laufen vor der Verbindung
    run_err( stopped(), "amtool silence add a=b --alertmanager.url=$url", 'amtool: error: comment required by config', 'silence add ohne Kommentar, gestoppt' );
    run_err( stopped(), "amtool silence add -c x --alertmanager.url=$url", 'amtool: error: no matchers specified', 'silence add ohne Matcher, gestoppt' );
    run_err( stopped(), "amtool silence expire --alertmanager.url=$url", 'amtool: error: no silence IDs specified', 'silence expire ohne ID, gestoppt' );
    run_err( stopped(), 'amtool silence query', 'amtool: error: required flag --alertmanager.url not provided', 'silence query ohne URL, gestoppt' );
    run_gap( fresh(), 'amtool silence query --alertmanager.url=https://localhost:9093', 'silence query über https' );
}

# --- 4. --start und --end: die Meldungen von Go's time.Parse ---------------------------
{
    my $layout = '"2006-01-02T15:04:05Z07:00"';
    for my $bad (
        [ '--start=2026-10-24',                qq{parsing time "2026-10-24" as $layout: cannot parse "" as "T"} ],
        [ '--start=bogus',                     qq{parsing time "bogus" as $layout: cannot parse "bogus" as "2006"} ],
        [ '--start=20a6-02-03T10:00:00Z',      qq{parsing time "20a6-02-03T10:00:00Z" as $layout: cannot parse "20a6-02-03T10:00:00Z" as "2006"} ],
        [ '--start=2026-2-03T10:00:00Z',       qq{parsing time "2026-2-03T10:00:00Z" as $layout: cannot parse "2-03T10:00:00Z" as "01"} ],
        [ '--start=2026-02-03t10:00:00Z',      qq{parsing time "2026-02-03t10:00:00Z" as $layout: cannot parse "t10:00:00Z" as "T"} ],
        [ '--start=2026-02-03T10:00',          qq{parsing time "2026-02-03T10:00" as $layout: cannot parse "" as ":"} ],
        [ '--start=2026-02-03T10:00:00+0200',  qq{parsing time "2026-02-03T10:00:00+0200" as $layout: cannot parse "+0200" as "Z07:00"} ],
        [ '--start=2026-02-03T10:00:00z',      qq{parsing time "2026-02-03T10:00:00z" as $layout: cannot parse "z" as "Z07:00"} ],
        [ '--start=2026-02-03T10:00:00.Z',     qq{parsing time "2026-02-03T10:00:00.Z" as $layout: cannot parse ".Z" as "Z07:00"} ],
        [ '--start=2026-02-03T10:00:00+02:0x', qq{parsing time "2026-02-03T10:00:00+02:0x" as $layout: cannot parse "+02:0x" as "Z07:00"} ],
        [ '--start=2026-02-03T10:00:00*02:00', qq{parsing time "2026-02-03T10:00:00*02:00" as $layout: cannot parse "*02:00" as "Z07:00"} ],
        [ '--start=2026-13-24T10:00:00Z',      'parsing time "2026-13-24T10:00:00Z": month out of range' ],
        [ '--start=2026-02-30T10:00:00Z',      'parsing time "2026-02-30T10:00:00Z": day out of range' ],
        [ '--start=2026-10-24T25:00:00Z',      'parsing time "2026-10-24T25:00:00Z": hour out of range' ],
        [ '--start=2026-02-03T10:60:00Z',      'parsing time "2026-02-03T10:60:00Z": minute out of range' ],
        [ '--start=2026-02-03T10:00:00+25:00', 'parsing time "2026-02-03T10:00:00+25:00": time zone offset hour out of range' ],
        [ '--start=2026-02-03T10:00:00Zjunk',  'parsing time "2026-02-03T10:00:00Zjunk": extra text: "junk"' ],
        [ '--end=tomorrow',                    qq{parsing time "tomorrow" as $layout: cannot parse "tomorrow" as "2006"} ],
    ) {
        my ( $flag, $error ) = @$bad;
        run_err( fresh(), "amtool silence add -c x $flag a=b --alertmanager.url=$url", "amtool: error: $error", "silence add $flag" );
    }
    # die Zeit wird vor dem Kommentar geprüft
    run_err( fresh(), "amtool silence add --start=bogus a=b --alertmanager.url=$url",
        qq{amtool: error: parsing time "bogus" as $layout: cannot parse "bogus" as "2006"}, 'silence add ohne Kommentar mit falscher Zeit' );

    # was Go annimmt: einstellige Stunde, Bruchteile mit Punkt oder Komma, leer heißt nicht gesetzt
    my $state = fresh();
    run_ok( $state, "amtool silence add -c x --start=2026-10-24T7:30:00Z --end=2026-10-24T10:00:00,5+02:00 a=b --alertmanager.url=$url", 'einstellige Stunde und Komma' );
    is_deeply( [ @{ $state->{mon}{services}{alertmanager}{silences}[0] }{qw( starts ends )} ], [ '2026-10-24T07:30:00Z', '2026-10-24T08:00:00Z' ], '... Zeiten wie Go sie liest' )
        or diag explain $state->{mon}{services}{alertmanager}{silences};
    $state = fresh();
    run_ok( $state, "amtool silence add -c x --start= --end= -d 2h a=b --alertmanager.url=$url", 'leeres --start und --end' );
    is_deeply( [ @{ $state->{mon}{services}{alertmanager}{silences}[0] }{qw( starts ends )} ], [ '2026-10-24T07:12:00Z', '2026-10-24T09:12:00Z' ], '... ab jetzt, mit --duration' );
}

# --- 5. check-config: Zahl der Templates, danach deren Urteil ---------------------------
{
    is( run_ok( fresh(), 'amtool check-config /etc/alertmanager/tpl.yml', 'check-config mit Templates' ), join( "\n",
        q{Checking '/etc/alertmanager/tpl.yml'  SUCCESS}, 'Found:', ' - global config', ' - route', ' - 0 inhibit rules', ' - 1 receivers',
        ' - 2 templates', '  SUCCESS',
    ), 'check-config: zählt die Einträge unter templates, ein leeres Muster stört nicht' );
    is( run_ok( fresh(), "amtool check-config $main", 'check-config ohne Templates' ), join( "\n",
        qq{Checking '$main'  SUCCESS}, 'Found:', ' - global config', ' - route', ' - 0 inhibit rules', ' - 1 receivers', ' - 0 templates',
    ), 'check-config ohne Templates: 0 und keine Zeile danach' );
    # ein Template, das die Simulation nicht als gültig erkennt, ist eine Lücke, kein erfundenes Urteil
    run_gap( fresh(), 'amtool check-config /etc/alertmanager/fn.yml', 'check-config mit unbekannter Funktion' );
    run_gap( fresh(), 'amtool check-config /etc/alertmanager/open.yml', 'check-config mit offenem define' );
    # Formen, die amtool 0.28.1 annimmt, und solche, an denen es scheitert (dann eine Lücke)
    my $one = sub {
        my ($tmpl) = @_;
        my $state = fresh();
        $state->{mon}{files}{'/etc/alertmanager/one.yml'}    = $config . "templates:\n  - '/etc/alertmanager/one/*.tmpl'\n";
        $state->{mon}{files}{'/etc/alertmanager/one/a.tmpl'} = "$tmpl\n";
        return $state;
    };
    for my $good (
        q~{{ define "a" }}{{ if eq .Status "firing" }}F{{ else if .X }}x{{ else }}R{{ end }}{{ template "b" . }}{{ end }}~,
        q~{{ define "b" }}{{ with .CommonLabels }}{{ .job }}{{ end }}{{ range .Alerts }}{{ if .X }}{{ break }}{{ end }}{{ end }}{{ end }}~,
        q~{{ define "c" }}{{ $x := .Status }}{{ $x | toUpper }}{{ printf "%s" (index .Labels "a") }}{{ end }}~,
        q~{{ define "k" }}{{ "}}" }}{{ end }}~,
        q~{{ define "n" }}{{ .X }} {{- .Y -}} {{- 3 }}{{ end }}~,
    ) {
        like( run_ok( $one->($good), 'amtool check-config /etc/alertmanager/one.yml', "Template $good" ), qr/^ - 1 templates\n  SUCCESS\z/m, "Template $good: SUCCESS" );
    }
    for my $bad (
        q~{{ define "d" }}{{ $y }}{{ end }}~,
        q~{{ define "e" }}{{ break }}{{ end }}~,
        q~{{ define "f" }}{{ end }}{{ end }}~,
        q~{{ define "g" }}{{ define "h" }}{{ end }}{{ end }}~,
        q~{{ define "j" }}{{ (len .X }}{{ end }}~,
        q~{{ define "l" }}{{ $x := 1 }}{{ end }}{{ define "m" }}{{ $x }}{{ end }}~,
    ) {
        run_gap( $one->($bad), 'amtool check-config /etc/alertmanager/one.yml', "Template $bad" );
    }
    my $class = fresh();
    $class->{mon}{files}{'/etc/alertmanager/class.yml'} = $config . "templates:\n  - '/etc/alertmanager/templates/[ab].tmpl'\n";
    run_gap( $class, 'amtool check-config /etc/alertmanager/class.yml', 'check-config mit Zeichenklasse im Muster' );
}

# --- 6. config routes mit Argument: unexpected ----------------------------------------
{
    run_err( fresh(), "amtool config routes show foo --config.file=$main", 'amtool: error: unexpected foo', 'config routes show mit Argument' );
    run_err( fresh(), "amtool config routes foo --config.file=$main", 'amtool: error: unexpected foo', 'config routes mit Argument' );
    run_err( fresh(), "amtool config routes show a b --alertmanager.url=$url", 'amtool: error: unexpected a', 'config routes show mit zwei Argumenten' );
    run_err( fresh(), 'amtool config routes show foo --version', 'amtool: error: unexpected foo', 'config routes show mit Argument vor --version' );
}

done_testing;
