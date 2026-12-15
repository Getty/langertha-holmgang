#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use JSON::MaybeXS ();

use Holmgang::TestSim qw( run_command clone diff need_parts );
use Langertha::Holmgang::World;

# Linux-Simulator: kleine Abweichungen vom echten Debian 12, die beim Schreiben von
# Faellen auffielen. Behauptet wird, wie Debian 12 (bzw. rsync 3.2/3.3, restic 0.14.0,
# mawk 1.3.4) antwortet: cd und Variablen gelten in einer Kette weiter, auch wenn ein
# Glied von einer Beobachtung beantwortet wird; tee und read lesen aus "< datei";
# sysctl -n/-N geben nur Wert bzw. Namen aus; prove und nproc sind da; rsync ohne -v
# schweigt auch mit -n, mit -v listet es Verzeichnisse und "created directory";
# restic forget --dry-run nennt, was es entfernt haette (mit --prune die
# Probe-Statistik); diff zweier Verzeichnisse ohne -r nennt Unterverzeichnisse und
# was nur auf einer Seite liegt; in awk bleibt eine Variable aus einer Textkonstante
# ein Text ("0" ist wahr).

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

sub run { my ( $s, $h, $c ) = @_; my ( $o, $ok, $gap ) = run_command( $s, $h, $c ); return wantarray ? ( $o, $ok, $gap ) : $o }
sub f { my ( $c, %o ) = @_; return { content => $c, owner => 'root', group => 'root', mode => '0644', mtime => 'Oct 01 10:00', %o } }

my $SHELL = [ { name => 'run_command', simulator => 'run_command',
    parameters => { type => 'object', required => [qw( host command )],
        properties => { host => { type => 'string' }, command => { type => 'string' } } } } ];

subtest 'Kette mit Beobachtung: cd und Variablen gelten weiter' => sub {
    my $w = Langertha::Holmgang::World->new(
        state   => { h => { type => 'linux', interfaces => {}, files => { '/srv/d/a' => "eins\n" } } },
        tools   => $SHELL,
        observe => [ { match => { host => '^h$', command => '\A\s*probe\b' }, output => 'P' } ],
    );
    my ($o) = $w->call( run_command => { host => 'h', command => 'cd /srv/d && probe && cat a' } );
    is( $o, "P\neins", 'cd vor der Beobachtung gilt fuer das Glied danach' );
    ($o) = $w->call( run_command => { host => 'h', command => 'cd /srv/d; probe; pwd' } );
    is( $o, "P\n/srv/d", 'pwd nach der Beobachtung' );
    ($o) = $w->call( run_command => { host => 'h', command => 'X=hallo; probe; echo "$X"' } );
    is( $o, "P\nhallo", 'Variable der Shell' );
    ($o) = $w->call( run_command => { host => 'h', command => 'export Y=2; probe; env | grep ^Y=' } );
    is( $o, "P\nY=2", 'exportierte Variable' );
    ($o) = $w->call( run_command => { host => 'h', command => 'probe; pwd' } );
    is( $o, "P\n/root", 'jeder Aufruf beginnt in einer neuen Shell' );
    ($o) = $w->call( run_command => { host => 'h', command => 'echo "[$X]"' } );
    is( $o, '[]', '… ohne die Variablen des vorigen Aufrufs' );
    ok( !grep( { /\A_/ } keys %{ $w->state->{h} } ), 'keine Spur der Shell im Zustand' );
};

subtest 'Eingabe aus einer Datei: tee, read' => sub {
    my $base = { h => { type => 'linux', interfaces => {}, files => { '/tmp/in' => f("x\ny\n") } } };
    my $s = clone($base);
    my ( $o, $ok ) = run( $s, 'h', 'tee /tmp/out < /tmp/in' );
    ok( $ok, 'tee DATEI < EINGABE gelingt' );
    is( $o, "x\ny", '… gibt die Eingabe aus' );
    is( run( $s, 'h', 'cat -A /tmp/out' ), "x\$\ny\$", '… und schreibt sie in die Datei' );
    ( $o, $ok ) = run( $s, 'h', 'read a b < /tmp/in; echo "$a-$b"' );
    is( $o, 'x-', 'read liest die erste Zeile aus < datei' );
    ( $o, $ok ) = run( $s, 'h', 'read a < /tmp/fehlt' );
    ok( !$ok, 'read aus einer fehlenden Datei scheitert' );
    is( $o, 'bash: /tmp/fehlt: No such file or directory', '… mit der Meldung der bash' );
};

subtest 'sysctl -n und -N' => sub {
    my $s = { h => { type => 'linux', interfaces => {}, sysctl => { 'net.ipv4.ip_forward' => '1', 'vm.swappiness' => '60' },
        files => { '/etc/sysctl.d/99-x.conf' => "net.ipv4.ip_forward = 0\n" } } };
    is( run( $s, 'h', 'sysctl -n net.ipv4.ip_forward' ), '1', '-n: nur der Wert' );
    is( run( $s, 'h', 'sysctl -n net.ipv4.ip_forward vm.swappiness' ), "1\n60", '-n mit zwei Schluesseln' );
    is( run( $s, 'h', 'sysctl -N net.ipv4.ip_forward' ), 'net.ipv4.ip_forward', '-N: nur der Name' );
    is( run( $s, 'h', 'sysctl -an' ), "1\n60", '-a -n' );
    my ( $o, $ok ) = run( $s, 'h', 'sysctl -n net.ipv4.nope' );
    ok( !$ok, '-n mit unbekanntem Schluessel scheitert' );
    is( $o, 'sysctl: cannot stat /proc/sys/net/ipv4/nope: No such file or directory', '… mit derselben Meldung' );
    is( run( $s, 'h', 'sysctl -n -w vm.swappiness=10' ), '10', '-n -w: der neue Wert' );
    is( $s->{h}{sysctl}{'vm.swappiness'}, '10', '… gesetzt' );
    is( run( $s, 'h', 'sysctl -n -p /etc/sysctl.d/99-x.conf' ), '0', '-n -p: die Werte' );
    is( run( $s, 'h', 'sysctl net.ipv4.ip_forward' ), 'net.ipv4.ip_forward = 0', 'ohne -n wie bisher' );
};

subtest 'prove ist da, wo perl ist' => sub {
    my $s = { h => { type => 'linux', interfaces => {} } };
    for my $v ( '--version', '-V' ) {
        my ( $o, $ok, $gap ) = run( $s, 'h', "prove $v" );
        ok( $ok, "prove $v gelingt" );
        is( $o, 'TAP::Harness v3.44 and Perl v5.36.0', '… mit der Version von Debian 12' );
        ok( !$gap, '… ohne Luecke' );
    }
    my ( $o, $ok ) = run( $s, 'h', 'prove --help' );
    ok( $ok, 'prove --help gelingt' );
    like( $o, qr/\AUsage:\n     prove \[options\] \[files or directories\]\n\nOptions:\n/, '… mit der Hilfe von prove' );
    like( $o, qr/^     -V,  --version         Display the version$/m, '… samt Optionen' );
    my $gap;
    ( $o, $ok, $gap ) = run( $s, 'h', 'prove -l t/' );
    unlike( $o, qr/command not found/, 'ein Testlauf ist kein "command not found"' );
    is( $gap, 'prove -l t/', '… sondern eine Luecke' );
    is( run( $s, 'h', 'which prove' ), '/usr/bin/prove', 'which prove' );
};

subtest nproc => sub {
    my $s = { h => { type => 'linux', interfaces => {} } };
    is( run( $s, 'h', 'nproc' ), '2', 'ohne Angabe: zwei Kerne wie die kleine VM' );
    $s->{h}{cpus} = 8;
    is( run( $s, 'h', 'nproc' ), '8', 'cpus des Geraets' );
    is( run( $s, 'h', 'nproc --all' ), '8', '--all' );
    is( run( $s, 'h', 'nproc --ignore=2' ), '6', '--ignore=N' );
    is( run( $s, 'h', 'nproc --ignore 3' ), '5', '--ignore N' );
    is( run( $s, 'h', 'nproc --ignore=99' ), '1', 'mindestens 1' );
    my ( $o, $ok ) = run( $s, 'h', 'nproc x' );
    ok( !$ok, 'ein Operand scheitert' );
    is( $o, "nproc: extra operand 'x'\nTry 'nproc --help' for more information.", '… wie coreutils' );
    ( $o, $ok ) = run( $s, 'h', 'nproc --ignore=x' );
    is( $o, "nproc: invalid number: 'x'", 'ungueltige Zahl' );
    ( $o, $ok ) = run( $s, 'h', 'nproc -a' );
    is( $o, "nproc: invalid option -- 'a'\nTry 'nproc --help' for more information.", 'unbekannte Option' );
    like( run( $s, 'h', 'nproc --version' ), qr/\Anproc \(GNU coreutils\) 9\.1\n/, '--version' );
    like( run( $s, 'h', 'nproc --help' ), qr/\AUsage: nproc \[OPTION\]\.\.\.\n/, '--help' );
    is( run( $s, 'h', 'echo $(( $(nproc) * 2 ))' ), '16', 'in einer Rechnung' );
};

subtest 'rsync: -n ohne -v schweigt, -v listet Verzeichnisse' => sub {
    my $skip = need_parts('Backup');
    plan skip_all => $skip if $skip;
    my $base = { h => { type => 'linux', interfaces => {},
        dirs  => { '/s/leer' => { mode => '0755' } },
        files => { '/s/b' => f("1\n"), '/s/n' => f("2\n"), '/s/a/x' => f("3\n"), '/s/m/b/y' => f("4\n"), '/s/m/c' => f("5\n"), '/s/z/q' => f("6\n") } } };
    my $s = clone($base);
    my ( $o, $ok ) = run( $s, 'h', 'rsync -an /s/ /d/' );
    ok( $ok, 'rsync -an gelingt' );
    is( $o, '', '… und gibt ohne -v nichts aus' );
    is( run( $s, 'h', 'rsync -an --delete /s/ /d/' ), '', '… auch mit --delete' );
    is_deeply( [ diff( $base, $s ) ], [], '-n aendert nichts' );
    my $list = join "\n", 'sending incremental file list', 'created directory /d', './', 'b', 'n', 'a/', 'a/x', 'leer/', 'm/', 'm/c', 'm/b/', 'm/b/y', 'z/', 'z/q', '';
    like( run( $s, 'h', 'rsync -anv /s/ /d/' ), qr/\A\Q$list\E\nsent .*\(DRY RUN\)\z/s, '-nv: Verzeichnisse mit /, je Verzeichnis erst die Dateien' );
    like( run( $s, 'h', 'rsync -av /s/ /d/' ), qr/\A\Q$list\E\nsent /s, '-v ebenso' );
    ok( exists $s->{h}{dirs}{'/d/leer'}, 'ein leeres Verzeichnis kommt mit' );
    is( run( $s, 'h', 'rsync -a /s/ /d/' ), '', 'ohne -v: nichts' );
    like( run( $s, 'h', 'rsync -av /s/ /d/' ), qr/\Asending incremental file list\n\nsent /, 'nichts zu tun: keine Verzeichnisse' );
    $s->{h}{files}{'/s/m/neu'} = f("7\n");
    $s->{h}{files}{'/d/alt'}   = f("8\n");
    $s->{h}{files}{'/d/m/alt'} = f("9\n");
    $s->{h}{files}{'/d/weg/w'} = f("10\n");
    like( run( $s, 'h', 'rsync -anv --delete /s/ /d/' ),
        qr/\Asending incremental file list\ndeleting weg\/w\ndeleting weg\/\ndeleting alt\ndeleting m\/alt\nm\/neu\n\nsent /,
        '--delete: zuerst die Loeschungen, je Verzeichnis rueckwaerts' );
    $s = clone($base);
    like( run( $s, 'h', 'rsync -anv /s /g/' ), qr/\Asending incremental file list\ncreated directory \/g\ns\/\ns\/b\ns\/n\ns\/a\/\n/, 'ohne / am Quellpfad: s/ zuerst' );
    $s->{h}{dirs}{'/g'} = {};
    like( run( $s, 'h', 'rsync -anv /s /g/' ), qr/\Asending incremental file list\ns\/\ns\/b\n/, 'Ziel vorhanden: kein "created directory"' );
    like( run( $s, 'h', 'rsync -av /s/b /f/' ), qr/\Asending incremental file list\ncreated directory \/f\nb\n\nsent /, 'eine Datei in ein neues Verzeichnis' );
};

subtest 'restic forget --dry-run' => sub {
    my $skip = need_parts('Backup');
    plan skip_all => $skip if $skip;
    my $snap = sub { my ( $id, $day ) = @_; return { id => $id, time => "2026-10-1$day 23:30:00", host => 'bk', paths => ['/data'], tags => [], unique => '1G' } };
    my $base = { bk => { type => 'linux', interfaces => {},
        files => { '/root/.restic-pass' => f( "geheim\n", mode => '0600' ) },
        restic_repos => { '/srv/restic' => { password_file => '/root/.restic-pass', size => '20G',
            snapshots => [ $snap->( 'c1051110', 2 ), $snap->( '40910a43', 3 ), $snap->( '2233be9f', 1 ) ] } } } };
    my $R = 'restic -r /srv/restic --password-file /root/.restic-pass';
    my $s = clone($base);
    my ( $o, $ok ) = run( $s, 'bk', "$R forget --keep-last 1 --dry-run" );
    ok( $ok, 'forget --dry-run gelingt' );
    like( $o, qr/\n\nWould have removed the following snapshots:\n\{2233be9f c1051110\}\z/, '… nennt die IDs, sortiert' );
    is_deeply( [ diff( $base, $s ) ], [], '… und entfernt nichts' );
    $o = run( $s, 'bk', "$R forget --dry-run 40910a43 2233be9f" );
    is( $o, "Would have removed the following snapshots:\n{2233be9f 40910a43}", 'nach ID: nur diese Zeilen' );
    $o = run( $s, 'bk', "$R forget --keep-last 5 --dry-run" );
    unlike( $o, qr/Would have/, 'nichts zu entfernen: keine Zeile' );
    $o = run( $s, 'bk', "$R forget --keep-last 1 --dry-run --prune" );
    like( $o, qr/\{2233be9f c1051110\}\n\n2 snapshots have been removed, running prune\nloading indexes\.\.\.\n.*^to delete: 2\.0G\z/ms, 'mit --prune: die Probe-Statistik' );
    is_deeply( [ diff( $base, $s ) ], [], '… und gibt nichts frei' );
    unlike( run( $s, 'bk', "$R forget --keep-last 5 --dry-run --prune" ), qr/running prune/, 'nichts entfernt: kein prune' );
};

subtest 'diff zweier Verzeichnisse ohne -r' => sub {
    my $s = { h => { type => 'linux', interfaces => {},
        dirs  => { '/a/onlya' => {}, '/b/onlyb' => {}, '/a/mixed' => {}, '/c/sub' => {}, '/d/sub' => {} },
        files => { '/a/f' => "1\n", '/b/f' => "2\n", '/a/sub/g' => "s\n", '/b/sub/g' => "s\n", '/a/onlyfa' => "o\n", '/b/mixed' => "m\n",
            '/c/f' => "1\n", '/d/f' => "1\n" } } };
    my ( $o, $ok ) = run( $s, 'h', 'diff /a /b' );
    ok( !$ok, 'Unterschiede: Exit 1' );
    is( $o, join( "\n", 'diff /a/f /b/f', '1c1', '< 1', '---', '> 2',
        'File /a/mixed is a directory while file /b/mixed is a regular file',
        'Only in /a: onlya', 'Only in /b: onlyb', 'Only in /a: onlyfa', 'Common subdirectories: /a/sub and /b/sub' ), 'wie GNU diff, nach Namen sortiert' );
    is( run( $s, 'h', 'diff -q /a /b' ), join( "\n", 'Files /a/f and /b/f differ',
        'File /a/mixed is a directory while file /b/mixed is a regular file',
        'Only in /a: onlya', 'Only in /b: onlyb', 'Only in /a: onlyfa', 'Common subdirectories: /a/sub and /b/sub' ), '-q' );
    is( run( $s, 'h', 'diff /b /a' ) =~ s/\A(?:.*\n){5}//r =~ s/\n.*//sr, 'File /b/mixed is a regular file while file /a/mixed is a directory', 'Datei gegen Verzeichnis' );
    ( $o, $ok ) = run( $s, 'h', 'diff /c /d' );
    ok( $ok, 'nur gemeinsame Unterverzeichnisse: Exit 0' );
    is( $o, 'Common subdirectories: /c/sub and /d/sub', '… und die Zeile dazu' );
    ( $o, $ok ) = run( $s, 'h', 'diff -r /c /d' );
    is( $o, '', '-r: keine solche Zeile' );
    is( run( $s, 'h', 'diff -x sub -x onlya /a /b' ), join( "\n", 'diff -x sub -x onlya /a/f /b/f', '1c1', '< 1', '---', '> 2',
        'File /a/mixed is a directory while file /b/mixed is a regular file', 'Only in /b: onlyb', 'Only in /a: onlyfa' ), '-x gilt fuer die Eintraege' );
    my $e = { h => { type => 'linux', interfaces => {}, files => { '/f/x' => '', '/e/x/k' => "k\n" } } };
    is( run( $e, 'h', 'diff /f /e' ), 'File /f/x is a regular empty file while file /e/x is a directory', 'leere Datei wie GNU diff' );
};

subtest 'awk: eine Variable aus einer Textkonstante bleibt Text' => sub {
    my $s = { h => { type => 'linux', interfaces => {} } };
    my %want = (
        q{BEGIN{x="0"; if (x) print "t"; else print "f"}}                                  => 't',
        q{BEGIN{x="0"; y=x; if (y) print "t"; else print "f"}}                             => 't',
        q{BEGIN{x="0"+0; if (x) print "t"; else print "f"}}                                => 'f',
        q{BEGIN{x=""; if (x) print "t"; else print "f"}}                                   => 'f',
        q{BEGIN{x="0.0"; if (!x) print "n"; else print "nn"}}                              => 'nn',
        q{BEGIN{x="0"; print (x ? "a" : "b"); print (x && 1), (x || 0)}}                   => "a\n1 1",
        q{BEGIN{a["k"]="0"; if (a["k"]) print "t"; else print "f"}}                        => 't',
        q{BEGIN{a["k"]="0"; b=a["k"]; if (b) print "t"; else print "f"}}                   => 't',
        q{BEGIN{x="0"; x++; if (x) print "t"; else print "f"; print x}}                    => "t\n1",
        q{BEGIN{x="0"; y=x; y+=0; if (y) print "t"; else print "f"}}                       => 'f',
        q{BEGIN{x="0"; x=x+0; if (x) print "t"; else print "f"}}                           => 'f',
        q{BEGIN{n=split("0 1",a); if (a[1]) print "t"; else print "f"}}                    => 'f',
        q{BEGIN{a[0]=1; for (k in a) if (k) print "t"; else print "f"}}                    => 't',
        q{BEGIN{x=10; sub(/1/,"",x); if (x) print "t"; else print "f"}}                    => 't',
        q{BEGIN{c=1; z = c ? "0" : "1"; if (z) print "t"; else print "f"}}                 => 't',
        q{BEGIN{v="10"; if (v < 9) print "lt"; else print "ge"}}                           => 'lt',
        q{BEGIN{x="0"; if (x == 0) print "eq"; else print "ne"}}                           => 'eq',
        q{BEGIN{x="0"; while (x) { print "w"; x = 0 } }}                                   => 'w',
    );
    for my $p ( sort keys %want ) {
        my ( $o, $ok, $gap ) = run( $s, 'h', "awk '$p'" );
        is( $o, $want{$p}, $p );
        ok( !$gap, '… ohne Luecke' ) if $gap;
    }
    is( run( $s, 'h', q{echo 0 | awk '{x=$1; if (x) print "t"; else print "f"}'} ), 'f', 'ein Feld bleibt strnum' );
    is( run( $s, 'h', q{awk -v x=0 'BEGIN{if (x) print "t"; else print "f"}'} ), 'f', '-v bleibt strnum' );
};

done_testing;
