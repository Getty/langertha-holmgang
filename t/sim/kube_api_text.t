#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Holmgang::TestSim qw( run_command clone );
use JSON::MaybeXS ();

# Wortlaut wie kubectl v1.30 und helm 3.
# Behauptet wird:
# - NotFound des API-Servers nennt die Ressource im Plural mit ihrer Gruppe
#   (ingresses.networking.k8s.io, roles.rbac.authorization.k8s.io,
#   certificates.cert-manager.io …), bei get, describe, delete, patch, label und
#   annotate, fuer jede Art; core-Arten ohne Gruppe.
# - helm nimmt ohne -n den Namespace des aktuellen Kontexts, sonst
#   default_namespace, wie kubectl; -n geht vor; helm env zeigt ihn.
# - -o yaml schreibt leere Texte als "" wie go-yaml (Werte, Listenelemente),
#   in einem Objekt, in einer List und im diff; andere Texte bleiben, wie sie sind.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = JSON::MaybeXS::true();

my $start = {
    admin1 => {
        type => 'linux',
        files => {},
        kubernetes => {
            context => 'prod', default_namespace => 'shop',
            registry => ['registry.example.com/api:1'],
            ingressclasses => { nginx => { spec => { controller => 'k8s.io/ingress-nginx' } } },
            clusterissuers => { ca => { spec => { ca => { secretName => 'root-ca' } } } },
            clusterroles => { reader => { rules => [ { apiGroups => [''], resources => ['pods'], verbs => ['get'] } ] } },
            namespaces => {
                shop => {
                    deployments => { api => { replicas => 1, generation => 1, selector => { app => 'api' },
                        template => { labels => { app => 'api' }, containers => [ { name => 'api', image => 'registry.example.com/api:1', ports => [8080], listens => [8080] } ] } } },
                    configmaps => { app => { empty => '', note => "it's", quoted => q{''}, plain => 'x' } },
                    roles => { 'pod-reader' => { rules => [ { apiGroups => [''], resources => ['pods'], verbs => [qw( get list )] } ] } },
                },
            },
        },
    },
};

my $state;
sub fresh { $state = clone($start) }
sub k { my ($cmd) = @_; my @r = run_command( $state, 'admin1', $cmd ); return wantarray ? @r : $r[0] }
sub kube { return $state->{admin1}{kubernetes} }
sub nf { my ($res) = @_; return qq{Error from server (NotFound): $res "nope" not found} }

subtest 'NotFound: Plural mit Gruppe' => sub {
    fresh();
    my %want = (
        ingress            => 'ingresses.networking.k8s.io',
        ingressclass       => 'ingressclasses.networking.k8s.io',
        role               => 'roles.rbac.authorization.k8s.io',
        rolebinding        => 'rolebindings.rbac.authorization.k8s.io',
        clusterrole        => 'clusterroles.rbac.authorization.k8s.io',
        clusterrolebinding => 'clusterrolebindings.rbac.authorization.k8s.io',
        serviceaccount     => 'serviceaccounts',
        certificate        => 'certificates.cert-manager.io',
        issuer             => 'issuers.cert-manager.io',
        clusterissuer      => 'clusterissuers.cert-manager.io',
        certificaterequest => 'certificaterequests.cert-manager.io',
        order              => 'orders.acme.cert-manager.io',
        challenge          => 'challenges.acme.cert-manager.io',
    );
    for my $kind ( sort keys %want ) {
        my ( $o, $ok, $gap ) = k("kubectl get $kind nope");
        ok( !$ok && !$gap, "get $kind nope: gescheitert, keine Luecke" );
        is( $o, nf( $want{$kind} ), "... $want{$kind}" );
    }
    is( k('kubectl get ing nope -o yaml'), nf('ingresses.networking.k8s.io'), 'get -o yaml' );
    is( k('kubectl get order nope -o yaml'), nf('orders.acme.cert-manager.io'), 'abgeleitete Art unter -o yaml' );
    is( k('kubectl get ingress nope -A'), nf('ingresses.networking.k8s.io'), 'get -A' );
    is( k('kubectl get ingress nope nope2'), nf('ingresses.networking.k8s.io') . "\n" . nf('ingresses.networking.k8s.io') =~ s/"nope"/"nope2"/r, 'mehrere Namen' );
    is( k('kubectl describe ingress nope'), nf('ingresses.networking.k8s.io'), 'describe ingress' );
    is( k('kubectl describe role nope'), nf('roles.rbac.authorization.k8s.io'), 'describe role' );
    is( k('kubectl describe certificaterequest nope'), nf('certificaterequests.cert-manager.io'), 'describe certificaterequest' );
};

subtest 'NotFound beim Aendern' => sub {
    fresh();
    my %want = (
        ingress        => 'ingresses.networking.k8s.io',
        deploy         => 'deployments.apps',
        netpol         => 'networkpolicies.networking.k8s.io',
        configmap      => 'configmaps',
        role           => 'roles.rbac.authorization.k8s.io',
        clusterrole    => 'clusterroles.rbac.authorization.k8s.io',
        sa             => 'serviceaccounts',
        cert           => 'certificates.cert-manager.io',
        pvc            => 'persistentvolumeclaims',
        sc             => 'storageclasses.storage.k8s.io',
    );
    for my $kind ( sort keys %want ) {
        my ( $o, $ok ) = k("kubectl delete $kind nope");
        ok( !$ok, "delete $kind nope: gescheitert" );
        is( $o, nf( $want{$kind} ), "... $want{$kind}" );
    }
    is( k(q{kubectl patch ingress nope -p '{"metadata":{"labels":{"a":"b"}}}'}), nf('ingresses.networking.k8s.io'), 'patch ingress' );
    is( k(q{kubectl patch deploy nope -p '{"spec":{"replicas":2}}'}), nf('deployments.apps'), 'patch deploy' );
    is( k(q{kubectl patch netpol nope -p '{}'}), nf('networkpolicies.networking.k8s.io'), 'patch netpol' );
    is( k('kubectl label ingress nope a=b'), nf('ingresses.networking.k8s.io'), 'label ingress' );
    is( k('kubectl annotate role nope a=b'), nf('roles.rbac.authorization.k8s.io'), 'annotate role' );
    is( k('kubectl label sa nope a=b'), nf('serviceaccounts'), 'label sa' );
    is_deeply( $state, clone($start), 'nichts geaendert' );
    like( k('kubectl label role pod-reader a=b'), qr{\Arole\.rbac\.authorization\.k8s\.io/pod-reader labeled\z}, 'Erfolg weiter im Singular' );
};

subtest '-o yaml: leere Texte als ""' => sub {
    fresh();
    my $o = k('kubectl get cm app -o yaml');
    like( $o, qr/^  empty: ""$/m, 'leerer Wert' );
    like( $o, qr/^  plain: x$/m, 'einfacher Text bleibt' );
    like( $o, qr/^  note: it's$/m, 'Text mit Apostroph bleibt' );
    like( $o, qr/^  quoted: ''''''$/m, 'Text aus zwei Apostrophen bleibt, wie YAML::XS ihn schreibt' );
    unlike( $o, qr/: ''$/m, "kein '' mehr" );
    like( k('kubectl get cm -o yaml'), qr/^    empty: ""$/m, 'in einer List' );
    $o = k('kubectl get role pod-reader -o yaml');
    like( $o, qr/^- apiGroups:\n  - ""$/m, 'Listenelement' );
    like( k('kubectl get clusterrole reader -o yaml'), qr/^- apiGroups:\n  - ""$/m, 'Art ohne Namespace' );
    $state->{admin1}{files}{'/root/cm.yaml'} = "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: app\n  namespace: shop\ndata:\n  empty: \"\"\n  extra: \"\"\n  note: it's\n  plain: x\n  quoted: \"''\"\n";
    my ( $d, $ok ) = k('kubectl diff -f /root/cm.yaml');
    ok( !$ok, 'diff: Unterschied, Exit 1' );
    like( $d, qr/^\+  extra: ""$/m, 'diff: neue Zeile mit ""' );
    like( $d, qr/^   empty: ""$/m, 'diff: Kontext mit ""' );
};

my $helm = {
    repos  => { demo => 'https://charts.demo.test' },
    charts => { 'demo/hello' => { versions => { '0.1.0' => { app_version => '0.1', values => {}, resources => [] } } } },
    releases => {
        map { my $ns = $_; ( $ns => { "hello-$ns" => { chart => 'demo/hello', version => '0.1.0', revision => 1, status => 'deployed', values => {},
            updated => '2026-01-02 03:04:05', description => 'Install complete', manifest => [], history => [] } } ) } qw( shop apps default )
    },
};

subtest 'helm: Namespace des aktuellen Kontexts' => sub {
    fresh();
    delete kube()->{default_namespace};
    kube()->{namespaces}{$_} ||= {} for qw( apps default );
    kube()->{helm} = clone($helm);
    kube()->{contexts} = { prod => { cluster => 'prod', user => 'admin', namespace => 'shop' }, apps => { cluster => 'prod', user => 'admin', namespace => 'apps' }, bare => { cluster => 'prod', user => 'admin' } };
    is( k('helm list -q'), 'hello-shop', 'contexts.<aktuell>.namespace' );
    like( k('helm env'), qr/^HELM_NAMESPACE="shop"$/m, 'helm env zeigt ihn' );
    is( k('helm list -q -n apps'), 'hello-apps', '-n geht vor' );
    like( k('helm env -n apps'), qr/^HELM_NAMESPACE="apps"$/m, '... auch in helm env' );
    like( k('helm status hello-shop'), qr/^NAMESPACE: shop$/m, 'status im Namespace des Kontexts' );
    kube()->{default_namespace} = 'default';
    is( k('helm list -q'), 'hello-shop', '... vor default_namespace' );
    delete kube()->{contexts}{prod}{namespace};
    is( k('helm list -q'), 'hello-default', 'Kontext ohne Namespace: default_namespace' );
    kube()->{contexts}{prod}{namespace} = 'shop';
    k('kubectl config use-context apps');
    is( k('helm list -q'), 'hello-apps', 'nach use-context: Namespace des neuen Kontexts' );
    like( k('helm env'), qr/^HELM_NAMESPACE="apps"$/m, '... helm env ebenso' );
    k('kubectl config use-context bare');
    is( k('helm list -q'), 'hello-default', 'Kontext ohne Namespace: default' );
};

subtest 'helm: ohne contexts wie bisher' => sub {
    fresh();
    kube()->{namespaces}{$_} ||= {} for qw( apps default );
    kube()->{helm} = clone($helm);
    is( k('helm list -q'), 'hello-shop', 'default_namespace' );
    like( k('helm env'), qr/^HELM_NAMESPACE="shop"$/m, 'helm env zeigt ihn' );
    delete kube()->{default_namespace};
    is( k('helm list -q'), 'hello-default', 'ohne: default' );
};

done_testing;
