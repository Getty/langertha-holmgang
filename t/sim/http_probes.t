#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone need_parts );

# HTTP- und TCP-Proben auf dem Linux-Simulator.
# Behauptet wird:
# - wget fragt dieselben Quellen wie curl (Anwendungen unter http:, Container,
#   das nginx-Modell): wget -qO- und curl -s geben denselben Rumpf; die Ausgabe
#   ist die von GNU Wget 1.21.3 (Debian bookworm): Connecting-Zeile je nach IP
#   oder Name, ERROR nnn mit Status 8, Netzfehler Status 4, -O DATEI legt die
#   Datei auch beim Fehler (leer) an, Weiterleitungen folgt wget.
# - wget https:// prueft das Zertifikat gegen den Namen der URL (nicht den
#   Host-Kopf) und meldet es wie wget mit GnuTLS (Status 5); mit
#   --no-check-certificate WARNING und weiter; der Host-Kopf waehlt den
#   server-Block.
# - /dev/tcp und nc -z: ein Port, den eine Anwendung unter http: belegt, ist
#   offen; ein Dienst, den ein http:-Eintrag nennt, hat damit seinen Port, und
#   Debians Dienste ohne TCP-Lauscher (dbus, logind, getty, …) machen die
#   Ports nicht unbekannt; ein anderer Dienst ohne Port bleibt eine Luecke.
# - wget/curl zu einem anderen Geraet: nach gelungener Verbindung antwortet,
#   was das Zielgeraet beschreibt; ohne Beschreibung bleibt es eine Luecke.
# - Prometheus /api/v1/alertmanagers aus der laufenden Konfiguration;
#   buildinfo, runtimeinfo, tsdb und /metrics (Zahlen, die der Zustand nicht
#   hat) bleiben Luecken.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $why = need_parts(qw( Http Nginx Pki Monitoring ));
plan skip_all => $why if $why;

my $T     = JSON::MaybeXS::true();
my $STAMP = qr/\d{4}-\d\d-\d\d \d\d:\d\d:\d\d/;

my $start = {
  app1 => {
    type       => 'linux',
    interfaces => { eth0 => { addr => ['10.30.0.10/24'], state => 'UP' } },
    files      => { '/etc/hosts' => "127.0.0.1 localhost\n127.0.1.1 app1\n10.30.0.10 shop.internal\n", '/usr/bin/nc' => { mode => '0755', content => '' } },
    services   => {
      shop   => { active => $T, description => 'Shop' },
      api    => { active => $T, description => 'API' },
      worker => { active => $T, description => 'Queue worker' },
    },
    http => {
      '127.0.0.1:8080' => { service => 'shop', routes => [
        { path => '/health', status => 200, body => qq{{"ok":true}\n}, headers => { 'Content-Type' => 'application/json' } },
        { path => '/boom',   status => 500, body => "err\n" },
        { path => '/old',    status => 301, headers => { Location => 'http://127.0.0.1:8080/health' } },
      ] },
      '0.0.0.0:8081' => { service => 'api', routes => [ { path => '/', status => 200, body => "api v2\n" } ] },
    },
  },
  c1 => {
    type       => 'linux',
    interfaces => { eth0 => { addr => ['10.30.0.20/24'], state => 'UP' } },
    files      => { '/usr/bin/curl' => { mode => '0755', content => '' }, '/etc/hosts' => "10.30.0.10 app1\n" },
  },
};

my $state;
sub fresh { $state = clone($start) }
sub sh {
  my ( $cmd, $host ) = @_;
  my ( $o, $ok, $gap ) = run_command( $state, $host // 'app1', $cmd );
  return wantarray ? ( $o, $ok, $gap ) : $o;
}

# --- wget wie curl: Anwendungen unter http: ------------------------------------
{
  fresh();
  my ( $o, $ok, $gap ) = sh('wget -qO- http://127.0.0.1:8080/health');
  is( $o, '{"ok":true}', 'wget -qO-: Rumpf der Anwendung' );
  ok( $ok && !defined $gap, '... Erfolg, keine Luecke' );
  is( $o, scalar sh('curl -s http://127.0.0.1:8080/health'), '... derselbe wie curl -s' );
  is( scalar sh('wget -qO- http://localhost:8080/health'), '{"ok":true}', 'localhost' );

  $o = sh('wget -O- http://127.0.0.1:8080/health');
  like( $o, qr{\A--$STAMP--  http://127\.0\.0\.1:8080/health\nConnecting to 127\.0\.0\.1:8080\.\.\. connected\.\nHTTP request sent, awaiting response\.\.\. 200 OK\n\{"ok":true\}\z},
    'ohne -q: Ablauf wie GNU Wget' );
  like( scalar sh('wget -O- 127.0.0.1:8080/health'), qr{\A--$STAMP--  http://127\.0\.0\.1:8080/health\n}, 'ohne Schema: http://' );
  like( scalar sh('wget -O- http://shop.internal:8081/'),
    qr{\A--$STAMP--  http://shop\.internal:8081/\nResolving shop\.internal \(shop\.internal\)\.\.\. 10\.30\.0\.10\nConnecting to shop\.internal \(shop\.internal\)\|10\.30\.0\.10\|:8081\.\.\. connected\.\n},
    'ein Name: Resolving und Connecting wie wget' );

  is( scalar sh('wget -qO- http://127.0.0.1:8080/boom; echo "rc=$?"'), 'rc=8', '500 mit -q: still, Status 8' );
  like( scalar sh('wget -O- http://127.0.0.1:8080/boom'),
    qr{HTTP request sent, awaiting response\.\.\. 500 Internal Server Error\n$STAMP ERROR 500: Internal Server Error\.\z}, '500: ERROR wie wget' );
  like( scalar sh('wget -S -O- http://127.0.0.1:8080/health'), qr{awaiting response\.\.\. \n  HTTP/1\.1 200 OK\n  Content-Type: application/json\n}, '-S: Kopfzeilen eingerueckt' );

  ( $o, $ok ) = sh('wget -O /tmp/h.json http://127.0.0.1:8080/health');
  ok( $ok, '-O DATEI: Erfolg' );
  is( do { my $f = $state->{app1}{files}{'/tmp/h.json'}; ref $f ? $f->{content} : $f }, qq{{"ok":true}\n}, '... schreibt den Rumpf in den Zustand' );
  sh('wget -q -O /tmp/b.txt http://127.0.0.1:8080/boom');
  my $b = $state->{app1}{files}{'/tmp/b.txt'};
  ok( defined $b && ( ref $b ? $b->{content} // '' : $b ) eq '', '-O DATEI bei 500: leer angelegt wie wget' );
  sh('cd /root && wget -q http://127.0.0.1:8080/health && wget -q http://127.0.0.1:8080/health');
  ok( $state->{app1}{files}{'/root/health'} && $state->{app1}{files}{'/root/health.1'}, 'ohne -O: Name aus dem Pfad, vorhanden: .1' );

  like( scalar sh('wget -O- http://127.0.0.1:8080/old'),
    qr{awaiting response\.\.\. 301 Moved Permanently\nLocation: http://127\.0\.0\.1:8080/health \[following\]\n--$STAMP--  http://127\.0\.0\.1:8080/health\n.*200 OK\n\{"ok":true\}\z}s,
    'Weiterleitung: wget folgt' );
  like( scalar sh('wget --spider http://127.0.0.1:8080/boom'), qr{\ASpider mode enabled\. Check if remote file exists\.\n.*Remote file does not exist -- broken link!!!\z}s, '--spider: Fehlstatus' );

  sh('systemctl stop shop');
  ( $o, $ok, $gap ) = sh('wget -O- http://127.0.0.1:8080/health');
  ok( !$ok && defined $gap, 'Anwendung gestoppt, ein anderer Dienst ohne Port: Luecke statt "refused"' );
  delete $state->{app1}{services}{worker};
  like( scalar sh('wget -O- http://127.0.0.1:8080/health; echo "rc=$?"'), qr{\A--$STAMP--  http://127\.0\.0\.1:8080/health\nConnecting to 127\.0\.0\.1:8080\.\.\. failed: Connection refused\.\nrc=4\z},
    '... ohne ihn: abgelehnt, Status 4' );
}

# --- /dev/tcp und nc -z ---------------------------------------------------------------
{
  fresh();
  my ( $o, $ok, $gap ) = sh(q{bash -c 'echo > /dev/tcp/127.0.0.1/8080' && echo offen});
  is( $o, 'offen', '/dev/tcp: Port einer Anwendung unter http:, trotz eines Dienstes ohne Port' );
  ( $o, $ok, $gap ) = sh('nc -zv 127.0.0.1 8081');
  like( $o, qr/succeeded!\z/, 'nc -z: ebenso' );
  ( $o, $ok, $gap ) = sh(q{bash -c 'echo > /dev/tcp/127.0.0.1/7777'});
  ok( !$ok && defined $gap, 'freier Port, aber worker ohne Port: Luecke' );

  delete $state->{app1}{services}{worker};
  $state->{app1}{services}{dbus} = { active => $T, exec => '/usr/bin/dbus-daemon --system' };
  $state->{app1}{services}{'getty@tty1'} = { active => $T };
  $state->{app1}{services}{'systemd-logind'} = { active => $T };
  $state->{app1}{services}{cron} = { active => $T, exec => '/usr/sbin/cron -f' };
  ( $o, $ok, $gap ) = sh(q{bash -c 'echo > /dev/tcp/127.0.0.1/7777'});
  is( $o, "bash: connect: Connection refused\nbash: /dev/tcp/127.0.0.1/7777: Connection refused", 'nur Dienste mit bekanntem Port oder ohne Lauscher: abgelehnt' );
  ok( !defined $gap, '... ohne Luecke' );
  is( scalar sh('nc -zv 127.0.0.1 7777'), 'nc: connect to 127.0.0.1 port 7777 (tcp) failed: Connection refused', 'nc -z: ebenso' );
  $state->{app1}{services}{metrics} = { active => $T, exec => '/usr/bin/prometheus-node-exporter --collector.systemd' };
  ok( ( sh(q{bash -c 'echo > /dev/tcp/127.0.0.1/9100'}) )[1], 'exec mit Pfad: Vorgabe-Port des Programms' );
  ok( !defined( ( sh(q{bash -c 'echo > /dev/tcp/127.0.0.1/7777'}) )[2] ), '... und kein unbekannter Port mehr' );
  sh('systemctl stop api');
  ( $o, $ok, $gap ) = sh('nc -zv 127.0.0.1 8081');
  ok( !$ok && !defined $gap, 'gestoppter Dienst der Anwendung: Port zu' );
}

# --- ein anderes Geraet ------------------------------------------------------------------
{
  fresh();
  my ( $o, $ok, $gap ) = sh( 'wget -qO- http://10.30.0.10:8081/', 'c1' );
  is( $o, 'api v2', 'wget zu einem anderen Geraet: Antwort aus dessen Beschreibung' );
  ok( $ok && !defined $gap, '... ohne Luecke' );
  ( $o, $ok, $gap ) = sh( 'curl -s http://app1:8081/', 'c1' );
  is( $o, 'api v2', 'curl ebenso (Name aus /etc/hosts)' );
  ( $o, $ok, $gap ) = sh( 'wget -qO- http://10.30.0.10:8080/health', 'c1' );
  ok( !$ok, 'Anwendung nur auf 127.0.0.1: von aussen nicht erreichbar' );
  ( $o, $ok, $gap ) = sh( 'wget -qO- http://10.30.0.10:9000/', 'c1' );
  ok( !$ok && defined $gap, 'Port ohne Beschreibung, Dienst ohne Port: Luecke' );
  $state->{app1}{nft} = { 'inet filter' => { chains => { input => { type => 'filter', hook => 'input', priority => '0', policy => 'drop',
    rules => [ 'iif lo accept', 'tcp dport 22 accept' ] } } } };
  like( scalar sh( 'wget -O- http://10.30.0.10:8081/', 'c1' ), qr{\A--$STAMP--  http://10\.30\.0\.10:8081/\nConnecting to 10\.30\.0\.10:8081\.\.\. failed: Connection timed out\.\z},
    'Firewall verwirft: timed out wie wget' );
}

# --- https zum eigenen Host: nginx-Modell, Zertifikate -----------------------------------
{
  my $P = \&Langertha::Holmgang::Sim::Linux::Pki::pem;
  my $site = "server {\n    listen 443 ssl;\n    server_name shop.example.com;\n    ssl_certificate /etc/ssl/shop/fullchain.pem;\n    ssl_certificate_key /etc/ssl/shop/privkey.pem;\n    location / { return 200 \"shop\\n\"; }\n}\n"
    . "server {\n    listen 443 ssl;\n    server_name api.example.com;\n    ssl_certificate /etc/ssl/shop/fullchain.pem;\n    ssl_certificate_key /etc/ssl/shop/privkey.pem;\n    location / { return 200 \"api\\n\"; }\n}\n";
  $state = {
    web1 => {
      type       => 'linux',
      interfaces => { eth0 => { addr => ['10.20.0.31/24'] } },
      services   => { nginx => { active => $T } },
      nginx      => {},
      files      => {
        '/etc/hosts' => "127.0.0.1 localhost shop.example.com\n",
        '/etc/nginx/nginx.conf' => "events {}\nhttp {\n    include /etc/nginx/sites-enabled/*;\n}\n",
        '/etc/nginx/sites-enabled/shop' => $site,
        '/etc/ssl/shop/fullchain.pem' => $P->( cert => 'shop' ) . $P->( cert => 'r3' ),
        '/etc/ssl/shop/privkey.pem' => $P->( key => 'k-shop' ),
      },
      pki => {
        now => '2026-10-24T08:00:00Z',
        trusted => ['x1'],
        certs => {
          shop => { subject => 'CN=shop.example.com', sans => [ 'shop.example.com', 'api.example.com' ], issuer => 'r3', key => 'k-shop',
            not_before => '2026-09-01T00:00:00Z', not_after => '2026-11-30T00:00:00Z' },
          r3 => { subject => 'C=US,O=Example Trust,CN=Example R3', issuer => 'x1', ca => $T, key => 'k-r3',
            not_before => '2025-01-01T00:00:00Z', not_after => '2028-01-01T00:00:00Z' },
          x1 => { subject => 'C=US,O=Example Trust,CN=Example Root X1', issuer => 'x1', ca => $T, key => 'k-x1',
            not_before => '2020-01-01T00:00:00Z', not_after => '2035-01-01T00:00:00Z' },
          old => { subject => 'CN=shop.example.com', sans => ['shop.example.com'], issuer => 'r3', key => 'k-shop',
            not_before => '2026-06-01T00:00:00Z', not_after => '2026-08-30T00:00:00Z' },
        },
        keys => { 'k-shop' => {}, 'k-r3' => {}, 'k-x1' => {} },
      },
    },
  };
  my $w = sub { my ( $o, $ok, $gap ) = run_command( $state, 'web1', $_[0] ); return wantarray ? ( $o, $ok, $gap ) : $o };
  my ( $o, $ok, $gap ) = $w->(q{wget -O- --header='Host: shop.example.com' https://127.0.0.1/; echo "rc=$?"});
  like( $o, qr{\A--$STAMP--  https://127\.0\.0\.1/\nConnecting to 127\.0\.0\.1:443\.\.\. connected\.\nThe certificate's owner does not match hostname '127\.0\.0\.1'\nrc=5\z},
    'https auf die IP: Name passt nicht (der Host-Kopf zaehlt nicht), Status 5' );
  ok( !defined $gap, '... keine Luecke' );
  is( $w->(q{wget -qO- --no-check-certificate --header='Host: api.example.com' https://127.0.0.1/}), 'api', '--no-check-certificate: der Host-Kopf waehlt den server-Block' );
  is( $w->(q{wget -qO- --no-check-certificate --header='Host: api.example.com' https://127.0.0.1/}),
    $w->(q{curl -sk -H 'Host: api.example.com' https://127.0.0.1/}), '... wie curl -k' );
  is( $w->('wget -qO- https://shop.example.com/'), 'shop', 'ueber den Namen: Zertifikat gueltig' );
  like( $w->(q{wget -O /dev/null --no-check-certificate https://127.0.0.1/}),
    qr{connected\.\nThe certificate's owner does not match hostname '127\.0\.0\.1'\nHTTP request sent, awaiting response\.\.\. 200 OK\n}, '--no-check-certificate: Meldung, dann weiter' );
  $state->{web1}{files}{'/etc/ssl/shop/fullchain.pem'} = $P->( cert => 'old' ) . $P->( cert => 'r3' );
  $w->('systemctl reload nginx');
  like( $w->('wget -O- https://shop.example.com/'),
    qr{\|127\.0\.0\.1\|:443\.\.\. connected\.\nERROR: The certificate of 'shop\.example\.com' is not trusted\.\nERROR: The certificate of 'shop\.example\.com' has expired\.\nThe certificate has expired\z},
    'abgelaufen: wie wget mit GnuTLS' );
  $state->{web1}{pki}{trusted} = [];
  like( $w->('wget -O- https://shop.example.com/'),
    qr{connected\.\nERROR: The certificate of 'shop\.example\.com' is not trusted\.\nERROR: The certificate of 'shop\.example\.com' doesn't have a known issuer\.\nERROR: The certificate of 'shop\.example\.com' has expired\.\nThe certificate has expired\z},
    '... und unbekannte Wurzel' );
  like( $w->('wget -O- http://127.0.0.1:443/'), qr{400 Bad Request\n$STAMP ERROR 400: Bad Request\.\z}, 'http auf den TLS-Port: nginx antwortet 400' );
}

# --- Prometheus: weitere Endpunkte ---------------------------------------------------------
{
  my $yml = "global:\n  scrape_interval: 15s\nalerting:\n  alertmanagers:\n    - static_configs:\n        - targets: ['localhost:9093', 'am2.internal:9093']\n"
    . "    - scheme: https\n      path_prefix: /am\n      static_configs:\n        - targets: ['am3.internal:443']\n"
    . "scrape_configs:\n  - job_name: prometheus\n    static_configs:\n      - targets: ['localhost:9090']\n";
  $state = { mon => {
    type => 'linux', clock => 'Oct 24 09:12',
    files => { '/etc/prometheus/prometheus.yml' => $yml, '/etc/default/prometheus' => qq{ARGS=""\n} },
    services => { prometheus => { active => $T, exec => 'prometheus', config => [ '/etc/prometheus/prometheus.yml', '/etc/default/prometheus' ],
      config_main => '/etc/prometheus/prometheus.yml', config_check => 'prometheus' } },
  } };
  my $m = sub { my ( $o, $ok, $gap ) = run_command( $state, 'mon', $_[0] ); return wantarray ? ( $o, $ok, $gap ) : $o };
  $m->('systemctl restart prometheus');
  my $j = JSON::MaybeXS->new->decode( scalar $m->('wget -qO- http://localhost:9090/api/v1/alertmanagers') );
  is_deeply( $j, { status => 'success', data => { activeAlertmanagers => [
    { url => 'http://localhost:9093/api/v2/alerts' }, { url => 'http://am2.internal:9093/api/v2/alerts' }, { url => 'https://am3.internal:443/am/api/v2/alerts' } ],
    droppedAlertmanagers => [] } }, '/api/v1/alertmanagers aus alerting.alertmanagers' );
  $state->{mon}{files}{'/etc/prometheus/prometheus.yml'} =~ s/alerting:.*?(?=scrape_configs)//s;
  $m->('systemctl restart prometheus');
  is( scalar $m->('wget -qO- http://localhost:9090/api/v1/alertmanagers'), '{"data":{"activeAlertmanagers":[],"droppedAlertmanagers":[]},"status":"success"}', '... ohne alerting: leer' );
  for my $p ( '/metrics', '/api/v1/status/buildinfo', '/api/v1/status/runtimeinfo', '/api/v1/status/tsdb' ) {
    my ( $o, $ok, $gap ) = $m->("wget -qO- http://localhost:9090$p");
    ok( !$ok && defined $gap, "Prometheus $p: Luecke (Werte, die der Zustand nicht hat)" );
  }
}

done_testing;
