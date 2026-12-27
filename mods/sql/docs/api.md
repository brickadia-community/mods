# Lua API

The SQL engine is plain Luau, in [`server/database.luau`](../server/database.luau) and the
`server/db_*.luau` parts it builds, and [`server/api.luau`](../server/api.luau) adds the
functions that find the tables behind the gates. The gates use it, and other mods require the
same table as `@sql/server/api` (see [Use it from your mod](README.md#use-it-from-your-mod)):

```luau
local Sql = require("@sql/server/api")
local db = Sql.attach(component) -- a SQL Database gate wired into one of your gates
local rows = db:query("SELECT player, points FROM scores WHERE points > ?", { 10 })
for _, r in rows do
    print(r.player, r.points)
end
```

Each table lives in a Map Var or a SQL Table Storage brick, so every mod that uses it reads
and writes the same rows, and every statement first picks up the changes others made.

A content reload of sql runs your mod again too, so your scripts require the new table
and get the new code.

## Tables behind gates and storage bricks

### `Sql.attach(component, options?)`

Returns a database over the tables behind `component`, or `nil` and a reason.

- `component`: a SQL Database gate (all the SQL Table gates wired to it), a SQL Table gate (its one
  table), or a Map Var or SQL Table Storage brick (one table, whatever its name).
- `options`: limits such as `{ maxScan = number?, maxTime = number? }`, see
  [Options and budgets](#options-and-budgets).

The same component returns the same database object until a content reload of sql's
engine, which makes a new one. The tables are found again on every statement, so rewiring
takes effect at once.

```luau
local db, why = Sql.attach(gate.Database)
if not db then
    warn(why) -- "nothing is wired", or "not a SQL Database gate, SQL Table gate, Map Var or ..."
    return
end
```

### `Sql.tablesOf(databaseGate)`

Returns the list of SQL Table gates wired to a SQL Database gate's Database output.

### `Sql.storageOf(tableGate)`

Returns the Map Var or SQL Table Storage brick wired into a SQL Table gate's Storage, or
`nil`.

### `Sql.tableName(component, cached?)`

Returns the name of the table in a SQL Table gate's storage, a Map Var, or a SQL Table Storage
brick, or `nil` when it holds none. With `cached` true it answers from the last read when
nothing has marked the storage stale, which is cheaper for a large Map Var that is asked often.

### `Sql.storageFor(component)`

Returns the storage object over a Map Var or a SQL Table Storage brick (see
[Storages](#storages)). It is made once per component.

### `Sql.isStorage(component)`

Returns whether a component can hold a table: a Map Var or a SQL Table Storage brick.

### `Sql.hasPack()`

Returns whether the [Pack Library](../../lib_pack/docs/README.md) is loaded, which
[compressed pages](#compressed-pages) need.

### `Sql.typeName(component)`

Returns a component's type name, such as `"MapVar"`, `"sql:table"` or `"sql:table_storage"`,
or `nil`.

### `Sql.forget(component)`

Drops what sql keeps for a component: its database object, the storage over it, and what
was read from that storage. Call it when your mod deletes a gate or storage brick it attached
to. sql also drops these now and then for components that are gone, as more are attached.

### `Sql.cached()`

Returns how many entries sql keeps, as a table of counts: `databases` (database
objects of components), `storages` (storages over Map Vars and SQL Table Storage bricks),
`states` (what was read from them), and for its gates `tableGates`, `databaseGates`,
`triggerGates` (SQL Trigger gates that watch a table), `heldGates` (SQL Table, SQL Database, and
SQL Trigger gates past their owner's cap, not kept up to date),
`orphans` (Map Vars of deleted or rewired SQL Table gates, dropped on the next tick), and
`loading` (tables still being read).
Use it to check that your mod calls `Sql.forget` for what it deletes: the counts go back
down once the components are gone.

## Open a database without gates

### `Sql.open(spec, options?)`

A database of one table in one storage.

- `spec.storage`: a Map Var, a SQL Table Storage brick, or a [storage](#storages).
- `spec.name`: optional. While the storage is empty, `CREATE TABLE` of this name fills it;
  without a name, `CREATE TABLE` of any name does.
- `spec.compress`: optional. `true` stores the table's pages compressed from its next write
  on, `false` stores them plain, and `nil` keeps them as they are (see
  [Compressed pages](#compressed-pages)).

```luau
local db = Sql.open({ storage = mapVar })
db:exec("CREATE TABLE IF NOT EXISTS visits (player TEXT PRIMARY KEY, count INTEGER DEFAULT 0)")
```

### `Sql.memory(options?)`

A database whose tables live in Lua memory. `CREATE TABLE` makes a new storage each time.
Useful for scratch data and tests.

### `Sql.new(provider, options?)`

A database over any set of storages.

- `provider.slots()`: returns a list of
  `{ storage = storage, name = string?, any = boolean?, compress = boolean? }`. It is called
  once per statement. A slot with `name` takes `CREATE TABLE` of that name while it is empty,
  a slot with `any = true` takes any name, and `compress` is as for `Sql.open`.
- `provider.create(name)`: optional. Returns a new slot for `CREATE TABLE name` when no empty
  slot fits, or `nil`.

```luau
local slots = {
    { storage = Sql.storageFor(scoresVar), name = "scores" },
    { storage = Sql.storageFor(teamsStorageBrick), name = "teams", compress = true },
}
local db = Sql.new({ slots = function() return slots end })
```

## Run statements

Every method takes SQL text, optional parameters, and optional per-call options. The text
holds one statement, or [several](#several-statements) separated by semicolons. Each
statement is atomic: when it fails, every change it made is undone.
[Transactions](#transactions) run several statements as one.

### `db:exec(sql, params?, opts?)`

Runs a statement and returns a result table:

| Field | Value |
|---|---|
| `columns` | the result column names (empty for statements that return no rows; a `RETURNING` clause gives an `INSERT`, `UPDATE` or `DELETE` its columns) |
| `rows` | a list of rows, each a table of column name to value, with NULL as `nil` |
| `values` | the same rows as lists in column order, with NULL as `Sql.NULL` |
| `changes` | rows added, changed, or removed |
| `lastInsertId` | the row id (an `integer`) of the newest row added through this database object |
| `results` | with [several statements](#several-statements) only: every statement's result, in this form, in order |

Raises an error with the message on failure.

```luau
local res = db:exec("INSERT INTO scores (player, points) VALUES (?, ?)", { "ExamplePlayer", 10 })
print(res.changes, res.lastInsertId) -- 1  1
```

### `db:query(sql, params?, opts?)`

Returns `rows, columns`, the same as `exec`'s `rows` and `columns`. Raises on failure.

```luau
local rows = db:query("SELECT player FROM scores ORDER BY points DESC LIMIT 3")
```

### `db:try(sql, params?, opts?)`

Never raises. Returns `true, result` or `false, message, position`. Here `result` is the raw
form: `columns`, `data` (rows as lists, NULL as `Sql.NULL`, or `nil` for statements that
return no rows), `changes`, `lastInsertId`, `kind` (`"select"`, `"insert"`, `"createTable"`,
`"begin"` and so on), `scanned` (rows visited), and with several statements `results`.

```luau
local ok, res = db:try("SELECT count(*) FROM scores")
if ok then
    print(res.data[1][1])
else
    print("failed: " .. res)
end
```

`position` is where in `sql` the error starts, counted in bytes from 1, so you can pass it to
`string.sub` to show the player what to fix. It is `#sql + 1` when the text ends too early, and
`nil` when the error has no one place, such as a failed constraint or a limit. With
[several statements](#several-statements) it counts from the start of the whole text.

```luau
local sql = "SELECT nme FROM scores"
local ok, message, position = db:try(sql)
if not ok and position then
    print(message .. " at: " .. string.sub(sql, position))
end
```

The logic gates' **Error Position** counts characters from 0 instead, to match the game's text
gates. Long messages have line breaks in them, so they fit on a text display.

### `db:run(sql, params?, opts?)`

Like `try`, but raises the error as a table `{ dbError = message, position = position }`.
`Sql.errorText(e)` turns any raised value into its message, and `Sql.errorPosition(e)` gives
its position, or `nil`.

### `db:tableNames()`

Returns the names of the tables the database can see.

### `db:table(name, opts?)`

Returns a handle for keyed access by row id. `opts` are the statement limits each method
runs with, see [Options and budgets](#options-and-budgets). Any text works as `name` and as
the column names in `values`: the handle quotes them.

| Method | Does | Returns |
|---|---|---|
| `t:get(id)` | reads one row | the row (column name to value), or `nil` |
| `t:set(id, values)` | updates the row with `id`, or adds it; `id` `nil` or `0` adds a row with the next id | the row id |
| `t:delete(id)` | removes the row | whether a row was removed |
| `t:count(where?)` | counts rows, all or those matching a SQL condition | an `integer` |

```luau
local scores = db:table("scores")
local id = scores:set(nil, { player = "ExamplePlayer", points = 3 })
scores:set(id, { points = 4 })
print(scores:get(id).points, scores:count("points > 2"))
scores:delete(id)
```

### `table:onChange(callback)`

Calls `callback(event, rows)` after rows of the table changed, and returns a function that stops
it. Any change counts that would set off a [SQL Trigger](README.md#sql-trigger) gate: from the
gates, from your mod, and from other mods.

```luau
local stop = db:table("scores"):onChange(function(event, rows)
    for _, row in rows do
        if event == "insert" then
            print(row.new.player .. " is new")
        elseif event == "update" then
            print(row.new.player, row.old.points, row.new.points)
        else
            print(row.old.player .. " is gone")
        end
    end
end)
db:exec("UPDATE scores SET points = points + 1") -- the callback runs on the next tick
```

Call `stop()` when you no longer need it. No callback runs after that, also not for changes
that were waiting.

- `event` is `"insert"`, `"update"`, or `"delete"`, and `rows` is a list with one table for each
  changed row:

  | Field | Value |
  |---|---|
  | `id` | the row id (an `integer`), after the change |
  | `oldId` | the row id before the change, only when an update changed it |
  | `old` | the row before the change (column name to value, with NULL as `nil`), or `nil` for an insert |
  | `new` | the row after the change, in the same form, or `nil` for a delete |

- The callback runs on the next tick, once the change is saved, and once for each statement, not
  for each row. A statement that did several things, such as `INSERT OR REPLACE`, gives a call for
  each event. Failed statements give none, except for the rows that `OR FAIL` keeps, and neither do
  changes that are rolled back. A transaction's come when it commits, statement by statement.
- Each callback gets tables of its own, so it may change them. It runs in a task of its own: it can
  wait, and an error in it goes to the log and leaves the others alone.
- A callback gets all the rows of a statement at once. For tens of thousands of rows, making that
  list takes many milliseconds.
- A callback may change tables, also the one it is for. Its own changes come back to it on the tick
  after, so make sure that it stops at some point.
- It follows the table's name, so it also works for a table that is made later, and it goes on when
  the table is dropped and made again. After `ALTER TABLE ... RENAME`, it waits for a table with the
  old name.
- Changes to a Map Var from outside aren't reported (see
  [Changes from outside](#changes-from-outside)).
- When your mod reloads or unloads, its callbacks stop by themselves. A callback also stops when
  the gate or storage brick that its database was opened on is deleted.
- When a callback falls behind by 1,000 statements or 100,000 rows, the newest changes are dropped,
  and the log says so.

### Several statements

Text with several statements separated by semicolons runs them in order, as SQLite does:

```luau
local res = db:exec([[
    BEGIN;
    UPDATE scores SET points = points - 5 WHERE player = 'ExampleOne';
    UPDATE scores SET points = points + 5 WHERE player = 'ExampleTwo';
    COMMIT;
    SELECT player, points FROM scores ORDER BY points DESC
]])
print(#res.results, res.rows[1].player) -- 5 statements; the last one's rows
```

- The result is the last statement's, with `results`, every statement's result in order.
- The first statement that fails stops the call, and the rest don't run. It undoes only its
  own changes: what the statements before it did stays done, committed unless a
  transaction they opened is still open. Here, a failed `UPDATE` leaves the transaction
  open, and the next call can `COMMIT` or `ROLLBACK` it.
- A semicolon inside a string, a quoted name, or a comment doesn't end a statement. Empty
  statements (`;;`) are skipped; text with no statement at all fails with "empty statement".
- Every statement gets the same `params`. Each numbers its own `?` from 1, as SQLite
  prepares each statement on its own, so named parameters (`:name`) are the way to share
  values between them.
- The statements share the call's `maxTime`, which is checked before each one. Their
  results together hold at most `maxResult` rows and `maxResultBytes` of text: the
  statement that would pass either fails with "query too large: the results of one call
  hold more than ..." and is undone. Each has the other limits on its own.
- A call holds at most 10,000 statements (`Sql.limits.statements`): more fail with "too
  many statements in one call" before any runs.
- The logic gates run one statement each: several in one gate query fail.

### Parameters

`params` is a table. Its list part fills `?` in order and `?N` by number, from `?1` to
`?32766` as in SQLite. Its string keys fill `:name`, `@name` and `$name`, keyed with or
without the sign:

```luau
db:exec("UPDATE scores SET points = points + :n WHERE player = :p", { n = 1, p = "ExamplePlayer" })
```

So `:p` and `@p` read the same key, where SQLite has two parameters. A named parameter
that the table doesn't name takes the list entry of its number, and a name that comes again
keeps its number, as in SQLite: in `:a, :a, ?` the `?` is 2.

A `nil` or `Sql.NULL` parameter is NULL. `false` is false, both by position and by
name.

### Options and budgets

`opts` (per statement) and `options` (per database) take these fields. The defaults are in
`Sql.defaults`:

| Option | Default | Meaning |
|---|---|---|
| `maxScan` | 50,000 | rows a statement may visit, its subqueries' included |
| `maxResult` | 10,000 | result rows (and groups) a statement may return; each subquery's rows on their own, and `RETURNING`'s; the `SELECT`s of a compound select together, and the results of a call's [several statements](#several-statements) together |
| `maxWrite` | 50,000 | rows a statement may add, change, or remove |
| `maxTime` | 5,000 | milliseconds a statement may run, reading changed storage included; `math.huge` for none |
| `maxLikeSteps` | 10,000,000 | `LIKE` and `GLOB` matching steps per statement; each range of a `GLOB` set counts as a step |
| `maxRegexSteps` | 200,000 | regex steps per statement, all rows together |
| `maxResultBytes` | 1,048,576 | bytes of text in a statement's result, all cells together; as with `maxResult`, the `SELECT`s of a compound select together, and the results of a call's several statements together |
| `maxReadTime` | 4 | milliseconds a read outside a statement (`Sql.inspect`, `Sql.tableName`, `db:tableNames()`) may decode before it stops; the next read goes on from there |
| `timeZone` | `"UTC"` | the time zone of the `localtime` and `utc` date modifiers: a zone name such as `"Europe/Paris"` or an offset such as `"+05:30"`, as the [Date Time Library](../../lib_datetime/docs/README.md) reads them (per database only; the gates' databases use UTC) |
| `maxIdleTime` | 10,000 | milliseconds a transaction opened with `BEGIN` or `SAVEPOINT` may go without a statement before it rolls back (per database only; see [Transaction statements](#transaction-statements)); `math.huge` for none |
| `oneStatement` | `false` | `true` runs the call as a logic gate does: one statement, no transaction statements, and none while a transaction opened by a statement is open on the database (per call only) |
| `checkResult` | none | `function(result)`, called with the result of each statement that changed rows, with result rows (`RETURNING`) or without, before its changes are kept: when it returns text, the statement fails with that text and changes nothing; not called for a statement inside a transaction (per call only) |

A statement over any limit fails with "query too large" and changes nothing. The time limit
is checked while the statement runs, its subqueries included: every few hundred rows (sooner
the more result columns, `ORDER BY` and `GROUP BY` terms, and aggregates each row takes),
every run of a subquery, and after every few function calls, `||`, `LIKE`, and `REGEXP`
matches, and texts read as numbers (sooner the more text they read), so it stops close to `maxTime` even when one row is slow. Reading
the SQL text counts too, so a long statement stops close to `maxTime` before it starts to
run.
`LIKE` and `GLOB` count a step per byte of text even when the pattern needs no
backtracking. The regex budget shrinks to fit `maxTime`: 12,000
steps per millisecond, at least 1,000, which keeps one statement's regex work inside its
time limit. The gates give each statement what is left of their shared 4 ms per tick, and
at least 0.25 ms; one that runs out of time gets one more try with the whole 4 ms.

Text values, parameters included, and the results of `||`, `replace`, `regexp_replace`,
`group_concat`, `strftime`, `compress`, `uncompress`, and the JSON functions, can be up to
32,768 bytes. Longer fails with "string or blob too big": a statement is refused when a parameter it reads
holds longer text, as SQLite refuses to bind it, and nothing is cut short.

A table changed from outside is read again inside the next statement and counts against its
time. A large table rewritten whole may take longer to decode than one statement has: the
statement fails with "query too large", the decoding goes on from where it stopped in the
next statement, and the table answers again once it has been read through.

### Statement and table limits

These limits keep the work a statement does in line with its size. They are fixed, and
listed in `Sql.limits`:

| Field | Value | Over it |
|---|---|---|
| `sources` | 8 | tables in one `SELECT`, joins included: "too many tables in one SELECT" |
| `conjuncts` | 64 | terms joined by `AND` in one `WHERE` or `ON`: "too many AND terms" |
| `columns` | 64 | columns of a table, and of one key or index: "too many columns" |
| `indexes` | 8 | indexes of a table, `UNIQUE` and `PRIMARY KEY` constraints included: "too many indexes" |
| `foreignKeys` | 8 | [foreign keys](#foreign-keys) of a table: "too many foreign keys" |
| `args` | 127 | arguments of one function call: "too many arguments on function" |
| `argBytes` | 262,144 | bytes of text the arguments of one function call hold together: "query too large" |
| `nodes` | 32,768 | terms and operators in one statement: "statement too large" |
| `depth` | 1,000 | levels of one expression's tree, where `1 + 1 + 1` has one per `+`, subqueries included: "Expression tree is too large" |
| `compound` | 500 | `SELECT`s of one compound select: "too many terms in compound SELECT" |
| `terms` | 2,000 | terms of one `ORDER BY` or `GROUP BY`: "too many terms in ORDER BY clause" (or `GROUP BY`) |
| `statements` | 10,000 | statements of one call with [several statements](#several-statements): "too many statements in one call" |
| `subqueries` | 32 | levels of `SELECT` nested inside one statement: "subqueries nested too deeply"; also how deep `WITH` tables may read each other: "WITH tables read each other too deeply" |
| `tables` | 32 | tables of one database: "too many tables" |
| `transactions` | 32 | levels of [`db:transaction`](#transactions) and savepoints together, one inside the next, the transaction's own level included: "transactions nested too deeply" |

## Transactions

A transaction runs several statements as one: until it commits, other database objects
don't see its changes, and a rollback undoes all of them. Open one with SQL statements, as
in SQLite, or with `db:transaction(fn)`, which commits when a function returns. Both work
on the same levels, so they mix.

### Transaction statements

```luau
db:exec("BEGIN")
db:exec("UPDATE scores SET points = points - ? WHERE player = ?", { 5, "ExampleOne" })
db:exec("SAVEPOINT bonus")
db:exec("UPDATE scores SET points = points + 50 WHERE player = ?", { "ExampleTwo" })
db:exec("ROLLBACK TO bonus") -- undoes the bonus only
db:exec("COMMIT")
```

| Statement | Does |
|---|---|
| `BEGIN [DEFERRED \| IMMEDIATE \| EXCLUSIVE] [TRANSACTION]` | opens a transaction. The three kinds work the same here. Inside another, it fails with "cannot start a transaction within a transaction". |
| `COMMIT [TRANSACTION]`, `END [TRANSACTION]` | writes every change, and ends the transaction and its savepoints. With none open: "cannot commit - no transaction is active". |
| `ROLLBACK [TRANSACTION]` | undoes every change and ends the transaction. With none open: "cannot rollback - no transaction is active". |
| `SAVEPOINT name` | opens a savepoint inside the transaction. Outside one, it opens the transaction too. Names can repeat; any letter case matches. |
| `RELEASE [SAVEPOINT] name` | ends the newest savepoint of that name and those opened after it, and keeps their changes in the one around them. Releasing the savepoint that opened the transaction commits it. With no such savepoint: "no such savepoint: name". |
| `ROLLBACK [TRANSACTION] TO [SAVEPOINT] name` | undoes what changed since the newest savepoint of that name and ends the savepoints opened after it. That one stays open, and so does the transaction. |

- The transaction stays open across calls and ticks, on this database object only. Its
  statements see its changes. Storages are written only when it commits, one write per
  table (see [Rules for both](#rules-for-both) for what a commit checks first).
- A statement that fails inside it undoes only itself, and the transaction stays open. A
  broken `UNIQUE`, `NOT NULL`, or `CHECK` constraint under `OR ROLLBACK` rolls back the
  whole transaction, as in SQLite. A broken [foreign key](#foreign-keys) doesn't.
- When nothing runs a statement in it for `maxIdleTime` (10 seconds, see
  [Options and budgets](#options-and-budgets)), it rolls back, and the next statement of
  the database fails with "the transaction was rolled back: no statement ran in it for
  10000 ms" once (a `BEGIN` starts a new transaction instead). A database object that is
  dropped with a transaction open keeps it, and its locks, until then; `ROLLBACK` before
  dropping it.
- A content reload of sql rolls back every open transaction, with "the transaction was
  rolled back: sql was reloaded". A world unload ends Luau with nothing of an open
  transaction written. A content reload of another mod alone doesn't end its
  transactions: the idle limit does.
- A `COMMIT` that fails, such as for "changed outside the transaction" or a table over its
  limits, ends the transaction with nothing written (see [Rules for both](#rules-for-both)).
- `CREATE`, `DROP`, and `ALTER` fail inside a transaction.
- The logic gates don't run transaction statements, and while a transaction opened by a
  statement is open on a database object, gate statements on that same object fail with
  "database is locked". Gates on other objects see the rules below.

### `db:transaction(fn)`

Runs `fn(db)` with every statement it runs on `db` in one transaction. When `fn` returns,
the transaction commits and `transaction` returns what `fn` returned. When `fn` raises,
every change is undone and `transaction` raises the same error.

```luau
db:transaction(function(db)
    db:exec("UPDATE scores SET points = points - ? WHERE player = ?", { 5, "ExampleOne" })
    db:exec("UPDATE scores SET points = points + ? WHERE player = ?", { 5, "ExampleTwo" })
end)

local ok, err = pcall(db.transaction, db, function(db)
    local gone = db:exec("DELETE FROM scores WHERE team = ?", { "red" }).changes
    if gone > 10 then
        error("that's most of the team") -- nothing was deleted
    end
    return gone
end)
```

- Statements inside see the changes made before them. The storages are written only when
  the transaction commits, so gates, other mods, and the details panel see none of the
  changes before then.
- `fn` runs in one go. A yield inside it, such as `task.wait()`, raises "a transaction
  can't wait or yield", and the transaction rolls back. Nothing else runs while it is open.
- A statement that fails inside undoes only itself: with `db:try`, `fn` can go on, and the
  rest still commits. `OR ROLLBACK` works as `OR ABORT` here.
- `db:transaction` inside `fn` joins the transaction: its changes commit with the outer
  one. When its function raises, only the changes made inside it are undone, and the error
  goes on to the outer function. Inside a transaction opened with `BEGIN` or `SAVEPOINT`,
  it is a level of that one in the same way: its changes commit or roll back with it.
- Transaction statements fail inside `fn` with "BEGIN, COMMIT, ROLLBACK, SAVEPOINT, and
  RELEASE can't run inside db:transaction".

### Rules for both

- Levels, `db:transaction` calls and savepoints together, nest at most 32 deep
  (`Sql.limits.transactions`): one more raises "transactions nested too deeply" and changes
  nothing.
- While the transaction is open, another database object over the same Map Vars (one from
  `Sql.open`, say) fails with "database is locked" on a table the transaction has changed,
  from its first change to the table until the transaction ends. Other tables stay open to
  it. `Sql.inspect` and the SQL Table gate's Row Count leave out rows that aren't
  committed.
- Each statement keeps its own limits (see [Options and budgets](#options-and-budgets)).
  The rows a transaction changes in one table must stay within the table limits, and the
  commit has the database's `maxTime` (`COMMIT`'s own, for the statement).
- A transaction's levels together hold changes to at most 100,000 rows of one table (twice
  `Sql.tableLimits.rows`). Each level counts a row it changed once, and not a row it added
  and then deleted. The statement that would pass this fails with "query too large: the
  transaction holds changes to more than 100000 rows of table ..." and is undone; the
  transaction stays open.
- Undoing a level (`ROLLBACK TO`, or a `db:transaction` function that raises) and joining
  one to the level around it (`RELEASE`, or a function that returns) have the statement's
  `maxTime`, and the database's for a function. One that runs out of it rolls back the
  whole transaction and fails with "the transaction was rolled back: query too large: it
  ran longer than ... ms". Until a `db:transaction` function running inside it returns,
  each statement it runs fails the same way.
- Before writing any table, a commit checks every table it writes: its row and byte limits,
  the pages it needs against the pages its storage holds, and that the storage still
  exists. When one fails, nothing is written. When a storage refuses its write after that,
  such as the game rejecting a Map Var write, the commit fails, and the tables written before
  it are put back as they were. If one can't be put back, the error names it.
- When something writes a changed table's Map Var some other way while the transaction is
  open, the commit fails with "changed outside the transaction" and writes nothing.

## Values

| SQL type | Lua value | Type names accepted |
|---|---|---|
| INTEGER | an `integer` (`5i`, `integer.create(5)`) | `INTEGER`, `INT` |
| REAL | a `number` | `REAL`, `FLOAT`, `DOUBLE` |
| TEXT | a `string` | `TEXT` |
| BOOLEAN | `true` / `false` | `BOOLEAN`, `BOOL` |
| VECTOR | a `Vector3` | `VECTOR` |
| COLOR | a `Color` | `COLOR` |
| NULL | `nil` in `rows`, `Sql.NULL` in `values` and `data` | |

Every column needs one of these type names. Typing follows SQLite `STRICT` tables. A value
is converted to its column's type when that loses nothing, and is an error otherwise:

- `"12"` and `12.0` store as `12` in an INTEGER column, but `"12abc"` and `12.5` are errors.
- Numbers store as their text in a TEXT column: `5i` as `'5'`, and a plain Lua `5` (a REAL)
  as `'5.0'`.
- `1`, `0`, `"true"` and `"false"` store in a BOOLEAN column.

A plain Lua number is a REAL. Pass an `integer` where the integer type matters, such as in
`typeof(?)`.

As in SQLite, a REAL that isn't a number (NaN, from `1e999 - 1e999` or a NaN parameter) is
NULL. Infinities stay REALs.

`Sql.NULL` is the NULL value, `Sql.kindOf(v)` names a value's kind (`"integer"`,
`"real"`, `"text"`, `"boolean"`, `"vector"`, `"color"` or `"null"`), and
`Sql.textOf(v)` gives its SQL text form. `Sql.NULL` is a frozen table that stays the same
value across content reloads of sql, so a NULL your mod keeps still equals it after one.

## Storages

A storage keeps one table as integer keys and string values. A table is a storage with:

| Method | Does |
|---|---|
| `get(key)` | the string at `key`, or `nil` |
| `set(key, value)` | stores a string |
| `delete(key)` | removes a key |
| `keys()` | a list of the keys in use |
| `readAll()`, `writeAll(entries)` | optional: the whole map at once, for backends that copy everything anyway |
| `writeDirty(entries, dirty)` | optional: writes only the keys in `dirty` (a set) from `entries`, or none if it can't take them all |
| `maxPages` | optional: the most pages the storage holds, for one with a fixed set of keys |
| `key` | a stable identity, shared by every storage object over the same data |

Three are built in:

- `Sql.mapStorage(mapVar)`: over a Map Var's `value`.
- `Sql.pageStorage(object, pages, more?)`: over the text fields `Header` and `Page1` to
  `Page<pages>` of an object, and the next pages in each of `more`, a list of
  `{ object, pages }` whose fields are numbered on from there. A write sets only the pages it
  changed. `Sql.storageFor` makes one over a SQL Table Storage brick's eight components and
  their 511 pages.
- `Sql.memoryStorage()`: over a Lua table.

A storage holds at most 50,000 rows, 4 MiB of text (the header and every page together) and
4,096 pages, or its `maxPages` (`Sql.tableLimits`, `{ rows, bytes, pages }`). A page holds at
most 32,700 bytes. A storage past any of them reads as `bad` with "table too large", found
before its rows are decoded, so a huge or crafted Map Var can't make reads slow. A statement
that would take a table past them fails with "table too large" and changes nothing.

`Sql.inspect(storageOrComponent, cached?, maxTime?)` returns what a storage holds without
running SQL: `{ status = "empty" | "ok" | "loading" | "bad", name, rows, error, corrupt,
compressed, references, writes, entries, version }`. `compressed` is whether the table stores
its pages compressed. `references` lists the names of the other tables its
[foreign keys](#foreign-keys) point at, and is `nil` when there are none. `entries` counts
the storage's keys, and `version` goes up whenever the engine sees its contents change. With
`cached` true it answers from the last read unless the storage was marked stale. A read
decodes for at most `maxTime` milliseconds (`maxReadTime`, 4, by default); a table it hasn't
read through yet is `"loading"`, and the next call goes on from there. Pass `math.huge` to
read it whole.

Key `0` holds the header: the format tag `db1`, the table name, the columns, the columns of
a primary key that isn't the row id, and the indexes.
A table with an [`AUTOINCREMENT`](#autoincrement) row id has the tag `db3`, and its
header's second line, `seq <n>`, holds the highest row id it has given out. A table with a
[`CHECK`](#check-constraints) or a [foreign key](#foreign-keys) has the tag `db5`, which
versions of sql without them refuse as newer than they can read. Its second line, `needs`,
lists what the table uses. A version that doesn't know a word there, such as `actions` for a
foreign key's `CASCADE`, refuses the table too.
Keys `1` and up hold pages of about 8 KB, one row per line. Values carry a type tag (`i42`,
`r1.5`, `sText`, `n`, `b1`), and text escapes `%`, commas and control characters as `%XX`.
The format is readable in the Map Var's details panel. Once a storage holds as many pages as
it may, new rows fill its pages up to 32,700 bytes.

### Compressed pages

A table stores its pages compressed when its storage asks for it (`compress = true` in
`Sql.open` or a slot, or a SQL Table gate's Compress setting) and the
[Pack Library](../../lib_pack/docs/README.md) is loaded. Its header's tag is then `db2`
(`db4` with `AUTOINCREMENT`, and still `db5` with a `CHECK` or a foreign key), and each page
is either plain or `~z` followed by the page's text as zlib data (level 1, the fastest) in
Z85; a page that compression doesn't shorten stays plain. A table behind SQL Table gates is
compressed when any of the gates wired to its storage has Compress on.

The form changes from the table's next write on: the pages a write changes take the new
form, and it rewrites the others for up to 4 ms of its `maxTime`, so a large table
switches over several writes and holds both forms until then. A page a write changes after
its time is up stays plain until a later write. A table that starts compressing gets the
`db2` tag at once, and one that stops keeps it until no compressed page is left. Both forms
read, so a table can switch either way.

- Without lib_pack, a statement on the table of a slot that asks for compression fails with
  `compressed pages need the lib_pack mod, which isn't loaded`, while the other slots'
  tables still answer, and a compressed table reads
  as `bad`, so statements on it fail with
  `table scores has compressed pages, which need the lib_pack mod`.
- The limits count a table's text once decompressed: 4 MiB in all and 32,700 bytes per page.
  Decompression stops at those, so a crafted page can't take more memory than a plain one.
  A page that can't be decompressed is counted in `corrupt` and kept as it is.
- Compressing takes time on each write: see the README's [Storage](README.md#storage).

### Changes from outside

Before each statement the engine compares the storage's pages with the ones it last read,
and re-reads only those that changed. A page storage (a SQL Table Storage brick) reads its
`Header` first and the pages only when `Header` changed. Every write by sql changes
`Header`, so a page written by other means is seen once `Header` changes too. In a Map Var,
writes from another mod, a base Map Var Set gate, or the details panel are seen by the
next statement. A row that can't be decoded is skipped and counted in `inspect`'s `corrupt`, and
kept as it is when its page is rewritten, so fixing it by hand still works. A row id that
two pages hold is read from the page with the lower key, and the other copy is counted in
`corrupt`. A Map Var that isn't a table (other keys or value types, or no `db1` header) is
never written to.

A table that something else writes into an empty Map Var has its
[foreign keys](#foreign-keys) checked from the first time sql reads it. Until then, a `DELETE`
on a table it points at doesn't know of its rows. A SQL Database gate reads a new table within
a few seconds.

Each statement that changes rows writes the Map Var once, at its end, then checks that the
Map Var kept every entry. A SQL Table Storage brick gets only the pages that changed and its
header. New rows go to the newest page with room, and once a table has 4,096 pages, to any
page with room. A new page takes the key after the highest, or past 4,096 the first free
key. A key of 2^53 or more, which has no exact number, is a bad key and is left as it is. If
a write fails, the engine forgets what it had cached and reads the Map Var again on the next
statement, so memory always matches what was saved.

A text field holds only valid UTF-8, so a statement that would write a row with text that
isn't (from `uncompress`, a parameter, or a Lua caller) to a Map Var or a SQL Table Storage
brick fails with `can't write table scores: a row would hold text that isn't UTF-8, which
its storage can't keep; store such text as hex()`, and changes nothing. An in-memory
storage keeps any text.

## SQL

The SQL follows SQLite. Anything listed under [Not supported](#not-supported) is an error,
never silently ignored.

### Tables and indexes

```sql
CREATE TABLE scores (
  id INTEGER PRIMARY KEY,           -- the row id
  player TEXT NOT NULL UNIQUE,
  team TEXT,
  points INTEGER DEFAULT 0,
  best REAL,
  joined TEXT DEFAULT ('never'),
  UNIQUE (player, best)
)
CREATE TABLE IF NOT EXISTS teams (name TEXT PRIMARY KEY, color COLOR)
CREATE INDEX scores_points ON scores (points)
CREATE UNIQUE INDEX IF NOT EXISTS scores_best ON scores (best, player)
ALTER TABLE scores ADD COLUMN level INTEGER DEFAULT 1
DROP INDEX IF EXISTS scores_best
DROP TABLE scores
```

- An `INTEGER PRIMARY KEY` column is the row id. Any other primary key works as
  `UNIQUE NOT NULL`. Every table also has `rowid` (and `oid`, `_rowid_`). With
  [`AUTOINCREMENT`](#autoincrement), a row id is never given out twice.
- Column constraints: `PRIMARY KEY`, `NOT NULL`, `UNIQUE`, `DEFAULT` (a literal,
  `CURRENT_DATE`, `CURRENT_TIME`, `CURRENT_TIMESTAMP`, or an expression in parentheses that
  reads no column, parameter, or subquery).
  Table constraints: `PRIMARY KEY (...)`, `UNIQUE (...)`. Both take
  [`CHECK (...)`](#check-constraints) and [foreign keys](#foreign-keys), and
  `CONSTRAINT <name>` before any of them.
- An index lists plain columns, with no expressions or `WHERE`. `ASC` and `DESC` after a
  column are accepted and change nothing.
- A default that can change, one that reads the clock or calls `uuid()`, `uuid7()`, or
  `ulid()`, is worked out again for each row an `INSERT` fills, as in SQLite:

  ```sql
  CREATE TABLE logins (id TEXT PRIMARY KEY DEFAULT (uuid7()), at TEXT DEFAULT CURRENT_TIMESTAMP, what TEXT) STRICT
  INSERT INTO logins (what) VALUES ('joined'), ('left')   -- two ids, one time
  ```
- Indexes are kept in memory and rebuilt from the rows when a table is first read.

### CHECK constraints

A `CHECK` is a condition that every row must meet. Put it after a column's type, or on its
own at the end of the table to compare columns:

```sql
CREATE TABLE items (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL CHECK (length(name) <= 24),
  price INTEGER CHECK (price >= 0),
  sale INTEGER,
  CONSTRAINT sale_below_price CHECK (sale < price)
)
INSERT INTO items (name, price) VALUES ('Sword', 50)
INSERT INTO items (name, price) VALUES ('Shield', -5)   -- CHECK constraint failed: price >= 0
UPDATE items SET sale = 60                              -- CHECK constraint failed: sale_below_price
```

- The error has the constraint's name, or the text of the condition when it has none. As in
  SQLite, a name also goes to the constraints after it that have none, up to the next column
  or the comma after a table constraint.
- A NULL result passes, so `price` above can be NULL. Add `NOT NULL` to refuse NULL.
- A condition reads the row's values after defaults and type conversion.
- `UPDATE` tests only the conditions that read a column it sets.
- A condition can't have a subquery, a parameter, or an aggregate, and can't call `random()`
  or `uuid()` or read the clock. `date(day) IS NOT NULL` works, but a write fails when `day`
  is `'now'` or a modifier is `localtime` or `utc`.
- A condition that uses an optional mod, such as `REGEXP` or a date function, needs it for
  every write that tests it. Without the mod you can still read the table and delete rows.
- `ALTER TABLE ... ADD COLUMN` can add a column with a `CHECK`. It tests the rows already
  there, and changes nothing when one fails.

`ALTER TABLE` can't add a `CHECK` to a column or table that already exists. Wire another
empty storage to the database, create a table with the `CHECK` in it, and copy the rows:

```sql
CREATE TABLE new_items (id INTEGER PRIMARY KEY, name TEXT, price INTEGER CHECK (price >= 0))
INSERT INTO new_items SELECT id, name, price FROM items
```

Writes that don't go through SQL, such as a Map Var Set gate, aren't tested. A row they break
still loads, and its other columns can still change. Find such rows with the condition itself:

```sql
SELECT * FROM items WHERE NOT (price >= 0)
```

### Foreign keys

A foreign key makes a column hold only values that another table has, such as the team of a
member. Put `REFERENCES` after the column's type, with the other table and its column:

```sql
CREATE TABLE teams (id INTEGER PRIMARY KEY, name TEXT UNIQUE)
CREATE TABLE members (
  player TEXT PRIMARY KEY,
  team INTEGER REFERENCES teams (id)
)
INSERT INTO teams VALUES (1, 'Red'), (2, 'Blue')
INSERT INTO members VALUES ('ExamplePlayer', 1)
INSERT INTO members VALUES ('ExampleTwo', 9)   -- FOREIGN KEY constraint failed
DELETE FROM teams WHERE id = 1                 -- FOREIGN KEY constraint failed
DELETE FROM teams WHERE id = 2                 -- works: no member is in it
```

The error's second line says which key it is, such as `members (team) points at a row that
isn't in teams (id)` or `members (team) still points at teams (id)`.

- A key points at the other table's primary key or at columns that are `UNIQUE` there
  together. `REFERENCES teams` with no column means the primary key. Each column needs the
  same type as the one it points at.
- For a key of several columns, write it at the end of the table:
  `FOREIGN KEY (map, round) REFERENCES rounds (map, round)`.
- A NULL passes, also in one column of several. Add `NOT NULL` to refuse it.
- A table can point at itself, as in `boss INTEGER REFERENCES staff (id)`, and two tables can
  point at each other.
- Keys are checked at the end of each statement, so one statement can add rows that point at
  each other.
- A broken key undoes the whole statement under every `OR` clause: `OR IGNORE` doesn't skip
  the row, and `OR FAIL` keeps its rows only when their keys are good.
- Each key gets an index on its columns by itself, which also makes queries by them fast. It
  doesn't count toward the 8 indexes of a table.

**When the other row goes or changes.** By default, a row that others point at can't be
deleted, and its key can't change. Say what to do instead after `REFERENCES`, with `ON DELETE`
for a row that is deleted and `ON UPDATE` for a key that changes:

```sql
CREATE TABLE houses (
  id INTEGER PRIMARY KEY,
  owner TEXT REFERENCES members (player) ON DELETE CASCADE ON UPDATE CASCADE,
  guest TEXT REFERENCES members (player) ON DELETE SET NULL
)
UPDATE members SET player = 'ExampleThree' WHERE player = 'ExampleTwo'   -- their houses follow
DELETE FROM members WHERE player = 'ExamplePlayer'                       -- their houses go too
```

| Action | The rows that point at it |
|---|---|
| `CASCADE` | are deleted too, or get the new key |
| `SET NULL` | get NULL in the key's columns |
| `SET DEFAULT` | get the columns' defaults, which must be NULL or a row that is there |
| `RESTRICT` | stay, and the statement fails at once |
| `NO ACTION` (the default) | stay, and the statement fails unless they point at a row again at its end |

- An action can start others. Delete a team with `CASCADE` on `members`, and its members'
  houses go as well.
- When a changed row breaks a constraint of its own table, or another key stops the change,
  the whole statement is undone, under every `OR` clause.
- `INSERT OR REPLACE` deletes the row it replaces, so with `ON DELETE CASCADE` the rows that
  pointed at the old row are deleted, even when the new row has the same key. To change a row and
  keep them, use `UPDATE` or `ON CONFLICT ... DO UPDATE`.
- `changes` and `RETURNING` cover only the statement's own rows, not the ones its actions
  change. All of them count toward the 50,000 rows a statement may change.
- A chain of rows that each point at the one before, such as a list of bosses, can be 1,000
  long. Deleting the first row of a longer one fails with "too many levels of trigger
  recursion" and changes nothing.
- A logic gate has little time to run, enough to change several hundred rows this way. A bigger
  change fails with "query too large" and changes nothing, so run it from Lua, or delete the
  rows in smaller steps first.

**Finding the other table.** Tables find each other by name, among those wired to the same
SQL Database gate.

- `CREATE TABLE` works before the other table exists. Adding a row with a key then fails with
  "no such table: teams" until you wire that table. A row whose key is NULL still works. The
  SQL Database gate's **Error** also names the missing table.
- If a table isn't wired, nothing can check its keys or run their actions. Delete a team while
  `members` isn't wired, and its members point at a team that is gone.
- SQL Set Row, SQL Delete Row, and Lua code that opens one table look in every SQL Database
  gate that the table is wired to. When two of those have different tables of the name, a
  write that needs one fails and says so.
- When two tables on one SQL Database gate have the same name, only the first counts. Nothing
  points at the other, and only its keys to itself are checked.
- A `DELETE` reads the tables that point at this one, and the ones its actions reach. When one
  of them can't be read, or a transaction elsewhere has changed it, the `DELETE` fails and names
  it.

**Changing tables.**

- `DROP TABLE` deletes the table's rows first, with their `ON DELETE` actions. With `CASCADE`,
  the rows that point at them go too. Without an action, it fails while rows of other tables
  point at the table.
- `ALTER TABLE ... RENAME` of a table or a column also changes the keys that point at it. A
  table that isn't wired then keeps the old name in its key.
- `ALTER TABLE ... ADD COLUMN` can add a column with `REFERENCES`. On a table with rows, its
  default must be NULL.
- `DROP COLUMN` takes the column's own `REFERENCES` with it, and fails for a column in a
  `FOREIGN KEY (...)`.
- A table made with an older version of sql may not say which column is its primary key, unless
  that is an `INTEGER PRIMARY KEY`. The error then asks you to name the column:
  `REFERENCES players (player)`.

`DEFERRABLE INITIALLY DEFERRED`, `MATCH FULL`, and `MATCH PARTIAL` aren't supported. When
several keys point at one row, `RESTRICT` is checked before any action runs.

Writes that don't go through SQL, such as a Map Var Set gate, aren't checked. Find rows that
point at nothing with a query:

```sql
SELECT * FROM members WHERE team IS NOT NULL AND team NOT IN (SELECT id FROM teams)
```

### Many-to-many tables

A student can take many courses, and a course can have many students. This is called
many-to-many, and players and badges or shops and items work the same way. It takes three
tables: one for each side, and a third with one row for each pair that belongs together.

Give each table its own SQL Table gate, and wire all three to the same SQL Database gate. The
third table points at the other two with [foreign keys](#foreign-keys):

```sql
CREATE TABLE students (id INTEGER PRIMARY KEY, name TEXT UNIQUE)
CREATE TABLE courses (id INTEGER PRIMARY KEY, title TEXT)
CREATE TABLE enrollments (
  student_id INTEGER NOT NULL REFERENCES students ON DELETE CASCADE,
  course_id INTEGER NOT NULL REFERENCES courses ON DELETE CASCADE,
  PRIMARY KEY (student_id, course_id)
)
INSERT INTO students VALUES (1, 'ExamplePlayer'), (2, 'ExampleTwo'), (3, 'ExampleThree')
INSERT INTO courses VALUES (1, 'Masonry'), (2, 'Wiring'), (3, 'Flying')
INSERT INTO enrollments VALUES (1, 1), (1, 2), (2, 1)
```

The primary key of both columns allows each pair once. Each foreign key makes looking up its
column fast, so you can ask from either side.

**Find rows from either side.** Start with the table you know something about, then join the
others:

```sql
-- the courses of student 1
SELECT c.title FROM enrollments e JOIN courses c ON c.id = e.course_id WHERE e.student_id = 1
-- the students of course 1
SELECT s.name FROM enrollments e JOIN students s ON s.id = e.student_id WHERE e.course_id = 1
-- the courses of a student you know by name
SELECT c.title FROM students s JOIN enrollments e ON e.student_id = s.id
  JOIN courses c ON c.id = e.course_id WHERE s.name = 'ExamplePlayer'
```

Tables are read in the order you write them. The first query reads the two enrollments of
student 1, and one course for each. Written as `FROM courses c JOIN enrollments e ...`, it gives
the same courses, but reads every course and everyone enrolled in it first.

When you only need columns of one side, `IN` works too. In a long table, it looks up just the
students it needs:

```sql
SELECT name FROM students WHERE id IN (SELECT student_id FROM enrollments WHERE course_id = 1)
```

**Count per side.** `LEFT JOIN` keeps the courses that nobody takes, and counting a column of
`enrollments` gives them 0:

```sql
SELECT c.title, count(e.student_id) AS students FROM courses c
  LEFT JOIN enrollments e ON e.course_id = c.id GROUP BY c.id
SELECT s.name, count(e.course_id) AS courses FROM students s
  LEFT JOIN enrollments e ON e.student_id = s.id GROUP BY s.id
SELECT count(*) FROM enrollments WHERE course_id = 1   -- for one course
```

**Add a pair once.** `OR IGNORE` skips a pair that is there already. **Changes** then shows 0.
It still fails when the student or the course doesn't exist:

```sql
INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (3, 1)   -- adds the pair
INSERT OR IGNORE INTO enrollments (student_id, course_id) VALUES (3, 1)   -- changes nothing
```

**Keep more about a pair.** Something that belongs to the pair, such as a grade, is a column of
the third table. This adds the column, then sets a grade whether or not the pair is there yet:

```sql
ALTER TABLE enrollments ADD COLUMN grade INTEGER
INSERT INTO enrollments (student_id, course_id, grade) VALUES (1, 2, 5)
  ON CONFLICT (student_id, course_id) DO UPDATE SET grade = excluded.grade
```

**Remove a pair, or one side.** `ON DELETE CASCADE` removes the pairs of a row you delete, and
leaves the other side alone:

```sql
DELETE FROM enrollments WHERE student_id = 2 AND course_id = 1   -- one pair
DELETE FROM students WHERE id = 1   -- the student and their enrollments; the courses stay
```

Without `ON DELETE CASCADE`, the second one fails until you delete the student's enrollments. See
[When the other row goes or changes](#foreign-keys) for the other choices, and for why `INSERT
OR REPLACE` on `students` would delete enrollments as well.

### Change rows

```sql
INSERT INTO scores (player, points) VALUES (?, ?), ('ExampleTwo', 5)
INSERT OR IGNORE INTO scores (player) VALUES ('ExamplePlayer')
INSERT OR REPLACE INTO scores (id, player) VALUES (1, 'ExamplePlayer')
REPLACE INTO scores (id, player) VALUES (1, 'ExamplePlayer')
INSERT INTO scores (player, points) VALUES ('ExamplePlayer', 1)
  ON CONFLICT (player) DO UPDATE SET points = points + excluded.points WHERE excluded.points > 0
INSERT INTO scores (player) VALUES ('ExamplePlayer') ON CONFLICT DO NOTHING
UPDATE scores SET points = points + 1, best = max(best, ?) WHERE player = ?
DELETE FROM scores WHERE points = 0
```

- `INSERT INTO t DEFAULT VALUES` adds a row of column defaults. It fails when a `NOT NULL`
  column has no default.
- Values with subqueries are all worked out before the first row goes in, so each one reads
  the table as it was before the statement.
- On a broken `UNIQUE`, `NOT NULL`, or `CHECK` constraint, `OR IGNORE` skips the row, `OR
  REPLACE` deletes the rows it collides with (and puts a `NOT NULL` column's default in
  place of a NULL; a column with no default fails, and so does a broken `CHECK`), `OR FAIL`
  stops the statement but keeps the rows it changed before, and `OR ABORT` (the default)
  undoes the whole statement. `OR ROLLBACK` works as `OR ABORT`, and inside a transaction
  opened with `BEGIN` or `SAVEPOINT` also rolls the transaction back (see
  [Transaction statements](#transaction-statements)).
- A value of the wrong type is an error that undoes the statement under every `OR`
  clause, as in SQLite's `STRICT` tables. As in SQLite, each row's `NOT NULL` constraints
  are checked first, then an `INSERT`'s row id, then the values' types, then the `UNIQUE`
  constraints, so `OR IGNORE` skips a row with a NULL in a `NOT NULL` column before its
  types are checked. On a table with a `CHECK`, those come right after the types, and the row
  id after them.
- An upsert tests the `CHECK` constraints on the new row first, then on the row it changes.
- `ON CONFLICT (player)` is only for a row that collides on `player`. A collision on another
  `UNIQUE` column goes by the `OR` clause: an error without one, skipped with `OR IGNORE`, and
  replaced with `OR REPLACE`. `ON CONFLICT` without a column is for every `UNIQUE` constraint. When
  the new row collides with two rows, `DO UPDATE` changes the one with its row id, or else the one
  that breaks the `UNIQUE` constraint added last.
- A broken [foreign key](#foreign-keys) is an error under every `OR` clause too. Be careful
  with `OR REPLACE` on a table that others point at with `ON DELETE CASCADE`: it deletes the row
  it replaces, and so the rows that point at it.
- `UPDATE` takes the same `OR ...` clauses: `UPDATE OR IGNORE scores SET player =
  trim(player)` leaves the rows whose new name another row has.
- `excluded` is the new row of an upsert, in the `SET` and `WHERE` of its `DO UPDATE` and in
  their subqueries.
- `UPDATE` changes one row after another. A subquery in `SET` that reads the queries around it
  runs for each row, and finds the rows of the same table that are already changed. A subquery in
  its `FROM`, or a `WITH` table, can still have the rows as they were before.

### INSERT ... SELECT and CREATE TABLE ... AS

```sql
INSERT INTO teams (name) SELECT DISTINCT team FROM scores WHERE team IS NOT NULL
INSERT INTO scores (player, points) SELECT player || '2', points FROM scores WHERE true
  ORDER BY id ON CONFLICT (player) DO NOTHING
CREATE TABLE best AS SELECT team, max(points) AS top FROM scores GROUP BY team
```

- The `SELECT` (which can start with `WITH`) is worked out in full before the first row
  goes in, so a table it inserts into reads as it was before the statement. Rows go in the
  order the `SELECT` gives them, so an `ORDER BY` there decides their row ids.
- As in SQLite, an `ON CONFLICT` right after a `SELECT` that ends with its `FROM` tables
  reads as the last table's join `ON`, and fails with `near "DO": syntax error`: put a
  `WHERE` (`WHERE true`) or an `ORDER BY` before it.
- `CREATE TABLE ... AS` fills an empty storage, as `CREATE TABLE` does, with the rows of
  the `SELECT` (in its order, so they take row ids 1, 2, 3 and on) and no constraints. With
  `IF NOT EXISTS` and a table of that name, the `SELECT` doesn't run.
- The `SELECT` can be a compound select. Its columns are named by the first `SELECT`.
- Its columns are named as SQLite names them: the alias, else the column's name, else the
  expression as written, with `:1`, `:2` and on after a name already taken (`a`, `a:1`).
- Its columns are typed, where SQLite gives a column that isn't a table's column no type:
  a table's column keeps its type, and any other takes the type of its values (`REAL` for
  integers and reals together, and `TEXT` when every value is NULL). A column of other
  types together, such as integers and text, is an error that asks for a `CAST`. In a
  compound select, a column keeps a table column's type only when each `SELECT` gives a
  column of that type; otherwise it takes the type of its values.

### UPDATE ... FROM

```sql
UPDATE scores SET team = teams.name FROM teams WHERE lower(teams.name) = lower(scores.team)
UPDATE scores SET points = points + b.extra
  FROM (SELECT team, count(*) AS extra FROM scores GROUP BY team) AS b
  WHERE b.team = scores.team RETURNING player, points
```

- The `FROM` tables (with joins, subqueries, and `WITH` tables) are joined with the changed
  table, and the rows that pass `WHERE` give the new values. A row that matches several
  rows changes once, with the values of the first.
- Every match is worked out before the first row changes, so `UPDATE t SET a = o.a FROM
  t AS o WHERE o.id = t.id + 1` reads the old values.
- The changed table can be in `FROM` only under another name (`FROM t AS o`), and
  `RETURNING` reads the changed table only, as in SQLite.
- An aggregate in `SET`, which SQLite takes, is an error.

### AUTOINCREMENT

```sql
CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, what TEXT)
CREATE TABLE visits (id INTEGER, who TEXT, PRIMARY KEY (id AUTOINCREMENT))
INSERT INTO events (what) VALUES ('joined') RETURNING id
```

- A row id is never given out twice: a new row takes the next id after the highest the
  table has ever given out, even when the rows that had it are gone. That high mark is
  kept in the table's own storage, on the header's `seq` line: there is no
  `sqlite_sequence` table.
- It goes up to each row id an `INSERT` picks, also for a row that `OR IGNORE` or an
  upsert then skips. A statement that fails, or a [transaction](#transactions) that rolls
  back, puts it back; `OR FAIL` keeps its rows but puts the mark back, as SQLite does.
  An `UPDATE` of the row id leaves it, as the next id comes after the highest row anyway.
- `ALTER TABLE` keeps the mark, and `DROP TABLE` forgets it.
- Only an `INTEGER PRIMARY KEY` takes it (not `INT`, and not a `DESC` column constraint).
  Past the largest row id, 9,007,199,254,740,991, an insert fails with "database or disk
  is full".
- The storage of such a table has the tag `db3` (or `db4`, compressed), which versions of
  this mod before `AUTOINCREMENT` don't read: they show the table as bad, with "table
  format db3 is newer than this database engine reads", and leave it as it is.

### ALTER TABLE

```sql
ALTER TABLE best RENAME TO team_best
ALTER TABLE team_best RENAME COLUMN top TO most
ALTER TABLE team_best DROP COLUMN most
```

- `ADD COLUMN` writes only the header: rows already there read the new column's default.
  As in SQLite, on a table with rows the default must be a value as written (such as `1`,
  `-1`, `'text'`, or `(CAST('1' AS INTEGER))`); any other (such as `(1 + 1)`,
  `CURRENT_TIMESTAMP`, or `(uuid())`) fails with "Cannot add a column with non-constant
  default". An empty table takes any default, and one that changes is worked out for each
  row.
- `RENAME TO` keeps the table in its storage. It fails when a table or an index has the
  name, the table's own name in another case included. A SQL Table gate's Table Name
  matters only for `CREATE TABLE` in an empty storage, so the gate needn't change.
- `RENAME [COLUMN]` renames a column in the indexes and constraints that name it too, and
  both kinds of `RENAME` change the names inside a `CHECK` and in the
  [foreign keys](#foreign-keys) that point at the table or column.
- `DROP [COLUMN]` writes every row again. It fails, as in SQLite, for the `PRIMARY KEY`, a
  `UNIQUE` column, a column in a table's `UNIQUE (...)` or in an index (drop the index
  first), a column that another `CHECK` reads, a column in a `FOREIGN KEY (...)`, and a
  table's only column. The column's own `CHECK` and `REFERENCES` go with it.

### RETURNING

`INSERT`, `UPDATE`, `DELETE` and upserts take a `RETURNING` clause: result columns, as a
`SELECT` has, over each row the statement changes. Its rows come back in `rows` and
`values`, as a `SELECT`'s do.

```sql
INSERT INTO scores (player, points) VALUES ('ExampleFour', 3) RETURNING id
INSERT INTO scores (player, points) VALUES ('ExamplePlayer', 1)
  ON CONFLICT (player) DO UPDATE SET points = points + 1 RETURNING *
UPDATE scores SET points = points * 2 WHERE team = 'red' RETURNING player, points AS doubled
DELETE FROM scores WHERE points = 0 RETURNING player, rowid
```

```luau
local res = db:exec("INSERT INTO scores (player) VALUES (?) RETURNING id", { "ExampleFive" })
print(res.rows[1].id)
```

- `INSERT` and `UPDATE` return the new values, `DELETE` the old ones. A row that `OR IGNORE`
  or `DO NOTHING` skips returns nothing, and an upsert returns the row it updated.
- `RETURNING` names the table by its own name, not by its `AS` alias, as in SQLite. It
  can't hold aggregates or `table.*`.
- Each row's values are worked out as that row changes, so a subquery in `RETURNING` sees
  the rows changed before it. The rows come in the order the statement changes them.
- The rows count toward the result limits, as a `SELECT`'s do: over them, the statement
  fails and changes nothing.

### Queries

```sql
SELECT player, points AS p FROM scores WHERE points BETWEEN 5 AND 10 ORDER BY p DESC, player LIMIT 5 OFFSET 10
SELECT DISTINCT team FROM scores
SELECT team, count(*), sum(points), avg(best), min(points), max(points) FROM scores
  GROUP BY team HAVING count(*) > 1 ORDER BY 2 DESC
SELECT s.player, t.color FROM scores s JOIN teams t ON t.name = s.team
SELECT s.player, t.color FROM scores s LEFT JOIN teams t ON t.name = s.team WHERE t.name IS NULL
SELECT * FROM scores, teams                     -- also CROSS JOIN
SELECT rowid, * FROM scores ORDER BY best NULLS LAST
```

- Without `ORDER BY`, rows come in row id order. Equal `ORDER BY` keys keep that order.
- A result column's alias works in `WHERE`, `ON`, `GROUP BY`, `HAVING` and `ORDER BY`, also
  inside expressions there (`WHERE p > 5`, `HAVING total > 5`, `ORDER BY -total`) and in
  their subqueries. Inside an expression, a table column of the same name comes first, as
  in SQLite; then the alias, before a column of an outer query. In `WHERE` and `ON`, an
  alias stands for its expression, which runs again at each use, so `random()` behind one
  gives a new value each time. An alias of an aggregate there fails with "misuse of
  aggregate: count()", as an aggregate written there does in a grouped `SELECT`, and one
  inside an aggregate's arguments fails with "misuse of aliased aggregate c". A name that
  two of the query's tables have is ambiguous, also where an alias has it too.
- `GROUP BY 2` and `ORDER BY 2` name the second result column, counting each column a `*`
  stands for, as SQLite does: also inside parentheses, with `COLLATE`, and with unary `+`
  or `-` (`ORDER BY -1` is out of range). A number past 32 bits, or a REAL such as `2.0`,
  is a constant, which sorts nothing. `GROUP BY` a result column that is an aggregate fails
  with "aggregate functions are not allowed in the GROUP BY clause".
- JSON text passes through an alias as plain text in `GROUP BY`, `HAVING`, and `ORDER BY`,
  where SQLite keeps it JSON: `json_array(j)` with `j` an alias of `json_array(1)` there
  gives `["[1]"]`, not `[[1]]`. In `WHERE` and in the result columns it stays JSON.
- An `ON` clause reads its own table and the ones before it; a column of a later table is
  an error, also through an alias.
- A bare column (one outside any aggregate in a grouped `SELECT`) comes from the first row
  of the group that the query reads, as in SQLite (where an index can make that order
  differ). Next to `min()` or `max()` it comes from the first row with that value; with
  several, the last of them decides, counting the result columns first, then `ORDER BY`,
  then `HAVING`.
- A lookup by row id, by a `UNIQUE` column or by an indexed column (with `=`, `IN`, or a row
  id range) visits only the matching rows. Anything else visits every row. The value looked up
  is worked out once, so `WHERE id = abs(random()) % 100 + 1` picks one of the rows 1 to 100.
- `ORDER BY` the row id, up or down, needs no sorting in a query of one table, and stops at its
  `LIMIT`: `SELECT * FROM log ORDER BY id DESC LIMIT 10` reads only the latest 10 rows, however
  long the table is.
- `IN (SELECT ...)` is such a lookup when nothing else in the query narrows the table's rows, the
  subquery gives a column of the same type and reads no column of the queries around it, and at
  most a quarter of the table's rows match. For more than that, reading every row is as fast.

### Subqueries

```sql
SELECT player FROM scores WHERE points > (SELECT avg(points) FROM scores)
SELECT player, (SELECT color FROM teams WHERE teams.name = scores.team) AS color FROM scores
SELECT name FROM teams t WHERE EXISTS (SELECT 1 FROM scores s WHERE s.team = t.name)
SELECT player FROM scores WHERE team NOT IN (SELECT name FROM teams WHERE color IS NULL)
SELECT team, best FROM (SELECT team, max(points) AS best FROM scores GROUP BY team) AS b
  WHERE best > 10
SELECT s.player, b.best FROM scores s
  JOIN (SELECT team, max(points) AS best FROM scores GROUP BY team) b ON b.team = s.team
```

- `(SELECT ...)` gives the value of its first row, or NULL when it has none. It must have
  one column. Without `ORDER BY`, which row comes first is up to the engine, as in SQLite.
- `EXISTS (SELECT ...)` is 1 when the subquery has a row and 0 when it has none.
- `x IN (SELECT ...)` follows SQLite's NULL rules: when no row matches, it is NULL if the
  subquery gave a NULL, and 0 if not; a NULL `x` gives NULL, unless the subquery has no rows
  (then 0). `NOT IN` gives the opposite, and NULL stays NULL. The subquery must have one
  column.
- A comparison with a subquery, `IN` included, converts values as SQLite does, by the type of
  the subquery's first column: `points = (SELECT note FROM ...)` reads a note of `'12'` as 12.
- A subquery in `FROM` is a table under its alias, in joins too. Its columns are named as its
  result columns are, with `:1`, `:2` added to repeated names, as in SQLite. It has no row id.
- A subquery can read the columns of the queries around it. One in `FROM` reads only the
  queries around its own `SELECT`, not the other tables in that `FROM`.
- A subquery that reads no column of the queries around it runs once per statement; one
  that does runs again for each of their rows, though in a `SELECT` a row with the same
  values in those columns as an earlier one reuses its result (see [Options and
  budgets](#options-and-budgets)).
- An aggregate whose arguments read only an outer query's columns, such as
  `(SELECT sum(t.a))`, is an error: SQLite would count it in the outer query.
- Subqueries nest at most 32 levels deep.

### Compound selects

```sql
SELECT player FROM scores WHERE team = 'red' UNION SELECT player FROM scores WHERE points > 10
SELECT name FROM teams EXCEPT SELECT team FROM scores
SELECT team, points FROM scores INTERSECT SELECT team, max(points) FROM scores GROUP BY team
SELECT player, points FROM scores UNION ALL SELECT name, 0 FROM teams ORDER BY 2 DESC, player LIMIT 5
SELECT player FROM scores WHERE player IN (SELECT name FROM admins UNION SELECT name FROM mods)
```

- `UNION ALL` keeps every row of both sides, `UNION` drops repeats, `INTERSECT` keeps the
  rows both sides have, and `EXCEPT` the rows of the left side the right side doesn't
  have. They join left to right: `a UNION b EXCEPT c` is `(a UNION b) EXCEPT c`.
- Repeats are told apart as `DISTINCT` tells them: NULLs are equal, and so are `1` and
  `1.0`. Which of two equal rows stays follows SQLite.
- Each `SELECT` needs the same number of columns. The result's columns are named by the
  first.
- An `ORDER BY` and `LIMIT` after the last `SELECT` work on the whole result. Their terms
  name result columns, by number or by a name in any of the `SELECT`s, as in SQLite; an
  expression must be a result column of one of them. `ORDER BY` or `LIMIT` on a `SELECT`
  before the last is an error. Without `ORDER BY`, rows of `UNION`, `INTERSECT`, and
  `EXCEPT` come sorted by their values, and `UNION ALL` keeps the order of its sides.
- A compound select works wherever a `SELECT` does: as a subquery, in `IN`, `FROM`, and
  `WITH`, and in `INSERT ... SELECT` and `CREATE TABLE ... AS`. Comparisons with it convert
  values as SQLite does. In `FROM` and `WITH`, a column that the first `SELECT` takes from a
  REAL column gives the integers of the others as REALs, so 1 there is `1.0` and half of it
  is `0.5`. Its `SELECT`s' rows are all held at once, so they count toward the
  result limits together, repeats that `UNION` drops included: past them, it fails with
  "query too large: the SELECTs of a compound select hold more than ...".
- A compound select holds at most 500 `SELECT`s.

### WITH

`WITH` names one or more `SELECT`s as tables for the statement that follows it: a `SELECT`,
`INSERT`, `UPDATE`, or `DELETE`. A recursive table reads itself. Here `parts` is a table
of `id`, `parent`, and `name`.

```sql
WITH best AS (SELECT team, max(points) AS top FROM scores GROUP BY team)
SELECT s.player, s.team FROM scores s JOIN best b ON b.team = s.team AND s.points = b.top
WITH red AS (SELECT * FROM scores WHERE team = 'red'),
  top(name, p) AS (SELECT player, points FROM red ORDER BY points DESC LIMIT 3)
SELECT name FROM top WHERE p > (SELECT avg(points) FROM red)
WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n WHERE x < 10)
SELECT x, x * x FROM n
WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x * 2 FROM n LIMIT 20) SELECT max(x) FROM n
WITH RECURSIVE reach(id) AS (SELECT 1 UNION SELECT dst FROM links JOIN reach ON src = id)
SELECT count(*) FROM reach
WITH RECURSIVE tree(id, name, depth) AS (
  SELECT id, name, 0 FROM parts WHERE parent IS NULL
  UNION ALL
  SELECT p.id, p.name, tree.depth + 1 FROM parts p JOIN tree ON p.parent = tree.id
  ORDER BY 3 DESC
)
SELECT substr('          ', 1, depth * 2) || name FROM tree
WITH best AS (SELECT max(points) AS top FROM scores)
UPDATE scores SET note = 'best' WHERE points = (SELECT top FROM best)
```

- A `WITH` table is read like a table, in joins and subqueries too, by every query of the
  statement. Its columns are the names in parentheses, or its `SELECT`'s result columns,
  named as a subquery's in `FROM` are. It has no row id. Its name comes before a table of
  the same name, but not as the table an `INSERT`, `UPDATE`, or `DELETE` changes.
- One table can read the others of its `WITH`, in any order, but not itself unless it is
  recursive. A `WITH` inside a subquery can read the queries around it, as a subquery does.
- Each table is worked out once, however often it is read, and only when a query reads it.
  One that reads the queries around its own `WITH` is worked out again for each of their
  rows.
- A recursive table is one or more initial `SELECT`s (a compound select of them), `UNION`
  or `UNION ALL`, and one or more recursive `SELECT`s, each of which reads the table once
  in its `FROM` and has no aggregates. `RECURSIVE` is optional, as in SQLite. The initial
  rows go in a queue; each row taken from it is a row of the table, and each recursive
  `SELECT` in turn runs with that row as the table, adding its rows to the queue.
- With `UNION`, a row that went in the queue before doesn't go in again, so a walk over a
  graph with cycles ends. The row limit counts each row once.
- `ORDER BY` after the recursive `SELECT` picks the next row from the queue, so
  `ORDER BY depth DESC` walks a tree depth first. Its terms name result columns, by
  number, alias, or expression. `LIMIT` there stops the table after that many rows, and
  `OFFSET` leaves out its first rows.
- A recursive table is worked out in full before the query reads it: a `LIMIT` in the query
  doesn't stop one that never ends, as it would in SQLite. Put the `LIMIT` in its
  definition. It stops at 10,000 rows (`maxResult`), at 1 MiB of text (`maxResultBytes`),
  and at the statement's time and row limits, with "query too large".

### Expressions

- Operators, from loosest: `OR`; `AND`; `NOT`; `=`, `==`, `!=`, `<>`, `IS`, `IS NOT`, `IN`,
  `BETWEEN`, `LIKE`, `GLOB`, `REGEXP`, `ISNULL`, `NOTNULL`; `<`, `<=`, `>`, `>=`; `&`, `|`,
  `<<`, `>>`; `+`, `-`; `*`, `/`, `%`; `||`, `->`, `->>`; unary `-`, `+`, `~`. A `NOT` where
  an operand starts takes what follows up to the next `AND` or `OR`, as in SQLite, so
  `1 + NOT 0 = 0` is `1 + (NOT (0 = 0))`.
- `CASE [x] WHEN ... THEN ... ELSE ... END`, `CAST(x AS type)`, `x COLLATE BINARY`.
- Expressions nest at most 256 levels: each parenthesis, function call, `CASE`, `CAST`,
  `NOT` and unary operator holds one level. Deeper fails with "expression nested too
  deeply" (SQLite allows 1,000).
- `LIKE` is case-insensitive for ASCII letters and takes `ESCAPE`. `GLOB` is
  case-sensitive with `*`, `?` and SQLite's sets: `[abc]`, ranges such as `[a-z]`, `[^...]`
  for none of them, and `]` first in a set as a plain character.
- Integers are 64-bit, including `-9223372036854775808`. Hex literals such as `0xFF` take
  up to 16 digits and wrap to negative past `0x7FFFFFFFFFFFFFFF`, as in SQLite. A name
  character (a letter, a digit, `_`, `$`, or a byte of 128 and up) right after a number, as
  in `0x1G` or `1abc`, makes the number and the name characters after it an "unrecognized
  token", as in SQLite 3.46 and later (older versions read `0x1G` as 1 named `G`).
- Integer math overflows to REAL, and `/` or `%` by zero gives NULL, as in SQLite.
- Comparisons between a number column and text convert the text, as in SQLite, so
  `points = '12'` matches 12. A column of a compound select or a recursive `WITH` table that
  gives both numbers and text converts only next to a number column: anywhere else, 12 and
  `'12'` in it are two values.
- `x IS TRUE` and `x IS FALSE` ask whether `WHERE x` would take the row or not, so `2 IS TRUE` is
  1. They are never NULL: `NULL IS TRUE` is 0, and `NULL IS NOT TRUE` is 1. `x = TRUE` compares
  with 1.

### Functions

| Kind | Functions |
|---|---|
| Numbers | `abs(x)`, `round(x [, digits])`, `min(a, b, ...)`, `max(a, b, ...)` |
| Text | `lower`, `upper`, `length`, `substr(x, start [, length])` (and `substring`), `trim`, `ltrim`, `rtrim` (each with an optional character set), `replace(x, from, to)`, `instr(x, part)`, `char(code, ...)`, `hex(x)`, `concat(a, ...)`, `concat_ws(separator, a, ...)` |
| Random | `random()` |
| NULL | `coalesce(a, b, ...)`, `ifnull(a, b)`, `nullif(a, b)`, `iif(test, a, b)` |
| Types | `typeof(x)` |
| Math | `ceil` (and `ceiling`), `floor`, `trunc`, `ln`, `log(x)` (base 10), `log(base, x)`, `log2`, `log10`, `exp`, `pow` (and `power`), `sqrt`, `mod`, `pi()`, `radians`, `degrees`, `acos`, `asin`, `atan`, `atan2(y, x)`, `cos`, `sin`, `tan`, `acosh`, `asinh`, `atanh`, `cosh`, `sinh`, `tanh` |
| Aggregates | `count(*)`, `count([DISTINCT] x)`, `sum`, `total`, `avg`, `min`, `max`, `group_concat(x [, separator])`, `string_agg(x, separator)`, and `json_group_array` and `json_group_object` (see [JSON](#json)) |
| Dates and times | `date`, `time`, `datetime`, `julianday`, `unixepoch`, `strftime`, `timediff`, `CURRENT_DATE`, `CURRENT_TIME`, `CURRENT_TIMESTAMP` (see [Dates and times](#dates-and-times)) |
| IDs | `uuid()`, `uuid7()`, `ulid()` (see [IDs](#ids)) |
| Compression | `compress(x)`, `uncompress(x)` (see [Compression](#compression)) |

`lower` and `upper` change ASCII letters only, as SQLite's do. `length` and `substr` count
characters (UTF-8 code points). Text that isn't valid UTF-8 is counted the way SQLite counts
it, and never raises an error. As in SQLite, `length` stops at a NUL character, which
`char(0)` makes.

`char` makes text of the given code points, `hex` gives the bytes of a value's text in
upper-case hexadecimal, and `concat` and `concat_ws` join their arguments, leaving out
NULLs and empty text, `concat_ws` with its first argument between them (NULL when that is
NULL). A subquery that calls `random()` runs again for each row.

Differences from SQLite:

- `random()` gives an `INTEGER` between `-(2^53 - 1)` and `2^53 - 1`, where SQLite's takes
  all 64 bits.
- `char` gives U+FFFD, the replacement character, for a UTF-16 surrogate (U+D800 to
  U+DFFF), as it does for a code point below 0 or past U+10FFFF. SQLite writes a
  surrogate's three bytes, which aren't valid UTF-8, and which the game's text fields
  don't keep as they are.

```sql
SELECT ceil(2.5), floor(-2.5), trunc(-2.5), log(2, 8), pow(2, 10), mod(7, 3), degrees(pi())
```

The math functions follow SQLite's: an argument is read as a number when it is one or text
that is wholly one (`'2.5'`, `' 4 '`), and any other gives NULL, as do a NULL argument and
a result that isn't a number (`sqrt(-1)`, `ln(0)`, `acos(2)`). `ceil`, `floor`, and `trunc`
give an integer back as it is, and the rest give a `REAL`: `mod(7, 3)` is `1.0` and takes the
sign of its first argument, and `pow(2, 10)` is `1024.0`.

### Regular expressions

With the [Regex mod](../../regex/docs/README.md) (`regex`) loaded, these work, with
JavaScript syntax and semantics. Without it, each fails with a message such as
"REGEXP needs the regex mod" or "regexp_like needs the regex mod", and the rest of
the engine works the same. regex loads when the world or a mod that is loaded requires
it. A NULL argument gives NULL.

| Form | Returns |
|---|---|
| `x REGEXP pattern`, `x NOT REGEXP pattern` | 1 or 0: whether the pattern matches anywhere in `x` |
| `regexp_like(x, pattern [, flags])` | 1 or 0 |
| `regexp_substr(x, pattern [, flags])` | the first match, or NULL |
| `regexp_replace(x, pattern, replacement [, flags])` | `x` with the first match replaced, or every match with the `g` flag; `$1`, `$<name>`, `$&`, `` $` ``, `$'` and `$$` work as in JavaScript |

Flags are JavaScript's: `i`, `m`, `s`, `u`, `g`, `y`, `d`.

```sql
SELECT player FROM scores WHERE player REGEXP '^Example\d+$'
SELECT regexp_replace(note, '(\w+)@(\w+)', '$2 at $1', 'g') FROM notes
SELECT regexp_substr('order 2027-01-15', '\d{4}-\d\d-\d\d')   -- '2027-01-15'
UPDATE scores SET player = regexp_replace(player, '\s+', ' ', 'g')
```

A bad pattern or bad flags fail the statement with JavaScript's message, such as
"Invalid flags supplied to RegExp constructor 'z'". A pattern that runs out of steps fails
it with "query too large". Unicode property escapes (`\p{L}`) aren't supported.

### JSON

With the [JSON mod](../../json/docs/README.md) (`json`) loaded, these SQLite JSON
functions work, with SQLite's results. Without it, each fails with a message such as
"json_extract needs the json mod", and the rest of the engine works the same. As with
regex, json loads when the world or a mod that is loaded requires it.

| Form | Returns |
|---|---|
| `json(x)` | `x` minified: spaces go, and numbers, strings and duplicate keys stay as written |
| `json_valid(x [, flags])` | 1 or 0: whether `x` is JSON text (RFC 8259) |
| `json_extract(x, path, ...)` | the value at `path` as an SQL value (objects and arrays as JSON text), or NULL when there is none; with more than one path, a JSON array of them |
| `x -> path` | the value at `path` as JSON text, or NULL |
| `x ->> path` | the value at `path` as an SQL value, or NULL |
| `json_type(x [, path])` | `null`, `true`, `false`, `integer`, `real`, `text`, `array` or `object` |
| `json_array_length(x [, path])` | the length of the array, 0 for any other value |
| `json_array(v, ...)`, `json_object(label, v, ...)` | a JSON array or object of the values |
| `json_quote(v)` | `v` as a JSON value: text quoted, numbers as numbers, NULL as `null` |
| `json_set(x, path, v, ...)` | `x` with each `path` set to its `v`, made where there is none |
| `json_insert(x, path, v, ...)` | the same, but only where there is no value yet |
| `json_replace(x, path, v, ...)` | the same, but only where there is a value already |
| `json_remove(x, path, ...)` | `x` without the values at the paths; NULL when a path is `$` |
| `json_patch(target, patch)` | `target` merged with `patch` as [RFC 7396](https://www.rfc-editor.org/rfc/rfc7396) describes: a `null` in `patch` takes a key out |
| `json_pretty(x [, indent])` | `x` with each value on a line of its own, indented with `indent` (four spaces when left out) |
| `json_error_position(x)` | 0 when SQLite reads `x` as JSON, else the character, from 1, where its first error is |
| `json_group_array(v)` | an aggregate: a JSON array of the group's values, `[]` for no rows |
| `json_group_object(label, v)` | an aggregate: a JSON object of the group's pairs, `{}` for no rows |

A path starts with `$`, then steps: `.key`, `."key with . or ["`, `[N]` from the start or
`[#-N]` from the end. After `->` and `->>`, a short form works too: `'key'`, an integer or
digits for an index, or `'[N]'`. A malformed path fails with "bad JSON path", and text that
isn't JSON with "malformed JSON". A NULL argument gives NULL.

JSON from one JSON function passed straight to another (`json_array(json('[1]'))`) goes in as
JSON; any other text goes in as a string (`json_array('[1]')` gives `["[1]"]`), as in
SQLite. JSON `true` and `false` come out as 1 and 0. A BOOLEAN value goes in as `true` or
`false`; a VECTOR or COLOR value is an error.

```sql
CREATE TABLE players (id INTEGER PRIMARY KEY, name TEXT, stats TEXT)
INSERT INTO players (name, stats) VALUES ('ExamplePlayer', '{"score": 12, "tags": ["red", "fast"], "pos": {"x": 1.5}}')
INSERT INTO players (name, stats) VALUES ('ExamplePlayer2', '{"score": 30, "tags": []}')
SELECT name, stats ->> 'score' FROM players WHERE stats ->> 'score' > 20   -- 'ExamplePlayer2', 30
SELECT stats -> 'tags', stats ->> '$.tags[0]' FROM players WHERE id = 1   -- '["red","fast"]', 'red'
SELECT json_extract(stats, '$.score', '$.tags[#-1]') FROM players         -- '[12,"fast"]', '[30,null]'
UPDATE players SET stats = json_object('score', 0, 'tags', json_array('new')) WHERE id = 2
SELECT stats FROM players WHERE id = 2                                    -- '{"score":0,"tags":["new"]}'
SELECT json_array(1, 'two', NULL, json('[3]'), '[3]')                     -- '[1,"two",null,[3],"[3]"]'
SELECT '[10,11,12]' -> 1, '[10,11,12]' ->> '[#-1]'                        -- '11', 12
UPDATE players SET stats = json_set(stats, '$.score', 31, '$.tags[#]', 'mvp') WHERE id = 2
SELECT json_remove('{"a":1,"b":[1,2]}', '$.b[0]'), json_patch('{"a":1,"b":2}', '{"b":null,"c":3}')
                                                                          -- '{"a":1,"b":[2]}', '{"a":1,"c":3}'
SELECT json_group_object(name, stats ->> 'score') FROM players            -- '{"ExamplePlayer":12,"ExamplePlayer2":31}'
```

In `json_set`, `json_insert`, and `json_replace`, each pair applies to the result of the one
before it, and a path that ends at a missing key or at the end of an array (`[#]`, or an
index equal to the length) adds the value there, making the objects and arrays a path
names on the way; a path through a value of another kind changes nothing. A NULL path is
skipped, and an even number of arguments fails with "json_set() needs an odd number of
arguments". With duplicate keys, the first one is changed.

Differences from SQLite:

- JSON5 is not read: `json('{a:1}')` fails with "malformed JSON", and `json_valid` with
  flags 2 checks RFC 8259 JSON. Flags 4 and 8 (JSONB) always give 0. `json_error_position`
  follows SQLite's own reading, JSON5 included, so it gives 0 for `'{a:1}'`, which the other
  functions refuse.
- Arrays and objects nested more than 512 deep are malformed JSON (SQLite allows 1,000), and
  a function whose result would be nested deeper fails with "JSON is nested more than 512
  levels deep": `json_set`, `json_insert`, or `json_replace` with a long path or a deep
  value, or `json_array`, `json_object`, `json_extract` with more than one path, or a JSON
  aggregate around JSON that is already 512 deep.
- `json_each` and `json_tree` aren't available, because FROM reads only tables. Neither are
  the `jsonb_` functions.

### Dates and times

With the [Date Time Library](../../lib_datetime/docs/README.md) (`lib_datetime`) loaded,
SQLite's date and time functions work, with its results: the same text forms, Julian day
numbers, modifiers, and the same answers for days past a month's end (`date('2023-02-31')`
is `'2023-03-03'`). Without it, each fails with a message such as "date needs the
lib_datetime mod".

| Form | Returns |
|---|---|
| `date(time, modifier, ...)` | `YYYY-MM-DD` |
| `time(time, modifier, ...)` | `HH:MM:SS`, or `HH:MM:SS.SSS` with the `subsec` modifier |
| `datetime(time, modifier, ...)` | `YYYY-MM-DD HH:MM:SS` |
| `julianday(time, modifier, ...)` | the Julian day number, a REAL |
| `unixepoch(time, modifier, ...)` | seconds since 1970, an INTEGER (a REAL with `subsec`) |
| `strftime(format, time, modifier, ...)` | `time` as `format` says |
| `timediff(a, b)` | how long from `b` to `a`, as `+YYYY-MM-DD HH:MM:SS.SSS` |
| `CURRENT_DATE`, `CURRENT_TIME`, `CURRENT_TIMESTAMP` | `date('now')`, `time('now')`, `datetime('now')` |

A time is `YYYY-MM-DD`, `YYYY-MM-DD HH:MM[:SS[.SSS]]` (with a `T` or a space between), or
`HH:MM[:SS[.SSS]]`, each with an optional zone (`Z`, `+HH:MM`, or `-HH:MM`); a number (a
Julian day number, or seconds with `unixepoch` or `auto`); or `'now'`. With no time, the
time is `'now'`. Dates run from `-4713-11-24` to `9999-12-31`, and anything else gives NULL,
as does a NULL argument or a modifier that isn't one.

The modifiers are SQLite's: `+N days`, `hours`, `minutes`, `seconds`, `months`, and `years`
(`-N` too, and `+HH:MM[:SS]` and `+YYYY-MM-DD`), `start of day`, `start of month`,
`start of year`, `weekday N` (0 is Sunday), `unixepoch`, `julianday`, `auto`, `subsec`,
`localtime`, and `utc`. `strftime` takes `%d %e %f %F %H %I %j %J %k %l %m %M %p %P %R %s
%S %T %u %w %W %Y %%`; any other gives NULL.

```sql
SELECT date('2027-01-15', '+1 month', 'start of month')       -- '2027-02-01'
SELECT datetime(1800000000, 'unixepoch')                       -- '2027-01-15 08:00:00'
SELECT strftime('%Y week %W, day %j', '2027-01-15')            -- '2027 week 02, day 015'
SELECT timediff('2027-03-01', '2027-01-15')                    -- '+0000-01-14 00:00:00.000'
SELECT count(*) FROM logins WHERE at > datetime('now', '-1 hour')
```

Differences from SQLite:

- `'now'` is the server's clock, to the second (SQLite's has milliseconds), the same for
  the whole statement. A function that reads it is never answered from an earlier run of a
  subquery.
- The `ceiling`, `floor`, `end of month`, `end of year`, and `end of day` modifiers and the
  `%G`, `%g`, `%U`, and `%V` codes of newer SQLite versions aren't read: they give NULL, as
  any modifier or code that isn't one does.
- `localtime` and `utc` use the database's `timeZone` option, UTC unless set, and the zone
  data of lib_datetime, where SQLite uses the computer's zone. The gates' databases use
  UTC, so `localtime` changes nothing there. A `utc` after `'now'` changes nothing too.

### IDs

With the [ID Library](../../lib_id/docs/README.md) (`lib_id`) loaded, these give a new id
on each call, as text. Without it, each fails with a message such as "uuid7 needs the
lib_id mod".

| Form | Returns |
|---|---|
| `uuid()` | a random UUID (version 4), such as `'0f8fad5b-d9cb-469f-a165-70867728950e'` |
| `uuid7()` | a UUID (version 7) that sorts by the time it was made |
| `ulid()` | a ULID, 26 characters, that sorts by the time it was made, and within one millisecond in the order made |

They work as column defaults: `id TEXT PRIMARY KEY DEFAULT (uuid7())` gives each row its own
(see [Tables and indexes](#tables-and-indexes)). A subquery that calls one is never
answered from an earlier run. SQLite has no `uuid7` or `ulid`; its `uuid` extension's
`uuid()` gives the same form as this one.

### Compression

With the [Pack Library](../../lib_pack/docs/README.md) (`lib_pack`) loaded, `compress(x)`
gives `x` as zlib data in Z85 text, what compressed pages store and lib_pack's
`Pack.decompressText` reads, and `uncompress(x)` gives the text back. Without it, each fails
with a message such as "compress needs the lib_pack mod".

```sql
UPDATE logs SET body = compress(body) WHERE id = ?
SELECT uncompress(body) FROM logs WHERE id = ?
```

- A NULL argument gives NULL, and `uncompress` of text that isn't compressed data gives NULL.
- Either result can be up to 32,768 bytes, like any text value. Text that hardly compresses
  grows by about a quarter, so `compress` of a long value can fail with "string or blob too
  big"; `uncompress` stops as soon as its output passes that size, and fails the same way.
- SQLite's `compress` extension works on blobs, which this engine doesn't have.

### Names

Table, column, and index names are case-insensitive and can be quoted with `"..."`,
`` `...` `` or `[...]`. Inside `"..."` and `` `...` ``, a doubled quote stands for one. A
name can't be empty.

`Sql.quoteName(name)` returns `name` in double quotes with each `"` inside doubled, so
any text can be joined into SQL as a name:

```luau
local t = Sql.quoteName('my "table"') -- "my ""table"""
db:exec("CREATE TABLE " .. t .. " (id INTEGER PRIMARY KEY, note TEXT)")
db:exec("INSERT INTO " .. t .. " (note) VALUES (?)", { playerText })
```

Quote names only. Values, such as text a player typed, go in parameters.

### Not supported

Each of these is an error, never silently ignored. The [Support](README.md#support) table
lists them next to what works.

- Statements: views, `CREATE TRIGGER` (use a [SQL Trigger](README.md#sql-trigger) gate or
  [`table:onChange`](#tableonchangecallback)), virtual tables, `PRAGMA` and the other database
  commands (`db:tableNames()` and `db:table()` describe the schema), `CREATE`, `DROP`, and
  `ALTER` inside a transaction, and, in the logic gates, transaction statements and more than
  one statement per run.
- Queries: `VALUES` as a query, `RIGHT`, `FULL`, and `NATURAL` joins, `JOIN ... USING`, window functions and
  `FILTER`, row values, `x IN table`, table-valued functions such as `json_each` and
  `json_tree`, `INDEXED BY` and `NOT INDEXED`, and an aggregate of only an outer query's
  columns inside a subquery.
- Changing rows: more than one `ON CONFLICT` clause, and an aggregate in the `SET` of
  `UPDATE ... FROM`.
- Tables: `DEFERRABLE INITIALLY DEFERRED`, `MATCH FULL`, and `MATCH PARTIAL` in a
  [foreign key](#foreign-keys), generated columns, `ON CONFLICT` in a constraint, a constraint
  added to a table that exists or removed from it (see [CHECK constraints](#check-constraints)
  for a way around it), `WITHOUT ROWID`, `TEMP` tables, indexes of expressions, partial indexes,
  and empty table and column names, also in `ALTER TABLE ... RENAME`.
- Types and collations: `BLOB` and `ANY`, blob literals (`x'...'`), sizes such as
  `VARCHAR(20)`, `COLLATE NOCASE` and `RTRIM`, and `COLLATE` in a column definition.
- Functions: the core functions not listed under [Functions](#functions), `iif` with other
  than 3 arguments, `ORDER BY` inside an aggregate's call, `json_array_insert`, and the
  `jsonb_` functions.

## Tests

Run the in-game tests with `require("@lib_helpers/server/api").test("sql")`.
