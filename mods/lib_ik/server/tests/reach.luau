--!nonstrict
-- Checks how arms move, without any arm in the world: that the hand gets to goals in reach and
-- faces against their normals, and that nothing swings around.

local Joints = require("../joints")
local Reach = require("../reach")

-- the lengths of the halves and of the hand, which some arms don't have
local SIZES = {
	{ 60, 50, 20 },
	{ 60, 50, 0 },
	{ 50, 50, 50 },
	{ 40, 90, 0 },
	{ 300, 220, 40 },
	{ 20, 14, 6 },
}

local TICK = 1 / 60
-- how an arm starts
local BENT = { upper = Rotator(40, 0, 0):Quat(), bend = -80, hand = Quat.identity }
local UP = Vector3(0, 0, 1)

type Rand = (low: number, high: number) -> number

-- Random numbers that are the same every time.
local function seeded(seed: number): Rand
	return function(low, high)
		seed = (seed * 16807) % 2147483647
		return low + (high - low) * seed / 2147483647
	end
end

local function random(rand: Rand): Vector3
	while true do
		local v = Vector3(rand(-1, 1), rand(-1, 1), rand(-1, 1))
		if v:Len() > 0.1 and v:Len() < 1 then
			return v:Normalized()
		end
	end
end

local function goal(at: Vector3, normal: Vector3?, elbow: Vector3?, speed: number?)
	return {
		at = at,
		normal = normal or Vector3(0, 0, 0),
		elbow = elbow or Vector3(0, 0, 0),
		gap = 0,
		speed = speed or 1,
	}
end

-- How far each joint of an arm turned, in degrees: the most of them.
local function turned(a: any, b: any): number
	return math.deg(
		math.max(
			Joints.apart(a.upper, b.upper),
			math.rad(math.abs(a.bend - b.bend)),
			Joints.apart(a.hand, b.hand)
		)
	)
end

-- An arm goes to random goals. Returns how far off the hand and its direction were at most, and for
-- how many the hand could face against the normal.
local function reaches(rand: Rand, size: { number }, count: number): (number, number, number)
	local upper, lower, palm = size[1], size[2], size[3]
	-- where a wrist can be
	local near = math.max(math.abs(upper - lower) + 0.5, math.min(upper, lower) * 0.3)
	local far = upper + lower - 0.5
	local off, tilted, faced = 0, 0, 0
	local arm = Reach.new(upper, lower, palm, BENT)
	for _ = 1, count do
		local at = random(rand) * rand(math.max(near - palm, palm - far, 1), far + palm)
		local normal = random(rand)
		local want = goal(at, normal, if rand(0, 1) < 0.5 then random(rand) else nil, 20)
		local pose
		for _ = 1, 30 do
			pose = arm:step(want, 0.1)
		end
		local hand, way = arm:hand(pose)
		off = math.max(off, hand:Dist(at))
		local wrist = (at + normal * palm):Len()
		if palm > 0 and wrist > near and wrist < far then
			faced += 1
			tilted = math.max(tilted, math.deg(math.acos(math.clamp(-way:Dot(normal), -1, 1))))
		end
	end
	return off, tilted, faced
end

-- An arm whose goal drifts, jumps, and goes through the shoulder. Returns the most that a joint
-- turned in a tick, and how far the hand strayed from its way, as a share of the arm.
local function moves(rand: Rand, size: { number }, ticks: number): (number, number)
	local long = size[1] + size[2] + size[3]
	local arm = Reach.new(size[1], size[2], size[3], BENT)
	local at, drift, normal = Vector3(long * 0.6, 0, 0), Vector3(0, 0, 0), UP
	local last
	local most, stray = 0, 0
	for i = 1, ticks do
		if i % 90 == 1 then
			local kind = math.floor(rand(1, 5.99))
			if kind == 1 then
				at = random(rand) * long * rand(0, 1.5)
			elseif kind == 2 then
				-- from one side of the shoulder to the other, right through it
				drift = -at / 45
			elseif kind == 3 then
				drift = random(rand) * long / 200
			elseif kind == 4 then
				normal = if rand(0, 1) < 0.3 then Vector3(0, 0, 0) else random(rand)
			else
				at = Vector3(0, 0, long * rand(-1, 1))
				drift = random(rand) * long / 100
			end
		end
		at += drift
		local pose = arm:step(goal(at, normal), TICK)
		if last then
			most = math.max(most, turned(last, pose))
		end
		last = pose
		stray = math.max(stray, arm:hand(pose):Dist(arm.at) / long)
	end
	return most, stray
end

-- A hand that is at a goal, or stretched to one that is too far away, keeps still.
local function rests(rand: Rand, size: { number })
	local long = size[1] + size[2] + size[3]
	local arm = Reach.new(size[1], size[2], size[3], BENT)
	for _ = 1, 40 do
		local at = random(rand) * long * rand(0, 5)
		local want = goal(at, random(rand), nil, 20)
		for _ = 1, 40 do
			arm:step(want, 0.1)
		end
		local a = arm:step(want, TICK)
		local b = arm:step(want, TICK)
		assert(turned(a, b) < 0.1, `an arm at rest turned by {turned(a, b)}`)
		if at:Len() > long then
			local hand = arm:hand(b)
			assert(
				hand:Dist(at:Normalized() * long) < long * 0.03,
				"it doesn't stretch to the goal"
			)
		end
	end
end

return function(): string
	local rand = seeded(7)
	local n, off, tilted, faced, most, stray = 0, 0, 0, 0, 0, 0
	for _, size in SIZES do
		local a, b, c = reaches(rand, size, 900)
		n, off, tilted, faced = n + 900, math.max(off, a), math.max(tilted, b), faced + c
		local d, e = moves(rand, size, 3000)
		most, stray = math.max(most, d), math.max(stray, e)
		rests(rand, size)
	end
	assert(off < 0.01, `a hand was {off} off`)
	assert(tilted < 0.1, `a hand was turned {tilted} degrees off`)
	assert(most < 12.1, `a joint turned {most} degrees in a tick`)
	assert(stray < 0.5, `a hand strayed {stray} of the arm from its way`)
	return `arms: {n} goals, off by {string.format("%.6f", off)} at most, {faced} normals within `
		.. `{string.format("%.4f", tilted)} degrees, and no joint turns more than `
		.. `{string.format("%.1f", most)} degrees in a tick, a hand strays {string.format(
			"%.2f",
			stray
		)} of its arm`
end
