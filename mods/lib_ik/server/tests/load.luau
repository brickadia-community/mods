--!nonstrict
-- Checks that walkers and arms go on as they were when a world is loaded, or when one is placed
-- that was saved while its joints were bent. The joints of those are told nothing at first, and
-- only the gates remember how the parts sit on them. It needs free ground and takes a minute, so
-- run it from a task in the Luau console:
-- task.spawn(function() print(require("@lib_ik/server/tests/load")(Vector3(0, 6000, 0))) end)

local Joints = require("../joints")
local Pack = require("../pack")
local Shape = require("../shape")

local WALKERS = { "walker", "small", "biped", "walker_rigid", "small_rigid", "biped_rigid" }
local ARMS = { "arm", "arm_rigid" }
local LEG = Content.Component.Get("lib_ik:leg")
local ARM = Content.Component.Get("lib_ik:arm")

type Joint = { gate: any, rest: string, key: string }

-- The parts of one by where they are attached, the one that nothing holds as "".
local function partsOf(spawned: SpawnedPrefab): { [string]: any }
	local held, parts = {}, {}
	for _, grid in spawned.entities do
		for _, brick in (grid :: any):Bricks() do
			if brick.jointTarget then
				held[brick.jointTarget] = true
			end
		end
	end
	local function add(grid: any, key: string)
		parts[key] = grid
		for _, brick in grid:Bricks() do
			if brick.jointTarget then
				add(brick.jointTarget, `{key}, {brick.position}`)
			end
		end
	end
	for _, grid in spawned.entities do
		if not held[grid] then
			add(grid, "")
		end
	end
	return parts
end

-- What gates remember of the joints of a walker or an arm, in the same order for each that is
-- spawned.
local function jointsOf(spawned: SpawnedPrefab): { Joint }
	local list = {}
	for _, grid in spawned.entities do
		for _, brick in (grid :: any):Bricks() do
			for _, gate in brick.components do
				local names = {}
				if gate.type == LEG then
					names = { "Hip", "Knee" }
				elseif gate.type == ARM then
					names = { "Shoulder", "Elbow", "Wrist" }
				end
				for _, name in names do
					table.insert(list, {
						gate = gate,
						rest = name .. "Rest",
						key = `{name} {brick.position}`,
					})
				end
			end
		end
	end
	table.sort(list, function(a, b)
		return a.key < b.key
	end)
	return list
end

-- What a saved world has of it: where its parts are, and what its gates remember.
local function save(spawned: SpawnedPrefab): any
	local saved = { parts = {}, rests = {} }
	for key, grid in partsOf(spawned) do
		saved.parts[key] = grid.transform
	end
	for i, one in jointsOf(spawned) do
		saved.rests[i] = one.gate[one.rest]
	end
	return saved
end

-- Puts one there as if it was loaded. wrong turns what the first joint remembers.
local function load(id: string, saved: any, wrong: number?): SpawnedPrefab
	local prefab = assert(Content.Prefab.Get(`lib_ik:prefabs/{id}`))
	local at = saved.parts[""].position
	local spawned = prefab:Spawn(Transform(at, Quat.identity))
	-- a frozen part has to be in its place from the start
	at += at - partsOf(spawned)[""].transform.position
	spawned:Delete()
	spawned = prefab:Spawn(Transform(at, Quat.identity))
	-- parts that are moved may take others along, so what holds them comes first
	local parts, order = partsOf(spawned), {}
	for key in parts do
		table.insert(order, key)
	end
	table.sort(order, function(a, b)
		return #a < #b
	end)
	for _ = 1, 3 do
		for _, key in order do
			parts[key].transform = saved.parts[key]
		end
	end
	for i, one in jointsOf(spawned) do
		local rest = saved.rests[i]
		if wrong and i == 1 then
			rest = (Rotator(0, wrong, 0):Quat() * rest:Quat()):Normalized():Rotator()
		end
		one.gate[one.rest] = rest
		one.gate.Measured = true
		if one.gate.type == ARM then
			one.gate.WristMeasured = true
		end
	end
	return spawned
end

-- How far joints are from what they remembered before, in degrees at most.
local function off(spawned: SpawnedPrefab, saved: any): number
	local most = 0
	for i, one in jointsOf(spawned) do
		assert(one.gate.Measured, "a gate doesn't know its joints")
		most = math.max(most, Joints.apart(one.gate[one.rest]:Quat(), saved.rests[i]:Quat()))
	end
	return math.deg(most)
end

-- The robot that has a body.
local function robotOf(body: any): any
	for _, w in Pack.all() do
		if w.body == body and w:alive() and not w.dropped then
			return w
		end
	end
	return nil
end

local function checkWalker(id: string, at: Vector3): string
	local shape = table.clone(Shape[string.gsub(id, "_rigid", "")])
	shape.prefab = `lib_ik:prefabs/{id}`
	local lines = {}
	for n, way in { "standing", "walking", "crouching", "hanging", "wrong" } do
		local w = Pack.add(at + Vector3(n * 500 - 1500, 0, 0), 0, shape)
		assert(w, "it wasn't put down")
		local kind, gate = w.kind, w.gate
		task.wait(1.5)
		if way == "walking" then
			gate.Forward, gate.Turn = 1, 0.3
		elseif way == "crouching" then
			gate.Up = -1
		elseif way == "hanging" then
			local up = Vector3(0, 0, kind.ride * 4)
			for _, grid in w.spawned.entities do
				grid.transform = Transform(grid.transform.position + up, grid.transform.rotation)
			end
			w.body.frozen = true
		end
		task.wait(1.4)
		local saved = save(w.spawned)
		local high = w.body.transform.position.z
		local frozen = w.body.frozen
		w:delete()
		local spawned = load(id, saved, if way == "wrong" then 35 else nil)
		local now = partsOf(spawned)[""]
		now.frozen = frozen
		local low = high
		local start = os.clock()
		while os.clock() - start < (if way == "wrong" then 3 else 1.5) do
			task.wait()
			low = math.min(low, now.transform.position.z)
		end
		local sinks = (high - low) / kind.ride
		local wrong = off(spawned, saved)
		local again = robotOf(now)
		table.insert(lines, `{way} {string.format("%.0f%% %.1f", sinks * 100, wrong)}`)
		local limp = not again or again.limp
		spawned:Delete()
		assert(limp == (way == "hanging"), `{way}: it lies there, or it doesn't hang`)
		assert(wrong < 5, `{way}: a joint is {wrong} degrees off`)
		assert(
			sinks < (if way == "wrong" then 0.25 else 0.1),
			`{way}: it sinks by {sinks} of its height`
		)
	end
	return table.concat(lines, ", ")
end

local function checkArm(id: string, at: Vector3): string
	local arm = Pack.addArm(at + Vector3(0, 0, 60), 0, `lib_ik:prefabs/{id}`)
	assert(arm, "it wasn't put down")
	arm.base.frozen = true
	local last = ""
	for key, grid in partsOf(arm.spawned) do
		last = if grid == arm.limbs[#arm.limbs].grid then key else last
	end
	local goal = arm:place() + Vector3(40, 30, 25)
	arm.gate.Goal = goal
	task.wait(3)
	local saved = save(arm.spawned)
	arm:delete()
	local spawned = load(id, saved)
	local parts = partsOf(spawned)
	local tip = parts[last]
	parts[""].frozen = true
	jointsOf(spawned)[1].gate.Goal = goal
	local far = 0
	local was = tip.transform.position
	local start = os.clock()
	while os.clock() - start < 1.5 do
		task.wait()
		far = math.max(far, tip.transform.position:Dist(was))
	end
	local wrong = off(spawned, saved)
	spawned:Delete()
	assert(wrong < 5, `a joint is {wrong} degrees off`)
	-- a rigid joint that was just made begins where it isn't turned
	assert(far < (if id == "arm" then 12 else 45), `the hand moves away by {far}`)
	return string.format("hand moves %.1f, %.1f", far, wrong)
end

return function(at: Vector3?): string
	local lines, left = {}, 0
	local function run(n: number, id: string, check: (string, Vector3) -> string)
		left += 1
		task.spawn(function()
			local ok, result = pcall(check, id, (at or Vector3(0, 0, 0)) + Vector3(0, n * 600, 0))
			table.insert(lines, `{id} {if ok then "ok" else "FAILED"}, {result}`)
			left -= 1
		end)
	end
	for n, id in WALKERS do
		run(n, id, checkWalker)
	end
	for n, id in ARMS do
		run(#WALKERS + n, id, checkArm)
	end
	while left > 0 do
		task.wait()
	end
	table.sort(lines)
	return table.concat(lines, "\n")
end
