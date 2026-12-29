--!nonstrict
-- The angles that put the end of a leg, or the hand of an arm, at a point.

local Ik = {}

-- the farthest that a hip turns to either side of its middle, in degrees
local MOST = 80

-- For a leg of two parts from its hip to a point: how far the hip turns to the side and up, and how
-- far the knee bends, in degrees, and how far the end of the leg is from the point then. The knee
-- points up. home is the middle of the hip's turn.
--
-- A hip that turned straight to its foot would swing all the way around when the foot passes right
-- below it. So the turn slows down there, and the leg leans back under the hip instead. A small
-- move of the foot is always a small move of the leg.
function Ik.leg(
	to: Vector3,
	thigh: number,
	shin: number,
	home: number
): (number, number, number, number)
	local a = math.rad(home)
	local out = to.x * math.cos(a) + to.y * math.sin(a)
	local side = to.y * math.cos(a) - to.x * math.sin(a)
	local most = math.rad(MOST)
	local turn = math.clamp(math.atan2(side, math.max(out, thigh * 0.3)), -most, most)
	-- in the plane that the leg bends in, below 0 when the point is behind the hip
	local flat = out * math.cos(turn) + side * math.sin(turn)
	local miss = side * math.cos(turn) - out * math.sin(turn)
	local x = math.max(flat, math.min(to.z, 0) * 0.7)
	local reach = math.sqrt(x * x + to.z * to.z)
	local d = math.clamp(reach, math.abs(thigh - shin) + 0.5, thigh + shin - 0.5)
	local way = math.atan2(to.z, x)
	local lift = math.acos((thigh * thigh + d * d - shin * shin) / (2 * thigh * d))
	local knee = math.acos((thigh * thigh + shin * shin - d * d) / (2 * thigh * shin))
	local off = Vector3(flat - d * math.cos(way), miss, to.z - d * math.sin(way)):Len()
	return home + math.deg(turn), math.deg(way + lift), math.deg(knee) - 180, off
end

-- The turn that points X along a direction and Z over it. The two are square to each other.
function Ik.aim(along: Vector3, over: Vector3): Quat
	local turn = Quat.FromTo(Vector3(1, 0, 0), along)
	local up = turn:Rotate(Vector3(0, 0, 1))
	local roll = math.atan2(over:Dot(along:Cross(up)), over:Dot(up))
	return (Quat.FromAxisAngle(along, roll) * turn):Normalized()
end

-- The same for a leg that stands under its hip with its knee pointing ahead, like a person's: how
-- the hip is turned, how far the knee bends, and how far the end of the leg is from the point.
-- front is another way for the knee to point.
function Ik.under(to: Vector3, thigh: number, shin: number, front: Vector3?): (Quat, number, number)
	local far = to:Len()
	local way = if far > 0.01 then to / far else Vector3(0, 0, -1)
	-- the knee is on this side of the line from the hip to the foot
	local pole = front or Vector3(1, 0, 0)
	local ahead = pole - way * way:Dot(pole)
	-- a foot straight ahead has its knee above
	ahead = if ahead:Len() > 0.05 then ahead:Normalized() else Vector3(0, 0, 1)
	local d = math.clamp(far, math.abs(thigh - shin) + 0.5, thigh + shin - 0.5)
	local lift = math.acos((thigh * thigh + d * d - shin * shin) / (2 * thigh * d))
	local knee = math.acos((thigh * thigh + shin * shin - d * d) / (2 * thigh * shin))
	local along = way * math.cos(lift) + ahead * math.sin(lift)
	local over = ahead * math.cos(lift) - way * math.sin(lift)
	return Ik.aim(along, over), math.deg(knee) - 180, math.abs(far - d)
end

-- Tilts the hand of an arm just as far as it has to, so that the arm can get to its wrist. to is
-- where the hand goes from the shoulder, hand which way it should point, long how long it is, and
-- near and far how close to the shoulder and how far from it the wrist can be. over breaks the tie
-- when the hand points straight at the shoulder or away from it.
function Ik.tilt(
	to: Vector3,
	hand: Vector3,
	long: number,
	near: number,
	far: number,
	over: Vector3
): Vector3
	local d = to:Len()
	if d < 0.01 or long < 0.01 then
		return hand
	end
	local way = to / d
	local is = hand:Dot(way)
	-- how much of the hand has to go the same way as the line to the goal
	local least = (d * d + long * long - far * far) / (2 * d * long)
	local most = (d * d + long * long - near * near) / (2 * d * long)
	local should = math.clamp(math.clamp(is, math.min(least, most), most), -1, 1)
	if should == is then
		return hand
	end
	local aside = hand - way * is
	if aside:Len() < 1e-4 then
		aside = over - way * over:Dot(way)
	end
	if aside:Len() < 1e-4 then
		aside = way:Cross(Vector3(way.y, way.z, -way.x))
	end
	return way * should + aside:Normalized() * math.sqrt(1 - should * should)
end

-- Whether two legs cross each other, seen from above, from the places of their hips and feet.
function Ik.cross(hip: Vector3, foot: Vector2, hip2: Vector3, foot2: Vector2): boolean
	local function side(ax: number, ay: number, bx: number, by: number, x: number, y: number)
		return (bx - ax) * (y - ay) - (by - ay) * (x - ax)
	end
	return side(hip.x, hip.y, foot.x, foot.y, hip2.x, hip2.y)
				* side(hip.x, hip.y, foot.x, foot.y, foot2.x, foot2.y)
			< 0
		and side(hip2.x, hip2.y, foot2.x, foot2.y, hip.x, hip.y)
				* side(hip2.x, hip2.y, foot2.x, foot2.y, foot.x, foot.y)
			< 0
end

return Ik
