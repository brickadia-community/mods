--!nonstrict
-- Helpers for test scripts: rigs that place and wire logic gates in a world, stand-ins for
-- gate fields and Vars, the small checks most suites share, and describe, it and expect.
-- A test script, or a console eval, gets it with require("@lib_helpers/server/test");
-- Helpers.test (server/test_runner.luau) hands a mod's tests a run of it. lib_helpers
-- loads it only when tests run. docs/testing.md has an example.

local Codec = require("./codec")
local Text = require("./text")

local Test = {}

-- World rigs ----------------------------------------------------------------------------

local byName = nil

-- The brick asset with this id ("B_1x1_Gate_Variable_Map", "my_mod:my_gate") or this
-- runtime name. Errors if there is none.
function Test.asset(name: string)
	local a = Content.BrickAsset.Get(name)
	if a then
		return a
	end
	if byName == nil or byName[name] == nil then
		byName = {}
		for _, x in Content.BrickAsset.All() do
			byName[tostring(x.name)] = x
		end
	end
	return assert(byName[name], "no asset " .. name)
end

-- The component on a brick whose type name is typeName, else one whose type name contains it,
-- or the brick's first component when typeName is nil. Errors with the type names the brick
-- has.
function Test.component(brick, typeName: string?)
	if typeName ~= nil then
		for _, c in brick.components do
			if tostring(c.type.name) == typeName then
				return c
			end
		end
	end
	for _, c in brick.components do
		if typeName == nil or string.find(tostring(c.type.name), typeName, 1, true) then
			return c
		end
	end
	local names = {}
	for _, c in brick.components do
		table.insert(names, tostring(c.type.name))
	end
	error("no " .. tostring(typeName) .. " on brick, has " .. table.concat(names, ","))
end

-- The port called name in a list of ports (a component's type.inputs or type.outputs): an
-- exact match first, then one that differs only in case. Errors with the names it has.
function Test.port(list, name: string)
	for _, p in list do
		if tostring(p.name) == name then
			return p
		end
	end
	local lower = string.lower(name)
	for _, p in list do
		if string.lower(tostring(p.name)) == lower then
			return p
		end
	end
	local names = {}
	for _, p in list do
		table.insert(names, tostring(p.name))
	end
	error("no port " .. name .. " in " .. table.concat(names, ","))
end

-- A rig places bricks on one grid (the world's by default) at height z and wires their
-- components. Its functions are plain closures, so a suite can take them out:
--
--   local rig = Test.rig(62000)
--   local place, wire = rig.place, rig.wire
--
-- rig.wires counts the wires it connected; rig.fails has a line for each one it couldn't.
function Test.rig(z: number, grid: any?)
	local g = grid or Game.globalGrid
	local rig = { grid = g, z = z, wires = 0, fails = {} }

	-- The brick at (x, y), or nil. z defaults to the rig's.
	function rig.at(x: number, y: number, zz: number?)
		local p = Vector3i(x, y, zz or z)
		return g:FindInBox(p, p)
	end

	-- Deletes every brick from (x0, y0, z - dz) to (x1, y1, z + dz).
	function rig.clear(x0: number, y0: number, x1: number, y1: number, dz: number)
		for _, b in g:InBox(Vector3i(x0, y0, z - dz), Vector3i(x1, y1, z + dz), 0) do
			b:Delete()
		end
	end

	-- Places an asset (see Test.asset) at (x, y), replacing any brick there, and returns
	-- the brick. z defaults to the rig's; size sets a resizable brick's size.
	function rig.brick(asset: string, x: number, y: number, zz: number?, size: any?)
		local p = Vector3i(x, y, zz or z)
		local old = g:FindInBox(p, p)
		if old then
			old:Delete()
		end
		local bl = Builder()
		bl.grid = g
		bl.asset = Test.asset(asset)
		if size then
			bl.size = size
		end
		return assert(bl:Place(p, Enum.Orientation.Z_Positive_0), "place " .. asset)
	end

	-- Places an asset at (x, y) and returns the brick's first component: the gate.
	function rig.place(asset: string, x: number, y: number, zz: number?)
		return rig.brick(asset, x, y, zz).components[1]
	end

	-- Wires src's output outName to dst's input inName (port names as Test.port finds
	-- them). Returns whether it connected; a wire that didn't adds a line to rig.fails.
	function rig.wire(src, outName: string, dst, inName: string): boolean
		local ok, r = pcall(function()
			return src:Connect(
				Test.port(src.type.outputs, outName),
				dst,
				Test.port(dst.type.inputs, inName)
			)
		end)
		if ok and r then
			rig.wires += 1
			return true
		end
		table.insert(rig.fails, `{src.type.name}.{outName} -> {dst.type.name}.{inName}: {r}`)
		return false
	end

	-- Pulses a gate from Lua: places a base Map Var Set gate and its Map Var at (x, y) and
	-- (x, y + 10), and wires the Set gate's Exec Out to c's Exec. Returns the Set gate;
	-- calling its Exec() fires c's Exec once.
	function rig.trigger(c, x: number, y: number)
		local t = Test.component(rig.brick("B_1x1_Gate_Exec_MapVar_Set", x, y), "MapVar")
		local d = Test.component(rig.brick("B_1x1_Gate_Variable_Map", x, y + 10), "MapVar")
		rig.wire(d, "mapVarRef", t, "mapVarRef")
		rig.wire(t, "execOut", c, "Exec")
		return t
	end

	return rig
end

-- Stand-ins ----------------------------------------------------------------------------

-- A stand-in for a gate component, for code that reads and writes gate fields without a
-- world. Reads and writes go to the fields table; counts.exec counts writes of
-- ExecOut = true, and counts.busy writes of Busy = true. Returns the stand-in and counts.
function Test.stand(fields)
	local counts = { exec = 0, busy = 0, failed = 0 }
	local c = setmetatable({}, {
		__index = fields,
		__newindex = function(_, k, v)
			if k == "ExecOut" and v == true then
				counts.exec += 1
			elseif k == "Busy" and v == true then
				counts.busy += 1
			elseif k == "Failed" then
				counts.failed += 1
			end
			fields[k] = v
		end,
	})
	return c, counts
end

-- A stand-in Array Var or Map Var: kind is its type name ("ArrayVar", "MapVar").
function Test.var(kind: string, value)
	return { type = { name = kind }, value = value }
end

-- Checks -------------------------------------------------------------------------------

-- Whether a and b are equal: the same type (an integer is not a number), tables compared
-- key by key all the way down, and NaN equal to NaN. Tables must not hold cycles.
function Test.eq(a, b): boolean
	if rawequal(a, b) then
		return true
	end
	if typeof(a) ~= typeof(b) then
		return false
	end
	if type(a) == "number" then
		return a == b or (a ~= a and b ~= b)
	end
	if type(a) == "table" then
		for k, v in a do
			if not Test.eq(v, b[k]) then
				return false
			end
		end
		for k in b do
			if a[k] == nil then
				return false
			end
		end
		return true
	end
	return a == b
end

-- Text for a value, to compare or to put in a failure note: strings quoted, integers as
-- plain numbers (so 5i and 5 show the same), and tables as {key=value,...} sorted by key.
function Test.show(v): string
	if typeof(v) == "integer" then
		v = integer.tonumber(v)
	end
	if type(v) == "table" then
		local keys = {}
		for k in v do
			table.insert(keys, k)
		end
		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)
		local t = {}
		for _, k in keys do
			table.insert(t, tostring(k) .. "=" .. Test.show(v[k]))
		end
		return "{" .. table.concat(t, ",") .. "}"
	end
	if type(v) == "string" then
		return string.format("%q", v)
	end
	return tostring(v)
end

-- An error's text: its message field when it is a table with one, else tostring(e).
Test.message = Text.message

-- Calls f(...) protected. Gives true and f's results, or false and the error's message.
function Test.try(f, ...)
	local r = table.pack(pcall(f, ...))
	if r[1] then
		return table.unpack(r, 1, r.n)
	end
	return false, Test.message(r[2])
end

-- A pass and fail counter. check(name, ok, detail) counts one check and keeps a
-- "FAIL name: detail" note for the first max failures (10 by default; math.huge keeps
-- them all); it returns ok. note(line) keeps a line of its own among the notes.
-- report(label, extra) gives "label: N passed, M failed", then extra after a space when
-- given, then the notes, one per line.
function Test.checks(max: number?)
	local keep, kept = max or 10, 0
	local t = { passed = 0, failed = 0, notes = {} }
	function t.check(name: string, ok: any, detail: any?): boolean
		if ok then
			t.passed += 1
			return true
		end
		t.failed += 1
		if kept < keep then
			kept += 1
			table.insert(
				t.notes,
				"FAIL " .. name .. (if detail ~= nil then ": " .. tostring(detail) else "")
			)
		end
		return false
	end
	function t.note(line: string)
		table.insert(t.notes, line)
	end
	function t.report(label: string, extra: string?): string
		local lines = {
			`{label}: {t.passed} passed, {t.failed} failed` .. (if extra then " " .. extra else ""),
		}
		for _, n in t.notes do
			table.insert(lines, n)
		end
		if t.failed > kept then
			table.insert(lines, `({t.failed - kept} more failures not shown)`)
		end
		return table.concat(lines, "\n")
	end
	return t
end

-- A seeded generator that gives the same cases on every run. rand(n) gives a whole number
-- from 1 to n and pick(list) an element of list. It steps the C library's linear
-- congruential generator and uses the state's bits from 16 up; divisor 1 uses all of
-- them, as some older suites do.
function Test.random(seed: number, divisor: number?)
	local state, d = seed % 2147483648, divisor or 65536
	local function rand(n: number): number
		-- state * 1103515245 runs past 2^53, where a double rounds, so the multiplier is
		-- split as 16838 * 65536 + 20077 and each part's product is reduced while exact
		state = ((state * 16838) % 32768 * 65536 + state * 20077 + 12345) % 2147483648
		return (state // d) % n + 1
	end
	local function pick(list)
		return list[rand(#list)]
	end
	return rand, pick
end

-- A seeded generator for case i of a suite: the same (seed, i) gives the same values on
-- every run, whatever other cases ran, so any range of cases can run on its own. It steps
-- a 32-bit linear congruential generator; r.int takes the high bits of two steps, so it
-- covers ranges up to 2^42. Returns r:
--   r.u32()            a whole number from 0 to 2^32 - 1
--   r.int(lo, hi)      a whole number from lo to hi
--   r.chance(p)        true with probability p
--   r.pick(list)       an element of list
--   r.bytes(n)         a string of n random bytes
--   r.text(n, words)   words from the list joined by spaces, cut to at most n bytes of
--                      whole UTF-8 characters
function Test.seeded(seed: number, i: number)
	local TWO32 = 4294967296
	local s = (seed * 2654435761 + i * 40503) % TWO32
	local r = {}
	function r.u32(): number
		s = (s * 1664525 + 1013904223) % TWO32
		return s
	end
	function r.int(lo: number, hi: number): number
		-- an LCG's low bits repeat quickly
		return lo + ((r.u32() // 2048) * 2097152 + r.u32() // 2048) % (hi - lo + 1)
	end
	function r.chance(p: number): boolean
		return r.u32() / TWO32 < p
	end
	function r.pick(list)
		return list[r.int(1, #list)]
	end
	function r.bytes(n: number): string
		local parts = {}
		for k = 1, n, 4096 do
			local m = math.min(4096, n - k + 1)
			local t = table.create(m)
			for j = 1, m do
				t[j] = r.int(0, 255)
			end
			table.insert(parts, string.char(table.unpack(t, 1, m)))
		end
		return table.concat(parts)
	end
	function r.text(n: number, words: { string }): string
		local out, size = {}, 0
		while size < n do
			local w = r.pick(words)
			table.insert(out, w)
			size += #w + 1
		end
		local text = string.sub(table.concat(out, " "), 1, n)
		while not utf8.len(text) do
			text = string.sub(text, 1, -2)
		end
		return text
	end
	return r
end

-- The bytes of s in lowercase hex, two digits each; only the first max bytes when given.
function Test.hex(s: string, max: number?): string
	return Codec.hex(if max then string.sub(s, 1, max) else s)
end

-- describe, it and expect -------------------------------------------------------------

-- Text for a time in milliseconds: "12.3 ms".
local function ms(seconds: number): string
	return string.format("%.1f ms", seconds * 1000)
end

-- A run reads the Test functions it doesn't have of its own, except the deprecated
-- Test.report, which belongs to the module's own run. Frozen: every run shares it.
local RUN_MT = table.freeze({
	__index = function(_, k)
		if k == "report" then
			return nil
		end
		return Test[k]
	end,
})

-- A run of tests with its own counts, and the controls of whoever runs it. The run has
-- describe, it, check, skip, spawn and later, which count into it alone, so two runs never mix,
-- and every other Test function. Each it is timed with os.clock().
local function newRun()
	local run = setmetatable({}, RUN_MT)
	local control = {}
	local path, passed, failures, waits, onDone = {}, 0, {}, 0, {}
	local skips = {} -- "describe > name: reason" for each skip
	local times = {} -- { name, seconds } for each it, in the order they ran
	local started = os.clock()
	-- whether control.close was called, and run.spawn's tasks that haven't returned
	local closed = false
	local tasks: { [thread]: true } = {}

	local function open()
		if closed then
			error("the run has ended", 3)
		end
	end
	-- pause runs at the start and end of each it and describe that isn't inside an it: the
	-- points where Helpers.test may wait for the next tick. inIt counts the its running now.
	local pause: (() -> ())? = nil
	local inIt = 0

	local function point()
		if pause and inIt == 0 then
			pause()
		end
	end

	-- Sets the function that runs at those points, or nil for none. Helpers.test uses it.
	function control.onPause(fn: (() -> ())?)
		pause = fn
	end

	-- Runs fn with name added to the path that it and report show. A raise in fn outside an
	-- it counts as one failure.
	function run.describe(name: string, fn: () -> ())
		open()
		point()
		table.insert(path, name)
		local ok, e = pcall(fn)
		if not ok then
			table.insert(failures, table.concat(path, " > ") .. ": " .. Test.message(e))
		end
		table.remove(path)
		point()
	end

	-- Runs one test: fn passes unless it raises, as a failed expect does. Counts it under
	-- the describe path, keeps its time, and goes on either way.
	function run.it(name: string, fn: () -> ())
		local where = table.clone(path)
		table.insert(where, name)
		local label = table.concat(where, " > ")
		open()
		point()
		inIt += 1
		local t0 = os.clock()
		local ok, e = pcall(fn)
		local took = os.clock() - t0
		inIt -= 1
		table.insert(times, { label, took })
		if ok then
			passed += 1
		else
			table.insert(failures, `{label}: {Test.message(e)} ({ms(took)})`)
		end
		point()
	end

	-- Counts one check without a function: a pass when ok is truthy, else a failure named
	-- name (under the describe path), with detail after it when given. Returns ok.
	function run.check(name: string, ok: any, detail: any?): any
		open()
		if ok then
			passed += 1
			return ok
		end
		local where = table.clone(path)
		table.insert(where, name)
		table.insert(
			failures,
			table.concat(where, " > ") .. (if detail ~= nil then ": " .. tostring(detail) else "")
		)
		return ok
	end

	-- Counts one test as skipped, neither passed nor failed: for a test that can't run here,
	-- such as one that needs another world. name goes under the describe path, with reason
	-- after it when given.
	function run.skip(name: string, reason: string?)
		open()
		local where = table.clone(path)
		table.insert(where, name)
		table.insert(
			skips,
			table.concat(where, " > ") .. (if reason ~= nil then ": " .. tostring(reason) else "")
		)
	end

	-- The skip lines so far.
	function control.skips(): { string }
		return table.clone(skips)
	end

	-- The passed count, the failed count and the failure lines so far.
	function control.counts(): (number, number, { string })
		return passed, #failures, table.clone(failures)
	end

	-- The seconds since the run began, and each it's { "describe > it", seconds },
	-- slowest first.
	function control.times(): (number, { { any } })
		local list = table.clone(times)
		table.sort(list, function(x, y)
			return x[2] > y[2]
		end)
		return os.clock() - started, list
	end

	-- Marks the run as waiting for later ticks and returns done, to call once when that
	-- work ends. Helpers.test reports the run only when every done has been called.
	function run.later(): () -> ()
		open()
		waits += 1
		local called = false
		return function()
			if called then
				return
			end
			called = true
			waits -= 1
			if waits == 0 then
				local fns = onDone
				onDone = {}
				for _, f in fns do
					f()
				end
			end
		end
	end

	-- Runs fn(...) in a task that the run waits for: a raise in it counts as one failure,
	-- and the run ends when it returns.
	function run.spawn(fn: (...any) -> (), ...)
		local done = run.later()
		local args = table.pack(...)
		local th = task.spawn(function()
			local ok, e = pcall(fn, table.unpack(args, 1, args.n))
			tasks[coroutine.running()] = nil
			if not ok and not closed then
				run.check("task", false, Test.message(e))
			end
			done()
		end)
		if coroutine.status(th) ~= "dead" then
			tasks[th] = true
		end
	end

	-- Whether th is a task of run.spawn's that hasn't returned.
	function control.owns(th: thread): boolean
		return tasks[th] == true
	end

	-- Ends the run: cancels run.spawn's tasks that haven't returned, and from then on
	-- describe, it, check, spawn and later raise "the run has ended". Helpers.test calls it
	-- once it has the summary.
	function control.close()
		if closed then
			return
		end
		closed = true
		local me = coroutine.running()
		for th in tasks do
			if th ~= me then
				pcall(task.cancel, th)
			end
		end
		table.clear(tasks)
	end

	-- Whether a later is still waiting.
	function control.waiting(): boolean
		return waits > 0
	end

	-- Calls fn once no later is waiting: now if none is.
	function control.whenDone(fn: () -> ())
		if waits == 0 then
			fn()
		else
			table.insert(onDone, fn)
		end
	end

	-- Prints (with print, or the given function) "<n> passed, <m> failed" and each failure
	-- as "describe > it: message", one per line, then starts the counts again. Returns the
	-- passed and failed counts.
	function control.report(out: ((string) -> ())?): (number, number)
		local p, f = passed, #failures
		local head = `{p} passed, {f} failed`
		if #skips > 0 then
			head ..= `, {#skips} skipped`
		end
		local lines = { head }
		for _, x in failures do
			table.insert(lines, x)
		end
		for _, x in skips do
			table.insert(lines, "skipped " .. x)
		end
		passed, failures, skips, path, times, started = 0, {}, {}, {}, {}, os.clock()
		local emit = out or print
		emit(table.concat(lines, "\n"))
		return p, f
	end

	return run, control
end

-- A run of tests, and its controls: control.counts, times, report, waiting, whenDone,
-- owns, close and onPause. Deprecated: the run itself has the controls too, for scripts
-- that called them on it; the run that Helpers.test hands to tests doesn't.
function Test.new()
	local run, control = newRun()
	for k, f in control do
		run[k] = f
	end
	return run, control
end

-- Deprecated: Test.describe, Test.it, Test.check and Test.report count into one run the
-- module keeps for every caller; a script makes its own with Test.new() instead. The run is
-- a local, made on first use: the game freezes a required module's table.
local default = nil
local function defaultRun()
	if default == nil then
		default = Test.new()
	end
	return default
end
function Test.describe(name: string, fn: () -> ())
	defaultRun().describe(name, fn)
end
function Test.it(name: string, fn: () -> ())
	defaultRun().it(name, fn)
end
function Test.check(name: string, ok: any, detail: any?): any
	return defaultRun().check(name, ok, detail)
end
function Test.report(out: ((string) -> ())?): (number, number)
	return defaultRun().report(out)
end

local function same(a, b): boolean
	return a == b or (a ~= a and b ~= b)
end

local function matchers(received, negate: boolean)
	local m = {}
	local function check(name: string, ok: boolean, want: string)
		if ok == negate then
			local label = if negate then "never." .. name else name
			error(
				`{label}: expected {if negate then "not " else ""}{want}, received {Test.show(
					received
				)}`,
				0
			)
		end
	end
	function m.toBe(x)
		check("toBe", same(received, x), Test.show(x))
	end
	function m.toEqual(x)
		check("toEqual", Test.eq(received, x), Test.show(x))
	end
	function m.toBeNil()
		check("toBeNil", received == nil, "nil")
	end
	function m.toBeTruthy()
		check("toBeTruthy", not not received, "a truthy value")
	end
	function m.toBeFalsy()
		check("toBeFalsy", not received, "a falsy value")
	end
	-- within half of 10^-digits (digits defaults to 2)
	function m.toBeCloseTo(x: number, digits: number?)
		local d = digits or 2
		local ok = type(received) == "number" and math.abs(received - x) < 10 ^ -d / 2
		check("toBeCloseTo", ok, `{Test.show(x)} to {d} digits`)
	end
	-- a substring of a string, or an element of a list (compared as toBe does)
	function m.toContain(x)
		local ok = false
		if type(received) == "string" then
			ok = string.find(received, x, 1, true) ~= nil
		elseif type(received) == "table" then
			for _, v in received do
				if same(v, x) then
					ok = true
					break
				end
			end
		end
		check("toContain", ok, "to contain " .. Test.show(x))
	end
	function m.toHaveLength(n: number)
		local ok = (type(received) == "string" or type(received) == "table") and #received == n
		check("toHaveLength", ok, "length " .. n)
	end
	-- received is a function that must raise; with text, its message must contain it
	function m.toThrow(text: string?)
		local ok, e = pcall(received)
		local msg = if ok then nil else Test.message(e)
		local good = not ok and (text == nil or string.find(msg, text, 1, true) ~= nil)
		local want = if text then "a raise containing " .. Test.show(text) else "a raise"
		if good == negate then
			local got = if ok then "no raise" else "a raise of " .. Test.show(msg)
			error(
				`{if negate then "never.toThrow" else "toThrow"}: expected {if negate
					then "not "
					else ""}{want}, received {got}`,
				0
			)
		end
	end
	return m
end

-- expect(value).toBe(x) and the other matchers raise when they don't hold; .never
-- negates one, as in expect(x).never.toBe(y).
function Test.expect(value)
	local m = matchers(value, false)
	m.never = matchers(value, true)
	return m
end

return Test
