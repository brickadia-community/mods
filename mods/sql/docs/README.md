# SQL Database

Share code: `p87-u7k-c2f`.
View [In-Game](steam://run/2199420//?galleryMod=p87-u7k-c2f) or in the [Gallery](https://brickadia.com/gallery/p87-u7k-c2f).

SQL Database (`sql`) is a small SQL database for gates and server Luau. Each table keeps
its rows in a **Map Var** brick or a **SQL Table Storage** brick, so the data saves with the
world and copies with the build. Rows in a Map Var load back even if this mod isn't
installed. The gates hold no data of their own: wires connect them to the storage bricks,
and SQL runs against those.

- SQL close to SQLite's: `CREATE TABLE` (and `CREATE TABLE ... AS`), `INSERT` (with upserts
  and `INSERT ... SELECT`), `SELECT` with joins, grouping, ordering, subqueries, compound selects (`UNION`,
  `INTERSECT`, and `EXCEPT`), and `WITH` (recursive too), `UPDATE` (with `FROM`), `DELETE`, `RETURNING`, indexes, `AUTOINCREMENT`,
  `ALTER TABLE` (`ADD COLUMN`, `RENAME`, and `DROP COLUMN`), and the math functions
  ([Support](#support) lists what is missing).
- Strict typing, as in SQLite `STRICT` tables: a value that can't be stored in a column
  without loss is an error.
- Regular expressions with JavaScript semantics: `REGEXP`, `regexp_like`, `regexp_substr`
  and `regexp_replace`, when the [Regex mod](../../regex/docs/README.md) is loaded (see
  [Regular expressions](api.md#regular-expressions)).
- SQLite's JSON functions, `json_extract`, `->`, `->>`, `json_set`, `json_group_array` and
  others, when the [JSON mod](../../json/docs/README.md) is loaded (see [JSON](api.md#json)).
- SQLite's date and time functions, `date`, `datetime`, `strftime`, `CURRENT_TIMESTAMP` and
  others, when the [Date Time Library](../../lib_datetime/docs/README.md) is loaded, and
  `uuid()`, `uuid7()`, and `ulid()` when the [ID Library](../../lib_id/docs/README.md) is
  (see [Dates and times](api.md#dates-and-times) and [IDs](api.md#ids)).
- Every statement is atomic: if it fails, nothing it did is kept. In Lua, `BEGIN`,
  `COMMIT`, `ROLLBACK`, and savepoints, and [`db:transaction`](api.md#transactions), run
  several statements as one, and one call can run several statements.
- Something can happen by itself when rows change: a [SQL Trigger](#sql-trigger) gate fires and
  can run SQL, and Lua code gets a [callback](api.md#tableonchangecallback).
- Large tables can go in a SQL Table Storage brick, where a write costs the same however big
  the table is, and any table can store its pages compressed when the
  [Pack Library](../../lib_pack/docs/README.md) is loaded (see [Storage](#storage)).
- Other mods can read and write the same tables with the [Lua API](api.md).

## Quick start

1. Place a **SQL Database** gate. It groups tables into one database.
2. Place a **Map Var** (from the base gates) and set its keys to Integer and its values to
   String. Place a **SQL Table** gate. Wire the Map Var's
   **Map Var Ref** into the SQL Table gate's **Storage**, and the SQL Database gate's **Database**
   into the SQL Table gate's **Database**. Set the SQL Table gate's **Table Name** to `scores`.
3. Place a **SQL Execute** gate and wire the SQL Database gate's **Database** into it. Wire
   something that pulses (a button, a Clock) into its **Exec**.
4. Set the SQL Execute gate's **SQL** to the statement below and pulse Exec once:

   ```sql
   CREATE TABLE scores (id INTEGER PRIMARY KEY, player TEXT NOT NULL UNIQUE, points INTEGER DEFAULT 0)
   ```

   The SQL Table gate's **Ready** turns on: the Map Var now holds an empty `scores` table.
   A **SQL Table Storage** brick works in place of the Map Var: wire its **Storage** output
   into the SQL Table gate's **Storage** (see [Storage](#storage) for which to pick).
5. Add a row. Set **Param 1** to `ExamplePlayer` and **Param 2** to `10`, then run:

   ```sql
   INSERT INTO scores (player, points) VALUES (?, ?)
   ```

   **Changes** shows 1 and **Last Insert Id** the new row's id. `10` is text on the wire and
   becomes a number in the `points` column.
6. Read it back. Place a **SQL Query** gate, wire the **Database** and something that pulses
   into it as in step 3, and run the statement below: **Value** holds the top player and
   **Row Count** how many matched.

   ```sql
   SELECT player FROM scores WHERE points > 5 ORDER BY points DESC
   ```

SQL Execute is for statements that change tables, and the SQL Query gates for reading. To
read several columns of one row, use **SQL Query One**: its **Value 1** to **Value 8**
get the first row's columns. To get every result row into Array Vars, or to pass typed or
named parameters, use **SQL Query (Advanced)**. For keyed storage without SQL, wire the SQL
Table gate's **Table** output into **SQL Get Row**, **SQL Set Row**, **SQL Delete Row** and
**SQL Count Rows** gates. They use the row id as the key.

## Use it from your mod

Other mods run SQL with the same engine, on the same tables, through the [Lua API](api.md).

1. Add sql to your `bundle.json` dependencies:

   ```json
   { "modId": "sql", "version": ">=0.2.0" }
   ```

   To use `REGEXP`, the JSON functions, the date and time functions, the id functions, or
   compression, add `regex`, `json`, `lib_datetime`, `lib_id`, or `lib_pack` as well, so
   that they load with your mod. Each is optional: without it, only the statements that use
   it fail, with a message that names the mod.

2. Require its API once, at the top of your `server/server.luau` (see
   [Use other mods](../../../docs/modding/dependencies.md#4-call-its-lua-functions)):

   ```luau
   local Sql = require("@sql/server/api")

   local db = Sql.memory() -- tables in Lua memory, for scratch data
   db:exec("CREATE TABLE scores (id INTEGER PRIMARY KEY, player TEXT UNIQUE, points INTEGER)")
   db:exec("INSERT INTO scores (player, points) VALUES (?, ?)", { "ExamplePlayer", 10 })
   print(db:query("SELECT player FROM scores WHERE points > ?", { 5 })[1].player) --> ExamplePlayer
   print(Sql.quoteName('my "table"')) --> "my ""table"""
   ```

3. To use the tables a player built, give your gate a `Component` input for a SQL Database
   gate's **Database** output, and attach to it when the gate runs:

   ```luau
   local Leaderboard = assert(Content.Component.Get("my_mod:leaderboard"))

   Leaderboard.Execute:Intercept(function(event)
       local gate = event.component
       if not gate.Exec then
           return
       end
       local db, why = Sql.attach(gate.Database)
       if not db then
           gate.Top = why
           return
       end
       local ok, res = db:try("SELECT player FROM scores ORDER BY points DESC LIMIT 1")
       gate.Top = if ok and res.data[1] then res.data[1][1] else ""
   end)
   ```

   `Sql.attach` also takes a SQL Table gate, a Map Var, or a SQL Table Storage brick. The rows
   stay in those bricks, so your mod's writes show up in sql's gates, and theirs in yours.

You get the library's own table, so nothing is copied and calls cost the same as local calls.

## How it fits together

- One **SQL Table** gate and one storage brick (a **Map Var** or a **SQL Table Storage**
  brick) per table. The storage holds the table's name, columns, and indexes as well as its
  rows, so a SQL Table gate wired to it later picks the table back up.
- `CREATE TABLE` fills an empty storage behind a SQL Table gate whose Table Name matches. It
  fails if no empty storage is wired. `DROP TABLE` empties the storage and keeps the brick.
- A table can point at rows of another with a [foreign key](api.md#foreign-keys), and its rows
  can go or change with the ones they point at. Wire both tables to the same SQL Database gate,
  so that each can find the other. Two tables whose rows each belong to many of the other's,
  such as players and badges, need [a third one](api.md#many-to-many-tables).
- A **SQL Trigger** gate watches a table and fires when its rows change, whoever changed them.
- Two SQL Database gates are two separate databases, even when their tables share names: queries
  reach only the tables wired to their own SQL Database gate.
- Changes made to a Map Var from outside, such as another mod, a base Map Var Set gate, or
  the details panel, are picked up on the next statement. A SQL Table Storage brick's pages
  are read again only when its Header changed, which every write by sql does, so a page
  changed by other means is seen once the Header changes too. A row that can't be read is
  skipped and counted on the SQL Table gate's **Error**, and kept as it is when its page is
  rewritten. A row id that two pages hold is read from the page with the lower key, and the
  other copy counts as a row that can't be read.
- SQL Table gates check their storage for outside changes every 0.2 seconds while it changes.
  An idle one checks less often, every 2 seconds plus a second per 200 Map Var entries, and
  at least once every 10 seconds. After a statement through the gates changes a table, its
  SQL Table gate checks within 0.2 seconds.
- A SQL Database gate whose outputs stay the same checks less often, up to every 2 seconds,
  and within 0.2 seconds of a statement through it, a change a SQL Table gate finds, or a
  SQL Table gate placed or removed.
- Exec gates run after their Exec pulse, on the same tick when there is database time left,
  and fire **Exec Out** once after every run, worked or failed. Before it fires, the wired
  variables hold the result and **Failed** and **Error** are set, so a gate wired after Exec
  Out sees the final values. **Failed** is true when the run failed, with **Error** saying
  why, and false after a run that worked. The gates that take SQL also say where in it the
  error is, see [Finding an error](#finding-an-error).
- On a failed run, the other outputs keep their previous values, and the Array Vars and Map
  Vars the gate writes (Column 1–4 and Row of the query gates and SQL Get Row) are emptied.
  The variables a gate only reads (Parameters, Named Parameters, and Row of SQL Set Row) are
  never changed. A result with text that a text output or variable can't hold, such as a NUL
  character, fails the run before anything is written, and a statement whose `RETURNING`
  rows hold such text changes nothing.
- A gate never writes to or empties a Map Var that holds a table: one wired to a SQL Table
  gate's Storage, or one sql has read a table from. A gate whose Row is wired to one fails
  at once with `Row is wired to the storage of a table, which a gate never writes to; wire
  it to a Map Var of its own`.
- The gates share 4 ms of database time per tick, and the SQL Table gates' checks take from
  it too. Runs past it wait for the next tick, oldest first, so a busy tick makes gates wait,
  not fail. A pulse while a gate's run is waiting replaces that run, which then waits behind
  the others. A statement that is still running when the time is up stops, and runs once
  more on the next tick with the whole 4 ms; it fails with "query too large" only when that
  isn't enough either. Reading the SQL text takes from the same time, so a very long
  statement, such as an `INSERT` of thousands of rows in one SQL text, can fail this way.
- Reading a table that changed from outside takes from the same time. A large table that was
  rewritten whole, by a Map Var Set gate say, is decoded over several ticks, and its SQL
  Table gate's Ready is false and its Error says how far the reading has come. Each tick
  reads it further with the time the runs leave, the table that has waited longest first.
  A run on it waits once for a fresh tick, which reads it further, and then fails. The row
  gates then say `the table is still being read (12 of 40 pages so far); run again once the
  SQL Table gate's Ready is true`.
- Checking a result's text, writing the Array Vars and Map Vars, and setting the outputs
  take from the same time, so a large result makes the gates after it wait.
- A SQL Database gate takes at most 32 SQL Table gates. With more, its Error says
  `too many tables`, its Table Count is 0, and every query on it fails.
- The 4 ms is part of the gate time all mods share per tick (see
  [lib_helpers' limits](../../lib_helpers/docs/README.md#limits)): when the
  other mods' gates have used it up, SQL gates wait for the next tick, and go first on it.
  One owner may have as many SQL gates waiting as lib_helpers' `ownerWaiting` setting
  allows (512 by default); more of that owner's fail with
  `This owner has too many SQL gates waiting for database time`.
- Keeping SQL Table and SQL Database gates up to date takes from their owner's share of the
  gate time. One owner may have 256 SQL Table gates and 64 SQL Database gates kept up to
  date, and an owner that lib_helpers restricts (see its `enforceLimits` setting) 64 and 16.
  While `enforceLimits` is on, all PUBLIC bricks count as one restricted owner here, as
  scripts and players allowed to paste without ownership all share that one owner.
  A gate past that has Ready false, Row Count or Table Count 0, and Error
  `This owner has too many SQL Table gates: the outputs of at most 256 are kept up to date`
  (or SQL Database gates), until one of the owner's others is removed. Statements through
  it still run. One owner may also have 256 SQL Trigger gates that work, and a restricted
  owner 64.
- SQL Trigger gates and Lua callbacks take from the same 4 ms. While other gates wait for
  database time, they get half of it.

### Finding an error

When a statement fails, **Error** says why, and **Error Position** says where in your SQL to
look. It is the number of characters before the mistake, so 0 is the very start.

To see the place, wire Error Position into the **Start** of a **Get Substring** gate, give it
the same SQL text as its Input, and set its Length to 20 or so. For `SELECT nme FROM scores`,
Error is `no such column: nme`, Error Position is 7, and Get Substring gives
`nme FROM scores`.

| What went wrong | Where Error Position points |
|---|---|
| A word or sign in the wrong place, such as `near "FORM": syntax error` | that word or sign |
| Something missing at the end (`incomplete input`) | the end of the SQL |
| A quote or a comment that is never closed | where it opens |
| A table, column, index, or function that doesn't exist, or a name used twice | the name |
| A function used wrong, the wrong number of values, or SQL this mod doesn't support | where that part starts |
| Anything else: a duplicate in a `UNIQUE` column, a value of the wrong type, a limit, a locked database, or a missing wire | nowhere, so it is -1 |

- It is also -1 after a run that worked. Get Substring reads a Start of -1 as the last
  character, so check that **Failed** is true and Error Position isn't -1 before you use it.
- On SQL Count Rows it is the place in your Where text.
- Accented letters count as one character, as they do in the game's text gates. Some emoji
  are made of several characters, and those gates count them the same way.
- Long error messages are split over two or three lines, so they fit on a text display.

## Storage

A table lives in one storage brick, wired into its SQL Table gate's **Storage**:

- A **Map Var** (from the base gates), with Integer keys and String values. Its rows show in
  its details panel, the base Map Var gates can read and change them, and they load back
  without this mod. Every write copies the whole Map Var, and a statement reads the whole
  Map Var to look for outside changes, so a write costs more the bigger the table is.
- A **SQL Table Storage** brick. It keeps the table in 511 hidden pages of about 8 KB that
  save with the world, and a write sets only the pages it changed, so a write costs about
  the same in a table of 10 KB or 4 MB. Its pages can't be seen or edited in the details
  panel, and only sql (and mods that use sql's [Lua API](api.md)) reads them.

| Pick | When |
|---|---|
| Map Var | Small tables, up to about 100 KB, where a write costs about the same in both; tables you want to look at or change in the details panel or with the base Map Var gates; and worlds that may load without this mod. |
| SQL Table Storage | Tables that grow large or change often, such as logs and per-player records. At 4 MB a one-row write costs less than a tenth of what it does in a Map Var. |

A table stays in the storage it was created in. To move it to the other kind, create it in
a new storage under another name and copy its rows across, from Lua or with SQL Get Row and
SQL Set Row.

### Compressed pages

Turn on a SQL Table gate's **Compress** setting to store its table's pages compressed
(zlib, written as Z85 text). Compressed tables take a third or more less space in the save
for most text. Each write takes about 1 to 2 ms longer, since it compresses the pages it
changed. That is a good share of the gates' 4 ms per tick, so compress tables that are
written now and then rather than every tick. It works with both storage bricks and needs
the [Pack Library](../../lib_pack/docs/README.md) (`lib_pack`):

- The setting takes effect on the table's next write, which writes every page again in the
  new form. Turning it off does the same the other way, so a table can switch either way.
  A write rewrites the other pages for at most 4 ms of its time, so a large table switches
  over several writes and holds pages of both kinds until then. A page a write changes
  after its time is up is kept plain, and compressed by a later write. A table that stops
  compressing needs lib_pack until its last compressed page is rewritten.
- A table is compressed when any SQL Table gate wired to its storage has Compress on, so
  gates that disagree don't switch it back and forth.
- A page that compression doesn't make shorter is kept plain, so a table can hold both
  kinds.
- Without lib_pack loaded, a statement on a table with Compress on fails with
  `compressed pages need the lib_pack mod, which isn't loaded`, and every SQL Table gate of
  that table shows why; the database's other tables still answer. A compressed table reads
  as not ready with
  `table scores has compressed pages, which need the lib_pack mod`. Its rows stay as they
  are until lib_pack is back.
- Compressed tables keep the same limits: 4 MiB of text once decompressed, and each page
  decompresses to at most 32,700 bytes, so a damaged or crafted page can't make a table
  bigger than an uncompressed one could be. A page that can't be decompressed is counted on
  the SQL Table gate's Error and kept as it is.
- Older versions of this mod read a compressed table's header as a newer format and leave
  it alone.

### Page count

The SQL Table Storage brick has a fixed set of 511 pages: 63 in the brick's own component
and 64 in each of seven hidden ones that come with it. A world doesn't load when one of its
components has more than 100 saved fields, so each component keeps well under that.
Together they hold the 4 MiB a table may hold in pages of about 8 KB. The page count is part
of the brick's definition, so a version of this mod that changes it takes effect only after
the world is loaded again (`br.World.Load`), not with a content reload.

## Gates

Category **Data - Database**. Each gate has ports on its body only for the ones most builds
wire. A port whose kind ends in "menu" isn't on the body: to wire one, wire to the gate
itself and pick the port from the gate's wire menu.

Exec gates also have these ports:

| Port | Kind | Description |
|---|---|---|
| Exec | input (exec) | Runs the gate, on this tick when there is database time left. |
| Exec Out | output (exec) | Fires once after every run, worked or failed, when the other outputs and the wired variables are set. |
| Failed | output (boolean) | True when the last run failed, false when it worked. Exec Out fires either way. |

| Gate | Kind | Does |
|---|---|---|
| SQL Database | | Groups SQL Table gates into one database. |
| SQL Table | | Keeps one table in a Map Var or SQL Table Storage brick. |
| SQL Table Storage | | Holds one table's pages, for a SQL Table gate's Storage. |
| SQL Query | exec | Runs one SQL statement with up to 8 text parameters; outputs its first value and counts. |
| SQL Query (Advanced) | exec | Runs one SQL statement with wired parameters; writes result columns to Array Vars and the first row to a Map Var. |
| SQL Execute | exec | Runs one SQL statement that changes a database, with up to 8 text parameters; outputs its Changes and Last Insert Id. |
| SQL Query One | exec | Runs one SQL statement with up to 8 text parameters; outputs the first row's first 8 columns. |
| SQL Query One (Advanced) | exec | Runs one SQL statement with wired parameters; writes the first row to a Map Var. |
| SQL Get Row | exec | Reads a row by row id. |
| SQL Set Row | exec | Writes a row by row id. |
| SQL Delete Row | exec | Removes a row by row id. |
| SQL Count Rows | exec | Counts rows, all or those matching a condition. |
| SQL Trigger | fires by itself | Fires when rows of a table are added, changed, or removed, and can run a SQL statement for each of them. |
| SQL Quote Name | pure | Quotes a table, column, or index name for SQL text. For names only: values, such as text a player typed, belong in Parameters, never in quoted SQL. |

Each gate run is one statement, and its own transaction. A gate's SQL with more than one
statement fails with "a logic gate runs one statement at a time", and `BEGIN`, `COMMIT`,
`ROLLBACK`, `SAVEPOINT`, and `RELEASE` fail with "... don't run in logic gates": those are
for the [Lua API](api.md#transactions). While a mod holds a transaction open there, gates
fail with "database is locked" until it ends: those on a table it changed, and every gate
on the database it opened it on (`Sql.attach` gives a mod and the gates the same database
for the same component).

### SQL Database

Groups SQL Table gates into one database that SQL Query gates run SQL against.

| Port | Kind | Description |
|---|---|---|
| Label | setting (text) | A label for this database. Only shown in the details panel. |
| Database | output (Component) | Plugs into the Database input of SQL Table and SQL Query gates. |
| Table Count | output (integer), menu | SQL Table gates wired to this database whose storage is ready. 0 when more than 32 are wired. |
| Error | output (text) | A problem with the wired tables, such as two tables with one name, more than 32 tables, or a foreign key to a table that isn't wired. Empty when there is none. |

### SQL Table

Keeps one SQL table in a wired Map Var or SQL Table Storage brick, which saves with the world
and copies with the build.

| Port | Kind | Description |
|---|---|---|
| Database | input (Component) | The Database output of a SQL Database gate. Empty: only the row gates can use this table. |
| Storage | input (Component) | The Storage output of a SQL Table Storage brick, or the Map Var Ref of a Map Var with Integer keys and String values, which holds the rows. Use an empty one for a new table. |
| Table Name | setting (text) | The name CREATE TABLE gives an empty Storage. A filled Storage keeps the name it was created with, or the one `ALTER TABLE ... RENAME TO` gave it. |
| Compress | setting (boolean) | Whether the table's pages are stored compressed, from its next write on. Needs the lib_pack mod. |
| Table | output (Component) | Plugs into the Table input of SQL Get Row, SQL Set Row, SQL Delete Row, and SQL Count Rows gates. |
| Row Count | output (integer), menu | Rows in the table. |
| Ready | output (boolean), menu | Whether Storage holds a table that can be read. |
| Error | output (text) | Why Storage can't be read, or how many rows in it are unreadable. Empty when all is well. |

### SQL Table Storage

Holds one SQL table in pages saved with the world, for the Storage input of a SQL Table gate.

| Port | Kind | Description |
|---|---|---|
| Storage | output (Component) | Plugs into the Storage input of a SQL Table gate. |

Its 511 pages are hidden text fields that only sql writes, in the brick's own component and
seven more that come with it. Copying the brick copies the table; an empty brick takes
`CREATE TABLE`. See [Storage](#storage).

### SQL Query (exec)

Runs one SQL statement on a database with up to eight text parameters and outputs its first
value and counts.

| Port | Kind | Description |
|---|---|---|
| Database | input (Component) | The Database output of a SQL Database gate. |
| SQL | input (text) | One statement, such as `SELECT name FROM scores WHERE points > ?`. |
| Param 1 | input (text) | Fills the first `?` (or `?1`). Numbers in text become numbers in number columns. Empty is empty text, not NULL. |
| Param 2–8 | input (text), menu | Fill the next seven `?` (or `?2` to `?8`) in order. A `?` after the eighth is NULL. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |
| Error Position | output (integer), menu | Where in SQL the last error is, as the number of characters before it. -1 when the last run worked, or when the error has no one place. See [Finding an error](#finding-an-error). |
| Row Count | output (integer), menu | Rows the statement returned. |
| Changes | output (integer), menu | Rows the statement added, changed, or removed. |
| Last Insert Id | output (integer), menu | The row id of the newest row added through this database. |
| Value | output (text) | The first column of the first result row, as text. Empty when there is none. |

The Param inputs are text, so a statement that needs NULL says `NULL` in its SQL. Named
parameters (`:name`) are NULL here; use SQL Query (Advanced) for them.

### SQL Query (Advanced) (exec)

Runs one SQL statement on a database and writes the result rows to the wired variables.

| Port | Kind | Description |
|---|---|---|
| Database | input (Component) | The Database output of a SQL Database gate. |
| SQL | input (text) | One statement, such as `SELECT name FROM scores WHERE points > ?`. |
| Parameters | input (Component) | An Array Var Ref whose elements fill each `?` in order. Numbers in text become numbers in number columns. |
| Named Parameters | input (Component), menu | A Map Var Ref whose keys fill each `:name`. |
| Column 1 | input (Component) | An Array Var Ref that gets the first result column. NULL becomes 0, empty text, false, or a zero vector or color. Emptied when no rows return. |
| Column 2–4 | input (Component), menu | Array Var Refs that get the second to fourth result columns, in the same way. |
| Row | input (Component), menu | A Map Var Ref that gets the first result row as column name to value. NULL columns are left out; mixed types become text. Emptied when no rows return. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |
| Error Position | output (integer), menu | Where in SQL the last error is, as the number of characters before it. -1 when the last run worked, or when the error has no one place. See [Finding an error](#finding-an-error). |
| Row Count | output (integer) | Rows the statement returned. |
| Changes | output (integer), menu | Rows the statement added, changed, or removed. |
| Last Insert Id | output (integer), menu | The row id of the newest row added through this database. |
| Value | output (text), menu | The first column of the first result row, as text. Empty when there is none. |

Array Vars and Map Vars hold one type of value each. A result column whose values have more
than one type is written as text.

### SQL Execute (exec)

Runs one SQL statement that changes a database, such as INSERT or UPDATE, and outputs how
many rows changed.

| Port | Kind | Description |
|---|---|---|
| Database | input (Component) | The Database output of a SQL Database gate. |
| SQL | input (text) | One statement, such as `UPDATE scores SET points = ? WHERE player = ?`. A `SELECT` runs, but its rows are dropped. |
| Param 1 | input (text) | The same as SQL Query's. |
| Param 2–8 | input (text), menu | The same as SQL Query's. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |
| Error Position | output (integer), menu | Where in SQL the last error is, as the number of characters before it. -1 when the last run worked, or when the error has no one place. See [Finding an error](#finding-an-error). |
| Changes | output (integer) | Rows the statement added, changed, or removed. |
| Last Insert Id | output (integer), menu | The row id of the newest row added through this database. |

For the statements that change tables: `CREATE TABLE`, `INSERT`, `UPDATE`, `DELETE`,
`DROP TABLE`, `ALTER TABLE`, `CREATE INDEX`, and the rest. It has no result outputs: a
`SELECT`, or a write's `RETURNING`, still runs, but its rows are dropped, so read with SQL
Query or SQL Query One. A read inside a write, such as `INSERT ... SELECT` or a subquery in
`UPDATE`, works as it does anywhere. It runs one statement, with the same refusals, limits,
and database time as the other query gates.

### SQL Query One (exec)

Runs one SQL statement on a database and outputs the first eight columns of its first
result row as text.

| Port | Kind | Description |
|---|---|---|
| Database | input (Component) | The Database output of a SQL Database gate. |
| SQL | input (text) | One statement, such as `SELECT name, points FROM scores WHERE id = ?`. |
| Param 1 | input (text) | The same as SQL Query's. |
| Param 2–8 | input (text), menu | The same as SQL Query's. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |
| Error Position | output (integer), menu | Where in SQL the last error is, as the number of characters before it. -1 when the last run worked, or when the error has no one place. See [Finding an error](#finding-an-error). |
| Found | output (boolean) | Whether the statement returned a row. |
| Value 1 | output (text) | The first result row's first column, as text. Empty when it is NULL or missing, or when no row returns. |
| Value 2–8 | output (text), menu | The first result row's second to eighth columns, in the same way. |

The statement runs whole, so add `LIMIT 1` to a query that could match many rows. It then
stays under the result-row limit and, without `ORDER BY`, stops at the first match.

### SQL Query One (Advanced) (exec)

Runs one SQL statement with wired parameters and writes its first result row to the wired
Map Var.

| Port | Kind | Description |
|---|---|---|
| Database | input (Component) | The Database output of a SQL Database gate. |
| SQL | input (text) | One statement, such as `SELECT * FROM scores WHERE name = ?`. |
| Parameters | input (Component) | An Array Var Ref whose elements fill each `?` in order. Numbers in text become numbers in number columns. |
| Named Parameters | input (Component), menu | A Map Var Ref whose keys fill each `:name`. |
| Row | input (Component) | A Map Var Ref that gets the first result row as column name to value. NULL columns are left out; mixed types become text. Emptied when no rows return. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |
| Error Position | output (integer), menu | Where in SQL the last error is, as the number of characters before it. -1 when the last run worked, or when the error has no one place. See [Finding an error](#finding-an-error). |
| Found | output (boolean) | Whether the statement returned a row. |
| Value | output (text), menu | The first column of the first result row, as text. Empty when there is none. |

### SQL Get Row (exec)

Reads the row with Key from a table and writes it to the wired Map Var.

| Port | Kind | Description |
|---|---|---|
| Table | input (Component) | The Table output of a SQL Table gate. |
| Key | input (integer) | The row id of the row to read. |
| Row | input (Component) | A Map Var Ref that gets the row as column name to value. NULL columns are left out; mixed types become text. |
| Found | output (boolean) | Whether a row with Key exists. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |

### SQL Set Row (exec)

Writes the columns in the wired Map Var to the row with Key, adding the row if needed.

| Port | Kind | Description |
|---|---|---|
| Table | input (Component) | The Table output of a SQL Table gate. |
| Key | input (integer) | The row id to write. 0 adds a new row with the next free id. |
| Row | input (Component) | A Map Var Ref of column name to value. Text is converted to each column's type. |
| Saved Key | output (integer), menu | The row id written, which is new when Key is 0. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |

### SQL Delete Row (exec)

Removes the row with Key from a table.

| Port | Kind | Description |
|---|---|---|
| Table | input (Component) | The Table output of a SQL Table gate. |
| Key | input (integer) | The row id of the row to remove. |
| Found | output (boolean) | Whether a row was removed. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |

### SQL Count Rows (exec)

Counts the rows of a table, or only those that match a SQL condition.

| Port | Kind | Description |
|---|---|---|
| Table | input (Component) | The Table output of a SQL Table gate. |
| Where | input (text), menu | A SQL condition such as `points > 10`. Empty counts every row. A condition followed by `GROUP BY`, `HAVING`, `LIMIT`, or another `SELECT` fails, as the count would then not be the number of rows that match. |
| Count | output (integer) | Rows counted. |
| Error | output (text) | Why the last run failed. Empty after a run that worked. |
| Error Position | output (integer), menu | Where in the Where text the last error is, as the number of characters before it. -1 when the last run worked, or when the error has no one place. See [Finding an error](#finding-an-error). |

### SQL Trigger

Fires by itself when rows of a table are added, changed, or removed, and can run a SQL
statement for each of those rows. Use it to open a door when a score changes, to keep a log, or
to count what was sold.

| Port | Kind | Description |
|---|---|---|
| Database | input (Component) | The Database output of a SQL Database gate. |
| Table | input (text), menu | The name of the table to watch, one of those wired to the database. |
| On Insert | input (boolean), menu | Whether to react when rows are added. On at first. |
| On Update | input (boolean), menu | Whether to react when rows are changed. On at first. |
| On Delete | input (boolean), menu | Whether to react when rows are removed. On at first. |
| Columns | input (text), menu | Reacts only to updates that set one of these columns, such as `price, stock`. Empty: to every update. |
| Statement | input (text), menu | One statement to run for each changed row before Exec Out fires, see [below](#run-sql-for-each-changed-row). Empty runs nothing. |
| Exec Out | output (exec) | Fires after rows changed, and after Statement ran for them, worked or failed. |
| Failed | output (boolean) | True when Statement failed for the last change, false when it worked. |
| Event | output (text) | What happened to the rows: `insert`, `update`, or `delete`. |
| Rows | output (integer) | How many rows it happened to. |
| Row ID | output (integer) | The row id of the first of those rows. |
| Error | output (text) | Why the table can't be watched, why Statement failed, or that changes were dropped because too many were waiting. Empty when all is well. |
| Error Position | output (integer), menu | Where in Statement the last error is, as the number of characters before it. -1 when the last run worked, or when the error has no one place. See [Finding an error](#finding-an-error). |

**What sets it off.** Any change made with SQL, SQL Set Row, SQL Delete Row, or the Lua API,
through any SQL Database gate the table is wired to.

- It fires once for each statement that changed rows, not once for each row: **Rows** says how
  many there were. A statement that changes nothing doesn't set it off.
- `INSERT OR REPLACE` removes the old row and adds a new one, so it fires twice: once for
  `delete` and once for `insert`. An upsert counts as what it did to each row.
- Rows that a [foreign key](api.md#foreign-keys) action changes count too, for the gates that
  watch their table.
- An `UPDATE` that sets a column to the value it already had is still an update.
- A failed statement doesn't set it off, except for the rows that `OR FAIL` keeps, and neither
  does anything that is rolled back. What a Lua transaction changes counts once it is committed.
- `DROP TABLE`, `ALTER TABLE`, and `CREATE TABLE ... AS` don't set it off. When `DROP TABLE`
  deletes or changes rows of other tables, the gates that watch those do react.
- Changes to a Map Var from outside, such as by a Map Var Set gate or in the details panel,
  don't set it off: sql can't tell which rows they changed.

**When it fires.** On the next tick, once the change is saved. It fires at most once a tick, so
when several statements ran, it fires for each in turn, in the order they ran.

The table may be made after the gate, renamed, or dropped and made again: the gate watches
whichever table has the name in **Table**, and Error says when there is none. To stop a gate,
delete it, clear its Table, or turn off On Insert, On Update, and On Delete. Removing the wire to
its Database input isn't enough, as the input keeps its last value.

#### Run SQL for each changed row

**Statement** runs on the same database, once for each row that changed. These stand for what
happened to the row:

| Name | Holds |
|---|---|
| `:event` | `insert`, `update`, or `delete` |
| `:old_price` | the row's `price` before the change, or NULL for a new row |
| `:new_price` | the row's `price` after the change, or NULL for a removed row |

Every column has its `:old_` and `:new_` name. For example, to keep a log of prices, make two
tables:

```sql
CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, price INTEGER)
CREATE TABLE price_log (item_id INTEGER, was INTEGER, now INTEGER)
```

Set a SQL Trigger's **Table** to `items`, **Columns** to `price`, turn off **On Insert** and
**On Delete**, and set its **Statement** to:

```sql
INSERT INTO price_log (item_id, was, now) VALUES (:new_id, :old_price, :new_price)
```

Now every price change adds a row to `price_log`:

```sql
INSERT INTO items (name, price) VALUES ('Lamp', 10), ('Chair', 25)
UPDATE items SET price = price + 5
SELECT * FROM price_log   -- 1, 10, 15 and 2, 25, 30
```

- Capital letters don't matter in these names, and a character that can't be in one, such as a
  space, becomes `_`: the column `Unit Price` is `:new_unit_price`. When two columns end up with
  the same name, such as `unit price` and `unit_price`, a Statement that uses it fails until you
  rename one of them.
- `:old_rowid` and `:new_rowid` hold the row id, also in a table without a column for it.
- To run it only for some rows, use `INSERT ... SELECT` with a `WHERE`:

  ```sql
  INSERT INTO price_log (item_id, was, now) SELECT :new_id, :old_price, :new_price WHERE :new_price > :old_price
  ```

- The runs for one change belong together: if the Statement fails for one row, it changes nothing
  for any of them. The change that set it off stays, Exec Out still fires, and **Error** says
  why. To stop a bad change, use a [`CHECK`](api.md#check-constraints) or a
  [foreign key](api.md#foreign-keys).
- A Statement can't use `CREATE`, `DROP`, or `ALTER`.
- A Statement shares the gates' database time, which is enough for a few hundred changed rows. A
  bigger change fails with "query too large". To handle many rows, leave Statement empty and wire
  Exec Out into a SQL Execute gate, which changes them all at once.
- What a Statement changes can set off other SQL Trigger gates, and the gate itself when it writes
  to the table it watches. Such a loop goes on, one round a tick, until you clear Statement or its
  Table.

### SQL Quote Name

Puts Identifier in double quotes for SQL, doubling each double quote inside, so any text
works as a name: `my "table"` becomes `"my ""table"""`. It updates as soon as Identifier
changes.

| Port | Kind | Description |
|---|---|---|
| Identifier | input (text) | A table, column, or index name. Values belong in Parameters instead. |
| Quoted | output (text) | Identifier ready to join into SQL text. Empty when the result would pass 32,768 bytes. |
| Error | output (text) | Why Identifier can't be quoted. Empty when it can. |

Quote names only. A value joined into SQL text can change what the statement does; a value
in Parameters can't.

## Support

A strict subset of SQLite, counted against the features SQLite documents for each area.
The Lua API also runs transaction statements and several statements per call; the gates
run one statement at a time. [Not supported](api.md#not-supported) lists what is missing,
and the sections of the [Lua API](api.md#sql) give the differences.

| Area | Support | Missing |
|---|---|---|
| Queries: `WHERE`, `GROUP BY`, `HAVING`, `ORDER BY`, `LIMIT`, `DISTINCT`, and aliases | 86% | `VALUES` as a query, and `INDEXED BY` |
| Joins | 56% | `RIGHT`, `FULL`, and `NATURAL` joins, and `USING` |
| Subqueries and `WITH` | 90% | `x IN table` |
| Compound selects | 100% | |
| Window functions and `FILTER` | 0% | All |
| Writing: `INSERT`, `UPDATE`, `DELETE`, upserts, and `RETURNING` | 92% | More than one `ON CONFLICT` per statement |
| Tables, indexes, and `ALTER TABLE` | 76% | `WITHOUT ROWID`, `TEMP`, expression and partial indexes, and adding a constraint to a table that exists or removing one |
| Views, `CREATE TRIGGER`, and virtual tables | 0% | All. The [SQL Trigger](#sql-trigger) gate, or [`table:onChange`](api.md#tableonchangecallback) in Lua, does what most triggers are for. |
| Transactions and several statements per call (Lua only) | 88% | `CREATE`, `DROP`, and `ALTER` inside a transaction |
| Constraints: `PRIMARY KEY`, `UNIQUE`, `NOT NULL`, `DEFAULT`, `CHECK`, and foreign keys | 82% | `DEFERRABLE INITIALLY DEFERRED`, generated columns, `COLLATE`, and `ON CONFLICT` in a constraint |
| Types | 50% | `BLOB`, `ANY`, type affinity (tables are strict), and sizes such as `VARCHAR(20)` |
| Collations | 33% | `NOCASE` and `RTRIM` |
| Operators | 90% | Row values and blob literals |
| Core functions | 46% | 27 of 51, such as `printf`, `format`, and `changes`, and `iif` with other than 3 arguments |
| Aggregates | 90% | `ORDER BY` inside a call |
| Math functions | 100% | |
| Date functions (with lib_datetime) | 85% | The `ceiling`, `floor`, and `end of` modifiers, and `%G`, `%g`, `%U`, and `%V` |
| JSON functions (with json) | 79% | `json_array_insert`, `json_each`, `json_tree`, JSONB, and JSON5 |
| Pragmas and admin statements | 0% | All |

Not in SQLite: [regular expressions](api.md#regular-expressions) (with the
[Regex](../../regex/docs/README.md) mod), [`uuid`, `uuid7`, and `ulid`](api.md#ids) (with the
[ID Library](../../lib_id/docs/README.md)), [`compress` and `uncompress`](api.md#compression)
(with the [Pack Library](../../lib_pack/docs/README.md)), the `BOOLEAN`, `VECTOR`, and
`COLOR` types, and the [storages](#storage): Map Vars, SQL Table Storage bricks, Lua memory,
and [compressed pages](#compressed-pages).

## Limits and budgets

| Limit | Value | Over it |
|---|---|---|
| Rows visited per statement | 50,000 | the statement fails with "query too large" and changes nothing |
| Result rows per statement | 10,000 | "query too large" |
| Database time per tick, all gates and table checks together | 4 ms | later gates wait for the next tick; a statement that runs out of time runs once more with the whole 4 ms, then fails with "query too large" |
| Rows added, changed, or removed per statement, by foreign key actions too | 50,000 | "query too large" |
| Regex steps per statement, all rows together | 200,000, and at most 12,000 per millisecond of the statement's time | "query too large" |
| One text value, a parameter's included, or the result of `\|\|`, `replace`, `group_concat`, `strftime`, `compress`, `uncompress`, or a JSON function | 32,768 bytes | "string or blob too big" |
| Text in one statement's result, all cells together | 1 MiB | "query too large" |
| Text in the arguments of one function call | 256 KiB | "query too large" |
| Arguments of one function call | 127 | "too many arguments on function" |
| Nesting in one expression: parentheses, function calls, `CASE`, `NOT` | 256 levels | "expression nested too deeply" |
| Subqueries nested in one statement | 32 levels | "subqueries nested too deeply" |
| `WITH` tables that read each other, one inside the next | 32 levels | "WITH tables read each other too deeply" |
| Rows of one recursive `WITH` table | 10,000, the result rows limit | "query too large" |
| `SELECT`s of one compound select | 500 | "too many terms in compound SELECT" |
| `db:transaction` levels and savepoints, one inside the next | 32 | "transactions nested too deeply" |
| Time a transaction opened with `BEGIN` or `SAVEPOINT` goes without a statement | 10 seconds (`maxIdleTime`) | it rolls back, and the next statement fails with "the transaction was rolled back" |
| Arrays and objects inside each other in JSON, read or made by a JSON function | 512 levels | reading: "malformed JSON"; making: "JSON is nested more than 512 levels deep" |
| Levels of one expression's tree, one per operator in `1 + 1 + 1` | 1,000 | "Expression tree is too large" |
| Terms and operators in one statement | 32,768 | "statement too large" |
| Tables in one `SELECT`, joins included | 8 | "too many tables in one SELECT" |
| Terms joined by `AND` in one `WHERE` or `ON` | 64 | "too many AND terms" |
| SQL Table gates of one SQL Database gate | 32 | "too many tables" |
| Columns of a table, and of one key or index | 64 | "too many columns" |
| Indexes of a table, `UNIQUE` and `PRIMARY KEY` constraints included | 8 | "too many indexes" |
| Foreign keys of a table | 8 | "too many foreign keys" |
| Rows that point at each other in a chain, for one `ON DELETE` or `ON UPDATE` action to follow | 1,000 | "too many levels of trigger recursion" |
| Regex pattern length | 4,096 characters | error |
| Text a regex reads | 32,768 bytes | error |
| One row, encoded | 32,699 bytes | "row too large" |
| Rows per table | 50,000 | "table too large" |
| Row id of an `AUTOINCREMENT` table, the highest it has given out included | 9,007,199,254,740,991 | "database or disk is full" |
| One table's Map Var | 4 MiB of text in at most 4,097 entries: the header and up to 4,096 pages of about 8 KB | "table too large": a statement that would pass it fails, and a Map Var past it reads as not a table until it is smaller |
| One table's SQL Table Storage brick | 4 MiB of text, as for a Map Var: the header and up to 511 pages of about 8 KB | "table too large" |
| One compressed table | 4 MiB of text once decompressed, and 32,700 bytes per page | "table too large"; a page that decompresses to more is counted as unreadable and kept as it is |
| Text in a table kept in a Map Var or a SQL Table Storage brick | valid UTF-8, as a text field holds | "can't write table scores: a row would hold text that isn't UTF-8, which its storage can't keep; store such text as hex()" |
| SQL Table gates of one owner kept up to date | 256, 64 for a restricted owner and for PUBLIC while `enforceLimits` is on | the gate's outputs aren't updated, and its Error says why |
| SQL Database gates of one owner kept up to date | 64, 16 for a restricted owner and for PUBLIC while `enforceLimits` is on | the same |
| SQL Trigger gates of one owner that work | 256, 64 for a restricted owner and for PUBLIC while `enforceLimits` is on | the gate doesn't fire, and its Error says why |
| Changes that wait for one SQL Trigger gate or Lua callback | those of 1,000 statements, and 100,000 rows | the newest are dropped, and the gate's Error says of how many statements |
| Changes that wait for all SQL Trigger gates and Lua callbacks together | those of 50,000 statements, each counted for every gate and callback it waits for, and 500,000 rows | the same, for the gates with more than 100 statements or 1,000 rows waiting |

The rows-visited limit counts every row a statement reads, those of the `SELECT` in
`INSERT ... SELECT` and `CREATE TABLE ... AS` and of the `FROM` tables in `UPDATE ... FROM`
included, and the rows they add or change count toward the rows-changed limit, as do the rows
a [foreign key](api.md#foreign-keys)'s actions change. A lookup on the row id, a `UNIQUE`
column or an indexed column reads only the matching rows, so it stays fast in a large table.
`IN (SELECT ...)` can be such a lookup too (see [Queries](api.md#queries)). Anything else reads
the whole table.

Subqueries and `WITH` tables count toward the same limits as the statement they are in. A
subquery that reads no column of the query around it runs once. A correlated one runs again
for each row of that query, so `(SELECT count(*) FROM b WHERE b.x = a.x)` over 1,000 rows
of `a` and 1,000 of `b` visits a million rows and fails, unless `b.x` has an index. In a
`SELECT`, where no table changes, a row that gives the outer columns a subquery reads the
same values as an earlier row reuses that run's result (for a subquery that reads at most 8
outer columns, and for up to 1,024 sets of values and 1 MiB of results per subquery), so
1,000 rows of `a` with 10 values of `a.x` visit 10,000 rows of `b`.

A `WITH` table is worked out once per statement, however many times the query reads it, or
once for each row of the query around it when it reads that query's columns. A recursive
one counts its rows and their text as a result does.

### Change the limits

Hosts change some of these limits for the whole server with the **SQL Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Gate Time Per Tick | 4 ms | Database time of each tick all SQL gates and table checks together may use. |

## More

- [Lua API](api.md): the engine for server Luau, and how other mods use the same tables. It
  also lists the SQL subset.

## Tests

Run the in-game tests from chat with `$ require("@lib_helpers/server/api").test("sql")` (see
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests)). The
[tests README](../tests/README.md) covers the development tests.

## Credits

The mod is under the MIT License, like the rest of the repo.

- The dialect and its results follow [SQLite](https://sqlite.org), whose authors dedicated
  it to the public domain and put a blessing in place of a license
  ([SQLite's copyright page](https://sqlite.org/copyright.html)): STRICT typing, the
  affinity rules, the order of values, LIKE and GLOB, how numbers print, the JSON
  functions, and error messages such as `near "x": syntax error`. A few routines are ported
  from SQLite's C source: the UTF-8 reader from `READ_UTF8` in `utf.c` and `round()` from
  `roundFunc` in `func.c` (both in `server/db_functions.luau`), and the compensated sum of
  `sum()` and `total()` from `kahanBabuskaNeumaierStep` in `func.c` (in
  `server/db_compile.luau`). The math functions follow `mathFunc`, `logFunc`, and their
  neighbors in `func.c`. The date and time functions in `server/db_dates.luau` are ported
  from `date.c` (its parsing, its calendar math, the modifiers, and the output of each
  function), and `json_error_position` in `server/db_json.luau` from
  `jsonTranslateTextToBlob` and `json5Whitespace` in `json.c`.
- `json_patch` applies a merge patch as [RFC 7396](https://www.rfc-editor.org/rfc/rfc7396)
  (IETF Trust) describes it, in the order SQLite does.
- `asinh`, `acosh`, and `atanh` in `server/db_functions.luau` use the formulas of
  `s_asinh.c`, `e_acosh.c`, and `e_atanh.c` from [fdlibm](https://www.netlib.org/fdlibm/)
  (Sun Microsystems), under Sun's permission notice. The notice is in
  [`LICENSES/fdlibm.txt`](../LICENSES/fdlibm.txt) and above those functions.
- Parts of the mod call other mods of this repo and copy none of their code: JSON text goes
  through the [JSON](../../json/docs/README.md) mod, `REGEXP` and the `regexp_` functions
  through [Regex](../../regex/docs/README.md), compressed pages, `compress()`, and
  `uncompress()` through the [Pack Library](../../lib_pack/docs/README.md) (zlib data in
  Z85), the `localtime` and `utc` modifiers through the
  [Date Time Library](../../lib_datetime/docs/README.md)'s time zones, and `uuid()`,
  `uuid7()`, and `ulid()` through the [ID Library](../../lib_id/docs/README.md) (UUIDs as
  [RFC 9562](https://www.rfc-editor.org/rfc/rfc9562) lays them out, and ULIDs as the
  [ULID specification](https://github.com/ulid/spec) does). Each of those mods credits the
  code and data it uses.
- Test data:
  - Reference answers from [SQLite](https://sqlite.org) (public domain), through Python's
    `sqlite3` module ([CPython](https://github.com/python/cpython), Python Software
    Foundation License Version 2) and SQLite's `sqlite3` command line tool.
  - The row checksums in `tests/` use [FNV-1a](http://www.isthe.com/chongo/tech/comp/fnv/)
    (Glenn Fowler, Landon Curt Noll, and Kiem-Phong Vo, public domain).
