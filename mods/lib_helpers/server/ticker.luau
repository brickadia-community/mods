--!nonstrict
-- A task that runs a function every tick, or every so many seconds, and can be started
-- again. A content reload that leaves the module holding it unchanged keeps the module's
-- state but ends its tasks, so callers run ensure() from their hook handlers: it starts the
-- task again when it is `stale` seconds late (and, given a tick count, more than two ticks
-- of it, so one long tick isn't taken for an ended task). A pure gate's Execute handler
-- can't start a task: ensure() there schedules the start for the next tick instead.

local Handle = require("./handle")
local Log = require("./log")

local Ticker = {}
Ticker.__index = Ticker

-- what a ticker's handle shows
local TICKER_NAMES = { "start", "stop", "ensure", "isStale" }

local log = Log.logger("lib_helpers")

export type Options = {
	-- seconds from one call to the next (default 0: every tick)
	every: number?,
	-- seconds a call may be late before ensure() starts the task again (default 0.25)
	stale: number?,
	-- a tick count (such as Helpers.frame): with it, the task is stale only once its call
	-- is also more than two ticks of that count late
	frame: (() -> number)?,
	-- runs each time the task starts, before its first tick
	onStart: (() -> ())?,
	-- gets the error when a tick fails (default: log it); the task keeps running
	onError: ((err: any) -> ())?,
}

function Ticker.new(fn: () -> (), options: Options?)
	local opts = options or {}
	return Handle.of(
		setmetatable({
			fn = fn,
			every = opts.every or 0,
			stale = opts.stale or 0.25,
			frame = opts.frame,
			onStart = opts.onStart,
			onError = opts.onError or function(err)
				log("tick error: " .. tostring(err))
			end,
			thread = nil,
			last = 0,
			lastFrame = nil,
			-- how many times the task started, and whether a start waits for the next tick
			starts = 0,
			deferred = false,
		}, Ticker),
		TICKER_NAMES
	)
end

function Ticker:start()
	self.last = os.clock()
	local thread = task.every(self.every, function()
		self.last = os.clock()
		if self.frame then
			self.lastFrame = self.frame()
		end
		local ok, err = pcall(self.fn)
		if not ok then
			self.onError(err)
		end
	end)
	if self.thread then
		pcall(task.cancel, self.thread)
	end
	self.thread = thread
	self.starts += 1
	if self.frame then
		self.lastFrame = self.frame()
	end
	if self.onStart then
		self.onStart()
	end
end

-- Whether the task's next call is more than `stale` seconds late (and, with a tick count,
-- more than two ticks): it was ended, or the server hitched.
function Ticker:isStale(): boolean
	local since = os.clock() - self.last
	local late = since - self.every
	if late <= self.stale then
		return false
	end
	if self.frame and self.lastFrame then
		-- the ticks since the last call, less those that were part of the wait
		return (self.frame() - self.lastFrame) * late / since > 2
	end
	return true
end

-- Starts the task again when it is stale. Returns whether the task is running, was just
-- started, or starts on the next tick: where a start is refused, as in a pure gate's
-- handler, it is deferred to the next tick. False when even that couldn't be arranged.
function Ticker:ensure(): boolean
	if self.deferred or not self:isStale() then
		return true
	end
	if pcall(self.start, self) then
		return true
	end
	self.last = os.clock()
	local starts = self.starts
	local ok = pcall(task.defer, function()
		self.deferred = false
		-- unless something else started it meanwhile
		if self.starts == starts then
			pcall(self.start, self)
		end
	end)
	self.deferred = ok
	return ok
end

function Ticker:stop()
	if self.thread then
		pcall(task.cancel, self.thread)
		self.thread = nil
	end
	self.last = 0
	self.lastFrame = nil
end

return Ticker
