--!strict

local Gun = assert(Content.Weapon.Get("example_teleport_gun:teleport_gun"))

-- The shot's speed and lifetime, from base:projectiles/pistol: it flies
-- 11,000 units a second for 2.5 seconds (10 units = 1 stud).
local SPEED = 11000
local RANGE = SPEED * 2.5

-- A character's collision capsule at scale 1, measured in game, and a little
-- room to spare.
local RADIUS = 16
local HALF_HEIGHT = 26
local MARGIN = 4

-- What a shot can land on. The shot starts at the shooter's eye, inside their
-- own capsule, so the first NEAR units skip characters.
local WORLD = Enum.TraceTarget.Brick
	+ Enum.TraceTarget.PhysicsBody
	+ Enum.TraceTarget.WorldDynamic
	+ Enum.TraceTarget.WorldStatic
local CHARACTERS = Enum.TraceTarget.Player1
	+ Enum.TraceTarget.Player2
	+ Enum.TraceTarget.Player3
	+ Enum.TraceTarget.Player4
local NEAR = 60

-- Where the shot lands on its straight line, and how far away, or nil.
local function landing(start: Vector3, direction: Vector3, scale: number): (TraceHit?, number)
	local near = NEAR * scale
	local hit = Game.Raycast(start, direction, near, nil, WORLD)
	if hit then
		return hit, hit.distance
	end
	hit = Game.Raycast(start + direction * near, direction, RANGE - near, nil, WORLD + CHARACTERS)
	return hit, if hit then near + hit.distance else 0
end

-- Whether a capsule centered at position would touch anything but the shooter.
local function isFree(position: Vector3, character: Character, scale: number): boolean
	local extent = Vector3(RADIUS, RADIUS, HALF_HEIGHT) * scale
	for _, overlap in Game.OverlapBox(position, extent, nil, WORLD + CHARACTERS) do
		if overlap.entity ~= character then
			return false
		end
	end
	return true
end

-- Lifts a spot so the capsule's bottom clears the floor under it, like a
-- shot that hits a wall near the ground.
local function standUp(position: Vector3, scale: number): Vector3
	local clearance = (HALF_HEIGHT + MARGIN) * scale
	local floor = Game.Raycast(position, Vector3(0, 0, -1), clearance, nil, WORLD)
	if floor then
		return Vector3(position.x, position.y, floor.position.z + clearance)
	end
	return position
end

-- Where to put the character so its capsule rests against the surface the
-- shot hit, or nil when there's no room. The capsule reaches RADIUS sideways
-- and HALF_HEIGHT up and down, so how far its center sits from the surface
-- depends on how steep the surface is. When that spot is blocked (a corner, a
-- low ceiling), it steps back along the shot.
local function destination(hit: TraceHit, direction: Vector3, character: Character): Vector3?
	local scale = character.scale
	local normal = hit.normal
	local reach = RADIUS + (HALF_HEIGHT - RADIUS) * math.abs(normal.z)
	local center = hit.position + normal * ((reach + MARGIN) * scale)
	for step = 0, 5 do
		local position = standUp(center - direction * (step * RADIUS * scale), scale)
		if isFree(position, character, scale) then
			return position
		end
	end
	return nil
end

local function teleport(character: Character, position: Vector3)
	if not character.alive or character.dead then
		return
	end
	character.transform = Transform(position, character.transform.rotation)
	character.velocity = Vector3(0, 0, 0)
end

-- The server hears about every shot. A player's shot is simulated on their
-- own client, so the server traces the same straight line itself, then moves
-- the shooter when the shot would arrive. The event's start may come from the
-- shooter's client, and a made-up one would teleport them anywhere, so the
-- trace starts at the character's eye as the server sees it. The direction is
-- made unit length, so a longer one can't stretch the range.
Gun.Fired:Observe(function(ev)
	local character = ev.character
	if not character then
		return
	end
	local direction = ev.direction:Normalized()
	local hit, distance = landing(character.eyePosition, direction, character.scale)
	if not hit then
		return
	end
	local position = destination(hit, direction, character)
	if not position then
		if character.player then
			character.player:Message("No room to teleport there.")
		end
		return
	end
	task.delay(distance / SPEED, teleport, character, position)
end)
