#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Holmgang::TestSim qw( run_command write_file clone );
use JSON::MaybeXS ();


# kubectl ueber mehrere Namen, Arten und Namespaces; Feldselektoren; get --raw;
# config get-contexts; describe endpoints; -o go-template; diff -f.
# Behauptet wird:
# - mehrere Namen oder Arten (get deploy a b, get deploy,svc, get deploy/a svc/b)
#   und -A bauen wie kubectl eine List mit items, auf die -o jsonpath,
#   custom-columns und go-template wirken; genau eine Art mit einem Namen hat das
#   Objekt als Wurzel; ein fehlender Name steht als Fehler hinter der Ausgabe;
#   -o json ueber mehrere Namen ist ein Dokument; endpoints und replicasets
#   haben ihre API-Form.
# - --field-selector filtert serverseitig wie die API (metadata.name,
#   metadata.namespace, status.phase, spec.nodeName, involvedObject.*, reason,
#   type; =, ==, !=); ein nicht nachgebildetes Feld ist eine Luecke ohne Ausgabe;
#   mit einem Namen ist es der Fehler von kubectl; andere Verben: Luecke, nichts
#   geaendert.
# - get --raw liefert das Objekt oder die Liste als JSON der API; ein fehlendes
#   Objekt und ein unbekannter Pfad sind die echten NotFound-Fehler; die
#   Fehler von kubectl fuer Argumente, -o und -l mit --raw.
# - config get-contexts ist die Tabelle aus der Kubeconfig des Zustands.
# - describe endpoints zeigt die Adressen (bereit und nicht bereit) und Ports.
# - -o go-template: Felder, range (mit Variablen und else), if, index, len,
#   Literale, <no value>; anderes ist eine Luecke ohne Ausgabe.
# - diff -f: gleich -> leer und Exit 0; verschieden -> unified diff wie
#   kubectl (diff -u -N LIVE MERGED) und Exit 1; der Zustand bleibt.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();
my $JD = JSON::MaybeXS->new;

sub dep {
    my ( $name, $image, $replicas ) = @_;
    return { replicas => $replicas, generation => 1, selector => { app => $name },
        template => { labels => { app => $name }, containers => [ { name => $name, image => $image, ports => [8080], listens => [8080] } ] } };
}

my $start = {
    admin1 => {
        type => 'linux',
        files => {},
        kubernetes => {
            context => 'prod', default_namespace => 'shop',
            registry => ['registry.example.com/api:1'],
            nodes => { node1 => { ready => $T } },
            namespaces => {
                shop => {
                    deployments => { api => dep( 'api', 'registry.example.com/api:1', 2 ), web => dep( 'web', 'registry.example.com/web:9', 1 ) },
                    services => {
                        api => { selector => { app => 'api' }, ports => [ { name => 'http', port => 80, target => 8080 } ] },
                        web => { selector => { app => 'web' }, ports => [ { port => 80, target => 8080 } ] },
                        db  => { selector => { app => 'db' }, ports => [ { port => 5432, target => 5432 } ] },
                    },
                    secrets => { 'api-db' => { password => 's3cret' } },
                },
                staging => { deployments => { api => dep( 'api', 'registry.example.com/api:1', 1 ) } },
            },
        },
    },
};

my $state;
sub fresh { $state = clone($start) }
sub k { my ($cmd) = @_; my @r = run_command( $state, 'admin1', $cmd ); return wantarray ? @r : $r[0] }

subtest 'mehrere Namen und Arten: eine List mit items' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k(q{kubectl get deploy api web -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'});
    ok( $ok && !$gap, 'zwei Namen: nachgebildet' ) or diag $o;
    is( $o, "api\nweb", '... beide Namen' );
    is( k(q{kubectl get deploy api -o jsonpath='{.metadata.name}'}), 'api', 'ein Name: das Objekt ist die Wurzel' );
    is( k(q{kubectl get deploy/api -o jsonpath='{.kind}'}), 'Deployment', 'Art/Name: das Objekt ist die Wurzel' );
    is( k(q{kubectl get deploy -o jsonpath='{.kind}'}), 'List', 'ohne Namen: eine List' );
    is( k(q{kubectl get deploy,svc -o jsonpath='{range .items[*]}{.kind}/{.metadata.name} {end}'}),
        'Deployment/api Deployment/web Service/api Service/db Service/web ', 'zwei Arten: alle Objekte beider Arten' );
    is( k(q{kubectl get deploy/api svc/web -o jsonpath='{.items[*].kind}'}), 'Deployment Service', 'Art/Name zweimal: eine List' );
    is( k(q{kubectl get deploy,svc api -o jsonpath='{.items[*].kind}'}), 'Deployment Service', 'zwei Arten, ein Name: eine List' );
    like( k('kubectl get svc api web -o custom-columns=NAME:.metadata.name,PORT:.spec.ports[0].port'), qr/\ANAME\s+PORT\napi\s+80\nweb\s+80\z/, 'custom-columns ueber zwei Namen' );
    ( $o, $ok, $gap ) = k(q{kubectl get deploy api nope -o jsonpath='{.items[*].metadata.name}'});
    ok( !$ok && !$gap, 'ein fehlender Name: Exit 1' );
    is( $o, qq{api\nError from server (NotFound): deployments.apps "nope" not found}, '... die gefundenen, dann der Fehler' );
    is( k(q{kubectl get deploy -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {end}'}), 'shop/api shop/web staging/api ', '-A: alle Namespaces' );
    is( k(q{kubectl get deploy api -A -o jsonpath='{.kind}'}), 'error: a resource cannot be retrieved by name across all namespaces', '-A mit Namen' );
    is( k(q{kubectl get deploy deploy/api -o jsonpath='{.kind}'}),
        q{error: there is no need to specify a resource type as a separate argument when passing arguments in resource/name form (e.g. 'kubectl get resource/<resource_name>' instead of 'kubectl get resource resource/<resource_name>'},
        'Art und Art/Name gemischt' );
    ( $o, $ok ) = k('kubectl get deploy api web -o json');
    my $d = eval { $JD->decode($o) };
    ok( $ok && $d && $d->{kind} eq 'List' && @{ $d->{items} } == 2, '-o json ueber zwei Namen: ein List-Dokument' ) or diag $o;
    ( $o, $ok ) = k('kubectl get deploy -A -o json');
    $d = eval { $JD->decode($o) };
    is( scalar @{ ( $d || {} )->{items} || [] }, 3, '-o json -A: alle Namespaces' ) or diag $o;
    is_deeply( $state, clone($start), 'nichts geaendert' );
};

subtest 'endpoints und replicasets in API-Form' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k(q{kubectl get ep api -o jsonpath='{.subsets[0].addresses[*].ip}'});
    ok( $ok && !$gap, 'endpoints: jsonpath nachgebildet' ) or diag $o;
    my @ip = split / /, $o;
    is( scalar @ip, 2, '... zwei bereite Adressen' );
    like( $o, qr/\A10\.42\.\d+\.\d+ 10\.42\.\d+\.\d+\z/, '... Pod-Adressen' );
    is( k(q{kubectl get ep api -o jsonpath='{.subsets[0].ports[0].port} {.subsets[0].ports[0].name}'}), '8080 http', '... Zielport mit Namen' );
    is( k(q{kubectl get ep web -o jsonpath='{.subsets[0].notReadyAddresses[*].targetRef.name}'}) =~ /\Aweb-\w+-\w+\z/ ? 1 : 0, 1, 'nicht bereiter Pod: notReadyAddresses' );
    is( k(q{kubectl get ep db -o jsonpath='{.subsets}'}), '', 'ohne Pods: keine subsets' );
    ( $o, $ok, $gap ) = k(q{kubectl get rs -o jsonpath='{range .items[*]}{.metadata.name} {.spec.replicas} {.metadata.ownerReferences[0].name}{"\n"}{end}'});
    ok( $ok && !$gap, 'replicasets: jsonpath nachgebildet' ) or diag $o;
    like( $o, qr/\Aapi-\w+ 2 api\nweb-\w+ 1 web\z/, '... Name, Replikas, Besitzer' );
};

subtest '--field-selector' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get events --field-selector reason=Failed');
    ok( $ok && !$gap, 'events reason=Failed: nachgebildet' ) or diag $o;
    like( $o, qr/\ALAST SEEN\s+TYPE\s+REASON\s+OBJECT\s+MESSAGE\n/, '... Kopf' );
    my @rows = split /\n/, $o;
    shift @rows;
    ok( @rows && !grep( { !/\s+Failed\s+pod\/web-/ } @rows ), '... nur die Failed-Ereignisse' ) or diag $o;
    ( $o, $ok, $gap ) = k('kubectl get events --field-selector type=Warning,involvedObject.kind=Pod,involvedObject.name!=x');
    like( $o, qr{pod/web-}, 'mehrere Bedingungen, !=' );
    is( k('kubectl get events --field-selector reason=Nope'), 'No resources found in shop namespace.', 'kein Treffer' );
    ( $o, $ok, $gap ) = k('kubectl get pods --field-selector status.phase=Running');
    ok( $ok && !$gap, 'pods status.phase' ) or diag $o;
    like( $o, qr/^api-/m, '... die laufenden' );
    unlike( $o, qr/^web-/m, '... nicht die wartenden' );
    like( k('kubectl get pods --field-selector=status.phase!=Running'), qr/\ANAME.*\nweb-\S+\s+0\/1\s+ImagePullBackOff/, '!= mit =' );
    is( scalar( () = k('kubectl get pods --field-selector spec.nodeName=node1') =~ /^\w+-\w+-\w+\s/mg ), 3, 'spec.nodeName' );
    like( k('kubectl get svc --field-selector metadata.name=api'), qr/\ANAME.*\napi\s+ClusterIP[^\n]*\z/, 'metadata.name bei jeder Art' );
    like( k('kubectl get deploy -A --field-selector metadata.namespace=staging'), qr/\ANAMESPACE.*\nstaging\s+api\s[^\n]*\z/, 'metadata.namespace mit -A' );
    is( k(q{kubectl get deploy -A --field-selector metadata.namespace=staging -o jsonpath='{.items[*].metadata.namespace}'}), 'staging', '... und mit jsonpath' );
    ( $o, $ok, $gap ) = k('kubectl get pods --field-selector spec.hostNetwork=true');
    ok( $gap && !$ok && $o eq '', 'nicht nachgebildetes Feld: Luecke ohne Ausgabe' ) or diag $o;
    ( $o, $ok, $gap ) = k('kubectl get svc --field-selector spec.type=ClusterIP');
    ok( $gap && $o eq '', 'Feld, das die Art nicht kennt: Luecke ohne Ausgabe' ) or diag $o;
    ( $o, $ok, $gap ) = k('kubectl get pods api-x --field-selector status.phase=Running');
    ok( !$ok && !$gap, 'Name und Selektor: Fehler' );
    is( $o, 'error: name cannot be provided when a selector is specified', '... wie kubectl' );
    ( $o, $ok, $gap ) = k('kubectl delete pods --field-selector status.phase=Failed');
    ok( $gap && $o eq '', 'delete mit Selektor: Luecke' );
    is_deeply( $state, clone($start), 'nichts geaendert' );
};

subtest 'get --raw' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl get --raw /apis/apps/v1/namespaces/shop/deployments/api');
    ok( $ok && !$gap, 'ein Objekt' ) or diag $o;
    my $d = eval { $JD->decode($o) };
    is( ( $d || {} )->{kind}, 'Deployment', '... als JSON der API' );
    is( $d->{metadata}{name}, 'api', '... das Objekt' );
    like( $o, qr/\A\{"kind":"Deployment","apiVersion":"apps\/v1","metadata":\{/, '... kompakt, kind und apiVersion vorn' );
    ( $o, $ok ) = k('kubectl get --raw=/api/v1/namespaces/shop/services');
    $d = eval { $JD->decode($o) };
    ok( $ok && $d && $d->{kind} eq 'ServiceList', 'Liste: ServiceList' ) or diag $o;
    is_deeply( [ map { $_->{metadata}{name} } @{ $d->{items} } ], [qw( api db web )], '... alle Services' );
    ok( !exists $d->{items}[0]{kind}, '... Eintraege ohne kind wie bei der API' );
    $d = eval { $JD->decode( scalar k('kubectl get --raw /apis/apps/v1/deployments') ) };
    is( scalar @{ ( $d || {} )->{items} || [] }, 3, 'ohne Namespace: alle Namespaces' );
    ( $o, $ok ) = k('kubectl get --raw /api/v1/namespaces/shop/secrets/nope');
    ok( !$ok, 'fehlendes Objekt: Exit 1' );
    is( $o, 'Error from server (NotFound): secrets "nope" not found', '... echter Fehler' );
    is( k('kubectl get --raw /apis/apps/v1/namespaces/shop/deployments/nope'), 'Error from server (NotFound): deployments.apps "nope" not found', '... mit Gruppe' );
    is( k('kubectl get --raw /api/v1/namespaces/shop/gadgets'), 'Error from server (NotFound): the server could not find the requested resource', 'unbekannte Ressource' );
    is( k('kubectl get --raw /healthz'), 'ok', '/healthz' );
    ( $o, $ok, $gap ) = k('kubectl get --raw /api/v1/namespaces/shop/pods/x/log');
    ok( $gap && $o eq '', 'Unterressource: Luecke' );
    ( $o, $ok, $gap ) = k('kubectl get --raw /api/v1/persistentvolumes');
    ok( $gap && $o eq '', 'echte, nicht nachgebildete Ressource: Luecke' );
    is( k('kubectl get --raw /api/v1 pods'), 'error: arguments may not be passed when --raw is specified', 'Argumente' );
    is( k('kubectl get --raw /api/v1 -o json'), 'error: --raw and --output are mutually exclusive', '-o' );
    is( k('kubectl get --raw /api/v1 -l a=b'), 'error: --raw may not be specified with other flags that filter the server request or alter the output', '-l' );
    is( k('kubectl get --raw api/v1'), 'error: --raw must be a valid URL path: parse "api/v1": invalid URI for request', 'ohne /' );
    like( k('kubectl describe --raw /api/v1'), qr/\Aerror: unknown flag: --raw/, 'nur get kennt --raw' );
    is_deeply( $state, clone($start), 'nichts geaendert' );
};

subtest 'config get-contexts' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl config get-contexts');
    ok( $ok && !$gap, 'nachgebildet' ) or diag $o;
    is( $o, "CURRENT   NAME   CLUSTER   AUTHINFO   NAMESPACE\n*         prod   prod      prod       shop", 'der Kontext des Zustands' );
    $state->{admin1}{kubernetes}{contexts} = { prod => { cluster => 'prod-cluster', user => 'admin', namespace => 'shop' }, staging => { cluster => 'stage', user => 'dev' } };
    is( k('kubectl config get-contexts'),
        "CURRENT   NAME      CLUSTER        AUTHINFO   NAMESPACE\n*         prod      prod-cluster   admin      shop\n          staging   stage          dev        ",
        'Kontexte aus dem Zustand, leere Spalte wie kubectl' );
    is( k('kubectl config get-contexts -o name'), "prod\nstaging", '-o name' );
    is( k('kubectl config get-contexts staging'), "CURRENT   NAME      CLUSTER   AUTHINFO   NAMESPACE\n          staging   stage     dev        ", 'ein Name' );
    ( $o, $ok ) = k('kubectl config get-contexts nope');
    ok( !$ok, 'unbekannter Name: Exit 1' );
    is( $o, "CURRENT   NAME   CLUSTER   AUTHINFO   NAMESPACE\nerror: context nope not found", '... wie kubectl' );
    is( k('kubectl config get-contexts a b'), "CURRENT   NAME   CLUSTER   AUTHINFO   NAMESPACE\ncontext a not found\ncontext b not found", 'zwei unbekannte' );
    is( k('kubectl config get-contexts -o json'), 'error: --output json is not available in kubectl config get-contexts; resetting to default output format', '-o json' );
};

subtest 'describe endpoints' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k('kubectl describe endpoints api');
    ok( $ok && !$gap, 'nachgebildet' ) or diag $o;
    like( $o, qr/\AName:         api\nNamespace:    shop\nLabels:       <none>\nAnnotations:  endpoints\.kubernetes\.io\/last-change-trigger-time: \S+\nSubsets:\n  Addresses:          10\.42\.\d+\.\d+,10\.42\.\d+\.\d+\n  NotReadyAddresses:  <none>\n  Ports:\n    Name  Port  Protocol\n    ----  ----  --------\n    http  8080  TCP\n\nEvents:  <none>\z/, '... Adressen und Ports' ) or diag $o;
    like( k('kubectl describe ep web'), qr/\n  Addresses:          <none>\n  NotReadyAddresses:  10\.42\.\d+\.\d+\n  Ports:\n    Name     Port  Protocol\n    ----     ----  --------\n    <unset>  8080  TCP\n/, 'nicht bereit, Port ohne Namen' );
    like( k('kubectl describe ep db'), qr/\nSubsets:\nEvents:  <none>\z/, 'ohne Pods: keine Subsets' );
    is( k('kubectl describe ep nope'), 'Error from server (NotFound): endpoints "nope" not found', 'unbekannt' );
    like( k('kubectl describe ep'), qr/\AName:         api\n.*\n\n\nName:         db\n.*\n\n\nName:         web\n/s, 'ohne Namen: alle' );
};

subtest '-o go-template' => sub {
    fresh();
    my ( $o, $ok, $gap ) = k(q{kubectl get deploy api -o go-template='{{.metadata.name}}'});
    ok( $ok && !$gap, 'ein Feld' ) or diag $o;
    is( $o, 'api', '... der Name' );
    is( k(q{kubectl get deploy -o go-template='{{range .items}}{{.metadata.name}}{{"\n"}}{{end}}'}), "api\nweb", 'range ueber items' );
    is( k(q{kubectl get deploy api -o go-template='{{.metadata.nope}}'}), '<no value>', 'fehlender Schluessel' );
    is( k(q{kubectl get deploy api -o go-template='{{.spec.selector.matchLabels}} {{.spec.template.spec.containers}}'}),
        'map[app:api] [map[image:registry.example.com/api:1 name:api ports:[map[containerPort:8080 protocol:TCP]]]]', 'Maps und Listen wie Go' );
    is( k(q{kubectl get deploy api -o go-template='{{range $i, $c := .spec.template.spec.containers}}{{$i}}={{$c.name}}{{end}} {{range .spec.nope}}x{{else}}leer{{end}}'}), '0=api leer', 'Variablen, else' );
    is( k(q{kubectl get deploy api -o go-template='{{if .spec.replicas}}{{index .spec.selector.matchLabels "app"}}{{end}} {{len .spec.template.spec.containers}} {{$.kind}}'}), 'api 1 Deployment', 'if, index, len, $' );
    is( k(q{kubectl get deploy api -o template='{{- .kind -}} x'}), 'Deploymentx', 'template, Trimmen' );
    ( $o, $ok, $gap ) = k(q{kubectl get deploy api -o go-template='{{printf "%s" .kind}}'});
    ok( $gap && !$ok && $o eq '', 'printf: Luecke ohne Ausgabe' ) or diag $o;
    is( k(q{kubectl get deploy api -o go-template=}), 'error: template format specified but no template given', 'leere Vorlage' );
};

subtest 'diff -f' => sub {
    fresh();
    my $yaml = <<'EOT';
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
  namespace: shop
spec:
  replicas: 2
  selector:
    matchLabels:
      app: api
  template:
    metadata:
      labels:
        app: api
    spec:
      containers:
      - name: api
        image: registry.example.com/api:1
        ports:
        - containerPort: 8080
EOT
    write_file( $state, 'admin1', '/root/api.yaml', $yaml );
    my $before = clone($state);
    my ( $o, $ok, $gap ) = k('kubectl diff -f /root/api.yaml');
    ok( $ok && !$gap, 'gleich: Exit 0' ) or diag $o;
    is( $o, '', '... keine Ausgabe' );
    write_file( $state, 'admin1', '/root/api.yaml', $yaml =~ s/replicas: 2/replicas: 3/r );
    $before = clone($state);
    ( $o, $ok, $gap ) = k('kubectl diff -f /root/api.yaml');
    ok( !$ok && !$gap, 'verschieden: Exit 1' ) or diag $o;
    like( $o, qr{\Adiff -u -N /tmp/LIVE-\d+/apps\.v1\.Deployment\.shop\.api /tmp/MERGED-\d+/apps\.v1\.Deployment\.shop\.api\n--- /tmp/LIVE-\d+/apps\.v1\.Deployment\.shop\.api\t\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{9} \+0000\n\+\+\+ /tmp/MERGED-\d+/apps\.v1\.Deployment\.shop\.api\t[^\n]+\n@@ }, '... Kopf wie diff -u -N' );
    like( $o, qr/^-  replicas: 2\n\+  replicas: 3$/m, '... die Aenderung' );
    is( $o, k('kubectl diff -f /root/api.yaml'), '... deterministisch' );
    is_deeply( $state, $before, '... nichts geaendert' );
    write_file( $state, 'admin1', '/root/cm.yaml', "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: cfg\n  namespace: shop\ndata:\n  a: b\n" );
    ( $o, $ok ) = k('kubectl diff -f /root/cm.yaml');
    like( $o, qr{\A[^\n]+\n--- /tmp/LIVE-\d+/v1\.ConfigMap\.shop\.cfg\t1970-01-01 00:00:00\.000000000 \+0000\n\+\+\+ [^\n]+\n@@ -0,0 \+1,\d+ @@\n\+apiVersion: v1\n}, 'neues Objekt: leere LIVE-Seite' ) or diag $o;
    is( k('kubectl diff'), 'error: must specify one of -f and -k', 'ohne -f' );
    is( k('kubectl diff -f /root/nope.yaml'), 'error: the path "/root/nope.yaml" does not exist', 'fehlende Datei' );
};

done_testing;
