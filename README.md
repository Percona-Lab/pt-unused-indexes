# pt-unused-indexes

Finds indexes that no query has used on **any** server of a MySQL topology, and prints the statements that
make them invisible (or drop them).

Index usage from one server is not enough. An index can be idle on the primary and still serve the reports
that run on a replica or an Aurora reader. pt-unused-indexes starts at the primary and finds the rest of the
topology:

- replicas, their replicas, and circular replication
- Galera / Percona XtraDB Cluster peers
- Aurora MySQL instances

It reads `sys.schema_unused_indexes` on every server and keeps only the indexes that are unused everywhere.
It only reads; it never runs the statements it prints.

This is the Go version of [check_unused_indexes](https://github.com/Percona-Lab/check_unused_indexes). It
follows Percona Toolkit conventions so it can be considered for the toolkit (see
[Percona Toolkit compatibility](#percona-toolkit-compatibility)).

## Quick start

```bash
# The primary as a DSN; replicas, cluster peers and Aurora instances are found from it.
pt-unused-indexes h=10.0.0.10,u=percona --ask-pass

# Only some databases or tables, and DROP statements instead of INVISIBLE
pt-unused-indexes h=10.0.0.10 --databases app,orders --tables users,orders --action drop

# Machine-readable output
pt-unused-indexes h=10.0.0.10 --format json > unused.json
```

Credentials come from `~/.my.cnf` (`[client]` section) when it exists, from `--defaults-file`, from the DSN,
or from `--user`/`--password`/`--ask-pass`. Replicas and peers use the primary's user and password.

### With an inventory

An inventory names the servers. It is needed only for servers that cannot be found automatically (see
[How the topology is found](#how-the-topology-is-found)). The format is the same as for check_unused_indexes,
and DSN lines work too:

```ini
# inventory.txt
db-primary=10.0.0.10:3306
db-replica-1=10.0.0.11:3306
db-replica-2=10.0.0.12:3307
h=10.0.0.13,P=3306,u=other_user
```

```bash
pt-unused-indexes --inventory inventory.txt db-primary
pt-unused-indexes db-primary=10.0.0.10:3306 --replicas "repl1=10.0.0.11:3306,10.0.0.12:3307"
```

Inventory nodes that are not in the primary's topology are left out, so one inventory can list several
topologies.

### Aurora MySQL

Give the cluster (writer) endpoint. pt-unused-indexes reads `information_schema.replica_host_status` and
connects to each instance endpoint (`<instance-id>.<cluster-suffix>`):

```bash
pt-unused-indexes h=prod.cluster-abc123.us-east-1.rds.amazonaws.com,u=admin --ask-pass
```

The check_unused_indexes alias convention still works in an inventory: aliases that start with the writer's
alias (`aurora`, `aurora-reader-1`, ...) belong to the same cluster.

## Sample output

```
=== Step 1: Discovering topology ===
Mapping the topology from the primary 10.0.0.10:3306...

Resolved topology (3 servers):
  10.0.0.10:3306                           primary
  10.0.0.11:3306                           replica of 10.0.0.10:3306 (SHOW REPLICAS)
  10.0.0.12:3307                           replica of 10.0.0.10:3306 (SHOW REPLICAS)

=== Step 2: Checking unused indexes on each server ===
Checking [PRIMARY] 10.0.0.10:3306 - 8.0.36-28 - uptime 42.1 days
  └─ Found 12 unused index candidates on this server.
Checking [REPLICA/PEER] 10.0.0.11:3306 - 8.0.36-28 - uptime 42.1 days
  └─ Found 8 unused index candidates on this server.
Checking [REPLICA/PEER] 10.0.0.12:3307 - 8.0.36-28 - uptime 14.0 days
  └─ Found 5 unused index candidates on this server.

=== Step 3: Intersecting unused indexes across the topology ===

Unused on ALL 3 checked servers:
====================================================================================================
SCHEMA               | TABLE                        | INDEX NAME               | COLUMNS
----------------------------------------------------------------------------------------------------
app_db               | orders                       | idx_legacy_status        | `status`, `created_at`
app_db               | users                        | idx_created_at           | `created_at`
====================================================================================================

Total candidate indexes: 2

Generated DDL statements (run on the primary 10.0.0.10:3306):
----------------------------------------------------------------------------------------------------
ALTER TABLE `app_db`.`orders` ALTER INDEX `idx_legacy_status` INVISIBLE;
ALTER TABLE `app_db`.`users` ALTER INDEX `idx_created_at` INVISIBLE;

-- To undo:
-- ALTER TABLE `app_db`.`orders` ALTER INDEX `idx_legacy_status` VISIBLE;
-- ALTER TABLE `app_db`.`users` ALTER INDEX `idx_created_at` VISIBLE;
----------------------------------------------------------------------------------------------------
```

## How the topology is found

From the primary, and then from every server found:

| Source | What it finds |
|---|---|
| `SHOW PROCESSLIST` (Binlog Dump threads) | Replicas connected now. The processlist shows their host but not their port, so the source's port is tried, and the server counts only if it really replicates from that source. |
| `SHOW REPLICAS` / `SHOW SLAVE HOSTS` | Replicas that set `report_host` (and `report_port`), with the right port. |
| `wsrep_incoming_addresses` | Galera / PXC cluster peers. |
| `information_schema.replica_host_status` | Aurora instances. |
| `--inventory`, `--replicas` | Nodes that replicate from a server found (`SHOW REPLICA STATUS`), or share its Galera cluster or Aurora cluster. |
| `--recursion-method dsn=D=db,t=tbl` | Every server in a DSN table, as in pt-table-checksum. |

A server reached through two addresses is checked once.

**Missing replicas stop the check.** pt-unused-indexes counts the Binlog Dump threads on every server and
compares that number with the replicas it found. If a replica was not found, it stops and asks you to add the
replica to `--inventory` (or set `report_host`/`report_port` on it). This happens, for example, with a replica
on another port than its source, or on the same host. A binlog reader (Debezium, `mysqlbinlog`) also has a
Binlog Dump thread. If that is the cause, use `--recursion-method hosts` or `--force`.

## Safety checks

An index is reported only if every one of these holds:

- It is unused on **every** server of the topology. If a server of the topology cannot be checked, the tool
  stops; `--force` uses the servers it could check (unsafe). Unreachable inventory nodes only cause a warning,
  because they may belong to another topology.
- No replica is missing (see above).
- Index usage is really recorded on every server: `performance_schema` is ON, the instrument
  `wait/io/table/sql/handler` and the consumer `global_instrumentation` are enabled, and `setup_objects` does not
  turn tables off. Without these, every index looks unused.
- It is not a primary key or a unique key (`sys.schema_unused_indexes` leaves them out).
- It does not back a foreign key, on either side: the leading column is not a foreign key column of its table,
  and not a column that another table's foreign key references.

It also warns about servers that have been up for less than `--min-uptime` days (default 7). Usage statistics
start again at every restart, so a weekly or monthly job may not have run yet.

## Statements

`--action` picks the statements: `invisible` (default), `drop`, or `both`. Each one comes with its undo
statement.

| Server | invisible | Undo |
|---|---|---|
| MySQL 8.0 and later | `ALTER TABLE t ALTER INDEX i INVISIBLE` | `... VISIBLE` |
| MariaDB 10.6 and later | `ALTER TABLE t ALTER INDEX i IGNORED` | `... NOT IGNORED` |
| MySQL 5.7, MariaDB before 10.6 | not available: use `--action drop` | |

The undo of `drop` re-creates the index from its definition on the primary (prefix lengths, `DESC`, functional
key parts, `FULLTEXT`, `SPATIAL`). An index that is already invisible is reported (an invisible index is never
used) but gets no `INVISIBLE` statement.

Make indexes invisible first. Watch the workload for a full business cycle, then drop them.

## Options

```
pt-unused-indexes [OPTIONS] PRIMARY
```

`PRIMARY` is a DSN (`h=host,P=3306,u=user`; keys `h P u p S F A`), `alias=host:port`, `host:port`, or an
alias from `--inventory`. Run `pt-unused-indexes --help` for the full list.

| Option | Description |
|---|---|
| `--inventory FILE` | Nodes to consider: `alias=host:port`, `host:port` or a DSN per line |
| `--replicas LIST` | More nodes: `alias=host:port,host:port` |
| `--recursion-method LIST` | `processlist`, `hosts`, `dsn=DSN`, `none` (default `processlist,hosts`) |
| `--force` | Continue when a server cannot be checked or a replica is missing (unsafe) |
| `--min-uptime DAYS` | Warn about servers up for less than DAYS days (default 7, 0 disables) |
| `-d`, `--databases LIST` / `--ignore-databases LIST` | Databases to check / skip |
| `-t`, `--tables LIST` / `--ignore-tables LIST` | Tables to check / skip (`table` or `db.table`) |
| `--action ACTION` | `invisible` (default), `drop`, `both` |
| `--format FORMAT` | `text` (default) or `json` |
| `--no-summary` | Print only the statements |
| `--color WHEN` | `auto` (default), `always`, `never` |
| `-h`, `-P`, `-u`, `-p`, `-S`, `-A`, `-F` | `--host`, `--port`, `--user`, `--password`, `--socket`, `--charset`, `--defaults-file` |
| `--ask-pass` | Prompt for the password |
| `--ssl-mode MODE` | `disabled`, `preferred` (default), `required`, `verify_identity` |
| `--connect-timeout SECS` | Connection timeout (default 5) |
| `--config FILE[,FILE]` | Read these configuration files instead of the defaults (must be first) |
| `--version`, `--help` | |

Exit status: `0` the check ran, whether or not it found unused indexes; `1` an error, or a server of the
topology could not be checked or a replica is missing (without `--force`).

### Configuration files

As in Percona Toolkit, options are read from these files, in this order, before the command line:

```
/etc/percona-toolkit/percona-toolkit.conf
/etc/percona-toolkit/pt-unused-indexes.conf
~/.percona-toolkit.conf
~/.pt-unused-indexes.conf
```

One option per line, without the dashes: `user=percona`, `action=drop`, `force`.

### Privileges

On every server: `SELECT` on `sys`, `performance_schema` and the tables checked (for `information_schema`),
`PROCESS` (other users' threads in the processlist), and `REPLICATION CLIENT` and `REPLICATION SLAVE`
(`SHOW REPLICA STATUS`, `SHOW REPLICAS`).

## Coming from check_unused_indexes.py

Some short options changed, because Percona Toolkit uses `-p`, `-u` and `-h` for connections:

| check_unused_indexes.py | pt-unused-indexes |
|---|---|
| `-p`, `--primary SPEC` | the positional argument: `pt-unused-indexes SPEC` |
| `-r`, `--replicas` | `--replicas` (same format) |
| `-i`, `--inventory` | `--inventory` (same format, DSN lines also work) |
| `-c`, `--config FILE` (MySQL option file) | `-F`, `--defaults-file FILE` (`--config` is the toolkit configuration file) |
| `-u`, `--min-uptime` | `--min-uptime` |
| `-s`, `--include-schema` | `-d`, `--databases` |
| `-t`, `--include-table` | `-t`, `--tables` |
| `--ignore-schema` | `--ignore-databases` |
| `-qs`, `--quiet-summary` | `--no-summary` (`--quiet-summary` is accepted) |
| `--action`, `--color`, `--force` | same |
| `--pause-seconds` | removed (it was for testing) |

What else is different:

- Replicas are found from the primary (processlist, `SHOW REPLICAS`, Galera, Aurora); an inventory is optional.
- A replica that is connected but not found stops the check.
- A server whose index usage is not recorded (performance_schema off, instrument disabled) stops the check
  instead of making every index look unused.
- Indexes needed by a foreign key on the referenced (parent) table are left out too.
- The output shows the index columns, the undo statements, and MariaDB `IGNORED` syntax.
- JSON output, a single static binary, no Python or PyMySQL needed.

## Install

Download a release binary and check it against `SHA256SUMS`:

```bash
VERSION=0.1.0
curl -fLO https://github.com/Percona-Lab/pt-unused-indexes/releases/download/v$VERSION/pt-unused-indexes-linux-amd64
curl -fLO https://github.com/Percona-Lab/pt-unused-indexes/releases/download/v$VERSION/SHA256SUMS
sha256sum --check --ignore-missing SHA256SUMS
install -m 755 pt-unused-indexes-linux-amd64 /usr/local/bin/pt-unused-indexes
```

| File | For |
|---|---|
| `pt-unused-indexes-linux-amd64` | Linux on Intel and AMD (`uname -m`: `x86_64`) |
| `pt-unused-indexes-linux-arm64` | Linux on ARM (`uname -m`: `aarch64`) |
| `pt-unused-indexes-VERSION-linux.tar.gz` | Both Linux binaries and a `pt-unused-indexes` command that runs the right one |
| `pt-unused-indexes-darwin-amd64`, `-darwin-arm64` | macOS |

Or build it (Go 1.22 or later):

```bash
make build        # bin/pt-unused-indexes
make test         # unit tests
make test-live DSN=h=127.0.0.1,u=root   # also against a real server
make dist         # release files in dist/
```

## Percona Toolkit compatibility

- Named `pt-unused-indexes`, next to `pt-duplicate-key-checker` and `pt-index-usage`.
- Toolkit DSNs (`h`, `P`, `u`, `p`, `S`, `F`, `A`, and `D`/`t` for the DSN table) and connection options
  (`--host`, `--port`, `--user`, `--password`, `--socket`, `--defaults-file`, `--charset`, `--ask-pass`, with
  the toolkit's short forms).
- `--recursion-method` with the pt-table-checksum methods and DSN table format.
- Filters named like pt-duplicate-key-checker (`--databases`, `--tables`, `--ignore-databases`,
  `--ignore-tables`).
- Toolkit configuration files and `--config`.
- `--version` and `--help`; the version is set at build time with `-ldflags -X main.Version=...`.
- GPL-2.0, like Percona Toolkit.
- Go, like the toolkit's other Go tools (`src/go/`). The only dependency is `github.com/go-sql-driver/mysql`,
  which the toolkit already uses. The code is split into the command (`cmd/pt-unused-indexes`) and a package
  with no command-line code (`unusedindexes`), so it can move into `src/go/pt-unused-indexes` as is.

Not done yet for a toolkit release: `--version-check`, and the toolkit's documentation format
(`docs/pt-unused-indexes.rst`).

## License

GPL-2.0. See [LICENSE](LICENSE).
