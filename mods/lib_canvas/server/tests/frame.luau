--!nonstrict
-- Checks of where a display's picture goes, on displays placed high above the world: the
-- brick axes of every orientation against the game's, the face and up of a display at each
-- orientation, Flip Side, the text tiles' facing, and Canvas World to Screen.

local Geom = require("../geom")
local Display = require("../display")
local Test = require("@lib_helpers/server/test")

local Z = 66000
local X0, Y0 = 100000, 0
local AREA_MIN = Vector3i(X0 - 200, Y0 - 200, Z - 200)
local AREA_MAX = Vector3i(X0 + 3000, Y0 + 1200, Z + 200)
local RED = 0xff0000
local AXIS = { "X", "Y", "Z" }

local function clearArea()
	for _, b in Game.globalGrid:InBox(AREA_MIN, AREA_MAX, 0) do
		b:Delete()
	end
end

local function signedName(sa): string
	return (if sa[2] > 0 then "+" else "-") .. AXIS[sa[1]]
end

local function vecOf(sa)
	local v = { 0, 0, 0 }
	v[sa[1]] = sa[2]
	return v
end

local function cross(a, b)
	return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] }
end

local function signedOf(v)
	for i = 1, 3 do
		if v[i] ~= 0 then
			return { i, if v[i] > 0 then 1 else -1 }
		end
	end
	error("zero vector")
end

-- The grid axis each local axis of a brick at orientation o points along, as the game
-- places it: a triangle corner wedge with three different half sizes shows each local
-- axis by its size in the grid box, and the side by its sloped face's normal.
local PROBE_HALF = { 4, 8, 12 }
local function measureAxes(o: number, at: Vector3i)
	local g = Game.globalGrid
	local b = Builder()
	b.asset = Test.asset("PB_DefaultMicroWedgeTriangleCorner")
	b.grid = g
	b.size = Vector3i(PROBE_HALF[1], PROBE_HALF[2], PROBE_HALF[3])
	local brick = assert(b:Place(at, Enum.Orientation[o]), "place probe")
	local p = { at.x, at.y, at.z }
	local half = {}
	for a = 1, 3 do
		local function any(e: number): boolean
			local q = table.clone(p)
			q[a] += e
			local v = Vector3i(q[1], q[2], q[3])
			return g:AnyInBox(v, v)
		end
		half[a] = if any(10) then 12 elseif any(6) then 8 else 4
	end
	local normal
	local c = Vector3(at.x, at.y, at.z)
	for sx = -1, 1, 2 do
		for sy = -1, 1, 2 do
			for sz = -1, 1, 2 do
				local d = Vector3(sx, sy, sz)
				local hit = g:Raycast(c + d * 100, d * -1, 1000)
				local n = hit and hit.normal
				if n and math.abs(n.x) > 0.1 and math.abs(n.y) > 0.1 and math.abs(n.z) > 0.1 then
					normal = { n.x, n.y, n.z }
				end
			end
		end
	end
	brick:Delete()
	assert(normal, "no sloped face found")
	-- at Z_Positive_0 the sloped face's normal is +X +Y +Z
	local axes = {}
	for i, h in PROBE_HALF do
		for a = 1, 3 do
			if half[a] == h then
				axes[i] = { a, if normal[a] > 0 then 1 else -1 }
			end
		end
	end
	return axes
end

-- What a display at orientation o with thin local axis k should show, from the game's axes:
-- the facing, up, and right, as signed grid axes.
local function expected(axes, k: number, flip: boolean)
	local f = { axes[k][1], if flip then -axes[k][2] else axes[k][2] }
	local up = axes[if k == 3 then 1 else 3]
	local look = vecOf({ f[1], -f[2] })
	local right = signedOf(cross(vecOf(up), look))
	return f, up, right
end

-- Local half sizes with each local axis the thinnest.
local THIN = {
	[1] = Vector3i(2, 16, 12),
	[2] = Vector3i(16, 2, 12),
	[3] = Vector3i(16, 12, 2),
}

-- Waits until something holds, or for some seconds: a busy server takes longer.
local function settle(holds)
	local stop = os.clock() + 8
	while not holds() and os.clock() < stop do
		task.wait()
	end
end

-- Whether the picture of a case shows: its red pixel, or its first tile of text.
local function drawn(c): boolean
	local s = Display.debugState(c.d)
	if c.mode ~= "bricks" then
		local tile = s.tiles[1]
		return tile ~= nil and tile.brick.alive
	end
	for _, e in s.bricks do
		if e.rgb == RED and e.brick.alive then
			return true
		end
	end
	return false
end

return function(T)
	local describe, it, expect, check = T.describe, T.it, T.expect, T.check

	local measured = {}
	describe("orientation", function()
		it("the brick axes of all 24 orientations match the game's", function()
			clearArea()
			local bad = {}
			for o = 0, 23 do
				local axes = measureAxes(o, Vector3i(X0 + o * 40, Y0 - 100, Z))
				measured[o] = axes
				for i = 1, 3 do
					local want = Geom.localAxis(o, i)
					if want[1] ~= axes[i][1] or want[2] ~= axes[i][2] then
						table.insert(
							bad,
							`{Enum.Orientation[o].name} local {AXIS[i]}: `
								.. `game {signedName(axes[i])}, table {signedName(want)}`
						)
					end
				end
			end
			expect(table.concat(bad, "; ")).toBe("")
		end)
		it("orientedHalf puts each local size on its grid axis", function()
			for o = 0, 23 do
				local h = Geom.orientedHalf(2, 16, 12, o)
				local axes = measured[o] or {}
				local want = { 0, 0, 0 }
				for i, s in { 2, 16, 12 } do
					if axes[i] then
						want[axes[i][1]] = s
					end
				end
				expect(table.concat(h, ",")).toBe(table.concat(want, ","))
			end
		end)
	end)

	T.spawn(function()
		if not measured[23] then
			check("frames", false, "the orientation measurement failed")
			return
		end
		-- every orientation with each local axis the thinnest, Flip Side with thin local Y,
		-- and text tiles with thin local Y and Z
		local cases = {}
		local function add(o: number, k: number, flip: boolean, mode: string, row: number)
			local at = Vector3i(X0 + o * 100, Y0 + row * 100, Z)
			local d = Display.Create({
				position = at,
				size = THIN[k],
				orientation = Enum.Orientation[o],
				mode = mode,
				width = 4,
				height = 3,
				background = "#000000",
				flip = flip,
			})
			table.insert(cases, { o = o, k = k, flip = flip, mode = mode, d = d, at = at })
			if d then
				d.fillStyle = "#ff0000"
				d:fillRect(0, 0, 1, 1)
			end
		end
		for o = 0, 23 do
			add(o, 1, false, "bricks", 0)
			add(o, 2, false, "bricks", 1)
			add(o, 3, false, "bricks", 2)
			add(o, 2, true, "bricks", 3)
			add(o, 3, true, "bricks", 4)
			add(o, 2, false, "text", 5)
			add(o, 3, false, "text", 6)
		end
		for _, c in cases do
			if c.d then
				c.d:waitReady(10)
			end
		end
		settle(function()
			for _, c in cases do
				if c.d and c.d.ready and not drawn(c) then
					return false
				end
			end
			return true
		end)
		local bad = {}
		local textBad = {}
		for _, c in cases do
			local name =
				`{Enum.Orientation[c.o].name} thin {AXIS[c.k]}{if c.flip then " flipped" else ""}`
			local f, up, right = expected(measured[c.o], c.k, c.flip)
			if not (c.d and c.d.ready) then
				table.insert(
					bad,
					name .. ": not ready (" .. (c.d and c.d:diagnose() or "nil") .. ")"
				)
				continue
			end
			local s = Display.debugState(c.d)
			local L = s.L
			local frameText = `face {signedName(L.frame.f)} down {signedName(L.frame.v)}`
			local wantText = `face {signedName(f)} down {signedName({ up[1], -up[2] })}`
			if frameText ~= wantText then
				table.insert(bad, `{name}: {frameText}, want {wantText}`)
			end
			-- the top-left pixel (bricks) or the first text tile's cube sits in front of the
			-- face, toward the top and the left
			local where
			if c.mode == "bricks" then
				for _, e in s.bricks do
					if e.rgb == RED and e.brick.alive then
						where = e.brick.position
					end
				end
			else
				local tile = s.tiles[1]
				where = tile and tile.brick.alive and tile.brick.position
				if tile then
					local co = tile.brick.orientation.value
					local face = tile.td.face.value
					local faceAxis = Geom.localAxis(co, face // 2 + 1)
					local faceSide = if face % 2 == 0 then faceAxis[2] else -faceAxis[2]
					local carrierUp = measured[co][3]
					if
						carrierUp[1] ~= up[1]
						or carrierUp[2] ~= up[2]
						or faceAxis[1] ~= f[1]
						or faceSide ~= f[2]
					then
						table.insert(
							textBad,
							`{name}: tile up {signedName(carrierUp)} face `
								.. `{signedName({ faceAxis[1], faceSide })}, want up `
								.. `{signedName(up)} face {signedName(f)}`
						)
					end
				end
			end
			if not where then
				table.insert(bad, name .. ": no top-left pixel")
				continue
			end
			local delta = { where.x - c.at.x, where.y - c.at.y, where.z - c.at.z }
			if
				not (
					delta[f[1]] * f[2] > 0
					and delta[up[1]] * up[2] > 0
					and delta[right[1]] * right[2] < 0
				)
			then
				table.insert(
					bad,
					`{name} ({c.mode}): top-left at `
						.. `{delta[1]},{delta[2]},{delta[3]} from the center`
				)
			end
		end
		check("face and up of every orientation", #bad == 0, table.concat(bad, "; "))
		check(
			"text tiles face and turn with the display",
			#textBad == 0,
			table.concat(textBad, "; ")
		)
		for _, c in cases do
			if c.d then
				c.d:destroy()
			end
		end

		-- Canvas World to Screen on a Z_Positive_0 display facing +Y: 8 by 6 pixels of 4 units,
		-- right along +X and down along -Z, the face at y + 2
		local at = Vector3i(X0, Y0 + 900, Z)
		local function make(mode: string, grid: any?, pos: Vector3i?)
			return Display.Create({
				grid = grid,
				position = pos or at,
				size = Vector3i(16, 2, 12),
				mode = mode,
				width = 8,
				height = 6,
			})
		end
		local bricks = make("bricks")
		local text = make("text", nil, Vector3i(X0 + 100, Y0 + 900, Z))
		local d = assert(bricks, "place a display")
		assert(text, "place a text display")
		d:waitReady(10)
		text:waitReady(10)
		-- a grid-space point on the picture at pixel (x, y), in front of the face by out units
		local function onPicture(origin: Vector3i, x: number, y: number, depth: number)
			return Vector3(origin.x - 16 + x * 4, origin.y + 2 + depth, origin.z + 12 - y * 4)
		end
		local function ray(h, target: Vector3, from: Vector3)
			return h:worldToScreen(from, target - from)
		end
		local function near(a: number, b: number): boolean
			return math.abs(a - b) < 1e-6
		end
		local cases2 = {
			{ "center", 4, 3, Vector3(0, 50, 0), true },
			{ "top-left corner", 0.25, 0.25, Vector3(0, 30, 0), true },
			{ "bottom-right corner", 7.75, 5.75, Vector3(0, 30, 0), true },
			{ "from the side", 2.5, 1.5, Vector3(30, 40, -20), true },
			{ "a miss off the right", 10, 3, Vector3(0, 30, 0), false },
			{ "a miss above", 4, -1, Vector3(5, 30, 5), false },
		}
		for _, cs in cases2 do
			local x, y, hit =
				ray(d, onPicture(at, cs[2], cs[3], 2), onPicture(at, cs[2], cs[3], 2) + cs[4])
			check(
				"world to screen, bricks: " .. cs[1],
				near(x, cs[2]) and near(y, cs[3]) and hit == cs[5],
				`{x}, {y}, {hit}`
			)
		end
		local tat = Vector3i(X0 + 100, Y0 + 900, Z)
		local tx, ty, thit = ray(
			text,
			onPicture(tat, 1.5, 4.5, 0),
			onPicture(tat, 1.5, 4.5, 0) + Vector3(-10, 40, 3)
		)
		check(
			"world to screen, text: off center",
			near(tx, 1.5) and near(ty, 4.5) and thit,
			`{tx}, {ty}, {thit}`
		)
		local front = onPicture(at, 4, 3, 30)
		local ax, ay, ahit = d:worldToScreen(front, Vector3(0, 1, 0))
		check(
			"world to screen: a ray pointing away",
			ax == 0 and ay == 0 and not ahit,
			`{ax}, {ay}, {ahit}`
		)
		local behind = onPicture(at, 4, 3, -30)
		local bx, by, bhit = d:worldToScreen(behind, Vector3(0, 1, 0))
		check(
			"world to screen: a ray from behind",
			bx == 0 and by == 0 and not bhit,
			`{bx}, {by}, {bhit}`
		)
		local px, py, phit = d:worldToScreen(front, Vector3(1, 0, 0))
		check(
			"world to screen: a ray along the face",
			px == 0 and py == 0 and not phit,
			`{px}, {py}, {phit}`
		)

		-- the gate, wired to the bricks display
		local rig = Test.rig(Z)
		local gate = rig.place("lib_canvas:canvas_world_to_screen_gate", X0 + 300, Y0 + 900)
		rig.wire(d.component, "Canvas", gate, "Canvas")
		local pulse = rig.trigger(gate, X0 + 340, Y0 + 900)
		local target = onPicture(at, 6.5, 0.75, 2)
		gate.Origin = target + Vector3(-3, 20, 4)
		gate.Direction = Vector3(3, -20, -4)
		pulse:Exec()
		settle(function()
			return gate.Hit == true
		end)
		check(
			"the World to Screen gate",
			near(gate.X, 6.5) and near(gate.Y, 0.75) and gate.Hit == true and gate.Failed == false,
			`{gate.X}, {gate.Y}, {gate.Hit}, failed {gate.Failed}, wires {rig.wires} {table.concat(
				rig.fails,
				"; "
			)}`
		)
		gate.Direction = Vector3(0, 1, 0)
		pulse:Exec()
		settle(function()
			return gate.Hit == false
		end)
		check(
			"the gate: a ray pointing away",
			gate.Hit == false and gate.X == 0,
			`{gate.X}, {gate.Hit}`
		)
		d:destroy()
		text:destroy()

		-- a display on a dynamic grid turned about all three axes, at X_Negative_90
		local rot = Quat.FromAxisAngle(Vector3(1, 2, 3):Normalized(), 0.7)
		local grid = Game.SpawnEntity(
			Content.Entity.Get("Entity_DynamicBrickGrid"),
			Transform(Vector3(X0 + 1000, Y0 + 600, Z), rot),
			true
		)
		if not grid then
			check("world to screen on a turned grid", false, "couldn't spawn a dynamic grid")
			clearArea()
			return
		end
		local o = Enum.Orientation.X_Negative_90.value
		local gd = Display.Create({
			grid = grid,
			position = Vector3i(0, 0, 0),
			size = Vector3i(16, 2, 12),
			orientation = Enum.Orientation[o],
			mode = "bricks",
			width = 8,
			height = 6,
		})
		if gd then
			gd:waitReady(10)
			local f, up, right = expected(measured[o], 2, false)
			-- grid-space point on the picture at pixel (5.5, 2.25), 2 units in front of the face
			local p = { 0, 0, 0 }
			p[f[1]] = f[2] * (2 + 2)
			p[right[1]] = right[2] * (5.5 * 4 - 16)
			p[up[1]] = up[2] * (12 - 2.25 * 4)
			local target2 = Vector3(p[1], p[2], p[3])
			local off = { 3, -2, 5 }
			off[f[1]] = f[2] * 40
			local from = target2 + Vector3(off[1], off[2], off[3])
			local wFrom, wTarget = grid:ToWorld(from), grid:ToWorld(target2)
			local gx, gy, ghit = gd:worldToScreen(wFrom, wTarget - wFrom)
			check(
				"world to screen on a turned grid",
				ghit
					and math.abs(gx - 5.5) < 1e-3
					and math.abs(gy - 2.25) < 1e-3
					and wFrom:Dist(from) > 100,
				`{gx}, {gy}, {ghit}`
			)
			gd:destroy()
		else
			check("world to screen on a turned grid", false, "couldn't place the display")
		end
		pcall(function()
			grid:Delete()
		end)
		clearArea()
	end)
end
