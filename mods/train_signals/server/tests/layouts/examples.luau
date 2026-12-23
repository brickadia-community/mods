--!nonstrict
-- The docs' example builds, each a layout run with checks of its own that it works as
-- docs/README.md says. They need the test cars of world tsm2_cars, and take about twenty
-- minutes in all; server.luau registers them with a timeout of 25 minutes:
--
--   Helpers.test("train_signals_examples")
--   Helpers.test("train_signals_examples", { layouts = { "crossing" }, keep = true })
--
-- With keep, the last run's build stays in the world, to save as an example world.
--
--   loop:      a loop of four blocks and three trains driven by their motors, with no
--              Station: each makes two laps or more.
--   schedule:  a loop of Stations A, B, and C, and two trains on the Array Variable
--              schedule of "Schedules": each visits the Stations in its order and stands 4
--              seconds or more at each, as the Lua API's events show.
--   parking:   the "Parking lots" build: three lanes all named Depot, limit 1, and a Work
--              Station on the loop, for four trains: every lane takes a train, and none
--              ever holds two.
--   crossing:  a loop whose crossing block drops a road gate (a boom on a Bearing (Servo))
--              through an OR and a Select gate: the boom is down whenever a train is in the
--              block, and up again once none holds it.
--   crossover: the "Two trains in one junction" build: trains on two tracks go through a
--              split junction at the same time, and a third crosses between the tracks.
--   dead_end:  the "Stations at the end of a line" build: two trains turn around at every
--              stop, on a single track with a platform at one end and two at the other.

local Trains = require("../../api")
local Build = require("./build")
local Run = require("./run")
local P = require("./p_parking").P

local O = Enum.Orientation

-- Calls fn every period seconds until the returned function is called.
local function every(period: number, fn: () -> ()): () -> ()
	local on = true
	task.spawn(function()
		while on do
			task.wait(period)
			if on then
				pcall(fn)
			end
		end
	end)
	return function()
		on = false
	end
end

-- The test train names of layout L.
local function namesOf(L): { string }
	local out = {}
	for _, t in L.trains do
		table.insert(out, t.name)
	end
	return out
end

-- Loop -------------------------------------------------------------------------------------

local LOOP_NODES = {
	{ "b0", 0, 0, "E" },
	{ "b1", 1600, 0, "E" },
	{ "b2", 3200, 0, "E" },
	{ "b3", 4800, 0, "E" },
	{ "b4", 6400, 0, "E" },
	{ "b5", 8000, 0, "E" },
	{ "r0", 8800, 800, "N" },
	{ "r1", 8800, 3200, "N" },
	{ "t0", 8000, 4000, "W" },
	{ "t1", 6400, 4000, "W" },
	{ "t2", 4800, 4000, "W" },
	{ "t3", 3200, 4000, "W" },
	{ "t4", 1600, 4000, "W" },
	{ "t5", 0, 4000, "W" },
	{ "l0", -800, 3200, "S" },
	{ "l1", -800, 800, "S" },
}
local LOOP_CHAIN = {
	"b0",
	"b1",
	"b2",
	"b3",
	"b4",
	"b5",
	"r0",
	"r1",
	"t0",
	"t1",
	"t2",
	"t3",
	"t4",
	"t5",
	"l0",
	"l1",
	"b0",
}
local LAPS = 2

local loop = {
	origin = { 0, 40000 },
	nodes = LOOP_NODES,
	chains = { LOOP_CHAIN },
	links = {},
	signals = { { "b1", "F" }, { "b4", "F" }, { "t1", "F" }, { "t4", "F" } },
	trains = {
		{ name = "EL1", at = { 500, 0 }, head = "E", cars = { "mm", "f" }, controllers = 1 },
		{ name = "EL2", at = { 5600, 0 }, head = "E", cars = { "mm", "f" }, controllers = 1 },
		{ name = "EL3", at = { 4000, 4000 }, head = "W", cars = { "mm", "f" }, controllers = 1 },
	},
}
for _, t in loop.trains do
	t.label = t.name
	t.speedVar = true
end

-- Laps: each train's first follower going into the block past mount b1.
loop.check = {
	start = function(W, _M, B)
		local S = { laps = {}, last = {}, block = Trains.blockOf(B.m.b1, "Front") }
		for _, name in namesOf(W.layouts.loop) do
			S.laps[name] = 0
		end
		S.stop = every(0.2, function()
			for _, t in Trains.trains() do
				local name = Build.nameOf(W, t)
				local F = t.followers[1]
				if name and F then
					if S.last[name] ~= nil and F.block == S.block and S.last[name] ~= S.block then
						S.laps[name] += 1
					end
					S.last[name] = F.block or false
				end
			end
		end)
		return S
	end,
	done = function(S)
		for _, n in S.laps do
			if n < LAPS then
				return false
			end
		end
		return true
	end,
	finish = function(S)
		S.stop()
		local problems, parts = {}, {}
		for name, n in S.laps do
			table.insert(parts, `{name} {n}`)
			if n < LAPS then
				table.insert(problems, `{name} made {n} laps, not {LAPS}`)
			end
		end
		table.sort(parts)
		return problems, "laps " .. table.concat(parts, ", ")
	end,
}

-- Schedule ---------------------------------------------------------------------------------

local DWELL = 4
local VISITS = 4

local schedule = {
	origin = { 0, 56000 },
	nodes = {
		{ "b0", 0, 0, "E" },
		{ "b1", 1600, 0, "E" },
		{ "A", 4000, 0, "E" },
		{ "b2", 5600, 0, "E" },
		{ "b3", 8000, 0, "E" },
		{ "r0", 8800, 800, "N" },
		{ "r1", 8800, 3200, "N" },
		{ "t0", 8000, 4000, "W" },
		{ "B", 6400, 4000, "W" },
		{ "t1", 4800, 4000, "W" },
		{ "C", 3200, 4000, "W" },
		{ "t2", 1600, 4000, "W" },
		{ "t3", 0, 4000, "W" },
		{ "l0", -800, 3200, "S" },
		{ "l1", -800, 800, "S" },
	},
	chains = {
		{
			"b0",
			"b1",
			"A",
			"b2",
			"b3",
			"r0",
			"r1",
			"t0",
			"B",
			"t1",
			"C",
			"t2",
			"t3",
			"l0",
			"l1",
			"b0",
		},
	},
	links = {},
	-- each Station has its own block: a Rail Signal on its mount and another before it
	signals = {
		{ "b1", "F" },
		{ "A", "F" },
		{ "b3", "F" },
		{ "t0", "F" },
		{ "B", "F" },
		{ "t1", "F" },
		{ "C", "F" },
		{ "t3", "F" },
	},
	stations = {
		{ name = "A", node = "A", limit = 1 },
		{ name = "B", node = "B", limit = 1 },
		{ name = "C", node = "C", limit = 1 },
	},
	trains = {
		{
			name = "ES1",
			at = { 2800, 0 },
			head = "E",
			cars = { "mm", "f" },
			controllers = 1,
			schedule = { "A", "B", "C" },
		},
		{
			name = "ES2",
			at = { 5600, 4000 },
			head = "W",
			cars = { "mm", "f" },
			controllers = 1,
			schedule = { "C", "A", "B" },
		},
	},
}
for _, t in schedule.trains do
	t.label = t.name
	t.speedVar = true
	t.dwell = DWELL
	t.buffer = true
end

-- Each train's arrivals and departures, from the Lua API's events, by its controller's Name.
local function stopEvents(L)
	local S = { arrived = {}, left = {}, schedules = {} }
	for _, t in L.trains do
		S.arrived[t.name] = {}
		S.left[t.name] = {}
		S.schedules[t.name] = t.schedule
	end
	local offA = Trains.onArrived(function(e)
		local list = e.name and S.arrived[e.name]
		if list then
			table.insert(list, e)
		end
	end)
	local offL = Trains.onDeparted(function(e)
		local list = e.name and S.left[e.name]
		if list then
			table.insert(list, e)
		end
	end)
	S.stop = function()
		offA()
		offL()
	end
	return S
end

-- The check of layout key: each train visits its schedule's Stations in order, VISITS times
-- or more, and stands DWELL seconds or more at each.
local function scheduleCheck(key: string)
	return {
		start = function(W)
			return stopEvents(W.layouts[key])
		end,
		done = function(S)
			for _, list in S.arrived do
				if #list < VISITS then
					return false
				end
			end
			return true
		end,
		finish = function(S)
			S.stop()
			local problems, parts = {}, {}
			for name, arrived in S.arrived do
				local order = S.schedules[name]
				table.insert(parts, `{name} {#arrived}`)
				if #arrived < VISITS then
					table.insert(problems, `{name} stopped {#arrived} times, not {VISITS}`)
				end
				-- each stop is the one after the last in its schedule
				for i = 2, #arrived do
					local was = table.find(order, arrived[i - 1].station)
					local now = table.find(order, arrived[i].station)
					if not (was and now and now == was % #order + 1) then
						table.insert(
							problems,
							`{name} went from {arrived[i - 1].station} to {arrived[i].station}`
						)
					end
				end
				-- and it stood there DWELL seconds or more before it left
				for _, a in arrived do
					for _, l in S.left[name] do
						if l.time >= a.time then
							if l.station ~= a.station or l.time - a.time < DWELL - 0.05 then
								table.insert(
									problems,
									string.format(
										"%s stood %.1f s at %s",
										name,
										l.time - a.time,
										tostring(a.station)
									)
								)
							end
							break
						end
					end
				end
			end
			table.sort(parts)
			return problems, "stops " .. table.concat(parts, ", ")
		end,
	}
end

schedule.check = scheduleCheck("schedule")

-- Dead ends ---------------------------------------------------------------------------------

local deadEnd = table.clone(require("./dead_end"))
local deadEndStops = scheduleCheck("dead_end")
-- the longest a train may show Blocked with nothing in Waiting For
local SILENT_SECONDS = 1

deadEnd.check = {
	start = function(W)
		local S = deadEndStops.start(W)
		S.silent, S.reasons = {}, {}
		local since = {}
		S.stopWaits = every(0.1, function()
			for _, t in deadEnd.trains do
				local ctl = W.cars[t.name].controllers[1]
				local now, waiting = os.clock(), ctl.WaitingFor
				if waiting ~= "" then
					S.reasons[waiting] = true
				end
				if ctl.Blocked and waiting == "" and ctl.Error == "" then
					since[t.name] = since[t.name] or now
					if now - since[t.name] > SILENT_SECONDS then
						S.silent[t.name] = true
					end
				else
					since[t.name] = nil
				end
			end
		end)
		return S
	end,
	done = deadEndStops.done,
	finish = function(S)
		S.stopWaits()
		local problems, stops = deadEndStops.finish(S)
		for name in S.silent do
			table.insert(problems, `{name} was Blocked with nothing in Waiting For`)
		end
		local reasons = {}
		for reason in S.reasons do
			table.insert(reasons, reason)
		end
		table.sort(reasons)
		-- both trains want the one platform at West, so one of them waits for it
		if not (S.reasons["room at West"] or S.reasons.DE1 or S.reasons.DE2) then
			table.insert(problems, "no train waited for the other")
		end
		return problems, `{stops}; waited for {table.concat(reasons, ", ")}`
	end,
}

-- Parking lot ------------------------------------------------------------------------------

local parking = table.clone(P)
parking.origin = { 48000, 40000 }
parking.stations = {
	{ name = "Depot", node = "LA1", limit = 1 },
	{ name = "Depot", node = "LB1", limit = 1 },
	{ name = "Depot", node = "LC1", limit = 1 },
	{ name = "Work", node = "WK", limit = -1 },
}
parking.trains = {}
for i, t in P.trains do
	if i <= 4 then
		local s = table.clone(t)
		s.name = "EP" .. i
		s.label = s.name
		s.speedVar = true
		s.controllers = 1
		s.buffer = true
		s.schedule = if t.schedule[1] == "D" then { "Depot", "Work" } else { "Work", "Depot" }
		table.insert(parking.trains, s)
	end
end

parking.check = {
	start = function(W, _M, B)
		local S = stopEvents(W.layouts.parking)
		S.lanes = { [B.m.LA1] = "A", [B.m.LB1] = "B", [B.m.LC1] = "C" }
		return S
	end,
	done = function(S)
		local used = {}
		for _, list in S.arrived do
			if #list < 2 then
				return false
			end
			for _, e in list do
				if S.lanes[e.mount] then
					used[S.lanes[e.mount]] = true
				end
			end
		end
		return used.A and used.B and used.C or false
	end,
	finish = function(S)
		S.stop()
		local problems, byLane = {}, { A = 0, B = 0, C = 0 }
		for _, list in S.arrived do
			for _, e in list do
				local lane = S.lanes[e.mount]
				if lane then
					byLane[lane] += 1
				end
			end
		end
		for _, lane in { "A", "B", "C" } do
			if byLane[lane] == 0 then
				table.insert(problems, `no train parked in lane {lane}`)
			end
		end
		return problems, `parked: lane A {byLane.A}, B {byLane.B}, C {byLane.C}`
	end,
}

-- Level crossing ---------------------------------------------------------------------------

-- the boom: a plate this long (half size, in units) on a car, on a Bearing (Servo) on the
-- global grid with its axis along the road; the servo's angle when the boom is down
local BOOM_HALF = 150
local BOOM_DOWN = 90
local CROSS_X = 4000
local BOOM_SIDE = 400
local DROPS = 3

local crossing = {
	origin = { 24000, 40000 },
	nodes = LOOP_NODES,
	chains = { LOOP_CHAIN },
	links = {},
	-- b2 to b3 is the crossing block; the road crosses it at CROSS_X
	signals = { { "b2", "F" }, { "b3", "F" }, { "t1", "F" }, { "t4", "F" } },
	trains = {
		{ name = "EX1", at = { 500, 0 }, head = "E", cars = { "mm", "f" }, controllers = 1 },
		{ name = "EX2", at = { 6400, 0 }, head = "E", cars = { "mm", "f" }, controllers = 1 },
		{ name = "EX3", at = { 4000, 4000 }, head = "W", cars = { "mm", "f" }, controllers = 1 },
	},
	-- the boom on each side of the track takes a test car
	extraCars = 2,
}
for _, t in crossing.trains do
	t.label = t.name
	t.speedVar = true
end

-- The gate wired into mount c's Forward Branch: its signal.
local function signalAt(c)
	for _, w in c.inputWires do
		if string.lower(w.input.name) == "forwardbranch" and w.source then
			return w.source
		end
	end
	return nil
end

-- A boom on the side of the road at (x, y): a Bearing (Servo) and a car holding a long
-- plate, up at angle 0. At BOOM_DOWN it lies toward -x, or toward +x when reversed. Gives
-- the servo, the car, and whether it was all placed and joined.
local function placeBoom(W, x: number, y: number, reversed: boolean)
	local g = Build.takeCar(W)
	local b = Builder()
	b.grid = g
	b.asset = Build.asset("PB_DefaultBrick")
	b.size = Vector3i(BOOM_HALF, 5, 4)
	b.color = ByteColor(235, 235, 235, 255)
	local arm = b:Place(Vector3i(BOOM_HALF + 10, 0, 2), O.Z_Positive_0)
	local servoBrick =
		Build.place(W, Build.asset("B_Joint_Servo"), Vector3i(x, y, 60), O.Y_Positive_0)
	if not (arm and servoBrick) then
		return nil, g, false
	end
	g.transform = Transform(Vector3(x, y, 60), Quat.FromAxisAngle(Vector3(0, 0, 1), 0))
	local joined = servoBrick:ConnectJoint(g, Transform(Vector3(0, 0, 20)))
	table.insert(W.joints, servoBrick)
	g.frozen = false
	local servo = servoBrick.components[1]
	servo.reversed = reversed
	servo.enabled = true
	servo.power = 1000000
	servo.targetAngle = 0
	return servo, g, joined == true
end

crossing.extra = function(W, B)
	local failed = {}
	local ox, oy = B.ox, B.oy
	-- the road: a gray strip under the track, across it
	local road = Builder()
	road.asset = Build.asset("PB_DefaultBrick")
	road.size = Vector3i(150, 1600, 2)
	road.color = ByteColor(70, 70, 75, 255)
	local br = road:Place(Vector3i(ox + CROSS_X, oy, 2), O.Z_Positive_0)
	if br then
		table.insert(W.bricks, br)
	else
		table.insert(failed, "road")
	end
	-- the booms, one each side of the track, dropping across the road
	local south, southCar, okS = placeBoom(W, ox + CROSS_X + BOOM_HALF + 20, oy - BOOM_SIDE, false)
	local north, northCar, okN = placeBoom(W, ox + CROSS_X - BOOM_HALF - 20, oy + BOOM_SIDE, true)
	if not okS then
		table.insert(failed, "south boom")
	end
	if not okN then
		table.insert(failed, "north boom")
	end
	B.booms = { southCar, northCar }
	-- the signal's Occupied or Reserved, through an OR gate, picks Select's Input B
	local sig = signalAt(B.m.b2)
	local x, y, z = ox + CROSS_X, oy - 1200, 700
	local orGate = Build.placeLoose(W, "B_1x1_Gate_Expr_LogicalOR", x, y, z)
	local select = Build.placeLoose(W, "B_1x1_Gate_Expr_Select", x + 40, y, z)
	local ok = sig ~= nil and orGate ~= nil and select ~= nil and south ~= nil and north ~= nil
	if ok then
		select.inputA = 0
		select.inputB = BOOM_DOWN
		ok = Build.wire(sig, "Occupied", orGate, "InputA")
			and Build.wire(sig, "Reserved", orGate, "InputB")
			and Build.wire(orGate, "Output", select, "SelectB")
			and Build.wire(select, "Output", south, "TargetAngle")
			and Build.wire(select, "Output", north, "TargetAngle")
	end
	if not ok then
		table.insert(failed, "road gate logic")
	end
	B.crossSignal = sig
	return failed
end

-- How far the boom on car g points up: 1 up, 0 level.
local function rise(g): number
	return math.abs(g.transform.rotation:Forward().z)
end

crossing.check = {
	start = function(_W, _M, B)
		local S = {
			block = Trains.blockOf(B.m.b2, "Front"),
			booms = B.booms,
			down = false,
			drops = 0,
			lifts = 0,
			notDown = 0,
			notUp = 0,
			samples = 0,
			inBlock = 0,
			freeSince = nil,
			bad = nil,
		}
		local wasBad, wasStuck = false, false
		S.stop = every(0.1, function()
			S.samples += 1
			local now = os.clock()
			local inside = false
			for _, t in Trains.trains() do
				for _, F in t.followers do
					if F.block == S.block then
						inside = true
					end
				end
			end
			local low, high = true, true
			for _, g in S.booms do
				local r = rise(g)
				low = low and r < 0.3
				high = high and r > 0.85
			end
			if low and not S.down then
				S.drops += 1
			elseif high and S.down then
				S.lifts += 1
			end
			if low then
				S.down = true
			elseif high then
				S.down = false
			end
			-- a train in the block with a boom not down: once per episode
			if inside then
				S.inBlock += 1
			end
			local bad = inside and not low
			if bad and not wasBad then
				S.notDown += 1
				S.bad = S.bad or string.format("t=%.1f", now)
			end
			wasBad = bad
			-- no train holding the block for 2 s, with a boom not up
			if Trains.holderOf(S.block) == nil then
				S.freeSince = S.freeSince or now
			else
				S.freeSince = nil
			end
			local stuck = S.freeSince ~= nil and now - S.freeSince > 2 and not high
			if stuck and not wasStuck then
				S.notUp += 1
			end
			wasStuck = stuck
		end)
		return S
	end,
	done = function(S)
		return S.drops >= DROPS and S.lifts >= DROPS
	end,
	finish = function(S)
		S.stop()
		local problems = {}
		if S.notDown > 0 then
			table.insert(
				problems,
				`a train was in the crossing with the gate up {S.notDown} times (first {S.bad})`
			)
		end
		if S.notUp > 0 then
			table.insert(problems, `the gate stayed down with the crossing free {S.notUp} times`)
		end
		if S.drops < DROPS or S.lifts < DROPS then
			table.insert(problems, `the gate dropped {S.drops} and lifted {S.lifts} times`)
		end
		if S.inBlock == 0 then
			table.insert(problems, "no train went over the crossing")
		end
		return problems,
			`gate drops {S.drops}, lifts {S.lifts}, samples in the crossing {S.inBlock}`
	end,
}

local LAYOUTS = {
	loop = loop,
	schedule = schedule,
	parking = parking,
	crossing = crossing,
	crossover = require("./crossover"),
	dead_end = deadEnd,
}

local RUNS = {
	{ name = "loop", keys = { "loop" }, seconds = 150 },
	{ name = "schedule", keys = { "schedule" }, seconds = 240, stops = true },
	{ name = "parking", keys = { "parking" }, seconds = 200, stops = true, trainStops = false },
	{ name = "crossing", keys = { "crossing" }, seconds = 180 },
	{ name = "crossover", keys = { "crossover" }, seconds = 180, crossings = 6 },
	{ name = "dead_end", keys = { "dead_end" }, seconds = 300, stops = true },
}

return Run.suite(LAYOUTS, RUNS, "train_signals_examples")
