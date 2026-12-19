--!nonstrict
-- Runs mods' in-game tests: Helpers.addTests, Helpers.test and Helpers.testAll. A mod's
-- tests are a module that returns a function; it takes a run of server/test.luau (without
-- the run's controls, which only this module calls) and the options, and runs every check
-- with it. The game lets a mod require only the mods it depends on, so each mod hands
-- lib_helpers a loader that requires its own tests module.
--
-- A run spreads over ticks: the tests function runs in a coroutine that a task resumes
-- for a few milliseconds each tick. The coroutine yields only at the start and end of an
-- it or describe that isn't inside an it, and only when it is the running coroutine and
-- can yield, so a test body never waits. A sync run makes the same calls in one go. A run
-- that goes past its time limit, or whose mod registers its tests again, stops with a
-- failure.

local Text = require("./text")

local TestRunner = {}

export type Options = {
	-- failures shown under the summary line (default 5)
	show: number?,
	-- milliseconds past which an it counts as slow, a warning in the summary (default none)
	slow: number?,
	-- where the summary of a run that waited for later ticks goes (default announce)
	announce: ((string) -> ())?,
	-- run every test in this call and give the whole summary (default false, but true for
	-- a run started in another run's tests)
	sync: boolean?,
	-- milliseconds of each tick that a run that isn't sync may take (default 4)
	budget: number?,
	-- seconds a run may take before it stops with a failure (default 60)
	timeout: number?,
	[string]: any,
}

local BUDGET = 4
local TIMEOUT = 60

local loaders: { [string]: () -> any } = {}
-- the timeout each mod registered for its runs, used when a run's options give none
local timeouts: { [string]: number } = {}
-- the mods that registered with all = false, which Helpers.testAll leaves out
local notInAll: { [string]: true } = {}
-- Each mod's last finished run, for code that needs its ticks or time per tick. A local
-- table: the game freezes a required module's table, and this one changes on every run.
local last: { [string]: Result } = {}

function TestRunner.last(modId: string): Result?
	return last[modId]
end
-- the runs that haven't ended, by mod id: the jobs begin gives
local active: { [string]: any } = {}
-- the task of the Helpers.testAll that hasn't announced its total yet
local allGuard: { task: thread? } = { task = nil }
-- what a run's coroutine yields at a safe point
local PAUSE = table.freeze({})
-- how many runs' coroutines are running now; a run started inside one is sync
local nested = 0

local message = Text.message

-- A line as chat shows a failure: light red.
local function failColor(line: string): string
	return `<color="faa">{line}</>`
end

-- A summary or total line as chat shows it: light green with no failures, else light red.
local function countColor(line: string, failed: number): string
	return if failed > 0 then failColor(line) else `<color="afa">{line}</>`
end

-- Where a summary goes once its call has returned: opts.announce gets the plain text.
-- Otherwise chat, the text with its summary and failures colored, goes to every player's
-- chat and the plain text to the log: announce would show the color markup as text. A
-- line with no chat copy goes to announce.
local function tell(opts: Options, text: string, chat: string?)
	if opts.announce then
		opts.announce(text)
	elseif chat then
		print(text)
		for _, player in Game.Players() do
			pcall(function()
				player:Message(chat)
			end)
		end
	else
		announce(text)
	end
end

-- Whether a task has ended: returned, raised, or been canceled, as a reload does.
local function ended(th: thread?): boolean
	if th == nil then
		return true
	end
	local ok, finished = pcall(task.poll, th)
	return not ok or finished == true
end

export type AddOptions = {
	-- seconds a run of these tests may take when its options give no timeout (default 60)
	timeout: number?,
	-- false leaves these tests out of Helpers.testAll; Helpers.test still runs them
	-- (default true)
	all: boolean?,
}

-- Registers modId's tests: load is called when they run and returns the tests function,
-- as in function() return require("./tests") end in the mod's server.luau. options.timeout
-- is the time limit of runs that set none. Registering again replaces the loader and the
-- options, and stops a run of the mod's tests: the mod reloaded under it.
function TestRunner.add(modId: string, load: () -> any, options: AddOptions?)
	if type(modId) ~= "string" or not string.match(modId, "^[a-z0-9_]+$") then
		error('Helpers.addTests: give your mod\'s id, such as "my_mod"', 2)
	end
	if type(load) ~= "function" then
		error("Helpers.addTests: give a function that requires your tests module", 2)
	end
	if options ~= nil and type(options) ~= "table" then
		error("Helpers.addTests: options must be a table, such as { timeout = 600 }", 2)
	end
	local timeout = if options then options.timeout else nil
	if timeout ~= nil and (type(timeout) ~= "number" or not (timeout >= 0)) then
		error("Helpers.addTests: timeout must be a number of seconds, 0 or more", 2)
	end
	local all = if options then options.all else nil
	if all ~= nil and type(all) ~= "boolean" then
		error("Helpers.addTests: all must be true or false", 2)
	end
	loaders[modId] = load
	timeouts[modId] = timeout
	notInAll[modId] = if all == false then true else nil
	local job = active[modId]
	if job then
		job.reload()
	end
end

-- Drops modId's tests.
function TestRunner.remove(modId: string)
	loaders[modId] = nil
	timeouts[modId] = nil
	notInAll[modId] = nil
end

-- The ids of the mods that registered tests, sorted.
function TestRunner.mods(): { string }
	local ids = {}
	for id in loaders do
		table.insert(ids, id)
	end
	table.sort(ids)
	return ids
end

local function ms(seconds: number, digits: number?): string
	return string.format(`%.{digits or 1}f ms`, seconds * 1000)
end

export type Result = {
	text: string,
	-- text as chat shows it: the summary line green, or red with the failures
	chat: string,
	passed: number,
	failed: number,
	skipped: number,
	seconds: number,
	-- the ticks the run took past its first, and the longest time its tests function ran in
	-- one tick, when it waited for later ticks
	ticks: number?,
	longest: number?,
}

-- The summary of a run: "<modId>: N passed, M failed[, K skipped][, K slow] in T ms", then
-- the first show failures and the skips, then the five slowest its. ticks and longest go in
-- the result, not the text.
local function summary(
	modId: string,
	control,
	opts: Options,
	ticks: number?,
	longest: number?
): Result
	local p, f, failures = control.counts()
	local skips = control.skips()
	local seconds, its = control.times()
	local slow = 0
	if opts.slow then
		for _, t in its do
			if t[2] * 1000 > opts.slow then
				slow += 1
			end
		end
	end
	local head = `{modId}: {p} passed, {f} failed`
	if #skips > 0 then
		head ..= `, {#skips} skipped`
	end
	if opts.slow then
		head ..= `, {slow} slow`
	end
	head ..= " in " .. ms(seconds, 0)
	local lines = { head }
	local chat = { countColor(head, f) }
	local show = opts.show or 5
	local function failLine(line: string)
		table.insert(lines, line)
		table.insert(chat, failColor(line))
	end
	for i = 1, math.min(show, #failures) do
		failLine(failures[i])
	end
	if #failures > show then
		failLine(`({#failures - show} more failures)`)
	end
	local first = #lines + 1
	for i = 1, math.min(show, #skips) do
		table.insert(lines, "skipped " .. skips[i])
	end
	if #skips > show then
		table.insert(lines, `({#skips - show} more skipped)`)
	end
	if #its > 0 then
		local top = {}
		for i = 1, math.min(5, #its) do
			table.insert(top, its[i][1] .. " " .. ms(its[i][2]))
		end
		table.insert(lines, "slowest: " .. table.concat(top, ", "))
	end
	table.move(lines, first, #lines, #chat + 1, chat)
	return {
		text = table.concat(lines, "\n"),
		chat = table.concat(chat, "\n"),
		passed = p,
		failed = f,
		skipped = #skips,
		seconds = seconds,
		ticks = ticks,
		longest = if ticks then longest else nil,
	}
end

local function noTests(modId: string): string
	return `{modId}: no tests (the mod isn't loaded, or registers none with Helpers.addTests)`
end

-- Starts a run of modId's tests: loads them and gives a job, or nil, the line to show and
-- why there is no run ("none" or "busy"). done(result) is called once, when the run ends.
-- job.step(deadline) runs the tests function until a safe point past deadline (os.clock()
-- time) and gives whether the function has returned or the run stopped. job.finish() is
-- called after the last step; the run then ends once its tasks have. A sync run shows its
-- ticks only when its tasks waited for them.
local function begin(
	modId: string,
	opts: Options,
	done: (Result) -> (),
	sync: boolean
): (any, string?, string?)
	local load = loaders[modId]
	if load == nil then
		return nil, noTests(modId), "none"
	end
	local cur = active[modId]
	if cur and not cur.over and not ended(cur.ticker) then
		return nil, `{modId}: already running`, "busy"
	end
	-- a run that sets no timeout takes the one the mod registered, and so do its tests
	if opts.timeout == nil and timeouts[modId] ~= nil then
		opts = table.clone(opts)
		opts.timeout = timeouts[modId]
	end
	local Test = require("./test")
	-- the tests get the run without its controls, which only the runner calls
	local run, control = Test.new()
	for k in control do
		run[k] = nil
	end
	local timeout = opts.timeout or TIMEOUT
	local job = {
		run = run,
		control = control,
		-- the ticks the run waited, and the longest time its tests function ran in one
		ticks = 0,
		longest = 0,
		-- whether the run has ended, and whether job.finish was called
		over = false,
		tail = false,
		-- the task that steps the run, when one does
		driver = nil :: thread?,
		ticker = nil :: thread?,
	}
	active[modId] = job
	local started = os.clock()
	-- the coroutine that runs the tests function, while it may still run
	local co: thread? = nil
	-- that coroutine, kept after the run lets it go, for the pause hook
	local suite: thread? = nil
	local deadline = math.huge
	-- a reload seen while the tests function was running, for the run to stop at
	local reloaded = false
	-- the time the load took, counted in the first step
	local loading = 0
	local waited = false

	-- Stops the tests function's coroutine for good: it can't go on later.
	local function release()
		local c = co
		co = nil
		if c == nil then
			return
		end
		if coroutine.status(c) == "suspended" then
			pcall(task.cancel, c)
			if coroutine.status(c) == "suspended" then
				pcall(coroutine.close, c)
			end
		end
	end

	-- Ends the run: drops its state, stops its coroutine and tasks, and gives the summary.
	local function complete()
		if job.over then
			return
		end
		job.over = true
		if reloaded then
			reloaded = false
			run.check("the mod reloaded during the run", false, "its tests stopped")
		end
		release()
		if active[modId] == job then
			active[modId] = nil
		end
		local ticks = if sync and not waited then nil elseif job.ticks > 0 then job.ticks else nil
		local result = summary(modId, control, opts, ticks, if sync then nil else job.longest)
		last[modId] = result
		control.close()
		done(result)
	end

	-- Stops the run now with a failure: a timeout, or a reload under it.
	local function halt(name: string, detail: string)
		if job.over then
			return
		end
		reloaded = false
		run.check(name, false, detail)
		complete()
	end

	function job.reload()
		if job.over then
			return
		end
		-- the tests function itself registered again: it stops at its next safe point
		if co and coroutine.status(co) ~= "suspended" then
			reloaded = true
			return
		end
		halt("the mod reloaded during the run", "its tests stopped")
	end

	-- counts the ticks the run waits and ends it past its time limit; it starts first, so it
	-- resumes before the run's tasks
	job.ticker = task.spawn(function()
		while true do
			task.wait()
			if job.over then
				return
			end
			job.ticks += 1
			if os.clock() - started > timeout then
				halt("the run timed out", `its tests ran past {timeout} s`)
				return
			end
		end
	end)

	local t0 = os.clock()
	local ok, tests = pcall(load)
	loading = os.clock() - t0
	if not ok then
		run.check("loading the tests", false, message(tests))
	elseif type(tests) ~= "function" then
		run.check(
			"loading the tests",
			false,
			"the tests module returns a " .. typeof(tests) .. ", not a function"
		)
	else
		-- plain calls, in a coroutine that isn't a task, so library calls don't wait for
		-- later ticks; tests that wait do it in run.spawn
		co = coroutine.create(function()
			return pcall(tests, run, opts)
		end)
		suite = co
		-- a safe point; a coroutine.wrap, a metamethod, or a callback in the tests runs whole
		control.onPause(function()
			if coroutine.running() ~= suite then
				return
			end
			if co ~= suite then
				error("the run has ended", 0)
			end
			if os.clock() > deadline and coroutine.isyieldable() then
				coroutine.yield(PAUSE)
			end
		end)
	end

	function job.step(until_: number): boolean
		if job.over or co == nil then
			return true
		end
		if reloaded then
			halt("the mod reloaded during the run", "its tests stopped")
			return true
		end
		local c = co :: thread
		deadline = until_
		nested += 1
		local t1 = os.clock()
		local resumed, ran, e = coroutine.resume(c)
		job.longest = math.max(job.longest, os.clock() - t1 + loading)
		loading = 0
		nested -= 1
		deadline = math.huge
		if job.over then
			return true
		end
		if coroutine.status(c) ~= "dead" then
			if resumed and ran == PAUSE then
				return false
			end
			release()
			run.check(
				"the tests waited outside run.spawn",
				false,
				"wait only in a task the run spawns"
			)
		elseif not resumed then
			run.check("the tests raised", false, message(ran))
		elseif not ran then
			run.check("the tests raised", false, message(e))
		end
		co = nil
		return true
	end

	function job.finish()
		if job.tail then
			return
		end
		job.tail = true
		waited = control.waiting()
		control.whenDone(complete)
	end

	return job, nil, nil
end

-- Whether a call made now is sync by default: it runs inside a run's tests function (or
-- anything that calls), or in a task one of them started with run.spawn.
local function inRun(): boolean
	if nested > 0 then
		return true
	end
	local me = coroutine.running()
	for _, job in active do
		if not job.over and job.control.owns(me) then
			return true
		end
	end
	return false
end

local function syncOption(opts: Options): boolean
	if opts.sync ~= nil then
		return opts.sync == true
	end
	return inRun()
end

-- Runs a job's tests function in the calling task, budget seconds a tick: waits for the
-- next tick at a safe point once the tick's time is used. tick is when the current tick's
-- work began; gives the same for the tick the function returned in.
local function drive(job, budget: number, tick: number): number
	job.driver = coroutine.running()
	while not job.step(tick + budget) do
		task.wait()
		tick = os.clock()
	end
	return tick
end

-- Runs modId's tests in one call. done(result) is called when the run ends. Gives the
-- summary, or "<modId>: running" and true when the run's tasks wait for later ticks; the
-- third result is "none" or "busy" when there is no run.
local function runSync(
	modId: string,
	opts: Options,
	done: ((Result) -> ())?
): (string, boolean, string?)
	local waits = false
	local out = ""
	local job, text, why = begin(modId, opts, function(r)
		out = r.text
		if done then
			done(r)
		elseif waits then
			tell(opts, r.text, r.chat)
		end
	end, true)
	if job == nil then
		return text :: string, false, why
	end
	job.step(math.huge)
	waits = job.control.waiting()
	job.finish()
	if waits then
		return `{modId}: running`, true, nil
	end
	return out, false, nil
end

-- Runs one mod's tests and gives the summary line and the first failures. Unless sync, the
-- run spreads over ticks: a run that ends in the first gives its summary, others give
-- "<modId>: running" and announce the summary when they end.
function TestRunner.test(modId: string, options: Options?): string
	if type(modId) ~= "string" or modId == "" then
		error('Helpers.test: give a mod id, such as "lib_helpers"', 2)
	end
	local opts = options or {}
	if syncOption(opts) then
		return (runSync(modId, opts))
	end
	-- the load counts in the first tick's budget
	local tick = os.clock()
	local returned, result = false, nil
	local job, text = begin(modId, opts, function(r)
		if returned then
			tell(opts, r.text, r.chat)
		else
			result = r
		end
	end, false)
	if job == nil then
		return text :: string
	end
	task.spawn(function()
		drive(job, (opts.budget or BUDGET) / 1000, tick)
		job.finish()
	end)
	returned = true
	return if result then result.text else `{modId}: running`
end

-- The ids testAll runs: every mod that registered tests, except those registered with
-- all = false, then each id in extra.
function TestRunner.allIds(extra: { string }?): { string }
	local ids, seen = {}, {}
	for _, id in TestRunner.mods() do
		if not notInAll[id] then
			seen[id] = true
			table.insert(ids, id)
		end
	end
	for _, id in extra or {} do
		if not seen[id] then
			seen[id] = true
			table.insert(ids, id)
		end
	end
	return ids
end

-- Helpers.testAll on the mods in ids. guard.task is the task of a run that hasn't
-- announced its total, which a second run waits out; testAll passes one guard for the
-- server, and a test its own.
function TestRunner.runAll(ids: { string }, options: Options?, guard: { task: thread? }): string
	local opts = options or {}
	if not ended(guard.task) then
		return "testAll: already running"
	end
	local mods, passed, failed, skipped, running, seconds = 0, 0, 0, 0, 0, 0
	local function total(): string
		local t = `total: {passed} passed, {failed} failed`
		if skipped > 0 then
			t ..= `, {skipped} skipped`
		end
		t ..= ` in {mods} mods, {ms(seconds, 0)}`
		return if running > 0 then t .. ` ({running} still running)` else t
	end
	-- a mod's summary line, plain and as chat shows it
	local function heads(r: Result): (string, string)
		return (string.match(r.text, "^[^\n]*")), (string.match(r.chat, "^[^\n]*"))
	end
	local function sayTotal()
		local t = total()
		tell(opts, t, countColor(t, failed))
	end
	local function add(r: Result)
		passed += r.passed
		failed += r.failed
		skipped += r.skipped or 0
		seconds += r.seconds
	end

	if syncOption(opts) then
		local lines = {}
		local finishing = false
		for _, id in ids do
			local later = false
			local text, waits, why = runSync(id, opts, function(r)
				add(r)
				if later then
					running -= 1
					tell(opts, heads(r))
					if finishing and running == 0 then
						sayTotal()
					end
				end
			end)
			later = waits
			if why == nil then
				mods += 1
			end
			if waits then
				running += 1
			end
			table.insert(lines, (string.match(text, "^[^\n]*")))
		end
		finishing = true
		table.insert(lines, total())
		return table.concat(lines, "\n")
	end

	-- lines given before the call returns go in its result instead of to chat
	local early, returned = {}, false
	local function emit(line: string, chat: string?)
		if returned then
			tell(opts, line, chat)
		else
			table.insert(early, line)
		end
	end
	local left = #ids
	local budget = (opts.budget or BUDGET) / 1000
	-- the task holds the guard until it announces the total
	guard.task = task.spawn(function()
		local tick = os.clock()
		for _, id in ids do
			if os.clock() > tick + budget then
				task.wait()
				tick = os.clock()
			end
			local job, text = begin(id, opts, function(r)
				add(r)
				running -= 1
				left -= 1
				emit(heads(r))
			end, false)
			if job == nil then
				left -= 1
				emit(text :: string)
				continue
			end
			mods += 1
			running += 1
			tick = drive(job, budget, tick)
			job.finish()
		end
		while running > 0 do
			task.wait()
		end
		local t = total()
		emit(t, countColor(t, failed))
	end)
	returned = true
	if left > 0 then
		table.insert(early, `testAll: running, {left} of {#ids} mods left; their lines follow`)
	end
	return table.concat(early, "\n")
end

-- Runs the tests of every mod that registered some, and of each id in extra (which gets a line
-- even when it has none): each mod's summary line, with its time, then a total. Unless sync,
-- the mods run one after another over ticks, and each line and then the total are announced
-- as they end; the call gives the lines of the mods that ended before it returned, and
-- "testAll: running" with how many are left. A second testAll gives "testAll: already
-- running" until that total is announced. In a sync run, mods whose tasks wait for later
-- ticks show "running" and announce their line when they end, then the total once the last
-- one does; a sync run doesn't hold off a second testAll.
function TestRunner.testAll(extra: { string }?, options: Options?): string
	return TestRunner.runAll(TestRunner.allIds(extra), options, allGuard)
end

return TestRunner
