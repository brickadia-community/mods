--!nonstrict
-- Checks that walkers cross beams that are narrower than they stand, straight ahead and to the
-- side: no foot hangs or misses the beam, the feet don't end up in one spot, and the legs don't
-- cross. It builds high up, needs an area of 1800 by 7200 units there, and takes a
-- minute, so run it from a task in the Luau console:
-- task.spawn(function() print(require("@lib_ik/server/tests/beams")(Vector3(0, 6000, 3000))) end)

local Ik = require("../ik")
local Pack = require("../pack")
local Shape = require("../shape")

local KINDS = { "walker", "small", "biped", "walker_rigid", "small_rigid", "biped_rigid" }
local WIDE = { 10, 20, 40 }
local LONG = 1000
-- how far off the middle of the beam it starts when it goes to the side
local OFF = 14

-- Places a block with its top at a point.
local function block(at: Vector3, x: number, y: number): Brick
	local builder = Builder()
	builder.asset = Content.BrickAsset.Get("PB_DefaultMicroBrick")
	builder.grid = Game.globalGrid
	builder.size = Vector3i(x // 2, y // 2, 5)
	local place = Vector3i(math.round(at.x), math.round(at.y), math.round(at.z) - 5)
	local brick = assert(builder:Place(place, Enum.Orientation.Z_Positive_0), "no room for a beam")
	return brick
end

-- How many pairs of its legs cross, seen from above.
local function crossed(w: any): number
	local count, feet = 0, {}
	for i in w.legs do
		local own = w.turned:Unrotate(w:tip(i) - w.at)
		feet[i] = Vector2(own.x, own.y)
	end
	for i, leg in w.kind.legs do
		for j = i + 1, #feet do
			local other = w.kind.legs[j]
			count += if Ik.cross(leg.hip, feet[i], other.hip, feet[j]) then 1 else 0
		end
	end
	return count
end

-- How far apart the two closest feet are that stand.
local function apart(w: any): number
	local least = math.huge
	for i, foot in w.feet do
		for j = i + 1, #w.feet do
			local other = w.feet[j]
			if not (foot.began or other.began or foot.hangs or other.hangs) then
				least = math.min(least, foot.at:Dist(other.at))
			end
		end
	end
	return least
end

local function check(
	id: string,
	at: Vector3,
	wide: number,
	climbs: boolean,
	strafes: boolean
): string
	local kind = table.clone(Shape[string.gsub(id, "_rigid", "")])
	kind.prefab = `lib_ik:prefabs/{id}`
	local from = at + Vector3(-LONG / 2 - 200, if strafes then OFF else 0, 0)
	local w = assert(Pack.add(from, if strafes then -90 else 0, kind), "no walker")
	local function go(pace: number)
		w.gate[if strafes then "Strafe" else "Forward"] = pace
	end
	w.gate.CanClimb = climbs
	task.wait(1.5)
	go(1)
	local ticks, hangs, miss, cross, near = 0, 0, 0, 0, math.huge
	local start, stood = os.clock(), false
	while w.at.x < at.x + LONG / 2 do
		task.wait()
		assert(w:alive() and w.at.z > at.z, "it falls")
		assert(os.clock() - start < 25, "it gets stuck")
		-- some of its feet still stand beside the beam near its ends
		if math.abs(w.at.x - at.x) > LONG * 0.3 then
			continue
		end
		if not stood and w.at.x > at.x then
			-- it stops on the way, and stands there without a step
			stood = true
			go(0)
			task.wait(2)
			for _, foot in w.feet do
				assert(not foot.began, "it can't stand still")
			end
			near = math.min(near, apart(w))
			go(1)
		end
		ticks += 1
		cross += crossed(w)
		near = math.min(near, apart(w))
		for i, foot in w.feet do
			hangs += if foot.hangs then 1 else 0
			if not foot.began then
				local aside = math.abs(w:tip(i).y - at.y) - wide / 2
				miss = math.max(miss, aside)
			end
		end
	end
	local result = string.format(
		"%d%% hang, feet %.0f apart, %.0f beside it, %.2f cross",
		100 * hangs / ticks / #w.feet,
		near,
		math.max(miss, 0),
		cross / ticks
	)
	w:delete()
	-- loose legs swing a little after a step
	local most = if string.find(id, "_rigid") then 6 else 12
	assert(hangs == 0 and near > 4 and miss < most and cross / ticks < 0.05, result)
	return result
end

return function(at: Vector3?): string
	local from = at or Vector3(0, 0, 3000)
	local lines, left, bricks = {}, 0, {}
	for turn, how in { { true, false }, { false, false }, { true, true }, { false, true } } do
		local climbs, strafes = how[1], how[2]
		for n, wide in WIDE do
			for k, id in KINDS do
				local place = from + Vector3(0, ((n - 1) * #KINDS + k) * 400, 0)
				if turn == 1 then
					local far = Vector3(LONG / 2 + 200, 0, 0)
					table.insert(bricks, block(place, LONG, wide))
					table.insert(bricks, block(place - far, 400, 380))
					table.insert(bricks, block(place + far, 400, 380))
				end
				left += 1
				task.spawn(function()
					local ok, result = pcall(check, id, place, wide, climbs, strafes)
					local way = if strafes then ", to the side" else ""
					way ..= if climbs then "" else ", can't climb"
					local said = if ok then "ok" else "FAILED"
					table.insert(lines, `{id} on {wide}{way} {said}, {result}`)
					left -= 1
				end)
			end
		end
		while left > 0 do
			task.wait()
		end
	end
	for _, brick in bricks do
		brick:Delete()
	end
	table.sort(lines)
	return table.concat(lines, "\n")
end
