--!nonstrict
-- The kinds of robots: how each is built, and how it moves. The lengths of the legs and the places
-- of the hips are also in tools/gen_assets.mjs: change both. Lengths are units: 10 are a stud.

export type Leg = { hip: Vector3, rest: Vector2, group: number }
export type Kind = {
	prefab: string,
	-- whether the prefab has the gates that run it
	wired: boolean?,
	-- whether it stands over its feet with its knees pointing ahead, like a person
	upright: boolean?,
	-- how much bigger than a walker it is, which how far it feels goes by
	size: number,
	thigh: number,
	shin: number,
	-- where each hip is on the body, and where its foot rests when the robot stands still: front,
	-- middle, and rear on the right, and then on the left
	legs: { Leg },
	-- how high the body is above its feet, and how close it may get to what is under it and before
	-- it
	ride: number,
	belly: number,
	nose: number,
	-- the farthest that it gets from the nearest thing it could stand on, which takes it around
	-- edges
	hold: number,
	-- the fastest it walks and turns, in units and degrees a second, and how quickly it gets there
	speed: number,
	turn: number,
	haste: number,
	turnHaste: number,
	-- how quickly it leans to a new way up, and the most in a second, in degrees
	lean: number,
	leanMost: number,
	-- how long a step takes, how far a foot is from its place before it takes one, and how high it
	-- goes
	stepSeconds: number,
	stepAt: number,
	lift: number,
	-- how far one on its own goes from where it started
	roam: number,
}

local Shape = {}

-- The numbers of a robot with legs of some length, from where its hips are on the body. One with
-- two legs stands upright.
function Shape.measure(thigh: number, shin: number, hips: { Vector3 }, prefab: string?): Kind
	local long = thigh + shin
	local size = long / 200
	local upright = #hips == 2
	local x, y = 1, 1
	for _, hip in hips do
		x, y = math.max(x, math.abs(hip.x)), math.max(y, math.abs(hip.y))
	end
	-- which of the legs on its side each one is, from the front
	local list: { Leg } = {}
	for i, hip in hips do
		local place = 1
		for k, other in hips do
			local same = (other.y >= 0) == (hip.y >= 0)
			if same and (other.x > hip.x or (other.x == hip.x and k < i)) then
				place += 1
			end
		end
		-- the feet are farther out than the hips, the same way as those are from the middle
		local out = Vector2(hip.x / x, hip.y / y)
		out = if out:Len() > 0.01 then out / out:Len() else Vector2(1, 0)
		list[i] = {
			hip = hip,
			rest = Vector2(hip.x, hip.y) + out * (if upright then 0 else long * 0.57),
			group = (place + (if hip.y >= 0 then 1 else 2)) % 2 + 1,
		}
	end
	local speed, turn = 12 * math.sqrt(long), 70 / size ^ 0.35
	local kind: Kind = {
		prefab = prefab or "",
		wired = true,
		size = size,
		thigh = thigh,
		shin = shin,
		legs = list,
		ride = long * 0.33,
		belly = long * 0.17,
		nose = math.max(x, y) + long * 0.14,
		hold = long * 0.46,
		speed = speed,
		turn = turn,
		haste = speed * 1.6,
		turnHaste = turn * 2.9,
		lean = 6 / math.sqrt(size),
		leanMost = 130 / size ^ 0.45,
		stepSeconds = 0.24 * math.sqrt(size),
		stepAt = long * 0.07,
		lift = long * 0.13,
		roam = long * 4.5,
	}
	if upright then
		kind.upright = true
		kind.ride = long * 0.78
		-- it feels as far for its height as the others do
		kind.size = kind.ride / 66
		kind.belly = y + long * 0.15
		kind.nose = x + long * 0.45
		kind.hold = long * 1.08
		kind.stepSeconds *= 1.25
	end
	return kind
end

Shape.walker = Shape.measure(80, 120, {
	Vector3(45, 36, 8),
	Vector3(0, 36, 8),
	Vector3(-45, 36, 8),
	Vector3(45, -36, 8),
	Vector3(0, -36, 8),
	Vector3(-45, -36, 8),
}, "lib_ik:prefabs/walker")

-- four short legs under a brick of 4 by 4 studs
Shape.small = Shape.measure(46, 66, {
	Vector3(15, 26, 8),
	Vector3(-15, 26, 8),
	Vector3(15, -26, 8),
	Vector3(-15, -26, 8),
}, "lib_ik:prefabs/small")

-- two legs under a brick of 4 by 4 studs
Shape.biped = Shape.measure(50, 56, {
	Vector3(0, 26, 8),
	Vector3(0, -26, 8),
}, "lib_ik:prefabs/biped")

return Shape
