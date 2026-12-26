--!nonstrict
-- Checks of CHECK constraints where SQLite can't answer: what a table's header says with and
-- without them on every kind of storage (memory, a Map Var, and a SQL Table Storage brick's
-- fields), plain and compressed, headers from newer engines, rows changed outside of SQL,
-- the optional mods a check needs, and what differs from SQLite on purpose. check(name, ok,
-- detail) counts each check.

local Database = require("../api")

local function optional(path: string)
	local ok, api = pcall(require, path)
	return if ok then api else nil
end

return function(check: (string, any, any?) -> any)
	local DT = optional("@lib_datetime/server/api")
	local Regex = optional("@regex/server/api")

	-- A new storage of each kind; the third value writes one of its entries from outside.
	local function storages()
		local data = { Header = "" }
		for i = 1, 8 do
			data["Page" .. i] = ""
		end
		local memory, map = Database.memoryStorage(), { value = {} }
		return {
			{
				"memory",
				memory,
				function(k: number, v: string)
					memory:set(k, v)
				end,
			},
			{
				"Map Var",
				Database.mapStorage(map),
				function(k: number, v: string)
					local entries = table.clone(map.value)
					entries[k] = v
					map.value = entries
				end,
			},
			{
				"storage brick",
				Database.pageStorage(data, 8),
				function(k: number, v: string)
					data[if k == 0 then "Header" else "Page" .. k] = v
				end,
			},
		}
	end
	local function open(s, compress: boolean?)
		return Database.open({ storage = s, compress = compress })
	end
	local function errorOf(db, sql: string, params: any?): string
		local ok, r = db:try(sql, params)
		return if ok then "no error" else tostring(r)
	end
	local function runs(name: string, db, sql: string)
		local ok, r = db:try(sql)
		check(name, ok, tostring(r))
	end
	local function fails(name: string, db, sql: string, want: string)
		local e = errorOf(db, sql)
		check(name, e == want, e)
	end
	-- the rows of a query as "a,b;c,d"
	local function rows(db, sql: string): string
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
		return table.concat(out, ";")
	end
	local function same(name: string, got, want)
		check(name, got == want, `{got}`)
	end

	-- headers ------------------------------------------------------------------------------
	for tag, pk in { db1 = "pk", db3 = "pk autoinc" } do
		local seq = if tag == "db3" then "seq 7\n" else ""
		for _, kind in storages() do
			local label, s, write = kind[1], kind[2], kind[3]
			-- a table from before primary keys were kept, with every kind of line
			local old = table.concat({
				"col id INTEGER " .. pk,
				"col name TEXT notnull default sx",
				"col n INTEGER unique",
				"unique name n",
				"index by_n 0 n",
			}, "\n")
			write(1, "1,i5,sa,i1")
			write(0, `{tag} items 4\n{seq}{old}`)
			local db = open(s)
			runs(`{label}: {tag} writes`, db, "INSERT INTO items (id, name, n) VALUES (6, 'b', 2)")
			same(`{label}: {tag} keeps its header`, tostring(s:get(0)), `{tag} items 5\n{seq}{old}`)
			same(`{label}: {tag} rows`, rows(db, "SELECT id, name, n FROM items"), "1,a,1;6,b,2")
		end
	end
	for _, compress in { false, true } do
		if compress and not Database.hasPack() then
			continue
		end
		for _, kind in storages() do
			local label = kind[1] .. (if compress then " compressed" else "")
			local s = kind[2]
			local db = open(s, compress)
			local tag = if compress then "db2" else "db1"
			runs(
				`{label}: CREATE`,
				db,
				"CREATE TABLE a (code TEXT, day INTEGER, v INTEGER, PRIMARY KEY (day, code))"
			)
			same(
				`{label}: a primary key's columns are kept`,
				tostring(s:get(0)),
				`{tag} a 1\ncol code TEXT notnull\ncol day INTEGER notnull\ncol v INTEGER\n`
					.. "pk day code\nunique day code"
			)
			runs(`{label}: RENAME COLUMN`, db, "ALTER TABLE a RENAME COLUMN day TO d")
			same(
				`{label}: RENAME COLUMN changes them`,
				string.match(tostring(s:get(0)), "\n(pk [^\n]*)"),
				"pk d code"
			)
			runs(`{label}: DROP`, db, "DROP TABLE a")

			runs(
				`{label}: CREATE with checks`,
				db,
				[[CREATE TABLE a (id INTEGER PRIMARY KEY AUTOINCREMENT, n INTEGER CHECK (n > 0),
				 t TEXT, CONSTRAINT "no x, y" CHECK (t <> 'x%' AND n < 50))]]
			)
			runs(`{label}: INSERT`, db, "INSERT INTO a (n, t) VALUES (1, 'a'), (2, 'b')")
			local header = tostring(s:get(0))
			same(
				`{label}: a table with checks says what it needs`,
				string.match(header, "^[^\n]*\n[^\n]*\n[^\n]*"),
				`db5 a 2\nneeds{if compress then " packed" else ""} seq check\nseq 2`
			)
			same(
				`{label}: its checks`,
				string.match(header, "\n(check .*)$"),
				"check 2 n%20>%200\ncheck 0 t%20<>%20'x%25'%20AND%20n%20<%2050 no%20x%2C%20y"
			)
			local again = open(s, compress)
			same(`{label}: read back`, rows(again, "SELECT id, n, t FROM a"), "1,1,a;2,2,b")
			fails(
				`{label}: the checks hold after a read`,
				again,
				"INSERT INTO a (n) VALUES (0)",
				"CHECK constraint failed: n > 0"
			)
			fails(
				`{label}: by name too`,
				again,
				"UPDATE a SET n = 60",
				"CHECK constraint failed: no x, y"
			)
			same(`{label}: nothing changed`, tostring(s:get(0)), header)
			runs(`{label}: RENAME COLUMN`, again, "ALTER TABLE a RENAME COLUMN t TO u")
			local without = errorOf(again, "ALTER TABLE a DROP COLUMN n")
			check(
				`{label}: DROP COLUMN is refused`,
				without == "error in table a after drop column: no such column: n",
				without
			)
		end
	end
	do
		local s = Database.memoryStorage()
		local db = open(s)
		runs("CREATE one check", db, "CREATE TABLE a (n INTEGER, m INTEGER CHECK (m > 0))")
		runs("DROP the only check", db, "ALTER TABLE a DROP COLUMN m")
		same("the usual tag again", tostring(s:get(0)), "db1 a 2\ncol n INTEGER")
	end

	-- headers from newer engines: refused by name, and left as they are
	for _, h in
		{
			{ "db5 a 1\nneeds check glow\ncol n INTEGER\ncheck 1 n", "glow" },
			{ "db5 a 1\nneeds check\ncol n INTEGER shiny\ncheck 1 n", "shiny" },
			{ "db5 a 1\nneeds check\ncol n INTEGER\ncheck 1 n name later", "later" },
			{ "db5 a 1\nneeds check\ncol n INTEGER\nrule 1 n", "rule" },
		}
	do
		local s = Database.memoryStorage()
		s:set(0, h[1])
		s:set(1, "1,i5")
		local db = open(s)
		for _, sql in { "SELECT * FROM a", "INSERT INTO a VALUES (1)", "DROP TABLE a" } do
			local e = errorOf(db, sql)
			local want = `table a is newer than this database engine reads: its header has "{h[2]}"`
			check(`newer "{h[2]}": {sql}`, string.find(e, want, 1, true) ~= nil, e)
		end
		check(`newer "{h[2]}": unchanged`, s:get(0) == h[1] and s:get(1) == "1,i5")
	end

	-- rows changed outside of SQL ----------------------------------------------------------
	do
		local s = Database.memoryStorage()
		local db = open(s)
		runs(
			"CREATE",
			db,
			"CREATE TABLE a (id INTEGER PRIMARY KEY, n INTEGER CHECK (n > 0), t TEXT)"
		)
		runs("INSERT", db, "INSERT INTO a VALUES (1, 5, 'a'), (2, 6, 'b')")
		s:set(1, (string.gsub(tostring(s:get(1)), "i5", "i-5")))
		db = open(s)
		same("a broken row still loads", rows(db, "SELECT * FROM a"), "1,-5,a;2,6,b")
		same("a query finds it", rows(db, "SELECT id FROM a WHERE NOT (n > 0)"), "1")
		runs("its other columns can change", db, "UPDATE a SET t = 'c' WHERE id = 1")
		fails(
			"a column its check reads can't",
			db,
			"UPDATE a SET n = n - 1 WHERE id = 1",
			"CHECK constraint failed: n > 0"
		)
		fails(
			"a new column tests every check, as in SQLite",
			db,
			"ALTER TABLE a ADD COLUMN m INTEGER",
			"CHECK constraint failed"
		)
		runs("it can be repaired", db, "UPDATE a SET n = 1 WHERE id = 1")
		runs("and then the column added", db, "ALTER TABLE a ADD COLUMN m INTEGER")
		same("the rows after it", rows(db, "SELECT id, n, t FROM a"), "1,1,c;2,6,b")
	end

	-- what differs from SQLite on purpose --------------------------------------------------
	do
		local db = Database.memory()
		for _, c in
			{
				{ "random() > 0", "random" },
				{ "uuid() <> t", "uuid" },
			}
		do
			fails(
				"a check can't call " .. c[2],
				db,
				`CREATE TABLE a (t TEXT CHECK ({c[1]}))`,
				`non-deterministic use of {c[2]}() in a CHECK constraint`
			)
		end
		if DT then
			for _, c in
				{
					{ "t > date('now')", "date" },
					{ "t > datetime()", "datetime" },
					{ "t > strftime('%Y')", "strftime" },
					{ "t > CURRENT_TIMESTAMP", "current_timestamp" },
				}
			do
				fails(
					"a check can't read the clock: " .. c[1],
					db,
					`CREATE TABLE a (t TEXT CHECK ({c[1]}))`,
					`non-deterministic use of {c[2]}() in a CHECK constraint`
				)
			end
		end
		for _, sql in
			{
				"CREATE TABLE a (n INTEGER CHECK (n > 0) ON CONFLICT IGNORE)",
				"CREATE TABLE a (n INTEGER, CHECK (n > 0) ON CONFLICT IGNORE)",
			}
		do
			local e = errorOf(db, sql)
			check("refused: " .. sql, e ~= "no error", e)
		end
		runs(
			"CREATE",
			db,
			[[CREATE TABLE a ("n" INTEGER CHECK ("n" > 0), m INTEGER CHECK (0 < m))]]
		)
		fails(
			"a check's whole text",
			db,
			"INSERT INTO a VALUES (0, 1)",
			[[CHECK constraint failed: "n" > 0]]
		)
		runs("a name that needs quotes", db, "ALTER TABLE a RENAME COLUMN m TO [a key]")
		fails(
			"is quoted in the check",
			db,
			"INSERT INTO a VALUES (1, 0)",
			[[CHECK constraint failed: 0 < "a key"]]
		)
	end

	-- the optional mods --------------------------------------------------------------------
	if DT then
		local db = Database.memory()
		runs("CREATE", db, "CREATE TABLE a (day TEXT CHECK (date(day) IS NOT NULL), n INTEGER)")
		runs("INSERT", db, "INSERT INTO a VALUES ('2024-01-01', 1), ('2024-01-02', 2)")
		local needs = "date needs the lib_datetime mod"
		local ok, err = pcall(function()
			Database.setDatetime(nil)
			same("reads work without the mod", rows(db, "SELECT n FROM a"), "1;2")
			runs("DELETE works", db, "DELETE FROM a WHERE n = 2")
			runs("an UPDATE of another column works", db, "UPDATE a SET n = 3")
			fails("INSERT names the mod", db, "INSERT INTO a VALUES ('2024-01-03', 1)", needs)
			fails("UPDATE names the mod", db, "UPDATE a SET day = '2024-01-03'", needs)
			fails("CREATE names it", db, "CREATE TABLE b (d TEXT CHECK (date(d) > ''))", needs)
		end)
		Database.setDatetime(DT)
		check("the checks without lib_datetime ran", ok, tostring(err))
		runs("writes work again", db, "INSERT INTO a VALUES ('2024-01-03', 1)")
	end
	if Regex then
		local db = Database.memory()
		runs("CREATE", db, "CREATE TABLE a (t TEXT CHECK (t REGEXP '^[a-z]+$'), n INTEGER)")
		runs("INSERT", db, "INSERT INTO a VALUES ('abc', 1)")
		local failed = "CHECK constraint failed: t REGEXP '^[a-z]+$'"
		fails("a check with REGEXP", db, "INSERT INTO a VALUES ('a1', 1)", failed)
		fails("in an UPDATE", db, "UPDATE a SET t = t || '1'", failed)
		-- the whole statement shares one budget of regex steps
		local ok, r = db:try(
			"INSERT INTO a SELECT 'abcdefgh', n FROM (WITH RECURSIVE c (n) AS (SELECT 1 "
				.. "UNION ALL SELECT n + 1 FROM c WHERE n < 300) SELECT n FROM c)",
			nil,
			{ maxRegexSteps = 1000 }
		)
		check(
			"the checks share the regex budget",
			not ok and string.find(tostring(r), "query too large", 1, true) ~= nil,
			tostring(r)
		)
		same("nothing was added", rows(db, "SELECT count(*) FROM a"), "1")
		local okRun, err = pcall(function()
			Database.setRegex(nil)
			same("reads work without regex", rows(db, "SELECT n FROM a"), "1")
			local e = errorOf(db, "INSERT INTO a VALUES ('abc', 1)")
			check("INSERT names regex", string.find(e, "needs the regex mod", 1, true) ~= nil, e)
		end)
		Database.setRegex(Regex)
		check("the checks without regex ran", okRun, tostring(err))
	end

	-- transactions, and a statement's limits
	do
		local db = Database.memory()
		runs(
			"CREATE",
			db,
			"CREATE TABLE a (n INTEGER CHECK (n < 100000), t TEXT CHECK (t LIKE '%a%b%'))"
		)
		local ok = pcall(function()
			db:transaction(function(tx)
				tx:exec("INSERT INTO a VALUES (1, 'ab')")
				tx:exec("INSERT INTO a VALUES (2, 'x')")
			end)
		end)
		check("a broken check rolls db:transaction back", not ok)
		same("with its rows", rows(db, "SELECT count(*) FROM a"), "0")
		local fill = "INSERT INTO a SELECT n, ? FROM (WITH RECURSIVE c (n) AS (SELECT 1 "
			.. "UNION ALL SELECT n + 1 FROM c WHERE n < 500) SELECT n FROM c)"
		local text = string.rep("a", 2000)
		local okLike, e = db:try(fill, { text .. "b" }, { maxLikeSteps = 2000 })
		check(
			"a check's LIKE counts toward the statement's",
			not okLike and string.find(tostring(e), "query too large", 1, true) ~= nil,
			tostring(e)
		)
		same("and nothing was added", rows(db, "SELECT count(*) FROM a"), "0")
	end

	do
		-- a check's text is trimmed in time that grows with its length alone
		local db = Database.memory()
		local began = os.clock()
		local ok, e = db:try(
			"CREATE TABLE a (n INTEGER CHECK (n > 1" .. string.rep(" ", 30000) .. "+ 1))",
			nil,
			{ maxTime = 1000 }
		)
		check(
			"a long run of spaces in a check takes no time",
			ok and os.clock() - began < 0.1,
			string.format("%.1f ms %s", (os.clock() - began) * 1000, tostring(e))
		)
	end
end
