--!nonstrict
-- Checks of AUTOINCREMENT, ALTER TABLE, CREATE TABLE ... AS, and OR FAIL on every kind of
-- storage (memory, a Map Var, and a SQL Table Storage brick's fields), plain and compressed:
-- what they write is read back by a database opened again on the same storage. check(name,
-- ok, detail) counts each check, and describe(name, fn), when given, runs each storage's
-- checks and each check after them as a block of its own.

local Database = require("../api")

return function(check: (string, any, any?) -> any, describe: ((string, () -> ()) -> ())?)
	-- Runs a part as a describe block when one is given, so that a test runner can wait
	-- between parts.
	local function section(name: string, fn: () -> ())
		if describe then
			describe(name, fn)
		else
			fn()
		end
	end

	-- an object with a SQL Table Storage brick's fields
	local function fields(pages: number)
		local data = { Header = "" }
		for i = 1, pages do
			data["Page" .. i] = ""
		end
		return data
	end

	-- Each kind of storage: make() returns a new empty storage and a function that reads the
	-- text of its header.
	local KINDS = {
		{
			"memory",
			function()
				local s = Database.memoryStorage()
				return s, function()
					return tostring(s:get(0))
				end
			end,
		},
		{
			"Map Var",
			function()
				local comp = { value = {} }
				return Database.mapStorage(comp),
					function()
						return tostring(comp.value[0])
					end
			end,
		},
		{
			"storage brick",
			function(pages: number?)
				local data = fields(pages or 124)
				return Database.pageStorage(data, pages or 124),
					function()
						return data.Header
					end
			end,
		},
	}
	local packs = { false }
	if Database.hasPack() then
		table.insert(packs, true)
	end

	local function one(db, sql, params)
		local ok, r = db:try(sql, params)
		if not ok then
			return "error: " .. tostring(r)
		end
		local row = r.data[1]
		return if row then tostring(row[1]) else "none"
	end
	local function all(db, sql)
		local ok, r = db:try(sql)
		if not ok then
			return "error: " .. tostring(r)
		end
		local out = {}
		for _, row in r.data do
			local vs = {}
			for i = 1, #r.columns do
				vs[i] = tostring(row[i])
			end
			table.insert(out, table.concat(vs, ","))
		end
		return table.concat(r.columns, ",") .. ":" .. table.concat(out, ";")
	end
	local function fails(db, sql, want: string)
		local ok, r = db:try(sql)
		return not ok and string.find(tostring(r), want, 1, true) ~= nil, tostring(r)
	end

	for _, kind in KINDS do
		for _, pack in packs do
			local label = kind[1] .. (if pack then " compressed" else "")
			section(label, function()
				local function open(s)
					return Database.open({ storage = s, compress = pack })
				end

				section(label .. ": AUTOINCREMENT", function()
					-- AUTOINCREMENT: a row id is never given out twice, across reads of the storage
					do
						local s, header = kind[2]()
						local db = open(s)
						assert(
							db:try("CREATE TABLE a (id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)")
						)
						assert(db:try("INSERT INTO a (v) VALUES ('x'), ('y'), ('z')"))
						assert(db:try("DELETE FROM a WHERE id = 3"))
						check(
							label .. ": AUTOINCREMENT skips a deleted id",
							one(db, "INSERT INTO a (v) VALUES ('w') RETURNING id") == "4"
						)
						local tag = if pack then "db4 a " else "db3 a "
						local h = header()
						check(
							label .. ": the header holds the mark",
							string.sub(h, 1, 6) == tag
								and string.find(h, "\nseq 4\n", 1, true) ~= nil,
							string.sub(h, 1, 40)
						)
						assert(db:try("DELETE FROM a WHERE id = 4"))
						local again = open(s)
						check(
							label .. ": the mark is read back",
							one(again, "INSERT INTO a (v) VALUES ('q') RETURNING id") == "5",
							one(again, "SELECT max(id) FROM a")
						)
						-- the first database sees the other's write
						check(
							label .. ": another database's mark is seen",
							one(db, "INSERT INTO a (v) VALUES ('r') RETURNING id") == "6",
							""
						)
						assert(db:try("DELETE FROM a"))
						check(
							label .. ": an emptied table goes on from its mark",
							one(db, "INSERT INTO a (v) VALUES ('s') RETURNING id") == "7",
							""
						)
						-- a skipped row takes its id; a failed statement gives its ids back
						assert(
							db:try("INSERT OR IGNORE INTO a (id, v) VALUES (7, 'dup'), (20, NULL)")
						)
						assert(db:try("DELETE FROM a WHERE id = 20"))
						check(
							label .. ": a row id written once is not reused",
							one(db, "INSERT INTO a (v) VALUES ('t') RETURNING id") == "21",
							""
						)
						check(
							label .. ": a failed insert",
							db:try("INSERT INTO a (id, v) VALUES (50, 'u'), (21, 'v')") == false,
							""
						)
						check(
							label .. ": gives back its ids",
							one(db, "INSERT INTO a (v) VALUES ('u') RETURNING id") == "22",
							""
						)
						-- transactions: a rolled back one gives back its ids, a committed one keeps
						-- them
						local ok = pcall(db.transaction, db, function(tdb)
							tdb:exec("INSERT INTO a (v) VALUES ('in1'), ('in2')")
							error("undo")
						end)
						check(
							label .. ": a rolled back transaction",
							ok == false
								and one(db, "INSERT INTO a (v) VALUES ('x') RETURNING id")
									== "23",
							""
						)
						db:transaction(function(tdb)
							tdb:exec("INSERT INTO a (v) VALUES ('in3')")
							tdb:try("INSERT INTO a (id, v) VALUES (90, 'in4'), (24, 'dup')")
							tdb:exec("DELETE FROM a WHERE id >= 24")
						end)
						check(
							label .. ": a committed transaction keeps its ids",
							one(open(s), "INSERT INTO a (v) VALUES ('y') RETURNING id") == "25",
							""
						)
						-- UPDATE moves rows without the mark; the next id still comes after them
						assert(db:try("UPDATE a SET id = 40 WHERE id = 25"))
						check(
							label .. ": after an UPDATE of the id",
							one(db, "INSERT INTO a (v) VALUES ('z') RETURNING id") == "41",
							""
						)
						-- RENAME, ADD COLUMN, and DROP COLUMN keep the mark; DROP TABLE drops it
						assert(db:try("ALTER TABLE a RENAME TO a2"))
						assert(db:try("ALTER TABLE a2 ADD COLUMN w INTEGER"))
						assert(db:try("ALTER TABLE a2 DROP COLUMN w"))
						assert(db:try("DELETE FROM a2"))
						check(
							label .. ": ALTER keeps the mark",
							one(open(s), "INSERT INTO a2 (v) VALUES ('k') RETURNING id") == "42",
							""
						)
						assert(db:try("DROP TABLE a2"))
						assert(
							db:try("CREATE TABLE a (id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)")
						)
						check(
							label .. ": DROP TABLE forgets the mark",
							one(db, "INSERT INTO a (v) VALUES ('k') RETURNING id") == "1",
							""
						)
					end
				end)
				section(label .. ": ALTER TABLE", function()
					-- ALTER TABLE: RENAME TO, RENAME COLUMN, and DROP COLUMN, read back
					do
						local s, header = kind[2]()
						local db = open(s)
						assert(
							db:try(
								"CREATE TABLE t (id INTEGER PRIMARY KEY, a INTEGER, b TEXT UNIQUE, "
									.. "c REAL, d TEXT, "
									.. "e INTEGER, UNIQUE (a, c))"
							)
						)
						assert(db:try("CREATE INDEX t_d ON t (d)"))
						assert(
							db:try(
								"INSERT INTO t (a, b, c, d, e) VALUES (1, 'x', 1.5, 'p', 10), "
									.. "(2, 'y', NULL, 'q', 20)"
							)
						)
						assert(db:try("ALTER TABLE t RENAME TO scores"))
						local names = open(s):tableNames()
						check(
							label .. ": RENAME TO is read back",
							names[1] == "scores" and #names == 1,
							table.concat(names, ",")
						)
						check(
							label .. ": the old name is gone",
							fails(db, "SELECT * FROM t", "no such table")
						)
						check(
							label .. ": RENAME to its own name",
							fails(
								db,
								"ALTER TABLE scores RENAME TO SCORES",
								"there is already another table or index with this name"
							)
						)
						check(
							label .. ": RENAME to an index's name",
							fails(
								db,
								"ALTER TABLE scores RENAME TO t_d",
								"there is already another table or index with this name"
							)
						)
						assert(db:try("ALTER TABLE scores RENAME COLUMN b TO player"))
						assert(db:try("ALTER TABLE scores RENAME d TO note"))
						local r = open(s)
						check(
							label .. ": RENAME COLUMN is read back",
							all(r, "SELECT player, note FROM scores ORDER BY id")
								== "player,note:x,p;y,q",
							all(r, "SELECT * FROM scores")
						)
						check(
							label .. ": a renamed UNIQUE column stays unique",
							fails(
								r,
								"INSERT INTO scores (player) VALUES ('x')",
								"UNIQUE constraint failed: scores.player"
							)
						)
						check(
							label .. ": RENAME COLUMN to a name in use",
							fails(
								db,
								"ALTER TABLE scores RENAME a TO player",
								"duplicate column name: player"
							)
						)
						check(
							label .. ": RENAME COLUMN of no column",
							fails(
								db,
								"ALTER TABLE scores RENAME nope TO x",
								'no such column: "nope"'
							)
						)
						check(
							label .. ": DROP COLUMN of the primary key",
							fails(
								db,
								"ALTER TABLE scores DROP COLUMN id",
								'cannot drop PRIMARY KEY column: "id"'
							)
						)
						check(
							label .. ": DROP COLUMN of a UNIQUE column",
							fails(
								db,
								"ALTER TABLE scores DROP COLUMN player",
								'cannot drop UNIQUE column: "player"'
							)
						)
						check(
							label .. ": DROP COLUMN of an indexed column",
							fails(
								db,
								"ALTER TABLE scores DROP COLUMN note",
								"error in index t_d after drop column: no such column: note"
							)
						)
						check(
							label .. ": DROP COLUMN in a table UNIQUE",
							fails(
								db,
								"ALTER TABLE scores DROP COLUMN c",
								"error in table scores after drop column: no such column: c"
							)
						)
						assert(db:try("ALTER TABLE scores DROP COLUMN e"))
						assert(db:try("ALTER TABLE scores ADD COLUMN level INTEGER DEFAULT 3"))
						r = open(s)
						check(
							label .. ": DROP COLUMN is read back",
							all(r, "SELECT * FROM scores ORDER BY id")
								== "id,a,player,c,note,level:1,1,x,1.5,p,3;2,2,y,NULL,q,3",
							all(r, "SELECT * FROM scores ORDER BY id")
						)
						check(
							label .. ": the index works after DROP COLUMN",
							one(r, "SELECT id FROM scores WHERE note = 'q'") == "2",
							""
						)
						assert(db:try("DROP INDEX t_d"))
						assert(db:try("ALTER TABLE scores DROP note"))
						check(
							label .. ": a column freed of its index drops",
							all(open(s), "SELECT * FROM scores ORDER BY id")
								== "id,a,player,c,level:1,1,x,1.5,3;2,2,y,NULL,3",
							""
						)
						check(
							label .. ": the header names the new columns",
							string.find(header(), "col player TEXT", 1, true) ~= nil
								and string.find(header(), "col e ", 1, true) == nil,
							header()
						)
						assert(db:try("CREATE TABLE IF NOT EXISTS scores (k INTEGER)"))
						local one1 = open((kind[2]()))
						assert(one1:try("CREATE TABLE z (k INTEGER)"))
						check(
							label .. ": DROP COLUMN of the only column",
							fails(
								one1,
								"ALTER TABLE z DROP COLUMN k",
								'cannot drop column "k": no other columns exist'
							)
						)
					end
				end)
				section(label .. ": CREATE TABLE AS", function()
					-- CREATE TABLE ... AS, read back, and within the table limits
					do
						local s = kind[2]()
						local db = open(s)
						assert(
							db:try(
								"CREATE TABLE c AS WITH k(n) AS (SELECT 1 UNION ALL SELECT n + 1 "
									.. "FROM k WHERE n < 5) SELECT n, n * 1.5 AS h, 'v' || n AS s, "
									.. "NULL AS z FROM k ORDER BY n DESC"
							)
						)
						local r = open(s)
						check(
							label .. ": CREATE TABLE ... AS is read back",
							all(r, "SELECT rowid, n, h, s, typeof(z) FROM c ORDER BY rowid")
								== "rowid,n,h,s,typeof(z):1,5,7.5,v5,null;2,4,6,v4,null;"
									.. "3,3,4.5,v3,null;4,2,3,v2,null;5,1,1.5,v1,null",
							all(r, "SELECT * FROM c")
						)
						check(
							label .. ": its columns take the values' types",
							fails(
								r,
								"INSERT INTO c (n) VALUES ('text')",
								"cannot store TEXT value in INTEGER column c.n"
							)
						)
						check(
							label .. ": a mixed column is refused",
							fails(
								open((kind[2]())),
								"CREATE TABLE m AS SELECT 1 AS v UNION ALL SELECT 'x'",
								""
							)
						)
						local small = kind[2](3)
						local sdb = Database.open({ storage = small, compress = pack })
						local ok, err = sdb:try(
							"CREATE TABLE big AS WITH k(n) AS (SELECT 1 UNION ALL SELECT n + 1 "
								.. "FROM k WHERE n < 3000) SELECT n, '"
								.. string.rep("x", 200)
								.. "' || n AS pad FROM k"
						)
						if kind[1] == "storage brick" then
							local tooLarge = string.find(tostring(err), "table too large", 1, true)
							check(
								label .. ": a table over the storage's limits is not made",
								ok == false
									and tooLarge ~= nil
									and Database.inspect(small).status == "empty",
								tostring(err)
							)
						end
						local wdb = open((kind[2]()))
						local okw, rw = wdb:try(
							"CREATE TABLE w AS WITH k(n) AS (SELECT 1 UNION ALL SELECT n + 1 "
								.. "FROM k WHERE n < 20) SELECT n FROM k",
							nil,
							{ maxWrite = 10 }
						)
						check(
							label .. ": CREATE TABLE ... AS counts toward maxWrite",
							okw == false and #wdb:tableNames() == 0,
							tostring(rw)
						)
					end
				end)
			end)
		end
	end

	-- OR FAIL inside a transaction keeps its rows until the rollback. The corpora check OR
	-- FAIL, OR ABORT, and OR REPLACE outside transactions against SQLite.
	section("OR FAIL in a transaction", function()
		local db = Database.memory()
		assert(
			db:try(
				"CREATE TABLE f (id INTEGER PRIMARY KEY, b TEXT UNIQUE, "
					.. "n INTEGER NOT NULL DEFAULT 0)"
			)
		)
		assert(db:try("INSERT INTO f (b) VALUES ('p'), ('q')"))
		local ok = pcall(db.transaction, db, function(tdb)
			tdb:try("INSERT OR FAIL INTO f (b) VALUES ('t'), ('p')")
			check(
				"OR FAIL in a transaction keeps its rows",
				one(tdb, "SELECT count(*) FROM f") == "3",
				""
			)
			error("undo")
		end)
		check(
			"a rolled back transaction undoes OR FAIL's rows",
			ok == false and one(db, "SELECT count(*) FROM f") == "2",
			""
		)
		check(
			"INSERT ... SELECT counts toward maxWrite",
			db:try(
				"INSERT INTO f (b) SELECT 'k' || n FROM (WITH k(n) AS (SELECT 1 UNION ALL "
					.. "SELECT n + 1 FROM k WHERE n < 20) SELECT n FROM k)",
				nil,
				{ maxWrite = 10 }
			)
					== false
				and one(db, "SELECT count(*) FROM f") == "2",
			""
		)
	end)

	-- the header of a newer format reads as bad, with the reason
	section("a newer header format", function()
		local s = Database.memoryStorage()
		s:set(0, "db9 t 1\ncol id INTEGER pk")
		local info = Database.inspect(s)
		check(
			"a newer table format",
			info.status == "bad"
				and string.find(tostring(info.error), "table format db9 is newer", 1, true)
					~= nil,
			tostring(info.error)
		)
	end)

	-- a default can't read a column, a parameter, or a subquery, as in SQLite
	section("what a default can read", function()
		local db = Database.memory()
		for _, d in
			{ "(?1)", "(b)", "(rowid)", "((SELECT 1))", "(1 IN (SELECT 1))", "(EXISTS (SELECT 1))" }
		do
			local ok, e = db:try("CREATE TABLE d (a INTEGER, b INTEGER DEFAULT " .. d .. ")")
			check(
				"a default of " .. d .. " is refused",
				not ok
					and string.find(
							tostring(e),
							"default value of column [b] is not constant",
							1,
							true
						)
						~= nil,
				tostring(e)
			)
		end
	end)

	-- a default in a header is read as an expression of constants only, and within the
	-- statement's time
	section("defaults read from a header", function()
		local s = Database.memoryStorage()
		s:set(0, "db1 t 0\ncol id INTEGER pk\ncol a INTEGER defsql (SELECT%20count(*)%20FROM%20t)")
		local ok, e = Database.open({ storage = s }):try("INSERT INTO t (id) VALUES (1)")
		check(
			"a header's default with a subquery is refused",
			not ok and string.find(tostring(e), "bad default of column a", 1, true) ~= nil,
			tostring(e)
		)
		s = Database.memoryStorage()
		s:set(0, "db1 t 0\ncol id INTEGER pk\ncol a INTEGER defsql 1" .. string.rep(";1", 400000))
		ok, e = Database.open({ storage = s })
			:try("INSERT INTO t (id) VALUES (1)", nil, { maxTime = 4 })
		check(
			"a header's long default stops at the time limit",
			not ok and string.find(tostring(e), "ran longer than", 1, true) ~= nil,
			tostring(e)
		)
	end)

	-- ADD COLUMN takes only a value as written on a table with rows, and any default on an
	-- empty one, as in SQLite
	section("ADD COLUMN defaults", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE e (a INTEGER)"))
		assert(db:try("ALTER TABLE e ADD COLUMN b INTEGER DEFAULT (abs(-2) + 1)"))
		assert(db:try("INSERT INTO e (a) VALUES (1)"))
		check(
			"ADD COLUMN takes an expression on an empty table",
			one(db, "SELECT b FROM e") == "3",
			""
		)
		for _, d in { "(1 + 1)", "(abs(-1))", "(~1)" } do
			local ok, e = db:try("ALTER TABLE e ADD COLUMN c INTEGER DEFAULT " .. d)
			check(
				"ADD COLUMN on a table with rows refuses " .. d,
				not ok
					and string.find(
							tostring(e),
							"Cannot add a column with non-constant default",
							1,
							true
						)
						~= nil,
				tostring(e)
			)
		end
		assert(db:try("ALTER TABLE e ADD COLUMN c INTEGER DEFAULT (-(-5))"))
		assert(db:try("ALTER TABLE e ADD COLUMN d TEXT DEFAULT (CAST(12 AS TEXT))"))
		assert(db:try("ALTER TABLE e ADD COLUMN f INTEGER DEFAULT (+'7')"))
		check(
			"ADD COLUMN on a table with rows takes values as written",
			all(db, "SELECT c, d, f FROM e") == "c,d,f:5,12,7",
			all(db, "SELECT c, d, f FROM e")
		)
	end)
end
