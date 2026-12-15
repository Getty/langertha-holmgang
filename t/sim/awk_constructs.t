#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Holmgang::TestSim qw( run_command clone );

# awk-Konstrukte aus dem Alltag der Konfigurationsauswertung: next, exit, sub/gsub,
# split, index, match, sprintf, ?:, for (;;), while, do, Bereichsmuster, RS="",
# NR==FNR ueber zwei Dateien, getline aus der Eingabe. Erwartete Ausgaben wie mawk
# auf Debian (dort ist awk mawk). Umleitungen und getline aus Dateien oder Befehlen
# bleiben eine Luecke, ebenso was GNU awk und mawk verschieden beantworten.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $base = {
    host => {
        type  => 'linux',
        files => {
            '/etc/app.ini'  => "[a]\nx = 1\ny = 2\n\n[b]\nx = 3\nz = 4\n",
            '/srv/map.txt'  => "k1 v1\nk2 v2\n",
            '/srv/data.txt' => "k2 b\nk3 c\nk1 a\n",
            '/srv/para.txt' => "name: a\nport: 1\n\n\n  \nname: b\nport: 2\n\n",
        },
    },
};

sub awk_ok {
    my ( $cmd, $want, $name ) = @_;
    my $state = clone($base);
    my ( $out, $ok, $gap ) = run_command( $state, 'host', $cmd );
    subtest $name => sub {
        ok( $ok, 'succeeds' ) or diag $out;
        is( $gap, undef, 'no simulation gap' );
        is( $out, $want, 'output as mawk' );
    };
}

sub awk_gap {
    my ( $cmd, $name ) = @_;
    my $state  = clone($base);
    my $before = clone($state);
    my ( $out, $ok, $gap ) = run_command( $state, 'host', $cmd );
    subtest $name => sub {
        ok( defined $gap, 'recorded as a simulation gap' ) or diag $out;
        is_deeply( $state->{host}{files}, $before->{host}{files}, 'files unchanged' );
    };
}

# --- die vier Testideen der Karte ---------------------------------------------------

awk_ok( q{awk '/^\[/{sec=$0; gsub(/[][ ]/,"",sec); next} sec=="b"{split($0,kv,"="); gsub(/ /,"",kv[1]); print kv[1]}' /etc/app.ini},
    "x\nz", 'INI reader prints only the keys of one section' );
awk_ok( q{awk '{print; exit}' /etc/app.ini}, '[a]', '{print; exit} prints one line' );
awk_ok( q{printf 'axbxcx\nnothing\n' | awk '{n=gsub(/x/,"y"); print n, $0}'}, "3 aybycy\n0 nothing", 'gsub returns the number of replacements' );
awk_ok( q{awk '/^\[b\]/,0' /etc/app.ini}, "[b]\nx = 3\nz = 4", '/re/,0 prints from the match to EOF' );

# --- Bereichsmuster, next, exit --------------------------------------------------------

awk_ok( q{printf '1\n2\n3\n4\n5\n2\n6\n' | awk '/2/,/4/'}, "2\n3\n4\n2\n6", 'range /a/,/b/ reopens and runs to EOF when unclosed' );
awk_ok( q{printf 'a\nb\na\nc\n' | awk '/a/,/a/{print NR": "$0}'}, "1: a\n3: a", 'range starting and ending on one line' );
awk_ok( q{printf 'a\nb\n' | awk '/a/{print "A"; next} {print "rest", $0}'}, "A\nrest b", 'next skips the remaining rules' );
awk_ok( q{printf 'x\n' | awk 'BEGIN{print "b"; exit} {print "main"} END{print "end", NR}'}, "b\nend 0", 'exit in BEGIN still runs END' );
awk_ok( q{printf 'x\n' | awk 'END{print "a"; exit 0; print "b"}'}, 'a', 'exit in END stops END' );
{
    my $state = clone($base);
    my ( $out, $ok, $gap ) = run_command( $state, 'host', q{printf 'x\n' | awk '{exit 1} END{print "end"; exit}'} );
    ok( !$ok, 'exit 1 fails, a bare exit in END keeps the status' );
    is( $out, 'end', 'END ran after exit 1' );
    is( $gap, undef, 'exit 1 is no gap' );
}

# --- Funktionen ------------------------------------------------------------------------

awk_ok( q{printf 'abc\n' | awk '{s=$0; gsub(/b/,"[&]",s); t=$0; gsub(/b/,"\\\\&",t); print s, t}'}, 'a[b]c a&c', '& is the match, \\\\& a literal &' );
awk_ok( q{printf 'hello\n' | awk '{print sub(/q/,"r"), sub(/l/,"L"), $0}'}, '0 1 heLlo', 'sub replaces once and returns 0 or 1' );
awk_ok( q{printf 'a  x  c\n' | awk '{sub(/x/,"Y",$2); print; print NF}'}, "a Y c\n3", 'sub on a field rebuilds $0 with OFS' );
awk_ok( q{printf 'abc\n' | awk '{gsub(/z*/,"-"); print}'}, '-a-b-c-', 'gsub with an empty match' );
awk_ok( q{printf 'abc\n' | awk '{a=$0; gsub(/b*/,"-",a); c="xaay"; gsub(/a*/,"<&>",c); print a, c}'}, '-a-c- <>x<aa>y<>', 'no empty match right after a match' );
awk_ok( q{printf '0.0\n' | awk '{if ($1) print "t"; else print "f"}'}, 'f', 'a field that is numerically 0 is false' );
awk_ok( q{printf '1\n' | awk '{if ("0.0") print "t"; print ($1 == "01"), ($1 == 1), ($1 "" == "1")}'}, "t\n0 1 1", 'a string constant is true when not empty and compares as text' );
awk_ok( q{printf 'x\n' | awk '{a["k"]} END{print ("k" in a), length(a)}'}, '1 1', 'a reference creates the element' );
awk_ok( q{printf 'p,q;r\n' | awk '{n=split($0,a,/[,;]/); print n, a[1], a[n]; m=split("", b); print m, length(b); k=split("a:b:",c,":"); print k, "["c[3]"]"; w=split("  x  y ",d); print w, d[1], d[2]}'},
    "3 p r\n0 0\n3 []\n2 x y", 'split with regex, string, default separator' );
awk_ok( q{awk 'BEGIN{n=split("abc",a,""); print n, a[1], a[3]; m=split("a.b.c",b,"."); print m, b[2]}'}, "3 a c\n3 b", 'split by "" into characters, single character literally' );
awk_ok( q{printf 'hello\n' | awk '{print index($0,"lo"), index($0,"zz"); print match($0,/l+/), RSTART, RLENGTH; print match($0,/q/), RSTART, RLENGTH}'},
    "4 0\n3 3 2\n0 0 -1", 'index and match with RSTART/RLENGTH' );
awk_ok( q{printf 'port 8080 open\n' | awk '{if (match($0, /[0-9]+/)) print substr($0, RSTART, RLENGTH)}'}, '8080', 'match then substr' );
awk_ok( q{printf 'ab 3.14159 7.9\n' | awk '{s=sprintf("%-5s|%5.2f|%d|%x|%c|%c|%o|%e|%%", $1, $2, $3, 255, 65, "hi", 8, 1234.5); print s}'},
    'ab   | 3.14|7|ff|A|h|10|1.234500e+03|%', 'sprintf conversions' );
awk_ok( q{awk 'BEGIN{printf "%d|%d|%i|%5.1s|%-3d|%03d\n", "3abc", "x", 4.9, "hello", 5, 7}'}, '3|0|4|    h|5  |007', 'printf converts arguments like awk' );
awk_ok( q{printf 'abc\n' | awk '{print toupper($0), tolower("AbC"), length("xyz"), substr("hello",2,3)}'}, 'ABC abc 3 ell', 'the older functions stay' );

# --- Ausdruecke und Schleifen ------------------------------------------------------------

awk_ok( q{printf '1\n2\n3\n' | awk '{print ($1>2 ? "big" : "small"), $1 % 2 ? "odd" : "even"; x = $1 > 1 ? $1 > 2 ? "c" : "b" : "a"; print x}'},
    "small odd\na\nsmall even\nb\nbig odd\nc", '?: nested and in print' );
awk_ok( q{printf 'a b c\n' | awk '{for(i=NF;i>0;i--) printf "%s%s", $i, (i>1?OFS:ORS); j=0; while(j<3){j++; if(j==2) continue; printf "w%d ", j}; print ""; k=0; do { k++ } while (k<5); print k; for(;;){ if (++z>3) break }; print z}'},
    "c b a\nw1 w3 \n5\n4", 'for (;;), while, do, break, continue' );
awk_ok( q{awk 'BEGIN{x=5; print x++, x, ++x, x--, --x}'}, '5 6 7 7 5', 'increments as expressions' );
awk_ok( q{printf 'a b c d\n' | awk '{i=2; print $i, $(i+1), $NF, $(NF-1)}'}, 'b c d c', 'fields by variable and expression' );
awk_ok( q{printf 'a:b\nc\n' | awk '{if ((n = split($0, p, ":")) > 1) print n, p[2]}'}, '2 b', 'assignment inside a condition' );
awk_ok( q{awk 'BEGIN{while (n < 3) n++; print n; if (m == 0 && m == "") print "both"}'}, "3\nboth", 'an unset variable equals 0 and ""' );
awk_ok( q{printf 'a b c\n' | awk '{$2="X"; print; $5="E"; print; print NF; $0="p q"; print $2, NF}'}, "a X c\na X c  E\n5\nq 2", 'field and record assignment' );
awk_ok( q{printf 'a:b:c\n' | awk -v FS=: -v OFS=- '{print $2; $1=$1; print}'}, "b\na-b-c", '-v FS and OFS take effect' );
awk_ok( q{printf 'x\n' | awk '{a[1];a[2];delete a[1]; print length(a); delete a; print length(a)}'}, "1\n0", 'delete element and array' );
awk_ok( q{printf 'a\n' | awk '{print $1 == "a", $1 != "a", $1 ~ /a/}'}, '1 0 1', 'comparisons inside print' );
awk_ok( q{awk 'BEGIN{print 1e6, 0.1+0.2, 1.50}'}, '1000000 0.3 1.5', 'numeric constants print as numbers' );

# --- Saetze und Dateien ------------------------------------------------------------------

awk_ok( q{awk 'BEGIN{RS=""} {print NR": "$1"|"$2"|"$NF"|"NF}' /srv/para.txt}, "1: name:|a|1|4\n2: name:|b|2|4", 'RS="" paragraph mode' );
awk_ok( q{printf 'a b\nc d\n\ne\n' | awk 'BEGIN{RS="";FS="\n"} {print NF, $2}'}, "2 c d\n1 ", 'paragraph mode with FS="\n"' );
awk_ok( q{printf 'a\nb\n\nb\na\n' | awk 'BEGIN{RS=""} /a.b/{print "hit", NR} /^b/{print "caret", NR} /a$/{print "dollar", NR}'},
    "hit 1\ncaret 2\ndollar 2", 'regex over a multi-line record' );
awk_ok( q{awk 'NR==FNR{m[$1]=$2; next} ($1 in m){print $0, m[$1], FILENAME, FNR, NR}' /srv/map.txt /srv/data.txt},
    "k2 b v2 /srv/data.txt 1 3\nk1 a v1 /srv/data.txt 3 5", 'NR==FNR across two files' );
awk_ok( q{cd /srv && awk 'NR==FNR{c++; next} END{print c, NR, FILENAME}' map.txt map.txt}, '2 4 map.txt', 'FILENAME as given, FNR per file' );
awk_ok( q{printf '1\n2\n3\n' | awk 'NR==1{getline; print "after", $0, NR} {print "rule", $0}'}, "after 2 2\nrule 2\nrule 3", 'getline reads the next record' );
awk_ok( q{printf '1\n2\n3\n' | awk '{while ((getline line) > 0) n++; print $0, n, line, NR}'}, '1 2 3 3', 'getline var leaves $0 alone' );

# --- was eine Luecke bleibt --------------------------------------------------------------

awk_gap( q{awk '{print > "/tmp/out"}' /etc/app.ini},              'print > file' );
awk_gap( q{awk '{print $1 >> "/tmp/out"}' /etc/app.ini},          'print >> file' );
awk_gap( q{awk '{print | "sort"}' /etc/app.ini},                  'print | command' );
awk_gap( q{awk 'BEGIN{while ((getline l < "/etc/app.ini") > 0) n++; print n}'}, 'getline var < file' );
awk_gap( q{awk 'BEGIN{"date" | getline d; print d}'},              'command | getline' );
awk_gap( q{awk 'BEGIN{while (1) n++}'},                            'endless loop' );
awk_gap( q{printf 'x\n' | awk '{exit 3}'},                        'exit status other than 0 and 1' );
awk_gap( q{awk 'BEGIN{RS=";"} {print}' /etc/app.ini},              'RS other than newline or paragraph' );
awk_gap( q{awk 'BEGIN{RS="";FS=":"} {print $2}' /srv/para.txt},   'paragraph mode with another FS (gawk and mawk differ)' );
awk_gap( q{printf 'x\n' | awk '{print FILENAME}'},                'FILENAME on standard input (gawk and mawk differ)' );
awk_gap( q{awk 'BEGIN{printf "%s %s\n", "a"}'},                    'printf with too few arguments' );
awk_gap( q{awk 'BEGIN{next}'},                                     'next in BEGIN' );
awk_gap( q{awk 'BEGIN{print ENVIRON["HOME"]}'},                    'ENVIRON' );
awk_gap( q{awk -f /etc/app.ini /srv/map.txt},                      'awk -f progfile' );

done_testing;
