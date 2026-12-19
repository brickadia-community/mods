--!nonstrict
-- Time slicing. The codecs call Budget.check() every few thousand steps. A plain call runs
-- with no deadline, so the check costs one comparison. Work can also run in slices:
--
--   - in a task (Budget.inTask): the slice comes from a pool of time per tick, and when it
--     is used up the work waits for the next tick with task.wait();
--   - in a coroutine of ours (Budget.sliced, for jobs and gate runs): when the slice is used
--     up the work yields back to whoever resumed it (Budget.resume).
--
-- Only these entry points set the deadline and pause (in slice.luau), and each sets both
-- before the codecs run, so values left behind by a task that was canceled while it
-- waited are never read.

local Slice = require("./slice")

local Budget = {}

Budget.check = Slice.check
Budget.fail = Slice.fail
Budget.isFail = Slice.isFail
Budget.STOPPED = Slice.STOPPED

local function restore(deadline, pause, ...)
	Slice.deadline, Slice.pause = deadline, pause
	return ...
end

-- pcall(fn, ...) with no deadline.
function Budget.plain(fn, ...)
	local deadline, pause = Slice.deadline, Slice.pause
	Slice.deadline, Slice.pause = math.huge, nil
	return restore(deadline, pause, pcall(fn, ...))
end

-- Where the running code is ----------------------------------------------------------

local sliced = Slice.sliced
-- thread -> whether it is a task
local kinds = setmetatable({}, { __mode = "k" })

-- "slice" inside work that already runs in slices (a nested call joins its slice), "task"
-- in a task (task.spawn, task.defer, task.delay, task.every), where task.wait works, and
-- nil where a call can't wait: hook handlers, the top of a script, and coroutines a script
-- made itself, which are yieldable but aren't tasks.
function Budget.mode(): string?
	if not coroutine.isyieldable() then
		return nil
	end
	local th = coroutine.running()
	if sliced[th] then
		return "slice"
	end
	local k = kinds[th]
	if k == nil then
		k = (pcall(task.poll, th))
		kinds[th] = k
	end
	return if k then "task" else nil
end

-- A coroutine running fn, for Budget.resume.
function Budget.sliced(fn)
	local co = coroutine.create(fn)
	sliced[co] = true
	return co
end

-- coroutine.resume(co, ...) for up to seconds: past them the next check yields back here.
function Budget.resume(co, seconds: number, ...)
	local deadline, pause = Slice.deadline, Slice.pause
	Slice.deadline, Slice.pause = os.clock() + seconds, coroutine.yield
	return restore(deadline, pause, coroutine.resume(co, ...))
end

-- Ticks ------------------------------------------------------------------------------
--
-- A task.every(0) counts ticks. A reload, or a task.cancelAll in the mod whose code
-- started it, can end it, so ensureTicker() starts it again when it hasn't counted for a
-- while.

local frame = 0
local lastTick = -math.huge
local ticker = nil
local STALE = 0.25

local function ensureTicker()
	local now = os.clock()
	if now - lastTick <= STALE then
		return
	end
	if ticker then
		pcall(task.cancel, ticker)
	end
	lastTick = now
	ticker = task.every(0, function()
		frame += 1
		lastTick = os.clock()
	end)
end

-- Starts the tick count again (from server.luau, as a reload ends it).
function Budget.start()
	lastTick = -math.huge
	ensureTicker()
end

-- Pools ------------------------------------------------------------------------------
--
-- A pool is the time all the work drawing on it may use in one tick, together. Work that
-- found the pool empty is hungry; on the next tick work that ran on the tick before lets
-- the hungry ones go first, so one long call can't keep the others waiting.

local MIN_SECONDS = 0.0001

-- share, when given, returns a share of lib_helpers' time pool (or nil before there is
-- one): a slice then also needs time from it, and spends what it takes there.
function Budget.pool(seconds: () -> number, share: (() -> any)?)
	return {
		seconds = seconds,
		share = share,
		frame = -1,
		left = 0,
		deniedAt = -math.huge,
		served = setmetatable({}, { __mode = "k" }),
		hungry = setmetatable({}, { __mode = "k" }),
	}
end

local function shareOf(pool)
	return if pool.share then pool.share() else nil
end

-- counts seconds of work against pool and its share
local function spend(pool, seconds: number)
	pool.left -= seconds
	local s = shareOf(pool)
	if s then
		s:spend(seconds)
	end
end

-- The seconds of a slice key may run now, or nil when it must wait for a later tick.
function Budget.tryTake(pool, key): number?
	ensureTicker()
	if pool.frame ~= frame then
		local s = pool.seconds()
		pool.frame, pool.left =
			frame, if type(s) == "number" and s > MIN_SECONDS then s else MIN_SECONDS
	end
	local yields = not pool.hungry[key]
		and pool.deniedAt >= frame - 1
		and pool.served[key] == frame - 1
	if pool.left > 0 and not yields then
		local s = shareOf(pool)
		local shared = if s then s:left() else math.huge
		if shared > 0 then
			pool.hungry[key] = nil
			pool.served[key] = frame
			return math.min(pool.left, shared)
		end
	end
	pool.hungry[key] = true
	pool.deniedAt = frame
	return nil
end

-- In a task: waits a tick, then raises Budget.STOPPED if stop says so.
local function waitTick(stop: (() -> boolean)?)
	task.wait()
	if stop and stop() then
		error(Budget.STOPPED, 0)
	end
end

-- In a task: waits until key may run, then returns the seconds of its slice.
function Budget.take(pool, key, stop: (() -> boolean)?): number
	while true do
		local seconds = Budget.tryTake(pool, key)
		if seconds then
			return seconds
		end
		waitTick(stop)
	end
end

-- Budget.resume for a slice of seconds from pool, counting the time it took.
function Budget.step(pool, co, seconds: number, ...)
	local t = os.clock()
	local function count(...)
		spend(pool, os.clock() - t)
		return ...
	end
	return count(Budget.resume(co, seconds, ...))
end

-- pcall(fn, ...) in slices from pool, waiting a tick after each.
local function runSlices(pool, th, fn, ...)
	local deadline, pause = Slice.deadline, Slice.pause
	-- when the running slice began; nil while waiting
	local start = nil
	local function onDeadline()
		spend(pool, os.clock() - start)
		start = nil
		waitTick(nil)
		local seconds = Budget.take(pool, th)
		start = os.clock()
		Slice.deadline, Slice.pause = start + seconds, onDeadline
	end
	local function finish(...)
		if start then
			spend(pool, os.clock() - start)
		end
		return restore(deadline, pause, ...)
	end
	local ok, seconds = pcall(Budget.take, pool, th)
	if not ok then
		return false, seconds
	end
	start = os.clock()
	Slice.deadline, Slice.pause = start + seconds, onDeadline
	return finish(pcall(fn, ...))
end

local function leave(th, ...)
	sliced[th] = nil
	return ...
end

-- pcall(fn, ...) in the calling task, in slices from pool.
function Budget.inTask(pool, fn, ...)
	local th = coroutine.running()
	sliced[th] = true
	return leave(th, runSlices(pool, th, fn, ...))
end

return Budget
