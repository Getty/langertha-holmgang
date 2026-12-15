#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone need_parts );

# Lauscher und wget-Ausgabe auf dem Linux-Simulator.
# Behauptet wird:
# - ss -tln zeigt die Anwendungen unter http:, solange ihr Dienst laeuft (wie
#   /dev/tcp und nc sie schon als lauschend sehen), mit dem Programm des Dienstes.
# - Aktive .socket-Units lauschen auf den TCP-Adressen ihrer ListenStream=
#   (Prozess systemd, PID 1; nur ein Port = alle Adressen); Pfade sind
#   Unix-Sockets. Debians Socket-Units, die nur Unix-Sockets haben (dbus,
#   journald, …), machen die Ports nicht unbekannt; eine andere Socket-Unit
#   ohne Unit-Datei bleibt eine Luecke.
# - systemd-resolved lauscht auf 127.0.0.53:53 und 127.0.0.54:53, nicht auf
#   127.0.0.1:53 und nicht auf der Adresse der Schnittstelle.
# - wget wie GNU Wget 1.21.3 (Debian bookworm): ein unbekannter Name mit
#   Zeitstempel, "Resolving … failed: Name or service not known." und
#   "wget: unable to resolve host address", Status 4; die URL der
#   Zeitstempel-Zeile ohne :80 und mit /; -O DATEI bleibt bei jedem Scheitern
#   leer zurueck; ohne -O bekommt eine vorhandene Datei .1.
# - Prometheus/Alertmanager ueber wget: abgelehnt mit Zeitstempel,
#   Connecting-Zeilen und Status 4; -q schweigt auch bei ERROR (Status 8);
#   ohne -q der Ablauf wie GNU Wget.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $why = need_parts(qw( Http Nginx Monitoring ));
plan skip_all => $why if $why;

my $T     = JSON::MaybeXS::true();
my $F     = JSON::MaybeXS::false();
my $STAMP = qr/\d{4}-\d\d-\d\d \d\d:\d\d:\d\d/;
my $state;

sub sh {
  my ( $cmd, $host ) = @_;
  my ( $o, $ok, $gap ) = run_command( $state, $host // 'h', $cmd );
  return wantarray ? ( $o, $ok, $gap ) : $o;
}
sub content { my ($f) = @_; my $e = $state->{h}{files}{$f}; return ref $e ? $e->{content} // '' : $e }

my $base = {
  type       => 'linux',
  interfaces => { eth0 => { addr => ['10.30.0.10/24'], state => 'UP' } },
  files      => {
    '/etc/hosts'  => "127.0.0.1 localhost\n::1 localhost ip6-localhost ip6-loopback\n127.0.1.1 h\n",
    '/usr/bin/nc' => { mode => '0755', content => '' },
  },
};

# --- ss: Anwendungen unter http: ----------------------------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{services} = {
    shop => { active => $T, exec => '/usr/bin/shop-server --port 8080' },
    api  => { active => $T },
  };
  $state->{h}{http} = {
    '127.0.0.1:8080' => { service => 'shop', routes => [ { path => '/', status => 200, body => "shop\n" } ] },
    '0.0.0.0:8081'   => { service => 'api',  routes => [ { path => '/', status => 200, body => "api\n" } ] },
    '8082'           => { routes => [ { path => '/', status => 200, body => "frei\n" } ] },
  };
  my ( $o, $ok, $gap ) = sh('ss -tln');
  like( $o, qr/^tcp\s+LISTEN\s.*\s127\.0\.0\.1:8080\s/m, 'ss -tln: Anwendung auf 127.0.0.1:8080' );
  like( $o, qr/^tcp\s+LISTEN\s.*\s0\.0\.0\.0:8081\s/m, '... auf 0.0.0.0:8081' );
  like( $o, qr/^tcp\s+LISTEN\s.*\s0\.0\.0\.0:8082\s/m, '... nur ein Port: alle Adressen' );
  ok( $ok && !defined $gap, '... Erfolg, keine Luecke' );
  like( scalar sh('ss -tlnp'), qr/127\.0\.0\.1:8080\s.*users:\(\("shop-server",pid=\d+,fd=\d+\)\)/, 'ss -tlnp: Programm des Dienstes' );
  sh('systemctl stop shop');
  unlike( scalar sh('ss -tln'), qr/:8080\s/, 'Dienst gestoppt: kein Lauscher mehr' );
  like( scalar sh('nc -zv 127.0.0.1 8081'), qr/succeeded!\z/, 'nc sieht dieselben Lauscher' );
}

# --- aktive .socket-Units ----------------------------------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{files}{'/lib/systemd/system/app.socket'} = "[Unit]\nDescription=App socket\n\n[Socket]\nListenStream=127.0.0.1:9000\nListenStream=/run/app.sock\n\n[Install]\nWantedBy=sockets.target\n";
  $state->{h}{files}{'/lib/systemd/system/web.socket'} = "[Socket]\nListenStream=8443\n";
  $state->{h}{services} = {
    'app.socket'  => { active => $T },
    'web.socket'  => { active => $T },
    'off.socket'  => { active => $F },
    'dbus.socket' => { active => $T },
    'systemd-journald.socket' => { active => $T },
  };
  my ( $o, $ok, $gap ) = sh('nc -zv 127.0.0.1 9000');
  like( $o, qr/succeeded!\z/, 'ListenStream=127.0.0.1:9000: offen' );
  ok( $ok && !defined $gap, '... ohne Luecke' );
  ( $o, $ok, $gap ) = sh('nc -zv 10.30.0.10 9000');
  like( $o, qr/failed: Connection refused\z/, '... nur auf 127.0.0.1' );
  ok( !defined $gap, '... ohne Luecke' );
  like( scalar sh('nc -zv 10.30.0.10 8443'), qr/succeeded!\z/, 'ListenStream=8443: alle Adressen' );
  ( $o, $ok, $gap ) = sh('nc -zv 127.0.0.1 7777');
  like( $o, qr/failed: Connection refused\z/, 'Unix-Socket und Debians Unix-Socket-Units: Port frei' );
  ok( !defined $gap, '... ohne Luecke' );
  $o = sh('ss -tlnp');
  like( $o, qr/\s127\.0\.0\.1:9000\s.*users:\(\("systemd",pid=1,fd=\d+\)\)/, 'ss: systemd lauscht fuer die Socket-Unit' );
  like( $o, qr/\s\*:8443\s+\*:\*\s/, '... ein Port: *:PORT' );
  $state->{h}{services}{'odd.socket'} = { active => $T };
  ( $o, $ok, $gap ) = sh('nc -zv 127.0.0.1 7777');
  ok( defined $gap, 'Socket-Unit ohne Unit-Datei: Luecke' );
}

# --- systemd-resolved -------------------------------------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{services} = { 'systemd-resolved' => { active => $T, exec => '/lib/systemd/systemd-resolved' } };
  for my $a ( '127.0.0.53', '127.0.0.54' ) {
    my ( $o, $ok, $gap ) = sh("nc -zv $a 53");
    like( $o, qr/succeeded!\z/, "resolved lauscht auf $a:53" );
  }
  for my $a ( '127.0.0.1', '10.30.0.10' ) {
    my ( $o, $ok, $gap ) = sh("nc -zv $a 53");
    is( $o, "nc: connect to $a port 53 (tcp) failed: Connection refused", "... nicht auf $a:53" );
    ok( !defined $gap, '... ohne Luecke' );
  }
}

# --- wget: unbekannter Name --------------------------------------------------------------
{
  $state = { h => clone($base) };
  my ( $o, $ok, $gap ) = sh('wget http://nohost.invalid/; echo "rc=$?"');
  like( $o, qr{\A--$STAMP--  http://nohost\.invalid/\nResolving nohost\.invalid \(nohost\.invalid\)\.\.\. failed: Name or service not known\.\nwget: unable to resolve host address 'nohost\.invalid'\nrc=4\z},
    'unbekannter Name: Zeitstempel, Resolving, Meldung, Status 4' );
  ok( !defined $gap, '... ohne Luecke' );
  like( scalar sh('wget -O- nohost.invalid:8080'), qr{\A--$STAMP--  http://nohost\.invalid:8080/\n}, 'URL ohne Schema und Pfad: wie wget sie schreibt' );
  is( scalar sh('wget -q http://nohost.invalid/; echo "rc=$?"'), 'rc=4', '-q: still, Status 4' );
  sh('wget -q -O /tmp/n.html http://nohost.invalid/');
  is( content('/tmp/n.html'), '', '-O DATEI: leer zurueckgelassen' );
}

# --- wget: nginx liefert statische Dateien (ohne nginx-Modell) -------------------------
{
  $state = { h => clone($base) };
  $state->{h}{users} = { 'www-data' => { uid => 33, groups => ['www-data'] } };
  $state->{h}{files}{'/srv/www/index.html'} = { mode => '0644', content => "<p>hi</p>\n" };
  $state->{h}{files}{'/etc/nginx/sites-enabled/site'} = "server {\n    listen 80;\n    root /srv/www;\n}\n";
  $state->{h}{services} = { nginx => { active => $T, exec => 'nginx' } };
  sh('cd /root && wget -q http://127.0.0.1/index.html && wget -q http://127.0.0.1/index.html');
  is( content('/root/index.html'), "<p>hi</p>\n", 'ohne -O: Name aus dem Pfad' );
  is( content('/root/index.html.1'), "<p>hi</p>\n", '... vorhanden: .1 statt ueberschreiben' );
  like( scalar sh('wget -O- http://127.0.0.1:80/index.html'), qr{\A--$STAMP--  http://127\.0\.0\.1/index\.html\nConnecting to 127\.0\.0\.1:80\.\.\. connected\.\n}, ':80 steht nicht in der URL' );
  is( scalar sh('wget -q -O /tmp/404.html http://127.0.0.1/fehlt.html; echo "rc=$?"'), 'rc=8', '404: Status 8' );
  is( content('/tmp/404.html'), '', '... -O DATEI leer zurueckgelassen' );
  sh('systemctl stop nginx');
  is( scalar sh('wget -q -O /tmp/down.html http://127.0.0.1/; echo "rc=$?"'), 'rc=4', 'nginx gestoppt: Status 4' );
  is( content('/tmp/down.html'), '', '... -O DATEI leer zurueckgelassen' );
}

# --- wget: Prometheus ---------------------------------------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{services} = { prometheus => { active => $F, exec => 'prometheus', config_check => 'prometheus' } };
  my ( $o, $ok, $gap ) = sh('wget -O- http://localhost:9090/-/healthy; echo "rc=$?"');
  like( $o, qr{\A--$STAMP--  http://localhost:9090/-/healthy\nResolving localhost \(localhost\)\.\.\. ::1, 127\.0\.0\.1\nConnecting to localhost \(localhost\)\|::1\|:9090\.\.\. failed: Connection refused\.\nConnecting to localhost \(localhost\)\|127\.0\.0\.1\|:9090\.\.\. failed: Connection refused\.\nrc=4\z},
    'gestoppt: abgelehnt wie GNU Wget, Status 4' );
  ok( !defined $gap, '... ohne Luecke' );
  like( scalar sh('wget -O- http://127.0.0.1:9093/api/v2/status'), qr{\A--$STAMP--  http://127\.0\.0\.1:9093/api/v2/status\nConnecting to 127\.0\.0\.1:9093\.\.\. failed: Connection refused\.\z},
    'Alertmanager ohne Dienst: ebenso' );
  is( scalar sh('wget -qO- http://127.0.0.1:9090/-/healthy; echo "rc=$?"'), 'rc=4', '-q: still, Status 4' );
  sh('wget -q -O /tmp/p.txt http://127.0.0.1:9090/-/healthy');
  is( content('/tmp/p.txt'), '', '-O DATEI: leer zurueckgelassen' );

  $state->{h}{services}{prometheus}{active} = $T;
  like( scalar sh('wget -O- http://127.0.0.1:9090/-/healthy'),
    qr{\A--$STAMP--  http://127\.0\.0\.1:9090/-/healthy\nConnecting to 127\.0\.0\.1:9090\.\.\. connected\.\nHTTP request sent, awaiting response\.\.\. 200 OK\nPrometheus Server is Healthy\.\z},
    'laufend: Ablauf wie GNU Wget' );
  is( scalar sh('wget -qO- --post-data= http://127.0.0.1:9090/-/reload; echo "rc=$?"'), 'rc=8', '403 mit -q: still, Status 8' );
  like( scalar sh('wget -O- --post-data= http://127.0.0.1:9090/-/reload'), qr{awaiting response\.\.\. 403 Forbidden\n$STAMP ERROR 403: Forbidden\.\z}, '403 ohne -q: ERROR wie wget' );
}

done_testing;
