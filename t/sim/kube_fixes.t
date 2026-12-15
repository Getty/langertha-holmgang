#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Holmgang::TestSim qw( run_command clone );
use JSON::MaybeXS ();

# kubectl get und config, wie kubectl v1.30 antwortet.
# Behauptet wird:
# - get ART ohne Namen ist unter -o json|yaml immer eine List, auch mit genau
#   einem Objekt (printGeneric: nur ein einzelner Name hat das Objekt als Wurzel);
#   create … --dry-run -o yaml bleibt das Objekt.
# - eine Tabelle ueber mehrere Namen (oder Arten), von denen einer fehlt, zeigt
#   die gefundenen und danach den Fehler (Exit 1); fehlen alle, nur die Fehler.
# - get nodes NAME zeigt nur diesen Knoten; ein fehlender ist NotFound.
# - get namespaces|nodes|events -o json|yaml geben die API-Objekte aus (auch
#   ueber get --raw).
# - ein Name zusammen mit -l oder --field-selector ist der Fehler von kubectl;
#   Art/Name oder mehrere Arten mit Namen der andere.
# - config use-context schaltet den aktuellen Kontext (und seinen Namespace) um;
#   ein unbekannter ist der Fehler von kubectl, ohne Argument die Hilfe mit dem
#   Fehler; ein Kontext eines anderen Clusters ist eine Luecke, nichts geaendert.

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
            contexts => {
                prod  => { cluster => 'prod', user => 'admin' },
                stage => { cluster => 'prod', user => 'admin', namespace => 'staging' },
                bare  => { cluster => 'prod', user => 'admin' },
                dev   => { cluster => 'dev', user => 'dev' },
            },
            registry => ['registry.example.com/api:1'],
            nodes => { n1 => { ready => $T }, n2 => { ready => $F, roles => 'control-plane,master' } },
            storageclasses => { 'local-path' => { provisioner => 'rancher.io/local-path', default => $T } },
            namespaces => {
                shop => {
                    deployments => { api => dep( 'api', 'registry.example.com/api:1' ) },
                    services => { api => { selector => { app => 'api' }, ports => [ { port => 80, target => 8080 } ] } },
                },
                staging => {
                    deployments => { web => dep( 'web', 'registry.example.com/web:9' ) },
                },
            },
        },
    },
};

my $state;
sub fresh { $state = clone($start) }
sub k { my ($cmd) = @_; my @r = run_command( $state, 'admin1', $cmd ); return wantarray ? @r : $r[0] }

subtest 'ein Objekt ohne Namen: eine List' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get deploy -o json');
    ok( $ok && !$gap, 'get deploy -o json: nachgebildet' ) or diag $o;
    like( $o, qr/\A\{\n    "apiVersion": "v1",\n    "items": \[/, '... beginnt wie die List von kubectl' );
    my $d = eval { $JD->decode($o) };
    is( ( $d || {} )->{kind}, 'List', '... kind List' );
    is_deeply( [ map { "$_->{kind}/$_->{metadata}{name}" } @{ ( $d || {} )->{items} || [] } ], ['Deployment/api'], '... mit dem einen Objekt' );
    like( k('kubectl get deploy -o yaml'), qr/\AapiVersion: v1\nitems:\n- apiVersion: apps\/v1\n  kind: Deployment\n/, '-o yaml: ebenso' );
    like( k('kubectl get svc -o json'), qr/\A\{\n    "apiVersion": "v1",\n    "items": \[/, 'services' );
    like( k('kubectl get sc -o json'), qr/\A\{\n    "apiVersion": "v1",\n    "items": \[/, 'storageclasses' );
    $d = eval { $JD->decode( scalar k('kubectl get pods -l app=api -o json') ) };
    is( ( $d || {} )->{kind}, 'List', 'pods -l: eine List' );
    is( scalar @{ ( $d || {} )->{items} || [] }, 1, '... mit dem einen Pod' );
    like( k('kubectl get deploy api -o json'), qr/\A\{\n    "apiVersion": "apps\/v1",\n    "kind": "Deployment",/, 'mit Namen: das Objekt' );
    like( k('kubectl get deploy/api -o yaml'), qr/\AapiVersion: apps\/v1\nkind: Deployment\n/, 'Art/Name: das Objekt' );
    like( k('kubectl create secret generic s --from-literal=a=b --dry-run=client -o yaml'), qr/\AapiVersion: v1\ndata:\n  a: Yg==\nkind: Secret\n/, 'create --dry-run -o yaml: das Objekt' );
    is_deeply( $state, clone($start), 'nichts geaendert' );
};

subtest 'Tabelle: gefundene, dann der Fehler' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get svc api nope');
    ok( !$ok && !$gap, 'ein fehlender Name: Exit 1' );
    like( $o, qr/\ANAME\s+TYPE\s+CLUSTER-IP\s+EXTERNAL-IP\s+PORT\(S\)\s+AGE\napi\s+ClusterIP\s+\S+\s+<none>\s+80\/TCP\s+41d\nError from server \(NotFound\): services "nope" not found\z/,
        '... Tabelle der gefundenen, dann der Fehler' ) or diag $o;
    ( $o, $ok ) = k('kubectl get svc nope api');
    like( $o, qr/\ANAME\s.*\napi\s.*\nError from server \(NotFound\): services "nope" not found\z/, 'Reihenfolge egal: Fehler hinten' ) or diag $o;
    ( $o, $ok ) = k('kubectl get svc a b');
    ok( !$ok, 'alle fehlen: Exit 1' );
    is( $o, qq{Error from server (NotFound): services "a" not found\nError from server (NotFound): services "b" not found}, '... nur die Fehler' );
    ( $o, $ok ) = k('kubectl get deploy,svc api nope');
    ok( !$ok, 'zwei Arten, ein Name fehlt: Exit 1' );
    like( $o, qr{\ANAME\s.*\ndeployment\.apps/api\s.*\n\nNAME\s.*\nservice/api\s.*\nError from server \(NotFound\): deployments\.apps "nope" not found\nError from server \(NotFound\): services "nope" not found\z},
        '... beide Tabellen, dann die Fehler' ) or diag $o;
    ( $o, $ok ) = k('kubectl get deploy,svc nope');
    is( $o, qq{Error from server (NotFound): deployments.apps "nope" not found\nError from server (NotFound): services "nope" not found}, 'zwei Arten, nichts da: nur die Fehler' );
    ok( !$ok, '... Exit 1' );
    ( $o, $ok ) = k('kubectl get svc api');
    ok( $ok && $o !~ /Error/, 'ein vorhandener Name: wie bisher' );
};

subtest 'get nodes NAME' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get nodes n2');
    ok( $ok && !$gap, 'nachgebildet' ) or diag $o;
    is( $o, "NAME   STATUS     ROLES                  AGE   VERSION\nn2     NotReady   control-plane,master   41d   v1.30.4+k3s1", 'nur dieser Knoten' );
    ( $o, $ok ) = k('kubectl get node nope');
    ok( !$ok, 'fehlender Knoten: Exit 1' );
    is( $o, 'Error from server (NotFound): nodes "nope" not found', '... NotFound' );
    like( k('kubectl get no n1 n2'), qr/\ANAME\s.*\nn1\s.*\nn2\s/, 'zwei Namen' );
    like( k('kubectl get node/n1'), qr/\ANAME\s.*\nn1\s[^\n]*\z/, 'Art/Name' );
};

subtest 'namespaces, nodes, events in API-Form' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get ns -o json');
    ok( $ok && !$gap, 'namespaces -o json: nachgebildet' ) or diag $o;
    my $d = eval { $JD->decode($o) };
    is( ( $d || {} )->{kind}, 'List', '... eine List' ) or diag $o;
    is_deeply( ( $d->{items} || [] )->[0],
        { apiVersion => 'v1', kind => 'Namespace', metadata => { name => 'shop', labels => { 'kubernetes.io/metadata.name' => 'shop' } },
            spec => { finalizers => ['kubernetes'] }, status => { phase => 'Active' } }, '... Namespace wie die API' );
    is( k('kubectl get ns staging -o yaml'),
        "apiVersion: v1\nkind: Namespace\nmetadata:\n  labels:\n    kubernetes.io/metadata.name: staging\n  name: staging\nspec:\n  finalizers:\n  - kubernetes\nstatus:\n  phase: Active",
        'ein Namespace -o yaml: das Objekt' );
    is( k(q{kubectl get ns -o jsonpath='{.items[*].metadata.name}'}), 'shop staging', 'jsonpath ueber namespaces' );

    ( $o, $ok, $gap ) = k('kubectl get nodes -o json');
    ok( $ok && !$gap, 'nodes -o json: nachgebildet' ) or diag $o;
    $d = eval { $JD->decode($o) };
    is_deeply( [ map { $_->{kind} . '/' . $_->{metadata}{name} } @{ ( $d || {} )->{items} || [] } ], [ 'Node/n1', 'Node/n2' ], '... eine List der Knoten' ) or diag $o;
    my ($n1) = @{ $d->{items} || [] };
    my ($ready) = grep { $_->{type} eq 'Ready' } @{ $n1->{status}{conditions} || [] };
    is( ( $ready || {} )->{status}, 'True', '... bereit: Ready True' );
    is( $n1->{status}{nodeInfo}{kubeletVersion}, 'v1.30.4+k3s1', '... Version wie in der Tabelle' );
    is( $n1->{metadata}{labels}{'kubernetes.io/hostname'}, 'n1', '... hostname-Label' );
    $d = eval { $JD->decode( scalar k('kubectl get node n2 -o json') ) };
    is( ( $d || {} )->{kind}, 'Node', 'ein Knoten: das Objekt' );
    ($ready) = grep { $_->{type} eq 'Ready' } @{ ( $d || {} )->{status}{conditions} || [] };
    isnt( ( $ready || {} )->{status}, 'True', '... nicht bereit' );
    ok( exists $d->{metadata}{labels}{'node-role.kubernetes.io/control-plane'} && exists $d->{metadata}{labels}{'node-role.kubernetes.io/master'}, '... Rollen als Labels' );
    like( k('kubectl get nodes -o yaml'), qr/\AapiVersion: v1\nitems:\n- apiVersion: v1\n  kind: Node\n/, 'nodes -o yaml' );

    ( $o, $ok, $gap ) = k('kubectl get events -n staging -o json');
    ok( $ok && !$gap, 'events -o json: nachgebildet' ) or diag $o;
    $d = eval { $JD->decode($o) };
    my @ev = @{ ( $d || {} )->{items} || [] };
    ok( @ev && !grep( { $_->{kind} ne 'Event' } @ev ), '... eine List von Events' ) or diag $o;
    my ($f) = grep { $_->{reason} eq 'Failed' } @ev;
    ok( $f, '... das Failed-Ereignis' ) or diag $o;
    is( $f->{type}, 'Warning', '... type' );
    is( $f->{involvedObject}{kind}, 'Pod', '... involvedObject.kind' );
    like( $f->{involvedObject}{name}, qr/\Aweb-/, '... involvedObject.name' );
    is( $f->{metadata}{namespace}, 'staging', '... Namespace' );
    like( $f->{message}, qr/registry\.example\.com\/web:9/, '... Meldung wie in der Tabelle' );
    is( k(q{kubectl get events -n staging --field-selector reason=Failed -o jsonpath='{.items[*].reason}'}), 'Failed', 'jsonpath mit Feldselektor' );
    like( k('kubectl get ev -o json'), qr/\A\{\n    "apiVersion": "v1",\n    "items": \[\],\n    "kind": "List"/, 'keine Events: leere List' );

    $d = eval { $JD->decode( scalar k('kubectl get --raw /api/v1/nodes') ) };
    is( ( $d || {} )->{kind}, 'NodeList', 'get --raw /api/v1/nodes: NodeList' );
    $d = eval { $JD->decode( scalar k('kubectl get --raw /api/v1/namespaces/staging/events') ) };
    is( ( $d || {} )->{kind}, 'EventList', 'get --raw …/events: EventList' );
    is_deeply( $state, clone($start), 'nichts geaendert' );
};

subtest 'Name mit Selektor' => sub {
    fresh();
    my $name = 'error: name cannot be provided when a selector is specified';
    my $tuple = 'error: selectors and the all flag cannot be used when passing resource/name arguments';
    my ( $o, $ok, $gap ) = k('kubectl get pods api-x -l app=api');
    ok( !$ok && !$gap, 'Name mit -l: Exit 1' );
    is( $o, $name, '... der Fehler von kubectl' );
    is( k('kubectl get pods a b --selector=app=api'), $name, 'zwei Namen' );
    is( k('kubectl get deploy api -l app=api -o json'), $name, 'mit -o json' );
    is( k('kubectl get pods/x -l app=api'), $tuple, 'Art/Name mit -l' );
    is( k('kubectl get pods,svc x -l app=api'), $tuple, 'mehrere Arten mit Namen' );
    is( k('kubectl get svc api --field-selector metadata.name=api'), $name, '--field-selector mit Namen' );
    is( k('kubectl get svc,deploy api --field-selector metadata.name=api'), $tuple, '--field-selector, mehrere Arten mit Namen' );
    ( $o, $ok ) = k('kubectl get pods -l app=api');
    ok( $ok && $o =~ /\ANAME\s/, 'ohne Namen: wie bisher' );
};

subtest 'config use-context' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl config use-context stage');
    ok( $ok && !$gap, 'nachgebildet' ) or diag $o;
    is( $o, 'Switched to context "stage".', '... Meldung wie kubectl' );
    is( $state->{admin1}{kubernetes}{context}, 'stage', '... current-context im Zustand' );
    is( k('kubectl config current-context'), 'stage', '... current-context' );
    is( k('kubectl get deploy'), "NAME   READY   UP-TO-DATE   AVAILABLE   AGE\nweb    0/1     1            0           41d", '... Namespace des Kontexts' );
    is( k('kubectl config get-contexts prod stage'),
        "CURRENT   NAME    CLUSTER   AUTHINFO   NAMESPACE\n          prod    prod      admin      shop\n*         stage   prod      admin      staging",
        '... get-contexts: Stern umgezogen, prod behaelt seinen Namespace' );
    ( $o, $ok ) = k('kubectl config use prod');
    is( $o, 'Switched to context "prod".', 'Kurzform use: zurueck' );
    like( k('kubectl get deploy'), qr/\ANAME\s[^\n]*\napi\s[^\n]*\z/, '... wieder der Namespace shop' );
    ( $o, $ok ) = k('kubectl config use-context bare');
    ok( $ok, 'Kontext ohne Namespace' );
    is( k('kubectl get deploy'), 'No resources found in default namespace.', '... Namespace default' );

    fresh();
    ( $o, $ok, $gap ) = k('kubectl config use-context nope');
    ok( !$ok && !$gap, 'unbekannter Kontext: Exit 1' );
    is( $o, 'error: no context exists with the name: "nope"', '... Fehler wie kubectl' );
    is_deeply( $state, clone($start), '... nichts geaendert' );
    ( $o, $ok ) = k('kubectl config use-context');
    ok( !$ok, 'ohne Argument: Exit 1' );
    like( $o, qr/\ASet the current-context in a kubeconfig file\.\n\nAliases:\nuse-context, use\n.*\nerror: Unexpected args: \[\]\z/s, '... Hilfe, dann der Fehler' );
    like( k('kubectl config use-context prod stage'), qr/\nerror: Unexpected args: \[prod stage\]\z/, 'zwei Argumente' );
    ( $o, $ok, $gap ) = k('kubectl config use-context dev');
    ok( !$ok && $gap, 'Kontext eines anderen Clusters: Luecke' );
    is( $o, '', '... ohne Ausgabe' );
    is_deeply( $state, clone($start), '... nichts geaendert' );

    delete $state->{admin1}{kubernetes}{contexts};
    ( $o, $ok ) = k('kubectl config use-context prod');
    is( $o, 'Switched to context "prod".', 'ohne contexts: der aktuelle Kontext' );
    is( k('kubectl config use-context stage'), 'error: no context exists with the name: "stage"', '... sonst keiner' );
};

done_testing;
