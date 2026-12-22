--!nonstrict
-- Where a display's image goes in grid space. An orientation value is
-- direction * 4 + rotation; the direction is the axis the brick's local Z
-- points along, and rotation is quarter turns about it.

local Geom = {}

-- Axes are 1 = x, 2 = y, 3 = z. A signed axis is { axis, sign }.
local function vec(axis: number, sign: number)
	local v = { 0, 0, 0 }
	v[axis] = sign
	return v
end

local function cross(a, b)
	return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] }
end

local function toSigned(v)
	for i = 1, 3 do
		if v[i] ~= 0 then
			return { i, if v[i] > 0 then 1 else -1 }
		end
	end
	error("zero vector")
end

-- The grid axis each of a brick's local X, Y and Z points along, by orientation value,
-- as measured in game: 1 = x, 2 = y, 3 = z, negative for the negative side.
Geom.AXES = {
	[0] = { 3, -2, 1 },
	{ -2, -3, 1 },
	{ -3, 2, 1 },
	{ 2, 3, 1 },
	{ 3, 2, -1 },
	{ 2, -3, -1 },
	{ -3, -2, -1 },
	{ -2, 3, -1 },
	{ 3, 1, 2 },
	{ 1, -3, 2 },
	{ -3, -1, 2 },
	{ -1, 3, 2 },
	{ 3, -1, -2 },
	{ -1, -3, -2 },
	{ -3, 1, -2 },
	{ 1, 3, -2 },
	{ 1, 2, 3 },
	{ 2, -1, 3 },
	{ -1, -2, 3 },
	{ -2, 1, 3 },
	{ -1, 2, -3 },
	{ 2, 1, -3 },
	{ 1, -2, -3 },
	{ -2, -1, -3 },
}

-- The signed grid axis local axis i (1 to 3) of a brick with this orientation points along.
function Geom.localAxis(orientation: number, i: number)
	local a = Geom.AXES[orientation % 24][i]
	return { math.abs(a), if a > 0 then 1 else -1 }
end

-- Direction enum index of a signed axis: X_Positive = 0, X_Negative = 1, ... Z_Negative = 5.
local function dirOf(sa): number
	return (sa[1] - 1) * 2 + (if sa[2] > 0 then 0 else 1)
end

-- Grid-space half extent of a brick with local half size (x, y, z).
function Geom.orientedHalf(hx: number, hy: number, hz: number, orientation: number)
	local lh = { hx, hy, hz }
	local half = { 0, 0, 0 }
	for i = 1, 3 do
		half[Geom.localAxis(orientation, i)[1]] = lh[i]
	end
	return half
end

-- The facing f (grid axis and side) and the image's right (u) and down (v) axes, from the
-- brick's local half size and orientation. The picture faces the positive side of the
-- brick's thinnest local axis (ties go to Z, then Y), or the negative side with flip set.
-- Up is the brick's local +Z, or its local +X when Z is the thinnest, so it turns with the
-- brick. right = up x look, as in Unreal space.
--
-- Text rides on carrier cubes placed with the carrier orientation, whose local Z points
-- up, on the carrier's face carrierFace: a side face, where text reads upright.
function Geom.frame(lhalf, orientation: number, flip: boolean?)
	local k = 3
	if lhalf[2] < lhalf[k] then
		k = 2
	end
	if lhalf[1] < lhalf[k] then
		k = 1
	end
	local fl = Geom.localAxis(orientation, k)
	local f = { fl[1], if flip then -fl[2] else fl[2] }
	local ul = Geom.localAxis(orientation, if k == 3 then 1 else 3)
	local up = vec(ul[1], ul[2])
	local look = vec(f[1], -f[2])
	local right = cross(up, look)
	local u = toSigned(right)
	local v = { ul[1], -ul[2] }
	local carrier = dirOf(ul) * 4
	local carrierFace
	for i = 1, 3 do
		local a = Geom.localAxis(carrier, i)
		if a[1] == f[1] then
			carrierFace = dirOf({ i, a[2] * f[2] })
		end
	end
	return {
		f = f,
		u = u,
		v = v,
		dir = dirOf(f),
		carrier = carrier,
		carrierFace = carrierFace,
	}
end

-- Sheet layout for a display brick: pixel size p, margins and the face
-- plane. Brick pixels must be an even number of units, so p is the largest
-- even size that fits; with fractional set (text pixels) p is exact and the
-- picture fills the face. lhalf is the brick's local half size { x, y, z }. Returns nil
-- when the pixels would be too small.
function Geom.layout(
	position,
	lhalf,
	orientation: number,
	pw: number,
	ph: number,
	flip: boolean?,
	fractional: boolean?
)
	local half = Geom.orientedHalf(lhalf[1], lhalf[2], lhalf[3], orientation)
	local fr = Geom.frame(lhalf, orientation, flip)
	local fa, ua, va = fr.f[1], fr.u[1], fr.v[1]
	local faceW, faceH = 2 * half[ua], 2 * half[va]
	local p
	if fractional then
		p = math.min(faceW / pw, faceH / ph)
		if p < 0.25 then
			return nil
		end
	else
		p = math.min(faceW // pw, faceH // ph)
		if p % 2 == 1 then
			p -= 1
		end
		if p < 2 then
			return nil
		end
	end
	local pos = { position.x, position.y, position.z }
	return {
		frame = fr,
		p = p,
		fractional = fractional == true,
		pos = pos,
		half = half,
		-- face plane coordinate along the facing axis
		face = pos[fa] + fr.f[2] * half[fa],
		marginU = if fractional then (faceW - pw * p) / 2 else (faceW - pw * p) // 2,
		marginV = if fractional then (faceH - ph * p) / 2 else (faceH - ph * p) // 2,
		w = pw,
		h = ph,
	}
end

local function snap(u: number): number
	return 2 * math.floor(u / 2 + 1e-9)
end

-- For a fractional layout: the even-unit face span (u0, v0, u1, v1) a brick
-- for pixel rectangle (x, y, w, h) covers, and how far the exact top-left
-- corner sits right of and below the span's corner.
function Geom.pixelSpan(L, x: number, y: number, w: number, h: number)
	local eu0, ev0 = L.marginU + x * L.p, L.marginV + y * L.p
	local eu1, ev1 = eu0 + w * L.p, ev0 + h * L.p
	local u0, v0, u1, v1 = snap(eu0), snap(ev0), snap(eu1), snap(ev1)
	if u1 <= u0 then
		u1 = u0 + 2
	end
	if v1 <= v0 then
		v1 = v0 + 2
	end
	return u0, v0, u1, v1, eu0 - u0, ev0 - v0
end

-- Text tiles ride on a 1x1x1 micro brick (2 units) at the tile's top-left
-- corner, rounded to the grid; the text hangs down and right of it, as in
-- heightmap2brz, whose calibration was measured that way. Returns the
-- cube's center and half size, and how far the exact corner sits right of
-- and below the cube's corner (the text offset that corrects the rounding).
function Geom.cornerCube(L, x: number, y: number)
	local eu, ev = L.marginU + x * L.p, L.marginV + y * L.p
	local ua, va = L.frame.u[1], L.frame.v[1]
	local cu = math.clamp(math.floor(eu + 0.5), 0, 2 * L.half[ua] - 2)
	local cv = math.clamp(math.floor(ev + 0.5), 0, 2 * L.half[va] - 2)
	local c, h = Geom.spanBox(L, cu, cv, cu + 2, cv + 2)
	return c, h, eu - cu, ev - cv
end

-- Grid-space center and half size of a 2-unit-deep sheet brick spanning
-- face units [u0, u1) x [v0, v1) (even).
function Geom.spanBox(L, u0: number, v0: number, u1: number, v1: number)
	local fr = L.frame
	local fa, fs = fr.f[1], fr.f[2]
	local ua, us = fr.u[1], fr.u[2]
	local va, vs = fr.v[1], fr.v[2]
	local center = { 0, 0, 0 }
	local half = { 0, 0, 0 }
	center[fa] = L.face + fs
	half[fa] = 1
	center[ua] = L.pos[ua] - us * L.half[ua] + us * (u0 + u1) // 2
	center[va] = L.pos[va] - vs * L.half[va] + vs * (v0 + v1) // 2
	half[ua] = (u1 - u0) // 2
	half[va] = (v1 - v0) // 2
	return center, half
end

-- Grid-space center and half size of the sheet brick for pixel rectangle
-- (x, y, w, h), 2 units deep. Brick pixels use two layers: layer 0 against
-- the face and layer 1 in front of it.
function Geom.rectBox(L, x: number, y: number, w: number, h: number, layer: number?)
	local fr = L.frame
	local fa, fs = fr.f[1], fr.f[2]
	local ua, us = fr.u[1], fr.u[2]
	local va, vs = fr.v[1], fr.v[2]
	local p = L.p
	local center = { 0, 0, 0 }
	local half = { 0, 0, 0 }
	center[fa] = L.face + fs * (1 + 2 * (layer or 0))
	half[fa] = 1
	local du = L.marginU + x * p + w * p // 2
	local dv = L.marginV + y * p + h * p // 2
	-- u runs from the face edge on the -us side
	center[ua] = L.pos[ua] - us * L.half[ua] + us * du
	center[va] = L.pos[va] - vs * L.half[va] + vs * dv
	half[ua] = w * p // 2
	half[va] = h * p // 2
	return center, half
end

-- Inclusive grid-space box of the whole sheet, shrunk by one unit in the
-- plane so bricks that only touch it don't count.
function Geom.sheetBox(L)
	local c, h
	if L.fractional then
		local u0, v0, u1, v1 = Geom.pixelSpan(L, 0, 0, L.w, L.h)
		c, h = Geom.spanBox(L, u0, v0, u1, v1)
	else
		c, h = Geom.rectBox(L, 0, 0, L.w, L.h)
	end
	local fa = L.frame.f[1]
	local mn, mx = { 0, 0, 0 }, { 0, 0, 0 }
	local fs = L.frame.f[2]
	for i = 1, 3 do
		if i == fa then
			-- both brick layers
			local far = c[i] + (if L.fractional then 0 else 2 * fs)
			mn[i], mx[i] = math.min(c[i], far), math.max(c[i], far)
		else
			mn[i], mx[i] = c[i] - h[i] + 1, c[i] + h[i] - 1
		end
	end
	return mn, mx
end

-- Where a grid-space ray (origin o and direction d, as { x, y, z }) meets the picture, in
-- canvas pixels from its top-left corner, and whether it hits the picture. A hit comes at
-- the face from the front. x and y are 0 when the ray doesn't reach the picture's plane;
-- off the picture they say where it meets the plane.
function Geom.toScreen(L, o, d): (number, number, boolean)
	local fr = L.frame
	local fa, fs = fr.f[1], fr.f[2]
	local ua, us = fr.u[1], fr.u[2]
	local va, vs = fr.v[1], fr.v[2]
	-- the picture's front: text sits on the face, brick pixels one layer out
	local plane = L.face + (if L.fractional then 0 else 2 * fs)
	if not (d[fa] * fs < 0) then
		return 0, 0, false
	end
	local t = (plane - o[fa]) / d[fa]
	if not (t >= 0) then
		return 0, 0, false
	end
	local du = (o[ua] + t * d[ua] - (L.pos[ua] - us * L.half[ua])) * us
	local dv = (o[va] + t * d[va] - (L.pos[va] - vs * L.half[va])) * vs
	local x, y = (du - L.marginU) / L.p, (dv - L.marginV) / L.p
	if x ~= x or y ~= y or math.abs(x) == math.huge or math.abs(y) == math.huge then
		return 0, 0, false
	end
	return x, y, x >= 0 and x < L.w and y >= 0 and y < L.h
end

-- Direction enum index of the facing, for TextDisplay.face.
Geom.DIRECTION_NAMES = {
	[0] = "X_Positive",
	[1] = "X_Negative",
	[2] = "Y_Positive",
	[3] = "Y_Negative",
	[4] = "Z_Positive",
	[5] = "Z_Negative",
}

return Geom
