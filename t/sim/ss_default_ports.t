#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone );

# ss -tlnp zeigt laufende Dienste, die nur ueber ihren Vorgabeport lauschen (ohne listen
# im Zustand), so wie nc und /dev/tcp sie schon als lauschend sehen.
# Behauptet wird (Debian bookworm, ss aus iproute2 6.1, in Wegwerf-Containern geprueft):
# - prometheus: *:9090, Rueckstau 4096, fd 3.
# - prometheus-node-exporter / node_exporter: *:9100, Rueckstau 4096, fd 3; der
#   Prozessname ist auf 15 Zeichen gekuerzt (prometheus-node).
# - alertmanager: *:9093 (fd 8) und der Cluster-Port *:9094 (fd 3), Rueckstau 4096;
#   9094 ist damit auch fuer nc offen.
# - dnsmasq: 0.0.0.0:53 (fd 5) und [::]:53 (fd 7), Rueckstau 32.
# - sshd als Unit sshd: wie ssh 0.0.0.0:22 und [::]:22, Rueckstau 128.
# - systemd-resolved: Stub 127.0.0.53%lo:53 (fd 16) und 127.0.0.54:53 (fd 18), dazu
#   LLMNR 0.0.0.0:5355 (fd 10) und [::]:5355 (fd 12) — LLMNR ist ab Werk an (resolved.conf
#   nur #LLMNR=yes); Prozessname systemd-resolve; 5355 ist fuer nc offen, der Stub trotz
#   %lo weiter erreichbar.
# - Ein Dienst mit Argumenten in exec bekommt keine Zeile (die Adresse kann dort eine
#   andere sein); ein gestoppter Dienst auch nicht.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();
my $F = JSON::MaybeXS::false();
my $state;

sub sh {
  my ( $cmd, $host ) = @_;
  my ( $o, $ok, $gap ) = run_command( $state, $host // 'h', $cmd );
  return wantarray ? ( $o, $ok, $gap ) : $o;
}

my $base = {
  type       => 'linux',
  interfaces => { eth0 => { addr => ['10.30.0.10/24'], state => 'UP' } },
  files      => { '/usr/bin/nc' => { mode => '0755', content => '' } },
};

sub line {
  my ( $a, $peer, $q, $comm, $fd ) = @_;
  return qr/^tcp\s+LISTEN\s+0\s+\Q$q\E\s+\Q$a\E\s+\Q$peer\E\s+users:\(\("\Q$comm\E",pid=\d+,fd=$fd\)\)$/m;
}

sub with { my (%svc) = @_; $state = { h => clone($base) }; $state->{h}{services} = \%svc; return scalar sh('ss -tlnp') }

{
  my $o = with( prometheus => { active => $T, exec => '/usr/bin/prometheus' } );
  like( $o, line( '*:9090', '*:*', 4096, 'prometheus', 3 ), 'prometheus: *:9090' );
}
{
  my $o = with( 'prometheus-node-exporter' => { active => $T, exec => '/usr/bin/prometheus-node-exporter' } );
  like( $o, line( '*:9100', '*:*', 4096, 'prometheus-node', 3 ), 'prometheus-node-exporter: *:9100, Name gekuerzt' );
  $o = with( node_exporter => { active => $T, exec => '/usr/local/bin/node_exporter' } );
  like( $o, line( '*:9100', '*:*', 4096, 'node_exporter', 3 ), 'node_exporter: *:9100' );
}
{
  my $o = with( alertmanager => { active => $T, exec => '/usr/bin/alertmanager' } );
  like( $o, line( '*:9093', '*:*', 4096, 'alertmanager', 8 ), 'alertmanager: *:9093' );
  like( $o, line( '*:9094', '*:*', 4096, 'alertmanager', 3 ), '... und der Cluster-Port *:9094' );
  is( scalar sh('nc -zv 127.0.0.1 9094'), 'Connection to 127.0.0.1 9094 port [tcp/*] succeeded!', '... 9094 fuer nc offen' );
  is( scalar sh('nc -zv 127.0.0.1 9093'), 'Connection to 127.0.0.1 9093 port [tcp/*] succeeded!', '... 9093 weiter offen' );
}
{
  my $o = with( dnsmasq => { active => $T, exec => '/usr/sbin/dnsmasq' } );
  like( $o, line( '0.0.0.0:53', '0.0.0.0:*', 32, 'dnsmasq', 5 ), 'dnsmasq: 0.0.0.0:53' );
  like( $o, line( '[::]:53',    '[::]:*',    32, 'dnsmasq', 7 ), '... und [::]:53' );
  is( scalar( () = $o =~ /:53\s/g ), 2, '... genau zwei Zeilen' );
}
{
  my $o = with( sshd => { active => $T, exec => '/usr/sbin/sshd' } );
  like( $o, line( '0.0.0.0:22', '0.0.0.0:*', 128, 'sshd', 3 ), 'sshd als Unit sshd: 0.0.0.0:22' );
  like( $o, line( '[::]:22',    '[::]:*',    128, 'sshd', 4 ), '... und [::]:22' );
}
{
  my $o = with( 'systemd-resolved' => { active => $T, exec => '/lib/systemd/systemd-resolved' } );
  like( $o, line( '127.0.0.53%lo:53', '0.0.0.0:*', 4096, 'systemd-resolve', 16 ), 'systemd-resolved: Stub 127.0.0.53%lo:53' );
  like( $o, line( '127.0.0.54:53',    '0.0.0.0:*', 4096, 'systemd-resolve', 18 ), '... 127.0.0.54:53' );
  like( $o, line( '0.0.0.0:5355',     '0.0.0.0:*', 4096, 'systemd-resolve', 10 ), '... LLMNR 0.0.0.0:5355' );
  like( $o, line( '[::]:5355',        '[::]:*',    4096, 'systemd-resolve', 12 ), '... LLMNR [::]:5355' );
  is( scalar sh('nc -zv 127.0.0.53 53'), 'Connection to 127.0.0.53 53 port [tcp/domain] succeeded!', '... Stub fuer nc offen' );
  is( scalar sh('nc -zv 10.30.0.10 5355'), 'Connection to 10.30.0.10 5355 port [tcp/*] succeeded!', '... 5355 auf allen Adressen offen' );
  is( scalar sh('nc -zv 127.0.0.1 53'), 'nc: connect to 127.0.0.1 port 53 (tcp) failed: Connection refused', '... 127.0.0.1:53 weiter zu' );
}
{
  my $o = with( prometheus => { active => $T, exec => '/usr/bin/prometheus --web.listen-address=127.0.0.1:9090' } );
  unlike( $o, qr/:9090\s/, 'exec mit Argumenten: keine geratene Zeile' );
  $o = with( prometheus => { active => $F, exec => '/usr/bin/prometheus' } );
  unlike( $o, qr/:9090\s/, 'gestoppter Dienst: keine Zeile' );
}

done_testing;
