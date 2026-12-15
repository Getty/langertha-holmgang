package Langertha::Holmgang::Shell::Filter;
# ABSTRACT: The text filters behind a pipe — grep, head, tail, wc, sort, uniq, cut, awk, tr, fold, python3 -m json.tool

use strict;
use warnings;
use utf8;

use Encode ();

our $VERSION = '0.003';

=synopsis

  use Langertha::Holmgang::Shell::Filter ();

  my ( $text, $ok ) = Langertha::Holmgang::Shell::Filter::filter_output( $output, [ 'grep', '-i', 'wg0' ] );
  # ( undef ) when the filter (or this program of it) is not modelled

=description

The filters a command's output goes through behind a C<|>: used by the Linux
simulator for its pipes and by the World for the output of observations. They
work only on the text they are given.

=cut

# cut -d X -f N[,M|N-M] | cut -c N-M
sub _cut {
    my ( $lines, @a ) = @_;
    my ( $d, $f, $c ) = ("\t");
    while (@a) {
        my $x = shift @a;
        if    ( $x =~ /\A-d(.+)\z/s ) { $d = $1 }
        elsif ( $x eq '-d' )          { $d = shift @a }
        elsif ( $x =~ /\A-f(.+)\z/ )  { $f = $1 }
        elsif ( $x eq '-f' )          { $f = shift @a }
        elsif ( $x =~ /\A-c(.+)\z/ )  { $c = $1 }
        elsif ( $x eq '-c' )          { $c = shift @a }
    }
    my $spec = $f // $c // return ( 'cut: you must specify a list of bytes, characters, or fields', 0 );
    my @want;
    for my $p ( split /,/, $spec ) {
        my ( $from, $to ) = $p =~ /\A(\d*)(?:-(\d*))?\z/ or return ( "cut: invalid field value '$p'", 0 );
        $from = 1 if $from eq '';
        push @want, [ $from, defined $2 ? ( $to eq '' ? 1e9 : $to ) : $from ];
    }
    my @out;
    for my $l (@$lines) {
        if ( defined $c ) {
            push @out, join '', map { substr( $l, $_->[0] - 1, $_->[1] - $_->[0] + 1 ) } @want;
            next;
        }
        if ( index( $l, $d ) < 0 ) { push @out, $l; next }
        my @fld = split /\Q$d\E/, $l, -1;
        push @out, join $d, map { my $w = $_; grep { defined } @fld[ ( $w->[0] - 1 ) .. ( $w->[1] > @fld ? $#fld : $w->[1] - 1 ) ] } @want;
    }
    return ( join( "\n", @out ), 1 );
}

# awk: die gaengigen Programme — [-F sep] [-v var=wert] '[BEGIN {…}] [muster[, muster]] { anweisungen } [END {…}]'
# mit Rechnen (+ - * / %), Variablen, Feldern und Arrays, Zuweisungen als Ausdruck (= += -= *=
# /= %= ++ --, auch an $N und $0), ?:, if/else, for (;;), for (k in a), while, do, break,
# continue, next, exit, delete, getline [var] aus der Eingabe, Bereichsmustern, RS="" und
# NR==FNR ueber mehrere Dateien; print/printf, length, int, substr, tolower, toupper, index,
# split, sub, gsub, match, sprintf. Massstab ist mawk (awk auf Debian). Was darueber
# hinausgeht (Umleitungen, getline aus Datei oder Befehl, andere Funktionen) oder wo GNU awk
# und mawk verschieden antworten, ist eine Luecke (undef) statt einer stillen Leerstelle.
my %AWK_ESC = ( n => "\n", t => "\t", r => "\r", '\\' => '\\', '"' => '"', a => "\a", b => "\b", f => "\f", v => "\x0b" );

# Escapes in Texten und -v-Werten wie mawk: unbekannte behalten ihren Rueckstrich
sub _awk_unescape {
    my ($s) = @_;
    $s =~ s/\\([0-7]{1,3}|.)/ $1 =~ m{\A[0-7]+\z} ? chr oct $1 : $AWK_ESC{$1} \/\/ "\\$1" /gse;
    return $s;
}

sub _awk_newline_continues {
    my ( $left, $right ) = @_;
    return 1 unless $left && $right;
    return 1 if $left->[0] eq 'name' && $left->[1] =~ /\A(?:else|if|for|do|BEGIN|END)\z/;
    return 1 if $left->[0] eq 'op' && $left->[1] =~ /\A(?:,|&&|\|\||\+|-|\*|\/|%|==|!=|<=|>=|<|>|~|!~|=|\+=|-=|\*=|\/=|%=|\$|\(|\[)\z/;
    return 1 if $right->[0] eq 'name' && $right->[1] eq 'else';
    return 1 if $right->[0] eq 'op' && $right->[1] =~ /\A(?:,|&&|\|\||\+|-|\*|\/|%|==|!=|<=|>=|<|>|~|!~|=|\+=|-=|\*=|\/=|%=|\(|\[|\{)\z/;
    return 0;
}

sub _awk_lines {
    my ($text) = @_;
    my @l = length $text ? split /\n/, $text, -1 : ();
    pop @l if @l && $l[-1] eq '';
    return \@l;
}

sub _awk {
    my ( $lines, $opt, @a ) = @_;
    my ( $prog, %arr );
    my %var = ( FS => ' ', OFS => ' ', ORS => "\n", RS => "\n", SUBSEP => "\034" );
    while (@a) {
        my $x = shift @a;
        if    ( $x =~ /\A-F(.+)\z/s ) { $var{FS} = $1 }
        elsif ( $x eq '-F' )          { $var{FS} = shift(@a) // ' ' }
        elsif ( $x eq '-v' )          { my ( $k, $v ) = ( shift(@a) // '' ) =~ /\A(\w+)=(.*)\z/s or return (undef); $var{$k} = _awk_unescape($v) }
        elsif ( $x =~ /\A-f/ )        { return (undef) }    # Programm aus einer Datei: Luecke
        elsif ( !defined $prog )      { $prog = $x }
    }
    return ( 'usage: awk [-F fs][-v var=value][prog | -f progfile][file ...]', 0 ) unless defined $prog;
    # Tokens: Zahlen, Texte, /re/, $, Namen, Operatoren, { } ( ) ; , ? :
    my @lex;
    my $s = $prog;
    my $prev = '';
    while ( length $s ) {
        if    ( $s =~ s/\A[^\S\r\n]+// ) { next }
        elsif ( $s =~ s/\A(?:\r?\n)+// ) { push @lex, [ 'nl', '' ]; next }
        elsif ( $s =~ s/\A"((?:[^"\\]|\\.)*)"//s ) { push @lex, [ 'str', _awk_unescape($1) ] }
        elsif ( $prev !~ /\A(?:num|str|name|\)|\]|field)\z/ && $s =~ s{\A/((?:[^/\\]|\\.)*)/}{} ) { push @lex, [ 're', $1 ] }
        elsif ( $s =~ s/\A((?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)// ) { push @lex, [ 'num', $1 ] }
        elsif ( $s =~ s/\A([A-Za-z_]\w*)// ) { push @lex, [ 'name', $1 ] }
        elsif ( $s =~ s/\A(\+\+|--|\+=|-=|\*=|\/=|%=|==|!=|<=|>=|!~|&&|\|\||[<>~!\$(){};,=+*\/%\[\]?:-])// ) { push @lex, [ 'op', $1 ] }
        else { return (undef) }
        $prev = $lex[-1][0] eq 'op' ? $lex[-1][1] : $lex[-1][0];
        $prev = 'field' if $lex[-1][0] eq 'num' && @lex > 1 && $lex[-2][0] eq 'op' && $lex[-2][1] eq '$';
    }
    my @t;
    my ( $blocks, $round, $square ) = ( 0, 0, 0 );
    for my $n ( 0 .. $#lex ) {
        my $tok = $lex[$n];
        if ( $tok->[0] eq 'nl' ) {
            next unless $blocks && !$round && !$square;
            next if _awk_newline_continues( $t[-1], $lex[ $n + 1 ] );
            push @t, [ 'op', ';', 'nl' ];    # aus einem Zeilenwechsel
            next;
        }
        push @t, $tok;
        next unless $tok->[0] eq 'op';
        $blocks++ if $tok->[1] eq '{';
        $blocks-- if $blocks && $tok->[1] eq '}';
        $round++  if $tok->[1] eq '(';
        $round--  if $round && $tok->[1] eq ')';
        $square++ if $tok->[1] eq '[';
        $square-- if $square && $tok->[1] eq ']';
    }

    # Zustand des Laufs: Ausgabe, aktueller Satz und seine Felder, Eingabe
    my $out = '';
    my $rec = '';
    my @fld;
    my ( $nr, $fnr, $fname, $stdin_name, $cur ) = ( 0, 0, '', 0, -1 );
    my $gap = sub { die { ctl => 'gap' } };
    my $steps = 0;
    my $tick = sub { $gap->() if ++$steps > 200_000 };    # Endlosschleife: Luecke statt Haenger
    # Zahlwert wie awk (fuehrende Zahl, sonst 0) und Ausgabe einer Rechnung (OFMT %.6g)
    my $num = sub { ( $_[0] // '' ) =~ /\A\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)/ ? $1 + 0 : 0 };
    my $fmt = sub {    # %d nur, wo es den Wert traegt: mit 32-Bit-IV kippt es ab 2**31, dann %.0f
        my ($v) = @_;
        return sprintf( '%.6g', $v ) unless $v == int($v) && abs($v) < 1e16;
        my $d = sprintf( '%d', $v );
        return $d == $v ? $d : sprintf( '%.0f', $v );
    };
    my $isnum = sub { defined $_[0] && $_[0] =~ /\A\s*[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?\s*\z/ };
    my $truth = sub { my ($v) = @_; !defined $v || !length $v ? 0 : $isnum->($v) ? ( $num->($v) != 0 ? 1 : 0 ) : 1 };
    my %rxc;
    my $rx = sub { my ($p) = @_; $rxc{$p} //= eval { qr/$p/s } // $gap->() };
    my $para;    # RS="": Saetze durch Leerzeilen getrennt
    my $splitf = sub {
        my ( $str, $fs ) = @_;
        return () unless length $str;
        return split( ' ', $str ) if $fs eq ' ';
        return split( //, $str ) if $fs eq '';
        return split( /\Q$fs\E/, $str, -1 ) if length $fs == 1;
        return split( $rx->($fs), $str, -1 );
    };
    my $resplit = sub {    # bei RS="" trennt gawk auch an Zeilenwechseln, mawk nicht: Luecke
        $gap->() if $para && $rec =~ /\n/ && $var{FS} ne ' ' && $var{FS} ne "\n";
        @fld = $splitf->( $rec, $var{FS} );
    };
    my $getf = sub { my $n = int $_[0]; $n == 0 ? $rec : $n < 0 ? '' : $fld[ $n - 1 ] // '' };
    my $setf = sub {
        my ( $n, $v ) = @_;
        $n = int $n;
        if ( $n == 0 ) { $rec = $v; $resplit->(); return }
        $gap->() if $n < 0;
        $fld[$_] //= '' for 0 .. $n - 1;
        $fld[ $n - 1 ] = $v;
        $rec = join $var{OFS}, @fld;
    };
    # Eingabe: die Dateien einzeln (FNR, FILENAME) oder stdin; Saetze erst beim ersten Lesen,
    # nach dem RS, das dann gilt
    my @in = $opt && $opt->{files} && @{ $opt->{files} } ? map { [ $_->[0], _awk_lines( $_->[1] ) ] } @{ $opt->{files} } : ( [ undef, $lines ] );
    my ( @recs, $loaded, $ri );
    my $next_rec = sub {
        if ( !$loaded ) {
            $loaded = 1;
            $gap->() unless $var{RS} eq "\n" || $var{RS} eq '';
            $para = $var{RS} eq '';
            for my $k ( 0 .. $#in ) {
                if ( !$para ) { push @recs, map { [ $k, $_ ] } @{ $in[$k][1] }; next }
                my @p;
                for my $l ( @{ $in[$k][1] }, '' ) {
                    if ( $l ne '' ) { push @p, $l; next }
                    push @recs, [ $k, join "\n", @p ] if @p;
                    @p = ();
                }
            }
            $ri = 0;
        }
        return unless $ri < @recs;
        my ( $k, $text ) = @{ $recs[ $ri++ ] };
        if ( $k != $cur ) { ( $cur, $fnr, $fname, $stdin_name ) = ( $k, 0, $in[$k][0] // '', !defined $in[$k][0] ) }
        $nr++;
        $fnr++;
        return ( 1, $text );
    };
    my $setv = sub {
        my ( $n, $v ) = @_;
        $gap->() if $n eq 'RS' && $loaded && $v ne $var{RS};    # RS mitten im Lesen
        $var{$n} = $v;
    };

    my $i = 0;
    my $peek = sub { my $k = $t[$i]; $k && ( @_ ? $k->[0] eq 'op' && $k->[1] eq $_[0] : 1 ) };
    my $kw   = sub { my $k = $t[$i]; $k && $k->[0] eq 'name' && $k->[1] eq $_[0] };
    my $take = sub { die "awk\n" unless $peek->(@_); $t[ $i++ ] };
    my $skipnl = sub { $i++ while $t[$i] && $t[$i][0] eq 'op' && $t[$i][1] eq ';' && $t[$i][2] };
    # Uebersetzungszustand: print ohne >, in einer Schleife, in einer Regel (fuer next)
    my ( $no_gt, $loops, $in_rule ) = ( 0, 0, 0 );
    # Linke Seiten (Variable, a[k], $N) und nicht gesetzte Variablen, je Code
    # (@keep haelt diese Codes am Leben: ihre Adresse ist der Schluessel)
    # %sty: Codes, deren Wert ein Text ist (Literal, Verkettung, Textfunktion): wahr, wenn nicht leer,
    # verglichen als Text
    # %dyn: Codes, deren Wert je nach Lauf ein Text ist — eine Variable oder ein Element, zuletzt
    # aus einem Text zugewiesen (%vs, %as), ein ?: ueber einen Text-Zweig; wie mawk: x = "0" ist wahr
    my ( %lv, %un, %reo, %sty, %dyn, %vs, %as, @keep );
    my $isstr = sub { my ($c) = @_; $sty{"$c"} || $dyn{"$c"} && $dyn{"$c"}->() ? 1 : 0 };
    my $test = sub { my ($c) = @_; my $v = $c->(); $isstr->($c) ? ( length $v ? 1 : 0 ) : $truth->($v) };
    my $text = sub { my ($c) = @_; $sty{"$c"} = 1; push @keep, $c; $c };
    my ( $expr, $tern, $or, $cmp, $atom, $prim, $concat, $sum );
    my $fnargs = sub {    # ( a, b, … ): /re/ allein bleibt als Muster verwendbar
        $take->('(');
        my @p;
        until ( $peek->(')') ) {
            if ( $t[$i] && $t[$i][0] eq 're' && $t[ $i + 1 ] && $t[ $i + 1 ][0] eq 'op' && $t[ $i + 1 ][1] =~ /\A[,)]\z/ ) {
                my $src = $t[ $i++ ][1];
                my $re  = eval { qr/$src/s } // die "awk\n";
                my $c   = sub { $rec =~ $re ? 1 : 0 };
                $reo{"$c"} = $re;
                push @keep, $c;
                push @p, $c;
            }
            else { push @p, $expr->() }
            last unless $peek->(',');
            $i++;
        }
        $take->(')');
        return @p;
    };
    my $reof = sub { my ($c) = @_; my $re = $reo{"$c"}; $re ? sub {$re} : sub { $rx->( $c->() ) } };
    my $sprintf = sub {    # Umwandlungen wie awk: Zahl fuer %d/%f…, Zeichen fuer %c
        my ( $f, @v ) = @_;
        my $o = '';
        while ( length $f ) {
            if ( $f =~ s/\A([^%]+)// ) { $o .= $1; next }
            if ( $f =~ s/\A%%// ) { $o .= '%'; next }
            $f =~ s/\A%([-+ #0]*)(\*|\d+)?(?:\.(\*|\d*))?([diouxXeEfFgGcs])// or $gap->();
            my ( $fl, $w, $p, $c ) = ( $1, $2, $3, $4 );
            for ( $w, $p ) { next unless defined $_ && $_ eq '*'; $gap->() unless @v; $_ = int $num->( shift @v ) }
            $gap->() unless @v;    # zu wenige Argumente: Laufzeitfehler bei mawk wie gawk
            my $x = shift @v;
            my $spec = '%' . $fl . ( $w // '' );
            my $prec = defined $p ? ".$p" : '';
            if ( $c eq 'c' ) {
                if ( $isnum->($x) ) { my $n = int $num->($x); $gap->() if $n < 1 || $n > 255; $x = chr $n }
                else { $gap->() unless length $x; $x = substr $x, 0, 1 }
                $o .= sprintf $spec . $prec . 's', $x;
            }
            elsif ( $c eq 's' ) { $o .= sprintf $spec . $prec . 's', $x }
            elsif ( $c =~ /[diouxX]/ ) {
                my $n = int $num->($x);
                my $d = $c eq 'i' ? 'd' : $c;
                if ( $d eq 'd' && sprintf( '%d', $n ) != $n ) {    # 32-Bit-IV: %.0f traegt bis 2**53
                    $gap->() if length $prec || abs $n >= 2**53;
                    $o .= sprintf $spec . '.0f', $n;
                }
                else { $o .= sprintf $spec . $prec . $d, $n }
            }
            else { $o .= sprintf $spec . $prec . $c, $num->($x) }
        }
        return $o;
    };
    my $subst = sub {    # sub/gsub: & ist der Treffer, \& ein &, \\& ein \ und der Treffer
        my ( $global, $re, $repl, $str ) = @_;
        my $put = sub { my ($m) = @_; my $r = $repl; $r =~ s/(\\\\&|\\&|&)/ $1 eq '&' ? $m : $1 eq '\\&' ? '&' : "\\$m" /ge; $r };
        my ( $o, $at, $n, $end, $len ) = ( '', 0, 0, -1, length $str );
        while ( $at <= $len ) {
            pos($str) = $at;
            last unless $str =~ /$re/g;
            my ( $ms, $me ) = ( $-[0], $+[0] );
            if ( $ms == $me && $ms == $end ) {    # leerer Treffer direkt nach einem Treffer: weiter
                last if $ms >= $len;
                $o .= substr( $str, $at, $ms - $at + 1 );
                $at = $ms + 1;
                next;
            }
            $o .= substr( $str, $at, $ms - $at ) . $put->( substr( $str, $ms, $me - $ms ) );
            $n++;
            if ( $me == $ms ) { $o .= substr( $str, $ms, 1 ) if $ms < $len; $at = $ms + 1 }
            else { $at = $end = $me }
            last unless $global;
        }
        $o .= substr( $str, $at ) if $at <= $len;
        return ( $n, $o );
    };
    my $lvalue = sub { my ($c) = @_; $lv{"$c"} // die "awk\n" };
    my $recv = sub { ( sub {$rec}, sub { $rec = $_[0]; $resplit->() } ) };    # $0 als linke Seite

    # Werte: Zahl oder Text wie awk (strnum: Felder, die wie Zahlen aussehen)
    $atom = sub {
        my $k = $t[$i] or die "awk\n";
        if ( $k->[0] eq 'op' ) {
            my $o = $k->[1];
            $i++;
            if ( $o eq '(' ) {
                my $save = $no_gt;
                $no_gt = 0;
                my $e = $expr->();
                $take->(')');
                $no_gt = $save;
                return $e;
            }
            if ( $o eq '!' ) { my $e = $prim->(); return sub { $test->( $e ) ? 0 : 1 } }
            if ( $o eq '-' ) { my $e = $prim->(); return sub { $fmt->( -$num->( $e->() ) ) } }
            if ( $o eq '+' ) { my $e = $prim->(); return sub { $fmt->( $num->( $e->() ) ) } }
            if ( $o eq '++' || $o eq '--' ) {
                my $b = $lvalue->( $atom->() );
                my $d = $o eq '++' ? 1 : -1;
                return sub { my ( $g, $st ) = $b->(); my $v = $fmt->( $num->( $g->() ) + $d ); $st->($v); $v };
            }
            if ( $o eq '$' ) {
                my $n = $t[$i] or die "awk\n";
                my $e;
                if ( $n->[0] eq 'num' ) { $i++; my $f = $n->[1]; $e = sub {$f} }
                elsif ( $n->[0] eq 'name' || $n->[0] eq 'op' && $n->[1] =~ /\A[(\$]\z/ ) { $e = $atom->() }
                else { die "awk\n" }
                my $c = sub { $getf->( $num->( $e->() ) ) };
                $lv{"$c"} = sub { my $f = $num->( $e->() ); ( sub { $getf->($f) }, sub { $setf->( $f, $_[0] ) } ) };
                push @keep, $c;
                return $c;
            }
            die "awk\n";
        }
        $i++;
        if ( $k->[0] eq 'num' ) { my $v = $fmt->( $k->[1] + 0 ); return sub {$v} }
        if ( $k->[0] eq 'str' ) { my $v = $k->[1]; return $text->( sub {$v} ) }
        if ( $k->[0] eq 're' ) { my $re = eval { qr/$k->[1]/s } // die "awk\n"; return sub { $rec =~ $re ? 1 : 0 } }
        my $n = $k->[1];
        die "awk\n" if $n =~ /\A(?:in|if|else|for|while|do|next|nextfile|exit|function|func|return|delete|break|continue|print|printf|BEGIN|END|BEGINFILE|ENDFILE|switch|case|default|ENVIRON|ARGV|ARGC|PROCINFO|CONVFMT|OFMT)\z/;
        if ( $n eq 'getline' ) {    # getline [var] aus der Eingabe; < datei: Luecke
            my $b;
            $b = $lvalue->( $atom->() ) if $peek->('$') || $t[$i] && $t[$i][0] eq 'name' && $t[$i][1] !~ /\A(?:in|getline)\z/;
            die "awk\n" if $peek->('<');
            return sub {
                my ( $got, $text ) = $next_rec->();
                return 0 unless $got;
                if   ($b) { ( $b->() )[1]->($text) }
                else      { $rec = $text; $resplit->() }
                return 1;
            };
        }
        if ( $n eq 'length' ) {    # length, length(), length(ausdruck), length(array)
            return sub { length $rec } unless $peek->('(');
            $i++;
            if ( $peek->(')') ) { $i++; return sub { length $rec } }
            my $an = $t[$i][0] eq 'name' && $t[ $i + 1 ] && $t[ $i + 1 ][1] eq ')' ? $t[$i][1] : undef;
            my $e = $expr->();
            $take->(')');
            return sub { defined $an && $arr{$an} ? scalar keys %{ $arr{$an} } : length $e->() };
        }
        if ( $n eq 'split' && $peek->('(') ) {    # split(s, a [, sep])
            $i++;
            my $se = $expr->();
            $take->(',');
            my $an = $t[$i] && $t[$i][0] eq 'name' ? $t[ $i++ ][1] : die "awk\n";
            my $sep;
            if ( $peek->(',') ) {
                $i++;
                if ( $t[$i] && $t[$i][0] eq 're' ) { my $src = $t[ $i++ ][1]; my $re = eval { qr/$src/s } // die "awk\n"; $sep = sub {$re} }
                else { my $e = $expr->(); $sep = sub { $e->() } }
            }
            $take->(')');
            return sub {
                my $str = $se->();
                my $sp  = $sep ? $sep->() : $var{FS};
                my @p   = ref $sp ? ( length $str ? split( $sp, $str, -1 ) : () ) : $splitf->( $str, $sp );
                $arr{$an} = { map { ( $_ + 1 => $p[$_] ) } 0 .. $#p };
                delete $as{$an};
                return scalar @p;
            };
        }
        if ( $n =~ /\A(?:int|tolower|toupper|substr|index|match|sub|gsub|sprintf)\z/ && $peek->('(') ) {
            my @p = $fnargs->();
            return sub { int $num->( $p[0]->() ) } if $n eq 'int' && @p == 1;
            return $text->( sub { lc $p[0]->() } ) if $n eq 'tolower' && @p == 1;
            return $text->( sub { uc $p[0]->() } ) if $n eq 'toupper' && @p == 1;
            if ( $n eq 'substr' && ( @p == 2 || @p == 3 ) ) {
                return $text->( sub {
                    my ( $str, $m ) = ( $p[0]->() // '', int( $num->( $p[1]->() ) + 0.5 ) );
                    my $len = @p == 3 ? int( $num->( $p[2]->() ) + 0.5 ) : length($str) + 1;
                    my ( $from, $to ) = ( $m < 1 ? 1 : $m, $m + $len - 1 );    # wie POSIX awk: 1-basiert, gekappt
                    $to = length $str if $to > length $str;
                    return $to < $from ? '' : substr( $str, $from - 1, $to - $from + 1 );
                } );
            }
            return sub { index( $p[0]->(), $p[1]->() ) + 1 } if $n eq 'index' && @p == 2;
            if ( $n eq 'match' && @p == 2 ) {
                my $re = $reof->( $p[1] );
                return sub {
                    my $str = $p[0]->();
                    my ( $st, $len ) = $str =~ $re->() ? ( $-[0] + 1, $+[0] - $-[0] ) : ( 0, -1 );
                    @var{qw( RSTART RLENGTH )} = ( $st, $len );
                    return $st;
                };
            }
            if ( ( $n eq 'sub' || $n eq 'gsub' ) && ( @p == 2 || @p == 3 ) ) {
                my $re = $reof->( $p[0] );
                my $b = @p == 3 ? $lvalue->( $p[2] ) : $recv;
                return sub {
                    my ( $r, $repl ) = ( $re->(), $p[1]->() );
                    my ( $g, $st ) = $b->();
                    my ( $cnt, $new ) = $subst->( $n eq 'gsub', $r, $repl, $g->() );
                    $st->( $new, 1 ) if $cnt;
                    return $cnt;
                };
            }
            return $text->( sub { $sprintf->( map { $_->() } @p ) } ) if $n eq 'sprintf' && @p;
            die "awk\n";
        }
        die "awk\n" if $peek->('(');    # andere Funktionen: Luecke
        return sub {$nr}  if $n eq 'NR';
        return sub {$fnr} if $n eq 'FNR';
        return sub { scalar @fld } if $n eq 'NF';
        return sub { $gap->() if $stdin_name; $fname } if $n eq 'FILENAME';    # stdin: gawk "", mawk "-"
        if ( $peek->('[') ) {    # Array-Element
            $i++;
            my $ke = $expr->();
            $take->(']');
            # ein Bezug legt das Element an wie in awk (k in a gilt danach), noch ohne Wert
            my $last;
            my $c = sub { my $key = $ke->(); $last = $key; $arr{$n}{$key} = undef unless exists $arr{$n}{$key}; $arr{$n}{$key} // '' };
            $lv{"$c"} = sub {
                my $key = $ke->();
                ( sub { $arr{$n}{$key} // '' }, sub { $arr{$n}{$key} = $_[0]; $_[1] ? ( $as{$n}{$key} = 1 ) : delete $as{$n}{$key} } );
            };
            $dyn{"$c"} = sub { defined $last && $as{$n}{$last} };
            $un{"$c"} = sub { !defined( ( $arr{$n} || {} )->{ $ke->() } ) };
            push @keep, $c;
            return $c;
        }
        my $c = sub { $var{$n} // '' };    # nicht gesetzt: "" bzw. 0 wie awk
        $lv{"$c"} = sub { ( $c, sub { $setv->( $n, $_[0] ); $vs{$n} = $_[1] ? 1 : 0 } ) };
        $dyn{"$c"} = sub { $vs{$n} };
        $un{"$c"} = sub { !exists $var{$n} };
        push @keep, $c;
        return $c;
    };
    $prim = sub {    # $atom mit nachgestelltem ++/--
        my $c = $atom->();
        return $c unless ( $peek->('++') || $peek->('--') ) && $lv{"$c"};
        my $b = $lv{"$c"};
        my $d = $t[ $i++ ][1] eq '++' ? 1 : -1;
        return sub { my ( $g, $st ) = $b->(); my $v = $fmt->( $num->( $g->() ) ); $st->( $fmt->( $v + $d ) ); $v };
    };
    # Rechnen: * / % vor + -
    my $prod = sub {
        my $l = $prim->();
        while ( my $k = $t[$i] ) {
            last unless $k->[0] eq 'op' && $k->[1] =~ m{\A[*/%]\z};
            $i++;
            my ( $op, $a, $b ) = ( $k->[1], $l, $prim->() );
            $l = sub {
                my ( $x, $y ) = ( $num->( $a->() ), $num->( $b->() ) );
                die "awk: cmd. line:1: fatal: division by zero attempted\n" if $op ne '*' && $y == 0;
                $fmt->( $op eq '*' ? $x * $y : $op eq '/' ? $x / $y : $x - $y * int( $x / $y ) );
            };
        }
        return $l;
    };
    $sum = sub {
        my $l = $prod->();
        while ( my $k = $t[$i] ) {
            last unless $k->[0] eq 'op' && $k->[1] =~ /\A[+-]\z/;
            $i++;
            my ( $op, $a, $b ) = ( $k->[1], $l, $prod->() );
            $l = sub { my ( $x, $y ) = ( $num->( $a->() ), $num->( $b->() ) ); $fmt->( $op eq '+' ? $x + $y : $x - $y ) };
        }
        return $l;
    };
    $concat = sub {
        my @e = ( $sum->() );
        while ( my $k = $t[$i] ) {
            last if $k->[0] eq 'op' && $k->[1] !~ /\A[\$(]\z/;
            last if $k->[0] eq 'name' && $k->[1] =~ /\A(?:print|printf|in|if|else|for|while|do|getline|next|exit|delete|break|continue)\z/;
            push @e, $sum->();
        }
        return $e[0] if @e == 1;
        return $text->( sub { join '', map { $_->() } @e } );
    };
    $cmp = sub {
        my $l = $concat->();
        if ( $t[$i] && $t[$i][0] eq 'name' && $t[$i][1] eq 'in' ) {    # (schluessel in array)
            $i++;
            my $an = ( $t[ $i++ ] // die "awk\n" )->[1];
            return sub { exists( ( $arr{$an} || {} )->{ $l->() } ) ? 1 : 0 };
        }
        my $k = $t[$i];
        return $l unless $k && $k->[0] eq 'op' && $k->[1] =~ /\A(?:==|!=|<=|>=|<|>|~|!~)\z/ && !( $no_gt && $k->[1] eq '>' );
        my $op = $k->[1];
        $i++;
        if ( $op eq '~' || $op eq '!~' ) {
            my $r = $t[$i];
            my $re;
            if ( $r && $r->[0] eq 're' ) { $i++; $re = eval { qr/$r->[1]/s } // die "awk\n" }
            else { my $e = $concat->(); return sub { my $m = $l->() =~ $rx->( $e->() ) ? 1 : 0; $op eq '~' ? $m : 1 - $m } }
            return sub { my $m = $l->() =~ $re ? 1 : 0; $op eq '~' ? $m : 1 - $m };
        }
        my $rt = $concat->();
        my ( $ul, $ur ) = ( $un{"$l"}, $un{"$rt"} );    # nicht gesetzt: gleich 0 und ""
        return sub {
            my ( $x, $y ) = ( $l->(), $rt->() );
            my ( $sl, $sr ) = ( $isstr->($l), $isstr->($rt) );
            my ( $nx, $ny ) = ( !$sl && ( $isnum->($x) || $ul && $ul->() ), !$sr && ( $isnum->($y) || $ur && $ur->() ) );
            my $c = $nx && $ny ? ( $num->($x) <=> $num->($y) ) : ( "$x" cmp "$y" );
            ( $op eq '==' ? $c == 0 : $op eq '!=' ? $c != 0 : $op eq '<' ? $c < 0 : $op eq '<=' ? $c <= 0 : $op eq '>' ? $c > 0 : $c >= 0 ) ? 1 : 0;
        };
    };
    my $and = sub {
        my @e = ( $cmp->() );
        while ( $peek->('&&') ) { $i++; push @e, $cmp->() }
        return @e == 1 ? $e[0] : sub { for my $f (@e) { return 0 unless $test->( $f ) } 1 };
    };
    $or = sub {
        my @e = ( $and->() );
        while ( $peek->('||') ) { $i++; push @e, $and->() }
        return @e == 1 ? $e[0] : sub { for my $f (@e) { return 1 if $test->( $f ) } 0 };
    };
    $tern = sub {
        my $c = $or->();
        return $c unless $peek->('?');
        $i++;
        my $y = $expr->();
        $take->(':');
        my $z = $tern->();
        my $last;
        my $f = sub { $last = $test->( $c ) ? $y : $z; $last->() };
        $dyn{"$f"} = sub { $last && $isstr->($last) };
        push @keep, $f;
        return $f;
    };
    $expr = sub {    # Zuweisung: rechtsassoziativ, als Ausdruck mit dem neuen Wert
        my $l = $tern->();
        my $k = $t[$i];
        return $l unless $k && $k->[0] eq 'op' && $k->[1] =~ /\A(?:=|\+=|-=|\*=|\/=|%=)\z/;
        my $b  = $lvalue->($l);
        my $op = $k->[1];
        $i++;
        my $r = $expr->();
        my $f = sub {
            my ( $g, $st ) = $b->();
            my $v = $r->();
            if ( $op ne '=' ) {
                my ( $x, $y ) = ( $num->( $g->() ), $num->($v) );
                die "awk: cmd. line:1: fatal: division by zero attempted\n" if ( $op eq '/=' || $op eq '%=' ) && $y == 0;
                $v = $fmt->( $op eq '+=' ? $x + $y : $op eq '-=' ? $x - $y : $op eq '*=' ? $x * $y : $op eq '/=' ? $x / $y : $x - $y * int( $x / $y ) );
            }
            $st->( $v, $op eq '=' && $isstr->($r) );
            return $v;
        };
        $dyn{"$f"} = sub { $op eq '=' && $isstr->($r) };
        push @keep, $f;
        return $f;
    };

    # Anweisungen: jede ist ein Code, der in $out schreibt; next, exit, break und continue
    # springen per die
    my $loop = sub {    # ein Durchlauf des Rumpfs: '' / 'break' / 'continue'
        my ($body) = @_;
        $tick->();
        return '' if eval { $body->(); 1 };
        my $e = $@;
        return $e->{ctl} if ref $e eq 'HASH' && $e->{ctl} =~ /\A(?:break|continue)\z/;
        die $e;
    };
    my $simple_end = sub { die "awk\n" if $t[$i] && !$peek->(';') && !$peek->('}') && !$kw->('else') };    # print > datei, print | befehl …
    my ( $stmt, $block );
    $block = sub {
        my @st;
        while ( $t[$i] && !$peek->('}') ) {
            if ( $peek->(';') ) { $i++; next }
            push @st, $stmt->();
        }
        return sub { $_->() for @st; return };
    };
    my $body = sub { $skipnl->(); $loops++; my $b = $stmt->(); $loops--; $b };
    $stmt = sub {
        my $k = $t[$i] or die "awk\n";
        if ( $peek->(';') ) { $i++; return sub {return} }
        if ( $peek->('{') ) { $i++; my $b = $block->(); $take->('}'); return $b }
        my $w = $k->[0] eq 'name' ? $k->[1] : '';
        if ( $w eq 'if' ) {
            $i++;
            $take->('(');
            my $c = $expr->();
            $take->(')');
            $skipnl->();
            my $then = $stmt->();
            my $save = $i;
            $i++ while $peek->(';');
            my $else;
            if ( $kw->('else') ) { $i++; $skipnl->(); $else = $stmt->() }
            else { $i = $save }
            return sub { $test->( $c ) ? $then->() : $else ? $else->() : (); return };
        }
        if ( $w eq 'for' && $t[ $i + 1 ] && $t[ $i + 1 ][1] eq '(' && $t[ $i + 2 ] && $t[ $i + 2 ][0] eq 'name'
            && $t[ $i + 3 ] && $t[ $i + 3 ][0] eq 'name' && $t[ $i + 3 ][1] eq 'in' && $t[ $i + 5 ] && $t[ $i + 5 ][1] eq ')' ) {
            $i += 2;
            my $kv = $t[ $i++ ][1];
            $i++;
            my $an = $t[ $i++ ][1];
            $take->(')');
            my $each = $body->();
            return sub {
                my @keys = keys %{ $arr{$an} || {} };
                @keys = ( grep { !/\A-?\d+(?:\.\d+)?\z/ } @keys ) ? sort @keys : sort { $a <=> $b } @keys;
                for my $key (@keys) {
                    $setv->( $kv, $key );
                    $vs{$kv} = 1;
                    last if $loop->($each) eq 'break';
                }
                return;
            };
        }
        if ( $w eq 'for' ) {    # for (anfang; bedingung; schritt)
            $i++;
            $take->('(');
            my $init = $peek->(';') ? undef : $expr->();
            $take->(';');
            my $c = $peek->(';') ? undef : $expr->();
            $take->(';');
            my $step = $peek->(')') ? undef : $expr->();
            $take->(')');
            my $b = $body->();
            return sub {
                $init->() if $init;
                while ( !$c || $test->( $c ) ) {
                    last if $loop->($b) eq 'break';
                    $step->() if $step;
                }
                return;
            };
        }
        if ( $w eq 'while' ) {
            $i++;
            $take->('(');
            my $c = $expr->();
            $take->(')');
            my $b = $body->();
            return sub { while ( $test->( $c ) ) { last if $loop->($b) eq 'break' } return };
        }
        if ( $w eq 'do' ) {
            $i++;
            my $b = $body->();
            $i++ while $peek->(';');
            die "awk\n" unless $kw->('while');
            $i++;
            $take->('(');
            my $c = $expr->();
            $take->(')');
            $simple_end->();
            return sub { while (1) { last if $loop->($b) eq 'break'; last unless $test->( $c ) } return };
        }
        if ( $w eq 'print' || $w eq 'printf' ) {
            $i++;
            my @items;
            my $at = $i;
            if ( $peek->('(') ) {    # print( a, b ) / printf( fmt, … )
                $i++;
                my @p = eval { my @x = ( $expr->() ); while ( $peek->(',') ) { $i++; push @x, $expr->() } $take->(')'); @x };
                if ( @p && ( !$t[$i] || $peek->(';') || $peek->('}') ) ) { @items = @p } else { $i = $at }
            }
            if ( !@items && $t[$i] && !$peek->(';') && !$peek->('}') ) {
                $no_gt = 1;
                push @items, $expr->();
                while ( $peek->(',') ) { $i++; $no_gt = 1; push @items, $expr->() }
                $no_gt = 0;
            }
            $simple_end->();
            return sub {
                my @v = map { $_->() } @items;
                $out .= $w eq 'printf' ? $sprintf->( shift(@v) // '', @v ) : @v ? join( $var{OFS}, @v ) . $var{ORS} : $rec . $var{ORS};
                return;
            };
        }
        if ( $w eq 'next' ) { die "awk\n" unless $in_rule; $i++; $simple_end->(); return sub { die { ctl => 'next' } } }
        if ( $w eq 'break' || $w eq 'continue' ) { die "awk\n" unless $loops; $i++; $simple_end->(); return sub { die { ctl => $w } } }
        if ( $w eq 'exit' ) {
            $i++;
            my $e = !$t[$i] || $peek->(';') || $peek->('}') ? undef : $expr->();
            $simple_end->();
            return sub { die { ctl => 'exit', code => $e ? int $num->( $e->() ) : undef } };
        }
        if ( $w eq 'delete' ) {    # delete a[k] / delete a
            $i++;
            my $an = $t[$i] && $t[$i][0] eq 'name' ? $t[ $i++ ][1] : die "awk\n";
            my $ke;
            if ( $peek->('[') ) { $i++; $ke = $expr->(); $take->(']') }
            $simple_end->();
            return sub {
                if ($ke) { my $k = $ke->(); delete( ( $arr{$an} || {} )->{$k} ); delete( ( $as{$an} || {} )->{$k} ) }
                else     { delete $arr{$an}; delete $as{$an} }
                return;
            };
        }
        my $e = $expr->();
        $simple_end->();
        return sub { $e->(); return };
    };
    my ( @rules, @begin, @end );
    my $ok = eval {
        while ( $i < @t ) {
            if ( $peek->(';') ) { $i++; next }
            if ( $t[$i][0] eq 'name' && $t[$i][1] =~ /\A(BEGIN|END)\z/ ) {
                my $which = $1;
                $i++;
                $take->('{');
                $in_rule = 0;
                my $b = $block->();
                $take->('}');
                push @{ $which eq 'BEGIN' ? \@begin : \@end }, $b;
                next;
            }
            my ( $pat, $pat2 ) = $peek->('{') ? () : ( $expr->() );
            if ( $pat && $peek->(',') ) { $i++; $pat2 = $expr->() }    # Bereich: muster1, muster2
            my $act;
            if ( $peek->('{') ) { $i++; $in_rule = 1; $act = $block->(); $take->('}') }
            push @rules, [ $pat, $act, $pat2, 0 ];
            $i++ while $peek->(';');
        }
        1;
    };
    return (undef) unless $ok;
    my $code;
    my $ctl = sub { my ($e) = @_; ref $e eq 'HASH' ? $e->{ctl} : '' };
    my $special = sub {    # BEGIN/END: bis exit; 1, wenn exit kam
        my ($b) = @_;
        return 0 if eval { $b->(); 1 };
        my $e = $@;
        die $e unless $ctl->($e) eq 'exit';
        $code = $e->{code} // $code;
        return 1;
    };
    my $run = eval {
        my $exit;
        for my $b (@begin) { $exit = $special->($b) and last }
        if ( !$exit && ( @rules || @end ) ) {    # nur BEGIN: awk liest keine Eingabe
            REC: while ( my ( $got, $text ) = $next_rec->() ) {
                $rec = $text;
                $resplit->();
                for my $r (@rules) {
                    my ( $pat, $act, $pat2 ) = @$r;
                    next if eval {
                        my $fire;
                        if ( !$pat2 ) { $fire = !$pat || $test->( $pat ) }
                        elsif ( $r->[3] ) { $fire = 1; $r->[3] = 0 if $test->( $pat2 ) }
                        elsif ( $test->( $pat ) ) { $fire = 1; $r->[3] = $test->( $pat2 ) ? 0 : 1 }
                        if ($fire) { $act ? $act->() : ( $out .= $rec . $var{ORS} ) }
                        1;
                    };
                    my $e = $@;
                    next REC if $ctl->($e) eq 'next';
                    die $e unless $ctl->($e) eq 'exit';
                    $code = $e->{code} // $code;
                    last REC;
                }
            }
        }
        for my $b (@end) { last if $special->($b) }    # END: der letzte Satz und NR bleiben
        1;
    };
    if ( !$run ) {
        my $e = $@;
        return (undef) if ref $e;    # Luecke
        $e =~ s/\s+\z//;
        return ( $out . $e, 0 );
    }
    $code //= 0;
    return (undef) unless $code == 0 || $code == 1;    # anderer Exit-Status: traegt der Filter nicht
    $out =~ s/\n\z//;
    return ( $out, $code ? 0 : 1 );
}

# tr [-c|-C] [-d] [-s] SATZ1 [SATZ2] wie GNU tr: Escapes, Bereiche a-z, Klassen
# [:alpha:] …; SATZ2 wird mit seinem letzten Zeichen aufgefuellt. [=c=] und [c*n]: Luecke.
my %TR_CLASS = (
    alpha => qr/[[:alpha:]]/, digit => qr/[0-9]/, alnum => qr/[[:alnum:]]/, upper => qr/[A-Z]/, lower => qr/[a-z]/,
    space => qr/\s/, blank => qr/[ \t]/, punct => qr/[[:punct:]]/, print => qr/[^\x00-\x1f\x7f]/,
    graph => qr/[^\x00-\x20\x7f]/, cntrl => qr/[\x00-\x1f\x7f]/, xdigit => qr/[0-9A-Fa-f]/,
);

sub _tr_set {
    my ($s) = @_;
    my %esc = ( n => "\n", t => "\t", r => "\r", '\\' => '\\', a => "\a", b => "\b", f => "\f", v => "\x0b" );
    my @c;
    my $i = 0;
    while ( $i < length $s ) {
        if ( substr( $s, $i ) =~ /\A\[:(\w+):\]/ ) {
            my $re = $TR_CLASS{$1} // return;
            push @c, grep { $_ =~ $re } map { chr } 0 .. 127;
            $i += length "[:$1:]";
            next;
        }
        return if substr( $s, $i ) =~ /\A\[(?:=.=|.\*\d*\])/;
        my $c = substr( $s, $i, 1 );
        if ( $c eq '\\' && $i + 1 < length $s ) {
            my $n = substr( $s, $i + 1 );
            if ( $n =~ /\A([0-7]{1,3})/ ) { $c = chr oct $1; $i += 1 + length $1 }
            else { $c = $esc{ substr( $n, 0, 1 ) } // substr( $n, 0, 1 ); $i += 2 }
        }
        else { $i++ }
        if ( substr( $s, $i, 1 ) eq '-' && $i + 1 < length $s ) {    # Bereich
            my $to = substr( $s, $i + 1, 1 );
            $i += 2;
            if ( $to eq '\\' ) { my $n = substr( $s, $i, 1 ); $to = $esc{$n} // $n; $i++ }
            return if ord $to < ord $c;
            push @c, map { chr } ord($c) .. ord($to);
            next;
        }
        push @c, $c;
    }
    return \@c;
}

sub _tr {
    my ( $text, @a ) = @_;
    my ( %o, @sets );
    for my $x (@a) {
        if ( $x =~ /\A-([cCdst]+)\z/ ) { $o{ $_ eq 'C' ? 'c' : $_ } = 1 for split //, $1 }
        elsif ( $x =~ /\A--/ ) { return (undef) }
        else { push @sets, $x }
    }
    return ( 'tr: missing operand', 0 ) unless @sets;
    my $s1 = _tr_set( $sets[0] ) // return (undef);
    my $s2 = defined $sets[1] ? _tr_set( $sets[1] ) // return (undef) : undef;
    my %in1 = map { $_ => 1 } @$s1;
    my $m1 = $o{c} ? sub { !$in1{ $_[0] } } : sub { $in1{ $_[0] } };
    my @out;
    if ( $o{d} ) {
        @out = grep { !$m1->($_) } split //, $text;
    }
    elsif ( $s2 && !$o{d} ) {
        return ( 'tr: when not truncating set1, string2 must be non-empty', 0 ) unless @$s2;
        my %map;
        if ( $o{c} ) { %map = () }
        else { $map{ $s1->[$_] } //= $s2->[ $_ < @$s2 ? $_ : -1 ] for 0 .. $#$s1 }
        @out = map { $o{c} ? ( $m1->($_) ? $s2->[-1] : $_ ) : exists $map{$_} ? $map{$_} : $_ } split //, $text;
    }
    elsif ( $o{s} ) { @out = split //, $text }
    else { return ( "tr: missing operand after '$sets[0]'", 0 ) }
    if ( $o{s} ) {    # Wiederholungen aus dem letzten Satz zusammenziehen
        my %sq = map { $_ => 1 } @{ $s2 && !$o{d} ? $s2 : $s1 };
        my $msq = $s2 && !$o{d} ? sub { $sq{ $_[0] } } : $m1;
        my @z;
        for (@out) { push @z, $_ unless @z && $z[-1] eq $_ && $msq->($_) }
        @out = @z;
    }
    return ( join( '', @out ), 1 );
}

=func filter_output

  my $text = filter_output( $text, [ 'grep', '-i', 'wg0' ] );
  my $text = filter_output( $all, [ 'awk', 'NR==FNR{…}', '/a', '/b' ],
      { files => [ [ '/a', $text_a ], [ '/b', $text_b ] ] } );

Applies a filter command of a pipe: C<grep> (C<-i>, C<-v>, C<-E>, C<-F>,
C<-w>, C<-c>), C<head>/C<tail> (C<-n N>, C<-N>, C<-n -N>, C<-n +N>, C<-c N>), C<wc>
(C<-l>/C<-w>/C<-m>/C<-c>, combined), C<sort> (C<-n>,
C<-r>, C<-u>), C<uniq> (C<-c>, C<-d>, C<-u>), C<cut> (C<-d>, C<-f>, C<-c>), C<awk>,
C<tr> (ranges, classes, C<-c>/C<-d>/C<-s>), C<fold> (C<-w N>, C<-s>), C<cat>.
Returns C<( $text, $ok )>, or C<( undef )> when the
command (or this program of it) is not modelled here.

The optional third argument names the input files of the command, each as
C<[ name, text ]> in command-line order; C<awk> reads them one by one (C<FNR>,
C<FILENAME>, C<NR==FNR>), the other filters ignore it and read C<$text>.

C<awk> answers like mawk, the awk of Debian: C<-F>, C<-v>; C<BEGIN>, C<END>, patterns
and range patterns (C</a/,/b/>, C</a/,0>); expressions with C<== != E<lt> E<lt>= E<gt> E<gt>=>
(number or string like awk; an unset variable equals both C<0> and C<"">; a variable or
element assigned from a string stays a string, so C<x = "0"> is true), C<~>/C<!~> with
C</re/> or a string, C<&&>, C<||>, C<!>, C<?:>, C<in>, concatenation, arithmetic
C<+ - * / %>; C<NR>, C<NF>, C<FNR>, C<FILENAME>, C<FS>, C<OFS>, C<ORS>, C<RS>, C<RSTART>,
C<RLENGTH>, C<SUBSEP>, C<$N>, C<$expr>; variables and arrays (C<a[k]>, C<k in a>); assignments
as expressions C<= += -= *= /= %= ++ -->, also to C<$N> and C<$0> (rebuilt with OFS or
split again); statements C<if/else>, C<for (;;)>, C<for (k in a)> (keys in sorted order),
C<while>, C<do … while>, C<break>, C<continue>, C<next>, C<exit [0|1]>, C<delete a[k]>,
C<delete a>, C<getline> and C<getline var> from the input, C<print> (comma as OFS),
C<printf>; functions C<length>, C<int>, C<substr>, C<tolower>, C<toupper>, C<index>,
C<split>, C<sub>, C<gsub> (C<&>, C<\&>, C<\\&> as in POSIX), C<match>, C<sprintf>; C<RS="">
(paragraph mode). Unquoted LF or CRLF inside action blocks separates statements only where
the grammar permits (it is whitespace after C<else>, C<do>, a comma, C<&&>/C<||>, other
operators, or inside parentheses/brackets, and before C<else> or an opening block).

A gap (C<undef>) for the rest: redirections (C<E<gt>>, C<E<gt>E<gt>>, C<|>),
C<getline E<lt> file>, C<cmd | getline>, C<-f progfile>, other functions (C<system>,
C<close>, C<rand>, user functions …), C<ENVIRON>/C<ARGV>, multi-dimensional subscripts, an
exit status other than 0 and 1, C<RS> other than newline or C<"">, a loop past 200000
rounds, a C<printf> short of arguments; and where GNU awk and mawk answer differently:
C<FILENAME> on standard input, C<RS=""> with an C<FS> other than blank or newline on a
record of several lines.

=cut

# Grundlegender regulaerer Ausdruck (grep ohne -E) als Perl: \| \( \) \+ \? \{ \} sind
# besonders, ohne \ stehen | ( ) + ? { } fuer sich
sub _bre {
    my ($p) = @_;
    my $out = '';
    while ( $p =~ /\G(?:\\(.)|([|()+?{}])|(.))/gcs ) {
        if    ( defined $1 ) { my $c = $1; $out .= $c =~ /\A[|()+?{}]\z/ ? $c : "\\$c" }
        elsif ( defined $2 ) { $out .= "\\$2" }
        else                 { $out .= $3 }
    }
    return $out;
}

sub filter_output {
    my ( $text, $argv, $opt ) = @_;
    my ( $cmd, @a ) = @$argv;
    my @lines = length $text ? split /\n/, $text, -1 : ();
    pop @lines if @lines && $lines[-1] eq '';
    if ( $cmd eq 'grep' || $cmd eq 'egrep' ) {
        my %f;
        my @pat;
        my %n = ( A => 0, B => 0 );
        while (@a) {
            my $x = shift @a;
            if ( $x =~ /\A-([ivEFwcnHhs]*)([ABCm])(\d*)\z/ ) {
                my ( $fl, $o, $num ) = ( $1, $2, $3 );
                $f{$_} = 1 for split //, $fl;
                my $v = length $num ? $num : shift(@a) // 0;
                $v = $v =~ /\A(\d+)\z/ ? 0 + $1 : 0;
                if    ( $o eq 'C' ) { @n{qw( A B )} = ( $v, $v ) }
                elsif ( $o eq 'm' ) { $n{m} = $v }
                else                { $n{$o} = $v }
                $f{ctx} = 1 if $o ne 'm';
                next;
            }
            if ( $x =~ /\A-([ivEFwcnHhs]+)\z/ ) { $f{$_} = 1 for split //, $1; next }
            if ( $x eq '-e' ) { push @pat, shift @a; next }
            push @pat, $x;
        }
        return ( "Usage: grep [OPTION]... PATTERNS [FILE]...", 0 ) unless @pat;
        my @re = map {
            my $p = $_;
            $p = quotemeta $p if $f{F};
            $p = _bre($p) unless $f{E} || $f{F} || $cmd eq 'egrep';    # BRE: \| ist Alternative, { steht fuer sich
            $p = "\\b$p\\b" if $f{w};
            my $re = eval { $f{i} ? qr/$p/i : qr/$p/ };
            $re // qr/\Q$_\E/;
        } @pat;
        my @idx = grep { my $l = $lines[$_]; my $m = grep { $l =~ $_ } @re; $f{v} ? !$m : $m } 0 .. $#lines;
        @idx = @idx[ 0 .. $n{m} - 1 ] if defined $n{m} && @idx > $n{m};
        return ( scalar(@idx), @idx ? 1 : 0 ) if $f{c};
        my %hit = map { $_ => 1 } @idx;
        my ( @out, $last );
        for my $i ( $f{ctx} ? ( map { ( $_ - $n{B} < 0 ? 0 : $_ - $n{B} ) .. ( $_ + $n{A} > $#lines ? $#lines : $_ + $n{A} ) } @idx ) : @idx ) {
            next if defined $last && $i <= $last;
            push @out, '--' if $f{ctx} && defined $last && $i > $last + 1;
            push @out, ( $f{n} ? ( $i + 1 ) . ( $hit{$i} ? ':' : '-' ) : '' ) . $lines[$i];
            $last = $i;
        }
        return ( join( "\n", @out ), @idx ? 1 : 0 );
    }
    if ( $cmd eq 'head' || $cmd eq 'tail' ) {
        my $n = 10;
        while (@a) {
            my $x = shift @a;
            if    ( $x eq '-n' || $x eq '--lines' ) { $n = shift(@a) // 10 }
            elsif ( $x =~ /\A(?:-n|--lines=)([-+]?\d+)\z/ || $x =~ /\A-(\d+)\z/ ) { $n = $1 }
            elsif ( $x =~ /\A-c(\d*)\z/ ) {    # Bytes statt Zeilen: -cN oder -c N
                my $c = length $1 ? $1 : shift(@a) // 0;
                $c = 0 + ( $c =~ /(\d+)/ ? $1 : 0 );
                return ( $cmd eq 'head' ? substr( $text, 0, $c ) : substr( $text, length($text) > $c ? -$c : 0 ), 1 );
            }
        }
        return ( "$cmd: invalid number of lines: '$n'", 0 ) unless $n =~ /\A([-+]?)(\d+)\z/;
        my ( $sg, $k ) = ( $1, 0 + $2 );
        my @l;
        if ( $cmd eq 'head' ) {    # head -n -K: alles ausser den letzten K
            my $last = $sg eq '-' ? @lines - $k - 1 : ( $k < @lines ? $k : @lines ) - 1;
            @l = @lines[ 0 .. $last ];
        }
        else {                     # tail -n +K: ab Zeile K
            @l = $sg eq '+' ? @lines[ ( $k > 0 ? $k - 1 : 0 ) .. $#lines ] : @lines[ ( @lines > $k ? @lines - $k : 0 ) .. $#lines ];
        }
        return ( join( "\n", @l ), 1 );
    }
    return ( scalar(@lines), 1 ) if $cmd eq 'wc' && "@a" eq '-l';
    if ( $cmd eq 'wc' && !grep { !/\A-[lcwm]+\z/ } @a ) {    # wc -l/-c/-w/-m, kombiniert bzw. alle; Bytes genau (aus einer Pipe ohne letztes Zeilenende)
        my $nw = () = $text =~ /\S+/g;
        my %n = ( l => scalar(@lines), w => $nw, m => length $text, c => length Encode::encode( 'UTF-8', $text ) );
        my @want = @a ? map { /\A-(\w+)\z/ ? split //, $1 : () } @a : qw( l w c );
        return ( join( ' ', map { $n{$_} } grep { my $k = $_; grep { $_ eq $k } @want } qw( l w m c ) ), 1 );
    }
    if ( $cmd eq 'sort' ) {
        my %o = map { $_ => 1 } map { /\A-(\w+)\z/ ? split( //, $1 ) : () } @a;
        my %u = ( K => 1024, M => 1024**2, G => 1024**3, T => 1024**4 );
        my $hv = sub { my ( $x, $s ) = $_[0] =~ /(-?\d+(?:\.\d+)?)([KMGT]?)/; $x //= 0; $s ? $x * $u{$s} : $x };
        my @s = $o{h} ? sort { $hv->($a) <=> $hv->($b) } @lines
            : $o{n} ? sort { ( ( $a =~ /(-?\d+)/ )[0] // 0 ) <=> ( ( $b =~ /(-?\d+)/ )[0] // 0 ) } @lines
            :         sort @lines;
        @s = reverse @s if $o{r};
        if ( $o{u} ) { my %seen; @s = grep { !$seen{$_}++ } @s }
        return ( join( "\n", @s ), 1 );
    }
    if ( $cmd eq 'uniq' ) {    # -c zaehlt (wie GNU: %7d), -d nur doppelte, -u nur einzelne
        my %o;
        for (@a) { return (undef) unless /\A-([cdu]+)\z/; $o{$_} = 1 for split //, $1 }
        my @u;
        for (@lines) { if ( @u && $u[-1][0] eq $_ ) { $u[-1][1]++ } else { push @u, [ $_, 1 ] } }
        @u = grep { $_->[1] > 1 } @u if $o{d};
        @u = grep { $_->[1] == 1 } @u if $o{u};
        return ( join( "\n", map { $o{c} ? sprintf( '%7d %s', $_->[1], $_->[0] ) : $_->[0] } @u ), 1 );
    }
    return _cut( \@lines, @a ) if $cmd eq 'cut';
    return _awk( \@lines, $opt, @a ) if $cmd eq 'awk';
    return _tr( join( "\n", @lines ), @a ) if $cmd eq 'tr';
    if ( $cmd eq 'fold' ) {    # fold [-b] [-s] [-w N]: Zeilen auf N Zeichen umbrechen
        my ( $w, $sp ) = ( 80, 0 );
        while (@a) {
            my $x = shift @a;
            if    ( $x =~ /\A-w(\d+)\z/ || $x =~ /\A--width=(\d+)\z/ ) { $w = $1 }
            elsif ( $x eq '-w' ) { $w = shift(@a) // '' }
            elsif ( $x =~ /\A-(\d+)\z/ ) { $w = $1 }
            elsif ( $x =~ /\A-[bs]+\z/ ) { $sp = 1 if $x =~ /s/ }
            else { return (undef) }
        }
        return ( "fold: invalid number of columns: '$w'", 0 ) unless $w =~ /\A\d+\z/ && $w > 0;
        my @o;
        for my $l (@lines) {
            my $r = $l;
            while ( length $r > $w ) {
                my $cut = $w;
                if ( $sp && substr( $r, 0, $w ) =~ /.*\s/s ) { $cut = $+[0] }
                push @o, substr( $r, 0, $cut );
                $r = substr( $r, $cut );
            }
            push @o, $r;
        }
        return ( join( "\n", @o ), 1 );
    }
    return ( $text, 1 ) if $cmd eq 'cat' && !@a;
    return _json_tool( $text, @a[ 2 .. $#a ] ) if $cmd =~ m{\A(?:/usr/bin/)?python3\z} && @a >= 2 && "@a[0,1]" eq '-m json.tool';
    return (undef);
}

# python3 -m json.tool [--sort-keys] [--indent N] [--no-ensure-ascii]: Reihenfolge der Schluessel
# bleibt, Einrueckung 4, Nicht-ASCII als \uXXXX. Was nicht als JSON lesbar ist: undef (ausser leer).
sub _json_tool {
    my ( $text, @o ) = @_;
    my ( $sort, $ind, $ascii ) = ( 0, 4, 1 );
    while (@o) {
        my $x = shift @o;
        if    ( $x eq '--sort-keys' )       { $sort  = 1 }
        elsif ( $x eq '--no-ensure-ascii' ) { $ascii = 0 }
        elsif ( $x eq '--indent' && ( $o[0] // '' ) =~ /\A\d+\z/ ) { $ind = shift @o }
        elsif ( $x =~ /\A--indent=(\d+)\z/ ) { $ind = $1 }
        else  { return (undef) }
    }
    return ( 'Expecting value: line 1 column 1 (char 0)', 0 ) if $text !~ /\S/;
    my $ws = sub { $text =~ /\G\s*/gc };
    my $val;
    $val = sub {
        $ws->();
        if ( $text =~ /\G\{/gc ) {
            my @kv;
            $ws->();
            return [ obj => \@kv ] if $text =~ /\G\}/gc;
            while (1) {
                my $k = $val->() // return;
                return unless $k->[0] eq 'str';
                $ws->();
                $text =~ /\G:/gc or return;
                my $v = $val->() // return;
                push @kv, [ $k, $v ];
                $ws->();
                next if $text =~ /\G,/gc;
                last if $text =~ /\G\}/gc;
                return;
            }
            return [ obj => \@kv ];
        }
        if ( $text =~ /\G\[/gc ) {
            my @l;
            $ws->();
            return [ arr => \@l ] if $text =~ /\G\]/gc;
            while (1) {
                push @l, $val->() // return;
                $ws->();
                next if $text =~ /\G,/gc;
                last if $text =~ /\G\]/gc;
                return;
            }
            return [ arr => \@l ];
        }
        if ( $text =~ /\G"((?:[^"\\\x00-\x1f]|\\["\\\/bfnrt]|\\u[0-9a-fA-F]{4})*)"/gc ) {
            my $s = $1;
            $s =~ s/\\u([dD][89abAB][0-9a-fA-F]{2})\\u([dD][c-fC-F][0-9a-fA-F]{2})/chr( 0x10000 + ( hex($1) - 0xD800 ) * 0x400 + hex($2) - 0xDC00 )/ge;
            my %esc = ( b => "\b", f => "\f", n => "\n", r => "\r", t => "\t" );
            $s =~ s/\\(?:u([0-9a-fA-F]{4})|(.))/defined $1 ? chr hex $1 : $esc{$2} \/\/ $2/ge;
            return [ str => $s ];
        }
        return [ lit => $1 ] if $text =~ /\G(-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?|true|false|null)/gc;
        return;
    };
    my $doc = $val->() // return (undef);
    $ws->();
    return (undef) if ( pos($text) // 0 ) != length $text;
    my $q = sub {
        my $s = shift;
        $s =~ s/(["\\])/\\$1/g;
        $s =~ s/\n/\\n/g;
        $s =~ s/\r/\\r/g;
        $s =~ s/\t/\\t/g;
        $s =~ s/\x08/\\b/g;
        $s =~ s/\f/\\f/g;
        $s =~ s/([\x00-\x1f])/sprintf '\\u%04x', ord $1/ge;
        $s =~ s/([^\x00-\x7f])/_u16( ord $1 )/ge if $ascii;
        return qq{"$s"};
    };
    my $out;
    $out = sub {
        my ( $n, $d ) = @_;
        my $pad = ' ' x ( $ind * ( $d + 1 ) );
        my $end = ' ' x ( $ind * $d );
        return $n->[1] if $n->[0] eq 'lit';
        return $q->( $n->[1] ) if $n->[0] eq 'str';
        if ( $n->[0] eq 'arr' ) {
            return '[]' unless @{ $n->[1] };
            return "[\n" . join( ",\n", map { $pad . $out->( $_, $d + 1 ) } @{ $n->[1] } ) . "\n$end]";
        }
        my @kv = @{ $n->[1] };
        return '{}' unless @kv;
        @kv = sort { $a->[0][1] cmp $b->[0][1] } @kv if $sort;
        return "{\n" . join( ",\n", map { $pad . $q->( $_->[0][1] ) . ': ' . $out->( $_->[1], $d + 1 ) } @kv ) . "\n$end}";
    };
    return ( $out->( $doc, 0 ), 1 );
}

sub _u16 {
    my ($c) = @_;
    return sprintf '\\u%04x', $c if $c <= 0xFFFF;
    $c -= 0x10000;
    return sprintf '\\u%04x\\u%04x', 0xD800 + ( $c >> 10 ), 0xDC00 + ( $c & 0x3FF );
}

1;
