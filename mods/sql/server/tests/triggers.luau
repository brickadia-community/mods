--!nonstrict
-- Checks of what listeners hear (db_triggers.luau, table:onChange, and what the SQL Trigger gate
-- builds on): each event and each way to write, what is undone, the rows that foreign key
-- actions change, several databases on one storage, tables made, dropped, and renamed later,
-- callbacks that fail, wait, stop, or write, limits, and the parameters and transaction of a
-- gate's Statement. tests/oracle/trig_gen.py compares the order and values with SQLite.
-- check(name, ok, detail) counts each check.

local Database = require("../api")
local Gates = require("../gates")

return function(check: (string, any, any?) -> any)
	local NULL = Database.NULL
	local T = Database._triggers()

	local function eq(name: string, got, want)
		check(name, got == want, tostring(got))
	end

	-- A storage in memory that refuses its writes after the next broken ones, once it is set.
	local function storage()
		local real = Database.memoryStorage()
		local s = { key = {}, broken = nil }
		function s:readAll()
			return real:readAll()
		end
		function s:header(): string?
			return real:get(0)
		end
		function s:writeAll(entries)
			if s.broken then
				s.broken -= 1
				if s.broken < 0 then
					error("the storage refused the write", 0)
				end
			end
			real:writeAll(entries)
		end
		return s
	end
	-- A database over storages, whose list can change.
	local function over(list, options: any?)
		return Database.new({
			slots = function()
				local slots = {}
				for i, s in list do
					slots[i] = { storage = s, any = true }
				end
				return slots
			end,
		}, options)
	end

	-- A value, and a row's values in the order of names, as text.
	local function show(v): string
		return if v == nil then "-" else tostring(v)
	end
	local function values(names: { string }, row): string
		if row == nil then
			return ""
		end
		local out = {}
		for i, n in names do
			out[i] = show(row[n])
		end
		return "(" .. table.concat(out, ",") .. ")"
	end
	-- Listens to a table and keeps what it hears in log: "insert 1 (1,a); 2 (2,b)" for each call.
	local function listen(db, name: string, columns: string, log: { string }?)
		local names = string.split(columns, ",")
		local heard = log or {}
		local stop = db:table(name):onChange(function(event, rows)
			local out = {}
			for i, r in rows do
				local id = if r.oldId then `{r.oldId}>{r.id}` else tostring(r.id)
				out[i] = id .. " " .. values(names, r.old) .. values(names, r.new)
			end
			local text = event .. " " .. table.concat(out, "; ")
			table.insert(heard, if log then name .. " " .. text else text)
		end)
		return heard, stop
	end
	-- What a listener heard since the last look, once the waiting changes are delivered.
	local function take(heard: { string }): string
		T.fire()
		local out = table.concat(heard, " | ")
		table.clear(heard)
		return out
	end
	local function errorOf(db, sql: string, params: any?): string
		local ok, r = db:try(sql, params)
		return if ok then "no error" else tostring(r)
	end

	-- Each way to write -----------------------------------------------------------------
	do
		local db = Database.memory()
		db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT UNIQUE, n INTEGER)")
		local h, stop = listen(db, "t", "id,a,n")
		db:exec("INSERT INTO t VALUES (1, 'a', 5), (2, 'b', NULL)")
		eq("nothing is heard before the tick", #h, 0)
		eq("INSERT", take(h), "insert 1 (1,a,5); 2 (2,b,-)")
		db:exec("UPDATE t SET n = id * 10")
		eq("UPDATE", take(h), "update 1 (1,a,5)(1,a,10); 2 (2,b,-)(2,b,20)")
		db:exec("UPDATE t SET n = n WHERE id = 1")
		eq("an UPDATE to the same values counts", take(h), "update 1 (1,a,10)(1,a,10)")
		db:exec("UPDATE t SET id = 7 WHERE id = 2")
		eq("UPDATE of the row id", take(h), "update 2>7 (2,b,20)(7,b,20)")
		db:exec("UPDATE t SET n = 0 WHERE id = 99")
		db:exec("DELETE FROM t WHERE id = 99")
		db:exec("SELECT * FROM t")
		eq("a statement that changes nothing", take(h), "")
		db:exec("DELETE FROM t WHERE id = 7")
		eq("DELETE", take(h), "delete 7 (7,b,20)")
		db:exec("INSERT INTO t (a, n) SELECT a || '2', n FROM t")
		eq("INSERT ... SELECT", take(h), "insert 2 (2,a2,10)")
		db:exec("INSERT INTO t DEFAULT VALUES")
		eq("INSERT ... DEFAULT VALUES", take(h), "insert 3 (3,-,-)")
		db:exec("REPLACE INTO t VALUES (3, 'a', 1)")
		eq("REPLACE", take(h), "delete 3 (3,-,-); 1 (1,a,10) | insert 3 (3,a,1)")
		db:exec("INSERT OR REPLACE INTO t VALUES (9, 'x', 1), (10, 'x', 2), (11, 'y', 3)")
		eq(
			"rows that replace each other",
			take(h),
			"insert 9 (9,x,1); 10 (10,x,2); 11 (11,y,3) | delete 9 (9,x,1)"
		)
		db:exec("INSERT OR REPLACE INTO t VALUES (10, 'v', 1), (10, 'x', 2)")
		eq(
			"changes of one row stay in order",
			take(h),
			"delete 10 (10,x,2) | insert 10 (10,v,1) | delete 10 (10,v,1) | insert 10 (10,x,2)"
		)
		db:exec("UPDATE OR REPLACE t SET a = 'x' WHERE id = 11")
		eq("UPDATE OR REPLACE", take(h), "delete 10 (10,x,2) | update 11 (11,y,3)(11,x,3)")
		db:exec("INSERT OR IGNORE INTO t VALUES (11, 'p', 1), (12, 'x', 1), (13, 'q', 1)")
		eq("OR IGNORE skips rows", take(h), "insert 13 (13,q,1)")
		local up = "INSERT INTO t VALUES (13, 'q', 4), (14, 'r', 4), (15, 'x', 9) "
			.. "ON CONFLICT DO UPDATE SET n = excluded.n WHERE excluded.n < 9"
		eq("an upsert", errorOf(db, up), "no error")
		eq("counts as what it did", take(h), "update 13 (13,q,1)(13,q,4) | insert 14 (14,r,4)")
		db:exec("INSERT INTO t VALUES (13, 'q', 4) ON CONFLICT DO NOTHING")
		eq("DO NOTHING", take(h), "")
		db:exec("CREATE TABLE u (id INTEGER PRIMARY KEY, n INTEGER)")
		db:exec("INSERT INTO u VALUES (13, 50), (14, 60)")
		db:exec("UPDATE t SET n = u.n FROM u WHERE u.id = t.id")
		eq("UPDATE ... FROM", take(h), "update 13 (13,q,4)(13,q,50); 14 (14,r,4)(14,r,60)")
		local tab = db:table("t")
		eq("table:set of a new row", tostring(tab:set(nil, { a = "s" })), "15")
		tab:set(15, { n = 2 })
		tab:set(20, { n = 3 })
		tab:trySet(20, { n = 4 })
		tab:delete(20)
		tab:delete(21)
		eq(
			"table:set, trySet, and delete",
			take(h),
			"insert 15 (15,s,-) | update 15 (15,s,-)(15,s,2) | insert 20 (20,-,3) | "
				.. "update 20 (20,-,3)(20,-,4) | delete 20 (20,-,4)"
		)
		db:exec("INSERT INTO t VALUES (30, 'z', 1); UPDATE t SET n = 2 WHERE id = 30; SELECT 1")
		eq("each statement of a call", take(h), "insert 30 (30,z,1) | update 30 (30,z,1)(30,z,2)")
		db:exec("ALTER TABLE t ADD COLUMN extra INTEGER DEFAULT 1")
		db:exec("ALTER TABLE t DROP COLUMN extra")
		db:exec("CREATE INDEX tn ON t (n)")
		db:exec("DROP INDEX tn")
		db:exec("CREATE TABLE copy AS SELECT * FROM t")
		eq("ALTER TABLE, CREATE INDEX, and CREATE TABLE ... AS", take(h), "")
		db:exec("INSERT INTO t (id) VALUES (40)")
		stop()
		stop()
		eq("a stopped listener doesn't get what still waited", take(h), "")
		db:exec("DELETE FROM t")
		eq("nor anything after", take(h), "")
	end

	-- values of every type, and a table without an INTEGER PRIMARY KEY
	do
		local db = Database.memory()
		db:exec('CREATE TABLE t ("my col" REAL, "Ü" BOOLEAN, s TEXT)')
		local got
		db:table("T"):onChange(function(event, rows)
			got = { event, rows }
		end)
		db:exec("INSERT INTO t VALUES (1.5, TRUE, '')")
		T.fire()
		local r = got and got[2][1] or { new = {} }
		check("the event", got and got[1] == "insert", got and got[1])
		check("the id is an integer", tostring(r.id) == "1" and type(r.id) == "integer", type(r.id))
		check("values keep their types", r.new["my col"] == 1.5 and r.new["Ü"] == true)
		check("empty text isn't NULL", r.new.s == "", r.new.s)
		check("no old values on an insert", r.old == nil and r.oldId == nil)
		db:exec("UPDATE t SET rowid = 9, s = NULL")
		T.fire()
		r = got[2][1]
		check("a row id without a column", `{r.oldId}>{r.id}` == "1>9", r.id)
		check("NULL is left out", r.new.s == nil and r.old.s == "")
		check("no NULL value is given", r.new.s ~= NULL)
	end

	do
		-- a Vector3 or a Color can be changed in place: a callback's are its own
		local db = Database.memory()
		db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, c COLOR UNIQUE, v VECTOR)")
		local seen = {}
		for _ = 1, 2 do
			db:table("t"):onChange(function(_, rows)
				table.insert(seen, rows[1].new.v.x)
				rows[1].new.v.x, rows[1].new.c.r = 80, 80
			end)
		end
		local c, v = Color(1, 2, 3, 255), Vector3(1, 2, 3)
		db:exec("INSERT INTO t VALUES (1, ?, ?)", { c, v })
		T.fire()
		eq("each callback gets values of its own", table.concat(seen, " "), "1 1")
		check(
			"and the table keeps its",
			db:exec("SELECT v FROM t WHERE c = ?", { c }).values[1][1].x == 1
		)
	end

	-- What is undone fires nothing ------------------------------------------------------
	do
		local db = Database.memory()
		db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT UNIQUE)")
		db:exec("INSERT INTO t VALUES (1, 'a'), (2, 'b')")
		local h = listen(db, "t", "id,a")
		local e = errorOf(db, "INSERT INTO t VALUES (3, 'c'), (4, 'a')")
		check("a statement that fails", string.find(e, "UNIQUE", 1, true), e)
		eq("fires nothing", take(h), "")
		e = errorOf(db, "INSERT OR FAIL INTO t VALUES (3, 'c'), (4, 'a'), (5, 'd')")
		check("OR FAIL", string.find(e, "UNIQUE", 1, true), e)
		eq("fires for the rows it keeps", take(h), "insert 3 (3,c)")
		e = errorOf(db, "UPDATE OR FAIL t SET a = 'z' WHERE id < 3")
		eq("so does UPDATE OR FAIL", take(h), "update 1 (1,a)(1,z)")

		db:exec("BEGIN; INSERT INTO t VALUES (4, 'd'); UPDATE t SET a = 'e' WHERE id = 4")
		eq("an open transaction fires nothing", take(h), "")
		db:exec("COMMIT")
		eq("its COMMIT fires each statement", take(h), "insert 4 (4,d) | update 4 (4,d)(4,e)")
		db:exec("BEGIN; DELETE FROM t; ROLLBACK")
		eq("ROLLBACK", take(h), "")
		db:exec("BEGIN; INSERT INTO t VALUES (5, 'f'); SAVEPOINT s; INSERT INTO t VALUES (6, 'g')")
		db:exec("ROLLBACK TO s; INSERT INTO t VALUES (7, 'h'); RELEASE s; COMMIT")
		eq("ROLLBACK TO and RELEASE", take(h), "insert 5 (5,f) | insert 7 (7,h)")
		db:exec("SAVEPOINT a; DELETE FROM t WHERE id = 5; SAVEPOINT b; DELETE FROM t WHERE id = 7")
		db:exec("RELEASE b")
		eq("RELEASE of an inner savepoint", take(h), "")
		db:exec("RELEASE a")
		eq("and of the outer one", take(h), "delete 5 (5,f) | delete 7 (7,h)")
		db:exec("BEGIN; INSERT INTO t VALUES (8, 'i'); DELETE FROM t WHERE id = 8; COMMIT")
		eq("a row that came and went in one", take(h), "insert 8 (8,i) | delete 8 (8,i)")
		db:exec("BEGIN; INSERT INTO t VALUES (8, 'i')")
		e = errorOf(db, "INSERT OR ROLLBACK INTO t VALUES (9, 'i')")
		eq("OR ROLLBACK", take(h), "")
		e = errorOf(db, "COMMIT")
		check("ended the transaction", string.find(e, "no transaction", 1, true), e)

		db:transaction(function()
			db:exec("UPDATE t SET a = 'j' WHERE id = 4")
			pcall(db.exec, db, "INSERT INTO t VALUES (10, 'k'), (11, 'j')")
			pcall(db.transaction, db, function()
				db:exec("DELETE FROM t")
				error("no", 0)
			end)
			db:transaction(function()
				db:exec("UPDATE t SET a = 'l' WHERE id = 4")
			end)
		end)
		eq(
			"db:transaction, with parts undone",
			take(h),
			"update 4 (4,e)(4,j) | update 4 (4,j)(4,l)"
		)
		pcall(db.transaction, db, function()
			db:exec("DELETE FROM t")
			error("no", 0)
		end)
		eq("db:transaction that fails", take(h), "")
	end
	do
		-- a write that a storage refuses, alone and as the second table of a transaction
		local a, b = storage(), storage()
		local db = over({ a, b })
		db:exec("CREATE TABLE a (id INTEGER PRIMARY KEY); CREATE TABLE b (id INTEGER PRIMARY KEY)")
		local h = listen(db, "a", "id")
		a.broken = 0
		local e = errorOf(db, "INSERT INTO a VALUES (1)")
		check("a refused write", string.find(e, "refused", 1, true), e)
		eq("fires nothing", take(h), "")
		a.broken, b.broken = nil, 0
		db:exec("BEGIN; INSERT INTO a VALUES (2); INSERT INTO b VALUES (2)")
		e = errorOf(db, "COMMIT")
		check("a COMMIT with a refused write", string.find(e, "refused", 1, true), e)
		eq("fires nothing for the table put back", take(h), "")
		b.broken = nil
		db:exec("INSERT INTO a VALUES (3)")
		eq("the next write does", take(h), "insert 3 (3)")
	end
	do
		-- a statement that runs again for a regex budget
		local db = Database.memory()
		local ok = pcall(db.exec, db, "CREATE TABLE p (id INTEGER PRIMARY KEY, k TEXT UNIQUE)")
		local made = ok
			and db:try(
				"CREATE TABLE c (id INTEGER PRIMARY KEY, k TEXT REFERENCES p (k) "
					.. "ON UPDATE CASCADE CHECK (k REGEXP '^[a-z]+$'))"
			)
			and db:try("INSERT INTO p VALUES (1, 'aa')")
			and db:try("INSERT INTO c VALUES (1, 'aa')")
		if made then
			local log = {}
			listen(db, "p", "id,k", log)
			listen(db, "c", "id,k", log)
			db:exec("UPDATE p SET k = 'bb'")
			eq(
				"a statement that starts again fires once",
				take(log),
				"p update 1 (1,aa)(1,bb) | c update 1 (1,aa)(1,bb)"
			)
		end
	end

	-- Foreign key actions ---------------------------------------------------------------
	do
		local db = Database.memory()
		db:exec([[CREATE TABLE p (id INTEGER PRIMARY KEY, k INTEGER UNIQUE);
			CREATE TABLE c (id INTEGER PRIMARY KEY, p INTEGER REFERENCES p ON DELETE CASCADE,
				k INTEGER DEFAULT 0 REFERENCES p (k) ON UPDATE CASCADE ON DELETE SET NULL);
			INSERT INTO p VALUES (1, 10), (2, 20), (3, 0);
			INSERT INTO c VALUES (1, 1, 20), (2, 2, 20), (3, 2, 10)]])
		local log = {}
		listen(db, "c", "id,p,k", log)
		listen(db, "p", "id,k", log)
		db:exec("UPDATE p SET k = k + 1 WHERE id = 2")
		eq(
			"ON UPDATE CASCADE",
			take(log),
			"p update 2 (2,20)(2,21) | c update 1 (1,1,20)(1,1,21); 2 (2,2,20)(2,2,21)"
		)
		db:exec("DELETE FROM p WHERE id = 2")
		eq(
			"ON DELETE CASCADE and SET NULL",
			take(log),
			"p delete 2 (2,21) | c update 1 (1,1,21)(1,1,-); 2 (2,2,21)(2,2,-) | "
				.. "c delete 2 (2,2,-); 3 (3,2,10)"
		)
		db:exec("INSERT OR REPLACE INTO p VALUES (1, 11)")
		eq(
			"the rows that OR REPLACE deletes",
			take(log),
			"p delete 1 (1,10) | p insert 1 (1,11) | c delete 1 (1,1,-)"
		)
		db:exec("INSERT INTO c VALUES (5, 1, 11)")
		take(log)
		db:exec("DROP TABLE p")
		eq(
			"DROP TABLE fires for the rows of other tables alone",
			take(log),
			"c update 5 (5,1,11)(5,1,-) | c delete 5 (5,1,-)"
		)
	end
	do
		-- a table that points at itself: a row changed by the statement and by its actions
		local db = Database.memory()
		db:exec([[CREATE TABLE s (id INTEGER PRIMARY KEY,
				up INTEGER REFERENCES s ON DELETE CASCADE ON UPDATE CASCADE);
			INSERT INTO s VALUES (1, 1), (2, 1), (3, 2)]])
		local h = listen(db, "s", "id,up")
		db:exec("UPDATE s SET id = 5 WHERE id = 1")
		eq(
			"a row changed twice by one statement",
			take(h),
			"update 1>5 (1,1)(5,1); 2 (2,1)(2,5); 5 (5,1)(5,5)"
		)
		db:exec("DELETE FROM s WHERE id = 5")
		eq("a chain of deletes", take(h), "delete 5 (5,5); 2 (2,5); 3 (3,2)")
		db:exec("INSERT INTO s VALUES (1, 1); DROP TABLE s")
		eq("DROP TABLE of a table that points at itself", take(h), "insert 1 (1,1)")
	end

	-- Databases that share a storage ----------------------------------------------------
	do
		local a, b = storage(), storage()
		local one, two, alone = over({ a, b }), over({ b, a }), Database.open({ storage = a })
		one:exec("CREATE TABLE a (id INTEGER PRIMARY KEY); CREATE TABLE b (id INTEGER PRIMARY KEY)")
		local h1, h2 = listen(one, "a", "id"), listen(alone, "a", "id")
		two:exec("INSERT INTO a VALUES (1)")
		eq("a write through another database", take(h1), "insert 1 (1)")
		eq("reaches each listener", take(h2), "insert 1 (1)")
		alone:exec("DELETE FROM a")
		eq("from a database of the table alone", take(h1) .. take(h2), "delete 1 (1)delete 1 (1)")
		-- the storage's rows are read anew
		Database.forget(a.key)
		two:exec("INSERT INTO a VALUES (2)")
		eq("after its rows were forgotten", take(h1), "insert 2 (2)")
		-- the table isn't in the first database any more
		take(h2)
		local w = T.watcher({ push = function() end })
		T.aim(w, one, "nothing", { insert = true }, nil)
		eq("a missing table is named", w.problem, "no such table: nothing")
		T.stop(w)
	end

	-- Tables made, dropped, and renamed later -------------------------------------------
	do
		local db = Database.memory()
		local h = listen(db, "Later", "id")
		db:exec("CREATE TABLE other (id INTEGER PRIMARY KEY); INSERT INTO other VALUES (1)")
		db:exec("CREATE TABLE later (id INTEGER PRIMARY KEY); INSERT INTO later VALUES (1)")
		eq("a table made after its listener", take(h), "insert 1 (1)")
		db:exec("INSERT INTO later VALUES (2); DROP TABLE later")
		eq("a change before DROP TABLE", take(h), "insert 2 (2)")
		db:exec("CREATE TABLE later AS SELECT id FROM other; INSERT INTO later VALUES (5)")
		eq("the table made again", take(h), "insert 2 (5)")
		db:exec("ALTER TABLE later RENAME TO gone; INSERT INTO gone VALUES (6)")
		eq("one with another name now", take(h), "")
		db:exec("ALTER TABLE other RENAME TO later; INSERT INTO later VALUES (7)")
		eq("another table that got the name", take(h), "insert 7 (7)")
		db:exec("INSERT INTO LATER VALUES (8)")
		eq("the letters' case doesn't matter", take(h), "insert 8 (8)")
		db:exec("ALTER TABLE later RENAME COLUMN id TO num")
		local h2 = listen(db, "later", "num")
		db:exec("DELETE FROM later WHERE num = 8")
		eq("a renamed column", take(h2), "delete 8 (8)")
	end
	do
		-- made by another database on the same storage
		local a = storage()
		local one, two = over({ a }), over({ a })
		local h = listen(one, "t", "id")
		two:exec("CREATE TABLE t (id INTEGER PRIMARY KEY); INSERT INTO t VALUES (1)")
		eq("a table made through another database", take(h), "insert 1 (1)")
	end

	-- Callbacks -------------------------------------------------------------------------
	do
		local db = Database.memory()
		db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT)")
		local t = db:table("t")
		local e = select(2, pcall(t.onChange, t, "no"))
		check("a callback must be a function", string.find(tostring(e), "takes a function"), e)
		local heard = {}
		local stopLast, stopSelf
		t:onChange(function(_, rows)
			rows[1].new.a, rows[1].id = "spoiled", -1
			rows[2] = nil
		end)
		t:onChange(function()
			error("a callback of the tests that fails")
		end)
		t:onChange(function()
			-- in the game this waits in a task of its own, and elsewhere it never comes back
			coroutine.yield()
		end)
		stopSelf = t:onChange(function(event)
			table.insert(heard, "self " .. event)
			stopSelf()
			stopLast()
		end)
		stopLast = t:onChange(function(event)
			table.insert(heard, "last " .. event)
		end)
		t:onChange(function(_, rows)
			table.insert(heard, `{rows[1].id}{rows[1].new.a}{#rows}`)
		end)
		db:exec("INSERT INTO t VALUES (1, 'a'), (2, 'b')")
		eq(
			"callbacks that fail, wait, change their rows, and stop others",
			take(heard),
			"self insert | 1a2"
		)
		db:exec("INSERT INTO t VALUES (3, 'c')")
		eq("the stopped ones stay stopped", take(heard), "3c1")
	end
	do
		-- a callback that writes to its own table goes on, one step each tick
		local db = Database.memory()
		db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT)")
		local calls = 0
		local stop = db:table("t"):onChange(function(event)
			calls += 1
			db:exec("INSERT INTO t (a) VALUES (?)", { event })
		end)
		db:exec("INSERT INTO t (a) VALUES ('first')")
		T.fire()
		eq("a callback that writes to its own table runs once a tick", calls, 1)
		T.fire()
		T.fire()
		eq("and again on the next ticks", calls, 3)
		stop()
		T.fire()
		eq("until it is stopped", calls, 3)
		-- one that opens a transaction and a listener
		local h = {}
		stop = db:table("t"):onChange(function()
			db:transaction(function()
				db:exec("CREATE TABLE no (id INTEGER)")
			end)
		end)
		local stop2 = db:table("t"):onChange(function(event)
			table.insert(h, event)
			db:table("t"):onChange(function(late)
				table.insert(h, "late " .. late)
			end)
		end)
		db:exec("DELETE FROM t")
		eq("a listener added by a callback hears the next change", take(h), "delete")
		stop()
		stop2()
		db:exec("INSERT INTO t (a) VALUES ('x')")
		eq("only", take(h), "late insert")
	end
	do
		-- the time a tick gives, and the number of the newest item
		local db = Database.memory()
		db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY)")
		local h = listen(db, "t", "id")
		T.fire()
		db:exec("INSERT INTO t VALUES (1); INSERT INTO t VALUES (2)")
		local upTo = T.last()
		db:exec("INSERT INTO t VALUES (3)")
		T.fire(0, upTo)
		eq("a tick with no time left still makes one call", #h, 1)
		T.fire(1000, upTo)
		eq(
			"changes from the tick itself wait for the next",
			table.concat(h, " | "),
			"insert 1 (1) | insert 2 (2)"
		)
		check("they still wait", T.waiting())
		T.fire()
		check("until then", not T.waiting() and #h == 3, #h)
	end

	-- Limits ----------------------------------------------------------------------------
	do
		local L = T.limits
		local items, rows, all, most = L.MAX_ITEMS, L.MAX_ROWS, L.MAX_ALL_ROWS, L.MAX_HELD
		L.MAX_ITEMS, L.MAX_ROWS, L.MAX_HELD = 3, 10, 5
		local ok, err = pcall(function()
			local db = Database.memory()
			db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, n INTEGER)")
			local got, lost = {}, 0
			local w = T.watcher({
				push = function(item)
					table.insert(got, item)
				end,
				onLost = function()
					lost += 1
				end,
			})
			T.aim(w, db, "t", { insert = true, delete = true }, nil)
			for i = 1, 5 do
				db:exec("INSERT INTO t VALUES (?, 0)", { i })
			end
			eq("only so many changes wait: the newest are dropped", #got .. " " .. lost, "3 2")
			check(
				"the oldest stay",
				#got == 3 and got[1].changes[1][3] == 1 and got[3].changes[1][3] == 3
			)
			for _, item in got do
				T.release(w, item)
				T.release(w, item)
			end
			eq("done ones make room", w.items .. " " .. w.rows, "0 0")
			got, lost = {}, 0
			db:exec(
				"WITH RECURSIVE c(x) AS (SELECT 10 UNION ALL SELECT x + 1 FROM c WHERE x < 30) "
					.. "INSERT INTO t SELECT x, 0 FROM c"
			)
			eq("a big change alone is taken", #got .. " " .. lost, "1 0")
			db:exec("DELETE FROM t WHERE id = 1")
			eq("and nothing more until it is done", #got .. " " .. lost, "1 1")
			T.release(w, got[1])
			got, lost = {}, 0
			db:exec(
				"BEGIN; DELETE FROM t WHERE id < 5; DELETE FROM t WHERE id > 25; "
					.. "DELETE FROM t WHERE id = 20; COMMIT"
			)
			eq("a transaction keeps only so many", #got .. " " .. lost, "2 1")
			T.stop(w)
			db:exec("DELETE FROM t")
			eq("a stopped watcher gets nothing", #got, 2)
			local tbl = db.list[1]
			check("and leaves nothing behind", #tbl.box.list == 0 and not tbl.box.delete)
			eq("nor anything that counts as waiting", w.items .. " " .. w.rows, "0 0")

			-- several watchers of one table
			db:exec("ALTER TABLE t ADD COLUMN m INTEGER")
			local heard, all = {}, {}
			local function watch(name: string, events, columns)
				local x
				x = T.watcher({
					push = function(item)
						heard[name] = item
					end,
					onLost = function()
						heard[name] = "lost"
					end,
				})
				T.aim(x, db, "t", events, columns)
				table.insert(all, x)
				return x
			end
			local inserts = watch("inserts", { insert = true })
			watch("inserts too", { insert = true, delete = true })
			watch("deletes", { delete = true })
			watch("updates of m", { update = true }, { m = "m" })
			db:exec("INSERT INTO t (id, n) VALUES (1, 0), (2, 0)")
			check(
				"watchers of the same changes share one list",
				heard.inserts.changes == heard["inserts too"].changes
					and #heard.inserts.changes == 2
			)
			check("and others get none", not heard.deletes and not heard["updates of m"])
			T.release(inserts, heard.inserts)
			table.clear(heard)
			db:exec(
				"BEGIN; UPDATE t SET n = 1; INSERT INTO t (n) VALUES (1), (2), (3), (4); "
					.. "UPDATE t SET n = 2; COMMIT"
			)
			check(
				"a dropped statement is told to the ones who asked for its changes",
				heard.inserts == "lost"
					and heard["inserts too"] == "lost"
					and not heard.deletes
					and not heard["updates of m"]
			)

			-- the changes that wait in all, which a watcher with few of them doesn't mind
			L.MAX_ROWS, L.MAX_ALL_ROWS = 100, 1
			local few = L.FEW_ROWS
			L.FEW_ROWS = 3
			for _, x in all do
				T.clear(x)
			end
			table.clear(heard)
			watch("big", { update = true })
			db:exec("UPDATE t SET n = 3")
			check("a big change is taken while nothing waits", #heard.big.changes > 3)
			db:exec("INSERT INTO t (n) VALUES (1)")
			check("others still get theirs while it waits", #heard.inserts.changes == 1)
			db:exec("INSERT INTO t (n) VALUES (1), (2), (3)")
			check("up to a few", heard.inserts == "lost", heard.inserts)
			L.FEW_ROWS = few

			-- the items that wait in all
			for _, x in all do
				T.clear(x)
			end
			table.clear(heard)
			L.MAX_ALL_ROWS = 1000
			local allItems, fewItems = L.MAX_ALL_ITEMS, L.FEW_ITEMS
			L.MAX_ALL_ITEMS, L.FEW_ITEMS = 1, 2
			db:exec("INSERT INTO t (n) VALUES (1)")
			db:exec("INSERT INTO t (n) VALUES (1)")
			check("a watcher with few items gets more", #heard.inserts.changes == 1)
			db:exec("INSERT INTO t (n) VALUES (1)")
			check("one with many doesn't, past the most in all", heard.inserts == "lost")
			L.MAX_ALL_ITEMS, L.FEW_ITEMS = allItems, fewItems
			for _, x in all do
				T.stop(x)
			end
		end)
		L.MAX_ITEMS, L.MAX_ROWS, L.MAX_ALL_ROWS, L.MAX_HELD = items, rows, all, most
		check("the limits", ok, tostring(err))
	end
	do
		-- a table nobody listens to notes nothing, and one with a listener only what it asked for
		local db = Database.memory()
		db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT, b TEXT)")
		db:exec("BEGIN; INSERT INTO t VALUES (1, 'a', 'b')")
		check("no changes are kept without a listener", db.tx.lists == nil and db.tx.events == nil)
		db:exec("COMMIT")
		local got = {}
		local w
		w = T.watcher({
			push = function(item)
				for _, e in item.changes do
					table.insert(got, e[2] .. e[3])
				end
				T.release(w, item)
			end,
		})
		T.aim(w, db, "t", { update = true }, { a = "a", nope = "nope" })
		eq("a column the table doesn't have", w.problem, "table t has no column named nope")
		T.aim(w, db, "t", { update = true }, { a = "A" })
		eq("a column's case doesn't matter", w.problem, nil)
		db:exec("BEGIN; INSERT INTO t VALUES (2, 'c', 'd'); DELETE FROM t WHERE id = 2")
		check("nor for events it doesn't ask for", db.tx.lists == nil)
		db:exec("COMMIT; UPDATE t SET b = 'x'; UPDATE t SET a = a; UPDATE t SET b = 'y', a = 'z'")
		db:exec("INSERT INTO t VALUES (1, 'q', 'q') ON CONFLICT DO UPDATE SET b = 'u'")
		eq("Columns: updates that set one of them", table.concat(got, " "), "update1 update1")
		db:exec("INSERT INTO t VALUES (1, 'q', 'q') ON CONFLICT DO UPDATE SET a = 'u'")
		eq("and upserts", #got, 3)
		T.aim(w, db, "t", { update = true }, { id = "id" })
		db:exec("UPDATE t SET rowid = 4; UPDATE t SET id = 5; UPDATE t SET a = 'k'")
		eq("the primary key by any name", table.concat(got, " ", 4), "update4 update5")
		T.stop(w)
	end

	-- A gate's Statement ----------------------------------------------------------------
	do
		local function names(sql: string, cols: { string }): string
			local ok, r = pcall(T.bindings, sql, cols)
			if not ok then
				return Database.errorText(r) .. " @" .. tostring(Database.errorPosition(r))
			end
			local out = {}
			for i, b in r do
				out[i] = b[1] .. "=" .. b[2] .. b[3]
			end
			return table.concat(out, " ")
		end
		local cols = { "id", "Price", "max speed", "a-b", "Straße" }
		eq(
			"what each parameter stands for",
			names(
				"SELECT :event, :new_price, $OLD_Price, @new_max_speed, :new_price, :old_a_b",
				cols
			),
			"event=event0 new_price=new2 OLD_Price=old2 new_max_speed=new3 old_a_b=old4"
		)
		eq("letters outside ASCII", names("SELECT :new_Straße", cols), "new_Straße=new5")
		eq("the row id", names("SELECT :old_rowid", cols), "old_rowid=old0")
		eq("a column named rowid", names("SELECT :old_rowid", { "a", "rowid" }), "old_rowid=old2")
		eq(
			"a column that isn't there",
			names("SELECT 1, :new_nope", cols),
			"no such column: nope (in :new_nope) @11"
		)
		eq(
			"a name that is none of them",
			names("SELECT :price", cols),
			"no such value: price\n(use :event, :old_<column>, or :new_<column>) @8"
		)
		eq(
			"a ?",
			names("SELECT ?", cols),
			"use :event, :old_<column>, and :new_<column> in place of ? @8"
		)
		eq(
			"two columns that look alike",
			names("SELECT :new_a_b", { "a b", "c", "a_b" }),
			":new_a_b can mean the column a b or a_b:\nrename one of them @8"
		)
		eq(
			"are fine while nothing uses them",
			names("SELECT :new_c", { "a b", "c", "a_b" }),
			"new_c=new2"
		)
		eq("no parameters", names("DELETE FROM t", cols), "")
		eq(
			"two statements",
			names("SELECT 1; SELECT 2", cols),
			"a logic gate runs one statement at a time:\n"
				.. "run several in one call from Lua, with sql's db:exec @10"
		)
		eq("one and semicolons", names("; /* a */; SELECT :new_id;;", cols), "new_id=new1")
		eq(
			"with its places",
			names("; SELECT :new_no;", cols),
			"no such column: no (in :new_no) @10"
		)
		eq("only a comment", names("-- nothing", cols), "empty statement @nil")
	end
	do
		local db = Database.memory()
		db:exec([[CREATE TABLE items (id INTEGER PRIMARY KEY, price INTEGER);
			CREATE TABLE price_log (item_id INTEGER, was INTEGER, now INTEGER, what TEXT)]])
		local items = {}
		local w = T.watcher({
			push = function(item)
				table.insert(items, item)
			end,
		})
		T.aim(w, db, "items", { insert = true, update = true, delete = true }, nil)
		-- what a gate does with each waiting change: its result, and the error's place and row
		local function each(sql: string, opts: any?): string
			local out, list = {}, items
			items = {}
			for _, item in list do
				local binds = T.bindings(sql, item.names)
				local ok, why, at, row = db:_each(sql, #item.changes, function(i)
					return T.paramsFor(binds, item.changes[i])
				end, opts or { maxTime = 1000, oneStatement = true })
				table.insert(
					out,
					if ok then "ok" else why .. " @" .. tostring(at) .. " row " .. row
				)
				T.release(w, item)
			end
			return table.concat(out, " | ")
		end
		local function log(): string
			local out = {}
			for i, r in db:exec("SELECT * FROM price_log ORDER BY rowid").values do
				local vs = {}
				for j = 1, 4 do
					vs[j] = if r[j] == NULL then "-" else tostring(r[j])
				end
				out[i] = table.concat(vs, ",")
			end
			db:exec("DELETE FROM price_log")
			return table.concat(out, ";")
		end
		local LOG = "INSERT INTO price_log "
			.. "VALUES (coalesce(:new_id, :old_id), :old_price, :new_price, :event)"
		db:exec([[INSERT INTO items VALUES (1, 5), (2, NULL); UPDATE items SET price = 7;
			DELETE FROM items WHERE id = 1]])
		eq("Statement for each change", each(LOG .. " ; "), "ok | ok | ok")
		eq(
			"with the old and new values, or NULL",
			log(),
			"1,-,5,insert;2,-,-,insert;1,5,7,update;2,-,7,update;1,7,-,delete"
		)
		db:exec("INSERT INTO items VALUES (3, 1), (4, 2), (5, 3)")
		db:exec("CREATE UNIQUE INDEX one_price ON price_log (now)")
		db:exec("INSERT INTO price_log (now) VALUES (3)")
		eq("a row that fails", each(LOG), "UNIQUE constraint failed: price_log.now @nil row 3")
		eq("undoes the rows before it", log(), "-,-,3,-")
		eq(
			"and leaves the change",
			tostring(db:exec("SELECT count(*) FROM items").values[1][1]),
			"4"
		)
		db:exec("INSERT INTO items VALUES (7, 1)")
		eq("an error's place", each("  SELECT 1, nope"), "no such column: nope @13 row 1")
		db:exec("INSERT INTO items VALUES (8, 1)")
		eq(
			"CREATE",
			each("CREATE TABLE x (a INTEGER)"),
			"CREATE, DROP, and ALTER can't run inside a transaction @nil row 1"
		)
		db:exec("INSERT INTO items VALUES (9, 1)")
		eq("BEGIN", string.sub(each("BEGIN"), 1, 5), "BEGIN")
		db:exec("INSERT INTO items VALUES (10, 1), (11, 1)")
		local late = each(LOG, { maxTime = 0, oneStatement = true })
		check(
			"the time limit",
			string.find(late, "query too large: it ran longer than 0 ms", 1, true),
			late
		)
		eq("undoes all of them", log(), "")
		db:exec("INSERT INTO items VALUES (12, 1); BEGIN; INSERT INTO items VALUES (13, 1)")
		local open = each(LOG)
		check("a transaction that is open", string.find(open, "hasn't ended", 1, true), open)
		db:exec("COMMIT")
		each(LOG)
		eq("the next change is logged", log(), "13,-,1,insert")
		-- a Statement that changes the watched table is a change of its own
		db:exec("INSERT INTO items VALUES (20, 1), (21, 1)")
		eq(
			"a Statement on its own table",
			each("UPDATE items SET price = 2 WHERE id = :new_id"),
			"ok"
		)
		eq("fires for each of its runs", #items, 2)
		T.stop(w)
	end

	-- The Columns setting
	do
		local function list(text: string): string
			local out = {}
			for l, name in Gates.columnList(text) or {} do
				table.insert(out, l .. "=" .. name)
			end
			table.sort(out)
			return table.concat(out, " ")
		end
		check("no columns", Gates.columnList("") == nil and Gates.columnList(" , ,") == nil)
		local began = os.clock()
		Gates.columnList("a" .. string.rep(" ", 30000) .. "b")
		check("a long run of spaces takes no time", os.clock() - began < 0.02)
		eq("one column", list(" Price "), "price=Price")
		eq(
			"several",
			list("price,Stock , max speed,"),
			"max speed=max speed price=price stock=Stock"
		)
		eq("quoted names", list('"a,b", [c d],`e`'), "a,b=a,b c d=c d e=e")
		eq("an open quote is part of a name", list('"a, b'), '"a="a b=b')
	end
end
