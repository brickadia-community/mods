--!nonstrict
-- The gate runner. Each gate's call reads its inputs and returns its outputs by field
-- name, plus an optional list of { variable, value } writes for wired Array Vars and Map
-- Vars. The runner writes the outputs (only those that changed, string outputs as a string
-- field takes them), puts the reason in Error when the call fails, sets Failed, and fires
-- Exec Out once per run, failed or not. A call that raises an error with a position (a
-- fault in the call) also logs it, repeats folded.
--
-- Exec gates run only on a pulse to Exec: the game also calls a gate's Execute handler
-- with Exec low when the gate is placed and when a script outside the handler writes one
-- of its outputs. Pure gates run when an input changed since their last run.
--
-- Variable writes are structural changes, which the game refuses inside an Execute
-- handler, so a run that returns writes makes them, with its outputs and Exec Out, on
-- the next tick. Each run of a gate gets the next number, and a deferred step whose
-- run is no longer the newest does nothing.
--
-- With a time budget (tickSeconds), gates past it in one tick wait for the next tick; a
-- pure gate waits once and keeps its old outputs until it runs. The budget is a share of
-- the pool all mods draw on (see share.luau), and the runner's own work for a gate (its
-- output writes, its Var writes on the next tick, a failure) counts in it with the call,
-- as does the tick task's own work. Waiting gates queue per owner, and the owner that used
-- the least time lately goes next (a heap orders them), so an owner whose gates take long
-- can't hold back one whose gates are quick. An exec gate pulsed again while it waits still
-- runs once. Gate calls that the tick task's runs set off wait for their turn in the same
-- task.
--
-- A call can also finish later: it makes a run with kit:later(c), returns it, and calls
-- run:finish once its work is done, from a task, which can wait for time with run:wait and
-- bill its work with run:slice. The outputs, Var writes and Exec Out then come as if the
-- call had returned them. A Busy output is true while such a run works. A new run of the
-- gate stops the older one, which then does nothing; a runner made again for the same mod
-- and gates (a script reload) fails the runs the old one left.

local Budget = require("./budget")
local Config = require("./config")
local Handle = require("./handle")
local Log = require("./log")
local Owner = require("./owner")
local Share = require("./share")
local Spec = require("../define/spec")
local Text = require("./text")
local Ticker = require("./ticker")

local Kit = {}
Kit.__index = Kit

-- what a runner's handle shows
local KIT_NAMES = {
	"start",
	"stop",
	"var",
	"later",
	"canLater",
	"dropGone",
	"running",
	"runGate",
	"queued",
	"queuedBy",
	"share",
}

-- The deferred gate runs still working, by runner key (the mod id and its gate ids): each
-- entry is the table of the newest runner made for that key, so a runner made again after
-- a reload finds the runs the one before it left behind, and ends them, while two runners
-- of one mod with different gates leave each other's runs alone.
local Pending = {
	byKey = {} :: { [string]: { [any]: any } },
}

local DEFAULT_WAITING = 10000
-- the most runs one call of dropGone looks at
local DROP_STEP = 256
-- each tick keeps this part of the time an owner used, for the turns of waiting gates
local USED_DECAY = 0.5
-- the least time a run counts for in the turns, so owners with very quick gates still take
-- turns
local MIN_USED = 1e-6
local RELOAD_MESSAGE = "The run was stopped by a script reload"
-- what Error says when the reason can't be written
local UNWRITABLE_MESSAGE = "The run failed, and its reason couldn't be written to Error"
local BAD_WRITES_MESSAGE =
	"The gate returned Var writes that aren't a list of { variable, value } pairs"
-- the most of a raised error that goes in the log
local LOG_BYTES = 500

-- where raised errors are logged (tests replace it)
Kit.log = Log.logger()

-- a run that finishes after its call returned
local Later = {}
Later.__index = Later

-- Writes a field only when its value changed; integer fields compare as numbers.
-- Returns whether it wrote.
function Kit.set(c, name: string, v: any): boolean
	local now: any = c[name]
	if typeof(now) == "integer" then
		now = integer.tonumber(now)
	end
	local want = v
	if typeof(want) == "integer" then
		want = integer.tonumber(want)
	end
	if now ~= want then
		c[name] = v
		return true
	end
	return false
end

local fieldText = Text.fieldText
Kit.fieldText = fieldText

-- error values: strings, or tables with a message string; nil means no reason
local function defaultMessage(err): string
	if err == nil then
		return ""
	end
	return Text.message(err)
end

export type Options = {
	mod: string,
	-- the mod's name for players, in the default busy messages (default mod)
	name: string?,
	specs: { any },
	-- gate id -> call(component); returns outputs (or nil) and writes, or false and a reason
	run: { [string]: (any) -> (any, any) },
	-- whether gates whose spec has no exec flag are exec gates (as in the definer)
	exec: boolean?,
	-- runs before every call, inside its pcall
	before: (() -> ())?,
	-- turns an error value into the Error text
	message: ((any) -> string)?,
	-- when true, a failed run leaves the outputs as they were instead of writing defaults
	keepOutputs: boolean?,
	-- whether a failed run leaves this variable as it is instead of emptying it, for
	-- variables that hold data of their own, such as a table's storage
	keepVar: ((any) -> boolean)?,
	-- seconds of call time all of this mod's gates may use in one tick (a number or a
	-- function returning one); nil runs every gate at once
	tickSeconds: (number | () -> number)?,
	-- most exec gates that may wait for time; more fail with busyMessage. Pure gates don't
	-- count here
	maxWaiting: number?,
	busyMessage: string?,
	-- most exec gates of one owner that may wait for time (default settings.ownerWaiting);
	-- more of that owner's fail with ownerBusyMessage
	maxOwnerWaiting: number?,
	-- most pure gates of one owner that may wait for time (default
	-- settings.ownerPureWaiting); more of that owner's fail with ownerBusyMessage
	maxOwnerPureWaiting: number?,
	ownerBusyMessage: string?,
	-- most runs made by later() of one owner that may work at once (default
	-- settings.ownerRunning), or a function of the owner giving it; a call past it fails
	-- with ownerRunningMessage
	maxOwnerRunning: (number | (number?) -> number)?,
	ownerRunningMessage: string?,
	-- the mod's part of the shared pool when it is hungry, relative to other mods
	weight: number?,
	-- the share of the pool to draw on (default the share named after mod)
	share: any?,
}

-- A limit: value when it is a number, what value(owner) gives when it is a function, else
-- the server setting.
local function limitOf(value: any, setting: string): (number?) -> number
	return function(owner: number?)
		if type(value) == "number" then
			return value
		elseif type(value) == "function" then
			local n = value(owner)
			if type(n) == "number" then
				return n
			end
		end
		return Config.number(setting)
	end
end

local function shareFor(options: Options, shareOptions)
	local given = options.share
	if given then
		local s = Handle.unwrap(given)
		return s.pool:get(s.mod, shareOptions)
	end
	return Share.get(options.mod, shareOptions)
end

-- The gates of one kind (exec or pure) waiting for time: which are due, how many each owner
-- has waiting, and how many in all.
local function waitList(limit: () -> number)
	return { due = setmetatable({}, { __mode = "k" }), byOwner = {}, count = 0, limit = limit }
end

-- Waiting owners' queues in a heap: the owner whose gates used the least time lately on top,
-- the one that started waiting first among equals. q.at is a queue's place in the heap.
local function before(used, a, b): boolean
	local ua, ub = used[a.owner] or 0, used[b.owner] or 0
	if ua ~= ub then
		return ua < ub
	end
	return a.seq < b.seq
end

local function siftUp(heap, used, i: number)
	local q = heap[i]
	while i > 1 do
		local p = i // 2
		local pq = heap[p]
		if not before(used, q, pq) then
			break
		end
		heap[i] = pq
		pq.at = i
		i = p
	end
	heap[i] = q
	q.at = i
end

local function siftDown(heap, used, i: number)
	local n = #heap
	local q = heap[i]
	while true do
		local l = i * 2
		if l > n then
			break
		end
		local r = l + 1
		local child = if r <= n and before(used, heap[r], heap[l]) then r else l
		local cq = heap[child]
		if not before(used, cq, q) then
			break
		end
		heap[i] = cq
		cq.at = i
		i = child
	end
	heap[i] = q
	q.at = i
end

local function heapPush(heap, used, q)
	heap[#heap + 1] = q
	siftUp(heap, used, #heap)
end

local function heapPop(heap, used)
	local n = #heap
	local top, last = heap[1], heap[n]
	heap[n] = nil
	top.at = nil
	if n > 1 then
		heap[1] = last
		siftDown(heap, used, 1)
	end
	return top
end

function Kit.new(options: Options)
	local self = setmetatable({}, Kit)
	local name = if type(options.name) == "string" and options.name ~= ""
		then options.name
		else options.mod
	self.mod = options.mod
	self.run = options.run
	self.before = options.before
	self.message = options.message or defaultMessage
	self.keepOutputs = options.keepOutputs == true
	self.keepVar = options.keepVar
	self.gates = {}
	local ids = {}
	for _, g in options.specs do
		local info = {
			id = g.id,
			exec = Spec.isExec(g, options.exec),
			failed = Spec.hasFailed(g, options.exec),
			outputs = {},
			inputs = {},
			vars = {},
			-- the Var Ref ports a failed run empties: all but the read-only ones
			clears = {},
			hasError = false,
			hasBusy = false,
		}
		for _, p in Spec.ports(g) do
			if p.output then
				table.insert(info.outputs, p)
				if p.name == "Error" then
					info.hasError = true
				elseif p.name == "Busy" then
					info.hasBusy = true
				end
			else
				table.insert(info.inputs, p.name)
				if Spec.VARS[p.kind] then
					table.insert(info.vars, p)
					if not p.readOnly then
						table.insert(info.clears, p)
					end
				end
			end
		end
		assert(self.run[g.id], "no call for gate " .. g.id)
		self.gates[g.id] = info
		table.insert(ids, g.id)
	end
	table.sort(ids)
	self.key = options.mod .. "\0" .. table.concat(ids, "\0")
	self.runs = setmetatable({}, { __mode = "k" })
	self.lastInputs = setmetatable({}, { __mode = "k" })
	-- gate -> its run made by later() that is still working
	self.pending = {}
	self.pendingCount = 0
	-- owner -> runs made by later() still working
	self.runningBy = {}
	self.maxOwnerRunning = limitOf(options.maxOwnerRunning, "ownerRunning")
	self.ownerRunningMessage = options.ownerRunningMessage
		or ("This owner has too many " .. name .. " gates working at once")
	self.orphans = Pending.byKey[self.key]
	Pending.byKey[self.key] = self.pending
	-- the Execute hooks while started
	self.hooks = nil
	local seconds = options.tickSeconds
	if seconds ~= nil then
		self.tickSeconds = if type(seconds) == "function"
			then seconds
			else function()
				return seconds
			end
		self.maxWaiting = options.maxWaiting or DEFAULT_WAITING
		self.busyMessage = options.busyMessage
			or ("Too many " .. name .. " gates are waiting for time this tick")
		self.ownerBusyMessage = options.ownerBusyMessage
			or ("This owner has too many " .. name .. " gates waiting for time")
		self.waitExec = waitList(limitOf(options.maxOwnerWaiting, "ownerWaiting"))
		self.waitPure = waitList(limitOf(options.maxOwnerPureWaiting, "ownerPureWaiting"))
		-- owner -> { items, head, tail, owner, seq, at }, and the waiting owners' heap
		self.queues = {}
		self.heap = {}
		self.seq = 0
		-- the gates waiting, of both kinds
		self.count = 0
		-- owner -> seconds its gates used lately, less USED_DECAY each tick, for the turns;
		-- usedFrame: the tick they are for
		self.used = {}
		self.usedFrame = nil
		-- while the tick task runs the waiting gates: the time billed to owners in it
		self.ticking = false
		self.tickBilled = 0
		self.ticker = Ticker.new(function()
			self:tick()
		end, { frame = Budget.frame })
		self.share = shareFor(options, {
			seconds = self.tickSeconds,
			weight = options.weight,
			waiting = function()
				return self.count
			end,
		})
	else
		-- not budgeted: its gates never wait, but their time counts in the pool and stats
		self.share = shareFor(options, {})
	end
	return Handle.of(self, KIT_NAMES)
end

-- The variable wired to a Var Ref port of the gate being run, or nil when nothing is
-- wired. Errors when the wire comes from the wrong kind of variable. Call it from a
-- gate's call.
function Kit:var(c, name: string)
	local info = assert(self.current, "Kit:var is only for gate calls")
	for _, p in info.vars do
		if p.name == name then
			return self:varOf(c, p)
		end
	end
	error("no Var Ref port " .. name, 2)
end

function Kit:varOf(c, p)
	local v = c[p.name]
	if v == nil then
		return nil
	end
	local kind = Spec.VARS[p.kind]
	local name = tostring(v.type and v.type.name or "")
	if not string.find(name, kind .. "$") then
		error(
			p.display
				.. " must be wired to "
				.. (if kind == "ArrayVar" then "an Array Var Ref" else "a Map Var Ref"),
			0
		)
	end
	return v
end

-- writes Error: text, or a fixed message when the field refuses text
local function setError(c, text: string)
	if not pcall(Kit.set, c, "Error", text) then
		pcall(Kit.set, c, "Error", UNWRITABLE_MESSAGE)
	end
end

-- after a failed run: every output's spec default, Error from text and Busy false, each
-- written on its own so one refused write doesn't keep the others' old values. An output
-- without a default keeps its value.
local function setFailedOutputs(c, info, text: string)
	for _, p in info.outputs do
		if p.name == "Error" then
			setError(c, text)
		elseif p.name == "Busy" then
			pcall(Kit.set, c, "Busy", false)
		elseif p.default ~= nil then
			pcall(Kit.set, c, p.name, p.default)
		end
	end
end

-- writes every output: values, else the spec default, Error from err, and Busy false.
-- String outputs go through fieldText; an output with neither a value nor a default keeps
-- its value.
local function setOutputs(c, info, values, err: string)
	for _, p in info.outputs do
		local v = values[p.name]
		if v == nil then
			v = p.default
		end
		if p.name == "Error" then
			v = err
		elseif p.name == "Busy" then
			v = false
		elseif p.kind == "string" and type(v) == "string" then
			v = fieldText(v)
		end
		if v ~= nil then
			Kit.set(c, p.name, v)
		end
	end
end

-- Brings the time owners used lately up to tick f (default this tick): each tick keeps
-- USED_DECAY of it. Every owner's time shrinks by the same part, so the heap keeps its order.
function Kit:decayUsed(f: number?)
	f = f or Budget.frame()
	local last = self.usedFrame
	if last == f then
		return
	end
	self.usedFrame = f
	local keep = if last and f > last then USED_DECAY ^ (f - last) else 0
	local used = self.used
	for o, v in used do
		local left = v * keep
		used[o] = if left > MIN_USED then left else nil
	end
end

-- Counts seconds of work for a gate of owner: in the share, the pool and the stats, and in
-- the time the owner used lately.
function Kit:bill(owner: number, seconds: number)
	self.share:spend(seconds, owner)
	if self.used then
		if self.ticking then
			self.tickBilled += seconds
		end
		-- the share's spend just read the tick count
		self:decayUsed(Budget.count())
		local used = self.used
		used[owner] = (used[owner] or 0) + math.max(seconds, MIN_USED)
		local q = self.queues[owner]
		if q and q.at then
			siftDown(self.heap, used, q.at)
		end
	end
end

function Kit:failNow(c, info, err)
	local ok, text = pcall(self.message, err)
	text = if ok and type(text) == "string" then fieldText(text) else UNWRITABLE_MESSAGE
	if not self.keepOutputs then
		setFailedOutputs(c, info, text)
	else
		if info.hasError then
			setError(c, text)
		end
		if info.hasBusy then
			pcall(Kit.set, c, "Busy", false)
		end
	end
	if info.failed then
		Kit.set(c, "Failed", true)
	end
	if info.exec then
		c.ExecOut = true
	end
end

function Kit:succeed(c, info, values)
	local ok, err = pcall(setOutputs, c, info, values, "")
	if not ok then
		self:failNow(c, info, err)
		return
	end
	if info.failed then
		Kit.set(c, "Failed", false)
	end
	if info.exec then
		c.ExecOut = true
	end
end

-- On failure the wired variables the gate writes are emptied too, on the next tick as on
-- success; read-only ports keep theirs. That step's time is billed to owner.
function Kit:fail(c, info, err, seq: number, owner: number?)
	local clears = {}
	for _, p in info.clears do
		local ok, v = pcall(self.varOf, self, c, p)
		if ok and v and not self:keeps(v) then
			table.insert(clears, v)
		end
	end
	if #clears == 0 then
		self:failNow(c, info, err)
		return
	end
	local who = owner or Owner.of(c)
	task.defer(function()
		if not c.alive or self.runs[c] ~= seq then
			return
		end
		local t = os.clock()
		for _, v in clears do
			if not self:keeps(v) then
				pcall(function()
					v.value = {}
				end)
			end
		end
		self:failNow(c, info, err)
		self:bill(who, os.clock() - t)
	end)
end

-- Whether a failed run leaves variable v as it is (the keepVar option).
function Kit:keeps(v): boolean
	local keep = self.keepVar
	if not keep then
		return false
	end
	local ok, kept = pcall(keep, v)
	return ok and kept == true
end

-- whether writes isn't nil or a list of { variable, value } pairs
local function badWrites(writes): boolean
	if writes == nil then
		return false
	end
	if type(writes) ~= "table" then
		return true
	end
	for _, w in writes do
		if type(w) ~= "table" or w[1] == nil then
			return true
		end
	end
	return false
end

-- Var writes are made on the next tick; that step's time is billed to owner.
function Kit:finish(c, info, values, writes, seq: number, owner: number?)
	if badWrites(writes) then
		self:fail(c, info, BAD_WRITES_MESSAGE, seq, owner)
		return
	end
	if not (writes and #writes > 0) then
		self:succeed(c, info, values)
		return
	end
	local who = owner or Owner.of(c)
	task.defer(function()
		if not c.alive or self.runs[c] ~= seq then
			return
		end
		local t = os.clock()
		local ok, err = pcall(function()
			for _, w in writes do
				w[1].value = w[2]
			end
		end)
		if ok then
			self:succeed(c, info, values)
		else
			for _, w in writes do
				if not self:keeps(w[1]) then
					pcall(function()
						w[1].value = {}
					end)
				end
			end
			self:failNow(c, info, err)
		end
		self:bill(who, os.clock() - t)
	end)
end

local function call(self, c, info)
	if self.before then
		self.before()
	end
	return self.run[info.id](c)
end

local function sameInputs(self, c, info): boolean
	local last = self.lastInputs[c]
	if not last then
		return false
	end
	for k, name in info.inputs do
		if c[name] ~= last[k] then
			return false
		end
	end
	return true
end

local function noteInputs(self, c, info)
	local now = table.create(#info.inputs)
	for k, name in info.inputs do
		now[k] = c[name]
	end
	self.lastInputs[c] = now
end

-- an error as a line of the log
local function errorLine(err): string
	return Text.cut(tostring(err), LOG_BYTES, "...")
end

-- Logs an error a call raised when it has a position ("<module>:<line>: ..."), which is what
-- a fault in the call looks like; reasons raised on purpose (tables, or level 0) aren't.
function Kit:logRaised(info, err)
	if type(err) == "string" and string.find(err, "^[^\n]-:%d+: ") then
		Kit.log(`{self.mod}:{info.id} raised an error: {errorLine(err)}`)
	end
end

-- Deferred runs ------------------------------------------------------------------------

-- Whether run is the gate's newest run and the newest runner for the mod made it.
function Kit:owns(run): boolean
	return self.pending[run.c] == run
		and self.runs[run.c] == run.seq
		and Pending.byKey[self.key] == self.pending
end

-- Ends run without its outputs; with stop, calls its onStop.
function Kit:drop(run, stop: boolean)
	run.state = "done"
	if self.pending[run.c] == run then
		self.pending[run.c] = nil
		self.pendingCount -= 1
		if self.dropFrom == run.c then
			self.dropFrom = nil
		end
		local n = (self.runningBy[run.owner] or 1) - 1
		self.runningBy[run.owner] = if n > 0 then n else nil
	end
	if stop and run.onStop then
		pcall(run.onStop)
	end
end

-- A run of the gate being called that finishes later: the call returns it, and the work
-- calls run:finish. onStop runs when a newer run or a script reload replaces it. Raises
-- ownerRunningMessage when the gate's owner already has maxOwnerRunning runs working.
function Kit:later(c, onStop: (() -> ())?)
	assert(
		self.current and self.currentComponent == c,
		"Kit:later is only for gate calls, with the gate being run"
	)
	assert(self.making == nil, "Kit:later was already called in this call")
	local owner = self.currentOwner
	if not self:canLater(c) then
		error(self.ownerRunningMessage, 0)
	end
	local run = setmetatable({
		kit = self,
		c = c,
		info = self.current,
		seq = self.runs[c],
		onStop = onStop,
		owner = owner,
		state = "calling",
		result = nil,
	}, Later)
	self.making = run
	self.pending[c] = run
	self.pendingCount += 1
	self.runningBy[owner] = (self.runningBy[owner] or 0) + 1
	return run
end

-- Whether a call on c may make a run with later(): its owner has fewer than
-- maxOwnerRunning runs working, not counting c's own. At the limit, the runs of gates that
-- are gone stop counting first (see dropGone).
function Kit:canLater(c): boolean
	local owner = if c == self.currentComponent then self.currentOwner else Owner.of(c)
	local most = self.maxOwnerRunning(owner)
	local function room(): boolean
		local n = self.runningBy[owner] or 0
		local own = self.pending[c]
		if own and own.owner == owner then
			n -= 1
		end
		return n < most
	end
	if room() then
		return true
	end
	return self:dropGone() and room()
end

-- Ends the runs whose gate was removed, with their onStop, so that they no longer count
-- toward the limits on waiting runs (a run notices on its own only when it is asked
-- whether it is active). Runs at most once a tick and looks at DROP_STEP runs, going on
-- from where the last call stopped; true when it ran. Its time is billed to the share,
-- unless it runs in a gate's call, which bills it to the gate's owner.
function Kit:dropGone(): boolean
	local frame = Budget.frame()
	if self.droppedAt == frame then
		return false
	end
	self.droppedAt = frame
	local t = os.clock()
	local pending = self.pending
	-- the gate the last call stopped at, while its run still works
	local from = self.dropFrom
	if from ~= nil and pending[from] == nil then
		from = nil
	end
	local key, kept, wrapped = from, from, false
	local gone = nil
	for _ = 1, DROP_STEP do
		local c, run = next(pending, key)
		if c == nil then
			wrapped = true
			break
		end
		key = c
		if c.alive then
			kept = c
		else
			gone = gone or {}
			table.insert(gone, run)
		end
	end
	self.dropFrom = if wrapped then nil else kept
	for _, run in gone or {} do
		self:drop(run, true)
	end
	if not self.current then
		local dt = os.clock() - t
		self.share:spend(dt)
		if self.ticking then
			self.tickBilled += dt
		end
	end
	return true
end

-- How many runs made by later() are still working.
function Kit:running(): number
	return self.pendingCount
end

-- Whether the run should go on: false once a newer run or a reload replaced it, or its gate
-- is gone.
function Later:active(): boolean
	if self.state == "done" then
		return false
	end
	local kit = self.kit
	if not kit:owns(self) then
		self.state = "done"
		return false
	end
	if not self.c.alive then
		kit:drop(self, false)
		return false
	end
	return true
end

-- From the run's task: waits, a tick at a time, until the kit's share has time for more of
-- the work. Returns whether the run is still active.
function Later:wait(): boolean
	local share = self.kit.share
	while self:active() do
		if share:left() > 0 then
			return true
		end
		task.wait()
	end
	return false
end

local function sliced(kit, owner: number, t: number, ok: boolean, ...)
	kit:bill(owner, os.clock() - t)
	if not ok then
		error((...), 0)
	end
	return ...
end

-- Runs fn(...) as part of the run's work and bills its time to the gate's owner in the
-- kit's share, also when fn raises (the error is raised again after). Returns what fn
-- returns.
function Later:slice(fn, ...)
	local t = os.clock()
	return sliced(self.kit, self.owner, t, pcall(fn, ...))
end

-- Ends the run with what a call returns: outputs and Var writes, or false and a reason.
-- Does nothing once the run is no longer active.
function Later:finish(values, writes)
	if self.state == "calling" then
		self.result = self.result or table.pack(values, writes)
		return
	end
	if self.state ~= "waiting" then
		return
	end
	local kit, c = self.kit, self.c
	if not kit:owns(self) then
		self.state = "done"
		return
	end
	kit:drop(self, false)
	if not c.alive then
		return
	end
	local t = os.clock()
	if values == false then
		kit:fail(c, self.info, writes, self.seq, self.owner)
	else
		kit:finish(c, self.info, values or {}, writes, self.seq, self.owner)
	end
	kit:bill(self.owner, os.clock() - t)
end

-- Ends the run as failed with err (an error value or a reason).
function Later:fail(err)
	self:finish(false, err)
end

-- After a script reload the runs the mod's previous runner left fail, so their gates still
-- fire Exec Out. Their work's tasks ended with the reload.
function Kit:endOrphans()
	local orphans = self.orphans
	self.orphans = nil
	if not orphans or orphans == self.pending then
		return
	end
	local stopped = {}
	for _, run in orphans do
		run.state = "done"
		if run.onStop then
			pcall(run.onStop)
		end
		table.insert(stopped, run)
	end
	table.clear(orphans)
	if #stopped == 0 then
		return
	end
	task.defer(function()
		for _, run in stopped do
			local c = run.c
			local info = self.gates[run.info.id]
			-- a gate this runner already ran has a newer outcome
			if info and self.runs[c] == nil and c.alive then
				self.runs[c] = 1
				local t = os.clock()
				self:fail(c, info, RELOAD_MESSAGE, 1, run.owner)
				self:bill(run.owner, os.clock() - t)
			end
		end
	end)
end

-- Runs the gate's call and writes what it gives; the call and the writes are billed to the
-- gate's owner (read here when not given).
function Kit:runNow(c, info, owner: number?)
	local t = os.clock()
	local who = owner or Owner.of(c)
	if not info.exec then
		noteInputs(self, c, info)
	end
	local seq = (self.runs[c] or 0) + 1
	self.runs[c] = seq
	local old = self.pending[c]
	if old then
		self:drop(old, true)
	end
	local outerInfo, outerC, outerMaking, outerOwner =
		self.current, self.currentComponent, self.making, self.currentOwner
	self.current, self.currentComponent, self.making, self.currentOwner = info, c, nil, who
	local ok, values, writes = pcall(call, self, c, info)
	local made = self.making
	self.current, self.currentComponent, self.making, self.currentOwner =
		outerInfo, outerC, outerMaking, outerOwner
	if not ok then
		self:logRaised(info, values)
	end
	local okSettle, e = pcall(self.settle, self, c, info, who, seq, made, ok, values, writes)
	self:bill(who, os.clock() - t)
	if not okSettle then
		error(e, 0)
	end
end

-- what runNow does with the call's result
function Kit:settle(c, info, owner: number, seq: number, made, ok, values, writes)
	if made then
		if ok and values == made then
			if not made.result then
				made.state = "waiting"
				if info.hasBusy then
					pcall(Kit.set, c, "Busy", true)
				end
				return
			end
			-- it finished inside the call
			self:drop(made, false)
			values, writes = made.result[1], made.result[2]
		else
			self:drop(made, true)
		end
	end
	if c.alive == false then
		-- the call removed the gate: it has no outputs to write
		return
	end
	if ok and getmetatable(values) == Later then
		ok, values = false, "A gate call returned a run made by another call"
	end
	if ok and values == false then
		ok, values = false, writes
	end
	if ok then
		self:finish(c, info, values or {}, writes, seq, owner)
	else
		self:fail(c, info, values, seq, owner)
	end
end

-- Runs gate id on component c now, outside any budget or Exec check (for tests).
function Kit:runGate(c, id: string)
	self:runNow(c, (assert(self.gates[id], "no gate " .. id)))
end

-- How many gates wait for time.
function Kit:queued(): number
	return self.count or 0
end

-- How many gates of one owner wait for time.
function Kit:queuedBy(owner: number): number
	local q = self.queues and self.queues[owner]
	return if q then q.tail - q.head + 1 else 0
end

function Kit:enqueue(owner: number, c, info)
	local q = self.queues[owner]
	if not q then
		self.seq += 1
		q = { items = {}, head = 1, tail = 0, owner = owner, seq = self.seq, at = nil }
		self.queues[owner] = q
		heapPush(self.heap, self.used, q)
	end
	q.tail += 1
	q.items[q.tail] = { c, info }
	self.count += 1
end

-- fails a gate that can't wait, and bills it. A pure gate's inputs are forgotten, so it
-- runs again on any input, back to its last one included.
function Kit:refuse(c, info, owner: number, message: string)
	local t = os.clock()
	if not info.exec then
		self.lastInputs[c] = nil
	end
	self:failNow(c, info, message)
	self:bill(owner, os.clock() - t)
end

-- Whether a gate of owner, who has nothing waiting, may run before the owners that wait:
-- only when it used no more time lately than each of them.
function Kit:mayGoFirst(owner: number): boolean
	local top = self.heap[1]
	if not top then
		return true
	end
	self:decayUsed()
	local used = self.used
	return (used[top.owner] or 0) >= (used[owner] or 0)
end

function Kit:request(c, info)
	if not self.ticker then
		if info.exec or not sameInputs(self, c, info) then
			self:runNow(c, info)
		end
		return
	end
	local w = if info.exec then self.waitExec else self.waitPure
	if not self.ticker:ensure() and not info.exec then
		-- the tick task can't start, now or on the next tick: pure gates run at once,
		-- outside the budget, until it can
		if w.due[c] or not sameInputs(self, c, info) then
			w.due[c] = nil
			self:runNow(c, info)
		end
		return
	end
	-- an exec gate's pulse joins the run already waiting, which fires Exec Out once; a pure
	-- gate waits once
	if w.due[c] or (not info.exec and sameInputs(self, c, info)) then
		return
	end
	local owner = Owner.of(c)
	if
		not self.ticking
		and self.queues[owner] == nil
		and self.share:left() > 0
		and self:mayGoFirst(owner)
	then
		self:runNow(c, info, owner)
		return
	end
	-- pure gates don't count here, so one owner's pure gates can't fill it
	if info.exec and w.count >= self.maxWaiting then
		self:refuse(c, info, owner, self.busyMessage)
		return
	end
	local n = w.byOwner[owner] or 0
	if n >= w.limit() then
		self:refuse(c, info, owner, self.ownerBusyMessage)
		return
	end
	w.byOwner[owner] = n + 1
	w.count += 1
	w.due[c] = true
	self:enqueue(owner, c, info)
end

local function runDue(self, c, info, owner: number)
	if c.alive then
		self:runNow(c, info, owner)
	end
end

-- Runs waiting gates with what is left of the tick's time. The owner whose gates used the
-- least time lately goes next (the one that waited longest among equals), each owner's
-- oldest gate first, until it used more than the owner after it. Gates that ran this tick
-- before the task count against the time.
local function runWaiting(self)
	local heap, used, share = self.heap, self.used, self.share
	while #heap > 0 and share:left() > 0 do
		self:decayUsed()
		local q = heapPop(heap, used)
		local owner = q.owner
		local nextQ = heap[1]
		local second = if nextQ then used[nextQ.owner] or 0 else math.huge
		local emptied = false
		repeat
			local item = q.items[q.head]
			q.items[q.head] = nil
			q.head += 1
			self.count -= 1
			if q.head > q.tail then
				emptied = true
				self.queues[owner] = nil
			end
			local c, info = item[1], item[2]
			local w = if info.exec then self.waitExec else self.waitPure
			-- a pure gate that ran while the task couldn't start is no longer due
			local due = w.due[c]
			w.due[c] = nil
			w.count -= 1
			local left = (w.byOwner[owner] or 1) - 1
			w.byOwner[owner] = if left > 0 then left else nil
			if due then
				-- an error in one gate's run doesn't keep the gates after it waiting
				local ok, e = pcall(runDue, self, c, info, owner)
				if not ok then
					Kit.log(`{self.mod}:{info.id} raised an error: {errorLine(e)}`)
				end
			end
		until emptied or (used[owner] or 0) > second or share:left() <= 0
		if not emptied then
			-- its turn ends: behind the owners with as little time as it
			self.seq += 1
			q.seq = self.seq
			heapPush(heap, used, q)
		end
	end
	if #heap == 0 then
		share:release()
	end
end

-- The tick task's work: runs the waiting gates, as tick task work (see Budget.task). The
-- time it takes outside the gates' runs is billed to the share too.
function Kit:tick()
	if self.ticking or not self.heap then
		return
	end
	self.ticking = true
	self.tickBilled = 0
	local t = os.clock()
	local ok, err = pcall(Budget.task, runWaiting, self)
	self.ticking = false
	local own = os.clock() - t - self.tickBilled
	if own > 0 then
		self.share:spend(own)
	end
	if not ok then
		error(err, 0)
	end
end

-- Hooks every gate's Execute handler, starts the budget's tick task, and fails the
-- deferred runs a runner made before this one for the same mod left behind. Does nothing
-- while the kit is started.
function Kit:start()
	if self.hooks then
		return
	end
	self:endOrphans()
	local hooks = {}
	for id, info in self.gates do
		local T = assert(
			Content.Component.Get(self.mod .. ":" .. id),
			"no component " .. self.mod .. ":" .. id
		)
		table.insert(
			hooks,
			T.Execute:Intercept(function(ev)
				Budget.gateCall()
				local c = ev.component
				if info.exec and not c.Exec then
					return
				end
				self:request(c, info)
			end)
		)
	end
	self.hooks = hooks
	if self.ticker then
		self.ticker:start()
	end
end

local function disconnect(hook)
	hook:Disconnect()
end

-- Unhooks the gates and ends the tick task; kit:start() hooks them again. Gates waiting
-- for time stay queued until then.
function Kit:stop()
	local hooks = self.hooks
	if not hooks then
		return
	end
	self.hooks = nil
	for _, hook in hooks do
		pcall(disconnect, hook)
	end
	if self.ticker then
		self.ticker:stop()
	end
end

return Kit
