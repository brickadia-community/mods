--!nonstrict
-- Per-tick counters: how many calls one key (a display, a database) may make in one tick.

local Handle = require("./handle")
local Ticker = require("./ticker")

local Budget = {}
Budget.__index = Budget

-- A server tick runs the gates' Execute handlers first and the tick tasks after them, so a
-- tick starts at its first gate call, or at the tick task when no gate was called. Then the
-- tick tasks' work counts in the same tick as the gate calls before it.
local TICKS = 60
-- frame: the tick count
-- phase: "gate" after a gate call, "task" after the tick task
-- inTask: how many tick tasks are running work now (see Budget.task)
-- lengths, lengthAt: the lengths of the latest ticks, in seconds, from the start of one to
--   the next; lastAt: when the latest tick started
local T = {
	frame = 0,
	phase = "task",
	inTask = 0,
	lengths = table.create(TICKS, 0),
	lengthAt = 0,
	lastAt = nil,
}

local function advance()
	T.frame += 1
	local now = os.clock()
	if T.lastAt then
		T.lengthAt = T.lengthAt % TICKS + 1
		T.lengths[T.lengthAt] = now - T.lastAt
	end
	T.lastAt = now
end

-- the task that ends each tick. A task that starts again after a long tick keeps when that
-- tick started, so the long tick counts: it was the gates, or the server, that held it up.
T.ticker = Ticker.new(function()
	if T.phase == "task" then
		advance()
	end
	T.phase = "task"
end)

-- The tick count, which goes up by one every tick.
function Budget.frame(): number
	T.ticker:ensure()
	return T.frame
end

-- The tick count without checking the tick task, for a caller that just read Budget.frame.
function Budget.count(): number
	return T.frame
end

-- Called at the start of each gate call (Execute handler): the first one after the tick
-- task starts the next tick. A gate call made inside a tick task's work (an output write
-- there can make one) belongs to the tick that task ends.
function Budget.gateCall()
	if T.phase == "task" and T.inTask == 0 then
		advance()
		T.phase = "gate"
	end
end

-- Runs fn(...) as a tick task's work: gate calls it makes don't start a new tick. Raises
-- what fn raises.
function Budget.task(fn, ...)
	T.inTask += 1
	local ok, err = pcall(fn, ...)
	T.inTask -= 1
	if not ok then
		error(err, 0)
	end
end

-- The longest and the average of the latest 60 tick lengths, in seconds: the wall time from
-- the start of one tick to the start of the next, whatever ran in it.
function Budget.tickLengths(): (number, number)
	local longest, sum, n = 0, 0, 0
	for _, t in T.lengths do
		if t > 0 then
			longest = math.max(longest, t)
			sum += t
			n += 1
		end
	end
	return longest, if n > 0 then sum / n else 0
end

-- stands for a nil key, which a table can't hold
local NIL_KEY = {}

-- what a counter's handle shows
local COUNTER_NAMES = { "take" }

function Budget.perTick(limit: number)
	return Handle.of(
		setmetatable({
			limit = limit,
			frames = setmetatable({}, { __mode = "k" }),
			counts = setmetatable({}, { __mode = "k" }),
			over = setmetatable({}, { __mode = "k" }),
		}, Budget),
		COUNTER_NAMES
	)
end

-- Counts one call for key. Returns whether it is within the limit, and whether this is
-- the first call past it this tick (to report the overrun once). nil is a key too.
function Budget:take(key: any): (boolean, boolean)
	if key == nil then
		key = NIL_KEY
	end
	local f = Budget.frame()
	if self.frames[key] ~= f then
		self.frames[key], self.counts[key], self.over[key] = f, 0, false
	end
	local n = self.counts[key] + 1
	self.counts[key] = n
	if n <= self.limit then
		return true, false
	end
	local first = not self.over[key]
	self.over[key] = true
	return false, first
end

return Budget
