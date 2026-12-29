--!nonstrict
-- One arm in the world: how its parts sit on their joints, what its gate or a script wants of it,
-- and the turns that its joints get for that.

local Ik = require("./ik")
local Joints = require("./joints")
local Reach = require("./reach")
local Report = require("./report")

local Arm = {}
Arm.__index = Arm

local X, Y, UP = Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1)
local NONE, ZERO = Vector3(0, 0, 0), Rotator(0, 0, 0)

-- how close to its goal a hand is there, in units, unless something else is set
local THRESHOLD = 5

-- how long the joints take to follow, which the turns are ahead by while the base moves, and the
-- fastest that a base moves instead of being put somewhere else, in units a second
local LAG, FAST = 0.05, 3000

-- how far a joint turns, in radians, and the hand gets, in units, before the outputs change
local TURNS, GETS = math.rad(0.01), 0.01

-- What an arm is made of: its joints from the shoulder on, without a wrist if it has no hand, how
-- the parts sit on them when those aren't turned, and what turns the ways of the base to those that
-- a relative goal goes by.
export type Parts = { joints: { any }, rests: { Quat }, front: Quat, gate: any? }

-- A part of the arm: its joint, what that holds, how that sits on it, how long it is, the turn that
-- points along it on its grid, its far end there, and what makes the turn of the joint out of the
-- one of the part.
type Limb = {
	joint: any,
	grid: Grid,
	rest: Quat,
	long: number,
	along: Quat,
	tip: Vector3,
	-- its middle and its start on its grid, the way along it from one to the other, and where the
	-- middle should have been a tick ago
	at: Vector3,
	start: Vector3,
	mid: Vector3,
	was: Vector3?,
	-- what its joint was told
	told: Quat?,
	before: Quat,
	after: Quat,
}

-- the outputs of a gate for its joints, from the shoulder on
local OUTPUTS = { "Shoulder", "Elbow", "Wrist" }

local function finite(v: Vector3): boolean
	return v:Len() < math.huge
end

function Arm.new(parts: Parts)
	local self = setmetatable({
		-- set by a script, instead of what its gate says: where the hand goes, the way out of what
		-- is there, whether both are relative to the shoulder, which way the elbow points, how far
		-- from the goal the hand stops, how close to it counts as there, and how fast it is
		goal = nil :: Vector3?,
		normal = nil :: Vector3?,
		relative = nil :: boolean?,
		elbow = nil :: Vector3?,
		gap = nil :: number?,
		threshold = nil :: number?,
		speed = nil :: number?,
		-- whether the hand is there, and how far from there it is
		reached = false,
		away = 0,
		limbs = {} :: { Limb },
		spawned = nil :: SpawnedPrefab?,
		dropped = false,
		-- the last goal and normal that were numbers, and whether the goal isn't one now
		last = nil :: { at: Vector3, normal: Vector3 }?,
		broken = false,
	}, Arm)
	self:build(parts)
	return self
end

-- Makes it of these parts from now on.
function Arm:build(parts: Parts)
	local before = {}
	for _, limb in self.limbs do
		if not table.find(parts.joints, limb.joint) then
			table.insert(before, limb.joint)
		end
	end
	Joints.relax(before)
	self.gate, self.front = parts.gate, parts.front
	self.base = parts.joints[1].brick.grid
	self.limbs = {}
	for i, joint in parts.joints do
		self.limbs[i] = { joint = joint, grid = joint.brick.jointTarget, rest = parts.rests[i] }
	end
	-- how it moves, or nil while it has no goal
	self.reach = nil
	-- where the shoulder was and how the base was turned a tick ago, and where the joints were told
	-- that they would be
	self.was, self.soon = nil, nil
end

-- Whether all of it is still held together.
function Arm:alive(): boolean
	for _, limb in self.limbs do
		if not Joints.holds(limb.joint, limb.grid) then
			return false
		end
	end
	return self.base.alive
end

-- Deletes the parts that its joints hold, and the base too if a script spawned it.
function Arm:delete()
	self.dropped = true
	if self.spawned then
		self.spawned:Delete()
		return
	end
	for _, limb in self.limbs do
		if limb.grid.alive then
			limb.grid:Delete()
		end
	end
end

-- Where the shoulder is, and how the base is turned.
function Arm:place(): (Vector3, Quat)
	return self.limbs[1].joint.brick.jointTransform.position,
		(self.base.transform.rotation * self.front):Normalized()
end

-- The same for when the joints have followed, if the base goes on the way it does.
function Arm:ahead(dt: number): (Vector3, Quat)
	local at, turned = self:place()
	local was = self.was
	self.was = { at = at, turned = turned }
	if not was or dt <= 0 then
		return at, turned
	end
	local go = (at - was.at) / dt
	if go:Len() > FAST then
		return at, turned
	end
	local spin = (turned * was.turned:Inverse()):ShortestArc(Quat.identity):RotationVector()
	local angle = spin:Len()
	if angle > 1e-5 then
		turned = Quat.FromAxisAngle(spin / angle, angle * LAG / dt) * turned
	end
	return at + go * LAG, turned:Normalized()
end

-- Measures its parts, and works out how each is turned on its grid, so that nothing has to roll
-- when the arm is bent the way it was attached.
function Arm:measure()
	local limbs = self.limbs
	local _, turned = self:place()
	-- how each grid would be turned while no joint is, and which way its part would point
	local grids, ways = {}, {}
	local grid, from = Quat.identity, turned
	for i, limb in limbs do
		local at = limb.joint.brick.jointTransform
		local on = if limbs[i + 1] then limbs[i + 1].joint.brick.jointTransform.position else nil
		local part = if on
			then Joints.between(limb.grid, at.position, on)
			else Joints.last(limb.grid, at.position)
		limb.long, limb.tip, limb.at = part.long, Joints.tip(part), part.at
		limb.start, limb.was, limb.told = part.start, nil, nil
		-- its joint relative to what that is on, which is the same however the arm is bent
		limb.before = (from:Inverse() * at.rotation):Inverse()
		grid = grid * limb.before:Inverse() * limb.rest
		grids[i], ways[i] = grid, grid:Rotate(part.along:Forward())
		from = limb.grid.transform.rotation
	end
	-- the elbow is up on the upper half: away from where the lower one goes on, or else up
	local over = ways[1] * ways[2]:Dot(ways[1]) - ways[2]
	for _, way in { UP - X * 0.05, Y } do
		if over:Len() < 0.05 then
			over = way - ways[1] * way:Dot(ways[1])
		end
	end
	local frame = Ik.aim(ways[1], over:Normalized())
	for i, limb in limbs do
		if i > 1 then
			frame = Quat.FromTo(ways[i - 1], ways[i]) * frame
			limb.before *= limbs[i - 1].along
		end
		limb.along = grids[i]:Inverse() * frame
		limb.mid = limb.along:Unrotate(limb.at - limb.start)
		limb.after = (limb.rest * limb.along):Inverse()
	end
end

-- How its parts are turned now.
function Arm:pose(): Reach.Pose
	local _, turned = self:place()
	local now = {}
	for i, limb in self.limbs do
		now[i] = (turned:Inverse() * limb.grid.transform.rotation * limb.along):Normalized()
	end
	local on = now[1]:Unrotate(now[2]:Forward())
	return {
		upper = now[1],
		bend = math.deg(math.atan2(on.z, on.x)),
		hand = if now[3] then (now[2]:Inverse() * now[3]):Normalized() else Quat.identity,
	}
end

-- Where the end of the hand is in the world, and which way it points.
function Arm:hand(): (Vector3, Vector3)
	if not self.reach then
		self:measure()
	end
	local limb = self.limbs[#self.limbs]
	return limb.grid:ToWorld(limb.tip), (limb.grid.transform.rotation * limb.along):Forward()
end

-- Lets go of it: its joints go back to how the arm was attached.
function Arm:rest()
	self.reach, self.was, self.soon = nil, nil, nil
	self.reached, self.away = false, 0
	local gate = self.gate
	if gate and gate.alive then
		for _, output in OUTPUTS do
			Report.set(gate, output, ZERO)
		end
		Report.set(gate, "Reached", false)
		Report.set(gate, "Distance", 0)
	end
	local joints = {}
	for i, limb in self.limbs do
		joints[i] = limb.joint
	end
	Joints.relax(joints)
end

-- Whether something is wired into the Goal of a gate, or typed in there.
local function given(gate: any): boolean
	if gate.Goal ~= NONE then
		return true
	end
	for _, wire in gate.inputWires do
		if wire.input == gate.type.Goal then
			return true
		end
	end
	return false
end

-- Where a script, or else its gate, wants its hand, or nil when nothing does.
function Arm:wants(): Vector3?
	local gate = self.gate
	return self.goal or if gate and given(gate) then gate.Goal else nil
end

-- What a script set, or else its gate, or else what is usual.
function Arm:setting(name: string, field: string, usual: any): any
	if self[name] ~= nil then
		return self[name]
	end
	return if self.gate then self.gate[field] else usual
end

-- Notes the goal and the normal. One that isn't a number leaves the arm at the last one.
function Arm:listen()
	local at = self:wants()
	self.broken = at ~= nil and not finite(at)
	if not at then
		self.last = nil
	elseif not self.broken then
		local normal = self:setting("normal", "GoalNormal", NONE)
		self.last = { at = at, normal = if finite(normal) then normal else NONE }
	end
end

-- Keeps the parts on loose joints from swinging: each gets a push toward its place on top.
function Arm:hold(shoulder: Vector3, turned: Quat, pose: Reach.Pose, dt: number)
	local start, way = shoulder, turned
	for i, turn in { pose.upper, Rotator(pose.bend, 0, 0):Quat(), pose.hand } do
		local limb = self.limbs[i]
		if not (limb and Joints.soft(limb.joint)) then
			return
		end
		way = way * turn
		local to = start + way:Rotate(limb.mid)
		local go = Joints.atMost((to - (limb.was or to)) / dt, FAST)
		Joints.pull(limb.grid, limb.at, to - go * LAG, go, dt)
		limb.was = to
		start += way:Rotate(X * limb.long)
	end
end

-- Moves the arm on for this long.
function Arm:tick(dt: number)
	self:listen()
	local last = self.last
	if not last then
		if self.reach then
			self:rest()
		end
		return
	end
	local relative = self:setting("relative", "RelativeGoal", false)
	local shoulder, turned = self:ahead(dt)
	if not self.reach then
		self:measure()
		local limbs = self.limbs
		local palm = if limbs[3] then limbs[3].long else 0
		self.reach = Reach.new(limbs[1].long, limbs[2].long, palm, self:pose())
	elseif self.soon and not relative then
		-- the hand stays where it is while the base moves
		local back = turned:Inverse()
		self.reach:carry(back * self.soon.turned, back:Rotate(self.soon.at - shoulder))
	end
	self.soon = { at = shoulder, turned = turned }
	local elbow = self:setting("elbow", "ElbowDirection", NONE)
	local gap = self:setting("gap", "GoalDistance", 0) :: number
	local speed = self:setting("speed", "Speed", 1) :: number
	local pose = self.reach:step({
		at = if relative then last.at else turned:Unrotate(last.at - shoulder),
		normal = if relative then last.normal else turned:Unrotate(last.normal),
		elbow = if finite(elbow) then elbow else NONE,
		gap = if math.abs(gap) < math.huge then gap else 0,
		speed = if speed == speed then math.clamp(speed, 0.1, 20) else 1,
	}, dt)
	if dt > 0 then
		self:hold(shoulder, turned, pose, dt)
	end
	local gate = self.gate
	for i, turn in { pose.upper, Rotator(pose.bend, 0, 0):Quat(), pose.hand } do
		local limb = self.limbs[i]
		if not limb then
			Report.set(gate, OUTPUTS[i], ZERO)
			continue
		end
		local tell = (limb.before * turn * limb.after):Normalized()
		if limb.told and Joints.apart(limb.told, tell) < TURNS then
			continue
		end
		limb.told = tell
		if gate then
			gate[OUTPUTS[i]] = tell:Rotator()
		else
			limb.joint.targetRotation = tell:Rotator()
		end
	end

	local hand, way = self:hand()
	local goal = last.at
	if relative then
		local at, now = self:place()
		goal = at + now:Rotate(last.at)
	end
	self.away = goal:Dist(hand + way * self.reach.gap)
	-- One that is there may give a little, so that this doesn't turn on and off. One that only
	-- passes by while its hand turns isn't there yet
	local near = self:setting("threshold", "Threshold", THRESHOLD)
		* (if self.reached then 1.2 else 1)
	self.reached = not self.broken and self.away <= near and (self.reached or not self.reach.busy)
	if gate then
		Report.set(gate, "Reached", self.reached)
		if math.abs((gate.Distance :: number) - (self.away :: number)) > GETS then
			gate.Distance = self.away
		end
	end
end

return Arm
