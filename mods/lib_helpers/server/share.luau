--!nonstrict
-- One pool of time per tick that every mod's budgeted work draws on, so the mods together
-- stay within settings.serverSeconds. Each mod has a share: share:left() says how much it
-- may use now, and share:spend(seconds) counts what it used.
--
-- Within a tick a share may use up to its own limit, but never more than the pool has
-- left. A call is never cut short, so a share can use more than that; what it used past
-- its limit carries over to the next ticks, as does what the pool used past its seconds,
-- so on average a share uses at most its limit, however long one call takes. A share
-- that asked for time and got none is hungry: on the next tick the pool is reserved for
-- the hungry shares first, split by weight, and the others take what is left. A share
-- that is done for the tick releases what it didn't use of its reservation. A hungry share
-- may use its floor even from an empty pool, so each mod can make at least one call per
-- tick, unless what it carries over is already its floor or more. At most DEBT_TICKS
-- ticks' worth is carried, so one very long call holds a share back for a few ticks only;
-- the stats keep the time it really took.

local Budget = require("./budget")
local Config = require("./config")
local Handle = require("./handle")
local Owner = require("./owner")

local Share = {}
Share.__index = Share

local Pool = {}
Pool.__index = Pool

-- what the handles of a share and of a pool show
local SHARE_NAMES = { "left", "spend", "release", "measure", "hungry" }
local POOL_NAMES = { "get", "stats", "report" }

local STATS_TICKS = 60
local DEFAULT_FLOOR = 0.0005
local DEFAULT_SECONDS = Config.DEFAULTS.serverSeconds
-- the most a share, or the pool, carries over: this many ticks of its pace
local DEBT_TICKS = 4

export type Options = {
	-- the share's own limit per tick, in seconds (a number or a function returning one);
	-- nil: only the pool limits it
	seconds: (number | () -> number)?,
	-- its part of the pool when hungry, relative to the other hungry shares (default 1)
	weight: number?,
	-- seconds it may use in a tick even when the pool is empty (default 0.0005)
	floor: number?,
	-- a function returning how many items wait for time, for stats
	waiting: (() -> number)?,
}

-- the part of s's reservation it hasn't used, which the other shares leave alone
local function held(s): number
	return if not s.released and s.reserve > s.spent then s.reserve - s.spent else 0
end

-- A pool of seconds() per tick. The server has one; tests make their own, and may give the
-- tick count it goes by (default Budget.frame).
local function newPool(seconds: () -> number, frame: (() -> number)?)
	return setmetatable({
		seconds = seconds,
		tick = frame,
		frame = -1,
		total = DEFAULT_SECONDS,
		spent = 0,
		-- the shares' reservations not used yet (held() added up)
		held = 0,
		-- name -> its share, and every share in the order they were made
		byName = {},
		list = {},
		-- spending of the latest ticks: entries { frame, total, mods = {}, owners = {} }
		ring = {},
		ringAt = 0,
		current = { frame = -1, total = 0, mods = {}, owners = {} },
	}, Pool)
end

function Share.newPool(seconds: () -> number, frame: (() -> number)?)
	return Handle.of(newPool(seconds, frame), POOL_NAMES)
end

-- starts a new tick's pool when the tick count moved on. What a share used past its limit,
-- and the pool past its seconds, carries over: each tick takes one pace's worth off it (the
-- share's limit or the pool's seconds, whichever is less), and at most DEBT_TICKS paces are
-- carried.
function Pool:roll()
	local f = if self.tick then self.tick() else Budget.frame()
	if self.frame == f then
		return
	end
	local last = self.frame
	self.frame = f
	if self.current.total > 0 then
		self.ringAt = self.ringAt % STATS_TICKS + 1
		self.ring[self.ringAt] = self.current
	end
	self.current = { frame = f, total = 0, mods = {}, owners = {} }
	local ok, total = pcall(self.seconds)
	if not ok or type(total) ~= "number" or not (total > 0) then
		total = DEFAULT_SECONDS
	end
	-- ticks since the last roll; a pool that never rolled carries nothing
	local ticks = if last >= 0 and f > last then f - last else math.huge
	local weight = 0
	for _, s in self.list do
		s.wasHungry = s.denied == last
		if s.wasHungry then
			weight += s.weight
		end
	end
	local reserved = 0
	for _, s in self.list do
		local limit = s:limit()
		-- a share without a limit of its own carries over against the pool's seconds
		local pace = math.min(limit, total)
		s.spent = if pace > 0 and s.spent > pace * ticks
			then math.min(s.spent - pace * ticks, pace * DEBT_TICKS)
			else 0
		s.released = false
		s.reserve = if s.wasHungry then math.min(limit, total * s.weight / weight) else 0
		reserved += held(s)
	end
	self.held = reserved
	self.spent = if self.spent > total * ticks
		then math.min(self.spent - total * ticks, total * DEBT_TICKS)
		else 0
	self.total = total
end

-- sets the options given; the others keep their values
local function configure(s, opts: Options)
	local seconds = opts.seconds
	if type(seconds) == "function" then
		s.seconds = seconds
	elseif type(seconds) == "number" then
		s.seconds = function()
			return seconds
		end
	end
	if type(opts.weight) == "number" and opts.weight > 0 then
		s.weight = opts.weight
	end
	if type(opts.floor) == "number" and opts.floor >= 0 then
		s.floor = opts.floor
	end
	if opts.waiting then
		s.waiting = opts.waiting
	end
end

-- The share named name (a mod id, or "<modId>:<part>" for a separate one). The same name
-- gives the same share; options given again replace the ones they name.
function Pool:get(name: string, options: Options?)
	local s = self.byName[name]
	if not s then
		s = setmetatable({
			pool = self,
			mod = name,
			seconds = nil,
			weight = 1,
			floor = DEFAULT_FLOOR,
			waiting = nil,
			spent = 0,
			reserve = 0,
			released = false,
			denied = -math.huge,
			wasHungry = false,
		}, Share)
		self.byName[name] = s
		table.insert(self.list, s)
	end
	configure(s, options or {})
	return Handle.of(s, SHARE_NAMES)
end

-- Time used over the latest 60 ticks, per share and per owner.
function Pool:stats()
	self:roll()
	local from = self.frame - STATS_TICKS
	local total, mods, owners = 0, {}, {}
	for _, e in self.ring do
		if e.frame >= from and e.frame < self.frame then
			total += e.total
			for m, v in e.mods do
				mods[m] = (mods[m] or 0) + v
			end
			for o, v in e.owners do
				owners[o] = (owners[o] or 0) + v
			end
		end
	end
	local longest, average = Budget.tickLengths()
	local out = {
		ticks = STATS_TICKS,
		budget = self.total,
		seconds = total,
		perTick = total / STATS_TICKS,
		longestTick = longest,
		averageTick = average,
		mods = {},
		owners = {},
	}
	for _, s in self.list do
		local waiting = 0
		if s.waiting then
			local ok, n = pcall(s.waiting)
			waiting = if ok and type(n) == "number" then n else 0
		end
		local spent = mods[s.mod] or 0
		out.mods[s.mod] = {
			seconds = spent,
			perTick = spent / STATS_TICKS,
			limit = s:limit(),
			waiting = waiting,
			hungry = s.wasHungry,
		}
	end
	for o, v in owners do
		out.owners[o] = { seconds = v, perTick = v / STATS_TICKS, name = Owner.name(o) }
	end
	return out
end

local function ms(seconds: number): string
	if seconds == math.huge then
		return "no limit"
	end
	return string.format("%.2f ms", seconds * 1000)
end

-- The stats as lines of text, busiest first.
function Pool:report(): { string }
	local st = self:stats()
	local lines = {
		`gate time over the last {st.ticks} ticks: {ms(st.perTick)} per tick of {ms(st.budget)}; `
			.. `ticks {ms(st.averageTick)} on average, longest {ms(st.longestTick)}`,
	}
	local mods = {}
	for m, v in st.mods do
		table.insert(mods, { m, v })
	end
	table.sort(mods, function(a, b)
		return a[2].seconds > b[2].seconds or (a[2].seconds == b[2].seconds and a[1] < b[1])
	end)
	for _, e in mods do
		local v = e[2]
		table.insert(
			lines,
			`  {e[1]}: {ms(v.perTick)} per tick (limit {ms(v.limit)}), `
				.. `{v.waiting} waiting{if v.hungry then ", hungry" else ""}`
		)
	end
	local owners = {}
	for _, v in st.owners do
		table.insert(owners, v)
	end
	table.sort(owners, function(a, b)
		return a.seconds > b.seconds
	end)
	for i, v in owners do
		if i > 20 then
			table.insert(lines, `  and {#owners - 20} more owners`)
			break
		end
		table.insert(lines, `  owner {v.name}: {ms(v.perTick)} per tick`)
	end
	return lines
end

-- Shares ------------------------------------------------------------------------------

-- The share's own limit for this tick.
function Share:limit(): number
	if not self.seconds then
		return math.huge
	end
	local ok, v = pcall(self.seconds)
	return if ok and type(v) == "number" and v == v then math.max(v, 0) else 0
end

-- Seconds the share may use now; 0 means wait for a later tick. Ask only when there is
-- work to do: a 0 makes the share hungry, so it goes first on the next tick. What the
-- share and the pool carry over counts as used.
function Share:left(): number
	local pool = self.pool
	pool:roll()
	local own = self:limit() - self.spent
	local avail = 0
	if own > 0 then
		local others = pool.held - held(self)
		avail = math.min(own, pool.total - pool.spent - others)
		-- a share that had to wait gets its floor even from an empty pool, unless it already
		-- used that much, this tick or carried over
		local floor = self.floor - self.spent
		if floor > avail and self.wasHungry then
			avail = math.min(own, floor)
		end
	end
	if avail <= 0 then
		self.denied = pool.frame
		return 0
	end
	return avail
end

-- Counts seconds of work against the share, the pool and, for stats, the owner.
function Share:spend(seconds: number, owner: number?)
	if type(seconds) ~= "number" or not (seconds > 0) or seconds == math.huge then
		return
	end
	local pool = self.pool
	pool:roll()
	local before = held(self)
	self.spent += seconds
	pool.held += held(self) - before
	pool.spent += seconds
	local cur = pool.current
	cur.total += seconds
	cur.mods[self.mod] = (cur.mods[self.mod] or 0) + seconds
	if owner then
		cur.owners[owner] = (cur.owners[owner] or 0) + seconds
	end
end

-- Says the share is done for this tick: the rest of its reservation goes to the others.
function Share:release()
	local pool = self.pool
	pool:roll()
	pool.held -= held(self)
	self.released = true
end

-- Whether the share found no time on the tick before this one, so it goes first now.
function Share:hungry(): boolean
	self.pool:roll()
	return self.wasHungry
end

local function measured(self, owner: number?, t: number, ok: boolean, ...)
	self:spend(os.clock() - t, owner)
	if not ok then
		error((...), 0)
	end
	return ...
end

-- Runs fn(...) and spends the time it took, also when fn raises (the error is raised again
-- after); returns what fn returns. The owner may be left out: measure(fn, ...).
function Share:measure(owner: any, fn: any, ...)
	if type(owner) == "function" then
		local t = os.clock()
		return measured(self, nil, t, pcall(owner, fn, ...))
	end
	local t = os.clock()
	return measured(self, owner, t, pcall(fn, ...))
end

-- The server's pool ---------------------------------------------------------------------

local function serverSeconds(): number
	local s = Config.number("serverSeconds")
	return if s > 0 then s else DEFAULT_SECONDS
end

local server = newPool(serverSeconds)

function Share.get(name: string, options: Options?)
	return server:get(name, options)
end

function Share.stats()
	return server:stats()
end

function Share.report(): { string }
	return server:report()
end

return Share
