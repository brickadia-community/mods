--!nonstrict
-- All of the robots and arms in the world.

local Arm = require("./arm")
local ArmGates = require("./arm_gates")
local Gates = require("./gates")
local Joints = require("./joints")
local Report = require("./report")
local Shape = require("./shape")
local Walker = require("./walker")

local Pack = {}

-- the most at once
Pack.MOST = 24

local walkers = {}

-- the arms that scripts made of joints
local arms = {}

-- the last robot that was made of each physics object
local made: { [any]: any } = {}

local function keep(w: any, body: any)
	-- only one moves a body, also after the scripts were loaded again
	for _, other in walkers do
		if other.body == w.body then
			other.dropped = true
		end
	end
	table.insert(walkers, w)
	if body then
		made[body] = w
	end
end

-- Calls one of the functions of a robot or an arm. After an error in it, that isn't moved any more,
-- and the others are.
local function try(w: any, name: string, ...)
	local ok, e = pcall(w[name], w, ...)
	if ok then
		return
	end
	w.dropped, w.failed = true, true
	Report.complain("a walker or an arm stopped", e)
end

-- A list of them. It is a copy, since what another mod gets from here can't change any more.
function Pack.all()
	return table.clone(walkers)
end

-- Puts a robot at a point, facing a way in degrees, or returns nil when there is no ground or no
-- room for more. Without a kind it is a walker. One that gates run is there a moment later, and
-- this waits for it.
function Pack.add(at: Vector3, yaw: number, kind: Shape.Kind?)
	local what = kind or Shape.walker
	if #walkers >= Pack.MOST then
		return nil
	end
	if not what.wired then
		local w = Walker.new(at, yaw, what)
		if w then
			keep(w)
		end
		return w
	end
	local spawned, home = Walker.spawn(at, yaw, what)
	if not spawned then
		return nil
	end
	local by = os.clock() + 2
	local w = nil
	while not w and os.clock() < by do
		task.wait()
		for _, grid in spawned.entities do
			w = w or made[grid]
		end
	end
	if w then
		w.spawned, w.home = spawned, home
	else
		spawned:Delete()
	end
	return w
end

function Pack.clear()
	for _, w in walkers do
		w:delete()
	end
	walkers = {}
end

-- Puts an arm at a point, facing a way in degrees, or returns nil when it didn't work. Its prefab
-- has an IK Arm gate, which runs it a moment later, and this waits for that. The base holds still.
function Pack.addArm(at: Vector3, yaw: number, prefab: string?)
	local from = assert(Content.Prefab.Get(prefab or "lib_ik:prefabs/arm"))
	local turned = Quat.FromAxisAngle(Vector3(0, 0, 1), math.rad(yaw))
	local spawned = from:Spawn(Transform(at, turned))
	if not spawned then
		return nil
	end
	local by = os.clock() + 2
	while os.clock() < by do
		task.wait()
		for _, arm in ArmGates.all() do
			if table.find(spawned.entities, arm.base) then
				arm.base.frozen = true
				arm.spawned = spawned
				return arm
			end
		end
	end
	spawned:Delete()
	return nil
end

-- Makes an arm of ball joints that hold its parts: the shoulder, the elbow, and the wrist if it
-- has a hand. They have to be at rest, the way that the parts were attached.
function Pack.arm(joints: { any })
	local rests = {}
	for i, joint in joints do
		rests[i] = Joints.rest(joint, joint.brick.jointTarget)
	end
	local arm = Arm.new({ joints = joints, rests = rests, front = Quat.identity })
	table.insert(arms, arm)
	return arm
end

-- A list of the arms, also those of gates.
function Pack.arms()
	local list = ArmGates.all()
	table.move(arms, 1, #arms, #list + 1, list)
	return list
end

function Pack.start()
	Gates.start()
	ArmGates.start()
	Explosion.Detonate:Observe(function(e)
		-- one without damage is only for looks
		if e.damageMultiplier <= 0 then
			return
		end
		for _, w in walkers do
			if w:alive() then
				try(w, "blast", e.location, e.radius)
			end
		end
	end)
	local last = os.clock()
	task.every(0, function()
		local now = os.clock()
		local dt = math.clamp(now - last, 0, 0.1)
		last = now
		Gates.tick(now, keep)
		Joints.sweep()
		for body in made do
			if not body.alive then
				made[body] = nil
			end
		end
		for i, w in walkers do
			for j = i + 1, #walkers do
				w:part(walkers[j], dt)
			end
		end
		for i = #walkers, 1, -1 do
			local w = walkers[i]
			if not w.dropped and w:alive() then
				try(w, "tick", now, dt)
			else
				table.remove(walkers, i)
			end
		end
		ArmGates.tick(now, dt)
		for i = #arms, 1, -1 do
			local arm = arms[i]
			if not arm.dropped and arm:alive() then
				try(arm, "tick", dt)
			else
				table.remove(arms, i)
			end
		end
	end)
end

return Pack
