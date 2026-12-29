--!nonstrict
-- How an arm moves: where its hand is on the way to a goal, and how its parts are turned for that.
-- It only counts, and doesn't touch anything in the world. All of it is relative to the shoulder.
--
-- The hand swings around the shoulder and gets closer to it or farther away as it does, so it never
-- goes through it. The side that the elbow is on, and the roll of the hand, go along with the arm
-- and turn back to where they belong a bit at a time. So a small move of the goal is a small
-- move of the arm, and nothing flips over.

local Ik = require("./ik")
local Joints = require("./joints")

local Reach = {}
Reach.__index = Reach

local X, UP = Vector3(1, 0, 0), Vector3(0, 0, 1)

-- how many times the root of its length the hand of an arm moves in a second, and how quickly it
-- gets there, in seconds
local PACE, START = 28, 0.2
-- the fastest that an arm, its hand, and its elbow swing around, in radians a second
local SWING = math.rad(300)
-- the fastest that any of its joints turns, in radians a second
local WHIRL = math.rad(720)
-- how close to straight an arm gets, in units, and how close to its shoulder its wrist, as a share
-- of the shorter half
local SPARE, FOLDED = 0.5, 0.3
-- how much Elbow Direction still counts for an arm without a wrist that has a normal
local HINT = 0.1
-- how far a hand may be from where it faces, as a cosine, and a joint from where it should be, in
-- radians, while it counts as there
local FACES, LATE = math.cos(math.rad(5)), math.rad(2)

-- How the parts of an arm are turned: the upper half, the lower one on it, and the hand on that.
export type Pose = { upper: Quat, bend: number, hand: Quat }

-- What an arm should do: where its hand goes, the way out of what is there, which way the elbow
-- points, how far from the goal the hand stops, and how many times the usual speed it moves with.
export type Goal = { at: Vector3, normal: Vector3, elbow: Vector3, gap: number, speed: number }

-- A vector that is square to an axis, as near to v as it gets.
local function square(v: Vector3, axis: Vector3): Vector3
	return v - axis * v:Dot(axis)
end

-- Turns a direction to another one, at most this far.
local function turn(from: Vector3, to: Vector3, most: number, over: Vector3): Vector3
	local angle = math.acos(math.clamp(from:Dot(to), -1, 1))
	if angle <= most then
		return to
	end
	local axis = from:Cross(to)
	if axis:Len() < 1e-4 then
		-- straight back: over the side that it is told
		axis = from:Cross(over)
	end
	if axis:Len() < 1e-4 then
		axis = from:Cross(Vector3(from.y, from.z, -from.x))
	end
	return Quat.FromAxisAngle(axis:Normalized(), most):Rotate(from):Normalized()
end

-- A direction that is square to an axis: the side of the elbow, or the way up on the hand.
type Side = { way: Vector3, axis: Vector3 }

-- Takes a side along to where its axis is now, and turns it toward the one it should be, at most
-- this far. The closer that one is to the axis, the less it says, so the slower it turns.
local function follow(was: Side?, want: Vector3, axis: Vector3, most: number): Vector3
	local to = square(want, axis)
	local clear = to:Len()
	local now = to
	if was then
		-- the shortest way there, which there is none of for the opposite one
		local back = was.axis:Dot(axis) < -0.9999
		now = if back then was.way else Quat.FromTo(was.axis, axis):Rotate(was.way)
		now = square(now, axis)
	end
	if now:Len() < 1e-3 then
		now = if clear > 1e-3 then to else axis:Cross(Vector3(axis.y, axis.z, -axis.x))
	end
	now = now:Normalized()
	if clear < 1e-3 then
		return now
	end
	local side = axis:Cross(now)
	local angle = math.atan2(to:Dot(side), to:Dot(now))
	local by = math.clamp(angle, -most * clear, most * clear)
	return (now * math.cos(by) + side * math.sin(by)):Normalized()
end

-- Turns from one turn to another, at most this far.
local function toward(from: Quat, to: Quat, most: number): Quat
	local angle = Joints.apart(from, to)
	return if angle > most then from:Slerp(to, most / angle):Normalized() else to
end

-- The arm with halves of these lengths, and with a hand unless its length is 0. It starts in a
-- pose.
function Reach.new(upper: number, lower: number, hand: number, pose: Pose)
	local self = setmetatable({
		upper = math.max(upper, 1),
		lower = math.max(lower, 1),
		palm = hand,
		pose = pose,
		-- where the hand is on its way to the goal, and how fast it moves
		at = Vector3(0, 0, 0),
		pace = 0,
		-- which way the hand points, and which way is up on it
		way = X,
		over = nil :: Side?,
		-- the side that the elbow is on
		side = nil :: Side?,
		-- whether the hand still turns, or a joint is behind
		busy = false,
		-- how far from its goal it stops now
		gap = nil :: number?,
	}, Reach)
	self.at, self.way = self:hand(pose)
	local wrist = self.at - self.way * hand
	if wrist:Len() > 0.01 and self.at:Len() > 0.01 then
		local axis, up = wrist:Normalized(), pose.upper:Up()
		self.side = { way = follow(nil, up, axis, 0), axis = axis }
	else
		self.at = pose.upper:Forward()
	end
	local second = pose.upper * Rotator(pose.bend, 0, 0):Quat()
	self.over = { way = (second * pose.hand):Up(), axis = self.way }
	return self
end

-- The nearest and the farthest from the shoulder that two halves reach.
local function range(upper: number, lower: number): (number, number)
	local near = math.max(math.abs(upper - lower) + SPARE, math.min(upper, lower) * FOLDED)
	return near, upper + lower - SPARE
end

-- Moves all of it along when its base moved, so that it stays where it is in the world.
function Reach:carry(by: Quat, shift: Vector3)
	self.at = by:Rotate(self.at) + shift
	self.way = by:Rotate(self.way)
	self.over = { way = by:Rotate(self.over.way), axis = by:Rotate(self.over.axis) }
end

-- Moves the hand toward a point for this long, at most this fast, and swinging around at most this
-- far.
function Reach:move(to: Vector3, top: number, swing: number, dt: number)
	local from, far = self.at:Len(), to:Len()
	local way = if from > 0.01 then self.at / from else to / math.max(far, 0.01)
	local want = if far > 0.01 then to / far else way
	local angle = math.acos(math.clamp(way:Dot(want), -1, 1))
	local left = math.sqrt((far - from) ^ 2 + (angle * (far + from) / 2) ^ 2)
	local haste = top / START
	self.pace = math.min(self.pace + haste * dt, top, math.sqrt(2 * haste * left))
	local share = if left > 0 then math.min(self.pace * dt / left, 1) else 1
	share = math.min(share, swing / math.max(angle, 1e-6))
	if share >= 1 then
		self.at = to
		return
	end
	self.at = turn(way, want, angle * share, if self.side then self.side.way else UP)
		* (from + (far - from) * share)
end

-- Moves the arm toward its goal for this long, and returns how it is turned then.
function Reach:step(goal: Goal, dt: number): Pose
	local upper, lower, palm = self.upper, self.lower, self.palm
	local quick = PACE * math.sqrt(upper + lower + palm) * goal.speed
	local gap = self.gap or goal.gap
	gap += math.clamp(goal.gap - gap, -quick * dt, quick * dt)
	self.gap = gap
	-- the hand stops before the goal as if it were that much longer
	if palm > 0 then
		palm = math.max(palm + gap, 1)
	else
		lower = math.max(lower + gap, 1)
	end
	local near, far = range(upper, lower)
	local swing = SWING * math.max(goal.speed, 1) * dt
	-- a goal out of reach: as near as it gets, the same way
	local d = goal.at:Len()
	local way = if d > 0.01 then goal.at / d else self.at:Normalized()
	local reach = math.clamp(d, math.max(near - palm, palm - far, 1), far + palm)
	self:move(way * reach, quick, swing, dt)

	local faces = goal.normal:Len() > 0.01
	local pole = if goal.elbow:Len() > 0.01 then goal.elbow:Normalized() else UP
	local wrist, hand = self.at, X
	self.busy = false
	if palm > 0 then
		local want
		if faces then
			want = -goal.normal:Normalized()
		else
			-- straight on from the lower half
			local on = self.at:Normalized()
			local over = follow(self.side, pole, on, 0)
			local first, bend = Reach.halves(self.at, over, upper, lower + palm)
			want = (first * Rotator(bend, 0, 0):Quat()):Forward()
		end
		want = Ik.tilt(self.at, want, palm, near, far, self.way)
		self.way = turn(self.way, want, swing, pole)
		self.busy = self.way:Dot(want) < FACES
		hand = self.way
		wrist = self.at - hand * palm
	elseif faces then
		-- the lower half comes from the side that the surface faces
		pole = goal.normal:Normalized() + pole * HINT
	end
	local on = if wrist:Len() > 0.01 then wrist:Normalized() else self.at:Normalized()
	self.side = { way = follow(self.side, pole, on, swing), axis = on }
	local first, bend = Reach.halves(wrist, self.side.way, upper, lower)
	local most = WHIRL * math.max(goal.speed, 1) * dt
	local was = self.pose
	self.pose = {
		upper = toward(was.upper, first, most),
		hand = was.hand,
		bend = was.bend + math.clamp(bend - was.bend, -math.deg(most), math.deg(most)),
	}
	self.busy = self.busy or Joints.apart(self.pose.upper, first) > LATE
	if palm <= 0 then
		return self.pose
	end
	local second = first * Rotator(bend, 0, 0):Quat()
	-- the hand goes on from the lower half without any roll
	local along = second:Forward()
	local straight = if along:Dot(hand) > -0.999
		then Quat.FromTo(along, hand):Rotate(second:Up()) * ((1 + along:Dot(hand)) / 2)
		else hand
	self.over = { way = follow(self.over, straight, hand, swing), axis = hand }
	local turned = (second:Inverse() * Ik.aim(hand, self.over.way)):Normalized()
	self.pose.hand = toward(was.hand, turned, most)
	self.busy = self.busy or Joints.apart(self.pose.hand, turned) > LATE
	return self.pose
end

-- How the two halves are turned to get to a point with the elbow on a side, square to the way
-- there.
function Reach.halves(to: Vector3, side: Vector3, upper: number, lower: number): (Quat, number)
	local frame = Quat.FromTo(X, side)
	local first, bend = Ik.under(frame:Unrotate(to), upper, lower)
	return (frame * first):Normalized(), bend
end

-- Where the hand is in a pose, and which way it points.
function Reach:hand(pose: Pose): (Vector3, Vector3)
	local second = pose.upper * Rotator(pose.bend, 0, 0):Quat()
	local hand = second * pose.hand
	return pose.upper:Rotate(X * self.upper) + second:Rotate(X * self.lower) + hand:Rotate(
		X * self.palm
	),
		hand:Forward()
end

return Reach
