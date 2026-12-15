#!/usr/bin/env perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Holmgang::TestSim qw( run_command );

# Zeilenwechsel im Block bleiben dort Leerraum, wo awk einen Ausdruck oder einen
# else-Zweig fortsetzt. Die drei Eingabezeilen erreichen den verschachtelten
# then-Zweig, den verschachtelten else-Zweig und den äußeren else-Zweig.
my @rows = (
    'inner pass',
    'inner fail',
    'outer pass',
);
my $input = join '\n', @rows, '';
my $expected = join "\n",
    'nested-then pass',
    'nested-else fail',
    'outer-else pass';

for my $ending ( [ 'LF', "\n" ], [ 'CRLF', "\r\n" ] ) {
    my ( $name, $nl ) = @$ending;
    my $program = join $nl,
        '{',
        '  ready = $1 == "inner" &&',
        '          ($2 == "pass" || $2 == "fail")',
        '  special = $1 == "alpha" ||',
        '            $2 == "pass"',
        '  if (ready) {',
        '    if (special) {',
        '      print "nested-then",',
        '            $2',
        '    } else',
        '    {',
        '      print "nested-else",',
        '            $2',
        '    }',
        '  } else',
        '  {',
        '    print "outer-else",',
        '          $2',
        '  }',
        '}';
    my $command = "printf '$input' | awk '$program'";

    my ( $out, $ok, $gap ) = run_command( { host => { type => 'linux' } }, 'host', $command );

    ok( $ok, "awk block with $name continuations succeeds" ) or diag $out;
    is( $gap, undef, "$name continuations are not a simulation gap" );
    is( $out, $expected, "$name keeps commas, &&, ||, else and nested blocks intact" );
}

# Die bisherige Semikolonform bleibt dieselbe Sprache und liefert dieselbe
# Ausgabe wie die mehrzeilige Fassung.
my $semicolon_program = q{{ ready = $1 == "inner" && ($2 == "pass" || $2 == "fail"); special = $1 == "alpha" || $2 == "pass"; if (ready) { if (special) { print "nested-then", $2; } else { print "nested-else", $2; } } else { print "outer-else", $2; } }};
my ( $semicolon_out, $semicolon_ok, $semicolon_gap ) = run_command(
    { host => { type => 'linux' } },
    'host',
    "printf '$input' | awk '$semicolon_program'",
);

ok( $semicolon_ok, 'awk block with semicolon-separated statements succeeds' ) or diag $semicolon_out;
is( $semicolon_gap, undef, 'semicolon-separated awk statements are not a simulation gap' );
is( $semicolon_out, $expected, 'semicolon-separated form keeps both if branches and nested blocks' );

done_testing;
