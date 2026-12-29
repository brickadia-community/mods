--!nonstrict
-- What legs and arms share: the ball joints that a gate is wired to, how long the parts between
-- them are, and how those sit on their joints.

local Joints = {}

-- how long joints take to get to rest, in seconds
Joints.REST = 0.6

local REST = Joints.REST
-- For loose joints: the share of the way to its place that a part goes in a tick, and the most that
-- it speeds up for that, in units a second
Joints.FOLLOW = 0.3
local PULL = 900

local X = Vector3(1, 0, 0)
local ZERO = Rotator(0, 0, 0)
-- how far off joints that were kept may be from what their gate remembers, in radians
local OFF = math.rad(4)
-- how far a joint may still turn between two looks at it, in radians, when it is at rest, how long
-- those are apart, and how long to wait for that at most, in seconds
local STILL, APART, PATIENCE = math.rad(0.5), 0.15, 3
-- A loose joint gives way under what it holds, and that swings. While it is measured, it is this
-- strong, and what it holds is slowed down this much.
local FIRM, CALM = 1000000, 20
-- how strong a new joint is, and how strong it has to be
local NEW = { power = 100, activeDamping = 30, smoothTime = 0.25 }
local STRONG = { power = 5000, activeDamping = 100, smoothTime = 0.05 }

-- A joint, what it holds, and the fields of its gate that remember how that sits on it, and
-- whether that is known.
export type Held = { joint: any, grid: Grid, rest: string, known: string }

-- A loose joint that is firm for a moment, and how it was before.
type Firm = { joint: any, grid: any, power: number, damping: number }

-- What each gate was measured with, by the field that remembers it, which of its joints were kept,
-- and when they are at rest, so that they can be measured.
type Known = {
	joints: { [string]: any },
	grids: { [string]: any },
	kept: { [string]: any },
	firm: { [string]: Firm },
	restAt: number,
	-- how the joints were turned when they were looked at last, and since when they are measured
	turned: { [string]: Quat },
	since: number?,
}
local known: { [any]: Known } = {}

local function isJoint(c: any): boolean
	return c.type == Component.JointBallServo or c.type == Component.JointBallRigid
end

-- The joints that an output of a gate goes to.
function Joints.of(gate: any, output: any): { any }
	local list = {}
	for _, wire in gate.outputWires do
		local to = wire.target
		if to and wire.output == output and isJoint(to) then
			table.insert(list, to)
		end
	end
	return list
end

-- Whether a joint gives a little when something pushes what it holds.
function Joints.soft(joint: any): boolean
	return joint.type == Component.JointBallServo
end

-- Whether a joint still holds what it held.
function Joints.holds(joint: any, grid: Grid): boolean
	return joint.alive and grid.alive and joint.brick.jointTarget == grid
end

-- A vector that is no longer than this.
function Joints.atMost(v: Vector3, most: number): Vector3
	local long = v:Len()
	return if long > most then v * (most / long) else v
end

-- Pushes a part on a loose joint toward where its middle should be, while that moves this fast.
function Joints.pull(grid: Grid, middle: Vector3, to: Vector3, go: Vector3, dt: number)
	local gap = to - grid:ToWorld(middle)
	grid.velocity = go + Joints.atMost(gap * (Joints.FOLLOW / dt), PULL) + Vector3(0, 0, 4)
end

-- Lets joints go back to how what they hold was attached.
function Joints.relax(joints: { any })
	for _, joint in joints do
		if joint.alive then
			joint.targetRotation = ZERO
		end
	end
end

-- How far a brick is turned to the side on its grid, in degrees. This is the front of a gate whose
-- inputs are on the left.
function Joints.sideways(brick: Brick): number
	return tonumber(string.match(tostring(brick.orientation), "Z_Positive_(%d+)")) or 0
end

function Joints.middle(grid: Grid): Vector3
	local b = grid.localBounds
	return Vector3(b.min.x + b.max.x, b.min.y + b.max.y, b.min.z + b.max.z) / 2
end

-- What a joint holds, relative to the joint.
function Joints.now(joint: any, held: Grid): Quat
	return (joint.brick.jointTransform.rotation:Inverse() * held.transform.rotation):Normalized()
end

-- The same for when the joint is not turned.
function Joints.rest(joint: any, held: Grid): Quat
	return joint.targetRotation:Quat():Inverse() * Joints.now(joint, held)
end

-- Makes a joint strong enough, unless somebody set it. Returns whether it did.
local function strengthen(joint: any): boolean
	if Joints.soft(joint) then
		if joint.power ~= NEW.power or joint.activeDamping ~= NEW.activeDamping then
			return false
		end
		joint.power, joint.activeDamping = STRONG.power, STRONG.activeDamping
	elseif joint.smoothTime ~= NEW.smoothTime then
		return false
	else
		joint.smoothTime = STRONG.smoothTime
	end
	return true
end

-- What is known of a gate.
local function about(gate: any, now: number): Known
	local was = known[gate]
	if not was then
		was = { joints = {}, grids = {}, kept = {}, firm = {}, restAt = now, turned = {} }
		known[gate] = was
	end
	return was
end

local function loosen(was: Known, rest: string)
	local old = was.firm[rest]
	if not old then
		return
	end
	was.firm[rest] = nil
	if old.joint.alive then
		old.joint.power = old.power
	end
	if old.grid.alive then
		old.grid.angularDamping = old.damping
	end
end

-- Makes a loose joint firm.
local function firm(was: Known, held: Held)
	local joint, grid, old = held.joint, held.grid, was.firm[held.rest]
	if not Joints.soft(joint) or old and old.joint == joint and old.grid == grid then
		return
	end
	loosen(was, held.rest)
	-- it may have been saved while it was firm
	local saved = joint.power == FIRM
	was.firm[held.rest] = {
		joint = joint,
		grid = grid,
		power = if saved then STRONG.power else joint.power,
		damping = if saved then 0 else grid.angularDamping,
	}
	joint.power, grid.angularDamping = FIRM, CALM
end

-- Lets the loose joints of a gate give way again: all of them, or only these.
function Joints.free(gate: any, joints: { any }?)
	local was = known[gate]
	for rest, old in if was then table.clone(was.firm) else {} do
		if not joints or table.find(joints, old.joint) then
			loosen(was, rest)
		end
	end
end

-- Watches joints that a gate knows nothing about yet, so that they are measured as soon as it is
-- sure that they are at rest.
function Joints.watch(gate: any, list: { Held }, now: number)
	local was = about(gate, now)
	for _, held in list do
		strengthen(held.joint)
		firm(was, held)
		was.turned[held.rest] = Joints.rest(held.joint, held.grid)
	end
end

-- Stops what the firm joints of a gate hold, but not what has to move to be measured.
function Joints.halt(gate: any)
	local was = known[gate]
	for rest, old in if was then was.firm else {} do
		if old.grid.alive and (was.kept[rest] or was.joints[rest]) then
			old.grid.velocity = Vector3(0, 0, 0)
		end
	end
end

-- Keeps what joints hold the way it is now, by what their gate remembers. The joints of a world
-- that was loaded are bent, but what they were told is gone. Returns what each one has to be told.
function Joints.keep(gate: any, list: { Held }, now: number): { Rotator }
	local was = about(gate, now)
	local turns = {}
	for i, held in list do
		local turn = Joints.now(held.joint, held.grid) * gate[held.rest]:Quat():Inverse()
		turns[i] = turn:Normalized():Rotator()
		held.joint.targetRotation = turns[i]
		was.kept[held.rest] = held.joint
		firm(was, held)
	end
	return turns
end

-- How far apart two turns are, in radians.
function Joints.apart(a: Quat, b: Quat): number
	local angle = (a:Inverse() * b):Normalized():Angle()
	return math.min(angle, 2 * math.pi - angle)
end

-- Notes how parts sit on their joints when those aren't turned, and makes the joints strong enough.
-- Returns false while the joints still move there.
function Joints.measure(gate: any, list: { Held }, now: number): boolean
	local was = about(gate, now)
	for _, held in list do
		-- joints that were kept didn't move, unless what the gate remembers is wrong
		if
			was.kept[held.rest] == held.joint
			and gate[held.known]
			and Joints.apart(Joints.rest(held.joint, held.grid), gate[held.rest]:Quat()) < OFF
		then
			was.joints[held.rest], was.grids[held.rest] = held.joint, held.grid
		end
		was.kept[held.rest] = nil
	end
	local new = {}
	for _, held in list do
		if was.joints[held.rest] ~= held.joint or was.grids[held.rest] ~= held.grid then
			table.insert(new, held)
		end
	end
	if #new == 0 then
		return true
	end
	for _, held in list do
		if strengthen(held.joint) then
			was.restAt = now + REST
		end
	end
	for _, held in new do
		-- what is saved meanwhile doesn't count as known
		gate[held.known] = false
		firm(was, held)
	end
	if now < was.restAt then
		return false
	end
	was.since = was.since or now
	local still = true
	for _, held in new do
		local turn, last = Joints.rest(held.joint, held.grid), was.turned[held.rest]
		still = still and last ~= nil and Joints.apart(turn, last) < STILL
		was.turned[held.rest] = turn
	end
	if not still and now - was.since < PATIENCE then
		was.restAt = now + APART
		return false
	end
	was.since = nil
	for _, held in new do
		was.turned[held.rest] = nil
		gate[held.rest] = Joints.rest(held.joint, held.grid):Rotator()
		was.joints[held.rest], was.grids[held.rest] = held.joint, held.grid
	end
	for _, held in list do
		gate[held.known] = true
	end
	return true
end

-- Measures a gate again once its joints are at rest, since whatever goes on them next may sit
-- differently: all of them, or only the one that rest remembers.
function Joints.forget(gate: any, now: number, rest: string?)
	local was = known[gate]
	if not was then
		return
	end
	was.restAt = now + REST
	if rest then
		was.joints[rest], was.kept[rest] = nil, nil
		loosen(was, rest)
	else
		was.joints, was.kept = {}, {}
		Joints.free(gate)
	end
end

-- Forgets the gates that are gone.
function Joints.sweep()
	for gate in known do
		if not gate.alive then
			Joints.free(gate)
			known[gate] = nil
		end
	end
end

-- A part of a limb, on its own grid: where it starts, how long it is, the turn that points along
-- it, and where its middle is, on the grid and along the part.
export type Part = { start: Vector3, long: number, along: Quat, at: Vector3, mid: Vector3 }

-- The part between two points of the world, both on its grid.
function Joints.between(grid: Grid, from: Vector3, to: Vector3): Part
	local start, stop = grid:ToLocal(from), grid:ToLocal(to)
	local along = Quat.FromTo(X, (stop - start):Normalized())
	local at = Joints.middle(grid)
	return {
		start = start,
		long = (stop - start):Len(),
		along = along,
		at = at,
		mid = along:Unrotate(at - start),
	}
end

-- The last part of a limb: from a point of the world to its far end, through its middle.
function Joints.last(grid: Grid, from: Vector3): Part
	local start, at = grid:ToLocal(from), Joints.middle(grid)
	local along = Quat.FromTo(X, (at - start):Normalized())
	local b = grid.localBounds
	local long = 0
	for _, x in { b.min.x, b.max.x } do
		for _, y in { b.min.y, b.max.y } do
			for _, z in { b.min.z, b.max.z } do
				long = math.max(long, along:Unrotate(Vector3(x, y, z) - start).x)
			end
		end
	end
	return { start = start, long = long, along = along, at = at, mid = along:Unrotate(at - start) }
end

-- The end of a part, on its grid.
function Joints.tip(part: Part): Vector3
	return part.start + part.along:Rotate(X * part.long)
end

return Joints
