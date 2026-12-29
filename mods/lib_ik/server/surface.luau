--!nonstrict
-- Finds what a robot can stand on: floors, walls, and ceilings, whichever way is up for it.

local Surface = {}

-- side is set on ground that is narrower than the robot stands: the way around the legs on the
-- other side, for a foot that steps there. along is the way that it keeps from those, on the
-- ground.
export type Spot = { at: Vector3, normal: Vector3, side: Vector3?, along: Vector3? }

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
-- or on what is below. Nil when both are out of reach.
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
	return Surface.cast(at + off, -up, ride + 70 * size)
end

-- Where it can stand when there is nothing: on the side of an edge that is behind it, or under it.
function Surface.edge(at: Vector3, up: Vector3, off: Vector3, ride: number, size: number): Spot?
	local far = off:Len()
	if far < 1 then
		return nil
	end
	local out, over = off / far, at + off
	for _, deep in { ride + 14 * size, ride + 55 * size } do
		local side = Surface.cast(over - up * deep, -out, far)
		if side then
			return side
		end
	end
	return Surface.cast(at + off * 0.5 - up * (ride + 110 * size), up, 100 * size)
end

-- The same for a robot that can't climb, from where its body is now to where the foot should be: on
-- the ground there, or before the wall that is in the way. shares are the parts of the way there
-- that it looks at.
function Surface.ground(
	from: Vector3,
	to: Vector3,
	ride: number,
	size: number,
	shares: { number }
): Spot?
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
	for _, share in shares do
		local floor = Surface.cast(from + out * (free * share), Vector3(0, 0, -1), ride + 70 * size)
		if floor and floor.normal.z >= Surface.GENTLE then
			return floor
		end
	end
	return nil
end

-- Where a foot can stand on ground that is narrower than the robot stands, like a beam or a rope.
-- line is the point above the middle line of the body, level with that, and aside is how far from
-- there the foot would be. level is how far below that the other feet are. Feet from both sides
-- keep this far apart along the ground: this one goes the way of along.
function Surface.inward(
	line: Vector3,
	up: Vector3,
	aside: Vector3,
	along: Vector3,
	level: number,
	apart: number,
	ride: number,
	size: number
): Spot?
	local wide = aside:Len()
	if wide < 1 then
		return nil
	end
	local far, out = ride + 70 * size, aside / wide
	local under = Surface.cast(line, -up, far)
	if under then
		level = (line - under.at):Dot(up)
	end
	-- the edge on its side, and a little farther in
	local edge = Surface.cast(line + aside - up * (level + 2 * size), -out, wide * 2)
	local at, inside = if under then 0 else nil, 0
	if edge then
		inside = (edge.at - line):Dot(out)
		at = if under then math.max(inside - 5 * size, 0) else inside - 5 * size
	end
	if not at then
		return nil
	end
	local on = math.sqrt(math.max(apart * apart - 4 * math.max(at, 0) ^ 2, 0)) / 2
	local spot = Surface.cast(line + out * at + along * on, -up, far)
		or under
		or Surface.cast(line + out * (inside - size), -up, far)
	if spot then
		spot.side, spot.along = out * apart, along
	end
	return spot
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
