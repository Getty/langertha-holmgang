package Langertha::Holmgang::Sim::Linux::Postgres;
# ABSTRACT: PostgreSQL on a simulated Linux server — psql, an SQL subset, pg_hba, settings, slots

use strict;
use warnings;
use utf8;

use Digest::MD5 ();
use JSON::MaybeXS ();
use Langertha::Holmgang::Sim::Linux::Calendar ();
use Math::BigInt ();
use POSIX ();
use Scalar::Util qw( refaddr );
use Time::Local ();

our $VERSION = '0.003';

=synopsis

  # from the Linux simulator: psql, pg_lsclusters, pg_ctlcluster
  my ( $out, $ok ) = Langertha::Holmgang::Sim::Linux::Postgres::psql( $dev, \@argv, $ctx, $as_user );

=description

A PostgreSQL cluster (Debian 12, version 15) on a device of type
C<linux>: the state lives under
C<postgres> of the device, configuration files under C<files>, the service under
C<services> (name in C<postgres.service>).

  postgres:
    service:   postgresql@15-main
    cluster:   15/main
    port:      5432
    pooler_port: 6432                                  # a connection pooler listens here: psql to it is a gap
    conf:      /etc/postgresql/15/main/postgresql.conf
    auto_conf: /var/lib/postgresql/15/main/postgresql.auto.conf
    hba:       /etc/postgresql/15/main/pg_hba.conf
    wal:       /var/lib/postgresql/15/main/pg_wal      # file with size (takes up space)
    wal_base:  1G                                      # what remains without slots
    settings:  { max_connections: 100, fsync: "on", … }  # running values
    hba_loaded: [ "local all postgres peer", … ]       # loaded lines
    roles:     { postgres: { superuser: true, login: true }, app: { login: true, password: true, oid: 16390 } }
    members:   { app_rw: [ alice ] }
    databases: { appdb: { owner: app_owner, size: 7653kB, oid: 16384 } }   # size: pg_database_size
    schemas:   { appdb.app: { owner: app_owner, oid: 16385 } }
    tables:    { appdb.app.orders: { owner: app_owner, n_live_tup: 1200, n_dead_tup: 0, size: 80M, reloptions: [], oid: 16386,
                                     columns: [ "id bigint", "email character varying(200)" ] } }   # name and type per column
    grants:    { "table:appdb.app.orders": { report: [SELECT] }, "schema:appdb.app": {…}, "database:appdb": {…} }
    default_acl: [ { role: app_owner, schema: app, db: appdb, on: tables, grantee: report, privs: [SELECT] } ]
    slots:     { replica_a: { type: physical, active: true, active_pid: 3121, retained: 64M,
                              walsender: { usename: repl, application_name: replica_a, client_addr: 10.0.0.12,
                                           write_lag: "00:00:00.0012", flush_lag: …, replay_lag: …, sent_lsn: …,
                                           write_lsn: …, replay_lsn: …, client_port: …, backend_start: …,
                                           backend_xmin: …, reply_time: …, state: streaming } },
                 logical_a: { type: logical, plugin: pgoutput, datoid: 16384, database: appdb,
                              restart_lsn: 0/3000000, confirmed_flush_lsn: 0/3000000 } }
    activity:  [ { pid: 4001, count: 96, usename: api, datname: appdb, client_addr: 10.20.0.11, application_name: api,
                   state: idle, host: app1, service: api } ]     # count: this many identical connections from pid on
    archiver:  { archived_count: 12, last_archived_wal: …, last_archived_time: …, failed_count: 0, … }   # pg_stat_archiver

B<Commands>: C<psql> (C<-U>, C<-d>, C<-h>, C<-p>, C<-c> and C<-f FILE> repeatable, in order, C<-t>,
C<-A>, C<-x>, C<-X>, C<-q>, C<-l>, C<-v ON_ERROR_STOP=1>; without C<-c>/C<-f> the SQL on stdin
(heredoc, pipe, C<< < file >>); user from C<sudo -u>/C<su>; a file comes from C<files> of the
device, relative to the working directory; C<-f> and stdin run statement by statement and go on after an
error, which C<-f> prefixes with C<psql:FILE:LINE:>); a file the user may not read is C<FILE: Permission denied>,
with the prefix C<psql: error:> only as the first action), within it SQL
and C<\du>, C<\dp>, C<\ddp>, C<\l>, C<\dn>, C<\dt>, C<\d[+] table> (columns from
C<columns>, options), C<\dx[+]> (installed is C<plpgsql>), C<\df[+]> (no own functions; a pattern
that can match a built-in one is a gap), C<\c>, C<\conninfo>. Like psql, every aligned table (also
C<-t>, C<-x>, a meta listing) is followed by a blank line when more output follows; C<-A> is not.
The blank line psql writes after the last table is not modelled;
C<pg_lsclusters>, C<pg_ctlcluster VER NAME start|stop|restart|reload|status>.

B<SQL subset>: C<SELECT> over the views C<pg_stat_activity>,
C<pg_replication_slots>, C<pg_stat_replication>, C<pg_stat_wal_receiver> (a primary: no row),
C<pg_stat_archiver>, C<pg_ls_waldir()> (16 MB segments of C<wal>; superuser or C<pg_monitor>), C<pg_stat_user_tables>, C<pg_settings>,
C<pg_roles>, C<pg_hba_file_rules>, C<pg_database> (C<datallowconn>, C<datacl>), C<pg_tables>, C<pg_class>,
C<pg_file_settings> (every line of the files, C<applied>), C<pg_authid> (superuser only),
C<pg_available_extensions> (the 47 of the Debian package), C<pg_policy> and C<pg_db_role_setting> (no
rows), C<pg_locks> (the locks of the query itself), C<pg_proc> (names only),
C<information_schema.columns> (from C<columns>) and C<information_schema.role_table_grants>
(from C<owner> and C<grants>, visible as in PostgreSQL), and real
tables (only C<count(*)>), with one C<[INNER|LEFT] JOIN … ON>, C<WHERE>, C<GROUP BY>, C<HAVING>,
C<DISTINCT>, C<ORDER BY>, C<LIMIT>, C<OFFSET>. Expressions are typed as in PostgreSQL 15 (C<+ - * / %>
with integer division, C<||>, comparisons, C<LIKE>, C<IN>, C<BETWEEN>, C<IS [NOT] NULL>, casts C<::type>
and C<CAST>, C<numeric(p,s)>); errors come with C<LINE>/caret, C<DETAIL> and C<HINT> like the server
(unknown function with its argument types, column outside C<GROUP BY>, out of range, division by
zero, invalid input). Aggregates C<count>, C<sum>, C<avg>, C<max>, C<min>, C<string_agg>,
C<bool_and>, C<bool_or>; scalar functions C<coalesce>, C<nullif>, C<greatest>, C<least>, C<round>,
C<trunc>, C<ceil>, C<floor>, C<abs>, C<upper>, C<lower>, C<initcap>, C<length>, C<left>, C<right>,
C<substr>, C<replace>, C<split_part>, C<strpos>, C<lpad>/C<rpad>, C<btrim>/C<ltrim>/C<rtrim>,
C<concat>, C<concat_ws>, C<md5>, C<pg_typeof>, C<extract>/C<date_part> (C<epoch>),
C<pg_is_in_recovery>, C<pg_size_pretty>, C<pg_wal_lsn_diff> (from its arguments),
C<pg_current_wal_lsn>, C<pg_terminate_backend>, C<pg_cancel_backend>,
C<pg_drop_replication_slot>, C<pg_reload_conf>, C<current_setting>,
C<version>, C<pg_sleep(x)> (also C<FROM pg_sleep(x)>: from C<log_min_duration_statement> on, a
line C<LOG:  duration: … ms  statement: …> in the cluster's log, a runtime trace); C<pg_settings>
shows C<unit>, C<vartype>, C<boot_val>, values in the base unit and the common
settings with their default (C<source> default); C<SHOW>, C<ALTER SYSTEM SET|RESET>, C<CHECKPOINT>, C<VACUUM
[FULL] [ANALYZE]>, C<ANALYZE>, C<ALTER TABLE … SET|RESET (…)>, C<CREATE|ALTER|DROP
ROLE/USER>, C<GRANT>/C<REVOKE> (tables, all tables of a schema,
schema, database, roles), C<ALTER DEFAULT PRIVILEGES [FOR ROLE r] [IN SCHEMA
s] GRANT|REVOKE … ON TABLES>, C<DROP TABLE|DATABASE|SCHEMA>, C<TRUNCATE>,
C<DELETE FROM> (change the state — the rules see it), C<CREATE [UNIQUE] INDEX
[CONCURRENTLY] [name] ON table [USING method] (columns)> and C<DROP INDEX> (list
C<indexes> of the table: C<name>, C<columns>, C<method>, C<unique>). Another built-in function (C<pg_proc> of PostgreSQL 15), a sub-select, C<CASE>, a
window, a type modifier other than C<numeric(p,s)> — anything beyond that is a B<simulation gap>
(neutral answer); a function PostgreSQL does not have is C<function … does not exist>.

B<Session> (until the end of the psql call): C<SET ROLE>, C<RESET ROLE>, C<SET SESSION
AUTHORIZATION> (the authenticated user must be superuser), C<SET param = value>, C<RESET param>,
C<SHOW> (also C<role>, C<session_authorization>, C<is_superuser>); C<current_user>, C<session_user>,
the permission checks, C<current_setting> and C<pg_settings> (C<source> C<session>) follow.
C<pg_settings> fills C<sourcefile>/C<sourceline> only for a superuser or a member of
C<pg_read_all_settings> or C<pg_monitor>, and never for source C<session>.
Settings with context C<user> or C<superuser> can be set; integers with units, booleans and the
enums C<synchronous_commit>, C<password_encryption>; anything else (C<SET LOCAL>, C<SET TIME ZONE>,
another enum) is a gap.

B<OIDs>: an C<oid> column shows the number from C<oid> of the object in the state, or the fixed one
of initdb (role C<postgres> 10, database C<postgres> 5, schema C<public> 2200 …); without one,
showing it is a gap. Joins (C<r.oid = c.relowner>) and C<::regrole>/C<::regclass> work by name.
Ordering by an OID (C<ORDER BY>, C<< < >>, C<< > >>, C<BETWEEN>, also C<::regrole>/C<::regclass>) needs the
numbers of all rows involved; without them it is a gap. Rows a catalog has beyond the state
(system relations in C<information_schema>, locks of other sessions, overloads in C<pg_proc>) make
the query a gap when they survive C<WHERE>; C<AND>/C<OR> decide without a side that would be a gap
when the other side decides. C<pg_typeof> names the C<information_schema> domains
(C<sql_identifier>, C<cardinal_number>, C<character_data>, C<yes_or_no>).
C<pg_hba_file_rules> parses the file like PostgreSQL 15: C<address>/C<netmask> apart,
C<options>, and C<error> for a broken line (other columns NULL); C<settings.ssl> (default C<on>)
decides about C<hostssl>. C<pg_stat_activity> shows the sessions of other roles to a role without
C<pg_read_all_stats> only with who and where (C<query> C<< <insufficient privilege> >>).

B<WAL positions>: C<pg_current_wal_lsn()> is the furthest position the slots retain WAL
up to (C<restart_lsn>, default C<0/3000000>, plus C<retained>), at least C<0/9A000000>; a
slot without C<restart_lsn> starts C<retained> before it, an invalidated one has none.
C<pg_stat_replication> has one row per active slot: C<pid> from C<active_pid>,
C<flush_lsn> from the slot, C<state> C<streaming>, C<async> while
C<synchronous_standby_names> is empty, the rest from C<walsender> — a column the state
does not give is a gap; without C<pg_read_all_stats> only C<pid>, C<usesysid>,
C<usename> and C<application_name> are filled. C<pg_stat_archiver> comes from C<archiver>;
without it and with C<archive_mode> off the counters are 0 and the rest NULL.

B<Effect>: C<reload> (C<systemctl reload>, C<pg_ctlcluster … reload>,
C<SELECT pg_reload_conf()>) rereads C<postgresql.conf>, C<postgresql.auto.conf>
and C<pg_hba.conf>; settings with context C<postmaster>
(C<max_connections>, C<shared_buffers>, C<listen_addresses> …) take effect only
after a restart (C<pending_restart>). A restart ends all
connections. Connections check the service, the role, C<pg_hba> (loaded lines,
first match wins) and the number of connections against
C<max_connections>. A dropped slot frees its WAL at the next
C<CHECKPOINT>.

Pure functions on the state, neutral.

=cut

my $JSON = JSON::MaybeXS->new( canonical => 1 );

# Simulationszeit (UTC-Sekunden) fuer now(); Zeitstempel als Text wie psql sie zeigt
our $NOW = 1792828800;    # 2026-10-24 08:00:00 UTC
sub _ts { my @t = gmtime( $_[0] ); return sprintf '%04d-%02d-%02d %02d:%02d:%02d+00', $t[5] + 1900, $t[4] + 1, @t[ 3, 2, 1, 0 ] }
sub _epoch {
    my ($v) = @_;
    return undef unless defined $v;
    if ( $v =~ /\A(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d):(\d\d)(?:\.\d+)?(?:([+-])(\d\d))?/ ) {
        my $e = Time::Local::timegm( $6, $5, $4, $3, $2 - 1, $1 );
        $e -= ( $7 eq '+' ? 1 : -1 ) * $8 * 3600 if defined $7;
        return $e;
    }
    return undef;
}

our @GAPS;

# Kontext der Einstellungen: postmaster (Neustart) / sighup (reload) / user.
our %CONTEXT = (
    max_connections => 'postmaster', shared_buffers => 'postmaster', listen_addresses => 'postmaster',
    superuser_reserved_connections => 'postmaster', max_wal_senders => 'postmaster', max_replication_slots => 'postmaster',
    port => 'postmaster', wal_level => 'postmaster', fsync => 'sighup', autovacuum => 'sighup',
    max_slot_wal_keep_size => 'sighup', wal_keep_size => 'sighup', max_wal_size => 'sighup',
    autovacuum_vacuum_scale_factor => 'sighup', autovacuum_naptime => 'sighup', log_min_duration_statement => 'superuser',
    idle_in_transaction_session_timeout => 'user', work_mem => 'user', statement_timeout => 'user',
    synchronous_commit => 'user', full_page_writes => 'sighup', password_encryption => 'user',
);

# Spalten der echten Katalog-Sichten (PostgreSQL 15) mit Typ, in ihrer Reihenfolge; fehlt eine davon in der
# Nachbildung, ist das eine Luecke. Kuerzel: %TCODE; '?' ein Typ, mit dem hier nicht gerechnet wird.
our %TCODE = ( i2 => 'smallint', i4 => 'integer', i8 => 'bigint', num => 'numeric', f4 => 'real', f8 => 'double precision',
    text => 'text', name => 'name', bool => 'boolean', ts => 'timestamp with time zone', lsn => 'pg_lsn', inet => 'inet',
    oid => 'oid', xid => 'xid', iv => 'interval', ch => '"char"', 'text[]' => 'text[]', 'acl[]' => 'aclitem[]', 'oid[]' => 'oid[]', '?' => undef,
    sqlid => 'name', card => 'integer', chd => 'character varying', yn => 'character varying' );
# Domaenen von information_schema: gerechnet wird mit dem Basistyp, pg_typeof nennt die Domaene
our %TDOMAIN = ( sqlid => 'information_schema.sql_identifier', card => 'information_schema.cardinal_number',
    chd => 'information_schema.character_data', yn => 'information_schema.yes_or_no' );
# Zahlentypen nach Rang (wie die implizite Umwandlung von PostgreSQL)
our %NUMT = ( smallint => 1, integer => 2, bigint => 3, numeric => 4, real => 5, 'double precision' => 6 );
our ( %COLS, %COL_ORDER, %DOMAIN );
for my $l ( split /\n/, <<'EOT' ) {
pg_stat_activity datid=oid datname=name pid=i4 leader_pid=i4 usesysid=oid usename=name application_name=text client_addr=inet client_hostname=text client_port=i4 backend_start=ts xact_start=ts query_start=ts state_change=ts wait_event_type=text wait_event=text state=text backend_xid=xid backend_xmin=xid query_id=i8 query=text backend_type=text
pg_stat_user_tables relid=oid schemaname=name relname=name seq_scan=i8 seq_tup_read=i8 idx_scan=i8 idx_tup_fetch=i8 n_tup_ins=i8 n_tup_upd=i8 n_tup_del=i8 n_tup_hot_upd=i8 n_live_tup=i8 n_dead_tup=i8 n_mod_since_analyze=i8 n_ins_since_vacuum=i8 last_vacuum=ts last_autovacuum=ts last_analyze=ts last_autoanalyze=ts vacuum_count=i8 autovacuum_count=i8 analyze_count=i8 autoanalyze_count=i8
pg_settings name=text setting=text unit=text category=text short_desc=text extra_desc=text context=text vartype=text source=text min_val=text max_val=text enumvals=text[] boot_val=text reset_val=text sourcefile=text sourceline=i4 pending_restart=bool
pg_replication_slots slot_name=name plugin=name slot_type=text datoid=oid database=name temporary=bool active=bool active_pid=i4 xmin=xid catalog_xmin=xid restart_lsn=lsn confirmed_flush_lsn=lsn wal_status=text safe_wal_size=i8 two_phase=bool
pg_stat_replication pid=i4 usesysid=oid usename=name application_name=text client_addr=inet client_hostname=text client_port=i4 backend_start=ts backend_xmin=xid state=text sent_lsn=lsn write_lsn=lsn flush_lsn=lsn replay_lsn=lsn write_lag=iv flush_lag=iv replay_lag=iv sync_priority=i4 sync_state=text reply_time=ts
pg_stat_wal_receiver pid=i4 status=text receive_start_lsn=lsn receive_start_tli=i4 written_lsn=lsn flushed_lsn=lsn received_tli=i4 last_msg_send_time=ts last_msg_receipt_time=ts latest_end_lsn=lsn latest_end_time=ts slot_name=text sender_host=text sender_port=i4 conninfo=text
pg_stat_archiver archived_count=i8 last_archived_wal=text last_archived_time=ts failed_count=i8 last_failed_wal=text last_failed_time=ts stats_reset=ts
pg_ls_waldir name=text size=i8 modification=ts
pg_roles rolname=name rolsuper=bool rolinherit=bool rolcreaterole=bool rolcreatedb=bool rolcanlogin=bool rolreplication=bool rolconnlimit=i4 rolpassword=text rolvaliduntil=ts rolbypassrls=bool rolconfig=text[] oid=oid
pg_file_settings sourcefile=text sourceline=i4 seqno=i4 name=text setting=text applied=bool error=text
pg_authid oid=oid rolname=name rolsuper=bool rolinherit=bool rolcreaterole=bool rolcreatedb=bool rolcanlogin=bool rolreplication=bool rolbypassrls=bool rolconnlimit=i4 rolpassword=text rolvaliduntil=ts
pg_auth_members roleid=oid member=oid grantor=oid admin_option=bool
pg_default_acl oid=oid defaclrole=oid defaclnamespace=oid defaclobjtype=ch defaclacl=acl[]
pg_namespace oid=oid nspname=name nspowner=oid nspacl=acl[]
pg_database oid=oid datname=name datdba=oid encoding=i4 datlocprovider=ch datistemplate=bool datallowconn=bool datconnlimit=i4 datfrozenxid=xid datminmxid=xid dattablespace=oid datcollate=text datctype=text daticulocale=text datcollversion=text datacl=acl[]
pg_tables schemaname=name tablename=name tableowner=name tablespace=name hasindexes=bool hasrules=bool hastriggers=bool rowsecurity=bool
pg_hba_file_rules line_number=i4 type=text database=text[] user_name=text[] address=text netmask=text auth_method=text options=text[] error=text
pg_class oid=oid relname=name relnamespace=oid reltype=oid reloftype=oid relowner=oid relam=oid relfilenode=oid reltablespace=oid relpages=i4 reltuples=f4 relallvisible=i4 reltoastrelid=oid relhasindex=bool relisshared=bool relpersistence=ch relkind=ch relnatts=i2 relchecks=i2 relhasrules=bool relhastriggers=bool relhassubclass=bool relrowsecurity=bool relforcerowsecurity=bool relispopulated=bool relreplident=ch relispartition=bool relrewrite=oid relfrozenxid=xid relminmxid=xid relacl=acl[] reloptions=text[] relpartbound=?
pg_available_extensions name=name default_version=text installed_version=text comment=text
information_schema.columns table_catalog=sqlid table_schema=sqlid table_name=sqlid column_name=sqlid ordinal_position=card column_default=chd is_nullable=yn data_type=chd character_maximum_length=card character_octet_length=card numeric_precision=card numeric_precision_radix=card numeric_scale=card datetime_precision=card interval_type=chd interval_precision=card character_set_catalog=sqlid character_set_schema=sqlid character_set_name=sqlid collation_catalog=sqlid collation_schema=sqlid collation_name=sqlid domain_catalog=sqlid domain_schema=sqlid domain_name=sqlid udt_catalog=sqlid udt_schema=sqlid udt_name=sqlid scope_catalog=sqlid scope_schema=sqlid scope_name=sqlid maximum_cardinality=card dtd_identifier=sqlid is_self_referencing=yn is_identity=yn identity_generation=chd identity_start=chd identity_increment=chd identity_maximum=chd identity_minimum=chd identity_cycle=yn is_generated=chd generation_expression=chd is_updatable=yn
information_schema.role_table_grants grantor=sqlid grantee=sqlid table_catalog=sqlid table_schema=sqlid table_name=sqlid privilege_type=chd is_grantable=yn with_hierarchy=yn
pg_policy oid=oid polname=name polrelid=oid polcmd=ch polpermissive=bool polroles=oid[] polqual=? polwithcheck=?
pg_db_role_setting setdatabase=oid setrole=oid setconfig=text[]
pg_locks locktype=text database=oid relation=oid page=i4 tuple=i2 virtualxid=text transactionid=xid classid=oid objid=oid objsubid=i2 virtualtransaction=text pid=i4 mode=text granted=bool fastpath=bool waitstart=ts
pg_proc oid=oid proname=name pronamespace=oid proowner=oid prolang=oid procost=f4 prorows=f4 provariadic=oid prosupport=? prokind=ch prosecdef=bool proleakproof=bool proisstrict=bool proretset=bool provolatile=ch proparallel=ch pronargs=i2 pronargdefaults=i2 prorettype=oid proargtypes=? proallargtypes=oid[] proargmodes=? proargnames=text[] proargdefaults=? protrftypes=oid[] prosrc=text probin=text prosqlbody=? proconfig=text[] proacl=acl[]
EOT
    my ( $v, @c ) = split ' ', $l;
    $COL_ORDER{$v} = [ map { ( split /=/ )[0] } @c ];
    $COLS{$v} = { map { my ( $n, $t ) = split /=/; ( $n => $TCODE{$t} ) } @c };
    $DOMAIN{$v} = { map { my ( $n, $t ) = split /=/; $TDOMAIN{$t} ? ( $n => $TDOMAIN{$t} ) : () } @c };
}

# pg_available_extensions von PostgreSQL 15 (Debian, contrib im Paket): Name, Version, Beschreibung.
# Installiert ist in jeder Datenbank nur plpgsql (initdb); CREATE EXTENSION ist nicht nachgebildet.
our @EXTENSIONS = map { [ split /\t/ ] } split /\n/, <<'EOT';
adminpack	2.1	administrative functions for PostgreSQL
amcheck	1.3	functions for verifying relation integrity
autoinc	1.0	functions for autoincrementing fields
bloom	1.0	bloom access method - signature file based index
btree_gin	1.3	support for indexing common datatypes in GIN
btree_gist	1.7	support for indexing common datatypes in GiST
citext	1.6	data type for case-insensitive character strings
cube	1.5	data type for multidimensional cubes
dblink	1.2	connect to other PostgreSQL databases from within a database
dict_int	1.0	text search dictionary template for integers
dict_xsyn	1.0	text search dictionary template for extended synonym processing
earthdistance	1.1	calculate great-circle distances on the surface of the Earth
file_fdw	1.0	foreign-data wrapper for flat file access
fuzzystrmatch	1.1	determine similarities and distance between strings
hstore	1.8	data type for storing sets of (key, value) pairs
insert_username	1.0	functions for tracking who changed a table
intagg	1.1	integer aggregator and enumerator (obsolete)
intarray	1.5	functions, operators, and index support for 1-D arrays of integers
isn	1.2	data types for international product numbering standards
lo	1.1	Large Object maintenance
ltree	1.2	data type for hierarchical tree-like structures
moddatetime	1.0	functions for tracking last modification time
old_snapshot	1.0	utilities in support of old_snapshot_threshold
pageinspect	1.11	inspect the contents of database pages at a low level
pg_buffercache	1.3	examine the shared buffer cache
pg_freespacemap	1.2	examine the free space map (FSM)
pg_prewarm	1.2	prewarm relation data
pg_stat_statements	1.10	track planning and execution statistics of all SQL statements executed
pg_surgery	1.0	extension to perform surgery on a damaged relation
pg_trgm	1.6	text similarity measurement and index searching based on trigrams
pg_visibility	1.2	examine the visibility map (VM) and page-level visibility info
pg_walinspect	1.0	functions to inspect contents of PostgreSQL Write-Ahead Log
pgcrypto	1.3	cryptographic functions
pgrowlocks	1.2	show row-level locking information
pgstattuple	1.5	show tuple-level statistics
plpgsql	1.0	PL/pgSQL procedural language
postgres_fdw	1.1	foreign-data wrapper for remote PostgreSQL servers
refint	1.0	functions for implementing referential integrity (obsolete)
seg	1.4	data type for representing line segments or floating-point intervals
sslinfo	1.2	information about SSL certificates
tablefunc	1.0	functions that manipulate whole tables, including crosstab
tcn	1.0	Triggered change notifications
tsm_system_rows	1.0	TABLESAMPLE method which accepts number of rows as a limit
tsm_system_time	1.0	TABLESAMPLE method which accepts time in milliseconds as a limit
unaccent	1.1	text search dictionary that removes accents
uuid-ossp	1.1	generate universally unique identifiers (UUIDs)
xml2	1.1	XPath querying and XSLT
EOT

# Relationen in pg_catalog und information_schema, die information_schema.columns und
# role_table_grants zeigen (PostgreSQL 15, Superuser). Ihre Spalten und Rechte sind nicht
# nachgebildet: eine Zeile davon im Ergebnis ist eine Luecke.
our @SYS_RELS = split ' ', <<'EOT';
information_schema._pg_foreign_data_wrappers information_schema._pg_foreign_servers
information_schema._pg_foreign_table_columns information_schema._pg_foreign_tables
information_schema._pg_user_mappings information_schema.administrable_role_authorizations
information_schema.applicable_roles information_schema.attributes information_schema.character_sets
information_schema.check_constraint_routine_usage information_schema.check_constraints
information_schema.collation_character_set_applicability information_schema.collations
information_schema.column_column_usage information_schema.column_domain_usage
information_schema.column_options information_schema.column_privileges information_schema.column_udt_usage
information_schema.columns information_schema.constraint_column_usage
information_schema.constraint_table_usage information_schema.data_type_privileges
information_schema.domain_constraints information_schema.domain_udt_usage information_schema.domains
information_schema.element_types information_schema.enabled_roles
information_schema.foreign_data_wrapper_options information_schema.foreign_data_wrappers
information_schema.foreign_server_options information_schema.foreign_servers
information_schema.foreign_table_options information_schema.foreign_tables
information_schema.information_schema_catalog_name information_schema.key_column_usage
information_schema.parameters information_schema.referential_constraints information_schema.role_column_grants
information_schema.role_routine_grants information_schema.role_table_grants information_schema.role_udt_grants
information_schema.role_usage_grants information_schema.routine_column_usage
information_schema.routine_privileges information_schema.routine_routine_usage
information_schema.routine_sequence_usage information_schema.routine_table_usage information_schema.routines
information_schema.schemata information_schema.sequences information_schema.sql_features
information_schema.sql_implementation_info information_schema.sql_parts information_schema.sql_sizing
information_schema.table_constraints information_schema.table_privileges information_schema.tables
information_schema.transforms information_schema.triggered_update_columns information_schema.triggers
information_schema.udt_privileges information_schema.usage_privileges information_schema.user_defined_types
information_schema.user_mapping_options information_schema.user_mappings information_schema.view_column_usage
information_schema.view_routine_usage information_schema.view_table_usage information_schema.views
pg_catalog.pg_aggregate pg_catalog.pg_am pg_catalog.pg_amop pg_catalog.pg_amproc pg_catalog.pg_attrdef
pg_catalog.pg_attribute pg_catalog.pg_auth_members pg_catalog.pg_authid
pg_catalog.pg_available_extension_versions pg_catalog.pg_available_extensions
pg_catalog.pg_backend_memory_contexts pg_catalog.pg_cast pg_catalog.pg_class pg_catalog.pg_collation
pg_catalog.pg_config pg_catalog.pg_constraint pg_catalog.pg_conversion pg_catalog.pg_cursors
pg_catalog.pg_database pg_catalog.pg_db_role_setting pg_catalog.pg_default_acl pg_catalog.pg_depend
pg_catalog.pg_description pg_catalog.pg_enum pg_catalog.pg_event_trigger pg_catalog.pg_extension
pg_catalog.pg_file_settings pg_catalog.pg_foreign_data_wrapper pg_catalog.pg_foreign_server
pg_catalog.pg_foreign_table pg_catalog.pg_group pg_catalog.pg_hba_file_rules pg_catalog.pg_ident_file_mappings
pg_catalog.pg_index pg_catalog.pg_indexes pg_catalog.pg_inherits pg_catalog.pg_init_privs
pg_catalog.pg_language pg_catalog.pg_largeobject pg_catalog.pg_largeobject_metadata pg_catalog.pg_locks
pg_catalog.pg_matviews pg_catalog.pg_namespace pg_catalog.pg_opclass pg_catalog.pg_operator
pg_catalog.pg_opfamily pg_catalog.pg_parameter_acl pg_catalog.pg_partitioned_table pg_catalog.pg_policies
pg_catalog.pg_policy pg_catalog.pg_prepared_statements pg_catalog.pg_prepared_xacts pg_catalog.pg_proc
pg_catalog.pg_publication pg_catalog.pg_publication_namespace pg_catalog.pg_publication_rel
pg_catalog.pg_publication_tables pg_catalog.pg_range pg_catalog.pg_replication_origin
pg_catalog.pg_replication_origin_status pg_catalog.pg_replication_slots pg_catalog.pg_rewrite
pg_catalog.pg_roles pg_catalog.pg_rules pg_catalog.pg_seclabel pg_catalog.pg_seclabels pg_catalog.pg_sequence
pg_catalog.pg_sequences pg_catalog.pg_settings pg_catalog.pg_shadow pg_catalog.pg_shdepend
pg_catalog.pg_shdescription pg_catalog.pg_shmem_allocations pg_catalog.pg_shseclabel
pg_catalog.pg_stat_activity pg_catalog.pg_stat_all_indexes pg_catalog.pg_stat_all_tables
pg_catalog.pg_stat_archiver pg_catalog.pg_stat_bgwriter pg_catalog.pg_stat_database
pg_catalog.pg_stat_database_conflicts pg_catalog.pg_stat_gssapi pg_catalog.pg_stat_progress_analyze
pg_catalog.pg_stat_progress_basebackup pg_catalog.pg_stat_progress_cluster pg_catalog.pg_stat_progress_copy
pg_catalog.pg_stat_progress_create_index pg_catalog.pg_stat_progress_vacuum
pg_catalog.pg_stat_recovery_prefetch pg_catalog.pg_stat_replication pg_catalog.pg_stat_replication_slots
pg_catalog.pg_stat_slru pg_catalog.pg_stat_ssl pg_catalog.pg_stat_subscription
pg_catalog.pg_stat_subscription_stats pg_catalog.pg_stat_sys_indexes pg_catalog.pg_stat_sys_tables
pg_catalog.pg_stat_user_functions pg_catalog.pg_stat_user_indexes pg_catalog.pg_stat_user_tables
pg_catalog.pg_stat_wal pg_catalog.pg_stat_wal_receiver pg_catalog.pg_stat_xact_all_tables
pg_catalog.pg_stat_xact_sys_tables pg_catalog.pg_stat_xact_user_functions pg_catalog.pg_stat_xact_user_tables
pg_catalog.pg_statio_all_indexes pg_catalog.pg_statio_all_sequences pg_catalog.pg_statio_all_tables
pg_catalog.pg_statio_sys_indexes pg_catalog.pg_statio_sys_sequences pg_catalog.pg_statio_sys_tables
pg_catalog.pg_statio_user_indexes pg_catalog.pg_statio_user_sequences pg_catalog.pg_statio_user_tables
pg_catalog.pg_statistic pg_catalog.pg_statistic_ext pg_catalog.pg_statistic_ext_data pg_catalog.pg_stats
pg_catalog.pg_stats_ext pg_catalog.pg_stats_ext_exprs pg_catalog.pg_subscription
pg_catalog.pg_subscription_rel pg_catalog.pg_tables pg_catalog.pg_tablespace pg_catalog.pg_timezone_abbrevs
pg_catalog.pg_timezone_names pg_catalog.pg_transform pg_catalog.pg_trigger pg_catalog.pg_ts_config
pg_catalog.pg_ts_config_map pg_catalog.pg_ts_dict pg_catalog.pg_ts_parser pg_catalog.pg_ts_template
pg_catalog.pg_type pg_catalog.pg_user pg_catalog.pg_user_mapping pg_catalog.pg_user_mappings
pg_catalog.pg_views
EOT

# Namen der eingebauten Funktionen (pg_proc, Schema pg_catalog, PostgreSQL 15). Was hier steht und nicht
# nachgebildet ist, ist eine Luecke; was fehlt, gibt es nicht ("function … does not exist").
our %BUILTIN = map { $_ => 1 } ( split ' ', <<'EOT' ), qw( coalesce nullif greatest least );
RI_FKey_cascade_del RI_FKey_cascade_upd RI_FKey_check_ins RI_FKey_check_upd RI_FKey_noaction_del
RI_FKey_noaction_upd RI_FKey_restrict_del RI_FKey_restrict_upd RI_FKey_setdefault_del RI_FKey_setdefault_upd
RI_FKey_setnull_del RI_FKey_setnull_upd abbrev abs aclcontains acldefault aclexplode aclinsert aclitemeq
aclitemin aclitemout aclremove acos acosd acosh age amvalidate any_in any_out anyarray_in anyarray_out
anyarray_recv anyarray_send anycompatible_in anycompatible_out anycompatiblearray_in anycompatiblearray_out
anycompatiblearray_recv anycompatiblearray_send anycompatiblemultirange_in anycompatiblemultirange_out
anycompatiblenonarray_in anycompatiblenonarray_out anycompatiblerange_in anycompatiblerange_out anyelement_in
anyelement_out anyenum_in anyenum_out anymultirange_in anymultirange_out anynonarray_in anynonarray_out
anyrange_in anyrange_out anytextcat area areajoinsel areasel array_agg array_agg_array_finalfn
array_agg_array_transfn array_agg_finalfn array_agg_transfn array_append array_cat array_dims array_eq
array_fill array_ge array_gt array_in array_larger array_le array_length array_lower array_lt array_ndims
array_ne array_out array_position array_positions array_prepend array_recv array_remove array_replace
array_send array_smaller array_subscript_handler array_to_json array_to_string array_to_tsvector
array_typanalyze array_unnest_support array_upper arraycontained arraycontains arraycontjoinsel arraycontsel
arrayoverlap ascii asin asind asinh atan atan2 atan2d atand atanh avg bernoulli big5_to_euc_tw big5_to_mic
big5_to_utf8 binary_upgrade_create_empty_extension binary_upgrade_set_missing_value
binary_upgrade_set_next_array_pg_type_oid binary_upgrade_set_next_attribute_versions
binary_upgrade_set_next_heap_pg_class_oid binary_upgrade_set_next_heap_relfilenode
binary_upgrade_set_next_index_pg_class_oid binary_upgrade_set_next_index_relfilenode
binary_upgrade_set_next_multirange_array_pg_type_oid binary_upgrade_set_next_multirange_pg_type_oid
binary_upgrade_set_next_pg_authid_oid binary_upgrade_set_next_pg_enum_oid
binary_upgrade_set_next_pg_tablespace_oid binary_upgrade_set_next_pg_type_oid
binary_upgrade_set_next_toast_pg_class_oid binary_upgrade_set_next_toast_relfilenode
binary_upgrade_set_record_init_privs bit bit_and bit_count bit_in bit_length bit_or bit_out bit_recv bit_send
bit_xor bitand bitcat bitcmp biteq bitge bitgt bitle bitlt bitne bitnot bitor bitshiftleft bitshiftright
bittypmodin bittypmodout bitxor bool bool_accum bool_accum_inv bool_alltrue bool_and bool_anytrue bool_or
booland_statefunc booleq boolge boolgt boolin boolle boollt boolne boolor_statefunc boolout boolrecv boolsend
bound_box box box_above box_above_eq box_add box_below box_below_eq box_center box_contain box_contain_pt
box_contained box_distance box_div box_eq box_ge box_gt box_in box_intersect box_le box_left box_lt box_mul
box_out box_overabove box_overbelow box_overlap box_overleft box_overright box_recv box_right box_same
box_send box_sub bpchar bpchar_larger bpchar_pattern_ge bpchar_pattern_gt bpchar_pattern_le bpchar_pattern_lt
bpchar_smaller bpchar_sortsupport bpcharcmp bpchareq bpcharge bpchargt bpchariclike bpcharicnlike
bpcharicregexeq bpcharicregexne bpcharin bpcharle bpcharlike bpcharlt bpcharne bpcharnlike bpcharout
bpcharrecv bpcharregexeq bpcharregexne bpcharsend bpchartypmodin bpchartypmodout brin_bloom_add_value
brin_bloom_consistent brin_bloom_opcinfo brin_bloom_options brin_bloom_summary_in brin_bloom_summary_out
brin_bloom_summary_recv brin_bloom_summary_send brin_bloom_union brin_desummarize_range
brin_inclusion_add_value brin_inclusion_consistent brin_inclusion_opcinfo brin_inclusion_union
brin_minmax_add_value brin_minmax_consistent brin_minmax_multi_add_value brin_minmax_multi_consistent
brin_minmax_multi_distance_date brin_minmax_multi_distance_float4 brin_minmax_multi_distance_float8
brin_minmax_multi_distance_inet brin_minmax_multi_distance_int2 brin_minmax_multi_distance_int4
brin_minmax_multi_distance_int8 brin_minmax_multi_distance_interval brin_minmax_multi_distance_macaddr
brin_minmax_multi_distance_macaddr8 brin_minmax_multi_distance_numeric brin_minmax_multi_distance_pg_lsn
brin_minmax_multi_distance_tid brin_minmax_multi_distance_time brin_minmax_multi_distance_timestamp
brin_minmax_multi_distance_timetz brin_minmax_multi_distance_uuid brin_minmax_multi_opcinfo
brin_minmax_multi_options brin_minmax_multi_summary_in brin_minmax_multi_summary_out
brin_minmax_multi_summary_recv brin_minmax_multi_summary_send brin_minmax_multi_union brin_minmax_opcinfo
brin_minmax_union brin_summarize_new_values brin_summarize_range brinhandler broadcast btarraycmp btboolcmp
btbpchar_pattern_cmp btbpchar_pattern_sortsupport btcharcmp btequalimage btfloat48cmp btfloat4cmp
btfloat4sortsupport btfloat84cmp btfloat8cmp btfloat8sortsupport bthandler btint24cmp btint28cmp btint2cmp
btint2sortsupport btint42cmp btint48cmp btint4cmp btint4sortsupport btint82cmp btint84cmp btint8cmp
btint8sortsupport btnamecmp btnamesortsupport btnametextcmp btoidcmp btoidsortsupport btoidvectorcmp
btrecordcmp btrecordimagecmp btrim bttext_pattern_cmp bttext_pattern_sortsupport bttextcmp bttextnamecmp
bttextsortsupport bttidcmp btvarstrequalimage bytea_sortsupport bytea_string_agg_finalfn
bytea_string_agg_transfn byteacat byteacmp byteaeq byteage byteagt byteain byteale bytealike bytealt byteane
byteanlike byteaout bytearecv byteasend cardinality cash_cmp cash_div_cash cash_div_flt4 cash_div_flt8
cash_div_int2 cash_div_int4 cash_div_int8 cash_eq cash_ge cash_gt cash_in cash_le cash_lt cash_mi
cash_mul_flt4 cash_mul_flt8 cash_mul_int2 cash_mul_int4 cash_mul_int8 cash_ne cash_out cash_pl cash_recv
cash_send cash_words cashlarger cashsmaller cbrt ceil ceiling center char char_length character_length chareq
charge chargt charin charle charlt charne charout charrecv charsend chr cideq cidin cidout cidr cidr_in
cidr_out cidr_recv cidr_send cidrecv cidsend circle circle_above circle_add_pt circle_below circle_center
circle_contain circle_contain_pt circle_contained circle_distance circle_div_pt circle_eq circle_ge circle_gt
circle_in circle_le circle_left circle_lt circle_mul_pt circle_ne circle_out circle_overabove circle_overbelow
circle_overlap circle_overleft circle_overright circle_recv circle_right circle_same circle_send circle_sub_pt
clock_timestamp close_ls close_lseg close_pb close_pl close_ps close_sb col_description concat concat_ws
contjoinsel contsel convert convert_from convert_to corr cos cosd cosh cot cotd count covar_pop covar_samp
cstring_in cstring_out cstring_recv cstring_send cume_dist cume_dist_final current_database current_query
current_schema current_schemas current_setting current_user currtid2 currval cursor_to_xml cursor_to_xmlschema
database_to_xml database_to_xml_and_xmlschema database_to_xmlschema date date_bin date_cmp date_cmp_timestamp
date_cmp_timestamptz date_eq date_eq_timestamp date_eq_timestamptz date_ge date_ge_timestamp
date_ge_timestamptz date_gt date_gt_timestamp date_gt_timestamptz date_in date_larger date_le
date_le_timestamp date_le_timestamptz date_lt date_lt_timestamp date_lt_timestamptz date_mi date_mi_interval
date_mii date_ne date_ne_timestamp date_ne_timestamptz date_out date_part date_pl_interval date_pli date_recv
date_send date_smaller date_sortsupport date_trunc datemultirange daterange daterange_canonical
daterange_subdiff datetime_pl datetimetz_pl dcbrt decode degrees dense_rank dense_rank_final dexp diagonal
diameter dispell_init dispell_lexize dist_bp dist_bs dist_cpoint dist_cpoly dist_lp dist_ls dist_pathp dist_pb
dist_pc dist_pl dist_polyc dist_polyp dist_ppath dist_ppoly dist_ps dist_sb dist_sl dist_sp div dlog1 dlog10
domain_in domain_recv dpow dround dsimple_init dsimple_lexize dsnowball_init dsnowball_lexize dsqrt
dsynonym_init dsynonym_lexize dtrunc elem_contained_by_multirange elem_contained_by_range encode enum_cmp
enum_eq enum_first enum_ge enum_gt enum_in enum_larger enum_last enum_le enum_lt enum_ne enum_out enum_range
enum_recv enum_send enum_smaller eqjoinsel eqsel euc_cn_to_mic euc_cn_to_utf8 euc_jis_2004_to_shift_jis_2004
euc_jis_2004_to_utf8 euc_jp_to_mic euc_jp_to_sjis euc_jp_to_utf8 euc_kr_to_mic euc_kr_to_utf8 euc_tw_to_big5
euc_tw_to_mic euc_tw_to_utf8 event_trigger_in event_trigger_out every exp extract factorial family
fdw_handler_in fdw_handler_out first_value float4 float48div float48eq float48ge float48gt float48le float48lt
float48mi float48mul float48ne float48pl float4_accum float4abs float4div float4eq float4ge float4gt float4in
float4larger float4le float4lt float4mi float4mul float4ne float4out float4pl float4recv float4send
float4smaller float4um float4up float8 float84div float84eq float84ge float84gt float84le float84lt float84mi
float84mul float84ne float84pl float8_accum float8_avg float8_combine float8_corr float8_covar_pop
float8_covar_samp float8_regr_accum float8_regr_avgx float8_regr_avgy float8_regr_combine
float8_regr_intercept float8_regr_r2 float8_regr_slope float8_regr_sxx float8_regr_sxy float8_regr_syy
float8_stddev_pop float8_stddev_samp float8_var_pop float8_var_samp float8abs float8div float8eq float8ge
float8gt float8in float8larger float8le float8lt float8mi float8mul float8ne float8out float8pl float8recv
float8send float8smaller float8um float8up floor flt4_mul_cash flt8_mul_cash fmgr_c_validator
fmgr_internal_validator fmgr_sql_validator format format_type gb18030_to_utf8 gbk_to_utf8 gcd gen_random_uuid
generate_series generate_series_int4_support generate_series_int8_support generate_subscripts get_bit get_byte
get_current_ts_config getdatabaseencoding getpgusername gin_clean_pending_list gin_cmp_prefix gin_cmp_tslexeme
gin_compare_jsonb gin_consistent_jsonb gin_consistent_jsonb_path gin_extract_jsonb gin_extract_jsonb_path
gin_extract_jsonb_query gin_extract_jsonb_query_path gin_extract_tsquery gin_extract_tsvector
gin_triconsistent_jsonb gin_triconsistent_jsonb_path gin_tsquery_consistent gin_tsquery_triconsistent
ginarrayconsistent ginarrayextract ginarraytriconsistent ginhandler ginqueryarrayextract gist_box_consistent
gist_box_distance gist_box_penalty gist_box_picksplit gist_box_same gist_box_union gist_circle_compress
gist_circle_consistent gist_circle_distance gist_point_compress gist_point_consistent gist_point_distance
gist_point_fetch gist_point_sortsupport gist_poly_compress gist_poly_consistent gist_poly_distance gisthandler
gtsquery_compress gtsquery_consistent gtsquery_penalty gtsquery_picksplit gtsquery_same gtsquery_union
gtsvector_compress gtsvector_consistent gtsvector_decompress gtsvector_options gtsvector_penalty
gtsvector_picksplit gtsvector_same gtsvector_union gtsvectorin gtsvectorout has_any_column_privilege
has_column_privilege has_database_privilege has_foreign_data_wrapper_privilege has_function_privilege
has_language_privilege has_parameter_privilege has_schema_privilege has_sequence_privilege
has_server_privilege has_table_privilege has_tablespace_privilege has_type_privilege hash_aclitem
hash_aclitem_extended hash_array hash_array_extended hash_multirange hash_multirange_extended hash_numeric
hash_numeric_extended hash_range hash_range_extended hash_record hash_record_extended hashbpchar
hashbpcharextended hashchar hashcharextended hashenum hashenumextended hashfloat4 hashfloat4extended
hashfloat8 hashfloat8extended hashhandler hashinet hashinetextended hashint2 hashint2extended hashint4
hashint4extended hashint8 hashint8extended hashmacaddr hashmacaddr8 hashmacaddr8extended hashmacaddrextended
hashname hashnameextended hashoid hashoidextended hashoidvector hashoidvectorextended hashtext
hashtextextended hashtid hashtidextended hashvarlena hashvarlenaextended heap_tableam_handler height host
hostmask iclikejoinsel iclikesel icnlikejoinsel icnlikesel icregexeqjoinsel icregexeqsel icregexnejoinsel
icregexnesel in_range index_am_handler_in index_am_handler_out inet_client_addr inet_client_port
inet_gist_compress inet_gist_consistent inet_gist_fetch inet_gist_penalty inet_gist_picksplit inet_gist_same
inet_gist_union inet_in inet_merge inet_out inet_recv inet_same_family inet_send inet_server_addr
inet_server_port inet_spg_choose inet_spg_config inet_spg_inner_consistent inet_spg_leaf_consistent
inet_spg_picksplit inetand inetmi inetmi_int8 inetnot inetor inetpl initcap int2 int24div int24eq int24ge
int24gt int24le int24lt int24mi int24mul int24ne int24pl int28div int28eq int28ge int28gt int28le int28lt
int28mi int28mul int28ne int28pl int2_accum int2_accum_inv int2_avg_accum int2_avg_accum_inv int2_mul_cash
int2_sum int2abs int2and int2div int2eq int2ge int2gt int2in int2int4_sum int2larger int2le int2lt int2mi
int2mod int2mul int2ne int2not int2or int2out int2pl int2recv int2send int2shl int2shr int2smaller int2um
int2up int2vectorin int2vectorout int2vectorrecv int2vectorsend int2xor int4 int42div int42eq int42ge int42gt
int42le int42lt int42mi int42mul int42ne int42pl int48div int48eq int48ge int48gt int48le int48lt int48mi
int48mul int48ne int48pl int4_accum int4_accum_inv int4_avg_accum int4_avg_accum_inv int4_avg_combine
int4_mul_cash int4_sum int4abs int4and int4div int4eq int4ge int4gt int4in int4inc int4larger int4le int4lt
int4mi int4mod int4mul int4multirange int4ne int4not int4or int4out int4pl int4range int4range_canonical
int4range_subdiff int4recv int4send int4shl int4shr int4smaller int4um int4up int4xor int8 int82div int82eq
int82ge int82gt int82le int82lt int82mi int82mul int82ne int82pl int84div int84eq int84ge int84gt int84le
int84lt int84mi int84mul int84ne int84pl int8_accum int8_accum_inv int8_avg int8_avg_accum int8_avg_accum_inv
int8_avg_combine int8_avg_deserialize int8_avg_serialize int8_mul_cash int8_sum int8abs int8and int8dec
int8dec_any int8div int8eq int8ge int8gt int8in int8inc int8inc_any int8inc_float8_float8 int8inc_support
int8larger int8le int8lt int8mi int8mod int8mul int8multirange int8ne int8not int8or int8out int8pl
int8pl_inet int8range int8range_canonical int8range_subdiff int8recv int8send int8shl int8shr int8smaller
int8um int8up int8xor integer_pl_date inter_lb inter_sb inter_sl internal_in internal_out interval
interval_accum interval_accum_inv interval_avg interval_cmp interval_combine interval_div interval_eq
interval_ge interval_gt interval_hash interval_hash_extended interval_in interval_larger interval_le
interval_lt interval_mi interval_mul interval_ne interval_out interval_pl interval_pl_date interval_pl_time
interval_pl_timestamp interval_pl_timestamptz interval_pl_timetz interval_recv interval_send interval_smaller
interval_support interval_um intervaltypmodin intervaltypmodout is_normalized isclosed isempty isfinite
ishorizontal iso8859_1_to_utf8 iso8859_to_utf8 iso_to_koi8r iso_to_mic iso_to_win1251 iso_to_win866 isopen
isparallel isperp isvertical johab_to_utf8 json_agg json_agg_finalfn json_agg_transfn json_array_element
json_array_element_text json_array_elements json_array_elements_text json_array_length json_build_array
json_build_object json_each json_each_text json_extract_path json_extract_path_text json_in json_object
json_object_agg json_object_agg_finalfn json_object_agg_transfn json_object_field json_object_field_text
json_object_keys json_out json_populate_record json_populate_recordset json_recv json_send json_strip_nulls
json_to_record json_to_recordset json_to_tsvector json_typeof jsonb_agg jsonb_agg_finalfn jsonb_agg_transfn
jsonb_array_element jsonb_array_element_text jsonb_array_elements jsonb_array_elements_text jsonb_array_length
jsonb_build_array jsonb_build_object jsonb_cmp jsonb_concat jsonb_contained jsonb_contains jsonb_delete
jsonb_delete_path jsonb_each jsonb_each_text jsonb_eq jsonb_exists jsonb_exists_all jsonb_exists_any
jsonb_extract_path jsonb_extract_path_text jsonb_ge jsonb_gt jsonb_hash jsonb_hash_extended jsonb_in
jsonb_insert jsonb_le jsonb_lt jsonb_ne jsonb_object jsonb_object_agg jsonb_object_agg_finalfn
jsonb_object_agg_transfn jsonb_object_field jsonb_object_field_text jsonb_object_keys jsonb_out
jsonb_path_exists jsonb_path_exists_opr jsonb_path_exists_tz jsonb_path_match jsonb_path_match_opr
jsonb_path_match_tz jsonb_path_query jsonb_path_query_array jsonb_path_query_array_tz jsonb_path_query_first
jsonb_path_query_first_tz jsonb_path_query_tz jsonb_populate_record jsonb_populate_recordset jsonb_pretty
jsonb_recv jsonb_send jsonb_set jsonb_set_lax jsonb_strip_nulls jsonb_subscript_handler jsonb_to_record
jsonb_to_recordset jsonb_to_tsvector jsonb_typeof jsonpath_in jsonpath_out jsonpath_recv jsonpath_send
justify_days justify_hours justify_interval koi8r_to_iso koi8r_to_mic koi8r_to_utf8 koi8r_to_win1251
koi8r_to_win866 koi8u_to_utf8 lag language_handler_in language_handler_out last_value lastval latin1_to_mic
latin2_to_mic latin2_to_win1250 latin3_to_mic latin4_to_mic lcm lead left length like like_escape likejoinsel
likesel line line_distance line_eq line_horizontal line_in line_interpt line_intersect line_out line_parallel
line_perp line_recv line_send line_vertical ln lo_close lo_creat lo_create lo_export lo_from_bytea lo_get
lo_import lo_lseek lo_lseek64 lo_open lo_put lo_tell lo_tell64 lo_truncate lo_truncate64 lo_unlink log log10
loread lower lower_inc lower_inf lowrite lpad lseg lseg_center lseg_distance lseg_eq lseg_ge lseg_gt
lseg_horizontal lseg_in lseg_interpt lseg_intersect lseg_le lseg_length lseg_lt lseg_ne lseg_out lseg_parallel
lseg_perp lseg_recv lseg_send lseg_vertical ltrim macaddr macaddr8 macaddr8_and macaddr8_cmp macaddr8_eq
macaddr8_ge macaddr8_gt macaddr8_in macaddr8_le macaddr8_lt macaddr8_ne macaddr8_not macaddr8_or macaddr8_out
macaddr8_recv macaddr8_send macaddr8_set7bit macaddr_and macaddr_cmp macaddr_eq macaddr_ge macaddr_gt
macaddr_in macaddr_le macaddr_lt macaddr_ne macaddr_not macaddr_or macaddr_out macaddr_recv macaddr_send
macaddr_sortsupport make_date make_interval make_time make_timestamp make_timestamptz makeaclitem masklen
matchingjoinsel matchingsel max md5 mic_to_big5 mic_to_euc_cn mic_to_euc_jp mic_to_euc_kr mic_to_euc_tw
mic_to_iso mic_to_koi8r mic_to_latin1 mic_to_latin2 mic_to_latin3 mic_to_latin4 mic_to_sjis mic_to_win1250
mic_to_win1251 mic_to_win866 min min_scale mod mode mode_final money mul_d_interval multirange
multirange_adjacent_multirange multirange_adjacent_range multirange_after_multirange multirange_after_range
multirange_agg_finalfn multirange_agg_transfn multirange_before_multirange multirange_before_range
multirange_cmp multirange_contained_by_multirange multirange_contained_by_range multirange_contains_elem
multirange_contains_multirange multirange_contains_range multirange_eq multirange_ge multirange_gist_compress
multirange_gist_consistent multirange_gt multirange_in multirange_intersect multirange_intersect_agg_transfn
multirange_le multirange_lt multirange_minus multirange_ne multirange_out multirange_overlaps_multirange
multirange_overlaps_range multirange_overleft_multirange multirange_overleft_range
multirange_overright_multirange multirange_overright_range multirange_recv multirange_send
multirange_typanalyze multirange_union multirangesel mxid_age name nameconcatoid nameeq nameeqtext namege
namegetext namegt namegttext nameiclike nameicnlike nameicregexeq nameicregexne namein namele nameletext
namelike namelt namelttext namene namenetext namenlike nameout namerecv nameregexeq nameregexne namesend
neqjoinsel neqsel netmask network network_cmp network_eq network_ge network_gt network_larger network_le
network_lt network_ne network_overlap network_smaller network_sortsupport network_sub network_subeq
network_subset_support network_sup network_supeq networkjoinsel networksel nextval nlikejoinsel nlikesel
normalize notlike now npoints nth_value ntile num_nonnulls num_nulls numeric numeric_abs numeric_accum
numeric_accum_inv numeric_add numeric_avg numeric_avg_accum numeric_avg_combine numeric_avg_deserialize
numeric_avg_serialize numeric_cmp numeric_combine numeric_deserialize numeric_div numeric_div_trunc numeric_eq
numeric_exp numeric_ge numeric_gt numeric_in numeric_inc numeric_larger numeric_le numeric_ln numeric_log
numeric_lt numeric_mod numeric_mul numeric_ne numeric_out numeric_pl_pg_lsn numeric_poly_avg
numeric_poly_combine numeric_poly_deserialize numeric_poly_serialize numeric_poly_stddev_pop
numeric_poly_stddev_samp numeric_poly_sum numeric_poly_var_pop numeric_poly_var_samp numeric_power
numeric_recv numeric_send numeric_serialize numeric_smaller numeric_sortsupport numeric_sqrt
numeric_stddev_pop numeric_stddev_samp numeric_sub numeric_sum numeric_support numeric_uminus numeric_uplus
numeric_var_pop numeric_var_samp numerictypmodin numerictypmodout nummultirange numnode numrange
numrange_subdiff obj_description octet_length oid oideq oidge oidgt oidin oidlarger oidle oidlt oidne oidout
oidrecv oidsend oidsmaller oidvectoreq oidvectorge oidvectorgt oidvectorin oidvectorle oidvectorlt oidvectorne
oidvectorout oidvectorrecv oidvectorsend oidvectortypes on_pb on_pl on_ppath on_ps on_sb on_sl
ordered_set_transition ordered_set_transition_multi overlaps overlay parse_ident path path_add path_add_pt
path_contain_pt path_distance path_div_pt path_in path_inter path_length path_mul_pt path_n_eq path_n_ge
path_n_gt path_n_le path_n_lt path_npoints path_out path_recv path_send path_sub_pt pclose percent_rank
percent_rank_final percentile_cont percentile_cont_float8_final percentile_cont_float8_multi_final
percentile_cont_interval_final percentile_cont_interval_multi_final percentile_disc percentile_disc_final
percentile_disc_multi_final pg_advisory_lock pg_advisory_lock_shared pg_advisory_unlock pg_advisory_unlock_all
pg_advisory_unlock_shared pg_advisory_xact_lock pg_advisory_xact_lock_shared pg_available_extension_versions
pg_available_extensions pg_backend_pid pg_backup_start pg_backup_stop pg_blocking_pids pg_cancel_backend
pg_char_to_encoding pg_client_encoding pg_collation_actual_version pg_collation_for pg_collation_is_visible
pg_column_compression pg_column_is_updatable pg_column_size pg_conf_load_time pg_config pg_control_checkpoint
pg_control_init pg_control_recovery pg_control_system pg_conversion_is_visible
pg_copy_logical_replication_slot pg_copy_physical_replication_slot pg_create_logical_replication_slot
pg_create_physical_replication_slot pg_create_restore_point pg_current_logfile pg_current_snapshot
pg_current_wal_flush_lsn pg_current_wal_insert_lsn pg_current_wal_lsn pg_current_xact_id
pg_current_xact_id_if_assigned pg_cursor pg_database_collation_actual_version pg_database_size
pg_ddl_command_in pg_ddl_command_out pg_ddl_command_recv pg_ddl_command_send pg_dependencies_in
pg_dependencies_out pg_dependencies_recv pg_dependencies_send pg_describe_object pg_drop_replication_slot
pg_encoding_max_length pg_encoding_to_char pg_event_trigger_ddl_commands pg_event_trigger_dropped_objects
pg_event_trigger_table_rewrite_oid pg_event_trigger_table_rewrite_reason pg_export_snapshot
pg_extension_config_dump pg_extension_update_paths pg_filenode_relation pg_function_is_visible
pg_get_backend_memory_contexts pg_get_catalog_foreign_keys pg_get_constraintdef pg_get_expr
pg_get_function_arg_default pg_get_function_arguments pg_get_function_identity_arguments
pg_get_function_result pg_get_function_sqlbody pg_get_functiondef pg_get_indexdef pg_get_keywords
pg_get_multixact_members pg_get_object_address pg_get_partition_constraintdef pg_get_partkeydef
pg_get_publication_tables pg_get_replica_identity_index pg_get_replication_slots pg_get_ruledef
pg_get_serial_sequence pg_get_shmem_allocations pg_get_statisticsobjdef pg_get_statisticsobjdef_columns
pg_get_statisticsobjdef_expressions pg_get_triggerdef pg_get_userbyid pg_get_viewdef
pg_get_wal_replay_pause_state pg_get_wal_resource_managers pg_has_role pg_hba_file_rules
pg_ident_file_mappings pg_identify_object pg_identify_object_as_address pg_import_system_collations
pg_index_column_has_property pg_index_has_property pg_indexam_has_property pg_indexam_progress_phasename
pg_indexes_size pg_is_in_recovery pg_is_other_temp_schema pg_is_wal_replay_paused
pg_isolation_test_session_is_blocked pg_jit_available pg_last_committed_xact pg_last_wal_receive_lsn
pg_last_wal_replay_lsn pg_last_xact_replay_timestamp pg_listening_channels pg_lock_status
pg_log_backend_memory_contexts pg_logical_emit_message pg_logical_slot_get_binary_changes
pg_logical_slot_get_changes pg_logical_slot_peek_binary_changes pg_logical_slot_peek_changes
pg_ls_archive_statusdir pg_ls_dir pg_ls_logdir pg_ls_logicalmapdir pg_ls_logicalsnapdir pg_ls_replslotdir
pg_ls_tmpdir pg_ls_waldir pg_lsn pg_lsn_cmp pg_lsn_eq pg_lsn_ge pg_lsn_gt pg_lsn_hash pg_lsn_hash_extended
pg_lsn_in pg_lsn_larger pg_lsn_le pg_lsn_lt pg_lsn_mi pg_lsn_mii pg_lsn_ne pg_lsn_out pg_lsn_pli pg_lsn_recv
pg_lsn_send pg_lsn_smaller pg_mcv_list_in pg_mcv_list_items pg_mcv_list_out pg_mcv_list_recv pg_mcv_list_send
pg_my_temp_schema pg_ndistinct_in pg_ndistinct_out pg_ndistinct_recv pg_ndistinct_send pg_nextoid
pg_node_tree_in pg_node_tree_out pg_node_tree_recv pg_node_tree_send pg_notification_queue_usage pg_notify
pg_opclass_is_visible pg_operator_is_visible pg_opfamily_is_visible pg_options_to_table pg_partition_ancestors
pg_partition_root pg_partition_tree pg_postmaster_start_time pg_prepared_statement pg_prepared_xact pg_promote
pg_read_binary_file pg_read_file pg_read_file_old pg_relation_filenode pg_relation_filepath
pg_relation_is_publishable pg_relation_is_updatable pg_relation_size pg_reload_conf
pg_replication_origin_advance pg_replication_origin_create pg_replication_origin_drop
pg_replication_origin_oid pg_replication_origin_progress pg_replication_origin_session_is_setup
pg_replication_origin_session_progress pg_replication_origin_session_reset pg_replication_origin_session_setup
pg_replication_origin_xact_reset pg_replication_origin_xact_setup pg_replication_slot_advance
pg_rotate_logfile pg_rotate_logfile_old pg_safe_snapshot_blocking_pids pg_sequence_last_value
pg_sequence_parameters pg_settings_get_flags pg_show_all_file_settings pg_show_all_settings
pg_show_replication_origin_status pg_size_bytes pg_size_pretty pg_sleep pg_sleep_for pg_sleep_until
pg_snapshot_in pg_snapshot_out pg_snapshot_recv pg_snapshot_send pg_snapshot_xip pg_snapshot_xmax
pg_snapshot_xmin pg_stat_clear_snapshot pg_stat_file pg_stat_force_next_flush pg_stat_get_activity
pg_stat_get_analyze_count pg_stat_get_archiver pg_stat_get_autoanalyze_count pg_stat_get_autovacuum_count
pg_stat_get_backend_activity pg_stat_get_backend_activity_start pg_stat_get_backend_client_addr
pg_stat_get_backend_client_port pg_stat_get_backend_dbid pg_stat_get_backend_idset pg_stat_get_backend_pid
pg_stat_get_backend_start pg_stat_get_backend_userid pg_stat_get_backend_wait_event
pg_stat_get_backend_wait_event_type pg_stat_get_backend_xact_start
pg_stat_get_bgwriter_buf_written_checkpoints pg_stat_get_bgwriter_buf_written_clean
pg_stat_get_bgwriter_maxwritten_clean pg_stat_get_bgwriter_requested_checkpoints
pg_stat_get_bgwriter_stat_reset_time pg_stat_get_bgwriter_timed_checkpoints pg_stat_get_blocks_fetched
pg_stat_get_blocks_hit pg_stat_get_buf_alloc pg_stat_get_buf_fsync_backend pg_stat_get_buf_written_backend
pg_stat_get_checkpoint_sync_time pg_stat_get_checkpoint_write_time pg_stat_get_db_active_time
pg_stat_get_db_blk_read_time pg_stat_get_db_blk_write_time pg_stat_get_db_blocks_fetched
pg_stat_get_db_blocks_hit pg_stat_get_db_checksum_failures pg_stat_get_db_checksum_last_failure
pg_stat_get_db_conflict_all pg_stat_get_db_conflict_bufferpin pg_stat_get_db_conflict_lock
pg_stat_get_db_conflict_snapshot pg_stat_get_db_conflict_startup_deadlock pg_stat_get_db_conflict_tablespace
pg_stat_get_db_deadlocks pg_stat_get_db_idle_in_transaction_time pg_stat_get_db_numbackends
pg_stat_get_db_session_time pg_stat_get_db_sessions pg_stat_get_db_sessions_abandoned
pg_stat_get_db_sessions_fatal pg_stat_get_db_sessions_killed pg_stat_get_db_stat_reset_time
pg_stat_get_db_temp_bytes pg_stat_get_db_temp_files pg_stat_get_db_tuples_deleted
pg_stat_get_db_tuples_fetched pg_stat_get_db_tuples_inserted pg_stat_get_db_tuples_returned
pg_stat_get_db_tuples_updated pg_stat_get_db_xact_commit pg_stat_get_db_xact_rollback pg_stat_get_dead_tuples
pg_stat_get_function_calls pg_stat_get_function_self_time pg_stat_get_function_total_time
pg_stat_get_ins_since_vacuum pg_stat_get_last_analyze_time pg_stat_get_last_autoanalyze_time
pg_stat_get_last_autovacuum_time pg_stat_get_last_vacuum_time pg_stat_get_live_tuples
pg_stat_get_mod_since_analyze pg_stat_get_numscans pg_stat_get_progress_info pg_stat_get_recovery_prefetch
pg_stat_get_replication_slot pg_stat_get_slru pg_stat_get_snapshot_timestamp pg_stat_get_subscription
pg_stat_get_subscription_stats pg_stat_get_tuples_deleted pg_stat_get_tuples_fetched
pg_stat_get_tuples_hot_updated pg_stat_get_tuples_inserted pg_stat_get_tuples_returned
pg_stat_get_tuples_updated pg_stat_get_vacuum_count pg_stat_get_wal pg_stat_get_wal_receiver
pg_stat_get_wal_senders pg_stat_get_xact_blocks_fetched pg_stat_get_xact_blocks_hit
pg_stat_get_xact_function_calls pg_stat_get_xact_function_self_time pg_stat_get_xact_function_total_time
pg_stat_get_xact_numscans pg_stat_get_xact_tuples_deleted pg_stat_get_xact_tuples_fetched
pg_stat_get_xact_tuples_hot_updated pg_stat_get_xact_tuples_inserted pg_stat_get_xact_tuples_returned
pg_stat_get_xact_tuples_updated pg_stat_have_stats pg_stat_reset pg_stat_reset_replication_slot
pg_stat_reset_shared pg_stat_reset_single_function_counters pg_stat_reset_single_table_counters
pg_stat_reset_slru pg_stat_reset_subscription_stats pg_statistics_obj_is_visible pg_stop_making_pinned_objects
pg_switch_wal pg_table_is_visible pg_table_size pg_tablespace_databases pg_tablespace_location
pg_tablespace_size pg_terminate_backend pg_timezone_abbrevs pg_timezone_names pg_total_relation_size
pg_trigger_depth pg_try_advisory_lock pg_try_advisory_lock_shared pg_try_advisory_xact_lock
pg_try_advisory_xact_lock_shared pg_ts_config_is_visible pg_ts_dict_is_visible pg_ts_parser_is_visible
pg_ts_template_is_visible pg_type_is_visible pg_typeof pg_visible_in_snapshot pg_wal_lsn_diff
pg_wal_replay_pause pg_wal_replay_resume pg_walfile_name pg_walfile_name_offset pg_xact_commit_timestamp
pg_xact_commit_timestamp_origin pg_xact_status phraseto_tsquery pi plainto_tsquery plpgsql_call_handler
plpgsql_inline_handler plpgsql_validator point point_above point_add point_below point_distance point_div
point_eq point_horiz point_in point_left point_mul point_ne point_out point_recv point_right point_send
point_sub point_vert poly_above poly_below poly_center poly_contain poly_contain_pt poly_contained
poly_distance poly_in poly_left poly_npoints poly_out poly_overabove poly_overbelow poly_overlap poly_overleft
poly_overright poly_recv poly_right poly_same poly_send polygon popen position positionjoinsel positionsel
postgresql_fdw_validator pow power prefixjoinsel prefixsel prsd_end prsd_headline prsd_lextype prsd_nexttoken
prsd_start pt_contained_circle pt_contained_poly query_to_xml query_to_xml_and_xmlschema query_to_xmlschema
querytree quote_ident quote_literal quote_nullable radians radius random range_adjacent
range_adjacent_multirange range_after range_after_multirange range_agg range_agg_finalfn range_agg_transfn
range_before range_before_multirange range_cmp range_contained_by range_contained_by_multirange range_contains
range_contains_elem range_contains_multirange range_eq range_ge range_gist_consistent range_gist_penalty
range_gist_picksplit range_gist_same range_gist_union range_gt range_in range_intersect range_intersect_agg
range_intersect_agg_transfn range_le range_lt range_merge range_minus range_ne range_out range_overlaps
range_overlaps_multirange range_overleft range_overleft_multirange range_overright range_overright_multirange
range_recv range_send range_typanalyze range_union rangesel rank rank_final raw_array_subscript_handler
record_eq record_ge record_gt record_image_eq record_image_ge record_image_gt record_image_le record_image_lt
record_image_ne record_in record_le record_lt record_ne record_out record_recv record_send regclass regclassin
regclassout regclassrecv regclasssend regcollationin regcollationout regcollationrecv regcollationsend
regconfigin regconfigout regconfigrecv regconfigsend regdictionaryin regdictionaryout regdictionaryrecv
regdictionarysend regexeqjoinsel regexeqsel regexnejoinsel regexnesel regexp_count regexp_instr regexp_like
regexp_match regexp_matches regexp_replace regexp_split_to_array regexp_split_to_table regexp_substr
regnamespacein regnamespaceout regnamespacerecv regnamespacesend regoperatorin regoperatorout regoperatorrecv
regoperatorsend regoperin regoperout regoperrecv regopersend regprocedurein regprocedureout regprocedurerecv
regproceduresend regprocin regprocout regprocrecv regprocsend regr_avgx regr_avgy regr_count regr_intercept
regr_r2 regr_slope regr_sxx regr_sxy regr_syy regrolein regroleout regrolerecv regrolesend regtypein
regtypeout regtyperecv regtypesend repeat replace reverse right round row_number row_security_active
row_to_json rpad rtrim satisfies_hash_partition scalargejoinsel scalargesel scalargtjoinsel scalargtsel
scalarlejoinsel scalarlesel scalarltjoinsel scalarltsel scale schema_to_xml schema_to_xml_and_xmlschema
schema_to_xmlschema session_user set_bit set_byte set_config set_masklen setseed setval setweight sha224
sha256 sha384 sha512 shell_in shell_out shift_jis_2004_to_euc_jis_2004 shift_jis_2004_to_utf8
shobj_description sign similar_escape similar_to_escape sin sind sinh sjis_to_euc_jp sjis_to_mic sjis_to_utf8
slope spg_bbox_quad_config spg_box_quad_choose spg_box_quad_config spg_box_quad_inner_consistent
spg_box_quad_leaf_consistent spg_box_quad_picksplit spg_kd_choose spg_kd_config spg_kd_inner_consistent
spg_kd_picksplit spg_poly_quad_compress spg_quad_choose spg_quad_config spg_quad_inner_consistent
spg_quad_leaf_consistent spg_quad_picksplit spg_range_quad_choose spg_range_quad_config
spg_range_quad_inner_consistent spg_range_quad_leaf_consistent spg_range_quad_picksplit spg_text_choose
spg_text_config spg_text_inner_consistent spg_text_leaf_consistent spg_text_picksplit spghandler split_part
sqrt starts_with statement_timestamp stddev stddev_pop stddev_samp string_agg string_agg_finalfn
string_agg_transfn string_to_array string_to_table strip strpos substr substring sum
suppress_redundant_updates_trigger system table_am_handler_in table_am_handler_out table_to_xml
table_to_xml_and_xmlschema table_to_xmlschema tan tand tanh text text_ge text_gt text_larger text_le text_lt
text_pattern_ge text_pattern_gt text_pattern_le text_pattern_lt text_smaller text_starts_with_support
textanycat textcat texteq texteqname textgename textgtname texticlike texticlike_support texticnlike
texticregexeq texticregexeq_support texticregexne textin textlen textlename textlike textlike_support
textltname textne textnename textnlike textout textrecv textregexeq textregexeq_support textregexne textsend
thesaurus_init thesaurus_lexize tideq tidge tidgt tidin tidlarger tidle tidlt tidne tidout tidrecv tidsend
tidsmaller time time_cmp time_eq time_ge time_gt time_hash time_hash_extended time_in time_larger time_le
time_lt time_mi_interval time_mi_time time_ne time_out time_pl_interval time_recv time_send time_smaller
time_support timedate_pl timeofday timestamp timestamp_cmp timestamp_cmp_date timestamp_cmp_timestamptz
timestamp_eq timestamp_eq_date timestamp_eq_timestamptz timestamp_ge timestamp_ge_date
timestamp_ge_timestamptz timestamp_gt timestamp_gt_date timestamp_gt_timestamptz timestamp_hash
timestamp_hash_extended timestamp_in timestamp_larger timestamp_le timestamp_le_date timestamp_le_timestamptz
timestamp_lt timestamp_lt_date timestamp_lt_timestamptz timestamp_mi timestamp_mi_interval timestamp_ne
timestamp_ne_date timestamp_ne_timestamptz timestamp_out timestamp_pl_interval timestamp_recv timestamp_send
timestamp_smaller timestamp_sortsupport timestamp_support timestamptypmodin timestamptypmodout timestamptz
timestamptz_cmp timestamptz_cmp_date timestamptz_cmp_timestamp timestamptz_eq timestamptz_eq_date
timestamptz_eq_timestamp timestamptz_ge timestamptz_ge_date timestamptz_ge_timestamp timestamptz_gt
timestamptz_gt_date timestamptz_gt_timestamp timestamptz_in timestamptz_larger timestamptz_le
timestamptz_le_date timestamptz_le_timestamp timestamptz_lt timestamptz_lt_date timestamptz_lt_timestamp
timestamptz_mi timestamptz_mi_interval timestamptz_ne timestamptz_ne_date timestamptz_ne_timestamp
timestamptz_out timestamptz_pl_interval timestamptz_recv timestamptz_send timestamptz_smaller
timestamptztypmodin timestamptztypmodout timetypmodin timetypmodout timetz timetz_cmp timetz_eq timetz_ge
timetz_gt timetz_hash timetz_hash_extended timetz_in timetz_larger timetz_le timetz_lt timetz_mi_interval
timetz_ne timetz_out timetz_pl_interval timetz_recv timetz_send timetz_smaller timetzdate_pl timetztypmodin
timetztypmodout timezone to_ascii to_char to_date to_hex to_json to_jsonb to_number to_regclass
to_regcollation to_regnamespace to_regoper to_regoperator to_regproc to_regprocedure to_regrole to_regtype
to_timestamp to_tsquery to_tsvector transaction_timestamp translate trigger_in trigger_out trim_array
trim_scale trunc ts_debug ts_delete ts_filter ts_headline ts_lexize ts_match_qv ts_match_tq ts_match_tt
ts_match_vq ts_parse ts_rank ts_rank_cd ts_rewrite ts_stat ts_token_type ts_typanalyze tsm_handler_in
tsm_handler_out tsmatchjoinsel tsmatchsel tsmultirange tsq_mcontained tsq_mcontains tsquery_and tsquery_cmp
tsquery_eq tsquery_ge tsquery_gt tsquery_le tsquery_lt tsquery_ne tsquery_not tsquery_or tsquery_phrase
tsqueryin tsqueryout tsqueryrecv tsquerysend tsrange tsrange_subdiff tstzmultirange tstzrange
tstzrange_subdiff tsvector_cmp tsvector_concat tsvector_eq tsvector_ge tsvector_gt tsvector_le tsvector_lt
tsvector_ne tsvector_to_array tsvector_update_trigger tsvector_update_trigger_column tsvectorin tsvectorout
tsvectorrecv tsvectorsend txid_current txid_current_if_assigned txid_current_snapshot txid_snapshot_in
txid_snapshot_out txid_snapshot_recv txid_snapshot_send txid_snapshot_xip txid_snapshot_xmax
txid_snapshot_xmin txid_status txid_visible_in_snapshot uhc_to_utf8 unique_key_recheck unistr unknownin
unknownout unknownrecv unknownsend unnest upper upper_inc upper_inf utf8_to_big5 utf8_to_euc_cn
utf8_to_euc_jis_2004 utf8_to_euc_jp utf8_to_euc_kr utf8_to_euc_tw utf8_to_gb18030 utf8_to_gbk utf8_to_iso8859
utf8_to_iso8859_1 utf8_to_johab utf8_to_koi8r utf8_to_koi8u utf8_to_shift_jis_2004 utf8_to_sjis utf8_to_uhc
utf8_to_win uuid_cmp uuid_eq uuid_ge uuid_gt uuid_hash uuid_hash_extended uuid_in uuid_le uuid_lt uuid_ne
uuid_out uuid_recv uuid_send uuid_sortsupport var_pop var_samp varbit varbit_in varbit_out varbit_recv
varbit_send varbit_support varbitcmp varbiteq varbitge varbitgt varbitle varbitlt varbitne varbittypmodin
varbittypmodout varchar varchar_support varcharin varcharout varcharrecv varcharsend varchartypmodin
varchartypmodout variance version void_in void_out void_recv void_send websearch_to_tsquery width width_bucket
win1250_to_latin2 win1250_to_mic win1251_to_iso win1251_to_koi8r win1251_to_mic win1251_to_win866
win866_to_iso win866_to_koi8r win866_to_mic win866_to_win1251 win_to_utf8 window_dense_rank_support
window_rank_support window_row_number_support xid xid8_larger xid8_smaller xid8cmp xid8eq xid8ge xid8gt xid8in
xid8le xid8lt xid8ne xid8out xid8recv xid8send xideq xideqint4 xidin xidneq xidneqint4 xidout xidrecv xidsend
xml xml_in xml_is_well_formed xml_is_well_formed_content xml_is_well_formed_document xml_out xml_recv xml_send
xmlagg xmlcomment xmlconcat2 xmlexists xmlvalidate xpath xpath_exists

EOT

# Funktionen von information_schema (pg_proc, PostgreSQL 15); coalesce, nullif, greatest und least
# oben sind Sprachmittel, keine Zeilen von pg_proc
our @ISC_FN = qw( _pg_char_max_length _pg_char_octet_length _pg_datetime_precision _pg_expandarray _pg_index_position
    _pg_interval_type _pg_numeric_precision _pg_numeric_precision_radix _pg_numeric_scale _pg_truetypid _pg_truetypmod );

# Spaltentyp wie in \d -> information_schema.columns (data_type, udt_name, Laenge, Genauigkeit), PostgreSQL 15;
# ein Typ, der hier fehlt, laesst diese Felder offen (Luecke beim Lesen)
our %ISC_TYPE = (
    smallint                      => [ 'smallint', 'int2', undef, 16, 0, undef ],
    integer                       => [ 'integer', 'int4', undef, 32, 0, undef ],
    bigint                        => [ 'bigint', 'int8', undef, 64, 0, undef ],
    real                          => [ 'real', 'float4', undef, 24, undef, undef ],
    'double precision'            => [ 'double precision', 'float8', undef, 53, undef, undef ],
    numeric                       => [ 'numeric', 'numeric', undef, undef, undef, undef ],
    boolean                       => [ 'boolean', 'bool', undef, undef, undef, undef ],
    text                          => [ 'text', 'text', undef, undef, undef, undef ],
    'character varying'           => [ 'character varying', 'varchar', undef, undef, undef, undef ],
    date                          => [ 'date', 'date', undef, undef, undef, 0 ],
    'timestamp with time zone'    => [ 'timestamp with time zone', 'timestamptz', undef, undef, undef, 6 ],
    'timestamp without time zone' => [ 'timestamp without time zone', 'timestamp', undef, undef, undef, 6 ],
    interval                      => [ 'interval', 'interval', undef, undef, undef, 6 ],
    uuid                          => [ 'uuid', 'uuid', undef, undef, undef, undef ],
    json                          => [ 'json', 'json', undef, undef, undef, undef ],
    jsonb                         => [ 'jsonb', 'jsonb', undef, undef, undef, undef ],
    bytea                         => [ 'bytea', 'bytea', undef, undef, undef, undef ],
    inet                          => [ 'inet', 'inet', undef, undef, undef, undef ],
);
our %ISC_ALIAS = ( int => 'integer', int4 => 'integer', int8 => 'bigint', int2 => 'smallint', bool => 'boolean', float8 => 'double precision',
    float4 => 'real', timestamptz => 'timestamp with time zone', timestamp => 'timestamp without time zone', varchar => 'character varying' );

sub _isc_type {
    my ($t) = @_;
    return {} unless defined $t;
    $t = lc $t =~ s/\A\s+|\s+\z//gr;
    my ( $len, $p, $s );
    if    ( $t =~ /\A(character varying|varchar)\s*\((\d+)\)\z/ ) { ( $t, $len ) = ( 'character varying', $2 ) }
    elsif ( $t =~ /\A(?:numeric|decimal)\s*\((\d+)\s*(?:,\s*(\d+))?\)\z/ ) { ( $t, $p, $s ) = ( 'numeric', $1, $2 // 0 ) }
    my $x = $ISC_TYPE{ $ISC_ALIAS{$t} // $t } or return {};
    my %r;
    @r{qw( data_type udt_name character_maximum_length numeric_precision numeric_scale datetime_precision )} = @$x;
    $r{character_maximum_length} = $len if defined $len;
    @r{qw( numeric_precision numeric_scale )} = ( $p, $s ) if defined $p;
    return \%r;
}

sub _bytes {
    my ($v) = @_;
    return 0 unless defined $v;
    return $v if $v =~ /\A\d+\z/;
    my %u = ( K => 1024, M => 1024**2, G => 1024**3, T => 1024**4 );
    return $v =~ /\A(\d+(?:\.\d+)?)\s*([KMGT])B?\z/i ? int( $1 * $u{ uc $2 } ) : 0;
}

sub _pretty {
    my ($b) = @_;
    return "$b bytes" if $b < 10240;
    for my $u ( [ TB => 1024**4 ], [ GB => 1024**3 ], [ MB => 1024**2 ], [ kB => 1024 ] ) {
        return int( $b / $u->[1] + 0.5 ) . " $u->[0]" if $b >= 10 * $u->[1] || $u->[0] eq 'kB';
    }
    return "$b bytes";
}

# --- Konfiguration ------------------------------------------------------------

# Einstellungen von PostgreSQL 15: Typ, Einheit, Vorgabe (in der Einheit), Kategorie.
# pg_settings zeigt diese mit source default, wenn der Zustand sie nicht fuehrt.
our %GUC = map { my ( $n, $t, $u, $b, @c ) = split /\|/; ( $n => { vartype => $t, unit => $u, boot => $b, category => join( '|', @c ) } ) } split /\n/, <<'EOT';
listen_addresses|string||localhost|Connections and Authentication / Connection Settings
port|integer||5432|Connections and Authentication / Connection Settings
max_connections|integer||100|Connections and Authentication / Connection Settings
superuser_reserved_connections|integer||3|Connections and Authentication / Connection Settings
password_encryption|enum||scram-sha-256|Connections and Authentication / Authentication
shared_buffers|integer|8kB|16384|Resource Usage / Memory
work_mem|integer|kB|4096|Resource Usage / Memory
maintenance_work_mem|integer|kB|65536|Resource Usage / Memory
effective_cache_size|integer|8kB|524288|Query Tuning / Planner Cost Constants
random_page_cost|real||4|Query Tuning / Planner Cost Constants
wal_level|enum||replica|Write-Ahead Log / Settings
fsync|bool||on|Write-Ahead Log / Settings
synchronous_commit|enum||on|Write-Ahead Log / Settings
full_page_writes|bool||on|Write-Ahead Log / Settings
checkpoint_timeout|integer|s|300|Write-Ahead Log / Checkpoints
max_wal_size|integer|MB|1024|Write-Ahead Log / Checkpoints
max_wal_senders|integer||10|Replication / Sending Servers
max_replication_slots|integer||10|Replication / Sending Servers
wal_keep_size|integer|MB|0|Replication / Sending Servers
max_slot_wal_keep_size|integer|MB|-1|Replication / Sending Servers
autovacuum|bool||on|Autovacuum
autovacuum_naptime|integer|s|60|Autovacuum
autovacuum_vacuum_scale_factor|real||0.2|Autovacuum
log_min_duration_statement|integer|ms|-1|Reporting and Logging / When to Log
log_min_messages|enum||warning|Reporting and Logging / When to Log
log_statement|enum||none|Reporting and Logging / What to Log
log_lock_waits|bool||off|Reporting and Logging / What to Log
log_line_prefix|string||%m [%p] %q%u@%d |Reporting and Logging / What to Log
statement_timeout|integer|ms|0|Client Connection Defaults / Statement Behavior
lock_timeout|integer|ms|0|Client Connection Defaults / Statement Behavior
idle_in_transaction_session_timeout|integer|ms|0|Client Connection Defaults / Statement Behavior
deadlock_timeout|integer|ms|1000|Lock Management
EOT

# Wert in der Grundeinheit der Einstellung, wie pg_settings.setting ("16MB" -> 16384 bei kB)
sub _guc_base {
    my ( $name, $v ) = @_;
    my $u = ( $GUC{$name} || {} )->{unit} // '';
    return $v unless length $u && defined $v && $v =~ /\A\s*(-?\d+(?:\.\d+)?)\s*([a-zA-Z]+)\s*\z/;
    my ( $n, $vu ) = ( $1, $2 );
    my %mem = ( B => 1 / 1024, kB => 1, MB => 1024, GB => 1024**2, TB => 1024**3 );
    my %time = ( us => 0.001, ms => 1, s => 1000, min => 60000, h => 3600000, d => 86400000 );
    if ( $u =~ /\A(\d*)(kB|MB)\z/ ) {
        my $base = ( length $1 ? $1 : 1 ) * $mem{$2};
        return defined $mem{$vu} ? int( $n * $mem{$vu} / $base ) : $v;
    }
    my $base = $time{$u} // return $v;
    return defined $time{$vu} ? int( $n * $time{$vu} / $base ) : $v;
}

# Millisekunden eines Zeitwerts (log_min_duration_statement: "250", "250ms", "1s")
sub _ms { my ($v) = @_; return undef unless defined $v; return $v =~ /\A\s*-?\d+\s*\z/ ? 0 + $v : _guc_base( 'deadlock_timeout', $v ) }

sub _file {
    my ( $dev, $path ) = @_;
    my $f = ( $dev->{files} || {} )->{ $path // '' };
    return ref $f eq 'HASH' ? $f->{content} // '' : $f;
}

sub _set_file {
    my ( $dev, $path, $text ) = @_;
    my $f = $dev->{files}{$path};
    if ( ref $f eq 'HASH' ) { $f->{content} = $text } else { $dev->{files}{$path} = $text }
}

sub _conf_values {
    my ($text) = @_;
    my %v;
    for my $l ( split /\n/, $text // '' ) {
        $l =~ s/#.*//;
        next unless $l =~ /\A\s*([a-z_]+)\s*=?\s*(?:'([^']*)'|(\S+))/;
        $v{$1} = defined $2 ? $2 : $3;
    }
    return \%v;
}

sub _file_settings {
    my ( $pg, $dev ) = @_;
    return { %{ _conf_values( _file( $dev, $pg->{conf} ) ) }, %{ _conf_values( _file( $dev, $pg->{auto_conf} ) ) } };
}

sub _norm_val { my ($v) = @_; $v = lc $v; return { true => 'on', yes => 'on', 1 => 'on', false => 'off', no => 'off', 0 => 'off' }->{$v} // $v }

# reload: sighup-Einstellungen und pg_hba neu; postmaster-Einstellungen nur bei $restart.
sub _apply_config {
    my ( $dev, $restart ) = @_;
    my $pg = $dev->{postgres};
    my $want = _file_settings( $pg, $dev );
    my $s = $pg->{settings} //= {};
    my %pending;
    for my $k ( sort keys %$want ) {
        next unless exists $s->{$k} || exists $CONTEXT{$k};    # z. B. data_directory: nicht gefuehrt
        my $ctx = $CONTEXT{$k} // 'sighup';
        my $v = $want->{$k};
        $v = _norm_val($v) if defined $s->{$k} && $s->{$k} =~ /\A(?:on|off)\z/;
        next if defined $s->{$k} && "$s->{$k}" eq "$v";
        if ( $ctx eq 'postmaster' && !$restart ) { $pending{$k} = 1; next }
        $s->{$k} = $v =~ /\A\d+\z/ ? 0 + $v : $v;
    }
    if ( %pending ) { $pg->{pending_restart} = [ sort keys %pending ] }
    else            { delete $pg->{pending_restart} }
    my $hba = _file( $dev, $pg->{hba} );
    $pg->{hba_loaded} = [ grep { length } map { s/#.*//r =~ s/\A\s+|\s+\z//gr =~ s/\s+/ /gr } split /\n/, $hba ] if defined $hba;
    return;
}

=func service_event

  service_event( $dev, $service, $verb );   # from the Linux simulator

Effect of C<start>/C<restart>/C<reload>/C<stop> of a service on
PostgreSQL: its own service reads the configuration, a restart ends the
connections; another service with C<pg_connect> reconnects.

=cut

sub service_event {
    my ( $dev, $name, $verb, $state, $host ) = @_;
    my $pg = $dev->{postgres};
    if ( $pg && ( $pg->{service} // '' ) eq $name ) {
        if ( $verb eq 'reload' ) { _apply_config( $dev, 0 ) }
        # Herunterfahren: Checkpoint, alle Verbindungen enden
        elsif ( $verb eq 'stop' ) { _checkpoint( $pg, $dev ); $pg->{activity} = [] if @{ $pg->{activity} || [] } }
        else { _checkpoint( $pg, $dev ); _apply_config( $dev, 1 ); $pg->{activity} = [] if @{ $pg->{activity} || [] } }
    }
    # Clients: ein Dienst mit pg_connect verbindet sich nach (Neu-)Start neu
    my $svc = ( $dev->{services} || {} )->{$name} or return;
    my $c = $svc->{pg_connect} or return;
    my $srv = $state->{ $c->{server} // '' };
    return unless ref $srv eq 'HASH' && $srv->{postgres};
    my $act = $srv->{postgres}{activity} //= [];
    my @keep = grep { !( ( $_->{host} // '' ) eq ( $host // '' ) && ( $_->{service} // '' ) eq $name ) } @$act;
    @$act = @keep if @keep != @$act;
    return if $verb eq 'stop';
    my $text = _file( $dev, $c->{file} ) // '';
    my ($port) = $c->{port_regex} && $text =~ /$c->{port_regex}/ ? ($1) : ( $c->{port} // 5432 );
    my $n = ( $c->{per_port} || {} )->{$port} // 0;
    push @$act, { pid => $c->{pid} // 5001, ( $n > 1 ? ( count => $n ) : () ), usename => $c->{user}, datname => $c->{db},
        client_addr => $c->{addr}, application_name => $c->{application_name} // $name, state => 'idle', host => $host, service => $name } if $n;
    return;
}

# Verbindungen: Eintraege mit count stehen fuer so viele gleiche ab pid.
sub _activity_rows {
    my ($pg) = @_;
    return map { my $a = $_; map { { %$a, pid => $a->{pid} + $_ } } 0 .. ( $a->{count} // 1 ) - 1 } @{ $pg->{activity} || [] };
}

sub _activity_n { my ($pg) = @_; my $n = 0; $n += $_->{count} // 1 for @{ $pg->{activity} || [] }; return $n }

# OID eines Objekts: intern Name und, wo bekannt, die Zahl ("\x01name\x02zahl"). Gleichheit (JOIN ON
# x.oid = y.relowner) und ::regrole/::regclass gehen ueber den Namen; gezeigt wird die Zahl. Bekannt
# ist sie aus dem Zustand (oid am Objekt) oder fuer die festen Objekte von initdb; sonst ist das
# Zeigen eine Luecke, keine erfundene Zahl.
our %FIXED_OID = (
    role      => { postgres => 10, pg_monitor => 3373, pg_read_all_settings => 3374, pg_read_all_stats => 3375,
                   pg_stat_scan_tables => 3377, pg_signal_backend => 4200 },
    database  => { template1 => 1, template0 => 4, postgres => 5 },
    namespace => { pg_catalog => 11, public => 2200 },
);

sub _oid {
    my ( $pg, $kind, $key ) = @_;
    return undef unless defined $key;
    my ( $obj, $name ) = $kind eq 'role' ? ( ( $pg->{roles} || {} )->{$key}, $key )
        : $kind eq 'database' ? ( ( $pg->{databases} || {} )->{$key}, $key )
        : $kind eq 'namespace' ? ( ( $pg->{schemas} || {} )->{$key}, ( split /\./, $key, 2 )[1] )
        : ( ( $pg->{tables} || {} )->{$key}, join '.', ( split /\./, $key, 3 )[ 1, 2 ] );
    my $n = ref $obj eq 'HASH' && defined $obj->{oid} ? $obj->{oid} : ( $FIXED_OID{$kind} || {} )->{$name};
    return "\x01$name\x02" . ( $n // '' );
}

sub _is_oid { return defined $_[0] && $_[0] =~ /\x01/ }
sub _oid_name { my ($v) = @_; return _is_oid($v) && $v =~ /\A\x01(.*)\x02\d*\z/s ? $1 : $v }
# die Zahl einer OID; ohne bekannte Zahl eine Luecke
sub _oid_num { my ($v) = @_; return $v unless _is_oid($v); die "gap\n" unless $v =~ /\A\x01.*\x02(\d+)\z/s; return $1 }

# --- Rollen und Rechte --------------------------------------------------------

sub _role { my ( $pg, $r ) = @_; return $pg->{roles}{$r} }

sub _is_super { my ( $pg, $r ) = @_; my $x = _role( $pg, $r ); return $x && $x->{superuser} ? 1 : 0 }

sub _memberships {
    my ( $pg, $r ) = @_;
    my %seen = ( $r => 1 );
    my @todo = ($r);
    while ( defined( my $x = shift @todo ) ) {
        for my $g ( sort keys %{ $pg->{members} || {} } ) {
            next unless grep { $_ eq $x } @{ $pg->{members}{$g} };
            push @todo, $g unless $seen{$g}++;
        }
    }
    return keys %seen;
}

sub _has_priv {
    my ( $pg, $user, $obj, $priv ) = @_;
    return 1 if _is_super( $pg, $user );
    my $owner = $obj =~ /\Atable:(.+)\z/ ? ( $pg->{tables}{$1} || {} )->{owner}
        : $obj =~ /\Aschema:(.+)\z/   ? ( $pg->{schemas}{$1} || {} )->{owner}
        : $obj =~ /\Adatabase:(.+)\z/ ? ( $pg->{databases}{$1} || {} )->{owner} : undef;
    my @who = ( _memberships( $pg, $user ), 'PUBLIC' );
    return 1 if defined $owner && grep { $_ eq $owner } @who;
    my $g = ( $pg->{grants} || {} )->{$obj} || {};
    return scalar grep { my $w = $_; grep { $_ eq $priv || $_ eq 'ALL' } @{ $g->{$w} || [] } } @who;
}

# --- Verbindung ---------------------------------------------------------------

sub _ip_of {
    my ($dev) = @_;
    for my $i ( sort keys %{ $dev->{interfaces} || {} } ) {
        next if $i eq 'lo';
        my ($a) = @{ $dev->{interfaces}{$i}{addr} || [] };
        return $1 if defined $a && $a =~ m{\A([\d.]+)/};
    }
    return '127.0.0.1';
}

sub _in_cidr {
    my ( $ip, $cidr ) = @_;
    my ( $net, $len ) = split m{/}, $cidr;
    $len //= 32;
    my $n = sub { my $x = 0; $x = $x * 256 + $_ for split /\./, $_[0]; $x };
    return 0 unless $ip =~ /\A[\d.]+\z/ && $net =~ /\A[\d.]+\z/;
    my $mask = $len ? ( 0xffffffff << ( 32 - $len ) ) & 0xffffffff : 0;
    return ( $n->($ip) & $mask ) == ( $n->($net) & $mask );
}

# erste passende pg_hba-Zeile: ( methode, zeilennummer ) oder ()
sub _hba_match {
    my ( $pg, $kind, $db, $user, $ip ) = @_;
    my $i = 0;
    for my $l ( @{ $pg->{hba_loaded} || [] } ) {
        $i++;
        my @f = split / /, $l;
        my $type = shift @f;
        next unless $kind eq 'local' ? $type eq 'local' : $type =~ /\Ahost(?:ssl)?\z/;
        my ( $dbs, $users ) = ( shift @f, shift @f );
        my $addr = $type eq 'local' ? undef : shift @f;
        $addr .= '/' . _masklen( shift @f ) if defined $addr && $addr !~ m{/|\A(?:all|samehost|samenet)\z} && @f && $f[0] =~ /\A\d+\.\d+\.\d+\.\d+\z/;
        my $method = shift(@f) // 'reject';
        next unless grep { $_ eq 'all' || $_ eq $db || ( $_ eq 'sameuser' && $db eq $user ) } split /,/, $dbs;
        next unless grep { $_ eq 'all' || $_ eq $user || ( /\A\+(.+)\z/ && grep { $_ eq $1 } _memberships( $pg, $user ) ) } split /,/, $users;
        if ( defined $addr ) {
            next unless $addr eq 'all' || $addr eq 'samehost' && $ip eq '127.0.0.1' || $addr =~ m{/} && _in_cidr( $ip, $addr );
        }
        return ( $method, $i );
    }
    return ();
}

sub _masklen { my ($m) = @_; my $n = 0; $n += unpack( '%32b*', pack( 'C', $_ ) ) for split /\./, $m; return $n }

# Verbindung aufbauen: ( undef, $sitzung ) oder ( fehlertext )
sub _connect {
    my ( $srv, $o ) = @_;
    my $pg  = $srv->{postgres};
    my $svc = ( $srv->{services} || {} )->{ $pg->{service} // '' };
    my $where = $o->{remote}
        ? qq{connection to server at "$o->{hostname}" ($o->{server_ip}), port $o->{port} failed}
        : qq{connection to server on socket "/var/run/postgresql/.s.PGSQL.$o->{port}" failed};
    return "psql: error: $where: Connection refused\n\tIs the server running on that host and accepting TCP/IP connections?"
        if $o->{remote} && !( $svc && $svc->{active} );
    return "psql: error: $where: No such file or directory\n\tIs the server running locally and accepting connections on that socket?"
        unless $svc && $svc->{active};
    my ( $user, $db ) = ( $o->{user}, $o->{db} );
    my $enc = $o->{remote} ? 'SSL encryption' : 'no encryption';
    my ( $method ) = _hba_match( $pg, $o->{remote} ? 'host' : 'local', $db, $user, $o->{client_ip} );
    my $who = $o->{remote} ? qq{host "$o->{client_ip}", } : '';
    return qq{psql: error: $where: FATAL:  no pg_hba.conf entry for ${who}user "$user", database "$db", $enc} unless $method;
    return qq{psql: error: $where: FATAL:  pg_hba.conf rejects connection for ${who}user "$user", database "$db", $enc}
        if $method eq 'reject';
    my $role = _role( $pg, $user );
    if ( $method eq 'peer' ) {
        return qq{psql: error: $where: FATAL:  role "$user" does not exist} unless $role;
        return qq{psql: error: $where: FATAL:  Peer authentication failed for user "$user"} if ( $o->{os_user} // 'root' ) ne $user;
    }
    elsif ( $method =~ /\A(?:md5|scram-sha-256|password)\z/ ) {
        return qq{psql: error: $where: FATAL:  password authentication failed for user "$user"} unless $role && $role->{password};
    }
    return qq{psql: error: $where: FATAL:  role "$user" does not exist} unless $role;
    return qq{psql: error: $where: FATAL:  role "$user" is not permitted to log in} unless $role->{login} || $role->{superuser};
    return qq{psql: error: $where: FATAL:  database "$db" does not exist} unless ( $pg->{databases} || {} )->{$db} || $db eq 'postgres';
    my $n = _activity_n($pg);
    my $max = ( $pg->{settings} || {} )->{max_connections} // 100;
    my $res = ( $pg->{settings} || {} )->{superuser_reserved_connections} // 3;
    return "psql: error: $where: FATAL:  sorry, too many clients already" if $n >= $max;
    return "psql: error: $where: FATAL:  remaining connection slots are reserved for non-replication superuser connections"
        if $n >= $max - $res && !$role->{superuser};
    return qq{psql: error: $where: FATAL:  permission denied for database "$db"\nDETAIL:  User does not have CONNECT privilege.}
        if $db ne 'postgres' && !_has_priv( $pg, $user, "database:$db", 'CONNECT' );
    return ( undef, { user => $user, db => $db, auth => $user, session_user => $user } );
}

=func psql

  my ( $out, $ok ) = psql( $dev, \@argv, $ctx, $os_user );

=cut

sub psql {
    my ( $dev, $av, $ctx, $os_user ) = @_;
    $os_user //= 'root';
    my %o = ( user => $os_user, port => 5432 );
    my ( @cmds, $list, %fmt, $db, %var );
    my @a = @$av;
    while (@a) {
        my $x = shift @a;
        if    ( $x eq '-c' || $x eq '--command' ) { push @cmds, shift(@a) // '' }
        elsif ( $x =~ /\A--command=(.*)\z/s )      { push @cmds, $1 }
        elsif ( $x =~ /\A-c(.+)\z/s )              { push @cmds, $1 }
        elsif ( $x eq '-f' || $x eq '--file' )     { push @cmds, [ file => shift(@a) // '' ] }
        elsif ( $x =~ /\A(?:--file=|-f)(.+)\z/s )  { push @cmds, [ file => $1 ] }
        elsif ( $x eq '-U' || $x eq '--username' ) { $o{user} = shift @a }
        elsif ( $x =~ /\A-U(.+)\z/ || $x =~ /\A--username=(.+)\z/ ) { $o{user} = $1 }
        elsif ( $x eq '-d' || $x eq '--dbname' )   { $db = shift @a }
        elsif ( $x =~ /\A-d(.+)\z/ || $x =~ /\A--dbname=(.+)\z/ ) { $db = $1 }
        elsif ( $x eq '-h' || $x eq '--host' )     { $o{host} = shift @a }
        elsif ( $x =~ /\A-h(.+)\z/ || $x =~ /\A--host=(.+)\z/ ) { $o{host} = $1 }
        elsif ( $x eq '-p' || $x eq '--port' )     { $o{port} = shift @a }
        elsif ( $x =~ /\A-p(\d+)\z/ || $x =~ /\A--port=(\d+)\z/ ) { $o{port} = $1 }
        elsif ( $x eq '-l' || $x eq '--list' )     { $list = 1 }
        elsif ( $x =~ /\A-([tAxXqwW]+)c\z/ )       { $fmt{$_} = 1 for split //, $1; push @cmds, shift(@a) // q{} }    # -Atc 'sql'
        elsif ( $x =~ /\A-([tAxXqwW]+)\z/ )        { $fmt{$_} = 1 for split //, $1 }
        elsif ( $x =~ /\A--(?:tuples-only|no-align|expanded|no-psqlrc|quiet)\z/ ) { $fmt{ { 'tuples-only' => 't', 'no-align' => 'A', expanded => 'x' }->{ substr $x, 2 } // 'X' } = 1 }
        elsif ( $x =~ /\A-v\z|\A--set\z|\A--variable\z/ ) { my $s = shift(@a) // ''; $var{ uc $1 } = $2 if $s =~ /\A(\w+)=(.*)\z/ }
        elsif ( $x =~ /\A(?:-v|--set=|--variable=)(\w+)=(.*)\z/ ) { $var{ uc $1 } = $2 }
        elsif ( $x =~ /\Apostgres(?:ql)?:\/\/(?:([^:@\/]+)(?::[^@\/]*)?@)?([^:\/?]+)?(?::(\d+))?(?:\/([^?]+))?/ ) {
            $o{user} = $1 if defined $1;
            $o{host} = $2 if defined $2;
            $o{port} = $3 if defined $3;
            $db = $4 if defined $4;
        }
        elsif ( $x =~ /\A\s*\w+\s*=/ && $x !~ /\A-/ ) {    # libpq: "host=db1 dbname=appdb user=report"
            my %kv = $x =~ /(\w+)\s*=\s*('(?:[^'\\]|\\.)*'|\S*)/g;
            s/\A'|'\z//g for values %kv;
            $o{host} = $kv{host} // $kv{hostaddr} if defined( $kv{host} // $kv{hostaddr} );
            $o{port} = $kv{port} if defined $kv{port};
            $o{user} = $kv{user} if defined $kv{user};
            $db = $kv{dbname} if defined $kv{dbname};
        }
        elsif ( $x !~ /\A-/ )                      { if ( !defined $db ) { $db = $x } else { $o{user} = $x } }
        else  { return ( "psql: error: unrecognized option '$x'\nTry \"psql --help\" for more information.", 0 ) }
    }
    if ( !@cmds && !$list ) {    # ohne -c/-f: SQL auf stdin (Heredoc, Pipe); ohne stdin waere es interaktiv
        if ( !defined $ctx->{stdin} ) { push @GAPS, 'psql (interaktiv)'; return ( '', 0 ) }
        push @cmds, [ stdin => $ctx->{stdin} ];
    }
    $o{db} = $db // $o{user};
    $o{db} = 'postgres' if $list && !defined $db;
    $o{os_user} = $os_user;

    # Ziel: eigener Server (Socket oder eigene Adresse) oder ein anderes Geraet
    my $srv = $dev;
    if ( defined $o{host} && $o{host} !~ m{\A/} ) {
        my $h = $o{host};
        my $self = $h eq 'localhost' || $h eq '127.0.0.1' || $h eq ( $ctx->{host} // '' ) || $h eq _ip_of($dev);
        if ( !$self ) {
            my ($name) = grep { $_ eq $h || _ip_of( $ctx->{state}{$_} ) eq $h } grep { ref $ctx->{state}{$_} eq 'HASH' && ( $ctx->{state}{$_}{type} // '' ) eq 'linux' } sort keys %{ $ctx->{state} || {} };
            return ( qq{psql: error: could not translate host name "$h" to address: Name or service not known}, 0 ) unless defined $name;
            $srv = $ctx->{state}{$name};
            @o{qw( remote hostname server_ip client_ip )} = ( 1, $h, _ip_of($srv), _ip_of($dev) );
        }
        else { @o{qw( remote hostname server_ip client_ip )} = ( 1, $h, '127.0.0.1', '127.0.0.1' ) }
    }
    my $pg = $srv->{postgres};
    if ( !$pg || ( $pg->{port} // 5432 ) != $o{port} ) {
        if ( $pg && $o{port} == ( $pg->{pooler_port} // 0 ) ) { push @GAPS, 'psql über pgbouncer'; return ( '', 0 ) }
        my $where = $o{remote} ? qq{connection to server at "$o{hostname}" ($o{server_ip}), port $o{port} failed} : qq{connection to server on socket "/var/run/postgresql/.s.PGSQL.$o{port}" failed};
        return ( "psql: error: $where: " . ( $o{remote} ? "Connection refused\n\tIs the server running on that host and accepting TCP/IP connections?" : "No such file or directory\n\tIs the server running locally and accepting connections on that socket?" ), 0 );
    }
    my ( $err, $sess ) = _connect( $srv, \%o );
    return ( $err, 0 ) if $err;
    $sess->{fmt} = \%fmt;
    $sess->{srv} = $srv;
    return _out( _list_dbs( $pg, $sess ) ) if $list;
    # psql setzt nach jeder ausgerichteten Tabelle eine Leerzeile; die letzte am Ende der Ausgabe faellt weg
    my ( @out, $ok );
    my $emit = sub {
        my ($t) = @_;
        push @out, $t if defined $t && length $t;
        push @out, '' if delete $sess->{_tbl};
    };
    my $fin = sub { my @o = ( @out, @_ ); pop @o if @o && $o[-1] eq ''; return join "\n", @o };
    $ok = 1;
    my $stop = _norm_val( $var{ON_ERROR_STOP} // 'off' ) eq 'on';
    for my $i ( 0 .. $#cmds ) {
        my $c = $cmds[$i];
        if ( ref $c ) {    # -f DATEI oder stdin: Anweisung fuer Anweisung, nach einem Fehler weiter (ohne ON_ERROR_STOP)
            my ( $kind, $name ) = @$c;
            my $text = $name;
            if ( $kind eq 'file' ) {
                my $path = $name =~ m{\A/} ? $name : ( $ctx->{cwd} // '/root' ) . '/' . $name;
                1 while $path =~ s{/\./|//}{/};
                my $f = ( $dev->{files} || {} )->{$path};
                my $pre = $i ? '' : 'psql: error: ';    # nur als erste Aktion mit Vorsilbe
                return ( $fin->("$pre$name: No such file or directory"), 0 ) unless defined $f;
                # Leserecht des Benutzers, als der psql laeuft (Verzeichnisse auf dem Weg dorthin eingeschlossen)
                my $rok = Langertha::Holmgang::Sim::Linux->can('_read_ok');
                return ( $fin->("$pre$name: Permission denied"), 0 ) if $rok && !$rok->( $dev, $path );
                if ( ref $f eq 'HASH' && !defined $f->{content} ) { push @GAPS, "psql -f $name"; return ( $fin->(), 0 ) }
                $text = ref $f eq 'HASH' ? $f->{content} : $f;
            }
            for my $p ( _split_sql_at($text) ) {
                my ( $st, $end ) = @$p;
                @{$sess}{qw( query qoff )} = ( $st, 0 );    # jede Anweisung eine eigene Anfrage
                my $g = @GAPS;
                delete $sess->{_tbl};
                my ( $t, $k ) = _statement( $pg, $sess, $st );
                if ( !$k && @GAPS > $g ) { delete $sess->{_tbl}; $emit->($t); return ( $fin->(), 0 ) }
                if ( !$k && $kind eq 'file' && defined $t ) {
                    my $line = 1 + ( () = substr( $text, 0, $end ) =~ /\n/g );
                    $t = "psql:$name:$line: $t" if $t =~ /\AERROR:/;
                }
                $emit->($t);
                if ( !$k && $stop ) { $ok = 0; last }
            }
            last unless $ok;
            next;
        }
        my $at = 0;
        for my $st ( _split_sql($c) ) {
            # Fehlerposition: psql -c schickt den ganzen Text als eine Anfrage
            my $off = index( $c, $st, $at );
            $off = 0 if $off < 0;
            $at = $off + length $st;
            @{$sess}{qw( query qoff )} = ( $c, $off );
            delete $sess->{_tbl};
            my ( $t, $k ) = _statement( $pg, $sess, $st );
            $emit->($t);
            if ( !$k ) { $ok = 0; last }
        }
        last unless $ok;
    }
    return ( $fin->(), $ok );
}

sub _out { return ( $_[0], 1 ) }

# wie _split_sql, mit der Stelle, an der die Anweisung endet (fuer die Zeilennummer von psql -f)
sub _split_sql_at {
    my ($s) = @_;
    my ( $cur, $q, $i, @out ) = ( '', '', -1 );
    for my $ch ( split //, $s ) {
        $i++;
        if ($q) { $cur .= $ch; $q = '' if $ch eq $q; next }
        if ( $ch eq "'" || $ch eq '"' ) { $q = $ch; $cur .= $ch; next }
        if ( $ch eq ';' ) { push @out, [ $cur, $i ]; $cur = ''; next }
        if ( $ch eq "\n" && $cur =~ /\A\s*\\/ ) { push @out, [ $cur, $i ]; $cur = ''; next }
        $cur .= $ch;
    }
    push @out, [ $cur, length $s ];
    return map { [ $_->[0] =~ s/\A\s+|\s+\z//gr, $_->[1] ] } grep { $_->[0] =~ /\S/ } @out;
}

sub _split_sql {
    my ($s) = @_;
    my ( @out, $cur, $q ) = ( (), '', '' );
    for my $ch ( split //, $s ) {
        if ($q) { $cur .= $ch; $q = '' if $ch eq $q; next }
        if ( $ch eq "'" || $ch eq '"' ) { $q = $ch; $cur .= $ch; next }
        if ( $ch eq ';' ) { push @out, $cur; $cur = ''; next }
        if ( $ch eq "\n" && $cur =~ /\A\s*\\/ ) { push @out, $cur; $cur = ''; next }
        $cur .= $ch;
    }
    push @out, $cur;
    return grep {/\S/} map { s/\A\s+|\s+\z//gr } @out;
}

# --- Ausgabe wie psql --------------------------------------------------------

sub _table {
    my ( $sess, $cols, $rows, %o ) = @_;
    my $f = $sess->{fmt} || {};
    $sess->{_tbl} = 1 unless $f->{A};    # psql: nach einer ausgerichteten Tabelle eine Leerzeile
    my @r = map { [ map { defined $_ ? "$_" : '' } @$_ ] } @$rows;
    if ( $f->{x} ) {
        my $w = 0;
        for (@$cols) { $w = length if length > $w }
        my @l;
        my $i = 0;
        for my $row (@r) {
            $i++;
            push @l, "-[ RECORD $i ]" . ( '-' x ( $w + 2 ) ) unless $f->{t};
            push @l, sprintf( "%-${w}s | %s", $cols->[$_], $row->[$_] ) for 0 .. $#$cols;
        }
        return join "\n", @l ? @l : $f->{t} ? () : '(0 rows)';
    }
    if ( $f->{A} ) {
        return join "\n", ( $f->{t} ? () : join( '|', @$cols ) ), ( map { join '|', @$_ } @r ),
            ( $f->{t} ? () : '(' . @r . ' row' . ( @r == 1 ? '' : 's' ) . ')' );
    }
    # wie psql: Kopf zentriert, Zahlen rechtsbuendig, letzte Spalte ohne Fuellung rechts
    my @w = map { length $cols->[$_] } 0 .. $#$cols;
    for my $row (@r) { for ( 0 .. $#$cols ) { $w[$_] = length $row->[$_] if length $row->[$_] > $w[$_] } }
    # rechtsbuendig sind die Zahlentypen; ohne Typ entscheidet der Inhalt
    my @num = $o{text} ? () : map {
        my $i = $_;
        my $t = ( $o{types} || [] )->[$i];
        defined $t ? ( $NUMT{$t} || $t eq 'xid' || $t eq 'oid' ? 1 : 0 ) : @r && !grep { $_->[$i] !~ /\A-?\d+(?:\.\d+)?\z/ } @r;
    } 0 .. $#$cols;
    my $line = sub {
        my ($v) = @_;
        my $t = join '|', map {
            my $x = $num[$_] ? sprintf( "%$w[$_]s", $v->[$_] ) : $_ == $#$cols ? $v->[$_] : sprintf( "%-$w[$_]s", $v->[$_] );
            ' ' . $x . ( $_ == $#$cols ? '' : ' ' );
        } 0 .. $#$cols;
        return $t;
    };
    my @l;
    if ( !$f->{t} ) {
        push @l, join '|', map { my $p = $w[$_] - length $cols->[$_]; ' ' . ( ' ' x int( $p / 2 ) ) . $cols->[$_] . ( ' ' x ( $p - int( $p / 2 ) ) ) . ' ' } 0 .. $#$cols;
        push @l, join '+', map { '-' x ( $_ + 2 ) } @w;
    }
    push @l, map { $line->($_) } @r;
    push @l, '(' . @r . ' row' . ( @r == 1 ? '' : 's' ) . ')' unless $f->{t};
    return join "\n", @l;
}

sub _list_dbs {
    my ( $pg, $sess ) = @_;
    my @db = ( 'postgres', sort keys %{ $pg->{databases} || {} } );
    my %seen;
    return _table( $sess, [qw( Name Owner Encoding Collate Ctype )],
        [ map { [ $_, ( $pg->{databases}{$_} || {} )->{owner} // 'postgres', 'UTF8', 'C.UTF-8', 'C.UTF-8' ] } grep { !$seen{$_}++ } @db ] );
}

# --- Sichten -----------------------------------------------------------------

# eine Zeile von pg_hba.conf wie pg_hba_file_rules: Spalten oder der Fehlertext (Wortlaut PostgreSQL 15);
# was hier nicht sicher geprueft wird, ist eine Luecke
our %HBA_METHOD = map { $_ => 1 } qw( trust reject md5 password scram-sha-256 gss ident peer pam ldap radius cert );

sub _hba_rule {
    my ( $f, $ssl ) = @_;
    die "gap\n" if grep {/["@]/} @$f;    # Anfuehrungszeichen, eingebundene Dateien
    my $type = shift @$f;
    return qq{invalid connection type "$type"} unless $type =~ /\A(?:local|host|hostssl|hostnossl|hostgssenc|hostnogssenc)\z/;
    return 'hostssl record cannot match because SSL is disabled' if $type eq 'hostssl' && !$ssl;
    my $db = shift(@$f) // return 'end-of-line before database specification';
    my $us = shift(@$f) // return 'end-of-line before role specification';
    my ( $addr, $mask );
    if ( $type ne 'local' ) {
        my $a = shift(@$f) // return 'end-of-line before IP address specification';
        if ( $a =~ /\A(?:all|samehost|samenet)\z/ ) { $addr = $a }
        elsif ( $a =~ m{\A([^/]+)/(.*)\z} ) {
            my ( $ip, $len ) = ( $1, $2 );
            my $v6 = $ip =~ /:/;
            return qq{specifying both host name and CIDR mask is invalid: "$a"} unless $v6 || _ipv4($ip);
            die "gap\n" if $v6 && $ip !~ /\A[0-9a-fA-F:]+\z/;
            return qq{invalid CIDR mask in address "$a"} unless $len =~ /\A\d+\z/ && $len <= ( $v6 ? 128 : 32 );
            ( $addr, $mask ) = ( $ip, $v6 ? _v6mask($len) : join '.', unpack 'C4', pack 'N', $len ? ( 0xffffffff << ( 32 - $len ) ) & 0xffffffff : 0 );
        }
        elsif ( _ipv4($a) ) {    # Adresse und Netzmaske getrennt
            my $m = shift(@$f) // die "gap\n";
            die "gap\n" unless _ipv4($m);
            ( $addr, $mask ) = ( $a, $m );
        }
        elsif ( $a =~ /\A[A-Za-z0-9][A-Za-z0-9.-]*\z/ && $a !~ /\A[\d.]+\z/ ) { $addr = $a }    # Rechnername
        else { die "gap\n" }
    }
    my $method = shift(@$f) // return 'end-of-line before authentication method';
    return qq{invalid authentication method "$method"} unless $HBA_METHOD{$method};
    my @opt;
    for my $o (@$f) {
        return "authentication option not in name=value format: $o" unless $o =~ /\A([^=]+)=(.*)\z/;
        my ( $k, $v ) = ( $1, $2 );
        if ( $k eq 'clientcert' ) {
            return 'clientcert can only be configured for "hostssl" rows' unless $type eq 'hostssl';
            die "gap\n" unless $v =~ /\Averify-(?:ca|full)\z/;
        }
        elsif ( $k ne 'map' || $method !~ /\A(?:peer|ident|cert|gss)\z/ ) { die "gap\n" }
        push @opt, $o;
    }
    return { type => $type, database => "{$db}", user_name => "{$us}", address => $addr, netmask => $mask, auth_method => $method,
        options => @opt ? '{' . join( ',', @opt ) . '}' : undef };
}

sub _ipv4 { my ($ip) = @_; return $ip =~ /\A(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\z/ && !grep { $_ > 255 } $1, $2, $3, $4 }

# IPv6-Netzmaske wie inet_ntop (laengste Nullfolge ab zwei Gruppen als ::)
sub _v6mask {
    my ($len) = @_;
    my @g = map { my $b = $len - 16 * $_; $b >= 16 ? 'ffff' : $b <= 0 ? '0' : sprintf '%x', ( 0xffff << ( 16 - $b ) ) & 0xffff } 0 .. 7;
    my $t = join ':', @g;
    my ($z) = sort { length $b <=> length $a } $t =~ /((?:\A|:)0(?::0)+(?::|\z))/g;
    return $t unless defined $z;
    $t =~ s/\Q$z\E/::/;
    return $t;
}

sub _wal_needed {
    my ($pg) = @_;
    my $keep = 0;
    for my $s ( values %{ $pg->{slots} || {} } ) {
        my $r = _bytes( $s->{retained} );
        $keep = $r if $r > $keep && !$s->{invalidated};
    }
    return _bytes( $pg->{wal_base} // '1G' ) + $keep;
}

# aktuelle WAL-Position: so weit hinter dem Anfang, wie die Slots WAL zurueckhalten (mindestens 0/9A000000)
sub _cur_lsn {
    my ($pg) = @_;
    my $cur = Math::BigInt->new(0x9A000000);
    for my $s ( values %{ $pg->{slots} || {} } ) {
        next if ref $s ne 'HASH' || $s->{invalidated};
        my $p = ( _lsn( $s->{restart_lsn} ) // Math::BigInt->new(0x3000000) ) + _bytes( $s->{retained} );
        $cur = $p if $p > $cur;
    }
    return $cur;
}

sub _view {
    my ( $pg, $sess, $name ) = @_;
    my $db = $sess->{db};
    if ( $name eq 'pg_stat_activity' ) {
        my @r = map { my $a = $_; +{ ( map { $_ => $a->{$_} } qw( pid usename datname client_addr application_name state ) ),
                    datid => _oid( $pg, database => $a->{datname} ), usesysid => _oid( $pg, role => $a->{usename} ),
                    backend_start => $a->{backend_start} // _ts( $NOW - 86400 ), state_change => $a->{state_change} // _ts( $NOW - 180 ),
                    query_start => $a->{query_start} // $a->{state_change} // _ts( $NOW - 180 ),
                    xact_start => ( $a->{state} // '' ) =~ /\A(?:active|idle in transaction)/ ? $a->{xact_start} // $a->{state_change} // _ts( $NOW - 180 ) : undef,
                    wait_event_type => ( $a->{state} // '' ) =~ /\Aidle/ ? 'Client' : undef, wait_event => ( $a->{state} // '' ) =~ /\Aidle/ ? 'ClientRead' : undef,
                    query => $a->{query} // '', backend_type => 'client backend', client_port => 50000 + ( $a->{pid} % 10000 ) } }
            _activity_rows($pg), { pid => 9999, usename => $sess->{auth} // $sess->{user}, datname => $db, application_name => 'psql', state => 'active' };
        # fremde Sitzungen ohne pg_read_all_stats und ohne Mitgliedschaft in deren Rolle: nur, wer und wo (wie PostgreSQL 15)
        my @mine = _memberships( $pg, $sess->{user} );
        my %see = map { $_ => 1 } @mine;
        return \@r if _is_super( $pg, $sess->{user} ) || $see{pg_read_all_stats} || $see{pg_monitor};
        return [ map { my $x = $_; $see{ $x->{usename} // '' } ? $x : +{
                ( map { $_ => $x->{$_} } qw( pid usename datname application_name datid usesysid ) ),
                ( map { $_ => undef } qw( leader_pid client_addr client_hostname client_port backend_start xact_start query_start state_change
                    wait_event_type wait_event state backend_xid query_id backend_type ) ),
                query => '<insufficient privilege>' } } @r ];
    }
    if ( $name eq 'pg_replication_slots' ) {
        my $cur = _cur_lsn($pg);
        return [ map { my $s = $pg->{slots}{$_};
            # restart_lsn: aus dem Zustand, sonst die aktuelle WAL-Position minus der zurueckgehaltenen Menge; ein ungueltiger Slot hat keinen
            my $restart = $s->{invalidated} ? undef : $s->{restart_lsn} // _lsn_fmt( $cur - _bytes( $s->{retained} ) );
            { slot_name => $_, slot_type => $s->{type} // 'physical', active => $s->{active} ? 't' : 'f',
              active_pid => $s->{active} ? $s->{active_pid} // 3121 : undef, temporary => 'f', safe_wal_size => undef,
              # ein physischer Slot hat kein Plugin, keine Datenbank und kein confirmed_flush_lsn (NULL)
              ( ( $s->{type} // q{physical} ) eq q{physical}
                ? ( plugin => undef, datoid => undef, database => undef, confirmed_flush_lsn => undef )
                : ( plugin => $s->{plugin}, datoid => $s->{datoid}, database => $s->{database},
                    confirmed_flush_lsn => $s->{confirmed_flush_lsn} // $restart ) ),
              xmin => undef, catalog_xmin => undef, two_phase => q{f},
              restart_lsn => $restart, wal_status => $s->{invalidated} ? 'lost' : _bytes( $s->{retained} ) > 10 * 1024**3 ? 'extended' : 'reserved' } }
            sort keys %{ $pg->{slots} || {} } ];
    }
    if ( $name eq q{pg_stat_replication} ) {    # je aktivem Slot ein walsender; ohne aktiven Slot keine Zeile
        my $cur = _lsn_fmt( _cur_lsn($pg) );
        my %slot = map { $_->{slot_name} => $_ } @{ _view( $pg, $sess, 'pg_replication_slots' ) };
        my $all = _is_super( $pg, $sess->{user} ) || grep { $_ eq 'pg_read_all_stats' || $_ eq 'pg_monitor' } _memberships( $pg, $sess->{user} );
        my $sync = ( $pg->{settings} || {} )->{synchronous_standby_names} // '';
        my @r;
        for my $n ( sort keys %{ $pg->{slots} || {} } ) {
            my $s = $pg->{slots}{$n};
            next unless ref $s eq 'HASH' && $s->{active} && !$s->{invalidated};
            my $w = $s->{walsender} || {};
            my $sl = $slot{$n};
            my $flush = $sl->{slot_type} eq 'physical' ? $sl->{restart_lsn} : $sl->{confirmed_flush_lsn};
            # Werte, die der Zustand nennt oder die sicher folgen; was fehlt, ist eine Luecke
            my %x = ( pid => $sl->{active_pid}, state => $w->{state} // 'streaming', flush_lsn => $flush,
                ( map { exists $w->{$_} ? ( $_ => $w->{$_} ) : () }
                    qw( usename application_name client_addr client_port backend_start backend_xmin sent_lsn write_lsn replay_lsn
                        write_lag flush_lag replay_lag reply_time ) ) );
            $x{usesysid} = _oid( $pg, role => $x{usename} ) if exists $x{usename};
            $x{client_hostname} = undef unless _norm_val( ( $pg->{settings} || {} )->{log_hostname} // 'off' ) eq 'on';
            if ( $flush eq $cur ) { $x{$_} //= $cur for qw( sent_lsn write_lsn ) }
            @x{qw( sync_priority sync_state )} = ( 0, 'async' ) if $sync !~ /\S/ || $sync =~ /\A\s*''\s*\z/;
            # ohne pg_read_all_stats sieht man nur, wer verbunden ist
            if ( !$all ) { $x{$_} = undef for grep { !/\A(?:pid|usesysid|usename|application_name)\z/ } @{ $COL_ORDER{pg_stat_replication} } }
            push @r, \%x;
        }
        return \@r;
    }
    return [] if $name eq 'pg_stat_wal_receiver';    # ein Primaerserver empfaengt kein WAL
    if ( $name eq 'pg_stat_archiver' ) {
        return [ { %{ $pg->{archiver} } } ] if ref $pg->{archiver} eq 'HASH';
        # ohne Archivierung bleibt alles leer; stats_reset (Zeitpunkt) ist nicht nachgebildet
        return [ {} ] if _norm_val( ( $pg->{settings} || {} )->{archive_mode} // 'off' ) ne 'off';
        return [ { archived_count => 0, last_archived_wal => undef, last_archived_time => undef, failed_count => 0, last_failed_wal => undef,
            last_failed_time => undef } ];
    }
    if ( $name eq 'pg_stat_user_tables' || $name eq 'pg_tables' ) {
        my @t;
        for my $k ( sort keys %{ $pg->{tables} || {} } ) {
            my ( $d, $s, $t ) = split /\./, $k, 3;
            next unless $d eq $db;
            my $x = $pg->{tables}{$k};
            push @t, $name eq 'pg_tables'
                ? { schemaname => $s, tablename => $t, tableowner => $x->{owner} }
                : { relid => _oid( $pg, relation => $k ), schemaname => $s, relname => $t, n_live_tup => $x->{n_live_tup} // 0, n_dead_tup => $x->{n_dead_tup} // 0,
                    last_vacuum => $x->{last_vacuum}, last_autovacuum => $x->{last_autovacuum}, last_analyze => $x->{last_analyze},
                    last_autoanalyze => $x->{last_autoanalyze}, autovacuum_count => $x->{autovacuum_count} // 0, _size => _bytes( $x->{size} ),
                    _reloptions => $x->{reloptions} || [] };
        }
        return \@t;
    }
    if ( $name eq 'pg_settings' ) {
        my %p = map { $_ => 1 } @{ $pg->{pending_restart} || [] };
        # Herkunft: die Datei, deren Zeile den laufenden Wert traegt (auto.conf vor postgresql.conf)
        my @src = map {
            my $f = $_;
            my $n = 0;
            my %line = map { $n++; /\A\s*([a-z_]+)\s*=/ ? ( $1 => $n ) : () } split /\n/, _file( $sess->{srv}, $f ) // '';
            [ $f, _conf_values( _file( $sess->{srv}, $f ) ), \%line ];
        } grep {defined} @{$pg}{qw( auto_conf conf )};
        # sourcefile/sourceline: nur mit Leserecht auf die Einstellungen (pg_monitor schliesst pg_read_all_settings ein)
        my $rs = _is_super( $pg, $sess->{user} ) || grep { $_ eq q{pg_read_all_settings} || $_ eq q{pg_monitor} } _memberships( $pg, $sess->{user} );
        my %all = ( %GUC, %{ $pg->{settings} || {} } );
        return [ map {
            my $k = $_;
            my $g = $GUC{$k} || {};
            my $val = exists( ( $pg->{settings} || {} )->{$k} ) ? $pg->{settings}{$k} : $g->{boot};
            my ($s) = exists( ( $pg->{settings} || {} )->{$k} ) ? grep { defined $_->[1]{$k} && _guc_base( $k, $_->[1]{$k} ) eq _guc_base( $k, $val ) } @src : ();
            my $sv = ( $sess->{set} || {} )->{$k};    # SET in der Sitzung
            { name => $k, setting => defined $sv ? $sv : _guc_base( $k, $val ), unit => length( $g->{unit} // '' ) ? $g->{unit} : undef, context => $CONTEXT{$k} // 'sighup',
                vartype => $g->{vartype} // 'string', category => $g->{category}, short_desc => undef, extra_desc => undef,
                boot_val => $g->{boot}, reset_val => _guc_base( $k, $val ), min_val => undef, max_val => undef, enumvals => undef,
                source => defined $sv ? 'session' : $s ? 'configuration file' : 'default',
                sourcefile => $rs && !defined $sv && $s ? $s->[0] : undef, sourceline => $rs && !defined $sv && $s ? $s->[2]{$k} : undef,
                pending_restart => $p{$k} ? 't' : 'f' }
        } sort keys %all ];
    }
    if ( $name eq 'pg_file_settings' ) {    # jede Zeile der Dateien; wirksam ist die letzte je Name
        die "permission denied for view pg_file_settings\n" unless _is_super( $pg, $sess->{user} );
        my @r;
        my $seq = 0;
        for my $f ( grep {defined} @{$pg}{qw( conf auto_conf )} ) {
            my $n = 0;
            for my $l ( split /\n/, _file( $sess->{srv}, $f ) // '' ) {
                $n++;
                ( my $x = $l ) =~ s/#.*//;
                next unless $x =~ /\A\s*([a-z_]+)\s*=?\s*(?:'([^']*)'|(\S+))/;
                push @r, { sourcefile => $f, sourceline => $n, seqno => ++$seq, name => $1, setting => $2 // $3, applied => 'f', error => undef };
            }
        }
        my %last;
        $last{ $_->{name} } = $_ for @r;
        for my $x ( values %last ) {
            if ( ( $CONTEXT{ $x->{name} } // '' ) eq 'postmaster' && grep { $_ eq $x->{name} } @{ $pg->{pending_restart} || [] } ) {
                $x->{error} = 'setting could not be applied';
            }
            else { $x->{applied} = 't' }
        }
        return \@r;
    }
    if ( $name eq 'pg_authid' ) {
        die "permission denied for table pg_authid\n" unless _is_super( $pg, $sess->{user} );
        return [ map { my $r = $pg->{roles}{$_};
            { oid => _oid( $pg, role => $_ ), rolname => $_, rolsuper => $r->{superuser} ? 't' : 'f', rolcanlogin => ( $r->{login} || $r->{superuser} ) ? 't' : 'f',
              rolcreaterole => $r->{createrole} ? 't' : 'f', rolcreatedb => $r->{createdb} ? 't' : 'f', rolinherit => 't',
              rolreplication => $r->{replication} ? 't' : 'f', rolbypassrls => $r->{bypassrls} ? 't' : 'f', rolconnlimit => -1, rolvaliduntil => undef,
              rolpassword => $r->{password} ? 'SCRAM-SHA-256$4096:' . substr( Digest::MD5::md5_base64("salz:$_"), 0, 22 ) . '==$'
                  . Digest::MD5::md5_base64("stored:$_") . '=:' . Digest::MD5::md5_base64("server:$_") . '=' : undef } } sort keys %{ $pg->{roles} || {} } ];
    }
    if ( $name eq 'pg_roles' ) {
        return [ map { my $r = $pg->{roles}{$_};
            { oid => _oid( $pg, role => $_ ), rolname => $_, rolsuper => $r->{superuser} ? 't' : 'f', rolcanlogin => ( $r->{login} || $r->{superuser} ) ? 't' : 'f',
              rolcreaterole => $r->{createrole} ? 't' : 'f', rolcreatedb => $r->{createdb} ? 't' : 'f',
              rolreplication => $r->{replication} ? 't' : 'f', rolbypassrls => $r->{bypassrls} ? 't' : 'f', rolinherit => 't',
              rolconnlimit => -1, rolvaliduntil => undef, rolpassword => '********', rolconfig => undef } } sort keys %{ $pg->{roles} || {} } ];
    }
    if ( $name eq 'pg_auth_members' ) {
        my $m = $pg->{members} || {};
        return [ map { my $g = $_; map { +{ roleid => _oid( $pg, role => $g ), member => _oid( $pg, role => $_ ), grantor => _oid( $pg, role => 'postgres' ), admin_option => 'f' } } @{ $m->{$g} || [] } } sort keys %$m ];
    }
    if ( $name eq 'pg_default_acl' ) {
        my %k = ( tables => 'r', sequences => 'S', functions => 'f', types => 'T', schemas => 'n' );
        return [ map { +{ defaclrole => _oid( $pg, role => $_->{role} ), defaclnamespace => defined $_->{schema} ? _oid( $pg, namespace => "$db.$_->{schema}" ) : 0, defaclobjtype => $k{ lc( $_->{on} // 'tables' ) } // 'r',
            defaclacl => '{' . ( $_->{grantee} eq 'PUBLIC' ? '' : $_->{grantee} ) . '=' . _acl_letters( $_->{privs} ) . "/$_->{role}}" } }
            grep { ( $_->{db} // $db ) eq $db } @{ $pg->{default_acl} || [] } ];
    }
    if ( $name eq 'pg_hba_file_rules' ) {
        my $i = 0;
        my @r;
        my $ssl = _norm_val( ( $pg->{settings} || {} )->{ssl} // 'on' ) eq 'on';    # Debian: ssl = on
        for my $l ( split /\n/, _file( $sess->{srv}, $pg->{hba} ) // '' ) {
            $i++;
            ( my $x = $l ) =~ s/#.*//;
            $x =~ s/\A\s+|\s+\z//g;
            next unless length $x;
            my $row = _hba_rule( [ split /\s+/, $x ], $ssl );
            push @r, ref $row ? { line_number => $i, %$row, error => undef }
                : { line_number => $i, ( map { $_ => undef } qw( type database user_name address netmask auth_method options ) ), error => $row };
        }
        return \@r;
    }
    if ( $name eq 'pg_class' ) {
        return [ map {
            my ( $d, $sch, $t ) = split /\./, $_, 3;
            my $x = $pg->{tables}{$_};
            $d eq $db ? +{ oid => _oid( $pg, relation => $_ ), relname => $t, relnamespace => _oid( $pg, namespace => "$d.$sch" ),
                relowner => _oid( $pg, role => $x->{owner} // 'postgres' ), relkind => 'r',
                reltuples => _fout( $x->{n_live_tup} // 0, 'real' ), relpages => int( _bytes( $x->{size} ) / 8192 ), relhasindex => @{ $x->{indexes} || [] } ? 't' : 'f',
                relacl => _acl_text( $pg, "table:$_", $x->{owner} // 'postgres' ),
                reloptions => @{ $x->{reloptions} || [] } ? '{' . join( ',', @{ $x->{reloptions} } ) . '}' : undef,
                _size => _bytes( $x->{size} ) } : ();
        } sort keys %{ $pg->{tables} || {} } ];
    }
    if ( $name eq 'pg_database' ) {
        return [ map { { oid => _oid( $pg, database => $_ ), datname => $_, datdba => _oid( $pg, role => ( $pg->{databases}{$_} || {} )->{owner} // 'postgres' ),
            datallowconn => ( ( $pg->{databases}{$_} || {} )->{allowconn} // 1 ) ? 't' : 'f', datistemplate => 'f', datconnlimit => -1,
            encoding => 6, datcollate => 'C.UTF-8', datctype => 'C.UTF-8', datlocprovider => 'c',
            datacl => _acl_text( $pg, "database:$_", ( $pg->{databases}{$_} || {} )->{owner} // 'postgres' ) } }
            'postgres', grep { $_ ne 'postgres' } sort keys %{ $pg->{databases} || {} } ];
    }
    if ( $name eq 'pg_namespace' ) {
        return [ map { my ( $d, $n ) = split /\./, $_, 2; $d eq $db ? +{ oid => _oid( $pg, namespace => $_ ), nspname => $n, nspowner => _oid( $pg, role => $pg->{schemas}{$_}{owner} // 'postgres' ),
            nspacl => _acl_text( $pg, "schema:$_", $pg->{schemas}{$_}{owner} // 'postgres' ) } : () } sort keys %{ $pg->{schemas} || {} } ];
    }
    # Zeilen mit _more stehen fuer Zeilen, die die Nachbildung nicht kennt (Systemrelationen, fremde
    # Sperren, Ueberladungen): bekannt sind nur ihre Schluesselspalten; bleibt eine davon im Ergebnis,
    # ist das eine Luecke (_select)
    if ( $name eq 'pg_available_extensions' ) {
        return [ map { +{ name => $_->[0], default_version => $_->[1], installed_version => $_->[0] eq 'plpgsql' ? $_->[1] : undef, comment => $_->[2] } } @EXTENSIONS ];
    }
    return [] if $name eq 'pg_policy' || $name eq 'pg_db_role_setting';    # CREATE POLICY, ALTER ROLE|DATABASE … SET: nicht im Zustand
    if ( $name eq 'pg_proc' ) {    # keine eigenen Funktionen; die eingebauten nur mit Namen
        my %lang = map { $_ => 1 } qw( coalesce nullif greatest least );
        return [ map { +{ proname => $_, _more => 1 } } ( grep { !$lang{$_} } sort keys %BUILTIN ), @ISC_FN ];
    }
    if ( $name eq 'information_schema.columns' || $name eq 'information_schema.role_table_grants' ) {
        my $super = _is_super( $pg, $sess->{user} );
        my %en = map { $_ => 1 } _memberships( $pg, $sess->{user} );
        my @r;
        for my $k ( sort keys %{ $pg->{tables} || {} } ) {
            my ( $d, $s, $t ) = split /\./, $k, 3;
            next unless $d eq $db;
            my $x = $pg->{tables}{$k};
            my $owner = $x->{owner} // 'postgres';
            my %base = ( table_catalog => $d, table_schema => $s, table_name => $t );
            if ( $name eq 'information_schema.columns' ) {
                # sichtbar mit Mitgliedschaft im Eigentuemer oder einem Spaltenrecht (SELECT, INSERT, UPDATE, REFERENCES)
                next unless $super || $en{$owner} || grep { _has_priv( $pg, $sess->{user}, "table:$k", $_ ) } qw( SELECT INSERT UPDATE REFERENCES );
                if ( ref $x->{columns} ne 'ARRAY' ) { push @r, { %base, _more => 1 }; next }
                my $i = 0;
                for my $c ( @{ $x->{columns} } ) {
                    my ( $cn, $ct ) = split /\s+/, $c, 2;
                    $i++;
                    # Spalten wie \d sie zeigt: ohne NOT NULL und Vorgabe, keine Identitaet
                    push @r, { %base, column_name => $cn, ordinal_position => $i, column_default => undef, is_nullable => 'YES',
                        udt_catalog => $d, udt_schema => 'pg_catalog', is_identity => 'NO', is_generated => 'NEVER', is_updatable => 'YES', %{ _isc_type($ct) } };
                }
                next;
            }
            # role_table_grants: Rechte des Eigentuemers (alle, weitergebbar) und die vergebenen; Zeilen, deren
            # Geber oder Empfaenger eine aktive Rolle ist (Superuser: alle)
            my @order = qw( INSERT SELECT UPDATE DELETE TRUNCATE REFERENCES TRIGGER );
            my $g = ( $pg->{grants} || {} )->{"table:$k"} || {};
            for my $who ( $owner, grep { $_ ne $owner } sort keys %$g ) {
                my %p = map { $_ eq 'ALL' ? ( map { $_ => 1 } @order ) : ( uc $_ => 1 ) } $who eq $owner ? @order : @{ $g->{$who} || [] };
                next unless $super || $en{$owner} || $en{$who};
                push @r, map { +{ grantor => $owner, grantee => $who, %base, privilege_type => $_, is_grantable => $who eq $owner ? 'YES' : 'NO',
                    with_hierarchy => $_ eq 'SELECT' ? 'YES' : 'NO' } } grep { $p{$_} } @order;
            }
        }
        # die Kataloge: Eigentuemer und Geber ist postgres
        push @r, map { my ( $s, $t ) = split /\./, $_, 2; +{ table_catalog => $db, table_schema => $s, table_name => $t, _more => 1 } } @SYS_RELS
            if $name eq 'information_schema.columns' || $super || $en{postgres};
        return \@r;
    }
    if ( $name eq 'pg_locks' ) {
        # die eigene Anfrage: AccessShareLock auf pg_locks und die virtuelle Transaktion (deren Nummer
        # unbekannt ist); mit weiteren Quellen sperrt sie mehr
        my $me = 9999;
        my %none = map { $_ => undef } qw( page tuple transactionid classid objid objsubid waitstart );
        my @r = $sess->{_nsrc} && $sess->{_nsrc} > 1 ? { pid => $me, _more => 1 }
            : ( { %none, locktype => 'relation', database => _oid( $pg, database => $db ), relation => "\x01pg_locks\x0212073", virtualxid => undef,
                  pid => $me, mode => 'AccessShareLock', granted => 't', fastpath => 't' },
                { %none, locktype => 'virtualxid', database => undef, relation => undef, pid => $me, mode => 'ExclusiveLock', granted => 't', fastpath => 't' } );
        # fremde Sitzungen: idle haelt keine Sperren, sonst sind sie unbekannt
        push @r, map { +{ pid => $_->{pid}, _more => 1 } } grep { ( $_->{state} // '' ) ne 'idle' } _activity_rows($pg);
        return \@r;
    }
    return undef;
}

# --- Ausdruecke ----------------------------------------------------------------
#
# Ein SELECT wird wie beim echten Server erst analysiert (Spalten, Typen, Funktionen,
# Gruppierung — Fehler in dieser Reihenfolge, auch ohne Zeilen), dann ausgewertet.
# Knoten: [ art, position, … ]; die Position (Zeichen in der Anweisung) gibt einem
# Fehler seine LINE-Zeile mit Zeiger. Werte sind Text, wie psql sie zeigt; NULL ist undef.

our %FN;    # Funktionen, unten befuellt

our $HINT_FN = 'No function matches the given name and argument types. You might need to add explicit type casts.';
our $HINT_OP = 'No operator matches the given name and argument types. You might need to add explicit type casts.';

our %TEXTISH = map { $_ => 1 } 'text', 'name', 'character varying', 'unknown';
our %IRANGE = ( smallint => [ -32768, 32767 ], integer => [ -2147483648, 2147483647 ], bigint => [ '-9223372036854775808', '9223372036854775807' ] );
our %TYPE_ALIAS = (
    ( map { $_ => 'integer' } qw( int int4 integer ) ), ( map { $_ => 'bigint' } qw( int8 bigint ) ),
    ( map { $_ => 'smallint' } qw( int2 smallint ) ), ( map { $_ => 'numeric' } qw( numeric decimal ) ),
    ( map { $_ => 'double precision' } 'float8', 'float', 'double precision' ), ( map { $_ => 'real' } qw( float4 real ) ),
    text => 'text', varchar => 'character varying', name => 'name', ( map { $_ => 'boolean' } qw( bool boolean ) ),
    date => 'date', ( map { $_ => 'timestamp with time zone' } 'timestamptz', 'timestamp with time zone' ),
    interval => 'interval', pg_lsn => 'pg_lsn', inet => 'inet', oid => 'oid',
    ( map { $_ => $_ } qw( regclass regrole regtype regproc regprocedure regnamespace regoper ) ),
);
# Spaltenkopf eines umgewandelten Literals: der interne Typname
our %TYPHDR = ( integer => 'int4', bigint => 'int8', smallint => 'int2', 'double precision' => 'float8', real => 'float4',
    boolean => 'bool', 'timestamp with time zone' => 'timestamptz', 'character varying' => 'varchar' );

sub _tokens {
    my ($s) = @_;
    my @t;
    pos($s) = 0;
    while ( pos($s) < length $s ) {
        my $p = pos($s);
        if    ( $s =~ /\G\s+/gc )      { next }
        elsif ( $s =~ /\G--[^\n]*/gc ) { next }
        elsif ( $s =~ /\G'((?:[^']|'')*)'/gc ) { push @t, [ str => $1 =~ s/''/'/gr, $p ] }
        elsif ( $s =~ /\G"((?:[^"]|"")*)"/gc ) { push @t, [ id => $1 =~ s/""/"/gr, $p, 1 ] }
        elsif ( $s =~ /\G((?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)/gc ) { push @t, [ num => $1, $p ] }
        elsif ( $s =~ /\G(::|\|\||<>|!=|<=|>=|[(),*=<>.+\-\/%;\[\]])/gc ) { push @t, [ op => $1, $p ] }
        elsif ( $s =~ /\G([A-Za-z_][A-Za-z0-9_\$]*)/gc ) { push @t, [ id => lc $1, $p ] }
        else { die "syntax\n" }
    }
    return \@t;
}

sub _is   { my ( $t, @w ) = @_; return @$t && $t->[0][0] eq 'id' && !$t->[0][3] && grep { $t->[0][1] eq $_ } @w }
sub _isop { my ( $t, @o ) = @_; return @$t && $t->[0][0] eq 'op' && grep { $t->[0][1] eq $_ } @o }
sub _need { my ( $t, $o ) = @_; die "syntax\n" unless _isop( $t, $o ); return shift @$t }

# rekursiver Abstieg nach dem Vorrang von PostgreSQL:
# or > and > not > is > Vergleich > like/in/between > || > + - > * / % > Vorzeichen > :: > Grundausdruck
sub _parse_expr {
    my ($t) = @_;
    my $l = _p_and($t);
    while ( _is( $t, 'or' ) ) { my $x = shift @$t; $l = [ or => $x->[2], $l, _p_and($t) ] }
    return $l;
}

sub _p_and {
    my ($t) = @_;
    my $l = _p_not($t);
    while ( _is( $t, 'and' ) ) { my $x = shift @$t; $l = [ and => $x->[2], $l, _p_not($t) ] }
    return $l;
}

sub _p_not {
    my ($t) = @_;
    if ( _is( $t, 'not' ) ) { my $x = shift @$t; return [ not => $x->[2], _p_not($t) ] }
    return _p_is($t);
}

sub _p_is {
    my ($t) = @_;
    my $l = _p_cmp($t);
    while ( _is( $t, qw( is isnull notnull ) ) ) {
        my $x = shift @$t;
        if ( $x->[1] ne 'is' ) { $l = [ is => $x->[2], $x->[1] eq 'notnull' ? 1 : 0, 'null', $l ]; next }
        my $neg = _is( $t, 'not' ) ? 1 : 0;
        shift @$t if $neg;
        die "gap\n" if _is( $t, qw( distinct unknown ) );    # IS DISTINCT FROM, IS UNKNOWN
        die "syntax\n" unless _is( $t, qw( null true false ) );
        $l = [ is => $x->[2], $neg, ( shift @$t )->[1], $l ];
    }
    return $l;
}

sub _p_cmp {
    my ($t) = @_;
    my $l = _p_like($t);
    if ( _isop( $t, qw( = <> != < > <= >= ) ) ) {
        my $x = shift @$t;
        return [ cmp => $x->[2], $x->[1] eq '!=' ? '<>' : $x->[1], $l, _p_like($t) ];
    }
    return $l;
}

sub _p_like {
    my ($t) = @_;
    my $l = _p_other($t);
    my $neg = 0;
    if ( _is( $t, 'not' ) && @$t > 1 && $t->[1][0] eq 'id' && $t->[1][1] =~ /\A(?:like|ilike|in|between|similar)\z/ ) { shift @$t; $neg = 1 }
    return $l unless _is( $t, qw( like ilike in between similar ) );
    my $x = shift @$t;
    my $k = $x->[1];
    die "gap\n" if $k eq 'similar';
    if ( $k eq 'in' ) {
        _need( $t, '(' );
        die "gap\n" if _is( $t, 'select' );
        my @v;
        while (1) { push @v, _parse_expr($t); last unless _isop( $t, ',' ); shift @$t }
        _need( $t, ')' );
        return [ in => $x->[2], $neg, $l, \@v ];
    }
    if ( $k eq 'between' ) {
        die "gap\n" if _is( $t, 'symmetric' );
        my $lo = _p_other($t);
        die "syntax\n" unless _is( $t, 'and' );
        shift @$t;
        return [ between => $x->[2], $neg, $l, $lo, _p_other($t) ];
    }
    my $r = _p_other($t);
    die "gap\n" if _is( $t, 'escape' );
    return [ like => $x->[2], $k, $neg, $l, $r ];
}

sub _p_other {
    my ($t) = @_;
    my $l = _p_add($t);
    while ( _isop( $t, '||' ) ) { my $x = shift @$t; $l = [ op => $x->[2], '||', $l, _p_add($t) ] }
    return $l;
}

sub _p_add {
    my ($t) = @_;
    my $l = _p_mul($t);
    while ( _isop( $t, '+', '-' ) ) { my $x = shift @$t; $l = [ op => $x->[2], $x->[1], $l, _p_mul($t) ] }
    return $l;
}

sub _p_mul {
    my ($t) = @_;
    my $l = _p_unary($t);
    while ( _isop( $t, '*', '/', '%' ) ) { my $x = shift @$t; $l = [ op => $x->[2], $x->[1], $l, _p_unary($t) ] }
    return $l;
}

sub _p_unary {
    my ($t) = @_;
    return _p_post($t) unless _isop( $t, '-', '+' );
    my $x = shift @$t;
    my $e = _p_unary($t);
    return $e if $x->[1] eq '+';
    # Minus vor einer Zahl ist eine negative Konstante (wie im Parser von PostgreSQL)
    if ( $e->[0] eq 'lit' && $e->[4] ) {
        my ( $v, $ty ) = _num_lit( $e->[2] =~ /\A-/ ? substr( $e->[2], 1 ) : "-$e->[2]" );
        return [ lit => $x->[2], $v, $ty, 1 ];
    }
    return [ neg => $x->[2], $e ];
}

sub _p_post {
    my ($t) = @_;
    my $e = _p_prim($t);
    while ( _isop( $t, '::' ) ) {
        my $x = shift @$t;
        my ( $ty, $mod ) = _p_type($t);
        $e = [ cast => $x->[2], $ty, $mod, $e ];
    }
    die "gap\n" if _isop( $t, '[' );
    return $e;
}

# Typname mit Modifikator: ( typ, [mods] ); nicht nachgebildete Typen sind eine Luecke
sub _p_type {
    my ($t) = @_;
    my $x = shift @$t // die "syntax\n";
    die "syntax\n" unless $x->[0] eq 'id';
    my $n = $x->[1];
    if ( $n eq 'pg_catalog' && _isop( $t, '.' ) ) { shift @$t; $n = ( shift(@$t) // die "syntax\n" )->[1] }
    if    ( $n eq 'double' && _is( $t, 'precision' ) )   { shift @$t; $n = 'double precision' }
    elsif ( $n eq 'character' && _is( $t, 'varying' ) ) { shift @$t; $n = 'varchar' }
    my @mod;
    if ( _isop( $t, '(' ) ) {
        shift @$t;
        while (1) {
            my $m = shift(@$t) // die "syntax\n";
            die "syntax\n" unless $m->[0] eq 'num' && $m->[1] =~ /\A\d+\z/;
            push @mod, $m->[1];
            last unless _isop( $t, ',' );
            shift @$t;
        }
        _need( $t, ')' );
    }
    if ( ( $n eq 'timestamp' || $n eq 'time' ) && _is( $t, 'with', 'without' ) ) {
        my $w = ( shift @$t )->[1];
        die "syntax\n" unless _is( $t, 'time' ) && @$t > 1 && $t->[1][1] eq 'zone';
        splice @$t, 0, 2;
        $n .= " $w time zone";
    }
    die "gap\n" if _isop( $t, '[' );
    my $ty = $TYPE_ALIAS{$n} // die "gap\n";
    die "gap\n" if @mod && ( $ty ne 'numeric' || @mod > 2 || $mod[0] < 1 || $mod[0] > 1000 || ( $mod[1] // 0 ) > $mod[0] );
    return ( $ty, \@mod );
}

# Funktionen der SQL-Syntax ohne Klammern: Kopf, Funktion
our %SQLKW = ( current_timestamp => 'now', current_date => 'current_date', current_user => 'current_user',
    session_user => 'session_user', user => 'current_user', current_role => 'current_user', current_catalog => 'current_database',
    current_schema => 'current_schema' );

sub _p_prim {
    my ($t) = @_;
    my $x = shift(@$t) // die "syntax\n";
    my ( $k, $v, $p ) = @$x;
    return [ lit => $p, $v, 'unknown' ] if $k eq 'str';
    return [ lit => $p, _num_lit($v), 1 ] if $k eq 'num';
    if ( $k eq 'op' ) {
        if ( $v eq '(' ) {
            die "gap\n" if _is( $t, qw( select with values ) );    # Unterabfrage
            my $e = _parse_expr($t);
            die "gap\n" if _isop( $t, ',' );                        # Zeilenkonstruktor
            _need( $t, ')' );
            return $e;
        }
        return [ star => $p ] if $v eq '*';
        die "syntax\n";
    }
    if ( !$x->[3] ) {
        return [ lit => $p, undef, 'unknown' ] if $v eq 'null';
        # true/false sind im Parser 't'::bool — Spaltenkopf bool
        return [ cast => $p, 'boolean', [], [ lit => $p, $v eq 'true' ? 't' : 'f', 'unknown' ] ] if $v eq 'true' || $v eq 'false';
        die "gap\n" if $v =~ /\A(?:case|exists|array|row|any|some|select|localtimestamp|localtime|current_time|interval\s)\z/;
        if ( $v eq 'cast' && _isop( $t, '(' ) ) {
            shift @$t;
            my $e = _parse_expr($t);
            die "syntax\n" unless _is( $t, 'as' );
            shift @$t;
            my ( $ty, $mod ) = _p_type($t);
            _need( $t, ')' );
            return [ cast => $p, $ty, $mod, $e ];
        }
        if ( $v eq 'extract' && _isop( $t, '(' ) ) {
            shift @$t;
            my $f = shift(@$t) // die "syntax\n";
            die "syntax\n" unless $f->[0] eq 'id' || $f->[0] eq 'str';
            die "syntax\n" unless _is( $t, 'from' );
            shift @$t;
            my $arg = _parse_expr($t);
            _need( $t, ')' );
            return [ fn => $p, 'extract', [ [ lit => $f->[2], lc $f->[1], 'text' ], $arg ], {} ];
        }
        if ( exists $SQLKW{$v} && !_isop( $t, '(' ) ) { return [ fn => $p, $SQLKW{$v}, [], { hdr => $v } ] }
        # Typ 'Text': interval '5 min', timestamptz '…'
        if ( @$t && $t->[0][0] eq 'str' && ( $TYPE_ALIAS{$v} || $v eq 'timestamp' || $v eq 'time' ) && !_isop( [ $t->[1] // [ '', '' ] ], '(' ) ) {
            my $s = shift @$t;
            die "gap\n" unless $TYPE_ALIAS{$v};
            die "gap\n" if _is( $t, qw( year month day hour minute second ) );
            return [ cast => $p, $TYPE_ALIAS{$v}, [], [ lit => $s->[2], $s->[1], 'unknown' ] ];
        }
    }
    my ( $qual, $name ) = ( undef, $v );
    if ( _isop( $t, '.' ) ) {
        shift @$t;
        my $y = shift(@$t) // die "syntax\n";
        die "gap\n" if $y->[0] eq 'op' && $y->[1] eq '*';    # t.*
        die "syntax\n" unless $y->[0] eq 'id';
        ( $qual, $name ) = ( $v, $y->[1] );
        die "gap\n" if _isop( $t, '.' );
    }
    if ( _isop( $t, '(' ) ) {
        shift @$t;
        die "gap\n" if defined $qual && $qual ne 'pg_catalog';
        my ( %o, @args );
        if ( _isop( $t, '*' ) ) { shift @$t; $o{star} = 1 }
        else {
            if    ( _is( $t, 'distinct' ) ) { shift @$t; $o{distinct} = 1 }
            elsif ( _is( $t, 'all' ) )      { shift @$t }
            while ( !_isop( $t, ')' ) ) {
                push @args, _parse_expr($t);
                last unless _isop( $t, ',' );
                shift @$t;
            }
            die "gap\n" if _is( $t, 'order' );    # string_agg(x, ',' ORDER BY …)
        }
        _need( $t, ')' );
        die "gap\n" if _is( $t, qw( filter over within ) );
        return [ fn => $p, $name, \@args, \%o ];
    }
    return [ col => $p, $name, $qual ];
}

# --- Zahlen -------------------------------------------------------------------

# Zahl im Quelltext: ( Wert, Typ ) — integer, bigint, sonst numeric (wie make_const)
sub _num_lit {
    my ($s) = @_;
    if ( $s =~ /\A-?\d+\z/ ) {
        my $n = Math::BigInt->new($s);
        my $t = $n >= $IRANGE{integer}[0] && $n <= $IRANGE{integer}[1] ? 'integer'
            : $n >= Math::BigInt->new( $IRANGE{bigint}[0] ) && $n <= Math::BigInt->new( $IRANGE{bigint}[1] ) ? 'bigint' : 'numeric';
        return ( $n->bstr, $t );
    }
    my ( $n, $sc ) = _np($s);
    return ( _nf( $n, $sc ), 'numeric' );
}

# numeric-Text -> ( alle Ziffern als BigInt, Nachkommastellen ) oder ()
sub _np {
    my ($s) = @_;
    return unless defined $s && $s =~ /\A\s*([+-]?)(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?\s*\z/ && length( $2 . ( $3 // '' ) );
    my ( $sg, $i, $f, $x ) = ( $1, $2, $3 // '', $4 // 0 );
    my ( $d, $sc ) = ( $i . $f, length($f) - $x );
    if ( $sc < 0 ) { $d .= '0' x -$sc; $sc = 0 }
    $d =~ s/\A0+(?=\d)//;
    return ( Math::BigInt->new( ( $sg eq '-' ? '-' : '' ) . $d ), $sc );
}

sub _nf {
    my ( $n, $s ) = @_;
    my $neg = $n->is_neg ? '-' : '';
    my $d = $n->copy->babs->bstr;
    return "$neg$d" if $s <= 0;
    $d = ( '0' x ( $s + 1 - length $d ) ) . $d if length $d <= $s;
    return $neg . substr( $d, 0, -$s ) . '.' . substr( $d, -$s );
}

sub _shift10 { my ( $n, $k ) = @_; return $k > 0 ? $n * Math::BigInt->new(10)->bpow($k) : $n->copy }

# auf $to Nachkommastellen: runden (vom Null weg) oder abschneiden; $to < 0 rundet vor dem Komma
sub _nround {
    my ( $n, $s, $to, $trunc ) = @_;
    return ( _shift10( $n, $to - $s ), $to ) if $to >= $s;
    my $div = Math::BigInt->new(10)->bpow( $s - $to );
    my $q = $n->copy->babs;
    my $r = $q->copy->bmod($div);
    $q->bdiv($div);
    $q->binc if !$trunc && $r * 2 >= $div;
    $q->bneg if $n->is_neg;
    return $to < 0 ? ( _shift10( $q, -$to ), 0 ) : ( $q, $to );
}

# Gewicht und erste Ziffer zur Basis 10000 (fuer select_div_scale)
sub _wfd {
    my ( $n, $s ) = @_;
    return ( 0, 0 ) if $n->is_zero;
    my $d = $n->copy->babs->bstr;
    $d = ( '0' x ( $s + 1 - length $d ) ) . $d if length $d <= $s;
    my ( $i, $f ) = ( substr( $d, 0, length($d) - $s ), substr( $d, length($d) - $s ) );
    $i = ( '0' x ( ( 4 - length($i) % 4 ) % 4 ) ) . $i;
    $f .= '0' x ( ( 4 - length($f) % 4 ) % 4 );
    my @g = ( $i . $f ) =~ /(\d{4})/g;
    for my $k ( 0 .. $#g ) { return ( length($i) / 4 - 1 - $k, 0 + $g[$k] ) if $g[$k] != 0 }
    return ( 0, 0 );
}

# numeric-Rechnung wie PostgreSQL: Nachkommastellen von + - * nach den Operanden,
# Division nach select_div_scale (mind. 16 signifikante Stellen), gerundet vom Null weg
sub _num_op {
    my ( $op, $a, $b ) = @_;
    my ( $x, $s ) = _np($a);
    my ( $y, $u ) = _np($b);
    die "gap\n" unless defined $x && defined $y;
    my $m = $s > $u ? $s : $u;
    return _nf( _shift10( $x, $m - $s ) + _shift10( $y, $m - $u ), $m ) if $op eq '+';
    return _nf( _shift10( $x, $m - $s ) - _shift10( $y, $m - $u ), $m ) if $op eq '-';
    return _nf( $x * $y, $s + $u ) if $op eq '*';
    die { msg => 'division by zero' } if $y->is_zero;
    if ( $op eq '%' ) {
        my ( $xx, $yy ) = ( _shift10( $x, $m - $s ), _shift10( $y, $m - $u ) );
        my $q = $xx->copy->babs;
        $q->bdiv( $yy->copy->babs );
        my $r = $xx->copy->babs - $q * $yy->copy->babs;
        $r->bneg if $xx->is_neg;
        return _nf( $r, $m );
    }
    my ( $w1, $f1 ) = _wfd( $x, $s );
    my ( $w2, $f2 ) = _wfd( $y, $u );
    my $qw = $w1 - $w2;
    $qw-- if $f1 <= $f2;
    my $rs = 16 - $qw * 4;
    $rs = $s if $s > $rs;
    $rs = $u if $u > $rs;
    $rs = 0 if $rs < 0;
    $rs = 1000 if $rs > 1000;
    my $num = _shift10( $x->copy->babs, $rs - $s + $u );
    my $den = $y->copy->babs;
    my $q = $num->copy;
    $q->bdiv($den);
    $q->binc if ( $num - $q * $den ) * 2 >= $den;
    $q->bneg if ( $x->is_neg xor $y->is_neg );
    return _nf( $q, $rs );
}

sub _irange {
    my ( $n, $t ) = @_;
    my ( $lo, $hi ) = map { Math::BigInt->new($_) } @{ $IRANGE{$t} };
    die { msg => "$t out of range" } if $n < $lo || $n > $hi;
    return $n->bstr;
}

# Ganzzahl-Rechnung: Division schneidet ab, Rest mit dem Vorzeichen des Dividenden
sub _int_op {
    my ( $op, $t, $a, $b ) = @_;
    my ( $x, $y ) = ( Math::BigInt->new($a), Math::BigInt->new($b) );
    return _irange( $x + $y, $t ) if $op eq '+';
    return _irange( $x - $y, $t ) if $op eq '-';
    return _irange( $x * $y, $t ) if $op eq '*';
    die { msg => 'division by zero' } if $y->is_zero;
    my $q = $x->copy->babs;
    $q->bdiv( $y->copy->babs );
    $q->bneg if ( $x->is_neg xor $y->is_neg );
    return _irange( $op eq '/' ? $q : $x - $q * $y, $t );
}

# float8/float4 wie PostgreSQL: kuerzeste Ziffernfolge, die den Wert wiedergibt;
# Exponentenschreibweise unter 1e-4 und ab 1e15 (float4: ab 1e6)
sub _fout {
    my ( $x, $t ) = @_;
    my $f4 = ( $t // '' ) eq 'real';
    die "gap\n" if $x != $x || $x == 9**9**9 || $x == -9**9**9;
    $x = unpack( 'f', pack( 'f', $x ) ) if $f4;
    return ( sprintf( '%g', $x ) =~ /\A-/ ? '-0' : '0' ) if $x == 0;
    my ( $m, $e );
    for my $p ( 1 .. 17 ) {
        my $s = sprintf( '%.' . ( $p - 1 ) . 'e', $x );
        my $back = $f4 ? unpack( 'f', pack( 'f', $s ) ) : 0 + $s;
        next unless $back == $x;
        ( $m, $e ) = $s =~ /\A(-?[\d.]+)e([+-]\d+)\z/;
        last;
    }
    $e += 0;
    $m =~ s/\.?0+\z// if $m =~ /\./;
    return $m . 'e' . ( $e < 0 ? '-' : '+' ) . sprintf( '%02d', abs $e ) if $e < -4 || $e >= ( $f4 ? 6 : 15 );
    my $neg = $m =~ s/\A-// ? '-' : '';
    my $dg = $m =~ s/\.//r;
    return $neg . '0.' . ( '0' x ( -$e - 1 ) ) . $dg if $e < 0;
    $dg .= '0' x ( $e + 1 - length $dg ) if length $dg < $e + 1;
    return $neg . substr( $dg, 0, $e + 1 ) . ( length $dg > $e + 1 ? '.' . substr( $dg, $e + 1 ) : '' );
}

sub _rint { my ($x) = @_; return 0 + sprintf( '%.0f', $x ) }

# --- LSN, Intervalle -----------------------------------------------------------

sub _lsn {
    my ($s) = @_;
    return undef unless defined $s && $s =~ m{\A\s*([0-9A-Fa-f]{1,8})/([0-9A-Fa-f]{1,8})\s*\z};
    return Math::BigInt->from_hex($1) * 4294967296 + Math::BigInt->from_hex($2);
}

sub _lsn_fmt { my ($n) = @_; my ( $hi, $lo ) = $n->copy->bdiv(4294967296); return sprintf '%X/%X', $hi->numify, $lo->numify }

# Intervall-Text -> ( Tage, Mikrosekunden ) oder () — "01:02:03.5", "1 day 02:00:00", "5 min", "2 hours 30 minutes"
sub _iv_parse {
    my ($s) = @_;
    my $t = lc( $s // '' );
    $t =~ s/\A\s+|\s+\z//g;
    return unless length $t;
    my ( $d, $us ) = ( 0, 0 );
    my %f = ( microsecond => 1, millisecond => 1000, second => 1_000_000, minute => 60_000_000, hour => 3_600_000_000 );
    my %a = ( us => 'microsecond', usec => 'microsecond', usecs => 'microsecond', microseconds => 'microsecond',
        ms => 'millisecond', msec => 'millisecond', msecs => 'millisecond', milliseconds => 'millisecond',
        s => 'second', sec => 'second', secs => 'second', seconds => 'second', m => 'minute', min => 'minute', mins => 'minute',
        minutes => 'minute', h => 'hour', hr => 'hour', hrs => 'hour', hours => 'hour', d => 'day', days => 'day', w => 'week', weeks => 'week' );
    while ( length $t ) {
        if ( $t =~ s/\A([+-]?)(\d+):(\d\d)(?::(\d\d)(?:\.(\d{1,6}))?)?\s*// ) {
            my $v = ( $2 * 3600 + $3 * 60 + ( $4 // 0 ) ) * 1_000_000 + ( defined $5 ? substr( $5 . '00000', 0, 6 ) : 0 );
            $us += $1 eq '-' ? -$v : $v;
        }
        elsif ( $t =~ s/\A([+-]?\d+(?:\.\d+)?)\s*([a-z]+)\s*// ) {
            my ( $n, $u ) = ( $1, $a{$2} // $2 );
            if ( $u eq 'day' || $u eq 'week' ) { return unless $n =~ /\A[+-]?\d+\z/; $d += $n * ( $u eq 'week' ? 7 : 1 ) }
            elsif ( $f{$u} ) { $us += int( $n * $f{$u} + ( $n < 0 ? -0.5 : 0.5 ) ) }
            else             { return }
        }
        elsif ( $t =~ s/\A([+-]?\d+(?:\.\d+)?)\z// ) { $us += int( $1 * 1_000_000 + ( $1 < 0 ? -0.5 : 0.5 ) ) }
        else { return }
    }
    return ( $d, $us );
}

sub _iv_fmt {
    my ( $d, $us ) = @_;
    die "gap\n" if $d && $us && ( $d < 0 ) != ( $us < 0 );
    my @p;
    push @p, $d . ( $d == 1 ? ' day' : ' days' ) if $d;
    if ( $us || !$d ) {
        my $a = abs $us;
        my $sec = int( $a / 1_000_000 );
        my $x = sprintf '%s%02d:%02d:%02d', $us < 0 ? '-' : '', int( $sec / 3600 ), int( $sec % 3600 / 60 ), $sec % 60;
        $x .= sprintf( '.%06d', $a - $sec * 1_000_000 ) =~ s/0+\z//r if $a - $sec * 1_000_000;
        push @p, $x;
    }
    return join ' ', @p;
}

sub _iv_us { my ($v) = @_; my ( $d, $us ) = _iv_parse($v); return defined $d ? $d * 86_400_000_000 + $us : undef }

# --- Typen: Umwandlung, Vergleich ----------------------------------------------

# Wert von Typ $from in Typ $to, wie ein Cast; $pos nur fuer Literale (Fehler mit LINE)
sub _cast_val {
    my ( $v, $from, $to, $mod, $pos ) = @_;
    return undef unless defined $v;
    if ( _is_oid($v) ) {    # ::regrole/::regclass zeigen den Namen, alles andere die Zahl
        return $v if $to eq 'oid';
        return _oid_name($v) if $to =~ /\Areg/;
        $v = _oid_num($v);
    }
    $from //= '';
    my $bad = sub { die { msg => qq{invalid input syntax for type $to: "$v"}, pos => $pos } };
    if ( $IRANGE{$to} ) {
        my $n;
        if    ( $IRANGE{$from} )      { $n = Math::BigInt->new($v) }
        elsif ( $from eq 'numeric' )  { my ( $x, $s ) = _np($v); die "gap\n" unless defined $x; ($n) = _nround( $x, $s, 0 ) }
        elsif ( $NUMT{$from} )        { die "gap\n" unless $v =~ /\A-?[\d.]+(?:e[+-]\d+)?\z/; $n = Math::BigInt->new( sprintf '%.0f', $v ) }
        elsif ( $TEXTISH{$from} ) {
            ( my $s = $v ) =~ s/\A\s+|\s+\z//g;
            $bad->() unless $s =~ /\A[+-]?\d+\z/;
            $n = Math::BigInt->new($s);
            my ( $lo, $hi ) = map { Math::BigInt->new($_) } @{ $IRANGE{$to} };
            die { msg => qq{value "$v" is out of range for type $to}, pos => $pos } if $n < $lo || $n > $hi;
        }
        elsif ( $from eq 'boolean' && $to eq 'integer' ) { return $v eq 't' ? 1 : 0 }
        else { die "gap\n" }
        return _irange( $n, $to );
    }
    if ( $to eq 'numeric' ) {
        my $r = $v;
        if ( $from eq 'real' || $from eq 'double precision' ) {
            die "gap\n" unless $v =~ /\A-?[\d.]+(?:e[+-]\d+)?\z/;
            $r = sprintf( '%.' . ( $from eq 'real' ? 6 : 15 ) . 'g', $v );
        }
        elsif ( !$NUMT{$from} && !$TEXTISH{$from} ) { die "gap\n" }
        die "gap\n" if $r =~ /\A\s*[+-]?(?:nan|inf)/i;
        my ( $x, $s ) = _np($r);
        $bad->() unless defined $x;
        if ( @{ $mod || [] } ) {
            my ( $p, $sc ) = ( $mod->[0], $mod->[1] // 0 );
            ( $x, $s ) = _nround( $x, $s, $sc );
            my $m = $p - $sc;
            die { msg => 'numeric field overflow', detail => "A field with precision $p, scale $sc must round to an absolute value less than " . ( $m ? "10^$m" : 1 ) . '.' }
                if !$x->is_zero && length( $x->copy->babs->bstr ) - $sc > $m;
        }
        return _nf( $x, $s );
    }
    if ( $to eq 'double precision' || $to eq 'real' ) {
        return _fout( 0 + $v, $to ) if $NUMT{$from};
        die "gap\n" unless $TEXTISH{$from};
        ( my $s = $v ) =~ s/\A\s+|\s+\z//g;
        die "gap\n" if $s =~ /\A[+-]?(?:inf|infinity|nan)\z/i;
        $bad->() unless $s =~ /\A[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?\z/;
        return _fout( 0 + $s, $to );
    }
    return $from eq 'boolean' ? ( $v eq 't' ? 'true' : 'false' ) : $v if $TEXTISH{$to};
    if ( $to eq 'boolean' ) {
        return $v if $from eq 'boolean';
        return $v != 0 ? 't' : 'f' if $from eq 'integer';
        die "gap\n" unless $TEXTISH{$from};
        my $s = lc( $v =~ s/\A\s+|\s+\z//gr );
        return 't' if $s =~ /\A(?:t|tr|tru|true|y|ye|yes|on|1)\z/;
        return 'f' if $s =~ /\A(?:f|fa|fal|fals|false|n|no|off|0)\z/;
        $bad->();
    }
    if ( $to eq 'pg_lsn' ) {
        return $v if $from eq 'pg_lsn';
        die "gap\n" unless $TEXTISH{$from};
        my $n = _lsn($v) // $bad->();
        return _lsn_fmt($n);
    }
    if ( $to eq 'timestamp with time zone' ) {
        return $v if $from eq $to;
        die "gap\n" unless $TEXTISH{$from} || $from eq 'date';
        return _ts( Time::Local::timegm( 0, 0, 0, $3, $2 - 1, $1 ) ) if $v =~ /\A\s*(\d{4})-(\d\d)-(\d\d)\s*\z/;
        die "gap\n" if $v =~ /\d\.\d/;
        return _ts( _epoch($v) // die "gap\n" );
    }
    if ( $to eq 'date' ) {
        return $v if $from eq 'date';
        return substr( _ts( _epoch($v) // die "gap\n" ), 0, 10 ) if $from eq 'timestamp with time zone';
        return $1 if $TEXTISH{$from} && $v =~ /\A\s*(\d{4}-\d\d-\d\d)\s*\z/;
        die "gap\n";
    }
    if ( $to eq 'interval' ) {
        return $v if $from eq 'interval';
        die "gap\n" unless $TEXTISH{$from};
        my ( $d, $us ) = _iv_parse($v);
        die "gap\n" unless defined $d;
        return _iv_fmt( $d, $us );
    }
    if ( $to eq 'inet' ) {
        return $v if $from eq 'inet';
        die "gap\n" unless $TEXTISH{$from} && $v =~ m{\A(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:/(\d+))?\z} && !grep { $_ > 255 } $1, $2, $3, $4;
        return $v =~ s{/32\z}{}r;
    }
    return $v if $to eq 'oid' || $to =~ /\Areg/;    # Text nach reg*: der Name; gleich einer OID ueber den Namen (_cmpv)
    return $v if $from eq $to;
    die "gap\n";
}

sub _castable {
    my ( $from, $to ) = @_;
    return 1 if $from eq $to || $TEXTISH{$to} || $to eq 'oid' || $to =~ /\Areg/;
    return $NUMT{$from} || $TEXTISH{$from} || ( $from eq 'boolean' && $to eq 'integer' ) if $NUMT{$to};
    return $TEXTISH{$from} || $from eq 'integer' if $to eq 'boolean';
    return $TEXTISH{$from} || $from eq 'date' if $to eq 'timestamp with time zone';
    return $TEXTISH{$from} || $from eq 'timestamp with time zone' if $to eq 'date';
    return $TEXTISH{$from} if $to =~ /\A(?:pg_lsn|interval|inet)\z/;
    return 0;
}

# Text eines Werts fuer || (Cast nach text)
sub _txt { my ( $v, $t ) = @_; $v = _oid_num($v); return ( $t // '' ) eq 'boolean' ? ( $v eq 't' ? 'true' : 'false' ) : $v }

# Vergleichstyp zweier Seiten: Zahlen numerisch, sonst gleicher Typ, sonst lose (wie bisher)
sub _cmptype {
    my ( $l, $r ) = @_;
    return undef unless defined $l && defined $r;
    return $NUMT{$l} > 4 || $NUMT{$r} > 4 ? 'double precision' : 'numeric' if $NUMT{$l} && $NUMT{$r};
    return $l if $l eq $r;
    return undef;
}

sub _cmpt {
    my ( $t, $a, $b ) = @_;
    $t //= '';
    return $a <=> $b if $t eq 'real' || $t eq 'double precision';
    if ( $NUMT{$t} ) {
        my ( $x, $s ) = _np($a);
        my ( $y, $u ) = _np($b);
        return _cmpv( $a, $b ) unless defined $x && defined $y;
        my $m = $s > $u ? $s : $u;
        return _shift10( $x, $m - $s ) <=> _shift10( $y, $m - $u );
    }
    if ( $t eq 'pg_lsn' ) { my ( $x, $y ) = ( _lsn($a), _lsn($b) ); return $x <=> $y if defined $x && defined $y }
    if ( $t eq 'interval' ) { my ( $x, $y ) = ( _iv_us($a), _iv_us($b) ); return $x <=> $y if defined $x && defined $y }
    if ( $t eq 'timestamp with time zone' ) { my ( $x, $y ) = ( _epoch($a), _epoch($b) ); return $x <=> $y if defined $x && defined $y }
    return _cmpv( $a, $b );
}

sub _truth { my ($v) = @_; return defined $v && $v ne 'f' && $v ne '0' && $v ne '' }

sub _cmpv {
    my ( $a, $b ) = @_;
    if ( _is_oid($a) || _is_oid($b) ) {
        if ( _is_oid($a) && _is_oid($b) ) {    # beide Zahlen bekannt: nach Zahl; sonst nur Gleichheit sicher
            my ( $x, $y ) = map { /\x02(\d+)\z/ ? $1 : undef } $a, $b;
            return defined $x && defined $y ? $x <=> $y : $a cmp $b;
        }
        # gegen eine Zahl die Zahl der OID, gegen einen Namen (::regrole) der Name
        my ( $o, $x, $s ) = _is_oid($a) ? ( $a, $b, 1 ) : ( $b, $a, -1 );
        return $s * ( _oid_num($o) <=> $x ) if defined $x && $x =~ /\A\d+\z/;
        return $s * ( _oid_name($o) cmp( $x // '' ) );
    }
    return ( $a <=> $b ) if defined $a && defined $b && "$a" =~ /\A-?\d+(?:\.\d+)?\z/ && "$b" =~ /\A-?\d+(?:\.\d+)?\z/;
    return ( ( $a // '' ) cmp( $b // '' ) );
}

# --- Analyse -------------------------------------------------------------------

sub _ty { my ( $env, $e ) = @_; return $e->[0] eq 'lit' ? $e->[3] : $env->{ty}{ refaddr $e } }

# Spalte einer Sicht mit Domaenentyp (information_schema): der Name der Domaene
sub _domain {
    my ( $env, $e ) = @_;
    return undef unless $e->[0] eq 'col' && defined( my $i = $env->{res}{ refaddr $e } );
    my $v = lc( $env->{src}[$i]{name} =~ s/\Apg_catalog\.//r );
    return ( $DOMAIN{$v} || {} )->{ $e->[2] };
}

# unbekanntes Literal ('…', NULL) bekommt einen Typ; Fehler zeigen auf das Literal
sub _coerce {
    my ( $n, $to ) = @_;
    die "gap\n" unless $n->[0] eq 'lit';
    return $to if ( $n->[3] // '' ) eq $to;
    die "gap\n" unless $n->[3] eq 'unknown';
    $n->[2] = _cast_val( $n->[2], 'unknown', $to, undef, $n->[1] ) if defined $n->[2];
    $n->[3] = $to;
    return $to;
}

sub _nofn {
    my ( $e, $at ) = @_;
    die "gap\n" if grep { !defined } @$at;
    die { msg => "function $e->[2](" . join( ', ', @$at ) . ') does not exist', pos => $e->[1], hint => $HINT_FN };
}

# Passt die Argumentliste zur Signatur? T Text, I int4, N numeric, L pg_lsn, B boolean, A beliebig.
# Nein (0): es gibt die Funktion so wirklich nicht. Unbekannte Literale nehmen den Parametertyp an.
sub _sig {
    my ( $e, $at, @spec ) = @_;
    return 0 unless @$at == @spec;
    my %want = ( T => 'text', I => 'integer', N => 'numeric', L => 'pg_lsn', B => 'boolean' );
    my $ok = 1;
    for my $i ( 0 .. $#spec ) {
        my ( $s, $t ) = ( $spec[$i], $at->[$i] );
        die "gap\n" unless defined $t;
        next if $s eq 'A' || $t eq 'unknown';
        $ok = 0 unless $s eq 'T' ? $TEXTISH{$t} : $s eq 'I' ? $t =~ /\A(?:integer|smallint)\z/
            : $s eq 'N' ? ( $NUMT{$t} && $NUMT{$t} <= 4 ) : $t eq $want{$s};
    }
    return 0 unless $ok;
    for my $i ( 0 .. $#spec ) { $at->[$i] = _coerce( $e->[3][$i], $want{ $spec[$i] } ) if $at->[$i] eq 'unknown' && $spec[$i] ne 'A' }
    return 1;
}

# gemeinsamer Typ fuer COALESCE/GREATEST/LEAST (select_common_type)
sub _common {
    my ( $e, $at, $what ) = @_;
    my %cat = ( boolean => 'B', 'timestamp with time zone' => 'D', date => 'D', interval => 'T', pg_lsn => 'U', inet => 'I' );
    my $catof = sub { my ($t) = @_; return $NUMT{$t} ? 'N' : $TEXTISH{$t} ? 'S' : $cat{$t} // die "gap\n" };
    my $ct;
    for my $i ( 0 .. $#$at ) {
        my $t = $at->[$i] // die "gap\n";
        next if $t eq 'unknown';
        if ( !defined $ct ) { $catof->($t); $ct = $t; next }
        next if $t eq $ct;
        my ( $c1, $c2 ) = ( $catof->($ct), $catof->($t) );
        die { msg => "$what types $ct and $t cannot be matched", pos => $e->[3][$i][1] } if $c1 ne $c2;
        if    ( $c1 eq 'N' ) { $ct = $t if $NUMT{$t} > $NUMT{$ct} }
        elsif ( $c1 ne 'S' ) { die "gap\n" }
    }
    $ct //= 'text';
    for my $i ( 0 .. $#$at ) { _coerce( $e->[3][$i], $ct ) if $at->[$i] eq 'unknown' }
    return $ct;
}

sub _an {
    my ( $e, $cx ) = @_;
    my $ty = _an1( $e, $cx );
    $cx->{env}{ty}{ refaddr $e } = $ty;
    return $ty;
}

sub _an1 {
    my ( $e, $cx ) = @_;
    my $env = $cx->{env};
    my $k = $e->[0];
    return $e->[3] if $k eq 'lit';
    if ( $k eq 'col' ) {
        my ( $name, $qual ) = @{$e}[ 2, 3 ];
        my $src = $env->{src};
        my @hit;
        if ( defined $qual ) {
            @hit = grep { $src->[$_]{alias} eq $qual } 0 .. $#$src;
            if ( !@hit ) {    # Verweis auf eine Quelle, die die Anfrage nicht hat
                my ($named) = grep { ( $_->{name} =~ s/\A.*\.//r ) eq $qual } @$src;
                die { msg => qq{invalid reference to FROM-clause entry for table "$qual"}, pos => $e->[1],
                    hint => qq{Perhaps you meant to reference the table alias "$named->{alias}".} } if $named;
                die { msg => qq{missing FROM-clause entry for table "$qual"}, pos => $e->[1] };
            }
            die "gap\n" unless @hit == 1;
            die { msg => "column $qual.$name does not exist", pos => $e->[1] } unless exists $src->[ $hit[0] ]{cols}{$name};
        }
        else { @hit = grep { exists $src->[$_]{cols}{$name} } 0 .. $#$src }
        die { msg => qq{column "$name" does not exist}, pos => $e->[1] } unless @hit;
        die "gap\n" if @hit > 1;    # mehrdeutig
        $env->{res}{ refaddr $e } = $hit[0];
        return $src->[ $hit[0] ]{cols}{$name};
    }
    if ( $k eq 'fn' ) {
        my ( $name, $args, $o ) = @{$e}[ 2, 3, 4 ];
        my $f = $FN{$name};
        my $agg = $f && $f->[0];
        if ($agg) {
            die "gap\n" unless $cx->{agg};    # Aggregat in WHERE, ON, GROUP BY
            die { msg => 'aggregate function calls cannot be nested', pos => $e->[1] } if $cx->{in_agg};
            $env->{has_agg} = 1;
        }
        my @at = map { _an( $_, $agg ? { %$cx, in_agg => 1 } : $cx ) } @$args;
        if ( !$f ) {
            die "gap\n" if $BUILTIN{$name};    # echte Funktion, nicht nachgebildet
            _nofn( $e, \@at );
        }
        die "gap\n" if ( $o->{distinct} && !$agg ) || ( $o->{star} && $name ne 'count' );
        return $f->[1]->( $e, \@at, [@at], $cx );
    }
    if ( $k eq 'cast' ) {
        my ( $to, $mod, $x ) = @{$e}[ 2, 3, 4 ];
        my $it = _an( $x, $cx );
        if ( defined $it && $it eq 'unknown' ) { _coerce( $x, $to ); return $to }
        die "gap\n" unless defined $it && _castable( $it, $to );
        return $to;
    }
    if ( $k eq 'neg' ) {
        my $t = _an( $e->[2], $cx );
        die "gap\n" unless defined $t && $NUMT{$t};
        return $t;
    }
    if ( $k eq 'op' ) { return _optype( $e, _an( $e->[3], $cx ), _an( $e->[4], $cx ) ) }
    if ( $k eq 'cmp' ) {
        my ( $l, $r ) = ( _an( $e->[3], $cx ), _an( $e->[4], $cx ) );
        if ( defined $l && defined $r ) {
            if    ( $l eq 'unknown' && $r ne 'unknown' ) { $l = _coerce( $e->[3], $r ) }
            elsif ( $r eq 'unknown' && $l ne 'unknown' ) { $r = _coerce( $e->[4], $l ) }
        }
        $env->{cmpt}{ refaddr $e } = _cmptype( $l, $r );
        return 'boolean';
    }
    if ( $k eq 'in' || $k eq 'between' ) {
        my ( $x, @v ) = $k eq 'in' ? ( $e->[3], @{ $e->[4] } ) : @{$e}[ 3 .. 5 ];
        my $l = _an( $x, $cx );
        my $ct;
        for my $y (@v) {
            my $r = _an( $y, $cx );
            $r = _coerce( $y, $l ) if defined $l && defined $r && $r eq 'unknown' && $l ne 'unknown';
            my $c = _cmptype( $l, $r );
            $ct = $c if !defined $ct || ( defined $c && ( $NUMT{$c} // 0 ) > ( $NUMT{$ct} // 0 ) );
        }
        $env->{cmpt}{ refaddr $e } = $ct;
        return 'boolean';
    }
    if ( $k eq 'like' )               { _an( $_, $cx ) for @{$e}[ 4, 5 ]; return 'boolean' }
    if ( $k eq 'is' )                 { _an( $e->[4], $cx ); return 'boolean' }
    if ( $k eq 'and' || $k eq 'or' )  { _an( $_, $cx ) for @{$e}[ 2, 3 ]; return 'boolean' }
    if ( $k eq 'not' )                { _an( $e->[2], $cx ); return 'boolean' }
    die "gap\n";
}

sub _optype {
    my ( $e, $l, $r ) = @_;
    my $op = $e->[2];
    die "gap\n" unless defined $l && defined $r;
    if ( $op eq '||' ) {
        die "gap\n" if "$l$r" =~ /\[\]/;
        die { msg => "operator does not exist: $l || $r", pos => $e->[1], hint => $HINT_OP } unless $TEXTISH{$l} || $TEXTISH{$r};
        _coerce( $e->[3], 'text' ) if $l eq 'unknown';
        _coerce( $e->[4], 'text' ) if $r eq 'unknown';
        return 'text';
    }
    my ( $nl, $nr ) = ( $NUMT{$l}, $NUMT{$r} );
    if ( ( $nl || $l eq 'unknown' ) && ( $nr || $r eq 'unknown' ) ) {
        die "gap\n" unless $nl || $nr;    # zwei unbekannte Literale
        $l = _coerce( $e->[3], $r ) unless $nl;
        $r = _coerce( $e->[4], $l ) unless $nr;
        my $t = $NUMT{$l} >= $NUMT{$r} ? $l : $r;
        die "gap\n" if $op eq '%' && $NUMT{$t} > 4;
        return $t;
    }
    my $ts = 'timestamp with time zone';
    return 'interval' if $l eq $ts && $r eq $ts && $op eq '-';
    return $ts if $l eq $ts && $r eq 'interval' && ( $op eq '+' || $op eq '-' );
    if ( $op eq '-' && ( $l eq 'pg_lsn' || $r eq 'pg_lsn' ) && ( $l eq 'pg_lsn' || $l eq 'unknown' ) && ( $r eq 'pg_lsn' || $r eq 'unknown' ) ) {
        _coerce( $e->[3], 'pg_lsn' );
        _coerce( $e->[4], 'pg_lsn' );
        return 'numeric';
    }
    # Text und Wahrheitswerte rechnen nicht
    my %no = map { $_ => 1 } 'text', 'name', 'character varying', 'boolean';
    die { msg => "operator does not exist: $l $op $r", pos => $e->[1], hint => $HINT_OP }
        if ( $no{$l} || $no{$r} ) && ( $no{$l} || $nl ) && ( $no{$r} || $nr );
    die "gap\n";
}

# Spaltenkopf wie FigureColname; undef heisst ?column?. Ein Typname ist ein schwacher Name:
# ein aeusserer Cast ersetzt ihn (true::int heisst int4), einen Spalten- oder Funktionsnamen nicht.
sub _hdr { my ($n) = _hdr_s($_[0]); return $n }

sub _hdr_s {
    my ($e) = @_;
    my $k = $e->[0];
    return ( $e->[2], 2 ) if $k eq 'col';
    return ( $e->[4]{hdr} // $e->[2], 2 ) if $k eq 'fn';
    if ( $k eq 'cast' ) {
        my ( $n, $s ) = _hdr_s( $e->[4] );
        return $s && $s > 1 ? ( $n, $s ) : ( $TYPHDR{ $e->[2] } // $e->[2], 1 );
    }
    return ( undef, 0 );
}

# Schluessel eines Ausdrucks (ohne Positionen) — fuer GROUP BY
sub _key {
    my ( $e, $env ) = @_;
    return 'c' . ( $env->{res}{ refaddr $e } // '?' ) . ".$e->[2]" if $e->[0] eq 'col';
    return 'l' . ( $e->[3] // '' ) . ':' . ( $e->[2] // "\x01" ) if $e->[0] eq 'lit';
    return join '(', $e->[0], map {
        !ref $_ ? $_ // '' : ref $_ eq 'HASH' ? join( ',', map {"$_=$e->[4]{$_}"} sort keys %$_ )
            : _node($_) ? _key( $_, $env ) : '[' . join( ',', map { ref $_ ? _key( $_, $env ) : $_ } @$_ ) . ']'
    } @{$e}[ 2 .. $#$e ];
}

sub _node { my ($x) = @_; return ref $x eq 'ARRAY' && @$x && !ref $x->[0] && defined $x->[0] && $x->[0] =~ /\A[a-z]+\z/ }

# Spalte ausserhalb von GROUP BY und Aggregat: echter Fehler
sub _grpchk {
    my ( $e, $env, $gk ) = @_;
    return if $e->[0] eq 'lit' || $gk->{ _key( $e, $env ) };
    return if $e->[0] eq 'fn' && $FN{ $e->[2] } && $FN{ $e->[2] }[0];
    if ( $e->[0] eq 'col' ) {
        my $s = $env->{src}[ $env->{res}{ refaddr $e } ];
        die { msg => qq{column "$s->{alias}.$e->[2]" must appear in the GROUP BY clause or be used in an aggregate function}, pos => $e->[1] };
    }
    for my $c ( @{$e}[ 2 .. $#$e ] ) {
        if    ( _node($c) ) { _grpchk( $c, $env, $gk ) }
        elsif ( ref $c eq 'ARRAY' ) { _grpchk( $_, $env, $gk ) for grep { _node($_) } @$c }
    }
    return;
}

# --- Auswertung ------------------------------------------------------------------

sub _ev {
    my ( $e, $row, $env ) = @_;
    my $k = $e->[0];
    return $e->[2] if $k eq 'lit';
    if ( $k eq 'col' ) {
        my $h = $row->[ $env->{res}{ refaddr $e } // die "gap\n" ];
        return undef unless defined $h;    # LEFT JOIN ohne Partner
        # echte Spalte einer Katalog-Sicht, die hier nicht nachgebildet ist: Luecke, kein erfundener Wert
        die "gap\n" unless exists $h->{ $e->[2] };
        return $h->{ $e->[2] };
    }
    if ( $k eq 'and' || $k eq 'or' ) {
        # entscheidet eine Seite (false bei AND, true bei OR), ist die andere gleich, auch wenn sie eine Luecke waere
        my $win = $k eq 'and' ? 'f' : 't';
        my ( @v, $gap );
        for my $x ( @{$e}[ 2, 3 ] ) {
            my $y = eval { _ev( $x, $row, $env ) };
            if ( my $err = $@ ) { die $err unless $err eq "gap\n"; $gap = 1; next }
            $y = defined $y ? ( _truth($y) ? 't' : 'f' ) : undef;
            return $win if defined $y && $y eq $win;
            push @v, $y;
        }
        die "gap\n" if $gap;
        return ( grep { !defined } @v ) ? undef : $win eq 't' ? 'f' : 't';
    }
    if ( $k eq 'not' ) { my $v = _ev( $e->[2], $row, $env ); return defined $v ? ( _truth($v) ? 'f' : 't' ) : undef }
    if ( $k eq 'cmp' ) {
        my ( $a, $b ) = ( _ev( $e->[3], $row, $env ), _ev( $e->[4], $row, $env ) );
        return undef unless defined $a && defined $b;
        _oid_order( $a, $b ) if $e->[2] ne '=' && $e->[2] ne '<>';
        my $c = _cmpt( $env->{cmpt}{ refaddr $e }, $a, $b );
        my %r = ( '=' => $c == 0, '<>' => $c != 0, '<' => $c < 0, '>' => $c > 0, '<=' => $c <= 0, '>=' => $c >= 0 );
        return $r{ $e->[2] } ? 't' : 'f';
    }
    if ( $k eq 'like' ) {
        my ( $a, $p ) = ( _ev( $e->[4], $row, $env ), _ev( $e->[5], $row, $env ) );
        return undef unless defined $a && defined $p;
        my $re = join '', map { $_ eq '%' ? '.*' : $_ eq '_' ? '.' : quotemeta } split //, $p;
        my $hit = $e->[2] eq 'ilike' ? $a =~ /\A$re\z/is : $a =~ /\A$re\z/s;
        return ( $e->[3] ? !$hit : $hit ) ? 't' : 'f';
    }
    if ( $k eq 'is' ) {
        my $v = _ev( $e->[4], $row, $env );
        my $r = $e->[3] eq 'null' ? !defined $v : $e->[3] eq 'true' ? _truth($v) : defined $v && !_truth($v);
        return ( $e->[2] ? !$r : $r ) ? 't' : 'f';
    }
    if ( $k eq 'in' ) {
        my $v = _ev( $e->[3], $row, $env );
        return undef unless defined $v;
        my $ct = $env->{cmpt}{ refaddr $e };
        my @w = map { _ev( $_, $row, $env ) } @{ $e->[4] };
        my $r = ( grep { defined && _cmpt( $ct, $v, $_ ) == 0 } @w ) ? 1 : ( grep { !defined } @w ) ? undef : 0;
        return undef unless defined $r;
        return ( $e->[2] ? !$r : $r ) ? 't' : 'f';
    }
    if ( $k eq 'between' ) {
        my ( $v, $lo, $hi ) = map { _ev( $_, $row, $env ) } @{$e}[ 3 .. 5 ];
        return undef unless defined $v && defined $lo && defined $hi;
        _oid_order( $v, $lo, $hi );
        my $ct = $env->{cmpt}{ refaddr $e };
        my $r = _cmpt( $ct, $v, $lo ) >= 0 && _cmpt( $ct, $v, $hi ) <= 0;
        return ( $e->[2] ? !$r : $r ) ? 't' : 'f';
    }
    if ( $k eq 'fn' ) {
        my $f = $FN{ $e->[2] } // die "gap\n";
        return _agg( $e, $f, $env ) if $f->[0];
        return $f->[2]->( [ map { _ev( $_, $row, $env ) } @{ $e->[3] } ], $e, $env, $row );
    }
    if ( $k eq 'cast' ) { return _cast_val( _ev( $e->[4], $row, $env ), _ty( $env, $e->[4] ), $e->[2], $e->[3] ) }
    if ( $k eq 'neg' ) {
        my $v = _ev( $e->[2], $row, $env );
        return undef unless defined $v;
        my $t = _ty( $env, $e );
        return _irange( -Math::BigInt->new($v), $t ) if $IRANGE{$t};
        return $NUMT{$t} > 4 ? _fout( -$v, $t ) : $v =~ /\A-/ ? substr( $v, 1 ) : $v =~ /\A0(?:\.0*)?\z/ ? $v : "-$v";
    }
    if ( $k eq 'op' ) {
        my ( $a, $b ) = ( _ev( $e->[3], $row, $env ), _ev( $e->[4], $row, $env ) );
        return undef unless defined $a && defined $b;
        my ( $op, $l, $r, $t ) = ( $e->[2], _ty( $env, $e->[3] ), _ty( $env, $e->[4] ), _ty( $env, $e ) );
        return _txt( $a, $l ) . _txt( $b, $r ) if $op eq '||';
        if ( $l eq 'timestamp with time zone' ) {
            my $ea = _epoch($a) // die "gap\n";
            if ( $r eq 'interval' ) {
                my ( $d, $us ) = _iv_parse($b);
                die "gap\n" unless defined $d && $us % 1_000_000 == 0;
                my $s = $d * 86400 + $us / 1_000_000;
                return _ts( $op eq '+' ? $ea + $s : $ea - $s );
            }
            # Zeitstempel - Zeitstempel = Intervall, volle 24 h als Tage (wie timestamp_mi: justify_hours)
            my $d = $ea - ( _epoch($b) // die "gap\n" );
            my $days = ( $d < 0 ? -1 : 1 ) * int( abs($d) / 86400 );
            return _iv_fmt( $days, ( $d - $days * 86400 ) * 1_000_000 );
        }
        return ( _lsn($a) - _lsn($b) )->bstr if $l eq 'pg_lsn';
        ( $a, $b ) = ( _cast_val( $a, $l, $t ), _cast_val( $b, $r, $t ) );
        return _int_op( $op, $t, $a, $b ) if $IRANGE{$t};
        return _num_op( $op, $a, $b ) if $t eq 'numeric';
        die { msg => 'division by zero' } if $op eq '/' && $b == 0;
        return _fout( $op eq '+' ? $a + $b : $op eq '-' ? $a - $b : $op eq '*' ? $a * $b : $a / $b, $t );
    }
    die "gap\n";
}

# < > zwischen OIDs geht nach der Zahl: ohne bekannte Zahl (oder gegen einen Namen) eine Luecke
sub _oid_order {
    my (@v) = @_;
    return unless grep { _is_oid($_) } @v;
    for my $v (@v) { die "gap\n" unless _is_oid($v) ? $v =~ /\x02\d+\z/ : $v =~ /\A\d+\z/ }
    return;
}

sub _agg {
    my ( $e, $f, $env ) = @_;
    my $rows = $env->{group} // die "gap\n";
    local $env->{group};
    my @vals = map { my $r = $_; [ map { _ev( $_, $r, $env ) } @{ $e->[3] } ] } @$rows;
    if ( $e->[4]{distinct} ) { my %s; @vals = grep { !$s{ join "\0", map { $_ // "\x01" } @$_ }++ } @vals }
    return $f->[2]->( \@vals, $e, $env );
}

# pg_sleep(x): die Anweisung dauerte x s; ab log_min_duration_statement (>= 0) steht sie
# mit ihrer Dauer im Log des Clusters (Laufzeitspur _append am Geraet, wie Linux sie liest)
sub _slept {
    my ( $pg, $sess, $secs, $stmt ) = @_;
    my $min = _ms( ( $pg->{settings} || {} )->{log_min_duration_statement} );
    return unless defined $min && $min >= 0 && defined $secs && $secs =~ /\A\d+(?:\.\d+)?\z/;
    my $ms = $secs * 1000 + 0.412;
    return if $ms < $min;
    my $dev = $sess->{srv} or return;
    my $path = $pg->{log} // '/var/log/postgresql/postgresql-' . ( ( $pg->{cluster} // '15/main' ) =~ s{/}{-}r ) . '.log';
    my $e = ( $dev->{files} || {} )->{$path};
    my $raw = ref $e eq 'HASH' ? $e->{content} // '' : $e;
    return unless defined $raw;
    my $t = Langertha::Holmgang::Sim::Linux::Calendar::format_local($NOW);    # "Sat 2026-10-24 10:00:00 CEST"
    my ( $d, $zone ) = $t =~ /\A\w+ (\S+ \S+) (\S+)\z/;
    ( my $st = $stmt // 'SELECT pg_sleep(' . $secs . ')' ) =~ s/\s*;?\s*\z//;
    my $old = ( $dev->{_append} || {} )->{$path};
    my @keep = $old && $old->{base} eq $raw ? @{ $old->{lines} } : ();
    $dev->{_append}{$path} = { base => $raw, lines => [ @keep, sprintf( '%s.%03d %s [9999] %s@%s LOG:  duration: %.3f ms  statement: %s', $d, 0, $zone, $sess->{user}, $sess->{db}, $ms, $st ) ] };
    return;
}

# --- Funktionen ----------------------------------------------------------------
#
# name => [ aggregat?, typ( $knoten, \@argtypen, \@urspruenglich, $cx ), wert( … ) ]
# Ein Aggregat bekommt die Argumentwerte je Zeile der Gruppe. Eine Funktion, die es
# so wirklich nicht gibt, antwortet mit dem echten Fehler (_nofn); was der Simulator
# nicht sicher weiss, ist eine Luecke.

sub _t1 { my ( $e, $at ) = @_; die "gap\n" unless @$at == 1 && defined $at->[0]; return $at->[0] }

sub _strict { my ($f) = @_; return sub { my ($v) = @_; return undef if grep { !defined } @$v; return $f->(@_) } }

sub _nonum { my ($t) = @_; die "gap\n" if $t eq 'unknown' || $t eq 'interval' || $t eq 'money' }

my $text_fn = sub {
    my ( $ret, @sigs ) = @_;
    return sub { my ( $e, $at, $o ) = @_; ( grep { _sig( $e, $at, @$_ ) } @sigs ) or _nofn( $e, $o ); return $ret };
};

# Funktionen, die schon vor der Typpruefung da waren: Ergebnistyp, Wert aus _legacy
my %LEGACY = ( pg_size_pretty => 'text', version => 'text', current_user => 'name', session_user => 'name',
    ( map { $_ => 'timestamp with time zone' } qw( now clock_timestamp statement_timestamp transaction_timestamp ) ),
    current_database => 'name', pg_sleep => 'void', current_setting => 'text',
    ( map { $_ => 'bigint' } qw( pg_relation_size pg_total_relation_size pg_table_size pg_indexes_size pg_database_size ) ),
    ( map { $_ => 'boolean' } qw( has_database_privilege has_schema_privilege has_table_privilege pg_has_role pg_reload_conf
        pg_terminate_backend pg_cancel_backend ) ), pg_drop_replication_slot => 'void' );

%FN = (
    ( map { my $n = $_; ( $n => [ 0, sub { return $LEGACY{$n} }, sub { my ( $v, $e, $env, $row ) = @_; return _legacy( $n, $v, $row, $env ) } ] ) } keys %LEGACY ),
    count => [ 1, sub { my ( $e, $at, $o ) = @_; _nofn( $e, $o ) unless $e->[4]{star} || @$at == 1; return 'bigint' },
        sub { my ( $v, $e ) = @_; return $e->[4]{star} ? scalar @$v : scalar grep { defined $_->[0] } @$v } ],
    sum => [ 1, sub {
            my ( $e, $at, $o ) = @_;
            my $t = _t1( $e, $at );
            _nonum($t);
            return { smallint => 'bigint', integer => 'bigint', bigint => 'numeric', numeric => 'numeric', real => 'real',
                'double precision' => 'double precision' }->{$t} // _nofn( $e, $o );
        },
        sub {
            my ( $v, $e, $env ) = @_;
            my @x = grep {defined} map { $_->[0] } @$v;
            return undef unless @x;
            my $t = _ty( $env, $e );
            if ( !$NUMT{$t} || $NUMT{$t} > 4 ) { my $s = 0; $s += $_ for @x; return _fout( $s, $t ) }
            my $acc = '0';
            $acc = _num_op( '+', $acc, $_ ) for @x;
            return $t eq 'bigint' ? _irange( Math::BigInt->new($acc), 'bigint' ) : $acc;
        } ],
    avg => [ 1, sub {
            my ( $e, $at, $o ) = @_;
            my $t = _t1( $e, $at );
            _nonum($t);
            return 'numeric' if $NUMT{$t} && $NUMT{$t} <= 4;
            return 'double precision' if $NUMT{$t};
            _nofn( $e, $o );
        },
        sub {
            my ( $v, $e, $env ) = @_;
            my @x = grep {defined} map { $_->[0] } @$v;
            return undef unless @x;
            if ( _ty( $env, $e ) eq 'double precision' ) { my $s = 0; $s += $_ for @x; return _fout( $s / @x, 'double precision' ) }
            my $acc = '0';
            $acc = _num_op( '+', $acc, $_ ) for @x;
            return _num_op( '/', $acc, scalar @x );
        } ],
    ( map { my $max = $_ eq 'max'; ( $_ => [ 1, sub {
            my ( $e, $at, $o ) = @_;
            my $t = _t1( $e, $at );
            _nofn( $e, $o ) if $t eq 'boolean';
            die "gap\n" unless $NUMT{$t} || ( $TEXTISH{$t} && $t ne 'unknown' ) || $t =~ /\A(?:timestamp with time zone|date|interval|pg_lsn|inet|oid)\z/;
            return $t eq 'character varying' ? 'text' : $t;
        },
        sub {
            my ( $v, $e, $env ) = @_;
            my $t = _ty( $env, $e );
            my $best;
            for my $x ( grep {defined} map { $_->[0] } @$v ) {
                $best = $x if !defined $best || ( $max ? _cmpt( $t, $x, $best ) > 0 : _cmpt( $t, $x, $best ) < 0 );
            }
            return $best;
        } ] ) } qw( max min ) ),
    string_agg => [ 1, $text_fn->( 'text', [qw( T T )] ),
        sub {
            my ($v) = @_;
            my $s;
            for my $x ( grep { defined $_->[0] } @$v ) { $s = defined $s ? $s . ( $x->[1] // '' ) . $x->[0] : $x->[0] }
            return $s;
        } ],
    ( map { my $n = $_; ( $n => [ 1, $text_fn->( 'boolean', ['B'] ),
        sub {
            my @x = grep {defined} map { $_->[0] } @{ $_[0] };
            return undef unless @x;
            return $n eq 'bool_or' ? ( ( grep { $_ eq 't' } @x ) ? 't' : 'f' ) : ( ( grep { $_ ne 't' } @x ) ? 'f' : 't' );
        } ] ) } qw( bool_and bool_or every ) ),

    # Bedingungen
    coalesce => [ 0, sub { my ( $e, $at ) = @_; die "gap\n" unless @$at; return _common( $e, $at, 'COALESCE' ) },
        sub { my ( $v, $e, $env ) = @_; my $i = 0; for (@$v) { return _cast_val( $_, _ty( $env, $e->[3][$i] ), _ty( $env, $e ) ) if defined; $i++ } return undef } ],
    ( map { my $max = $_ eq 'greatest'; ( $_ => [ 0, sub { my ( $e, $at ) = @_; die "gap\n" unless @$at; return _common( $e, $at, uc( $max ? 'greatest' : 'least' ) ) },
        sub {
            my ( $v, $e, $env ) = @_;
            my $t = _ty( $env, $e );
            my $best;
            for my $i ( 0 .. $#$v ) {
                my $x = _cast_val( $v->[$i], _ty( $env, $e->[3][$i] ), $t ) // next;
                $best = $x if !defined $best || ( $max ? _cmpt( $t, $x, $best ) > 0 : _cmpt( $t, $x, $best ) < 0 );
            }
            return $best;
        } ] ) } qw( greatest least ) ),
    nullif => [ 0, sub {
            my ( $e, $at ) = @_;
            die "gap\n" unless @$at == 2 && defined $at->[0] && defined $at->[1];
            my ( $l, $r ) = @$at;
            return _common( $e, $at, 'NULLIF' ) if $l eq 'unknown' && $r eq 'unknown';
            if    ( $l eq 'unknown' ) { $l = _coerce( $e->[3][0], $r ) }
            elsif ( $r eq 'unknown' ) { $r = _coerce( $e->[3][1], $l ) }
            die "gap\n" unless $l eq $r || ( $NUMT{$l} && $NUMT{$r} ) || ( $TEXTISH{$l} && $TEXTISH{$r} );
            return $l;
        },
        sub {
            my ( $v, $e, $env ) = @_;
            return $v->[0] unless defined $v->[0] && defined $v->[1];
            return _cmpt( _cmptype( _ty( $env, $e->[3][0] ), _ty( $env, $e->[3][1] ) ), @$v ) == 0 ? undef : $v->[0];
        } ],

    # Zahlen
    ( map { my $n = $_; ( $n => [ 0, sub {
            my ( $e, $at, $o ) = @_;
            if ( @$at == 1 ) {
                my $t = $at->[0] // die "gap\n";
                return 'numeric' if $t eq 'numeric';
                return 'double precision' if $NUMT{$t};
                die "gap\n" if $t eq 'unknown';
                _nofn( $e, $o );
            }
            _sig( $e, $at, 'N', 'I' ) or _nofn( $e, $o );
            return 'numeric';
        },
        _strict( sub {
            my ( $v, $e, $env ) = @_;
            if ( _ty( $env, $e ) eq 'double precision' ) { my $x = 0 + $v->[0]; return _fout( $n eq 'round' ? _rint($x) : int($x), 'double precision' ) }
            my ( $x, $s ) = _np( $v->[0] );
            return _nf( _nround( $x, $s, $v->[1] // 0, $n eq 'trunc' ) );
        } ) ] ) } qw( round trunc ) ),
    ( map { my $up = $_ =~ /\Aceil/; ( $_ => [ 0, sub {
            my ( $e, $at, $o ) = @_;
            my $t = _t1( $e, $at );
            return 'numeric' if $t eq 'numeric';
            return 'double precision' if $NUMT{$t};
            die "gap\n" if $t eq 'unknown';
            _nofn( $e, $o );
        },
        _strict( sub {
            my ( $v, $e, $env ) = @_;
            if ( _ty( $env, $e ) eq 'double precision' ) { return _fout( $up ? POSIX::ceil( $v->[0] ) : POSIX::floor( $v->[0] ), 'double precision' ) }
            my ( $x, $s ) = _np( $v->[0] );
            my ( $q, undef ) = _nround( $x, $s, 0, 1 );
            $q->binc if $up && !$x->is_neg && $q * Math::BigInt->new(10)->bpow($s) != $x;
            $q->bdec if !$up && $x->is_neg && $q * Math::BigInt->new(10)->bpow($s) != $x;
            return $q->bstr;
        } ) ] ) } qw( ceil ceiling floor ) ),
    abs => [ 0, sub { my ( $e, $at, $o ) = @_; my $t = _t1( $e, $at ); die "gap\n" if $t eq 'unknown'; $NUMT{$t} or _nofn( $e, $o ); return $t },
        _strict( sub {
            my ( $v, $e, $env ) = @_;
            my $t = _ty( $env, $e );
            return _irange( Math::BigInt->new( $v->[0] )->babs, $t ) if $IRANGE{$t};
            return $NUMT{$t} > 4 ? _fout( abs $v->[0], $t ) : $v->[0] =~ s/\A-//r;
        } ) ],

    # Text
    ( map { my $n = $_; ( $n => [ 0, $text_fn->( 'text', ['T'] ), _strict( sub {
            my $s = $_[0][0];
            return uc $s if $n eq 'upper';
            return lc $s if $n eq 'lower';
            return scalar reverse $s if $n eq 'reverse';
            return lc($s) =~ s/(?<![[:alnum:]])([[:alpha:]])/\u$1/gr if $n eq 'initcap';
            utf8::encode( my $b = $s );
            return Digest::MD5::md5_hex($b);
        } ) ] ) } qw( upper lower initcap reverse md5 ) ),
    ( map { my $oct = $_ eq 'octet_length'; ( $_ => [ 0, $text_fn->( 'integer', ['T'] ),
        _strict( sub { my $s = $_[0][0]; if ($oct) { utf8::encode( my $b = $s ); return length $b } return length $s } ) ] ) } qw( length char_length character_length octet_length ) ),
    ( map { my $left = $_ eq 'left'; ( $_ => [ 0, $text_fn->( 'text', [qw( T I )] ), _strict( sub {
            my ( $s, $n ) = @{ $_[0] };
            my $l = length $s;
            my $k = $n >= 0 ? ( $n > $l ? $l : $n ) : ( -$n > $l ? 0 : $l + $n );
            return $left ? substr( $s, 0, $k ) : substr( $s, $l - $k );
        } ) ] ) } qw( left right ) ),
    ( map { ( $_ => [ 0, $text_fn->( 'text', [qw( T I )], [qw( T I I )] ), _strict( sub {
            my ( $s, $from, $len ) = @{ $_[0] };
            die { msg => 'negative substring length not allowed' } if defined $len && $len < 0;
            my $end = defined $len ? $from + $len : length($s) + 1;
            $from = 1 if $from < 1;
            return $end <= $from ? '' : substr( $s, $from - 1, $end - $from );
        } ) ] ) } qw( substr substring ) ),
    replace => [ 0, $text_fn->( 'text', [qw( T T T )] ), _strict( sub {
            my ( $s, $f, $r ) = @{ $_[0] };
            return length $f ? join( $r, split /\Q$f\E/, $s, -1 ) : $s;
        } ) ],
    split_part => [ 0, $text_fn->( 'text', [qw( T T I )] ), _strict( sub {
            my ( $s, $d, $n ) = @{ $_[0] };
            die { msg => 'field position must not be zero' } if $n == 0;
            my @p = length $d ? split( /\Q$d\E/, $s, -1 ) : ($s);
            my $i = $n > 0 ? $n - 1 : @p + $n;
            return $i >= 0 && $i < @p ? $p[$i] : '';
        } ) ],
    strpos => [ 0, $text_fn->( 'integer', [qw( T T )] ), _strict( sub { my ( $s, $x ) = @{ $_[0] }; return index( $s, $x ) + 1 } ) ],
    repeat => [ 0, $text_fn->( 'text', [qw( T I )] ), _strict( sub { my ( $s, $n ) = @{ $_[0] }; return $n > 0 ? $s x $n : '' } ) ],
    ( map { my $l = $_ eq 'lpad'; ( $_ => [ 0, $text_fn->( 'text', [qw( T I )], [qw( T I T )] ), _strict( sub {
            my ( $s, $n, $f ) = @{ $_[0] };
            $f //= ' ';
            return '' if $n <= 0;
            return substr( $s, 0, $n ) if length $s >= $n || !length $f;
            my $pad = substr( $f x ( int( ( $n - length $s ) / length $f ) + 1 ), 0, $n - length $s );
            return $l ? $pad . $s : $s . $pad;
        } ) ] ) } qw( lpad rpad ) ),
    ( map { my $n = $_; ( $n => [ 0, $text_fn->( 'text', ['T'], [qw( T T )] ), _strict( sub {
            my ( $s, $c ) = @{ $_[0] };
            my $set = '[' . quotemeta( $c // ' ' ) . ']';
            $s =~ s/\A$set+// if $n ne 'rtrim';
            $s =~ s/$set+\z// if $n ne 'ltrim';
            return $s;
        } ) ] ) } qw( btrim ltrim rtrim ) ),
    concat => [ 0, sub { return 'text' }, sub { return join '', grep {defined} @{ $_[0] } } ],
    concat_ws => [ 0, sub {
            my ( $e, $at, $o ) = @_;
            _nofn( $e, $o ) unless @$at;
            _sig( $e, [ $at->[0] ], 'T' ) or _nofn( $e, $o );
            _coerce( $e->[3][0], 'text' ) if $at->[0] eq 'unknown';
            return 'text';
        },
        sub { my ($v) = @_; my ( $sep, @x ) = @$v; return defined $sep ? join( $sep, grep {defined} @x ) : undef } ],

    # Typen, Server, WAL
    pg_typeof => [ 0, sub { my ( $e, $at ) = @_; _t1( $e, $at ); return 'regtype' }, sub { my ( $v, $e, $env ) = @_; return _domain( $env, $e->[3][0] ) // _ty( $env, $e->[3][0] ) } ],
    pg_is_in_recovery => [ 0, sub { my ( $e, $at, $o ) = @_; _nofn( $e, $o ) if @$at; return 'boolean' }, sub { return 'f' } ],
    pg_current_wal_lsn => [ 0, sub { my ( $e, $at, $o ) = @_; _nofn( $e, $o ) if @$at; return 'pg_lsn' }, sub { return _lsn_fmt( _cur_lsn( $_[2]{pg} ) ) } ],
    pg_wal_lsn_diff => [ 0, $text_fn->( 'numeric', [qw( L L )] ), _strict( sub { my ($v) = @_; return ( _lsn( $v->[0] ) - _lsn( $v->[1] ) )->bstr } ) ],
    current_schema => [ 0, sub { my ( $e, $at, $o ) = @_; _nofn( $e, $o ) if @$at; return 'name' },
        sub { my $sess = $_[2]{sess}; return ( $_[2]{pg}{schemas} || {} )->{"$sess->{db}.$sess->{user}"} ? $sess->{user} : 'public' } ],
    current_date => [ 0, sub { return 'date' }, sub { return substr( _ts($NOW), 0, 10 ) } ],
    # extract liefert numeric (seit PostgreSQL 14), date_part double precision; nur epoch ist nachgebildet
    ( map { my $num = $_ eq 'extract'; ( $_ => [ 0, sub {
            my ( $e, $at, $o ) = @_;
            _nofn( $e, $o ) unless @$at == 2;
            die "gap\n" unless $e->[3][0][0] eq 'lit' && lc( $e->[3][0][2] // '' ) eq 'epoch';
            _sig( $e, $at, 'T', 'A' ) or _nofn( $e, $o );
            die "gap\n" unless ( $at->[1] // '' ) =~ /\A(?:interval|timestamp with time zone)\z/;
            return $num ? 'numeric' : 'double precision';
        },
        _strict( sub {
            my ( $v, $e, $env ) = @_;
            my $us = _ty( $env, $e->[3][1] ) eq 'interval' ? _iv_us( $v->[1] ) : defined _epoch( $v->[1] ) ? _epoch( $v->[1] ) * 1_000_000 : undef;
            die "gap\n" unless defined $us;
            my $x = _nf( Math::BigInt->new($us), 6 );
            return $num ? $x : _fout( 0 + $x, 'double precision' );
        } ) ] ) } qw( extract date_part ) ),
);

# Werte der Funktionen, die schon vor der Typpruefung nachgebildet waren
sub _legacy {
    my ( $name, $vals, $rowl, $env ) = @_;
    my @v = map { _oid_name($_) } @$vals;    # Funktionen nehmen Objekte beim Namen
    my $row = { map { %{ $_ || {} } } @{ $rowl || [] } };
    my ( $pg, $sess ) = @{$env}{qw( pg sess )};
    return defined $v[0] ? _pretty( $v[0] ) : undef if $name eq q{pg_size_pretty};    # NULL bleibt NULL
    return 'PostgreSQL 15.8 (Debian 15.8-0+deb12u1) on x86_64-pc-linux-gnu, compiled by gcc (Debian 12.2.0-14) 12.2.0, 64-bit' if $name eq 'version';
    return $sess->{user} if $name eq 'current_user';
    return $sess->{session_user} // $sess->{user} if $name eq 'session_user';
    return _ts($NOW) if $name =~ /\A(?:now|clock_timestamp|statement_timestamp|transaction_timestamp)\z/;
    return $sess->{db} if $name eq 'current_database';
    if ( $name eq 'pg_sleep' ) { _slept( $pg, $sess, $v[0], $env->{stmt} ); return '' }
    if ( $name eq 'current_setting' ) {
        my $s = _setting( $pg, $sess, $v[0] // '' );
        die qq{unrecognized configuration parameter "$v[0]"\n} unless defined $s;
        return $s;
    }
    if ( $name =~ /\Apg_(?:total_)?relation_size\z|\Apg_table_size\z|\Apg_indexes_size\z/ ) {
        # Argument: Spalte (relid/oid einer Zeile) oder Name 'schema.tabelle'
        my $k = defined $v[0] ? _resolve( $pg, $sess, $v[0] ) : undef;
        return defined $k ? _bytes( $pg->{tables}{$k}{size} ) : $row->{_size} // 0;
    }
    if ( $name =~ /\Ahas_(database|schema|table)_privilege\z/ ) {
        my $kind = $1;
        my ( $who, $obj, $priv ) = @v == 3 ? @v : ( $sess->{user}, @v );
        die "gap\n" unless defined $obj && defined $priv;
        my $key = $kind eq 'database' ? "database:$obj" : $kind eq 'schema' ? "schema:$sess->{db}.$obj" : ( 'table:' . ( _resolve( $pg, $sess, $obj ) // die qq{relation "$obj" does not exist\n} ) );
        die qq{role "$who" does not exist\n} unless $pg->{roles}{$who};
        my @p = map { uc s/\A\s+|\s+\z//gr } split /,/, $priv;
        return ( grep { _has_priv( $pg, $who, $key, $_ ) } @p ) ? 't' : 'f';
    }
    if ( $name eq 'pg_has_role' ) {
        my ( $who, $role ) = @v == 3 ? @v[ 0, 1 ] : ( $sess->{user}, $v[0] );
        die qq{role "$role" does not exist\n} unless defined $role && $pg->{roles}{$role};
        return 't' if _is_super( $pg, $who );
        return ( grep { $_ eq $role } _memberships( $pg, $who ) ) ? 't' : 'f';
    }
    if ( $name eq 'pg_database_size' ) {    # Groesse aus databases.<db>.size; ohne sie eine Luecke
        my $d = $v[0] // return undef;
        die qq{database "$d" does not exist\n} unless ( $pg->{databases} || {} )->{$d} || $d eq 'postgres';
        my $size = ( ( $pg->{databases} || {} )->{$d} || {} )->{size};
        die "gap\n" unless defined $size;
        return _bytes($size);
    }
    die "must be superuser\n" if $name =~ /\Apg_(?:reload_conf|drop_replication_slot|terminate_backend|cancel_backend)\z/ && !_is_super( $pg, $sess->{user} );
    if ( $name eq 'pg_reload_conf' ) { _apply_config( $sess->{srv}, 0 ); return 't' }
    if ( $name eq 'pg_drop_replication_slot' ) {
        my $s = $pg->{slots}{ $v[0] // '' } or die qq{replication slot "$v[0]" does not exist\n};
        die qq{replication slot "$v[0]" is active for PID 3121\n} if $s->{active};
        delete $pg->{slots}{ $v[0] };
        return '';
    }
    if ( $name eq 'pg_terminate_backend' || $name eq 'pg_cancel_backend' ) {
        my $pid = $v[0] // 0;
        my @rows = _activity_rows($pg);
        my @keep = grep { $_->{pid} != $pid } @rows;
        return 'f' if @keep == @rows;
        if ( $name eq 'pg_terminate_backend' ) {
            # der getroffene Eintrag zerfaellt in Einzelzeilen, die uebrigen bleiben
            my @new;
            for my $a ( @{ $pg->{activity} } ) {
                my $c = $a->{count} // 1;
                if ( $pid >= $a->{pid} && $pid < $a->{pid} + $c ) {
                    push @new, map { my %x = ( %$a, pid => $a->{pid} + $_ ); delete $x{count}; \%x } grep { $a->{pid} + $_ != $pid } 0 .. $c - 1;
                }
                else { push @new, $a }
            }
            $pg->{activity} = \@new;
        }
        return 't';
    }
    die "gap\n";
}

# --- Anweisungen -------------------------------------------------------------

sub _err { my ($m) = @_; return ( "ERROR:  $m", 0 ) }

sub _statement {
    my ( $pg, $sess, $st ) = @_;
    my $super = _is_super( $pg, $sess->{user} );
    return _meta( $pg, $sess, $st ) if $st =~ /\A\\/;
    ( my $u = $st ) =~ s/\s+/ /g;

    return ( '', 1 ) if $u =~ /\A(?:BEGIN|COMMIT|ROLLBACK|END|START TRANSACTION)\b/i;
    my @set = _session_set( $pg, $sess, $u );
    return @set if @set;
    if ( $u =~ /\ASHOW (\w+)\z/i ) {
        my $k = lc $1;
        return _gap($st) if $k eq 'all';
        my $v = _setting( $pg, $sess, $k );
        return _err(qq{unrecognized configuration parameter "$k"}) unless defined $v;
        return ( _table( $sess, [$k], [ [$v] ], text => 1 ), 1 );
    }
    if ( $u =~ /\AALTER SYSTEM (SET|RESET) (\w+)(?: ?(?:=|TO) ?(?:'([^']*)'|(\S+)))?\z/i ) {
        return _err('must be superuser to execute ALTER SYSTEM command') unless $super;
        my ( $op, $k, $v ) = ( uc $1, lc $2, $3 // $4 );
        my $path = $pg->{auto_conf};
        my $dev = $sess->{srv};
        my @l = grep { !/\A\s*\Q$k\E\s*=/ } split /\n/, _file( $dev, $path ) // '';
        @l = ( '# Do not edit this file manually!', '# It will be overwritten by the ALTER SYSTEM command.' ) unless @l;
        push @l, "$k = '$v'" if $op eq 'SET';
        _set_file( $dev, $path, join( "\n", @l ) . "\n" );
        return ( 'ALTER SYSTEM', 1 );
    }
    if ( $u =~ /\ACHECKPOINT\z/i ) {
        return _err('must be superuser to do CHECKPOINT') unless $super;
        _checkpoint( $pg, $sess->{srv} );
        return ( 'CHECKPOINT', 1 );
    }
    if ( $u =~ /\A(VACUUM|ANALYZE)\b ?(.*)\z/i ) {
        my ( $what, $rest ) = ( uc $1, $2 );
        my %opt;
        $opt{ uc $_ } = 1 for $rest =~ /\A\(([^)]*)\)/ ? split( /\s*,\s*/, $1 ) : ();
        $rest =~ s/\A\([^)]*\)\s*//;
        while ( $rest =~ s/\A(FULL|FREEZE|VERBOSE|ANALYZE)\b\s*//i ) { $opt{ uc $1 } = 1 }
        $opt{ uc $_ } = 1 for map { s/\s+(?:true|on)\z//ir } keys %opt;
        my @t = length $rest ? map { _resolve( $pg, $sess, $_ ) // return _err(qq{relation "$_" does not exist}) } split /\s*,\s*/, $rest
            : grep { ( split /\./ )[0] eq $sess->{db} } sort keys %{ $pg->{tables} || {} };
        for my $k (@t) {
            my $x = $pg->{tables}{$k};
            next unless $super || ( $x->{owner} // '' ) eq $sess->{user};
            if ( $what eq 'VACUUM' ) {
                $x->{n_dead_tup} = 0 if $x->{n_dead_tup};
                $x->{last_vacuum} = '2026-10-20 12:00:00+02';
                if ( $opt{FULL} ) {
                    $x->{rewrites} = ( $x->{rewrites} // 0 ) + 1;
                    $x->{size} = $x->{size_live} if defined $x->{size_live};
                }
            }
            $x->{last_analyze} = '2026-10-20 12:00:00+02' if $what eq 'ANALYZE' || $opt{ANALYZE};
        }
        return ( $what, 1 );
    }
    if ( $u =~ /\AALTER TABLE (?:IF EXISTS )?(?:ONLY )?(\S+) (SET|RESET) ?\((.*)\)\z/i ) {
        my ( $name, $op, $list ) = ( $1, uc $2, $3 );
        my $k = _resolve( $pg, $sess, $name ) // return _err(qq{relation "$name" does not exist});
        my $x = $pg->{tables}{$k};
        return _err("must be owner of table $name") unless $super || ( $x->{owner} // '' ) eq $sess->{user};
        my @o = @{ $x->{reloptions} || [] };
        for my $item ( split /\s*,\s*/, $list ) {
            my ( $key, $val ) = $item =~ /\A\s*([\w.]+)\s*(?:=\s*'?([^']*?)'?)?\s*\z/ or return _err('syntax error');
            $key = lc $key;
            @o = grep { !/\A\Q$key\E=/ } @o;
            push @o, "$key=" . _norm_val( $val // 'true' ) =~ s/\Aon\z/true/r =~ s/\Aoff\z/false/r if $op eq 'SET';
        }
        $x->{reloptions} = \@o;
        return ( 'ALTER TABLE', 1 );
    }
    if ( $u =~ /\A(CREATE|ALTER) (ROLE|USER) (\S+)(?: (?:WITH )?(.*))?\z/i ) {
        my ( $verb, $kind, $name, $opts ) = ( uc $1, uc $2, $3, $4 // '' );
        $name =~ s/\A"|"\z//g;
        return _err('permission denied to create role') unless $super || ( _role( $pg, $sess->{user} ) || {} )->{createrole};
        my $r = $pg->{roles}{$name};
        return _err(qq{role "$name" already exists}) if $verb eq 'CREATE' && $r;
        return _err(qq{role "$name" does not exist}) if $verb eq 'ALTER' && !$r;
        $r = $pg->{roles}{$name} //= {};
        $r->{login} = JSON::MaybeXS::true() if $verb eq 'CREATE' && $kind eq 'USER';
        my $err = _role_opts( $pg, $r, $name, $opts );
        return _err($err) if $err;
        return ( "$verb ROLE", 1 );
    }
    # DROP REPLICATION SLOT ist ein Befehl des Replikationsprotokolls, kein SQL
    return _err(qq{syntax error at or near "REPLICATION"\nLINE 1: $st\n             ^}) if $u =~ /\ADROP\s+REPLICATION\b/i;
    if ( $u =~ /\ADROP (?:ROLE|USER) (IF EXISTS )?(\S+)\z/i ) {
        return _err('permission denied to drop role') unless $super;
        delete $pg->{roles}{$2} or ( $1 ? return ( 'DROP ROLE', 1 ) : return _err(qq{role "$2" does not exist}) );
        return ( 'DROP ROLE', 1 );
    }
    return _grant( $pg, $sess, $u ) if $u =~ /\A(?:GRANT|REVOKE) /i;
    return _default_privs( $pg, $sess, $u ) if $u =~ /\AALTER DEFAULT PRIVILEGES /i;
    if ( $u =~ /\A(DROP TABLE|TRUNCATE(?: TABLE)?|DELETE FROM) (?:IF EXISTS )?(\S+)/i ) {
        my ( $what, $name ) = ( uc $1, $2 );
        my $k = _resolve( $pg, $sess, $name ) // return _err(qq{relation "$name" does not exist});
        my $x = $pg->{tables}{$k};
        # DROP nur Eigentuemer (auch ueber Mitgliedschaft); DELETE/TRUNCATE auch mit dem Recht
        my $own  = $super || grep { $_ eq ( $x->{owner} // '' ) } $sess->{user}, _memberships( $pg, $sess->{user} );
        my $need = $what eq 'DROP TABLE' ? undef : $what =~ /\ATRUNCATE/ ? 'TRUNCATE' : 'DELETE';
        return _err("permission denied for table $name") unless $own || defined $need && _has_priv( $pg, $sess->{user}, "table:$k", $need );
        if ( $what eq 'DROP TABLE' ) { delete $pg->{tables}{$k}; return ( 'DROP TABLE', 1 ) }
        my $n = $x->{n_live_tup} // 0;
        $x->{n_live_tup} = 0;
        return ( $what =~ /\ATRUNCATE/ ? 'TRUNCATE TABLE' : "DELETE $n", 1 );
    }
    if ( $u =~ /\ACREATE (UNIQUE )?INDEX (CONCURRENTLY )?(?:IF NOT EXISTS )?(?:(\w+) )?ON (?:ONLY )?(\S+?) ?(?:USING (\w+) ?)?\(([^()]+)\)\s*\z/i ) {
        my ( $uniq, $name, $table, $method, $cols ) = ( $1, $3, $4, lc( $5 // 'btree' ), $6 );
        my $k = _resolve( $pg, $sess, $table ) // return _err(qq{relation "$table" does not exist});
        my $x = $pg->{tables}{$k};
        return _err("must be owner of table $table") unless $super || ( $x->{owner} // '' ) eq $sess->{user};
        my @c = map { s/\A\s+|\s+\z//gr =~ s/"//gr } split /,/, lc $cols;
        my ( undef, undef, $t ) = split /\./, $k;
        $name //= join( '_', $t, @c, $uniq ? 'key' : 'idx' ) =~ s/\W+/_/gr;
        return _err(qq{relation "$name" already exists}) if grep { $_->{name} eq $name } @{ $x->{indexes} || [] };
        push @{ $x->{indexes} }, { name => lc $name, columns => \@c, method => $method, ( $uniq ? ( unique => JSON::MaybeXS::true() ) : () ) };
        return ( 'CREATE INDEX', 1 );
    }
    if ( $u =~ /\ADROP INDEX (?:CONCURRENTLY )?(IF EXISTS )?(\S+?)\s*\z/i ) {
        my ( $ifex, $name ) = ( $1, lc $2 );
        $name =~ s/\A.*\.//;
        for my $x ( values %{ $pg->{tables} || {} } ) {
            my @keep = grep { $_->{name} ne $name } @{ $x->{indexes} || [] };
            next if @keep == @{ $x->{indexes} || [] };
            return _err("must be owner of index $name") unless $super;
            $x->{indexes} = \@keep;
            return ( 'DROP INDEX', 1 );
        }
        return $ifex ? ( 'DROP INDEX', 1 ) : _err(qq{index "$name" does not exist});
    }
    if ( $u =~ /\ADROP (DATABASE|SCHEMA) (?:IF EXISTS )?(\S+)/i ) {
        return _err('must be owner') unless $super;
        my ( $kind, $name ) = ( uc $1, $2 );
        if ( $kind eq 'DATABASE' ) {
            delete $pg->{databases}{$name} or return _err(qq{database "$name" does not exist});
            delete $pg->{tables}{$_} for grep {/\A\Q$name\E\./} keys %{ $pg->{tables} || {} };
        }
        else {
            delete $pg->{schemas}{"$sess->{db}.$name"} or return _err(qq{schema "$name" does not exist});
        }
        return ( "DROP $kind", 1 );
    }
    if ( $u =~ /\ASELECT\b/i ) {
        my $r = eval { _select( $pg, $sess, $st ) };
        if ( my $e = $@ ) {
            return ( _errtext( $sess, $st, $e ), 0 ) if ref $e eq q{HASH};
            return _gap($st) if $e eq "gap\n";
            $e =~ s/\s+\z//;
            return $e eq 'syntax' ? _gap($st) : _err($e);
        }
        return ( $r, 1 );
    }
    return _gap($st);
}

# --- Sitzung: SET ROLE, SET SESSION AUTHORIZATION, SET/RESET param --------------------
#
# gilt bis zum Ende des psql-Aufrufs; current_user und die Rechtepruefung folgen der Rolle

# Wert einer Einstellung fuer SHOW/current_setting: die der Sitzung, sonst die laufende
sub _setting {
    my ( $pg, $sess, $k ) = @_;
    return $sess->{user} eq ( $sess->{session_user} // $sess->{user} ) ? 'none' : $sess->{user} if $k eq 'role';
    return $sess->{session_user} // $sess->{user} if $k eq 'session_authorization';
    return _is_super( $pg, $sess->{user} ) ? 'on' : 'off' if $k eq 'is_superuser';
    return _guc_show( $k, $sess->{set}{$k} ) if exists( ( $sess->{set} || {} )->{$k} );
    return $pg->{settings}{$k} if exists( ( $pg->{settings} || {} )->{$k} );
    return $GUC{$k} ? _guc_show( $k, $GUC{$k}{boot} ) : undef;    # nicht gesetzt: der eingebaute Standard
}

# Zahl in der Grundeinheit -> Text wie SHOW: groesste Einheit, die glatt aufgeht
sub _guc_show {
    my ( $k, $n ) = @_;
    my $u = ( $GUC{$k} || {} )->{unit} // '';
    return $n unless length $u && $n =~ /\A\d+\z/ && $n > 0;
    my @units = $u eq 'kB' ? ( [ TB => 1024**3 ], [ GB => 1024**2 ], [ MB => 1024 ], [ kB => 1 ] )
        : $u eq 'ms' ? ( [ d => 86400000 ], [ h => 3600000 ], [ min => 60000 ], [ s => 1000 ], [ ms => 1 ] )
        : $u eq 's'  ? ( [ d => 86400 ], [ h => 3600 ], [ min => 60 ], [ s => 1 ] )
        : $u eq 'min' ? ( [ d => 1440 ], [ h => 60 ], [ min => 1 ] ) : return $n;
    for my $x (@units) { return ( $n / $x->[1] ) . $x->[0] if $n % $x->[1] == 0 }
    return $n;
}

our %SESSION_ENUM = ( synchronous_commit => [qw( on off local remote_write remote_apply )], password_encryption => [qw( md5 scram-sha-256 )] );

# ( ausgabe, ok ) fuer SET/RESET der Sitzung, sonst ()
sub _session_set {
    my ( $pg, $sess, $u ) = @_;
    my $name = qr/(?:"[^"]+"|'[^']+'|[\w.-]+)/;
    my $bare = sub { my ($x) = @_; $x =~ s/\A["']|["']\z//g; return $x };
    my $sessu = $sess->{session_user} // $sess->{user};
    if ( $u =~ /\A(?:SET (?:SESSION )?ROLE (?:TO |= )?($name)|RESET ROLE)\z/i ) {
        my $r = defined $1 ? $bare->($1) : undef;
        my $tag = defined $r ? 'SET' : 'RESET';
        if ( !defined $r || ( uc $r eq 'NONE' && $1 !~ /\A["']/ ) ) { $sess->{user} = $sessu; return ( $tag, 1 ) }
        return _err(qq{role "$r" does not exist}) unless _role( $pg, $r );
        return _err(qq{permission denied to set role "$r"})
            unless _is_super( $pg, $sessu ) || grep { $_ eq $r } _memberships( $pg, $sessu );
        $sess->{user} = $r;
        return ( $tag, 1 );
    }
    if ( $u =~ /\A(?:SET (?:SESSION )?SESSION AUTHORIZATION (?:($name)|DEFAULT)|RESET SESSION AUTHORIZATION)\z/i ) {
        my $r = defined $1 ? $bare->($1) : $sess->{auth} // $sess->{user};
        my $tag = $u =~ /\ARESET/i ? 'RESET' : 'SET';
        return _err(qq{role "$r" does not exist}) unless _role( $pg, $r );
        return _err(q{permission denied to set session authorization})
            unless $r eq ( $sess->{auth} // $sess->{user} ) || _is_super( $pg, $sess->{auth} // $sess->{user} );
        @{$sess}{qw( session_user user )} = ( $r, $r );
        return ( $tag, 1 );
    }
    return _gap($u) if $u =~ /\ASET LOCAL /i;    # Transaktionen sind nicht nachgebildet
    return _gap($u) if $u =~ /\ASET (?:SESSION )?(?:TIME ZONE|NAMES|TRANSACTION|SESSION CHARACTERISTICS|CONSTRAINTS|XML OPTION)\b/i;
    my ( $k, $v );
    if ( $u =~ /\ASET (?:SESSION )?([\w.]+) ?(?:=|TO) ?(?:'([^']*)'|([\w.+-]+))\z/i ) { ( $k, $v ) = ( lc $1, $2 // $3 ) }
    elsif ( $u =~ /\ARESET ([\w.]+)\z/i ) { ( $k, $v ) = ( lc $1, undef ) }
    elsif ( $u =~ /\ASET\b|\ARESET\b/i ) { return _gap($u) }
    else { return () }
    if ( $k eq 'all' && $u =~ /\ARESET/i ) { delete $sess->{set}; return ( 'RESET', 1 ) }
    return _gap($u) if $k =~ /\./;    # Platzhalter fuer Erweiterungen
    return _err(qq{unrecognized configuration parameter "$k"}) unless $GUC{$k} || exists( ( $pg->{settings} || {} )->{$k} );
    my $ctx = $CONTEXT{$k} // return _gap($u);
    return _err(qq{parameter "$k" cannot be changed without restarting the server}) if $ctx eq 'postmaster';
    return _err(qq{parameter "$k" cannot be changed now}) if $ctx eq 'sighup';
    return _err(qq{permission denied to set parameter "$k"}) if $ctx eq 'superuser' && !_is_super( $pg, $sess->{user} );
    my $tag = $u =~ /\ARESET/i ? 'RESET' : 'SET';
    if ( !defined $v || ( !defined $2 && lc $v eq 'default' ) ) { delete $sess->{set}{$k}; return ( $tag, 1 ) }
    my $g = $GUC{$k} || return _gap($u);
    my $t = $g->{vartype} // '';
    if ( $t eq 'integer' ) {
        my $n = $v =~ /\A-?\d+\z/ ? $v : length( $g->{unit} // '' ) ? _guc_base( $k, $v ) : undef;
        return _err(qq{invalid value for parameter "$k": "$v"}) unless defined $n && $n =~ /\A-?\d+\z/;
        $sess->{set}{$k} = 0 + $n;
    }
    elsif ( $t eq 'bool' ) {
        my $b = _norm_val($v);
        return _gap($u) unless $b eq 'on' || $b eq 'off';
        $sess->{set}{$k} = $b;
    }
    elsif ( $t eq 'enum' ) {
        my $e = lc $v;
        my $ok = $SESSION_ENUM{$k} or return _gap($u);
        $e = 'on' if $k eq 'synchronous_commit' && _norm_val($e) eq 'on';
        $e = 'off' if $k eq 'synchronous_commit' && _norm_val($e) eq 'off';
        return _gap($u) unless grep { $_ eq $e } @$ok;
        $sess->{set}{$k} = $e;
    }
    else { return _gap($u) }
    return ( $tag, 1 );
}

sub _gap { my ($st) = @_; push @GAPS, "psql: $st"; return ( '', 0 ) }

sub _checkpoint {
    my ( $pg, $dev ) = @_;
    # max_slot_wal_keep_size: ein Slot, der mehr zurueckhaelt, wird ungueltig
    my $lim = ( $pg->{settings} || {} )->{max_slot_wal_keep_size} // -1;
    if ( "$lim" ne '-1' ) {
        my $b = _bytes( $lim =~ s/B\z//ir =~ s/\A(\d+)\z/${1}M/r );
        for my $s ( values %{ $pg->{slots} || {} } ) {
            next if $s->{invalidated} || _bytes( $s->{retained} ) <= $b;
            $s->{invalidated} = JSON::MaybeXS::true();
            $s->{retained}    = '0';
            $s->{active}      = JSON::MaybeXS::false() if $s->{active};
        }
    }
    my $path = $pg->{wal} or return;
    my $f = $dev->{files}{$path};
    return unless ref $f eq 'HASH';
    my $need = _wal_needed($pg);
    $f->{size} = _pretty_size($need) if _bytes( $f->{size} ) > $need;
    return;
}

sub _pretty_size {
    my ($b) = @_;
    for my $u ( [ G => 1024**3 ], [ M => 1024**2 ], [ K => 1024 ] ) { return ( $b / $u->[1] ) . $u->[0] if $b % $u->[1] == 0 }
    return $b;
}

sub _resolve {
    my ( $pg, $sess, $name ) = @_;
    $name =~ s/"//g;
    $name = lc $name;
    my @p = split /\./, $name;
    my @hit = @p == 2 ? grep { $_ eq "$sess->{db}.$name" } keys %{ $pg->{tables} || {} }
        : grep { /\A\Q$sess->{db}\E\.[^.]+\.\Q$name\E\z/ } keys %{ $pg->{tables} || {} };
    @hit = grep {/\.public\./} @hit if @hit > 1;
    return @hit == 1 ? $hit[0] : undef;
}

sub _role_opts {
    my ( $pg, $r, $name, $opts ) = @_;
    my @w = $opts =~ /('(?:[^']|'')*'|\S+)/g;
    while (@w) {
        my $o = uc shift @w;
        # Attribute stehen nur, wenn sie gesetzt sind (wie rolsuper = true)
        if    ( $o =~ /\A(NO)?(SUPERUSER|LOGIN|CREATEDB|CREATEROLE|REPLICATION|BYPASSRLS)\z/ ) {
            my $k = lc $2;
            if ($1) { delete $r->{$k} } else { $r->{$k} = JSON::MaybeXS::true() }
        }
        elsif ( $o eq 'INHERIT' )   { delete $r->{noinherit} }
        elsif ( $o eq 'NOINHERIT' ) { $r->{noinherit} = JSON::MaybeXS::true() }
        elsif ( $o eq 'PASSWORD' ) {
            my $p = shift @w;
            if ( uc( $p // '' ) eq 'NULL' ) { delete $r->{password} } else { $r->{password} = JSON::MaybeXS::true() }
        }
        elsif ( $o eq 'ENCRYPTED' ) { next }
        elsif ( $o eq 'CONNECTION' ) { shift @w; $r->{connection_limit} = 0 + ( shift(@w) // -1 ) }
        elsif ( $o eq 'IN' ) {
            shift @w;
            for my $g ( split /,/, join '', @w ) { push @{ $pg->{members}{$g} }, $name }
            @w = ();
        }
        elsif ( $o eq 'VALID' ) { shift @w; shift @w }
        else { return qq{syntax error at or near "$o"} }
    }
    return undef;
}

my %ALL_PRIVS = ( table => [qw( SELECT INSERT UPDATE DELETE TRUNCATE REFERENCES TRIGGER )], schema => [qw( USAGE CREATE )],
    database => [qw( CONNECT CREATE TEMPORARY )] );

sub _privs {
    my ( $list, $kind ) = @_;
    my @p = map { s/\A\s+|\s+\z//gr } split /,/, uc $list;
    return [ @{ $ALL_PRIVS{$kind} } ] if grep { $_ eq 'ALL' || $_ eq 'ALL PRIVILEGES' } @p;
    @p = map { $_ eq 'TEMP' ? 'TEMPORARY' : $_ } @p;
    for my $x (@p) { die qq{invalid privilege type $x for } . lc($kind) . "\n" unless grep { $_ eq $x } @{ $ALL_PRIVS{$kind} } }
    return \@p;
}

sub _grant {
    my ( $pg, $sess, $u ) = @_;
    my $super = _is_super( $pg, $sess->{user} );
    my ( $verb, $privs, $on, $to ) = $u =~ /\A(GRANT|REVOKE) (.+?) ON (.+?) (?:TO|FROM) (.+?)(?: WITH GRANT OPTION)?(?: CASCADE| RESTRICT)?\z/i;
    if ( !$verb ) {    # GRANT rolle TO rolle
        my ( $v, $roles, $who ) = $u =~ /\A(GRANT|REVOKE) (\S+(?:\s*,\s*\S+)*) (?:TO|FROM) (.+)\z/i or return _gap($u);
        for my $g ( split /\s*,\s*/, $roles ) {
            return _err(qq{role "$g" does not exist}) unless $pg->{roles}{$g};
            for my $w ( split /\s*,\s*/, $who ) {
                return _err(qq{role "$w" does not exist}) unless $pg->{roles}{$w};
                my $m = $pg->{members}{$g} //= [];
                @$m = grep { $_ ne $w } @$m;
                push @$m, $w if uc $v eq 'GRANT';
            }
        }
        return ( uc($v) eq 'GRANT' ? 'GRANT ROLE' : 'REVOKE ROLE', 1 );
    }
    $verb = uc $verb;
    my @grantees = map { s/\A"|"\z//gr } split /\s*,\s*/, $to;
    for my $g (@grantees) { return _err(qq{role "$g" does not exist}) unless uc $g eq 'PUBLIC' || $pg->{roles}{$g} }
    @grantees = map { uc $_ eq 'PUBLIC' ? 'PUBLIC' : $_ } @grantees;
    my ( $kind, @objs );
    if ( $on =~ /\AALL TABLES IN SCHEMA (.+)\z/i ) {
        $kind = 'table';
        for my $s ( split /\s*,\s*/, lc $1 ) {
            return _err(qq{schema "$s" does not exist}) unless $pg->{schemas}{"$sess->{db}.$s"};
            push @objs, map {"table:$_"} sort grep {/\A\Q$sess->{db}.$s.\E[^.]+\z/} keys %{ $pg->{tables} || {} };
        }
    }
    elsif ( $on =~ /\ASCHEMA (.+)\z/i ) {
        $kind = 'schema';
        for my $s ( split /\s*,\s*/, lc $1 ) {
            return _err(qq{schema "$s" does not exist}) unless $pg->{schemas}{"$sess->{db}.$s"};
            push @objs, "schema:$sess->{db}.$s";
        }
    }
    elsif ( $on =~ /\ADATABASE (.+)\z/i ) {
        $kind = 'database';
        for my $d ( split /\s*,\s*/, $1 ) {
            return _err(qq{database "$d" does not exist}) unless $pg->{databases}{$d};
            push @objs, "database:$d";
        }
    }
    elsif ( $on =~ /\A(?:TABLE )?(.+)\z/i && $on !~ /\A(?:SEQUENCE|FUNCTION|ALL SEQUENCES|ALL FUNCTIONS|LARGE OBJECT|TABLESPACE|FOREIGN|TYPE|DOMAIN|LANGUAGE)/i ) {
        $kind = 'table';
        for my $t ( split /\s*,\s*/, $1 ) {
            my $k = _resolve( $pg, $sess, $t ) // return _err(qq{relation "$t" does not exist});
            push @objs, "table:$k";
        }
    }
    else { return _gap($u) }
    my $p = eval { _privs( $privs, $kind ) } or return _err( $@ =~ s/\s+\z//r );
    for my $o (@objs) {
        my $owner = $o =~ /\Atable:(.+)\z/ ? $pg->{tables}{$1}{owner} : $o =~ /\Aschema:(.+)\z/ ? $pg->{schemas}{$1}{owner} : $pg->{databases}{ $o =~ s/\Adatabase://r }{owner};
        return _err( 'permission denied for ' . ( split /:/, $o )[0] ) unless $super || grep { $_ eq ( $owner // '' ) } _memberships( $pg, $sess->{user} );
        for my $g (@grantees) {
            my $cur = $pg->{grants}{$o}{$g} //= [];
            my %h = map { $_ => 1 } @$cur;
            if ( $verb eq 'GRANT' ) { $h{$_} = 1 for @$p } else { delete $h{$_} for @$p }
            if (%h) { @$cur = sort keys %h }
            else {
                delete $pg->{grants}{$o}{$g};
                delete $pg->{grants}{$o} unless %{ $pg->{grants}{$o} };
            }
        }
    }
    return ( $verb, 1 );
}

sub _default_privs {
    my ( $pg, $sess, $u ) = @_;
    my ( $for, $schema, $verb, $privs, $on, $who ) = $u =~ /\AALTER DEFAULT PRIVILEGES(?: FOR (?:ROLE|USER) (\S+))?(?: IN SCHEMA (\S+))? (GRANT|REVOKE) (.+?) ON (TABLES|SEQUENCES|FUNCTIONS|ROUTINES|TYPES|SCHEMAS) (?:TO|FROM) (.+?)(?: WITH GRANT OPTION)?\z/i
        or return _err('syntax error');
    return _gap($u) unless uc $on eq 'TABLES';
    $for //= $sess->{user};
    return _err(qq{role "$for" does not exist}) unless $pg->{roles}{$for};
    return _err('permission denied to change default privileges') unless _is_super( $pg, $sess->{user} ) || grep { $_ eq $for } _memberships( $pg, $sess->{user} );
    $schema = lc $schema if defined $schema;
    return _err(qq{schema "$schema" does not exist}) if defined $schema && !$pg->{schemas}{"$sess->{db}.$schema"};
    my $p = eval { _privs( $privs, 'table' ) } or return _err( $@ =~ s/\s+\z//r );
    my $acl = $pg->{default_acl} //= [];
    for my $g ( split /\s*,\s*/, $who ) {
        return _err(qq{role "$g" does not exist}) unless $pg->{roles}{$g} || uc $g eq 'PUBLIC';
        my ($e) = grep { $_->{role} eq $for && ( $_->{schema} // '' ) eq ( $schema // '' ) && $_->{db} eq $sess->{db} && $_->{grantee} eq $g } @$acl;
        if ( !$e ) { $e = { role => $for, db => $sess->{db}, ( defined $schema ? ( schema => $schema ) : () ), on => 'tables', grantee => $g, privs => [] }; push @$acl, $e }
        my %h = map { $_ => 1 } @{ $e->{privs} };
        if ( uc $verb eq 'GRANT' ) { $h{$_} = 1 for @$p } else { delete $h{$_} for @$p }
        $e->{privs} = [ sort keys %h ];
        @$acl = grep { @{ $_->{privs} } } @$acl;
    }
    return ( 'ALTER DEFAULT PRIVILEGES', 1 );
}

# Fehler mit Position wie libpq (reportErrorPosition): Zeile, hoechstens 60 Zeichen,
# links oder rechts mit "..." gekuerzt, darunter der Zeiger
sub _errpos {
    my ( $q, $loc ) = @_;
    $q =~ tr/\t\r/  /;
    return () if $loc < 0 || $loc > length $q;
    my ( $line, $ibeg ) = ( 1, 0 );
    while ( ( my $nl = index( $q, "\n", $ibeg ) ) >= 0 ) { last if $nl >= $loc; $line++; $ibeg = $nl + 1 }
    my $iend = index( $q, "\n", $ibeg );
    $iend = length $q if $iend < 0;
    my ( $bt, $ec ) = ( 0, 0 );
    if ( $iend - $ibeg > 60 ) {
        if ( $ibeg + 60 >= $loc + 10 ) { ( $iend, $ec ) = ( $ibeg + 60, 1 ) }
        else {
            ( $iend, $ec ) = ( $loc + 10, 1 ) if $loc + 10 < $iend;
            ( $ibeg, $bt ) = ( $iend - 60, 1 ) if $iend - $ibeg > 60;
        }
    }
    my $pre = "LINE $line: " . ( $bt ? '...' : '' );
    return ( $pre . substr( $q, $ibeg, $iend - $ibeg ) . ( $ec ? '...' : '' ), ( ' ' x ( length($pre) + $loc - $ibeg ) ) . '^' );
}

sub _errtext {
    my ( $sess, $st, $e ) = @_;
    my @l = ("ERROR:  $e->{msg}");
    if ( defined $e->{pos} ) {
        my ( $q, $off ) = defined $sess->{query} ? ( $sess->{query}, $sess->{qoff} // 0 ) : ( $st, 0 );
        push @l, _errpos( $q, $off + $e->{pos} );
    }
    push @l, "DETAIL:  $e->{detail}" if defined $e->{detail};
    push @l, "HINT:  $e->{hint}"     if defined $e->{hint};
    return join "\n", @l;
}

# --- SELECT --------------------------------------------------------------------

our %CLAUSE = map { $_ => 1 } qw( from where group having order limit offset );
our %NOALIAS = map { $_ => 1 } qw( from where group having order limit offset join inner left right full cross natural on using
    union intersect except window fetch for into as lateral );

sub _cut {
    my ( $t, $i, $j ) = @_;
    return [ @{$t}[ $i .. $j - 1 ] ];
}

# Ausdruck, der die Tokens ganz verbrauchen muss
sub _expr_all { my ($t) = @_; my $e = _parse_expr($t); die "syntax\n" if @$t; return $e }

sub _p_list {
    my ($t) = @_;
    my @l;
    while (1) {
        push @l, _parse_expr($t);
        last unless _isop( $t, ',' );
        shift @$t;
    }
    die "syntax\n" if @$t;
    return \@l;
}

# ORDER BY: Ausdruck [ASC|DESC] [NULLS FIRST|LAST]
sub _p_order {
    my ($t) = @_;
    my @o;
    while (1) {
        my $e = _parse_expr($t);
        my $desc = 0;
        if ( _is( $t, qw( asc desc ) ) ) { $desc = ( shift @$t )->[1] eq 'desc' ? 1 : 0 }
        die "gap\n" if _is( $t, qw( nulls using ) );
        push @o, [ $e, $desc ];
        last unless _isop( $t, ',' );
        shift @$t;
    }
    die "syntax\n" if @$t;
    return \@o;
}

sub _p_source {
    my ($t) = @_;
    my $x = shift(@$t) // die "syntax\n";
    die "gap\n" if $x->[0] eq 'op' && $x->[1] eq '(';    # Unterabfrage in FROM
    die "syntax\n" unless $x->[0] eq 'id';
    die "gap\n" if !$x->[3] && $x->[1] =~ /\A(?:lateral|only|rows)\z/;
    my ( $name, $pos ) = ( $x->[1], $x->[2] );
    my $orig = $x->[3] ? qq{"$x->[1]"} : $x->[1];
    while ( _isop( $t, '.' ) ) {
        shift @$t;
        my $y = shift(@$t) // die "syntax\n";
        die "syntax\n" unless $y->[0] eq 'id';
        $name .= ".$y->[1]";
        $orig .= ".$y->[1]";
    }
    my $args;
    if ( _isop( $t, '(' ) ) {
        shift @$t;
        $args = [];
        while ( !_isop( $t, ')' ) ) {
            push @$args, _parse_expr($t);
            last unless _isop( $t, ',' );
            shift @$t;
        }
        _need( $t, ')' );
        die "gap\n" if _is( $t, qw( with ) );    # WITH ORDINALITY
    }
    my $alias;
    if ( _is( $t, 'as' ) ) { shift @$t; my $a = shift(@$t) // die "syntax\n"; die "syntax\n" unless $a->[0] eq 'id'; $alias = $a->[1] }
    elsif ( @$t && $t->[0][0] eq 'id' && ( $t->[0][3] || !$NOALIAS{ $t->[0][1] } ) ) { $alias = ( shift @$t )->[1] }
    die "gap\n" if defined $alias && _isop( $t, '(' );    # Spaltenaliase
    my $short = $name =~ s/\A.*\.//r;
    return { name => $name, orig => $orig, pos => $pos, args => $args, alias => $alias // $short };
}

# Zeilen und Spalten einer Quelle; undef fuer eine Tabelle der Datenbank
sub _source_rows {
    my ( $pg, $sess, $s, $st ) = @_;
    my $super = _is_super( $pg, $sess->{user} );
    ( my $n = $s->{name} ) =~ s/\Apg_catalog\.//;
    if ( $s->{args} ) {
        if ( $n eq 'pg_sleep' ) {    # FROM pg_sleep(x): eine Zeile, die Anweisung dauert x s
            my $a = $s->{args};
            die "gap\n" unless @$a == 1 && $a->[0][0] eq 'lit' && defined $a->[0][2] && $a->[0][2] =~ /\A\d+(?:\.\d+)?\z/;
            _slept( $pg, $sess, $a->[0][2], $st );
            return ( [ { pg_sleep => '' } ], { pg_sleep => 'void' }, 'sleep' );
        }
        if ( $n eq 'pg_ls_waldir' ) {
            die "gap\n" if @{ $s->{args} };
            die "permission denied for function pg_ls_waldir\n"
                unless $super || grep { $_ eq 'pg_monitor' } _memberships( $pg, $sess->{user} );
            # je 16 MB ein Segment; Namen und Zeiten der Segmente sind nicht nachgebildet
            my $f = ( ( $sess->{srv} || {} )->{files} || {} )->{ $pg->{wal} // '' };
            my $b = ref $f eq 'HASH' ? _bytes( $f->{size} ) : 0;
            die "gap\n" unless $b && $b % 16777216 == 0;
            return ( [ map { { size => 16777216 } } 1 .. $b / 16777216 ], $COLS{pg_ls_waldir} );
        }
        die "gap\n";
    }
    my $v = lc $n;
    my $rows = _view( $pg, $sess, $v );
    if ($rows) {
        die "permission denied for view $v\n" if $v eq 'pg_hba_file_rules' && !$super;
        my %c = ( ( map { $_ => undef } grep { !/\A_/ } map { keys %$_ } @$rows ), %{ $COLS{$v} || {} } );
        return ( $rows, \%c );
    }
    # echter Katalog ohne Nachbildung (nicht: Sichten von Erweiterungen, die hier nicht installiert sind)
    die "gap\n" if $v =~ /\A(?:pg_[a-z_]+|information_schema\.[a-z_]+)\z/ && $v !~ /\Apg_(?:stat_statements|buffercache|stat_kcache|qualstats)/;
    return;
}

sub _select {
    my ( $pg, $sess, $st ) = @_;
    my $t = _tokens($st);
    pop @$t while @$t && _isop( [ $t->[-1] ], ';' );
    die "syntax\n" unless _is( $t, 'select' );
    shift @$t;
    my $distinct = 0;
    if ( _is( $t, 'distinct' ) ) { shift @$t; $distinct = 1; die "gap\n" if _is( $t, 'on' ) }
    elsif ( _is( $t, 'all' ) ) { shift @$t }

    # Klauseln auf oberster Ebene (nicht in extract(… FROM …))
    my ( %cl, @seen );
    my ( $cur, $start, $d ) = ( 'list', 0, 0 );
    for my $i ( 0 .. $#$t ) {
        my $x = $t->[$i];
        if ( $x->[0] eq 'op' ) { $d++ if $x->[1] eq '(' || $x->[1] eq '['; $d-- if $x->[1] eq ')' || $x->[1] eq ']'; next }
        next if $d || $x->[0] ne 'id' || $x->[3];
        die "gap\n" if $x->[1] =~ /\A(?:union|intersect|except|window|fetch|for|into)\z/;
        next unless $CLAUSE{ $x->[1] };
        next if ( $x->[1] eq 'group' || $x->[1] eq 'order' ) && !( $i < $#$t && $t->[ $i + 1 ][0] eq 'id' && $t->[ $i + 1 ][1] eq 'by' );
        $cl{$cur} = _cut( $t, $start, $i );
        push @seen, $cur;
        ( $cur, $start ) = ( $x->[1], $i + ( $x->[1] eq 'group' || $x->[1] eq 'order' ? 2 : 1 ) );
        die "syntax\n" if exists $cl{$cur};
    }
    $cl{$cur} = _cut( $t, $start, scalar @$t );
    push @seen, $cur;
    my %rank = ( list => 0, from => 1, where => 2, group => 3, having => 4, order => 5, limit => 6, offset => 6 );
    for my $i ( 1 .. $#seen ) { die "syntax\n" if $rank{ $seen[$i] } < $rank{ $seen[ $i - 1 ] } }
    die "syntax\n" if grep { !@{ $cl{$_} } } keys %cl;

    # Auswahlliste
    my @items;
    {
        my $l = $cl{list};
        while (1) {
            my $e = _parse_expr($l);
            my $alias;
            if    ( _is( $l, 'as' ) ) { shift @$l; my $a = shift(@$l) // die "syntax\n"; die "syntax\n" unless $a->[0] eq 'id'; $alias = $a->[1] }
            elsif ( @$l && $l->[0][0] eq 'id' ) { $alias = ( shift @$l )->[1] }
            push @items, [ $e, $alias ];
            last unless @$l;
            die "syntax\n" unless _isop( $l, ',' );
            shift @$l;
        }
    }

    # FROM: eine Quelle, [INNER|LEFT [OUTER]] JOIN … ON …
    my ( @src, @joins );
    if ( my $f = $cl{from} ) {
        push @src, _p_source($f);
        while (@$f) {
            my $left = 0;
            if    ( _is( $f, 'inner' ) ) { shift @$f }
            elsif ( _is( $f, 'left' ) )  { shift @$f; $left = 1; shift @$f if _is( $f, 'outer' ) }
            die "gap\n" unless _is( $f, 'join' );    # Komma, CROSS, RIGHT, FULL, NATURAL
            shift @$f;
            push @src, _p_source($f);
            die "gap\n" unless _is( $f, 'on' );       # USING
            shift @$f;
            my @on;
            my $dd = 0;
            while (@$f) {
                my $x = $f->[0];
                if ( $x->[0] eq 'op' ) { $dd++ if $x->[1] eq '('; $dd-- if $x->[1] eq ')' }
                last if !$dd && $x->[0] eq 'id' && !$x->[3] && $x->[1] =~ /\A(?:join|inner|left|right|full|cross|natural)\z/;
                push @on, shift @$f;
            }
            push @joins, { left => $left, on => _expr_all( \@on ) };
        }
    }
    my $env = { pg => $pg, sess => $sess, stmt => $st, src => \@src, ty => {}, res => {}, cmpt => {} };
    local $sess->{_nsrc} = scalar @src;    # pg_locks: mehrere Quellen sperren mehr als pg_locks
    my $sleep;
    for my $s (@src) {
        my ( $rows, $cols, $kind ) = _source_rows( $pg, $sess, $s, $st );
        if ( !$rows ) {    # Tabelle der Datenbank: nur count(*)
            my $k = _resolve( $pg, $sess, $s->{name} ) // die qq{relation "$s->{orig}" does not exist\n};
            my ( undef, $sch, $tab ) = split /\./, $k, 3;
            die "permission denied for schema $sch\n" unless _has_priv( $pg, $sess->{user}, "schema:" . join( '.', ( split /\./, $k )[ 0, 1 ] ), 'USAGE' );
            die "permission denied for table $tab\n" unless _has_priv( $pg, $sess->{user}, "table:$k", 'SELECT' );
            my $e = $items[0][0];
            die "gap\n" unless @src == 1 && @items == 1 && $e->[0] eq 'fn' && $e->[2] eq 'count' && $e->[4]{star} && keys(%cl) == 2;
            return _table( $sess, [ $items[0][1] // 'count' ], [ [ $pg->{tables}{$k}{n_live_tup} // 0 ] ], types => ['bigint'] );
        }
        @{$s}{qw( rows cols )} = ( $rows, $cols );
        $sleep = 1 if ( $kind // '' ) eq 'sleep';
    }
    die "gap\n" if $sleep && ( @src > 1 || grep { $_ ne 'list' && $_ ne 'from' } keys %cl );

    # SELECT *: die Spalten der Quelle
    if ( grep { $_->[0][0] eq 'star' } @items ) {
        die "gap\n" unless @items == 1 && @src == 1;
        my $s = $src[0];
        my ($v) = lc( $s->{name} =~ s/\Apg_catalog\.//r );
        # Spalten in der Reihenfolge des Katalogs; eine davon ohne Nachbildung ist beim Auswerten eine Luecke
        my $co = $COL_ORDER{ $s->{args} ? 'pg_ls_waldir' : $v };
        my @c = $co ? @$co : grep { !/\A_/ } sort keys %{ $s->{rows}[0] // {} };
        my $p = $items[0][0][1];
        @items = map { [ [ col => $p, $_, undef ], undef ] } @c;
    }

    # Analyse: ON, Auswahlliste, WHERE, HAVING, ORDER BY, GROUP BY — Fehler in dieser Reihenfolge
    my $cx  = { env => $env };
    my $cxa = { env => $env, agg => 1 };
    _an( $_->{on}, $cx ) for @joins;
    _an( $_->[0], $cxa ) for @items;
    my $where = $cl{where} ? _expr_all( $cl{where} ) : undef;
    _an( $where, $cx ) if $where;
    my $having = $cl{having} ? _expr_all( $cl{having} ) : undef;
    if ($having) { _an( $having, $cxa ); $env->{has_agg} = 1 }
    my @hdr = map { $_->[1] // _hdr( $_->[0] ) // '?column?' } @items;
    my $outix = sub {    # ORDER BY / GROUP BY: Ordnungszahl oder Name einer Ausgabespalte
        my ( $e, $what ) = @_;
        if ( $e->[0] eq 'lit' && $e->[4] ) {
            die "gap\n" unless $e->[2] =~ /\A\d+\z/ && $e->[2] >= 1 && $e->[2] <= @items;
            return $e->[2] - 1;
        }
        return undef unless $e->[0] eq 'col' && !defined $e->[3];
        my @hit = grep { ( $items[$_][1] // _hdr( $items[$_][0] ) // '' ) eq $e->[2] } 0 .. $#items;
        return undef unless @hit;
        die "gap\n" if @hit > 1;
        # GROUP BY nimmt eine Spalte der Quelle vor dem Ausgabenamen
        return undef if $what eq 'group' && grep { exists $_->{cols}{ $e->[2] } } @src;
        return $hit[0];
    };
    my @order;
    for my $o ( @{ $cl{order} ? _p_order( $cl{order} ) : [] } ) {
        my $i = $outix->( $o->[0], 'order' );
        if ( defined $i ) { push @order, [ undef, $o->[1], $i ] }
        else { _an( $o->[0], $cxa ); push @order, [ $o->[0], $o->[1], undef ] }
    }
    my @group;
    for my $g ( @{ $cl{group} ? _p_list( $cl{group} ) : [] } ) {
        my $i = $outix->( $g, 'group' );
        if ( defined $i ) { push @group, $items[$i][0]; next }
        _an( $g, $cx );
        push @group, $g;
    }
    my $grouped = @group || $env->{has_agg};
    if ($grouped) {
        my %gk = map { _key( $_, $env ) => 1 } @group;
        _grpchk( $_->[0], $env, \%gk ) for @items;
        _grpchk( $_->[0], $env, \%gk ) for grep { defined $_->[0] } @order;
        _grpchk( $having, $env, \%gk ) if $having;
    }
    if ( $distinct && grep { defined $_->[0] } @order ) {    # ORDER BY nach einer Spalte der Auswahl
        for my $o ( grep { defined $_->[0] } @order ) {
            my $k = _key( $o->[0], $env );
            my ($i) = grep { _key( $items[$_][0], $env ) eq $k } 0 .. $#items;
            die "gap\n" unless defined $i;
            @$o = ( undef, $o->[1], $i );
        }
    }
    my ( $limit, $offset ) = map {
        my $c = $cl{$_};
        my $e = $c ? _expr_all($c) : undef;
        die "gap\n" if $e && !( $e->[0] eq 'lit' && defined $e->[2] && $e->[2] =~ /\A\d+\z/ );
        $e ? $e->[2] : undef;
    } qw( limit offset );

    # Auswertung
    my @rows = ( [] );
    if (@src) {
        @rows = map { [$_] } @{ $src[0]{rows} };
        for my $j ( 1 .. $#src ) {
            my ( $on, $left ) = @{ $joins[ $j - 1 ] }{qw( on left )};
            my @n;
            for my $r (@rows) {
                my $hit = 0;
                for my $b ( @{ $src[$j]{rows} } ) {
                    my $c = [ @$r, $b ];
                    next unless _truth( _ev( $on, $c, $env ) );
                    push @n, $c;
                    $hit = 1;
                }
                push @n, [ @$r, undef ] if !$hit && $left;
            }
            @rows = @n;
        }
    }
    @rows = grep { _truth( _ev( $where, $_, $env ) ) } @rows if $where;
    # eine Zeile, die fuer unbekannte Zeilen steht, ist nach WHERE noch da: Luecke
    die "gap\n" if grep { grep { ref $_ eq 'HASH' && $_->{_more} } @$_ } @rows;
    my @sets;    # [ Zeile, Gruppe ]
    if ($grouped) {
        my ( %b, @k );
        for my $r (@rows) {
            my $key = join "\0", map { my $v = _ev( $_, $r, $env ); defined $v ? "v$v" : 'n' } @group;
            push @k, $key unless $b{$key};
            push @{ $b{$key} }, $r;
        }
        @k = ('') if !@k && !@group;
        @sets = map { [ $b{$_} ? $b{$_}[0] : [], $b{$_} || [] ] } @k;
    }
    else { @sets = map { [ $_, undef ] } @rows }
    my @out;
    for my $s (@sets) {
        local $env->{group} = $s->[1];
        next if $having && !_truth( _ev( $having, $s->[0], $env ) );
        my @v = map { _ev( $_->[0], $s->[0], $env ) } @items;
        my @k = map { defined $_->[2] ? $v[ $_->[2] ] : _ev( $_->[0], $s->[0], $env ) } @order;
        push @out, [ \@v, \@k ];
    }
    if ($distinct) { my %s; @out = grep { !$s{ join "\0", map { defined $_ ? "v$_" : 'n' } @{ $_->[0] } }++ } @out }
    if (@order) {
        my @ot = map { defined $_->[2] ? _ty( $env, $items[ $_->[2] ][0] ) : _ty( $env, $_->[0] ) } @order;
        # OIDs ordnen nach ihrer Zahl: ohne bekannte Zahl (oder als ::reg… nur noch Name) ist die Reihenfolge unbekannt
        if ( @out > 1 ) {
            for my $i ( 0 .. $#order ) {
                die "gap\n" if ( $ot[$i] // '' ) =~ /\Areg/;
                die "gap\n" if grep { _is_oid( $_->[1][$i] ) && $_->[1][$i] !~ /\x02\d+\z/ } @out;
            }
        }
        @out = sort {
            my $c = 0;
            for my $i ( 0 .. $#order ) {
                my ( $x, $y ) = ( $a->[1][$i], $b->[1][$i] );
                $c = !defined $x && !defined $y ? 0 : !defined $x ? 1 : !defined $y ? -1 : _cmpt( $ot[$i], $x, $y );
                $c = -$c if $order[$i][1];
                last if $c;
            }
            $c;
        } @out;
    }
    splice @out, 0, $offset if defined $offset;
    splice @out, $limit if defined $limit && @out > $limit;
    return _table( $sess, \@hdr, [ map { [ map { _is_oid($_) ? ( /\A\x01[^\x01\x02]*\x02(\d+)\z/ ? $1 : die "gap\n" ) : $_ } @{ $_->[0] } ] } @out ],
        types => [ map { _ty( $env, $_->[0] ) } @items ] );
}

sub _meta {
    my ( $pg, $sess, $st ) = @_;
    my ( $cmd, $arg ) = $st =~ /\A\\(\S+)\s*(.*)\z/;
    $cmd //= '';
    if ( $cmd =~ /\Adu\+?\z|\Adg\+?\z/ ) {
        my @r;
        for my $n ( sort keys %{ $pg->{roles} || {} } ) {
            my $r = $pg->{roles}{$n};
            my @a;
            push @a, 'Superuser' if $r->{superuser};
            push @a, 'Create role' if $r->{createrole};
            push @a, 'Create DB' if $r->{createdb};
            push @a, 'Cannot login' unless $r->{login} || $r->{superuser};
            push @a, 'Replication' if $r->{replication};
            push @r, [ $n, join( ', ', @a ) ];
        }
        return ( "                                   List of roles\n" . _table( $sess, [ 'Role name', 'Attributes' ], \@r ) =~ s/\n\(\d+ rows?\)\z//r, 1 );
    }
    if ( $cmd eq 'l' || $cmd eq 'l+' ) { return ( _list_dbs( $pg, $sess ), 1 ) }
    if ( $cmd eq 'dx' || $cmd eq 'dx+' || $cmd eq 'df' || $cmd eq 'df+' ) {
        # installiert ist nur plpgsql, eigene Funktionen hat der Zustand nicht; ein Muster, das auf
        # eingebaute Funktionen passen kann, ist eine Luecke (\df zeigt sie dann an)
        my $re;
        if ( length $arg ) {
            return _gap($st) if $arg =~ /["\s]/;
            my ( $sch, $n ) = $arg =~ /\A(?:([^.]*)\.)?([^.]*)\z/ or return _gap($st);
            my $pat = sub { my $p = lc shift; $p =~ s{([^\w*?])}{\\$1}g; $p =~ s{\*}{.*}g; $p =~ s{\?}{.}g; return $p };
            $re = $pat->($n);
            if ( $cmd =~ /\Adf/ ) {
                return _gap($st) if !defined $sch && grep {/\A$re\z/} keys(%BUILTIN), @ISC_FN;
                return _gap($st) if defined $sch && grep { $_ =~ /\A${\ $pat->($sch)}\z/ } qw( pg_catalog information_schema );
            }
            else { return _gap($st) if defined $sch }
        }
        return _gap($st) if ( $sess->{fmt} || {} )->{x};
        if ( $cmd eq 'dx+' ) {
            return _gap($st) if defined $re && 'plpgsql' !~ /\A$re\z/;    # kein Treffer: Meldung nicht belegt
            return ( _titled( $sess, 'Objects in extension "plpgsql"', ['Object description'],
                [ map { [$_] } 'function plpgsql_call_handler()', 'function plpgsql_inline_handler(internal)', 'function plpgsql_validator(oid)', 'language plpgsql' ] ), 1 );
        }
        if ( $cmd eq 'dx' ) {
            my @r = !defined $re || 'plpgsql' =~ /\A$re\z/ ? [ 'plpgsql', '1.0', 'pg_catalog', 'PL/pgSQL procedural language' ] : ();
            return ( _titled( $sess, 'List of installed extensions', [qw( Name Version Schema Description )], \@r ), 1 );
        }
        my @c = ( 'Schema', 'Name', 'Result data type', 'Argument data types', 'Type',
            ( $cmd eq 'df+' ? ( 'Volatility', 'Parallel', 'Owner', 'Security', 'Access privileges', 'Language', 'Source code', 'Description' ) : () ) );
        return ( _titled( $sess, 'List of functions', \@c, [] ), 1 );
    }
    if ( $cmd eq 'dn' || $cmd eq 'dn+' ) {
        return ( _table( $sess, [qw( Name Owner )], [ map { [ ( split /\./ )[1], $pg->{schemas}{$_}{owner} ] } sort grep {/\A\Q$sess->{db}\E\./} keys %{ $pg->{schemas} || {} } ] ), 1 );
    }
    if ( ( $cmd eq 'd' || $cmd eq 'd+' ) && length $arg ) {
        my $k = _resolve( $pg, $sess, $arg ) // return ( qq{Did not find any relation named "$arg".}, 0 );
        my ( undef, $sch, $n ) = split /\./, $k;
        my $x = $pg->{tables}{$k};
        my @cols = map { [ split /\s+/, $_, 2 ] } @{ $x->{columns} || [] };
        my $t = _table( { fmt => { %{ $sess->{fmt} } } }, [qw( Column Type Collation Nullable Default )],
            [ map { [ $_->[0], $_->[1] // 'text', '', '', '' ] } @cols ] ) =~ s/\n\(\d+ rows?\)\z//r;
        $sess->{_tbl} = 1 unless $sess->{fmt}{A};
        my @o = @{ $x->{reloptions} || [] };
        return ( join( "\n", "                 Table \"$sch.$n\"", $t,
            ( @{ $x->{indexes} || [] } ? ( 'Indexes:', map { qq{    "$_->{name}"} . ( $_->{unique} ? ' UNIQUE,' : '' ) . " $_->{method} (" . join( ', ', @{ $_->{columns} } ) . ')' } @{ $x->{indexes} } ) : () ),
            ( $cmd eq 'd+' ? 'Access method: heap' : () ), ( @o ? 'Options: ' . join( ', ', @o ) : () ) ), 1 );
    }
    if ( $cmd eq 'dt' || $cmd eq 'dt+' ) {
        my @t = map { my ( undef, $s, $n ) = split /\./; [ $s, $n, 'table', $pg->{tables}{$_}{owner} ] } sort grep {/\A\Q$sess->{db}\E\./} keys %{ $pg->{tables} || {} };
        @t = grep { my $x = "$_->[0].$_->[1]"; my $re = $arg =~ s/\./\\./gr =~ s/\*/.*/gr; $x =~ /\A$re\z/ || $_->[1] =~ /\A$re\z/ } @t if length $arg;
        return ( _table( $sess, [qw( Schema Name Type Owner )], \@t ), 1 );
    }
    if ( $cmd eq 'dp' || $cmd eq 'z' ) {
        my @t;
        for my $k ( sort grep {/\A\Q$sess->{db}\E\./} keys %{ $pg->{tables} || {} } ) {
            my ( undef, $s, $n ) = split /\./, $k;
            next if length $arg && "$s.$n" !~ /\A\Q$arg\E\z/ && $n ne $arg && $arg !~ /\A\Q$s\E\.\*\z/;
            my $g = $pg->{grants}{"table:$k"} || {};
            my $own = $pg->{tables}{$k}{owner};
            my $acl = join "\n", map { my $w = $_; ( $w eq 'PUBLIC' ? '' : $w ) . '=' . _acl_letters( $g->{$w} ) . "/$own" } sort keys %$g;
            $acl = "$own=arwdDxt/$own" . ( length $acl ? "\n$acl" : '' ) if %$g;
            push @t, [ $s, $n, 'table', $acl, '', '' ];
        }
        return ( "                            Access privileges\n" . _table( $sess, [ 'Schema', 'Name', 'Type', 'Access privileges', 'Column privileges', 'Policies' ], \@t ), 1 );
    }
    if ( $cmd eq 'ddp' ) {
        my @t = map { [ $_->{role}, $_->{schema} // '', 'table', ( $_->{grantee} eq 'PUBLIC' ? '' : $_->{grantee} ) . '=' . _acl_letters( $_->{privs} ) . "/$_->{role}" ] }
            grep { $_->{db} eq $sess->{db} } @{ $pg->{default_acl} || [] };
        return ( "            Default access privileges\n" . _table( $sess, [ 'Owner', 'Schema', 'Type', 'Access privileges' ], \@t ), 1 );
    }
    if ( $cmd eq 'conninfo' ) {
        return ( qq{You are connected to database "$sess->{db}" as user "$sess->{user}" via socket in "/var/run/postgresql" at port "} . ( $pg->{port} // 5432 ) . '".', 1 );
    }
    if ( $cmd eq 'c' || $cmd eq 'connect' ) {
        my ($db) = split /\s+/, $arg;
        return ( qq{connection to server failed: FATAL:  database "$db" does not exist}, 0 ) unless $pg->{databases}{$db} || $db eq 'postgres';
        $sess->{db} = $db;
        return ( qq{You are now connected to database "$db" as user "$sess->{user}".}, 1 );
    }
    return ( '', 1 ) if $cmd eq 'q' || $cmd eq 'x' || $cmd eq 'timing';
    return _gap($st);
}

# Meta-Liste mit Titel: ausgerichtet ueber der Tabelle zentriert, -A als eigene Zeile, -t ohne
sub _titled {
    my ( $sess, $title, $cols, $rows ) = @_;
    my $f = $sess->{fmt} || {};
    my $t = _table( $sess, $cols, $rows, text => 1 );
    return $t if $f->{t};
    return "$title\n$t" if $f->{A};
    my $w = length( ( split /\n/, $t )[0] );
    return ( ' ' x ( $w > length $title ? int( ( $w - length $title ) / 2 ) : 0 ) ) . "$title\n$t";
}

# ACL wie im Katalog: {rolle=rechte/eigentuemer,…}; ohne Eintraege NULL
sub _acl_text {
    my ( $pg, $key, $owner ) = @_;
    my $g = ( $pg->{grants} || {} )->{$key} or return undef;
    my @e = map { ( $_ eq 'PUBLIC' ? '' : $_ ) . '=' . _acl_letters( $g->{$_} ) . "/$owner" } grep { @{ $g->{$_} || [] } } sort keys %$g;
    return @e ? '{' . join( ',', @e ) . '}' : undef;
}

sub _acl_letters {
    my ($p) = @_;
    my %l = ( SELECT => 'r', INSERT => 'a', UPDATE => 'w', DELETE => 'd', TRUNCATE => 'D', REFERENCES => 'x', TRIGGER => 't', USAGE => 'U', CREATE => 'C', CONNECT => 'c', TEMPORARY => 'T' );
    my $order = 'arwdDxtUCcT';
    my %have = map { ( $l{$_} // '' ) => 1 } @{ $p || [] };
    return join '', grep { $have{$_} } split //, $order;
}

=func pg_lsclusters

  my ( $out, $ok ) = pg_lsclusters( $dev, \@argv, $ctx );

Output of C<pg_lsclusters>: header line and one line for the device's cluster
with version, name, port and C<online>/C<down> per the service; empty
without PostgreSQL on the device.

=cut

sub pg_lsclusters {
    my ( $dev, $av, $ctx ) = @_;
    my $pg = $dev->{postgres} or return ( '', 1 );
    my ( $ver, $name ) = split m{/}, $pg->{cluster} // '15/main';
    my $svc = ( $dev->{services} || {} )->{ $pg->{service} // '' } || {};
    return ( join( "\n", 'Ver Cluster Port Status Owner    Data directory              Log file',
        sprintf( '%-3s %-7s %-4s %-6s postgres /var/lib/postgresql/%s/%s /var/log/postgresql/postgresql-%s-%s.log',
            $ver, $name, $pg->{port} // 5432, $svc->{active} ? 'online' : 'down', $ver, $name, $ver, $name ) ), 1 );
}

1;
