--!nonstrict
-- Gate QA, run in the server REPL of a world that loads lib_datetime: places every
-- pulse-driven Time gate, wires its Exec Out into an Array Push (one element per pulse) and
-- one output into a base gate, runs ROUNDS cases through each and checks the outputs
-- against the Lua API, Failed against the error, and that each run fired Exec Out exactly
-- once. Then QA_SCHEDULES schedules (50 per pair of gates unless set) go through Cron Next
-- and Cron Next From Fields (and the two Cron Trigger gates) side by side; both must give
-- the same Next and Error, and a trigger pair with Enabled off must show Next 0. The first
-- cases walk each list of edge values in order, so every listed value runs; the rest pick
-- at random. Results go to the log as "[timeqa]" lines (the REPL can't wait).

local Lib = require("@lib_datetime/server/api")
local Test = require("@lib_helpers/server/test")
local Time, Cron = Lib.Time, Lib.Cron
local ROUNDS = QA_ROUNDS or 50
local PAIRS = QA_PAIRS or 8
local Z = 64000
local rig = Test.rig(Z)
local place, wire, show = rig.place, rig.wire, Test.show

rig.clear(-100, -400, 4000, 2400, 200)

local function say(s: string)
	print("[timeqa] " .. s)
end

local function plain(v)
	if typeof(v) == "integer" then
		return integer.tonumber(v)
	end
	return v
end

-- a counter: an Array Var and a Push on the gate's Exec Out
local function counter(g, x: number, y: number)
	local arr = place("B_1x1_Gate_Variable_Array", x, y)
	local app = place("B_1x1_Gate_Exec_ArrayVar_Push", x + 20, y)
	wire(g, "ExecOut", app, "exec")
	wire(arr, "arrayVarRef", app, "arrayVarRef")
	return arr
end
local function count(arr): number
	local n = 0
	for _ in arr.value or {} do
		n += 1
	end
	return n
end

local ADD = "B_1x1_Gate_Expr_MathAdd"
local CONCAT = "B_1x1_Gate_Expr_String_Concatenate"

local IDS = {
	"current_date_time",
	"date_parts",
	"make_time",
	"parse_date",
	"format_date_zone",
	"add_to_date",
	"cron_next",
	"cron_fields_next",
}
-- the output a base gate reads through a wire
local READ = {
	current_date_time = { "UnixTime", ADD },
	date_parts = { "Hour", ADD },
	make_time = { "UnixTime", ADD },
	parse_date = { "UnixTime", ADD },
	format_date_zone = { "Text", CONCAT },
	add_to_date = { "Result", ADD },
	cron_next = { "Next", ADD },
	cron_fields_next = { "Next", ADD },
}

local rigs = {}
for gi, id in IDS do
	local x = gi * 200
	local r = { id = id }
	r.gate = place("lib_datetime:" .. id .. "_gate", x, 0)
	r.arr = counter(r.gate, x, 60)
	local rd = READ[id]
	r.read = place(rd[2], x, -60)
	if rd[2] == ADD then
		r.read.inputB = 0
	else
		r.read.inputB = ""
		r.read.separator = ""
	end
	wire(r.gate, rd[1], r.read, "inputA")
	r.readPort = rd[1]
	rigs[id] = r
end

-- Expression and Fields pairs: Next gates and Trigger gates
local pairsList = {}
for k = 1, PAIRS do
	local x = 1800 + k * 120
	table.insert(pairsList, {
		expr = place("lib_datetime:cron_next_gate", x, 0),
		fields = place("lib_datetime:cron_fields_next_gate", x, 40),
		texpr = place("lib_datetime:cron_trigger_gate", x, 80),
		tfields = place("lib_datetime:cron_fields_trigger_gate", x, 120),
	})
end

-- random cases
local rand, pick = Test.random(424242)
-- the case number: case k of the first #list cases takes list[k]
local ROUND = 0
local function edge(list)
	return if ROUND <= #list then list[ROUND] else pick(list)
end
local ZONES = {
	"UTC",
	"America/New_York",
	"Europe/London",
	"Australia/Lord_Howe",
	"Asia/Kolkata",
	"Pacific/Chatham",
	"Europe/Dublin",
	"",
	"+05:30",
	"-0800",
	"Mars/Base",
	"america/new_york",
	"Asia/Tehran",
	"Antarctica/Troll",
}
local TEXTS = {
	"2026-12-15",
	"2026-12-15T09:30:15Z",
	"2026-12-15T09:30:15.75+05:30",
	"2026-03-08T02:30",
	"2026-11-01 01:30:00",
	"20261215T0930",
	"2026-W51-2",
	"2026-02-30",
	"not a date",
	"",
	"2026-12-15T24:00",
	"9999-12-31T23:59:59Z",
}
local FORMATS = {
	"%Y-%m-%d %H:%M:%S",
	"%A %e %B %Y %l:%M %p",
	"%a %b %d %y %I:%M:%S %P",
	"%j %w %%",
	"",
	"plain",
	"%q%",
	"%H:%M",
}
local MIN_T, MAX_T = -2208988800, 4102444800 -- 1900 to 2100
local EDGE_TIMES = {
	0,
	-1,
	1772953199,
	1772953200,
	1793512799,
	1793516400,
	253402300799,
	-62135596800,
}
local function randTime(): number
	if ROUND <= #EDGE_TIMES then
		return EDGE_TIMES[ROUND]
	elseif rand(10) == 1 then
		return pick(EDGE_TIMES)
	end
	return MIN_T + (rand(1000000) - 1) * ((MAX_T - MIN_T) // 1000000) + rand(86400)
end
-- seconds: mostly 0 or empty (five fields), else a seconds field in front
local SEC_TOK = { "0", "0", "", "", "*", "*/10", "30", "0,30", "15-45/15", "59", "*/7", " 0 " }
local MIN_TOK = { "*", "0", "30", "*/15", "0-29", "0,30", "5/20", "59", "*/7", "", "10-50/10" }
local HOUR_TOK = { "*", "9", "0", "9-17", "*/2", "2", "1-3", "23", "22-2", "", "8,12,18" }
local DOM_TOK = { "*", "1", "15", "L", "15W", "1-7", "*/10", "31", "?", "1,15", "28-L" }
local MON_TOK = { "*", "1", "JAN", "jun-aug", "*/3", "2", "12", "Feb,Mar", "", "nov-feb" }
local DOW_TOK = { "*", "MON", "1-5", "SAT,SUN", "FRI#2", "L5", "0", "7", "mon-fri", "?", "sun#1" }
-- one field in twenty is one of these
local BAD_TOK = { "60", "24", "13", "8", "5#6", "LW", "0", "x", "1-", "*/0", "a b" }

local function token(list)
	return if rand(20) == 1 then pick(BAD_TOK) else edge(list)
end

local function cronCase()
	return {
		Second = token(SEC_TOK),
		Minute = token(MIN_TOK),
		Hour = token(HOUR_TOK),
		DayOfMonth = token(DOM_TOK),
		Month = token(MON_TOK),
		DayOfWeek = token(DOW_TOK),
		After = if rand(5) == 1 then 0 else randTime(),
		Zone = edge(ZONES),
	}
end

local function caseFor(id: string)
	local c = { Zone = edge(ZONES) }
	if id == "date_parts" or id == "format_date_zone" or id == "add_to_date" then
		c.UnixTime = randTime()
	end
	if id == "make_time" then
		c.Year, c.Month, c.Day =
			edge({ 2026, 2024, 1970, 1, 9999, 0, 10000 }),
			rand(13) - 1 + (if rand(4) == 1 then 0 else 1),
			rand(32)
		c.Hour, c.Minute, c.Second, c.Later =
			edge({ 0, 1, 2, 3, 12, 23, 24 }), rand(61) - 1, rand(61) - 1, rand(2) == 1
	elseif id == "parse_date" then
		c.Text = edge(TEXTS)
	elseif id == "format_date_zone" then
		c.Format = edge(FORMATS)
	elseif id == "add_to_date" then
		c.Months, c.Days =
			edge({ 0, 1, -1, 12, -13, 1200, rand(100) - 50 }),
			edge({ 0, 1, -1, 31, 365, -400, rand(1000) - 500 })
	elseif id == "cron_next" then
		local cc = cronCase()
		local okE, joined = pcall(
			Cron.fromFields,
			cc.Minute,
			cc.Hour,
			cc.DayOfMonth,
			cc.Month,
			cc.DayOfWeek,
			cc.Second
		)
		c.Expression = edge({
			"0 9 * * MON",
			"*/15 * * * *",
			"@daily",
			"30 2 * * *",
			"0 0 L * *",
			"0 12 * * FRI#2",
			"bad",
			"0 0 30 2 *",
			"*/10 * * * * *",
			"30 0 9 * * MON",
			"0 0 9 * * MON 2027",
			if okE then joined else "* *",
		})
		c.After = pick({ 0, randTime(), randTime() })
	elseif id == "cron_fields_next" then
		for k, v in cronCase() do
			c[k] = v
		end
		if rand(5) == 1 then
			c.After = 0
		end
	end
	return c
end

local try = Test.try
local function partsWant(p)
	return {
		Year = p.year,
		Month = p.month,
		Day = p.day,
		Hour = p.hour,
		Minute = p.minute,
		Second = p.second,
		Weekday = p.weekday,
	}
end
local PART_DEFAULTS =
	{ Year = 0, Month = 0, Day = 0, Hour = 0, Minute = 0, Second = 0, Weekday = 0 }

local function afterOf(v: number): number
	return if v == 0 then os.time() else v
end

-- What fn(after) gives for After v, as ok and result. After 0 is the time the gate ran,
-- which can be up to `back` seconds before now: a schedule with seconds can give another
-- Next for each of those, so the one equal to the gate's Next (got) is taken when there is one.
local function nowOrBefore(fn, v: number, got, back: number)
	if v ~= 0 then
		return try(fn, v)
	end
	local t = os.time()
	for a = t - back, t do
		local ok, n = try(fn, a)
		if ok and show(n) == show(got) then
			return ok, n
		end
	end
	return try(fn, t)
end

-- what the gate should show, from the Lua API; nil fields are not checked
local EXPECT = {}
function EXPECT.current_date_time(c, g)
	local t = plain(g.UnixTime)
	local ok, p = try(Time.parts, t, c.Zone)
	if not ok then
		local w = table.clone(PART_DEFAULTS)
		w.UnixTime, w.Error = 0, p
		return w
	end
	local w = partsWant(p)
	w.UnixTime, w.Error = t, ""
	return w, math.abs(t - os.time()) <= 2
end
function EXPECT.date_parts(c)
	local ok, p = try(Time.parts, c.UnixTime, c.Zone)
	if not ok then
		local w = table.clone(PART_DEFAULTS)
		w.DayOfYear, w.Offset, w.DaylightSaving, w.Abbreviation, w.Error = 0, 0, false, "", p
		return w
	end
	local w = partsWant(p)
	w.DayOfYear, w.Offset, w.DaylightSaving, w.Abbreviation, w.Error =
		p.yearDay, p.offset, p.dst, p.abbreviation, ""
	return w
end
function EXPECT.make_time(c)
	local ok, t = try(Time.make, {
		year = c.Year,
		month = c.Month,
		day = c.Day,
		hour = c.Hour,
		minute = c.Minute,
		second = c.Second,
		fold = if c.Later then 1 else 0,
	}, c.Zone)
	return { UnixTime = if ok then t else 0, Error = if ok then "" else t }
end
function EXPECT.parse_date(c)
	local ok, t, off = try(Time.parse, c.Text, c.Zone)
	return {
		UnixTime = if ok then t // 1 else 0,
		Offset = if ok then off else 0,
		Error = if ok then "" else t,
	}
end
function EXPECT.format_date_zone(c)
	local ok, s = try(Time.format, c.UnixTime, c.Format, c.Zone)
	return { Text = if ok then s else "", Error = if ok then "" else s }
end
function EXPECT.add_to_date(c)
	local ok, t = try(Time.add, c.UnixTime, { months = c.Months, days = c.Days }, c.Zone)
	return { Result = if ok then t else 0, Error = if ok then "" else t }
end
function EXPECT.cron_next(c, g)
	local ok, t = nowOrBefore(function(a)
		return Cron.next(c.Expression, a, c.Zone)
	end, c.After, g.Next, 1)
	return { Next = if ok then t else 0, Error = if ok then "" else t }
end
function EXPECT.cron_fields_next(c, g)
	local ok, t = nowOrBefore(function(a)
		return Cron.next(
			Cron.fromFields(c.Minute, c.Hour, c.DayOfMonth, c.Month, c.DayOfWeek, c.Second),
			a,
			c.Zone
		)
	end, c.After, g.Next, 1)
	return { Next = if ok then t else 0, Error = if ok then "" else t }
end

local function setInputs(g, c)
	for k, v in c do
		g[k] = v
	end
end

task.spawn(function()
	local ok, err = pcall(function()
		local runs, diffs, failedRuns, pulseBad = 0, 0, 0, 0
		for k = 1, ROUNDS do
			ROUND = k
			local cases = {}
			for _, id in IDS do
				cases[id] = caseFor(id)
				setInputs(rigs[id].gate, cases[id])
			end
			task.wait(0.05)
			local before = {}
			for _, id in IDS do
				before[id] = count(rigs[id].arr)
				rigs[id].gate.Exec = true
			end
			task.wait(0.15)
			for _, id in IDS do
				local r, c, g = rigs[id], cases[id], rigs[id].gate
				local want, extra = EXPECT[id](c, g)
				local bad = {}
				for name, v in want do
					if show(g[name]) ~= show(v) then
						table.insert(bad, name .. " got " .. show(g[name]) .. " want " .. show(v))
					end
				end
				if extra == false then
					table.insert(bad, "UnixTime is not the current time")
				end
				if show(r.read.output) ~= show(want[r.readPort]) then
					table.insert(
						bad,
						"via base gate " .. r.readPort .. " got " .. show(r.read.output)
					)
				end
				local wantFailed = want.Error ~= ""
				if g.Failed ~= wantFailed then
					table.insert(bad, "Failed " .. tostring(g.Failed))
				end
				local pulses = count(r.arr) - before[id]
				if pulses ~= 1 then
					pulseBad += 1
					table.insert(bad, "Exec Out fired " .. pulses .. " times")
				end
				runs += 1
				if wantFailed then
					failedRuns += 1
				end
				if #bad > 0 then
					diffs += 1
					if diffs <= 30 then
						local parts = {}
						for kk, vv in c do
							table.insert(parts, kk .. "=" .. show(vv))
						end
						say(
							"DIFF "
								.. id
								.. " #"
								.. k
								.. " {"
								.. table.concat(parts, ",")
								.. "}: "
								.. table.concat(bad, "; ")
						)
					end
				end
			end
		end
		say(
			string.format(
				"gates: %d runs (%d failed as expected), %d differences, "
					.. "%d runs without exactly one Exec Out",
				runs,
				failedRuns,
				diffs,
				pulseBad
			)
		)

		-- Expression vs Fields
		local schedules, pdiffs, valid = 0, 0, 0
		local rounds = math.ceil((QA_SCHEDULES or 50 * PAIRS) / PAIRS)
		for k = 1, rounds do
			local list = {}
			for i, p in pairsList do
				ROUND = (k - 1) * #pairsList + i
				local c = cronCase()
				local okE, expr = pcall(
					Cron.fromFields,
					c.Minute,
					c.Hour,
					c.DayOfMonth,
					c.Month,
					c.DayOfWeek,
					c.Second
				)
				if not okE then
					-- a field holding a space: give the Expression gate the fields as they are
					expr = table.concat(
						{ c.Second, c.Minute, c.Hour, c.DayOfMonth, c.Month, c.DayOfWeek },
						" "
					)
				end
				local on = rand(4) ~= 1
				p.expr.Expression, p.expr.After, p.expr.Zone = expr, c.After, c.Zone
				p.texpr.Expression, p.texpr.Zone, p.texpr.Enabled = expr, c.Zone, on
				for _, f in { "Second", "Minute", "Hour", "DayOfMonth", "Month", "DayOfWeek" } do
					p.fields[f] = c[f]
					p.tfields[f] = c[f]
				end
				p.fields.After, p.fields.Zone, p.tfields.Zone, p.tfields.Enabled =
					c.After, c.Zone, c.Zone, on
				table.insert(list, { p, c, expr, okE, on })
			end
			task.wait(0.05)
			for _, item in list do
				item[1].expr.Exec = true
				item[1].fields.Exec = true
			end
			task.wait(1.2) -- triggers read changed inputs and plan within a few ticks
			for _, item in list do
				local p, c, expr, joined, on = item[1], item[2], item[3], item[4], item[5]
				schedules += 1
				local bad = {}
				-- a field holding a space fails both ways, with different reasons
				local sameError = p.expr.Error == p.fields.Error or not joined
				if
					show(p.expr.Next) ~= show(p.fields.Next)
					or not sameError
					or p.expr.Failed ~= p.fields.Failed
				then
					table.insert(
						bad,
						"Next gates: expression "
							.. show(p.expr.Next)
							.. " "
							.. show(p.expr.Error)
							.. " vs fields "
							.. show(p.fields.Next)
							.. " "
							.. show(p.fields.Error)
					)
				end
				if
					show(p.texpr.Next) ~= show(p.tfields.Next)
					or not (p.texpr.Error == p.tfields.Error or not joined)
					or p.texpr.Failed ~= p.tfields.Failed
				then
					table.insert(
						bad,
						"Trigger gates: expression "
							.. show(p.texpr.Next)
							.. " "
							.. show(p.texpr.Error)
							.. " vs fields "
							.. show(p.tfields.Next)
							.. " "
							.. show(p.tfields.Error)
					)
				end
				if not on and show(p.texpr.Next) ~= "0" then
					table.insert(bad, "Trigger with Enabled off shows Next " .. show(p.texpr.Next))
				end
				local okN, n = nowOrBefore(function(a)
					return Cron.next(
						Cron.fromFields(
							c.Minute,
							c.Hour,
							c.DayOfMonth,
							c.Month,
							c.DayOfWeek,
							c.Second
						),
						a,
						c.Zone
					)
				end, c.After, p.expr.Next, 2)
				if show(p.expr.Next) ~= show(if okN then n else 0) then
					table.insert(bad, "Next gate vs Lua " .. show(if okN then n else n))
				end
				if okN then
					valid += 1
				end
				if #bad > 0 then
					pdiffs += 1
					if pdiffs <= 20 then
						say(
							"PAIR DIFF "
								.. expr
								.. " after "
								.. c.After
								.. " in "
								.. show(c.Zone)
								.. (if on then "" else " (off)")
								.. ": "
								.. table.concat(bad, "; ")
						)
					end
				end
			end
		end
		say(
			string.format(
				"fields vs expression: %d schedules (%d valid), %d differences",
				schedules,
				valid,
				pdiffs
			)
		)
		for _, f in rig.fails do
			say("WIRE FAIL " .. f)
		end
		say("done")
	end)
	if not ok then
		say("ERROR " .. tostring(err))
	end
end)
return "started"
