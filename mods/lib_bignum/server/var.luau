--!nonstrict
-- Runs Change Big Var and Spend Big Var, and the Var functions of the Lua API.
--
-- A target is a game Var, or one key of a Map Var, holding a number as text in the form
-- the gates use (see value.luau), or as a game number that is a whole number a 64-bit
-- integer holds. Each change writes the value back as text. Each pulse of a gate is one
-- change of its target.
-- Changes to one target run one at a time, in the order of their pulses, and each reads
-- the value the one before it made, so no change is lost. Changes to different targets
-- take turns.
--
-- A change that fits in what is left of the tick's time runs at once; the rest wait and
-- run in later ticks, and long math is spread over ticks (see slice.luau). The game
-- refuses writes to a Var inside an Execute handler, so values are written after the
-- handlers, one write per Var or Map Var, and the gates' outputs and Exec Out follow
-- their target's write. A gate pulsed again before its outputs are written fires Exec Out
-- once for those pulses, and each pulse still changes the value.
--
-- A target holding anything else (a fraction, NaN, an infinity, a larger number, or text
-- the gates can't read) fails the change, and so does a Map Var holding values that
-- aren't text, numbers among them: a change never writes text among them.
--
-- A Map Var is read and written whole. One whose reads and writes take more than
-- MAP_SECONDS a tick is written less often, so that they average MAP_SECONDS a tick, and
-- the changes in between build on the values last read or written.
--
-- A content reload that changes this file takes effect at once: the Execute handlers call
-- Var.pulse through the table, and gates.luau hands the module what it runs on every tick
-- (Var.bind). Changes waiting at the reload are dropped.

local Value = require("./value")
local Big = require("./big")
local Limits = require("./limits")

local Var = {}

local LIMITS = Limits.LIMITS
local VAR_TYPE = "Var"
local MAP_TYPE = "MapVar"
local GATES = { change = "lib_bignum:change_big_var", spend = "lib_bignum:spend_big_var" }
-- changes that may wait at once, and of one owner (PUBLIC's aren't counted); more fail
local MAX_WAITING = Limits.MAX_WAITING
local OWNER_WAITING = 512
local PUBLIC = 0
-- the most digits a value may have: a Lua write to a string field keeps 32,768 bytes.
-- The gates' limits are lower, so only Lua callers passing larger limits reach it.
local MAX_TEXT_DIGITS = 32000
-- targets kept at once; past it the idle ones are dropped at once, and new ones fail
local MAX_TARGETS = 10000
local MAX_KEY_BYTES = 256
-- ticks between sweeps of idle targets, and ticks a target is kept after its last use
local SWEEP_TICKS = 300
local KEEP_TICKS = 600
local ERROR_BYTES = 1000
-- the time a Map Var's reads and writes may take per tick, on average
local MAP_SECONDS = 0.002

local OPS = { [0] = "set", "add", "subtract", "multiply" }
Var.OPS = OPS

local ZERO = Value.read("0")

-- lib_helpers' API (Var.bind hands it over again), and the time functions of gates.luau
local Helpers = require("@lib_helpers/server/api")
local work = nil

local function fail(message: string)
	error(message, 0)
end

local function int(v: any): number
	if typeof(v) == "integer" then
		return integer.tonumber(v)
	end
	return tonumber(v) or 0
end

local typeName, alive = Helpers.typeName, Helpers.alive

local function frame(): number
	return if work then work.frame() else 0
end

-- s as the Error field can hold it: at most ERROR_BYTES bytes of UTF-8
local function errorText(s: string): string
	return Helpers.fieldText(Helpers.cut(s, ERROR_BYTES + 3, "..."))
end

-- key quoted for a message, cut at a character boundary
local function quoted(key: string): string
	return Helpers.snippet(key, 43)
end

local function checkKey(key: string)
	if #key > MAX_KEY_BYTES then
		fail(`Key is longer than {MAX_KEY_BYTES} bytes`)
	end
	if not Helpers.isFieldText(key) then
		fail("Key must be UTF-8 text without null characters")
	end
end

-- An Amount this long can't be a number within the limits.
local function checkAmount(amount: any, L)
	if type(amount) == "string" then
		local most = 2 * L.maxDigits + 64
		if #amount > most then
			fail(`Amount has more than {Big.groupDigits(most)} characters`)
		end
	end
end

-- Targets ------------------------------------------------------------------------------

-- Var component -> target; Map Var component -> { [key] = target }
local varTargets = {}
local mapTargets = {}
local targetCount = 0

-- A target: var or map and key, its waiting changes (ops[head..tail]), the change at work,
-- x the latest value read or made and text its text (nil until it is made), dirty when x
-- is newer than the game's value, serial counting the changes made and written the serial
-- last written, and the owner of the latest change.
local function newTarget(var, map, key)
	return {
		var = var,
		map = map,
		key = key,
		ops = {},
		head = 1,
		tail = 0,
		running = nil,
		x = nil,
		text = nil,
		dirty = false,
		serial = 0,
		written = 0,
		used = frame(),
		ready = false,
		listed = false,
		owner = nil,
	}
end

local function lookup(var, map, key)
	if map then
		local keys = mapTargets[map]
		return if keys then keys[key] else nil
	end
	return varTargets[var]
end

local function hasOps(t): boolean
	return t.ops[t.head] ~= nil
end

local function idle(t): boolean
	return t.running == nil and not t.dirty and not t.listed and not t.ready and not hasOps(t)
end

local function forget(t)
	if t.map then
		local keys = mapTargets[t.map]
		if keys and keys[t.key] == t then
			keys[t.key] = nil
			targetCount -= 1
			if next(keys) == nil then
				mapTargets[t.map] = nil
			end
		end
	elseif varTargets[t.var] == t then
		varTargets[t.var] = nil
		targetCount -= 1
	end
end

-- Drops idle targets: those of removed Vars and those unused for KEEP_TICKS ticks, which
-- only hold a parsed copy of the value; with all, every idle one.
local function sweep(all: boolean)
	local f = frame()
	for var, t in varTargets do
		if idle(t) and (all or f - t.used > KEEP_TICKS or not alive(var)) then
			forget(t)
		end
	end
	for map, keys in mapTargets do
		local gone = not alive(map)
		for _, t in keys do
			if idle(t) and (all or gone or f - t.used > KEEP_TICKS) then
				forget(t)
			end
		end
	end
end

local fullSweep = -1

local function targetFor(var, map, key)
	local t = lookup(var, map, key)
	if t then
		return t
	end
	if targetCount >= MAX_TARGETS and fullSweep ~= frame() then
		fullSweep = frame()
		sweep(true)
	end
	if targetCount >= MAX_TARGETS then
		fail("Too many Vars and Map Var keys are changing at once")
	end
	t = newTarget(var, map, key)
	if map then
		local keys = mapTargets[map]
		if not keys then
			keys = {}
			mapTargets[map] = keys
		end
		keys[key] = t
	else
		varTargets[var] = t
	end
	targetCount += 1
	return t
end

-- The Var (key nil) or Map Var and key the Lua API names: var, map, key.
local function refOf(var: any, key: any)
	local kind = typeName(var)
	if kind == VAR_TYPE then
		if key ~= nil and key ~= "" then
			fail("A Var takes no Key")
		end
		return var, nil, nil
	elseif kind == MAP_TYPE then
		if type(key) ~= "string" or key == "" then
			fail("Key must not be empty when Map is wired")
		end
		checkKey(key)
		return nil, var, key
	end
	fail("Wire a Var's Var Ref into Var, or a Map Var's Map Var Ref into Map with a Key")
	return nil
end

-- The Var, or Map Var and key, a gate's inputs name: var, map, key.
local function gateRef(c, str)
	local var, map = c.Var, c.Map
	local hasVar = var ~= nil and typeof(var) ~= "nil"
	local hasMap = map ~= nil and typeof(map) ~= "nil"
	if hasVar and hasMap then
		fail("Wire Var or Map, not both")
	elseif hasVar then
		if typeName(var) ~= VAR_TYPE then
			fail("Var must be wired from a Var's Var Ref output")
		end
		return var, nil, nil
	elseif hasMap then
		if typeName(map) ~= MAP_TYPE then
			fail("Map must be wired from a Map Var's Map Var Ref output")
		end
		local key = str(c.Key)
		if key == "" then
			fail("Key must not be empty when Map is wired")
		end
		checkKey(key)
		return nil, map, key
	end
	fail("Wire a Var's Var Ref into Var, or a Map Var's Map Var Ref into Map with a Key")
	return nil
end

-- Map Vars ------------------------------------------------------------------------------

-- Map Var reads: map -> { entries, keyKind, valueKind, index, fresh }. A read is fresh in
-- the call that made it; the read of a slow Map Var is kept after that (see endPass).
local snaps = {}
-- map -> { debt = seconds its reads and writes took, less MAP_SECONDS for each tick since,
-- frame = the tick the debt is for }
local mapCost = setmetatable({}, { __mode = "k" })

local function costOf(map)
	local f = frame()
	local m = mapCost[map]
	if not m then
		m = { debt = 0, frame = f }
		mapCost[map] = m
	elseif m.frame ~= f then
		m.debt = math.max(0, m.debt - (f - m.frame) * MAP_SECONDS)
		m.frame = f
	end
	return m
end

local function readMap(map)
	local ok, entries = pcall(function()
		return map.value
	end)
	if not ok or type(entries) ~= "table" then
		fail("The Map Var can't be read")
	end
	local k, v = next(entries)
	return {
		entries = entries,
		keyKind = if k ~= nil then typeof(k) else nil,
		valueKind = if v ~= nil then typeof(v) else nil,
		index = nil,
		fresh = true,
	}
end

local function snapshot(map)
	local s = snaps[map]
	if s and (s.fresh or costOf(map).debt > 0) then
		return s
	end
	local t0 = os.clock()
	s = readMap(map)
	costOf(map).debt += os.clock() - t0
	snaps[map] = s
	return s
end

-- Ends a call into this module: drops the Map Var reads, but keeps those of Map Vars
-- whose reads and writes took more than MAP_SECONDS until that time is paid off.
local function endPass()
	for map, s in snaps do
		if costOf(map).debt > MAP_SECONDS then
			s.fresh = false
		else
			snaps[map] = nil
		end
	end
end

-- the key of entries that reads as key text: itself, or a key of another type, such as an
-- integer, whose text is key
local function keyIn(s, key: string): any
	if s.entries[key] ~= nil or s.keyKind == "string" or s.keyKind == nil then
		return key
	end
	if not s.index then
		s.index = {}
		for k in s.entries do
			s.index[tostring(k)] = k
		end
	end
	return s.index[key]
end

-- The key to write key text under: as keyIn, or in a Map Var keyed by numbers the whole
-- number the text is written as; nil when there is none.
local function mapKey(s, key: string): any
	local k = keyIn(s, key)
	if k ~= nil then
		return k
	end
	if
		(s.keyKind == "integer" or s.keyKind == "number")
		and (key == "0" or string.match(key, "^%-?[1-9]%d*$"))
	then
		local n = tonumber(key)
		if n and math.abs(n) < 2 ^ 53 then
			return n
		end
	end
	return nil
end

local function kindsName(raw: any): string
	local kind = typeof(raw)
	return if kind == "number" or kind == "integer" then "numbers" else kind .. " values"
end

local function isNumber(kind: string?): boolean
	return kind == "number" or kind == "integer"
end

local TWO_63 = 2 ^ 63

-- The text of raw, a value the game holds, for Value.read: text as it is, and a number
-- that is a whole number a 64-bit integer holds as its digits. Anything else fails, with
-- holder ("The Var" or "Key ...") naming where it is.
local function rawText(raw: any, holder: string): string
	if type(raw) == "string" then
		return raw
	end
	local kind = typeof(raw)
	if kind == "integer" then
		return tostring(raw)
	end
	if kind ~= "number" then
		local article = if string.find(kind, "^[AEIOUaeiou]") then "an" else "a"
		fail(`{holder} holds {article} {kind}, not a number or text`)
	end
	if raw ~= raw or raw == math.huge or raw == -math.huge or raw ~= math.floor(raw) then
		fail(
			`{holder} holds the number {tostring(raw)}, not a whole number. `
				.. "Set its value to text instead"
		)
	end
	if raw < -TWO_63 or raw >= TWO_63 then
		fail(
			`{holder} holds the number {tostring(raw)}, too large to read exactly. `
				.. "Set its value to text instead"
		)
	end
	return string.format("%d", raw)
end

local function noKey(s, key: string)
	if s.keyKind == "integer" or s.keyKind == "number" then
		fail(`Key {quoted(key)} is not a whole number, and the Map Var's keys are numbers`)
	end
	local k = next(s.entries)
	fail(`The Map Var's keys are {kindsName(k)}, not text`)
end

-- A Map Var holds values of one type: the game turns a write of text among numbers into
-- numbers, or the numbers into text, and loses digits either way.
local NUMBER_MAP =
	"The Map Var holds numbers, not text, so it can't be changed. Set its values to text first"

-- The target's value, a Big or a Num. A key a Map Var doesn't hold is 0. With writing, for
-- a change, a Map Var holding numbers fails (see NUMBER_MAP).
local function current(t, L, writing: boolean)
	if t.dirty then
		return t.x
	end
	local raw
	if t.var then
		local ok, v = pcall(function()
			return t.var.value
		end)
		if not ok then
			fail("The Var can't be read")
		end
		raw = rawText(v, "The Var")
	else
		local s = snapshot(t.map)
		if s.valueKind ~= nil and s.valueKind ~= "string" then
			local _, v = next(s.entries)
			if not isNumber(s.valueKind) then
				fail(`The Map Var holds {kindsName(v)}, not numbers or text`)
			elseif writing then
				fail(NUMBER_MAP)
			end
		end
		local k = keyIn(s, t.key)
		raw = if k ~= nil then s.entries[k] else nil
		if raw == nil then
			if mapKey(s, t.key) == nil then
				noKey(s, t.key)
			end
			t.x, t.text = ZERO, nil
			return ZERO
		end
		raw = rawText(raw, `Key {quoted(t.key)}`)
	end
	if t.x ~= nil and raw == t.text then
		return t.x
	end
	local ok, x = pcall(Value.read, raw, L)
	if not ok then
		if t.var then
			fail("The Var's value can't be read: " .. tostring(x))
		end
		fail(`The value at Key {quoted(t.key)} can't be read: {x}`)
	end
	t.x, t.text = x, raw
	return x
end

-- waiting targets' writes, oldest first
local dirtyList = {}
-- ended changes whose outputs (or done callbacks) wait for their target's write
local doneList = {}

local function commit(op, x)
	if Big.isBig(x) and Big.digits(x) > MAX_TEXT_DIGITS then
		fail(`A Var holds numbers of at most {Big.groupDigits(MAX_TEXT_DIGITS)} digits`)
	end
	local t = op.target
	t.x, t.text, t.dirty = x, nil, true
	t.serial += 1
	t.owner = op.owner
	op.serial = t.serial
	if not t.listed then
		t.listed = true
		table.insert(dirtyList, t)
	end
end

-- The new value of x after op ("set", "add", "subtract", "multiply" or 0 to 3) with amount.
function Var.compute(x: any, op: any, amount: any, limits: any?): any
	local L = limits or LIMITS
	local name = if type(op) == "number" or typeof(op) == "integer" then OPS[int(op)] else op
	if name == "set" then
		return Value.read(amount, L)
	elseif name == "add" then
		return Value.add(x, amount, L)
	elseif name == "subtract" then
		return Value.sub(x, amount, L)
	elseif name == "multiply" then
		return Value.mul(x, amount, L)
	end
	fail("Operation must be 0 set, 1 add, 2 subtract or 3 multiply")
	return nil
end

-- One change, run in a coroutine: { value } for a change, { value, spent } for a spend.
local function runOp(op)
	local L = op.limits
	local x = current(op.target, L, true)
	if op.kind == "spend" then
		local a = Value.read(op.amount, L)
		if Value.compare(a, ZERO, L) < 0 then
			fail("Amount must not be negative")
		end
		if Value.compare(x, a, L) < 0 then
			op.serial = op.target.serial
			return { value = x, spent = false }
		end
		x = Value.sub(x, a, L)
		commit(op, x)
		return { value = x, spent = true }
	end
	x = Var.compute(x, op.operation, op.amount, L)
	commit(op, x)
	return { value = x }
end

-- Queue -----------------------------------------------------------------------------

-- changes not yet ended, and those of each owner but PUBLIC
local count = 0
local waitingBy = {}
-- targets with waiting changes, in turn order: ready[readyHead..readyTail]
local ready = {}
local readyHead, readyTail = 1, 0
-- the target whose change is at work, resumed first
local working = nil
local flushQueued = false

local function scheduleFlush()
	if flushQueued then
		return
	end
	flushQueued = true
	local ok = pcall(task.defer, function()
		flushQueued = false
		Var.flush(false)
	end)
	if not ok then
		flushQueued = false
	end
end

local function ended(op)
	count -= 1
	local key = op.waitKey
	if key ~= nil then
		local n = (waitingBy[key] or 1) - 1
		waitingBy[key] = if n > 0 then n else nil
	end
	if not op.ok then
		op.serial = nil
	end
	-- a target that holds nothing worth keeping, such as one whose value can't be read
	local t = op.target
	if idle(t) and t.text == nil then
		forget(t)
	end
	table.insert(doneList, op)
	scheduleFlush()
end

-- Ends op as failed with message before it ran.
local function failOp(op, message: string)
	op.ok, op.result, op.serial = false, message, nil
	table.insert(doneList, op)
	scheduleFlush()
end

local function pushReady(t)
	if not t.ready then
		t.ready = true
		readyTail += 1
		ready[readyTail] = t
	end
end

local function nextOp(t)
	local op = t.ops[t.head]
	if op == nil then
		return nil
	end
	t.ops[t.head] = nil
	t.head += 1
	if t.head > t.tail then
		t.head, t.tail = 1, 0
	end
	return op
end

-- seconds spent in stepOp, which charges them itself
local stepSeconds = 0
-- steps that ran out of time before their change ended, for tests (Var.yields)
local yields = 0
function Var.yields(): number
	return yields
end

-- Runs op for up to seconds; returns whether it ended.
local function stepOp(op, seconds: number): boolean
	if not op.co then
		op.co = coroutine.create(runOp)
	end
	local t = os.clock()
	local done = work.step(op, seconds, true, op)
	stepSeconds += os.clock() - t
	if done then
		op.target.running = nil
		ended(op)
	else
		yields += 1
	end
	return done
end

-- Queues op, or runs it at once when nothing waits and the tick has time. Its target is
-- made only once the op is let in.
local function submit(op)
	if count >= MAX_WAITING then
		failOp(op, "Too many Big Numbers gates are waiting for time")
		return
	end
	local key = op.waitKey
	if key ~= nil and (waitingBy[key] or 0) >= OWNER_WAITING then
		failOp(op, "This owner has too many Big Numbers gates waiting for time")
		return
	end
	local ok, t = pcall(targetFor, op.var, op.map, op.key)
	if not ok then
		failOp(op, tostring(t))
		return
	end
	op.target = t
	t.used = frame()
	if key ~= nil then
		waitingBy[key] = (waitingBy[key] or 0) + 1
	end
	count += 1
	if count == 1 and working == nil then
		local seconds = work.available()
		if seconds > 0 then
			t.running = op
			if not stepOp(op, seconds) then
				working = t
			end
			return
		end
	end
	t.tail += 1
	t.ops[t.tail] = op
	if t.running == nil then
		pushReady(t)
	end
end

-- Each tick: goes on with the waiting changes while the tick has time, the change at
-- work first, then one change per target in turn.
function Var.drain()
	while working ~= nil or readyHead <= readyTail do
		local seconds = work.available()
		if seconds <= 0 then
			break
		end
		local t = working
		local op
		if t then
			op = t.running
		else
			t = ready[readyHead]
			if t == nil then
				break
			end
			ready[readyHead] = nil
			readyHead += 1
			t.ready = false
			op = nextOp(t)
			if op == nil then
				continue
			end
			t.running = op
		end
		working = t
		if not stepOp(op, seconds) then
			break
		end
		working = nil
		if hasOps(t) then
			pushReady(t)
		end
	end
	if readyHead > readyTail then
		table.clear(ready)
		readyHead, readyTail = 1, 0
	end
	Var.sweep()
end

-- Whether changes wait, work, or wait to be written.
function Var.busy(): boolean
	return count > 0 or #dirtyList > 0 or #doneList > 0
end

-- Counts for tests: targets kept, changes not yet ended, ended changes waiting for their
-- outputs, and targets waiting to be written.
function Var._stats()
	return { targets = targetCount, waiting = count, done = #doneList, dirty = #dirtyList }
end

-- Writes ----------------------------------------------------------------------------

local function textOf(t): string
	if t.text == nil then
		t.text = Value.text(t.x)
	end
	return t.text
end

-- Ends a failed write of t: its changes since the last write fail with message, and the
-- value is read again.
local function writeFailed(t, message: string)
	for _, op in doneList do
		if op.target == t and op.serial ~= nil and op.serial > t.written then
			op.ok, op.result, op.serial = false, message, nil
		end
	end
	t.written = t.serial
	t.dirty, t.x, t.text = false, nil, nil
end

local function writeVar(t)
	local text = textOf(t)
	local serial = t.serial
	local ok, err = pcall(function()
		t.var.value = text
	end)
	if ok then
		t.dirty = false
		t.written = serial
	else
		writeFailed(t, "The Var couldn't be written: " .. tostring(err))
	end
end

-- Writes the targets of list into map, over s when it is a read made in this call; returns
-- the entries written, as a read.
local function putAll(map, list, s)
	if not (s and s.fresh) then
		s = readMap(map)
	end
	if s.valueKind ~= nil and s.valueKind ~= "string" then
		fail(NUMBER_MAP)
	end
	local entries = s.entries
	for _, t in list do
		local key = mapKey(s, t.key)
		if key == nil then
			noKey(s, t.key)
		end
		entries[key] = textOf(t)
	end
	map.value = entries
	return s
end

local function wroteAll(list)
	for _, t in list do
		t.dirty = false
		t.written = t.serial
	end
end

-- One write of map for the targets of list. When it fails, each target is written alone,
-- so one that can't be written fails only its own changes.
local function writeMap(map, list)
	local t0 = os.clock()
	local s = snaps[map]
	snaps[map] = nil
	local ok, res = pcall(putAll, map, list, s)
	local last = if ok then res else nil
	if ok then
		wroteAll(list)
	elseif #list == 1 then
		writeFailed(list[1], "The Map Var couldn't be written: " .. tostring(res))
	else
		for _, t in list do
			local one = { t }
			local ok1, res1 = pcall(putAll, map, one, nil)
			if ok1 then
				wroteAll(one)
				last = res1
			else
				writeFailed(t, "The Map Var couldn't be written: " .. tostring(res1))
			end
		end
	end
	local m = costOf(map)
	m.debt += os.clock() - t0
	-- a slow Map Var keeps what was written as its read until its time is paid off
	if last and m.debt > MAP_SECONDS then
		last.fresh = false
		last.index = nil
		snaps[map] = last
	end
end

local shown = setmetatable({}, { __mode = "k" })
-- gate -> the number of its latest pulse, and of the latest pulse whose outputs are written
local gateSeq = setmetatable({}, { __mode = "k" })
local shownSeq = setmetatable({}, { __mode = "k" })

local function setField(c, name: string, v: any)
	if c[name] ~= v then
		c[name] = v
	end
end

local function showGate(op)
	local c = op.gate
	local text = "0"
	if op.ok then
		local x = op.result.value
		local t = op.target
		text = if x == t.x and t.text ~= nil then t.text else Value.text(x)
	end
	if shown[c] ~= text then
		c.Value = text
		shown[c] = text
	end
	if op.kind == "spend" then
		setField(c, "Spent", op.ok and op.result.spent == true)
	end
	local err = if op.ok then "" else errorText(tostring(op.result))
	if not pcall(setField, c, "Error", err) then
		pcall(
			setField,
			c,
			"Error",
			"The change failed, and its reason couldn't be written to Error"
		)
	end
	setField(c, "Failed", not op.ok)
	c.ExecOut = true
end

local function finishOp(op)
	if op.gate then
		local c = op.gate
		if alive(c) and op.seq > (shownSeq[c] or 0) then
			shownSeq[c] = op.seq
			pcall(showGate, op)
		end
	elseif op.done then
		if op.ok then
			if op.kind == "spend" then
				pcall(op.done, true, op.result.spent, op.result.value)
			else
				pcall(op.done, true, op.result.value)
			end
		else
			pcall(op.done, false, op.result)
		end
	end
end

-- Writes the changed values, then the outputs of the gates whose change was written.
-- With first (the start of a tick) it takes up to half the time left and writes at least
-- one value; else what is left. A slow Map Var waits until its time is paid off. The
-- time is charged to the owners of the changes written and shown.
function Var.flush(first: boolean)
	if not work then
		return
	end
	-- asking for time marks the share as waiting for it, so ask only with work to do
	if #dirtyList == 0 and #doneList == 0 then
		endPass()
		return
	end
	local t0 = os.clock()
	local limit = work.available()
	if first then
		limit /= 2
	end
	local function late(): boolean
		return os.clock() - t0 >= limit
	end
	local charged, chargedAll = {}, 0
	local function charge(owner: number?, seconds: number)
		if owner ~= nil then
			charged[owner] = (charged[owner] or 0) + seconds
			chargedAll += seconds
		end
	end
	-- values: Vars at once, Map Vars after, one write each
	local i, wrote = 1, 0
	local batches, order, later, held = {}, {}, {}, {}
	while i <= #dirtyList do
		if (wrote > 0 or not first) and late() then
			break
		end
		local t = dirtyList[i]
		i += 1
		if not t.dirty then
			t.listed = false
		elseif t.var then
			t.listed = false
			local t1 = os.clock()
			writeVar(t)
			charge(t.owner, os.clock() - t1)
			wrote += 1
		else
			local map = t.map
			if held[map] == nil then
				held[map] = costOf(map).debt > MAP_SECONDS
			end
			if held[map] then
				table.insert(later, t)
			else
				local t1 = os.clock()
				textOf(t)
				charge(t.owner, os.clock() - t1)
				local list = batches[map]
				if not list then
					list = {}
					batches[map] = list
					table.insert(order, map)
				end
				table.insert(list, t)
				wrote += 1
			end
		end
	end
	local maps = 0
	for _, map in order do
		local list = batches[map]
		if (maps > 0 or not first) and late() then
			table.move(list, 1, #list, #later + 1, later)
		else
			for _, t in list do
				t.listed = false
			end
			local t1 = os.clock()
			writeMap(map, list)
			local share = (os.clock() - t1) / #list
			for _, t in list do
				charge(t.owner, share)
			end
			maps += 1
		end
	end
	if i > 1 or #later > 0 then
		dirtyList = table.move(dirtyList, i, #dirtyList, #later + 1, later)
	end
	-- outputs, of the latest written change of each gate. Changes that end while they are
	-- shown, such as those a done callback queues, wait for the next flush.
	if #doneList > 0 then
		local list = doneList
		doneList = {}
		local latest = {}
		local readyOps = {}
		local keep = {}
		for _, op in list do
			if op.serial == nil or op.target.written >= op.serial then
				table.insert(readyOps, op)
				if op.gate then
					local l = latest[op.gate]
					if l == nil or l.seq < op.seq then
						latest[op.gate] = op
					end
				end
			else
				table.insert(keep, op)
			end
		end
		-- an output that needs a value made into text waits once the time is up
		local shownAny = false
		for _, op in readyOps do
			if op.gate == nil or latest[op.gate] == op then
				local x = if op.ok then op.result.value else nil
				local costly = x ~= nil
					and not (x == op.target.x and op.target.text ~= nil)
					and Big.isBig(x)
				if costly and (shownAny or not first) and late() then
					table.insert(keep, op)
				else
					local t1 = os.clock()
					finishOp(op)
					charge(op.owner, os.clock() - t1)
					shownAny = true
				end
			end
		end
		if #doneList > 0 then
			table.move(doneList, 1, #doneList, #keep + 1, keep)
			scheduleFlush()
		end
		doneList = keep
	end
	for owner, seconds in charged do
		work.spend(seconds, owner)
	end
	work.spend(math.max(0, os.clock() - t0 - chargedAll))
	endPass()
end

-- Drops idle targets every SWEEP_TICKS ticks (see sweep).
local lastSweep = 0
function Var.sweep()
	local f = frame()
	if f - lastSweep < SWEEP_TICKS then
		return
	end
	lastSweep = f
	sweep(false)
end

-- Lua API ------------------------------------------------------------------------------

-- The value of a Var (key nil) or of key in a Map Var, as the gates see it: a Big or a
-- Num, counting changes not yet written.
function Var.get(var: any, key: any?): any
	local v, m, k = refOf(var, key)
	local t = lookup(v, m, k) or newTarget(v, m, k)
	local ok, x = pcall(current, t, LIMITS, false)
	endPass()
	if not ok then
		error(x, 0)
	end
	return x
end

local function queue(op, var, key)
	op.var, op.map, op.key = refOf(var, key)
	local ok, err = pcall(checkAmount, op.amount, op.limits)
	if ok then
		submit(op)
	else
		failOp(op, tostring(err))
	end
	endPass()
end

-- Changes the value of a Var (key nil) or of key in a Map Var, after the changes already
-- waiting for it. done(true, value) or done(false, reason) runs once the value is written.
function Var.change(
	var: any,
	key: any?,
	op: any,
	amount: any,
	done: ((boolean, any) -> ())?,
	limits: any?
)
	queue({
		kind = "change",
		operation = op,
		amount = amount,
		limits = limits or LIMITS,
		done = done,
	}, var, key)
end

-- Lowers the value by amount when it covers it. done(true, spent, value) or
-- done(false, reason) runs once the value is written.
function Var.spend(
	var: any,
	key: any?,
	amount: any,
	done: ((boolean, any, any?) -> ())?,
	limits: any?
)
	queue({
		kind = "spend",
		amount = amount,
		limits = limits or LIMITS,
		done = done,
	}, var, key)
end

-- Gates ---------------------------------------------------------------------------------

-- for tests: a function(c) -> owner that replaces lib_helpers' ownerOf, and a
-- function(c) -> restricted that replaces lib_helpers' restricted (gates.luau reads it)
Var._ownerOf = nil :: ((any) -> number?)?
Var._restricted = nil :: ((any) -> boolean)?

-- Hands this module lib_helpers' API and the time functions of gates.luau.
function Var.bind(helpers, timeFunctions)
	Helpers, work = helpers, timeFunctions
end

-- One pulse of a Change Big Var (kind "change") or Spend Big Var ("spend") gate.
function Var.pulse(c, kind: string)
	local t0, stepped = os.clock(), stepSeconds
	work.ensure()
	local seq = (gateSeq[c] or 0) + 1
	gateSeq[c] = seq
	local limits = work.limitsFor(c)
	local ownerOf = Var._ownerOf or Helpers.ownerOf
	local owner = if ownerOf then ownerOf(c) else nil
	local op = {
		kind = kind,
		gate = c,
		seq = seq,
		owner = owner,
		waitKey = if owner ~= nil and owner ~= PUBLIC then owner else nil,
		limits = limits,
	}
	local ok, err = pcall(function()
		op.var, op.map, op.key = gateRef(c, Helpers.str)
		local amount = Helpers.str(c.Amount)
		checkAmount(amount, limits)
		op.amount = amount
		if kind == "change" then
			op.operation = int(c.Operation)
		end
	end)
	if ok then
		submit(op)
	else
		failOp(op, tostring(err))
	end
	work.spend(os.clock() - t0 - (stepSeconds - stepped), op.owner)
	endPass()
end

local subscriptions = {}

-- Hooks the Execute handlers. server.luau runs this again after every content reload,
-- which drops the handlers hooked before it.
function Var._start(helpers, timeFunctions)
	Var.bind(helpers, timeFunctions)
	for _, sub in subscriptions do
		pcall(function()
			sub:Disconnect()
		end)
	end
	table.clear(subscriptions)
	for kind, id in GATES do
		local T = assert(Content.Component.Get(id), "no component " .. id)
		local sub = T.Execute:Intercept(function(ev)
			local c = ev.component
			-- the game also calls this with Exec low, on placement and when a script
			-- writes an output from outside the handler
			if c.Exec then
				-- through the table, so a reload of this file takes effect at once
				Var.pulse(c, kind)
			end
		end)
		if sub then
			table.insert(subscriptions, sub)
		end
	end
end

return Var
