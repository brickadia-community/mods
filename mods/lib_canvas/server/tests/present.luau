--!nonstrict
-- Checks that with Auto Present off a display shows the picture as it was at each Present,
-- however the Present comes: from a script, a gate, the display's own input, or a command,
-- and also while the bricks for the Present before it are still being worked out. Also checks
-- that Merge Bricks keeps the picture in one layer without holes, whatever is drawn over it.

local Display = require("../display")
local Mesh = require("../mesh")
local Test = require("@lib_helpers/server/test")

local X, Y, Z = 104000, 0, 66000
local RED, BLACK = 0xff0000, 0

-- The colors of the bricks that show, by pixel area.
local function shown(d): string
	local area = { [RED] = 0, [BLACK] = 0 }
	for _, e in Display.debugState(d).bricks do
		if e.brick.alive then
			local _, _, w, h = Mesh.unkey(e.key)
			area[e.rgb] = (area[e.rgb] or 0) + w * h
		end
	end
	return if area[RED] > 0 and area[BLACK] == 0
		then "red"
		elseif area[BLACK] > 0 and area[RED] == 0 then "black"
		else `red {area[RED]}, black {area[BLACK]}`
end

-- What shows once it is what it should be, or after some seconds when it never is. A busy server
-- takes longer to show a picture.
local function settled(d, want: string): string
	local stop = os.clock() + 8
	while shown(d) ~= want and os.clock() < stop do
		task.wait()
	end
	return shown(d)
end

-- What is wrong with the bricks of a picture that is w by h pixels, or "" when there is one
-- brick at each pixel, all at the same depth and in the pixel's color.
local function wrong(d, w: number, h: number): string
	local seen, depth, count = {}, nil, 0
	for _, e in Display.debugState(d).bricks do
		if not e.brick.alive then
			return "a brick is gone"
		end
		local y = e.brick.position.y
		depth = depth or y
		if y ~= depth then
			return `bricks at depths {depth} and {y}`
		end
		local bx, by, bw, bh = Mesh.unkey(e.key)
		for py = by, by + bh - 1 do
			for px = bx, bx + bw - 1 do
				local i = py * w + px
				if seen[i] then
					return `two bricks at {px}, {py}`
				elseif e.rgb ~= d:getPixel(px, py) then
					return `the wrong color at {px}, {py}`
				end
				seen[i] = true
				count += 1
			end
		end
	end
	return if count == w * h then "" else `{w * h - count} pixels without a brick`
end

return function(T)
	local check = T.check

	T.spawn(function()
		local rig = Test.rig(Z + 300)
		local function clear()
			rig.clear(X - 50, Y - 50, X + 50, Y + 100, 50)
		end
		clear()
		local d = Display.Create({
			position = Vector3i(X, Y, Z + 300),
			size = Vector3i(32, 2, 32),
			mode = "bricks",
			width = 32,
			height = 32,
			background = "#000000",
		})
		if not (d and d:waitReady(10)) then
			check("one layer", false, "couldn't make a display")
			return
		end
		local colors = { "#ff0000", "#00ff00", "#0000ff", "#ffffff" }
		local bad, frames = "", 0
		for n = 1, 24 do
			-- every sixth frame is noise, too many bricks for one tick
			if n % 6 == 0 then
				for py = 0, 31 do
					for px = 0, 31 do
						d.fillStyle = colors[(px * 7 + py * 5 + n + px * py) % 4 + 1]
						d:fillRect(px, py, 1, 1)
					end
				end
			else
				d.fillStyle = colors[n % 4 + 1]
				d:fillRect(n * 5 % 24, n * 11 % 24, 4 + n % 8, 3 + n % 9)
			end
			local stop = os.clock() + 4
			repeat
				task.wait()
				bad = wrong(d, 32, 32)
			until bad == "" or os.clock() > stop
			if bad ~= "" then
				bad = `frame {n}: {bad}`
				break
			end
			frames += 1
		end
		check("one layer", bad == "" and frames == 24, bad)
		d:destroy()
		clear()
	end)

	T.spawn(function()
		local rig = Test.rig(Z)
		-- what a run that stopped early left there
		local function clear()
			rig.clear(X - 50, Y - 50, X + 400, Y + 100, 50)
		end
		clear()
		local d = Display.Create({
			position = Vector3i(X, Y, Z),
			size = Vector3i(16, 2, 16),
			mode = "bricks",
			width = 4,
			height = 4,
			background = "#000000",
		})
		if not (d and d:waitReady(10)) then
			check("present", false, "couldn't make a display")
			return
		end
		local comp = d.component
		comp.AutoPresent = false
		d:present()
		task.wait(0.3)

		local function red()
			d.fillStyle = "#ff0000"
			d:fillRect(0, 0, 4, 4)
		end
		local ways = {
			{
				"a script",
				function()
					red()
					d:present()
					d:clear()
				end,
			},
			{
				"a command",
				function()
					comp.Commands = table.concat({
						"canvas1 test 1",
						"set fillStyle #ff0000",
						"fillRect 0 0 4 4",
						"present",
						"clear",
					}, "\n")
				end,
			},
		}
		local first = rig.place("lib_canvas:present_canvas_gate", X + 200, Y)
		local second = rig.place("lib_canvas:clear_canvas_gate", X + 260, Y)
		rig.wire(comp, "Canvas", first, "Canvas")
		rig.wire(comp, "Canvas", second, "Canvas")
		local pulse = rig.trigger(first, X + 200, Y + 60)
		rig.wire(first, "ExecOut", second, "Exec")
		table.insert(ways, {
			"a gate",
			function()
				red()
				pulse:Exec()
			end,
		})
		local set = Test.component(rig.brick("B_1x1_Gate_Exec_MapVar_Set", X + 320, Y), "MapVar")
		local map = Test.component(rig.brick("B_1x1_Gate_Variable_Map", X + 320, Y + 10), "MapVar")
		rig.wire(map, "mapVarRef", set, "mapVarRef")
		rig.wire(set, "execOut", comp, "Present")
		table.insert(ways, {
			"the display's input",
			function()
				red()
				set:Exec()
				task.wait(0.1)
				d:clear()
			end,
		})
		for _, way in ways do
			d:clear()
			d:present()
			local before = settled(d, "black")
			way[2]()
			local after = settled(d, "red")
			check(
				`present from {way[1]}`,
				before == "black" and after == "red" and d:getPixel(0, 0) == BLACK,
				`{before}, then {after}, drawn {d:getPixel(0, 0)}, {table.concat(rig.fails, "; ")}`
			)
		end
		do
			d:clear()
			d:present()
			settled(d, "black")
			local s = Display.debugState(d)
			d.fillStyle = "#0000ff"
			d:fillRect(0, 0, 1, 4)
			d:fillRect(2, 0, 1, 4)
			d:present()
			local busy = false
			for _ = 1, 60 do
				busy = s.meshing or s.work ~= nil
				if busy then
					break
				end
				task.wait()
			end
			red()
			d:present()
			d:clear()
			local after = settled(d, "red")
			check(
				"present while the one before is worked out",
				busy and after == "red" and d:getPixel(0, 0) == BLACK,
				`busy {busy}, then {after}, drawn {d:getPixel(0, 0)}`
			)
		end
		d:clear()
		task.wait(0.3)
		check("nothing shows without a present", shown(d) == "red", shown(d))
		comp.AutoPresent = true
		local after = settled(d, "black")
		check("auto present shows what is drawn", after == "black", after)
		d:destroy()
		clear()
	end)
end
