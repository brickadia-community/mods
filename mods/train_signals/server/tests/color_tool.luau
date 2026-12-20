--!nonstrict
-- The Rail Block Color Tool's tests, on fake networks shaped like network.luau's (mounts
-- with two sides, rails between sides, a block per mount) and a fake Transaction that
-- records what it was asked to do.

local ColorTool = require("../color_tool")

-- Networks ------------------------------------------------------------------------------

local ids = 0

local function newNet()
	return { mounts = {}, mountList = {}, colorConflicts = {} }
end

local function block(r: number, g: number, b: number)
	return { rgb = { r, g, b } }
end

local function colorOf(B)
	return B.rgb[1], B.rgb[2], B.rgb[3]
end

-- A mount that shows block B (Network.mountBlock reads colorBlock) and whose brick shows
-- shown ({ r, g, b }, default black). It stands in for its own component in net.mounts.
local function mount(n, B, shown)
	ids += 1
	local s = shown or { 0, 0, 0 }
	local M = {
		sides = { {}, {} },
		block = B,
		colorBlock = B,
		brick = { alive = true, id = { n = ids }, color = { r = s[1], g = s[2], b = s[3] } },
	}
	table.insert(n.mountList, M)
	n.mounts[M] = M
	return M
end

local function link(a, as: number, b, bs: number)
	local L = { a = a, as = as, b = b, bs = bs }
	table.insert(a.sides[as], L)
	table.insert(b.sides[bs], L)
	return L
end

-- A line of count mounts, each mount's Front linked to the next one's Back.
local function line(n, count: number, B)
	local list = {}
	for i = 1, count do
		list[i] = mount(n, B)
		if i > 1 then
			link(list[i - 1], 1, list[i], 2)
		end
	end
	return list
end

-- Lists the colors for a hit on start, calling advance until it is done; deadline defaults
-- to never. Returns the job and how many calls it took.
local function runJob(n, start, deadline: number?)
	local tool = ColorTool.new({
		network = function()
			return n
		end,
		pending = function()
			return false
		end,
		wake = function() end,
		message = function() end,
	})
	tool:hit({ userId = "player-1" }, start)
	local job = tool.jobs[1]
	local calls = 0
	repeat
		calls += 1
	until ColorTool.advance(job, deadline or math.huge, colorOf) or calls > 100000
	return job, calls
end

-- Transactions ----------------------------------------------------------------------------

local function fakeTransaction(report, raises: boolean?)
	local log = { sets = {}, executes = 0, made = 0 }
	local function make(tag, description)
		log.made += 1
		log.madeTag, log.madeDescription = tag, description
		-- as the game's Transaction(mergeTag, description) does, it keeps both
		local tx = { description = description, mergeTag = tag }
		function tx:SetColor(id, color)
			table.insert(log.sets, { id = id, color = color })
		end
		function tx:Execute(player)
			log.executes += 1
			log.player = player
			log.description, log.mergeTag = self.description, self.mergeTag
			if raises then
				error("no trust")
			end
			return report
		end
		return tx
	end
	return make, log
end

local function rgb(r, g, b)
	return { r = r, g = g, b = b }
end

-- A tool on network n whose transaction gives report; returns the tool, the messages it
-- sent, and the transaction log.
local function toolOn(n, report, opts)
	local o = opts or {}
	local messages = {}
	local make, log = fakeTransaction(report, o.raises)
	local tool = ColorTool.new({
		network = function()
			return n
		end,
		pending = function()
			return o.pending == true
		end,
		colorOf = colorOf,
		color = rgb,
		transaction = make,
		message = function(player, text)
			table.insert(messages, { player = player, text = text })
		end,
		wake = function() end,
		log = function() end,
	})
	return tool, messages, log
end

local function finish(tool)
	local steps = 0
	while tool:step(math.huge) do
		steps += 1
		if steps > 1000 then
			break
		end
	end
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("the mounts a hit colors", function()
		it("are every mount connected to the hit one, and no other", function()
			local n = newNet()
			local red, blue = block(230, 80, 70), block(70, 150, 230)
			local a, b, c = mount(n, red), mount(n, red), mount(n, blue)
			link(a, 1, b, 2)
			link(b, 1, c, 2)
			local d, e = mount(n, red), mount(n, red)
			link(d, 1, e, 1)
			local job = runJob(n, b)
			expect(#job.entries).toBe(3)
			local got = {}
			for _, en in job.entries do
				got[en.id] = { en.r, en.g, en.b }
			end
			expect(got[a.brick.id]).toEqual({ 230, 80, 70 })
			expect(got[c.brick.id]).toEqual({ 70, 150, 230 })
			expect(got[d.brick.id]).toBeNil()
			expect(got[e.brick.id]).toBeNil()
		end)
		it("follow rails from either side of a mount", function()
			local n = newNet()
			local B = block(90, 200, 90)
			local a, b, c, d = mount(n, B), mount(n, B), mount(n, B), mount(n, B)
			link(a, 2, b, 2)
			link(b, 1, c, 1)
			link(d, 1, a, 1)
			expect(#runJob(n, c).entries).toBe(4)
		end)
		it("skip mounts that already show their block's color", function()
			local n = newNet()
			local B = block(240, 200, 60)
			local a = mount(n, B, { 240, 200, 60 })
			local b = mount(n, B)
			link(a, 1, b, 2)
			local job = runJob(n, a)
			expect(#job.entries).toBe(1)
			expect(job.entries[1].id).toBe(b.brick.id)
			expect(job.already).toBe(1)
		end)
		it("skip removed bricks and mounts with no block", function()
			local n = newNet()
			local B = block(170, 100, 220)
			local a, b, c = mount(n, B), mount(n, B), mount(n, nil)
			b.brick.alive = false
			link(a, 1, b, 2)
			link(b, 1, c, 2)
			local job = runJob(n, a)
			expect(#job.entries).toBe(1)
			expect(job.blockless).toBe(1)
		end)
		it("count the mounts whose rails are in two blocks", function()
			local n = newNet()
			local B = block(230, 80, 70)
			local a, b = mount(n, B), mount(n, B)
			link(a, 1, b, 2)
			table.insert(n.colorConflicts, b)
			local job = runJob(n, a)
			expect(job.conflicts).toBe(1)
		end)
		it("visit each mount once around a loop", function()
			local n = newNet()
			local B = block(60, 200, 200)
			local list = line(n, 6, B)
			link(list[6], 1, list[1], 2)
			expect(#runJob(n, list[3]).entries).toBe(6)
		end)
	end)

	describe("a big network", function()
		it("is listed over many slices when time runs out, with the same result", function()
			local n = newNet()
			local list = line(n, 3000, block(240, 140, 50))
			local job, calls = runJob(n, list[1500], -math.huge)
			expect(#job.entries).toBe(3000)
			expect(calls > 50).toBe(true)
			local whole, one = runJob(n, list[1500])
			expect(#whole.entries).toBe(3000)
			expect(one).toBe(1)
		end)
		it("keeps each slice short", function()
			local n = newNet()
			local list = line(n, 4000, block(230, 110, 180))
			local tool = toolOn(n, {})
			tool:hit({ userId = "player-1" }, list[1])
			local job = tool.jobs[1]
			local longest = 0
			repeat
				local t0 = os.clock()
				local done = ColorTool.advance(job, t0 + 0.001, colorOf)
				longest = math.max(longest, os.clock() - t0)
			until done
			expect(#job.entries).toBe(4000)
			expect(longest < 0.004).toBe(true)
		end)
	end)

	describe("the transaction", function()
		it("sets every color, then executes once as the player", function()
			local n = newNet()
			local list = line(n, 5, block(230, 80, 70))
			local tool, messages, log = toolOn(n, { bricksChanged = 5 })
			local player = { userId = "player-1" }
			expect(tool:hit(player, list[2])).toBeNil()
			finish(tool)
			expect(log.made).toBe(1)
			expect(log.executes).toBe(1)
			expect(log.player).toBe(player)
			expect(#log.sets).toBe(5)
			expect(log.sets[1].color).toEqual({ r = 230, g = 80, b = 70 })
			expect(log.description).toBe("Color rail blocks")
			expect(log.madeDescription).toBe("Color rail blocks")
			expect(log.mergeTag).toBe(log.madeTag)
			expect(#messages).toBe(0)
		end)
		it("gets a merge tag of its own for each coloring", function()
			local n = newNet()
			local list = line(n, 2, block(230, 80, 70))
			local tool, _, log = toolOn(n, { bricksChanged = 2 })
			tool:hit({ userId = "player-1" }, list[1])
			finish(tool)
			local first = log.mergeTag
			list[1].brick.color = rgb(0, 0, 0)
			tool:hit({ userId = "player-1" }, list[1])
			finish(tool)
			expect(string.find(first, ColorTool.MERGE_TAG, 1, true) == 1).toBe(true)
			expect(log.mergeTag).never.toBe(first)
		end)
		it("isn't made when every mount already shows its color", function()
			local n = newNet()
			local B = block(90, 200, 90)
			local a = mount(n, B, { 90, 200, 90 })
			local tool, messages, log = toolOn(n, {})
			tool:hit({ userId = "player-1" }, a)
			finish(tool)
			expect(log.made).toBe(0)
			expect(#messages).toBe(0)
		end)
		it("says how many mounts the player's trust refused", function()
			local n = newNet()
			local list = line(n, 5, block(70, 150, 230))
			local tool, messages = toolOn(n, { bricksChanged = 3, bricksUntrusted = 2 })
			tool:hit({ userId = "player-1" }, list[1])
			finish(tool)
			expect(messages[1].text).toBe(
				"Colored 3 rail mounts by block. 2 mounts weren't colored: you don't have "
					.. "build trust on them."
			)
		end)
		it("says one refused mount in the singular", function()
			expect(ColorTool.summary({ bricksChanged = 1, bricksUntrusted = 1 })).toBe(
				"Colored 1 rail mount by block. 1 mount wasn't colored: you don't have "
					.. "build trust on it."
			)
		end)
		it("says nothing when every mount was colored", function()
			expect(ColorTool.summary({ bricksChanged = 4 })).toBeNil()
		end)
		it("says when mounts were removed before it ran", function()
			expect(ColorTool.summary({ bricksChanged = 4, bricksNotFound = 2 })).toBe(
				"Colored 4 rail mounts by block. 2 mounts were removed before the coloring ran."
			)
		end)
		it("tells the player when Execute fails", function()
			local n = newNet()
			local list = line(n, 2, block(70, 150, 230))
			local tool, messages = toolOn(n, {}, { raises = true })
			tool:hit({ userId = "player-1" }, list[1])
			finish(tool)
			expect(messages[1].text).toBe("The rail coloring failed.")
			expect(#tool.jobs).toBe(0)
		end)
	end)

	describe("a hit", function()
		it("while a coloring is being prepared tells the player to wait", function()
			local n = newNet()
			local list = line(n, 3, block(230, 80, 70))
			local tool, messages, log = toolOn(n, { bricksChanged = 3 })
			local player = { userId = "player-1" }
			tool:hit(player, list[1])
			local text = tool:hit({ userId = "player-1" }, list[2])
			expect(text).toContain("still being prepared")
			expect(#tool.jobs).toBe(1)
			finish(tool)
			expect(log.executes).toBe(1)
			expect(#messages).toBe(1)
			expect(tool:hit(player, list[1])).toBeNil()
		end)
		it("by another player waits its turn", function()
			local n = newNet()
			local list = line(n, 3, block(230, 80, 70))
			local tool, messages, log = toolOn(n, { bricksChanged = 2, bricksUntrusted = 1 })
			local one, two = { userId = "player-1" }, { userId = "player-2" }
			expect(tool:hit(one, list[1])).toBeNil()
			expect(tool:hit(two, list[3])).toBeNil()
			expect(#tool.jobs).toBe(2)
			finish(tool)
			expect(log.executes).toBe(2)
			expect(messages[1].player).toBe(one)
			expect(messages[2].player).toBe(two)
		end)
		it("on a mount outside the network says it has no signal", function()
			local n = newNet()
			local tool, messages = toolOn(n, {})
			tool:hit({ userId = "player-1" }, { sides = { {}, {} } })
			expect(messages[1].text).toContain("at least one signal")
			expect(#tool.jobs).toBe(0)
		end)
		it("while the network is rebuilt asks to hit again", function()
			local tool, messages = toolOn(nil, {}, { pending = true })
			tool:hit({ userId = "player-1" }, { sides = { {}, {} } })
			expect(messages[1].text).toContain("being rebuilt")
		end)
		it("finds the rail mount component on a brick", function()
			local mountC = { type = { name = "BrickComponentType_RailMount" } }
			local brick =
				{ components = { { type = { name = "BrickComponentType_Button" } }, mountC } }
			expect(ColorTool.mountOn(brick)).toBe(mountC)
			expect(ColorTool.mountOn({ components = {} })).toBeNil()
			expect(ColorTool.mountOn(nil)).toBeNil()
		end)
	end)

	describe("in the game", function()
		it("has the tool's weapon defined", function()
			expect(Content.Weapon.Get(ColorTool.WEAPON)).never.toBeNil()
		end)
		it("commits into a real Transaction with its description and merge tag", function()
			local made = nil
			local job = { seq = 7, player = nil, entries = {} }
			ColorTool.commit(job, function(tag, description)
				made = Transaction(tag, description)
				return made
			end, function(r, g, b)
				return ByteColor(r, g, b, 255)
			end)
			expect(made).never.toBeNil()
			expect(made.description).toBe(ColorTool.DESCRIPTION)
			expect(made.mergeTag).toBe(`{ColorTool.MERGE_TAG}.7`)
		end)
	end)
end
