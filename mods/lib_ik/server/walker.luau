--!nonstrict
-- One robot. A script pushes its body along and turns it. The feet stay where they stand while the
-- body moves on, and half of them at a time step to where they should be by then. The angles of the
-- legs follow from both. What is up for a robot depends on the surfaces around it, so it walks on
-- walls and ceilings the way it does on the ground.
--
-- One that gates run is held together by loose joints: servos hold the angles of its legs, and each
-- half of a leg gets a push toward its place on top. One without gates hangs from a carrier, a
-- hidden brick, and all of its joints are rigid.

local Ik = require("./ik")
local Joints = require("./joints")
local Report = require("./report")
local Shape = require("./shape")
local Surface = require("./surface")

local Walker = {}
Walker.__index = Walker

local UP = Vector3(0, 0, 1)

-- how long the joints take to follow, which the angles are ahead by
local LAG = 0.05
-- how often one that finds its own way checks whether it got anywhere, and how long it goes around
-- then
local CHECK, AROUND = 1.5, 2.6
-- how far a grounded one dips its nose toward what it looks at
local NOD = math.rad(18)
-- how far the nose goes up or down when nothing else is set, in degrees, and how much faster than
-- walking a sprint is
local TILT, SPRINT = 25, 1.6
-- for whoever drives: how many degrees a second the mouse tilts it, how much faster the mouse and
-- the keys turn it than it turns on its own, and how far down it crouches
local AIM, QUICK, STEER, DUCK = 110, 2.6, 1.6, 0.4
-- how low it can crouch, as a share of its height, and the same for one that stands upright. How
-- far its bricks then stay off the ground, in units, and how high its knees do, as a share of the
-- leg
local LOWEST, SQUAT, CLEAR, KNEES = 0.3, 0.5, 5, 0.25
-- how quickly the nose goes back to level when it isn't kept, and how quickly the body shifts
local LEVEL, SHIFT = 3, 6
-- how much of a leg's length its gate may use
local STRAIGHT = 0.95
-- how many seconds of holding the key make the highest jump
local CHARGE = 1
-- a leap: how long it crouches before one, how quickly it falls, how low it is when it lands, and
-- how quickly it gets up again
local CROUCH, FALL, LANDED, RISE = 0.6, 1300, 0.42, 0.5
-- When something else moves it: how far from where it steers it has to be, for how long, and how
-- quickly the game makes things fall
local AWAY, SURE, GRAVITY = 14, 0.08, 390
-- a weak hand gets it less far, but keeps at it. A bump from another walker is over sooner
local HELD, STEADY = 5, 0.3
-- how much the spin of loose legs is slowed down while they hang
local CALM = 30
-- how far loose legs trail behind a body that moves, in seconds
local TRAIL = 0.12
-- how fast a blast that is right beside it throws it, and from which speed on it loses its footing
local BLAST, FLING = 800, 300
-- how far that tips it
local TIP = math.rad(30)
-- how far apart two robots keep, as a share of what their noses take
local ROOM = 1.4
-- how long it takes to grab a wall that it was held against, in seconds, and how much less the way
-- below its belly counts than those to its sides
local GRAB, BELLY = 0.3, 0.35
-- how low it lands after a jump
local DIP = 0.2
-- the fastest that a hip turns to the side, in degrees a second
local SWING = 700
-- how quickly a leg starts and stops to curve inward, in times a second
local CURVE = 6
-- how hard the carrier is kept from turning
local STILL = 1000
-- how far a foot may be from where it rests while the body passes over it, as a share of the leg,
-- and the same for one that stands upright, and how quick a step can be, as a share of what is
-- usual
local SPREAD, STRIDE, HURRIED = 0.22, 0.35, 0.4
-- the longest steps that can be set. From twice the usual on they go as far as the legs reach: from
-- which share of its speed on it takes them, how far one that stands upright goes down for them,
-- and which share of the way a foot goes before it steps
local LONGEST, STROLL, DEEP, EARLY = 10, 0.15, 0.12, 0.85
-- how fast a part goes at most on its way, in units a second, and how fast the body turns, in
-- radians a second
local RUSH, WHIRL = 1800, 14
-- how many times the usual speed its legs keep up with. Its feet slide along when it is faster
local BRISK = 3
-- The parts of the way to its place where a foot looks for ground when it can't climb: right there,
-- and closer to the body. How far feet on something narrow keep apart, as a share of a leg.
local HERE, NEARER = { 1 }, { 0.75, 0.5, 0.25 }
local APART = 0.12
-- how quickly its body gets above the middle of something narrow, in times a second
local STEADIES = 4

export type Foot = {
	at: Vector3,
	from: Vector3,
	to: Vector3,
	-- the way out of the surface that it stands on, and of the one it steps to
	normal: Vector3,
	next: Vector3,
	-- whether there is nothing for it to stand on
	hangs: boolean,
	-- the ground below a foot that holds on to a wall
	base: Vector3?,
	began: number?,
	-- how long that step takes
	seconds: number,
	-- where a script holds it, away from the ground, and how quickly it gets there
	held: Vector3?,
	quick: number,
	-- whether the robot lost that leg
	gone: boolean?,
	-- where a long step would end on flat ground
	aim: Vector3?,
	-- whether it came down since the last tick, from a step or a jump
	landed: boolean?,
	-- the way around the other legs when it steps on something narrow
	side: Vector3?,
	-- the way that it keeps from them on the ground
	along: Vector3?,
	-- set by its gate: how high it steps, 1 is usual, and how far it stays above the ground
	high: number?,
	over: number?,
}

-- A leap from one point to another. It is on the ground until it began.
export type Leap = {
	from: Vector3?,
	to: Vector3,
	-- which way is up where it lands. The floor if nil
	normal: Vector3?,
	-- how fast it takes off. Worked out from up and to if nil
	push: Vector3?,
	began: number,
	up: number,
	seconds: number,
	yaw: number,
	-- how it is turned when it lands
	want: Quat?,
	-- whether it only gets up, or grabs what it was held against
	rises: boolean?,
	-- how low it is when it lands, and how fast it goes on then
	dip: number,
	speed: Vector2,
	-- where its feet come down
	spots: { Surface.Spot },
}

local function joints(grid: Grid): { JointBallRigid }
	local list = {}
	for _, b in grid:Bricks() do
		local c = Component.JointBallRigid:Get(b)
		if c then
			table.insert(list, c)
		end
	end
	return list
end

local function weight(grid: Grid): number
	local sum = 0
	for _, b in grid:Bricks() do
		local size = b.type.halfSize
		sum += size.x * size.y * size.z
	end
	return math.max(sum, 1)
end

-- What a wire gives for a direction, from -1 to 1.
local function share(v: number): number
	return if v == v then math.clamp(v, -1, 1) else 0
end

local function part(grid: Grid, kind: any): any
	for _, b in grid:Bricks() do
		local c = kind:Get(b)
		if c then
			return c
		end
	end
	return nil
end

-- A leg, and what a gate knows about it: whether its joints are loose, how long its halves are,
-- what turns the angles of the leg into those of its joints, and where the middle of each half is,
-- on its grid and along the leg. at is the hip on the body, and tip the end of the leg on the
-- shin.
export type Leg = {
	hip: any,
	knee: any,
	thigh: Grid,
	shin: Grid,
	gate: any?,
	soft: boolean?,
	at: Vector3?,
	long: { number }?,
	hipIn: Quat?,
	hipOut: Quat?,
	kneeIn: Quat?,
	kneeOut: Quat?,
	thighAt: Vector3?,
	shinAt: Vector3?,
	thighMid: Vector3?,
	shinMid: Vector3?,
	tip: Vector3?,
	-- whether it came off its joints
	off: boolean?,
}

-- What a robot is made of. gate and the gates of the legs are there when logic gates run it.
export type Parts = {
	carrier: Grid,
	body: Grid,
	-- without one, the carrier is the body
	neck: JointBallRigid?,
	legs: { Leg },
	extras: { { joint: JointBallRigid, grid: Grid } }?,
	gate: any?,
	-- the logic gate that turns the body, and where the middle of the robot is on the body
	spinner: any?,
	middle: Vector3?,
	-- which way of the body is the front, and the chair of whoever drives
	front: Quat?,
	seat: any?,
}

-- Spawns the prefab of a robot on the ground at a point, or returns nil where there is none. The
-- second result is where its middle is.
function Walker.spawn(at: Vector3, yaw: number, kind: Shape.Kind): (SpawnedPrefab?, Vector3)
	local ground = Surface.cast(at + UP * 90, -UP, 420)
	if not ground then
		return nil, at
	end
	local home = ground.at + UP * kind.ride
	-- one on a carrier is turned by its neck
	local turned = if kind.wired then Quat.FromAxisAngle(UP, math.rad(yaw)) else Quat.identity
	local prefab = assert(Content.Prefab.Get(kind.prefab))
	return prefab:Spawn(Transform(home, turned)), home
end

-- Puts a robot without gates on the ground at a point, or returns nil where there is none. Its
-- prefab's first parts are the carrier and the body, and then come the two halves of each leg.
function Walker.new(at: Vector3, yaw: number, kind: Shape.Kind)
	local spawned, home = Walker.spawn(at, yaw, kind)
	if not spawned then
		return nil
	end
	local parts = spawned.entities :: { any }
	local hips = joints(parts[2])
	local legs, extras = {}, {}
	for i in kind.legs do
		local thigh = parts[1 + 2 * i] :: Grid
		legs[i] = { hip = hips[i], knee = joints(thigh)[1], thigh = thigh, shin = parts[2 + 2 * i] }
	end
	-- what else is on the body, in the order that tools/gen_assets.mjs adds it
	for i = #kind.legs + 1, #hips do
		extras[i - #kind.legs] = { joint = hips[i], grid = parts[2 + #kind.legs + i] }
	end
	local made: Parts = {
		carrier = parts[1],
		body = parts[2],
		neck = joints(parts[1])[1],
		legs = legs,
		extras = extras,
	}
	local self = Walker.build(made, kind, home, yaw)
	self.spawned = spawned
	return self
end

-- Makes a robot of parts that are in the world already. It stands there at once.
function Walker.build(parts: Parts, kind: Shape.Kind, home: Vector3, yaw: number)
	local self = setmetatable({
		kind = kind,
		spawned = nil :: SpawnedPrefab?,
		carrier = parts.carrier,
		body = parts.body,
		neck = parts.neck,
		legs = parts.legs,
		gate = parts.gate,
		spinner = parts.spinner,
		core = parts.middle or Vector3(0, 0, 0),
		front = parts.front or Quat.identity,
		-- how far its gate shifted the body, and the measures without what the gates change
		shift = Vector3(0, 0, 0),
		center = parts.middle or Vector3(0, 0, 0),
		room = kind.nose,
		base = {} :: { { hip: Vector3, out: Vector2, group: number, home: number } },
		-- the leg whose gate it read last
		tuned = 0,
		-- how much the body weighs, and half of each leg
		weighs = {} :: { [number]: number },
		-- where each part should have been a tick ago, and how the body should have been turned
		spots = {} :: { [any]: Vector3 },
		facing = nil :: Quat?,
		feet = {} :: { Foot },
		-- the middle of each hip's turn
		homes = {} :: { number },
		-- how far each is turned now
		turns = {} :: { number },
		-- how much each curves inward for something narrow, from 0 to 1
		curves = {} :: { number },
		extras = parts.extras or {},
		seat = parts.seat or part(parts.body, Component.Seat),
		home = home,
		-- where the body should be, how it is turned, and how it moves
		at = home,
		turned = Quat.FromAxisAngle(UP, math.rad(yaw)),
		-- what it holds on to
		near = home - UP * kind.ride,
		speed = Vector2(0, 0),
		spin = 0,
		-- how far a robot on its own still wants to turn, and when it thinks again
		wish = 0,
		thinkAt = 0,
		-- where it was at the last check, and until when and to which side it goes around something
		mark = home,
		markAt = 0,
		aroundUntil = 0,
		side = 1,
		-- the group of legs that stepped last
		last = 2,
		-- set by a script: what is called with the number of a leg when its foot comes down
		stepped = nil :: ((number) -> ())?,
		-- set by a script to drive it: forward, to the right, and turning right, each from -1 to 1
		order = nil :: { ahead: number, aside: number, turn: number }?,
		-- set by a script to send it somewhere: it goes as near as the surface that it is on lets
		-- it
		goal = nil :: Vector3?,
		-- set by a script: what it turns to once it is there, and whether it stays off walls
		face = nil :: Vector3?,
		-- whether it keeps looking there on the way too, and goes sideways and backward instead of
		-- turning
		sidle = false,
		sag = 0,
		under = 0,
		shove = Vector3(0, 0, 0),
		grounded = false,
		-- set by a script, unless a gate runs it: whether it goes up walls and along ceilings
		climbs = true,
		-- set by a script to crouch: the share of its height that it goes down by, or below 0 to
		-- stand taller
		crouch = 0,
		-- how far down it is now
		low = 0,
		-- how far down it goes for long steps
		deep = 0,
		leaping = nil :: Leap?,
		-- set by a script, unless a gate runs it: how long its steps are, 1 is usual, and the most
		-- legs that step at once, or 0 for half of them
		stride = 1,
		together = 0,
		-- set by a script: how far its nose points up, in degrees, and whether it runs
		pitch = 0,
		sprint = false,
		-- set by a script, unless a gate runs it: the lowest and the highest that pitch can be
		minPitch = -TILT,
		maxPitch = TILT,
		-- whether something else holds it or threw it, so that its legs hang, and for how long that
		-- has looked over, or about to begin
		limp = false,
		sureFor = 0,
		heldFor = 0,
		-- how far it went in the last tick
		moved = 0,
		-- how fast it fell a tick ago, and how fast each foot swings then. For loose legs, where
		-- each foot hangs, from the body
		fell = 0,
		swings = {} :: { Vector3 },
		-- how its body sits on the carrier then
		own = parts.front or Quat.identity,
		-- a push that fades away
		kick = Vector3(0, 0, 0),
		-- whether somebody drove it a tick ago
		ridden = false,
		-- where it was told to go a tick ago: ahead and to the right
		asked = Vector2(0, 0),
		-- how much of a jump whoever drives it has saved up
		charge = 0,
		-- how far up the nose is now, and how much faster than walking it goes
		nose = 0,
		pace = 1,
	}, Walker)
	for i, leg in kind.legs do
		self.homes[i] = math.deg(math.atan2(leg.rest.y - leg.hip.y, leg.rest.x - leg.hip.x))
		local spot = self:place(i, home, self.turned)
		self.feet[i] = {
			at = spot.at,
			from = spot.at,
			to = spot.at,
			normal = spot.normal,
			next = spot.normal,
			hangs = false,
			began = nil,
			seconds = kind.stepSeconds,
			held = nil,
			quick = 0,
		}
	end
	if self.gate then
		for i, leg in kind.legs do
			self.base[i] = {
				hip = leg.hip,
				out = leg.rest - Vector2(leg.hip.x, leg.hip.y),
				group = leg.group,
				home = self.homes[i],
			}
		end
		self:lean(1)
	end
	self.weighs[0] = weight(self.body)
	for i, leg in self.legs do
		self.weighs[i] = (weight(leg.thigh) + weight(leg.shin)) / 2
	end
	if self.neck then
		self.neck.smoothTime = LAG
		-- the swing of the legs would turn it the other way
		self.carrier.angularDamping = STILL
	end
	return self
end

-- Sets a leg to what its gate says: where its foot stands, how high it steps, and with which
-- others.
function Walker:tune(i: number)
	local kind, base, foot = self.kind :: Shape.Kind, self.base[i], self.feet[i]
	local gate, leg = self.legs[i].gate, kind.legs[i]
	leg.hip = base.hip + self.shift
	local offset = gate.FootOffset
	local out = base.out * gate.FootDistance
		+ Vector2(offset.x - self.shift.x, offset.y - self.shift.y)
	-- no farther than the leg reaches
	local long, high = (kind.thigh + kind.shin) * STRAIGHT, kind.ride + leg.hip.z - offset.z
	local far = math.sqrt(math.max(long * long - high * high, 0))
	if out:Len() > far then
		out *= far / out:Len()
	end
	leg.rest = Vector2(leg.hip.x, leg.hip.y) + out
	-- the knee keeps pointing away from the body, also when the foot is past the hip
	local home = math.deg(math.atan2(out.y, out.x))
	local turn = (home - base.home + 180) % 360 - 180
	self.homes[i] = if out:Len() > 1 and math.abs(turn) < 70 then home else base.home
	local group = integer.tonumber(gate.StepGroup)
	leg.group = if group == 1 or group == 2 then group else base.group
	foot.high, foot.over = gate.StepHeight, math.clamp(offset.z, -kind.ride, kind.ride)
end

-- Shifts the body to where its gate says that it rests over the feet, share of the way.
function Walker:lean(share: number)
	local kind = self.kind :: Shape.Kind
	local want = self.gate.BodyOffset
	local long = (kind.thigh + kind.shin) * STRAIGHT
	local top = math.max(long * STRAIGHT - kind.ride - 8, 0)
	want = Vector3(
		math.clamp(want.x, -long, long),
		math.clamp(want.y, -long, long),
		math.clamp(want.z, -kind.ride * 0.5, top)
	)
	local left = want - self.shift
	if left:Len() < 0.01 then
		-- one leg at a time, since what they are set to rarely changes
		self.tuned = self.tuned % #self.legs + 1
		self:tune(self.tuned)
		return
	end
	self.shift = if left:Len() < 0.1 then want else self.shift + left * share
	self.core = self.center - self.front:Rotate(self.shift)
	kind.nose = self.room + math.max(math.abs(self.shift.x), math.abs(self.shift.y))
	for i in self.legs do
		self:tune(i)
	end
end

-- Where its middle really is.
function Walker:where(): Vector3
	local t = self.carrier.transform
	return t.position + t.rotation:Rotate(self.core)
end

-- Keeps loose legs from flopping around while they hang, or stops that with 0.
function Walker:calm(damping: number)
	for i, leg in self.legs do
		if leg.soft and not self.feet[i].gone and leg.thigh.alive and leg.shin.alive then
			leg.thigh.angularDamping, leg.shin.angularDamping = damping, damping
		end
	end
end

function Walker:alive(): boolean
	return self.carrier.alive and self.body.alive
end

function Walker:delete()
	for _, leg in self.legs do
		for _, grid in { leg.shin, leg.thigh } do
			if grid.alive then
				grid:Delete()
			end
		end
	end
	for _, extra in self.extras do
		if extra.grid.alive then
			extra.grid:Delete()
		end
	end
	for _, grid in { self.body, self.carrier } do
		if grid.alive then
			grid:Delete()
		end
	end
end

-- Where a foot should stand when the body is at a point and turned a way. With nothing in reach it
-- hangs. When it holds on to a wall beside it, the ground below comes along too.
function Walker:place(i: number, at: Vector3, turned: Quat): (Surface.Spot, boolean, Vector3?)
	local rest = self.kind.legs[i].rest
	local off, up = turned:Rotate(Vector3(rest.x, rest.y, 0)), turned:Up()
	local ride = self.kind.ride
	local braced = if self.grounded then Surface.brace(at, up, off) else nil
	if braced then
		local below = Surface.cast(at + off * 0.3, -up, ride * 3)
		return braced, false, if below then below.at else at - up * ride
	end
	local size, climbs = self.kind.size, self.climbs
	local from = if self.leaping then at else self.at
	local spot = if climbs
		then Surface.place(at, up, off, ride, size)
		else Surface.ground(from, at + off, ride, size, HERE)
	if spot and math.abs(rest.x) < 1 and self:crowded(i) then
		spot = self:across(i, at + off, turned) or spot
	end
	if not spot then
		-- with nothing on the other side too, it stands on something narrow
		local aside = turned:Rotate(Vector3(0, rest.y, 0))
		local other = Surface.cast(at + off - aside * 2, -up, ride + 70 * size)
		if not other then
			spot = self:inward(i, at + off - aside, turned)
		end
		spot = spot or self:across(i, at + off, turned)
		if not spot and climbs then
			spot = Surface.edge(at, up, off, ride, size)
		elseif not spot then
			spot = Surface.ground(from, at + off, ride, size, NEARER)
		end
		if not spot and other then
			spot = self:inward(i, at + off - aside, turned)
		end
		spot = spot or self:across(i, at + off, turned, true)
	end
	return spot or { at = at + off * 0.7 - up * self.kind.ride, normal = up }, spot == nil
end

-- Where a foot can stand farther in, toward the middle line of the body. line is the point on that.
function Walker:inward(i: number, line: Vector3, turned: Quat): Surface.Spot?
	local kind = self.kind :: Shape.Kind
	local up, y = turned:Up(), kind.legs[i].rest.y
	local aside = turned:Rotate(Vector3(0, y, 0))
	-- the left feet go a little ahead, and the right ones stay behind
	local front = turned:Forward() * (if y < 0 then 1 else -1)
	local level = (line - self:middle()):Dot(up)
	local apart = (kind.thigh + kind.shin) * APART
	local spot = Surface.inward(line, up, aside, front, level, apart, kind.ride, kind.size)
	return if spot and (self.climbs or spot.normal.z >= Surface.GENTLE) then spot else nil
end

-- The same on something narrow that goes from one side of the body to the other, ahead of where the
-- foot rests or behind that. Nil when the ground there is wider, unless any will do.
function Walker:across(i: number, rests: Vector3, turned: Quat, any: boolean?): Surface.Spot?
	local kind = self.kind :: Shape.Kind
	local up, front, rest = turned:Up(), turned:Forward(), kind.legs[i].rest
	local far = kind.ride + 70 * kind.size
	local out = turned:Rotate(Vector3(0, if rest.y < 0 then -1 else 1, 0))
	local apart = (kind.thigh + kind.shin) * APART
	local middle = math.abs(rest.x) < 1
	local long, close = self:long()
	local line = rests - front * rest.x
	if not middle then
		line += out * (apart / 2)
	elseif close then
		-- closer than the others, whose feet would end up on its leg
		line -= out * math.max(math.abs(rest.y) - close + apart * 2.25, 0)
	end
	local level = (line - self:middle()):Dot(up)
	local ahead = front * (if middle then long else rest.x)
	local wide = not any
		and (
			Surface.cast(line - ahead, -up, far)
			or (middle and Surface.cast(line + ahead, -up, far))
		)
	if wide then
		return nil
	end
	-- the front feet go a little farther out, and the rear ones stay closer
	local along = if middle then Vector3(0, 0, 0) elseif rest.x > 0 then out else -out
	local spot = Surface.inward(line, up, ahead, along, level, apart, kind.ride, kind.size)
	if not spot or not (self.climbs or spot.normal.z >= Surface.GENTLE) then
		return nil
	end
	if middle then
		-- no other foot is in its way
		spot.side, spot.along = front, nil
	end
	return spot
end

-- How far ahead of the middle its front feet rest, and how far to the side the closest of the front
-- and rear ones do. Without any it is how far to the side the others rest, and nil.
function Walker:long(): (number, number?)
	local x, y, close = 0, 0, nil
	for _, leg in self.kind.legs do
		x, y = math.max(x, math.abs(leg.rest.x)), math.max(y, math.abs(leg.rest.y))
		if math.abs(leg.rest.x) >= 1 then
			close = math.min(close or math.huge, math.abs(leg.rest.y))
		end
	end
	return if x < 1 then y else x, close
end

-- Whether the foot before or behind this one stands on something narrow that goes to the side.
function Walker:crowded(i: number): boolean
	local front, y = self.turned:Forward(), self.kind.legs[i].rest.y
	for j, foot in self.feet do
		if
			j ~= i
			and foot.side
			and foot.along
			and not foot.gone
			and self.kind.legs[j].rest.y * y > 0
			and math.abs(foot.side:Dot(front)) > foot.side:Len() * 0.7
		then
			return true
		end
	end
	return false
end

-- Keeps a foot that steps on something narrow away from the ones that stand there: it goes ahead
-- of them, or stays behind, whichever its place is.
function Walker:beside(i: number, spot: Surface.Spot): Surface.Spot
	if not spot.side or not spot.along then
		return spot
	end
	local kind = self.kind :: Shape.Kind
	local up, along = self.turned:Up(), spot.along
	local space = spot.side:Len() * 0.5
	for j, other in self.feet do
		if j == i or other.gone or other.held or other.hangs then
			continue
		end
		local off = spot.at - (if other.began then other.to else other.at)
		if off:Len() < space then
			local at = spot.at + along * (space - off:Dot(along))
			local there = Surface.cast(at + up * kind.lift, -up, kind.lift * 2)
			if there then
				there.side, there.along = spot.side, along
				return there
			end
		end
	end
	return spot
end

-- Follows an order of its own, but backs off and goes around when that gets it nowhere.
function Walker:way(now: number, ahead: number, turn: number): (number, number, number)
	local left = self.aroundUntil - now
	if left > 0 then
		-- back and to the side first, and then on
		local back = left > AROUND * 0.5
		return if back then -0.6 else 0.8, 0, if back then self.side else 0
	elseif now - self.markAt > CHECK then
		if ahead > 0.3 and self.mark:Dist(self.at) < self.kind.speed * 0.2 then
			self.aroundUntil = now + AROUND
			self.side = if math.random() < 0.5 then -1 else 1
		end
		self.mark, self.markAt = self.at, now
	elseif ahead <= 0.3 then
		self.mark, self.markAt = self.at, now
	end
	return ahead, 0, turn
end

-- A setting between two numbers, or the usual one when it isn't a number.
local function within(value: number, least: number, most: number, usual: number): number
	return if value == value then math.clamp(value, least, most) else usual
end

-- How low it can crouch without touching the ground, as a share of its height.
function Walker:lowest(): number
	local kind = self.kind :: Shape.Kind
	local bounds, up = self.carrier.localBounds, self.front:Rotate(UP)
	local e = bounds.extent
	local under = (self.core - bounds.center):Dot(up)
		+ math.abs(e.x * up.x)
		+ math.abs(e.y * up.y)
		+ math.abs(e.z * up.z)
	local least = math.max((under + CLEAR) / kind.ride, if kind.upright then SQUAT else LOWEST)
	if kind.upright then
		-- how high its hips have to be for that, since the knee is where the two halves meet
		local knees = KNEES * (kind.thigh + kind.shin)
		local square = knees ^ 2 + kind.thigh ^ 2 - kind.shin ^ 2
		if square > 0 then
			least = math.max(least, (knees + math.sqrt(square) - kind.legs[1].hip.z) / kind.ride)
		end
	end
	return math.min(least, 1 - DUCK)
end

-- Follows its Walker gate.
function Walker:drive(gate: any, dt: number): (number, number, number)
	-- the mouse only tells how fast it moves, so the nose stays where it was left
	self.minPitch, self.maxPitch = gate.MinPitch, math.max(gate.MinPitch, gate.MaxPitch)
	local tilt = gate.MouseTilt
	if tilt == tilt then
		self.pitch = math.clamp(self.pitch + tilt * AIM * dt, self.minPitch, self.maxPitch)
	end
	self.sprint = gate.Sprint
	if not gate.CanJump then
		self.charge = 0
	end
	self.crouch = if gate.Up < -0.5 and gate.CanCrouch
		then 1 - within(gate.CrouchHeight, self:lowest(), 1, 1 - DUCK)
		else self.charge * DUCK
	if gate.Up > 0.5 and gate.CanJump then
		-- the longer it is held, the lower it crouches, and the higher it jumps
		self.charge = math.min(self.charge + dt / CHARGE, 1)
	elseif self.charge > 0 then
		self:jump(self.charge, gate.JumpPower, not gate.CanLeap)
		self.charge = 0
	end
	local turn = share((gate.MouseTurn * QUICK + gate.Turn * STEER) / QUICK) * QUICK
	return share(gate.Forward), share(gate.Strafe), turn
end

local function driven(gate: any): boolean
	return gate.Forward ~= 0
		or gate.Strafe ~= 0
		or gate.Turn ~= 0
		or gate.MouseTurn ~= 0
		or gate.MouseTilt ~= 0
		or gate.Up ~= 0
end

-- What to do: forward, to the right, and turning right, each from -1 to 1.
function Walker:orders(now: number, dt: number): (number, number, number)
	if self.leaping then
		return 0, 0, 0
	end
	local gate = self.gate
	if gate then
		local told = self.order ~= nil or self.goal ~= nil
		-- whoever pressed something drives until they get up
		local pressed = driven(gate)
			or self.charge > 0
			or (self.ridden and self.seat and self.seat.sittingCharacter ~= nil)
		self.ridden = self.ridden or pressed
		-- what a script wants waits until then
		if pressed or (self.ridden and not told) then
			self.home, self.thinkAt = self.at, now + 2
			return self:drive(gate, dt)
		elseif not told then
			return 0, 0, 0
		end
	end
	if self.ridden then
		self.ridden, self.sprint = false, false
		self.crouch, self.charge = 0, 0
	end
	if self.order then
		return self.order.ahead, self.order.aside, self.order.turn
	elseif self.goal then
		local own = self.turned:Unrotate(self.goal - self.at)
		local far = math.sqrt(own.x * own.x + own.y * own.y)
		if far < self.kind.stepAt * 2 then
			local look = if self.face
				then self.turned:Unrotate(self.face - self.at)
				else Vector3(1, 0, 0)
			local aim = math.deg(math.atan2(look.y, look.x))
			return 0, 0, if math.abs(aim) < 4 then 0 else math.clamp(aim / 30, -1, 1)
		end
		if self.sidle and self.face then
			local look = self.turned:Unrotate(self.face - self.at)
			local aim = math.deg(math.atan2(look.y, look.x))
			local pace = math.clamp(far / self.kind.speed, 0.35, 1)
			local x, y = own.x / far * pace, own.y / far * pace
			if self:way(now, pace, 0) ~= pace then
				-- around what is in the way
				x, y = x * 0.3 - y * self.side, y * 0.3 + x * self.side
			end
			return x, y, if math.abs(aim) < 4 then 0 else math.clamp(aim / 30, -1, 1)
		end
		local aim = math.deg(math.atan2(own.y, own.x))
		-- it turns first when that is behind it
		local ahead = math.clamp(far / self.kind.speed, 0, 1) * math.max(0, math.cos(math.rad(aim)))
		return self:way(now, ahead, math.clamp(aim / 30, -1, 1))
	end
	if now > self.thinkAt then
		self.thinkAt = now + 3 + math.random() * 5
		local back = self.turned:Unrotate(self.home - self.at)
		self.wish = if back:Len() > self.kind.roam
			then math.deg(math.atan2(back.y, back.x))
			else (math.random() - 0.5) * 200
	end
	self.wish -= self.spin * dt
	return self:way(now, 0.7, math.clamp(self.wish / 30, -1, 1))
end

-- The point in the middle of the feet that stand on something.
function Walker:middle(): Vector3
	local sum, n = Vector3(0, 0, 0), 0
	for _, foot in self.feet do
		if not foot.hangs and not foot.held and not foot.gone then
			sum += foot.base or if foot.began then foot.to else foot.at
			n += 1
		end
	end
	if n > 0 then
		return sum / n
	end
	-- nothing holds it up
	local up = self.turned:Up()
	local below = Surface.cast(self.at, -up, self.kind.ride * 4)
	return if below then below.at else self.at - up * self.kind.ride * 2
end

-- What the body holds on to: the nearest thing that it felt, or what it held before when that is
-- nearer.
function Walker:hold(felt: Vector3?): Vector3?
	local old = self.near
	if old and not (felt and felt:Dist(self.at) <= old:Dist(self.at)) then
		local d = old:Dist(self.at)
		local still = d < 1
			or Surface.cast(self.at, (old - self.at) / d, d + 4 * self.kind.size) ~= nil
		self.near = if still then old else felt
	else
		self.near = felt
	end
	return self.near
end

-- How far to its side the middle of the feet is when all of them stand on something narrow, so that
-- it stays on that, or else nil. When that goes from one side of the body to the other, how far
-- ahead it is, and true.
function Walker:balance(): (Vector3?, boolean)
	local front = self.turned:Forward()
	local across = nil
	for _, foot in self.feet do
		if not foot.gone and foot.side then
			across = math.abs(foot.side:Dot(front)) > foot.side:Len() * 0.7
			break
		end
	end
	if across == nil then
		return nil, false
	end
	for i, foot in self.feet do
		if foot.gone then
			continue
		elseif foot.hangs then
			return nil, false
		elseif not foot.side then
			-- one that rests beside the body may stand there anyway
			if not across or math.abs(self.kind.legs[i].rest.x) >= 1 then
				return nil, false
			end
		elseif (math.abs(foot.side:Dot(front)) > foot.side:Len() * 0.7) ~= across then
			return nil, false
		end
	end
	local way = if across then front else self.turned:Rotate(Vector3(0, 1, 0))
	return way * (self:middle() - self.at):Dot(way), across
end

-- Whether it gets on something narrow, or off it: some of its feet are there, and the others stand
-- on ground that isn't steep.
function Walker:boards(): boolean
	local some = false
	for _, foot in self.feet do
		if foot.gone then
			continue
		elseif foot.hangs or foot.normal.z < Surface.GENTLE then
			return false
		end
		some = some or foot.side ~= nil
	end
	return some
end

-- The way out of the plane that the feet stand in, which is how a body on rough ground leans.
function Walker:stance(): Vector3
	local mid = self.turned:Unrotate(self:middle() - self.at)
	local xz, yz, xx, yy = 0, 0, 0, 0
	for i, leg in self.kind.legs do
		local foot = self.feet[i]
		if foot.gone then
			continue
		end
		local own = self.turned:Unrotate((if foot.began then foot.to else foot.at) - self.at)
		local z = if foot.hangs or foot.held or foot.base then 0 else own.z - mid.z
		xz += z * leg.rest.x
		yz += z * leg.rest.y
		xx += leg.rest.x * leg.rest.x
		yy += leg.rest.y * leg.rest.y
	end
	return self.turned:Rotate(Vector3(-xz / math.max(xx, 1), -yz / math.max(yy, 1), 1):Normalized())
end

local function toward(from: number, to: number, most: number): number
	return from + math.clamp(to - from, -most, most)
end

-- How many times it has to step until all of its feet have moved, and the most feet for each time
-- when that is less than half of them.
function Walker:turnsOf(): (number, number?)
	local count = 0
	for _, foot in self.feet do
		if not foot.held and not foot.gone then
			count += 1
		end
	end
	local most = self.together
	if most < 1 or most >= math.ceil(count / 2) then
		return 2, nil
	end
	return math.ceil(count / most), most
end

-- The fastest that its feet can go below it, in units a second, and how far they are from its
-- middle.
function Walker:fastest(): (number, number)
	local kind = self.kind :: Shape.Kind
	local out = 1
	for _, leg in kind.legs do
		out = math.max(out, leg.rest:Len())
	end
	local turns, most = self:turnsOf()
	if not most then
		return math.huge, out
	end
	local reach = (kind.thigh + kind.shin) * (if kind.upright then STRIDE else SPREAD)
	return reach * 2 / ((turns - 1) * kind.stepSeconds * HURRIED), out
end

-- How long its steps are now. One that stands still has no use for very long ones.
function Walker:strides(): number
	if self.stride <= 2 then
		return self.stride
	end
	local kind = self.kind :: Shape.Kind
	local going = math.max(self.speed:Len() / kind.speed, math.abs(self.spin) / kind.turn)
	return 2 + (math.min(self.stride, LONGEST) - 2) * math.min(going / STROLL, 1)
end

-- How far down it is now, as a share of its height.
function Walker:down(): number
	return self.low + self.deep * math.clamp(1 - self.low / DUCK, 0, 1)
end

-- How long its feet can stay where they are while the body goes on, from the middle of that time in
-- seconds, before a leg is straight or crosses another one. Also how fast the fastest foot goes
-- below it.
function Walker:stretch(): (number, number)
	local kind = self.kind :: Shape.Kind
	local long = (kind.thigh + kind.shin) * STRAIGHT
	local spin = math.rad(self.spin)
	local longest, fastest = math.huge, 0
	local ways: { [number]: Vector2 } = {}
	for i, leg in kind.legs do
		if self.feet[i].gone or self.feet[i].held then
			continue
		end
		local way = self.speed + Vector2(-leg.rest.y, leg.rest.x) * spin
		local out = leg.rest - Vector2(leg.hip.x, leg.hip.y)
		local high = kind.ride * (1 - self:down()) + leg.hip.z - (self.feet[i].over or 0)
		local a, b = math.max(way:Dot(way), 1), math.abs(out:Dot(way))
		local c = math.min(out:Dot(out) - (long * long - high * high), 0)
		longest = math.min(longest, (math.sqrt(b * b - a * c) - b) / a)
		fastest = math.max(fastest, way:Len())
		ways[i] = way
	end
	for i, way in ways do
		for k, other in ways do
			local one, two = kind.legs[i], kind.legs[k]
			if i == k or one.group == two.group then
				continue
			end
			-- one is as far ahead as it gets while the other one is as far behind
			for _ = 1, 6 do
				local room = longest * 1.1
				if
					not Ik.cross(one.hip, one.rest + way * room, two.hip, two.rest - other * room)
				then
					break
				end
				longest *= 0.88
			end
		end
	end
	return longest, fastest
end

-- How long the feet that stand can wait, in seconds, when no more than most step at once after the
-- ones that are lifted now.
function Walker:spare(most: number?, lifted: { [Foot]: boolean }): number
	local kind = self.kind :: Shape.Kind
	local longest = self:stretch()
	local spin = math.rad(self.spin)
	local left: { number } = {}
	for i, leg in kind.legs do
		local foot = self.feet[i]
		if foot.began or foot.held or foot.gone or lifted[foot] then
			continue
		end
		local way = self.speed + Vector2(-leg.rest.y, leg.rest.x) * spin
		local own = self.turned:Unrotate(foot.at - self.at)
		local off = Vector2(own.x, own.y) - leg.rest
		table.insert(left, off:Dot(way) / math.max(way:Dot(way), 1) + longest)
	end
	table.sort(left)
	local least = math.huge
	for i, one in left do
		least = math.min(least, one / math.ceil(i / (most or #left)))
	end
	return least
end

-- How long a step takes now, in seconds, how far ahead of the body it goes, as a share of that, how
-- far a foot is from its place before it takes one, and the most feet that go at once when that is
-- less than half of them.
function Walker:rhythm(): (number, number, number, number?)
	local kind = self.kind :: Shape.Kind
	local turns, most = self:turnsOf()
	-- quicker steps for a quick turn
	local hurry = math.max(math.min(self.pace, BRISK), math.abs(self.spin) / kind.turn * 0.65)
	local stride = self:strides()
	local seconds = kind.stepSeconds * stride / hurry
	local stepAt = kind.stepAt * stride
	if most or stride > 1 then
		local _, out = self:fastest()
		local fast = math.min(self.speed:Len(), kind.speed * BRISK)
			+ math.rad(math.abs(self.spin)) * out
		local reach = (kind.thigh + kind.shin) * (if kind.upright then STRIDE else SPREAD)
		local longest = reach * 2 / ((turns - 1) * math.max(fast, 1))
		if stride > 2 then
			-- as far as the legs really get
			local stretch, foot = self:stretch()
			local far = math.max(stretch * 2 / (turns - 1), longest)
			longest += (far - longest) * math.min(self.stride - 2, 1)
			stepAt = math.max(
				math.min(stepAt, longest * (turns - 1) / 2 * foot * EARLY),
				kind.stepAt * 2 * EARLY
			)
		end
		seconds = math.max(math.min(seconds, longest), kind.stepSeconds * HURRIED)
	end
	-- where the body will be in the middle of the time that the foot stands there
	return seconds, (turns + 1) / 2, stepAt, most
end

-- A step that takes no longer than the feet that stand can wait.
function Walker:hasten(seconds: number, most: number?, lifted: { [Foot]: boolean }): number
	local least = self.kind.stepSeconds * HURRIED
	return math.max(math.min(seconds, self:spare(most, lifted)), least)
end

-- Where the body will be in some seconds, and how it will be turned.
function Walker:soon(moving: Vector3, seconds: number): (Vector3, Quat)
	local turn = Quat.FromAxisAngle(self.turned:Up(), math.rad(self.spin * seconds))
	return self.at + moving * seconds, turn * self.turned
end

-- Where a foot would rest under a body, level with it.
function Walker:rest(i: number, at: Vector3, turned: Quat): Vector3
	local rest = (self.kind :: Shape.Kind).legs[i].rest
	return at + turned:Rotate(Vector3(rest.x, rest.y, 0))
end

-- Keeps the long steps that are under way with a body that got faster or slower since they began.
function Walker:follow(now: number, moving: Vector3)
	if self.stride <= 2 then
		return
	end
	local kind = self.kind :: Shape.Kind
	local usual, ahead, _, most = self:rhythm()
	local spare = self:spare(most, {})
	for i, foot in self.feet do
		if not foot.began or foot.held or foot.gone then
			continue
		end
		local t = math.clamp((now - foot.began) / foot.seconds, 0, 1)
		if t > 0.8 then
			continue
		end
		local seconds = math.max(math.min(usual, spare / (1 - t)), kind.stepSeconds * HURRIED)
		if seconds < foot.seconds then
			foot.seconds, foot.began = seconds, now - t * seconds
		end
		local at, turned = self:soon(moving, (ahead - t) * foot.seconds)
		local aim = self:rest(i, at, turned)
		if foot.aim and aim:Dist(foot.aim) > kind.stepAt * 0.25 then
			local spot, hangs, base = self:place(i, at, turned)
			spot = self:beside(i, spot)
			-- it goes on from where it is
			local s = t * t * (3 - 2 * t)
			foot.from = (foot.from * (1 - s) + (foot.to - spot.at) * s) / (1 - s)
			foot.to, foot.next, foot.hangs, foot.base = spot.at, spot.normal, hangs, base
			foot.aim, foot.side = aim, spot.side
			foot.along = spot.along
		end
	end
end

-- Starts steps for the feet that are the farthest behind, so that no more than most go at once.
function Walker:stepFew(
	now: number,
	moving: Vector3,
	seconds: number,
	ahead: number,
	stepAt: number,
	most: number
)
	local up = self.turned:Up()
	local at, turned = self:soon(moving, seconds * ahead)
	local free = most
	for _, foot in self.feet do
		if foot.began then
			free -= 1
		end
	end
	if free < 1 then
		return
	end
	local late = {}
	for i in self.kind.legs do
		local foot = self.feet[i]
		if foot.began or foot.held or foot.gone then
			continue
		end
		local spot, hangs, base = self:place(i, at, turned)
		local off = spot.at - foot.at
		off -= up * (off:Dot(up) * 0.7)
		if off:Len() >= stepAt then
			table.insert(
				late,
				{ leg = i, foot = foot, off = off:Len(), spot = spot, hangs = hangs, base = base }
			)
		end
	end
	table.sort(late, function(a, b)
		return a.off > b.off
	end)
	if self.stride > 2 then
		local lifted = {}
		for i = 1, math.min(free, #late) do
			lifted[late[i].foot] = true
		end
		seconds = self:hasten(seconds, most, lifted)
	end
	for i = 1, math.min(free, #late) do
		local one = late[i]
		local foot, spot = one.foot, self:beside(one.leg, one.spot)
		foot.hangs, foot.base, foot.seconds = one.hangs, one.base, seconds
		foot.from, foot.to, foot.next, foot.began = foot.at, spot.at, spot.normal, now
		foot.aim, foot.side = self:rest(one.leg, at, turned), spot.side
		foot.along = spot.along
	end
end

-- Starts a step for the group of legs that is the farthest from where it should stand.
function Walker:step(now: number, moving: Vector3)
	local seconds, ahead, stepAt, most = self:rhythm()
	if most then
		self:stepFew(now, moving, seconds, ahead, stepAt, most)
		return
	end
	for _, foot in self.feet do
		if foot.began then
			return
		end
	end
	local up = self.turned:Up()
	local errors, worst, standing = { 0, 0 }, {}, { 0, 0 }
	for i, leg in self.kind.legs do
		local off = self:place(i, self.at, self.turned).at - self.feet[i].at
		-- a foot that stands higher or lower than another would is fine
		off -= up * (off:Dot(up) * 0.7)
		if not self.feet[i].held and not self.feet[i].gone then
			standing[leg.group] += 1
			if off:Len() >= errors[leg.group] then
				errors[leg.group], worst[leg.group] = off:Len(), i
			end
		end
	end
	local group = 3 - self.last
	if errors[group] < stepAt and errors[self.last] >= stepAt then
		group = self.last
	end
	if errors[group] < stepAt then
		return
	end
	self.last = group
	-- with nothing else to stand on, they step one at a time
	local only = if standing[3 - group] == 0 then worst[group] else nil
	if self.stride > 2 and not only then
		local lifted = {}
		for i, leg in self.kind.legs do
			lifted[self.feet[i]] = leg.group == group
		end
		seconds = self:hasten(seconds, nil, lifted)
	end
	local at, turned = self:soon(moving, seconds * ahead)
	for i, leg in self.kind.legs do
		if
			leg.group == group
			and not self.feet[i].held
			and not self.feet[i].gone
			and (not only or only == i)
		then
			local foot = self.feet[i]
			local spot, hangs, base = self:place(i, at, turned)
			spot = self:beside(i, spot)
			foot.hangs, foot.base, foot.seconds = hangs, base, seconds
			foot.from, foot.to, foot.next, foot.began = foot.at, spot.at, spot.normal, now
			foot.aim, foot.side = self:rest(i, at, turned), spot.side
			foot.along = spot.along
		end
	end
end

-- Where a foot is at a time.
local function footAt(foot: Foot, now: number, kind: Shape.Kind): Vector3
	if not foot.began then
		return foot.at
	end
	local t = math.clamp((now - foot.began) / foot.seconds, 0, 1)
	local s = t * t * (3 - 2 * t)
	local way = foot.to - foot.from
	-- away from both surfaces, and over an edge between the two
	local out = foot.normal + foot.next
	out = if out:Len() > 0.1 then out:Normalized() else foot.normal
	local lift = kind.lift + math.abs(way:Dot(out)) * 0.6
	if foot.normal:Dot(foot.next) < 0.7 then
		lift += way:Len() * 0.25
	end
	local swing = math.sin(t * math.pi)
	local at = foot.from + way * s + out * (swing * lift * (foot.high or 1))
	return if foot.side then at + foot.side * swing * swing else at
end

-- how low its body hangs when its legs can't carry it any more
local DRAGS = 0.3

-- How close a surface may get to the body in one of its own directions, when it is this far down.
-- Lower than it lands, the ground may be as close as that takes.
local function room(way: Vector3, kind: Shape.Kind, low: number): number
	local usual = kind.belly + math.abs(way.x) * (kind.nose - kind.belly)
	local share = math.clamp((low - LANDED) / 0.08, 0, 1)
	if share == 0 or way.z > -0.1 then
		return usual
	end
	return usual + (math.min(usual, kind.ride * (1 - low) * 0.97 / -way.z) - usual) * share
end

-- How badly the legs that are left carry it, from 0 to 1, and which side has more of them: 1 is
-- right, and -1 is left. One leg less is nothing, and with none on one side it can only drag
-- itself.
function Walker:lame(): (number, number)
	local left, right = 0, 0
	for i, leg in self.kind.legs do
		if self.feet[i].gone then
			continue
		elseif leg.rest.y > 0 then
			right += 1
		else
			left += 1
		end
	end
	local all = left + right
	if all == #self.kind.legs then
		return 0, 0
	elseif all == 0 then
		return 1, 0
	end
	local uneven = (right - left) / all
	local few = (3 - all) / 2
	return math.clamp(math.max((math.abs(uneven) - 0.25) / 0.75, few), 0, 1), uneven
end

-- Walks on by one tick.
function Walker:walk(now: number, dt: number)
	local kind = self.kind :: Shape.Kind
	local ahead, aside, turn = self:orders(now, dt)
	self.asked = Vector2(ahead, aside)
	local lame, uneven = self:lame()
	self.sag = toward(self.sag, lame, dt * 1.2)
	local sag = self.sag
	if sag > 0 then
		-- it drags itself on in jerks, and each one swings it around to the side without legs
		local pull = math.max(0, math.sin(now * 2.6))
		local pace = (1 - 0.6 * sag) * (1 - sag + sag * 3 * pull)
		local going = math.min(math.abs(ahead) + math.abs(aside), 1)
		ahead, aside = ahead * pace, aside * pace
		turn = turn * (1 - 0.6 * sag) - uneven * sag * pull * going
	end
	local pace = 1
	if self.gate then
		pace, self.stride = self.gate.Speed, within(self.gate.StepLength, 0.5, LONGEST, 1)
		self.together = integer.tonumber(self.gate.LegsAtOnce)
		self.climbs = self.gate.CanClimb
		self:lean(1 - math.exp(-dt * SHIFT))
		if not self.gate.KeepPitch and self.gate.MouseTilt == 0 then
			self.pitch *= math.exp(-dt * LEVEL)
		end
	end
	-- a fast one gets to its speed in the same time
	local quick = math.max(pace, 1)
	self.pace = toward(self.pace, if self.sprint then SPRINT * pace else pace, dt * 2 * quick)
	local haste = kind.turnHaste * (if self.ridden then 6 else 1)
	local go = Vector2(ahead, aside * 0.6) * (kind.speed * self.pace)
	local spin = turn * kind.turn
	local fastest, out = self:fastest()
	-- a few feet at a time don't keep up with everything
	local wanted = go:Len() + math.rad(math.abs(spin)) * out
	if wanted > fastest then
		go, spin = go * (fastest / wanted), spin * (fastest / wanted)
	end
	self.spin = toward(self.spin, spin, haste * dt)
	self.speed = Vector2(
		toward(self.speed.x, go.x, kind.haste * quick * dt),
		toward(self.speed.y, go.y, kind.haste * quick * dt)
	)
	local up = self.turned:Up()
	self.turned = Quat.FromAxisAngle(up, math.rad(self.spin * dt)) * self.turned
	local own = Vector3(self.speed.x, self.speed.y, 0)
	local moving = self.turned:Rotate(own)
	local fast, brisk = own:Len(), kind.speed * BRISK
	-- the part of the way that its legs walk
	local walks = moving
	if fast > brisk then
		walks = moving * (brisk / fast)
		-- it slows down for what is ahead, so that it doesn't end up inside
		local way = moving / fast
		local wall = Surface.cast(self.at, way, kind.nose + fast * dt * 2)
		if wall and dt > 0 then
			local free = (wall.at:Dist(self.at) - kind.nose) / dt
			moving = way * math.clamp(free, brisk, fast)
		end
		local slide = (moving - walks) * dt
		for _, foot in self.feet do
			if not foot.held then
				foot.at += slide
				foot.from += slide
				foot.to += slide
			end
		end
	end

	for _, foot in self.feet do
		if foot.began and now - foot.began >= foot.seconds then
			foot.at, foot.normal, foot.began, foot.landed = foot.to, foot.next, nil, true
		end
		if foot.held then
			foot.at += (foot.held - foot.at) * (1 - math.exp(-dt * foot.quick))
		end
	end
	self:follow(now, walks)
	self:step(now, walks)

	-- up is away from what is around, and the body leans the way that the feet stand
	local going = own / math.max(kind.speed, fast / BRISK)
	local feel = Surface.feel(self.at, self.turned, going, kind.size, function(way)
		return room(way, kind, self.low)
	end, self.climbs)
	local near = if self.climbs then self:hold(feel.near) else nil
	local balance, across = self:balance()
	if up.z >= Surface.GENTLE and (balance or self:boards()) then
		-- what it feels at the sides of a beam, or behind it, would tip it over
		feel.up, near = UP, nil
	end
	local lean = self:stance()
		+ (if self.grounded then UP * 4 else (feel.up or (if self.climbs then up else UP)) * 1.5)
	if self.grounded and self.sidle and self.face then
		-- its nose goes down to what it looks at, or up
		local toFace = self.face - self.at
		local flat = Vector3(toFace.x, toFace.y, 0):Len()
		local down = math.clamp(math.atan2(-toFace.z, math.max(flat, 1)), -NOD, NOD)
		local front = self.turned:Forward()
		lean += Vector3(front.x, front.y, 0) * (5 * math.tan(down))
	end
	local loose = if near then (near:Dist(self.at) - kind.ride) / (kind.hold - kind.ride) else 0
	if near and loose > 0 and not self.grounded then
		lean += (self.at - near):Normalized() * (loose * 6)
	end
	if sag > 0 then
		-- the side without legs hangs down
		lean += self.turned:Rotate(Vector3(0, -uneven, 0)) * (lean:Len() * 0.42 * sag)
	end
	local tilt = Quat.FromTo(up, lean:Normalized())
	local angle = tilt:Angle()
	if angle > 0.0005 then
		local most = math.min(1 - math.exp(-dt * kind.lean), math.rad(kind.leanMost) * dt / angle)
		self.turned = (Quat.FromAxisAngle(tilt:Axis(), angle * most) * self.turned):Normalized()
	end

	-- the body goes along at its height above the feet, and keeps off everything
	local ease = 1 - math.exp(-dt * 7)
	self.kick *= math.exp(-dt * 5)
	local deep = if kind.upright then DEEP * math.clamp(self:strides() - 2, 0, 1) else 0
	self.deep = toward(self.deep, deep, dt * 0.3)
	local low = self:down()
	low += (DRAGS - low) * sag
	local height = (self:middle() - self.at):Dot(up)
	local below = if sag > 0 then Surface.cast(self.at, -up, kind.ride * 4) else nil
	if below then
		-- the feet that are left are all to one side
		height += (-below.at:Dist(self.at) - height) * sag
		-- it slides over what is in the way instead of bouncing off it
		self.under += (height - self.under) * (1 - math.exp(-dt * 5))
		self.shove += (feel.push - self.shove) * (1 - math.exp(-dt * 5))
		height += (self.under - height) * sag
		feel.push += (self.shove - feel.push) * sag
	else
		self.under, self.shove = height, feel.push
	end
	local rise = up * (height + kind.ride * (1 - low))
	if balance and (if across then ahead else aside) == 0 then
		moving += balance * STEADIES
	end
	self.at += (moving + self.kick) * dt + rise * ease + feel.push * (1 - math.exp(-dt * 14))
	if near and near:Dist(self.at) > kind.hold then
		self.at = near + (self.at - near):Normalized() * kind.hold
	end
end

-- Whether one that can't climb has nothing to stand on: it is on a wall or a ceiling, or it went
-- over an edge.
function Walker:slips(): boolean
	if self.climbs then
		return false
	elseif self.turned:Up().z < Surface.GENTLE then
		return true
	end
	local stand, all = 0, 0
	for _, foot in self.feet do
		if not foot.gone then
			all += 1
			stand += if foot.hangs or foot.held then 0 else 1
		end
	end
	local kind = self.kind :: Shape.Kind
	return stand <= all / 2 and not Surface.cast(self.at, -UP, kind.ride + 70 * kind.size)
end

-- Takes a leg away. It walks on with the others. What happens to the parts of the leg is up to the
-- script.
function Walker:lose(i: number): { Grid }
	local thigh = self.legs[i].thigh
	self.feet[i].gone, self.feet[i].held = true, nil
	return { thigh, self.legs[i].shin }
end

-- Holds a foot at a point, away from where it would stand, until it is let go with nil. quick is
-- how fast it gets there: 5 is slow, and 30 is a blow.
function Walker:reach(i: number, at: Vector3?, quick: number?)
	local foot = self.feet[i]
	if at and not foot.held then
		foot.at, foot.began, foot.hangs = footAt(foot, os.clock(), self.kind), nil, false
	end
	foot.held, foot.quick = at, quick or 8
end

-- Sends it through the air to the ground at a point: it crouches, leaps over whatever is between,
-- and lands facing the way it went. high is how far above the higher end it goes. Returns whether
-- there is ground.
function Walker:leap(to: Vector3, high: number): boolean
	local ground = Surface.cast(to + UP * 200, -UP, 900)
	if not ground or self.leaping then
		return false
	end
	local way = ground.at - self.at
	self.leaping = {
		to = ground.at + UP * self.kind.ride * (1 - LANDED),
		began = os.clock() + CROUCH,
		up = high,
		seconds = 0,
		yaw = math.atan2(way.y, way.x),
		dip = LANDED,
		speed = Vector2(0, 0),
		spots = {},
	}
	return true
end

-- Where a robot that takes off with a push comes down: how long it takes, where it is then, and
-- which way is up there.
function Walker:arc(push: Vector3): (number?, Vector3, Vector3)
	local kind = self.kind :: Shape.Kind
	local from = self.at
	local rides = kind.ride * (1 - DIP)
	local step = 1 / 30
	-- up and back down, and then 8 more seconds of falling
	local most = math.ceil((math.max(push.z, 0) * 2 / FALL + 8) / step)
	for i = 1, most do
		local t = i * step
		local at = from + push * t - UP * (FALL * t * t / 2)
		local v = push - UP * (FALL * t)
		local fast = v:Len()
		if fast > 1 then
			local ahead = Surface.cast(at, v / fast, rides + fast * step)
			local below = Surface.cast(at, -UP, rides + fast * step)
			for _, hit in { below or false, ahead or false } do
				if hit then
					local normal = hit.normal
					local toward = -v:Dot(normal)
					local gap = (at - hit.at):Dot(normal)
					if toward > 0 and gap <= rides + toward * step then
						return t, at + normal * (rides - gap), normal
					end
				end
			end
		end
	end
	return nil, from, UP
end

-- Whether something is wide enough for all of its feet.
function Walker:wide(at: Vector3, normal: Vector3): boolean
	local kind = self.kind :: Shape.Kind
	local side = normal:Cross(UP)
	if side:Len() < 0.1 then
		return true
	end
	side = side:Normalized()
	local along = side:Cross(normal)
	for _, way in { side, -side, along, -along } do
		local hit = Surface.cast(at + way * (kind.ride * 0.8), -normal, kind.ride * 1.5)
		if not hit or hit.normal:Dot(normal) < 0.7 then
			return false
		end
	end
	return true
end

-- Jumps away from what it stands on, and leaps the way that it was told to go. It lands on what it
-- meets: the ground, or a wall that is large enough. share, from 0 to 1, makes it up to 4 times as
-- high. Returns false when it is in the air, or when there is nothing to land on.
function Walker:jump(share: number?, power: number?, straight: boolean?): boolean
	if self.leaping or self.limp then
		return false
	end
	local kind = self.kind :: Shape.Kind
	local up = self.turned:Up()
	local high = kind.ride * 1.2 * (1 + 3 * (share or 0)) * (power or 1)
	local flat = self.speed
	if straight then
		flat = Vector2(0, 0)
	elseif self.asked:Len() > 0.1 then
		flat = self.asked / math.max(self.asked:Len(), 1)
		flat *= kind.speed * self.pace * (1.2 + (share or 0))
	end
	local push = up * math.sqrt(2 * FALL * high) + self.turned:Rotate(Vector3(flat.x, flat.y, 0))
	if push.z > 0 then
		-- not into a roof
		local top = push.z ^ 2 / (2 * FALL)
		local roof = Surface.cast(self.at, UP, top + kind.belly * 2)
		if roof then
			top = math.max(roof.at.z - self.at.z - kind.belly * 2, kind.ride * 0.2)
			push = Vector3(push.x, push.y, math.sqrt(2 * FALL * top))
		end
	end
	local seconds, to, normal
	for try = 1, 6 do
		seconds, to, normal = self:arc(push)
		if not seconds or normal.z >= Surface.GENTLE or (self.climbs and self:wide(to, normal)) then
			break
		end
		-- too small to hold on to, or it can't climb, so it stops short of it
		local out = Vector3(normal.x, normal.y, 0)
		if out:Len() < 0.1 or try == 6 then
			return false
		end
		out = out:Normalized()
		push -= out * math.min(push:Dot(out), 0) * (if try < 4 then 0.4 else 1)
	end
	if not seconds then
		return false
	end
	local goes = self.asked * (kind.speed * self.pace)
	self.leaping = {
		to = to,
		normal = normal,
		push = push,
		began = os.clock() + 0.1,
		up = 0,
		seconds = seconds,
		yaw = 0,
		dip = DIP,
		speed = goes,
		spots = {},
	}
	return true
end

-- The shortest turn from how it is now to standing on something.
function Walker:onto(normal: Vector3): Quat
	local up = self.turned:Up()
	if up:Dot(normal) < -0.95 then
		return Quat.FromAxisAngle(self.turned:Forward(), math.pi) * self.turned
	end
	return (Quat.FromTo(up, normal) * self.turned):Normalized()
end

-- Moves it through the air by one tick.
function Walker:fly(now: number, dt: number, leap: Leap)
	local kind = self.kind :: Shape.Kind
	local normal = leap.normal or UP
	if not leap.from then
		leap.from = self.at
		if not leap.push then
			-- up to the top, and then down from it
			local top = math.max(self.at.z, leap.to.z) + leap.up
			local rise = math.sqrt(2 * FALL * (top - self.at.z))
			leap.seconds = rise / FALL + math.sqrt(2 * (top - leap.to.z) / FALL)
			local way = (leap.to - self.at) / leap.seconds
			leap.push = Vector3(way.x, way.y, rise)
		end
		if leap.normal then
			leap.want = self:onto(normal)
		else
			leap.want = Quat.FromAxisAngle(UP, leap.yaw)
		end
	end
	local from, push, want = leap.from :: Vector3, leap.push :: Vector3, leap.want :: Quat
	local all = leap.seconds
	local t = math.min(now - leap.began, all)
	-- it may have crouched a little since the way was worked out, so that is made up for on the way
	local miss = leap.to - (from + push * all - UP * (FALL * all * all / 2))
	self.at = from + push * t - UP * (FALL * t * t / 2) + miss * (t / all)
	-- the way that it lands
	local left = math.max(all * 0.8 - t, dt)
	self.turned = self.turned:Slerp(want, math.min(dt / left, 1)):Normalized()
	-- the legs trail behind, and reach for the ground at the end
	if #leap.spots == 0 then
		for i in kind.legs do
			leap.spots[i] = self:place(i, leap.to, want)
		end
	end
	local up = self.turned:Up()
	local reach = math.clamp(t / leap.seconds * 2.5 - 1.5, 0, 1)
	for i, foot in self.feet do
		local rest = kind.legs[i].rest * 0.75
		local at = self.at + self.turned:Rotate(Vector3(rest.x, rest.y, 0)) - up * (kind.ride * 1.3)
		at += (leap.spots[i].at - at) * reach
		foot.at += (at - foot.at) * (1 - math.exp(-dt * (10 + 60 * reach)))
		foot.normal, foot.hangs, foot.began, foot.held = up, false, nil, nil
	end
	if t < leap.seconds then
		return
	end
	self.leaping = nil
	self.speed, self.spin, self.low = leap.speed, 0, leap.dip
	self.turned = want
	self.near = leap.to - normal * (kind.ride * (1 - leap.dip))
	self.home = self.at
	for i, foot in self.feet do
		local spot, hangs, base = self:place(i, self.at, self.turned)
		foot.at, foot.normal, foot.hangs, foot.base = spot.at, spot.normal, hangs, base
		foot.landed = not leap.rises
	end
end

-- Lets go of everything, so that whatever holds it can move it and turn it. fell is how fast it
-- rises.
function Walker:slump(fell: number)
	self.limp, self.sureFor, self.heldFor = true, 0, 0
	self.leaping, self.fell = nil, fell
	self.lay, self.handled = nil, false
	table.clear(self.spots)
	table.clear(self.swings)
	self:calm(CALM)
	self.facing = nil
	if self.neck then
		self.carrier.angularDamping = 1
		self.own = self.carrier.transform.rotation:Inverse() * self.turned
	end
end

-- Goes on where its body and its feet are now, when enough of them touch something. Returns whether
-- they do.
function Walker:stand(): boolean
	local kind = self.kind :: Shape.Kind
	local at = self:where()
	local turned = (self.carrier.transform.rotation * self.front):Normalized()
	local up = turned:Up()
	if self.neck or self.carrier.frozen then
		return false
	end
	local spots, touch, high = {}, 0, 0
	for i, leg in self.legs do
		-- from the knee on, a little farther than the leg goes
		local knee = leg.knee.brick.jointTransform.position
		local way = self:tip(i) - knee
		local long = way:Len()
		local spot = Surface.cast(knee, way / long, long + kind.lift * 1.5)
		if spot then
			spots[i] = spot
			touch += 1
			high += (at - spot.at):Dot(up)
		end
	end
	-- more than half of the feet may be up in a step, but not on a wall
	if touch < #self.legs / 2 then
		local floor = self:below(kind.ride * 1.2)
		if touch == 0 or not floor or up.z < Surface.GENTLE then
			return false
		end
	end
	local low = 1 - high / touch / kind.ride
	if low > 1 - LOWEST * 0.7 or low < -0.4 then
		return false
	end
	self.at, self.home, self.turned, self.low = at, at, turned, math.max(low, 0)
	for i, foot in self.feet do
		local spot, hangs, base = spots[i], false, nil
		if not spot then
			spot, hangs, base = self:place(i, at, turned)
		end
		foot.at, foot.normal, foot.hangs, foot.base = spot.at, spot.normal, hangs, base
		foot.began, foot.held = nil, nil
	end
	self.sureFor, self.heldFor = -0.4, -0.4
	return true
end

-- What is below it, or below a point beside it. One that lies on its belly is a little inside of
-- the ground.
function Walker:below(far: number, aside: Vector3?): Surface.Spot?
	local over = self.kind.ride * 0.5
	local from = self:where() + (aside or Vector3(0, 0, 0)) + UP * over
	return Surface.cast(from, -UP, far + over)
end

-- How fast all of it goes up. The body alone gets pulled around by loose legs.
function Walker:sinks(): number
	local all = self.weighs[0]
	local sum = self.carrier.velocity.z * all
	if not self.neck then
		for i, leg in self.legs do
			if not self.feet[i].gone then
				local weight = self.weighs[i]
				sum += (leg.thigh.velocity.z + leg.shin.velocity.z) * weight
				all += weight * 2
			end
		end
	end
	return sum / all
end

-- Whether something else moves it: a player who holds it, or a blast that threw it. It is over when
-- it falls freely, or lies still on the ground.
function Walker:loose(dt: number): boolean
	local carrier = self.carrier
	local size = self.kind.size
	if not self.limp then
		-- the body follows a tick later, so a fast one is never quite where it steers
		local off = if self.leaping then 0 else (self.at:Dist(self:where()) - self.moved) / size
		local away = off > AWAY or carrier.frozen and not self.leaping
		self.sureFor = if away then self.sureFor + dt else 0
		self.heldFor = if off > HELD then self.heldFor + dt else 0
		if self.sureFor > SURE or self.heldFor > STEADY then
			self:slump(self:sinks())
			self.handled = true
		end
		return self.limp
	end
	local v = carrier.velocity
	local down = self:sinks()
	local pull = (self.fell - down) / math.max(dt, 0.001)
	self.fell = down
	-- one that was let go against a wall rubs on it
	local least = if self.handled then 0.5 else 0.8
	local free = pull > GRAVITY * least and pull < GRAVITY * 1.2
	-- one that is stuck against something has a speed, but gets nowhere
	local here = self:where()
	if not self.lay or here:Dist(self.lay) > 2 then
		self.lay, self.lain = here, 0
	end
	self.lain += dt
	local lies = (v:Len() < 8 or self.lain > 0.4) and self:below(self.kind.ride * 0.5) ~= nil
	self.sureFor = if (free or lies) and not carrier.frozen then self.sureFor + dt else 0
	if self.sureFor > (if free then SURE * 1.5 else 0.4) then
		self.sureFor = 0
		self.limp = not (self:grab() or self:land())
		if not self.limp then
			if self.neck then
				self.carrier.angularDamping = STILL
			end
			self.nose = 0
			self:calm(0)
		end
	end
	return self.limp
end

-- Goes to the wall or the ceiling that it was held against, or placed on. What its belly points at
-- comes first. Returns false when the ground is closer, or when there is nothing to hold on to.
function Walker:grab(): boolean
	if not self.handled or (self.gate and not self.gate.CanClimb) then
		return false
	end
	local kind = self.kind :: Shape.Kind
	local at = self:where()
	local best: Surface.Spot?, least = nil, kind.ride * 1.5
	local function try(own: Vector3, room: number, share: number)
		local hit = Surface.cast(at, self.turned:Rotate(own), room + least / share)
		if not hit then
			return
		end
		local gap = math.max(hit.at:Dist(at) - room, 0) * share
		if gap < least and (hit.normal.z >= Surface.GENTLE or self:wide(hit.at, hit.normal)) then
			best, least = hit, gap
		end
	end
	try(-UP, kind.ride, BELLY)
	for i = 0, 7 do
		local a = math.rad(i * 45)
		try(Vector3(math.cos(a), math.sin(a), 0), kind.nose, 1)
	end
	try(UP, kind.belly, 1)
	if not best or best.normal.z >= Surface.GENTLE then
		return false
	end
	local to = best.at + best.normal * (kind.ride * (1 - DIP))
	self.at = at
	self.leaping = {
		to = to,
		normal = best.normal,
		push = (to - at) / GRAB + UP * (FALL * GRAB / 2),
		began = os.clock(),
		up = 0,
		seconds = GRAB,
		rises = true,
		yaw = 0,
		dip = DIP,
		speed = Vector2(0, 0),
		spots = {},
	}
	return true
end

-- Comes down feet first on the ground below, going on as fast as it flies.
function Walker:land(): boolean
	local kind = self.kind :: Shape.Kind
	local at, v = self:where(), self.carrier.velocity
	local below = self:below(20000)
	if not below then
		return false
	end
	local rise = math.max(v.z, 0) ^ 2 / (2 * FALL)
	local high = math.max(at.z - below.at.z, 0) + rise * 2
	local seconds = math.sqrt(2 * high / FALL)
	local way = Vector3(v.x, v.y, 0) * seconds
	local far = way:Len()
	if far > 1 then
		local wall = Surface.cast(at, way / far, far + kind.nose)
		if wall then
			way *= math.max(wall.at:Dist(at) - kind.nose, 0) / far
		end
	end
	local ground = self:below(20000, way)
	if not ground then
		return false
	end
	local front = self.turned:Forward()
	local to = ground.at + UP * kind.ride * (1 - LANDED)
	if at.z - to.z < kind.ride * 0.5 then
		-- one that lies there hops up
		rise = math.max(rise, kind.ride * 0.35)
	end
	self.at = at
	self.leaping = {
		to = to,
		began = os.clock(),
		up = rise,
		seconds = 0,
		rises = true,
		yaw = math.atan2(front.y, front.x),
		dip = LANDED,
		speed = Vector2(0, 0),
		spots = {},
	}
	return true
end

-- Lets loose legs hang half bent, always the same way from the body: if they went by where down is,
-- their own swing would turn the body, and keep them swinging. They trail behind when it moves.
function Walker:droop(dt: number)
	local kind = self.kind :: Shape.Kind
	local floor = self:below(kind.thigh + kind.shin)
	local v = self.turned:Unrotate(self.carrier.velocity)
	local trail = v * (-TRAIL * kind.size)
	trail *= math.min(kind.shin * 0.4 / math.max(trail:Len(), 1), 1)
	for i, foot in self.feet do
		local leg = kind.legs[i]
		local out = Vector3(leg.rest.x - leg.hip.x, leg.rest.y - leg.hip.y, 0):Normalized()
		local want = leg.hip + trail
		if kind.upright then
			want -= UP * ((kind.thigh + kind.shin) * 0.9)
		else
			want += out * (kind.thigh * 0.71 + kind.shin * 0.26)
			want -= UP * (kind.thigh * 0.71 + kind.shin * 0.94)
		end
		local now = self.swings[i] or self.turned:Unrotate(foot.at - self.at)
		now += (want - now) * (1 - math.exp(-dt * 6))
		self.swings[i] = now
		foot.at = self.at + self.turned:Rotate(now)
		if floor and foot.at.z < floor.at.z then
			-- it lies on the ground instead of going through it
			foot.at = Vector3(foot.at.x, foot.at.y, floor.at.z)
		end
		foot.normal, foot.hangs, foot.began, foot.held, foot.base = UP, true, nil, nil, nil
	end
end

-- Its legs hang from its hips and swing.
function Walker:dangle(dt: number)
	local kind = self.kind :: Shape.Kind
	self.at = self:where()
	self.near, self.home = nil, self.at
	self.speed, self.spin = Vector2(0, 0), 0
	self.turned = (self.carrier.transform.rotation * self.own):Normalized()
	if not self.neck then
		self:droop(dt)
		return
	end
	for i, foot in self.feet do
		local leg = kind.legs[i]
		local out = Vector3(leg.rest.x - leg.hip.x, leg.rest.y - leg.hip.y, 0):Normalized()
		local hip = self.at + self.turned:Rotate(leg.hip + out * (kind.thigh * 0.45))
		local want = hip - UP * ((kind.thigh + kind.shin) * 0.88)
		-- no two swing alike
		local stiff = 50 + i * 9
		local swing = self.swings[i] or Vector3(0, 0, 0)
		swing += (want - foot.at) * (stiff * dt) - swing * math.min(3.2 * dt, 1)
		foot.at += swing * dt
		self.swings[i] = swing
		foot.normal, foot.hangs, foot.began, foot.held, foot.base = UP, true, nil, nil, nil
	end
end

-- Keeps two robots apart: each moves away from the other along what it walks on, the lighter one
-- more.
function Walker:part(other, dt: number)
	local mine, its = self.kind :: Shape.Kind, other.kind :: Shape.Kind
	local way = self.at - other.at
	local far = way:Len()
	local short = (mine.nose + its.nose) * ROOM - far
	if not (short > 0) then
		return
	end
	way = if far > 1 then way / far else self.turned:Forward()
	local a, b = mine.size ^ 3, its.size ^ 3
	local by = short * (1 - math.exp(-dt * 30))
	for _, q in { { self, way, b / (a + b) }, { other, -way, a / (a + b) } } do
		local w = q[1]
		if not w.limp and not w.leaping then
			local up = w.turned:Up()
			w.at += (q[2] - up * q[2]:Dot(up)) * (by * q[3])
		end
	end
end

-- Feels a blast: a push away from it, or, close by, one that throws it off its feet. radius is how
-- far the blast reaches.
function Walker:blast(at: Vector3, radius: number)
	local kind = self.kind :: Shape.Kind
	local way = self:where() - at
	local far = way:Len()
	-- it reaches the body a little before the middle of it
	local reach = radius + kind.nose
	if far >= reach or self.carrier.frozen then
		return
	end
	local share = 1 - math.max(far - kind.nose, 0) / radius
	local push = (if far > 1 then way / far else UP) + UP * 0.45
	push = push:Normalized() * (BLAST * share / kind.size ^ 1.5)
	if self.limp then
		self.handled = false
		self.carrier.velocity += push
	elseif push:Len() > FLING then
		self.carrier.velocity = push
		-- it tips over the way that it flies
		local over = UP:Cross(push)
		if over:Len() > 1 then
			if self.neck then
				local tip = Quat.FromAxisAngle(over:Normalized(), TIP)
				self.turned = (tip * self.turned):Normalized()
			else
				self:whirl(over:Normalized() * (TIP * 4))
			end
		end
		self:slump(push.z)
		for i in self.feet do
			if self.neck then
				self.swings[i] = push * 0.4
			elseif self.legs[i].soft then
				local leg = self.legs[i]
				leg.thigh.velocity, leg.shin.velocity = push, push * 0.8
			end
		end
	else
		self.kick += push
	end
end

-- Moves the robot on by one tick.
function Walker:tick(now: number, dt: number)
	if self:loose(dt) then
		self.moved = 0
		self:dangle(dt)
		self:pose(now, dt, self.at)
		return
	end
	local before = self.at
	local leap = self.leaping
	if leap and now >= leap.began then
		self:fly(now, dt, leap)
		if not self.leaping then
			-- it stands now, so what carries it stops too
			before, self.sureFor, self.heldFor = self.at, -0.4, -0.4
		end
	else
		local want = if leap then leap.dip else self.crouch
		self.low = toward(self.low, want, dt * (if leap then 1 elseif self.ridden then 2 else RISE))
		self:walk(now, dt)
		if not leap and self:slips() then
			self:slump(self:sinks())
		end
	end
	local way = (self.at - before):Len()
	if not (way < math.huge) then
		error("a walker's position isn't a number any more")
	end
	self.moved = way
	self:pose(now, dt, before)
end

-- Turns the body this fast about an axis, in radians a second.
function Walker:whirl(spin: Vector3)
	local gate = self.spinner
	gate.entity, gate.angularVelocity = self.body, spin
	gate:Exec()
end

-- Turns the body the way it should face.
function Walker:turnTo(want: Quat, dt: number)
	local spin = Vector3(0, 0, 0)
	local function add(from: Quat, to: Quat, share: number)
		local turn = to * from:Inverse()
		local angle = turn:Angle()
		if angle > math.pi then
			angle -= 2 * math.pi
		end
		if math.abs(angle) > 1e-4 then
			spin += turn:Axis() * (angle * share / dt)
		end
	end
	add(self.body.transform.rotation * self.front, want, Joints.FOLLOW)
	if self.facing then
		add(self.facing, want, 1)
	end
	self.facing = want
	self:whirl(Joints.atMost(spin, WHIRL))
end

-- Pushes a half of a leg toward where its middle should be. to is where that is a little later.
function Walker:pull(grid: Grid, middle: Vector3, to: Vector3, dt: number)
	local before = self.spots[grid] or to
	self.spots[grid] = to
	local go = Joints.atMost((to - before) / dt, RUSH + self.moved / dt)
	Joints.pull(grid, middle, to - go * LAG, go, dt)
end

-- Tells the gate of a leg, and a script, whether its foot stands, and when it came down.
function Walker:tread(i: number)
	local foot, gate = self.feet[i], self.legs[i].gate
	local flies = self.leaping and self.leaping.from
	local stands = not (self.limp or flies or foot.hangs or foot.held)
		-- one that comes down and goes on at once stands for a tick
		and (not foot.began or foot.landed == true)
	Report.set(gate, "Standing", stands)
	if foot.landed and stands then
		if gate then
			gate.JustStepped = true
		end
		if self.stepped then
			task.spawn(self.stepped, i)
		end
	end
	foot.landed = nil
end

-- Puts the body and the legs where they should be.
function Walker:pose(now: number, dt: number, before: Vector3)
	local kind = self.kind :: Shape.Kind
	local still = Vector3(0, 0, 0)
	local drift = if dt > 0 then (self.at - before) / dt else still
	local here = self:where()

	if not self.limp then
		local gap = self.at - here
		local v = drift + Vector3(0, 0, 4) + gap * 12
		if self.leaping and dt > 0 then
			-- not past the ground that it comes down to
			local normal = self.leaping.normal or UP
			local least = (self.leaping.to - here):Dot(normal) / dt
			v += normal * math.max(math.min(least, 0) - v:Dot(normal), 0)
		end
		self.carrier.velocity = v
	end

	-- only the body tilts: the feet stay where they stand
	local pitch = math.clamp(self.pitch, self.minPitch, self.maxPitch)
	self.nose += (pitch - self.nose) * (1 - math.exp(-dt * 8))
	if self.limp and not self.neck then
		-- it is turned the way that its body is
		self.nose = 0
	end
	local level = self.turned * Rotator(self.nose, 0, 0):Quat()
	local turned = Quat.FromAxisAngle(self.turned:Up(), math.rad(self.spin * LAG)) * level
	if self.neck then
		local hangs = self.carrier.transform.rotation:Inverse() * turned
		self.neck.targetRotation = hangs:Rotator()
	elseif not self.limp and dt > 0 then
		self:turnTo(level, dt)
	end

	-- the legs, from where the body will be once the joints got there
	local body = here + drift * LAG
	for i, leg in kind.legs do
		local joints = self.legs[i]
		if self.feet[i].gone then
			continue
		end
		self:tread(i)
		local foot = footAt(self.feet[i], now + LAG, kind)
			+ self.turned:Up() * (self.feet[i].over or 0)
		local to = turned:Unrotate(foot - body) - leg.hip
		local hip, knee
		if kind.upright then
			hip, knee = Ik.under(to, kind.thigh, kind.shin)
		else
			local yaw, lift
			yaw, lift, knee = Ik.leg(to, kind.thigh, kind.shin, self.homes[i])
			self.turns[i] = toward(self.turns[i] or yaw, yaw, SWING * dt)
			hip = Rotator(lift, self.turns[i], 0):Quat()
			local curve =
				toward(self.curves[i] or 0, if self.feet[i].side then 1 else 0, CURVE * dt)
			self.curves[i] = curve
			if curve > 0 then
				-- its foot is below the body, or even on the other side, and the knee stays outside
				local home = math.rad(self.homes[i])
				local out = Vector3(math.cos(home), math.sin(home), 0)
				local inward, bend = Ik.under(to, kind.thigh, kind.shin, out)
				hip = hip:Slerp(inward, curve):Normalized()
				knee += (bend - knee) * curve
			end
		end
		local bend = Rotator(knee, 0, 0)
		if not joints.gate then
			joints.hip.targetRotation, joints.knee.targetRotation = hip:Rotator(), bend
			continue
		end
		Report.set(joints.gate, "Hip", (joints.hipIn * hip * joints.hipOut):Rotator())
		Report.set(joints.gate, "Knee", (joints.kneeIn * bend:Quat() * joints.kneeOut):Rotator())
		if joints.soft and not self.limp and dt > 0 then
			local upper = turned * hip
			local lower = upper * bend:Quat()
			local top = body + turned:Rotate(leg.hip)
			local middle = top + upper:Rotate(Vector3(joints.long[1], 0, 0))
			self:pull(joints.thigh, joints.thighAt, top + upper:Rotate(joints.thighMid), dt)
			self:pull(joints.shin, joints.shinAt, middle + lower:Rotate(joints.shinMid), dt)
		end
	end
end

-- Where the end of a leg really is.
function Walker:tip(i: number): Vector3
	local leg = self.legs[i]
	local t = leg.shin.transform
	return t.position + t.rotation:Rotate(leg.tip or Vector3(self.kind.shin, 0, 0))
end

return Walker
