--!nonstrict
-- The Cron Trigger gates. Each trigger keeps the next time its schedule fires, in a heap
-- ordered by that time; a task that runs every tick fires Exec Out on every trigger whose
-- time has come, once, and then works out its next time from the one it just fired, so a
-- busy tick fires the missed times on the ticks after it, one per tick. At most
-- settings().firesPerTick triggers fire in one tick; the others fire on the ticks after it,
-- earliest first. A trigger that is settings().catchUpSeconds behind starts again from the
-- current time instead. The settings come from the Date Time Limits rule (see rule.luau).
-- A tick in which no trigger is due and no input changed looks at the top of the heap only.
--
-- Triggers are found through their components' Attached events, which the game also
-- replays for existing components when scripts load or reload; a Detached event takes the
-- trigger out of the heap. Inputs are read again after an Execute event (a wired input
-- changed) or a Changed event (a script or the gate's settings wrote one); a change of
-- schedule or zone starts the count from the current time. Working out next times goes
-- first and reading inputs second, within settings().triggerSeconds per tick and what
-- lib_helpers' shared time pool has left; triggers past it wait for the next tick, oldest
-- first. While inputs wait, next times get at most PLAN_SHARE of the tick's time before
-- the inputs get theirs, so triggers that fire every second can't keep input changes from
-- being read. Each queue holds a trigger once, so triggers whose inputs change every tick
-- can't keep the others from firing. For owners lib_helpers calls restricted, each input
-- text is at most RESTRICTED_TEXT bytes.
--
-- A trigger whose Enabled input is off has no next time: it never fires and shows Next 0,
-- with Error and Failed still saying whether its schedule and zone are valid. When it
-- turns on, its schedule counts from that time, so the times it missed while off are
-- skipped. A trigger due to fire whose Enabled turned off before its inputs were read
-- again doesn't fire.

local Specs = require("../define/trigger_specs")
local Time = require("./time")
local Cron = require("./cron")

local function settings()
	return require("./rule")()
end

local KINDS = {}
for _, g in Specs do
	KINDS[g.id] = true
end

-- A set of triggers with state of its own; the module is one, and Triggers.new() makes
-- another that shares nothing with it, for tests.
local function new()
	local Triggers = {}

	-- os.time, unless a test sets another clock
	Triggers.clock = os.time
	-- a test hook: called with the component and the fire time after each fire
	Triggers.onFire = nil :: ((any, number) -> ())?

	local Helpers, str
	-- from useHelpers: the triggers' share of lib_helpers' time pool (nil in tests)
	local share

	-- bytes of an input text, for owners lib_helpers calls restricted
	Triggers.RESTRICTED_TEXT = 256
	local RESTRICTED_MESSAGE = `Each input is at most {Triggers.RESTRICTED_TEXT} bytes `
		.. "for owners without the Bypass Applicator Limits permission"
	-- what Error says when the reason can't be written as it is
	local UNWRITABLE_MESSAGE = "The schedule or zone is not valid"
	-- the part of a tick's trigger time next times may use while inputs wait to be read
	local PLAN_SHARE = 0.75

	-- component -> state (kept off the module table, which another script's require would
	-- freeze along with everything it holds)
	local states = setmetatable({}, { __mode = "k" })

	-- A queue of triggers, oldest first: items[head] to items[tail].
	local function newQueue()
		return { items = {}, head = 1, tail = 0 }
	end

	-- the triggers whose inputs need reading, and those whose next time needs working out
	local reads = newQueue()
	local plans = newQueue()
	-- { at = time, c = component, i = index }, a min-heap on at holding one entry per
	-- trigger with a next time
	local heap = {}

	local function put(e, i: number)
		heap[i] = e
		e.i = i
	end

	local function siftUp(i: number)
		local e = heap[i]
		while i > 1 do
			local p = i // 2
			local q = heap[p]
			if q.at <= e.at then
				break
			end
			put(q, i)
			i = p
		end
		put(e, i)
	end

	local function siftDown(i: number)
		local n = #heap
		local e = heap[i]
		while true do
			local l = i * 2
			if l > n then
				break
			end
			local r = l + 1
			local m = if r <= n and heap[r].at < heap[l].at then r else l
			if heap[m].at >= e.at then
				break
			end
			put(heap[m], i)
			i = m
		end
		put(e, i)
	end

	local function pop()
		local top = heap[1]
		local last = table.remove(heap)
		if #heap > 0 then
			put(last, 1)
			siftDown(1)
		end
		top.i = nil
		return top
	end

	-- takes st's entry out of the heap
	local function unschedule(st)
		local e = st.entry
		st.entry = nil
		local i = e and e.i
		if not i then
			return
		end
		e.i = nil
		local last = table.remove(heap)
		if last ~= e then
			put(last, i)
			siftDown(i)
			siftUp(last.i)
		end
	end

	local function schedule(c, st)
		unschedule(st)
		local e = { at = st.next, c = c, i = #heap + 1 }
		st.entry = e
		heap[e.i] = e
		siftUp(e.i)
	end

	local function forget(c)
		local st = states[c]
		if st then
			unschedule(st)
			states[c] = nil
		end
	end

	local function message(err): string
		if type(err) == "table" and type(err.message) == "string" then
			return err.message
		end
		return tostring(err)
	end

	-- The input texts of c: Expression and Zone, or the six fields (Second last, as
	-- Cron.fromFields takes them) and Zone.
	local function readInputs(c, kind: string): { string }
		if kind == "cron_trigger" then
			return { str(c.Expression), str(c.Zone) }
		end
		return {
			str(c.Minute),
			str(c.Hour),
			str(c.DayOfMonth),
			str(c.Month),
			str(c.DayOfWeek),
			str(c.Second),
			str(c.Zone),
		}
	end

	-- Whether c's Enabled input is on; a missing value counts as on.
	local function enabled(c): boolean
		return c.Enabled ~= false
	end

	-- Whether two input lists hold the same texts, compared one field at a time.
	local function sameInputs(a: { string }?, b: { string }): boolean
		if a == nil or #a ~= #b then
			return false
		end
		for i, v in b do
			if a[i] ~= v then
				return false
			end
		end
		return true
	end

	-- err as a string field can hold it (echoed cron text or zone names can hold bytes
	-- that aren't UTF-8)
	local function errorText(err: string): string
		return Helpers.fieldText(err)
	end

	-- Writes Next, Error and Failed, each on its own so a refused write leaves the others right.
	local function show(c, st)
		pcall(Helpers.set, c, "Next", st.next or 0)
		if not pcall(Helpers.set, c, "Error", errorText(st.err)) then
			pcall(Helpers.set, c, "Error", UNWRITABLE_MESSAGE)
		end
		pcall(Helpers.set, c, "Failed", st.err ~= "")
	end

	local function push(q, c)
		q.tail += 1
		q.items[q.tail] = c
	end

	local function waiting(q): boolean
		return q.head <= q.tail
	end

	-- The next live trigger in q whose flag is set, or nil when none is.
	local function take(q, flag: string): (any, any)
		local items = q.items
		while q.head <= q.tail do
			local c = items[q.head]
			items[q.head] = nil
			q.head += 1
			local st = states[c]
			if st and st[flag] then
				st[flag] = false
				if c.alive then
					return c, st
				end
				forget(c)
			end
		end
		return nil, nil
	end

	-- moves q's items to the front once enough of it was used
	local function compact(q)
		if q.head > q.tail then
			q.head, q.tail = 1, 0
		elseif q.head > 1024 then
			local items, n = {}, 0
			for i = q.head, q.tail do
				n += 1
				items[n] = q.items[i]
			end
			q.items, q.head, q.tail = items, 1, n
		end
	end

	local function needPlan(c, st)
		st.pending = true
		if not st.planQueued then
			st.planQueued = true
			push(plans, c)
		end
	end

	local function needRead(c, st)
		if not st.readQueued then
			st.readQueued = true
			push(reads, c)
		end
	end

	-- Whether an input is longer than restricted owners may use and c's owner is restricted.
	local function tooLong(c, inputs: { string }): boolean
		for _, v in inputs do
			if #v > Triggers.RESTRICTED_TEXT then
				return Helpers.restricted(c) == true
			end
		end
		return false
	end

	-- (re)reads the inputs; a new schedule or zone, or Enabled turning on, counts from now
	local function refresh(c, st, now: number)
		local inputs = readInputs(c, st.kind)
		local on = enabled(c)
		if on == st.enabled and sameInputs(st.inputs, inputs) then
			return
		end
		unschedule(st)
		st.inputs, st.enabled = inputs, on
		st.schedule, st.next, st.pending = nil, nil, false
		if tooLong(c, inputs) then
			-- not kept, so the long texts aren't held; the next change reads them again
			st.inputs = nil
			st.err = RESTRICTED_MESSAGE
			show(c, st)
			return
		end
		local ok, err = pcall(function()
			local zone = inputs[#inputs]
			Time.zone(zone)
			st.zone = zone
			local expression = if st.kind == "cron_trigger"
				then inputs[1]
				else Cron.fromFields(
					inputs[1],
					inputs[2],
					inputs[3],
					inputs[4],
					inputs[5],
					inputs[6]
				)
			st.schedule = Cron.parse(expression)
		end)
		if not ok then
			st.err = message(err)
			show(c, st)
			return
		end
		st.err = ""
		if not on then
			show(c, st)
			return
		end
		st.from = now
		needPlan(c, st)
	end

	-- works out st.next from st.from
	local function plan(c, st)
		st.pending = false
		local ok, v = pcall(Cron.next, st.schedule, st.from, st.zone)
		if ok then
			st.next, st.err = v, ""
			schedule(c, st)
		else
			st.next, st.err = nil, message(v)
		end
		show(c, st)
	end

	-- Runs fn(...) for trigger c and charges its time to c's owner in the shared pool;
	-- returns the seconds charged.
	local function measured(c, fn, ...)
		if not share then
			fn(...)
			return 0
		end
		local t = os.clock()
		fn(...)
		local dt = os.clock() - t
		share:spend(dt, if Helpers.ownerOf then Helpers.ownerOf(c) else nil)
		return dt
	end

	local function planIfPending(c, st)
		if st.pending and st.schedule then
			plan(c, st)
		end
	end

	function Triggers.tick()
		local start = os.clock()
		local now = Triggers.clock()
		local catchUp = settings().catchUpSeconds
		local maxFires = settings().firesPerTick or 1000
		local fired = 0
		while heap[1] and heap[1].at <= now and fired < maxFires do
			local e = pop()
			local c = e.c
			local st = states[c]
			if st and st.entry == e then
				st.entry = nil
				if c.alive and not enabled(c) then
					-- turned off since its inputs were last read: the read that follows
					-- shows it, and turning it on again counts from that time
					st.next, st.inputs = nil, nil
					needRead(c, st)
				elseif c.alive then
					local at = st.next
					c.ExecOut = true
					fired += 1
					if Triggers.onFire then
						Triggers.onFire(c, at)
					end
					st.from = if now - at >= catchUp then now else at
					st.next = nil
					needPlan(c, st)
				else
					forget(c)
				end
			end
		end
		if not waiting(plans) and not waiting(reads) then
			if share and fired > 0 then
				share:spend(os.clock() - start)
			end
			return
		end
		local limit = settings().triggerSeconds
		local allowed = if share then math.min(limit, share:left()) else limit
		local spent = 0
		local t0 = os.clock()
		local function planFor(budget: number)
			while os.clock() - t0 < budget do
				local c, st = take(plans, "planQueued")
				if not c then
					break
				end
				spent += measured(c, planIfPending, c, st)
			end
		end
		-- next times first, so a flood of input changes can't keep fired triggers waiting,
		-- but leaving the inputs a part of the tick
		planFor(if waiting(reads) then allowed * PLAN_SHARE else allowed)
		while os.clock() - t0 < allowed do
			local c, st = take(reads, "readQueued")
			if not c then
				break
			end
			spent += measured(c, refresh, c, st, now)
		end
		planFor(allowed)
		compact(plans)
		compact(reads)
		if share then
			share:spend(os.clock() - start - spent)
			if not waiting(plans) and not waiting(reads) then
				share:release()
			end
		end
	end

	local ticker = nil
	local subs = {}

	local function track(c, kind: string)
		local st = states[c]
		if not st then
			st = { kind = kind, inputs = nil, err = "" }
			states[c] = st
		end
		needRead(c, st)
		if ticker then
			ticker:ensure()
		end
	end

	-- Sets the lib_helpers API the triggers use (start does this; tests pass a stand-in).
	function Triggers.useHelpers(helpers)
		Helpers = helpers
		str = Helpers.str
		share = if Helpers.share
			then Helpers.share("lib_datetime:triggers", {
				seconds = function()
					return settings().triggerSeconds
				end,
			})
			else nil
	end

	-- Forgets every trigger (for tests that make their own).
	function Triggers.reset()
		table.clear(states)
		reads, plans, heap = newQueue(), newQueue(), {}
	end

	-- Hooks the trigger components and starts the tick task; safe to call again.
	function Triggers.start(helpers)
		Triggers.useHelpers(helpers)
		for _, s in subs do
			pcall(function()
				s:Disconnect()
			end)
		end
		subs = {}
		-- a wired input changed (Execute), or a script or the settings wrote one (Changed)
		local function changed(ev)
			local c = ev.component
			local st = states[c]
			if st then
				needRead(c, st)
			end
		end
		for id in KINDS do
			local T = assert(
				Content.Component.Get("lib_datetime:" .. id),
				"no component lib_datetime:" .. id
			)
			table.insert(
				subs,
				T.Attached:Observe(function(ev)
					track(ev.component, id)
				end)
			)
			table.insert(
				subs,
				T.Detached:Observe(function(ev)
					forget(ev.component)
				end)
			)
			table.insert(subs, T.Changed:Observe(changed))
			table.insert(subs, T.Execute:Observe(changed))
		end
		if ticker then
			ticker:stop()
		end
		ticker = Helpers.ticker(Triggers.tick)
		ticker:start()
	end

	-- Starts tracking c, a trigger component, at once (for tests).
	function Triggers.track(c, kind: string)
		track(c, kind)
	end

	-- Stops tracking c, as its Detached event does (for tests).
	function Triggers.untrack(c)
		forget(c)
	end

	-- How many triggers wait in the heap for their next time (for tests).
	function Triggers.scheduled(): number
		return #heap
	end
	return Triggers
end

local Triggers = new()
Triggers.new = new

return Triggers
