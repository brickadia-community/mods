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
