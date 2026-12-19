--!nonstrict
-- Checks for Helpers.testAll (TestRunner.runAll on a guard of its own): totals over ticks and
-- in one call, mods that still wait, a second run while one is going, mods with no tests
-- or a run already going, a testAll inside a mod's tests, a load that fails, and tests that
-- wait outside run.spawn. Helpers.test("lib_helpers") runs them in a task of the run.
local TestRunner = require("../test_runner")

return function(T)
	local check = T.check

	T.spawn(function()
		task.wait()
		local function waitUntil(done: () -> boolean)
			for _ = 1, 600 do
				if done() then
					return
				end
				task.wait()
			end
		end
		local function hasTotal(said: { string }): () -> boolean
			return function()
				for _, line in said do
					if string.find(line, "^total: ") and not string.find(line, "still running") then
						return true
					end
				end
				return false
			end
		end

		local went, held = {}, {}
		local nestedText = nil
		local suites = {
			test_all_a = function(R)
				R.it("a", function() end)
				R.it("b", function() end)
			end,
			test_all_b = function(R)
				R.it("fails", function()
					R.expect(1).toBe(2)
				end)
			end,
			-- its tests function returns at once, and a task of it ends two ticks later
			test_all_w = function(R)
				R.it("a", function() end)
				R.spawn(function()
					task.wait()
					task.wait()
					R.check("later", true)
				end)
			end,
			test_all_out = function(R)
				R.it("a", function() end)
				table.insert(held, coroutine.running())
				coroutine.yield()
				table.insert(went, "after the yield")
				R.it("b", function() end)
			end,
			test_all_nest = function(R)
				nestedText = TestRunner.runAll({ "test_all_a" }, {
					announce = function() end,
				}, { task = nil })
				R.check("nested", true)
			end,
		}
		for id, fn in suites do
			TestRunner.add(id, function()
				return fn
			end)
		end
		TestRunner.add("test_all_bad", function()
			error("boom", 0)
		end)
		local function lines(text: string): { string }
			return string.split(text, "\n")
		end

		-- no mods
		for _, sync in { false, true } do
			local g = { task = nil }
			local text = TestRunner.runAll({}, { sync = sync }, g)
			check(
				`testAll: no mods, sync {sync}`,
				text == "total: 0 passed, 0 failed in 0 mods, 0 ms",
				text
			)
		end

		-- totals in one call
		do
			local text = TestRunner.runAll(
				{ "test_all_a", "test_all_b", "test_all_none" },
				{ sync = true },
				{ task = nil }
			)
			local l = lines(text)
			check(
				"testAll: sync totals",
				#l == 4
					and string.match(l[1], "^test_all_a: 2 passed, 0 failed in %d+ ms$") ~= nil
					and string.match(l[2], "^test_all_b: 0 passed, 1 failed in %d+ ms$") ~= nil
					and string.find(l[3], "^test_all_none: no tests") ~= nil
					and string.match(l[4], "^total: 2 passed, 1 failed in 2 mods, %d+ ms$")
						~= nil,
				text
			)
		end

		-- over ticks: the mods that end in the call, then the rest announced, then the total
		do
			local g, said = { task = nil }, {}
			local text = TestRunner.runAll({ "test_all_a", "test_all_w", "test_all_b" }, {
				sync = false,
				announce = function(s)
					table.insert(said, s)
				end,
			}, g)
			-- the launch has ended but test_all_w still waits: the guard holds
			local second = TestRunner.runAll({}, { sync = false }, g)
			local secondSync = TestRunner.runAll({}, { sync = true }, g)
			local l = lines(text)
			check(
				"testAll: over ticks, the lines in the call",
				#l == 3
					and string.match(l[1], "^test_all_a: 2 passed, 0 failed in %d+ ms$") ~= nil
					and string.match(l[2], "^test_all_b: 0 passed, 1 failed in %d+ ms$") ~= nil
					and l[3] == "testAll: running, 1 of 3 mods left; their lines follow",
				text
			)
			check(
				"testAll: already running while a mod waits",
				second == "testAll: already running" and secondSync == "testAll: already running",
				second .. " / " .. secondSync
			)
			waitUntil(hasTotal(said))
			local line = "^test_all_w: 2 passed, 0 failed in %d+ ms$"
			check(
				"testAll: over ticks, the lines announced",
				#said == 2
					and string.match(said[1] or "", line) ~= nil
					and string.match(
							said[2] or "",
							"^total: 4 passed, 1 failed in 3 mods, %d+ ms$"
						)
						~= nil,
				table.concat(said, " / ")
			)
			local after = TestRunner.runAll({}, { sync = false }, g)
			check(
				"testAll: runs again after its total",
				after == "total: 0 passed, 0 failed in 0 mods, 0 ms",
				after
			)
		end

		-- in one call, with a mod that still waits
		do
			local said = {}
			local text = TestRunner.runAll({ "test_all_a", "test_all_w" }, {
				sync = true,
				announce = function(s)
					table.insert(said, s)
				end,
			}, { task = nil })
			local l = lines(text)
			check(
				"testAll: sync, a mod still running",
				#l == 3
					and l[2] == "test_all_w: running"
					and string.match(
							l[3],
							"^total: 2 passed, 0 failed in 2 mods, %d+ ms %(1 still running%)$"
						)
						~= nil,
				text
			)
			waitUntil(hasTotal(said))
			check(
				"testAll: sync, the rest announced",
				#said == 2
					and string.match(said[1], "^test_all_w: 2 passed, 0 failed in %d+ ms$") ~= nil
					and string.match(said[2], "^total: 4 passed, 0 failed in 2 mods, %d+ ms$")
						~= nil,
				table.concat(said, " / ")
			)
		end

		-- a mod whose run is going, and one with no tests
		do
			local wSaid = {}
			local started = TestRunner.test("test_all_w", {
				sync = false,
				announce = function(s)
					table.insert(wSaid, s)
				end,
			})
			for _, sync in { false, true } do
				local text = TestRunner.runAll(
					{ "test_all_w", "test_all_none" },
					{ sync = sync },
					{ task = nil }
				)
				local l = lines(text)
				check(
					`testAll: a mod already running, sync {sync}`,
					started == "test_all_w: running"
						and #l == 3
						and l[1] == "test_all_w: already running"
						and string.find(l[2], "^test_all_none: no tests") ~= nil
						and l[3] == "total: 0 passed, 0 failed in 0 mods, 0 ms",
					text
				)
			end
			waitUntil(function()
				return #wSaid > 0
			end)
		end

		-- a testAll inside a mod's tests is sync
		do
			local text = TestRunner.runAll({ "test_all_nest" }, { sync = false }, { task = nil })
			check(
				"testAll: inside another run's tests",
				string.match(text, "^test_all_nest: 1 passed, 0 failed in %d+ ms\ntotal: ") ~= nil
					and string.match(
							nestedText or "",
							"^test_all_a: 2 passed, 0 failed in %d+ ms\n"
								.. "total: 2 passed, 0 failed in 1 mods, %d+ ms$"
						)
						~= nil,
				tostring(nestedText)
			)
		end

		-- a load that fails, and tests that wait outside run.spawn, over ticks
		do
			local text = TestRunner.runAll({ "test_all_bad", "test_all_out" }, { sync = false }, {
				task = nil,
			})
			local l = lines(text)
			check(
				"testAll: a load that fails, and a wait outside run.spawn",
				#l == 3
					and string.match(l[1], "^test_all_bad: 0 passed, 1 failed in %d+ ms$") ~= nil
					and string.match(l[2], "^test_all_out: 1 passed, 1 failed in %d+ ms$") ~= nil
					and string.match(l[3], "^total: 1 passed, 2 failed in 2 mods, %d+ ms$")
						~= nil,
				text
			)
			local co = held[1]
			if co and coroutine.status(co) == "suspended" then
				coroutine.resume(co)
			end
			check(
				"testAll: tests that waited don't go on",
				co ~= nil and coroutine.status(co) == "dead" and #went == 0,
				table.concat(went, ", ")
			)
		end

		for id in suites do
			TestRunner.remove(id)
		end
		TestRunner.remove("test_all_bad")
	end)
end
