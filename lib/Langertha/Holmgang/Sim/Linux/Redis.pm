package Langertha::Holmgang::Sim::Linux::Redis;
# ABSTRACT: Redis on a simulated Linux server — redis-cli, CONFIG GET/SET/REWRITE, INFO, BGSAVE

use strict;
use warnings;
use utf8;

use JSON::MaybeXS ();
use Langertha::Holmgang::Shell ();
use Langertha::Holmgang::Sim::Linux ();

our $VERSION = '0.003';

=synopsis

  # from the Linux simulator: redis-cli, effect of a service start/restart
  my ( $out, $ok ) = Langertha::Holmgang::Sim::Linux::Redis::redis_cli( $dev, \@argv, $ctx, $stdin );
  Langertha::Holmgang::Sim::Linux::Redis::service_event( $dev, 'restart', $state );

=description

A Redis server (Debian 12, Redis 7.0) on a device of type C<linux>. The state lives under C<redis> of the device,
the configuration file under C<files>, the service under C<services> (name in
C<redis.service>):

  redis:
    service:  redis-server
    conf:     /etc/redis/redis.conf
    running:  { maxmemory: "2147483648", maxmemory-policy: noeviction, … }  # running values (bytes)
    keys:     { db0: 182344 }          # keys in memory
    saved:    { db0: 182344 }          # as of the last successful save (RDB)
    used_memory: 2147480000            # in use (bytes)
    clients:  41
    rdb_ok:   true                     # last save succeeded
    rdb_changes: 0                     # changes since the last save
    bgsave_needs: [ { state: …, regex: … }, { can: { user: redis, write: /var/lib/redis } } ]
    fork_needs:   [ … ]                # like a service's needs; without them BGSAVE succeeds
    replica:  { host: 10.20.0.31, port: 6379, primary: db-a }   # replica of (device primary)
    stats:    { evicted_keys: 0, rejected_connections: 0 }
    data:                              # database 0: the keys whose values are known, by type
      greeting: hello                  #   string
      queue:    [ a, b, c ]            #   list
      user:1:   { name: alice }        #   hash (any other mapping)
      tags:     { set: [ x, y ] }      #   set
      board:    { zset: { alice: 10 } }  # sorted set (member: score)
    data_dbs:                          # the other databases, keyed like keys
      db1:      { session: abc }       #   same shape as data

Each database has its own store: C<data> for database 0, C<data_dbs.dbN> for
database N (C<redis-cli -n N>, C<-u redis://…/N>); what is written in one is
not read in another. A store is the whole database when it holds as many keys
as C<keys.dbN> says (or C<keys.dbN> is not given, or the database is empty):
then C<KEYS>, C<SCAN>, C<RANDOMKEY>, C<redis-cli --scan> and reads of missing
keys answer from it. When the database holds more keys than its store knows,
listing keys and reading, writing or deleting a key the store does not know
(C<SET>, C<SETEX>, C<INCR>, C<HSET>, C<LPUSH>, C<EXPIRE>, C<DEL> …) are a
simulation gap: whether the key exists and what it holds decide the answer and
the key count. An error Redis reports before it looks the key up (arguments,
C<MISCONF>, C<OOM>, C<READONLY>) is still that error.

Without C<running>, the file applies (with the defaults of Redis 7.0). A start
or restart of the service rereads the file. On shutdown
Redis saves (if C<save> is set); if that fails (C<bgsave_needs>), the
restart discards what was added since the last save (C<keys> = C<saved>). After
a failed save Redis retries on its own (here: on the
next call of C<redis-cli>, once the conditions hold). If the file is broken
(unknown directive, wrong value), the service does not start.

B<redis-cli> (C<-h>, C<-p>, C<-a>, C<--pass>, C<--user>, C<--no-auth-warning>,
C<-n>, C<--raw>, command as arguments or line by line on stdin; C<-n> and the
database of C<-u> are read like C<atoi>, and a database outside C<databases>
is not selected: C<SELECT n failed: ERR DB index is out of range>, the command
runs on database 0, C<--scan> ends with exit status 1): C<PING>,
C<AUTH>, C<INFO [section]>, C<CONFIG GET pattern>, C<CONFIG SET k v [k v …]>
(checked like Redis: unknown, immutable, list of values), C<CONFIG REWRITE>
(writes the running values to the file), C<CONFIG RESETSTAT>, C<DBSIZE>,
C<BGSAVE>, C<SAVE>, C<LASTSAVE>, C<SLOWLOG GET [n]|LEN|RESET>, C<DEBUG SLEEP s> (from
C<slowlog-log-slower-than> on, an entry in the slowlog, at most C<slowlog-max-len>), C<ROLE>, C<REPLICAOF|SLAVEOF host port|NO
ONE>, C<CLIENT LIST>, C<ACL WHOAMI>, C<SHUTDOWN> (stops the service),
C<FLUSHALL>/C<FLUSHDB> C<[ASYNC|SYNC]> (anything else: C<ERR syntax error>; empties the key
count and the store of every or the selected database, counts C<flushed>; with save points
C<FLUSHALL> saves at once, so C<saved> is empty and a later restart does not bring the old
keys back; if that save fails, the old save stays and the last save status is unchanged),
C<SET key value [NX|XX] [GET] [EX|PX|EXAT|PXAT n|KEEPTTL]> (the options and the expire time
checked like Redis; the expiry itself is not modelled, C<TTL> stays -1), C<SETEX>,
C<GET>/C<DEL>/C<EXISTS> (every key named counts, repeated ones too)/C<TTL>/C<TYPE>,
C<EXPIRE>, C<INCR>/C<INCRBY>/C<DECR>/C<DECRBY> (64-bit integers; text, overflow and the wrong type
answer the error of Redis) and C<LPUSH>/C<RPUSH>/C<HSET> on the store of the selected database (writes refused with C<MISCONF> or C<OOM> like
Redis). Reads like Redis 7.0: C<KEYS pattern> and C<SCAN cursor [MATCH p] [COUNT n] [TYPE t]>
(glob as Redis, case-sensitive; keys in sorted order, the cursor is the position in
that order; MATCH and TYPE filter after fetching, as in Redis), C<RANDOMKEY> (only
with no or one key; otherwise random, a gap), C<STRLEN>, C<TYPE>,
C<LLEN>/C<LRANGE>/C<LINDEX>, C<HGET>/C<HGETALL>/C<HLEN>/C<HKEYS>/C<HVALS>/C<HEXISTS>
(fields sorted), C<SMEMBERS>/C<SCARD>/C<SISMEMBER> (members sorted),
C<ZRANGE key start stop [REV] [WITHSCORES]>/C<ZCARD>/C<ZSCORE>, C<OBJECT ENCODING>
(the encodings of 7.0 with the default limits), C<COMMAND COUNT>; the wrong type
answers C<WRONGTYPE>, wrong argument counts the real error. A real command that is
not modelled (C<EVAL>, C<FUNCTION>, C<OBJECT IDLETIME>, C<COMMAND INFO>, C<ZRANGE … BYSCORE>, …)
is a gap; a command Redis 7.0 does not have is "unknown command". Options of
redis-cli beyond those above: C<--scan [--pattern p]> (one key per line), C<-x>
(stdin as last argument), C<-r n> (repeat; C<-i> is accepted, there is no clock),
C<-c>, C<-e>, C<-2>, C<-v>; an option redis-cli does not have ends it with
"Unrecognized option or bad number of args" (so does a value written onto its
option, C<-apassword>, C<-n1>), other real options are a gap.
A restart that discards unsaved data increments C<lost> — rules
check data loss on it instead of on the key count. Without a running service or on an address
Redis is not bound to: "Connection refused"; with C<requirepass> and no
password: C<NOAUTH>. A password (C<-a>, C<--pass>, C<-u redis://[[user:]password@]host>)
makes redis-cli send C<AUTH [user] password>: a wrong password, an empty user
(C<redis://:pw@host>) or a password without C<requirepass> (and without a user) prints
C<AUTH failed: …>; redis-cli then selects no database and sends the command without
being logged in. Anything else is a B<simulation gap>.

Pure functions on the state, neutral.

=cut

our @GAPS;
our %REAL_CMD;    # echte Redis-Befehle ohne Nachbildung (unten)
our $LLONG_MAX = 9223372036854775807;    # Grenzen von INCR/DECR (long long)
our $LLONG_MIN = -$LLONG_MAX - 1;

# Vorgaben von Redis 7.0 (Debian 12); Werte wie CONFIG GET sie zeigt
our %DEFAULT = (
    bind                          => '127.0.0.1 -::1',
    port                          => '6379',
    'protected-mode'              => 'yes',
    requirepass                   => '',
    masterauth                    => '',
    masteruser                    => '',
    maxmemory                     => '0',
    'maxmemory-policy'            => 'noeviction',
    'maxmemory-samples'           => '5',
    maxclients                    => '10000',
    save                          => '3600 1 300 100 60 10000',
    appendonly                    => 'no',
    appendfsync                   => 'everysec',
    dir                           => '/var/lib/redis',
    dbfilename                    => 'dump.rdb',
    timeout                       => '0',
    'tcp-keepalive'               => '300',
    'tcp-backlog'                 => '511',
    databases                     => '16',
    loglevel                      => 'notice',
    logfile                       => '/var/log/redis/redis-server.log',
    daemonize                     => 'yes',
    supervised                    => 'auto',
    pidfile                       => '/run/redis/redis-server.pid',
    'stop-writes-on-bgsave-error' => 'yes',
    'rdbcompression'              => 'yes',
    'replica-read-only'           => 'yes',
    'replica-serve-stale-data'    => 'yes',
    'lazyfree-lazy-eviction'      => 'no',
    'slowlog-log-slower-than'     => '10000',
    'slowlog-max-len'             => '128',
    'notify-keyspace-events'      => '',
);

our %IMMUTABLE = map { $_ => 1 } qw( daemonize supervised databases pidfile );
our %BYTES     = map { $_ => 1 } qw( maxmemory );
our %BOOL      = map { $_ => 1 } qw( protected-mode appendonly daemonize stop-writes-on-bgsave-error rdbcompression
    replica-read-only replica-serve-stale-data lazyfree-lazy-eviction );
# Reihenfolge wie in den Meldungen von Redis 7.0 (loglevel nothing gibt es erst ab 7.2)
our %ENUM = (
    'maxmemory-policy' => [qw( volatile-lru volatile-lfu volatile-random volatile-ttl allkeys-lru allkeys-lfu allkeys-random noeviction )],
    appendfsync        => [qw( everysec always no )],
    loglevel           => [qw( debug verbose notice warning )],
    supervised         => [qw( upstart systemd auto no )],
);
our %ALIAS = ( slaveof => 'replicaof', 'slave-read-only' => 'replica-read-only', 'slave-serve-stale-data' => 'replica-serve-stale-data' );

# Direktiven mit mehr als einem Wert (Redis 7.0.15); jede andere verlangt genau einen
our %MULTI_ARG = map { $_ => 1 } qw( bind save replicaof client-output-buffer-limit latency-tracking-info-percentiles
    shutdown-on-sigint shutdown-on-sigterm oom-score-adj-values include rename-command user loadmodule sentinel );

# alle Direktiven, die Redis 7.0.15 in einer Datei annimmt (CONFIG GET * samt Alias-Namen,
# dazu die Sonderfaelle); nachgebildet sind nur die aus %DEFAULT, die anderen gelten unbesehen
our %DIRECTIVE = map { $_ => 1 } qw(
    aclfile acllog-max-len acl-pubsub-default activedefrag active-defrag-cycle-max active-defrag-cycle-min active-defrag-ignore-bytes
    active-defrag-max-scan-fields active-defrag-threshold-lower active-defrag-threshold-upper active-expire-effort
    activerehashing always-show-logo aof-disable-auto-gc aof-load-truncated aof_rewrite_cpulist aof-rewrite-incremental-fsync
    aof-timestamp-enabled aof-use-rdb-preamble appenddirname appendfilename appendfsync appendonly auto-aof-rewrite-min-size
    auto-aof-rewrite-percentage bgsave_cpulist bind bind-source-addr bio_cpulist busy-reply-threshold client-output-buffer-limit
    client-query-buffer-limit cluster-allow-pubsubshard-when-down cluster-allow-reads-when-down cluster-allow-replica-migration
    cluster-announce-bus-port cluster-announce-hostname cluster-announce-ip cluster-announce-port cluster-announce-tls-port
    cluster-config-file cluster-enabled cluster-link-sendbuf-limit cluster-migration-barrier cluster-node-timeout cluster-port
    cluster-preferred-endpoint-type cluster-replica-no-failover cluster-replica-validity-factor cluster-require-full-coverage
    cluster-slave-no-failover cluster-slave-validity-factor crash-log-enabled crash-memcheck-enabled daemonize databases dbfilename
    dir disable-thp dynamic-hz enable-debug-command enable-module-command enable-protected-configs hash-max-listpack-entries
    hash-max-listpack-value hash-max-ziplist-entries hash-max-ziplist-value hll-sparse-max-bytes hz ignore-warnings include
    io-threads io-threads-do-reads jemalloc-bg-thread latency-monitor-threshold latency-tracking latency-tracking-info-percentiles
    lazyfree-lazy-eviction lazyfree-lazy-expire lazyfree-lazy-server-del lazyfree-lazy-user-del lazyfree-lazy-user-flush
    lfu-decay-time lfu-log-factor list-compress-depth list-max-listpack-size list-max-ziplist-size loadmodule logfile loglevel
    lua-time-limit masterauth masteruser maxclients maxmemory maxmemory-clients maxmemory-eviction-tenacity maxmemory-policy
    maxmemory-samples min-replicas-max-lag min-replicas-to-write min-slaves-max-lag min-slaves-to-write no-appendfsync-on-rewrite
    notify-keyspace-events oom-score-adj oom-score-adj-values pidfile port proc-title-template propagation-error-behavior
    protected-mode proto-max-bulk-len rdbchecksum rdbcompression rdb-del-sync-files rdb-save-incremental-fsync rename-command
    repl-backlog-size repl-backlog-ttl repl-disable-tcp-nodelay repl-diskless-load repl-diskless-sync repl-diskless-sync-delay
    repl-diskless-sync-max-replicas replica-announced replica-announce-ip replica-announce-port replica-ignore-disk-write-errors
    replica-ignore-maxmemory replica-lazy-flush replicaof replica-priority replica-read-only replica-serve-stale-data
    repl-ping-replica-period repl-ping-slave-period repl-timeout requirepass sanitize-dump-payload save sentinel server_cpulist
    set-max-intset-entries set-proc-title shutdown-on-sigint shutdown-on-sigterm shutdown-timeout slave-announce-ip
    slave-announce-port slave-ignore-maxmemory slave-lazy-flush slaveof slave-priority slave-read-only slave-serve-stale-data
    slowlog-log-slower-than slowlog-max-len socket-mark-id stop-writes-on-bgsave-error stream-node-max-bytes stream-node-max-entries
    supervised syslog-enabled syslog-facility syslog-ident tcp-backlog tcp-keepalive timeout tls-auth-clients tls-ca-cert-dir
    tls-ca-cert-file tls-cert-file tls-ciphers tls-ciphersuites tls-client-cert-file tls-client-key-file tls-client-key-file-pass
    tls-cluster tls-dh-params-file tls-key-file tls-key-file-pass tls-port tls-prefer-server-ciphers tls-protocols tls-replication
    tls-session-cache-size tls-session-cache-timeout tls-session-caching tracking-table-max-keys unixsocket unixsocketperm user
    zset-max-listpack-entries zset-max-listpack-value zset-max-ziplist-entries zset-max-ziplist-value
);

sub _bytes {
    my ($v) = @_;
    return undef unless defined $v && $v =~ /\A\s*(\d+)\s*(b|k|kb|m|mb|g|gb)?\s*\z/i;
    my %f = ( '' => 1, b => 1, k => 1000, kb => 1024, m => 1000_000, mb => 1024**2, g => 1000_000_000, gb => 1024**3 );
    return $1 * $f{ lc( $2 // '' ) };
}

sub _human_bytes {
    my ($n) = @_;
    for ( [ 1024**3, 'gb' ], [ 1024**2, 'mb' ], [ 1024, 'kb' ] ) {
        return ( $n / $_->[0] ) . $_->[1] if $n && $n % $_->[0] == 0;
    }
    return "$n";
}

sub _info_human {
    my ($n) = @_;
    for ( [ 1024**3, 'G' ], [ 1024**2, 'M' ], [ 1024, 'K' ] ) { return sprintf( '%.2f%s', $n / $_->[0], $_->[1] ) if $n >= $_->[0] }
    return "${n}B";
}

sub _file_text {
    my ( $dev, $p ) = @_;
    my $e = ( $dev->{files} || {} )->{$p};
    return undef unless defined $e;
    return ref $e eq 'HASH' ? $e->{content} // '' : $e;
}

sub _set_file {
    my ( $dev, $p, $t ) = @_;
    my $e = $dev->{files}{$p};
    if ( ref $e eq 'HASH' ) { my %n = %$e; delete @n{qw( size link )}; $n{content} = $t; $dev->{files}{$p} = \%n }
    else { $dev->{files}{$p} = $t }
    return;
}

# Wert pruefen und normalisieren: ( wert ) oder ( undef, fehlertext )
sub _check_value {
    my ( $k, $v ) = @_;
    $v //= '';
    if ( $BYTES{$k} ) {
        my $b = _bytes($v) // return ( undef, "argument must be a memory value" );
        return ("$b");
    }
    if ( $BOOL{$k} ) {
        my $x = lc $v;
        return ( undef, "argument must be 'yes' or 'no'" ) unless $x eq 'yes' || $x eq 'no';
        return ($x);
    }
    if ( my $l = $ENUM{$k} ) {
        my $x = lc $v;
        return ( undef, 'argument(s) must be one of the following: ' . join( ', ', @$l ) ) unless grep { $_ eq $x } @$l;
        return ($x);
    }
    if ( $k =~ /\A(?:port|maxclients|databases|timeout|tcp-keepalive|tcp-backlog|maxmemory-samples|slowlog-log-slower-than|slowlog-max-len)\z/ ) {
        return ( undef, 'argument couldn\'t be parsed into an integer' ) unless $v =~ /\A-?\d+\z/;
        return ( undef, 'argument must be between 0 and 65535 inclusive' ) if $k eq 'port' && ( $v < 0 || $v > 65535 );
        return ("$v");
    }
    return ($v);
}

=func parse_conf

  my ( $values, $lineno, $line, $reason ) = parse_conf( $text );

Reads a F<redis.conf> over the defaults of Redis 7.0: the values (as
C<CONFIG GET> shows them) or C<undef> with line and reason of the first error.
Every directive of Redis 7.0.15 is accepted; the values of those Redis
reports through C<CONFIG GET> here (the defaults above) are checked like
Redis checks them, the others are taken as they are.

=cut

sub parse_conf {
    my ($text) = @_;
    my %v = %DEFAULT;
    my $n = 0;
    for my $line ( split /\n/, $text // '' ) {
        $n++;
        $line =~ s/\A[ \t\r]+|[ \t\r]+\z//g;    # Redis zeigt die Zeile ohne Leerraum an den Enden
        next if $line eq '' || $line =~ /\A#/;
        my ( $k, $rest ) = $line =~ /\A(\S+)\s*(.*?)\z/;
        my @args = $rest =~ /("(?:\\.|[^"\\])*"|'[^']*'|\S+)/g;
        $k = lc $k;
        return ( undef, $n, $line, 'Bad directive or wrong number of arguments' ) unless $DIRECTIVE{$k} && ( $k ne 'include' || @args == 1 );
        $k = $ALIAS{$k} // $k;
        return ( undef, $n, $line, 'wrong number of arguments' ) unless $MULTI_ARG{$k} || @args == 1;
        next unless exists $DEFAULT{$k} || $k eq 'replicaof';
        ( my $val = $rest ) =~ s/\A"(.*)"\z/$1/;
        if ( $k eq 'replicaof' ) { $v{replicaof} = $val; next }
        if ( $k eq 'save' ) {
            return ( undef, $n, $line, 'Invalid save parameters' ) if @args % 2 && $val ne '';
            $v{save} = $v{_save_seen}++ ? "$v{save} $val" : $val; $v{save} = '' if $val eq '""' || $val eq ''; next;
        }
        my ( $x, $err ) = _check_value( $k, $k eq 'bind' ? $rest : $val );
        return ( undef, $n, $line, $err ) unless defined $x;
        $v{$k} = $x;
    }
    delete $v{_save_seen};
    return ( \%v );
}

sub _running {
    my ($dev) = @_;
    my $r = $dev->{redis};
    if ( !$r->{running} ) {
        my ($v) = parse_conf( _file_text( $dev, $r->{conf} // '/etc/redis/redis.conf' ) );
        $r->{running} = $v // {%DEFAULT};
    }
    return $r->{running};
}

=func conf_error

  my $lines = conf_error( $dev );   # undef or [ journal lines ]

Error in the configuration file, as Redis reports it on start.

=cut

sub conf_error {
    my ($dev) = @_;
    my $r = $dev->{redis} or return undef;
    my ( $v, $n, $line, $why ) = parse_conf( _file_text( $dev, $r->{conf} // '/etc/redis/redis.conf' ) );
    return undef if $v;
    return [ '*** FATAL CONFIG FILE ERROR (Redis 7.0.15) ***', "Reading the configuration file, at line $n", ">>> '$line'", $why ];
}

=func file_error

  my $out = file_error( $text );   # undef or the error redis-server prints

What C<redis-server /path/to/file.conf> prints for a broken file (on stderr,
exit status 1): the C<FATAL CONFIG FILE ERROR> block. C<undef> when the file
holds no error Redis would report while reading it, and for a file with
C<include> (its lines are counted with the included file's).

=cut

sub file_error {
    my ($text) = @_;
    return undef if ( $text // '' ) =~ /^[ \t]*include\b/mi;
    my ( $v, $n, $line, $why ) = parse_conf($text);
    return undef if $v;
    return join "\n", '', '*** FATAL CONFIG FILE ERROR (Redis 7.0.15) ***', "Reading the configuration file, at line $n", ">>> '$line'", $why;
}

=func service_event

  service_event( $dev, 'start'|'restart'|'stop', $state );

Effect on Redis when its service starts, restarts or stops.

=cut

sub service_event {
    my ( $dev, $verb, $state ) = @_;
    my $r = $dev->{redis} or return;
    # beim Herunterfahren sichert Redis, wenn Sicherungspunkte gesetzt sind (scheitert es, ist der Rest weg)
    _bgsave($dev) if ( $verb eq 'restart' || $verb eq 'stop' ) && ( _running($dev)->{save} // '' ) ne '';
    if ( $verb eq 'start' || $verb eq 'restart' ) {
        my ($v) = parse_conf( _file_text( $dev, $r->{conf} // '/etc/redis/redis.conf' ) );
        $r->{running} = $v if $v;
        # was seit der letzten Sicherung dazukam, ist weg (RDB wird geladen); lost zaehlt es
        if ( $r->{saved} && JSON::MaybeXS->new( canonical => 1 )->encode( $r->{saved} ) ne JSON::MaybeXS->new( canonical => 1 )->encode( $r->{keys} || {} ) ) {
            my $diff = _keys_total($r) - do { my $n = 0; $n += $_ for values %{ $r->{saved} }; $n };
            $r->{lost} = ( $r->{lost} // 0 ) + ( $diff > 0 ? $diff : 1 ) if $verb eq 'restart' || $diff;
            $r->{keys} = { %{ $r->{saved} } };
            delete @{$r}{qw( data data_dbs )};    # ungesicherte Einzelwerte sind ebenso weg
        }
        $r->{rdb_changes} = 0 if $r->{rdb_changes};
        $r->{rdb_ok} = JSON::MaybeXS::true() unless $r->{rdb_ok};
    }
    return;
}

sub _active {
    my ($dev) = @_;
    my $svc = ( $dev->{services} || {} )->{ $dev->{redis}{service} // 'redis-server' };
    return $svc && $svc->{active} ? 1 : 0;
}

sub _bound_to {
    my ( $dev, $host ) = @_;
    my $b = _running($dev)->{bind} // '';
    my @a = map { s/\A-//r } split /\s+/, $b;
    return 1 if grep { $_ eq '0.0.0.0' || $_ eq '*' } @a;
    $host = '127.0.0.1' if $host eq 'localhost';
    return scalar grep { $_ eq $host } @a;
}

sub _need_failing {
    my ( $dev, $needs ) = @_;
    return Langertha::Holmgang::Sim::Linux::_failing_need( $dev, { needs => $needs || [] } );
}

sub _bgsave {
    my ($dev) = @_;
    my $r = $dev->{redis};
    my $bad = _need_failing( $dev, $r->{fork_needs} ) || _need_failing( $dev, $r->{bgsave_needs} );
    if ($bad) {
        $r->{rdb_ok} = JSON::MaybeXS::false() if $r->{rdb_ok} // 1;
        return 0;
    }
    _write_rdb($dev);
    return 1;
}

# eine gelungene Sicherung: Stand, Datei, Zeit; der Status der letzten Sicherung ist ok
sub _write_rdb {
    my ($dev) = @_;
    my $r = $dev->{redis};
    $r->{rdb_ok} = JSON::MaybeXS::true() unless $r->{rdb_ok};
    $r->{saved}  = { %{ $r->{keys} || {} } };
    # die Sicherung schreibt dir/dbfilename neu (temp-Datei, dann umbenannt: redis:redis 0660, neue Zeit)
    my $run = _running($dev);
    ( my $dir = $run->{dir} // '/var/lib/redis' ) =~ s{/+\z}{};
    my $p   = "$dir/" . ( $run->{dbfilename} // 'dump.rdb' );
    my $old = ref $dev->{files}{$p} eq 'HASH' ? $dev->{files}{$p} : {};
    $dev->{files}{$p} = { content => '', size => $old->{size} // '1M', owner => 'redis', group => 'redis', mode => '0660',
        mtime => Langertha::Holmgang::Sim::Linux::_clock($dev) };
    $r->{rdb_changes} = 0 if $r->{rdb_changes};
    $r->{lastsave} = ( $r->{lastsave} // 1792821600 ) + 60;
    return;
}

sub _keys_total { my ($r) = @_; my $n = 0; $n += $_ for values %{ $r->{keys} || {} }; return $n }

sub _info {
    my ( $dev, $sec ) = @_;
    my $r   = $dev->{redis};
    my $run = _running($dev);
    my $used = $r->{used_memory} // 1048576;
    my $max  = $run->{maxmemory} // 0;
    my %s;
    $s{server} = [ 'redis_version:7.0.15', 'redis_mode:standalone', 'os:Linux 6.1.0-26-amd64 x86_64', 'process_id:' . ( $r->{pid} // 811 ),
        "tcp_port:$run->{port}", 'uptime_in_seconds:' . ( $r->{uptime} // 1728000 ), 'uptime_in_days:' . int( ( $r->{uptime} // 1728000 ) / 86400 ),
        'executable:/usr/bin/redis-server', 'config_file:' . ( $r->{conf} // '/etc/redis/redis.conf' ) ];
    $s{clients} = [ 'connected_clients:' . ( $r->{clients} // 3 ), 'maxclients:' . ( $r->{effective_maxclients} // $run->{maxclients} ),
        'blocked_clients:0' ];
    $s{memory} = [ "used_memory:$used", 'used_memory_human:' . _info_human($used), 'used_memory_rss:' . int( $used * 1.08 ),
        'used_memory_peak:' . ( $r->{used_memory_peak} // $used ), "maxmemory:$max", 'maxmemory_human:' . _info_human($max),
        "maxmemory_policy:$run->{'maxmemory-policy'}", 'mem_fragmentation_ratio:1.08', 'mem_allocator:jemalloc-5.3.0' ];
    $s{persistence} = [ 'loading:0', 'rdb_changes_since_last_save:' . ( $r->{rdb_changes} // 0 ), 'rdb_bgsave_in_progress:0',
        'rdb_last_save_time:' . ( $r->{lastsave} // 1792821600 ), 'rdb_last_bgsave_status:' . ( ( $r->{rdb_ok} // 1 ) ? 'ok' : 'err' ),
        'rdb_last_bgsave_time_sec:' . ( ( $r->{rdb_ok} // 1 ) ? 2 : -1 ), 'aof_enabled:' . ( $run->{appendonly} eq 'yes' ? 1 : 0 ),
        'aof_last_write_status:ok' ];
    my $st = $r->{stats} || {};
    $s{stats} = [ 'total_connections_received:' . ( $st->{total_connections_received} // 912233 ), 'rejected_connections:' . ( $st->{rejected_connections} // 0 ),
        'expired_keys:' . ( $st->{expired_keys} // 0 ), 'evicted_keys:' . ( $st->{evicted_keys} // 0 ), 'keyspace_hits:' . ( $st->{keyspace_hits} // 1200443 ),
        'keyspace_misses:' . ( $st->{keyspace_misses} // 80211 ) ];
    if ( my $p = _replica_of( $dev ) ) {
        my $up = _link_up( $dev, $p );
        $s{replication} = [ 'role:slave', "master_host:$p->{host}", "master_port:$p->{port}", 'master_link_status:' . ( $up ? 'up' : 'down' ),
            'master_last_io_seconds_ago:' . ( $up ? 1 : -1 ), 'master_sync_in_progress:0', 'slave_read_only:1', 'connected_slaves:0' ];
    }
    else { $s{replication} = [ 'role:master', 'connected_slaves:' . ( $r->{connected_slaves} // 0 ), 'master_repl_offset:' . ( $r->{repl_offset} // 0 ) ] }
    $s{cpu} = [ 'used_cpu_sys:812.441201', 'used_cpu_user:1503.120044' ];
    $s{keyspace} = [ map { "$_:keys=$r->{keys}{$_},expires=0,avg_ttl=0" } grep { $r->{keys}{$_} } sort keys %{ $r->{keys} || {} } ];
    my @order = qw( server clients memory persistence stats replication cpu keyspace );
    my @want = !defined $sec || $sec eq '' || $sec =~ /\A(?:all|everything|default)\z/i ? @order : grep { $_ eq lc $sec } @order;
    return join "\n", map { ( '# ' . ucfirst($_), @{ $s{$_} }, '' ) } @want;
}

# Replikat: { host, port, primary } aus dem laufenden replicaof
sub _replica_of {
    my ($dev) = @_;
    my $ro = _running($dev)->{replicaof} // '';
    return undef unless $ro =~ /\A(\S+)\s+(\d+)\z/ && lc $1 ne 'no';
    my ( $host, $port ) = ( $1, $2 );
    # Primaer: das Geraet mit dieser Adresse (auch nach einer Umschaltung), sonst replica.primary
    my $state = $Langertha::Holmgang::Sim::Linux::CTX ? $Langertha::Holmgang::Sim::Linux::CTX->{state} : {};
    my ($by_addr) = grep { ref $state->{$_} eq 'HASH' && $state->{$_}{redis} && grep { $_ eq $host } _addrs( $state->{$_} ) } sort keys %$state;
    return { host => $host, port => $port, primary => $by_addr // ( $dev->{redis}{replica} || {} )->{primary} };
}

sub _addrs {
    my ($dev) = @_;
    return map { s{/\d+\z}{}r } map { @{ $_->{addr} || [] } } grep { ref eq 'HASH' } values %{ $dev->{interfaces} || {} };
}

# Verbindung zum Primaer steht, wenn es ihn gibt, er laeuft und masterauth zu seinem requirepass passt
sub _link_up {
    my ( $dev, $p ) = @_;
    my $state = $Langertha::Holmgang::Sim::Linux::CTX ? $Langertha::Holmgang::Sim::Linux::CTX->{state} : undef;
    my $pd = $state && defined $p->{primary} ? $state->{ $p->{primary} } : undef;
    return 0 unless $pd && $pd->{redis} && _active($pd);
    my $prun = _running($pd);
    return 0 unless _bound_to( $pd, $p->{host} ) && $prun->{port} eq $p->{port};
    return ( $prun->{requirepass} // '' ) eq '' || ( _running($dev)->{masterauth} // '' ) eq $prun->{requirepass} ? 1 : 0;
}

sub _glob_re { my ($g) = @_; ( my $re = quotemeta $g ) =~ s/\\\*/.*/g; $re =~ s/\\\?/./g; return qr/\A$re\z/i }

sub _fmt_bulk_list {
    my ( $raw, @v ) = @_;
    return _reply( $raw, [ arr => [ map { [ bulk => $_ ] } @v ] ] );
}

# Glob wie Redis (stringmatchlen): * ? [abc] [^a] [a-z] \x, Gross/klein unterschieden
sub _match_re {
    my ($g) = @_;
    my $re = '';
    my @c = split //, $g;
    while (@c) {
        my $c = shift @c;
        if    ( $c eq '*' ) { $re .= '.*' }
        elsif ( $c eq '?' ) { $re .= '.' }
        elsif ( $c eq '\\' && @c ) { $re .= quotemeta shift @c }
        elsif ( $c eq '[' && grep { $_ eq ']' } @c ) {
            my $not = @c && $c[0] eq '^' ? shift @c : '';
            my $cls = '';
            while ( @c && $c[0] ne ']' ) {
                my $x = shift @c;
                $x = shift @c if $x eq '\\' && @c;
                if ( @c > 1 && $c[0] eq '-' && $c[1] ne ']' ) {
                    shift @c;
                    my $y = shift @c;
                    ( $x, $y ) = ( $y, $x ) if $y lt $x;
                    $cls .= quotemeta($x) . '-' . quotemeta($y);
                }
                else { $cls .= quotemeta $x }
            }
            shift @c;
            $re .= length $cls ? "[$not$cls]" : $not ? '.' : '(?!)';
        }
        else { $re .= quotemeta $c }
    }
    return qr/\A$re\z/s;
}

# Antworten: [ int => n ], [ bulk => s ], [ 'nil' ], [ status => s ], [ arr => [ … ] ];
# gezeigt wie redis-cli am Terminal (Nummern rechtsbuendig, Verschachtelung eingerueckt) oder --raw
sub _repr {
    my ($s) = @_;
    utf8::encode($s);
    my %esc = ( "\\" => '\\\\', '"' => '\\"', "\n" => '\\n', "\r" => '\\r', "\t" => '\\t', "\a" => '\\a', "\b" => '\\b' );
    $s =~ s{([^\x20-\x7e]|[\\"])}{ $esc{$1} // sprintf( '\\x%02x', ord $1 ) }ge;
    return qq{"$s"};
}

sub _tty {
    my ( $r, $prefix ) = @_;
    my ( $t, $v ) = @$r;
    return "(integer) $v" if $t eq 'int';
    return _repr($v) if $t eq 'bulk';
    return '(nil)' if $t eq 'nil';
    return $v if $t eq 'status';
    return '(empty array)' unless @$v;
    my $w = length scalar @$v;
    my $sub = $prefix . ( ' ' x ( $w + 2 ) );
    my $i = 0;
    return join "\n", map { $i++; ( $i == 1 ? '' : $prefix ) . sprintf( '%*d) ', $w, $i ) . _tty( $_, $sub ) } @$v;
}

sub _raw_reply {
    my ($r) = @_;
    my ( $t, $v ) = @$r;
    return $t eq 'nil' ? '' : $t eq 'arr' ? join( "\n", map { _raw_reply($_) } @$v ) : $v;
}

sub _reply { my ( $raw, $r ) = @_; return $raw ? _raw_reply($r) : _tty( $r, '' ) }

# Werte im Bestand data: Text = string, Liste = list, { set: [...] } = set,
# { zset: { mitglied: punkte } } = zset, jede andere Abbildung = hash
sub _type_of {
    my ($v) = @_;
    return 'none' unless defined $v;
    return 'string' unless ref $v;
    return 'list' if ref $v eq 'ARRAY';
    return 'set'  if keys %$v == 1 && ref $v->{set} eq 'ARRAY';
    return 'zset' if keys %$v == 1 && ref $v->{zset} eq 'HASH';
    return 'hash';
}

# Bestand der gewaehlten Datenbank: data fuer 0, data_dbs.dbN fuer die anderen;
# $create legt ihn fuer einen Schreibzugriff an
sub _data {
    my ( $r, $o, $create ) = @_;
    my $db = 'db' . ( $o->{db} // 0 );
    return $create ? ( $r->{data} //= {} ) : ( $r->{data} || {} ) if $db eq 'db0';
    return $create ? ( $r->{data_dbs}{$db} //= {} ) : ( ( $r->{data_dbs} || {} )->{$db} || {} );
}

# Kennt der Bestand die ganze Datenbank? Dann laesst sie sich aufzaehlen.
sub _covers {
    my ( $r, $o ) = @_;
    my $db = 'db' . ( $o->{db} // 0 );
    my $have = keys %{ _data( $r, $o ) };
    my $n = exists( ( $r->{keys} || {} )->{$db} ) ? $r->{keys}{$db} : $have;
    return $n == 0 ? 'empty' : $n == $have ? 'data' : undef;
}

sub _keys_of {
    my ( $r, $o ) = @_;
    my $c = _covers( $r, $o ) // return undef;
    return [] if $c eq 'empty';
    return [ sort keys %{ _data( $r, $o ) } ];
}

sub _int_text {
    my ($s) = @_;
    return 1 if defined $s && $s eq '0';    # wie string2ll in Redis: "-0" ist keine Zahl
    return 0 unless defined $s && $s =~ /\A(-?)([1-9]\d*)\z/;
    my ( $neg, $d ) = ( $1, $2 );
    return length $d < 19 || length $d == 19 && $d le ( $neg ? '9223372036854775808' : '9223372036854775807' ) ? 1 : 0;
}

sub _bytes_len { my ($s) = @_; utf8::encode($s); return length $s }

# SET key value [NX|XX] [GET] [EX s|PX ms|EXAT s|PXAT ms|KEEPTTL] und SETEX key s value wie
# Redis 7.0: ( { NX, XX, GET } ) oder ( undef, fehler ); dieselbe Option doppelt ist erlaubt,
# einander ausschliessende sind ein Syntaxfehler; die Ablaufzeit wird geprueft (ein Ablauf ist
# nicht nachgebildet: TTL bleibt -1)
sub _set_opts {
    my ( $dev, $cmd, @w ) = @_;
    my ( %f, $unit, $exp );
    if ( $cmd eq 'SETEX' ) { ( $unit, $exp ) = ( 'EX', $w[1] ) }
    else {
        my @o = @w[ 2 .. $#w ];
        while (@o) {
            my $x = uc shift @o;
            if ( $x eq 'NX' || $x eq 'XX' ) {
                return ( undef, 'ERR syntax error' ) if $f{ $x eq 'NX' ? 'XX' : 'NX' };
                $f{$x} = 1;
            }
            elsif ( $x eq 'GET' ) { $f{GET} = 1 }
            elsif ( $x eq 'KEEPTTL' && !$unit ) { $f{KEEPTTL} = 1 }
            elsif ( $x =~ /\A(?:EX|PX|EXAT|PXAT)\z/ && @o && !$f{KEEPTTL} && ( $unit // $x ) eq $x ) { ( $unit, $exp ) = ( $x, shift @o ) }
            else { return ( undef, 'ERR syntax error' ) }
        }
    }
    return ( \%f ) unless defined $unit;
    my $invalid = "ERR invalid expire time in '" . lc($cmd) . "' command";
    return ( undef, 'ERR value is not an integer or out of range' ) unless _int_text($exp);
    my $ms = $exp + 0;
    my $sec = $unit eq 'EX' || $unit eq 'EXAT';
    # Sekunden ueber LLONG_MAX/1000 liefen beim Umrechnen ueber; EX/PX zaehlen ab jetzt
    return ( undef, $invalid ) if $ms <= 0 || $sec && $ms > 9223372036854775;
    $ms *= 1000 if $sec;
    return ( undef, $invalid ) if ( $unit eq 'EX' || $unit eq 'PX' ) && $ms > $LLONG_MAX - Langertha::Holmgang::Sim::Linux::_dev_now($dev) * 1000;
    return ( \%f );
}

sub _score {
    my ($n) = @_;
    $n += 0;
    return $n == 9**9**9 ? 'inf' : $n == -9**9**9 ? '-inf' : sprintf( '%.17g', $n );
}

sub _zsorted {
    my ($z) = @_;
    return sort { $z->{$a} <=> $z->{$b} || $a cmp $b } keys %$z;
}

sub _set_sorted {
    my (@m) = @_;
    return ( grep { !_int_text($_) } @m ) ? sort @m : sort { $a <=> $b } @m;
}

# OBJECT ENCODING wie Redis 7.0 mit den Vorgaben (hash-max-listpack-entries 512, -value 64,
# set-max-intset-entries 512, zset-max-listpack-entries 128, -value 64; Listen immer quicklist)
sub _encoding {
    my ($v) = @_;
    my $t = _type_of($v);
    return _int_text($v) ? 'int' : _bytes_len($v) <= 44 ? 'embstr' : 'raw' if $t eq 'string';
    return 'quicklist' if $t eq 'list';
    if ( $t eq 'hash' ) {
        return keys %$v <= 512 && !( grep { _bytes_len($_) > 64 } %$v ) ? 'listpack' : 'hashtable';
    }
    if ( $t eq 'set' ) {
        my @m = @{ $v->{set} };
        return @m <= 512 && !( grep { !_int_text($_) } @m ) ? 'intset' : 'hashtable';
    }
    my @m = keys %{ $v->{zset} };
    return @m <= 128 && !( grep { _bytes_len($_) > 64 } @m ) ? 'listpack' : 'skiplist';
}

# Bereich wie LRANGE/ZRANGE: ( erster, letzter ) oder () fuer leer
sub _range {
    my ( $len, $s, $e ) = @_;
    $s += $len if $s < 0;
    $e += $len if $e < 0;
    $s = 0 if $s < 0;
    $e = $len - 1 if $e >= $len;
    return $s > $e || $s >= $len ? () : ( $s, $e );
}

sub _rewrite {
    my ($dev) = @_;
    my $r    = $dev->{redis};
    my $conf = $r->{conf} // '/etc/redis/redis.conf';
    my $text = _file_text( $dev, $conf );
    return 0 unless defined $text;
    my $run = _running($dev);
    my %seen;
    my $fmt = sub {
        my ($k) = @_;
        my $v = $run->{$k} // '';
        $v = _human_bytes($v) if $BYTES{$k};
        return $k eq 'save' && $v eq '' ? qq{save ""} : $v eq '' ? qq{$k ""} : "$k $v";
    };
    my @out;
    for my $line ( split /\n/, $text ) {
        my ($k) = $line =~ /\A\s*([A-Za-z][\w-]*)\s/;
        $k = $ALIAS{ lc( $k // '' ) } // lc( $k // '' );
        if ( length $k && ( exists $DEFAULT{$k} || $k eq 'replicaof' ) && $line !~ /\A\s*#/ ) {
            next if $seen{$k}++;    # doppelte Zeilen (save) fasst REWRITE zusammen
            push @out, $k eq 'replicaof' && !( $run->{replicaof} // '' ) ? () : $fmt->($k);
            next;
        }
        push @out, $line;
    }
    my @new = grep { !$seen{$_} && ( $run->{$_} // '' ) ne ( $DEFAULT{$_} // '' ) } sort keys %DEFAULT;
    push @new, 'replicaof' if !$seen{replicaof} && ( $run->{replicaof} // '' ) ne '';
    if (@new) {
        push @out, '# Generated by CONFIG REWRITE' unless grep { $_ eq '# Generated by CONFIG REWRITE' } @out;
        push @out, map { $fmt->($_) } @new;
    }
    _set_file( $dev, $conf, join( "\n", @out ) . "\n" );
    return 1;
}

sub _err { my ($m) = @_; return ( "(error) $m", 1 ) }

sub _gap { my (@w) = @_; push @GAPS, 'redis-cli ' . join( ' ', @w ); return ( '', 0 ) }

# Stelligkeit wie Redis (negativ: mindestens), samt Befehlsname
our %ARITY = ( STRLEN => 2, LLEN => 2, LRANGE => 4, LINDEX => 3, HGET => 3, HGETALL => 2, HLEN => 2, HKEYS => 2, HVALS => 2,
    HEXISTS => 3, SMEMBERS => 2, SCARD => 2, SISMEMBER => 3, ZRANGE => -4, ZCARD => 2, ZSCORE => 3, KEYS => 2, SCAN => -2,
    RANDOMKEY => 1 );
our %WANT = ( STRLEN => 'string', ( map { $_ => 'list' } qw( LLEN LRANGE LINDEX ) ), ( map { $_ => 'hash' } qw( HGET HGETALL HLEN HKEYS HVALS HEXISTS ) ),
    ( map { $_ => 'set' } qw( SMEMBERS SCARD SISMEMBER ) ), ( map { $_ => 'zset' } qw( ZRANGE ZCARD ZSCORE ) ) );

# Lesebefehle auf dem Bestand (data): ( ausgabe, ok ) oder () fuer "nicht hier"
sub _read {
    my ( $dev, $cmd, $w, $o ) = @_;
    my $r   = $dev->{redis};
    my $raw = $o->{raw};
    my @w   = @$w;
    my $out = sub { return ( _reply( $raw, $_[0] ), 1 ) };
    my $wrongtype = sub { return _err('WRONGTYPE Operation against a key holding the wrong kind of value') };
    my $notint = sub { return _err('ERR value is not an integer or out of range') };
    if ( $cmd eq 'OBJECT' ) {
        return _err("ERR wrong number of arguments for 'object' command") unless @w;
        my $sub = uc $w[0];
        return _gap( $cmd, @w ) if $sub =~ /\A(?:IDLETIME|FREQ|REFCOUNT|HELP)\z/;
        return _err("ERR unknown subcommand '$w[0]'. Try OBJECT HELP.") unless $sub eq 'ENCODING';
        return _err("ERR wrong number of arguments for 'object|encoding' command") unless @w == 2;
        my $d = _data( $r, $o );
        return _gap( $cmd, @w ) unless exists $d->{ $w[1] } || _covers( $r, $o );
        return $out->( defined $d->{ $w[1] } ? [ bulk => _encoding( $d->{ $w[1] } ) ] : ['nil'] );
    }
    if ( $cmd eq 'COMMAND' && uc( $w[0] // '' ) eq 'COUNT' ) {
        return _err("ERR wrong number of arguments for 'command|count' command") unless @w == 1;
        return $out->( [ int => 240 ] );    # Redis 7.0.15
    }
    my $arity = $ARITY{$cmd} // return ();
    return _err( "ERR wrong number of arguments for '" . lc($cmd) . "' command" )
        if $arity > 0 ? @w + 1 != $arity : @w + 1 < -$arity;
    if ( $cmd eq 'KEYS' || $cmd eq 'RANDOMKEY' ) {
        my $all = _keys_of( $r, $o ) // return _gap( $cmd, @w );
        if ( $cmd eq 'RANDOMKEY' ) {
            return $out->( ['nil'] ) unless @$all;
            return @$all == 1 ? $out->( [ bulk => $all->[0] ] ) : _gap($cmd);    # Zufall
        }
        my $re = _match_re( $w[0] );
        return $out->( [ arr => [ map { [ bulk => $_ ] } grep { $_ =~ $re } @$all ] ] );
    }
    if ( $cmd eq 'SCAN' ) {
        # Cursor hier: Stelle in der sortierten Schluesselliste; MATCH und TYPE filtern nach dem Holen
        my ( $cur, @opt ) = @w;
        return _err('ERR invalid cursor') unless $cur =~ /\A-?\d+\z/;
        my ( $count, $re, $type ) = (10);
        while (@opt) {
            my $k = uc shift @opt;
            return _err('ERR syntax error') unless @opt && $k =~ /\A(?:MATCH|COUNT|TYPE)\z/;
            my $v = shift @opt;
            if ( $k eq 'COUNT' ) {
                return $notint->() unless $v =~ /\A-?\d+\z/;
                return _err('ERR syntax error') if $v < 1;
                $count = $v;
            }
            $re = _match_re($v) if $k eq 'MATCH';
            $type = lc $v if $k eq 'TYPE';
        }
        my $all = _keys_of( $r, $o ) // return _gap( $cmd, @w );
        $cur = @$all if $cur < 0 || $cur > @$all;
        my $end  = $cur + $count < @$all ? $cur + $count : scalar @$all;
        my @page = @$all[ $cur .. $end - 1 ];
        @page = grep { $_ =~ $re } @page if $re;
        @page = grep { _type_of( _data( $r, $o )->{$_} ) eq $type } @page if defined $type;
        return $out->( [ arr => [ [ bulk => $end < @$all ? $end : 0 ], [ arr => [ map { [ bulk => $_ ] } @page ] ] ] ] );
    }
    # LRANGE/ZRANGE lesen die Grenzen vor dem Schluessel
    my @opt;
    if ( $cmd eq 'ZRANGE' ) {
        @opt = map {uc} @w[ 3 .. $#w ];
        for (@opt) {
            return _gap( $cmd, @w ) if /\A(?:BYSCORE|BYLEX|LIMIT)\z/;
            return _err('ERR syntax error') unless /\A(?:REV|WITHSCORES)\z/;
        }
    }
    return $notint->() if ( $cmd eq 'LRANGE' || $cmd eq 'ZRANGE' ) && grep { !/\A-?\d+\z/ } @w[ 1, 2 ];
    my $d = _data( $r, $o );
    my $v = $d->{ $w[0] };
    return _gap( $cmd, @w ) unless exists $d->{ $w[0] } || _covers( $r, $o );
    my $t = _type_of($v);
    return $wrongtype->() unless $t eq 'none' || $t eq $WANT{$cmd};
    my $none = $t eq 'none';
    if ( $cmd eq 'STRLEN' ) { return $out->( [ int => $none ? 0 : _bytes_len($v) ] ) }
    if ( $cmd eq 'LLEN' ) { return $out->( [ int => $none ? 0 : scalar @$v ] ) }
    if ( $cmd eq 'LRANGE' ) {
        my @i = $none ? () : _range( scalar @$v, @w[ 1, 2 ] );
        return $out->( [ arr => [ map { [ bulk => $_ ] } @i ? @$v[ $i[0] .. $i[1] ] : () ] ] );
    }
    if ( $cmd eq 'LINDEX' ) {
        return $notint->() unless $w[1] =~ /\A-?\d+\z/;
        my $i = $w[1] < 0 && !$none ? @$v + $w[1] : $w[1];
        return $out->( !$none && $i >= 0 && $i < @$v ? [ bulk => $v->[$i] ] : ['nil'] );
    }
    my %h = $t eq 'hash' ? %$v : ();
    if ( $cmd eq 'HGET' ) { return $out->( exists $h{ $w[1] } ? [ bulk => $h{ $w[1] } ] : ['nil'] ) }
    if ( $cmd eq 'HEXISTS' ) { return $out->( [ int => exists $h{ $w[1] } ? 1 : 0 ] ) }
    if ( $cmd eq 'HLEN' ) { return $out->( [ int => scalar keys %h ] ) }
    if ( $cmd =~ /\AH(?:GETALL|KEYS|VALS)\z/ ) {
        my @f = sort keys %h;
        my @l = $cmd eq 'HKEYS' ? @f : $cmd eq 'HVALS' ? @h{@f} : map { ( $_, $h{$_} ) } @f;
        return $out->( [ arr => [ map { [ bulk => $_ ] } @l ] ] );
    }
    my @m = $t eq 'set' ? @{ $v->{set} } : ();
    if ( $cmd eq 'SMEMBERS' ) { return $out->( [ arr => [ map { [ bulk => $_ ] } _set_sorted(@m) ] ] ) }
    if ( $cmd eq 'SCARD' ) { return $out->( [ int => scalar @m ] ) }
    if ( $cmd eq 'SISMEMBER' ) { return $out->( [ int => ( grep { $_ eq $w[1] } @m ) ? 1 : 0 ] ) }
    my $z = $t eq 'zset' ? $v->{zset} : {};
    if ( $cmd eq 'ZCARD' ) { return $out->( [ int => scalar keys %$z ] ) }
    if ( $cmd eq 'ZSCORE' ) { return $out->( exists $z->{ $w[1] } ? [ bulk => _score( $z->{ $w[1] } ) ] : ['nil'] ) }
    # ZRANGE key start stop [REV] [WITHSCORES]
    my @all = _zsorted($z);
    @all = reverse @all if grep { $_ eq 'REV' } @opt;
    my @i = _range( scalar @all, @w[ 1, 2 ] );
    my $with = grep { $_ eq 'WITHSCORES' } @opt;
    return $out->( [ arr => [ map { ( [ bulk => $_ ], $with ? [ bulk => _score( $z->{$_} ) ] : () ) } @i ? @all[ $i[0] .. $i[1] ] : () ] ] );
}

# Ein Befehl (Woerter) -> ( ausgabe, ok )
sub _command {
    my ( $dev, $w, $o ) = @_;
    my $r   = $dev->{redis};
    my $run = _running($dev);
    my @w   = @$w;
    my $cmd = uc( shift(@w) // '' );
    my $raw = $o->{raw};
    if ( $cmd eq 'AUTH' ) {
        my $pw = pop @w // '';
        return _err('ERR AUTH <password> called without any password configured for the default user. Are you sure your configuration is correct?')
            if ( $run->{requirepass} // '' ) eq '';
        return _err('WRONGPASS invalid username-password pair or user is disabled.') unless $pw eq $run->{requirepass};
        $o->{authed} = 1;
        return ( 'OK', 1 );
    }
    return _err('NOAUTH Authentication required.') if ( $run->{requirepass} // '' ) ne '' && !$o->{authed};
    return ( 'PONG', 1 ) if $cmd eq 'PING' && !@w;
    return ( $w[0], 1 ) if $cmd eq 'PING';
    if ( $cmd eq 'INFO' ) { return ( _info( $dev, $w[0] ), 1 ) }
    if ( $cmd eq 'DBSIZE' ) { my $db = $o->{db} // 0; return ( ( $raw ? '' : '(integer) ' ) . ( $r->{keys}{"db$db"} // 0 ), 1 ) }
    if ( $cmd eq 'LASTSAVE' ) { return ( ( $raw ? '' : '(integer) ' ) . ( $r->{lastsave} // 1792821600 ), 1 ) }
    if ( $cmd eq 'BGSAVE' || $cmd eq 'SAVE' ) {
        # fork scheitert: sofort ERR; Schreiben scheitert (Rechte, Platz): erst im Kind
        my $fork_bad = _need_failing( $dev, $r->{fork_needs} );
        my $ok = _bgsave($dev);
        return _err('ERR') if $fork_bad || ( $cmd eq 'SAVE' && !$ok );
        return ( $cmd eq 'SAVE' ? 'OK' : 'Background saving started', 1 );
    }
    if ( $cmd eq 'ROLE' ) {
        my $p = _replica_of($dev);
        return ( _fmt_bulk_list( $raw, 'slave', $p->{host}, $p->{port}, _link_up( $dev, $p ) ? 'connected' : 'connect' ), 1 ) if $p;
        return ( _fmt_bulk_list( $raw, 'master', $r->{repl_offset} // 0 ), 1 );
    }
    if ( $cmd eq 'REPLICAOF' || $cmd eq 'SLAVEOF' ) {
        return _err("ERR wrong number of arguments for '" . lc($cmd) . "' command") unless @w == 2;
        if ( uc $w[0] eq 'NO' && uc $w[1] eq 'ONE' ) { $run->{replicaof} = ''; return ( 'OK', 1 ) }
        return _err('ERR value is out of range, must be positive') unless $w[1] =~ /\A\d+\z/;
        $run->{replicaof} = "$w[0] $w[1]";
        return ( 'OK', 1 );
    }
    if ( $cmd eq 'ACL' && uc( $w[0] // '' ) eq 'WHOAMI' ) { return ( $raw ? 'default' : '"default"', 1 ) }
    if ( $cmd eq 'CLIENT' && uc( $w[0] // '' ) eq 'LIST' ) {
        my $n = $r->{clients} // 3;
        my @l = map { "id=$_ addr=" . ( $r->{client_addr} // '10.20.0.21' ) . ':' . ( 40000 + $_ ) . " laddr=127.0.0.1:6379 fd=" . ( 8 + $_ ) . " name= age=812 idle=0 flags=N db=0 cmd=get user=default" } 1 .. ( $n > 5 ? 5 : $n );
        return ( join( "\n", @l ), 1 );
    }
    # FLUSHALL/FLUSHDB [ASYNC|SYNC] leeren mit der Zahl auch den Bestand
    return _err('ERR syntax error') if ( $cmd eq 'FLUSHALL' || $cmd eq 'FLUSHDB' ) && ( @w > 1 || @w && uc( $w[0] ) !~ /\A(?:ASYNC|SYNC)\z/ );
    if ( $cmd eq 'FLUSHALL' ) {
        $r->{flushed} = ( $r->{flushed} // 0 ) + _keys_total($r);
        $r->{keys} = {};
        delete @{$r}{qw( data data_dbs )};
        # mit Sicherungspunkten sichert FLUSHALL sofort, im Vordergrund (rdbSave, kein fork);
        # scheitert das, bleibt die alte Sicherung und der Status der letzten bleibt, wie er ist
        _write_rdb($dev) if ( $run->{save} // '' ) ne '' && !_need_failing( $dev, $r->{bgsave_needs} );
        return ( 'OK', 1 );
    }
    if ( $cmd eq 'FLUSHDB' ) {
        my $db = 'db' . ( $o->{db} // 0 );
        $r->{flushed} = ( $r->{flushed} // 0 ) + ( $r->{keys}{$db} // 0 );
        delete $r->{keys}{$db};
        if ( $db eq 'db0' ) { delete $r->{data} }
        elsif ( $r->{data_dbs} ) { delete $r->{data_dbs}{$db} }
        return ( 'OK', 1 );
    }
    # Daten: SET/GET/DEL/EXISTS/INCR/EXPIRE/TTL an einem kleinen Bestand (data); Schreiben ist bei
    # gescheiterter Sicherung gesperrt (MISCONF), bei voller Grenze ohne Verdraengung (OOM)
    if ( $cmd =~ /\A(?:SET|SETEX|DEL|INCR|INCRBY|DECR|DECRBY|EXPIRE|HSET|LPUSH|RPUSH)\z/ ) {
        return _err("ERR wrong number of arguments for '" . lc($cmd) . "' command")
            if !@w || $cmd =~ /PUSH/ && @w < 2 || $cmd eq 'HSET' && ( @w < 3 || @w % 2 == 0 )
            || $cmd =~ /\A(?:INCR|DECR)\z/ && @w != 1 || $cmd =~ /\A(?:INCR|DECR)BY\z/ && @w != 2
            || $cmd eq 'SET' && @w < 2 || $cmd eq 'SETEX' && @w != 3 || $cmd eq 'EXPIRE' && @w < 2;
        return _err("READONLY You can't write against a read only replica.")
            if _replica_of($dev) && ( $run->{'replica-read-only'} // 'yes' ) eq 'yes';
        if ( !( $r->{rdb_ok} // 1 ) && ( $run->{'stop-writes-on-bgsave-error'} // 'yes' ) eq 'yes' && ( $run->{save} // '' ) ne '' ) {
            return _err('MISCONF Redis is configured to save RDB snapshots, but it\'s currently unable to persist to disk. Commands that may modify the data set are disabled, because this instance is configured to report errors during writes if RDB snapshotting fails (stop-writes-on-bgsave-error option). Please check the Redis logs for details about the RDB error.');
        }
        if ( ( $run->{maxmemory} // 0 ) > 0 && ( $r->{used_memory} // 0 ) >= $run->{maxmemory} && $run->{'maxmemory-policy'} eq 'noeviction' && $cmd ne 'DEL' && $cmd ne 'EXPIRE' ) {
            return _err("OOM command not allowed when used memory > 'maxmemory'.");
        }
        my $db = 'db' . ( $o->{db} // 0 );
        # kennt der Bestand die Datenbank nicht ganz, ist ein Schluessel ausserhalb unbekannt: ob es
        # ihn gibt (und was er haelt), entscheidet Antwort und Schluesselzahl - eine Luecke, sobald
        # Redis nachschlagen wuerde (Fehler in den Argumenten meldet es vorher)
        my $known = sub { exists _data( $r, $o )->{ $_[0] } || _covers( $r, $o ) };
        return _gap( $cmd, @w ) if $cmd eq 'DEL' && grep { !$known->($_) } @w;
        if ( $cmd eq 'SET' || $cmd eq 'SETEX' ) {
            my ( $f, $e ) = _set_opts( $dev, $cmd, @w );
            return _err($e) unless $f;
            return _gap( $cmd, @w ) unless $known->( $w[0] );
            my ( $k, $v ) = $cmd eq 'SETEX' ? @w[ 0, 2 ] : @w[ 0, 1 ];
            my $old   = _data( $r, $o )->{$k};
            my $found = exists _data( $r, $o )->{$k};
            # GET: der alte Wert muss Text sein; NX/XX: gesetzt wird nur, wenn es passt
            return _err('WRONGTYPE Operation against a key holding the wrong kind of value') if $f->{GET} && ref $old;
            my $reply = $f->{GET} ? _reply( $raw, defined $old ? [ bulk => $old ] : ['nil'] ) : 'OK';
            return ( $f->{GET} ? $reply : _reply( $raw, ['nil'] ), 1 ) if $f->{NX} && $found || $f->{XX} && !$found;
            _data( $r, $o, 1 )->{$k} = $v;
            $r->{keys}{$db}++ unless $found;
            $r->{rdb_changes} = ( $r->{rdb_changes} // 0 ) + 1;
            return ( $reply, 1 );
        }
        if ( $cmd eq 'EXPIRE' ) {
            return _err('ERR value is not an integer or out of range') unless _int_text( $w[1] );
            return _gap( $cmd, @w ) unless $known->( $w[0] );
            return ( ( $raw ? '' : '(integer) ' ) . ( exists _data( $r, $o )->{ $w[0] } ? 1 : 0 ), 1 );
        }
        if ( $cmd =~ /\A(INCR|DECR)(BY)?\z/ ) {
            my ( $dec, $k ) = ( $1 eq 'DECR', $w[0] );
            # wie Redis: erst der Schritt, dann der Typ, dann der Wert, dann der Ueberlauf
            return _err('ERR value is not an integer or out of range') if $2 && !_int_text( $w[1] );
            my $by = $2 ? $w[1] + 0 : 1;
            return _err('ERR decrement would overflow') if $dec && $by == $LLONG_MIN;
            return _gap( $cmd, @w ) unless $known->($k);
            $by = -$by if $dec;
            my $v = _data( $r, $o )->{$k};
            return _err('WRONGTYPE Operation against a key holding the wrong kind of value') unless _type_of($v) =~ /\A(?:string|none)\z/;
            return _err('ERR value is not an integer or out of range') if defined $v && !_int_text($v);
            my $old = defined $v ? $v + 0 : 0;
            return _err('ERR increment or decrement would overflow')
                if $by < 0 && $old < 0 && $by < $LLONG_MIN - $old || $by > 0 && $old > 0 && $by > $LLONG_MAX - $old;
            my $d = _data( $r, $o, 1 );
            $r->{keys}{$db}++ unless exists $d->{$k};
            $d->{$k} = $old + $by;
            $r->{rdb_changes} = ( $r->{rdb_changes} // 0 ) + 1;
            return ( ( $raw ? '' : '(integer) ' ) . $d->{$k}, 1 );
        }
        return _gap( $cmd, @w ) if $cmd ne 'DEL' && !$known->( $w[0] );
        my $d = _data( $r, $o, 1 );
        if ( $cmd eq 'DEL' ) {
            # vorhanden zaehlt, nicht der Wert ("0" und "" sind Schluessel wie andere)
            my $n = grep { exists $d->{$_} && ( delete $d->{$_}, 1 ) } @w;
            $r->{keys}{$db}-- , $r->{deleted}++ for 1 .. $n;
            return ( ( $raw ? '' : '(integer) ' ) . $n, 1 );
        }
        my $new = !exists $d->{ $w[0] };
        my $type = _type_of( $d->{ $w[0] } );
        # Listen und Hashes: echte Werte, auf einem anderen Typ WRONGTYPE wie Redis
        my $want = $cmd eq 'HSET' ? 'hash' : 'list';
        return _err('WRONGTYPE Operation against a key holding the wrong kind of value') unless $type eq $want || $type eq 'none';
        my ( $k, @v ) = @w;
        my $n;
        if ( $cmd eq 'HSET' ) {
            my $h = $d->{$k} //= {};
            my %pair = @v;
            $n = grep { !exists $h->{$_} } keys %pair;
            $h->{$_} = $pair{$_} for keys %pair;
        }
        else {
            my $l = $d->{$k} //= [];
            $cmd eq 'LPUSH' ? unshift( @$l, reverse @v ) : push( @$l, @v );
            $n = @$l;
        }
        $r->{keys}{$db}++ if $new;
        $r->{rdb_changes} = ( $r->{rdb_changes} // 0 ) + ( $cmd eq 'HSET' ? @v / 2 : @v );
        return ( ( $raw ? '' : '(integer) ' ) . $n, 1 );
    }
    if ( $cmd =~ /\A(?:GET|EXISTS|TTL|TYPE)\z/ ) {
        return _err( "ERR wrong number of arguments for '" . lc($cmd) . "' command" ) if $cmd eq 'EXISTS' ? !@w : @w != 1;
        my $d = _data( $r, $o );
        return _gap( $cmd, @w ) if !_covers( $r, $o ) && grep { !exists $d->{$_} } @w;
        # EXISTS zaehlt jeden genannten Schluessel, auch doppelt genannte
        return ( ( $raw ? '' : '(integer) ' ) . scalar( grep { defined $d->{$_} } @w ), 1 ) if $cmd eq 'EXISTS';
        my $v = $d->{ $w[0] };
        return ( ( $raw ? '' : '(integer) ' ) . ( defined $v ? -1 : -2 ), 1 ) if $cmd eq 'TTL';
        return ( _type_of($v), 1 ) if $cmd eq 'TYPE';
        return _err('WRONGTYPE Operation against a key holding the wrong kind of value') if ref $v;
        return ( _reply( $raw, defined $v ? [ bulk => $v ] : ['nil'] ), 1 );
    }
    if ( my @read = _read( $dev, $cmd, \@w, $o ) ) { return @read }
    if ( $cmd eq 'SHUTDOWN' ) {
        my $svc = $dev->{services}{ $r->{service} // 'redis-server' };
        if ( $svc && $svc->{active} ) {
            my $nosave = grep { uc $_ eq 'NOSAVE' } @w;
            _bgsave($dev) unless $nosave;
            $svc->{active} = JSON::MaybeXS::false();
            $svc->{restarts} = ( $svc->{restarts} // 0 ) + 1;
        }
        return ( '', 1 );
    }
    # DEBUG SLEEP s: der Befehl dauert s Sekunden; ab slowlog-log-slower-than (µs, >= 0)
    # ein Eintrag im Slowlog (Laufzeitspur _slowlog, hoechstens slowlog-max-len)
    if ( $cmd eq 'DEBUG' && uc( $w[0] // '' ) eq 'SLEEP' ) {
        my $s = $w[1] // '';
        return _err("ERR value is not a valid float") unless $s =~ /\A\d+(?:\.\d+)?\z/;
        my $us = int( $s * 1e6 ) + 12;
        my $lim = $run->{'slowlog-log-slower-than'} // 10000;
        if ( $lim =~ /\A\d+\z/ && $us >= $lim ) {
            my $now = Langertha::Holmgang::Sim::Linux::_dev_now($dev);    # die Uhr des Geraets
            my $id = $r->{_slowlog_next} // 0;
            unshift @{ $r->{_slowlog} }, { id => $id, ts => $now, us => $us, args => [ 'DEBUG', 'SLEEP', $s ], client => '127.0.0.1:' . ( 43210 + $id ) };
            $r->{_slowlog_next} = $id + 1;
            my $max = $run->{'slowlog-max-len'} // 128;
            splice @{ $r->{_slowlog} }, $max if $max =~ /\A\d+\z/ && @{ $r->{_slowlog} } > $max;
        }
        return ( 'OK', 1 );
    }
    if ( $cmd eq 'SLOWLOG' ) {
        my $sub = uc( $w[0] // '' );
        my @e = @{ $r->{_slowlog} || [] };
        return ( ( $raw ? '' : '(integer) ' ) . scalar(@e), 1 ) if $sub eq 'LEN';
        if ( $sub eq 'RESET' ) { $r->{_slowlog} = []; return ( 'OK', 1 ) }
        return _err("ERR unknown subcommand '" . lc( $w[0] // '' ) . "'. Try SLOWLOG HELP.") unless $sub eq 'GET';
        my $n = $w[1] // 10;
        @e = @e[ 0 .. $n - 1 ] if $n =~ /\A\d+\z/ && @e > $n;
        return ( $raw ? '' : '(empty array)', 1 ) unless @e;
        if ($raw) { return ( join( "\n", map { ( $_->{id}, $_->{ts}, $_->{us}, @{ $_->{args} }, $_->{client}, '' ) } @e ), 1 ) }
        my @l;
        my $i = 0;
        for my $x (@e) {
            $i++;
            my $p = "$i) ";
            my $ind = ' ' x length $p;
            my $j = 0;
            my @args = map { $j++; ( $j == 1 ? '' : "$ind   " ) . "$j) \"$_\"" } @{ $x->{args} };
            push @l, "${p}1) (integer) $x->{id}", "${ind}2) (integer) $x->{ts}", "${ind}3) (integer) $x->{us}",
                "${ind}4) $args[0]", @args[ 1 .. $#args ], "${ind}5) \"$x->{client}\"", "${ind}6) \"\"";
        }
        return ( join( "\n", @l ), 1 );
    }
    if ( $cmd eq 'CONFIG' ) {
        my $sub = uc( shift(@w) // '' );
        if ( $sub eq 'GET' ) {
            return _err("ERR wrong number of arguments for 'config|get' command") unless @w;
            my @out;
            for my $pat (@w) {
                my $re = _glob_re( $ALIAS{ lc $pat } // $pat );
                for my $k ( sort keys %$run ) {
                    next unless $k =~ $re;
                    push @out, $k, $run->{$k} // '';
                }
            }
            return ( _fmt_bulk_list( $raw, @out ), 1 );
        }
        if ( $sub eq 'SET' ) {
            return _err("ERR wrong number of arguments for 'config|set' command") unless @w && @w % 2 == 0;
            my %new;
            while (@w) {
                my ( $k, $v ) = ( lc shift @w, shift @w );
                $k = $ALIAS{$k} // $k;
                return _err("ERR Unknown option or number of arguments for CONFIG SET - '$k'") unless exists $DEFAULT{$k} || $k eq 'replicaof';
                return _err("ERR CONFIG SET failed (possibly related to argument '$k') - can't set immutable config") if $IMMUTABLE{$k};
                return _err("ERR Unknown option or number of arguments for CONFIG SET - '$k'") if $k eq 'replicaof';
                my ( $x, $e ) = _check_value( $k, $v );
                return _err("ERR CONFIG SET failed (possibly related to argument '$k') - $e") unless defined $x;
                if ( $k eq 'bind' ) {    # jede Adresse muss gueltig und eine des Servers sein
                    my %own = map { s{/\d+\z}{}r => 1 } map { @{ $_->{addr} || [] } } values %{ $dev->{interfaces} || {} };
                    $own{'127.0.0.1'} = $own{'::1'} = 1;
                    for my $a ( split /\s+/, $x ) {
                        ( my $b = $a ) =~ s/\A-//;
                        next if $b eq '*' || $b eq '0.0.0.0' || $b eq '::' || $own{$b};
                        return _err("ERR CONFIG SET failed (possibly related to argument 'bind') - Failed to bind to specified addresses.");
                    }
                }
                $new{$k} = $x;
            }
            $run->{$_} = $new{$_} for keys %new;
            return ( 'OK', 1 );
        }
        if ( $sub eq 'REWRITE' ) {
            return _rewrite($dev) ? ( 'OK', 1 ) : _err("ERR Rewriting config file: No such file or directory");
        }
        if ( $sub eq 'RESETSTAT' ) { $r->{stats} = {}; return ( 'OK', 1 ) }
        return _err("ERR unknown subcommand '" . lc($sub) . "'. Try CONFIG HELP.");
    }
    # echter Redis-Befehl ohne Nachbildung: Luecke; sonst wie Redis: unbekannter Befehl
    if ( !$REAL_CMD{$cmd} ) {
        my $args = join ' ', map {"'$_'"} @w[ 0 .. ( $#w < 2 ? $#w : 2 ) ];
        return _err( "ERR unknown command '" . lc($cmd) . "', with args beginning with: " . ( length $args ? "$args " : '' ) );
    }
    push @GAPS, 'redis-cli ' . join( ' ', $cmd, @w );
    return ( '', 0 );
}

# alle Befehle von Redis 7.0.15 (COMMAND COUNT: 240); was hier nicht steht, kennt Redis nicht
%REAL_CMD = map { $_ => 1 } qw(
    ACL APPEND ASKING AUTH BGREWRITEAOF BGSAVE BITCOUNT BITFIELD BITFIELD_RO BITOP BITPOS BLMOVE BLMPOP BLPOP BRPOP
    BRPOPLPUSH BZMPOP BZPOPMAX BZPOPMIN CLIENT CLUSTER COMMAND CONFIG COPY DBSIZE DEBUG DECR DECRBY DEL DISCARD DUMP ECHO
    EVAL EVAL_RO EVALSHA EVALSHA_RO EXEC EXISTS EXPIRE EXPIREAT EXPIRETIME FAILOVER FCALL FCALL_RO FLUSHALL FLUSHDB FUNCTION
    GEOADD GEODIST GEOHASH GEOPOS GEORADIUS GEORADIUSBYMEMBER GEORADIUSBYMEMBER_RO GEORADIUS_RO GEOSEARCH GEOSEARCHSTORE GET
    GETBIT GETDEL GETEX GETRANGE GETSET HDEL HELLO HEXISTS HGET HGETALL HINCRBY HINCRBYFLOAT HKEYS HLEN HMGET HMSET
    HRANDFIELD HSCAN HSET HSETNX HSTRLEN HVALS INCR INCRBY INCRBYFLOAT INFO KEYS LASTSAVE LATENCY LCS LINDEX LINSERT LLEN
    LMOVE LMPOP LOLWUT LPOP LPOS LPUSH LPUSHX LRANGE LREM LSET LTRIM MEMORY MGET MIGRATE MODULE MONITOR MOVE MSET MSETNX
    MULTI OBJECT PERSIST PEXPIRE PEXPIREAT PEXPIRETIME PFADD PFCOUNT PFDEBUG PFMERGE PFSELFTEST PING PSETEX PSUBSCRIBE PSYNC
    PTTL PUBLISH PUBSUB PUNSUBSCRIBE QUIT RANDOMKEY READONLY READWRITE RENAME RENAMENX REPLCONF REPLICAOF RESET RESTORE
    RESTORE-ASKING ROLE RPOP RPOPLPUSH RPUSH RPUSHX SADD SAVE SCAN SCARD SCRIPT SDIFF SDIFFSTORE SELECT SET SETBIT SETEX
    SETNX SETRANGE SHUTDOWN SINTER SINTERCARD SINTERSTORE SISMEMBER SLAVEOF SLOWLOG SMEMBERS SMISMEMBER SMOVE SORT SORT_RO
    SPOP SPUBLISH SRANDMEMBER SREM SSCAN SSUBSCRIBE STRLEN SUBSCRIBE SUBSTR SUNION SUNIONSTORE SUNSUBSCRIBE SWAPDB SYNC TIME
    TOUCH TTL TYPE UNLINK UNSUBSCRIBE UNWATCH WAIT WATCH XACK XADD XAUTOCLAIM XCLAIM XDEL XGROUP XINFO XLEN XPENDING XRANGE
    XREAD XREADGROUP XREVRANGE XSETID XTRIM ZADD ZCARD ZCOUNT ZDIFF ZDIFFSTORE ZINCRBY ZINTER ZINTERCARD ZINTERSTORE
    ZLEXCOUNT ZMPOP ZMSCORE ZPOPMAX ZPOPMIN ZRANDMEMBER ZRANGE ZRANGEBYLEX ZRANGEBYSCORE ZRANGESTORE ZRANK ZREM
    ZREMRANGEBYLEX ZREMRANGEBYRANK ZREMRANGEBYSCORE ZREVRANGE ZREVRANGEBYLEX ZREVRANGEBYSCORE ZREVRANK ZSCAN ZSCORE ZUNION
    ZUNIONSTORE
);

# Optionen von redis-cli 7.0.15 (redis-cli --help): mit Wert / ohne Wert
our %CLI_ARG = map { $_ => 1 } qw( -h -p -s -a -u -r -i -n -d -D -X --user --pass --sni --cacert --cacertdir --cert --key
    --tls-ciphers --tls-ciphersuites --show-pushes --lru-test --rdb --functions-rdb --pipe-timeout --memkeys-samples --pattern
    --quoted-pattern --intrinsic-latency --eval --cluster );
our %CLI_FLAG = map { $_ => 1 } qw( -2 -3 -x -c -e -v --askpass --tls --insecure --raw --no-raw --quoted-input --csv --json
    --quoted-json --stat --latency --latency-history --latency-dist --replica --slave --pipe --bigkeys --memkeys --hotkeys --scan
    --ldb --ldb-sync-mode --verbose --no-auth-warning --help --version );

# -n und -u …/N wie atoi in redis-cli: Leerraum, Vorzeichen, Ziffern, der Rest zaehlt nicht;
# strtol bleibt in long (64 Bit), der Wert landet in einem int (die unteren 32 Bit)
sub _atoi {
    my ($s) = @_;
    my ( $sign, $d ) = ( $s // '' ) =~ /\A\s*([+-]?)(\d+)/ or return 0;
    $d =~ s/\A0+(?=\d)//;
    my $n = length $d > 19 || length $d == 19 && $d gt '9223372036854775807' ? ( $sign eq '-' ? $LLONG_MIN : $LLONG_MAX ) : "$sign$d" + 0;
    $n %= 4294967296;
    return $n >= 2147483648 ? $n - 4294967296 : $n;
}

=func redis_cli

  my ( $out, $ok ) = redis_cli( $dev, \@argv, $ctx, $stdin );

=cut

sub redis_cli {
    my ( $dev, $av, $ctx, $stdin ) = @_;
    my @a = @$av;
    my %o = ( host => '127.0.0.1', port => undef );
    my ( @cmd, $gap );
    while (@a) {
        my $x = shift @a;
        if ( $x !~ /\A-/ ) { @cmd = ( $x, @a ); last }
        # wie redis-cli: unbekannte Option oder fehlender Wert beendet es vor jeder Verbindung
        return ( "Unrecognized option or bad number of args for: '$x'", 0 )
            if $CLI_ARG{$x} && !@a || !$CLI_ARG{$x} && !$CLI_FLAG{$x};    # auch -a<passwort> zusammengeschrieben
        if    ( $x eq '-h' ) { $o{host} = shift @a }
        elsif ( $x eq '-p' ) { $o{port} = shift @a }
        elsif ( $x eq '-a' || $x eq '--pass' ) { $o{pass} = shift @a }
        elsif ( $x eq '--user' ) { $o{user} = shift @a }
        elsif ( $x eq '-n' ) { $o{db} = _atoi( shift @a ) }
        elsif ( $x eq '--raw' ) { $o{raw} = 1 }
        elsif ( $x =~ /\A(?:--no-auth-warning|--no-raw|-e|-c|-2|--verbose)\z/ ) { }
        elsif ( $x eq '-v' || $x eq '--version' ) { return ( 'redis-cli 7.0.15', 1 ) }
        elsif ( $x eq '-u' ) {
            my $u = shift @a // '';
            # redis://[[user:]password@]host[:port][/db]: ohne Doppelpunkt ist alles vor @ das Passwort
            if ( $u =~ m{\Aredis://(?:([^@]*)@)?([^:/]+)(?::(\d+))?(?:/(\d+))?} ) {
                my $ui = $1;
                ( $o{host}, $o{port}, $o{db} ) = ( $2, $3, defined $4 ? _atoi($4) : undef );
                if ( defined $ui ) { $ui =~ /\A([^:]*):(.*)\z/s ? ( $o{user}, $o{pass} ) = ( $1, $2 ) : ( $o{pass} = $ui ) }
            }
        }
        elsif ( $x eq '-x' )        { $o{x} = 1 }
        elsif ( $x eq '-r' )        { my $n = shift @a; $o{repeat} = $n =~ /\A(-?\d+)/ ? $1 : 0 }
        elsif ( $x eq '-i' )        { shift @a }    # die Pause zwischen den Wiederholungen: keine Uhr in der Simulation
        elsif ( $x eq '--scan' )    { $o{scan} = 1 }
        elsif ( $x eq '--pattern' ) { $o{pattern} = shift @a }
        elsif ( $x eq '--cluster' ) { $gap = 1; last }    # eigene Unteroptionen
        else { $gap = 1; shift @a if $CLI_ARG{$x} }
    }
    $gap = 1 if defined $o{repeat} && ( $o{repeat} < 0 || $o{repeat} > 10000 || !@cmd ) || $o{x} && !@cmd;
    if ($gap) { push @GAPS, join( ' ', 'redis-cli', @$av ); return ( '', 0 ) }
    my $r = $dev->{redis};
    return ( 'Could not connect to Redis at ' . $o{host} . ':' . ( $o{port} // 6379 ) . ': Connection refused', 1 ) unless $r && _active($dev);
    my $run = _running($dev);
    $o{port} //= $run->{port};
    return ( "Could not connect to Redis at $o{host}:$o{port}: Connection refused", 1 )
        unless $o{port} eq $run->{port} && ( _bound_to( $dev, $o{host} ) || ( $ctx->{host} // '' ) eq $o{host} && _bound_to( $dev, '127.0.0.1' ) );
    my $quiet = grep { $_ eq '--no-auth-warning' } @$av;
    my @warn = defined $o{pass} && !$quiet
        ? ('Warning: Using a password with \'-a\' or \'-u\' option on the command line interface may not be safe.') : ();
    # redis-cli meldet sich mit AUTH [Benutzer] Passwort an; scheitert das, meldet es den Fehler,
    # waehlt keine Datenbank und schickt den Befehl ohne Anmeldung (ein leerer Benutzer aus
    # redis://:pw@ ist keiner, den es gibt)
    if ( defined $o{pass} ) {
        my $rp = $run->{requirepass} // '';
        my $fail = defined $o{user} && $o{user} eq '' || $rp ne '' && $o{pass} ne $rp
            ? 'WRONGPASS invalid username-password pair or user is disabled.'
            : !defined $o{user} && $rp eq ''
            ? 'ERR AUTH <password> called without any password configured for the default user. Are you sure your configuration is correct?'
            : undef;
        if ( defined $fail ) { push @warn, "AUTH failed: $fail"; $o{db} = 0 }
        else { $o{authed} = 1 }
    }
    # -n N: redis-cli waehlt mit SELECT; scheitert das, meldet es den Fehler und bleibt bei Datenbank 0
    my $no_select;
    if ( my $db = $o{db} ) {
        $no_select = ( $run->{requirepass} // '' ) ne '' && !$o{authed} ? 'NOAUTH Authentication required.'
            : $db < 0 || $db >= ( $run->{databases} // 16 ) ? 'ERR DB index is out of range' : undef;
        if ($no_select) { push @warn, "SELECT $db failed: $no_select"; $o{db} = 0 }
    }
    # nach einer gescheiterten Sicherung versucht Redis es selbst alle paar Sekunden neu
    _bgsave($dev) if !( $r->{rdb_ok} // 1 ) && ( $run->{save} // '' ) ne '' && !_need_failing( $dev, $r->{bgsave_needs} ) && !_need_failing( $dev, $r->{fork_needs} );
    my @out = @warn;
    # --scan: SCAN bis zum Ende, ein Schluessel je Zeile
    if ( $o{scan} ) {
        return ( join( "\n", @out ), 0 ) if $no_select;    # --scan bricht dann ab
        return ( join( "\n", @out, 'SCAN error: NOAUTH Authentication required.' ), 0 ) if ( $run->{requirepass} // '' ) ne '' && !$o{authed};
        my $all = _keys_of( $r, \%o );
        if ( !$all ) { push @GAPS, join( ' ', 'redis-cli', @$av ); return ( '', 0 ) }
        my $re = _match_re( $o{pattern} // '*' );
        return ( join( "\n", @out, grep { $_ =~ $re } @$all ), 1 );
    }
    # -x: stdin ist das letzte Argument, mit dem Zeilenende, wenn die vorige Stufe eines schrieb
    push @cmd, ( $stdin // '' ) . ( length( $stdin // '' ) && $Langertha::Holmgang::Sim::Linux::STDIN_NL ? "\n" : '' ) if $o{x};
    return ( join( "\n", @out ), 1 ) if defined $o{repeat} && $o{repeat} == 0;
    my @lines = @cmd ? ( [@cmd] ) x ( $o{repeat} // 1 ) : map { [ grep { !ref } Langertha::Holmgang::Shell::shell_words($_) ] } grep {/\S/} split /\n/, $stdin // '';
    if ( !@lines ) { push @GAPS, 'redis-cli (interaktiv)'; return ( '', 0 ) }
    for my $l (@lines) {
        my ( $t, $k ) = _command( $dev, $l, \%o );
        push @out, $t if defined $t && length $t;
        return ( join( "\n", @out ), 0 ) unless $k;
    }
    return ( join( "\n", @out ), 1 );
}

1;
