--!nonstrict
-- Checks for T.skip and the skipped counts, Helpers.addTests' all = false, and the chat
-- copy of a summary with its failures colored.
local Test = require("../test")
local TestRunner = require("../test_runner")

return function(T)
	local check = T.check

	-- a run's skips: their lines, and the counts they leave alone
	do
		local run, control = Test.new()
		run.describe("d", function()
			run.skip("s", "needs world x")
		end)
		run.skip("bare")
		run.check("ok", true)
		local p, f = control.counts()
		local skips = control.skips()
		check(
			"skip: counts neither a pass nor a failure",
			p == 1
				and f == 0
				and #skips == 2
				and skips[1] == "d > s: needs world x"
				and skips[2] == "bare",
			table.concat(skips, " | ")
		)
		local said = nil
		control.report(function(text)
			said = text
		end)
		check(
			"skip: the report",
			said == "1 passed, 0 failed, 2 skipped\nskipped d > s: needs world x\nskipped bare",
			said
		)
	end

	local suites = {
		test_skips_s = function(R)
			R.it("a", function() end)
			R.describe("d", function()
				R.skip("s", "why")
			end)
		end,
		test_skips_f = function(R)
			R.it("fails", function()
				R.expect(1).toBe(2)
			end)
		end,
	}
	for id, fn in suites do
		TestRunner.add(id, function()
			return fn
		end)
	end
	TestRunner.add("test_skips_hidden", function()
		return suites.test_skips_s
	end, { all = false })

	-- the summary of a run with a skip, and its chat copy
	do
		local text = TestRunner.test("test_skips_s", { sync = true })
		local l = string.split(text, "\n")
		check(
			"skip: the summary",
			string.match(l[1], "^test_skips_s: 1 passed, 0 failed, 1 skipped in %d+ ms$") ~= nil
				and l[2] == "skipped d > s: why",
			text
		)
		local r = TestRunner.last("test_skips_s")
		local c = r and string.split(r.chat, "\n") or {}
		check(
			"chat: a passing run's summary line in light green, the rest plain",
			r ~= nil and c[1] == `<color="afa">{l[1]}</>` and c[2] == l[2],
			r and r.chat
		)
	end

	-- a failing run's chat copy: the summary line and the failure in light red
	do
		TestRunner.test("test_skips_f", { sync = true })
		local r = TestRunner.last("test_skips_f")
		local c = r and string.split(r.chat, "\n") or {}
		local t = r and string.split(r.text, "\n") or {}
		check(
			"chat: failures in light red",
			r ~= nil
				and c[1] == `<color="faa">{t[1]}</>`
				and c[2] == `<color="faa">{t[2]}</>`
				and not string.find(r.text, "<color", 1, true),
			r and r.chat
		)
	end

	-- the total of a testAll with a skip, and all = false
	do
		local text = TestRunner.runAll({ "test_skips_s" }, { sync = true }, { task = nil })
		local l = string.split(text, "\n")
		check(
			"skip: the testAll total",
			string.match(l[#l], "^total: 1 passed, 0 failed, 1 skipped in 1 mods, %d+ ms$") ~= nil,
			text
		)
		local ids = table.concat(TestRunner.allIds(), ",")
		local named = table.concat(TestRunner.allIds({ "test_skips_hidden" }), ",")
		check(
			"all = false: left out of testAll, unless extra names it",
			not string.find("," .. ids .. ",", ",test_skips_hidden,", 1, true)
				and string.find("," .. ids .. ",", ",test_skips_s,", 1, true) ~= nil
				and string.find("," .. named .. ",", ",test_skips_hidden,", 1, true) ~= nil,
			ids
		)
		local ok, err = pcall(TestRunner.add, "test_skips_bad", function() end, { all = 1 })
		check(
			"all = false: anything but a boolean is refused",
			not ok and string.find(tostring(err), "all must be true or false", 1, true) ~= nil,
			err
		)
	end

	for id in suites do
		TestRunner.remove(id)
	end
	TestRunner.remove("test_skips_hidden")
end
