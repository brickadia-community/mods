--!nonstrict
-- Rail geometry: each mount's heading, each rail's curve as a polyline, the nearest point of
-- a polyline to a position, and how close two polylines come. Positions are world units (10
-- units are a stud).
--
-- A rail leaves a mount along the mount's rail axis (backward when it leaves the Back) and
-- arrives along the other mount's rail axis. The rail axis is the mount's X axis turned by
-- its Rail Angle's yaw and pitch; roll doesn't move it. The rail is a cubic Bezier whose
-- inner control points sit 0.4 of the straight-line distance between the two mounts along
-- those two axes. Rigid followers traced over rails turning 0 to 180 degrees, S-bends,
-- height changes, pitched mounts, links between every pair of sides, and micro rails stay
-- within 0.015 studs of this curve on level track and 0.06 studs on a 50% grade, and the
-- factor doesn't change with the angle or the distance.

local Geometry = {}

local HANDLE = 0.4

-- Orientation -> degrees the mount's X axis turns about Z, for mounts that stand upright;
-- other orientations aren't supported yet.
local YAW = {}
do
	local O = Enum.Orientation
	YAW[O.Z_Positive_0] = 0
	YAW[O.Z_Positive_90] = 90
	YAW[O.Z_Positive_180] = 180
	YAW[O.Z_Positive_270] = 270
end

-- 1 for a full-size brick, 0.2 for a micro one: the factor for its distances.
function Geometry.scaleOf(brick): number
	local ok, a = pcall(function()
		return tostring(brick.asset)
	end)
	if ok and string.find(a, "_Micro", 1, true) then
		return 0.2
	end
	return 1
end

-- The unit heading (x, y) of a mount's Front, and whether its orientation is supported.
function Geometry.heading(brick, railAngle): (number, number, boolean)
	local yaw = YAW[brick.orientation]
	local ok = yaw ~= nil
	yaw = (yaw or 0) + (if railAngle then railAngle.yaw or 0 else 0)
	local r = math.rad(yaw)
	return math.cos(r), math.sin(r), ok
end

-- The cosine and sine of a mount's Rail Angle pitch: a pitched mount's rail axis climbs
-- (positive pitch) or falls along its heading.
function Geometry.slope(railAngle): (number, number)
	local p = if railAngle then railAngle.pitch or 0 else 0
	if p == 0 then
		return 1, 0
	end
	local r = math.rad(p)
	return math.cos(r), math.sin(r)
end

-- the most segments a rail is cut into, however long it is
local MAX_SEGMENTS = 32
-- three-point Gauss-Legendre nodes and weights on [-1, 1]
local GL_X = { -math.sqrt(3 / 5), 0, math.sqrt(3 / 5) }
local GL_W = { 5 / 9, 8 / 9, 5 / 9 }

-- Samples the rail from (ax, ay, az) leaving along (dax, day, daz) to (bx, by, bz)
-- arriving along (dbx, dby, dbz), at about every step units but at most MAX_SEGMENTS
-- segments, so a long rail costs no more than a short one. The directions are unit
-- vectors; daz and dbz default to 0 (level mounts). Returns the link fields px, py, pz, cum
-- (length up to each point) and len, the whole length; lengths come from Gauss-Legendre
-- quadrature on each segment, not from the chords.
function Geometry.curve(
	ax,
	ay,
	az,
	dax,
	day,
	bx,
	by,
	bz,
	dbx,
	dby,
	step: number,
	daz: number?,
	dbz: number?
)
	local cx, cy, cz = bx - ax, by - ay, bz - az
	local chord = math.sqrt(cx * cx + cy * cy + cz * cz)
	local h = HANDLE * chord
	local p1x, p1y, p1z = ax + dax * h, ay + day * h, az + (daz or 0) * h
	local p2x, p2y, p2z = bx - dbx * h, by - dby * h, bz - (dbz or 0) * h
	-- the control polygon is at most a little longer than the curve
	local rough = h * 2 + math.sqrt((p2x - p1x) ^ 2 + (p2y - p1y) ^ 2 + (p2z - p1z) ^ 2)
	local n = math.clamp(math.ceil(rough / step), 1, MAX_SEGMENTS)
	-- the derivative's control points
	local d0x, d0y, d0z = 3 * (p1x - ax), 3 * (p1y - ay), 3 * (p1z - az)
	local d1x, d1y, d1z = 3 * (p2x - p1x), 3 * (p2y - p1y), 3 * (p2z - p1z)
	local d2x, d2y, d2z = 3 * (bx - p2x), 3 * (by - p2y), 3 * (bz - p2z)
	local function speed(t: number): number
		local u = 1 - t
		local c0, c1, c2 = u * u, 2 * u * t, t * t
		local x = c0 * d0x + c1 * d1x + c2 * d2x
		local y = c0 * d0y + c1 * d1y + c2 * d2y
		local z = c0 * d0z + c1 * d1z + c2 * d2z
		return math.sqrt(x * x + y * y + z * z)
	end
	local px, py, pz, cum =
		table.create(n + 1), table.create(n + 1), table.create(n + 1), table.create(n + 1)
	local len = 0
	for i = 0, n do
		local t = i / n
		local u = 1 - t
		local b0, b1, b2, b3 = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t
		if i > 0 then
			local half, mid = 0.5 / n, t - 0.5 / n
			for k = 1, 3 do
				len += GL_W[k] * speed(mid + half * GL_X[k]) * half
			end
		end
		px[i + 1] = b0 * ax + b1 * p1x + b2 * p2x + b3 * bx
		py[i + 1] = b0 * ay + b1 * p1y + b2 * p2y + b3 * by
		pz[i + 1] = b0 * az + b1 * p1z + b2 * p2z + b3 * bz
		cum[i + 1] = len
	end
	return px, py, pz, cum, len
end

-- The nearest point of link L's polyline to (x, y, z), looking at segments from..to.
-- Returns the squared distance, the distance along the link, and the segment index.
local function nearestIn(L, x, y, z, from: number, to: number): (number, number, number)
	local px, py, pz, cum = L.px, L.py, L.pz, L.cum
	local best, bs, bi = math.huge, 0, from
	for i = from, to do
		local ax, ay, az = px[i], py[i], pz[i]
		local ex, ey, ez = px[i + 1] - ax, py[i + 1] - ay, pz[i + 1] - az
		local ee = ex * ex + ey * ey + ez * ez
		local t = 0
		if ee > 0 then
			t = math.clamp(((x - ax) * ex + (y - ay) * ey + (z - az) * ez) / ee, 0, 1)
		end
		local qx, qy, qz = ax + ex * t - x, ay + ey * t - y, az + ez * t - z
		local d = qx * qx + qy * qy + qz * qz
		if d < best then
			best, bi = d, i
			bs = cum[i] + (cum[i + 1] - cum[i]) * t
		end
	end
	return best, bs, bi
end

-- The nearest point of link L to (x, y, z), starting near segment hint when given.
function Geometry.nearest(L, x, y, z, hint: number?): (number, number, number)
	local last = #L.px - 1
	if hint then
		local from, to = math.max(1, hint - 4), math.min(last, hint + 4)
		local d, s, i = nearestIn(L, x, y, z, from, to)
		if (i > from or from == 1) and (i < to or to == last) then
			return d, s, i
		end
	end
	return nearestIn(L, x, y, z, 1, last)
end

-- The distance seen from above between segment (ax, ay)-(bx, by) and segment
-- (cx, cy)-(dx, dy), with the parameters t on the first and u on the second of the
-- nearest points; 0 where they cross.
function Geometry.gap(ax, ay, bx, by, cx, cy, dx, dy): (number, number, number)
	local ex, ey = bx - ax, by - ay
	local fx, fy = dx - cx, dy - cy
	local den = ex * fy - ey * fx
	if den ~= 0 then
		local t = ((cx - ax) * fy - (cy - ay) * fx) / den
		local u = ((cx - ax) * ey - (cy - ay) * ex) / den
		if t >= 0 and t <= 1 and u >= 0 and u <= 1 then
			return 0, t, u
		end
	end
	local ee, ff = ex * ex + ey * ey, fx * fx + fy * fy
	-- the nearest of the four end points to the other segment
	local function along(px, py, ox, oy, vx, vy, vv): number
		if vv == 0 then
			return 0
		end
		return math.clamp(((px - ox) * vx + (py - oy) * vy) / vv, 0, 1)
	end
	local best, bt, bu = math.huge, 0, 0
	local function try(t: number, u: number)
		local qx = ax + ex * t - (cx + fx * u)
		local qy = ay + ey * t - (cy + fy * u)
		local d = qx * qx + qy * qy
		if d < best then
			best, bt, bu = d, t, u
		end
	end
	try(0, along(ax, ay, cx, cy, fx, fy, ff))
	try(1, along(bx, by, cx, cy, fx, fy, ff))
	try(along(cx, cy, ax, ay, ex, ey, ee), 0)
	try(along(dx, dy, ax, ay, ex, ey, ee), 1)
	return math.sqrt(best), bt, bu
end

-- The unit tangent (x, y, z) of link L at segment i, in the direction from its end a to b.
function Geometry.tangent(L, i: number): (number, number, number)
	local j = math.clamp(i, 1, #L.px - 1)
	local ex, ey, ez = L.px[j + 1] - L.px[j], L.py[j + 1] - L.py[j], L.pz[j + 1] - L.pz[j]
	local n = math.sqrt(ex * ex + ey * ey + ez * ez)
	if n == 0 then
		return 0, 0, 0
	end
	return ex / n, ey / n, ez / n
end

-- The branch angle of a rail leaving a mount at (x, y) heading (dx, dy) toward (tx, ty):
-- negative to the left, positive to the right, as a follower leaving the mount sees it.
function Geometry.branchAngle(x, y, dx, dy, tx, ty): number
	local vx, vy = tx - x, ty - y
	-- right of the heading is up x heading: (-dy, dx)
	return math.atan2(vx * -dy + vy * dx, vx * dx + vy * dy)
end

return Geometry
