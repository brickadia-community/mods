--!nonstrict
-- Finds what is wired to the Walker gates, and makes robots of it.

local Joints = require("./joints")
local Report = require("./report")
local Shape = require("./shape")
local Walker = require("./walker")

local Gates = {}

local WALKER = assert(Content.Component.Get("lib_ik:walker"))
local LEG = assert(Content.Component.Get("lib_ik:leg"))

-- how often a gate looks again at what is wired to it, and while it waits for joints to be at rest,
-- in seconds
local LOOK, WAIT = 0.5, 0.1
-- how long a gate that was loaded or placed may look for joints that are bent, in seconds
local FRESH = 2

export type Entry = {
	gate: any,
	robot: any?,
	lookAt: number,
	-- whether the robot has to be made again
	again: boolean?,
	-- since when it is there, until it kept its joints the way they were, and on which legs it did
	since: number?,
	kept: { [any]: boolean },
	-- whether its robot goes on where it stood
	stands: boolean?,
	-- which way of the body was the front
	yaw: number?,
	-- whether Fix Leg Collision was on a tick ago, and when it last ran
	fixed: boolean?,
	fixedAt: number?,
	-- when its robot stopped because of an error
	failedAt: number?,
}

-- the most robots that gates run at once
local MOST = 24
-- how long Fix Leg Collision waits before it runs again, in seconds
local AGAIN = 1

-- every Walker gate in the world
local entries: { [any]: Entry } = {}

-- The Leg gates that a Walker gate is wired to.
local function legsOf(gate: any): { any }
	local legs = {}
	for _, wire in gate.outputWires do
		local to = wire.target
		if to and to.type == LEG then
			table.insert(legs, to)
		end
	end
	return legs
end

-- The chair whose keys are wired to a Walker gate, straight or by way of another gate.
local function chairOf(gate: any): any?
	for _, wire in gate.inputWires do
		local from = wire.source
		if from and from.type == Component.Seat then
			return from
		end
		for _, before in if from then from.inputWires else {} do
			if before.source and before.source.type == Component.Seat then
				return before.source
			end
		end
	end
	return nil
end

-- Which way of the body is the front, in degrees: where whoever drives looks, or without a chair
-- on it, straight ahead when the inputs of the gate are on the left and its outputs on the right.
local function frontOf(gate: any, chair: any?): number
	if chair and chair.brick.grid == gate.brick.grid then
		return (Joints.sideways(chair.brick) + 90) % 360
	end
	return Joints.sideways(gate.brick)
end

local ZERO = Rotator(0, 0, 0)

-- The hip and the knee of a Leg gate, and what they hold, or what is missing. The knee is on what
-- the hip holds.
local function joined(gate: any, body: any): (any?, any?, string?)
	local hips, knees = Joints.of(gate, LEG.Hip), Joints.of(gate, LEG.Knee)
	if #hips == 0 or #knees == 0 then
		return nil, nil, "Wire Hip and Knee into\nthe two Ball Joints of the leg."
	end
	local loose, swapped, elsewhere = false, false, false
	for _, hip in hips do
		for _, knee in knees do
			local thigh, shin = hip.brick.jointTarget, knee.brick.jointTarget
			if not (thigh and shin) then
				loose = true
			elseif knee.brick.grid == thigh then
				if hip.brick.grid == body then
					return hip, knee
				end
				elsewhere = true
			elseif hip.brick.grid == shin then
				swapped = true
			end
		end
	end
	if loose then
		return nil, nil, "Attach both halves of the leg\nto their joints."
	elseif swapped then
		return nil, nil, "Swap the wires of Hip and Knee."
	elseif elsewhere then
		return nil, nil, "Put the hip joint on the same\nphysics object as the IK Controller."
	end
	return nil, nil, "Put the knee joint on the half\nthat the hip joint holds."
end

-- The joints of a leg, for measuring how its parts sit on them when those aren't turned.
local function held(hip: any, knee: any): { Joints.Held }
	return {
		{ joint = hip, grid = hip.brick.jointTarget, rest = "HipRest", known = "Measured" },
		{ joint = knee, grid = knee.brick.jointTarget, rest = "KneeRest", known = "Measured" },
	}
end

-- Tells the joints of a leg how to turn.
local function tell(gate: any, hip: Rotator, knee: Rotator)
	Report.set(gate, "Hip", hip)
	Report.set(gate, "Knee", knee)
end

-- Keeps the legs of a gate that was loaded or placed the way they are, so that they don't fold
-- until it has its robot.
local function keep(entry: Entry, now: number)
	local gate, kept = entry.gate, entry.kept
	local missing = false
	for _, g in legsOf(gate) do
		if kept[g] then
			continue
		end
		local hip, knee = joined(g, gate.brick.grid)
		if not (hip and knee) then
			missing = true
			continue
		end
		if next(kept) == nil then
			entry.lookAt = now + WAIT
		end
		kept[g] = true
		if g.Measured then
			entry.stands = true
			local turns = Joints.keep(g, held(hip, knee), now)
			tell(g, turns[1], turns[2])
		else
			Joints.watch(g, held(hip, knee), now)
		end
	end
	if next(kept) and not missing or now - entry.since > FRESH then
		entry.since, entry.kept = nil, {}
	end
end

-- Lets go of legs that were kept, but don't get a robot.
local function unkeep(entry: Entry)
	if not entry.stands then
		return
	end
	entry.stands = false
	for _, g in legsOf(entry.gate) do
		tell(g, ZERO, ZERO)
	end
end

-- All that is to know about the leg of a Leg gate that is measured. front turns the ways of the
-- body to those of the robot.
local function leg(gate: any, hip: any, knee: any, front: Quat): Walker.Leg
	local thigh, shin = hip.brick.jointTarget :: Grid, knee.brick.jointTarget :: Grid
	local body = hip.brick.grid :: Grid
	local hipAt = hip.brick.jointTransform
	local kneeAt = knee.brick.jointTransform
	local upper = Joints.between(thigh, hipAt.position, kneeAt.position)
	local lower = Joints.last(shin, kneeAt.position)
	return {
		hip = hip,
		knee = knee,
		thigh = thigh,
		shin = shin,
		gate = gate,
		soft = Joints.soft(hip) or Joints.soft(knee),
		at = body:ToLocal(hipAt.position),
		long = { upper.long, lower.long },
		hipIn = hipAt.rotation:Inverse() * body.transform.rotation * front,
		hipOut = (gate.HipRest:Quat() * upper.along):Inverse(),
		kneeIn = (thigh.transform.rotation:Inverse() * kneeAt.rotation):Inverse() * upper.along,
		kneeOut = (gate.KneeRest:Quat() * lower.along):Inverse(),
		thighAt = upper.at,
		shinAt = lower.at,
		thighMid = upper.mid,
		shinMid = lower.mid,
		tip = Joints.tip(lower),
	}
end

-- What an IK Controller walks, and its measures. ready is its legs.
local function read(gate: any, ready: { any }, yaw: number, chair: any?): (Walker.Parts?, any)
	local spinner: any = nil
	for _, c in gate.brick.components do
		if c.type == Gate.EntitySetAngularVelocity then
			spinner = c
		end
	end
	if not spinner then
		return nil, "This gate is from an older version.\nPlace a new one."
	end
	local front = Quat.FromAxisAngle(Vector3(0, 0, 1), math.rad(yaw))
	local legs, hips = {}, {}
	local thigh, shin = 0, 0
	-- the middle between the hips is the middle of the robot
	local mid = Vector3(0, 0, -8)
	for _, one in ready do
		local parts = leg(one.gate, one.hip, one.knee, front)
		table.insert(legs, parts)
		thigh += parts.long[1] / #ready
		shin += parts.long[2] / #ready
		mid += parts.at / #ready
	end
	for i, parts in legs do
		hips[i] = front:Unrotate(parts.at - mid)
	end
	return {
		carrier = gate.brick.grid,
		body = gate.brick.grid,
		legs = legs,
		gate = gate,
		spinner = spinner,
		middle = mid,
		front = front,
		seat = chair,
	},
		Shape.measure(thigh, shin, hips)
end

local PHYSICS = Enum.BrickCollision.Physics

-- Whether a brick is the hidden one that a grid keeps for physics.
local function isCore(brick: Brick): boolean
	return not brick.visible and brick.collision == PHYSICS and #brick.components == 0
end

-- Turns physics collision off for a half of a leg. A grid without any brick that physics can touch
-- collides with all that is around its bricks instead, so one keeps it: a small hidden brick just
-- past the end at start. far is its middle.
local function clear(grid: Grid, start: Vector3, far: Vector3)
	local bricks = grid:Bricks()
	local kept = nil
	for _, brick in bricks do
		kept = kept or (if isCore(brick) then brick else nil)
	end
	if not kept and bricks[1] then
		local way, bounds = far - start, grid.localBounds
		local x, y, z = math.round(start.x), math.round(start.y), math.round(start.z)
		local function past(along: number, low: number, high: number): number
			return if along > 0 then math.floor(low) - 1 else math.ceil(high) + 1
		end
		local ax, ay, az = math.abs(way.x), math.abs(way.y), math.abs(way.z)
		if ax >= ay and ax >= az then
			x = past(way.x, bounds.min.x, bounds.max.x)
		elseif ay >= az then
			y = past(way.y, bounds.min.y, bounds.max.y)
		else
			z = past(way.z, bounds.min.z, bounds.max.z)
		end
		local core = Builder()
		core.asset = Content.BrickAsset.Get("PB_DefaultMicroBrick")
		core.size, core.grid = Vector3i(1, 1, 1), grid
		core.visible, core.collision = false, PHYSICS
		core.indestructible, core.ownerId = true, bricks[1].ownerId
		kept = core:Place(Vector3i(x, y, z), Enum.Orientation.Z_Positive_0)
	end
	if not kept then
		return
	end
	kept.collision += PHYSICS
	for _, brick in bricks do
		if brick ~= kept and brick.collision:Has(PHYSICS) then
			brick.collision -= PHYSICS
		end
	end
end

-- Keeps a leg from bumping into the ground.
local function clearLeg(gate: any, hip: any, knee: any)
	local thigh, shin = hip.brick.jointTarget, knee.brick.jointTarget
	clear(thigh, thigh:ToLocal(hip.brick.jointTransform.position), Joints.middle(thigh))
	local start = shin:ToLocal(knee.brick.jointTransform.position)
	clear(shin, start, Joints.middle(shin))
	gate.Cleared = false
end

-- Lets a leg that nothing moves any more lie on the ground: when all that can be seen of it goes
-- through things, that ends. Its gate remembers it, for when it walks again.
local function solidify(parts: Walker.Leg)
	local list = {}
	for _, grid in { parts.thigh, parts.shin } do
		for _, brick in if grid.alive then grid:Bricks() else {} do
			if brick.visible then
				if brick.collision:Has(PHYSICS) then
					return
				end
				table.insert(list, brick)
			end
		end
	end
	for _, brick in list do
		brick.collision += PHYSICS
	end
	parts.gate.Cleared = #list > 0
end

-- Keeps the legs of a gate's robot from bumping into the ground.
local function fix(entry: Entry)
	for _, g in legsOf(entry.gate) do
		local hip, knee = joined(g, entry.gate.brick.grid)
		if hip and knee then
			clearLeg(g, hip, knee)
		end
	end
	-- the legs weigh and measure a little different now
	entry.again = true
	entry.lookAt = 0
end

-- Lets go of a leg: its joints go back to how they were attached, and nothing else moves it.
local function release(parts: Walker.Leg)
	Joints.relax({ parts.hip, parts.knee })
	if parts.gate.alive then
		for output, value in { Hip = ZERO, Knee = ZERO, Standing = false } :: { [string]: any } do
			Report.set(parts.gate, output, value)
		end
	end
	for _, grid in { parts.thigh, parts.shin } do
		if grid.alive then
			grid.angularDamping = 0
		end
	end
	if parts.gate.alive then
		solidify(parts)
	end
end

-- Takes legs that came off their joints away from the robot, right when that happens.
local function shed(robot: any, now: number)
	for i, parts in robot.legs do
		if robot.feet[i].gone then
			continue
		end
		local hip = Joints.holds(parts.hip, parts.thigh)
		local knee = Joints.holds(parts.knee, parts.shin)
		if hip and knee then
			continue
		end
		robot:lose(i)
		parts.off = true
		release(parts)
		if not hip then
			Joints.forget(parts.gate, now, "HipRest")
		end
		if not knee then
			Joints.forget(parts.gate, now, "KneeRest")
		end
	end
end

-- Lets go of a robot, but not of the legs that go on in the next one.
local function drop(entry: Entry, legs: { Walker.Leg }?)
	local robot = entry.robot
	if not robot then
		return
	end
	robot.dropped = true
	entry.robot = nil
	local stays = {}
	for _, parts in legs or {} do
		stays[parts.gate] = true
	end
	for i, parts in robot.legs do
		if not stays[parts.gate] and not robot.feet[i].gone then
			release(parts)
		end
	end
end

-- Whether a robot walks on exactly these legs, apart from those that it lost.
local function same(robot: any, ready: { any }): boolean
	local has, left = {}, 0
	for i, parts in robot.legs do
		if not robot.feet[i].gone then
			has[parts.gate] = parts
			left += 1
		end
	end
	for _, one in ready do
		local parts = has[one.gate]
		if not parts or parts.hip ~= one.hip or parts.knee ~= one.knee then
			return false
		end
		left -= 1
	end
	return left == 0
end

-- Why a gate can't have a robot on this body next to the ones there are, or nil.
local function taken(entry: Entry, body: any): string?
	local count = 0
	for _, other in entries do
		local robot = other.robot
		if other ~= entry and robot and not robot.dropped and robot:alive() then
			if robot.body == body then
				return "Another IK Controller already controls this physics object."
			end
			count += 1
		end
	end
	return if count >= MOST then `There are {MOST} walkers already, the most at once.` else nil
end

-- how long after an error a gate makes a new robot, in seconds
local AFTER_ERROR = 10

-- Finds out what a gate has to walk on, and makes its robot, or a new one when that changed. add
-- gets a new one.
local function look(entry: Entry, now: number, add: (any, any) -> ())
	local gate = entry.gate
	local body = gate.brick.grid
	Report.label(gate)
	-- a wire has to carry something
	Report.set(gate, "Legs", gate)
	if body == Game.globalGrid then
		drop(entry)
		Report.say(gate, "Put this gate on a physics object.")
		return
	end
	local robot = entry.robot
	if robot and robot.failed then
		entry.failedAt = now
		drop(entry)
		robot = nil
	end
	if entry.failedAt then
		if gate.Enabled and now - entry.failedAt < AFTER_ERROR then
			Report.say(
				gate,
				"The walker ran into a problem and stopped.\nIt starts again in a moment."
			)
			return
		end
		entry.failedAt = nil
	end
	local walks = robot ~= nil and robot:alive() and not robot.dropped
	-- legs that a script took away stay away
	local lost = {}
	for i, parts in if robot then robot.legs else {} do
		if robot.feet[i].gone and not parts.off then
			lost[parts.gate] = true
		end
	end
	local ready, waits = {}, false
	local legs = legsOf(gate)
	for _, g in legs do
		if lost[g] then
			continue
		end
		local hip, knee, wrong = joined(g, body)
		Report.say(g, wrong or "")
		if not (hip and knee) then
			Joints.forget(g, now)
		elseif Joints.measure(g, held(hip, knee), now) then
			table.insert(ready, { gate = g, hip = hip, knee = knee })
		else
			waits = true
		end
	end
	if not waits then
		for _, g in legs do
			Joints.free(g)
		end
	end
	local chair = chairOf(gate)
	local yaw = frontOf(gate, chair)
	if not gate.Enabled then
		drop(entry)
	elseif
		walks
		and #ready >= 2
		and not entry.again
		and entry.yaw == yaw
		and same(robot, ready)
	then
		Report.say(gate, "")
		return
	end
	local wrong = ""
	if #legs < 2 then
		wrong = "Wire Legs into two or more IK Leg gates."
	elseif #ready < 2 and not waits then
		wrong = "Two or more legs have to be ready.\nThe IK Leg gates say what they need."
	elseif gate.Enabled then
		wrong = taken(entry, body) or ""
	end
	if waits then
		entry.lookAt = now + WAIT
	end
	if wrong ~= "" or not gate.Enabled or waits then
		if not (waits and walks) then
			drop(entry)
		end
		if not waits then
			unkeep(entry)
		end
		Report.say(gate, wrong)
		return
	end
	for _, one in ready do
		if one.gate.Cleared then
			clearLeg(one.gate, one.hip, one.knee)
		end
	end
	local parts, kind = read(gate, ready, yaw, chair)
	drop(entry, if parts then parts.legs else nil)
	Report.say(gate, if parts then "" else kind)
	if not parts then
		return
	end
	entry.again, entry.yaw = false, yaw
	local t = parts.body.transform
	local ahead = (t.rotation * parts.front):Forward()
	local home = t.position + t.rotation:Rotate(parts.middle)
	local new = Walker.build(parts, kind, home, math.deg(math.atan2(ahead.y, ahead.x)))
	-- one that was loaded goes on, and any other one hangs until it finds the ground
	if not (entry.stands and new:stand()) then
		new:slump(0)
		-- one that was placed on a wall holds on to it
		new.handled = true
	end
	entry.stands = false
	entry.robot = new
	add(new, parts.body)
end

local function tickGate(entry: Entry, now: number, add: (any, any) -> ())
	local gate = entry.gate
	if entry.robot then
		shed(entry.robot, now)
	end
	-- a wire may keep it on
	local wanted = gate.FixCollision == true
	if not wanted then
		entry.fixed = false
	elseif not entry.fixed and now - (entry.fixedAt or -math.huge) >= AGAIN then
		entry.fixed, entry.fixedAt = true, now
		gate.FixCollision = false
		fix(entry)
	end
	if entry.since then
		keep(entry, now)
	end
	if entry.stands then
		-- nothing holds the body up yet
		gate.brick.grid.velocity = Vector3(0, 0, 0)
		for _, g in legsOf(gate) do
			Joints.halt(g)
		end
	end
	if now >= entry.lookAt then
		entry.lookAt = now + LOOK
		look(entry, now, add)
	end
end

function Gates.tick(now: number, add: (any, any) -> ())
	for gate, entry in entries do
		if not gate.alive then
			drop(entry)
			entries[gate] = nil
			continue
		end
		local ok, e = pcall(tickGate, entry, now, add)
		if not ok then
			Report.complain("an IK Controller failed", e)
			entry.failedAt = now
			pcall(drop, entry)
		end
	end
end

function Gates.start()
	-- the robots from before the scripts were loaded again are on no list any more
	for _, entry in entries do
		drop(entry)
		entry.lookAt = 0
	end
	WALKER.Attached:Observe(function(ev)
		-- a gate that goes in the tick it was placed comes with no component
		local gate = ev.component
		if gate and not entries[gate] then
			-- its wires come a little later
			local now = os.clock()
			entries[gate] = { gate = gate, lookAt = now + 0.1, since = now, kept = {} }
		end
	end)
end

return Gates
