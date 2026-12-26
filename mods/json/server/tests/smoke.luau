--!nonstrict
-- A small hand-written set for json's codec and jq queries, with answers from Node's
-- JSON.parse/JSON.stringify and from jq 1.8. Helpers.test("json") runs it. The full
-- corpora are made by tests/codec_gen.mjs and tests/jq_cases.mjs (see tests/fetch.mjs for
-- the official suites they use).
local Json = require("../api")

-- { text, what encode(decode(text)) gives, or "!" .. the start of the error }
local CODEC = {
	{ '{"b":1,"a":[true,false,null]}', '{"b":1,"a":[true,false,null]}' },
	{ " [1, 2.50, -0, 1E3, 1e-7] ", "[1,2.5,0,1000,1e-7]" },
	{ '"\\u00e9\\ud83d\\ude00\\n"', '"é😀\\n"' },
	{ '"\\ud800"', '"\\ud800"' },
	{ '{"a":1,"a":2}', '{"a":2}' },
	{ '{"2":"x","1":"y","b":"z"}', '{"1":"y","2":"x","b":"z"}' },
	{ "12345678901234567890", "12345678901234567000" },
	-- 1e400 reads as infinity, which encode refuses (JSON.stringify writes null)
	{ "1e400", "!JSON can't hold" },
	{ "[1,]", "!Unexpected token ']', \"[1,]\" is not valid JSON" },
	{ "", "!Unexpected end of JSON input" },
	{ "01", "!Unexpected number in JSON at position 1" },
	{ "[1] x", "!Unexpected non-whitespace character after JSON at position 4" },
	{ "'a'", "!Unexpected token '''" },
	{ '"a\tb"', "!Bad control character in string literal in JSON at position 2" },
}

-- { filter, input JSON, outputs as JSON joined by spaces, or "!" .. the error message }.
-- jq words its compile errors its own way; the last two are json's.
local QUERIES = {
	{ ".a", '{"a":1}', "1" },
	{ '."a b"', '{"a b":2}', "2" },
	{ ".[-1]", "[1,2,3]", "3" },
	{ ".[1:]", "[1,2,3]", "[2,3]" },
	{ ".[2:4]", '"abcdef"', '"cd"' },
	{ ".[]", '{"a":1,"b":2}', "1 2" },
	{ "[..]", "[[1]]", "[[[1]],[1],1]" },
	{ ".a?", "[1]", "" },
	{ ".a", "[1]", '!Cannot index array with string ("a")' },
	{ "1, 2 | . * 10", "null", "10 20" },
	{ "{a, b: (.a + 1), (.k): .v}", '{"a":1,"k":"x","v":true}', '{"a":1,"b":2,"x":true}' },
	{ "[.[] | select(. > 1)]", "[1,2,3]", "[2,3]" },
	{ "map(. * 2) | add", "[1,2,3]", "12" },
	{ "map_values(. + 1)", '{"a":1}', '{"a":2}' },
	{ "keys, values, length", '{"b":1,"a":2}', '["a","b"] {"b":1,"a":2} 2' },
	{ 'has("a"), (1 | IN(1, 2))', '{"a":null}', "true true" },
	{ "type", "null", '"null"' },
	{ "[empty]", "null", "[]" },
	{ 'error("x")', "null", "!x" },
	{ "any, all", "[true,false]", "true false" },
	{ "[range(5)], [range(1; 10; 3)]", "null", "[0,1,2,3,4] [1,4,7]" },
	{ "first, last, [limit(2; .[])]", "[5,6,7]", "5 7 [5,6]" },
	{ "sort, sort_by(-.), unique", "[3,1,3,2]", "[1,2,3,3] [3,3,2,1] [1,2,3]" },
	{ "group_by(.k) | map(length)", '[{"k":1},{"k":2},{"k":1}]', "[2,1]" },
	{
		"unique_by(length), min, max, min_by(length), max_by(length)",
		'["aa","b","cc"]',
		'["b","aa"] "aa" "cc" "b" "cc"',
	},
	{ "reverse, contains([1])", "[1,2]", "[2,1] true" },
	{
		"to_entries, (to_entries | from_entries), with_entries(.value += 1)",
		'{"a":1}',
		'[{"key":"a","value":1}] {"a":1} {"a":2}',
	},
	{ "tostring, tojson, (tojson | fromjson)", "[1]", '"[1]" "[1]" [1]' },
	{ '"12" | tonumber', "null", "12" },
	{ "ascii_downcase, ascii_upcase", '"aB"', '"ab" "AB"' },
	{ 'split(", "), (split(", ") | join("-"))', '"a, b"', '["a","b"] "a-b"' },
	{
		'ltrimstr("a"), rtrimstr("c"), startswith("a"), endswith("x")',
		'"abc"',
		'"bc" "ab" true false',
	},
	{
		'[paths], getpath(["a",0]), setpath(["b"]; 2), del(.a)',
		'{"a":[1]}',
		'[["a"],["a",0]] 1 {"a":[1],"b":2} {}',
	},
	{ "@json, @text, @base64, (@base64 | @base64d)", '"é"', '"\\"é\\"" "é" "w6k=" "é"' },
	{ '"x\\(1 + 2)y"', "null", '"x3y"' },
	{ 'if . > 1 then "big" elif . == 1 then "one" else "small" end', "1", '"one"' },
	{
		". as [$a, $b] | $b, (reduce .[] as $x (0; . + $x)), [foreach .[] as $x (0; . + $x)]",
		"[1,2]",
		"2 3 [1,3]",
	},
	{ "def double: . * 2; map(double)", "[1,2]", "[2,4]" },
	{ 'try error("no") catch ., (.a // "default")', "{}", '"no" "default"' },
	{ ".a.b |= . + 1, (.c += 5)", '{"a":{"b":1}}', '{"a":{"b":2}} {"a":{"b":1},"c":5}' },
	{
		'map(contains({team: "red"})), (.[0] | inside({team: "red", n: 1}))',
		'[{"team":"red"},{"team":null},{"team":["red"]},{}]',
		"[true,false,false,false] true",
	},
	{ 'contains({a: {b: 1}}), contains({a: "x"})', '{"a":{"b":1}}', "true false" },
	{ "[.[] |= . + 1, .]", "[1,2]", "[[2,3],[1,2]]" },
	{
		"(.a.b, .a, .a[0].b) |= "
			.. '(if type == "object" then [., .] elif . == null then 1 else . + 1 end)',
		"null",
		'{"a":[{"b":2},{"b":1}]}',
	},
	{
		'(.[0].x, .[0:1], .[0].x) |= (if type == "array" then . + . else . + 1 end)',
		'[{"x":1}]',
		'[{"x":3},{"x":2}]',
	},
	{
		". as $o | (.a.b, .a.c) = $o | .a.b.a.d = 1",
		'{"a":{}}',
		'{"a":{"b":{"a":{"d":1}},"c":{"a":{}}}}',
	},
	{ "(.[0], .[2], .[4]) |= 7", "null", "[7,null,7,null,7]" },
	{ "(.[] | select(. > 1)) |= empty", "[1,2,3]", "[1]" },
	{ "1 / 0", "null", "!number (1) and number (0) cannot be divided because the divisor is zero" },
	{ "[.[] | tostring]", "[1.5,100,-0]", '["1.5","100","-0"]' },
	{ "[limit(3; repeat(1))]", "null", "[1,1,1]" },
	{ '"\255" | split(""), explode, utf8bytelength', "null", '["\u{FFFD}"] [65533] 3' },
	{ "del(.[1:3], .[2:5], .[8:], .[-3], .[0:0])", "[0,1,2,3,4,5,6,7,8,9]", "[0,5,6]" },
	{ "del(.[5:2], .[-2:])", "[0,1,2,3,4,5,6,7,8,9]", "[0,1,2,3,4,5,6,7]" },
	{
		"[range(20000)] | delpaths([range(2000) | [{start: (. * 4), end: (. * 4 + 2)}]]) | length",
		"null",
		"16000",
	},
	{ ".[0] -", "null", "!syntax error: unexpected end of filter at line 1" },
	{ "nosuch", "null", "!nosuch/0 is not defined" },
	{
		"def",
		"null",
		"!syntax error: unexpected end of filter, expecting a function name at line 1",
	},
	{
		"def 1: .; .",
		"null",
		"!syntax error: unexpected a number, expecting a function name at line 1",
	},
	-- a comment goes on past the line's end when a backslash comes last, unless that one is
	-- escaped itself
	{ "[1\n# a \\\n, 2\n, 3]", "null", "[1,3]" },
	{ "[1\n# a \\\r\n, 2\n, 3]", "null", "[1,3]" },
	{ "[1\n# a \\\\\n, 2\n, 3]", "null", "[1,2,3]" },
	{ "[1\n# \\a \\\\\\\n, 2\n, 3] # \\", "null", "[1,3]" },
	{ "1 # a \\\n + 2\n + $x", "null", "!$x is not defined" },
	{ 'index("a")', '{"a":1}', "!Cannot index number with number (0)" },
	{ 'index("a"), rindex("a")', '{"a":[5,6]}', "5 6" },
}

local many = string.rep

-- Filters that do their work many times over, and the steps each one takes at least: enough
-- for the parts it runs, the names it binds, and the values it hands on.
local WORK = {
	{ "names in an array pattern", `[range(10) | null as [{many("$a, ", 999)}$a] | 1]`, 10000 },
	{ "arrays in a pattern", `[range(10) | null as {many("[", 200)}$a{many("]", 200)} | 1]`, 2000 },
	{ "empty", `[range(10) | {many("empty, ", 500)}empty]`, 5000 },
	{ "$ENV", `[range(10) | {many("$ENV, ", 500)}empty] | length`, 5000 },
	{ "$__loc__", `[range(10) | {many("$__loc__, ", 300)}empty] | length`, 3000 },
	{ "add of nothing", `[range(10) | [] | {many("add, ", 500)}empty] | length`, 5000 },
	{ "minus signs", `[range(100) | {many("-(", 100)}.{many(")", 100)}] | length`, 10000 },
	{ "sums", `[range(100){many(" + 1", 500)}] | length`, 50000 },
	{ "?", `[range(100){many("?", 500)}] | length`, 50000 },
	{ "optional fields", `[(range(100) | null){many(".a?", 500)}] | length`, 50000 },
	{ "optional elements", `[(range(100) | [[]]){many("[0]?", 500)}] | length`, 50000 },
	{ "and", `[(range(100) | true){many(" and true", 200)}] | length`, 40000 },
	{ "select", `1 | [{many("select(", 200)}range(100) | true{many(")", 200)}] | length`, 5000 },
	{ "first", `[range(100) | {many("first(", 200)}empty{many(")", 200)}]`, 5000 },
	{ "limit", `[{many("limit(100; ", 100)}range(100){many(")", 100)}] | length`, 10000 },
	{ "pipes", `[range(100) | {many("(", 200)}empty{many(" | .)", 200)}]`, 5000 },
	{ "sums of sums", `[range(100) | {many("(1 + ", 200)}empty{many(")", 200)}]`, 5000 },
	{ "worked out fields", `[range(100) | {many(".[", 200)}empty{many("]", 200)}]`, 5000 },
	{ "slices", `[range(100) | {many(".[", 200)}empty{many(":]", 200)}]`, 5000 },
	{
		"reduce",
		`[range(100) | {many("(reduce 1 as $x (", 100)}empty{many("; .))", 100)}]`,
		2500,
	},
	{
		"foreach",
		`[range(100) | {many("(foreach 1 as $x (", 100)}empty{many("; .))", 100)}]`,
		2500,
	},
	{
		"paths of worked out fields",
		`[range(100) | path({many(".[", 200)}empty{many("]", 200)})]`,
		5000,
	},
	{ "paths of slices", `[range(100) | path({many(".[", 200)}empty{many(":]", 200)})]`, 5000 },
	{
		"paths of a reduce",
		`[range(100) | path({many("(reduce 1 as $x (", 100)}empty{many("; .))", 100)})]`,
		2500,
	},
	{
		"parameters",
		`def f({many("a; ", 499)}a): 1; [range(10) | f({many(".; ", 499)}.)] | length`,
		2500,
	},
	{
		"a variable far out",
		`1 as $b | null as [{many("$a, ", 499)}$a] | [range(10) | {many("$b, ", 199)}$b] | length`,
		100000,
	},
	{ "objects", `[\{{many("a: 1, ", 199)}b: range(100)}] | length`, 20000 },
	{ "texts", `["\\(range(100)){many("\\(1)", 199)}"] | length`, 20000 },
	{ "@sh", `"{many("'", 2000)}" | @sh | length`, 700 },
}

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect
	local function errorText(e): string
		return "!" .. (if Json.isError(e) then e.message else tostring(e))
	end

	describe("codec", function()
		for _, c in CODEC do
			it(c[1], function()
				local ok, out = pcall(function()
					return Json.encode(Json.decode(c[1]), { order = "js" })
				end)
				local got = if ok then out else errorText(out)
				if string.sub(c[2], 1, 1) == "!" then
					got = string.sub(got, 1, #c[2])
				end
				expect(got).toBe(c[2])
			end)
		end
	end)

	describe("query", function()
		for _, c in QUERIES do
			it(c[1], function()
				local ok, out = pcall(function()
					local results = Json.query(c[1], Json.decode(c[2]))
					local texts = {}
					for i, v in results do
						texts[i] = Json.encode(v)
					end
					return table.concat(texts, " ")
				end)
				expect(if ok then out else errorText(out)).toBe(c[3])
			end)
		end
	end)

	if pcall(require, "@regex/server/api") then
		describe("regex", function()
			local function kindOf(filter: string, maxSteps: number): string
				local ok, e = pcall(Json.query, filter, nil, { maxSteps = maxSteps })
				return if ok then "ok" else (if Json.isError(e) then e.kind else tostring(e))
			end
			it("finds matches", function()
				local r = Json.query('[.[] | select(test("^a.*z$"))]', { "abcz", "b", "az" })
				expect(Json.encode(r[1])).toBe('["abcz","az"]')
			end)
			it("ordinary filters fit a gate's steps", function()
				local filter = '[range(500) | "Player" + tostring | select(test("^Player\\\\d+$"))]'
				expect(kindOf(filter, 50000)).toBe("ok")
			end)
			it("all searches of a query share a budget", function()
				local filter = '[range(5000) | "aaaaaaaaaaaa!" | test("(a+)+$")]'
				expect(kindOf(filter, 50000)).toBe("Budget")
			end)
			it("compiling patterns counts", function()
				local filter = '[range(5000) | tostring as $n | "a" | test("a" + $n)]'
				expect(kindOf(filter, 50000)).toBe("Budget")
			end)
			it("a query after one that failed has a budget of its own", function()
				expect(kindOf('"ab" | test("b$")', 50000)).toBe("ok")
			end)
		end)
	end

	describe("api", function()
		it("quote", function()
			expect(Json.quote('a"\n')).toBe('"a\\"\\n"')
		end)
		it("unquote", function()
			expect(Json.unquote('"a\\u0062"')).toBe("ab")
		end)
		it("indent", function()
			expect(Json.encode(Json.decode('{"a":[1]}'), { indent = 2 })).toBe(
				'{\n  "a": [\n    1\n  ]\n}'
			)
		end)
		it("empty table", function()
			expect(Json.encode({})).toBe("[]")
		end)
		it("empty object", function()
			expect(Json.encode(Json.object())).toBe("{}")
		end)
		it("sorted keys", function()
			expect(Json.encode({ b = 1, a = 2 })).toBe('{"a":2,"b":1}')
		end)
		it("null", function()
			expect(Json.decode("null") == Json.null).toBe(true)
		end)
		it("updates of every element fit a gate's steps", function()
			local rows = {}
			for i = 1, 2000 do
				rows[i] = { score = i }
			end
			for _, filter in { ".[].score += 1", ".[].score |= . + 1" } do
				local ok, r = pcall(Json.query, filter, rows, { maxSteps = 50000 })
				expect(ok and #r[1] == 2000 and r[1][2000].score == 2001).toBe(true)
			end
			expect(rows[2000].score).toBe(2000)
		end)
		it("tonumber takes time linear in the length", function()
			local digits = string.rep("1", 30000)
			local began = os.clock()
			local bad = pcall(Json.query, "tonumber", digits .. "x")
			local good = pcall(Json.query, "tonumber", digits)
			expect(not bad and good and os.clock() - began < 0.05).toBe(true)
			local texts = Json.array({ "1", "-1.5", "5.", ".5", "1e3", "1.e-1", "+.5E+1" })
			expect(Json.encode(Json.query("map(tonumber)", texts)[1])).toBe(
				"[1,-1.5,5,0.5,1000,0.1,5]"
			)
			local broken = Json.array({ "", ".", "-", "e5", ".e5", "1e", "1.2.3", "1 " })
			local all = Json.query('map(try tonumber catch "no") | unique', broken)[1]
			expect(Json.encode(all)).toBe('["no"]')
		end)
		it("a caught error about a long text costs no more than a short one", function()
			local began = os.clock()
			local filter = '("a" * 200000) as $s | [range(200) | try ($s | keys) catch .] | unique'
			local r = Json.query(filter, 0, { maxSteps = 50000 })
			expect(os.clock() - began < 0.05).toBe(true)
			expect(r[1][1]).toBe('string ("aaaaaaaaaaaaaaaaaaaaaaaa...") has no keys')
		end)
		it("caught errors and long regex flags count as work", function()
			local function kindOf(filter)
				local ok, e = pcall(Json.query, filter, 0, { maxSteps = 50000 })
				return if ok then "(no error)" else e.kind
			end
			expect(kindOf('[range(16000) | try error("x") catch 0]')).toBe("Budget")
			expect(kindOf("[range(16000) | error?]")).toBe("Budget")
			for _, filter in
				{
					'(("x"*100000)+"!") as $t | [range(100) | $t | @base64d?] | length',
					'("x"*1000000) | explode | length',
					'("x"*1000000) | split("") | length',
					'(" "*200000) as $t | [range(100) | $t | trim] | length',
					'(" "*200000) as $t | [range(100) | $t | ltrim] | length',
					'(" "*200000) as $t | [range(100) | $t | rtrim] | length',
				}
			do
				local started = os.clock()
				expect(kindOf(filter)).toBe("Budget")
				expect(os.clock() - started < 0.03).toBe(true)
			end
			local flags = '("g" * 40000) as $g | '
			expect(kindOf(flags .. '"a" | test("a"; $g)')).toBe("(no error)")
			expect(kindOf(flags .. '[range(100) | "a" | test("a"; $g)]')).toBe("Budget")
		end)
		for _, w in WORK do
			it(`{w[1]} counts as work`, function()
				local q = Json.compile(w[2], { maxFilterBytes = 100000, maxSteps = 1e7 })
				local _, steps = q:run(Json.null, { maxSteps = 1e7 })
				expect(steps >= w[3]).toBe(true)
			end)
		end
		it("ordinary filters take few steps", function()
			local rows = {}
			for i = 1, 260 do
				rows[i] = { name = `Player{i}`, score = i % 100 }
			end
			local input = Json.decode(Json.encode(rows))
			for filter, most in
				{
					[".[] | select(.score > 50) | .name"] = 2400,
					["map(.score) | add"] = 1700,
					["[.[] | {name, s: (.score * 2)}]"] = 3400,
				}
			do
				local _, steps = Json.compile(filter):run(input, { trusted = true })
				expect(steps < most).toBe(true)
			end
		end)
		it("a filter argument used as a path many calls deep compiles once", function()
			local filter = "def f(x): (x, path(x))?; "
				.. many("f(", 200)
				.. "."
				.. many(", 1, 1, 1, 1, 1, 1)", 200)
			local began = os.clock()
			pcall(Json.query, filter, Json.null, { maxSteps = 50000 })
			expect(os.clock() - began < 0.15).toBe(true)
		end)
		it("tojson of more than the steps left stops early", function()
			local filter = "reduce range(18) as $i ([]; [., .]) | tojson"
			local ok, e = pcall(Json.query, filter, 0, { maxSteps = 5000 })
			expect(not ok and Json.isError(e) and e.kind).toBe("Budget")
		end)
		it("options must be a table", function()
			local okE, e = pcall(Json.encode, {}, 2)
			local okD, d = pcall(Json.decode, "1", 2)
			expect(not okE and Json.isError(e) and e.kind == "TypeError").toBe(true)
			expect(not okD and Json.isError(d) and d.kind == "TypeError").toBe(true)
		end)
		it("a new Json.null after a reload of json.luau", function()
			-- a reload of json.luau alone makes a new null; queries must read it as null
			local J = require("../json")
			local old = J.null
			local fresh = table.freeze(setmetatable({}, getmetatable(old)))
			J.null = fresh
			local ok, r = pcall(function()
				return Json.compile(".a // 1, (.a == null)")
					:run(Json.object({ a = fresh }), { trusted = true })
			end)
			J.null = old
			expect(ok and r[1] == 1 and r[2] == true).toBe(true)
		end)
		it("trusted input with bad UTF-8", function()
			local q = Json.compile('split("")')
			expect(Json.encode((q:run("a\255", { trusted = true })))).toBe('[["a","\u{FFFD}"]]')
		end)
	end)
end
