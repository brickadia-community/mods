--!nonstrict
-- Splits a test train while the watch runs: after `seconds`, every signal turns red until
-- the train stands; it is uncoupled between its second and third bogies, coupled back where
-- it stands, and the signals let trains go. `apart` seconds later it is uncoupled again
-- while it runs, and the halves run on as two trains. Every step is a "chaos" record.

local Trains = require("../../api")
local Build = require("./build")

local Split = {}

local function signals()
	local out = {}
	for _, s in Trains.signals() do
		if s.component and s.component.alive then
			table.insert(out, s)
		end
	end
	return out
end

-- The joint brick on grid g that holds grid h.
local function jointBetween(g, h)
	for _, b in g:Bricks() do
		if b.jointTarget == h then
			return b
		end
	end
	return nil
end

-- Joins grid h behind grid g with a ball joint halfway between them, attached where h stands
-- now, so coupling moves neither grid.
local function couple(g, h): boolean
	local p, q = g.position, h.position
	local half = math.round(math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)) // 2
	local b = Builder()
	b.grid = g
	b.asset = assert(Content.BrickAsset.Get("B_Joint_Ball"))
	local jb = b:Place(Vector3i(-half, 0, 60), Enum.Orientation.Z_Positive_0)
	local at = jb and jb.jointTransform
	return at ~= nil and jb:ConnectJoint(h, h.transform:RelativeTo(at)) == true
end

-- Runs the split of train name in a task; gives a function that stops it and lets every
-- signal go.
function Split.start(W, M, name: string, seconds: number, apart: number)
	local running = true
	local function emit(rec)
		rec.kind = "chaos"
		M.emit(rec)
	end
	local function trainOf()
		for _, t in Trains.trains() do
			if Build.nameOf(W, t) == name then
				return t
			end
		end
		return nil
	end
	local function allRed(on: boolean)
		for _, s in signals() do
			pcall(function()
				s.component.ForceRed = on
			end)
		end
		emit({ action = "all_red", on = on })
	end
	local car = assert(W.cars[name], "no train " .. name)
	assert(#car.grids >= 4, "a split needs four bogies or more, with motors in both halves")
	local g2, g3 = car.grids[2], car.grids[3]
	local function uncouple(moving: boolean): boolean
		local j = jointBetween(g2, g3)
		if not j then
			return false
		end
		j:Delete()
		emit({ action = "uncouple", train = name, moving = moving })
		Trains.rescan()
		return true
	end
	local th = task.spawn(function()
		local ok, err = pcall(function()
			-- at a standstill: uncouple, wait until the mod sees two trains, and couple back
			task.wait(seconds)
			allRed(true)
			local t0 = os.clock()
			local still = 0
			while running and os.clock() - t0 < 60 and still < 2 do
				task.wait(0.25)
				local t = trainOf()
				still = if t and t.speed < 0.2 then still + 0.25 else 0
			end
			if running and uncouple(false) then
				task.wait(3)
				emit({ action = "couple", train = name, ok = couple(g2, g3) })
				Trains.rescan()
				task.wait(3)
			end
			allRed(false)
			-- while it runs: uncouple, and the halves run on as two trains
			task.wait(apart)
			local t1 = os.clock()
			while running and os.clock() - t1 < 60 do
				local t = trainOf()
				if t and t.speed > 10 then
					uncouple(true)
					break
				end
				task.wait(0.2)
			end
		end)
		if not ok then
			emit({ action = "error", err = tostring(err) })
		end
	end)
	return function()
		running = false
		pcall(task.cancel, th)
		for _, s in signals() do
			pcall(function()
				s.component.ForceRed = false
			end)
		end
	end
end

return Split
