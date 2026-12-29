--!nonstrict
-- Checks real arms high above the world: loose and rigid ones, with and without a hand. It takes
-- half a minute, so run it from a task in the Luau console:
-- task.spawn(function() print(require("@lib_ik/server/tests/arm")()) end)

local Pack = require("../pack")

local UP = Vector3(0, 0, 1)
-- how many goals each arm goes to
local GOALS = 12

local function random(rand: (number, number) -> number): Vector3
	local v = Vector3(rand(-1, 1), rand(-1, 1), rand(-1, 1))
	return if v:Len() > 0.1 and v:Len() < 1 then v:Normalized() else random(rand)
end

-- How far the hand is from facing against a normal, in degrees.
local function facing(arm: any, normal: Vector3): number
	local _, way = arm:hand()
	return math.deg(math.acos(math.clamp(-way:Dot(normal), -1, 1)))
end

-- Watches an arm for some seconds: the farthest that the hand was from its goal, and the most that
-- it moved in a tick relative to the base.
local function watch(arm: any, seconds: number, each: ((number) -> ())?): (number, number)
	local far, jump, last = 0, 0, nil
	local start = os.clock()
	while os.clock() - start < seconds do
		if each then
			each(os.clock() - start)
		end
		task.wait()
		local at = arm.base:ToLocal((arm:hand()))
		if last then
			jump = math.max(jump, at:Dist(last))
		end
		last = at
		far = math.max(far, arm.away)
	end
	return far, jump
end

local function wait(seconds: number, done: () -> boolean): boolean
	local by = os.clock() + seconds
	while os.clock() < by do
		if done() then
			return true
		end
		task.wait()
	end
	return false
end

-- Runs all checks on one arm, and returns what it measured.
local function check(prefab: string, at: Vector3, hand: boolean): string
	local arm = assert(Pack.addArm(at, 30, prefab), "no arm")
	local gate, base = arm.gate, arm.base
	-- the block that the prefab's hand goes to
	for _, grid in arm.spawned.entities do
		if grid ~= base and #grid:Bricks() == 2 then
			grid:Delete()
		end
	end
	if not hand then
		arm.limbs[3].grid:Delete()
		assert(
			wait(1, function()
				return #arm.limbs == 2
			end),
			"it still has a hand"
		)
	end
	local long = 0
	for _, limb in arm.limbs do
		long += limb.long
	end
	local shoulder = arm:place()
	local seed = 11
	local function rand(low: number, high: number): number
		seed = (seed * 16807) % 2147483647
		return low + (high - low) * seed / 2147483647
	end

	-- where a wrist gets to
	local upper, lower = arm.limbs[1].long, arm.limbs[2].long
	local palm = if hand then arm.limbs[3].long else 0
	local near = math.max(math.abs(upper - lower) + 0.5, math.min(upper, lower) * 0.3)
	local function reaches(goal: Vector3, normal: Vector3): boolean
		local d = (goal + normal * palm - shoulder):Len()
		return d > near and d < upper + lower - 0.5
	end

	local off, tilted, slow = 0, 0, 0
	for _ = 1, GOALS do
		local goal, normal
		repeat
			goal, normal = shoulder + random(rand) * long * rand(0.1, 1), random(rand)
		until reaches(goal, normal)
		arm.goal, arm.normal = goal, normal
		local start = os.clock()
		task.wait()
		assert(
			wait(4, function()
				return arm.reached
			end),
			"it didn't reach a goal"
		)
		slow = math.max(slow, os.clock() - start)
		task.wait(1)
		off = math.max(off, arm.away)
		if hand then
			tilted = math.max(tilted, facing(arm, normal))
		end
	end
	assert(off < math.max(2, long * 0.01), `a hand rests {off} from its goal`)
	assert(tilted < 3, `a hand is {tilted} degrees off`)

	arm.goal, arm.normal = shoulder + Vector3(3000, 500, 800), nil
	task.wait(2.5)
	local _, calm = watch(arm, 1)
	local way = ((arm:hand()) - shoulder):Normalized()
	assert(not arm.reached and not gate.Reached, "it says that it reached a far goal")
	assert(calm < 0.5, `a stretched arm moves {calm} a tick`)
	assert(way:Dot(Vector3(3000, 500, 800):Normalized()) > 0.999, "it doesn't point at a far goal")

	-- places that aren't any, and the shoulder itself
	local before = arm:hand()
	arm.goal = Vector3(0 / 0, 0, 0)
	task.wait(0.7)
	assert(gate.Error ~= "" and not arm.reached, "it takes a goal that isn't a number")
	assert((arm:hand()):Dist(before) < 1, "it moved to a goal that isn't a number")
	arm.goal = shoulder
	watch(arm, 1.5)
	local _, still = watch(arm, 0.5)
	assert(still < 0.5, `an arm with its goal at the shoulder moves {still} a tick`)

	-- what is wired to its outputs runs only when they change
	arm.goal = shoulder + Vector3(3000, 0, 0)
	watch(arm, 1)
	local builder = Builder()
	builder.asset = Content.BrickAsset.Get("B_1x1_Gate_Exec_Cycle")
	builder.grid = base
	local counts =
		assert(builder:Place(Vector3i(15, 10, -10), Enum.Orientation.Z_Positive_0)).components[1]
	counts.count = 0
	assert(gate:Connect(gate.type.Reached, counts, counts.type.exec), "no wire")
	local turned, told = 0, gate.Shoulder
	for i, by in { Vector3(0.5, 0.1, 0.15), Vector3(0.2, -0.4, 0.3), Vector3(0.4, 0.3, 0) } do
		arm.goal, arm.normal = shoulder + by * long, UP
		watch(arm, 2.5)
		turned, told = 0, gate.Shoulder
		watch(arm, 1, function()
			turned += if gate.Shoulder ~= told then 1 else 0
			told = gate.Shoulder
		end)
		assert(
			tostring(counts.output) == tostring(i),
			`Reached fired {counts.output} times, not {i}`
		)
		assert(turned == 0, `an arm that rests changed its outputs {turned} times`)
	end
	counts.brick:Delete()

	-- a base that drives around and tips over
	arm.goal, arm.normal = shoulder + Vector3(0.5, 0.1, 0.15) * long, UP
	assert(
		wait(4, function()
			return arm.reached
		end),
		"it didn't come back"
	)
	task.wait(0.5)
	-- a loose one is pushed there and turned, and a rigid one is put there
	local home, soft = base.transform, string.find(prefab, "rigid") == nil
	local gateOf = Builder()
	gateOf.asset = Content.BrickAsset.Get("B_1x1_Gate_Exec_Entity_SetAngularVelocity")
	gateOf.grid = base
	local spinner = gateOf:Place(Vector3i(15, 0, -10), Enum.Orientation.Z_Positive_0).components[1]
	base.frozen = not soft
	local moved = watch(arm, 4, function(t)
		local turn = Rotator(25 * math.sin(t * 2), 20 * math.sin(t * 1.5), 25 * math.sin(t)):Quat()
		local by = Vector3(20 * math.sin(t * 3), 20 * math.sin(t * 2), 10 * math.sin(t * 4))
		turn *= home.rotation
		if not soft then
			base.transform = Transform(home.position + by, turn)
			return
		end
		base.velocity = (home.position + by - base.transform.position) * 15
		local left = (turn * base.transform.rotation:Inverse()):ShortestArc(Quat.identity)
		spinner.entity, spinner.angularVelocity = base, left:RotationVector() * 15
		spinner:Exec()
	end)
	base.frozen = true
	assert(moved < math.max(8, long * 0.04), `a hand on a base that moves was {moved} off`)

	arm.goal = nil
	gate.Enabled = false
	task.wait(1.5)
	for _, limb in arm.limbs do
		assert(limb.joint.targetRotation == Rotator(0, 0, 0), "a joint stays turned")
	end
	gate.Enabled = true
	arm:delete()
	return `{if hand then "with" else "without"} a hand: {string.format("%.2f", off)} units and `
		.. `{string.format("%.2f", tilted)} degrees off, {string.format("%.1f", slow)} s at most, `
		.. `stretched {string.format("%.3f", calm)} a tick, `
		.. `{string.format("%.1f", moved)} off while the base moves`
end

return function(at: Vector3?): string
	local lines, left = {}, 0
	for i, prefab in { "arm", "arm_rigid" } do
		for k, hand in { true, false } do
			left += 1
			task.spawn(function()
				local by = Vector3(400 * i, 400 * k, 0)
				local id = `lib_ik:prefabs/{prefab}`
				local ok, result = pcall(check, id, (at or Vector3(0, 0, 4000)) + by, hand)
				table.insert(lines, `{prefab} {if ok then "ok" else "FAILED"}, {result}`)
				left -= 1
			end)
		end
	end
	while left > 0 do
		task.wait()
	end
	table.sort(lines)
	return table.concat(lines, "\n")
end
