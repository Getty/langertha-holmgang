#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone need_parts );

# wget wie GNU Wget 1.21.3 (Debian bookworm) auf dem Linux-Simulator.
# Behauptet wird:
# - Ohne -O speichert wget unter dem letzten Pfadteil samt Query-String
#   ("query?query=up"); ein Pfad, der auf / endet, heisst index.html, mit
#   Query "index.html?a=b" — ueber Linux::Http wie auf dem alten nginx-Pfad.
# - --spider: zuerst "Spider mode enabled. Check if remote file exists.";
#   ein Fehlstatus "Remote file does not exist -- broken link!!!" (Status 8),
#   text/html "Remote file exists and could contain further links," /
#   "but recursion is disabled -- not retrieving.", anderes "Remote file
#   exists."; keine Datei; -q schweigt.
# - 401: Leerzeile und "Username/Password Authentication Failed.", Status 6.
# - Der Forgejo-Pfad antwortet ebenso (Zeitstempel, Resolving/Connecting,
#   ERROR nnn, Status 4/6/8), nicht in BusyBox-Wortlaut.
# - Eine Adresse aus 127/8 erreicht nur einen Lauscher auf genau dieser
#   Adresse (oder 0.0.0.0): 127.0.0.2 nicht 127.0.0.1 — fuer wget/curl
#   ueber Linux::Http wie fuer nc und /dev/tcp.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $why = need_parts(qw( Http Nginx Git ));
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
sub content { my ( $f, $host ) = @_; my $e = $state->{ $host // 'h' }{files}{$f}; return ref $e ? $e->{content} // '' : $e }

my $base = {
  type       => 'linux',
  interfaces => { eth0 => { addr => ['10.30.0.10/24'], state => 'UP' } },
  files      => {
    '/etc/hosts'  => "127.0.0.1 localhost\n::1 localhost ip6-localhost ip6-loopback\n127.0.1.1 h\n",
    '/usr/bin/nc' => { mode => '0755', content => '' },
  },
};

# --- Dateiname mit Query-String: ueber Linux::Http -------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{services} = { shop => { active => $T } };
  $state->{h}{http} = { '127.0.0.1:8080' => { service => 'shop', routes => [ { path => '/', status => 200, body => "ok\n" } ] } };
  my ( $o, $ok, $gap ) = sh(q{cd /root && wget 'http://127.0.0.1:8080/query?query=up'});
  ok( $ok && !defined $gap, 'Query-String: Erfolg ohne Luecke' );
  is( content('/root/query?query=up'), "ok\n", '... gespeichert als query?query=up' );
  like( $o, qr{Saving to: 'query\?query=up'\n\n'query\?query=up' saved \[3\]\z}, '... und so gemeldet' );
  sh(q{cd /root && wget -q 'http://127.0.0.1:8080/?a=b'});
  is( content('/root/index.html?a=b'), "ok\n", '/?a=b: index.html?a=b' );
  sh(q{cd /root && wget -q 'http://127.0.0.1:8080/dir/?a=b'});
  is( content('/root/index.html?a=b.1'), "ok\n", '/dir/?a=b: index.html?a=b, vorhanden: .1' );
}

# --- alter nginx-Pfad: Dateiname und --spider ------------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{users} = { 'www-data' => { uid => 33, groups => ['www-data'] } };
  $state->{h}{files}{'/srv/www/index.html'} = { mode => '0644', content => "<p>hi</p>\n" };
  $state->{h}{files}{'/srv/www/data.json'}  = { mode => '0644', content => qq{{"a":1}\n} };
  $state->{h}{files}{'/etc/nginx/sites-enabled/site'} = "server {\n    listen 80;\n    root /srv/www;\n}\n";
  $state->{h}{services} = { nginx => { active => $T, exec => 'nginx' } };

  sh(q{cd /root && wget -q 'http://127.0.0.1/?a=b'});
  is( content('/root/index.html?a=b'), "<p>hi</p>\n", 'nginx: /?a=b gespeichert als index.html?a=b' );
  sh(q{cd /root && wget -q 'http://127.0.0.1/data.json?v=2'});
  is( content('/root/data.json?v=2'), qq{{"a":1}\n}, 'nginx: data.json?v=2' );

  my ( $o, $ok, $gap ) = sh('cd /root && wget --spider http://127.0.0.1/index.html; echo "rc=$?"');
  like( $o, qr{\ASpider mode enabled\. Check if remote file exists\.\n--$STAMP--  http://127\.0\.0\.1/index\.html\nConnecting to 127\.0\.0\.1:80\.\.\. connected\.\nHTTP request sent, awaiting response\.\.\. 200 OK\nRemote file exists and could contain further links,\nbut recursion is disabled -- not retrieving\.\nrc=0\z},
    '--spider auf HTML: wie GNU Wget' );
  ok( !defined $gap, '... ohne Luecke' );
  ok( !defined content('/root/index.html'), '... ohne Datei' );
  like( scalar sh('wget --spider http://127.0.0.1/data.json; echo "rc=$?"'), qr{awaiting response\.\.\. 200 OK\nRemote file exists\.\nrc=0\z}, '--spider auf JSON: Remote file exists.' );
  ( $o, $ok, $gap ) = sh('wget --spider http://127.0.0.1/fehlt.html; echo "rc=$?"');
  like( $o, qr{\ASpider mode enabled\. Check if remote file exists\.\n--$STAMP--  http://127\.0\.0\.1/fehlt\.html\nConnecting to 127\.0\.0\.1:80\.\.\. connected\.\nHTTP request sent, awaiting response\.\.\. 404 Not Found\nRemote file does not exist -- broken link!!!\nrc=8\z},
    '--spider auf 404: broken link, Status 8' );
  unlike( $o, qr/ERROR/, '... ohne ERROR-Zeile' );
  is( scalar sh('wget -q --spider http://127.0.0.1/fehlt.html; echo "rc=$?"'), 'rc=8', '-q --spider: still, Status 8' );
  like( scalar sh('wget -S --spider http://127.0.0.1/fehlt.html'), qr{awaiting response\.\.\. \n  HTTP/1\.1 404 Not Found\n  Server: nginx/1\.22\.1\n.*\nRemote file does not exist -- broken link!!!\z}s, '-S --spider: Kopfzeilen, dann broken link' );
  sh('systemctl stop nginx');
  like( scalar sh('wget --spider http://127.0.0.1/index.html; echo "rc=$?"'),
    qr{\ASpider mode enabled\. Check if remote file exists\.\n--$STAMP--  http://127\.0\.0\.1/index\.html\nConnecting to 127\.0\.0\.1:80\.\.\. failed: Connection refused\.\nrc=4\z}, '--spider, nginx gestoppt: Status 4' );
}

# --- Linux::Http: --spider auf HTML und 401 ---------------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{services} = { shop => { active => $T } };
  $state->{h}{http} = { '127.0.0.1:8080' => { service => 'shop', routes => [
    { path => '/page', status => 200, body => "<p>x</p>\n", headers => { 'Content-Type' => 'text/html; charset=utf-8' } },
    { path => '/data', status => 200, body => "x\n" },
    { path => '/priv', status => 401, body => "no\n" },
  ] } };
  like( scalar sh('wget --spider http://127.0.0.1:8080/page'), qr{200 OK\nRemote file exists and could contain further links,\nbut recursion is disabled -- not retrieving\.\z}, 'Http: --spider auf text/html' );
  like( scalar sh('wget --spider http://127.0.0.1:8080/data'), qr{200 OK\nRemote file exists\.\z}, 'Http: --spider ohne Typ' );
  like( scalar sh('wget -O- http://127.0.0.1:8080/priv; echo "rc=$?"'),
    qr{\A--$STAMP--  http://127\.0\.0\.1:8080/priv\nConnecting to 127\.0\.0\.1:8080\.\.\. connected\.\nHTTP request sent, awaiting response\.\.\. 401 Unauthorized\n\nUsername/Password Authentication Failed\.\nrc=6\z},
    'Http: 401 wie GNU Wget, Status 6' );
  is( scalar sh('wget -q -O- http://127.0.0.1:8080/priv; echo "rc=$?"'), 'rc=6', '401 mit -q: still, Status 6' );
}

# --- 127/8: nur die eigene Adresse ------------------------------------------------------
{
  $state = { h => clone($base) };
  $state->{h}{services} = { shop => { active => $T } };
  $state->{h}{http} = {
    '127.0.0.1:8080' => { service => 'shop', routes => [ { path => '/', status => 200, body => "shop\n" } ] },
    '127.0.0.2:9000' => { routes => [ { path => '/', status => 200, body => "zwei\n" } ] },
  };
  is( scalar sh('wget -qO- http://127.0.0.1:8080/'), 'shop', '127.0.0.1:8080 erreicht den Lauscher auf 127.0.0.1' );
  my ( $o, $ok, $gap ) = sh('wget -O- http://127.0.0.2:8080/; echo "rc=$?"');
  like( $o, qr{\A--$STAMP--  http://127\.0\.0\.2:8080/\nConnecting to 127\.0\.0\.2:8080\.\.\. failed: Connection refused\.\nrc=4\z}, 'wget 127.0.0.2:8080: abgelehnt' );
  ok( !defined $gap, '... ohne Luecke' );
  like( scalar sh('curl http://127.0.0.2:8080/'), qr/\Acurl: \(7\) Failed to connect to 127\.0\.0\.2 port 8080 /, 'curl 127.0.0.2:8080: abgelehnt (7)' );
  is( scalar sh('nc -zv 127.0.0.2 8080'), 'nc: connect to 127.0.0.2 port 8080 (tcp) failed: Connection refused', 'nc 127.0.0.2 8080: abgelehnt' );
  is( scalar sh('wget -qO- http://127.0.0.2:9000/'), 'zwei', '127.0.0.2:9000 erreicht den Lauscher auf 127.0.0.2' );
  like( scalar sh('nc -zv 127.0.0.2 9000'), qr/succeeded!\z/, 'nc 127.0.0.2 9000: offen' );
  like( scalar sh('curl http://127.0.0.1:9000/'), qr/\Acurl: \(7\) Failed to connect to 127\.0\.0\.1 port 9000 /, 'curl 127.0.0.1:9000: abgelehnt' );
  is( scalar sh('nc -zv 127.0.0.1 9000'), 'nc: connect to 127.0.0.1 port 9000 (tcp) failed: Connection refused', 'nc 127.0.0.1 9000: abgelehnt' );
}

# --- Forgejo: GNU Wget, nicht BusyBox ---------------------------------------------------
{
  $state = {
    dev1 => { type => 'linux', hostname => 'dev1', interfaces => { eth0 => { addr => ['10.40.0.20/24'], state => 'UP' } },
      files => { '/etc/hosts' => "127.0.0.1 localhost\n::1 localhost ip6-localhost ip6-loopback\n10.40.0.10 git.example.com\n" } },
    git1 => { type => 'linux', hostname => 'git1', interfaces => { eth0 => { addr => ['10.40.0.10/24'], state => 'UP' } },
      files => { '/etc/hosts' => "127.0.0.1 localhost\n::1 localhost ip6-localhost ip6-loopback\n127.0.1.1 git1\n" },
      services => { forgejo => { active => $T } },
      forgejo => { root_url => 'https://git.example.com/', repos => { 'shop/shop' => { refs => { heads => {}, tags => {} }, commits => {} } } } },
  };
  my $head = qr{--$STAMP--  https://git\.example\.com/api/v1/version\nResolving git\.example\.com \(git\.example\.com\)\.\.\. 10\.40\.0\.10\nConnecting to git\.example\.com \(git\.example\.com\)\|10\.40\.0\.10\|:443\.\.\. connected\.\n};
  my ( $o, $ok, $gap ) = sh( 'wget -O- https://git.example.com/api/v1/version; echo "rc=$?"', 'dev1' );
  like( $o, qr{\A${head}HTTP request sent, awaiting response\.\.\. 200 OK\n\{"version":"[^"]+"\}\nrc=0\z}, 'Forgejo: 200 wie GNU Wget' );
  ok( !defined $gap, '... ohne Luecke' );
  is( scalar sh( 'wget -qO- https://git.example.com/api/v1/version', 'dev1' ), '{"version":"9.0.3+gitea-1.22.0"}', '-qO-: nur der Rumpf' );
  like( scalar sh( 'wget -S -O- https://git.example.com/api/v1/version', 'dev1' ),
    qr{awaiting response\.\.\. \n  HTTP/1\.1 200 OK\n  Content-Type: application/json;charset=utf-8\n\{"version"}, '-S: Kopfzeilen nach "awaiting response"' );
  like( scalar sh( 'cd /root && wget https://git.example.com/api/v1/version', 'dev1' ), qr{200 OK\nSaving to: 'version'\n\n'version' saved \[\d+\]\z}, 'ohne -O: Name aus dem Pfad' );

  ( $o, $ok ) = sh( 'wget -O- https://git.example.com/api/v1/repos/shop/nope; echo "rc=$?"', 'dev1' );
  like( $o, qr{awaiting response\.\.\. 404 Not Found\n$STAMP ERROR 404: Not Found\.\nrc=8\z}, '404: ERROR wie GNU Wget, Status 8' );
  unlike( $o, qr/server returned error/, '... nicht BusyBox' );

  ( $o, $ok ) = sh( 'wget https://git1.lan/; echo "rc=$?"', 'dev1' );
  like( $o, qr{\A--$STAMP--  https://git1\.lan/\nResolving git1\.lan \(git1\.lan\)\.\.\. failed: Name or service not known\.\nwget: unable to resolve host address 'git1\.lan'\nrc=4\z},
    'unbekannter Name: drei Zeilen, Status 4' );
  is( scalar sh( 'wget -q https://git1.lan/; echo "rc=$?"', 'dev1' ), 'rc=4', '... -q: still' );

  ( $o, $ok ) = sh( 'wget http://10.40.0.10:3000/; echo "rc=$?"', 'dev1' );
  like( $o, qr{\A--$STAMP--  http://10\.40\.0\.10:3000/\nConnecting to 10\.40\.0\.10:3000\.\.\. failed: Connection refused\.\nrc=4\z}, 'Forgejo nur auf 127.0.0.1: abgelehnt wie GNU Wget, Status 4' );
  unlike( $o, qr/can't connect to remote host/, '... nicht BusyBox' );

  like( scalar sh( 'wget -O- http://127.0.0.1:3000/api/v1/version; echo "rc=$?"', 'git1' ),
    qr{\A--$STAMP--  http://127\.0\.0\.1:3000/api/v1/version\nConnecting to 127\.0\.0\.1:3000\.\.\. connected\.\nHTTP request sent, awaiting response\.\.\. 200 OK\n\{"version"[^\n]*\}\nrc=0\z}, 'auf dem Server: 127.0.0.1:3000' );
}

done_testing;
