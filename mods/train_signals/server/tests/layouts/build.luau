--!nonstrict
-- Builds test layouts on the global grid and puts their trains on the rails, from the test
-- cars of world tsm2_cars (frozen dynamic grids with one plate each). Everything it places
-- it takes away again in Build.teardown, and the cars go back where they were, so layouts
-- run one after another in one world.
--
-- A layout is a table of:
--   origin = { x, y }                          where its node coordinates start
--   nodes = { { name, x, y, heading } }        rail mounts, heading E, N, W, or S
--   chains = { { names } }                     rails from each mount's Front to the next's Back
--   links = { { a, side, b, side } }           other rails, sides "F" or "B"
--   signals, chainSignals = { { node, side } } Rail Signals and Chain Signals
--   otherSignals = { { node, side, gate } }    signal gates of another mod, by brick id
--   branches = { { node, side, index } }       junction branch indices to set
--   lanes = { [node] = { names } }             the route hook sends trains to the first free
--                                              lane, its Front block free
--   crossings = { { a1, a2, b1, b2 } }         rail a1 -> a2 crosses or touches b1 -> b2
--   stations = { { name, node, limit, priority } } a Station gate on node's mount
--   trains = { { name, at, head, cars, ... } } cars: a string of follower letters per car
--                                              (m Motor, f Rail Follower, r Rigid, s Servo)
--   trains[i].route = { [node] = name }        at junction node, take the rail to mount name
--   trains[i].speed                            the Motor speed (default 70)
--   trains[i].controllers = true or n          a Train Controller on every car, chained, or
--                                              one on car n
--   trains[i].schedule = { names }, dwell      a wired schedule, standing dwell seconds
--   trains[i].back = name                      with a schedule: the Station its Motors go
--                                              back to, at Speed below 0
--   trains[i].buffer = true                    a Buffer (Ticks) before Station even when
--                                              the game takes the wire without one
--   trains[i].label = name                     the front Train Controller's Name
--   trains[i].speedVar = true                  a Variable on the front car holding the
--                                              Motor speed, wired into each Motor's Speed,
--                                              so a saved world gets the speed back
--   trains[i].engine = true                    Motors at Speed 0 under a vehicle engine

local Trains = require("../../api")

local Build = {}

local O = Enum.Orientation
local HEAD = { E = O.Z_Positive_0, N = O.Z_Positive_90, W = O.Z_Positive_180, S = O.Z_Positive_270 }
local ANGLE = { E = 0, N = math.pi / 2, W = math.pi, S = -math.pi / 2 }
local DIR = { E = { 1, 0 }, N = { 0, 1 }, W = { -1, 0 }, S = { 0, -1 } }
local RM = Component.RailMount
local Z = 100
local SIDE_PORT = { F = "front", B = "back" }
-- how far track runs beside other track before their trains touch, in units (6 studs)
local CLEARANCE = 60
-- how far a follower may stand from the fitted rails, in units
local OFF_RAIL = 100
-- what one slice of building may take, in seconds, before it waits for the next tick
local SLICE = 0.004

local GATES = {
	rail = "train_signals:rail_signal_gate",
	chain = "train_signals:chain_signal_gate",
	station = "train_signals:station_gate",
	controller = "train_signals:train_controller_gate",
}
local FOLLOWER = {
	m = "B_Joint_RailFollower_Motor_Inverted",
	f = "B_Joint_RailFollower_Inverted",
	r = "B_Joint_RailFollower_Rigid_Inverted",
	s = "B_Joint_RailFollower_Servo_Inverted",
}
local SPEED = 70
-- units between neighboring bogies
local GAP = 300
-- how far a ball joint's pivot is above its brick's center: joined without it, the cars
-- strain against each other, and the strain drives a stopped train along at 1.4 studs per
-- second, toward its rear
local PIVOT = 2
-- how far the plate of a car moves up, out of its follower's way
local LIFT = 80

local function num(v): number?
	if type(v) == "number" then
		return v
	end
	local ok, r = pcall(integer.tonumber, v)
	return if ok then r else nil
end

local function asset(name: string)
	return (assert(Content.BrickAsset.Get(name), "no asset " .. name))
end
Build.asset = asset

-- The first port in list whose name contains one of the patterns (plain, any case).
local function portLike(list, patterns)
	for _, pat in patterns do
		for _, p in list do
			if string.find(string.lower(p.name), string.lower(pat), 1, true) then
				return p
			end
		end
	end
	return nil
end
Build.portLike = portLike

-- Wires output out of gate a into input inp of gate b, ports found as portLike does.
local function wire(a, out: string, b, inp: string): boolean
	local o = portLike(a.type.outputs, { out })
	local i = portLike(b.type.inputs, { inp })
	return o ~= nil and i ~= nil and a:Connect(o, b, i :: any) == true
end
Build.wire = wire

-- Every rail of L as { a, as, b, bs } with sides "F" or "B".
local function rails(L)
	local out = {}
	for _, ch in L.chains do
		for i = 1, #ch - 1 do
			table.insert(out, { ch[i], "F", ch[i + 1], "B" })
		end
	end
	for _, e in L.links or {} do
		table.insert(out, { e[1], e[2], e[3], e[4] })
	end
	return out
end
Build.rails = rails

-- The test cars: every grid of the world but the global one that holds only its plate,
-- west to east.
function Build.cars(): { any }
	local out = {}
	for _, g in Game.Grids() do
		if g ~= Game.globalGrid and g.count == 1 then
			table.insert(out, g)
		end
	end
	table.sort(out, function(a, b)
		return a.position.x < b.position.x
	end)
	return out
end

-- A new build: the layouts by key, and the test cars to take trains from.
function Build.new(layouts, cars)
	return {
		layouts = layouts,
		built = {},
		mounts = {}, -- "key.node" -> mount component
		mountName = {}, -- mount component -> "key.node"
		cars = {}, -- train name -> { grids, followers, controllers, layout, route, ... }
		trainGrid = {}, -- a train's first grid -> its name
		bricks = {}, -- every brick placed on the global grid
		free = cars,
		used = {}, -- { grid, plate, transform } of each car taken
		joints = {}, -- joint bricks on the global grid holding a car, let go first
	}
end

-- Waits for the next tick once the slice that began at t0 is used up; gives the new start.
local function pace(t0: number): number
	if os.clock() - t0 > SLICE then
		task.wait()
		return os.clock()
	end
	return t0
end

local function place(W, assetObj, at, orientation)
	local b = Builder()
	b.asset = assetObj
	local br = b:Place(at, orientation)
	if br then
		table.insert(W.bricks, br)
	end
	return br
end
Build.place = place

-- A gate brick near mount c, at one of a few spots above it.
local function placeGate(W, assetObj, c, dx: number, dz: number)
	local p = c.brick.position
	for _, dy in { 0, 60, -60, 120, -120 } do
		local br = place(W, assetObj, Vector3i(p.x + dx, p.y + dy, Z + dz), O.Z_Positive_0)
		if br then
			return br
		end
	end
	return nil
end

-- A logic gate on the global grid near (x, y, z), or nil.
local function placeLoose(W, name: string, x: number, y: number, z: number)
	local a = asset(name)
	for _, dy in { 0, 40, -40, 80, -80 } do
		local br = place(W, a, Vector3i(x, y + dy, z), O.Z_Positive_0)
		if br then
			return br.components[1]
		end
	end
	return nil
end
Build.placeLoose = placeLoose

-- A Cycle gate counting the pulses of output out of gate g, above mount c; nil when it
-- can't be placed or wired.
local function placeCounter(W, g, out: string, c, dz: number)
	local br = placeGate(W, asset("B_1x1_Gate_Exec_Cycle"), c, 0, dz)
	local k = br and br.components[1]
	if not k then
		return nil
	end
	k.count = 1000000
	local o = portLike(g.type.outputs, { out })
	local i = portLike(k.type.inputs, { "exec" })
	if not (o and i and g:Connect(o, k, i :: any)) then
		return nil
	end
	return k
end

-- Builds layout key, waiting for later ticks between slices. Gives B, its record:
-- m (node -> mount), placed counts, signals (node .. side -> signal gate), stations (node ->
-- Station gate), counters (node -> { Arrived, Departed } Cycle gates), and failed (what
-- couldn't be placed or wired).
function Build.layout(W, key: string)
	local L = assert(W.layouts[key], "no layout " .. key)
	local ox, oy = L.origin[1], L.origin[2]
	local B = {
		key = key,
		L = L,
		ox = ox,
		oy = oy,
		m = {},
		rails = rails(L),
		placed = { mounts = 0, rails = 0, signals = 0, stations = 0 },
		stations = {},
		signals = {},
		counters = {},
		failed = {},
	}
	W.built[key] = B
	local function fail(what: string)
		table.insert(B.failed, what)
	end
	local t0 = os.clock()
	local mount = asset("B_RailMount")
	for _, n in L.nodes do
		local br = place(W, mount, Vector3i(ox + n[2], oy + n[3], Z), HEAD[n[4]])
		if br then
			local c = RM:Get(br)
			B.m[n[1]] = c
			W.mounts[key .. "." .. n[1]] = c
			W.mountName[c] = key .. "." .. n[1]
			B.placed.mounts += 1
		else
			fail("mount " .. n[1])
		end
		t0 = pace(t0)
	end
	for _, e in B.rails do
		local a, b = B.m[e[1]], B.m[e[3]]
		local ok = a
			and b
			and a:Connect(
				if e[2] == "F" then RM.front else RM.back,
				b,
				(if e[4] == "F" then RM.front else RM.back) :: any
			)
		if ok then
			B.placed.rails += 1
		else
			fail(`rail {e[1]}.{e[2]} -> {e[3]}.{e[4]}`)
		end
		t0 = pace(t0)
	end
	local spots = {}
	for _, s in L.signals or {} do
		table.insert(spots, { s[1], s[2], "rail" })
	end
	for _, s in L.chainSignals or {} do
		table.insert(spots, { s[1], s[2], "chain" })
	end
	for _, s in L.otherSignals or {} do
		table.insert(spots, s)
	end
	for _, s in spots do
		local c = B.m[s[1]]
		local br = c
			and placeGate(
				W,
				asset(GATES[s[3]] or s[3]),
				c,
				if s[2] == "F" then 60 else -60,
				if s[3] == "chain" then 700 else 600
			)
		local g = br and br.components[1]
		local out = g and portLike(g.type.outputs, { "Mount" })
		if
			out and g:Connect(out, c, if s[2] == "F" then RM.forwardBranch else RM.backwardBranch)
		then
			B.placed.signals += 1
			B.signals[s[1] .. s[2]] = g
		else
			fail(`{s[3]} signal at {s[1]}.{s[2]}`)
		end
		t0 = pace(t0)
	end
	for _, e in L.branches or {} do
		local c = B.m[e[1]]
		if c then
			c[if e[2] == "F" then "forwardBranch" else "backwardBranch"] = e[3]
		end
	end
	for _, st in L.stations or {} do
		local c = B.m[st.node]
		local br = c and placeGate(W, asset(GATES.station), c, 0, 900)
		local g = br and br.components[1]
		local input = g and portLike(g.type.inputs, { "Nearby", "Mount" })
		if input and c:Connect(RM.trainNearby, g, input :: any) then
			g.StationName = st.name
			g.Limit = st.limit or 1
			g.Priority = st.priority or 50
			B.stations[st.node] = g
			B.counters[st.node] = {
				Arrived = placeCounter(W, g, "Arrived", c, 1300),
				Departed = placeCounter(W, g, "Departed", c, 1700),
			}
			B.placed.stations += 1
		else
			fail("station " .. st.name .. " at " .. st.node)
		end
		t0 = pace(t0)
	end
	return B
end

-- Trains ---------------------------------------------------------------------------------

local function placeOn(g, assetObj, spots)
	for _, at in spots do
		local b = Builder()
		b.grid = g
		b.asset = assetObj
		local br = b:Place(at, O.Z_Positive_0)
		if br then
			return br
		end
	end
	return nil
end

local CAR_SPOTS = { Vector3i(0, 0, 110), Vector3i(60, 0, 110), Vector3i(-60, 0, 110) }

-- A schedule wired from the game's logic gates near (x, y), as the docs show it: when the
-- controller's Seconds at Station reaches dwell, a Greater/Equal gate and an Edge Detector
-- (Exec) step a Counter, whose Output is the Index of a Get Array Element gate reading an
-- Array Variable of the station names. A Clock pulses Get Array Element's Exec, and its
-- Value goes into the controller's Station, through a Buffer (Ticks) when the game refuses
-- the wire loop. With back, an Equal gate checks that Station against it, and a Select gate
-- gives each of motors a Speed: below 0 toward back, above 0 to any other. Gives whether
-- every gate was placed and wired.
local function wireSchedule(
	W,
	ctl,
	schedule: { string },
	back: string?,
	speed: number,
	motors,
	dwell: number,
	x: number,
	y: number,
	buffer: boolean
)
	local z = Z + 1500
	local cmp = placeLoose(W, "B_1x1_Gate_Expr_CompareGreaterOrEqual", x, y, z)
	local edge = placeLoose(W, "B_1x1_Gate_Expr_EdgeDetectorExec", x + 40, y, z)
	local cyc = placeLoose(W, "B_1x1_Gate_Exec_Cycle", x + 80, y, z)
	local get = placeLoose(W, "B_1x1_Gate_Exec_ArrayVar_Get", x + 120, y, z)
	local arr = placeLoose(W, "B_1x1_Gate_Variable_Array", x + 160, y, z)
	local clock = placeLoose(W, "B_1x1_Gate_Clock", x + 200, y, z)
	if not (cmp and edge and cyc and get and arr and clock) then
		return false
	end
	cmp.inputB = dwell
	cyc.count = #schedule
	arr.value = table.clone(schedule)
	clock.enabled = true
	clock.intervalSeconds = 1
	local ok = wire(ctl, "SecondsAtStation", cmp, "inputA")
	ok = wire(cmp, "output", edge, "input") and ok
	ok = wire(edge, "onRisingEdge", cyc, "exec") and ok
	ok = wire(cyc, "output", get, "index") and ok
	ok = wire(arr, "arrayVarRef", get, "arrayVarRef") and ok
	ok = wire(clock, "pulse", get, "exec") and ok
	if back then
		local eq = placeLoose(W, "B_1x1_Gate_Expr_CompareEqual", x + 280, y, z)
		local sel = placeLoose(W, "B_1x1_Gate_Expr_Select", x + 320, y, z)
		if not (eq and sel) then
			return false
		end
		eq.inputB = back
		sel.inputA, sel.inputB = speed, -speed
		ok = wire(get, "value", eq, "inputA") and ok
		ok = wire(eq, "output", sel, "selectB") and ok
		for _, f in motors do
			ok = wire(sel, "output", f, "speed") and ok
		end
	end
	if buffer or not wire(get, "value", ctl, "Station") then
		local buf = placeLoose(W, "B_1x1_Gate_BufferTicks", x + 240, y, z)
		ok = buf ~= nil
			and wire(get, "value", buf, "input")
			and wire(buf, "output", ctl, "Station")
			and ok
	end
	return ok
end

-- A vehicle engine on grid g, on manual full drive.
local function placeEngine(g)
	local br = assert(placeOn(g, asset("B_Vehicle_Engine"), CAR_SPOTS), "place engine")
	for _, c in br.components do
		if pcall(function()
			c.enableManualControl = true
		end) then
			c.enabled = true
			c.manualDrive = 1
			return c
		end
	end
	error("the engine has no manual control")
end

-- Takes the next test car: lifts its plate and remembers where it stood.
local function takeCar(W)
	local g = assert(table.remove(W.free, 1), "not enough test cars")
	local plate = g:Bricks()[1]
	local at = plate.position
	table.insert(W.used, { grid = g, plate = plate, at = at, transform = g.transform })
	-- TryMove takes the brick's new position on its grid
	plate:TryMove(Vector3i(at.x, at.y, at.z + LIFT))
	return g
end
Build.takeCar = takeCar

-- Puts layout key's trains on the rails; gives a line per train and what failed.
function Build.trains(W, key: string): (string, { string })
	local L = W.layouts[key]
	local ox, oy = L.origin[1], L.origin[2]
	local out, failed = {}, {}
	for _, t in L.trains do
		local d = DIR[t.head]
		local q = Quat.FromAxisAngle(Vector3(0, 0, 1), ANGLE[t.head])
		local grids, fs, carOf = {}, {}, {}
		local kinds = {}
		for ci, car in t.cars do
			for k in string.gmatch(car, ".") do
				table.insert(kinds, { k, ci })
			end
		end
		-- a follower holds its grid square to the rail, so every follower gets its own grid
		-- (a bogie), and each bogie hangs from a ball joint halfway to the one in front
		for i, kc in kinds do
			local g = takeCar(W)
			table.insert(grids, g)
			carOf[i] = kc[2]
			local br =
				assert(placeOn(g, asset(FOLLOWER[kc[1]]), { Vector3i(0, 0, 20) }), "place follower")
			table.insert(fs, br.components[1])
			local back = (i - 1) * GAP
			g.transform = Transform(
				Vector3(ox + t.at[1] - d[1] * back, oy + t.at[2] - d[2] * back, Z - 16),
				q
			)
		end
		for i = 1, #grids - 1 do
			local jb = assert(
				placeOn(grids[i], asset("B_Joint_Ball"), { Vector3i(-GAP // 2, 0, 60) }),
				"place joint"
			)
			assert(
				jb:ConnectJoint(grids[i + 1], Transform(Vector3(-GAP // 2, 0, -60 - PIVOT))),
				"joint"
			)
		end
		local ctls = {}
		if t.controllers then
			local only = if type(t.controllers) == "number" then t.controllers else nil
			local seen = {}
			for i, g in grids do
				if not seen[carOf[i]] and (only == nil or carOf[i] == only) then
					seen[carOf[i]] = true
					local br = placeOn(g, asset(GATES.controller), CAR_SPOTS)
					if br then
						table.insert(ctls, br.components[1])
					else
						table.insert(failed, "controller of " .. t.name)
					end
				end
			end
			for i = 1, #ctls - 1 do
				local nx = portLike(ctls[i].type.outputs, { "Next" })
				local pv = portLike(ctls[i + 1].type.inputs, { "Previous" })
				if not (nx and pv and ctls[i]:Connect(nx, ctls[i + 1], pv :: any)) then
					table.insert(failed, "controller chain of " .. t.name)
				end
			end
			if ctls[1] and t.schedule then
				local x, y = ox + t.at[1], oy + t.at[2] + 3000 + #out * 200
				local motors = {}
				for _, f in fs do
					if string.find(f.type.name, "Motor", 1, true) then
						table.insert(motors, f)
					end
				end
				if
					not wireSchedule(
						W,
						ctls[1],
						t.schedule,
						t.back,
						math.abs(t.speed or SPEED),
						motors,
						t.dwell or 4,
						x,
						y,
						t.buffer == true
					)
				then
					table.insert(failed, "schedule of " .. t.name)
				end
			end
		end
		if ctls[1] and t.label then
			ctls[1].TrainName = t.label
		end
		local speedVar = nil
		if t.speedVar then
			local vb = placeOn(grids[1], asset("B_1x1_Gate_Variable"), CAR_SPOTS)
			speedVar = vb and vb.components[1]
			if speedVar then
				speedVar.value = t.speed or SPEED
			else
				table.insert(failed, "speed variable of " .. t.name)
			end
		end
		local engine = if t.engine then placeEngine(grids[1]) else nil
		for _, f in fs do
			local kind = f.type.name
			if engine and string.find(kind, "Motor", 1, true) then
				local o = portLike(engine.type.outputs, { "control" })
				local i = portLike(f.type.inputs, { "control" })
				if not (o and i and engine:Connect(o, f, i :: any)) then
					table.insert(failed, "engine of " .. t.name)
				end
				f.speed = 0
				f.power = 20
			elseif string.find(kind, "Motor", 1, true) then
				f.speed = t.speed or SPEED
				f.power = 20
				if speedVar and not wire(speedVar, "value", f, "speed") then
					table.insert(failed, "speed wire of " .. t.name)
				end
			elseif string.find(kind, "Rigid", 1, true) then
				f.speed = (t.speed or SPEED) * 0.75
			elseif string.find(kind, "Servo", 1, true) then
				f.enabled = false
			end
			f.attached = true
		end
		for _, g in grids do
			g.frozen = false
		end
		W.trainGrid[grids[1]] = t.name
		W.cars[t.name] = {
			grids = grids,
			followers = fs,
			controllers = ctls,
			layout = key,
			route = t.route,
			cars = #t.cars,
		}
		table.insert(out, `{t.name}: {#t.cars} cars, {#grids} bogies, {#ctls} controllers`)
	end
	Trains.rescan()
	return table.concat(out, "; "), failed
end

-- The name of the test train a train of Trains.trains() is, from its grids.
function Build.nameOf(W, t): string?
	for _, g in t.grids or {} do
		local name = W.trainGrid[g]
		if name then
			return name
		end
	end
	return nil
end

-- Takes away every brick the build placed and puts the test cars back as they were,
-- waiting for later ticks between slices.
function Build.teardown(W)
	local t0 = os.clock()
	for _, j in W.joints do
		pcall(function()
			j:DisconnectJoint()
		end)
	end
	W.joints = {}
	for _, u in W.used do
		local g = u.grid
		g.frozen = true
		for _, b in g:Bricks() do
			if b ~= u.plate then
				b:Delete()
			end
		end
		u.plate:TryMove(u.at)
		g.transform = u.transform
		pcall(function()
			g.velocity = Vector3(0, 0, 0)
		end)
		table.insert(W.free, g)
		t0 = pace(t0)
	end
	W.used = {}
	for _, b in W.bricks do
		-- a brick may be gone already, as a gate deleted with its wires
		pcall(function()
			b:Delete()
		end)
		t0 = pace(t0)
	end
	W.bricks = {}
	Trains.rescan()
	Trains.rebuild()
end

-- Checks -----------------------------------------------------------------------------------

-- The rails at side ("F" or "B") of mount c: { { target, side } }.
local function railsAt(c, side: string)
	local want = SIDE_PORT[side]
	local out = {}
	for _, w in c.outputWires do
		if w.output.name == want and w.target then
			table.insert(out, { w.target, if w.input.name == "front" then "F" else "B" })
		end
	end
	return out
end

-- Rails as a cubic Bezier whose inner points sit 0.4 of the chord out along each mount's
-- axis, sampled into segments, in the layout's own coordinates.
local function railCurve(byName, e, steps: number)
	local A, Bn = byName[e[1]], byName[e[3]]
	local ax, ay, bx, by = A[2], A[3], Bn[2], Bn[3]
	local da, db = DIR[A[4]], DIR[Bn[4]]
	local sa = if e[2] == "F" then 1 else -1
	local sb = if e[4] == "F" then 1 else -1
	local h = 0.4 * math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
	local p1x, p1y = ax + sa * da[1] * h, ay + sa * da[2] * h
	local p2x, p2y = bx + sb * db[1] * h, by + sb * db[2] * h
	local pts = {}
	local len = 0
	for i = 0, steps do
		local t = i / steps
		local u = 1 - t
		local x = u * u * u * ax + 3 * u * u * t * p1x + 3 * u * t * t * p2x + t * t * t * bx
		local y = u * u * u * ay + 3 * u * u * t * p1y + 3 * u * t * t * p2y + t * t * t * by
		local p = pts[#pts]
		if p then
			len += math.sqrt((x - p[1]) ^ 2 + (y - p[2]) ^ 2)
		end
		table.insert(pts, { x, y, len })
	end
	return pts
end

local function byNameOf(L)
	local out = {}
	for _, n in L.nodes do
		out[n[1]] = n
	end
	return out
end

-- The distance between segments pq and rs, and the fractions along each where it is.
local function segGap(p, q, r, s): (number, number, number)
	local function orient(a, b, c)
		return (b[1] - a[1]) * (c[2] - a[2]) - (b[2] - a[2]) * (c[1] - a[1])
	end
	local d1, d2 = orient(r, s, p), orient(r, s, q)
	local d3, d4 = orient(p, q, r), orient(p, q, s)
	if d1 * d2 < 0 and d3 * d4 < 0 then
		local t = d1 / (d1 - d2)
		local u = d3 / (d3 - d4)
		return 0, t, u
	end
	-- the nearest of each end to the other segment
	local function toSeg(a, b, c): (number, number)
		local dx, dy = c[1] - b[1], c[2] - b[2]
		local l2 = dx * dx + dy * dy
		local f = if l2 > 0
			then math.clamp(((a[1] - b[1]) * dx + (a[2] - b[2]) * dy) / l2, 0, 1)
			else 0
		local x, y = b[1] + f * dx, b[2] + f * dy
		return math.sqrt((a[1] - x) ^ 2 + (a[2] - y) ^ 2), f
	end
	local best, bt, bu = math.huge, 0, 0
	local d, f = toSeg(p, r, s)
	if d < best then
		best, bt, bu = d, 0, f
	end
	d, f = toSeg(q, r, s)
	if d < best then
		best, bt, bu = d, 1, f
	end
	d, f = toSeg(r, p, q)
	if d < best then
		best, bt, bu = d, f, 0
	end
	d, f = toSeg(s, p, q)
	if d < best then
		best, bt, bu = d, f, 1
	end
	return best, bt, bu
end

-- Rails of layout key that cross another rail, or come within the clearance of one, with no
-- mount between them: those rails share a block, as flat crossings do. Points the track joins
-- within twice the clearance don't count (one line running on through a short rail), nor do
-- rails that share a mount. Gives { rails, found, declared, undeclared, missing }: the
-- pairs found, those the layout doesn't declare, and declared ones not found.
function Build.crossings(W, key: string)
	local L = W.layouts[key]
	local byName = byNameOf(L)
	local rs = rails(L)
	local curves, boxes = {}, {}
	for i, e in rs do
		local pts = railCurve(byName, e, 24)
		curves[i] = pts
		local box = { math.huge, math.huge, -math.huge, -math.huge }
		for _, p in pts do
			box[1], box[2] = math.min(box[1], p[1]), math.min(box[2], p[2])
			box[3], box[4] = math.max(box[3], p[1]), math.max(box[4], p[2])
		end
		boxes[i] = box
	end
	-- the track length of each rail, for points joined through one mount
	local function joined(e, ce, ti: number, f, cf, tj: number): boolean
		local li, lj = ce[#ce][3], cf[#cf][3]
		for _, x in { { e[1], ti }, { e[3], li - ti } } do
			for _, y in { { f[1], tj }, { f[3], lj - tj } } do
				if x[1] == y[1] and x[2] + y[2] < 2 * CLEARANCE then
					return true
				end
			end
		end
		return false
	end
	local found = {}
	for i = 1, #rs do
		for j = i + 1, #rs do
			local a, b = rs[i], rs[j]
			local shared = a[1] == b[1] or a[1] == b[3] or a[3] == b[1] or a[3] == b[3]
			local bi, bj = boxes[i], boxes[j]
			local apart = bi[1] > bj[3] + CLEARANCE
				or bj[1] > bi[3] + CLEARANCE
				or bi[2] > bj[4] + CLEARANCE
				or bj[2] > bi[4] + CLEARANCE
			if not shared and not apart then
				local pi, pj = curves[i], curves[j]
				local hit = false
				for k = 1, #pi - 1 do
					for l = 1, #pj - 1 do
						local d, t, u = segGap(pi[k], pi[k + 1], pj[l], pj[l + 1])
						if d < CLEARANCE then
							local si = pi[k][3] + (pi[k + 1][3] - pi[k][3]) * t
							local sj = pj[l][3] + (pj[l + 1][3] - pj[l][3]) * u
							if not joined(a, pi, si, b, pj, sj) then
								hit = true
								break
							end
						end
					end
					if hit then
						break
					end
				end
				if hit then
					table.insert(found, a[1] .. ">" .. a[3] .. "|" .. b[1] .. ">" .. b[3])
				end
			end
		end
	end
	local declared = {}
	for _, c in L.crossings or {} do
		declared[c[1] .. ">" .. c[2] .. "|" .. c[3] .. ">" .. c[4]] = c
		declared[c[3] .. ">" .. c[4] .. "|" .. c[1] .. ">" .. c[2]] = c
	end
	local r = {
		rails = #rs,
		found = #found,
		declared = #(L.crossings or {}),
		undeclared = {},
		missing = {},
	}
	local seen = {}
	for _, id in found do
		local c = declared[id]
		if c then
			seen[c] = true
		else
			table.insert(r.undeclared, id)
		end
	end
	for _, c in L.crossings or {} do
		if not seen[c] then
			table.insert(r.missing, c[1] .. ">" .. c[2] .. "|" .. c[3] .. ">" .. c[4])
		end
	end
	return r
end

-- A function giving the distance from (x, y) to layout key's nearest rail, in units.
local function nearRail(L)
	local ox, oy = L.origin[1], L.origin[2]
	local byName = byNameOf(L)
	local CELL = 400
	local cells = {}
	for _, e in rails(L) do
		-- near enough to each other on a long rail too: a follower is held against the points
		for _, p in railCurve(byName, e, 128) do
			local id = math.floor(p[1] / CELL) .. ":" .. math.floor(p[2] / CELL)
			cells[id] = cells[id] or {}
			table.insert(cells[id], p)
		end
	end
	return function(x: number, y: number): number
		x, y = x - ox, y - oy
		local best = math.huge
		local cx, cy = math.floor(x / CELL), math.floor(y / CELL)
		for dx = -1, 1 do
			for dy = -1, 1 do
				for _, p in cells[(cx + dx) .. ":" .. (cy + dy)] or {} do
					best = math.min(best, math.sqrt((p[1] - x) ^ 2 + (p[2] - y) ^ 2))
				end
			end
		end
		return best
	end
end

-- What of layout key isn't in the world as the layout says: missing or moved mounts,
-- missing or extra rails, wrong junction branches, and followers detached or off the
-- rails. An empty list when it all is.
function Build.validate(W, key: string): { string }
	local L = W.layouts[key]
	local B = W.built[key]
	local bad = {}
	local function add(s: string)
		if #bad < 10 then
			table.insert(bad, s)
		end
	end
	for _, n in L.nodes do
		local c = B.m[n[1]]
		if not (c and c.alive ~= false) then
			add("mount " .. n[1] .. " missing")
		else
			local p = c.brick.position
			if p.x ~= B.ox + n[2] or p.y ~= B.oy + n[3] then
				add("mount " .. n[1] .. " moved")
			end
		end
	end
	local want = {}
	for _, e in B.rails do
		local a, b = B.m[e[1]], B.m[e[3]]
		local found = false
		for _, x in if a then railsAt(a, e[2]) else {} do
			if x[1] == b and x[2] == e[4] then
				found = true
			end
		end
		if not found then
			add(`rail {e[1]}.{e[2]} -> {e[3]}.{e[4]} missing`)
		end
		want[e[1] .. e[2]] = (want[e[1] .. e[2]] or 0) + 1
		want[e[3] .. e[4]] = (want[e[3] .. e[4]] or 0) + 1
	end
	local set = {}
	for _, e in L.branches or {} do
		set[e[1] .. e[2]] = e[3]
	end
	for _, n in L.nodes do
		local c = B.m[n[1]]
		for _, side in if c then { "F", "B" } else {} do
			local have = #railsAt(c, side)
			if have > (want[n[1] .. side] or 0) then
				add(`extra rails at {n[1]}.{side}`)
			end
			if have > 1 then
				local v = num(c[if side == "F" then "forwardBranch" else "backwardBranch"])
				local expect = set[n[1] .. side] or 0
				if v ~= expect then
					add(`{n[1]}.{side} branch {v} not {expect}`)
				end
			end
		end
	end
	local near = nearRail(L)
	for name, car in W.cars do
		if car.layout == key then
			for _, f in car.followers do
				if f.attached ~= true then
					add("a follower of " .. name .. " is detached")
				end
				local p = f.brick.grid.position
				local d = near(p.x, p.y)
				-- the rails here are fitted curves, a few studs off the game's on bends
				if d > OFF_RAIL then
					add(string.format("a follower of %s is %.0f units off the rails", name, d))
				end
			end
		end
	end
	return bad
end

return Build
