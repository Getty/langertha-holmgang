#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Holmgang::TestSim qw( run_command clone );
use JSON::MaybeXS ();

# kubectl get, wie kubectl v1.30 antwortet (Printer aus get.go und tableprinter.go).
# Behauptet wird:
# - -o name druckt je Objekt kind.group/name (core ohne Gruppe), fuer jede Art,
#   ueber mehrere Arten und Namen; fehlende Namen danach (Exit 1).
# - get KIND/a KIND/b als Tabelle prueft jedes Argument; was fehlt, steht als
#   NotFound hinter der Tabelle (Exit 1); Art/Name gemischt mit Art ist der
#   Fehler des Builders.
# - Tabellen ueber mehrere Namen oder Arten sind je Art ein Block, spaltenbuendig,
#   mit eigenem Kopf und einer Leerzeile dazwischen; der Name traegt die Art nur,
#   wenn die gefundenen Objekte mehrere Arten haben (auch unter -A); eine leere
#   Art druckt nichts.
# - get nodes -o wide ist die breite Tabelle aus dem Zustand (EXTERNAL-IP ohne
#   Wert <none>); fehlt ein anderer Wert, ist es eine Luecke.
# - get events NAME zeigt nur dieses Ereignis; ein fehlendes ist NotFound.
# - der wirksame Namespace ist der des aktuellen Kontexts, sonst default_namespace.
# - eine List unter -o json|yaml traegt metadata.resourceVersion "" (printGeneric).

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T  = JSON::MaybeXS::true();
my $F  = JSON::MaybeXS::false();
my $JD = JSON::MaybeXS->new;

sub dep {
    my ( $name, $image ) = @_;
    return { replicas => 1, generation => 1, selector => { app => $name },
        template => { labels => { app => $name }, containers => [ { name => $name, image => $image, ports => [8080], listens => [8080] } ] } };
}

my $start = {
    admin1 => {
        type => 'linux',
        files => {},
        kubernetes => {
            context => 'prod', default_namespace => 'shop',
            registry => [ 'registry.example.com/api:1', 'registry.example.com/web:9' ],
            nodes => {
                n1 => { ready => $T, internal_ip => '10.0.0.11', os_image => 'Ubuntu 24.04.1 LTS', kernel_version => '6.8.0-45-generic', container_runtime => 'containerd://1.7.20-k3s1' },
                n2 => { ready => $T, roles => 'control-plane,master', internal_ip => '10.0.0.12', external_ip => '203.0.113.7', os_image => 'Ubuntu 24.04.1 LTS',
                    kernel_version => '6.8.0-45-generic', container_runtime => 'containerd://1.7.20-k3s1' },
            },
            storageclasses => { 'local-path' => { provisioner => 'rancher.io/local-path', default => $T } },
            namespaces => {
                shop => {
                    deployments => { api => dep( 'api', 'registry.example.com/api:1' ), 'frontend-web' => dep( 'frontend-web', 'registry.example.com/web:9' ) },
                    services => { api => { selector => { app => 'api' }, ports => [ { port => 80, target => 8080 } ] } },
                },
                staging => { deployments => { web => dep( 'web', 'registry.example.com/web:9' ) } },
                ops => { deployments => { bad => dep( 'bad', 'registry.example.com/bad:0' ), worse => dep( 'worse', 'registry.example.com/worse:0' ) } },
                empty => {},
            },
        },
    },
};

my $state;
sub fresh { $state = clone($start) }
sub k { my ($cmd) = @_; my @r = run_command( $state, 'admin1', $cmd ); return wantarray ? @r : $r[0] }

# Spalten wie der tabwriter von kubectl: Breite der laengsten Zelle plus 3, die
# letzte Spalte ohne Fuellung
sub table {
    my (@rows) = @_;
    my @w;
    for my $r (@rows) { for ( 0 .. $#$r - 1 ) { my $l = length( $r->[$_] ) + 3; $w[$_] = $l if !defined $w[$_] || $l > $w[$_] } }
    return join "\n", map { my $r = $_; join( '', map { sprintf( "%-$w[$_]s", $r->[$_] ) } 0 .. $#$r - 1 ) . $r->[-1] } @rows;
}

my @DEP_HEAD = qw( NAME READY UP-TO-DATE AVAILABLE AGE );

subtest '-o name: kind.group/name' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get deploy -o name');
    ok( $ok && !$gap, 'get deploy -o name: nachgebildet' ) or diag $o;
    is( $o, "deployment.apps/api\ndeployment.apps/frontend-web", '... deployment.apps/NAME je Zeile' );
    is( k('kubectl get svc -o name'), 'service/api', 'service/NAME' );
    is( k('kubectl get ns -o name'), "namespace/empty\nnamespace/ops\nnamespace/shop\nnamespace/staging", 'namespace/NAME' );
    is( k('kubectl get nodes -o name'), "node/n1\nnode/n2", 'node/NAME' );
    is( k('kubectl get sc -o name'), 'storageclass.storage.k8s.io/local-path', 'storageclass.storage.k8s.io/NAME' );
    is( k('kubectl get deploy api -o name'), 'deployment.apps/api', 'ein Name' );
    is( k('kubectl get deploy/api -o name'), 'deployment.apps/api', 'Art/Name' );
    is( k('kubectl get deploy,svc -o name'), "deployment.apps/api\ndeployment.apps/frontend-web\nservice/api", 'mehrere Arten' );
    is( k('kubectl get deploy -A -o name'), join( "\n", map {"deployment.apps/$_"} qw( bad worse api frontend-web web ) ), '-A: alle Namespaces' );
    like( k('kubectl get pods -o name'), qr{\Apod/api-\S+\npod/frontend-web-\S+\z}, 'pods wie bisher' );
    ( $o, $ok ) = k('kubectl get deploy api nope -o name');
    ok( !$ok, 'ein Name fehlt: Exit 1' );
    is( $o, qq{deployment.apps/api\nError from server (NotFound): deployments.apps "nope" not found}, '... die gefundenen, dann der Fehler' );
    ( $o, $ok ) = k('kubectl get deploy nope -o name');
    ok( !$ok, 'nur ein fehlender Name: Exit 1' );
    is( $o, 'Error from server (NotFound): deployments.apps "nope" not found', '... nur der Fehler' );
    is_deeply( $state, clone($start), 'nichts geaendert' );
};

subtest 'get KIND/a KIND/b: jedes Argument' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get deploy/api svc/nope');
    ok( !$ok && !$gap, 'ein fehlendes Art/Name: Exit 1' ) or diag $o;
    is( $o, table( \@DEP_HEAD, [qw( api 1/1 1 1 41d )] ) . qq{\nError from server (NotFound): services "nope" not found},
        '... die Tabelle des gefundenen (eine Art: ohne Art davor), dann der NotFound' );
    ( $o, $ok ) = k('kubectl get deploy/api deploy/frontend-web');
    ok( $ok, 'zwei Namen einer Art' );
    is( $o, table( \@DEP_HEAD, [qw( api 1/1 1 1 41d )], [qw( frontend-web 1/1 1 1 41d )] ), '... ein Block, ein Kopf, buendig' );
    ( $o, $ok ) = k('kubectl get deploy/api svc/api');
    ok( $ok, 'zwei Arten' );
    like( $o, qr{\A\QNAME                  READY   UP-TO-DATE   AVAILABLE   AGE\E\ndeployment\.apps/api   1/1     1            1           41d\n\nNAME\s+TYPE\s.*\nservice/api\s+ClusterIP\s[^\n]*\z},
        '... je Art ein Block mit Art vor dem Namen, Leerzeile dazwischen' ) or diag $o;
    ( $o, $ok ) = k('kubectl get svc/nope deploy/nope');
    ok( !$ok, 'alle fehlen: Exit 1' );
    is( $o, qq{Error from server (NotFound): services "nope" not found\nError from server (NotFound): deployments.apps "nope" not found}, '... nur die Fehler, in Reihenfolge' );
    ( $o, $ok ) = k('kubectl get deploy/api svc');
    ok( !$ok, 'Art/Name mit Art gemischt: Exit 1' );
    is( $o, q{error: there is no need to specify a resource type as a separate argument when passing arguments in resource/name form (e.g. 'kubectl get resource/<resource_name>' instead of 'kubectl get resource resource/<resource_name>'},
        '... der Fehler des Builders' );
};

subtest 'Tabellen ueber mehrere Namen und Arten: buendig' => sub {
    fresh();
    my ( $o, $ok ) = k('kubectl get deploy api frontend-web');
    ok( $ok, 'zwei Namen' );
    is( $o, table( \@DEP_HEAD, [qw( api 1/1 1 1 41d )], [qw( frontend-web 1/1 1 1 41d )] ), '... eine Tabelle, buendig' );
    ( $o, $ok ) = k('kubectl get deploy,svc');
    ok( $ok, 'zwei Arten' );
    my ( $d, $s ) = split /\n\n/, $o;
    is( $d, table( \@DEP_HEAD, [qw( deployment.apps/api 1/1 1 1 41d )], [qw( deployment.apps/frontend-web 1/1 1 1 41d )] ), '... Block der Deployments buendig, mit Art' );
    like( $s, qr{\ANAME\s+TYPE\s+CLUSTER-IP\s+EXTERNAL-IP\s+PORT\(S\)\s+AGE\nservice/api\s+ClusterIP\s}, '... Block der Services' );
    my ($sh) = $s =~ /\A([^\n]*)/;
    is( index( $sh, 'TYPE' ), length('service/api') + 3, '... TYPE buendig hinter dem Namen mit Art' );
    ( $o, $ok ) = k('kubectl get deploy,svc -n staging');
    ok( $ok, 'eine Art leer' );
    is( $o, table( \@DEP_HEAD, [qw( deployment.apps/web 1/1 1 1 41d )] ), '... nur der Block mit Objekten, kein "No resources found"' );
    ( $o, $ok ) = k('kubectl get deploy,svc -n empty');
    ok( $ok, 'alle leer' );
    is( $o, 'No resources found in empty namespace.', '... die Meldung einmal' );
    ( $o, $ok ) = k('kubectl get deploy,svc -A');
    ok( $ok, '-A ueber zwei Arten' );
    ( $d, $s ) = split /\n\n/, $o;
    is( $d, table( [ 'NAMESPACE', @DEP_HEAD ], map { [ $_->[0], "deployment.apps/$_->[1]", @$_[ 2 .. 5 ] ] }
            [qw( ops bad 0/1 1 0 41d )], [qw( ops worse 0/1 1 0 41d )], [qw( shop api 1/1 1 1 41d )], [qw( shop frontend-web 1/1 1 1 41d )], [qw( staging web 1/1 1 1 41d )] ),
        '... der Name traegt die Art auch neben NAMESPACE' ) or diag $o;
    like( $s, qr{\ANAMESPACE\s+NAME\s.*\nshop\s+service/api\s}, '... ebenso bei den Services' );
};

subtest 'get nodes -o wide' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get nodes -o wide');
    ok( $ok && !$gap, 'nachgebildet' ) or diag $o;
    is( $o, table( [qw( NAME STATUS ROLES AGE VERSION INTERNAL-IP EXTERNAL-IP OS-IMAGE KERNEL-VERSION CONTAINER-RUNTIME )],
            [ qw( n1 Ready <none> 41d v1.30.4+k3s1 10.0.0.11 <none> ), 'Ubuntu 24.04.1 LTS', '6.8.0-45-generic', 'containerd://1.7.20-k3s1' ],
            [ 'n2', 'Ready', 'control-plane,master', qw( 41d v1.30.4+k3s1 10.0.0.12 203.0.113.7 ), 'Ubuntu 24.04.1 LTS', '6.8.0-45-generic', 'containerd://1.7.20-k3s1' ] ),
        '... die breite Tabelle, ohne externe Adresse <none>' );
    is( k(q{kubectl get node n2 -o jsonpath='{.status.addresses[*].type}={.status.addresses[*].address} {.status.nodeInfo.osImage}'}), 'InternalIP ExternalIP Hostname=10.0.0.12 203.0.113.7 n2 Ubuntu 24.04.1 LTS',
        '-o json: dieselben Werte in status' );
    delete $state->{admin1}{kubernetes}{nodes}{n2}{kernel_version};
    ( $o, $ok, $gap ) = k('kubectl get nodes -o wide');
    ok( !$ok && $gap, 'ein Wert fehlt im Zustand: Luecke' ) or diag $o;
    is( $o, '', '... neutral' );
    ( $o, $ok, $gap ) = k('kubectl get node n1 -o wide');
    ok( $ok && !$gap, '... der andere Knoten allein: nachgebildet' ) or diag $o;
    like( $o, qr/\ANAME\s.*CONTAINER-RUNTIME\nn1\s/, '... breite Tabelle' );
};

subtest 'get events NAME' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get events -n ops -o name');
    ok( $ok && !$gap, 'events -o name' ) or diag $o;
    my @n = map { s{\Aevent/}{}r } split /\n/, $o;
    is( scalar @n, 2, '... zwei Ereignisse' ) or diag $o;
    ( $o, $ok ) = k("kubectl get events -n ops $n[1]");
    ok( $ok, 'ein Name' );
    my @l = split /\n/, $o;
    is( scalar @l, 2, '... Kopf und eine Zeile' ) or diag $o;
    like( $l[1], qr{\A\S+\s+Warning\s+Failed\s+pod/worse-}, '... das Ereignis dieses Namens' );
    my $d = eval { $JD->decode( scalar k("kubectl get event -n ops $n[0] -o json") ) };
    is( ( $d || {} )->{kind}, 'Event', '-o json mit Namen: das Objekt' );
    is( $d->{metadata}{name}, $n[0], '... dieses' );
    ( $o, $ok ) = k('kubectl get events -n ops nope');
    ok( !$ok, 'fehlender Name: Exit 1' );
    is( $o, 'Error from server (NotFound): events "nope" not found', '... NotFound' );
};

subtest 'Namespace des aktuellen Kontexts' => sub {
    fresh();
    my $kube = $state->{admin1}{kubernetes};
    delete $kube->{default_namespace};
    $kube->{contexts} = { prod => { cluster => 'prod', user => 'admin', namespace => 'staging' } };
    is( k('kubectl get deploy -o name'), 'deployment.apps/web', 'contexts.<aktuell>.namespace' );
    $kube->{default_namespace} = 'shop';
    is( k('kubectl get deploy -o name'), 'deployment.apps/web', '... vor default_namespace' );
    delete $kube->{contexts}{prod}{namespace};
    is( k('kubectl get deploy -o name'), "deployment.apps/api\ndeployment.apps/frontend-web", 'ohne: default_namespace' );
    $kube->{contexts}{prod}{namespace} = 'staging';
    k('kubectl scale deploy web --replicas=3');
    is( $state->{admin1}{kubernetes}{namespaces}{staging}{deployments}{web}{replicas}, 3, 'Aendern im Namespace des Kontexts' );
};

subtest 'List: metadata.resourceVersion ""' => sub {
    fresh();
    my $d = eval { $JD->decode( scalar k('kubectl get deploy -o json') ) };
    is_deeply( ( $d || {} )->{metadata}, { resourceVersion => '' }, '-o json: metadata der List' );
    like( k('kubectl get deploy -o json'), qr/\n    "kind": "List",\n    "metadata": \{\n        "resourceVersion": ""\n    \}\n\}\z/, '... am Ende wie kubectl' );
    like( k('kubectl get deploy -o yaml'), qr/\nkind: List\nmetadata:\n  resourceVersion: ""\z/, '-o yaml: ebenso' );
    $d = eval { $JD->decode( scalar k('kubectl get deploy,svc -o json') ) };
    is_deeply( ( $d || {} )->{metadata}, { resourceVersion => '' }, 'List ueber mehrere Arten' );
    $d = eval { $JD->decode( scalar k('kubectl get deploy -n empty -o json') ) };
    is_deeply( $d, { apiVersion => 'v1', kind => 'List', items => [], metadata => { resourceVersion => '' } }, 'leere List' );
    $d = eval { $JD->decode( scalar k('kubectl get deploy api -o json') ) };
    ok( !exists $d->{metadata}{resourceVersion}, 'ein einzelnes Objekt: unveraendert' );
};

done_testing;
