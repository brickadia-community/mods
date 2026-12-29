--!nonstrict
-- Finds what is wired to the IK Arm gates, and makes arms of it.

local Arm = require("./arm")
local Joints = require("./joints")
local Report = require("./report")

local ArmGates = {}

local ZERO = Rotator(0, 0, 0)
local ARM = assert(Content.Component.Get("lib_ik:arm"))

-- how often a gate looks again at what is wired to it, and how long after an error it starts again,
-- in seconds
local LOOK, AFTER_ERROR = 0.5, 10
-- how long it waits for joints to be at rest, and how long a gate that was loaded or placed may
-- look for joints that are bent, in seconds
local WAIT, FRESH = 0.1, 2
-- the most arms that gates run at once
local MOST = 64

-- The fields of a gate that remember how each part sits on its joint, from the shoulder on, and
-- whether that is known, and the outputs that turn them.
local RESTS = { "ShoulderRest", "ElbowRest", "WristRest" }
local OUTPUTS = { "Shoulder", "Elbow", "Wrist" }
local KNOWN = { "Measured", "Measured", "WristMeasured" }

type Entry = {
	gate: any,
	arm: any?,
	lookAt: number,
	-- since when it is there, until it kept its joints the way they were
	since: number?,
	-- which way of the base was the front
	yaw: number?,
	-- when its arm stopped because of an error
	failedAt: number?,
}

-- every IK Arm gate in the world
local entries: { [any]: Entry } = {}

-- The joints of a gate's arm, from the shoulder on, and what is missing. Each is on what the one
-- before holds. An arm without its hand still works.
local function joined(gate: any): ({ any }?, string)
	local shoulders, elbows = Joints.of(gate, ARM.Shoulder), Joints.of(gate, ARM.Elbow)
	if #shoulders == 0 or #elbows == 0 then
		return nil, "Wire Shoulder and Elbow into\nthe two Ball Joints of the arm."
	end
	local loose, swapped, elsewhere = false, false, false
	for _, shoulder in shoulders do
		for _, elbow in elbows do
			local upper, lower = shoulder.brick.jointTarget, elbow.brick.jointTarget
			if not (upper and lower) then
				loose = true
			elseif elbow.brick.grid ~= upper then
				swapped = swapped or shoulder.brick.grid == lower
			elseif shoulder.brick.grid ~= gate.brick.grid then
				elsewhere = true
			else
				local wrong = ""
				for _, wrist in Joints.of(gate, ARM.Wrist) do
					if wrist.brick.grid ~= lower then
						wrong = "Put the wrist joint on the half\nthat the elbow joint holds."
					elseif not wrist.brick.jointTarget then
						wrong = "Attach the hand to the wrist joint."
					else
						return { shoulder, elbow, wrist }, ""
					end
				end
				return { shoulder, elbow }, wrong
			end
		end
	end
	if loose then
		return nil, "Attach both halves of the arm\nto their joints."
	elseif swapped then
		return nil, "Swap the wires of Shoulder and Elbow."
	elseif elsewhere then
		return nil, "Put the shoulder joint on the same\nbuild as the IK Arm."
	end
	return nil, "Put the elbow joint on the half\nthat the shoulder joint holds."
end

-- The joints from one to another, for measuring how the parts sit on them when those aren't turned.
local function held(joints: { any }, first: number, last: number): { Joints.Held }
	local list = {}
	for i = first, last do
		table.insert(list, {
			joint = joints[i],
			grid = joints[i].brick.jointTarget,
			rest = RESTS[i],
			known = KNOWN[i],
		})
	end
	return list
end

-- Keeps the arm of a gate that was loaded or placed the way it is, so that it doesn't fall until it
-- is measured.
local function keep(entry: Entry, now: number)
	local gate = entry.gate
	local joints = joined(gate)
	if joints then
		local known = if not gate.Measured then 0 elseif gate.WristMeasured then #joints else 2
		for i, turn in Joints.keep(gate, held(joints, 1, known), now) do
			Report.set(gate, OUTPUTS[i], turn)
		end
		Joints.watch(gate, held(joints, known + 1, #joints), now)
		entry.lookAt = now + WAIT
	end
	if joints or now - entry.since > FRESH then
		entry.since = nil
	end
end

-- Lets go of a gate's arm.
local function drop(entry: Entry)
	local arm = entry.arm
	entry.arm = nil
	if arm then
		arm.dropped = true
		arm:rest()
	end
end

-- Whether an arm has exactly these joints.
local function same(arm: any, joints: { any }): boolean
	for i, limb in arm.limbs do
		if limb.joint ~= joints[i] then
			return false
		end
	end
	return #arm.limbs == #joints and arm:alive()
end

-- How many arms the other gates have.
local function others(entry: Entry): number
	local count = 0
	for _, other in entries do
		count += if other ~= entry and other.arm then 1 else 0
	end
	return count
end

-- Finds what a gate has for an arm and makes it, or changes it when that changed. Returns what is
-- wrong, or "".
local function look(entry: Entry, now: number): string
	local gate = entry.gate
	if entry.failedAt then
		if gate.Enabled and now - entry.failedAt < AFTER_ERROR then
			return "The arm ran into a problem and stopped.\nIt starts again in a moment."
		end
		entry.failedAt = nil
	end
	local joints, wrong = joined(gate)
	if not joints then
		drop(entry)
		Joints.forget(gate, now)
		return wrong
	end
	if not gate.Enabled then
		drop(entry)
	end
	if not Joints.measure(gate, held(joints, 1, 2), now) then
		drop(entry)
		entry.lookAt = now + WAIT
		return wrong
	end
	if not joints[3] then
		Joints.forget(gate, now, RESTS[3])
	elseif not Joints.measure(gate, held(joints, 3, 3), now) then
		joints[3] = nil
		entry.lookAt = now + WAIT
	end
	Joints.free(gate, joints)
	if not gate.Enabled then
		for _, output in OUTPUTS do
			Report.set(gate, output, ZERO)
		end
		return wrong
	end
	local yaw = Joints.sideways(gate.brick)
	if not (entry.arm and entry.yaw == yaw and same(entry.arm, joints)) then
		if others(entry) >= MOST then
			drop(entry)
			return `There are {MOST} arms already, the most at once.`
		end
		local rests = {}
		for i in joints do
			rests[i] = gate[RESTS[i]]:Quat()
		end
		local parts = {
			joints = joints,
			rests = rests,
			front = Quat.FromAxisAngle(Vector3(0, 0, 1), math.rad(yaw)),
			gate = gate,
		}
		if entry.arm then
			entry.arm:build(parts)
		else
			entry.arm = Arm.new(parts)
		end
		entry.yaw = yaw
	end
	local arm = entry.arm
	arm:listen()
	if arm.broken then
		return "Goal isn't a position."
	elseif not arm.last then
		return "Wire a position into Goal."
	end
	return wrong
end

local function tickGate(entry: Entry, now: number, dt: number)
	local arm = entry.arm
	if arm and not arm:alive() then
		-- a part came off
		for i, limb in arm.limbs do
			if not Joints.holds(limb.joint, limb.grid) then
				Joints.forget(entry.gate, now, RESTS[i])
			end
		end
		entry.lookAt = now
	end
	if entry.since then
		keep(entry, now)
	end
	if now >= entry.lookAt then
		entry.lookAt = now + LOOK
		Report.label(entry.gate)
		Report.say(entry.gate, look(entry, now))
	end
	if entry.arm then
		entry.arm:tick(dt)
	end
end

-- Moves the arms of all gates on for this long.
function ArmGates.tick(now: number, dt: number)
	for gate, entry in entries do
		if not gate.alive then
			drop(entry)
			entries[gate] = nil
			continue
		end
		local ok, e = pcall(tickGate, entry, now, dt)
		if not ok then
			Report.complain("an IK Arm failed", e)
			entry.failedAt = now
			pcall(drop, entry)
		end
	end
end

-- The arms that gates run now.
function ArmGates.all(): { any }
	local list = {}
	for _, entry in entries do
		if entry.arm then
			table.insert(list, entry.arm)
		end
	end
	return list
end

function ArmGates.start()
	ARM.Attached:Observe(function(ev)
		-- a gate that goes in the tick it was placed comes with no component
		local gate = ev.component
		if gate and not entries[gate] then
			-- its wires come a little later
			local now = os.clock()
			entries[gate] = { gate = gate, lookAt = now + 0.1, since = now }
		end
	end)
end

return ArmGates
