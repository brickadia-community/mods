--!nonstrict
-- Checks of how statements compile that the corpora can't make: expressions nested deep, an
-- alias used many times or through many subqueries, the time limit while compiling, the
-- literals that the oracle's SQLite reads in a way newer ones don't, and a large alias used
-- many times, at run time and as it compiles. check(name, ok, detail)
-- counts each check.

local Database = require("../api")

return function(check: (string, any, any?) -> any)
	local db = Database.memory()
	assert(db:try("CREATE TABLE t (id INTEGER PRIMARY KEY, a INTEGER)"))
	assert(db:try("INSERT INTO t (a) VALUES (1), (2), (3)"))

	-- a statement's milliseconds, whether it worked, and its result or error
	local function timed(sql: string, opts: any?)
		local t0 = os.clock()
		local ok, r = db:try(sql, nil, opts or { maxTime = math.huge })
		return (os.clock() - t0) * 1000, ok, r
	end
	local function first(r)
		return if type(r) == "table" and r.data and r.data[1] then r.data[1][1] else nil
	end
	local function same(v, n: number): boolean
		return v ~= nil and (if typeof(v) == "integer" then integer.tonumber(v) else v) == n
	end

	-- nested calls: each level is a list in a list, which an aggregate search once visited
	-- twice, so 40 levels took 2^40 steps
	local ms, ok, r = timed("SELECT " .. string.rep("abs((", 40) .. "1" .. string.rep("))", 40))
	check("40 levels of abs((...)) compile at once", ok and same(first(r), 1) and ms < 100, ms)
	ms, ok, r = timed("SELECT " .. string.rep("abs(1 + ", 40) .. "1" .. string.rep(")", 40))
	check("40 levels of abs(1 + ...) compile at once", ok and same(first(r), 41) and ms < 100, ms)
	ms, ok, r = timed(
		"SELECT " .. string.rep("abs(1 + ", 40) .. "count(*)" .. string.rep(")", 40) .. " FROM t"
	)
	check(
		"an aggregate 40 levels down makes one group",
		ok and #r.data == 1 and same(first(r), 43) and ms < 100,
		ms
	)
	ok, r = db:try(
		"SELECT CASE WHEN 1 THEN CASE 1 WHEN 1 THEN "
			.. string.rep("abs((", 20)
			.. "count(*)"
			.. string.rep("))", 20)
			.. " END END FROM t"
	)
	check("an aggregate deep in a CASE is found", ok and #r.data == 1 and same(first(r), 3), r)

	-- an alias used many times in WHERE compiles once
	local alias = "1" .. string.rep(" + 1", 900)
	local uses = table.create(900, "k")
	ms, ok, r = timed(
		"SELECT "
			.. alias
			.. " AS k FROM t WHERE id < 0 AND "
			.. table.concat(uses, " + ")
			.. " > 0"
	)
	check("an alias used 900 times in WHERE compiles once", ok and #r.data == 0 and ms < 150, ms)
	ok, r = db:try("SELECT a + 1 AS k FROM t WHERE k + k > 5 ORDER BY id")
	check("an alias in WHERE still reads each row", ok and #r.data == 2, r)

	-- an alias each subquery level uses three times, in the WHERE of the level above: 3^12
	-- compiles if each use compiled it again. Each run of it works the aliases out 3^12
	-- times, which the time limit stops.
	local levels = 12
	local sql = "SELECT 1 AS a0 FROM t WHERE "
	local close = ""
	for k = 1, levels do
		local prev = "a" .. (k - 1)
		sql ..= string.format(
			"EXISTS (SELECT %s + %s + %s AS a%d FROM t WHERE ",
			prev,
			prev,
			prev,
			k
		)
		close ..= ")"
	end
	sql ..= "a" .. levels .. " > 0" .. close
	ms, ok, r = timed(sql .. " LIMIT 0")
	check(
		"an outer alias used 3 times in 12 levels compiles once per level",
		ok and ms < 50,
		string.format("%.1f ms %s", ms, if ok then "" else tostring(r))
	)
	ms, ok, r = timed(sql, { maxTime = 20 })
	check(
		"and working it out stops at the time limit",
		not ok and string.find(tostring(r), "ran longer than 20 ms", 1, true) ~= nil and ms < 100,
		string.format("%.1f ms %s", ms, tostring(r))
	)

	-- a subquery alias read in its own WHERE, nested: 2^18 compiles if each use compiled it
	local inner = "1"
	for _ = 1, 18 do
		inner = "(SELECT " .. inner .. " AS a FROM t WHERE a)"
	end
	ms, ok, r = timed("SELECT " .. inner .. " AS a FROM t WHERE a")
	check(
		"a subquery alias in its WHERE, 18 deep, compiles once per level",
		ok and ms < 150,
		string.format("%.1f ms %s", ms, if ok then "" else tostring(r))
	)

	-- compiling counts against the time limit: a statement parsed before (so its parse is
	-- kept) that reads no rows still stops at a limit too short to compile it
	local wide = "SELECT " .. table.concat(table.create(900, "abs(a)"), " + ") .. " FROM t LIMIT 0"
	ok, r = db:try(wide, nil, { maxTime = math.huge })
	check("a long statement compiles", ok, r)
	ok, r = db:try(wide, nil, { maxTime = 0.001 })
	check(
		"compiling a long statement stops at the time limit",
		not ok and string.find(tostring(r), "ran longer than", 1, true) ~= nil,
		r
	)

	-- literals: a blob literal and a hex literal with letters after it are errors, as in SQLite
	-- 3.46 and later
	ok, r = db:try("SELECT x'41'")
	check(
		"x'41' is refused as a blob literal",
		not ok and string.find(tostring(r), "blob literals", 1, true) ~= nil,
		r
	)
	ok, r = db:try("SELECT X'41' FROM t")
	check("X'41' too", not ok and string.find(tostring(r), "blob literals", 1, true) ~= nil, r)
	ok, r = db:try("SELECT x FROM (SELECT 1 AS x) WHERE x = 1")
	check("a column named x still reads", ok and same(first(r), 1), r)
	ok, r = db:try("SELECT 0x1G")
	check(
		"0x1G is an unrecognized token",
		not ok and string.find(tostring(r), 'unrecognized token: "0x1G"', 1, true) ~= nil,
		r
	)
	ok, r = db:try("SELECT 0x1F, 0x1 AS g")
	check("hex literals still read", ok and same(first(r), 31), r)
	ok, r = db:try("SELECT 0x1Gabc")
	check(
		"the unrecognized token is the whole run of name characters",
		not ok and string.find(tostring(r), 'unrecognized token: "0x1Gabc"', 1, true) ~= nil,
		r
	)
	ok, r = db:try("SELECT 0x1$, 1")
	check(
		"$ is one of them",
		not ok and string.find(tostring(r), 'unrecognized token: "0x1$"', 1, true) ~= nil,
		r
	)

	-- a large alias used many times: each use works the whole expression out, which counts
	-- against the time limit by its size. A balanced sum of n leaves keeps the tree low.
	local function balanced(leaf: string, n: number): string
		if n == 1 then
			return leaf
		end
		local half = n // 2
		return "(" .. balanced(leaf, half) .. " + " .. balanced(leaf, n - half) .. ")"
	end
	local big, bigUses = balanced("a", 2048), balanced("k", 2048)
	ms, ok, r = timed("SELECT " .. big .. " AS k FROM t WHERE " .. bigUses .. " > 0", {
		maxTime = 20,
	})
	check(
		"a large alias used 2,048 times in WHERE stops at the time limit",
		not ok and string.find(tostring(r), "ran longer than 20 ms", 1, true) ~= nil and ms < 150,
		string.format("%.1f ms %s", ms, tostring(r))
	)
	ms, ok, r = timed("SELECT " .. big .. " AS k FROM t ORDER BY " .. bigUses, { maxTime = 20 })
	check(
		"and in ORDER BY",
		not ok and string.find(tostring(r), "ran longer than 20 ms", 1, true) ~= nil and ms < 150,
		string.format("%.1f ms %s", ms, tostring(r))
	)
	ms, ok, r = timed(
		"SELECT " .. big .. " AS k FROM t GROUP BY id HAVING " .. bigUses .. " > 0",
		{ maxTime = 20 }
	)
	check(
		"and in HAVING",
		not ok and string.find(tostring(r), "ran longer than 20 ms", 1, true) ~= nil and ms < 150,
		string.format("%.1f ms %s", ms, tostring(r))
	)
	-- in a grouped SELECT, whether an alias has an aggregate is worked out once
	ms, ok, r = timed(
		"SELECT " .. big .. " AS k FROM t WHERE " .. bigUses .. " > 0 GROUP BY a LIMIT 0",
		{ maxTime = 50 }
	)
	check(
		"a large alias used 2,048 times in a grouped WHERE compiles at once",
		ms < 150,
		string.format("%.1f ms %s", ms, tostring(r))
	)
	ms, ok, r = timed(
		"SELECT count(*) + " .. big .. " AS k FROM t WHERE " .. bigUses .. " > 0 GROUP BY a",
		{ maxTime = 50 }
	)
	check(
		"and one with an aggregate fails at once",
		not ok and string.find(tostring(r), "misuse of aggregate", 1, true) ~= nil and ms < 150,
		string.format("%.1f ms %s", ms, tostring(r))
	)
	ms, ok, r = timed(
		"SELECT count(*) + "
			.. big
			.. " AS k FROM t WHERE (SELECT "
			.. bigUses
			.. ") > 0 GROUP BY a",
		{ maxTime = 50 }
	)
	check(
		"also through a subquery",
		not ok and string.find(tostring(r), "misuse of aggregate", 1, true) ~= nil and ms < 150,
		string.format("%.1f ms %s", ms, tostring(r))
	)
end
