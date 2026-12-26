--!nonstrict
-- Checks the leg math: the angles have to lead back to the point they came from.
-- Run it in the Luau console: require("@lib_ik/server/tests")()

local Ik = require("./ik")
local Shape = require("./shape")

-- Where the end of a leg is with the given angles.
local function reached(kind: Shape.Kind, yaw: number, up: number, knee: number): Vector3
	local a, b = math.rad(up), math.rad(up + knee)
	local flat = kind.thigh * math.cos(a) + kind.shin * math.cos(b)
	local z = kind.thigh * math.sin(a) + kind.shin * math.sin(b)
	return Vector3(flat * math.cos(math.rad(yaw)), flat * math.sin(math.rad(yaw)), z)
end

-- the places in reach that a hip can turn to: the angles lead back there
local function check(kind: Shape.Kind): (number, number)
	local n, worst = 0, 0
	local size, longest = kind.size, kind.thigh + kind.shin
	for home = -120, 120, 60 do
		local a = math.rad(home)
		for out = 40, 160, 20 do
			for side = -160, 160, 20 do
				for z = -140, 60, 20 do
					local to = Vector3(
						out * math.cos(a) - side * math.sin(a),
						out * math.sin(a) + side * math.cos(a),
						z
					) * size
					local d = to:Len()
					if
						d > kind.shin - kind.thigh + 5
						and d < longest - 1
						and math.abs(side) < out * 5
					then
						local yaw, up, knee, off = Ik.leg(to, kind.thigh, kind.shin, home)
						assert(off < 0.01, `{to} is in reach`)
						assert(knee <= 0, `the knee points down at {to}`)
						worst = math.max(worst, reached(kind, yaw, up, knee):Dist(to))
						n += 1
					end
				end
			end
		end
	end
	assert(worst < 0.01, `off by {worst}`)
	-- too far away: the leg points straight there
	local yaw, up, knee, off = Ik.leg(Vector3(0, 2 * longest, 0), kind.thigh, kind.shin, 90)
	assert(off > longest - 1 and math.abs(yaw - 90) < 0.01, "a far place is out of reach")
	local tip = reached(kind, yaw, up, knee)
	assert(tip.y > longest - 1 and math.abs(tip.x) < 0.01, "the leg isn't straight")
	-- the legs reach the ground where they rest
	for _, leg in kind.legs do
		local flat = leg.rest - Vector2(leg.hip.x, leg.hip.y)
		local _, _, _, miss = Ik.leg(
			Vector3(flat.x, flat.y, -kind.ride - leg.hip.z),
			kind.thigh,
			kind.shin,
			math.deg(math.atan2(flat.y, flat.x))
		)
		assert(miss < 0.01, "a leg can't reach the ground")
	end
	return n, worst
end

-- A foot that passes under its hip, from any side to any other, never swings the leg around: the
-- knee moves only so many times as far as the foot did. Returns the most.
local function swings(kind: Shape.Kind): number
	local most = 0
	for z = -kind.shin, -kind.shin * 0.45, 10 do
		for turn = 0, 330, 30 do
			for by = -40, 40, 10 do
				local a = math.rad(turn)
				local last = nil
				for along = -kind.thigh, kind.thigh, 1 do
					local x = along * math.cos(a) - by * math.sin(a)
					local y = along * math.sin(a) + by * math.cos(a)
					local yaw, up = Ik.leg(Vector3(x, y, z), kind.thigh, kind.shin, 0)
					assert(math.abs(yaw) <= 80.01, "the hip turned too far")
					local flat = kind.thigh * math.cos(math.rad(up))
					local at = Vector3(
						flat * math.cos(math.rad(yaw)),
						flat * math.sin(math.rad(yaw)),
						kind.thigh * math.sin(math.rad(up))
					)
					if last then
						most = math.max(most, at:Dist(last))
					end
					last = at
				end
			end
		end
	end
	return most
end

-- The same check for legs that stand under their hips, whose knees point ahead.
local function under(kind: Shape.Kind): (number, number)
	local n, worst = 0, 0
	local longest = kind.thigh + kind.shin
	for x = -longest, longest, 10 do
		for y = -longest, longest, 10 do
			for z = -longest, 0, 10 do
				local to = Vector3(x, y, z)
				local d = to:Len()
				if d > math.abs(kind.shin - kind.thigh) + 5 and d < longest - 1 then
					local hip, bend, off = Ik.under(to, kind.thigh, kind.shin)
					assert(off < 0.01, `{to} is in reach`)
					local knee = hip:Rotate(Vector3(kind.thigh, 0, 0))
					local lower = hip * Rotator(bend, 0, 0):Quat()
					local tip = knee + lower:Rotate(Vector3(kind.shin, 0, 0))
					worst = math.max(worst, tip:Dist(to))
					assert(knee.x * d >= x * knee:Dot(to) / d - 0.01, `the knee is behind at {to}`)
					n += 1
				end
			end
		end
	end
	assert(worst < 0.01, `off by {worst}`)
	return n, worst
end

return function(): string
	local n, worst = check(Shape.walker)
	local swing = swings(Shape.walker)
	local giant = Shape.measure(290, 380, { Vector3(120, 110, 50), Vector3(-55, -110, 50) })
	for _, kind in { Shape.small, giant } do
		local more, other = check(kind)
		n, worst, swing = n + more, math.max(worst, other), math.max(swing, swings(kind))
	end
	local more, other = under(Shape.biped)
	n, worst = n + more, math.max(worst, other)
	assert(swing < 8, `a knee moved {swing} times as far as its foot`)
	return `{n} places, off by {string.format("%.6f", worst)} at most, `
		.. `and a knee moves at most {string.format("%.1f", swing)} times as far as its foot`
end
