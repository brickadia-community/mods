--!nonstrict
-- Cron Trigger simulation: runs server/triggers.luau's tick on a private set of triggers
-- (Triggers.new(), which shares nothing with the world's triggers) against a simulated
-- clock and stand-in components, over a span around a clock change in each zone, and checks
-- that every trigger fired exactly once at each time Cron.next lists, no earlier than that
-- time and less than one step after it. Schedules with seconds run in one-second steps over
-- the hour around each clock change, and a run that turns Enabled off and on checks that
-- nothing fires while it is off and that the missed times are skipped.

local Triggers = require("../triggers")
local Cron = require("../cron")

local Sim = {}

-- each zone with a start a little before a clock change, at local midnight or 01:00
Sim.ZONES = {
	{ "America/New_York", 1793419200 }, -- 2026-10-31 00:00, before the fall-back
	{ "Europe/London", 1774656000 }, -- 2026-03-28 00:00, before the spring-forward
	{ "Australia/Lord_Howe", 1775224800 }, -- 2026-04-04 01:00, before the half-hour fall-back
	{ "Pacific/Chatham", 1790334900 }, -- 2026-09-26 00:00, before the 02:45 spring-forward
}
Sim.EXPRS = {
	"* * * * *",
	"*/15 * * * *",
	"30 1 * * *",
	"0 2 * * *",
	"0,30 2 * * *",
	"45 1-3 * * *",
	"@hourly",
	"15 2 * * SUN",
	"0 0 L * *",
}
-- each zone's clock change, the middle of the hour the schedules with seconds run over
Sim.CHANGES = {
	{ "America/New_York", 1793512800 }, -- 2026-11-01 02:00 EDT becomes 01:00 EST
	{ "Europe/London", 1774746000 }, -- 2026-03-29 01:00 GMT becomes 02:00 BST
	{ "Australia/Lord_Howe", 1775314800 }, -- 2026-04-05 02:00 becomes 01:30
	{ "Pacific/Chatham", 1790431200 }, -- 2026-09-27 02:45 becomes 03:45
}
Sim.SECONDS = {
	"* * * * * *",
	"*/10 * * * * *",
	"30 */15 * * * *",
	"0,30 * 1-3 * * *",
	"15 30 1 * * *",
	"*/7 0-10 * * * *",
	"0 * * * * *",
}

-- a stand-in for the lib_helpers functions the triggers use, with no time pool
local function helpers()
	local Real = require("@lib_helpers/server/api")
	return {
		fieldText = Real.fieldText,
		restricted = function()
			return false
		end,
		str = function(v)
			return if v == nil then "" else tostring(v)
		end,
		set = function(c, k, v)
			c[k] = v
			return true
		end,
	}
end

-- Runs every expression of exprs (default Sim.EXPRS) in zone from start for span seconds in
-- step-second ticks. Returns the number of fires and, for each expression, a list of what
-- went wrong.
function Sim.run(
	zone: string,
	start: number,
	step: number,
	span: number,
	exprs: { string }?
): (number, { { string } })
	local list = exprs or Sim.EXPRS
	local sim = Triggers.new()
	local comps, fires = {}, {}
	for i, e in list do
		local c =
			{ alive = true, Expression = e, Zone = zone, Next = 0, Error = "", Failed = false }
		comps[i] = c
		fires[c] = {}
	end
	local now = start
	sim.clock = function()
		return now
	end
	sim.onFire = function(c, at)
		table.insert(fires[c], { at, now })
	end
	sim.useHelpers(helpers())
	for _, c in comps do
		sim.track(c, "cron_trigger")
	end
	sim.tick()
	local first = now
	while now < start + span do
		now += step
		sim.tick()
	end
	local problems, total = {}, 0
	for i, c in comps do
		local expr, bad = list[i], {}
		problems[i] = bad
		local want, t = {}, first
		while true do
			local ok, n = pcall(Cron.next, expr, t, zone)
			if not ok or n > now then
				break
			end
			table.insert(want, n)
			t = n
		end
		local got = fires[c]
		total += #got
		local seen = {}
		for k, f in got do
			if seen[f[1]] then
				table.insert(bad, expr .. " fired twice for " .. f[1])
			end
			seen[f[1]] = true
			if f[2] < f[1] or f[2] - f[1] >= step then
				table.insert(bad, expr .. " fired for " .. f[1] .. " at " .. f[2])
			end
			if want[k] ~= f[1] then
				table.insert(
					bad,
					expr
						.. " fire "
						.. k
						.. " was "
						.. f[1]
						.. ", Cron.next says "
						.. tostring(want[k])
				)
				break
			end
		end
		if #got ~= #want then
			table.insert(bad, expr .. " fired " .. #got .. " times, want " .. #want)
		end
	end
	return total, problems
end

-- Turns Enabled off at start + 100 and on again at start + 400, in one-second ticks until
-- start + 700, for each expression of Sim.TOGGLE. Half the triggers are told of each change
-- (as the game's Changed event does); the others only of turning on, so they must notice
-- turning off when they are due. Checks that nothing fires while off, that Next is 0 then
-- (for those told),
-- and that every fire is a time Cron.next lists from start, or from start + 400 after it.
Sim.TOGGLE = { "* * * * * *", "*/10 * * * * *", "* * * * *", "*/5 * * * *", "0 0 * * *" }
function Sim.toggle(zone: string, start: number): (number, { string })
	local sim = Triggers.new()
	local items = {}
	local now = start
	sim.clock = function()
		return now
	end
	sim.onFire = function(c, at)
		table.insert(items[c].fires, { at, now })
	end
	sim.useHelpers(helpers())
	for _, e in Sim.TOGGLE do
		for told = 0, 1 do
			local c = {
				alive = true,
				Expression = e,
				Zone = zone,
				Enabled = true,
				Next = 0,
				Error = "",
				Failed = false,
			}
			items[c] = { expr = e, told = told == 1, fires = {} }
			sim.track(c, "cron_trigger")
		end
	end
	local off, on, stop = start + 100, start + 400, start + 700
	local bad, total = {}, 0
	sim.tick()
	while now < stop do
		now += 1
		if now == off or now == on then
			for c, it in items do
				c.Enabled = now == on
				if it.told or now == on then
					sim.track(c, "cron_trigger")
				end
			end
		end
		sim.tick()
		if now == on - 1 then
			for c, it in items do
				if it.told and (c.Next ~= 0 or c.Failed) then
					table.insert(bad, it.expr .. " shows Next " .. tostring(c.Next) .. " while off")
				end
			end
		end
	end
	for c, it in items do
		local want = {}
		for _, span in { { start, off - 1 }, { on, stop } } do
			local t = span[1]
			while true do
				local ok, n = pcall(Cron.next, it.expr, t, zone)
				if not ok or n > span[2] then
					break
				end
				table.insert(want, n)
				t = n
			end
		end
		total += #it.fires
		local name = it.expr .. (if it.told then " (told)" else "")
		for k, f in it.fires do
			if f[1] >= off and f[1] <= on then
				table.insert(bad, name .. " fired for " .. f[1] .. " while off")
			elseif want[k] ~= f[1] then
				table.insert(
					bad,
					name .. " fire " .. k .. " was " .. f[1] .. ", want " .. tostring(want[k])
				)
				break
			end
		end
		if #it.fires ~= #want then
			table.insert(bad, name .. " fired " .. #it.fires .. " times, want " .. #want)
		end
	end
	return total, bad
end

-- The README's Enabled example: a trigger on 0 * * * * turned off at 09:59 and on again at
-- 10:30 on 2027-01-15 (UTC). Returns its fires up to 11:30, as ISO text.
function Sim.enabledExample(): { string }
	local Time = require("../time")
	local sim = Triggers.new()
	local now = Time.make({ year = 2027, month = 1, day = 15, hour = 9, minute = 58, second = 30 })
	local off, on, stop = now + 30, now + 32 * 60, now + 92 * 60
	local fires = {}
	sim.clock = function()
		return now
	end
	sim.onFire = function(_, at)
		table.insert(fires, Time.iso(at))
	end
	sim.useHelpers(helpers())
	local c = {
		alive = true,
		Expression = "0 * * * *",
		Zone = "UTC",
		Enabled = true,
		Next = 0,
		Error = "",
		Failed = false,
	}
	sim.track(c, "cron_trigger")
	sim.tick()
	while now < stop do
		now += 15
		if now == off or now == on then
			c.Enabled = now == on
			sim.track(c, "cron_trigger")
		end
		sim.tick()
	end
	return fires
end

-- Three days in 15-second steps, and the hour around each clock change in one-second steps
-- for the schedules with seconds: one check per zone and expression. Then one check per
-- zone for turning Enabled off and on. Each simulation runs in a describe of its own, so a
-- run spread over ticks can wait between them; a raise there counts as one failure and
-- skips that zone's checks.
function Sim.suite(T)
	T.describe("trigger simulation", function()
		for _, s in Sim.ZONES do
			local total, problems
			T.describe(s[1], function()
				total, problems = Sim.run(s[1], s[2], 15, 3 * 86400)
			end)
			if total then
				T.check(s[1] .. " fires", total > 0, tostring(total))
				for i, list in problems do
					T.check(s[1] .. " " .. Sim.EXPRS[i], #list == 0, list[1])
				end
			end
		end
		for _, s in Sim.CHANGES do
			local total, problems
			T.describe(s[1], function()
				total, problems = Sim.run(s[1], s[2] - 1800, 1, 3600, Sim.SECONDS)
			end)
			if total then
				T.check(s[1] .. " fires every second", total > 3600, tostring(total))
				for i, list in problems do
					T.check(s[1] .. " " .. Sim.SECONDS[i], #list == 0, list[1])
				end
			end
		end
		for _, s in Sim.CHANGES do
			local total, bad
			T.describe(s[1], function()
				total, bad = Sim.toggle(s[1], s[2] - 300)
			end)
			if total then
				T.check(
					s[1] .. " Enabled off and on",
					total > 0 and #bad == 0,
					bad[1] or tostring(total)
				)
			end
		end
	end)
end

return Sim
