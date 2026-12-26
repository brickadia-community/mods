--!nonstrict
-- The angles that put the end of a leg at a point.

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

-- The same for a leg that stands under its hip with its knee pointing ahead, like a person's: how
-- the hip is turned, how far the knee bends, and how far the end of the leg is from the point.
function Ik.under(to: Vector3, thigh: number, shin: number): (Quat, number, number)
	local far = to:Len()
	local way = if far > 0.01 then to / far else Vector3(0, 0, -1)
	-- the knee is on this side of the line from the hip to the foot
	local ahead = Vector3(1, 0, 0) - way * way.x
	-- a foot straight ahead has its knee above
	ahead = if ahead:Len() > 0.05 then ahead:Normalized() else Vector3(0, 0, 1)
	local d = math.clamp(far, math.abs(thigh - shin) + 0.5, thigh + shin - 0.5)
	local lift = math.acos((thigh * thigh + d * d - shin * shin) / (2 * thigh * d))
	local knee = math.acos((thigh * thigh + shin * shin - d * d) / (2 * thigh * shin))
	local along = way * math.cos(lift) + ahead * math.sin(lift)
	local over = ahead * math.cos(lift) - way * math.sin(lift)
	local turn = Quat.FromTo(Vector3(1, 0, 0), along)
	local up = turn:Rotate(Vector3(0, 0, 1))
	local roll = math.atan2(over:Dot(along:Cross(up)), over:Dot(up))
	turn = (Quat.FromAxisAngle(along, roll) * turn):Normalized()
	return turn, math.deg(knee) - 180, math.abs(far - d)
end

return Ik
