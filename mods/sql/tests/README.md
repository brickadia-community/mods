# sql tests

The engine is checked against SQLite: seeded generators write corpora of statements with
SQLite's answers, and the suites here run them in the game, through the Lua API and through
the gates, and diff the results. Hand-written checks cover what SQLite can't answer, such as
regular expressions, Map Var storage, saving and the gate outputs. The game never loads
`tests/` and `br.Content.Pack` leaves it out.

| File | What it is |
|---|---|
| `run.mjs` | runs every suite below on a running game or server, through its remote console |
| `console.mjs` | a small remote console client, used by `run.mjs` |
| `oracle/gen.py` | random schemas and statements (joins, grouping, upserts, indexes, typing) with SQLite's answers |
| `oracle/likegen.py` | random `LIKE`, `GLOB` and `ESCAPE` patterns |
| `oracle/regress.py` | hand-picked statements from past bugs, with SQLite's answers |
| `oracle/json_gen.py` | statements that use the JSON functions |
| `oracle/subquery_gen.py` | statements with subqueries (scalar, `EXISTS`, `IN`, in `FROM`, correlated) and `RETURNING` |
| `oracle/with_gen.py` | statements with `WITH` tables, recursive ones included, on queries and changes |
| `oracle/compound_gen.py` | compound selects (`UNION`, `UNION ALL`, `INTERSECT`, and `EXCEPT`) everywhere a `SELECT` goes, recursive `WITH` tables with `UNION` over graphs with cycles, and `char`, `hex`, `concat`, and `concat_ws` |
| `oracle/tx_gen.py` | `BEGIN`, `COMMIT`, `ROLLBACK`, savepoints, errors and each `OR` mode inside a transaction, and calls of several statements, with semicolons in strings, names, and comments; such a call's result has each statement's |
| `oracle/alias_gen.py` | result column aliases in `WHERE` and `ON`: a table column of the name first, aliases read by subqueries and an inner alias over an outer column, aggregates and their errors, joins, compound selects, `WITH` tables, and the subqueries of changes |
| `oracle/write_gen.py` | `INSERT ... SELECT`, `UPDATE ... FROM`, `UPDATE OR ...`, `CREATE TABLE ... AS`, `ALTER TABLE`, `AUTOINCREMENT`, and result column aliases read by subqueries |
| `oracle/check_gen.py` | `CHECK` constraints on columns and tables: inserts, upserts, and updates under each `OR` mode that break them alone and together with other constraints, `ALTER TABLE` on tables that have them, names, and the ones `CREATE TABLE` refuses; it fails when one of its hard cases never comes up |
| `oracle/fk_gen.py` | foreign keys to a row id, a `UNIQUE` column, a `TEXT` primary key, two columns, and the table itself, with `NO ACTION` and `RESTRICT`: inserts, upserts, updates, and deletes on both sides under each `OR` mode, `DROP TABLE`, and `ALTER TABLE`. SQLite's message is compared with the first line of ours; it fails when one of its hard cases never comes up |
| `oracle/fk_act_gen.py` | the same for `CASCADE`, `SET NULL`, and `SET DEFAULT`: through three tables, in a circle, on a table that points at itself, and on one that joins two others (with the queries asked through it), stopped by a child's own constraints, by a `RESTRICT` key further on, and by a chain of rows that is too long |
| `oracle/in_gen.py` | `IN (SELECT ...)` on tables that are long enough for an index lookup: lists of each kind and type, with NULLs and repeats, empty, and longer than the table, next to other conditions, and in changes whose subquery reads the table they change; and a table that joins two others, asked and changed from both sides; it fails when one of its hard cases never comes up |
| `oracle/trig_gen.py` | what `table:onChange` and SQL Trigger gates report: the rows each statement changes, in order, with their old and new values, as SQLite's own triggers log them, for inserts, `REPLACE`, upserts, updates, and deletes under each `OR` mode, foreign key actions, transactions, savepoints, and `DROP TABLE`; the runner also plays the changes on a copy of each table, which must stay the same as the table. It fails when one of its hard cases never comes up |
| `oracle/conflict_gen.py` | rows that break several `UNIQUE` constraints at once: inserts, upserts with and without a target, and updates under each `OR` mode, on tables whose constraints come in any order; it fails when one of its hard cases never comes up |
| `oracle/mixed_gen.py` | what a comparison converts and a lookup finds: columns of compound selects and recursive `WITH` tables that give numbers and text or REALs and integers, `IS TRUE` and `IS FALSE`, lookups by subqueries and by `random()` (checked by how many rows they find), `ORDER BY` with `LIMIT` and `OFFSET` by the row id and by other columns, and upserts whose subqueries read `excluded` |
| `oracle/math_gen.py` | the math functions over every kind of value |
| `oracle/date_gen.py` | the date and time functions and their modifiers at fixed times, and date defaults; run with a `TZ` value and the matching offset, it checks `localtime` and `utc` against that zone |
| `oracle/json_edit_gen.py` | `json_set`, `json_insert`, `json_replace`, `json_remove`, `json_patch`, the JSON aggregates, `json_error_position` (with broken JSON), and `json_pretty` |
| `oracle/compare.py` | diffs a run's results against SQLite's |
| `prelude.luau` | put before every test script: sql's API as `Database`, brick helpers, and the helpers the gate runners share (the query rig and the result comparisons) |
| `corpus_run.luau` | runs one corpus schema through the Lua API, in memory, in Map Vars or in SQL Table Storage bricks, with plain or compressed pages |
| `docs.luau`, `regress.luau`, `regex.luau` | the hand-written core set: the docs' examples, engine regressions, 61 regex cases. The regressions on in-memory storages and the regex cases live in `server/tests/`, which `Helpers.test("sql")` also runs; `regress.luau` adds the ones that need Map Var and SQL Table Storage bricks. `server/tests/extras.luau` checks what SQLite can't answer: the id functions, compression, `'now'`, defaults made for each row, `timeZone`, and the messages without the optional mods. `server/tests/constraints.luau` checks `CHECK` constraints: the headers of tables with and without them, headers from newer engines, rows changed outside of SQL, missing optional mods, and what differs from SQLite on purpose. `server/tests/keys.luau` checks foreign keys: headers, tables that are missing, not wired, locked, half read, or unreadable, two tables of one name, a table in two databases, writes to several tables that a storage refuses, which tables a statement reads, the limits, and what the actions (`CASCADE` and the others) do in each of those cases. `server/tests/triggers.luau` checks what sets off a SQL Trigger gate and an `onChange` callback: each way to write, undone changes, foreign key actions, two databases on one storage, storages that refuse a write, the names in a Statement, callbacks that fail, wait, stop, or write to their own table, and the limits on what waits. `server/tests/lookups.luau` checks how many rows a query visits, through a table that joins two others and for `IN (SELECT ...)`, the order of the rows it finds, and when an error in the subquery counts. `server/tests/positions.luau` checks where in the SQL each kind of error is. `server/tests/transactions.luau` checks the transaction statements where SQLite can't: the locks other database objects meet, `maxIdleTime`, a content reload, a database object dropped with a transaction open, `db:transaction` inside `BEGIN`, the gates' refusals, and calls of several statements |
| `gates_run.luau`, `gates_cases.luau` | runs statements through the four query gates and checks every output against the Lua API, and one Exec Out per run, and what a SQL Trigger gate on each table fires against `onChange`; hand-written gate cases |
| `client_run.luau`, `client_mod/` | the same through a gate of another mod, `sql_test`, that requires sql's API |
| `names.luau` | SQL Quote Name and hostile table names through every row gate |
| `outputs.luau` | results no text field can hold, a burst of gates that must wait for database time, and a gate pulsed every tick beside another |
| `tables.luau` | SQL Table and SQL Database gate outputs (names that aren't UTF-8, 33 tables), a 500-page table read over ticks, results capped by size, foreign keys and `ON DELETE CASCADE` through SQL Set Row and SQL Delete Row, the SQL Database gate's Error for a table that isn't wired, SQL Trigger gates (tables that come, go, and get another name, other wires, a Statement that fails or takes too long, gates that set each other off, and deleted gates), and what sql keeps for deleted gates |
| `every_gate_*.luau` | one of every gate: save, load, compare, fire every gate |
| `save_fill.luau`, `save_sum.luau` | three tables of 1,000 rows in Map Vars, compared across a save and load |

## Setup

- Node 18 or later. For the corpora, Python 3 with SQLite 3.43 or later (Python's own
  `sqlite3` module; `STRICT` tables need 3.37, `json_error_position` 3.42, and `timediff`
  3.43). `json_pretty` needs 3.46: when Python's SQLite is older, `json_edit_gen.py` asks the
  `sqlite3` command line tool on the `PATH` for those statements, and leaves them out
  without one.
- A game or dedicated server with the remote console on. omegga turns it on for the
  servers it starts and names each one after its folder; for the game, start it with
  `-RemoteConsole -RemoteConsoleName=<name>`. `run.mjs` finds local instances by name and
  reads their key file; `--port <n> --key-file <path>` connects to any other.
- sql, regex, json, lib_pack, lib_datetime, and lib_id (and lib_helpers and lib_crypto,
  which they need) installed, and a loaded world that requires the first six, so that all
  of them load (see [Worlds and mods](../../../docs/modding/worlds.md)). For the `client` suite, also install
  `client_mod/` as the mod `sql_test` (`tools/install.py` takes only this repo's mods, so
  link or copy the folder into `Saved/Mods/sql_test`) and have the world require it.

## Run

From the repo root, with `<name>` the instance's console name:

```sh
node mods/sql/tests/run.mjs gen                          # corpora into .cache/tests/sql/
node mods/sql/tests/run.mjs engine --name <name>         # 107,576 statements on each of the three storages
node mods/sql/tests/run.mjs engine --name <name> --compressed   # the same with compressed pages
node mods/sql/tests/run.mjs core --name <name>
node mods/sql/tests/run.mjs gates --name <name>          # about 8 minutes
node mods/sql/tests/run.mjs client --name <name>
node mods/sql/tests/run.mjs names --name <name>
node mods/sql/tests/run.mjs outputs --name <name>
node mods/sql/tests/run.mjs tables --name <name>
node mods/sql/tests/run.mjs every-gate --name <name> --world <world>
node mods/sql/tests/run.mjs save --name <name> --world <world>
node mods/sql/tests/run.mjs load-check <world> --name <name>
```

- `gen` rebuilds the corpora, which aren't committed: each generator is seeded (the seeds
  are in `run.mjs`), so the same Python and SQLite give the same files.
- `engine` and `gates` take corpus names to run only those (`engine corpus_like`,
  `gates corpus_json`); `--mode memory`, `--mode mapvar` or `--mode component` runs one
  storage, and `--compressed` stores every table's pages compressed (it needs lib_pack
  installed and required by the world).
- `every-gate` and `save` load `--world` first, then save the world as
  `sql_test_every_gate` and `sql_test_save` and load it back.
- `load-check` loads a world and counts "Failed to connect wire" and "Failed to attach
  component" lines and Luau errors in the log: use it on a world saved with an older
  sql.
- `all --world <world>` runs engine, core, gates, names, outputs, tables, every-gate and
  save. It loads the world again before tables, which needs room for 200 SQL Table gates
  among the 256 of one owner, so use a world with few of them.

Each suite prints one block per corpus or check and ends with `all passed` or the number of
failing ones; the exit code is 0 only when all passed. A passing run prints
`0 differences` for every corpus, `0 failures` for the core files and `61 of 61 regex cases
pass`.

The gates give each statement what is left of 4 ms per tick, and a statement that runs out
of it runs once more with the whole 4 ms on the next tick, so a statement that waits for
time gives the same result as the Lua API. One that takes more than 4 ms twice, as can
happen on a very busy machine, still fails with "query too large: it ran longer than 4 ms"
where the Lua API, which has no such limit, succeeds.

In a world that doesn't load an optional mod, what needs it is skipped and says so: the
regex cases without regex, the docs examples that need a mod, the JSON corpora without
json, the date corpora without lib_datetime, `--compressed` without lib_pack, and, in the
other corpora, each statement that fails only with "needs the ... mod".

Each script runs as one Luau call per corpus schema: the game shuts a server down when one
call runs past about 30 seconds, so keep new corpora schemas small, as the generators do.
