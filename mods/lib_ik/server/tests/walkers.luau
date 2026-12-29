--!nonstrict
-- Checks real walkers on flat ground, loose and rigid ones: what the outputs of their legs tell,
-- how low they crouch, and how long their steps are. It needs free ground and takes a minute, so
-- run it from a task in the Luau console:
-- task.spawn(function() print(require("@lib_ik/server/tests/walkers")(Vector3(0, 6000, 0))) end)

local Pack = require("../pack")
local Shape = require("../shape")

local UP = Vector3(0, 0, 1)
local KINDS = { "walker", "small", "biped", "walker_rigid", "small_rigid", "biped_rigid" }

-- A gate that counts how often an output of another one fires.
local function counter(from: Component, output: any, at: Vector3): Component
	local builder = Builder()
	builder.asset = Content.BrickAsset.Get("B_1x1_Gate_Exec_Cycle")
	builder.grid = Game.globalGrid
	local place = Vector3i(at.x // 10 * 10 + 5, at.y // 10 * 10 + 5, 2002)
	local brick = assert(builder:Place(place, Enum.Orientation.Z_Positive_0), "no room for a gate")
	local gate = brick.components[1]
	gate.count = 0
	assert(from:Connect(output, gate, gate.type.exec), "a gate can't count this output")
	return gate
end

-- Counts what the feet do for some seconds: how often each one stood again, landed as its gate
-- tells and as a script hears, and really ended a step.
local function count(w: any, counters: any, seconds: number, each: ((number) -> ())?): any
	local all, was, heard, before = {}, {}, {}, {}
	for i in w.legs do
		all[i], heard[i] = 0, 0
		before[i] = { counters[i][1].output, counters[i][2].output }
	end
	w.stepped = function(i)
		heard[i] += 1
		assert(w.legs[i].gate.Standing, "a foot lands before it stands")
	end
	local start = os.clock()
	while os.clock() - start < seconds do
		if each then
			each(os.clock() - start)
		end
		task.wait()
		for i, foot in w.feet do
			if was[i] and foot.began ~= was[i] and not w.leaping then
				all[i] += 1
			end
			was[i] = if w.leaping then nil else foot.began
		end
	end
	w.stepped = nil
	local result = {}
	for i in w.legs do
		result[i] = {
			steps = all[i],
			stood = tonumber(tostring(counters[i][1].output - before[i][1])),
			landed = tonumber(tostring(counters[i][2].output - before[i][2])),
			heard = heard[i],
		}
	end
	return result
end

local function expect(result: any, steps: number?, what: string)
	for i, one in result do
		local want = steps or one.steps
		assert(
			one.stood == want and one.landed == want and one.heard == want,
			`{what}, leg {i}: stood {one.stood}, landed {one.landed}, heard {one.heard}, not {want}`
		)
	end
end

-- Watches it walk: how far each foot goes in a step on average, how fast the body is, how much of
-- its length a leg uses at most, and how far a foot on the ground gets from its place.
local function strides(w: any, seconds: number): (number, number, number, number)
	local last, sum, n, over, slip = {}, 0, 0, 0, 0
	local from, start = w:where(), os.clock()
	while os.clock() - start < seconds do
		task.wait()
		for i, foot in w.feet do
			if foot.began then
				continue
			end
			if last[i] and foot.at:Dist(last[i]) > 3 then
				sum, n = sum + foot.at:Dist(last[i]), n + 1
			end
			last[i] = foot.at
			local hip = w.legs[i].hip.brick.jointTransform.position
			over = math.max(over, hip:Dist(foot.at) / (w.kind.thigh + w.kind.shin))
			slip = math.max(slip, w:tip(i):Dist(foot.at))
		end
	end
	return sum / math.max(n, 1), (w:where() - from):Len() / (os.clock() - start), over, slip
end

local function check(id: string, at: Vector3): string
	local kind = table.clone(Shape[string.gsub(id, "_rigid", "")])
	kind.prefab = `lib_ik:prefabs/{id}`
	local w = assert(Pack.add(at, 0, kind), "no walker")
	local gate, counters = w.gate, {}
	for i, leg in w.legs do
		counters[i] = {}
		for k, output in { leg.gate.type.Standing, leg.gate.type.JustStepped } do
			counters[i][k] = counter(leg.gate, output, at + Vector3(i * 20, k * 20, 0))
		end
	end
	task.wait(1)

	-- the outputs of the legs
	expect(count(w, counters, 3), 0, "standing still")
	local walked = count(w, counters, 4, function(t)
		gate.Forward = if t < 2.5 then 1 else 0
	end)
	assert(walked[1].steps > 2, "it doesn't walk")
	expect(walked, nil, "walking")
	local turned = count(w, counters, 3, function(t)
		gate.Turn = if t < 1.5 then -1 else 0
	end)
	assert(turned[1].steps > 1, "it doesn't turn")
	expect(turned, nil, "turning")
	expect(
		count(w, counters, 3, function(t)
			gate.Up = if t < 0.3 then 1 else 0
		end),
		1,
		"jumping"
	)
	gate.Enabled = false
	expect(count(w, counters, 1), 0, "turned off")
	gate.Enabled = true
	task.wait(1.5)
	for _, other in Pack.all() do
		if other.gate == gate then
			w = other
		end
	end
	-- held high up, it lets its legs hang
	w.carrier.frozen = true
	local dropped = count(w, counters, 1.5, function(t)
		w.carrier.transform = Transform(at + UP * (200 + t * 50), w.carrier.transform.rotation)
	end)
	assert(w.limp and not w.legs[1].gate.Standing, "it stands in the air")
	expect(dropped, 0, "held")
	w.carrier.frozen = false
	task.wait(4)
	assert(not w.limp, "it doesn't get up")

	-- how low it crouches
	local function height(share: number?): number
		if share then
			gate.CrouchHeight = share
		end
		gate.Up = if share then -1 else 0
		task.wait(1.5)
		return w:where().z - at.z
	end
	local high = height()
	local usual = height(0.6)
	local least = w:lowest()
	assert(math.abs(height(1) - high) < 2, "it crouches at a height of 1")
	assert(math.abs(height(0.8) - high * 0.8) < 2, "it isn't at 0.8")
	local low = height(0.3)
	assert(math.abs(low - high * least) < 2, `it is {low} high, not {high * least}`)
	gate.CrouchHeight = -20
	task.wait(0.5)
	assert(math.abs(w:where().z - at.z - low) < 1, "it goes lower than it can")
	gate.Forward = 1
	task.wait(1)
	local _, crept, _, _ = strides(w, 1)
	gate.Forward = 0
	assert(crept > w.kind.speed * 0.9, "it doesn't walk while it crouches")
	assert(math.abs(height() - high) < 1 and not w.limp, "it doesn't get up again")

	-- how long its steps are
	local long, steps = w.kind.thigh + w.kind.shin, {}
	for _, length in { 1, 2, 5, 10 } do
		gate.StepLength = length
		for _, speed in { 1, 0.3 } do
			gate.Forward = if #steps % 4 < 2 then speed else -speed
			task.wait(if speed == 1 then 1.5 else 4)
			local stride, went, over, slip = strides(w, if speed == 1 then 3 else 6)
			table.insert(steps, stride)
			local what = `at step length {length} and speed {speed}`
			assert(
				math.abs(went - w.kind.speed * speed) < w.kind.speed * 0.08,
				`{went} fast {what}`
			)
			assert(over < 1, `a leg is overstretched {what}: {over}`)
			assert(slip < long * 0.06, `a foot slides {slip} {what}`)
		end
		gate.Forward = 0
		task.wait(2.5)
		for i, foot in w.feet do
			local off = w:place(i, w.at, w.turned).at:Dist(foot.at)
			assert(off < w.kind.stepAt * 2 + 1, `a foot stays {off} from its place`)
		end
	end
	assert(math.abs(steps[3] / steps[1] - 2) < 0.2, "twice the step length isn't twice as long")
	assert(steps[7] > steps[3] * 1.4 and steps[8] > steps[7] * 0.75, "its longest steps are short")
	w:delete()
	for _, pair in counters do
		for _, one in pair do
			one.brick:Delete()
		end
	end
	local list = {}
	for i, step in steps do
		list[i] = string.format("%.0f", step)
	end
	return `{string.format("%.1f", high)} high, crouches to {string.format("%.1f", usual)} and `
		.. `{string.format("%.1f", low)} at least, steps {table.concat(list, " ")}`
end

return function(at: Vector3?): string
	local lines, left = {}, 0
	for n, id in KINDS do
		left += 1
		task.spawn(function()
			local ok, result = pcall(check, id, (at or Vector3(0, 0, 0)) + Vector3(0, n * 700, 0))
			table.insert(lines, `{id} {if ok then "ok" else "FAILED"}, {result}`)
			left -= 1
		end)
	end
	while left > 0 do
		task.wait()
	end
	table.sort(lines)
	return table.concat(lines, "\n")
end
