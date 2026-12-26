--!nonstrict
-- Runs the Big Numbers gates of gate_specs.luau: the pure gates through lib_helpers' gate
-- runner, and Change Big Var and Spend Big Var through var.luau. Each call reads its inputs
-- as text (see value.luau), calls the Lua API and returns its outputs. A failure writes the
-- outputs' defaults and the reason to Error; exec gates set Failed and fire Exec Out either
-- way.
--
-- Pure gate time is shared: once tickSeconds() of it is spent in a tick, later gates wait
-- for the next tick (and keep their old outputs until then).
--
-- Long work (a 300-digit powmod takes 0.2 s, a 10,000-digit divide 27 ms) runs in slices:
-- each gate call runs in a coroutine, and the Big loops yield once the tick's share of
-- workSeconds() is used up (see slice.luau). The rest goes on in later ticks as a deferred
-- run (lib_helpers' kit:later), oldest first, and the outputs come when it ends. A new
-- input while a run works replaces that run. The Var gates' changes draw on the same
-- workSeconds(). The slices also draw on lib_helpers' time pool for all mods. Both times
-- come from the Big Number Limits rule (see rule.luau).
--
-- Each run uses LIMITS, or RESTRICTED_LIMITS when lib_helpers calls the gate's owner
-- restricted.

local Specs = require("../define/gate_specs")
local Value = require("./value")
local Format = require("./format")
local Idle = require("./idle")
local Var = require("./var")
local Slice = require("./slice")
local Limits = require("./limits")

local Gates = {}

local LIMITS = Limits.LIMITS
local RESTRICTED_LIMITS = Limits.RESTRICTED_LIMITS
local Rule = require("./rule")
-- time the pure gates may take in one tick, together
local function tickSeconds(): number
	return Rule().tickSeconds
end
local MAX_COUNT = 2 ^ 53
-- time all sliced gate work and Var changes may take in one tick, together
local function workSeconds(): number
	return Rule().workSeconds
end
-- most deferred runs at once; more fail
local MAX_RUNNING = 1000
-- run by var.luau, not by the gate runner
local VAR_GATES = { change_big_var = true, spend_big_var = true }

local Helpers, int, str, kit
-- from start: the slices' share of lib_helpers' time pool, and the task running drain()
local workShare = nil
local ticker = nil

local function text(x): string
	return Value.text(x)
end

-- The limits for runs of c: RESTRICTED_LIMITS for owners lib_helpers calls restricted.
local function limitsFor(c)
	local test = Var._restricted
	if test then
		return if test(c) then RESTRICTED_LIMITS else LIMITS
	end
	return Helpers.limitFor(c, LIMITS, RESTRICTED_LIMITS)
end
Gates.limitsFor = limitsFor

-- Each call takes the component and the limits for the run (LIMITS when left out).
local RUN = {}

function RUN.big_add(c, L)
	L = L or LIMITS
	return { Result = text(Value.add(str(c.A), str(c.B), L)) }
end

function RUN.big_subtract(c, L)
	L = L or LIMITS
	return { Result = text(Value.sub(str(c.A), str(c.B), L)) }
end

function RUN.big_multiply(c, L)
	L = L or LIMITS
	return { Result = text(Value.mul(str(c.A), str(c.B), L)) }
end

function RUN.big_divide(c, L)
	L = L or LIMITS
	local q, r = Value.divide(str(c.A), str(c.B), c.Truncate == true, L)
	return { Quotient = text(q), Remainder = text(r) }
end

function RUN.big_power(c, L)
	L = L or LIMITS
	return { Result = text(Value.power(str(c.Base), str(c.Exponent), str(c.Modulus), L)) }
end

function RUN.big_compare(c, L)
	L = L or LIMITS
	local order = Value.compare(str(c.A), str(c.B), L)
	return { Order = order, Less = order < 0, Equal = order == 0, Greater = order > 0 }
end

function RUN.big_min_max(c, L)
	L = L or LIMITS
	local a, b = str(c.A), str(c.B)
	local order = Value.compare(a, b, L)
	return { Min = if order <= 0 then a else b, Max = if order >= 0 then a else b }
end

function RUN.big_format(c, L)
	L = L or LIMITS
	return {
		Text = Format.format(
			Value.read(str(c.Value), L),
			int(c.Style),
			int(c.Digits),
			c.Trim == true,
			L
		),
	}
end

function RUN.big_parse(c, L)
	L = L or LIMITS
	local s = str(c.Text)
	local x = if c.Whole == true then Format.parseBig(s, L) else Value.read(s, L)
	return { Value = text(x), Exact = Value.isExact(x) }
end

function RUN.big_to_number(c, L)
	L = L or LIMITS
	local n = Value.tonumber(str(c.Value), L)
	if n == math.huge or n == -math.huge then
		error("Value is past 1.8e308, the largest regular number", 0)
	end
	return { Number = n }
end

function RUN.big_percent(c, L)
	L = L or LIMITS
	return { Percent = Idle.percent(Value.read(str(c.Value), L), Value.read(str(c.Goal), L)) }
end

function RUN.upgrade_cost(c, L)
	L = L or LIMITS
	return {
		Cost = text(
			Idle.cost(Value.read(str(c.Base), L), tonumber(c.Rate) or 0, int(c.Owned), int(c.Count))
		),
	}
end

function RUN.buy_max(c, L)
	L = L or LIMITS
	local base, rate, owned = Value.read(str(c.Base), L), tonumber(c.Rate) or 0, int(c.Owned)
	local n, cost = Idle.buyMax(base, rate, owned, Value.read(str(c.Money), L))
	if n > MAX_COUNT then
		n = MAX_COUNT
		cost = Idle.cost(base, rate, owned, n)
	end
	return { Count = n, Cost = text(cost) }
end

-- Lua callers and tests: the runner's calls by gate id
Gates.RUN = RUN

-- Slices -----------------------------------------------------------------------------

-- this tick's workSeconds(), less what was used, and the tick it is for
local pool = { frame = -1, left = 0 }
-- runs that go on in later ticks, oldest first, from queue[head]
local queue = {}
local head = 1

local function frameNow(): number
	return if Helpers and Helpers.frame then Helpers.frame() else 0
end

local function timeLeft(): number
	local f = frameNow()
	if pool.frame ~= f then
		pool.frame, pool.left = f, workSeconds()
	end
	return math.max(pool.left, 0)
end

-- The seconds slices may use now: what is left of this tick's workSeconds() and of the
-- share.
local function available(): number
	local seconds = timeLeft()
	if workShare and seconds > 0 then
		seconds = math.min(seconds, workShare:left())
	end
	return seconds
end

-- Counts seconds of work against workSeconds(), and with charge against the share, for
-- owner. Work inside a gate runner call is already charged by the runner.
local function spend(seconds: number, owner: number?, charge: boolean)
	timeLeft()
	pool.left -= seconds
	if charge and workShare then
		workShare:spend(seconds, owner)
	end
end

-- Runs job's coroutine for up to seconds. Returns true once the call has ended, with
-- job.ok and job.result set.
local function step(job, seconds: number, charge: boolean, ...): boolean
	local t = os.clock()
	local ok, result = Slice.resume(job.co, t + seconds, ...)
	spend(os.clock() - t, job.owner, charge)
	if coroutine.status(job.co) ~= "dead" then
		return false
	end
	job.ok, job.result = ok, result
	return true
end

-- Goes on with the waiting runs, oldest first, while the tick has time.
local function drainRuns()
	while head <= #queue do
		local job = queue[head]
		if not job.stopped and job.run:active() then
			local seconds = available()
			if seconds <= 0 or not step(job, seconds, true) then
				break
			end
			head += 1
			if job.ok then
				pcall(job.run.finish, job.run, job.result)
			else
				pcall(job.run.fail, job.run, job.result)
			end
		else
			head += 1
		end
	end
	if head > #queue then
		table.clear(queue)
		head = 1
	elseif head > 64 then
		queue = table.move(queue, head, #queue, 1, {})
		head = 1
	end
end

-- what var.luau runs on (see Var.bind)
local TIME = {
	available = available,
	step = step,
	spend = function(seconds: number, owner: number?)
		spend(seconds, owner, true)
	end,
	limitsFor = limitsFor,
	frame = frameNow,
	ensure = function()
		if ticker then
			ticker:ensure()
		end
	end,
}

-- Each tick: the Var changes' writes, then the waiting runs and Var changes (each going
-- first on every other tick), then the writes of what ended this tick.
local function drain()
	Var.bind(Helpers, TIME)
	Var.flush(true)
	if frameNow() % 2 == 0 then
		drainRuns()
		Var.drain()
	else
		Var.drain()
		drainRuns()
	end
	Var.flush(false)
	if head > #queue and not Var.busy() and workShare then
		workShare:release()
	end
end

-- whether runs that still work are waiting
local function waiting(): boolean
	while head <= #queue and queue[head].stopped do
		head += 1
	end
	return head <= #queue
end

-- A gate call run in slices: what fits in this tick now, the rest as a deferred run. New
-- calls wait behind the runs already waiting.
local function sliced(call)
	return function(c)
		local job = {
			co = coroutine.create(call),
			stopped = false,
			limits = limitsFor(c),
			owner = if Helpers.ownerOf then Helpers.ownerOf(c) else nil,
		}
		local seconds = if waiting() then 0 else available()
		if step(job, seconds, false, c, job.limits) then
			if job.ok then
				return job.result
			end
			error(job.result, 0)
		end
		if kit:running() >= MAX_RUNNING then
			return false, "Too many Big Numbers gates are working at once"
		end
		if kit.canLater and not kit:canLater(c) then
			return false, "This owner has too many Big Numbers gates working at once"
		end
		job.run = kit:later(c, function()
			job.stopped = true
		end)
		table.insert(queue, job)
		return job.run
	end
end

function Gates.start(helpers)
	Helpers = helpers
	int, str = Helpers.int, Helpers.str
	local calls = {}
	for id, call in RUN do
		calls[id] = sliced(call)
	end
	local specs = {}
	for _, g in Specs do
		if not VAR_GATES[g.id] then
			table.insert(specs, g)
		end
	end
	workShare = if Helpers.share
		then Helpers.share("lib_bignum:work", { seconds = workSeconds })
		else nil
	-- started here, not from a gate call: a pure gate's Execute handler can't start tasks
	if ticker then
		ticker:stop()
	end
	ticker = Helpers.ticker(drain)
	ticker:start()
	kit = Helpers.gates({
		mod = "lib_bignum",
		specs = specs,
		run = calls,
		tickSeconds = tickSeconds,
		maxWaiting = Limits.MAX_WAITING,
		name = "Big Numbers",
	})
	kit:start()
	Var._start(Helpers, TIME)
	Gates.kit = kit
end

return Gates
