--!nonstrict
-- Finds what a robot can stand on: floors, walls, and ceilings, whichever way is up for it.

local Surface = {}

export type Spot = { at: Vector3, normal: Vector3 }

-- how far around its body a robot of size 1 feels for surfaces
local REACH = 210
-- how much more the surface that it walks toward counts than those beside it
local EAGER = 5

-- a robot that can't climb stands on anything that points up at least this much: a slope of 60
-- degrees
Surface.GENTLE = 0.5

-- The first thing on the way from a point: bricks that are part of the world, its terrain, and its
-- plate.
function Surface.cast(from: Vector3, way: Vector3, far: number): Spot?
	local brick = Game.globalGrid:Raycast(from, way, far)
	local land = Game.Raycast(
		from,
		way,
		if brick then brick.distance else far,
		nil,
		Enum.TraceTarget.WorldStatic
	)
	local hit = land or brick
	return if hit then { at = hit.position, normal = hit.normal } else nil
end

-- Where the robot feels: straight down, all around, and halfway between.
local WAYS = { Vector3(0, 0, -1) }
for i = 0, 7 do
	local a = math.rad(i * 45)
	table.insert(WAYS, Vector3(math.cos(a), math.sin(a), 0))
	table.insert(WAYS, Vector3(math.cos(a), math.sin(a), -1):Normalized())
end

export type Feel = {
	-- the way that is up here, or nil when nothing is near
	up: Vector3?,
	-- how far the body has to move to keep off what is around it
	push: Vector3,
	-- the nearest thing that it feels
	near: Vector3?,
}

-- Feels around a body. room gives how close a surface may get in a direction, in the body's own
-- directions. going is where it walks, also in its own directions, at most 1 long. Without climbs,
-- up only goes by what isn't steep.
function Surface.feel(
	at: Vector3,
	turned: Quat,
	going: Vector3,
	size: number,
	room: (Vector3) -> number,
	climbs: boolean
): Feel
	local reach = REACH * size
	local up, push = Vector3(0, 0, 0), Vector3(0, 0, 0)
	local near, least = nil, reach
	for _, own in WAYS do
		local way = turned:Rotate(own)
		local hit = Surface.cast(at, way, reach)
		if hit then
			local d = hit.at:Dist(at)
			if d < least then
				near, least = hit.at, d
			end
			local w = (1 - d / reach) ^ 2
			local eager = hit.normal * (w * EAGER * math.max(0, own:Dot(going)))
			if climbs then
				up += (hit.normal - way) * w + eager
			elseif hit.normal.z >= Surface.GENTLE then
				up += hit.normal * w + eager
			end
			local short = room(own) - d
			if short > push:Len() then
				push = way * -short
			end
		end
	end
	return { up = if up:Len() > 0.05 then up:Normalized() else nil, push = push, near = near }
end

-- Where a foot can stand when it should be off to a side of the body: on what is in the way there,
-- on what is below, on the side of an edge that is behind it, or under it. Nil when all of that is
-- out of reach.
function Surface.place(at: Vector3, up: Vector3, off: Vector3, ride: number, size: number): Spot?
	local far = off:Len()
	if far < 1 then
		return Surface.cast(at, -up, ride + 70 * size)
	end
	local out = off / far
	local wall = Surface.cast(at, out, far + 12 * size)
	if wall then
		return wall
	end
	local over = at + off
	local floor = Surface.cast(over, -up, ride + 70 * size)
	if floor then
		return floor
	end
	for _, deep in { ride + 14 * size, ride + 55 * size } do
		local side = Surface.cast(over - up * deep, -out, far)
		if side then
			return side
		end
	end
	return Surface.cast(at + off * 0.5 - up * (ride + 110 * size), up, 100 * size)
end

-- The same for a robot that can't climb, from where its body is now to where the foot should be: on
-- the ground there, or before the wall that is in the way.
function Surface.ground(from: Vector3, to: Vector3, ride: number, size: number): Spot?
	local way = to - from
	local far = way:Len()
	if far < 1 then
		way, far = Vector3(1, 0, 0), 1
	end
	local out = way / far
	local wall = Surface.cast(from, out, far + 12 * size)
	if wall and wall.normal.z >= Surface.GENTLE then
		return wall
	end
	local free = if wall then math.max(wall.at:Dist(from) - 12 * size, 0) else far
	for _, share in { 1, 0.75, 0.5, 0.25 } do
		local floor = Surface.cast(from + out * (free * share), Vector3(0, 0, -1), ride + 70 * size)
		if floor and floor.normal.z >= Surface.GENTLE then
			return floor
		end
	end
	return nil
end

-- How steeply a leg reaches up a wall that is close, from the least to the most.
local STEEP = {}
for _, a in { 15, 28, 40, 50, 59, 67 } do
	table.insert(STEEP, { math.cos(math.rad(a)), math.sin(math.rad(a)) })
end

-- how much farther than on open ground a leg stretches to a wall
local STRETCH = 1.5

-- Where a foot holds on to a wall beside the body. When that is close, it is so high up that the
-- leg is still stretched out. Nil without a wall in reach.
function Surface.brace(at: Vector3, up: Vector3, off: Vector3): Spot?
	local want = off:Len()
	if want < 1 then
		return nil
	end
	local out = off / want
	local wall = Surface.cast(at, out, want * STRETCH)
	if not wall then
		return nil
	end
	want *= 1.15
	local best, least = wall, math.abs(wall.at:Dist(at) - want)
	if wall.at:Dist(at) > want then
		return wall
	end
	for _, way in STEEP do
		local hit = Surface.cast(at, out * way[1] + up * way[2], want * 1.3)
		local miss = if hit then math.abs(hit.at:Dist(at) - want) else math.huge
		if hit and miss < least then
			best, least = hit, miss
		elseif miss > least then
			break
		end
	end
	return best
end

return Surface
