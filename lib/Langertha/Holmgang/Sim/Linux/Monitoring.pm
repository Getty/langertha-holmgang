package Langertha::Holmgang::Sim::Linux::Monitoring;
# ABSTRACT: Monitoring on a simulated Linux server — checks Prometheus/Alertmanager, promtool, amtool

use strict;
use warnings;
use utf8;

use Digest::MD5 ();
use Encode ();
use JSON::MaybeXS ();
use Text::ParseWords ();
use Time::Local ();
use YAML::XS ();

our $VERSION = '0.003';

=synopsis

  # from the Linux simulator
  my ( $error, $reloaded ) = Langertha::Holmgang::Sim::Linux::Monitoring::service_check( $dev, $svc, 'prometheus' );
  my ( $out, $ok ) = Langertha::Holmgang::Sim::Linux::Monitoring::promtool( $dev, \@argv );
  my ( $out, $ok ) = Langertha::Holmgang::Sim::Linux::Monitoring::amtool( $dev, \@argv );
  my ( $body, $status ) = Langertha::Holmgang::Sim::Linux::Monitoring::http( $dev, 'GET', 9090, '/api/v1/rules', $run );

=description

Prometheus and Alertmanager on a device of type C<linux>. The services live under C<services> with
several files in C<config> (C<running> is then C<{ path => text }>) and
C<config_check: prometheus|alertmanager>; C<config_main> names the main file.

B<Prometheus>: The main file must be valid YAML; C<scrape_configs> with
C<job_name> (unique) and C<static_configs.targets> (C<host:port>);
C<rule_files> (patterns) load rule files: C<groups> with C<name> and C<rules>,
each rule C<alert> or C<record>, C<expr>, otherwise only C<for>, C<labels>,
C<annotations>, C<keep_firing_for>. An error prevents the start; on
C<reload> the old configuration stays and the journal shows
C<Error reloading config>. Loaded rule files are part of C<running>.

B<Alertmanager>: C<route> with C<receiver>; every receiver named in C<route> (also in
C<routes>) must be listed under C<receivers>.

B<promtool> C<check config|rules FILE…>, B<amtool> C<check-config FILE…> —
output like the real tools (amtool: C<Checking 'FILE'  SUCCESS> or C<  FAILED: …> on one
line, C<failed to validate N file(s)> at the end; a missing path fails before any check).
check-config counts the entries under C<templates> (patterns relative to the configuration's
directory) and, when there are any, reports C<  SUCCESS> for them: a pattern that matches
nothing is fine, every file it matches must surely parse as a Go template (actions closed,
blocks balanced, declared variables, Go's and Alertmanager's functions); anything else —
a character class, a file without text, a template the simulation cannot vouch for — is a gap.
What Alertmanager has loaded is kept per
receiver under the service's C<_routes> (effective C<repeat_interval>,
C<group_wait>, C<group_interval>, C<group_by>; subroutes inherit).
B<amtool config routes> [C<show>] prints the routing tree and C<amtool config
routes test [--verify.receivers=LIST] LABEL…> the receivers an alert reaches,
from C<--config.file> or else the configuration the Alertmanager under the URL runs (a
request like C<config show>); without either C<amtool: error: You have to specify one of
--config.file or --alertmanager.url flags.>; a config that does not load is an C<amtool: error>.
B<amtool silence add|query|expire> and C<amtool alert query> (with
C<--alertmanager.url> or F</etc/amtool/config.yml>, else C<required flag
--alertmanager.url not provided>; comment required; times RFC 3339 read like Go's
C<time.Parse>, with its error texts; an empty C<--start>/C<--end> counts as not given;
C<--duration> read like Prometheus' C<model.ParseDuration> — whole numbers of C<y> (365 days),
C<w>, C<d>, C<h>, C<m>, C<s>, C<ms>, the biggest unit first, with its error texts, 0 is
C<silence duration must be greater than 0>, a duration below one second a gap; device clock in
C<tz>, default the
local time of the device, CEST or CET): silences live under the service's C<silences>, each entry with
C<starts>/C<ends> (UTC), C<state> (pending|active|expired) and C<covers> — which
of the named label sets from C<alert_targets> they match; C<alerts> names the
firing alerts (C<alertname>, C<target>, optional C<summary> and C<since>, the start as
C<2026-10-24 06:58:12 UTC>). silence add checks its arguments before it connects; amtool
refuses only a start after the end, Alertmanager then a start not before the end and an end in
the past (C<[POST /silences][400] postSilencesBadRequest  Failed to create silence: …>).
silence expire sends one request per ID in order: an ID that is no UUID is
C<deleteSilence (status 422): {}>, an unknown one C<[404] deleteSilenceNotFound>; expiring sets
the end to now (a pending silence starts now too), an expired one stays as it is.
C<silence query -q> prints the IDs in the order of the API: active ones by end, pending ones by
start, expired ones the latest end first.
The request goes to C<http://localhost|127.0.0.1|[::1]> with an optional port and an optional
C</> at the end: a stopped
or missing Alertmanager, or another port than 9093, is C<amtool: error: Get|Post|Delete
"URL…": dial tcp ADDR: connect: connection refused> with the request amtool sends; another
host, https or a path is a gap.
B<amtool alert> [C<query>] and B<amtool silence> [C<query>] filter by matchers, the first
argument standing for C<alertname=…> when it is none: an alert matches on its labels (the
target's and C<alertname>, a missing one is empty), a silence only through a matcher of its
own with the same name, operator and value. C<alert query> lists the active alerts, with
C<-s>/C<--silenced> the silenced ones, with both flags both. Both print amtool's table:
every column as wide as its widest cell plus two, the last one too; C<alert query> with
C<Alertname>, C<Starts At>, C<Summary>, C<State> (C<active>, C<suppressed>) sorted by
start, C<silence query> with C<ID>, C<Matchers> (C<name="value">), C<Ends At>,
C<Created By>, C<Comment> sorted by end.
B<amtool config> [C<show>] prints the configuration the running Alertmanager loaded (from
C<running>, not the file) as Alertmanager 0.28 writes it, every default filled in; a key
beyond C<global.resolve_timeout>, C<route> (C<receiver>, C<group_by>, C<match>,
C<matchers>, C<continue>, C<routes>, the three intervals), C<inhibit_rules> (C<source_*>
and C<target_*> C<match>/C<matchers>, C<equal>), C<receivers> (C<name>, C<webhook_configs>
with only C<url>) and C<templates> is a gap. C<--version> prints amtool 0.28.1's version
block, C<--help>, C<-h>, C<help CMD…> and a bare C<amtool> the help of the command.
amtool's command line is read like amtool 0.28: global flags anywhere, every other
long flag only on its own command (C<alert query|add>, C<silence add|query|expire|import|update>,
C<check-config>, C<config show>, C<config routes show|test>), a value after C<=> or as the
next argument; short flags likewise per command, bundled (C<-as>) or with an attached
value (C<-d2h>). An unknown flag is C<amtool: error: unknown long flag '--x'> (C<unknown
short flag '-x'>), a value flag without a value C<amtool: error: expected argument for
flag '--x'>, an unknown command C<expected command but got "x">, an argument to C<config
show> or C<config routes> [C<show>] C<unexpected x>; an empty C<--alertmanager.url> is the default
C<http://localhost:9093>. A real flag the simulation does not evaluate (C<--output>,
C<--within>, C<--inhibited>, C<--receiver> …) is a gap, as are C<alert add>,
C<silence import|update>, C<cluster> and C<template>.

logrotate is modelled by L<Langertha::Holmgang::Sim::Linux::Logrotate>.

Pure functions on the state, neutral.

=cut

our @GAPS;

sub _file_text {
    my ( $dev, $p ) = @_;
    require Langertha::Holmgang::Sim::Linux;
    return Langertha::Holmgang::Sim::Linux::_file_text( $dev, $p );
}

sub _glob_files {
    my ( $dev, $pat ) = @_;
    return grep { defined _file_text( $dev, $_ ) } _glob_paths( $dev, $pat );
}

# every path under files the pattern matches (* and ?), also those without a text
sub _glob_paths {
    my ( $dev, $pat ) = @_;
    ( my $re = quotemeta $pat ) =~ s/\\\*/[^\/]*/g;
    $re =~ s/\\\?/[^\/]/g;
    return sort grep { /\A$re\z/ } keys %{ $dev->{files} || {} };
}

# YAML laden: ( daten ) oder ( undef, "yaml: line N: …" )
sub _yaml {
    my ($text) = @_;
    my $d = eval { YAML::XS::Load( utf8::is_utf8($text) ? Encode::encode( q{UTF-8}, $text ) : $text ) };
    return ($d) unless $@;
    my $e = "$@";
    my ($line) = $e =~ /line:\s*(\d+)/;
    my ($what) = $e =~ /YAML::XS::Load Error: The problem:\s*\n?\s*(.+?)(?:\n|$)/;
    $what //= 'did not find expected key';
    $what =~ s/\s+\z//;
    return ( undef, 'yaml: line ' . ( $line // 1 ) . ": $what" );
}

# Prometheus-Dauer ("90s", "1m30s", "2h") in Sekunden, undef wenn ungueltig
sub _dur {
    my ($s) = @_;
    return undef unless defined $s && $s =~ /\A(?:\d+(?:ms|s|m|h|d|w|y))+\z/;
    my %f = ( ms => 0.001, s => 1, m => 60, h => 3600, d => 86400, w => 604800, y => 31536000 );
    my $t = 0;
    $t += $1 * $f{$2} while $s =~ /(\d+)(ms|s|m|h|d|w|y)/g;
    return $t;
}

our %RULE_KEYS =map { $_ => 1 } qw( alert record expr for labels annotations keep_firing_for );

# Regeldatei pruefen: ( zahl der regeln ) oder ( undef, [ fehler ] )
sub _check_rules {
    my ( $path, $text ) = @_;
    my ( $d, $ye ) = _yaml($text);
    return ( undef, ["$path: $ye"] ) if $ye;
    return ( undef, ["$path: yaml: unmarshal errors: groups missing"] ) unless ref $d eq 'HASH' && ref $d->{groups} eq 'ARRAY';
    my ( $n, @e, %gn ) = (0);
    for my $g ( @{ $d->{groups} } ) {
        push @e, "$path: group name must not be empty" unless ref $g eq 'HASH' && defined $g->{name} && length $g->{name};
        next unless ref $g eq 'HASH';
        push @e, "$path: $g->{name}: repeated in the same file" if defined $g->{name} && $gn{ $g->{name} }++;
        for my $r ( @{ $g->{rules} || [] } ) {
            if ( ref $r ne 'HASH' ) { push @e, "$path: rule is not a map"; next }
            for my $k ( sort keys %$r ) { push @e, "$path: field $k not found in type rulefmt.RuleNode" unless $RULE_KEYS{$k} }
            push @e, "$path: group \"$g->{name}\", rule $n: one of 'record' or 'alert' must be set" unless defined $r->{alert} || defined $r->{record};
            push @e, "$path: group \"$g->{name}\", rule $n: field 'expr' must be set in rule" unless defined $r->{expr} && length $r->{expr};
            if ( defined $r->{expr} ) {
                my $x = $r->{expr};
                my $open = () = $x =~ /\(/g;
                my $close = () = $x =~ /\)/g;
                push @e, "$path: group \"$g->{name}\", rule $n, \"" . ( $r->{alert} // $r->{record} // '' ) . "\": could not parse expression: 1:1: parse error: unclosed left parenthesis"
                    if $open != $close;
            }
            if ( defined $r->{for} && $r->{for} !~ /\A\d+(?:ms|s|m|h|d|w|y)\z/ ) {
                push @e, "$path: group \"$g->{name}\", rule $n: not a valid duration string: \"$r->{for}\"";
            }
            $n++;
        }
    }
    return ( undef, \@e ) if @e;
    return ($n);
}

=func check_prometheus

  my ( $error, $rule_files, $rule_count ) = check_prometheus( $dev, $path );

=cut

sub check_prometheus {
    my ( $dev, $path ) = @_;
    my $text = _file_text( $dev, $path );
    return ( ["open $path: no such file or directory"], {} ) unless defined $text;
    my ( $d, $ye ) = _yaml($text);
    return ( ["parsing YAML file $path: $ye"], {} ) if $ye;
    return ( ["parsing YAML file $path: yaml: unmarshal errors: config is not a map"], {} ) unless ref $d eq 'HASH';
    my @e;
    my %known = map { $_ => 1 } qw( global scrape_configs rule_files alerting remote_write remote_read storage tracing scrape_config_files );
    push @e, "parsing YAML file $path: yaml: unmarshal errors: field $_ not found in type config.plain" for grep { !$known{$_} } sort keys %$d;
    my %jobs;
    my $g = ref $d->{global} eq 'HASH' ? $d->{global} : {};
    my $gi = _dur( $g->{scrape_interval} // '1m' );
    my $gt = _dur( $g->{scrape_timeout} // '10s' );
    for my $sc ( @{ $d->{scrape_configs} || [] } ) {
        my $j = ref $sc eq 'HASH' ? $sc->{job_name} : undef;
        if ( !defined $j || !length $j ) { push @e, "parsing YAML file $path: job_name is empty"; next }
        push @e, "parsing YAML file $path: found multiple scrape configs with job name \"$j\"" if $jobs{$j}++;
        my $iv = defined $sc->{scrape_interval} ? _dur( $sc->{scrape_interval} ) : $gi;
        my $to = defined $sc->{scrape_timeout} ? _dur( $sc->{scrape_timeout} ) : ( $gt > $iv ? $iv : $gt );
        for my $k (qw( scrape_interval scrape_timeout )) {
            push @e, "parsing YAML file $path: not a valid duration string: \"$sc->{$k}\"" if defined $sc->{$k} && !defined _dur( $sc->{$k} );
        }
        push @e, "parsing YAML file $path: scrape timeout greater than scrape interval for scrape config with job name \"$j\""
            if defined $iv && defined $to && $to > $iv;
        for my $s ( @{ $sc->{static_configs} || [] } ) {
            for my $t ( @{ ( ref $s eq 'HASH' ? $s->{targets} : undef ) || [] } ) {
                push @e, "parsing YAML file $path: \"$t\" is not a valid hostname" unless defined $t && $t =~ /\A[\w.\-\[\]:]+:\d+\z/;
            }
        }
    }
    my ( %rules, $nr );
    for my $pat ( @{ $d->{rule_files} || [] } ) {
        ( my $p = $pat ) =~ s{\A(?!/)}{ ( $path =~ m{\A(.*)/} )[0] . '/' }e;
        for my $f ( _glob_files( $dev, $p ) ) {
            my $t = _file_text( $dev, $f );
            my ( $n, $re ) = _check_rules( $f, $t );
            if ($re) { push @e, map {"loading groups failed: $_"} @$re; next }
            $rules{$f} = $t;
            $nr += $n;
        }
    }
    return ( \@e, \%rules, $nr // 0 );
}

=func check_alertmanager

  my $error = check_alertmanager( $dev, $path );

=cut

sub check_alertmanager {
    my ( $dev, $path ) = @_;
    my $text = _file_text( $dev, $path );
    return ["open $path: no such file or directory"] unless defined $text;
    return _am_check_text($text);
}

sub _am_check_text {
    my ($text) = @_;
    my ( $d, $ye ) = _yaml($text);
    return [$ye] if $ye;
    return ['no route provided in config'] unless ref $d eq 'HASH' && ref $d->{route} eq 'HASH';
    my %recv = map { ( ref $_ eq 'HASH' ? $_->{name} // '' : '' ) => 1 } @{ $d->{receivers} || [] };
    my @e;
    my $walk;
    $walk = sub {
        my ( $r, $top ) = @_;
        if ( defined $r->{receiver} ) { push @e, "undefined receiver \"$r->{receiver}\" used in route" unless $recv{ $r->{receiver} } }
        elsif ($top) { push @e, 'root route must specify a default receiver' }
        $walk->( $_, 0 ) for grep { ref $_ eq 'HASH' } @{ $r->{routes} || [] };
    };
    $walk->( $d->{route}, 1 );
    return \@e;
}

=func service_check

  my ( $journal_lines, $reloaded ) = service_check( $dev, $svc, 'prometheus'|'alertmanager' );

=cut

sub service_check {
    my ( $dev, $svc, $kind ) = @_;
    my $main = $svc->{config_main} // ( ref $svc->{config} ? $svc->{config}[0] : $svc->{config} );
    my $ts   = 'ts=2026-10-24T09:12:03.000Z';
    if ( $kind eq 'prometheus' ) {
        my ( $e, $rules ) = check_prometheus( $dev, $main );
        return ( [ map {qq{$ts caller=main.go:1150 level=error msg="Error reloading config" err="couldn't load configuration (--config.file=\\"$main\\"): $_"}} @$e ], {} ) if @$e;
        return ( [], $rules );
    }
    if ( $kind eq 'alertmanager' ) {
        my $e = check_alertmanager( $dev, $main );
        return ( [ map {qq{$ts caller=coordinator.go:118 level=error component=configuration msg="Loading configuration file failed" file=$main err="$_"}} @$e ], {} ) if @$e;
        $svc->{_routes} = _am_routes( _file_text( $dev, $main ) );
        return ( [], {} );
    }
    return ( [], {} );
}

=func http

  my ( $body, $status ) = http( $dev, 'GET'|'POST', $port, $path, $run );

The HTTP interface of Prometheus (9090) and Alertmanager (9093) on the
device, from the running configuration: C</-/healthy>, C</-/ready>,
C</api/v1/status/config>, C</api/v1/status/flags> (from the running start
options), C</api/v1/rules>, C</api/v1/alerts> (empty: no rule fires), C</api/v1/alertmanagers>
(the C<static_configs> under C<alerting.alertmanagers>, URL from C<scheme>,
C<path_prefix> and C<api_version>; another discovery or relabelling is a gap), C<POST /-/reload> (only with
C<--web.enable-lifecycle>, otherwise 403), C</api/v1/targets> and C</api/v1/query>
(below), Alertmanager C</api/v2/status>, C</api/v2/receivers>, C</api/v2/silences>,
C</api/v2/alerts> (receivers by the running route, C<suppressed> under an active
silence, C<?silenced=false>) and C<POST /-/reload>. Without a running service
C<$status> is 0 (connection refused); anything else is a gap (C<undef>).

B<Targets> are the C<static_configs> of the running configuration. A target's
health comes from the service's C<scrape_health> (C<< { 'host:port' => 'up' | error text } >>)
or else from C<$probe> (the simulator's connection probe); a target neither can
judge, another discovery or C<relabel_configs> make the answer a gap.

B<Queries> answer one selector C<name{label="v",…}>, optionally C<time() -> before
it and a comparison with a number after it. C<up> comes from the targets,
C<ALERTS> is empty (as C</api/v1/alerts>), every other name only from the
service's C<metrics> (exposition text, one C<name{labels} value> per line); a
name C<metrics> does not list, and any other PromQL, is a gap.

=cut

sub http {
    my ( $dev, $method, $port, $path, $run, $probe ) = @_;
    my $kind = $port == 9090 ? 'prometheus' : $port == 9093 ? 'alertmanager' : return;
    my ( $name, $svc ) = map { ( $_, $dev->{services}{$_} ) }
        grep { ( $dev->{services}{$_}{config_check} // '' ) eq $kind } sort keys %{ $dev->{services} || {} };
    return ( '', 0 ) unless $svc && $svc->{active};
    my $run_cfg = ref $svc->{running} eq 'HASH' ? $svc->{running} : {};
    my $main    = $svc->{config_main} // ( ref $svc->{config} ? $svc->{config}[0] : $svc->{config} );
    my %qs;
    if ( $path =~ s/\?(.*)//s ) {
        for my $kv ( split /&/, $1 ) {
            my ( $k, $v ) = map { my $x = $_ // ''; $x =~ tr/+/ /; $x =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge; $x } split /=/, $kv, 2;
            $qs{$k} = $v;
        }
    }
    my $js = sub { JSON::MaybeXS->new( canonical => 1 )->encode( { status => 'success', data => $_[0] } ) };
    if ( $kind eq 'prometheus' ) {
        return ( 'Prometheus Server is Healthy.', 200 ) if $path eq '/-/healthy';
        return ( 'Prometheus Server is Ready.',   200 ) if $path eq '/-/ready';
        if ( $path eq '/api/v1/targets' ) {
            my $t = _prom_targets( $dev, $svc, $run_cfg, $main, $probe ) or return;
            my @want = grep { ( $qs{state} // 'any' ) =~ /\A(?:any|active)\z/ } @$t;
            return ( $js->( { activeTargets => \@want, droppedTargets => [], droppedTargetCounts => {} } ), 200 );
        }
        if ( $path eq '/api/v1/query' ) {
            return ( JSON::MaybeXS->new( canonical => 1 )->encode( { status => 'error', errorType => 'bad_data',
                error => 'invalid parameter "query": 1:1: parse error: no expression found in input' } ), 400 )
                unless defined $qs{query} && $qs{query} =~ /\S/;
            my $r = _prom_query( $dev, $svc, $run_cfg, $main, $probe, $qs{query} ) or return;
            return ( $js->( { resultType => 'vector', result => $r } ), 200 );
        }
        if ( $path eq '/-/reload' ) {
            return ( 'Only POST or PUT requests allowed', 405 ) if $method ne 'POST';
            my $args = join ' ', map { $run_cfg->{$_} // '' } grep { m{\A/etc/default/} } keys %$run_cfg;
            return ( 'Lifecycle API is not enabled.', 403 ) unless $args =~ /--web\.enable-lifecycle/;
            my ( $o, $ok ) = $run->("systemctl reload $name");
            return ( $ok ? '' : "failed to reload config: $o", $ok ? 200 : 500 );
        }
        return ( $js->( { yaml => $run_cfg->{$main} // '' } ), 200 ) if $path eq '/api/v1/status/config';
        return ( $js->( _prom_flags($run_cfg) ), 200 ) if $path eq '/api/v1/status/flags';
        return ( $js->( { alerts => [] } ), 200 ) if $path eq '/api/v1/alerts';    # Regeln stehen auf inactive
        if ( $path eq '/api/v1/alertmanagers' ) {
            my $am = _prom_alertmanagers( $run_cfg->{$main} // '' ) or return;
            return ( $js->($am), 200 );
        }
        if ( $path eq '/api/v1/rules' ) {
            my @groups;
            for my $f ( sort grep { $_ ne $main && !m{\A/etc/default/} } keys %$run_cfg ) {
                my ($d) = _yaml( $run_cfg->{$f} );
                for my $g ( @{ ( ref $d eq 'HASH' ? $d->{groups} : undef ) || [] } ) {
                    my @r;
                    for my $x ( grep { ref $_ eq 'HASH' } @{ $g->{rules} || [] } ) {
                        my %r = ( name => $x->{alert} // $x->{record}, query => $x->{expr}, health => 'ok',
                            type => defined $x->{alert} ? 'alerting' : 'recording' );
                        %r = ( %r, duration => _dur( $x->{for} // '0s' ) // 0, labels => $x->{labels} // {},
                            annotations => $x->{annotations} // {}, state => 'inactive', alerts => [] ) if defined $x->{alert};
                        push @r, \%r;
                    }
                    push @groups, { name => $g->{name}, file => $f, interval => 15, rules => \@r };
                }
            }
            return ( $js->( { groups => \@groups } ), 200 );
        }
        return;
    }
    return ( 'OK', 200 ) if $path eq '/-/healthy' || $path eq '/-/ready';
    if ( $path eq '/-/reload' ) {    # bei Alertmanager immer offen
        return ( 'Only POST requests allowed', 405 ) if $method ne 'POST';
        my ( $o, $ok ) = $run->("systemctl reload $name");
        return ( $ok ? '' : "failed to reload config: $o", $ok ? 200 : 500 );
    }
    my $raw = sub { JSON::MaybeXS->new( canonical => 1 )->encode( $_[0] ) };
    if ( $path eq '/api/v2/status' ) {
        return ( $raw->( { config => { original => $run_cfg->{$main} // '' }, cluster => { status => 'disabled' } } ), 200 );
    }
    if ( $path eq '/api/v2/receivers' ) {
        my ($d) = _yaml( $run_cfg->{$main} // '' );
        return ( $raw->( [ map { { name => $_->{name} } } grep { ref $_ eq 'HASH' } @{ ( ref $d eq 'HASH' ? $d->{receivers} : undef ) || [] } ] ), 200 );
    }
    my $now = now_epoch($dev);
    my $sil = $svc->{silences} || [];
    $_ = _am_silence_view( $svc, $_, $now ) for @$sil;
    if ( $path eq '/api/v2/silences' ) {
        my @l = map {
            my $s = $_;
            { id => $s->{id}, createdBy => $s->{author}, comment => $s->{comment}, startsAt => $s->{starts}, endsAt => $s->{ends},
              updatedAt => _iso( $s->{_start} ), status => { state => $s->{state} },
              matchers => [ map { { name => $_->{name}, value => $_->{value}, isRegex => ( $_->{op} =~ /~/ ? \1 : \0 ), isEqual => ( $_->{op} =~ /!/ ? \0 : \1 ) } } @{ $s->{_matchers} || [] } ] }
        } @$sil;
        return ( $raw->( \@l ), 200 );
    }
    if ( $path eq '/api/v2/alerts' ) {
        my $t = $svc->{alert_targets} || {};
        my @l;
        for my $a ( @{ $svc->{alerts} || [] } ) {
            my $lab = { %{ $t->{ $a->{target} // '' } || {} }, alertname => $a->{alertname} };
            my @by = map { $_->{id} } grep { $_->{state} eq 'active' && _am_matches( $_->{_matchers}, $lab ) } @$sil;
            next if @by && ( $qs{silenced} // 'true' ) eq 'false';
            my ( $slug, $ok ) = _amtool_routes( $dev, [ 'test', map {"$_=$lab->{$_}"} sort keys %$lab ], 'http://localhost:9093' );
            return unless $ok;
            my $since = $a->{since} // '2026-10-24 06:58:12 UTC';
            $since =~ s/\A(\S+) (\S+) UTC\z/$1T$2Z/;
            push @l, { labels => $lab, annotations => { defined $a->{summary} ? ( summary => $a->{summary} ) : () },
                startsAt => $since, endsAt => _iso( $now + 240 ), updatedAt => _iso( $now - 60 ),
                receivers => [ map { { name => $_ } } split /,/, $slug ],
                status => { state => @by ? 'suppressed' : 'active', silencedBy => \@by, inhibitedBy => [] },
                fingerprint => substr( Digest::MD5::md5_hex( join ',', map {"$_=$lab->{$_}"} sort keys %$lab ), 0, 16 ) };
        }
        return ( $raw->( \@l ), 200 );
    }
    return;
}

# Ziele der laufenden Konfiguration wie /api/v1/targets: nur static_configs; Gesundheit aus der
# Verbindungsprobe des Simulators ($probe->(host, port): open|refused|timeout|unreach|nohost|noname).
# undef, wenn ein Ziel nicht sicher zu beurteilen ist (andere Discovery, relabel, unbekannte Probe).
sub _prom_targets {
    my ( $dev, $svc, $run_cfg, $main, $probe ) = @_;
    my $known = ref $svc->{scrape_health} eq q{HASH} ? $svc->{scrape_health} : {};
    my ($d) = _yaml( $run_cfg->{$main} // '' );
    return unless ref $d eq 'HASH';
    my $g = ref $d->{global} eq 'HASH' ? $d->{global} : {};
    my $now = now_epoch($dev);
    my @t;
    for my $sc ( grep { ref $_ eq 'HASH' } @{ $d->{scrape_configs} || [] } ) {
        return if grep { /_sd_configs\z|\Arelabel_configs\z/ } keys %$sc;
        my $job    = $sc->{job_name} // return;
        my $scheme = $sc->{scheme} // 'http';
        my $mpath  = $sc->{metrics_path} // '/metrics';
        my $int    = $sc->{scrape_interval} // $g->{scrape_interval} // '1m';
        my $to     = $sc->{scrape_timeout} // $g->{scrape_timeout} // '10s';
        for my $s ( grep { ref $_ eq 'HASH' } @{ $sc->{static_configs} || [] } ) {
            for my $inst ( @{ $s->{targets} || [] } ) {
                my ( $h, $p ) = $inst =~ /\A\[?([^\]\s]+?)\]?:(\d+)\z/ or return;
                my $url = "$scheme://$inst$mpath";
                my $st = exists $known->{$inst} ? ( $known->{$inst} eq q{up} ? q{open} : q{given} ) : $probe ? $probe->( $h, $p ) : undef;
                return unless defined $st;
                my $err = $st eq q{given} ? qq{Get "$url": $known->{$inst}} : $st eq 'open' ? '' : $st eq 'timeout' ? qq{Get "$url": context deadline exceeded}
                    : $st eq 'noname' ? qq{Get "$url": dial tcp: lookup $h on 127.0.0.53:53: no such host}
                    : qq{Get "$url": dial tcp $inst: connect: } . { refused => 'connection refused', unreach => 'network is unreachable', nohost => 'no route to host' }->{$st};
                my %lab = ( %{ ref $s->{labels} eq 'HASH' ? $s->{labels} : {} }, instance => $inst, job => $job );
                push @t, { discoveredLabels => { __address__ => $inst, __metrics_path__ => $mpath, __scheme__ => $scheme,
                        __scrape_interval__ => $int, __scrape_timeout__ => $to, job => $job },
                    labels => \%lab, scrapePool => $job, scrapeUrl => $url, globalUrl => $url, lastError => $err,
                    lastScrape => _iso( $now - 7 ), lastScrapeDuration => $st eq 'open' ? 0.004 : 0, health => $st eq 'open' ? 'up' : 'down',
                    scrapeInterval => $int, scrapeTimeout => $to };
            }
        }
    }
    return \@t;
}

# Alertmanager der laufenden Konfiguration wie /api/v1/alertmanagers: nur static_configs, die URL
# aus scheme, Ziel, path_prefix und api_version. undef bei anderer Discovery, relabel oder einem
# Ziel, dessen Form nicht sicher ist.
sub _prom_alertmanagers {
    my ($text) = @_;
    my ($d) = _yaml($text);
    return unless ref $d eq 'HASH';
    my @a;
    for my $am ( @{ ( ref $d->{alerting} eq 'HASH' ? $d->{alerting}{alertmanagers} : undef ) || [] } ) {
        return unless ref $am eq 'HASH';
        return if grep { /_sd_configs\z|relabel_configs\z/ } keys %$am;
        my $scheme = $am->{scheme} // 'http';
        my $api = $am->{api_version} // 'v2';
        return unless $scheme =~ /\Ahttps?\z/ && $api =~ /\Av[12]\z/;
        ( my $prefix = join '/', '', grep {length} split m{/+}, $am->{path_prefix} // '' ) =~ s{\A/\z}{};
        for my $s ( @{ $am->{static_configs} || [] } ) {
            return unless ref $s eq 'HASH';
            for my $t ( @{ $s->{targets} || [] } ) {
                return unless defined $t && $t =~ /\A(?:\[[^\]\s]+\]|[^\s:\/]+):\d+\z/;
                push @a, { url => "$scheme://$t$prefix/api/$api/alerts" };
            }
        }
    }
    return { activeAlertmanagers => \@a, droppedAlertmanagers => [] };
}

# Eine Sofortabfrage: nur ein Selektor NAME{matcher,…} mit optionalem Vergleich gegen eine Zahl.
# up aus den Zielen; ALERTS leer (keine Regel feuert); sonst die Reihen aus C<metrics> des Dienstes
# (Exposition: name{label="wert"} wert je Zeile). Ohne C<metrics>, bei anderer PromQL: undef (Luecke).
sub _prom_query {
    my ( $dev, $svc, $run_cfg, $main, $probe, $q ) = @_;
    $q =~ s/\A\s+|\s+\z//g;
    my ( $age, $name, $sel, $cmp, $num ) = $q =~ /\A(time\(\)\s*-\s*)?([a-zA-Z_:][\w:]*)?\s*(?:\{(.*)\})?\s*(?:(==|!=|>=|<=|>|<)\s*(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?))?\z/s or return;
    my @m;
    if ( defined $sel ) {
        my $rest = $sel;
        while ( $rest =~ s/\A\s*([A-Za-z_]\w*)\s*(=~|!~|!=|=)\s*"((?:[^"\\]|\\.)*)"\s*(?:,|\z)// ) { push @m, { name => $1, op => $2, value => $3 } }
        return if $rest =~ /\S/;
    }
    push @m, { name => '__name__', op => '=', value => $name } if defined $name;
    my ($nm) = map { $_->{value} } grep { $_->{name} eq '__name__' && $_->{op} eq '=' } @m;
    return unless defined $nm;
    my @series;    # [ labels, wert ]
    if ( $nm eq 'up' ) {
        my $t = _prom_targets( $dev, $svc, $run_cfg, $main, $probe ) or return;
        @series = map { [ { %{ $_->{labels} }, __name__ => 'up' }, $_->{health} eq 'up' ? 1 : 0 ] } @$t;
    }
    elsif ( $nm =~ /\AALERTS(?:_FOR_STATE)?\z/ ) { }
    else {
        return unless defined $svc->{metrics};
        for my $line ( split /\n/, $svc->{metrics} ) {
            next if $line =~ /\A\s*(?:#|\z)/;
            my ( $n, $l, $v ) = $line =~ /\A\s*([a-zA-Z_:][\w:]*)\s*(?:\{(.*)\})?\s+(\S+)\s*\z/ or return;
            my %lab = ( __name__ => $n );
            $lab{$1} = $2 while ( $l // '' ) =~ /([A-Za-z_]\w*)\s*=\s*"((?:[^"\\]|\\.)*)"/g;
            push @series, [ \%lab, $v ];
        }
        return unless grep { $_->[0]{__name__} eq $nm } @series;    # eine Reihe, die der Fall nicht nennt
    }
    my $now = now_epoch($dev);
    my %op = ( '==' => sub { $_[0] == $_[1] }, '!=' => sub { $_[0] != $_[1] }, '>' => sub { $_[0] > $_[1] },
        '<' => sub { $_[0] < $_[1] }, '>=' => sub { $_[0] >= $_[1] }, '<=' => sub { $_[0] <= $_[1] } );
    my @r;
    for my $s ( sort { join( ',', map {"$_=$a->[0]{$_}"} sort keys %{ $a->[0] } ) cmp join( ',', map {"$_=$b->[0]{$_}"} sort keys %{ $b->[0] } ) } @series ) {
        next unless _am_matches( \@m, $s->[0] );
        my $v = $age ? $now - $s->[1] : $s->[1];    # time() - x: Alter, ohne Namen
        next if defined $cmp && !$op{$cmp}->( $v, $num );
        my %lab = %{ $s->[0] };
        delete $lab{__name__} if $age;
        push @r, { metric => \%lab, value => [ $now, "$v" ] };
    }
    return \@r;
}

# Startoptionen, mit denen Prometheus laeuft (ARGS aus /etc/default/*), ueber den
# Standardwerten von Prometheus 2.x (Debian-Pfade). Werte sind Strings wie in der API.
my %PROM_FLAG_DEFAULT = (
    'config.file'                 => '/etc/prometheus/prometheus.yml',
    'storage.tsdb.path'           => '/var/lib/prometheus/metrics2/',
    'storage.tsdb.retention.time' => '0s',
    'storage.tsdb.retention.size' => '0B',
    'web.listen-address'          => '0.0.0.0:9090',
    'web.external-url'            => '',
    'web.enable-lifecycle'        => 'false',
    'web.enable-admin-api'        => 'false',
    'log.level'                   => 'info',
);

sub _prom_flags {
    my ($run_cfg) = @_;
    my %f = %PROM_FLAG_DEFAULT;
    for my $file ( sort grep { m{\A/etc/default/} } keys %$run_cfg ) {
        for my $line ( split /\n/, $run_cfg->{$file} // '' ) {
            next unless $line =~ /\A\s*ARGS=(.*)\z/;
            my $args = $1;    # Kopie: shellwords bekaeme $1 als Alias
            # die Shell entquotet ARGS="…", systemd teilt $ARGS an Leerraum
            my @w = split q{ }, join q{ }, Text::ParseWords::shellwords($args);
            while ( defined( my $w = shift @w ) ) {
                next unless $w =~ /\A--?(?:no-)?([\w.\-]+)(?:=(.*))?\z/s;
                my ( $k, $v ) = ( $1, $2 );
                if ( $w =~ /\A--?no-/ ) { $f{$k} = 'false'; next }
                $v //= @w && $w[0] !~ /\A-/ && ( $f{$k} // '' ) !~ /\A(?:true|false)\z/ ? shift @w : 'true';
                $f{$k} = $v;
            }
        }
    }
    return \%f;
}

=func promtool

  my ( $out, $ok ) = promtool( $dev, \@argv );

=cut

sub promtool {
    my ( $dev, $av ) = @_;
    my @a = grep { !/\A--/ } @$av;
    my ( $cmd, $what, @files ) = @a;
    if ( ( $cmd // '' ) ne 'check' || ( $what // '' ) !~ /\A(?:config|rules)\z/ ) { push @GAPS, join( ' ', 'promtool', @$av ); return ( '', 0 ) }
    my ( @out, $ok );
    $ok = 1;
    for my $f (@files) {
        push @out, "Checking $f";
        if ( $what eq 'config' ) {
            my ( $e, $rules, $n ) = check_prometheus( $dev, $f );
            if (@$e) { push @out, map {"  FAILED: $_"} @$e; $ok = 0; push @out, ''; next }
            push @out, '  SUCCESS: ' . scalar( keys %$rules ) . ' rule files found', " SUCCESS: $f is valid prometheus config file syntax", '';
            for my $r ( sort keys %$rules ) { push @out, "Checking $r", "  SUCCESS: " . ( _check_rules( $r, $rules->{$r} ) )[0] . ' rules found', '' }
        }
        else {
            my $t = _file_text( $dev, $f );
            if ( !defined $t ) { push @out, "  FAILED:", "open $f: no such file or directory", ''; $ok = 0; next }
            my ( $n, $e ) = _check_rules( $f, $t );
            if ($e) { push @out, '  FAILED:', @$e, ''; $ok = 0; next }
            push @out, "  SUCCESS: $n rules found", '';
        }
    }
    pop @out while @out && $out[-1] eq '';
    return ( join( "\n", @out ), $ok );
}

=func amtool

  my ( $out, $ok ) = amtool( $dev, \@argv );

=cut

# Wirksame Einstellungen je Empfaenger: { empfaenger => { repeat_interval, group_wait,
# group_interval, group_by } } — Unterrouten erben, was sie nicht selbst setzen (erste Route je Empfaenger)
our %AM_ROUTE_DEFAULT = ( group_wait => '30s', group_interval => '5m', repeat_interval => '4h' );

sub _am_routes {
    my ($text) = @_;
    my ($d) = _yaml($text);
    my %out;
    my $walk;
    $walk = sub {
        my ( $r, $parent ) = @_;
        return unless ref $r eq 'HASH';
        my %eff = %$parent;
        for my $k (qw( receiver repeat_interval group_wait group_interval )) { $eff{$k} = $r->{$k} if defined $r->{$k} }
        $eff{group_by} = join( ',', @{ $r->{group_by} } ) if ref $r->{group_by} eq 'ARRAY';
        my %copy = %eff;
        $out{ $eff{receiver} } //= \%copy if defined $eff{receiver};
        $walk->( $_, \%eff ) for @{ $r->{routes} || [] };
    };
    $walk->( ref $d eq 'HASH' ? $d->{route} : undef, {%AM_ROUTE_DEFAULT} );
    return \%out;
}

=func now_epoch

  my $t = now_epoch($dev);

The device's clock as Unix time — the one clock of the Linux simulator: C<clock> (year
2026, local time of the device with daylight saving time, or the fixed offset C<tz>),
else the simulation's time.

=cut

sub now_epoch {
    my ($dev) = @_;
    return Langertha::Holmgang::Sim::Linux::_dev_now($dev);
}

# Go's time.Parse(time.RFC3339, VALUE), as amtool reads --start and --end: ( epoch ) or
# ( undef, Go's error text ). Go takes a one-digit hour and a fraction after . or ,
sub _go_rfc3339 {
    my ($v) = @_;
    my $q = _go_quote($v);
    my $cannot = sub { return ( undef, "parsing time $q as \"2006-01-02T15:04:05Z07:00\": cannot parse " . _go_quote( $_[0] ) . qq{ as "$_[1]"} ) };
    my $range  = sub { return ( undef, "parsing time $q: $_[0] out of range" ) };
    my $s = $v;
    my %t;
    $s =~ s/\A(\d{4})// or return $cannot->( $s, '2006' );
    $t{Y} = $1;
    # separator, layout element, key, range name, lowest, highest
    for my $el ( [ '-', '01', 'M', 'month', 1, 12 ], [ '-', '02', 'D' ], [ 'T', '15', 'h', 'hour', 0, 23 ], [ ':', '04', 'm', 'minute', 0, 59 ], [ ':', '05', 's', 'second', 0, 59 ] ) {
        my ( $sep, $elem, $k, $name, $lo, $hi ) = @$el;
        $s =~ s/\A\Q$sep\E// or return $cannot->( $s, $sep );
        my $num = $elem eq '15' ? qr{\A(\d\d?)} : qr{\A(\d\d)};
        $s =~ s/$num// or return $cannot->( $s, $elem );
        $t{$k} = $1;
        return $range->($name) if defined $name && ( $t{$k} < $lo || $t{$k} > $hi );
    }
    $s =~ s/\A[.,]\d+//;
    my $off = 0;
    unless ( $s =~ s/\AZ// ) {
        return $cannot->( $s, 'Z07:00' ) if length $s < 6 || substr( $s, 3, 1 ) ne ':';
        my ( $sign, $hh, $mm ) = ( substr( $s, 0, 1 ), substr( $s, 1, 2 ), substr( $s, 4, 2 ) );
        my $hr = $hh =~ /\A\d\d\z/ ? $hh : undef;
        my $mi = defined $hr && $mm =~ /\A\d\d\z/ ? $mm : undef;
        # Go checks the hour, then the minute: the later one names the error
        return $range->('time zone offset minute') if ( $mi // 0 ) > 60;
        return $range->('time zone offset hour')   if ( $hr // 0 ) > 24;
        return $cannot->( $s, 'Z07:00' ) unless defined $mi && $sign =~ /\A[+-]\z/;
        $off = ( $sign eq '-' ? -1 : 1 ) * ( $hr * 3600 + $mi * 60 );
        $s   = substr $s, 6;
    }
    return ( undef, "parsing time $q: extra text: " . _go_quote($s) ) if length $s;
    my $days = $t{M} == 2 ? ( $t{Y} % 4 == 0 && $t{Y} % 100 != 0 || $t{Y} % 400 == 0 ? 29 : 28 ) : ( 31, 0, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 )[ $t{M} - 1 ];
    return $range->('day') if $t{D} < 1 || $t{D} > $days;
    return Time::Local::timegm( @t{qw( s m h D )}, $t{M} - 1, $t{Y} ) - $off;
}

# Go's quote in time errors: \" and \\, every byte of a control or non-ASCII character as \xNN
sub _go_quote {
    my ($s) = @_;
    $s = Encode::encode( 'UTF-8', $s );
    $s =~ s/(["\\])/\\$1/g;
    $s =~ s/([^\x20-\x7f])/sprintf '\\x%02x', ord $1/ge;
    return qq{"$s"};
}

# Go's url.QueryEscape and url.PathEscape
sub _go_query_escape {
    my ($s) = @_;
    $s = Encode::encode( 'UTF-8', $s );
    $s =~ s/([^A-Za-z0-9\-_.~ ])/sprintf '%%%02X', ord $1/ge;
    return $s =~ tr/ /+/r;
}

sub _go_path_escape {
    my ($s) = @_;
    $s = Encode::encode( 'UTF-8', $s );
    $s =~ s/([^A-Za-z0-9\-_.~\$&+:=@])/sprintf '%%%02X', ord $1/ge;
    return $s;
}

sub _iso { my @t = gmtime $_[0]; return sprintf '%04d-%02d-%02dT%02d:%02d:%02dZ', $t[5] + 1900, $t[4] + 1, @t[ 3, 2, 1, 0 ] }

# The units of Prometheus' model.ParseDuration, biggest first: name, milliseconds, the highest
# count before the duration leaves Go's time.Duration (2^63 ns divided by the unit)
our @PROM_UNITS = ( [ y => 31536000000, 292 ], [ w => 604800000, 15250 ], [ d => 86400000, 106751 ], [ h => 3600000, 2562047 ],
    [ m => 60000, 153722867 ], [ s => 1000, 9223372036 ], [ ms => 1, 9223372036854 ] );

# Prometheus' model.ParseDuration, as amtool reads --duration: ( milliseconds ) or ( undef, its
# error text ). Whole numbers, each unit at most once and the biggest first; a bare 0 is fine
sub _prom_duration {
    my ($s) = @_;
    return 0 if $s eq '0';
    return ( undef, 'empty duration string' ) if $s eq '';
    my @invalid = ( undef, 'not a valid duration string: ' . _go_strquote($s) );
    my ( $rest, $ms, $last ) = ( $s, 0, -1 );
    while ( length $rest ) {
        $rest =~ s/\A([0-9]+)// or return @invalid;
        # what strconv.ParseUint takes: at most 2^64 - 1
        my $v = $1 =~ s/\A0+(?=[0-9])//r;
        return @invalid if length $v > 20 || length $v == 20 && $v gt '18446744073709551615';
        $rest =~ s/\A([^0-9]+)// or return @invalid;
        my $u = $1;
        my ($i) = grep { $PROM_UNITS[$_][0] eq $u } 0 .. $#PROM_UNITS;
        return ( undef, 'unknown unit ' . _go_strquote($u) . ' in duration ' . _go_strquote($s) ) unless defined $i;
        return @invalid if $i <= $last;
        $last = $i;
        return ( undef, 'duration out of range' ) if $v > $PROM_UNITS[$i][2];
        $ms += $v * $PROM_UNITS[$i][1];
        return ( undef, 'duration out of range' ) if $ms > $PROM_UNITS[-1][2];
    }
    return $ms;
}

# Go's %q (strconv.Quote): \" and \\, the named control escapes, other control bytes as \xNN
sub _go_strquote {
    my ($s) = @_;
    my %named = ( "\a" => 'a', "\b" => 'b', "\f" => 'f', "\n" => 'n', "\r" => 'r', "\t" => 't', "\x0b" => 'v' );
    $s =~ s/(["\\])/\\$1/g;
    $s =~ s/([\x00-\x1f\x7f])/defined $named{$1} ? "\\$named{$1}" : sprintf '\\x%02x', ord $1/ge;
    return qq{"$s"};
}

# Matcher: name=wert, name!=wert, name=~re, name!~re (Wert ggf. in Anfuehrungszeichen)
sub _am_matcher {
    my ($x) = @_;
    my ( $n, $op, $v ) = $x =~ /\A\s*([A-Za-z_]\w*)\s*(=~|!~|!=|=)\s*(.*?)\s*\z/ or return undef;
    $v =~ s/\A"(.*)"\z/$1/s;
    $v =~ s/\A'(.*)'\z/$1/s;
    return { name => $n, op => $op, value => $v };
}

sub _am_matches {
    my ( $ms, $labels ) = @_;
    for my $m (@$ms) {
        my $have = $labels->{ $m->{name} } // '';
        my $hit = $m->{op} =~ /~/ ? ( eval { $have =~ /\A(?:$m->{value})\z/ } // 0 ) : $have eq $m->{value};
        $hit = !$hit if $m->{op} =~ /\A!/;
        return 0 unless $hit;
    }
    return 1;
}

# Silence mit abgeleiteten Feldern: starts/ends (UTC), state, covers (Namen aus alert_targets)
sub _am_silence_view {
    my ( $svc, $sil, $now ) = @_;
    my $t = $svc->{alert_targets} || {};
    $sil->{starts} = _iso( $sil->{_start} );
    $sil->{ends}   = _iso( $sil->{_end} );
    $sil->{state}  = $sil->{_expired} || $sil->{_end} <= $now ? 'expired' : $sil->{_start} > $now ? 'pending' : 'active';
    $sil->{covers} = [ sort grep { _am_matches( $sil->{_matchers}, $t->{$_} ) } keys %$t ];
    return $sil;
}

sub _am_svc {
    my ($dev) = @_;
    my ($n) = grep { ( $dev->{services}{$_}{config_check} // '' ) eq 'alertmanager' } sort keys %{ $dev->{services} || {} };
    return defined $n ? $dev->{services}{$n} : undef;
}

# Long flags of amtool 0.28 (1 = takes a value): the global ones ('') and those of each
# modelled command. A flag counts only on the command it belongs to, a bool one also as --no-NAME.
our %AM_FLAGS = (
    ''             => { 'alertmanager.url' => 1, 'date.format' => 1, 'enable-feature' => 1, help => 0, 'http.config.file' => 1, output => 1, timeout => 1, verbose => 0, version => 0, 'version-check' => 0 },
    'alert add'      => { annotation => 1, end => 1, 'generator-url' => 1, start => 1 },
    'alert query'    => { active => 0, inhibited => 0, receiver => 1, silenced => 0, unprocessed => 0 },
    'check-config'   => {},
    'config show'    => {},
    'config routes show' => { 'config.file' => 1 },
    'config routes test' => { 'config.file' => 1, tree => 0, 'verify.receivers' => 1 },
    'silence add'    => { author => 1, comment => 1, duration => 1, end => 1, start => 1 },
    'silence expire' => {},
    'silence import' => { force => 0, worker => 1 },
    'silence query'  => { 'created-by' => 1, expired => 0, id => 1, quiet => 0, within => 1 },
    'silence update' => { comment => 1, duration => 1, end => 1, quiet => 0, start => 1 },
);
# short flags: the global ones ('') and those of each command, by the long flag they stand for
our %AM_SHORT = (
    ''               => { h => 'help', o => 'output', v => 'verbose' },
    'alert query'    => { a => 'active', i => 'inhibited', r => 'receiver', s => 'silenced', u => 'unprocessed' },
    'silence add'    => { a => 'author', c => 'comment', d => 'duration' },
    'silence import' => { f => 'force', w => 'worker' },
    'silence query'  => { q => 'quiet' },
    'silence update' => { c => 'comment', d => 'duration', q => 'quiet' },
);
# the flags the simulation evaluates or that leave the answer as it is; any other real flag is a gap
our %AM_MODELLED = map { $_ => 1 } qw( active alertmanager.url author comment config.file duration end expired help quiet silenced start timeout verify.receivers version version-check );
# command words below each command, and the command a bare one stands for
our %AM_SUB = (
    ''              => [qw( alert check-config cluster config help silence template )],
    alert           => [qw( add query )],
    cluster         => ['show'],
    config          => [qw( routes show )],
    'config routes' => [qw( show test )],
    silence         => [qw( add expire import query update )],
    template        => ['render'],
);
our %AM_DEFAULT = ( alert => 'alert query', config => 'config show', 'config routes' => 'config routes show', silence => 'silence query' );

# Splits the arguments like amtool (kingpin): command words, then long flags of the global set and
# of the command reached so far, with the value after = or as the next argument, and short flags
# (bundled, a value attached or as the next argument). Returns the command, the options, the rest
# in order (positionals; on a command without a flag table also its flags) and whether a real
# flag needs a gap — or the real parse error.
sub _amtool_args {
    my ($av) = @_;
    my ( $cmd, %opt, @rest, $gap ) = ('');
    my @a = @$av;
    my $fail = sub { return ( undef, undef, undef, undef, 'amtool: error: ' . $_[0] ) };
    while (@a) {
        my $x = shift @a;
        my ( $flag, $eq, $val ) = $x =~ /\A--([^=]+)(?:(=)(.*))?\z/s;
        my $key = $cmd eq '' ? '' : $AM_DEFAULT{$cmd} // $cmd;
        my $tab = $cmd eq '' ? ( @rest ? undef : {} ) : $AM_FLAGS{$key};
        if ( !defined $flag && $x =~ /\A-([^-].*)\z/s && $tab ) {
            my @c = split //, $1;
            my %short = ( %{ $AM_SHORT{''} }, %{ $AM_SHORT{$key} || {} } );
            while ( defined( my $c = shift @c ) ) {
                my $name = $short{$c} // return $fail->(qq{unknown short flag '-$c'});
                if ( $AM_FLAGS{''}{$name} || $tab->{$name} ) {
                    if (@c) { $opt{$name} = join '', splice @c }
                    else {
                        return $fail->(qq{expected argument for flag '-$c'}) if !@a || $a[0] =~ /\A-./;
                        $opt{$name} = shift @a;
                    }
                }
                else { $opt{$name} = 1 }
                $gap = 1 unless $AM_MODELLED{$name};
            }
            next;
        }
        if ( !defined $flag ) {
            if ( !@rest && grep { $_ eq $x } @{ $AM_SUB{$cmd} || [] } ) { $cmd = $cmd eq '' ? $x : "$cmd $x"; next }
            return $fail->(qq{expected command but got "$x"}) if $cmd eq '' && !@rest;
            push @rest, $x;
            next;
        }
        my %known = ( %{ $AM_FLAGS{''} }, %{ $tab || {} } );
        my $name = exists $known{$flag} ? $flag : $flag =~ /\Ano-(.+)\z/ && defined $known{$1} && !$known{$1} ? $1 : undef;
        if ( !defined $name ) {
            return $fail->(qq{unknown long flag '--$flag'}) if $tab;
            push @rest, $x;
            next;
        }
        if ( $known{$name} ) {
            if ( !defined $eq ) {
                return $fail->(qq{expected argument for flag '--$flag'}) if !@a || $a[0] =~ /\A-./;
                $val = shift @a;
            }
            $opt{$name} = $val;
        }
        else {
            $gap = 1 if defined $eq;
            $opt{$name} = $name eq $flag ? 1 : 0;
        }
        $gap = 1 unless $AM_MODELLED{$name};
    }
    return ( $cmd, \%opt, \@rest, $gap );
}

# The Alertmanager amtool talks to: --alertmanager.url (empty is the default one), else
# alertmanager.url from amtool's config file; undef without either
sub _am_url {
    my ( $dev, $opt ) = @_;
    my $url = $opt->{'alertmanager.url'};
    return 'http://localhost:9093' if defined $url && $url eq '';
    return $url if defined $url;
    my $cf = _file_text( $dev, '/etc/amtool/config.yml' ) // _file_text( $dev, '/root/.config/amtool/config.yml' ) // '';
    ($url) = $cf =~ /^\s*alertmanager\.url:\s*"?([^"\s]+)/m;
    return $url;
}

# The matchers of a query or a new silence, the first argument as alertname when it is none (amtool);
# ( undef, ARG ) when a later one is no matcher
sub _am_filter {
    my ($pos) = @_;
    my @f;
    for my $i ( 0 .. $#$pos ) {
        push @f, _am_matcher( $pos->[$i] ) // ( $i ? return ( undef, $pos->[$i] ) : { name => 'alertname', op => '=', value => $pos->[$i] } );
    }
    return \@f;
}

# The filter arguments as amtool sends them: the first one as alertname="…" when it is no matcher
sub _am_filter_args {
    my ($pos) = @_;
    my @p = @$pos;
    $p[0] = 'alertname=' . _am_quote( $p[0] ) if @p && !_am_matcher( $p[0] );
    return @p;
}

# Whether Alertmanager takes ID as a UUID (Go's uuid.Parse): dashed, in braces, as urn:uuid: or as
# 32 hex digits, in either case
sub _am_uuid_ok {
    my ($id) = @_;
    my $d = qr/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/;
    return $id =~ /\A(?:$d|\{$d\}|(?i:urn:uuid:)$d|[0-9A-Fa-f]{32})\z/ ? 1 : 0;
}

sub _am_quote { my ($v) = @_; $v =~ s/(["\\])/\\$1/g; $v =~ s/\n/\\n/g; return qq{"$v"} }

# amtool's request (METHOD, PATH) to the Alertmanager at URL: ( service ) when it answers,
# ( undef, error ) when nothing listens there — a stopped or missing Alertmanager, another
# port; () = gap: another host, https or a path, where the simulation does not know what answers
sub _am_connect {
    my ( $dev, $url, $method, $path ) = @_;
    my ( $host, $port ) = $url =~ m{\Ahttp://(localhost|127\.0\.0\.1|\[::1\])(?::(\d+))?/?\z} or return;
    my $svc = _am_svc($dev);
    return ($svc) if $svc && $svc->{active} && ( $port // 80 ) == 9093;
    my $addr = ( $host eq '127.0.0.1' ? $host : '[::1]' ) . ':' . ( $port // 80 );
    return ( undef, 'amtool: error: ' . $method . ' "' . ( $url =~ s{/\z}{}r ) . $path . '": dial tcp ' . $addr . ': connect: connection refused' );
}

# amtool's simple output: Go's tabwriter with a padding of 2, every column as wide as its widest
# cell, the last one padded too
sub _am_table {
    my (@rows) = @_;
    my @w = (0) x @{ $rows[0] };
    for my $r (@rows) { $w[$_] < length $r->[$_] and $w[$_] = length $r->[$_] for 0 .. $#$r }
    return join "\n", map { my $r = $_; join '', map { $r->[$_] . ' ' x ( $w[$_] + 2 - length $r->[$_] ) } 0 .. $#$r } @rows;
}

# The functions a template may call in Alertmanager 0.28: Go's own and Alertmanager's
our %AM_TMPL_FUNC = map { $_ => 1 } qw( and call html index slice js len not or print printf println urlquery eq ge gt le lt ne
    toUpper toLower title trimSpace join match safeHtml reReplaceAll stringSlice date tz since humanizeDuration nil true false );

# check-config's verdict on the templates of the configuration at PATH: 1 when every pattern and
# every file it matches surely parses; undef when the simulation cannot tell (a gap) — a relative
# configuration path, a character class, a file without text or a template beyond _am_template_ok
sub _am_templates_ok {
    my ( $dev, $path, $list ) = @_;
    my ($dir) = $path =~ m{\A(/.*)/} or return undef;
    for my $p (@$list) {
        return undef if !defined $p || ref $p || $p =~ /[\[\\]/ || $p =~ m{(?:\A|/)\.\.?(?:/|\z)};
        for my $f ( _glob_paths( $dev, $p =~ m{\A/} ? $p : "$dir/$p" ) ) {
            my $text = _file_text( $dev, $f ) // return undef;
            return undef unless _am_template_ok($text);
        }
    }
    return 1;
}

# Whether a Go template surely parses: every action closed and made of strings, numbers, fields,
# declared variables and known functions; define, block, if, range, with, else and end balanced.
# 0 for anything else: the simulation has neither Go's parser nor its messages.
sub _am_template_ok {
    my ($s) = @_;
    my @open = ( { kind => '', vars => { '$' => 1 }, tmpl => 1 } );
    while ( $s =~ s/\A.*?\{\{//s ) {
        next if $s =~ s{\A(?:/\*.*?\*/|- /\*.*?\*/ -)\}\}}{}s;
        return 0 if $s =~ m{\A-?\s*/\*};
        $s =~ s/\A-(?=[ \t\r\n])//;
        my @tok;
        while (1) {
            my $ws = $s =~ s/\A[ \t\r\n]+//;
            last if $s =~ s/\A\}\}// || $ws && $s =~ s/\A-\}\}//;
            if    ( $s =~ s/\A(?:"(?:[^"\\\n]|\\.)*"|`[^`]*`)//s ) { push @tok, ['str'] }
            elsif ( $s =~ s/\A(?:'(?:[^'\\\n]|\\.)+'|-?\d+(?:\.\d+)?(?![\w.]))// ) { push @tok, ['lit'] }
            elsif ( $s =~ s/\A(\$\w*)((?:\.\w+)*)// ) { push @tok, [ 'var', $1, length $2 ] }
            elsif ( $s =~ s/\A(?:\.\w+)+// || $s =~ s/\A\.(?![\w.])// ) { push @tok, ['field'] }
            elsif ( $s =~ s/\A(:=|=|\||\(|\)|,)// ) { push @tok, [$1] }
            elsif ( $s =~ s/\A([A-Za-z_]\w*)// ) { push @tok, [ 'word', $1 ] }
            else  { return 0 }
        }
        return 0 unless @tok;
        my $w = $tok[0][0] eq 'word' ? $tok[0][1] : '';
        my $w2 = @tok > 1 && $tok[1][0] eq 'word' ? $tok[1][1] : '';
        my $top = $open[-1]{kind};
        my ( $from, $need ) = ( 0, 1 );
        if ( $w eq 'end' ) { return 0 if @tok > 1 || @open == 1; pop @open; next }
        elsif ( $w eq 'else' ) {
            next if @tok == 1 && $top =~ /\A(?:if|range|with)\z/;
            return 0 unless $w2 && ( $w2 eq 'if' || $w2 eq 'with' ) && $top eq $w2;
            $from = 2;
        }
        elsif ( $w eq 'if' || $w eq 'range' || $w eq 'with' ) { push @open, { kind => $w, vars => {} }; $from = 1 }
        elsif ( $w eq 'define' || $w eq 'block' || $w eq 'template' ) {
            return 0 unless @tok > 1 && $tok[1][0] eq 'str';
            return 0 if $w eq 'define' && ( @tok > 2 || @open > 1 );
            ( $from, $need ) = ( 2, $w eq 'block' );
        }
        elsif ( $w eq 'break' || $w eq 'continue' ) {
            my $in_range;
            for ( reverse @open ) { $in_range = 1, last if $_->{kind} eq 'range'; last if $_->{tmpl} }
            return 0 unless $in_range && @tok == 1;
            next;
        }
        my ( $ok, @decl ) = _am_tmpl_pipe( \@open, [ @tok[ $from .. $#tok ] ], $need, $w eq 'range' );
        return 0 unless $ok;
        push @open, { kind => $w, vars => { '$' => 1 }, tmpl => 1 } if $w eq 'define' || $w eq 'block';
        $open[-1]{vars}{$_} = 1 for @decl;
    }
    return @open == 1 ? 1 : 0;
}

# A pipeline of a template action: ( 1, declared variables ) when it surely parses, () otherwise
sub _am_tmpl_pipe {
    my ( $open, $p, $need, $range ) = @_;
    my $seen = sub {
        for my $sc ( reverse @$open ) { return 1 if $sc->{vars}{ $_[0] }; return 0 if $sc->{tmpl} }
        return 0;
    };
    my @p = @$p;
    my @decl;
    my ($i) = grep { $p[$_][0] eq ':=' || $p[$_][0] eq '=' } 0 .. $#p;
    if ( defined $i ) {
        my @lhs = splice @p, 0, $i + 1;
        my $op  = ( pop @lhs )->[0];
        # $x := …, or $i, $x := … on range
        return unless @lhs == 1 || $range && $op eq ':=' && @lhs == 3 && $lhs[1][0] eq ',';
        for my $v ( @lhs[ grep { $_ % 2 == 0 } 0 .. $#lhs ] ) {
            return unless $v->[0] eq 'var' && !$v->[2];
            return if $op eq '=' && !$seen->( $v->[1] );
            push @decl, $v->[1] if $op eq ':=';
        }
    }
    return ( 1, @decl ) unless @p || $need;
    return unless @p && $p[0][0] ne '|' && $p[-1][0] ne '|';
    my $depth = 0;
    for my $j ( 0 .. $#p ) {
        my $k = $p[$j][0];
        return if $k eq 'var' && !$seen->( $p[$j][1] );
        return if $k eq 'word' && !$AM_TMPL_FUNC{ $p[$j][1] };
        return if $k eq ':=' || $k eq '=' || $k eq ',';
        return if $k eq '|' && $p[ $j + 1 ][0] eq '|';
        $depth += $k eq '(' ? 1 : $k eq ')' ? -1 : 0;
        return if $depth < 0;
    }
    return if $depth;
    return ( 1, @decl );
}

sub _amtool_silence {
    my ( $dev, $sub, $av, $opt ) = @_;
    my %opt = %$opt;
    my @pos = @$av;
    my $url = _am_url( $dev, \%opt );
    return ( 'amtool: error: required flag --alertmanager.url not provided', 0 ) unless defined $url;
    my $gap = sub { push @GAPS, join( ' ', 'amtool silence', $sub, @$av ); return ( '', 0 ) };
    my $now = now_epoch($dev);
    my ( $svc, $err, @m, $start, $end, $sub_second );
    if ( $sub eq 'add' ) {
        # amtool's own checks, in its order, before it sends anything
        my ( $mf, $bad ) = _am_filter( \@pos );
        return ( qq{amtool: error: bad matcher format: $bad}, 0 ) unless $mf;
        @m = @$mf;
        return ( 'amtool: error: no matchers specified', 0 ) unless @m;
        # an empty --start or --end counts as not given
        $start = $now;
        if ( length( $opt{start} // '' ) ) { ( $start, $err ) = _go_rfc3339( $opt{start} ); return ( "amtool: error: $err", 0 ) if $err }
        if ( length( $opt{end} // '' ) ) { ( $end, $err ) = _go_rfc3339( $opt{end} ); return ( "amtool: error: $err", 0 ) if $err }
        else {
            my ( $d, $derr ) = _prom_duration( $opt{duration} // '1h' );
            return ( "amtool: error: $derr", 0 ) if $derr;
            return ( 'amtool: error: silence duration must be greater than 0', 0 ) unless $d;
            # the simulation counts in seconds; below one the latency of the request decides
            $sub_second = $d < 1000;
            $end        = $start + int( $d / 1000 );
        }
        # amtool refuses only a start after the end; start equal to end is the server's to refuse
        return ( 'amtool: error: silence cannot start after it ends', 0 ) if $end < $start;
        return ( 'amtool: error: comment required by config', 0 ) unless defined $opt{comment} && length $opt{comment};
        ( $svc, $err ) = _am_connect( $dev, $url, 'Post', '/api/v2/silences' ) or return $gap->();
        return $gap->() if $svc && $sub_second;
    }
    elsif ( $sub eq 'query' ) {
        my $filter = join '&', map { 'filter=' . _go_query_escape($_) } _am_filter_args( \@pos );
        ( $svc, $err ) = _am_connect( $dev, $url, 'Get', '/api/v2/silences' . ( length $filter ? "?$filter" : '' ) ) or return $gap->();
    }
    elsif ( $sub eq 'expire' ) {
        return ( 'amtool: error: no silence IDs specified', 0 ) unless @pos;
        ( $svc, $err ) = _am_connect( $dev, $url, 'Delete', '/api/v2/silence/' . _go_path_escape( $pos[0] ) ) or return $gap->();
    }
    else { return $gap->() }
    return ( $err, 0 ) unless $svc;
    # no list is created here: a failed add or a query leaves the state as it is
    my $sil = $svc->{silences} || [];
    $_ = _am_silence_view( $svc, $_, $now ) for @$sil;
    if ( $sub eq 'add' ) {
        # Alertmanager's checks, the order of the start first
        my $refused = 'amtool: error: [POST /silences][400] postSilencesBadRequest  Failed to create silence: ';
        return ( $refused . 'start time must be before end time', 0 ) if $end <= $start;
        return ( $refused . "end time can't be in the past", 0 ) if $end <= $now;
        my $id = sprintf '%08x-%04x-4%03x-a%03x-%012x', 0x5e1e0000 + @$sil, 0x2026, scalar @$sil, 0x124, $start;
        push @{ $svc->{silences} //= [] }, _am_silence_view( $svc, { id => $id, matchers => [ map {"$_->{name}$_->{op}$_->{value}"} @m ], comment => $opt{comment},
            author => $opt{author} // 'root', _matchers => \@m, _start => $start, _end => $end }, $now );
        return ( $id, 1 );
    }
    if ( $sub eq 'query' ) {
        # a filter matcher finds a silence that has the same matcher (name, operator, value)
        my ( $filter, $bad ) = _am_filter( \@pos );
        return ( "amtool: error: [GET /silences][400] getSilencesBadRequest  bad matcher format: $bad", 0 ) unless $filter;
        my @l = grep { $opt{expired} ? $_->{state} eq 'expired' : $_->{state} ne 'expired' } @$sil;
        @l = grep {
            my $s = $_;
            !grep { my $m = $_; !grep { $_->{name} eq $m->{name} && $_->{op} eq $m->{op} && $_->{value} eq $m->{value} } @{ $s->{_matchers} } } @$filter
        } @l;
        if ( $opt{quiet} ) {
            # the order of the API: active ones by end, pending ones by start, expired ones the latest end first
            my %rank = ( active => 0, pending => 1, expired => 2 );
            my @api = map { $l[$_] } sort {
                my ( $x, $y ) = ( $l[$a], $l[$b] );
                $rank{ $x->{state} } <=> $rank{ $y->{state} }
                    || ( $x->{state} eq 'active' ? $x->{_end} <=> $y->{_end} : $x->{state} eq 'pending' ? $x->{_start} <=> $y->{_start} : $y->{_end} <=> $x->{_end} )
                    || $a <=> $b
            } 0 .. $#l;
            return ( join( "\n", map { $_->{id} } @api ), 1 );
        }
        # the table sorted by end, matchers as Alertmanager prints them
        my @by_end = map { $l[$_] } sort { $l[$a]{_end} <=> $l[$b]{_end} || $a <=> $b } 0 .. $#l;
        return ( _am_table( [ 'ID', 'Matchers', 'Ends At', 'Created By', 'Comment' ],
            map { [ $_->{id}, join( ' ', map { $_->{name} . $_->{op} . _am_quote( $_->{value} ) } @{ $_->{_matchers} } ), $_->{ends} =~ s/T/ /r =~ s/Z\z/ UTC/r,
                $_->{author}, $_->{comment} ] } @by_end ), 1 );
    }
    # expire, one request per ID in order: an ID that is no UUID, then an unknown one, stops it; the
    # end becomes now (a pending one starts now too), an expired one stays as it is
    for my $id (@pos) {
        return ( 'amtool: error: [DELETE /silence/{silenceID}] deleteSilence (status 422): {}', 0 ) unless _am_uuid_ok($id);
        my ($s) = grep { $_->{id} eq $id } @$sil or return ( 'amtool: error: [DELETE /silence/{silenceID}][404] deleteSilenceNotFound ', 0 );
        next if $s->{state} eq 'expired';
        $s->{_start}   = $now if $s->{state} eq 'pending';
        $s->{_end}     = $now;
        $s->{_expired} = 1;
        _am_silence_view( $svc, $s, $now );
    }
    return ( '', 1 );
}

# amtool config routes [show] | config routes test [--verify.receivers=LISTE] LABEL…: Baum bzw.
# Empfaenger aus --config.file oder der laufenden Konfiguration des Alertmanagers unter URL; Matcher je
# Route sortiert, ein Zweig nach dem ersten Treffer nur mit continue. () = Luecke
sub _amtool_routes {
    my ( $dev, $av, $url ) = @_;
    my ( $file, $verify, @pos );
    my @a = @$av;
    while (@a) {
        my $x = shift @a;
        if    ( $x =~ /\A--config\.file=(.*)\z/ ) { $file = $1 }
        elsif ( $x eq '--config.file' ) { $file = shift(@a) // return }
        elsif ( $x =~ /\A--verify\.receivers=(.*)\z/ ) { $verify = $1 }
        elsif ( $x eq '--verify.receivers' ) { $verify = shift(@a) // return }
        elsif ( $x =~ /\A--alertmanager\.url=/ ) { }
        elsif ( $x eq '--alertmanager.url' ) { shift @a }
        elsif ( $x =~ /\A-/ ) { return }
        else  { push @pos, $x }
    }
    my $sub = @pos && $pos[0] =~ /\A(?:show|test)\z/ ? shift @pos : 'show';
    return if $sub eq 'show' && @pos;
    my $text;
    if ( defined $file ) {
        $text = _file_text( $dev, $file );
        return ( "amtool: error: open $file: no such file or directory", 0 ) unless defined $text;
    }
    else {
        return ( 'amtool: error: You have to specify one of --config.file or --alertmanager.url flags.', 0 ) unless defined $url;
        my ( $svc, $err ) = _am_connect( $dev, $url, 'Get', '/api/v2/status' ) or return;
        return ( $err, 0 ) unless $svc;
        my $main = $svc->{config_main} // ( ref $svc->{config} ? $svc->{config}[0] : $svc->{config} ) // return;
        $text = ( ref $svc->{running} eq 'HASH' ? $svc->{running}{$main} : undef ) // _file_text( $dev, $main ) // return;
    }
    my $e = _am_check_text($text);
    return ( "amtool: error: $e->[0]", 0 ) if @$e;
    my ($d) = _yaml($text);
    my $q = sub { my $v = shift; $v =~ s/(["\\])/\\$1/g; qq{"$v"} };
    my $route;
    $route = sub {
        my ( $r, $parent ) = @_;
        my @m;
        for my $s ( @{ ref $r->{matchers} eq 'ARRAY' ? $r->{matchers} : [] } ) { push @m, _am_matcher($s) // return }
        push @m, map { { name => $_, op => '=',  value => $r->{match}{$_} } } sort keys %{ ref $r->{match} eq 'HASH' ? $r->{match} : {} };
        push @m, map { { name => $_, op => '=~', value => $r->{match_re}{$_} } } sort keys %{ ref $r->{match_re} eq 'HASH' ? $r->{match_re} : {} };
        @m = sort { $a->{name} cmp $b->{name} || $a->{value} cmp $b->{value} || $a->{op} cmp $b->{op} } @m;
        my $node = { m => \@m, receiver => $r->{receiver} // $parent->{receiver}, continue => $r->{continue} && "$r->{continue}" =~ /\A(?:1|true)\z/ };
        for my $c ( grep { ref $_ eq 'HASH' } @{ $r->{routes} || [] } ) { push @{ $node->{kids} }, $route->( $c, $node ) // return }
        return $node;
    };
    my $root = $route->( $d->{route}, {} ) or return;
    if ( $sub eq 'show' ) {
        my @l = ( 'Routing tree:', '.' );
        my $tree;
        $tree = sub {
            my ( $n, $pre, $last ) = @_;
            my $slug = @{ $n->{m} } ? '{' . join( ',', map { $_->{name} . $_->{op} . $q->( $_->{value} ) } @{ $n->{m} } ) . '}' : 'default-route';
            $slug .= ', continue: true' if $n->{continue};
            push @l, $pre . ( $last ? '└── ' : '├── ' ) . "$slug  receiver: " . ( $n->{receiver} // '' );
            my @k = @{ $n->{kids} || [] };
            $tree->( $k[$_], $pre . ( $last ? '    ' : '│   ' ), $_ == $#k ) for 0 .. $#k;
        };
        $tree->( $root, '', 1 );
        return ( join( "\n", @l ), 1 );
    }
    my %lab;
    for (@pos) { my $m = _am_matcher($_) or return ( "amtool: error: bad matcher format: $_", 0 ); $lab{ $m->{name} } = $m->{value} }
    my $match;
    $match = sub {
        my ($n) = @_;
        return () unless _am_matches( $n->{m}, \%lab );
        my @all;
        for my $c ( @{ $n->{kids} || [] } ) {
            my @hit = $match->($c);
            push @all, @hit;
            last if @hit && !$c->{continue};
        }
        return @all ? @all : ($n);
    };
    my $slug = join ',', map { $_->{receiver} // '' } $match->($root);
    return ( "$slug\nWARNING: Expected receivers did not match resolved receivers.", 0 ) if defined $verify && length $verify && $verify ne $slug;
    return ( $slug, 1 );
}

# amtool 0.28.1's --version
our $AM_VERSION = <<'EOT' =~ s/\n\z//r;
amtool, version 0.28.1 (branch: HEAD, revision: b2099eaa2c9ebc25edb26517cb9c732738e93910)
  build user:       root@fa3ca569dfe4
  build date:       20250307-15:05:18
  go version:       go1.23.7
  platform:         linux/amd64
  tags:             netgo
EOT

# config show: what Alertmanager 0.28 writes for a configuration it loaded — every default filled
# in; the global ones below resolve_timeout and those of a webhook that names only its url
our @AM_GLOBAL_SHOWN = (
    '  http_config:', '    follow_redirects: true', '    enable_http2: true', '  smtp_hello: localhost', '  smtp_require_tls: true',
    '  smtp_tls_config:', '    insecure_skip_verify: false', '  pagerduty_url: https://events.pagerduty.com/v2/enqueue',
    '  opsgenie_api_url: https://api.opsgenie.com/', '  wechat_api_url: https://qyapi.weixin.qq.com/cgi-bin/',
    '  victorops_api_url: https://alert.victorops.com/integrations/generic/20131114/alert/', '  telegram_api_url: https://api.telegram.org',
    '  webex_api_url: https://webexapis.com/v1/messages', '  rocketchat_api_url: https://open.rocket.chat/',
);
our @AM_WEBHOOK_SHOWN = ( 'send_resolved: true', 'http_config:', '  follow_redirects: true', '  enable_http2: true', 'url: <secret>', 'url_file: ""', 'max_alerts: 0', 'timeout: 0s' );
our %AM_MATCH_TYPE = ( '=' => 0, '!=' => 1, '=~' => 2, '!~' => 3 );

# amtool config [show]: the YAML of the configuration the running Alertmanager loaded (not the
# file on disk). () = gap: another host, https, or a configuration beyond what is modelled
sub _amtool_config_show {
    my ( $dev, $opt ) = @_;
    my $url = _am_url( $dev, $opt ) // return ( 'amtool: error: required flag --alertmanager.url not provided', 0 );
    my ( $svc, $err ) = _am_connect( $dev, $url, 'Get', '/api/v2/status' ) or return;
    return ( $err, 0 ) unless $svc;
    my $main = $svc->{config_main} // ( ref $svc->{config} ? $svc->{config}[0] : $svc->{config} ) // return;
    my $text = ( ref $svc->{running} eq 'HASH' ? $svc->{running}{$main} : undef ) // _file_text( $dev, $main ) // return;
    my $yaml = _am_config_yaml( $text, $main ) // return;
    return ( $yaml, 1 );
}

sub _am_config_yaml {
    my ( $text, $main ) = @_;
    my ( $d, $ye ) = _yaml($text);
    return undef if $ye || ref $d ne 'HASH' || @{ _am_check_text($text) };
    return undef if grep { !/\A(?:global|route|inhibit_rules|receivers|templates)\z/ } keys %$d;
    my $g = $d->{global} // {};
    return undef unless ref $g eq 'HASH' && !grep { $_ ne 'resolve_timeout' } keys %$g;
    my @l = ( 'global:', '  resolve_timeout: ' . ( _am_duration( $g->{resolve_timeout} // '5m' ) // return undef ), @AM_GLOBAL_SHOWN );
    my $route = _am_show_route( $d->{route} ) // return undef;
    push @l, 'route:', map {"  $_"} @$route;
    my $ir = $d->{inhibit_rules} // [];
    return undef unless ref $ir eq 'ARRAY';
    push @l, 'inhibit_rules:' if @$ir;
    for (@$ir) { push @l, _am_item( _am_show_inhibit($_) // return undef ) }
    return undef unless ref $d->{receivers} eq 'ARRAY';
    push @l, 'receivers:';
    for ( @{ $d->{receivers} } ) { push @l, _am_item( _am_show_receiver($_) // return undef ) }
    # templates relative to the configuration's directory
    my $tp = $d->{templates} // [];
    return undef unless ref $tp eq 'ARRAY';
    my $dir = $main =~ s{/[^/]*\z}{}r;
    my @t;
    for my $p (@$tp) {
        return undef if !defined $p || ref $p || $p =~ m{(?:\A|/)\.\.?(?:/|\z)};
        push @t, _am_yplain( $p =~ m{\A/} ? $p : "$dir/$p" ) // return undef;
    }
    push @l, @t ? ( 'templates:', map {"- $_"} @t ) : 'templates: []';
    return join "\n", @l;
}

# a mapping as an item of a YAML list
sub _am_item { my ($x) = @_; return ( '- ' . $x->[0], map {"  $_"} @$x[ 1 .. $#$x ] ) }

# a string as Go's yaml.v2 writes it, when that is plain (or the quoted '...'); undef otherwise
sub _am_yplain {
    my ($s) = @_;
    return undef unless defined $s && !ref $s;
    return q{'...'} if $s eq '...';
    return undef unless $s =~ m{\A[A-Za-z_/][\x20-\x7e]*\z} && $s !~ /: | #|[:\s]\z/;
    return undef if $s =~ /\A(?:[yYnN]|yes|Yes|YES|no|No|NO|true|True|TRUE|false|False|FALSE|on|On|ON|off|Off|OFF|null|Null|NULL)\z/;
    return $s;
}

# a Prometheus duration as Alertmanager writes it back: 90m is 1h30m, 24h is 1d; undef when invalid
sub _am_duration {
    my ($d) = @_;
    return undef unless defined $d && !ref $d && length $d;
    return '0s' if $d eq '0';
    my @unit = ( [ y => 31536000000 ], [ w => 604800000 ], [ d => 86400000 ], [ h => 3600000 ], [ m => 60000 ], [ s => 1000 ], [ ms => 1 ] );
    my @n = $d =~ /\A(?:(\d+)y)?(?:(\d+)w)?(?:(\d+)d)?(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?(?:(\d+)ms)?\z/ or return undef;
    my $ms = 0;
    $ms += ( $n[$_] // 0 ) * $unit[$_][1] for 0 .. $#unit;
    return '0s' unless $ms;
    my $out = '';
    for my $i ( 0 .. $#unit ) {
        my ( $u, $f ) = @{ $unit[$i] };
        # years and weeks only when nothing is left over
        next if $i < 2 && $ms % $f;
        my $v = int( $ms / $f ) or next;
        $out .= $v . $u;
        $ms -= $v * $f;
    }
    return $out;
}

# matchers as Alertmanager keeps them: sorted by name, value, type; written name op "value"
sub _am_show_matchers {
    my ( $key, $list ) = @_;
    return () unless defined $list;
    return undef unless ref $list eq 'ARRAY';
    my @m = map { _am_matcher($_) // return undef } @$list;
    return () unless @m;
    my @s;
    for my $m ( sort { $a->{name} cmp $b->{name} || $a->{value} cmp $b->{value} || $AM_MATCH_TYPE{ $a->{op} } <=> $AM_MATCH_TYPE{ $b->{op} } } @m ) {
        my $v = $m->{value} =~ s/(["\\])/\\$1/gr =~ s/\n/\\n/gr;
        push @s, '- ' . ( _am_yplain(qq{$m->{name}$m->{op}"$v"}) // return undef );
    }
    return ( "$key:", @s );
}

sub _am_show_map {
    my ( $key, $map ) = @_;
    return () unless defined $map;
    return undef unless ref $map eq 'HASH';
    return () unless %$map;
    return ( "$key:", map { '  ' . ( _am_yplain($_) // return undef ) . ': ' . ( _am_yplain( $map->{$_} ) // return undef ) } sort keys %$map );
}

sub _am_show_list {
    my ( $key, $list ) = @_;
    return () unless defined $list;
    return undef unless ref $list eq 'ARRAY';
    return () unless @$list;
    return ( "$key:", map { '- ' . ( _am_yplain($_) // return undef ) } @$list );
}

sub _am_show_route {
    my ($r) = @_;
    return undef unless ref $r eq 'HASH';
    return undef if grep { !/\A(?:receiver|group_by|match|matchers|continue|routes|group_wait|group_interval|repeat_interval)\z/ } keys %$r;
    my @l;
    push @l, 'receiver: ' . ( _am_yplain( $r->{receiver} ) // return undef ) if defined $r->{receiver} && length $r->{receiver};
    for ( [ group_by => \&_am_show_list ], [ match => \&_am_show_map ], [ matchers => \&_am_show_matchers ] ) {
        my @x = $_->[1]->( $_->[0], $r->{ $_->[0] } );
        return undef if @x == 1 && !defined $x[0];
        push @l, @x;
    }
    push @l, 'continue: ' . ( $r->{continue} && "$r->{continue}" =~ /\A(?:1|true)\z/ ? 'true' : 'false' );
    if ( defined $r->{routes} ) {
        return undef unless ref $r->{routes} eq 'ARRAY';
        push @l, 'routes:' if @{ $r->{routes} };
        for ( @{ $r->{routes} } ) { push @l, _am_item( _am_show_route($_) // return undef ) }
    }
    for my $k (qw( group_wait group_interval repeat_interval )) {
        push @l, "$k: " . ( _am_duration( $r->{$k} ) // return undef ) if defined $r->{$k};
    }
    return \@l;
}

sub _am_show_inhibit {
    my ($r) = @_;
    return undef unless ref $r eq 'HASH';
    return undef if grep { !/\A(?:source_match|source_matchers|target_match|target_matchers|equal)\z/ } keys %$r;
    my @l;
    for (
        [ source_match => \&_am_show_map ], [ source_matchers => \&_am_show_matchers ], [ target_match => \&_am_show_map ],
        [ target_matchers => \&_am_show_matchers ], [ equal => \&_am_show_list ],
    ) {
        my @x = $_->[1]->( $_->[0], $r->{ $_->[0] } );
        return undef if @x == 1 && !defined $x[0];
        push @l, @x;
    }
    return @l ? \@l : undef;
}

sub _am_show_receiver {
    my ($r) = @_;
    return undef unless ref $r eq 'HASH' && !grep { $_ ne 'name' && $_ ne 'webhook_configs' } keys %$r;
    my @l = ( 'name: ' . ( _am_yplain( $r->{name} ) // return undef ) );
    my $w = $r->{webhook_configs} // [];
    return undef unless ref $w eq 'ARRAY';
    push @l, 'webhook_configs:' if @$w;
    for my $c (@$w) {
        return undef unless ref $c eq 'HASH' && join( ',', keys %$c ) eq 'url';
        push @l, _am_item( \@AM_WEBHOOK_SHOWN );
    }
    return \@l;
}

# amtool 0.28.1's help per command (--help, -h, help CMD…); %G stands for the global flags
our $AM_HELP_FLAGS = <<'EOT' =~ s/\n\z//r;
  -h, --[no-]help           Show context-sensitive help (also try --help-long
                            and --help-man).
      --date.format="2006-01-02 15:04:05 MST"  
                            Format of date output
  -v, --[no-]verbose        Verbose running information
      --alertmanager.url=ALERTMANAGER.URL  
                            Alertmanager to talk to
  -o, --output=simple       Output formatter (simple, extended, json)
      --timeout=30s         Timeout for the executed command
      --http.config.file=<filename>  
                            HTTP client configuration file for amtool to connect
                            to Alertmanager.
      --[no-]version-check  Check alertmanager version. Use --no-version-check
                            to disable.
      --enable-feature=""   Experimental features to enable, comma separated.
                            Valid options: receiver-name-in-metrics,
                            classic-mode, utf8-strict-mode, auto-gomemlimit,
                            auto-gomaxprocs
      --[no-]version        Show application version.
EOT
our %AM_HELP;
{
    my ( undef, @kv ) = split /^@@@ ?(.*)\n/m, <<'EOT';
@@@ 
usage: amtool [<flags>] <command> [<args> ...]

View and modify the current Alertmanager state.

Config File: The alertmanager tool will read a config file in YAML format
from one of two default config locations: $HOME/.config/amtool/config.yml or
/etc/amtool/config.yml

All flags can be given in the config file, but the following are the suited for
static configuration:

  alertmanager.url
  	Set a default alertmanager url for each request

  author
  	Set a default author value for new silences. If this argument is not
  	specified then the username will be used

  require-comment
  	Bool, whether to require a comment on silence creation. Defaults to true

  output
  	Set a default output type. Options are (simple, extended, json)

  date.format
  	Sets the output format for dates. Defaults to "2006-01-02 15:04:05 MST"

  http.config.file
  	HTTP client configuration file for amtool to connect to Alertmanager.
  	The format is https://prometheus.io/docs/alerting/latest/configuration/#http_config.

Flags:
%G

Commands:
  help [<command>...]
  alert
    query* [<flags>] [<matcher-groups>...]
    add [<flags>] [<labels>...]
  silence
    add [<flags>] [<matcher-groups>...]
    expire [<silence-ids>...]
    import [<flags>] [<input-file>]
    query* [<flags>] [<matcher-groups>...]
    update [<flags>] [<update-ids>...]
  check-config [<check-files>...]
  cluster
    show*
  config
    show*
    routes [<flags>]
      show*
      test [<flags>] [<labels>...]
  template
    render --template.glob=TEMPLATE.GLOB --template.text=TEMPLATE.TEXT [<flags>]
@@@ alert
usage: amtool alert <command> [<args> ...]

Add or query alerts.

Flags:
%G

Commands:
  alert
    query* [<flags>] [<matcher-groups>...]
    add [<flags>] [<labels>...]
@@@ alert add
usage: amtool alert add [<flags>] [<labels>...]

Add a new alert.

This command is used to add a new alert to Alertmanager.

To add a new alert with labels:

  amtool alert add alertname=foo node=bar

If alertname is omitted and the first argument does not contain a '=' then it
will be assumed to be the value of the alertname pair.

  amtool alert add foo node=bar

One or more annotations can be added using the --annotation flag:

  amtool alert add foo node=bar \
  	--annotation=runbook='http://runbook.biz' \
  	--annotation=summary='summary of the alert' \
  	--annotation=description='description of the alert'

Additional flags such as --generator-url, --start, and --end are also supported.

Flags:
%G
      --generator-url=GENERATOR-URL  
                            Set the URL of the source that generated the alert
      --start=START         Set when the alert should start. RFC3339 format
                            2006-01-02T15:04:05-07:00
      --end=END             Set when the alert should end. RFC3339 format
                            2006-01-02T15:04:05-07:00
      --annotation=ANNOTATION ...  
                            Set an annotation to be included with the alert

Args:
  [<labels>]  List of labels to be included with the alert
@@@ alert query
usage: amtool alert query [<flags>] [<matcher-groups>...]

View and search through current alerts.

Amtool has a simplified prometheus query syntax, but contains robust support
for bash variable expansions. The non-option section of arguments constructs a
list of "Matcher Groups" that will be used to filter your query. The following
examples will attempt to show this behaviour in action:

amtool alert query alertname=foo node=bar

  This query will match all alerts with the alertname=foo and node=bar label
  value pairs set.

amtool alert query foo node=bar

  If alertname is omitted and the first argument does not contain a '=' or a
  '=~' then it will be assumed to be the value of the alertname pair.

amtool alert query 'alertname=~foo.*'

  As well as direct equality, regex matching is also supported. The '=~' syntax
  (similar to prometheus) is used to represent a regex match. Regex matching
  can be used in combination with a direct match.

Amtool supports several flags for filtering the returned alerts by state
(inhibited, silenced, active, unprocessed). If none of these flags is given,
only active alerts are returned.

Flags:
%G
  -i, --[no-]inhibited      Show inhibited alerts
  -s, --[no-]silenced       Show silenced alerts
  -a, --[no-]active         Show active alerts
  -u, --[no-]unprocessed    Show unprocessed alerts
  -r, --receiver=RECEIVER   Show alerts matching receiver (Supports regex
                            syntax)

Args:
  [<matcher-groups>]  Query filter
@@@ check-config
usage: amtool check-config [<check-files>...]

Validate alertmanager config files

Will validate the syntax and schema for alertmanager config file and associated
templates. Non existing templates will not trigger errors.

Flags:
%G

Args:
  [<check-files>]  Files to be validated
@@@ config
usage: amtool config <command> [<args> ...]

View current config.

The amount of output is controlled by the output selection flag:
  - Simple: Print just the running config
  - Extended: Print the running config as well as uptime and all version info
  - Json: Print entire config object as json

Flags:
%G

Commands:
  config
    show*
    routes [<flags>]
      show*
      test [<flags>] [<labels>...]
@@@ config routes
usage: amtool config routes [<flags>] <command> [<args> ...]

Prints alert routing tree

Will print whole routing tree in form of ASCII tree view.

Routing is loaded from a local configuration file or a running
Alertmanager configuration. Specifying --config.file takes precedence over
--alertmanager.url.

Example:

./amtool config routes [show] --config.file=doc/examples/simple.yml

Flags:
  -h, --[no-]help                Show context-sensitive help (also try
                                 --help-long and --help-man).
      --date.format="2006-01-02 15:04:05 MST"  
                                 Format of date output
  -v, --[no-]verbose             Verbose running information
      --alertmanager.url=ALERTMANAGER.URL  
                                 Alertmanager to talk to
  -o, --output=simple            Output formatter (simple, extended, json)
      --timeout=30s              Timeout for the executed command
      --http.config.file=<filename>  
                                 HTTP client configuration file for amtool to
                                 connect to Alertmanager.
      --[no-]version-check       Check alertmanager version. Use
                                 --no-version-check to disable.
      --enable-feature=""        Experimental features to enable,
                                 comma separated. Valid options:
                                 receiver-name-in-metrics, classic-mode,
                                 utf8-strict-mode, auto-gomemlimit,
                                 auto-gomaxprocs
      --[no-]version             Show application version.
      --config.file=CONFIG.FILE  Config file to be tested.

Commands:
  config routes
      show*
      test [<flags>] [<labels>...]
@@@ config routes show
usage: amtool config routes show

Prints alert routing tree

Will print whole routing tree in form of ASCII tree view.

Routing is loaded from a local configuration file or a running
Alertmanager configuration. Specifying --config.file takes precedence over
--alertmanager.url.

Example:

./amtool config routes [show] --config.file=doc/examples/simple.yml

Flags:
  -h, --[no-]help                Show context-sensitive help (also try
                                 --help-long and --help-man).
      --date.format="2006-01-02 15:04:05 MST"  
                                 Format of date output
  -v, --[no-]verbose             Verbose running information
      --alertmanager.url=ALERTMANAGER.URL  
                                 Alertmanager to talk to
  -o, --output=simple            Output formatter (simple, extended, json)
      --timeout=30s              Timeout for the executed command
      --http.config.file=<filename>  
                                 HTTP client configuration file for amtool to
                                 connect to Alertmanager.
      --[no-]version-check       Check alertmanager version. Use
                                 --no-version-check to disable.
      --enable-feature=""        Experimental features to enable,
                                 comma separated. Valid options:
                                 receiver-name-in-metrics, classic-mode,
                                 utf8-strict-mode, auto-gomemlimit,
                                 auto-gomaxprocs
      --[no-]version             Show application version.
      --config.file=CONFIG.FILE  Config file to be tested.
@@@ config routes test
usage: amtool config routes test [<flags>] [<labels>...]

Test alert routing

Will return receiver names which the alert with given labels resolves to.
If the labelset resolves to multiple receivers, they are printed out in order as
defined in the routing tree.

Routing is loaded from a local configuration file or a running
Alertmanager configuration. Specifying --config.file takes precedence over
--alertmanager.url.

Example:

./amtool config routes test --config.file=doc/examples/simple.yml
--verify.receivers=team-DB-pager service=database

Flags:
  -h, --[no-]help                Show context-sensitive help (also try
                                 --help-long and --help-man).
      --date.format="2006-01-02 15:04:05 MST"  
                                 Format of date output
  -v, --[no-]verbose             Verbose running information
      --alertmanager.url=ALERTMANAGER.URL  
                                 Alertmanager to talk to
  -o, --output=simple            Output formatter (simple, extended, json)
      --timeout=30s              Timeout for the executed command
      --http.config.file=<filename>  
                                 HTTP client configuration file for amtool to
                                 connect to Alertmanager.
      --[no-]version-check       Check alertmanager version. Use
                                 --no-version-check to disable.
      --enable-feature=""        Experimental features to enable,
                                 comma separated. Valid options:
                                 receiver-name-in-metrics, classic-mode,
                                 utf8-strict-mode, auto-gomemlimit,
                                 auto-gomaxprocs
      --[no-]version             Show application version.
      --config.file=CONFIG.FILE  Config file to be tested.
      --verify.receivers=VERIFY.RECEIVERS  
                                 Checks if specified receivers matches resolved
                                 receivers. The command fails if the labelset
                                 does not route to the specified receivers.
      --[no-]tree                Prints out matching routes tree.

Args:
  [<labels>]  List of labels to be tested against the configured routes.
@@@ config show
usage: amtool config show

View current config.

The amount of output is controlled by the output selection flag:
  - Simple: Print just the running config
  - Extended: Print the running config as well as uptime and all version info
  - Json: Print entire config object as json

Flags:
%G
@@@ silence
usage: amtool silence <command> [<args> ...]

Add, expire or view silences. For more information and additional flags see
query help

Flags:
%G

Commands:
  silence
    add [<flags>] [<matcher-groups>...]
    expire [<silence-ids>...]
    import [<flags>] [<input-file>]
    query* [<flags>] [<matcher-groups>...]
    update [<flags>] [<update-ids>...]
@@@ silence add
usage: amtool silence add [<flags>] [<matcher-groups>...]

Add a new alertmanager silence

    Amtool uses a simplified Prometheus syntax to represent silences. The
    non-option section of arguments constructs a list of "Matcher Groups"
    that will be used to create a number of silences. The following examples
    will attempt to show this behaviour in action:

    amtool silence add alertname=foo node=bar

  	This statement will add a silence that matches alerts with the
  	alertname=foo and node=bar label value pairs set.

    amtool silence add foo node=bar

  	If alertname is omitted and the first argument does not contain a '=' or a
  	'=~' then it will be assumed to be the value of the alertname pair.

    amtool silence add 'alertname=~foo.*'

  	As well as direct equality, regex matching is also supported. The '=~' syntax
  	(similar to Prometheus) is used to represent a regex match. Regex matching
  	can be used in combination with a direct match.

Flags:
%G
  -a, --author="nobody"     Username for CreatedBy field
  -d, --duration="1h"       Duration of silence
      --start=START         Set when the silence should start. RFC3339 format
                            2006-01-02T15:04:05-07:00
      --end=END             Set when the silence should end (overwrites
                            duration). RFC3339 format 2006-01-02T15:04:05-07:00
  -c, --comment=COMMENT     A comment to help describe the silence

Args:
  [<matcher-groups>]  Query filter
@@@ silence expire
usage: amtool silence expire [<silence-ids>...]

expire an alertmanager silence

Flags:
%G

Args:
  [<silence-ids>]  Ids of silences to expire
@@@ silence import
usage: amtool silence import [<flags>] [<input-file>]

Import alertmanager silences from JSON file or stdin

This command can be used to bulk import silences from a JSON file created by
query command. For example:

amtool silence query -o json foo > foo.json

amtool silence import foo.json

JSON data can also come from stdin if no param is specified.

Flags:
%G
  -f, --[no-]force          Force adding new silences even if it already exists
  -w, --worker=8            Number of concurrent workers to use for import

Args:
  [<input-file>]  JSON file with silences
@@@ silence query
usage: amtool silence query [<flags>] [<matcher-groups>...]

Query Alertmanager silences.

Amtool has a simplified prometheus query syntax, but contains robust support
for bash variable expansions. The non-option section of arguments constructs a
list of "Matcher Groups" that will be used to filter your query. The following
examples will attempt to show this behaviour in action:

amtool silence query alertname=foo node=bar

  This query will match all silences with the alertname=foo and node=bar label
  value pairs set.

amtool silence query foo node=bar

  If alertname is omitted and the first argument does not contain a '=' or a
  '=~' then it will be assumed to be the value of the alertname pair.

amtool silence query 'alertname=~foo.*'

  As well as direct equality, regex matching is also supported. The '=~' syntax
  (similar to prometheus) is used to represent a regex match. Regex matching
  can be used in combination with a direct match.

In addition to filtering by silence labels, one can also query for silences that
are due to expire soon with the "--within" parameter. In the event that you want
to preemptively act upon expiring silences by either fixing them or extending
them. For example:

amtool silence query --within 8h

returns all the silences due to expire within the next 8 hours. This syntax can
also be combined with the label based filtering above for more flexibility.

The "--expired" parameter returns only expired silences. Used in combination
with "--within=TIME", amtool returns the silences that expired within the
preceding duration.

amtool silence query --within 2h --expired

returns all silences that expired within the preceding 2 hours.

Flags:
  -h, --[no-]help              Show context-sensitive help (also try --help-long
                               and --help-man).
      --date.format="2006-01-02 15:04:05 MST"  
                               Format of date output
  -v, --[no-]verbose           Verbose running information
      --alertmanager.url=ALERTMANAGER.URL  
                               Alertmanager to talk to
  -o, --output=simple          Output formatter (simple, extended, json)
      --timeout=30s            Timeout for the executed command
      --http.config.file=<filename>  
                               HTTP client configuration file for amtool to
                               connect to Alertmanager.
      --[no-]version-check     Check alertmanager version. Use
                               --no-version-check to disable.
      --enable-feature=""      Experimental features to enable, comma separated.
                               Valid options: receiver-name-in-metrics,
                               classic-mode, utf8-strict-mode, auto-gomemlimit,
                               auto-gomaxprocs
      --[no-]version           Show application version.
      --[no-]expired           Show expired silences instead of active
  -q, --[no-]quiet             Only show silence ids
      --created-by=CREATED-BY  Show silences that belong to this creator
      --id=ID                  Get a single silence by its ID
      --within=WITHIN          Show silences that will expire or have expired
                               within a duration

Args:
  [<matcher-groups>]  Query filter
@@@ silence update
usage: amtool silence update [<flags>] [<update-ids>...]

Update silences

Flags:
%G
  -q, --[no-]quiet          Only show silence ids
  -d, --duration=DURATION   Duration of silence
      --start=START         Set when the silence should start. RFC3339 format
                            2006-01-02T15:04:05-07:00
      --end=END             Set when the silence should end (overwrites
                            duration). RFC3339 format 2006-01-02T15:04:05-07:00
  -c, --comment=COMMENT     A comment to help describe the silence

Args:
  [<update-ids>]  Silence IDs to update
EOT
    while ( my ( $k, $t ) = splice @kv, 0, 2 ) { $t =~ s/\n+\z//; $t =~ s/^%G$/$AM_HELP_FLAGS/m; $AM_HELP{$k} = $t }
}

sub amtool {
    my ( $dev, $av ) = @_;
    my ( $cmd, $opt, $rest, $gap, $err ) = _amtool_args($av);
    return ( $err, 0 ) if defined $err;
    # config show and config routes show take no arguments: a parse error, ahead of --version and --help
    return ( "amtool: error: unexpected $rest->[0]", 0 ) if $cmd =~ /\Aconfig(?: show| routes(?: show)?)?\z/ && @$rest;
    return ( $AM_VERSION, 1 ) if $opt->{version};
    # the help of the command reached (--help, -h), of the one named (help CMD…), the top one bare
    if ( $opt->{help} || $cmd eq 'help' || !@$av ) {
        my $key = $opt->{help} ? $cmd : $cmd eq 'help' ? join( ' ', @$rest ) : '';
        return ( $AM_HELP{$key}, 1 ) if exists $AM_HELP{$key};
        return ( qq{amtool: error: expected command but got "$rest->[0]"}, 0 ) if $cmd eq 'help' && !grep { $_ eq $rest->[0] } @{ $AM_SUB{''} };
        push @GAPS, join( ' ', 'amtool', @$av );
        return ( '', 0 );
    }
    if ($gap) { push @GAPS, join( ' ', 'amtool', @$av ); return ( '', 0 ) }
    if ( $cmd =~ /\Aconfig(?: show)?\z/ ) {
        my @r = _amtool_config_show( $dev, $opt );
        return @r if @r;
        push @GAPS, join( ' ', 'amtool', @$av );
        return ( '', 0 );
    }
    if ( $cmd =~ /\Aconfig routes(?: (show|test))?\z/ ) {
        my @r = _amtool_routes( $dev, [ ( defined $1 ? $1 : () ), ( map { defined $opt->{$_} ? "--$_=$opt->{$_}" : () } qw( config.file verify.receivers ) ), @$rest ],
            _am_url( $dev, $opt ) );
        return @r if @r;
        push @GAPS, join( ' ', 'amtool', @$av );
        return ( '', 0 );
    }
    return _amtool_silence( $dev, $1 // 'query', $rest, $opt ) if $cmd =~ /\Asilence(?: (\w+))?\z/;
    if ( $cmd eq 'alert query' || $cmd eq 'alert' ) {
        my $url = _am_url( $dev, $opt ) // return ( 'amtool: error: required flag --alertmanager.url not provided', 0 );
        # without -a/-s amtool asks for the active alerts
        my ( $active, $silenced ) = ( $opt->{active}, $opt->{silenced} );
        $active = 1 unless $active || $silenced;
        my $query = join '&', 'active=' . ( $active ? 'true' : 'false' ), ( map { 'filter=' . _go_query_escape($_) } _am_filter_args($rest) ),
            'inhibited=false', 'silenced=' . ( $silenced ? 'true' : 'false' ), 'unprocessed=false';
        my ( $svc, $err ) = _am_connect( $dev, $url, 'Get', "/api/v2/alerts?$query" ) or do { push @GAPS, join( ' ', 'amtool', @$av ); return ( '', 0 ) };
        return ( $err, 0 ) unless $svc;
        my ( $f, $bad ) = _am_filter($rest);
        return ( "amtool: error: [GET /alerts][400] getAlertsBadRequest  bad matcher format: $bad", 0 ) unless $f;
        my $now = now_epoch($dev);
        my $sil = $svc->{silences} || [];
        $_ = _am_silence_view( $svc, $_, $now ) for @$sil;
        my $t = $svc->{alert_targets} || {};
        my @alerts = @{ $svc->{alerts} || [] };
        my $since = sub { $alerts[ $_[0] ]{since} // '2026-10-24 06:58:12 UTC' };
        my @rows;
        # sorted by start, as amtool prints them
        for my $i ( sort { $since->($a) cmp $since->($b) || $a <=> $b } 0 .. $#alerts ) {
            my $al  = $alerts[$i];
            my $lab = { %{ $t->{ $al->{target} // '' } || {} }, alertname => $al->{alertname} };
            next unless _am_matches( $f, $lab );
            my $suppressed = grep { $_->{state} eq 'active' && _am_matches( $_->{_matchers}, $lab ) } @$sil;
            next unless $suppressed ? $silenced : $active;
            push @rows, [ $al->{alertname}, $since->($i), $al->{summary} // '', $suppressed ? 'suppressed' : 'active' ];
        }
        return ( _am_table( [ 'Alertname', 'Starts At', 'Summary', 'State' ], @rows ), 1 );
    }
    if ( $cmd ne 'check-config' ) { push @GAPS, join( ' ', 'amtool', @$av ); return ( '', 0 ) }
    my @files = @$rest;
    # every path is looked up before any file is checked
    for my $f (@files) { return ( "amtool: error: path '$f' does not exist", 0 ) unless defined _file_text( $dev, $f ) }
    my ( @out, $failed );
    for my $f (@files) {
        my $e = check_alertmanager( $dev, $f );
        if (@$e) { push @out, "Checking '$f'  FAILED: $e->[0]", ''; $failed++; next }
        my ($d) = _yaml( _file_text( $dev, $f ) );
        # the number of entries under templates, then whether their files parse
        my $tp = $d->{templates} // [];
        if ( ref $tp ne 'ARRAY' || @$tp && !_am_templates_ok( $dev, $f, $tp ) ) { push @GAPS, join( ' ', 'amtool', @$av ); return ( '', 0 ) }
        push @out, "Checking '$f'  SUCCESS", 'Found:', ' - global config', ' - route', ' - ' . scalar( @{ $d->{inhibit_rules} || [] } ) . ' inhibit rules',
            ' - ' . scalar( @{ $d->{receivers} || [] } ) . ' receivers', ' - ' . @$tp . ' templates', ( @$tp ? '  SUCCESS' : () ), '';
    }
    push @out, "amtool: error: failed to validate $failed file(s)" if $failed;
    pop @out while @out && $out[-1] eq '';
    return ( join( "\n", @out ), $failed ? 0 : 1 );
}

1;
