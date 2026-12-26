--!nonstrict
-- Checks of the transaction statements that SQLite can't answer: other database objects
-- while one is open, maxIdleTime, a content reload of sql, a database object dropped with
-- one open, db:transaction inside them, the refusals for logic gates, and calls of several
-- statements. The statement rules themselves are in the tx corpora.

local Database = require("../api")
local Stamp = require("../db_stamp")

return function(check: (string, any, any?) -> any)
	local function has(e, text: string): boolean
		return string.find(tostring(e), text, 1, true) ~= nil
	end

	-- two databases over the same two in-memory tables
	local function pair(options)
		local slots = {
			{ storage = Database.memoryStorage(), name = "k" },
			{ storage = Database.memoryStorage(), name = "m" },
		}
		local provider = {
			slots = function()
				return slots
			end,
		}
		local a, b = Database.new(provider, options), Database.new(provider)
		assert(a:try("CREATE TABLE k (id INTEGER PRIMARY KEY, v INTEGER UNIQUE)"))
		assert(a:try("CREATE TABLE m (id INTEGER PRIMARY KEY, v INTEGER)"))
		assert(a:try("INSERT INTO k (v) VALUES (1), (2)"))
		assert(a:try("INSERT INTO m (v) VALUES (10)"))
		return a, b, slots
	end

	local function count(db, name: string)
		local ok, res = db:try("SELECT count(*) FROM " .. name)
		return if ok then integer.tonumber(res.data[1][1]) else res
	end

	local function wait(ms: number)
		local t = os.clock() + ms / 1000
		while os.clock() < t do
		end
	end

	-- the lock: only tables the transaction changed, until it ends; visible after COMMIT
	do
		local a, b, slots = pair()
		assert(a:try("BEGIN"))
		assert(a:try("INSERT INTO k (v) VALUES (3)"))
		check("open across calls: the changes are seen inside", count(a, "k") == 3, count(a, "k"))
		local ok, e = b:try("SELECT count(*) FROM k")
		check(
			"another database is locked out of a changed table",
			not ok and has(e, "database is locked"),
			e
		)
		ok, e = b:try("INSERT INTO k (v) VALUES (9)")
		check("and can't change it", not ok and has(e, "database is locked"), e)
		check("a table the transaction didn't change stays open", count(b, "m") == 1, count(b, "m"))
		check(
			"the storage's row count leaves out what isn't committed",
			Database.inspect(slots[1].storage).rows == 2,
			Database.inspect(slots[1].storage).rows
		)
		assert(a:try("COMMIT"))
		check("COMMIT ends the lock and the changes are seen", count(b, "k") == 3, count(b, "k"))
		check(
			"and counted",
			Database.inspect(slots[1].storage).rows == 3,
			Database.inspect(slots[1].storage).rows
		)
	end

	-- maxIdleTime: the next statement of the database raises once; BEGIN starts afresh
	do
		local a, b = pair({ maxIdleTime = 20 })
		assert(a:try("BEGIN"))
		assert(a:try("INSERT INTO k (v) VALUES (3)"))
		wait(30)
		local ok, e = a:try("INSERT INTO k (v) VALUES (4)")
		check(
			"an idle transaction rolls back: the next statement says so",
			not ok and has(e, "no statement ran in it for 20 ms"),
			e
		)
		check("and changed nothing", count(a, "k") == 2, count(a, "k"))
		ok, e = a:try("COMMIT")
		check(
			"the message comes once; COMMIT then has no transaction",
			not ok and has(e, "no transaction is active"),
			e
		)
		assert(a:try("BEGIN"))
		assert(a:try("INSERT INTO k (v) VALUES (5)"))
		wait(30)
		ok, e = a:try("BEGIN")
		check("BEGIN after an idle rollback starts a new transaction", ok, e)
		assert(a:try("ROLLBACK"))
		check("with nothing of the old one", count(a, "k") == 2, count(a, "k"))
		-- another database that meets the lock rolls it back
		assert(a:try("BEGIN; UPDATE k SET v = v + 10"))
		ok, e = b:try("SELECT count(*) FROM k")
		check(
			"before maxIdleTime, the table stays locked",
			not ok and has(e, "database is locked"),
			e
		)
		wait(30)
		ok, e = b:try("SELECT sum(v) FROM k")
		check(
			"after it, another database's statement rolls it back and reads the table",
			ok and integer.tonumber(e.data[1][1]) == 3,
			if ok then tostring(e.data[1][1]) else e
		)
		ok, e = a:try("SELECT 1")
		check("and the owner hears of it", not ok and has(e, "rolled back"), e)
		-- sql's gates roll back idle transactions every tick
		assert(a:try("BEGIN; DELETE FROM k"))
		wait(30)
		Database._expireIdle()
		check("the tick's sweep rolls it back", count(b, "k") == 2, count(b, "k"))
		ok, e = a:try("SELECT 1")
		check("and the owner hears of it", not ok and has(e, "rolled back"), e)
		-- not while a db:transaction function runs inside it
		assert(a:try("BEGIN"))
		local okT, eT = pcall(a.transaction, a, function(d)
			d:exec("INSERT INTO k (v) VALUES (6)")
			wait(30)
			Database._expireIdle()
			d:exec("INSERT INTO k (v) VALUES (7)")
		end)
		check("a db:transaction function inside it holds it open", okT and count(a, "k") == 4, eT)
		assert(a:try("ROLLBACK"))
	end

	-- a database object dropped with its transaction open: maxIdleTime ends it
	do
		local _, b, slots = pair()
		local provider = {
			slots = function()
				return slots
			end,
		}
		do
			local gone = Database.new(provider, { maxIdleTime = 20 })
			assert(gone:try("BEGIN; INSERT INTO k (v) VALUES (8)"))
		end
		local ok, e = b:try("SELECT count(*) FROM k")
		check(
			"a dropped database's transaction still locks its tables",
			not ok and has(e, "database is locked"),
			e
		)
		wait(30)
		check("until maxIdleTime rolls it back", count(b, "k") == 2, count(b, "k"))
	end

	-- a content reload of sql rolls back every open transaction
	do
		local a, b = pair()
		assert(
			a:try("BEGIN; INSERT INTO k (v) VALUES (3); SAVEPOINT s; INSERT INTO m (v) VALUES (11)")
		)
		Stamp.loaded = os.clock()
		local fresh = Database.new({
			slots = function()
				return {}
			end,
		})
		check("a reload builds the engine again", fresh ~= nil, "")
		check(
			"and rolls back the open transaction",
			count(b, "k") == 2 and count(b, "m") == 1,
			count(b, "k")
		)
		local ok, e = a:try("SELECT 1")
		check("its database hears of it", not ok and has(e, "sql was reloaded"), e)
		check("and is usable again", a:try("SELECT 1"), "")
	end

	-- db:transaction inside BEGIN is a level of it; transaction statements fail inside it
	do
		local a, b = pair()
		assert(a:try("BEGIN"))
		a:transaction(function(d)
			d:exec("INSERT INTO k (v) VALUES (3)")
		end)
		check("db:transaction inside BEGIN doesn't commit", not b:try("SELECT 1 FROM k"), "")
		local ok = pcall(a.transaction, a, function(d)
			d:exec("INSERT INTO k (v) VALUES (4)")
			error("stop")
		end)
		check(
			"one that raises undoes only its own changes",
			not ok and count(a, "k") == 3,
			count(a, "k")
		)
		local stmts = { "BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT x", "RELEASE x", "ROLLBACK TO x" }
		for _, sql in stmts do
			local okT, e = pcall(a.transaction, a, function(d)
				d:exec(sql)
			end)
			check(
				sql .. " fails inside db:transaction",
				not okT and has(e, "can't run inside db:transaction"),
				e
			)
		end
		ok = pcall(a.transaction, a, function(d)
			d:exec("INSERT OR ROLLBACK INTO k (v) VALUES (1)")
		end)
		check(
			"OR ROLLBACK inside db:transaction undoes the statement alone",
			not ok and count(a, "k") == 3,
			count(a, "k")
		)
		assert(a:try("ROLLBACK"))
		check("ROLLBACK undoes the levels joined to it", count(b, "k") == 2, count(b, "k"))
		-- levels of savepoints and db:transaction count together
		local most = Database.limits.transactions
		assert(a:try("BEGIN"))
		for i = 2, most do
			assert(a:try("SAVEPOINT s" .. i))
		end
		local okS, eS = a:try("SAVEPOINT over")
		check(
			"savepoints nest " .. most .. " levels deep",
			not okS and has(eS, "nested too deeply"),
			eS
		)
		local okD, eD = pcall(a.transaction, a, function() end)
		check("db:transaction counts them", not okD and has(eD, "nested too deeply"), eD)
		assert(a:try("ROLLBACK"))
		-- CREATE, DROP, and ALTER fail inside
		assert(a:try("BEGIN"))
		local okC, eC = a:try("CREATE TABLE z (x INTEGER)")
		check(
			"CREATE fails inside BEGIN",
			not okC and has(eC, "can't run inside a transaction"),
			eC
		)
		assert(a:try("ROLLBACK"))
	end

	-- a COMMIT whose table was written outside ends the transaction with nothing written
	do
		local a, b, slots = pair()
		assert(a:try("BEGIN; INSERT INTO k (v) VALUES (3)"))
		local raw = slots[1].storage
		-- the header again, with one more write
		raw:set(0, (string.gsub(raw:get(0), "^(db%d %S+ )(%d+)", function(head, n)
			return head .. (tonumber(n) + 1)
		end)))
		local ok, e = a:try("COMMIT")
		check(
			"COMMIT fails when the storage changed outside",
			not ok and has(e, "changed outside the transaction"),
			e
		)
		check(
			"and the transaction is over",
			has(select(2, a:try("ROLLBACK")), "no transaction is active"),
			""
		)
		check("with nothing written", count(b, "k") == 2, count(b, "k"))
	end

	-- the message names the table also when its storage was emptied
	do
		local a, _, slots = pair()
		assert(a:try("BEGIN; INSERT INTO k (v) VALUES (3)"))
		local raw = slots[1].storage
		for _, key in raw:keys() do
			raw:delete(key)
		end
		local ok, e = a:try("SELECT count(*) FROM m; COMMIT")
		check(
			"a table whose storage was emptied is named",
			not ok and has(e, "table k changed outside the transaction"),
			e
		)
		a:try("ROLLBACK")
	end

	-- the logic gates' form: one statement, no transaction statements, none while one is open
	do
		local a = pair()
		local one = { oneStatement = true }
		for _, sql in
			{ "BEGIN", "COMMIT", "END", "ROLLBACK", "SAVEPOINT a", "RELEASE a", "ROLLBACK TO a" }
		do
			local ok, e = a:try(sql, nil, one)
			check("a gate refuses " .. sql, not ok and has(e, "don't run in logic gates"), e)
		end
		local ok, e = a:try("SELECT 1; SELECT 2", nil, one)
		check("a gate refuses two statements", not ok and has(e, "one statement at a time"), e)
		check("a gate takes a trailing semicolon", a:try("SELECT 1;", nil, one), "")
		assert(a:try("BEGIN"))
		ok, e = a:try("SELECT count(*) FROM m", nil, one)
		check(
			"a gate's statement is locked out while BEGIN is open",
			not ok and has(e, "hasn't ended"),
			e
		)
		assert(a:try("ROLLBACK"))
		local idle = pair({ maxIdleTime = 20 })
		assert(idle:try("BEGIN"))
		wait(30)
		check(
			"a gate's statement rolls back an idle transaction",
			idle:try("SELECT 1", nil, one),
			""
		)
		ok, e = idle:try("SELECT 1")
		check("and leaves the message for Lua", not ok and has(e, "rolled back"), e)
	end

	-- several statements in one call
	do
		local a = pair()
		local res =
			a:exec("SELECT 1 AS x; INSERT INTO k (v) VALUES (5); SELECT v FROM k ORDER BY v")
		check(
			"exec returns the last statement's rows and every result",
			#res.results == 3
				and #res.rows == 3
				and res.results[1].rows[1].x == integer.create(1)
				and res.results[2].changes == 1,
			#res.rows
		)
		local ok, e = pcall(
			a.exec,
			a,
			"INSERT INTO k (v) VALUES (6); INSERT INTO k (v) VALUES (6); "
				.. "INSERT INTO k (v) VALUES (7)"
		)
		check(
			"the first error stops the rest",
			not ok and has(e, "UNIQUE") and count(a, "k") == 4,
			count(a, "k")
		)
		local slow = string.rep(
			"WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 100000) "
				.. "SELECT count(*) FROM c;",
			40
		)
		local t0 = os.clock()
		ok, e = a:try(slow, nil, { maxTime = 20, maxResult = 200000, maxScan = 1000000 })
		check(
			"the statements of a call share its maxTime",
			not ok and has(e, "query too large") and os.clock() - t0 < 0.5,
			e
		)
		ok, e = a:try(";  ; -- nothing")
		check("a call with no statement fails", not ok and has(e, "empty statement"), e)
	end

	-- a call checks its maxTime before each statement, holds at most limits.statements, and
	-- its results together hold at most maxResult rows and maxResultBytes of text
	do
		local a = pair()
		-- each statement alone is too short to check the time
		local ok, e =
			a:try(string.rep("INSERT INTO m (v) VALUES (1);", 4000), nil, { maxTime = 20 })
		check(
			"each statement of a call checks the call's maxTime first",
			not ok and has(e, "ran longer than 20 ms") and count(a, "m") < 4001,
			tostring(e) .. " " .. tostring(count(a, "m"))
		)
		ok, e = a:try(string.rep("SELECT 1;", 10001))
		check(
			"a call holds at most limits.statements statements",
			not ok and has(e, "too many statements in one call: the most is 10000"),
			e
		)
		ok, e = a:try("SELECT v FROM k; SELECT v FROM k", nil, { maxResult = 3 })
		check(
			"the results of a call hold maxResult rows together",
			not ok and has(e, "the results of one call hold more than 3 rows"),
			e
		)
		ok, e = a:try(
			"INSERT INTO k (v) VALUES (20) RETURNING v; INSERT INTO k (v) VALUES (21) RETURNING v",
			nil,
			{ maxResult = 1 }
		)
		check(
			"and the statement that passes it is undone",
			not ok and has(e, "hold more than 1 rows") and count(a, "k") == 3,
			tostring(e) .. " " .. tostring(count(a, "k"))
		)
		ok, e = a:try(
			"SELECT :s; SELECT :s",
			{ s = string.rep("x", 600) },
			{ maxResultBytes = 1000 }
		)
		check(
			"the results of a call hold maxResultBytes of text together",
			not ok and has(e, "the results of one call hold more than 1000 bytes of text"),
			e
		)
	end

	-- the rows the open transaction's levels log, all together, and the row sizes it keeps
	local function logged(db): (number, number)
		local n, sized = 0, 0
		local lvl = db.tx
		local root = lvl and lvl.root
		while lvl do
			for _, t in lvl.t do
				for _ in t do
					n += 1
				end
			end
			lvl = lvl.parent
		end
		if root then
			for _, sizes in root.sizes do
				for _ in sizes do
					sized += 1
				end
			end
		end
		return n, sized
	end

	-- a row a transaction adds and deletes again leaves its log, at its level and when a
	-- savepoint that deleted it is released into that level; the AUTOINCREMENT mark stays
	do
		local db = Database.memory()
		assert(db:try("CREATE TABLE g (id INTEGER PRIMARY KEY AUTOINCREMENT, v INTEGER)"))
		assert(db:try("CREATE TABLE r (id INTEGER PRIMARY KEY, v INTEGER)"))
		assert(db:try("INSERT INTO r (v) VALUES (1), (2)"))
		local fill = "INSERT INTO g (v) WITH RECURSIVE c(n) AS "
			.. "(SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 200) SELECT n FROM c"
		assert(db:try("BEGIN"))
		for _ = 1, 10 do
			assert(db:try(fill))
			assert(db:try("DELETE FROM g"))
			assert(db:try("INSERT INTO r (id, v) VALUES (abs(random()) % 1000000 + 10, 0)"))
			assert(db:try("DELETE FROM r WHERE id >= 10"))
		end
		local n, sized = logged(db)
		check(
			"rows a transaction added and deleted leave its log",
			n == 0 and sized == 0,
			n .. " " .. sized
		)
		assert(db:try(fill))
		assert(db:try("SAVEPOINT s"))
		assert(db:try("DELETE FROM g"))
		n = logged(db)
		check("a savepoint logs the rows it deleted", n == 400, n)
		assert(db:try("RELEASE s"))
		n, sized = logged(db)
		check("released, they leave the log", n == 0 and sized == 0, n .. " " .. sized)
		assert(db:try("COMMIT"))
		local ok, r = db:try("INSERT INTO g (v) VALUES (0) RETURNING id")
		check(
			"the AUTOINCREMENT mark stays",
			ok and r.data[1][1] == integer.create(2201),
			ok and tostring(r.data[1][1]) or r
		)
		assert(db:try("BEGIN"))
		assert(db:try(fill))
		assert(db:try("SAVEPOINT s"))
		assert(db:try("DELETE FROM g"))
		assert(db:try("ROLLBACK TO s"))
		check("ROLLBACK TO brings back the rows the level deleted", count(db, "g") == 201)
		assert(db:try("ROLLBACK"))
		check("ROLLBACK drops the rows the transaction added", count(db, "g") == 1, count(db, "g"))
	end

	-- the rows a transaction's levels log for one table stop at twice the table limit, before
	-- the level changes
	do
		local db = Database.memory()
		assert(db:try("CREATE TABLE w (id INTEGER PRIMARY KEY, v INTEGER)"))
		assert(db:try("INSERT INTO w (v) VALUES (1)"))
		assert(db:try("BEGIN"))
		assert(db:try("UPDATE w SET v = 2"))
		local level = db.tx
		local tbl = next(level.t)
		local most = 2 * Database.tableLimits.rows
		-- a statement's log of rows it found and deleted, one past the limit with the level's
		local t = {}
		for i = 2, most + 1 do
			t[i] = {}
		end
		local ok, e = pcall(function()
			Database._instance()._exec.keep({ t = { [tbl] = t } }, level)
		end)
		e = Database.errorText(e)
		check(
			"a transaction holds changes to at most twice a table's rows of it",
			not ok and has(e, "the transaction holds changes to more than 100000 rows of table w"),
			e
		)
		check("and the level stays as it was", logged(db) == 1, logged(db))
		assert(db:try("ROLLBACK"))
	end

	-- undoing or joining a level stops at the time limit and rolls back the whole transaction,
	-- and a COMMIT that deletes rows checks its time limit as it goes
	do
		local function filled(options)
			local db = Database.memory(options)
			local big = { maxTime = 5000 }
			assert(db:try("CREATE TABLE d (id INTEGER PRIMARY KEY, v INTEGER)", nil, big))
			assert(
				db:try(
					"INSERT INTO d (v) WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL "
						.. "SELECT n + 1 FROM c WHERE n < 3000) SELECT n FROM c",
					nil,
					big
				)
			)
			return db, big
		end
		local function rows(db, big): any
			local ok, r = db:try("SELECT count(*) FROM d", nil, big)
			return if ok then integer.tonumber(r.data[1][1]) else r
		end
		local tiny = { maxTime = 0.001 }
		local gone = "the transaction was rolled back: query too large: it ran longer than"
		local db, big = filled()
		for _, stmt in { "ROLLBACK TO s", "RELEASE s" } do
			assert(db:try("BEGIN"))
			assert(db:try("DELETE FROM d WHERE id <= 10"))
			assert(db:try("SAVEPOINT s"))
			assert(db:try("DELETE FROM d"))
			local ok, e = db:try(stmt, nil, tiny)
			check(
				stmt .. " stops at its time limit and rolls back the transaction",
				not ok and has(e, gone),
				e
			)
			check(
				stmt .. ": the transaction ends",
				db.tx == false and rows(db, big) == 3000,
				rows(db, big)
			)
			ok, e = db:try("COMMIT")
			check(
				stmt .. ": nothing is left to commit",
				not ok and has(e, "no transaction is active"),
				e
			)
		end
		assert(db:try("BEGIN"))
		assert(db:try("DELETE FROM d"))
		local ok, e = db:try("COMMIT", nil, tiny)
		check(
			"a COMMIT of deleted rows stops at its time limit, with nothing written",
			not ok and has(e, "ran longer than") and db.tx == false and rows(db, big) == 3000,
			tostring(e) .. " " .. tostring(rows(db, big))
		)
		local fdb
		fdb, big = filled({ maxTime = 0.001 })
		local inner, after = nil, nil
		ok, e = pcall(fdb.transaction, fdb, function(tx)
			assert(tx:try("DELETE FROM d WHERE id <= 10", nil, big))
			inner = table.pack(pcall(tx.transaction, tx, function(level)
				assert(level:try("DELETE FROM d", nil, big))
				error("undo me")
			end))
			after = table.pack(tx:try("SELECT count(*) FROM d", nil, big))
		end)
		check(
			"a db:transaction level whose undo runs out of time raises its own error",
			inner and not inner[1] and has(inner[2], "undo me"),
			inner and inner[2]
		)
		check(
			"and the statements after it fail",
			after and not after[1] and has(after[2], gone),
			after and after[2]
		)
		check(
			"and the transaction rolls back whole",
			not ok and has(e, gone) and fdb.tx == false and rows(fdb, big) == 3000,
			tostring(e) .. " " .. tostring(rows(fdb, big))
		)
	end

	-- a COMMIT checks every table's write before any: one whose storage has too few pages
	-- for it fails the commit with no table written
	do
		local function fields(pages: number)
			local o = { Header = "" }
			for i = 1, pages do
				o["Page" .. i] = ""
			end
			return o
		end
		local function snapshot(o): string
			local parts = {}
			for k, v in o do
				if type(v) == "string" then
					table.insert(parts, k .. "=" .. v)
				end
			end
			table.sort(parts)
			return table.concat(parts, "\n")
		end
		-- the tables commit in no set order, so the small one comes first only now and then
		local partial, failed = 0, 0
		for _ = 1, 4 do
			local objs, slots = {}, {}
			for i = 1, 8 do
				objs[i] = fields(4)
				slots[i] = { storage = Database.pageStorage(objs[i], 4), name = "p" .. i }
			end
			objs[9] = fields(1)
			slots[9] = { storage = Database.pageStorage(objs[9], 1), name = "small" }
			local db = Database.new({
				slots = function()
					return slots
				end,
			})
			for i = 1, 8 do
				assert(db:try("CREATE TABLE p" .. i .. " (id INTEGER PRIMARY KEY, v TEXT)"))
			end
			assert(db:try("CREATE TABLE small (id INTEGER PRIMARY KEY, v TEXT)"))
			local before = {}
			for i, o in objs do
				before[i] = snapshot(o)
			end
			assert(db:try("BEGIN"))
			for i = 1, 8 do
				assert(db:try("INSERT INTO p" .. i .. " (v) VALUES ('x')"))
			end
			-- two rows of 20,000 bytes don't fit the one page of small
			assert(
				db:try("INSERT INTO small (v) VALUES (:s), (:s)", { s = string.rep("y", 20000) })
			)
			local ok, e = db:try("COMMIT")
			if not ok and has(e, "table small has 1 pages, the most is 1") then
				failed += 1
			end
			for i, o in objs do
				if snapshot(o) ~= before[i] then
					partial += 1
					break
				end
			end
			if count(db, "p1") ~= 0 then
				partial += 1
			end
		end
		check("a COMMIT that one storage can't take fails", failed == 4, failed)
		check("and writes no table", partial == 0, partial)
	end
end
