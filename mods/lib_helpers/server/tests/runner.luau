--!nonstrict
-- Checks for the runner in server/test_runner.luau: runs spread over ticks in a time budget,
-- the points where they wait and the code they never wait in, sync runs, a second run of a
-- mod that is running, a mod that registers its tests again during a run, time limits,
-- and tests that wait where they can't. Helpers.test("lib_helpers") runs them; they wait
-- for later ticks in a task of the run, where a run is sync unless its options say not.
local TestRunner = require("../test_runner")

-- Keeps busy for seconds.
local function burn(seconds: number)
	local t0 = os.clock()
	while os.clock() - t0 < seconds do
	end
end

return function(T)
	local check = T.check

	T.spawn(function()
		task.wait()
		-- the ticks since these checks began; this task starts before the runs' tasks, so
		-- it counts each tick before they run in it
		local tick, counting = 0, true
		task.spawn(function()
			while counting do
				task.wait()
				tick += 1
			end
		end)
		local function waitFor(said: { string })
			for _ = 1, 600 do
				if #said > 0 then
					return
				end
				task.wait()
			end
		end
		local function ticks(n: number)
			for _ = 1, n do
				task.wait()
			end
		end

		-- 40 its of half a millisecond, in a budget of 2 ms a tick
		local marks = {}
		TestRunner.add("test_suite_budget", function()
			return function(R)
				R.describe("d", function()
					for i = 1, 40 do
						R.it("it " .. i, function()
							local at, t0 = tick, os.clock()
							burn(0.0005)
							table.insert(marks, { at, tick, t0, os.clock() })
						end)
					end
				end)
			end
		end)
		local said = {}
		local started = TestRunner.test("test_suite_budget", {
			sync = false,
			budget = 2,
			announce = function(s)
				table.insert(said, s)
			end,
		})
		local again = TestRunner.test("test_suite_budget", { sync = false })
		local againSync = TestRunner.test("test_suite_budget", { sync = true })
		waitFor(said)
		local text = said[1] or ""
		local spanned = string.match(text, "^test_suite_budget: 40 passed, 0 failed in %d+ ms\n")
			and (TestRunner.last("test_suite_budget") or {} :: any).ticks
		check(
			"runner: a run over ticks says running",
			started == "test_suite_budget: running",
			started
		)
		check(
			"runner: a second run of a running mod",
			again == "test_suite_budget: already running"
				and againSync == "test_suite_budget: already running",
			again .. " / " .. againSync
		)
		check("runner: the summary when the run ends", spanned ~= nil and #said == 1, text)
		-- 20 ms of its in a 2 ms budget can't fit in one tick
		local whole, seen, at = true, 0, {}
		for _, m in marks do
			whole = whole and m[1] == m[2]
			if not at[m[1]] then
				at[m[1]] = true
				seen += 1
			end
		end
		check("runner: an it never waits", #marks == 40 and whole)
		check("runner: the run spreads over ticks", seen >= 2, tostring(seen))

		-- a sync run makes every call in one go and gives the whole summary
		marks = {}
		local syncText = TestRunner.test("test_suite_budget", { sync = true, budget = 2 })
		local oneTick = #marks == 40
		for _, m in marks do
			oneTick = oneTick and m[1] == marks[1][1] and m[2] == m[1]
		end
		check(
			"runner: sync",
			string.match(syncText, "^test_suite_budget: 40 passed, 0 failed in %d+ ms\nslowest: ")
					~= nil
				and oneTick,
			syncText
		)

		-- here, in a task of lib_helpers' run, a run is sync by default, after a wait too
		local inTask = TestRunner.test("test_suite_budget")
		check(
			"runner: sync in a run's task",
			string.match(inTask, "^test_suite_budget: 40 passed, 0 failed in %d+ ms\nslowest: ")
				~= nil,
			inTask
		)
		-- but not in a task started some other way, once it has waited
		local other, otherSaid = nil, {}
		task.spawn(function()
			task.wait()
			other = TestRunner.test("test_suite_budget", {
				budget = 2,
				announce = function(s)
					table.insert(otherSaid, s)
				end,
			})
		end)
		ticks(2)
		waitFor(otherSaid)
		check(
			"runner: not sync in another task",
			other == "test_suite_budget: running" and #otherSaid == 1,
			tostring(other)
		)
		TestRunner.remove("test_suite_budget")

		-- a run that ends in its first tick says no ticks
		TestRunner.add("test_suite_quick", function()
			return function(R)
				R.it("a", function() end)
				R.it("b", function() end)
			end
		end)
		local quick = TestRunner.test("test_suite_quick", { sync = false })
		check(
			"runner: one tick has no tick count",
			string.find(quick, "^test_suite_quick: 2 passed, 0 failed in %d+ ms\nslowest: ") ~= nil,
			quick
		)
		-- the load counts in the first tick's budget
		TestRunner.add("test_suite_load", function()
			burn(0.004)
			return function(R)
				R.it("a", function() end)
				R.it("b", function() end)
			end
		end)
		local loadSaid = {}
		local loadText = TestRunner.test("test_suite_load", {
			sync = false,
			budget = 2,
			announce = function(s)
				table.insert(loadSaid, s)
			end,
		})
		waitFor(loadSaid)
		local last = TestRunner.last("test_suite_load")
		local most = string.match(
			loadSaid[1] or "",
			"^test_suite_load: 2 passed, 0 failed in %d+ ms\n"
		) and last and last.longest and last.longest * 1000
		check(
			"runner: the load counts in the budget",
			loadText == "test_suite_load: running" and most ~= nil and most >= 4,
			loadText .. " / " .. tostring(loadSaid[1])
		)
		TestRunner.remove("test_suite_quick")
		TestRunner.remove("test_suite_load")

		-- past the budget at every point below, so each would wait if it could
		local whole2 = {}
		TestRunner.add("test_suite_whole", function()
			return function(R)
				local wrapped = coroutine.wrap(function()
					burn(0.002)
					R.it("in a coroutine.wrap", function() end)
					return "wrapped"
				end)()
				R.check(
					"coroutine.wrap gives its own result",
					wrapped == "wrapped",
					tostring(wrapped)
				)
				local list = { 3, 1, 2 }
				table.sort(list, function(a, b)
					burn(0.001)
					R.describe("in a sort", function() end)
					return a < b
				end)
				R.check("table.sort runs whole", list[1] == 1 and list[3] == 3)
				local meta = setmetatable({}, {
					__index = function(_, k)
						burn(0.002)
						R.it("in __index", function() end)
						return k
					end,
				})
				R.check("__index runs whole", meta.x == "x")
				R.it("an it that holds a describe", function()
					local at = tick
					burn(0.002)
					R.describe("inner", function()
						R.it("inner it", function()
							burn(0.002)
						end)
					end)
					-- and calls a function that uses coroutine.wrap
					local seven = coroutine.wrap(function()
						burn(0.002)
						R.check("in a wrap in an it", true)
						return 7
					end)()
					R.expect(seven).toBe(7)
					R.expect(tick).toBe(at)
				end)
				R.it("after", function() end)
			end
		end)
		TestRunner.test("test_suite_whole", {
			sync = false,
			budget = 1,
			announce = function(s)
				table.insert(whole2, s)
			end,
		})
		waitFor(whole2)
		TestRunner.remove("test_suite_whole")
		check(
			"runner: no wait in a coroutine.wrap, a sort, a metamethod, or an it",
			string.match(whole2[1] or "", "^test_suite_whole: 9 passed, 0 failed in %d+ ms\n")
					~= nil
				and (TestRunner.last("test_suite_whole") or {} :: any).ticks ~= nil,
			whole2[1]
		)

		-- the mod registers its tests again during a run: the run stops at its next wait
		local function reloadTests()
			return function(R)
				for i = 1, 50 do
					R.it("it " .. i, function()
						burn(0.0005)
					end)
				end
			end
		end
		TestRunner.add("test_suite_reload", reloadTests)
		local reloaded = {}
		TestRunner.test("test_suite_reload", {
			sync = false,
			budget = 2,
			announce = function(s)
				table.insert(reloaded, s)
			end,
		})
		task.wait()
		TestRunner.add("test_suite_reload", reloadTests)
		waitFor(reloaded)
		local p =
			tonumber(string.match(reloaded[1] or "", "^test_suite_reload: (%d+) passed, 1 failed"))
		check(
			"runner: a reload stops the run",
			p ~= nil
				and p < 50
				and string.find(
						reloaded[1],
						"the mod reloaded during the run: its tests stopped",
						1,
						true
					)
					~= nil,
			reloaded[1]
		)
		local after = TestRunner.test("test_suite_reload", { sync = true })
		check(
			"runner: the mod runs again after",
			string.find(after, "^test_suite_reload: 50 passed, 0 failed") ~= nil,
			after
		)
		TestRunner.remove("test_suite_reload")

		-- runs that wait on work that never ends: the time limit and a reload end them
		local spins = 0
		local function hangs()
			return function(R)
				R.it("a", function() end)
				R.later()
				R.spawn(function()
					while true do
						task.wait()
						spins += 1
					end
				end)
			end
		end
		TestRunner.add("test_suite_hang", hangs)
		for _, sync in { false, true } do
			local hung = {}
			local first = TestRunner.test("test_suite_hang", {
				sync = sync,
				timeout = 0.2,
				announce = function(s)
					table.insert(hung, s)
				end,
			})
			waitFor(hung)
			local stopped = spins
			ticks(3)
			check("runner: its tasks stop", spins == stopped, `{stopped} then {spins}`)
			local again = TestRunner.test("test_suite_hang", {
				sync = true,
				timeout = 0,
				announce = function() end,
			})
			check(
				"runner: the time limit ends a run, " .. (if sync then "sync" else "over ticks"),
				first == "test_suite_hang: running"
					and string.find(
							hung[1] or "",
							"^test_suite_hang: 1 passed, 1 failed in %d+ ms\n"
								.. "the run timed out: its tests ran past 0.2 s\n"
						)
						~= nil,
				tostring(hung[1])
			)
			check(
				"runner: the mod runs again after its time limit",
				again == "test_suite_hang: running",
				again
			)
			-- that run ends at its own limit, on the next tick
			ticks(3)
		end
		local hung = {}
		local first = TestRunner.test("test_suite_hang", {
			sync = false,
			announce = function(s)
				table.insert(hung, s)
			end,
		})
		TestRunner.add("test_suite_hang", hangs)
		check(
			"runner: a reload ends a run that waits",
			first == "test_suite_hang: running"
				and string.find(
						hung[1] or "",
						"\nthe mod reloaded during the run: its tests stopped\n",
						1,
						true
					)
					~= nil,
			tostring(hung[1])
		)
		local stopped = spins
		ticks(3)
		check("runner: a reload stops its tasks", spins == stopped, `{stopped} then {spins}`)
		TestRunner.remove("test_suite_hang")

		-- the timeout a mod registers its tests with: runs that set none take it, and so do
		-- the options its tests get; a run's own timeout wins
		local given = {}
		TestRunner.add("test_suite_timeout", function()
			return function(R, opts)
				table.insert(given, opts.timeout)
				R.it("a", function() end)
				R.later()
			end
		end, { timeout = 0.2 })
		for _, own in { false, true } do
			local said = {}
			TestRunner.test("test_suite_timeout", {
				sync = false,
				timeout = if own then 0.3 else nil,
				announce = function(s)
					table.insert(said, s)
				end,
			})
			waitFor(said)
			local want = if own then "0.3" else "0.2"
			check(
				"runner: "
					.. (if own then "a run's timeout wins" else "a registered timeout ends a run"),
				string.find(said[1] or "", `its tests ran past {want} s`, 1, true) ~= nil
					and tostring(given[#given]) == want,
				`{tostring(said[1])}, given {tostring(given[#given])}`
			)
		end
		TestRunner.remove("test_suite_timeout")
		local badOptions = pcall(TestRunner.add, "test_suite_timeout", function() end, 5)
		local badTimeout = pcall(TestRunner.add, "test_suite_timeout", function() end, {
			timeout = "long",
		})
		check(
			"runner: addTests refuses options that aren't a timeout",
			not badOptions and not badTimeout,
			`{badOptions}, {badTimeout}`
		)
		TestRunner.remove("test_suite_timeout")

		-- task.wait outside a task raises, so the tests fail there
		TestRunner.add("test_suite_task_wait", function()
			return function(R)
				R.it("a", function() end)
				task.wait()
			end
		end)
		local taskWait = TestRunner.test("test_suite_task_wait", { sync = false })
		check(
			"runner: task.wait in the tests function fails",
			string.find(
				taskWait,
				"^test_suite_task_wait: 1 passed, 1 failed in %d+ ms\nthe tests raised: "
			) ~= nil,
			taskWait
		)
		TestRunner.remove("test_suite_task_wait")

		-- tests that yield outside run.spawn stop there, and the run ends for good
		local went, held, kept = {}, {}, nil
		TestRunner.add("test_suite_waits", function()
			return function(R)
				kept = R
				R.it("a", function() end)
				table.insert(held, coroutine.running())
				coroutine.yield()
				table.insert(went, "after the yield")
				R.it("b", function() end)
			end
		end)
		TestRunner.add("test_suite_waits_it", function()
			return function(R)
				R.it("waits", function()
					table.insert(held, coroutine.running())
					coroutine.yield()
					table.insert(went, "in the it")
				end)
				R.it("b", function() end)
			end
		end)
		for _, id in { "test_suite_waits", "test_suite_waits_it" } do
			for _, sync in { false, true } do
				local text = TestRunner.test(id, { sync = sync })
				check(
					`runner: {id} waits outside run.spawn, sync {sync}`,
					string.find(
						text,
						"\nthe tests waited outside run.spawn: wait only in a task the run spawns",
						1,
						true
					) ~= nil,
					text
				)
			end
		end
		-- whatever would resume them later can't
		local resumed = 0
		for _, co in held do
			if coroutine.status(co) == "suspended" then
				resumed += 1
				coroutine.resume(co)
			end
		end
		check(
			"runner: tests that waited don't go on",
			#held == 4 and resumed == 0 and #went == 0,
			`{#held} held, {resumed} resumed: {table.concat(went, ", ")}`
		)
		local okLate, late = pcall(function()
			kept.check("late", true)
		end)
		check(
			"runner: an ended run raises",
			not okLate and string.find(tostring(late), "the run has ended", 1, true) ~= nil,
			tostring(late)
		)
		TestRunner.remove("test_suite_waits")
		TestRunner.remove("test_suite_waits_it")
		counting = false
	end)
end
