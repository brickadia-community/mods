--!nonstrict
-- Hand-written REGEXP cases with JavaScript-semantics expected results, on an in-memory
-- database. { sql, expected, params? }: expected is a value (1i, NULL, "text") or
-- { err = "substring" }. Helpers.test("sql") runs them through tests/init.luau, and
-- tests/regex.luau prints them.

local Database = require("../api")

-- Runs every case. Returns a table: pass, total, failed (a line for each failure), noRegex
-- (cases that failed with "needs the regex mod"), results ({ name, passed, detail } for each
-- case), budget (the step budget's two statements, as { ok, result } pairs), budgetText (the
-- same as a line), db (the database) and timed(o), which times the failing statement with
-- options o.
return function()
	local NULL = Database.NULL
	local db = Database.memory()
	db:exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, n INTEGER)")
	for i, nm in { "ExamplePlayer1", "ExamplePlayer22", "Other", "alpha", "Beta", "a.b" } do
		db:exec("INSERT INTO t (name, n) VALUES (?, ?)", { nm, integer.create(i) })
	end
	local NL = "a\nc"
	local cases = {
		{
			[[SELECT 'abc' REGEXP 'b']],
			1i,
		},
		{
			[[SELECT 'abc' REGEXP '^b']],
			0i,
		},
		{
			[[SELECT 'abc' NOT REGEXP '^b']],
			1i,
		},
		{ [[SELECT NULL REGEXP 'a']], NULL },
		{ [[SELECT 'a' REGEXP NULL]], NULL },
		{
			[[SELECT 'ABC' REGEXP 'abc']],
			0i,
		},
		{
			[[SELECT regexp_like('ABC', 'abc', 'i')]],
			1i,
		},
		{
			[[SELECT regexp_like('abc', '^a.c$')]],
			1i,
		},
		{
			[[SELECT regexp_like(?, '^a.c$')]],
			0i,
			{ NL },
		},
		{
			[[SELECT regexp_like(?, '^a.c$', 's')]],
			1i,
			{ NL },
		},
		{
			[[SELECT regexp_like(?, '^c', 'm')]],
			1i,
			{ NL },
		},
		{
			[[SELECT regexp_like(?, '^c')]],
			0i,
			{ NL },
		},
		{ [[SELECT regexp_substr('order 2026-12-15 shipped', '\d{4}-\d\d-\d\d')]], "2026-12-15" },
		{ [[SELECT regexp_substr('abc', 'x')]], NULL },
		{ [[SELECT regexp_replace('a-b-c', '-', '+')]], "a+b-c" },
		{ [[SELECT regexp_replace('a-b-c', '-', '+', 'g')]], "a+b+c" },
		{ [[SELECT regexp_replace('John Smith', '(\w+)\s(\w+)', '$2, $1')]], "Smith, John" },
		{
			[[SELECT regexp_replace('2026-12-15', ]]
				.. [['(?<y>\d+)-(?<m>\d+)-(?<d>\d+)', '$<d>/$<m>/$<y>')]],
			"15/12/2026",
		},
		{ [[SELECT regexp_replace('abc', 'b', '[$&]')]], "a[b]c" },
		{ [[SELECT regexp_replace('abc', 'b', '$$')]], "a$c" },
		{ [[SELECT regexp_replace('abc', 'b', '$`')]], "aac" },
		{ [[SELECT regexp_replace('abc', 'b', '$''')]], "acc" },
		{ [[SELECT regexp_replace('aaa', 'a*?', 'x', 'g')]], "xaxaxax" },
		{ [[SELECT regexp_replace('abc', '', '-', 'g')]], "-a-b-c-" },
		{ [[SELECT regexp_like('abc', '(')]], { err = "invalid regular expression" } },
		{ [[SELECT 'abc' REGEXP '[']], { err = "invalid regular expression" } },
		{ [[SELECT regexp_like('abc', 'a', 'z')]], { err = "invalid flags" } },
		{
			[[SELECT regexp_like('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa!', '^(a+)+$')]],
			{ err = "query too large" },
		},
		{
			[[SELECT 123 REGEXP '^\d+$']],
			1i,
		},
		{
			[[SELECT 1.5 REGEXP '^1\.5$']],
			1i,
		},
		{
			[[SELECT regexp_like('café', '^caf.$')]],
			1i,
		},
		{
			[[SELECT regexp_like('café', '^caf\w$')]],
			0i,
		},
		{
			[[SELECT regexp_like('café', '^CAFÉ$', 'i')]],
			1i,
		},
		-- JavaScript gives 1; regex has no Unicode property escapes yet
		{ [[SELECT regexp_like('é', '^\p{L}$', 'u')]], { err = "not supported" } },
		{
			[[SELECT regexp_like('abc', '\bb')]],
			0i,
		},
		{
			[[SELECT regexp_like('a b', '\bb')]],
			1i,
		},
		{ [[SELECT regexp_substr('price: 100 USD', '\d+(?= USD)')]], "100" },
		{ [[SELECT regexp_substr('price: $100', '(?<=\$)\d+')]], "100" },
		{
			[[SELECT regexp_like('abab', '^(ab)\1$')]],
			1i,
		},
		{
			[[SELECT regexp_like('xabc', 'abc', 'y')]],
			0i,
		},
		{
			[[SELECT regexp_like('abcx', 'abc', 'y')]],
			1i,
		},
		{
			[[SELECT count(*) FROM t WHERE name REGEXP '^Ex']],
			2i,
		},
		{
			[[SELECT group_concat(name, ',') FROM t WHERE name NOT REGEXP 'a' ORDER BY id]],
			"Other",
		},
		{
			[[SELECT count(*) FROM t WHERE name REGEXP '^[a-z]']],
			2i,
		},
		{ [[SELECT regexp_replace(NULL, 'a', 'b')]], NULL },
		{ [[SELECT regexp_replace('a', 'a', NULL)]], NULL },
		{ [[SELECT regexp_like('a', 'a', NULL)]], NULL },
		{
			[[SELECT regexp_like('a')]],
			{ err = "wrong number of arguments to function regexp_like()" },
		},
		{ [[SELECT regexp_substr('aBc', 'b', 'i')]], "B" },
		{ [[SELECT regexp_substr('a1b22c333', '\d+', 'g')]], "1" },
		{
			[[SELECT '' REGEXP '']],
			1i,
		},
		{ [[SELECT regexp_replace('a.b.c', '.', '-', 'g')]], "-----" },
		{ [[SELECT regexp_replace('a.b.c', '\.', '-', 'g')]], "a-b-c" },
		{
			[[SELECT regexp_like(?, 'line2$')]],
			1i,
			{ "line1\nline2" },
		},
		{
			[[SELECT 'abc' REGEXP 'b' AND 1]],
			1i,
		},
		{
			[[SELECT NOT 'abc' REGEXP 'x']],
			1i,
		},
		{ [[SELECT regexp_replace('aaa', 'A', 'b', 'gi')]], "bbb" },
		{
			[[SELECT n FROM t WHERE name REGEXP ? ORDER BY n]],
			6i,
			{ "^a\\.b$" },
		},
		{ [[SELECT regexp_replace(name, '\d+$', '') FROM t WHERE id = 2]], "ExamplePlayer" },
		{
			[[UPDATE t SET name = regexp_replace(name, '\d+$', '#') WHERE name REGEXP '\d$']],
			"changes 2",
		},
		{
			[[SELECT group_concat(name, ',') FROM t WHERE name REGEXP '#$']],
			"ExamplePlayer#,ExamplePlayer#",
		},
	}
	local function show(v)
		if v == NULL then
			return "NULL"
		end
		if type(v) == "table" then
			return "error ~ " .. v.err
		end
		return typeof(v) .. " " .. tostring(v)
	end
	local pass, failed, noRegex, results = 0, {}, 0, {}
	for i, c in cases do
		local ok, res = db:try(c[1], c[3])
		if not ok and string.find(res, "needs the regex mod", 1, true) then
			noRegex += 1
		end
		local exp = c[2]
		local good, got
		if not ok then
			got = "error " .. res
			good = exp ~= NULL
				and type(exp) == "table"
				and string.find(string.lower(res), string.lower(exp.err), 1, true) ~= nil
		elseif exp ~= NULL and type(exp) == "table" then
			got = "ok"
			good = false
		elseif type(exp) == "string" and string.sub(exp, 1, 8) == "changes " then
			got = "changes " .. res.changes
			good = got == exp
		else
			local v = res.data[1] and res.data[1][1]
			got = show(v)
			good = (v == exp) or (v == NULL and exp == NULL)
		end
		if good then
			pass += 1
		else
			table.insert(
				failed,
				string.format("#%d %s\n    want %s, got %s", i, c[1], show(exp), got)
			)
		end
		table.insert(results, {
			string.format("#%d %s", i, c[1]),
			good,
			string.format("want %s, got %s", show(exp), got),
		})
	end
	-- the step budget is shared by the whole statement: one row is fine, many rows are not
	db:exec("CREATE TABLE b (s TEXT)")
	for i = 1, 400 do
		db:exec("INSERT INTO b VALUES (?)", { "aaaaaaaaaaaaaa!" })
	end
	local ok1, r1 = db:try("SELECT s REGEXP '^(a|aa)+$' FROM b LIMIT 1")
	local ok2, r2 = db:try("SELECT count(*) FROM b WHERE s REGEXP '^(a|aa)+$'")
	local budget = string.format(
		"budget: one row %s, 400 rows %s",
		if ok1 then "ok" else r1,
		if ok2 then "ok (" .. tostring(r2.data[1][1]) .. ")" else r2
	)
	local function timed(o)
		local t0 = os.clock()
		local ok, r = db:try("SELECT count(*) FROM b WHERE s REGEXP '^(a|aa)+$'", nil, o)
		return string.format("%s in %.1f ms", if ok then "ok" else r, (os.clock() - t0) * 1000)
	end
	return {
		pass = pass,
		total = #cases,
		failed = failed,
		noRegex = noRegex,
		results = results,
		budget = { { ok1, r1 }, { ok2, r2 } },
		budgetText = budget,
		timed = timed,
		db = db,
	}
end
