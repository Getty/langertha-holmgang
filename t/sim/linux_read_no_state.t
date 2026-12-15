#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone diff need_parts );

# Linux-Simulator: Lese- und Probelaeufe aendern den Zustand nicht.
# Behauptet wird: ein Lesebefehl legt auf einem Geraet ohne den passenden
# Schluessel keinen leeren an (systemctl ohne services, ip route ohne routes …),
# ein schon vorhandener leerer Schluessel bleibt, Schreibbefehle legen weiter an;
# restic prune --dry-run gibt keinen Platz frei und meldet die Statistik ohne
# "done"; rsync -n und -v listen nur, was die Schnellpruefung (Groesse und Zeit,
# mit -c der Inhalt) wirklich uebertragen wuerde; diff -r liest -x/--exclude/-X
# als Muster auf den Namen jedes Eintrags und nicht als Operanden und wiederholt
# die Optionen im Kopf jeder Datei wie GNU diff.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

sub run { my ( $s, $h, $c ) = @_; my ( $o, $ok, $gap ) = run_command( $s, $h, $c ); return wantarray ? ( $o, $ok, $gap ) : $o }
sub f { my ( $c, %o ) = @_; return { content => $c, owner => 'root', group => 'root', mode => '0644', mtime => 'Oct 01 10:00', %o } }

subtest 'Lesen legt keine leeren Schluessel an' => sub {
    my $base = { srv => { type => 'linux', interfaces => { eth0 => { addr => ['10.0.0.2/24'], state => 'UP' } } } };
    for my $cmd (
        'systemctl', 'systemctl list-units', 'systemctl list-unit-files', 'systemctl --failed', 'systemctl list-timers',
        'systemctl status app', 'systemctl is-active app', 'systemctl is-enabled app', 'systemctl cat app',
        'service app status', 'ip r', 'ip route get 192.0.2.1', 'readlink -f /etc', 'diff -r /etc /etc',
    ) {
        my $s = clone($base);
        run( $s, 'srv', $cmd );
        is_deeply( [ diff( $base, $s ) ], [], "$cmd: Zustand unveraendert" );
    }
    my $s = clone($base);
    $s->{srv}{services} = {};
    run( $s, 'srv', 'systemctl list-units' );
    is_deeply( $s->{srv}{services}, {}, 'ein vorhandener leerer Schluessel bleibt' );
    $s = clone($base);
    run( $s, 'srv', 'ip route add 192.0.2.0/24 dev eth0' );
    is( scalar @{ $s->{srv}{routes} || [] }, 1, 'Schreiben legt weiter an' );
};

subtest 'psql liest Einstellungen, ohne settings anzulegen' => sub {
    my $skip = need_parts('Postgres');
    plan skip_all => $skip if $skip;
    my $base = { db => { type => 'linux',
        users    => { postgres => { uid => 26, groups => ['postgres'] } },
        services => { 'postgresql@17-main' => { active => JSON::MaybeXS::true() } },
        postgres => { service => 'postgresql@17-main', cluster => '17/main', port => 5432, hba_loaded => ['local all all peer'],
            roles => { postgres => { superuser => JSON::MaybeXS::true(), login => JSON::MaybeXS::true() } },
            databases => { postgres => { owner => 'postgres' } } } } };
    for my $sql ( 'select 1', 'SHOW work_mem', q{select current_setting('work_mem')}, 'select slot_name from pg_replication_slots' ) {
        my $s = clone($base);
        run( $s, 'db', qq{sudo -u postgres psql -Atc "$sql"} );
        is_deeply( [ diff( $base, $s ) ], [], "$sql: Zustand unveraendert" );
    }
};

subtest 'restic prune --dry-run' => sub {
    my $skip = need_parts('Backup');
    plan skip_all => $skip if $skip;
    my $base = { bk => { type => 'linux', interfaces => { eth0 => { addr => ['10.0.0.3/24'], state => 'UP' } },
        files => { '/root/.restic-pass' => f( "geheim\n", mode => '0600' ) },
        restic_repos => { '/srv/restic' => { password_file => '/root/.restic-pass', size => '20G', prunable => '3.0G', snapshots => [] } } } };
    my $R = 'restic -r /srv/restic --password-file /root/.restic-pass';
    for my $flag ( '--dry-run', '-n' ) {
        my $s = clone($base);
        my ( $o, $ok ) = run( $s, 'bk', "$R prune $flag" );
        ok( $ok, "prune $flag gelingt" );
        like( $o, qr/^to delete: 3\.0G$/m, '… meldet, was frei wuerde' );
        unlike( $o, qr/^done$/m, '… ohne done' );
        is_deeply( [ diff( $base, $s ) ], [], '… und gibt nichts frei' );
    }
    my $s = clone($base);
    run( $s, 'bk', "$R prune --dry-run" );
    my $o = run( $s, 'bk', "$R prune" );
    like( $o, qr/^to delete: 3\.0G\ndone\z/m, 'das echte prune danach hat noch zu tun' );
    is( $s->{bk}{restic_repos}{'/srv/restic'}{size}, '17G', '… und gibt frei' );
};

subtest 'rsync -n sieht das Ziel' => sub {
    my $skip = need_parts('Backup');
    plan skip_all => $skip if $skip;
    my $base = { srv => { type => 'linux', interfaces => { eth0 => { addr => ['10.0.0.2/24'], state => 'UP' } },
        dirs  => { '/backup' => {} },
        files => { '/srv/www/index.html' => f("a\n"), '/srv/www/img/logo.png' => f("png\n") } } };
    my $s = clone($base);
    my $o = run( $s, 'srv', 'rsync -avn /srv/www/ /backup/www/' );
    like( $o, qr{\Asending incremental file list\ncreated directory /backup/www\n\./\nindex\.html\nimg/\nimg/logo\.png\n\n}, 'vor dem Sync: alles, Verzeichnisse mit /, je Verzeichnis erst die Dateien' );
    run( $s, 'srv', 'rsync -a /srv/www/ /backup/www/' );
    my $after = clone($s);
    $o = run( $s, 'srv', 'rsync -avn /srv/www/ /backup/www/' );
    like( $o, qr{\Asending incremental file list\n\nsent .*\(DRY RUN\)\z}s, 'nach rsync -a: nichts mehr zu uebertragen' );
    is_deeply( [ diff( $after, $s ) ], [], '-n aendert nichts' );
    $o = run( $s, 'srv', 'rsync -av /srv/www/ /backup/www/' );
    like( $o, qr{\Asending incremental file list\n\nsent }, 'auch -v listet nur Uebertragenes' );
    $s->{srv}{files}{'/srv/www/index.html'} = f( "neu\n", mtime => 'Oct 20 11:00' );
    $o = run( $s, 'srv', 'rsync -avn /srv/www/ /backup/www/' );
    like( $o, qr{\Asending incremental file list\nindex\.html\n\n}, 'geaenderte Datei erscheint' );
    $s->{srv}{files}{'/srv/www/index.html'} = f( "b\n", mtime => 'Oct 01 10:00' );
    $o = run( $s, 'srv', 'rsync -avn /srv/www/ /backup/www/' );
    like( $o, qr{\Asending incremental file list\n\n}, 'gleiche Groesse und Zeit: Schnellpruefung uebersieht sie' );
    $o = run( $s, 'srv', 'rsync -avcn /srv/www/ /backup/www/' );
    like( $o, qr{\Asending incremental file list\nindex\.html\n\n}, '-c vergleicht den Inhalt' );
    $s = clone($base);
    run( $s, 'srv', 'rsync -r /srv/www/ /backup/www/' );
    $o = run( $s, 'srv', 'rsync -rvn /srv/www/ /backup/www/' );
    like( $o, qr{\Asending incremental file list\nindex\.html\nimg/logo\.png\n\n}, 'ohne -t: andere Zeit, alles erneut' );
};

subtest 'diff -r mit Ausschluessen' => sub {
    my $base = { srv => { type => 'linux', interfaces => { eth0 => { addr => ['10.0.0.2/24'], state => 'UP' } },
        files => {
            '/a/x.tmp' => "1\n", '/b/x.tmp' => "2\n", '/a/sub/f' => "1\n", '/b/sub/f' => "2\n",
            '/a/only'  => "o\n", '/a/keep/k' => "k1\n", '/b/keep/k' => "k2\n",
            '/root/ex' => "sub\n*.tmp\n",
        } } };
    my $s = clone($base);
    my ( $o, $ok ) = run( $s, 'srv', q{diff -r -x '*.tmp' /a /b} );
    ok( !$ok, 'Unterschiede bleiben' );
    is( $o, join( "\n", q{diff -r -x '*.tmp' /a/keep/k /b/keep/k}, '1c1', '< k1', '---', '> k2', 'Only in /a: only',
        q{diff -r -x '*.tmp' /a/sub/f /b/sub/f}, '1c1', '< 1', '---', '> 2' ), '-x MUSTER: Muster, nicht Operand; Kopf mit den Optionen' );
    $o = run( $s, 'srv', 'diff -r -x sub --exclude=only /a /b' );
    is( $o, join( "\n", q{diff -r -x sub '--exclude=only' /a/keep/k /b/keep/k}, '1c1', '< k1', '---', '> k2',
        q{diff -r -x sub '--exclude=only' /a/x.tmp /b/x.tmp}, '1c1', '< 1', '---', '> 2' ), '--exclude=MUSTER, ausgeschlossenes Verzeichnis samt Inhalt' );
    $o = run( $s, 'srv', 'diff -rq --exclude sub /a /b' );
    is( $o, join( "\n", 'Files /a/keep/k and /b/keep/k differ', 'Only in /a: only', 'Files /a/x.tmp and /b/x.tmp differ' ), '--exclude MUSTER als zwei Woerter' );
    $o = run( $s, 'srv', 'diff -r -x sub/f -x keep -x only -x "*.tmp" /a /b' );
    like( $o, qr{\Adiff -r -x sub/f -x keep -x only -x '\*\.tmp' /a/sub/f /b/sub/f\n}, 'Muster mit / trifft keinen Namen' );
    ( $o, $ok ) = run( $s, 'srv', q{diff -rx'*.tmp' -xsub -xonly -xkeep /a /b} );
    ok( $ok && $o eq '', 'gebuendelt: -rxMUSTER' );
    $o = run( $s, 'srv', 'diff -r -X /root/ex /a /b' );
    is( $o, join( "\n", 'diff -r -X /root/ex /a/keep/k /b/keep/k', '1c1', '< k1', '---', '> k2', 'Only in /a: only' ), '-X DATEI: Muster je Zeile' );
    $o = run( $s, 'srv', 'diff -ur /a/sub /b/sub' );
    like( $o, qr{\Adiff -ur /a/sub/f /b/sub/f\n--- /a/sub/f}, 'Kopf wie angegeben (-ur)' );
    is_deeply( [ diff( $base, $s ) ], [], 'Zustand unveraendert' );
};

done_testing;
