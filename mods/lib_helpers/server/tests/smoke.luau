--!nonstrict
-- Checks for lib_helpers' server modules with stand-in components (plain tables).
-- Helpers.test("lib_helpers") runs them. Some checks wait for later ticks, so the run ends
-- when its task does.
local Budget = require("../budget")
local Cache = require("../cache")
local Codec = require("../codec")
local Coerce = require("../coerce")
local Components = require("../components")
local Config = require("../config")
local Helpers = require("../helpers")
local Freeze = require("../freeze")
local Handle = require("../handle")
local Kit = require("../kit")
local Log = require("../log")
local Owner = require("../owner")
local Quota = require("../quota")
local Share = require("../share")
local Spec = require("../../define/spec")
local Test = require("../test")
local TestRunner = require("../test_runner")
local Text = require("../text")
local Ticker = require("../ticker")

local stand, var, same = Test.stand, Test.var, Test.eq
-- the object behind a handle: the checks reach past the public names
local raw = Handle.unwrap

return function(T)
	local check = T.check

	-- coercion
	check("int integer", Coerce.int(5i) == 5 and Coerce.plain(7i) == 7)
	check("int floors", Coerce.int(2.7) == 2 and Coerce.int(-2.5) == -3)
	check("int string", Coerce.int("12") == 12 and Coerce.int("x") == 0)
	check("int nan", Coerce.int(0 / 0) == 0)
	check("int nil", Coerce.int(nil) == 0)
	check(
		"int infinities",
		Coerce.int(math.huge) == 0
			and Coerce.int(-math.huge) == 0
			and Coerce.int("1e999") == 0
			and Coerce.int("-inf") == 0
	)
	check("finite keeps fraction", Coerce.finite(2.5) == 2.5)
	check(
		"finite rejects",
		Coerce.finite(math.huge) == 0 and Coerce.finite("3") == 0 and Coerce.finite(0 / 0) == 0
	)
	check("str", Coerce.str(nil) == "" and Coerce.str(4) == "4" and Coerce.str(true) == "true")
	check("text", Coerce.text(4) == "" and Coerce.text("a") == "a")
	local x, y = Coerce.xy(Vector3(1.5, -2, 9))
	check("xy", x == 1.5 and y == -2)
	local x2, y2 = Coerce.xy(nil)
	check("xy other", x2 == 0 and y2 == 0)

	-- write-if-changed
	local writes = 0
	local probe = setmetatable({}, {
		__index = function(_, k)
			return if k == "N" then 3 else nil
		end,
		__newindex = function(t, k, v)
			writes += 1
			rawset(t, k, v)
		end,
	})
	check("set unchanged", Kit.set(probe, "N", 3) == false and writes == 0)
	check("set changed", Kit.set(probe, "N", 4) == true and writes == 1)

	-- spec ports
	local p = Spec.port({ "Count", "Count", "out_integer", 0, "tip" })
	check("port output", p.output and p.kind == "integer" and p.default == 0 and p.tooltip == "tip")
	check("port unknown kind", not pcall(Spec.port, { "X", "X", "nope", 0 }))
	local r = Spec.port({ "Source", "Source", "read_array", nil })
	check(
		"port read_",
		r.readOnly
			and r.kind == "array"
			and not r.output
			and not Spec.port({ "T", "T", "map" }).readOnly
	)
	check("port read_ only for vars", not pcall(Spec.port, { "X", "X", "read_string", "" }))
	-- the In / Out / Setting port calls
	local mp = Spec.In.int("MiterLimit", 4, "tip", { min = 0 })
	check(
		"In.int",
		mp.kind == "integer"
			and not mp.output
			and mp.display == "Miter Limit"
			and mp.default == 4
			and mp.extra.min == 0
	)
	check("Out.str", Spec.Out.str("Error", "", "tip").output)
	check("label option", Spec.In.str("NameText", "", nil, { label = "Name" }).display == "Name")
	check(
		"label words",
		Spec.label("Param1") == "Param 1"
			and Spec.label("JSONText") == "JSON Text"
			and Spec.label("UUID") == "UUID"
	)
	check("readOnly", Spec.In.array("Source", nil, { readOnly = true }).readOnly)
	check("readOnly only on var inputs", not pcall(Spec.In.str, "X", "", nil, { readOnly = true }))
	check("Setting", Spec.Setting.str("Label", "").setting)
	check("port passes records", Spec.port(mp) == mp)
	-- optional ports: left off the gate brick's physical ports
	local optionalPort = Spec.In.int("Limit", 1, "tip", { optional = true, min = 0 })
	check(
		"optional option",
		optionalPort.optional
			and not mp.optional
			and optionalPort.extra.min == 0
			and optionalPort.extra.optional == nil
	)
	check("omni, the old name of optional", Spec.In.int("Limit", 1, nil, { omni = true }).optional)
	local wireFields = {
		{ name = "Name", wire = "input" },
		{ name = "Exec", type = "exec", wire = "input" },
		{ name = "Limit", wire = "input" },
		{ name = "Label" },
		{ name = "Count", wire = "output" },
		{ name = "Error", wire = "output" },
		{ name = "ExecOut", type = "exec", wire = "output" },
	}
	local template, physical = Spec.template(wireFields, { Limit = true, Error = true })
	local function at(i: number, name: string, x: number, sign: number)
		local w = physical and physical[i]
		return w ~= nil
			and w.name == name
			and w.position.x == x
			and w.position.y == sign * 3.55
			and w.position.z == 1.2
			and w.normal.x == 0
			and w.normal.y == sign
			and w.normal.z == 0
	end
	check(
		"template leaves optional ports off and puts the rest where the template has them",
		template == "base:bricks/gate_templates/ie1_ip1_oe1_op1"
			and physical ~= nil
			and #physical == 4
			and at(1, "Exec", 3, -1)
			and at(2, "Name", 0, -1)
			and at(3, "ExecOut", 3, 1)
			and at(4, "Count", 0, 1)
	)
	check("no template with no optional ports", Spec.template(wireFields, {}) == nil)
	-- the game has no ie0_ip2_oe0_op0 template, and none past 8 data ports a side
	check("no template the game lacks", Spec.template({
		{ name = "A", wire = "input" },
		{ name = "B", wire = "input" },
		{ name = "C", wire = "output" },
	}, { C = true }) == nil)
	local wide = {}
	for i = 1, 10 do
		table.insert(wide, { name = "In" .. i, wire = "input" })
	end
	table.insert(wide, { name = "Out", wire = "output" })
	check("no template past 8 data ports", Spec.template(wide, { Out = true }) == nil)
	-- 4 or more ports on a side with an exec port: steps of 2 from half - 2
	local _, mixed = Spec.template({
		{ name = "Exec", type = "exec", wire = "input" },
		{ name = "A", wire = "input" },
		{ name = "B", wire = "input" },
		{ name = "C", wire = "input" },
		{ name = "D", wire = "input" },
		{ name = "ExecOut", type = "exec", wire = "output" },
	}, { D = true })
	check(
		"template with 4 inputs",
		mixed ~= nil
			and mixed[1].position.x == 3
			and mixed[2].position.x == 1
			and mixed[4].position.x == -3
			and mixed[5].position.x == 3
	)
	-- the test module
	check(
		"test eq",
		Test.eq({ 1, { a = 0 / 0 } }, { 1, { a = 0 / 0 } })
			and not Test.eq(5i, 5)
			and not Test.eq({ 1 }, { 1, 2 })
	)
	check(
		"test show",
		Test.show(5i) == "5" and Test.show({ b = 1, a = "x" }) == '{a="x",b=1}'
	)
	check("test try", select(
		"#",
		Test.try(function()
			return 1, 2
		end)
	) == 3 and select(2, Test.try(error, { message = "m" })) == "m")
	do
		local t = Test.checks(1)
		t.check("a", true)
		t.check("b", false, "why")
		t.check("c", false)
		check(
			"test checks",
			t.report("x") == "x: 1 passed, 2 failed\nFAIL b: why\n(1 more failures not shown)"
		)
	end
	do
		local r1, r2 = Test.random(7), Test.random(7)
		local ok = true
		for _ = 1, 100 do
			local a, b = r1(6), r2(6)
			ok = ok and a == b and a >= 1 and a <= 6
		end
		check("test random", ok)
		-- the C library's sequence for seed 1 (16838, 5758, 10113, ...), and a full-range draw
		-- whose state runs past 2^53 when multiplied in one step
		local c = Test.random(1)
		local whole = Test.random(1, 1)
		check(
			"test random steps the C generator exactly",
			c(32768) == 16839
				and c(32768) == 5759
				and c(32768) == 10114
				and whole(2147483647) == 1103527591
				and whole(2147483647) == 377401576
				and whole(2147483647) == 662824085
		)
	end
	do
		-- an exact type name wins over one that only contains it, wherever it is on the brick
		local function comp(name: string)
			return { type = { name = name } }
		end
		local brick = { components = { comp("m:store_4"), comp("m:store"), comp("m:other") } }
		local ok, e = pcall(Test.component, brick, "m:none")
		check(
			"test component",
			Test.component(brick, "m:store") == brick.components[2]
				and Test.component(brick, "store_") == brick.components[1]
				and Test.component(brick) == brick.components[1]
				and not ok
				and string.find(tostring(e), "has m:store_4,m:store,m:other", 1, true) ~= nil,
			tostring(e)
		)
	end
	do
		local g, counts = Test.stand({ Busy = false })
		g.ExecOut = true
		g.Busy = true
		g.Busy = false
		check("test stand", counts.exec == 1 and counts.busy == 1 and g.Busy == false)
	end
	do
		local r = Test.new()
		r.it("passes", function()
			r.expect(1).toBe(1)
		end)
		r.it("fails", function()
			r.expect(1).toBe(2)
		end)
		local p, f = r.report(function() end)
		check("test expect", p == 1 and f == 1)
	end
	do
		local a, b = Test.new(), Test.new()
		a.it("one", function() end)
		a.check("two", false, "why")
		b.it("three", function() end)
		local ap, af, afails = a.counts()
		local bp, bf = b.counts()
		check(
			"test runs are separate",
			ap == 1 and af == 1 and afails[1] == "two: why" and bp == 1 and bf == 0
		)
	end
	check(
		"the run tests get has no runner controls",
		T.counts == nil
			and T.times == nil
			and T.report == nil
			and T.close == nil
			and T.onPause == nil
			and T.owns == nil
			and T.waiting == nil
			and T.whenDone == nil
			and type(T.later) == "function"
			and type(T.spawn) == "function"
			and T.expect == Test.expect
	)
	do
		local okNew, why = pcall(function()
			local r, c = Test.new()
			r.check("one", true)
			r.check("two", false)
			local p, f = c.counts()
			local rp = r.report(function() end)
			return p == 1 and f == 1 and type(c.close) == "function" and rp == 1 and c.counts() == 0
		end)
		check(
			"Test.new gives the controls, and the run keeps them as deprecated names",
			okNew and why == true,
			tostring(why)
		)
	end
	do
		TestRunner.add("test_suite_sync", function()
			return function(R)
				R.describe("d", function()
					R.it("a", function() end)
					R.it("b", function()
						R.expect(1).toBe(2)
					end)
				end)
			end
		end)
		local want = "^test_suite_sync: 1 passed, 1 failed in %d+ ms\nd > b: toBe: expected 2, "
			.. "received 1 %([%d.]+ ms%)\nslowest: d > [ab] [%d.]+ ms, d > [ab] [%d.]+ ms$"
		local first, second =
			TestRunner.test("test_suite_sync"), TestRunner.test("test_suite_sync", { slow = -1 })
		check(
			"testing: summary, the same on a second run",
			string.match(first, want) ~= nil
				and string.find(second, "^test_suite_sync: 1 passed, 1 failed, 2 slow in ")
					~= nil,
			first
		)
		TestRunner.add("test_suite_bad", function()
			return 5
		end)
		local bad = TestRunner.test("test_suite_bad")
		check(
			"testing: a module that isn't a function",
			string.find(bad, "0 passed, 1 failed", 1, true) ~= nil
				and string.find(bad, "not a function", 1, true) ~= nil
		)
		check(
			"testing: no tests",
			string.find(TestRunner.test("test_suite_none"), "no tests", 1, true) ~= nil
		)
		check(
			"testing: registered mods",
			table.find(TestRunner.mods(), "lib_helpers") ~= nil
				and table.find(TestRunner.mods(), "test_suite_sync") ~= nil
		)
		TestRunner.remove("test_suite_sync")
		TestRunner.remove("test_suite_bad")
	end
	check("exec default", Spec.isExec({}, true) and not Spec.isExec({ exec = false }, true))
	check(
		"failed opt out",
		not Spec.hasFailed({ exec = true, failed = false }) and Spec.hasFailed({ exec = true })
	)

	-- the runner, without budget, on stand-in components
	local specs = {
		{
			id = "half",
			name = "Half",
			icon = "check",
			exec = true,
			summary = "",
			tags = "",
			ports = {
				{ "N", "N", "integer", 0 },
				{ "Out", "Out", "out_integer", -1 },
				{ "Error", "Error", "out_string", "" },
			},
		},
		{
			id = "upper",
			name = "Upper",
			icon = "check",
			exec = false,
			summary = "",
			tags = "",
			ports = { { "S", "S", "string", "" }, { "Out", "Out", "out_string", "" } },
		},
	}
	local calls = 0
	local kit = raw(Kit.new({
		mod = "test",
		specs = specs,
		run = {
			half = function(c)
				local n = Coerce.int(c.N)
				if n % 2 == 1 then
					return false, "N must be even"
				end
				if n < 0 then
					error({ message = "N must not be negative" })
				end
				return { Out = n // 2 }
			end,
			upper = function(c)
				calls += 1
				return { Out = string.upper(c.S) }
			end,
		},
	}))
	local g = { alive = true, N = 8, Out = -1, Error = "", Failed = false, ExecOut = false }
	kit:runGate(g, "half")
	check("run ok", g.Out == 4 and g.Error == "" and g.Failed == false and g.ExecOut == true)
	g.ExecOut, g.N = false, 3
	kit:runGate(g, "half")
	check(
		"run false",
		g.Out == -1 and g.Error == "N must be even" and g.Failed == true and g.ExecOut == true
	)
	g.ExecOut, g.N = false, -2
	kit:runGate(g, "half")
	check(
		"run error table",
		g.Error == "N must not be negative" and g.Failed == true and g.ExecOut == true
	)
	local u = { alive = true, S = "ab", Out = "" }
	kit:request(u, kit.gates.upper)
	kit:request(u, kit.gates.upper)
	check("pure runs once per input", calls == 1 and u.Out == "AB")
	u.S = "cd"
	kit:request(u, kit.gates.upper)
	check("pure runs on change", calls == 2 and u.Out == "CD")

	-- failure text a string field refuses: a stand-in that refuses null characters and text
	-- that isn't UTF-8, as the game does, and counts Exec Out
	local FFFD = "\u{FFFD}"
	check("field text kept", Kit.fieldText("plain é 😀") == "plain é 😀")
	check("field text null", Kit.fieldText("a\0b") == "a" .. FFFD .. "b")
	check("field text surrogate", Kit.fieldText("a\237\160\128b") == "a" .. FFFD .. "b")
	check("field text bad bytes", Kit.fieldText("\255\192\128x") == FFFD .. FFFD .. FFFD .. "x")
	check("field text overlong", Kit.fieldText("\224\128\128") == FFFD)
	check("field text cut lead", Kit.fieldText("a\226\130") == "a" .. FFFD)
	local long = Kit.fieldText("x" .. string.rep("é", 20000))
	check("field text cut", #long == 32767 and utf8.len(long) == 16384)

	-- text checks, cutting, trimming and percent-encoding
	check(
		"is utf8",
		Text.isUtf8("é😀\0")
			and not Text.isUtf8("a\237\160\128")
			and not Text.isUtf8("\255")
			and not Text.isUtf8("\192\128")
	)
	check(
		"is field text",
		Text.isFieldText("é😀")
			and not Text.isFieldText("a\0")
			and not Text.isFieldText("\237\191\191")
			and not Text.isFieldText(5)
			and Text.isFieldText("")
	)
	check("cut short", Text.cut("abc", 3, "...") == "abc" and Text.cut("abcd", 3) == "abc")
	check("cut suffix", Text.cut(string.rep("a", 50), 40, "...") == string.rep("a", 37) .. "...")
	check(
		"cut boundary",
		Text.cut("ab😀cd", 4) == "ab"
			and Text.cut("ab😀cd", 6) == "ab😀"
			and Text.cut("éé", 3) == "é"
	)
	check(
		"cut bad bytes",
		Text.cut(string.rep("\128", 10), 4) == string.rep("\128", 4) and Text.cut("abc", 0) == ""
	)
	local cutOk = true
	local full = "a😀éb😀"
	for n = 2, 14 do
		local c = Text.cut(full, n, "..")
		if (c ~= full and #c > n) or not utf8.len(c) then
			cutOk = false
		end
	end
	check("cut never splits", cutOk)
	check(
		"snippet",
		Text.snippet('a"b') == '"a\\"b"'
			and Text.snippet(string.rep("é", 30)) == '"' .. string.rep("é", 18) .. '..."'
	)
	check(
		"trim",
		Text.trim("  a b \t\n") == "a b"
			and Text.trim(" \t ") == ""
			and Text.trim("x") == "x"
			and Text.trim("") == ""
	)
	local spaced = "a" .. string.rep(" ", 200000) .. "b" .. string.rep(" ", 200000)
	local t0 = os.clock()
	check(
		"trim linear",
		Text.trim(spaced) == "a" .. string.rep(" ", 200000) .. "b" and os.clock() - t0 < 0.2
	)
	check(
		"percent encode",
		Text.percentEncode("a b%,é", "[%%,%s]") == "a%20b%25%2Cé"
			and Text.percentEncode("a-_.~/é", "[^%w%-_%.~]") == "a-_.~%2F%C3%A9"
	)
	check(
		"percent decode",
		Text.percentDecode("a%20b%2c%zz%4") == "a b,%zz%4"
			and Text.percentDecode("plain") == "plain"
	)
	check(
		"percent decode strict",
		Text.percentDecode("a%20%C3%A9", true) == "a é"
			and Text.percentDecode("%zz", true) == nil
			and Text.percentDecode("%4", true) == nil
			and Text.percentDecode("%%41", true) == nil
			and Text.percentDecode("x%", true) == nil
	)
	local round = {}
	for b = 0, 255 do
		table.insert(round, string.char(b))
	end
	local all = table.concat(round)
	check(
		"percent round trip",
		Text.percentDecode(Text.percentEncode(all, "[^%w]")) == all
			and Text.percentDecode(Text.percentEncode(all, "[^%w]"), true) == all
	)

	-- hex and base64
	check(
		"hex",
		Codec.hex("\0\1\254\255") == "0001feff"
			and Codec.unhex("0001FEff") == "\0\1\254\255"
			and Codec.hex(buffer.fromstring("ab")) == "6162"
	)
	check(
		"unhex bad",
		Codec.unhex("abc") == nil and Codec.unhex("zz") == nil and Codec.unhex("") == ""
	)
	local vectors = {
		{ "", "", "" },
		{ "f", "Zg==", "Zg" },
		{ "fo", "Zm8=", "Zm8" },
		{ "foo", "Zm9v", "Zm9v" },
		{ "foob", "Zm9vYg==", "Zm9vYg" },
		{ "fooba", "Zm9vYmE=", "Zm9vYmE" },
		{ "foobar", "Zm9vYmFy", "Zm9vYmFy" },
		{ "\251\255", "+/8=", "-_8" },
	}
	local b64ok = true
	for _, v in vectors do
		if
			Codec.base64(v[1]) ~= v[2]
			or Codec.unbase64(v[2]) ~= v[1]
			or Codec.base64(v[1], { url = true }) ~= v[3]
			or Codec.unbase64(v[3], { url = true }) ~= v[1]
		then
			b64ok = false
		end
	end
	check("base64 vectors", b64ok)
	check(
		"unbase64 strict",
		Codec.unbase64("Zg") == nil
			and Codec.unbase64("Zh==") == nil
			and Codec.unbase64("Zg==", { url = true }) == nil
			and Codec.unbase64("Z===") == nil
			and Codec.unbase64("Zm9v!A==") == nil
	)
	check(
		"unbase64 loose",
		Codec.unbase64("Zh", { loose = true }) == "f"
			and Codec.unbase64("Zg==junk!", { loose = true }) == "f"
			and Codec.unbase64("Zm9vY", { loose = true }) == nil
			and Codec.unbase64("Zm!v", { loose = true }) == nil
	)
	local asBuf = Codec.unbase64("Zm9v", { buffer = true })
	check("unbase64 buffer", type(asBuf) == "buffer" and buffer.tostring(asBuf) == "foo")
	check(
		"base64 round trip",
		Codec.unbase64(Codec.base64(all)) == all
			and Codec.unbase64(Codec.base64(all, { url = true }), { url = true }) == all
	)
	check("codec rejects", not pcall(Codec.hex, 5) and not pcall(Codec.base64, nil))

	-- numbers
	check(
		"is finite",
		Coerce.isFinite(1.5)
			and Coerce.isFinite(3i)
			and not Coerce.isFinite(0 / 0)
			and not Coerce.isFinite(math.huge)
			and not Coerce.isFinite(-math.huge)
			and not Coerce.isFinite("1")
	)
	check(
		"whole",
		Coerce.whole(3) == 3
			and Coerce.whole(4i) == 4
			and type(Coerce.whole(4i)) == "number"
			and Coerce.whole(2.5) == nil
			and Coerce.whole(math.huge) == nil
			and Coerce.whole(-math.huge) == nil
			and Coerce.whole(0 / 0) == nil
			and Coerce.whole("3") == nil
	)
	check(
		"whole range",
		Coerce.whole(5, 1, 5) == 5
			and Coerce.whole(0, 1) == nil
			and Coerce.whole(6, nil, 5) == nil
			and Coerce.whole(-2, -2) == -2
			and Coerce.whole(300i, 0, 255) == nil
	)

	-- caches
	local plain = Cache.new({ count = 3, bytes = 10 })
	plain:set("a", 1)
	plain:set("bb", 2)
	check(
		"cache get",
		plain:get("a") == 1 and plain:get("bb") == 2 and plain:count() == 2 and plain:bytes() == 3
	)
	plain:set("cc", 3)
	plain:set("d", 4)
	check(
		"cache starts over on count",
		plain:count() == 1 and plain:get("a") == nil and plain:get("d") == 4
	)
	check(
		"cache too big",
		plain:set("x", 5, 11) == false
			and plain:get("x") == nil
			and plain:set("y", 6, 10)
			and plain:count() == 1
	)
	plain:set("y", nil)
	check("cache delete", plain:get("y") == nil and plain:count() == 0 and plain:bytes() == 0)
	local lru = Cache.new({ count = 3, bytes = 100, lru = true })
	lru:set("a", 1)
	lru:set("b", 2)
	lru:set("c", 3)
	lru:get("a")
	lru:set("d", 4)
	check(
		"lru drops oldest",
		lru:get("b") == nil
			and lru:get("a") == 1
			and lru:get("c") == 3
			and lru:get("d") == 4
			and lru:count() == 3
	)
	lru:set("e", 5, 99)
	check(
		"lru drops for bytes",
		lru:get("e") == 5
			and lru:get("d") == 4
			and lru:get("c") == nil
			and lru:count() == 2
			and lru:bytes() == 100
	)
	lru:set("e", 6, 1)
	lru:delete("e")
	check(
		"lru replace and delete",
		lru:count() == 1 and lru:bytes() == 1 and lru:get("e") == nil and lru:get("d") == 4
	)
	local big = Cache.new({ count = 256, bytes = 65536, lru = true })
	for k = 1, 5000 do
		big:set("p" .. k, k)
		big:get("p" .. (k - 100))
	end
	check(
		"lru keeps the cap",
		big:count() == 256 and big:get("p5000") == 5000 and big:get("p4700") == nil
	)
	local many = Cache.new({ count = 20000, lru = true })
	for k = 1, 20000 do
		many:set(k, k)
	end
	local t1 = os.clock()
	for k = 20001, 40000 do
		many:set(k, k)
	end
	check(
		"lru eviction is constant time",
		many:count() == 20000
			and many:get(20001) == 20001
			and many:get(1) == nil
			and os.clock() - t1 < 0.5
	)
	check(
		"cache options",
		not pcall(Cache.new, {})
			and not pcall(Cache.new, { count = 0 })
			and pcall(Cache.new, {
				count = 2i,
			})
	)
	local sized = Cache.new({ count = 4, bytes = 10 })
	check(
		"cache refuses a negative or NaN size",
		not pcall(sized.set, sized, "a", 1, -100)
			and not pcall(sized.set, sized, "b", 1, 0 / 0)
			and not pcall(sized.set, sized, "c", 1, "3")
			and sized:set("d", 1, 4i)
			and sized:count() == 1
			and sized:bytes() == 4
	)

	-- components that may be gone
	local live, dead = { alive = true, type = { name = "MapVar" } }, { alive = false }
	check(
		"alive",
		Components.alive(live)
			and not Components.alive(dead)
			and not Components.alive(nil)
			and not Components.alive(5)
	)
	check(
		"type name",
		Components.typeName(live) == "MapVar"
			and Components.typeName(nil) == nil
			and Components.typeName({}) == nil
	)
	local dropped = 0
	local cmap = Components.map({
		onDrop = function()
			dropped += 1
		end,
		sweepAfter = 4,
	})
	-- a game value stands in for a deleted component: reading .alive on it raises, so it
	-- counts as gone; plain tables are never dropped
	local keep = { alive = true }
	local plainKey = {}
	cmap:set(keep, "k")
	cmap:set(plainKey, "t")
	for k = 1, 10 do
		cmap:set(Vector3(k, 0, 0), "x")
	end
	local seen = 0
	for _, v in cmap do
		if v then
			seen += 1
		end
	end
	check(
		"component map sweeps",
		cmap:get(keep) == "k"
			and cmap:get(plainKey) == "t"
			and dropped >= 8
			and cmap:count() == seen
			and cmap:sweep() == 2
			and dropped == 10
	)
	do
		local called = 0
		local raising = Components.map({
			onDrop = function()
				called += 1
				error(`drop {called}`, 0)
			end,
		})
		for k = 1, 3 do
			raising:set(Vector3(k, 0, 0), "x")
		end
		local ok, err = pcall(function()
			raising:sweep()
		end)
		check(
			"component map drops the rest when onDrop raises",
			not ok and err == "drop 1" and called == 3 and raising:count() == 0,
			`{called} calls, {err}`
		)
	end
	check(
		"component map take",
		cmap:take(keep) == "k" and cmap:count() == 1 and cmap:get(keep) == nil
	)

	-- the small ones
	check(
		"optional",
		Helpers.optional(true, 7) == 7
			and Helpers.optional(false, "no such mod") == nil
			and Helpers.optional(pcall(error, "x")) == nil
	)
	local deep
	deep = function(n)
		return deep(n + 1) + 1
	end
	local _, overflow = pcall(deep, 1)
	check(
		"stack overflow",
		Helpers.isStackOverflow(overflow)
			and not Helpers.isStackOverflow("other")
			and not Helpers.isStackOverflow({})
	)
	check("count", Helpers.count({}) == 0 and Helpers.count({ 1, 2, x = 3 }) == 3)
	check(
		"setting",
		type(Helpers.setting("ownerWaiting")) == "number"
			and Helpers.setting("noSuchSetting") == nil
	)
	do
		-- a setting of the wrong type reads as its default, and an integer as a number
		Config.override = {
			ownerWaiting = "lots",
			ownerRunning = 8i,
			serverSeconds = 0 / 0,
			enforceLimits = "yes",
			bypassPermission = 5,
			extra = "as written",
		}
		local got = {
			Helpers.setting("ownerWaiting"),
			Helpers.setting("ownerRunning"),
			Helpers.setting("serverSeconds"),
			Helpers.setting("enforceLimits"),
			Helpers.setting("bypassPermission"),
			Helpers.setting("extra"),
		}
		Config.override = nil
		check(
			"setting: the default's type, or the default",
			got[1] == 512
				and got[2] == 8
				and type(got[2]) == "number"
				and got[3] == 0.006
				and got[4] == false
				and got[5] == "BR.Permission.BuildLimitBypass.Applicator"
				and got[6] == "as written",
			Test.show(got)
		)
	end
	do
		-- a rule type that doesn't exist reads as the defaults, the same table until it is
		-- read again
		local fields = require("../../define/test_rule").fields
		local missing = Helpers.rule("lib_helpers:no_such_rule", fields)
		local first = missing()
		check(
			"rule: the defaults for a rule type that doesn't exist",
			same(first, { steps = 7, on = true, speed = 1.5 })
				and missing() == first
				and missing(true) ~= first,
			Test.show(first)
		)
		-- the test rule: the defaults until it is added, its fields while it is, and the
		-- defaults again once it is removed
		local ruleType = Content.GameRule.Get("lib_helpers:test_rule")
		if ruleType and not GameMode.FindRule(ruleType) then
			local read = Helpers.rule("lib_helpers:test_rule", fields)
			local before = read()
			local rule = GameMode.AddRule(ruleType)
			local ok, during = pcall(function()
				local added = read(true)
				rule.steps = 12
				rule.on = false
				rule.speed = 0.25
				return { added = added, changed = read(true) }
			end)
			if rule then
				GameMode.RemoveRule(rule)
			end
			local after = read(true)
			check(
				"rule: the defaults, the added rule's values, and the defaults once removed",
				rule ~= nil
					and ok
					and same(before, { steps = 7, on = true, speed = 1.5 })
					and same(during.added, { steps = 7, on = true, speed = 1.5 })
					and same(during.changed, { steps = 12, on = false, speed = 0.25 })
					and type(during.changed.steps) == "number"
					and same(after, { steps = 7, on = true, speed = 1.5 }),
				Test.show({ ok = ok, during = during, after = after })
			)
		else
			check("rule: the test rule is defined and not added", ruleType ~= nil)
		end
	end
	do
		-- the Luau Helpers Limits rule: its defaults until it is added, its changed values
		-- in the units the code works in while it is, and the defaults once it is removed
		local function settings()
			Config.refresh()
			return {
				serverSeconds = Helpers.setting("serverSeconds"),
				enforceLimits = Helpers.setting("enforceLimits"),
				ownerBytes = Helpers.setting("ownerBytes"),
				publicBytes = Helpers.setting("publicBytes"),
				serverBytes = Helpers.setting("serverBytes"),
				ownerWaiting = Helpers.setting("ownerWaiting"),
			}
		end
		local DEFAULTS = {
			serverSeconds = 0.006,
			enforceLimits = false,
			ownerBytes = 32 * 1024 * 1024,
			publicBytes = 32 * 1024 * 1024,
			serverBytes = 512 * 1024 * 1024,
			ownerWaiting = 512,
		}
		local ruleType = Content.GameRule.Get("lib_helpers:limits")
		if ruleType and not GameMode.FindRule(ruleType) then
			local before = settings()
			local rule = GameMode.AddRule(ruleType)
			local ok, during = pcall(function()
				local added = settings()
				rule.gateMs = 2.5
				rule.enforceLimits = true
				rule.ownerMegabytes = 8
				rule.publicMegabytes = 4
				rule.serverMegabytes = 64
				return { added = added, changed = settings() }
			end)
			if rule then
				GameMode.RemoveRule(rule)
			end
			local after = settings()
			check(
				"limits rule: the defaults, the changed values, and the defaults once removed",
				rule ~= nil
					and ok
					and same(before, DEFAULTS)
					and same(during.added, DEFAULTS)
					and same(during.changed, {
						serverSeconds = 0.0025,
						enforceLimits = true,
						ownerBytes = 8 * 1024 * 1024,
						publicBytes = 4 * 1024 * 1024,
						serverBytes = 64 * 1024 * 1024,
						ownerWaiting = 512,
					})
					and same(after, DEFAULTS),
				Test.show({ ok = ok, during = during, after = after })
			)
		else
			check("limits rule: defined and not added", ruleType ~= nil)
		end
	end
	do
		-- a value kept under a key is made once
		local made = 0
		local function make()
			made += 1
			return table.freeze({ n = made })
		end
		local okKeep, a = pcall(Helpers.keep, "lib_helpers:test_keep", make)
		local okAgain, b = pcall(Helpers.keep, "lib_helpers:test_keep", make)
		check(
			"keep: made once, the same value after, and no bad key or nil value",
			okKeep
				and okAgain
				and a == b
				and made <= 1
				and type(a) == "table"
				and not pcall(Helpers.keep, nil, make)
				and not pcall(Helpers.keep, "", make)
				and not pcall(Helpers.keep, "lib_helpers:test_keep_nil", function()
					return nil
				end)
		)
	end
	check(
		"exported",
		Helpers.trim == Text.trim
			and Helpers.hex == Codec.hex
			and Helpers.whole == Coerce.whole
			and Helpers.alive == Components.alive
			and Helpers.fieldText == Kit.fieldText
	)
	local function strict(fields)
		local counts = { exec = 0 }
		return setmetatable({}, {
			__index = fields,
			__newindex = function(_, k, v)
				if
					type(v) == "string"
					and (
						string.find(v, "%z")
						or not utf8.len(v)
						or string.find(v, "\237[\160-\191]")
					)
				then
					error("argument #3 must be valid UTF-8 without null characters", 0)
				end
				if k == "Out" and v == 77 then
					error("the field refused 77", 0)
				end
				if k == "ExecOut" and v == true then
					counts.exec += 1
				end
				fields[k] = v
			end,
		}),
			counts
	end
	local loudSpec = {
		{
			id = "loud",
			name = "Loud",
			icon = "check",
			exec = true,
			summary = "",
			tags = "",
			ports = {
				{ "N", "N", "integer", 0 },
				{ "Error", "Error", "out_string", "" },
				{ "Out", "Out", "out_integer", -1 },
				{ "Text", "Text", "out_string", "" },
			},
		},
	}
	local REASONS = { "a\0b", "a\237\160\128b", "\255", string.rep("é", 20000) .. "!" }
	local loudRun = {
		loud = function(c)
			local n = Coerce.int(c.N)
			if n == 5 then
				return { Out = 5, Text = "x\0" }
			elseif n == 6 then
				error(REASONS[1], 0)
			elseif n == 7 then
				return { Out = 77, Text = "y" }
			elseif n == 8 then
				local t = nil
				return { Out = t.field }
			end
			return false, REASONS[n]
		end,
	}
	local loud = Kit.new({ mod = "test_loud", specs = loudSpec, run = loudRun })
	local function loudGate(n)
		return strict({
			alive = true,
			N = n,
			Error = "old",
			Out = 9,
			Text = "old",
			Failed = false,
			ExecOut = false,
		})
	end
	for n, want in { "a" .. FFFD .. "b", "a" .. FFFD .. "b", FFFD } do
		local lg, ln = loudGate(n)
		loud:runGate(lg, "loud")
		check(
			"bad reason " .. n,
			lg.Error == want
				and lg.Out == -1
				and lg.Text == ""
				and lg.Failed == true
				and ln.exec == 1
		)
	end
	local lg4, ln4 = loudGate(4)
	loud:runGate(lg4, "loud")
	check(
		"long reason cut",
		#lg4.Error == 32768
			and utf8.len(lg4.Error) == 16384
			and lg4.Out == -1
			and lg4.Failed == true
			and ln4.exec == 1
	)
	local lg5, ln5 = loudGate(5)
	loud:runGate(lg5, "loud")
	check(
		"string output cleaned",
		lg5.Text == "x" .. FFFD
			and lg5.Out == 5
			and lg5.Error == ""
			and lg5.Failed == false
			and ln5.exec == 1
	)
	local lg7, ln7 = loudGate(7)
	loud:runGate(lg7, "loud")
	check(
		"refused output fails",
		lg7.Error == "the field refused 77"
			and lg7.Out == -1
			and lg7.Text == ""
			and lg7.Failed == true
			and ln7.exec == 1
	)
	local logged = {}
	local kitLog = Kit.log
	Kit.log = function(line)
		table.insert(logged, line)
	end
	local lg6, ln6 = loudGate(6)
	loud:runGate(lg6, "loud")
	check(
		"raised bad reason",
		lg6.Error == "a" .. FFFD .. "b" and lg6.Failed == true and ln6.exec == 1
	)
	local lg8, ln8 = loudGate(8)
	loud:runGate(lg8, "loud")
	Kit.log = kitLog
	check(
		"a fault is logged, a reason isn't",
		#logged == 1
			and string.find(logged[1], "test_loud:loud raised an error", 1, true) ~= nil
			and lg8.Failed == true
			and ln8.exec == 1
	)
	local keep =
		Kit.new({ mod = "test_loud_keep", specs = loudSpec, run = loudRun, keepOutputs = true })
	local kg, kn = loudGate(1)
	keep:runGate(kg, "loud")
	check(
		"keepOutputs bad reason",
		kg.Error == "a" .. FFFD .. "b"
			and kg.Out == 9
			and kg.Text == "old"
			and kg.Failed == true
			and kn.exec == 1
	)
	local broken = Kit.new({
		mod = "test_loud_broken",
		specs = loudSpec,
		run = loudRun,
		message = function()
			error("no message")
		end,
	})
	local bg, bn = loudGate(1)
	broken:runGate(bg, "loud")
	check(
		"message fails",
		bg.Error == "The run failed, and its reason couldn't be written to Error"
			and bg.Out == -1
			and bg.Failed == true
			and bn.exec == 1
	)

	-- the tick task after a hitch: a pure gate's handler can't start a task, as the game
	-- refuses task.every there
	local REFUSED =
		"task every changes the state of the world, which a pure wire execute handler cannot do"
	local tk = raw(Ticker.new(function() end))
	local tries = 0
	tk.start = function()
		tries += 1
		error(REFUSED)
	end
	tk.last = os.clock() - 1
	check(
		"ticker: refused start is deferred",
		tk:ensure() == true and tries == 1 and not tk:isStale()
	)
	check("ticker: no retry at once", tk:ensure() == true and tries == 1)
	-- staleness counted in ticks too: one long tick isn't an ended task
	local fakeFrame = 100
	local tf = raw(Ticker.new(function() end, {
		frame = function()
			return fakeFrame
		end,
	}))
	tf.last, tf.lastFrame = os.clock() - 1, 99
	local longTick = not tf:isStale()
	fakeFrame = 102
	check("ticker: stale by ticks", longTick and tf:isStale())
	-- a pool of its own, so the tests don't depend on what the server's mods use
	local testPool = Share.newPool(function()
		return 0.004
	end)
	local tickLimit = 0
	local tickKit = raw(Kit.new({
		mod = "test_tick",
		specs = specs,
		share = testPool:get("test_tick"),
		tickSeconds = function()
			return tickLimit
		end,
		run = {
			half = function(c)
				return { Out = Coerce.int(c.N) // 2 }
			end,
			upper = function(c)
				return { Out = string.upper(c.S) }
			end,
		},
	}))
	local starts = 0
	raw(tickKit.ticker).start = function()
		starts += 1
		error(REFUSED)
	end
	raw(tickKit.ticker).last = os.clock() - 1
	local pg = { alive = true, S = "hi", Out = "" }
	tickKit:request(pg, tickKit.gates.upper)
	check(
		"stale: pure gate waits for the deferred start",
		pg.Out == "" and starts == 1 and tickKit:queued() == 1
	)
	local eg = { alive = true, N = 8, Out = -1, Error = "", Failed = false, ExecOut = false }
	local okReq = pcall(tickKit.request, tickKit, eg, tickKit.gates.half)
	check(
		"stale: exec gate waits too",
		okReq and starts == 1 and eg.ExecOut == false and tickKit:queued() == 2
	)
	tickLimit = 0.004
	tickKit:tick()
	check(
		"stale: the next tick runs them",
		pg.Out == "HI" and eg.Out == 4 and eg.ExecOut == true and tickKit:queued() == 0
	)
	-- where even a deferred start is refused, pure gates run at once
	raw(tickKit.ticker).ensure = function()
		return false
	end
	pg.S = "yo"
	tickKit:request(pg, tickKit.gates.upper)
	check("no task: pure gate runs at once", pg.Out == "YO")
	check("missing call", not pcall(Kit.new, { mod = "test", specs = specs, run = {} }))

	-- logger
	local lines = {}
	local log = Log.logger("test", {
		print = function(s)
			table.insert(lines, s)
		end,
	})
	log("one")
	log("one")
	log("two")
	check(
		"logger prefix and repeats",
		#lines == 2 and lines[1] == "[test] one" and lines[2] == "[test] two"
	)

	-- read_ ports: a failed run leaves the variables it reads and empties the one it writes
	local copySpecs = {
		{
			id = "copy",
			name = "Copy",
			icon = "check",
			exec = true,
			summary = "",
			tags = "",
			ports = {
				{ "Source", "Source", "read_array", nil },
				{ "Lookup", "Lookup", "read_map", nil },
				{ "Target", "Target", "array", nil },
				{ "Count", "Count", "out_integer", 0 },
				{ "Error", "Error", "out_string", "" },
			},
		},
	}
	local copyKit
	copyKit = Kit.new({
		mod = "test_copy",
		specs = copySpecs,
		run = {
			copy = function(c)
				local src = copyKit:var(c, "Source")
				local lookup = copyKit:var(c, "Lookup")
				local target = copyKit:var(c, "Target")
				if c.Fail then
					return false, "asked to fail"
				end
				local list = table.clone(src.value)
				for k, v in lookup.value do
					table.insert(list, k .. "=" .. v)
				end
				return { Count = #list }, { { target, list } }
			end,
		},
	})
	local srcList, lookupMap = { "a", "b", "c" }, { x = "1", y = "2" }
	local src, lookup = var("ArrayVar", table.clone(srcList)), var("MapVar", table.clone(lookupMap))
	local target = var("ArrayVar", { "old" })
	local cg, cn = stand({
		alive = true,
		Fail = true,
		Source = src,
		Lookup = lookup,
		Target = target,
		Count = 0,
		Error = "",
		Failed = false,
		ExecOut = false,
	})

	-- keepVar: a failed run leaves the variables it keeps as they are
	local keptTarget = var("ArrayVar", { "kept" })
	local keepKit = Kit.new({
		mod = "test_copy_keep",
		specs = copySpecs,
		keepVar = function(v)
			return v == keptTarget
		end,
		run = {
			copy = function()
				return false, "asked to fail"
			end,
		},
	})
	local otherTarget = var("ArrayVar", { "emptied" })
	local kg, kn = stand({
		alive = true,
		Source = src,
		Lookup = lookup,
		Target = keptTarget,
		Count = 0,
		Error = "",
		Failed = false,
		ExecOut = false,
	})
	local og = stand({
		alive = true,
		Source = src,
		Lookup = lookup,
		Target = otherTarget,
		Count = 0,
		Error = "",
		Failed = false,
		ExecOut = false,
	})

	-- deferred runs
	local laterSpecs = {
		{
			id = "slow",
			name = "Slow",
			icon = "check",
			exec = true,
			summary = "",
			tags = "",
			ports = {
				{ "N", "N", "integer", 0 },
				{ "List", "List", "array", nil },
				{ "Out", "Out", "out_integer", -1 },
				{ "Error", "Error", "out_string", "" },
				{ "Busy", "Busy", "out_boolean", false },
			},
		},
	}
	local runs, stops = {}, 0
	local laterKit
	local function laterOptions()
		return {
			mod = "test_later",
			specs = laterSpecs,
			run = {
				slow = function(c)
					if c.N == -7 then
						return runs[1] -- a run another call made
					end
					local run = laterKit:later(c, function()
						stops += 1
					end)
					if c.N == 9 then
						run:finish({ Out = 9 })
					end
					table.insert(runs, run)
					return run
				end,
			},
		}
	end
	laterKit = raw(Kit.new(laterOptions()))
	local function slowGate()
		return stand({
			alive = true,
			N = 0,
			List = nil,
			Out = -1,
			Error = "",
			Failed = false,
			Busy = false,
			ExecOut = false,
		})
	end
	check("later outside a call", not pcall(laterKit.later, laterKit, {}))

	local g1, n1 = slowGate()
	laterKit:runGate(g1, "slow")
	check(
		"later: busy, no Exec Out yet",
		g1.Busy == true and n1.exec == 0 and laterKit:running() == 1 and runs[1]:active()
	)
	runs[1]:finish({ Out = 5 })
	check(
		"later: finish",
		g1.Out == 5
			and g1.Busy == false
			and g1.Failed == false
			and n1.exec == 1
			and laterKit:running() == 0
	)
	runs[1]:finish({ Out = 6 })
	check("later: second finish ignored", g1.Out == 5 and n1.exec == 1)
	local gOther = slowGate()
	gOther.N = -7
	laterKit:runGate(gOther, "slow")
	check(
		"later: a call that returns another call's run fails",
		gOther.Failed == true
			and gOther.Error == "A gate call returned a run made by another call"
			and laterKit:running() == 0,
		gOther.Error
	)

	local g2, n2 = slowGate()
	laterKit:runGate(g2, "slow")
	local a = runs[#runs]
	laterKit:runGate(g2, "slow")
	local b = runs[#runs]
	check(
		"later: replaced",
		stops == 1 and not a:active() and b:active() and laterKit:running() == 1
	)
	a:finish({ Out = 1 })
	check("later: replaced run does nothing", g2.Out == -1 and n2.exec == 0 and g2.Busy == true)
	b:finish({ Out = 2 })
	check("later: newer run finishes", g2.Out == 2 and n2.exec == 1 and g2.Busy == false)

	local g3, n3 = slowGate()
	laterKit:runGate(g3, "slow")
	runs[#runs]:fail({ message = "work failed" })
	check(
		"later: fail",
		g3.Error == "work failed"
			and g3.Failed == true
			and g3.Out == -1
			and g3.Busy == false
			and n3.exec == 1
	)

	local g4, n4 = slowGate()
	g4.N = 9
	laterKit:runGate(g4, "slow")
	check(
		"later: finished inside the call",
		g4.Out == 9 and n4.exec == 1 and n4.busy == 0 and laterKit:running() == 0
	)

	local g5, n5 = slowGate()
	laterKit:runGate(g5, "slow")
	local removed = runs[#runs]
	g5.alive = false
	local okRemoved = pcall(function()
		check("later: removed gate inactive", not removed:active())
		removed:finish({ Out = 3 })
	end)
	check(
		"later: removed gate",
		okRemoved and g5.Out == -1 and n5.exec == 0 and laterKit:running() == 0
	)

	local list = var("ArrayVar", {})
	local g6, n6 = slowGate()
	g6.List = list
	laterKit:runGate(g6, "slow")
	runs[#runs]:finish({ Out = 2 }, { { list, { "p", "q" } } })

	local g7, n7 = slowGate()
	laterKit:runGate(g7, "slow")
	local orphan = runs[#runs]
	local stopsBefore = stops

	T.spawn(function()
		-- the failed copy run, and the deferred write, land on the next tick
		local before = table.clone(src.value)
		copyKit:runGate(cg, "copy")
		task.wait()
		check(
			"read_: failed run",
			cg.Failed == true and cg.Error == "asked to fail" and cn.exec == 1
		)
		check("read_: array kept", same(src.value, before) and same(src.value, srcList))
		check("read_: map kept", same(lookup.value, lookupMap))
		check("read_: written var emptied", #target.value == 0)
		keepKit:runGate(kg, "copy")
		keepKit:runGate(og, "copy")
		task.wait()
		check(
			"keepVar: a kept variable stays",
			kg.Failed == true and kn.exec == 1 and same(keptTarget.value, { "kept" }),
			Test.show(keptTarget.value)
		)
		check("keepVar: others are emptied", og.Failed == true and #otherTarget.value == 0)
		cg.Fail = false
		copyKit:runGate(cg, "copy")
		task.wait()
		check(
			"read_: run works",
			cg.Failed == false and cg.Count == 5 and #target.value == 5 and cn.exec == 2
		)

		check(
			"later: writes",
			same(list.value, { "p", "q" }) and g6.Out == 2 and g6.Busy == false and n6.exec == 1
		)

		-- a runner made again for the mod (a script reload) fails the old runner's runs
		laterKit = raw(Kit.new(laterOptions()))
		check("reload: old run inactive", not orphan:active())
		laterKit:endOrphans()
		check("reload: onStop", stops == stopsBefore + 1)
		task.wait()
		check(
			"reload: failed",
			g7.Error == "The run was stopped by a script reload"
				and g7.Failed == true
				and g7.Busy == false
				and n7.exec == 1
		)
		orphan:finish({ Out = 4 })
		task.wait()
		check("reload: Exec Out once", n7.exec == 1 and g7.Out == -1)
		laterKit:runGate(g7, "slow")
		runs[#runs]:finish({ Out = 7 })
		check("reload: new runner runs", g7.Out == 7 and g7.Failed == false and n7.exec == 2)

		-- read-only views
		local inner = { 1, 2, 3 }
		local api = {
			limit = 10,
			list = inner,
			fn = function(x)
				return x * 2
			end,
		}
		local view = Freeze.freeze(api)
		check(
			"freeze reads",
			view.limit == 10 and view.fn(4) == 8 and view.list[2] == 2 and #view.list == 3
		)
		check("freeze refuses writes", not pcall(function()
			view.limit = 99
		end) and not pcall(function()
			view.list[1] = 0
		end) and not pcall(rawset, view, "limit", 1) and api.limit == 10 and inner[1] == 1)
		local keys = 0
		for k, v in view do
			keys += 1
		end
		local sum = 0
		for _, v in view.list do
			sum += v
		end
		check(
			"freeze iterates",
			keys == 3 and sum == 6 and Freeze.freeze(view) == view and view.list == view.list
		)
		api.limit = 11
		check("freeze shows the owner's changes", view.limit == 11 and Freeze.freeze(5) == 5)

		-- owners and restricted
		local function owned(id: number, fields)
			fields = fields or {}
			fields.alive = if fields.alive == nil then true else fields.alive
			fields.brick = { ownerId = id }
			return fields
		end
		check("owner of", Owner.of(owned(7)) == 7 and Owner.of({}) == Owner.NONE)
		Owner.forget()
		Owner.enforce = false
		Owner.lookup = function(id)
			return id ~= 9
		end
		check("restricted off without limits", Owner.restricted(owned(7)) == false)
		Owner.enforce = true
		Owner.forget()
		check(
			"restricted with limits",
			Owner.restricted(owned(7)) == true
				and Owner.restricted(owned(9)) == false
				and Owner.restricted(owned(0)) == false
		)
		check(
			"limit for",
			Owner.limitFor(owned(7), 10, 2) == 2
				and Owner.limitFor(owned(9), 10, 2) == 10
				and Helpers.limitFor == Owner.limitFor
		)
		check(
			"restricted and limitFor take an owner index",
			Owner.restricted(7) == true
				and Owner.restricted(9) == false
				and Owner.restricted(0) == false
				and Owner.limitFor(7, 10, 2) == 2
				and Owner.limitFor(9, 10, 2) == 10
				and Helpers.restricted(7) == true
		)
		local PUBLIC = { countPublic = true }
		local withLimits = Owner.restricted(0, PUBLIC) == true
			and Owner.restricted(owned(0), PUBLIC) == true
			and Owner.limitFor(0, 10, 2, PUBLIC) == 2
			and Owner.limitFor(owned(0), 10, 2, PUBLIC) == 2
			and Owner.limitFor(owned(0), 10, 2) == 10
			and Owner.restricted(9, PUBLIC) == false
			-- the deprecated names keep their old answers
			and Helpers.restrictedId(7) == true
			and Helpers.restrictedId(0) == false
			and Helpers.limitsEnforced() == true
		Owner.enforce = false
		local withoutLimits = Owner.restricted(0, PUBLIC) == false
			and Owner.limitFor(0, 10, 2, PUBLIC) == 10
			and Helpers.limitsEnforced() == false
		Owner.enforce = true
		Owner.forget()
		check(
			"countPublic counts PUBLIC as restricted while limits apply, and only then",
			withLimits and withoutLimits,
			{ withLimits, withoutLimits }
		)

		-- memory quotas (limits on; owner 7 restricted, 9 not)
		local MB = 1048576
		local q, q2 = Quota.forMod("test_quota"), Quota.forMod("test_quota2")
		local qa, qb, qc = owned(7), owned(7), owned(9)
		local ok1 = q:charge(qa, 30 * MB)
		local ok2, why2 = q:charge(qb, 3 * MB)
		check(
			"quota charge",
			ok1 and q:used(qa) == 30 * MB and select(2, Quota.owner(7)) == 30 * MB
		)
		check(
			"quota over",
			ok2 == false
				and type(why2) == "string"
				and string.find(why2, "32 MB", 1, true) ~= nil
				and q:used(qb) == 0
		)
		check(
			"quota unrestricted",
			q:charge(qc, 100 * MB) and Quota.owner(9) == 100 * MB and select(2, Quota.owner(9)) == 0
		)
		check("quota per mod", q2:charge(qb, 1 * MB) and q2:used(qa) == 0 and q:used(qb) == 0)
		q:release(qa, 10 * MB)
		check("quota release part", q:used(qa) == 20 * MB and q:charge(qb, 3 * MB))
		q:release(qa)
		check("quota release all", q:used(qa) == 0 and select(2, Quota.owner(7)) == 4 * MB)
		qb.alive = false
		qc.alive = false
		Quota.sweepAll()
		check("quota removed gate released", Quota.owner(7) == 0 and Quota.owner(9) == 0)
		Owner.enforce, Owner.lookup = nil, nil
		Owner.forget()

		-- the shared pool: own limits, the pool's limit, hungry shares first, release
		local pool = Share.newPool(function()
			return 0.004
		end)
		-- waits until the tick count moves on (task.wait alone may resume before it does)
		local function nextFrame()
			local f = Budget.frame()
			repeat
				task.wait()
			until Budget.frame() ~= f
		end
		-- a tick starts at its first gate call, and its tick task's work counts in it
		nextFrame()
		local f0 = Budget.frame()
		Budget.gateCall()
		local f1 = Budget.frame()
		Budget.gateCall()
		check("tick starts at the first gate call", f1 == f0 + 1 and Budget.frame() == f1)
		local sa = pool:get("test_a", { seconds = 0.003 })
		local sb = pool:get("test_b", { seconds = 0.003 })
		nextFrame()
		sa:spend(0.003, 7)
		local bLeft = sb:left()
		check("pool: the pool's limit", math.abs(bLeft - 0.001) < 1e-9)
		sb:spend(0.001, 9)
		check("pool: empty", sb:left() == 0)
		nextFrame()
		local aLeft = sa:left()
		check(
			"pool: hungry share reserved",
			sb:hungry() and math.abs(sb:left() - 0.003) < 1e-9 and math.abs(aLeft - 0.001) < 1e-9
		)
		sb:release()
		check("pool: release gives the rest", math.abs(sa:left() - 0.003) < 1e-9)
		sa:spend(0.003)
		check("pool: own limit", sa:left() == 0)
		check("pool: floor", pool:get("test_c", { seconds = 0.003, floor = 0.0005 }):left() > 0)
		sb:spend(0.001)
		local sc = pool:get("test_c")
		check("pool: no floor before waiting", sc:left() == 0)
		nextFrame()
		sa:spend(0.004)
		check("pool: floor when empty", sc:hungry() and math.abs(sc:left() - 0.0005) < 1e-9)
		nextFrame()
		local st = pool:stats()
		check(
			"pool: stats",
			st.mods.test_a.seconds >= 0.006 - 1e-9
				and st.owners[7] ~= nil
				and st.owners[9] ~= nil
				and #pool:report() >= 4
		)

		-- the runner on a pool: merged pulses, owners in turn, caps
		local order = {}
		local fairLimit = 0
		local fairPool = Share.newPool(function()
			return 1
		end)
		local fairSpecs = {
			{
				id = "mark",
				name = "Mark",
				icon = "check",
				exec = true,
				summary = "",
				tags = "",
				ports = { { "Tag", "Tag", "string", "" }, { "Error", "Error", "out_string", "" } },
			},
		}
		local fair = raw(Kit.new({
			mod = "test_fair",
			specs = fairSpecs,
			share = fairPool:get("test_fair"),
			tickSeconds = function()
				return fairLimit
			end,
			maxOwnerWaiting = 4,
			run = {
				mark = function(c)
					table.insert(order, c.Tag)
					return {}
				end,
			},
		}))
		raw(fair.ticker).ensure = function()
			return true
		end
		local function fairGate(id: number, tag: string)
			return stand(owned(id, { Tag = tag, Error = "", Failed = false, ExecOut = false }))
		end
		local m, mn = fairGate(3, "m")
		fair:request(m, fair.gates.mark)
		fair:request(m, fair.gates.mark)
		fair:request(m, fair.gates.mark)
		check("merge: one waits", fair:queued() == 1 and mn.exec == 0)
		fairLimit = 1
		fair:tick()
		check(
			"merge: runs once, Exec Out once",
			mn.exec == 1 and order[1] == "m" and fair:queued() == 0
		)
		fairLimit = 0
		table.clear(order)
		local ownerA = {}
		for i = 1, 4 do
			ownerA[i] = { fairGate(1, "a" .. i) }
			fair:request(ownerA[i][1], fair.gates.mark)
		end
		local over, overN = fairGate(1, "a5")
		fair:request(over, fair.gates.mark)
		local bGate, bN = fairGate(2, "b1")
		fair:request(bGate, fair.gates.mark)
		check(
			"cap: past the owner's cap fails",
			overN.exec == 1
				and over.Failed == true
				and string.find(over.Error, "This owner has too many", 1, true) ~= nil
		)
		check(
			"cap: other owners unaffected",
			fair:queuedBy(1) == 4 and fair:queuedBy(2) == 1 and bN.exec == 0
		)
		fairLimit = 1
		fair:tick()
		-- the refused a5 counts as owner 1's time, so owner 2 goes first
		check("owners take turns", table.concat(order, ",") == "b1,a1,a2,a3,a4" and bN.exec == 1)

		-- the per-owner cap on runs that finish later
		local laterRuns = {}
		local capKit
		capKit = Kit.new({
			mod = "test_later_cap",
			specs = laterSpecs,
			maxOwnerRunning = 2,
			run = {
				slow = function(c)
					local run = capKit:later(c)
					table.insert(laterRuns, run)
					return run
				end,
			},
		})
		local function capGate(id: number)
			return stand(owned(id, {
				N = 0,
				List = nil,
				Out = -1,
				Error = "",
				Failed = false,
				Busy = false,
				ExecOut = false,
			}))
		end
		local c1, c2, c3, c4 = capGate(5), capGate(5), capGate(5), capGate(6)
		capKit:runGate(c1, "slow")
		capKit:runGate(c2, "slow")
		capKit:runGate(c1, "slow")
		capKit:runGate(c3, "slow")
		capKit:runGate(c4, "slow")
		check(
			"later cap: a gate's own new run is allowed",
			capKit:running() == 3 and c1.Busy == true
		)
		check(
			"later cap: past it fails",
			c3.Failed == true
				and string.find(c3.Error, "working at once", 1, true) ~= nil
				and c4.Busy == true
		)
		laterRuns[#laterRuns]:finish({ Out = 1 })
		laterRuns[2]:finish({ Out = 1 })
		capKit:runGate(c3, "slow")
		check("later cap: room again after a run ends", c3.Busy == true and capKit:running() == 2)

		-- the runs of removed gates stop counting at the cap, with their onStop
		local stops = 0
		local goneKit
		goneKit = Kit.new({
			mod = "test_later_gone",
			specs = laterSpecs,
			maxOwnerRunning = 1,
			run = {
				slow = function(c)
					return goneKit:later(c, function()
						stops += 1
					end)
				end,
			},
		})
		local d1, d2 = capGate(9), capGate(9)
		goneKit:runGate(d1, "slow")
		d1.alive = false
		goneKit:runGate(d2, "slow")
		check(
			"later cap: a removed gate's run makes room",
			d2.Busy == true and d2.Failed ~= true and stops == 1 and goneKit:running() == 1,
			{ d2.Error, stops, goneKit:running() }
		)

		-- dropGone looks at a bounded number of runs a call, goes on where it stopped, and
		-- bills its time to the share outside a gate's call
		local spent = 0
		local manyKit
		manyKit = raw(Kit.new({
			mod = "test_later_many",
			specs = laterSpecs,
			maxOwnerRunning = 100000,
			share = {
				mod = "test_later_many",
				pool = {
					get = function()
						return {
							spend = function(_, seconds, owner)
								if owner == nil then
									spent += 1
								end
							end,
							left = function()
								return math.huge
							end,
							release = function() end,
						}
					end,
				},
			},
			run = {
				slow = function(c)
					return manyKit:later(c)
				end,
			},
		}))
		local manyGates = {}
		for i = 1, 600 do
			local g = capGate(10)
			manyKit:runGate(g, "slow")
			if i % 2 == 0 then
				g.alive = false
			end
			table.insert(manyGates, g)
		end
		local startedMany = manyKit:running()
		spent = 0
		local ranOnce = manyKit:dropGone()
		local afterOne = manyKit:running()
		local billedOnce = spent
		local calls = 1
		while manyKit:running() > 300 and calls < 20 do
			manyKit.droppedAt = nil
			manyKit:dropGone()
			calls += 1
		end
		check(
			"dropGone looks at a bounded number of runs a call",
			startedMany == 600 and ranOnce and afterOne >= 600 - 256 and afterOne < 600,
			{ startedMany, afterOne }
		)
		check(
			"and the next calls drop the rest",
			manyKit:running() == 300 and calls <= 5,
			{ manyKit:running(), calls }
		)
		check("and its time is billed to the share", billedOnce == 1, billedOnce)

		-- a cap given as a function of the owner
		local askedFor = {}
		local fnKit
		fnKit = Kit.new({
			mod = "test_later_cap_fn",
			specs = laterSpecs,
			maxOwnerRunning = function(owner)
				table.insert(askedFor, owner)
				return if owner == 7 then 0 else 1
			end,
			run = {
				slow = function(c)
					return fnKit:later(c)
				end,
			},
		})
		local f1, f2 = capGate(7), capGate(8)
		fnKit:runGate(f1, "slow")
		fnKit:runGate(f2, "slow")
		check(
			"later cap: a function of the owner",
			f1.Failed == true
				and string.find(f1.Error, "working at once", 1, true) ~= nil
				and f2.Busy == true
				and askedFor[1] == 7
				and askedFor[2] == 8,
			Test.show(askedFor)
		)

		-- a share's and the pool's overruns carry over to the next ticks (a pool on a tick
		-- count of its own)
		local tickNo = 0
		local carry = Share.newPool(function()
			return 0.006
		end, function()
			return tickNo
		end)
		local sj = carry:get("test_carry", { seconds = 0.004 })
		tickNo = 1
		sj:spend(0.007)
		tickNo = 2
		check("carry: an overrun counts on the next tick", math.abs(sj:left() - 0.001) < 1e-9)
		tickNo = 3
		check("carry: paid off", math.abs(sj:left() - 0.004) < 1e-9)
		local used7, ticks7 = 0, 400
		for k = 1, ticks7 do
			tickNo = 3 + k
			if sj:left() > 0 then
				sj:spend(0.007)
				used7 += 0.007
			end
		end
		-- at most the limit per tick, plus the one call still being paid off
		check(
			"carry: a 7 ms call averages at most the 4 ms limit",
			used7 <= 0.004 * ticks7 + 0.007 + 1e-9 and used7 / ticks7 >= 0.0035
		)
		local pc = Share.newPool(function()
			return 0.004
		end, function()
			return tickNo
		end)
		local free = pc:get("test_free")
		local lim = pc:get("test_lim", { seconds = 0.004 })
		tickNo = 1000
		free:spend(0.020)
		tickNo = 1001
		check("carry: the pool's overrun counts on the next tick", lim:left() == 0)
		tickNo = 1002
		check("carry: floor from an empty pool", math.abs(lim:left() - 0.0005) < 1e-9)
		lim:spend(0.009)
		tickNo = 1003
		local l3 = lim:left()
		tickNo = 1004
		check(
			"carry: no floor while a floor or more is carried",
			l3 == 0 and lim:hungry() and lim:left() == 0
		)
		tickNo = 1005
		check("carry: floor again once paid off", math.abs(lim:left() - 0.0005) < 1e-9)

		-- the cap on waiting gates counts exec gates only; pure gates have one per owner
		local capSpecs = {
			fairSpecs[1],
			{
				id = "echo",
				name = "Echo",
				icon = "check",
				exec = false,
				summary = "",
				tags = "",
				ports = {
					{ "S", "S", "string", "" },
					{ "Out", "Out", "out_string", "" },
					{ "Error", "Error", "out_string", "" },
				},
			},
		}
		local capLimit = 0
		local capsKit = raw(Kit.new({
			mod = "test_caps",
			specs = capSpecs,
			share = Share.newPool(function()
				return 1
			end):get("test_caps"),
			tickSeconds = function()
				return capLimit
			end,
			maxWaiting = 2,
			maxOwnerPureWaiting = 5,
			run = {
				mark = function()
					return {}
				end,
				echo = function(c)
					return { Out = c.S }
				end,
			},
		}))
		raw(capsKit.ticker).ensure = function()
			return true
		end
		raw(capsKit.ticker).isStale = function()
			return false
		end
		local function echoGate(id: number, text: string)
			return stand(owned(id, { S = text, Out = "", Error = "" }))
		end
		local echoes = {}
		for i = 1, 6 do
			echoes[i] = { echoGate(1, "e" .. i) }
			capsKit:request(echoes[i][1], capsKit.gates.echo)
		end
		local x1, x2, x3 = fairGate(2, "x1"), fairGate(2, "x2"), fairGate(3, "x3")
		capsKit:request(x1, capsKit.gates.mark)
		capsKit:request(x2, capsKit.gates.mark)
		capsKit:request(x3, capsKit.gates.mark)
		check(
			"caps: pure gates don't fill the exec cap",
			capsKit:queuedBy(2) == 2 and x1.Failed == false and x2.Failed == false
		)
		check(
			"caps: exec cap",
			x3.Failed == true and string.find(x3.Error, "Too many", 1, true) ~= nil
		)
		check(
			"caps: pure cap per owner",
			capsKit:queuedBy(1) == 5
				and string.find(echoes[6][1].Error, "This owner has too many", 1, true) ~= nil
		)
		local other = echoGate(4, "o")
		capsKit:request(other, capsKit.gates.echo)
		check("caps: other owners' pure gates wait", capsKit:queuedBy(4) == 1)
		capLimit = 1
		capsKit:tick()
		echoes[6][1].S = "e6b"
		capsKit:request(echoes[6][1], capsKit.gates.echo)
		check(
			"caps: all ran, the refused one again on a change",
			echoes[5][1].Out == "e5"
				and other.Out == "o"
				and echoes[6][1].Out == "e6b"
				and capsKit:queued() == 0
		)

		-- an error that a waiting gate's writes raise ends only that gate's run
		local stuckLimit = 0
		local stuck = raw(Kit.new({
			mod = "test_stuck",
			specs = fairSpecs,
			share = Share.newPool(function()
				return 1
			end):get("test_stuck"),
			tickSeconds = function()
				return stuckLimit
			end,
			run = {
				mark = function(c)
					if c.Tag == "removed" then
						c.alive = false
					end
					return {}
				end,
			},
		}))
		raw(stuck.ticker).ensure = function()
			return true
		end
		raw(stuck.ticker).isStale = function()
			return false
		end
		local broken = setmetatable({ alive = true, brick = { ownerId = 1 }, Tag = "broken" }, {
			__newindex = function()
				error("this gate can't be written")
			end,
		})
		local gone, goneN = fairGate(1, "removed")
		local last, lastN = fairGate(1, "last")
		for _, c in { broken, gone, last } do
			stuck:request(c, stuck.gates.mark)
		end
		stuckLimit = 1
		local stuckLog = {}
		local logBefore = Kit.log
		Kit.log = function(line)
			table.insert(stuckLog, line)
		end
		local okStuck = pcall(stuck.tick, stuck)
		Kit.log = logBefore
		check(
			"a gate that raises doesn't stop the ones after it",
			okStuck and lastN.exec == 1 and stuck:queued() == 0 and #stuckLog == 1,
			stuckLog[1]
		)
		check("a gate removed by its own run isn't written", goneN.exec == 0)

		-- waiting owners take turns by the time their gates used: a quick owner's gates go
		-- before a slow owner's second
		local turnLimit = 0
		local turnOrder = {}
		local turns = raw(Kit.new({
			mod = "test_turns",
			specs = fairSpecs,
			share = Share.newPool(function()
				return 1
			end):get("test_turns"),
			tickSeconds = function()
				return turnLimit
			end,
			run = {
				mark = function(c)
					table.insert(turnOrder, c.Tag)
					if string.sub(c.Tag, 1, 1) == "s" then
						local t = os.clock()
						repeat
						until os.clock() - t >= 0.002
					end
					return {}
				end,
			},
		}))
		raw(turns.ticker).ensure = function()
			return true
		end
		for i = 1, 4 do
			turns:request(fairGate(11, "s" .. i), turns.gates.mark)
		end
		for i = 1, 4 do
			turns:request(fairGate(12, "q" .. i), turns.gates.mark)
		end
		turnLimit = 1
		turns:tick()
		check("turns by time", table.concat(turnOrder, ",") == "s1,q1,q2,q3,q4,s2,s3,s4")
		turnLimit = 0
		turns:request(fairGate(12, "q5"), turns.gates.mark)
		turnLimit = 1
		local slowLate = fairGate(11, "s5")
		turns:request(slowLate, turns.gates.mark)
		local newcomer = fairGate(13, "n1")
		turns:request(newcomer, turns.gates.mark)
		check(
			"turns: an owner that used more waits behind one that used less",
			turns:queuedBy(11) == 1 and turns:queuedBy(13) == 0 and turnOrder[#turnOrder] == "n1"
		)
		turns:tick()
		check(
			"turns: then it runs",
			table.concat(turnOrder, ",", 9) == "n1,q5,s5" and turns:queued() == 0
		)

		-- the runner's own writes are billed with the call
		local billPool = raw(Share.newPool(function()
			return 1
		end))
		local function wait2ms()
			local t = os.clock()
			repeat
			until os.clock() - t >= 0.002
		end
		local billSpecs = {
			{
				id = "fill",
				name = "Fill",
				icon = "check",
				exec = true,
				summary = "",
				tags = "",
				ports = {
					{ "List", "List", "array", nil },
					{ "Out", "Out", "out_integer", 0 },
					{ "Error", "Error", "out_string", "" },
				},
			},
		}
		local billKit
		billKit = Kit.new({
			mod = "test_bill",
			specs = billSpecs,
			share = billPool:get("test_bill"),
			run = {
				fill = function(c)
					local list = billKit:var(c, "List")
					return { Out = 1 }, if list then { { list, { 1, 2, 3 } } } else nil
				end,
			},
		})
		local slowFields =
			{ alive = true, List = nil, Out = 0, Error = "", Failed = false, ExecOut = false }
		local slowOut = setmetatable({}, {
			__index = slowFields,
			__newindex = function(_, k, v)
				if k == "Out" then
					wait2ms()
				end
				slowFields[k] = v
			end,
		})
		billPool:stats()
		local before = billPool.current.total
		billKit:runGate(slowOut, "fill")
		check(
			"bill: output writes",
			slowFields.Out == 1 and billPool.current.total - before >= 0.002
		)
		local held = {}
		local slowList = setmetatable({ type = { name = "ArrayVar" } }, {
			__index = held,
			__newindex = function(_, k, v)
				if k == "value" then
					wait2ms()
				end
				held[k] = v
			end,
		})
		local plainFields =
			{ alive = true, List = slowList, Out = 0, Error = "", Failed = false, ExecOut = false }
		billKit:runGate(plainFields, "fill")
		task.wait()
		nextFrame()
		nextFrame()
		local billed = billPool:stats().mods.test_bill.seconds
		check(
			"bill: deferred Var writes",
			held.value and #held.value == 3 and plainFields.Out == 1 and billed >= 0.004
		)

		-- fieldText against the byte-by-byte reading it replaced, on crafted and random text
		local function slowFieldText(text: string): string
			if
				#text <= 32768
				and not string.find(text, "%z")
				and utf8.len(text)
				and not string.find(text, "\237[\160-\191]")
			then
				return text
			end
			local out, size = {}, 0
			local i, n = 1, #text
			while i <= n do
				local piece
				local c = string.byte(text, i)
				local len = if c < 0x80
					then 1
					elseif c >= 0xC2 and c <= 0xDF then 2
					elseif c >= 0xE0 and c <= 0xEF then 3
					elseif c >= 0xF0 and c <= 0xF4 then 4
					else 0
				local cp = if len == 2
					then c - 0xC0
					elseif len == 3 then c - 0xE0
					elseif len == 4 then c - 0xF0
					else c
				local good = len > 0
				for j = 1, len - 1 do
					local b = string.byte(text, i + j)
					if not b or b < 0x80 or b > 0xBF then
						good, len = false, j
						break
					end
					cp = cp * 64 + (b - 0x80)
				end
				if
					good
					and len > 1
					and (
						cp < (if len == 2 then 0x80 elseif len == 3 then 0x800 else 0x10000)
						or (cp >= 0xD800 and cp <= 0xDFFF)
						or cp > 0x10FFFF
					)
				then
					good = false
				end
				if not good or c == 0 then
					piece = "\239\191\189"
					len = math.max(len, 1)
				else
					piece = string.sub(text, i, i + len - 1)
				end
				if size + #piece > 32768 then
					break
				end
				size += #piece
				out[#out + 1] = piece
				i += len
			end
			return table.concat(out)
		end
		local crafted = {
			"\255" .. string.rep("a", 40000),
			string.rep("\255", 11000),
			"\255" .. string.rep("é", 20000),
			"\255" .. string.rep("😀", 9000),
			"\240\159\152x",
			"\193\191",
			"\244\144\128\128",
			"\0😀\0",
			string.rep("a", 32766) .. "\0" .. "é",
			string.rep("a", 32767) .. "é",
			"é\128\128é",
			"\237\160\128\237\191\191\237\159\191",
			"\224\128\128\226\130",
		}
		local rand = Test.random(12345, 1)
		local parts = {
			"a",
			"bc",
			"é",
			"😀",
			"\226\130\172",
			"\0",
			"\255",
			"\128",
			"\192\128",
			"\237\160\128",
			"\240\159",
			"\244\144\128\128",
			"\224\128\128",
			" ",
		}
		for k = 1, 60 do
			local bits = {}
			local count = if k % 10 == 0 then 12000 else rand(300)
			for _ = 1, count do
				table.insert(bits, parts[rand(#parts)])
			end
			table.insert(crafted, table.concat(bits))
		end
		local differ = 0
		for _, text in crafted do
			if Kit.fieldText(text) ~= slowFieldText(text) then
				differ += 1
			end
		end
		check("field text matches the byte-by-byte reading", differ == 0)

		-- a start refused in a handler was tried again on a later tick
		check("ticker: deferred start tried", tries == 2 and starts == 2)

		-- one very long call is carried for a few ticks only; the stats keep its real time
		local hitchTick = 0
		local hitchPool = Share.newPool(function()
			return 0.006
		end, function()
			return hitchTick
		end)
		local hs = hitchPool:get("test_hitch", { seconds = 0.004 })
		hitchTick = 1
		hs:spend(0.5)
		local stalled = 0
		repeat
			hitchTick += 1
			stalled += 1
		until hs:left() > 0 or stalled > 200
		check("hitch: a 500 ms call stalls the share a few ticks", stalled <= 5)
		local hitchFree = hitchPool:get("test_hitch_free")
		hitchFree:spend(0.5)
		local poolStalled = 0
		local other = hitchPool:get("test_hitch_other", { seconds = 0.004 })
		repeat
			hitchTick += 1
			poolStalled += 1
		until other:left() > 0.001 or poolStalled > 200
		check(
			"hitch: and the pool a few ticks",
			poolStalled <= 6 and hitchPool:stats().mods.test_hitch.seconds >= 0.5
		)

		-- measure without an owner, and when the work raises
		local mPool = raw(Share.newPool(function()
			return 1
		end))
		local ms = mPool:get("test_measure")
		local a1, a2 = ms:measure(function(x, y)
			wait2ms()
			return x + y, "z"
		end, 2, 3)
		local okM, errM = pcall(ms.measure, ms, 7, function()
			wait2ms()
			error("work failed", 0)
		end)
		check(
			"measure: no owner, and billed when it raises",
			a1 == 5
				and a2 == "z"
				and not okM
				and errM == "work failed"
				and mPool.current.total >= 0.004
				and (mPool.current.owners[7] or 0) >= 0.002
		)

		-- deferred work billed in slices, and waiting for time
		local slicePool = raw(Share.newPool(function()
			return 1
		end))
		local sliceRuns = {}
		local sliceKit
		sliceKit = Kit.new({
			mod = "test_slice",
			specs = laterSpecs,
			share = slicePool:get("test_slice"),
			run = {
				slow = function(c)
					local run = sliceKit:later(c)
					table.insert(sliceRuns, run)
					return run
				end,
			},
		})
		local sg, sn = capGate(21)
		sliceKit:runGate(sg, "slow")
		local sr = sliceRuns[1]
		local sliceBefore = slicePool.current.owners[21] or 0
		local sliced = sr:wait() and sr:slice(function(n)
			wait2ms()
			return n * 2
		end, 4)
		check(
			"later: slice bills the owner",
			sliced == 8 and (slicePool.current.owners[21] or 0) - sliceBefore >= 0.002
		)
		sliceKit:runGate(sg, "slow")
		check("later: wait on a replaced run", sr:wait() == false and sliceRuns[2]:wait() == true)
		sliceRuns[2]:finish({ Out = 3 })
		check("later: sliced run finishes", sg.Out == 3 and sn.exec == 1)

		-- a pure gate refused for the cap runs again when its input goes back to its last value
		local refLimit = 1
		local refKit = raw(Kit.new({
			mod = "test_refuse",
			specs = capSpecs,
			share = Share.newPool(function()
				return 1
			end):get("test_refuse"),
			tickSeconds = function()
				return refLimit
			end,
			maxOwnerPureWaiting = 0,
			run = {
				mark = function()
					return {}
				end,
				echo = function(c)
					return { Out = c.S }
				end,
			},
		}))
		raw(refKit.ticker).ensure = function()
			return true
		end
		local rg = echoGate(30, "a")
		refKit:request(rg, refKit.gates.echo)
		refLimit = 0
		rg.S = "b"
		refKit:request(rg, refKit.gates.echo)
		local refusedText = rg.Error
		refLimit = 1
		nextFrame()
		rg.S = "a"
		refKit:request(rg, refKit.gates.echo)
		check(
			"refused pure gate runs on its old input",
			string.find(refusedText, "too many", 1, true) ~= nil
				and rg.Out == "a"
				and rg.Error == ""
		)

		-- handles survive the game's freezing of what a mod exports
		local function deepFreeze(t, seen)
			seen = seen or {}
			if type(t) ~= "table" or seen[t] then
				return
			end
			seen[t] = true
			for _, v in next, t do
				deepFreeze(v, seen)
			end
			if not table.isfrozen(t) then
				table.freeze(t)
			end
		end
		local fzPool = Share.newPool(function()
			return 1
		end)
		local fzShare = fzPool:get("test_freeze")
		local fzKit = Kit.new({
			mod = "test_freeze",
			specs = specs,
			share = fzShare,
			tickSeconds = 1,
			run = {
				half = function()
					return { Out = 1 }
				end,
				upper = function()
					return {}
				end,
			},
		})
		local fzCounter = Budget.perTick(5)
		local fzMap = Components.map()
		deepFreeze({
			share = fzShare,
			pool = fzPool,
			kit = fzKit,
			counter = fzCounter,
			map = fzMap,
			ticker = raw(fzKit).ticker,
		})
		local fzGate =
			{ alive = true, N = 2, Out = -1, Error = "", Failed = false, ExecOut = false }
		local okFz = pcall(function()
			fzShare:spend(0.001)
			fzKit:runGate(fzGate, "half")
			fzCounter:take("k")
			fzMap:set(fzGate, 1)
			raw(fzKit).ticker:stop()
		end)
		-- a handle shows only the public names, and refuses writes
		local sealPool = Share.newPool(function()
			return 1
		end)
		local sealShare = sealPool:get("test_seal")
		local sealKit = Kit.new({
			mod = "test_seal",
			name = "Seal Test",
			specs = specs,
			share = sealShare,
			tickSeconds = 1,
			run = {
				half = function()
					return { Out = 1 }
				end,
				upper = function()
					return {}
				end,
			},
		})
		local sealTicker = Ticker.new(function() end)
		local sealCounter = Budget.perTick(1)
		local sealMap = Components.map()
		local sealQuota = Quota.forMod("test_seal")
		local function refuses(h, k): boolean
			return not pcall(function()
				h[k] = 1
			end)
		end
		check(
			"handles show only their public names",
			sealKit.gates == nil
				and sealKit.request == nil
				and sealKit.maxWaiting == nil
				and sealKit.set == nil
				and sealKit.log == nil
				and type(sealKit.start) == "function"
				and type(sealKit.queued) == "function"
				and sealKit.share ~= nil
				and sealShare.pool == nil
				and sealShare.spent == nil
				and type(sealShare.left) == "function"
				and sealPool.current == nil
				and type(sealPool.stats) == "function"
				and sealTicker.last == nil
				and sealTicker.fn == nil
				and type(sealTicker.ensure) == "function"
				and sealCounter.frames == nil
				and type(sealCounter.take) == "function"
				and sealMap.entries == nil
				and type(sealMap.get) == "function"
				and sealQuota.mod == nil
				and type(sealQuota.charge) == "function"
		)
		local okWrite, eWrite = pcall(function()
			sealKit.maxWaiting = 0
		end)
		check(
			"handles refuse writes",
			not okWrite
				and string.find(tostring(eWrite), "maxWaiting is read-only", 1, true) ~= nil
				and refuses(sealKit, "start")
				and refuses(sealShare, "mod")
				and refuses(sealPool, "byName")
				and refuses(sealTicker, "last")
				and refuses(sealCounter, "limit")
				and refuses(sealMap, "entries")
				and refuses(sealQuota, "mod"),
			tostring(eWrite)
		)
		local sealKeys = 0
		for _ in sealKit do
			sealKeys += 1
		end
		check("a handle iterates only when its object does", sealKeys == 0)
		local sealRaw = raw(sealKit)
		local ownerMany = "This owner has too many Seal Test gates"
		check(
			"the runner's name goes in its default messages",
			sealRaw.busyMessage == "Too many Seal Test gates are waiting for time this tick"
				and sealRaw.ownerBusyMessage == ownerMany .. " waiting for time"
				and sealRaw.ownerRunningMessage == ownerMany .. " working at once",
			sealRaw.busyMessage
		)

		check(
			"handles survive freezing",
			okFz
				and fzGate.Out == 1
				and fzShare:left() > 0
				and table.isfrozen(fzShare)
				and fzMap:get(fzGate) == 1
				and Share.get("test_freeze_server") == Share.get("test_freeze_server")
		)

		-- an output without a default keeps its value after a failed run
		local refSpecs = {
			{
				id = "pick",
				name = "Pick",
				icon = "check",
				exec = true,
				summary = "",
				tags = "",
				ports = {
					{ "Ref", "Ref", "out_component", nil },
					{ "Out", "Out", "out_integer", 0 },
					{ "Error", "Error", "out_string", "" },
				},
			},
		}
		local refRun = Kit.new({
			mod = "test_nil_default",
			specs = refSpecs,
			run = {
				pick = function()
					return false, "no"
				end,
			},
		})
		local held0 = { alive = true }
		local pickGate =
			{ alive = true, Ref = held0, Out = 5, Error = "", Failed = false, ExecOut = false }
		refRun:runGate(pickGate, "pick")
		check(
			"no default: kept on failure",
			pickGate.Ref == held0 and pickGate.Out == 0 and pickGate.Failed == true
		)

		-- two runners of one mod with different gates keep each other's deferred runs
		local twoRuns = {}
		local twoA, twoB
		local function twoOptions(id: string, getKit)
			local sp = table.clone(laterSpecs[1])
			sp.id = id
			return {
				mod = "test_two",
				specs = { sp },
				run = {
					[id] = function(c)
						local run = getKit():later(c)
						table.insert(twoRuns, run)
						return run
					end,
				},
			}
		end
		twoA = Kit.new(twoOptions("first", function()
			return twoA
		end))
		local tg, tn = slowGate()
		twoA:runGate(tg, "first")
		twoB = raw(Kit.new(twoOptions("second", function()
			return twoB
		end)))
		twoB:endOrphans()
		local stillActive = twoRuns[1]:active()
		twoRuns[1]:finish({ Out = 4 })
		check("two runners of one mod", stillActive and tg.Out == 4 and tn.exec == 1)

		-- a gate call set off inside the tick task waits its turn in the same tick
		local reOrder = {}
		local reLimit = 0
		local reKit
		reKit = raw(Kit.new({
			mod = "test_reenter",
			specs = fairSpecs,
			share = Share.newPool(function()
				return 1
			end):get("test_reenter"),
			tickSeconds = function()
				return reLimit
			end,
			run = {
				mark = function(c)
					table.insert(reOrder, c.Tag)
					return {}
				end,
			},
		}))
		raw(reKit.ticker).ensure = function()
			return true
		end
		local downstream = fairGate(41, "down")
		local frameIn
		local upstream = setmetatable({}, {
			__index = owned(40, { Tag = "up", Error = "", Failed = false, ExecOut = false }),
			__newindex = function(t, k, v)
				getmetatable(t).__index[k] = v
				if k == "ExecOut" then
					-- the game may call a wired gate's handler from this write
					Budget.gateCall()
					frameIn = Budget.count()
					reKit:request(downstream, reKit.gates.mark)
				end
			end,
		})
		reKit:request(upstream, reKit.gates.mark)
		local frameBefore = Budget.frame()
		reLimit = 1
		reKit:tick()
		check(
			"reentrant gate call: same tick, then its turn",
			frameIn == frameBefore
				and table.concat(reOrder, ",") == "up,down"
				and reKit:queued() == 0
		)

		-- PUBLIC has a quota of its own while limits apply
		Owner.enforce = true
		Owner.forget()
		local pq = Quota.forMod("test_public")
		local pa, pb = owned(0), owned(0)
		local okPa = pq:charge(pa, 30 * MB)
		local okPb, whyPb = pq:charge(pb, 3 * MB)
		check(
			"quota: PUBLIC capped",
			okPa and okPb == false and string.find(whyPb, "PUBLIC", 1, true) ~= nil
		)
		-- a charge that doesn't fit sweeps every removed gate first
		pa.alive = false
		check("quota: sweep on failure", pq:charge(pb, 3 * MB) and pq:used(pb) == 3 * MB)
		pq:release(pb)
		Owner.enforce = nil
		Owner.forget()

		-- counters take nil as a key
		local counter = Budget.perTick(1)
		local n1, f1 = counter:take(nil)
		local n2, f2 = counter:take(nil)
		check("perTick nil key", n1 and not f1 and not n2 and f2)

		-- one owner read per budgeted gate call; Failed written only when it changes
		local reads = 0
		local readKit = raw(Kit.new({
			mod = "test_reads",
			specs = fairSpecs,
			share = Share.newPool(function()
				return 1
			end):get("test_reads"),
			tickSeconds = 1,
			run = {
				mark = function()
					return {}
				end,
			},
		}))
		raw(readKit.ticker).ensure = function()
			return true
		end
		local readFields = { Tag = "r", Error = "", Failed = false, ExecOut = false, alive = true }
		readFields.brick = setmetatable({}, {
			__index = function(_, k)
				if k == "ownerId" then
					reads += 1
					return 50
				end
				return nil
			end,
		})
		local rc, rn = stand(readFields)
		readKit:request(rc, readKit.gates.mark)
		readKit:request(rc, readKit.gates.mark)
		check(
			"one owner read per call, Failed unchanged",
			reads == 2 and rn.exec == 2 and rn.failed == 0
		)

		-- Var writes that aren't a list fail the run
		local badKit = Kit.new({
			mod = "test_bad_writes",
			specs = specs,
			run = {
				half = function()
					return { Out = 1 }, "not a list"
				end,
				upper = function()
					return {}
				end,
			},
		})
		local bw = { alive = true, N = 2, Out = -1, Error = "", Failed = false, ExecOut = false }
		badKit:runGate(bw, "half")
		check(
			"bad writes fail",
			bw.Failed == true
				and string.find(bw.Error, "Var writes", 1, true) ~= nil
				and bw.ExecOut == true
		)
		check(
			"stop without start",
			pcall(function()
				badKit:stop()
			end)
		)

		-- many waiting owners: the heap picks each in about log time, and the tick task's own
		-- work is billed
		local manyPool = raw(Share.newPool(function()
			return 1000
		end))
		local manyLimit = 0
		local manyKit = raw(Kit.new({
			mod = "test_many",
			specs = fairSpecs,
			share = manyPool:get("test_many"),
			tickSeconds = function()
				return manyLimit
			end,
			maxWaiting = 100000,
			run = {
				mark = function()
					return {}
				end,
			},
		}))
		raw(manyKit.ticker).ensure = function()
			return true
		end
		for i = 1, 5000 do
			manyKit:request(
				owned(1000 + i, { Tag = "m", Error = "", Failed = false, ExecOut = false }),
				manyKit.gates.mark
			)
		end
		manyLimit = 1000
		manyPool:stats()
		local tm = os.clock()
		manyKit:tick()
		local tickTime = os.clock() - tm
		local ownersSum = 0
		for _, v in manyPool.current.owners do
			ownersSum += v
		end
		check(
			"many owners: quick, and the task's work billed",
			manyKit:queued() == 0 and tickTime < 0.5 and manyPool.current.total > ownersSum
		)
	end)
end
