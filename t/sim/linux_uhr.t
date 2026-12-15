#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone need_parts );

# Linux-Simulator: eine Uhr fuer alles. Behauptet wird: date, systemctl status/show,
# list-timers, ps und die neuen Journalzeilen lesen dieselbe Uhr des Geraets — die
# gesetzte (clock, Ortszeit mit Sommer- und Winterzeit) oder ohne sie die der Simulation;
# Laeufe, Fehlstarts, sshd, Anmeldeversuche, who, nginx und wg-quick schreiben ihre
# Zeilen zu dieser Zeit. Die PID in Reload-Zeilen ist die Haupt-PID, eine PID-Datei
# des Dienstes haelt sie und verschwindet mit dem Stopp.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();
my $F = JSON::MaybeXS::false();
my $state;
sub sh {
    my ( $host, $cmd ) = @_;
    my ( $o, $ok, $gap ) = run_command( $state, $host, $cmd );
    return wantarray ? ( $o, $ok, $gap ) : $o;
}
sub prop { my ( $host, $u, $p ) = @_; return scalar sh( $host, "systemctl show $u -p $p --value" ) }
sub dev  { $state->{ $_[0] } }

my $svc = sub { { active => $T, description => 'App', exec => 'app', reload => $T, %{ $_[0] || {} } } };

subtest 'ohne Uhr: Journal, date und status zeigen dieselbe Zeit' => sub {
    $state = { srv => { type => 'linux', hostname => 'srv', services => { app => $svc->() } } };
    is( sh( srv => 'date' ), 'Tue Oct 20 14:00:00 CEST 2026', 'date: die Zeit der Simulation' );
    sh( srv => 'systemctl restart app' );
    my ($jt) = sh( srv => 'journalctl -u app -n 1' ) =~ /\AOct 20 (\d\d:\d\d:\d\d) srv systemd\[1\]: Started app\.service/;
    like( $jt, qr/\A14:00:\d\d\z/, 'Journal: neue Zeile zur Zeit von date' );
    like( sh( srv => 'systemctl status app' ), qr/Active: active \(running\) since Tue 2026-10-20 \Q$jt\E CEST; \d+s ago/, 'status: seit eben' );
    like( sh( srv => 'ps -o lstart= -C app' ), qr/\ATue Oct 20 \Q$jt\E 2026\z/, 'ps lstart: dieselbe Zeit' );
};

subtest 'Uhr im Winter: Ortszeit CET' => sub {
    my $why = need_parts('Monitoring');
    plan skip_all => $why if $why;
    $state = { win => { type => 'linux', hostname => 'win', clock => 'Dec 15 10:00', services => { app => $svc->() } } };
    is( sh( win => 'date' ), 'Tue Dec 15 10:00:00 CET 2026', 'date: 10:00 CET wie die Uhr' );
    is( sh( win => 'date +%z' ), '+0100', 'date +%z: Winterzeit' );
    is( sh( win => 'date -u' ), 'Tue Dec 15 09:00:00 UTC 2026', 'date -u: eine Stunde zurueck' );
    sh( win => 'systemctl restart app' );
    like( prop( win => 'app', 'ExecMainStartTimestamp' ), qr/\ATue 2026-12-15 10:00:\d\d CET\z/, 'Startzeit in CET' );
    like( sh( win => 'systemctl status app' ), qr/since Tue 2026-12-15 10:00:\d\d CET; \d+s ago/, 'status: seit eben' );
    is( sh( win => q{journalctl -u app --since '1 min ago' | tail -n 1} ) =~ /Started app\.service/ ? 1 : 0, 1, 'journalctl --since: die Zeile von eben' );
    $state = { som => { type => 'linux', clock => 'Oct 22 10:00', services => {} } };
    is( sh( som => 'date' ), 'Thu Oct 22 10:00:00 CEST 2026', 'Sommerzeit bleibt CEST' );
};

subtest 'Uhr aus pki.now: status und Journal folgen ihr wie date' => sub {
    $state = { ca => { type => 'linux', pki => { now => '2026-11-02T08:30:00Z' }, services => { app => $svc->() } } };
    is( sh( ca => 'date' ), 'Mon Nov  2 09:30:00 CET 2026', 'date: pki.now' );
    sh( ca => 'systemctl restart app' );
    like( prop( ca => 'app', 'ExecMainStartTimestamp' ), qr/\AMon 2026-11-02 09:30:\d\d CET\z/, 'Startzeit: dieselbe Uhr' );
    like( sh( ca => 'journalctl -u app -n 1' ), qr/\ANov 02 09:30:\d\d /, 'Journal: dieselbe Uhr' );
};

subtest 'Timer und Laeufe an der Uhr des Geraets' => sub {
    my $why = need_parts('Monitoring');
    plan skip_all => $why if $why;
    $state = { srv => { type => 'linux', hostname => 'srv', clock => 'Oct 22 05:00',
        files => {
            '/etc/systemd/system/export.service' => "[Unit]\nDescription=Export\n\n[Service]\nType=oneshot\nExecStart=/usr/local/bin/export\n",
            '/etc/systemd/system/export.timer'   => "[Timer]\nOnCalendar=*-*-* 02:30:00\n\n[Install]\nWantedBy=timers.target\n",
        },
        services => {
            'logrotate.timer' => { active => $T, unit_loaded => "[Timer]\nOnCalendar=daily\n", last => 'Thu 2026-10-22 00:00:07 CEST',
                triggers => ['*-*-* 00:00:00'], activates => 'logrotate.service' },
            logrotate => { active => $F },
        } } };
    my $lt = sh( srv => 'systemctl list-timers' );
    like( $lt, qr/^Fri 2026-10-23 00:00:00 CEST 19h left\s+Thu 2026-10-22 00:00:07 CEST 4h 59min ago\s+logrotate\.timer/m, 'list-timers: LEFT und PASSED von der Uhr' );
    sh( srv => 'systemctl enable --now export.timer' );
    like( sh( srv => 'systemctl status export.timer' ), qr/Trigger: Fri 2026-10-23 02:30:00 CEST; 21h 30min left/, 'Timer: naechster Ablauf von der Uhr' );
    sh( srv => 'systemctl start export.service' );
    my $j = sh( srv => 'journalctl -u export.service' );
    like( $j, qr/\AOct 22 05:00:\d\d srv systemd\[1\]: Starting export\.service - Export\.\.\.$/m, 'Lauf: Starting zur Uhr' );
    like( $j, qr/^Oct 22 05:00:\d\d srv systemd\[1\]: Finished export\.service - Export\.\z/m, 'Lauf: Finished zur Uhr' );
    unlike( $j, qr/Oct 20 14:/, 'keine feste Zeit' );
    my ($fin) = $j =~ /^Oct 22 (05:00:\d\d) srv systemd\[1\]: Finished/m;
    like( sh( srv => 'systemctl status export.service' ), qr/Active: inactive \(dead\) since Thu 2026-10-22 \Q$fin\E CEST; \d+s ago/, 'status: inactive seit dem Lauf' );
    sh( srv => 'systemctl start export.service' );
    is( () = sh( srv => 'journalctl -u export.service' ) =~ /Finished export/g, 2, 'zwei Laeufe, je einmal im Journal' );
};

subtest 'failed since: die Zeit der Fehlerzeilen' => sub {
    my $why = need_parts('Monitoring');
    plan skip_all => $why if $why;
    $state = { srv => { type => 'linux', hostname => 'srv', clock => 'Nov 03 07:15',
        services => { app => $svc->( { active => $F, failed => $T } ) } } };
    my ($ft) = sh( srv => 'journalctl -u app' ) =~ /^Nov 03 (07:15:\d\d) srv systemd\[1\]: Failed to start app\.service/m;
    ok( defined $ft, 'Journal: Fehlstart zur Uhr' );
    like( sh( srv => 'systemctl status app' ), qr/Active: failed \(Result: exit-code\) since Tue 2026-11-03 \Q$ft\E CET; \d+s ago/, 'status: failed seit der Zeile' );
};

subtest 'PID: Reload-Zeilen und PID-Datei tragen die Haupt-PID' => sub {
    $state = { srv => { type => 'linux', hostname => 'srv', dirs => { '/run/app' => { owner => 'root', group => 'root', mode => '0755' } },
        services => { app => $svc->( { reload_log => ['configuration reloaded'],
            runtime_files => [ { path => '/run/app/app.pid' }, { path => '/run/app/app.sock', type => 'socket' } ] } ) } } };
    my $pid0 = prop( srv => 'app', 'MainPID' );
    sh( srv => 'systemctl reload app' );
    like( sh( srv => 'journalctl -u app' ), qr/ app\[\Q$pid0\E\]: configuration reloaded$/m, 'reload: Zeile mit der Haupt-PID' );
    sh( srv => 'systemctl restart app' );
    my $pid1 = prop( srv => 'app', 'MainPID' );
    is( sh( srv => 'cat /run/app/app.pid' ), $pid1, 'PID-Datei: die Haupt-PID' );
    sh( srv => 'systemctl reload app' );
    like( ( sh( srv => 'journalctl -u app -n 2' ) )[0], qr/ app\[\Q$pid1\E\]: configuration reloaded\n/, 'reload nach Neustart: neue Haupt-PID' );
    sh( srv => 'systemctl restart app' );
    my $pid2 = prop( srv => 'app', 'MainPID' );
    isnt( $pid2, $pid1, 'Neustart: neue PID' );
    is( sh( srv => 'cat /run/app/app.pid' ), $pid2, 'PID-Datei: neu geschrieben' );
    sh( srv => 'systemctl stop app' );
    my ( $o, $ok ) = sh( srv => 'ls /run/app' );
    is( $o, '', 'Stopp: PID-Datei und Socket sind weg' );
    sh( srv => 'systemctl start app' );
    is( sh( srv => 'cat /run/app/app.pid' ), prop( srv => 'app', 'MainPID' ), 'Start: wieder da' );
};

subtest 'sshd, Anmeldeversuche und who folgen der Uhr' => sub {
    my $why = need_parts( 'Monitoring', 'SshAccess' );
    plan skip_all => $why if $why;
    $state = { srv => { type => 'linux', hostname => 'srv', clock => 'Nov 12 16:40',
        files => { '/etc/ssh/sshd_config' => "PasswordAuthentication no\n" },
        services => { ssh => { active => $T, description => 'OpenBSD Secure Shell server', exec => 'sshd', effective => {} } },
        users => { ops => { uid => 1000, groups => ['ops'], shell => '/bin/bash' } },
        ssh_login => { user => 'ops', from => '10.1.0.9' },
        ssh_tries => [ { user => 'anna', from => '10.1.0.77' }, { user => 'ben', from => '10.1.0.78' } ] } };
    my $main = prop( srv => 'ssh', 'MainPID' );
    sh( srv => 'systemctl reload ssh' );
    my $j = sh( srv => 'journalctl -u ssh' );
    unlike( $j, qr/Oct 2[04] /, 'keine feste Zeit' );
    like( $j, qr/^Nov 12 16:40:\d\d srv sshd\[\Q$main\E\]: Received SIGHUP; restarting\.$/m, 'SIGHUP: Uhr und Haupt-PID' );
    like( $j, qr/^Nov 12 16:40:\d\d srv sshd\[\Q$main\E\]: Server listening on 0\.0\.0\.0 port 22\.$/m, 'lauscht wieder: Haupt-PID' );
    is( () = $j =~ /Reloaded ssh\.service/g, 1, 'Reloaded einmal' );
    my @tries = $j =~ /^Nov 12 (\d\d:\d\d:\d\d) srv sshd\[\d+\]: Invalid user (?:anna|ben)/mg;
    is( scalar @tries, 2, 'Anmeldeversuche: vor der Uhr desselben Tages' );
    ok( ( join '', @tries ) eq ( join '', sort @tries ) && $tries[-1] lt '16:40:00', '... der Reihe nach, vor jetzt' );
    sh( srv => 'systemctl restart ssh' );
    my $pid = prop( srv => 'ssh', 'MainPID' );
    like( sh( srv => 'journalctl -u ssh -n 3' ), qr/\A.*sshd\[\Q$pid\E\]: Server listening on 0\.0\.0\.0 port 22\.\n.*sshd\[\Q$pid\E\]: Server listening on :: port 22\.\n.*Started ssh\.service/,
        'Neustart: lauscht mit der neuen PID, dann Started' );
    like( sh( srv => 'who' ), qr/\Aops\s+pts\/0\s+2026-11-12 16:\d\d \(10\.1\.0\.9\)\z/, 'who: angemeldet am Tag der Uhr' );
};

subtest 'nginx: Fehlermeldung zur Uhr, nach dem Start nicht mehr der Zustand' => sub {
    my $why = need_parts( 'Monitoring', 'Nginx' );
    plan skip_all => $why if $why;
    $state = { web => { type => 'linux', hostname => 'web', clock => 'Nov 05 11:20', nginx => {},
        files => { '/etc/nginx/nginx.conf' => "events {}\nhttp {\n  server { listen 80; bogus on; }\n}\n" },
        services => { nginx => { active => $F, description => 'A high performance web server and a reverse proxy server', exec => 'nginx' } } } };
    my ( $o, $ok ) = sh( web => 'systemctl start nginx' );
    ok( !$ok, 'kaputte Konfiguration: Start scheitert' );
    my $j = sh( web => 'journalctl -u nginx' );
    like( $j, qr/^Nov 05 11:20:\d\d web nginx\[\d+\]: nginx: \[emerg\] unknown directive "bogus"/m, 'Fehlermeldung zur Uhr' );
    unlike( $j, qr/Oct 24 09:12/, 'keine feste Zeit' );
    dev('web')->{files}{'/etc/nginx/nginx.conf'} = "events {}\nhttp {\n  server { listen 80; }\n}\n";
    ( $o, $ok ) = sh( web => 'systemctl start nginx' );
    ok( $ok, 'repariert: Start gelingt' ) or diag $o;
    ok( !exists dev('web')->{services}{nginx}{last_error}, 'kein Fehler mehr im Zustand' );
    $j = sh( web => 'journalctl -u nginx' );
    like( $j, qr/\[emerg\].*\n(?:.*\n)*.*Started nginx\.service[^\n]*\z/, 'Journal: der alte Fehler steht vor dem Start' );
    like( sh( web => 'systemctl status nginx' ), qr/Active: active \(running\)/, 'status: laeuft' );
};

subtest 'wg-quick@: Start mit Journal und Startzeit' => sub {
    my $why = need_parts('Monitoring');
    plan skip_all => $why if $why;
    $state = { gw => { type => 'linux', hostname => 'gw', clock => 'Nov 20 07:45',
        interfaces => { eth0 => { addr => ['198.51.100.10/24'], state => 'UP' } },
        files => { '/etc/wireguard/wg0.conf' => "[Interface]\nAddress = 10.66.0.1/24\nListenPort = 51820\nPrivateKey = x\n" },
        services => { 'wg-quick@wg0' => { active => $F } } } };
    my ( $o, $ok ) = sh( gw => 'systemctl start wg-quick@wg0' );
    ok( $ok, 'gestartet' ) or diag $o;
    my $j = sh( gw => 'journalctl -u wg-quick@wg0' );
    like( $j, qr/\ANov 20 07:45:\d\d gw systemd\[1\]: Starting wg-quick\@wg0\.service - WireGuard via wg-quick\(8\) for wg0\.\.\.$/m, 'Starting' );
    like( $j, qr/^Nov 20 07:45:\d\d gw wg-quick\[\d+\]: \[#\] ip link add wg0 type wireguard$/m, 'die Schritte von wg-quick' );
    like( $j, qr/^Nov 20 07:45:\d\d gw systemd\[1\]: Finished wg-quick\@wg0\.service - WireGuard via wg-quick\(8\) for wg0\.\z/m, 'Finished' );
    like( prop( gw => 'wg-quick@wg0', 'ExecMainStartTimestamp' ), qr/\AFri 2026-11-20 07:45:\d\d CET\z/, 'Startzeit von der Uhr' );
    like( sh( gw => 'systemctl status wg-quick@wg0' ), qr/since Fri 2026-11-20 07:45:\d\d CET; \d+s ago/, 'status: seit eben' );
    $state->{gw}{files}{'/etc/wireguard/wg0.conf'} .= "\n[Peer]\nPublicKey = y\nAllowedIP = 10.66.0.10/32\n";
    sh( gw => 'systemctl stop wg-quick@wg0' );
    ( $o, $ok ) = sh( gw => 'systemctl start wg-quick@wg0' );
    ok( !$ok, 'kaputte Datei: scheitert' );
    like( sh( gw => 'journalctl -u wg-quick@wg0' ), qr/^Nov 20 07:45:\d\d gw wg-quick\[\d+\]: Line unrecognized: `AllowedIP=10\.66\.0\.10\/32'$/m, 'Fehler mit Rechnername und Uhr' );
};

done_testing;
