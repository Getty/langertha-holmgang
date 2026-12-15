#!/usr/bin/env perl
# amtool beyond silence add/expire: global flags before the command, --version,
# --help, config show/receivers, alert and silence query with matchers and short
# flags, check-config's one-line verdict, the flag tables of the commands that are
# not evaluated, and silence add leaving the state alone when it fails. The
# expected texts are amtool 0.28.1's.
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
my $config = <<'YAML';
global:
  resolve_timeout: 2m
route:
  receiver: team
  group_by: [alertname, instance]
  group_wait: 10s
  repeat_interval: 3h
  routes:
    - matchers:
        - team="db"
      receiver: dba
      continue: true
    - match:
        severity: crit
      receiver: chat
inhibit_rules:
  - source_matchers: [severity="crit"]
    target_matchers: [severity="warn"]
    equal: [instance]
receivers:
  - name: team
  - name: dba
    webhook_configs:
      - url: http://hooks.example.test/dba
  - name: chat
YAML
my $initial = {
    mon => {
        type     => 'linux',
        files    => { $main => $config, '/etc/alertmanager/broken.yml' => "route:\n  receiver: nobody\nreceivers:\n  - name: team\n" },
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
                    { alertname => 'DiskFull', target => 'db1',  summary => 'disk-db1' },
                    { alertname => 'DiskFull', target => 'db2',  summary => 'disk-db2' },
                    { alertname => 'LoadHigh', target => 'web1', summary => 'load-web1' },
                ],
            },
        },
    },
};

sub fresh { return clone($initial) }

sub run_ok {
    my ( $state, $command, $name ) = @_;
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );
    ok( $ok, "$name: gelingt" ) or diag $out;
    is( $gap, undef, "$name: keine Simulationslücke" );
    return $out;
}

sub run_err {
    my ( $command, $error, $name ) = @_;
    my $state = fresh();
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );
    ok( !$ok, "$name: scheitert" );
    is( $out, $error, "$name: echte Fehlermeldung" );
    is( $gap, undef, "$name: keine Simulationslücke" );
    is_deeply( $state, fresh(), "$name: Zustand unverändert" );
}

sub run_gap {
    my ( $command, $name ) = @_;
    my $state = fresh();
    my ( $out, $ok, $gap ) = run_command( $state, 'mon', $command );
    is( $out, '', "$name: neutrale Antwort" );
    like( $gap // '', qr/\Aamtool /, "$name: Simulationslücke" );
    is_deeply( $state, fresh(), "$name: Zustand unverändert" );
}

sub ids { my ($out) = @_; return [ map { (split)[0] } grep { !/\AID\s/ } split /\n/, $out ] }

# --- Globale Flags vor dem Unterbefehl -----------------------------------------
{
    my $state = fresh();
    run_ok( $state, "amtool silence add --alertmanager.url=$url -c c1 DiskFull instance=db1:9100", 'Silence für den Vergleich' );
    my $after  = run_ok( clone($state), "amtool silence query --alertmanager.url=$url", 'silence query, URL dahinter' );
    my $before = run_ok( clone($state), "amtool --alertmanager.url=$url silence query", 'silence query, URL davor' );
    is( $before, $after, 'silence query: URL davor und dahinter geben dieselbe Tabelle' );
    like( $before, qr/^ID\s.*\n\S+\s+alertname="DiskFull" instance="db1:9100"\s/, 'silence query: die Silence steht in der Tabelle' );
}

# --- --version ------------------------------------------------------------------
my $version = <<'EOT' =~ s/\n\z//r;
amtool, version 0.28.1 (branch: HEAD, revision: b2099eaa2c9ebc25edb26517cb9c732738e93910)
  build user:       root@fa3ca569dfe4
  build date:       20250307-15:05:18
  go version:       go1.23.7
  platform:         linux/amd64
  tags:             netgo
EOT
for my $command ( 'amtool --version', 'amtool --version silence query', 'amtool silence query --help --version' ) {
    is( run_ok( fresh(), $command, $command ), $version, "$command: Versionsblock" );
}
run_err( 'amtool version', 'amtool: error: expected command but got "version"', 'amtool version' );
run_err( 'amtool --version --bogus', "amtool: error: unknown long flag '--bogus'", '--version mit unbekanntem Flag' );

# --- --help ---------------------------------------------------------------------
{
    my $top = run_ok( fresh(), 'amtool --help', 'amtool --help' );
    like( $top, qr/\Ausage: amtool \[<flags>\] <command> \[<args> \.\.\.\]\n\nView and modify the current Alertmanager state\.\n/, '--help: Kopf' );
    like( $top, qr/^  -h, --\[no-\]help           Show context-sensitive help \(also try --help-long$/m, '--help: globale Flags' );
    like( $top, qr/^Commands:\n  help \[<command>\.\.\.\]\n  alert\n    query\* \[<flags>\] \[<matcher-groups>\.\.\.\]\n/m, '--help: Befehle' );
    like( $top, qr/^  template\n    render --template\.glob=TEMPLATE\.GLOB --template\.text=TEMPLATE\.TEXT \[<flags>\]\z/m, '--help: endet mit template render' );
    is( run_ok( fresh(), 'amtool', 'amtool ohne Argumente' ), $top, 'amtool ohne Argumente zeigt die Hilfe' );
    is( run_ok( fresh(), 'amtool -h', 'amtool -h' ), $top, 'amtool -h zeigt die Hilfe' );
    is( run_ok( fresh(), 'amtool help', 'amtool help' ), $top, 'amtool help zeigt die Hilfe' );

    my $state = fresh();
    my $add = run_ok( $state, "amtool silence add --help --alertmanager.url=$url -c x DiskFull", 'silence add --help' );
    like( $add, qr/\Ausage: amtool silence add \[<flags>\] \[<matcher-groups>\.\.\.\]\n\nAdd a new alertmanager silence\n/, 'silence add --help: Kopf' );
    like( $add, qr/^  -c, --comment=COMMENT     A comment to help describe the silence\n\nArgs:\n  \[<matcher-groups>\]  Query filter\z/m, 'silence add --help: Flags und Args' );
    is_deeply( $state, fresh(), 'silence add --help legt nichts an' );
    is( run_ok( fresh(), 'amtool --help silence add', '--help vor dem Befehl' ), $add, '--help vor dem Befehl: dieselbe Hilfe' );
    is( run_ok( fresh(), 'amtool help silence add', 'help silence add' ), $add, 'help silence add: dieselbe Hilfe' );
    is( run_ok( fresh(), 'amtool silence add -h', 'silence add -h' ), $add, 'silence add -h: dieselbe Hilfe' );

    like( run_ok( fresh(), 'amtool silence --help', 'silence --help' ), qr/\Ausage: amtool silence <command> \[<args> \.\.\.\]\n/, 'silence --help: Gruppenhilfe' );
    like( run_ok( fresh(), 'amtool silence query --help', 'silence query --help' ), qr/^  -q, --\[no-\]quiet             Only show silence ids$/m, 'silence query --help: eigene Spaltenbreite' );
    like( run_ok( fresh(), 'amtool config routes test --help', 'config routes test --help' ), qr/^      --\[no-\]tree                Prints out matching routes tree\.$/m, 'config routes test --help' );
    run_err( 'amtool help bogus', 'amtool: error: expected command but got "bogus"', 'help mit unbekanntem Befehl' );
    run_err( 'amtool --help --bogus', "amtool: error: unknown long flag '--bogus'", '--help mit unbekanntem Flag' );
}

# --- config show / config receivers -----------------------------------------------
my $shown = <<'EOT' =~ s/\n\z//r;
global:
  resolve_timeout: 2m
  http_config:
    follow_redirects: true
    enable_http2: true
  smtp_hello: localhost
  smtp_require_tls: true
  smtp_tls_config:
    insecure_skip_verify: false
  pagerduty_url: https://events.pagerduty.com/v2/enqueue
  opsgenie_api_url: https://api.opsgenie.com/
  wechat_api_url: https://qyapi.weixin.qq.com/cgi-bin/
  victorops_api_url: https://alert.victorops.com/integrations/generic/20131114/alert/
  telegram_api_url: https://api.telegram.org
  webex_api_url: https://webexapis.com/v1/messages
  rocketchat_api_url: https://open.rocket.chat/
route:
  receiver: team
  group_by:
  - alertname
  - instance
  continue: false
  routes:
  - receiver: dba
    matchers:
    - team="db"
    continue: true
  - receiver: chat
    match:
      severity: crit
    continue: false
  group_wait: 10s
  repeat_interval: 3h
inhibit_rules:
- source_matchers:
  - severity="crit"
  target_matchers:
  - severity="warn"
  equal:
  - instance
receivers:
- name: team
- name: dba
  webhook_configs:
  - send_resolved: true
    http_config:
      follow_redirects: true
      enable_http2: true
    url: <secret>
    url_file: ""
    max_alerts: 0
    timeout: 0s
- name: chat
templates: []
EOT
{
    is( run_ok( fresh(), "amtool config show --alertmanager.url=$url", 'config show' ), $shown, 'config show: YAML der geladenen Konfiguration' );
    is( run_ok( fresh(), "amtool --alertmanager.url=$url config", 'config ohne Unterbefehl' ), $shown, 'config ohne Unterbefehl ist config show' );

    # was läuft, nicht was auf der Platte liegt
    my $state = fresh();
    $state->{mon}{files}{$main} = "route:\n  receiver: other\nreceivers:\n  - name: other\n";
    is( run_ok( $state, "amtool config show --alertmanager.url=$url", 'config show nach Dateiänderung' ), $shown, 'config show: die laufende Konfiguration' );

    my $small = fresh();
    $small->{mon}{services}{alertmanager}{running}{$main} = "global: {}\nroute:\n  receiver: team\n  group_interval: 90m\n  repeat_interval: 24h\nreceivers:\n  - name: team\n";
    my $out = run_ok( $small, "amtool config show --alertmanager.url=$url", 'config show, kleine Konfiguration' );
    like( $out, qr/\Aglobal:\n  resolve_timeout: 5m\n/, 'config show: Vorgabe für resolve_timeout' );
    like( $out, qr/^route:\n  receiver: team\n  continue: false\n  group_interval: 1h30m\n  repeat_interval: 1d\nreceivers:\n- name: team\ntemplates: \[\]\z/m, 'config show: Dauern wie Alertmanager sie schreibt' );

    run_err( 'amtool config show', 'amtool: error: required flag --alertmanager.url not provided', 'config show ohne URL' );
    run_err( "amtool config receivers --alertmanager.url=$url", 'amtool: error: unexpected receivers', 'config receivers' );
    run_err( "amtool config show extra --alertmanager.url=$url", 'amtool: error: unexpected extra', 'config show mit Argument' );

    my $stopped = fresh();
    $stopped->{mon}{services}{alertmanager}{active} = JSON::MaybeXS::false();
    my $before = clone($stopped);
    my ( $o, $ok, $gap ) = run_command( $stopped, 'mon', "amtool config show --alertmanager.url=$url" );
    ok( !$ok, 'config show bei gestopptem Alertmanager scheitert' );
    is( $o, qq{amtool: error: Get "$url/api/v2/status": dial tcp [::1]:9093: connect: connection refused}, 'config show: Verbindung abgewiesen' );
    is( $gap, undef, 'config show bei gestopptem Alertmanager: keine Simulationslücke' );
    is_deeply( $stopped, $before, 'config show bei gestopptem Alertmanager: Zustand unverändert' );

    # Was die Simulation nicht schreiben kann, ist eine Lücke, kein erfundenes YAML
    my $slack = fresh();
    $slack->{mon}{services}{alertmanager}{running}{$main} = "route:\n  receiver: team\nreceivers:\n  - name: team\n    slack_configs:\n      - channel: '#ops'\n";
    my ( $so, $sok, $sgap ) = run_command( $slack, 'mon', "amtool config show --alertmanager.url=$url" );
    is( $so, '', 'config show mit slack_configs: neutrale Antwort' );
    like( $sgap // '', qr/\Aamtool /, 'config show mit slack_configs: Simulationslücke' );
    run_gap( "amtool config show -o json --alertmanager.url=$url", 'config show -o json' );
}

# --- alert und alert query: Matcher und Kurzflags --------------------------------
sub alertnames { my ($out) = @_; return [ map { (split)[0] . ' ' . ( split /\s{2,}/ )[2] } grep { !/\AAlertname\s/ } split /\n/, $out ] }
{
    my $state = fresh();
    run_ok( $state, "amtool silence add --alertmanager.url=$url -c c1 DiskFull instance=db1:9100", 'Silence für die Alert-Abfragen' );
    my $q = sub { my ( $args, $name ) = @_; return alertnames( run_ok( clone($state), "amtool $args --alertmanager.url=$url", $name ) ) };

    is_deeply( $q->( 'alert query', 'alert query' ), [ 'DiskFull disk-db2', 'LoadHigh load-web1' ], 'alert query: aktive Alerts' );
    is_deeply( $q->( 'alert', 'alert ohne Unterbefehl' ), [ 'DiskFull disk-db2', 'LoadHigh load-web1' ], 'alert: wie alert query' );
    is_deeply( $q->( 'alert query LoadHigh', 'alert query mit nacktem Namen' ), ['LoadHigh load-web1'], 'nacktes erstes Argument ist alertname' );
    is_deeply( $q->( 'alert LoadHigh', 'alert mit nacktem Namen' ), ['LoadHigh load-web1'], 'alert mit nacktem Namen filtert' );
    is_deeply( $q->( q{alert query 'instance=~db.*'}, 'alert query mit Regex' ), ['DiskFull disk-db2'], 'Regex-Matcher' );
    is_deeply( $q->( 'alert query team!=db', 'alert query mit !=' ), ['LoadHigh load-web1'], '!= trifft auch fehlende Labels' );
    is_deeply( $q->( 'alert query DiskFull instance=db2:9100', 'zwei Matcher' ), ['DiskFull disk-db2'], 'alle Matcher müssen passen' );
    is_deeply( $q->( 'alert query nosuch', 'alert query ohne Treffer' ), [], 'kein Treffer: nur der Kopf' );
    is_deeply( $q->( 'alert query -s', 'alert query -s' ), ['DiskFull disk-db1'], '-s: nur stummgeschaltete' );
    is_deeply( $q->( 'alert query --silenced', 'alert query --silenced' ), ['DiskFull disk-db1'], '--silenced: nur stummgeschaltete' );
    is_deeply( $q->( 'alert query -a -s', 'alert query -a -s' ), [ 'DiskFull disk-db1', 'DiskFull disk-db2', 'LoadHigh load-web1' ], '-a -s: beide' );
    is_deeply( $q->( 'alert query -as', 'alert query -as' ), [ 'DiskFull disk-db1', 'DiskFull disk-db2', 'LoadHigh load-web1' ], '-as: beide' );
    is_deeply( $q->( 'alert query -s LoadHigh', 'alert query -s mit Matcher' ), [], '-s mit Matcher' );
    is_deeply( $q->( 'alert query --no-active', 'alert query --no-active' ), [ 'DiskFull disk-db2', 'LoadHigh load-web1' ], 'ohne Auswahl: aktive' );

    run_err( "amtool alert query foo bar --alertmanager.url=$url", 'amtool: error: [GET /alerts][400] getAlertsBadRequest  bad matcher format: bar', 'alert query mit zweitem nackten Namen' );
    run_gap( "amtool alert query -i --alertmanager.url=$url", 'alert query -i' );
    run_gap( "amtool alert query -r team --alertmanager.url=$url", 'alert query -r' );
    run_err( "amtool alert query -s -z --alertmanager.url=$url", "amtool: error: unknown short flag '-z'", 'alert query mit unbekanntem Kurzflag' );
}

# --- silence query: Matcher und Kurzflags ------------------------------------------
{
    my $state = fresh();
    my @id;
    push @id, run_ok( $state, "amtool silence add --alertmanager.url=$url --comment c1 --author alice DiskFull instance=db1:9100", 'Silence 1' );
    push @id, run_ok( $state, "amtool silence add --alertmanager.url=$url -c c2 -a bob 'instance=~web.*'", 'Silence 2' );
    push @id, run_ok( $state, "amtool silence add --alertmanager.url=$url -c c3 -a carol severity=crit -d 2h", 'Silence 3' );
    my $q = sub { my ( $args, $name ) = @_; return ids( run_ok( clone($state), "amtool $args --alertmanager.url=$url", $name ) ) };

    is_deeply( $q->( 'silence query', 'silence query' ), \@id, 'silence query: alle' );
    is_deeply( $q->( 'silence', 'silence ohne Unterbefehl' ), \@id, 'silence: wie silence query' );
    is_deeply( $q->( 'silence query DiskFull', 'nackter Name' ), [ $id[0] ], 'nacktes erstes Argument ist alertname' );
    is_deeply( $q->( 'silence DiskFull', 'silence mit nacktem Namen' ), [ $id[0] ], 'silence mit nacktem Namen filtert' );
    is_deeply( $q->( 'silence query instance=db1:9100', 'gleicher Matcher' ), [ $id[0] ], 'Filter trifft den gleichen Matcher' );
    is_deeply( $q->( q{silence query 'instance=~web.*'}, 'gleicher Regex' ), [ $id[1] ], 'Filter trifft den gleichen Regex-Matcher' );
    is_deeply( $q->( q{silence query 'instance=~db.*'}, 'Regex gegen Gleichheit' ), [], 'ein Regex trifft keinen Gleichheits-Matcher' );
    is_deeply( $q->( 'silence query instance=web1:9100', 'Gleichheit gegen Regex' ), [], 'ein Wert trifft keinen Regex-Matcher' );
    is_deeply( $q->( 'silence query severity!=crit', 'ungleich' ), [], '!= trifft nur einen gleichen !=-Matcher' );
    is_deeply( $q->( 'silence query nosuch', 'ohne Treffer' ), [], 'kein Treffer: nur der Kopf' );
    is( run_ok( clone($state), "amtool silence query -q DiskFull --alertmanager.url=$url", 'silence query -q' ), $id[0], '-q mit Filter: nur die ID' );
    run_err( "amtool silence query foo bar --alertmanager.url=$url", 'amtool: error: [GET /silences][400] getSilencesBadRequest  bad matcher format: bar', 'silence query mit zweitem nackten Namen' );
    run_err( "amtool silence query -x -q --alertmanager.url=$url", "amtool: error: unknown short flag '-x'", 'silence query mit unbekanntem Kurzflag' );
    run_err( "amtool silence add -q --alertmanager.url=$url", "amtool: error: unknown short flag '-q'", 'silence add mit einem Kurzflag von query' );
    run_err( "amtool silence add -c x a=b -d --alertmanager.url=$url", "amtool: error: expected argument for flag '-d'", 'Kurzflag ohne Wert' );
}

# --- silence add: ein Fehlschlag ändert nichts ------------------------------------
for my $bad (
    [ 'ohne Matcher',      "amtool silence add -c x --alertmanager.url=$url",                       'amtool: error: no matchers specified' ],
    [ 'ohne Kommentar',    "amtool silence add a=b --alertmanager.url=$url",                        'amtool: error: comment required by config' ],
    [ 'falscher Matcher',  "amtool silence add -c x DiskFull 'a b' --alertmanager.url=$url",        'amtool: error: bad matcher format: a b' ],
    [ 'zweiter nackter Name', "amtool silence add -c x DiskFull Other --alertmanager.url=$url", 'amtool: error: bad matcher format: Other' ],
    [ 'Ende vor Beginn',   "amtool silence add -c x a=b --end=2020-01-01T00:00:00Z --alertmanager.url=$url", 'amtool: error: silence cannot start after it ends' ],
) {
    my ( $name, $command, $error ) = @$bad;
    run_err( $command, $error, "silence add $name" );
}
{
    my $state = fresh();
    run_ok( $state, "amtool silence query --alertmanager.url=$url", 'silence query ohne Silences' );
    ok( !exists $state->{mon}{services}{alertmanager}{silences}, 'silence query legt keine leere Silence-Liste an' );
}

# --- check-config: ein Urteil je Datei, auf einer Zeile ------------------------------
{
    is( run_ok( fresh(), "amtool check-config $main", 'check-config' ),
        "Checking '$main'  SUCCESS\nFound:\n - global config\n - route\n - 1 inhibit rules\n - 3 receivers\n - 0 templates",
        'check-config: SUCCESS auf der Zeile von Checking' );

    my ( $out, $ok, $gap ) = run_command( fresh(), 'mon', "amtool check-config $main /etc/alertmanager/broken.yml" );
    ok( !$ok, 'check-config mit fehlerhafter Datei scheitert' );
    is( $out, "Checking '$main'  SUCCESS\nFound:\n - global config\n - route\n - 1 inhibit rules\n - 3 receivers\n - 0 templates\n\n"
        . "Checking '/etc/alertmanager/broken.yml'  FAILED: undefined receiver \"nobody\" used in route\n\n"
        . 'amtool: error: failed to validate 1 file(s)', 'check-config: FAILED auf der Zeile, Zusammenfassung am Ende' );
    is( $gap, undef, 'check-config mit fehlerhafter Datei: keine Simulationslücke' );

    run_err( "amtool check-config $main /etc/alertmanager/nope.yml", q{amtool: error: path '/etc/alertmanager/nope.yml' does not exist}, 'check-config mit fehlender Datei' );
}

# --- Flag-Tabellen der nicht ausgewerteten Befehle --------------------------------
for my $command (
    'amtool alert add --bogus',
    'amtool silence import --bogus',
    'amtool silence update --bogus',
    'amtool config routes --bogus',
    'amtool config routes show --bogus',
    'amtool config routes test --bogus',
    'amtool config show --bogus',
) {
    run_err( $command, "amtool: error: unknown long flag '--bogus'", $command );
}
run_gap( "amtool alert add --annotation=summary=x DiskFull --alertmanager.url=$url", 'alert add' );
run_gap( "amtool silence update -q --duration=2h abc --alertmanager.url=$url", 'silence update' );
run_gap( 'amtool silence import -f silences.json', 'silence import' );
run_gap( "amtool config routes test --tree --config.file=$main team=db", 'config routes test --tree' );
is( run_ok( fresh(), "amtool config routes test --config.file $main team=db", 'config routes test über die Flag-Tabelle' ), 'dba', 'config routes test: --config.file mit getrenntem Wert' );

done_testing;
