--!nonstrict
-- The Rail Block Color Tool (define/define.luau): a player who shoots a rail mount with it
-- colors every mount of that mount's rail network by its block, as one undo step.
--
-- A shot starts a job. The job walks the network from the mount along its rails, a slice
-- per tick within the mod's share of lib_helpers' time pool, and lists the mounts whose
-- color differs from their block's. Once the list is complete it becomes one Transaction,
-- executed as the player, so the game checks their build trust and Ctrl+Z reverts it.

local Helpers = require("@lib_helpers/server/api")
local Network = require("./network")

local report = Helpers.logger()

local ColorTool = {}

ColorTool.WEAPON = "train_signals:rail_block_color_tool"
ColorTool.DESCRIPTION = "Color rail blocks"
-- the merge tag's start; each job adds its own number, so one coloring is one undo step
-- and never merges with the next
ColorTool.MERGE_TAG = "train_signals.color_rail_blocks"

-- Units from the eye a shot reaches, at scale 1 (10 units are a stud).
ColorTool.REACH = 2000

-- Mounts a job looks at between two checks of the clock.
local CHECK_EVERY = 32

local function plural(n: number, one: string, many: string): string
	return `{n} {if n == 1 then one else many}`
end

-- The rail mount component on brick, or nil.
function ColorTool.mountOn(brick)
	if not brick then
		return nil
	end
	local ok, list = pcall(function()
		return brick.components
	end)
	if not ok or not list then
		return nil
	end
	for _, c in list do
		if Network.isMount(c) then
			return c
		end
	end
	return nil
end

-- A job that colors the mounts connected to mount record start, for player, in network
-- net.
local function newJob(net, start, player, seq: number)
	return {
		net = net,
		player = player,
		seq = seq,
		queue = { start },
		head = 1,
		seen = { [start] = true },
		-- { id = BrickId, r, g, b } for each mount to recolor
		entries = {},
		-- mounts already showing their block's color, mounts that show no block, and mounts
		-- whose rails are in two blocks (net.colorConflicts)
		already = 0,
		blockless = 0,
		conflicts = 0,
		conflictSet = nil,
		slices = 0,
	}
end

-- Walks job's network until deadline (looking at one mount at least); returns true once
-- every connected mount has been looked at. colorOf(block) gives a block's RGB bytes.
function ColorTool.advance(job, deadline: number, colorOf): boolean
	job.slices += 1
	if not job.conflictSet then
		job.conflictSet = {}
		for _, M in job.net.colorConflicts or {} do
			job.conflictSet[M] = true
		end
	end
	local queue = job.queue
	local seen = job.seen
	local count = 0
	while job.head <= #queue do
		local M = queue[job.head]
		job.head += 1
		for side = 1, 2 do
			for _, L in M.sides[side] do
				local other = if L.a == M then L.b else L.a
				if not seen[other] then
					seen[other] = true
					table.insert(queue, other)
				end
			end
		end
		if job.conflictSet[M] then
			job.conflicts += 1
		end
		-- the block the mount shows, as automatic coloring paints it; nil leaves it alone
		local B = Network.mountBlock(M)
		local brick = M.brick
		if not B then
			job.blockless += 1
		elseif brick and brick.alive then
			local r, g, b = colorOf(B)
			local c = brick.color
			if c.r == r and c.g == g and c.b == b then
				job.already += 1
			else
				table.insert(job.entries, { id = brick.id, r = r, g = g, b = b })
			end
		end
		count += 1
		if count % CHECK_EVERY == 0 and os.clock() >= deadline then
			break
		end
	end
	return job.head > #queue
end

-- Records job's colors in a Transaction made by makeTransaction(mergeTag, description),
-- and executes it as the job's player. color(r, g, b) makes a ByteColor. Returns the
-- report, or nil and the error when Execute raised.
function ColorTool.commit(job, makeTransaction, color)
	local tag = `{ColorTool.MERGE_TAG}.{job.seq}`
	local tx = makeTransaction(tag, ColorTool.DESCRIPTION)
	for _, e in job.entries do
		tx:SetColor(e.id, color(e.r, e.g, e.b))
	end
	local ok, result = pcall(function()
		return tx:Execute(job.player)
	end)
	if not ok then
		return nil, result
	end
	return result
end

-- What to tell the player once a transaction ran and gave report, or nil when every mount
-- was colored (a shot that worked sends no chat message).
function ColorTool.summary(report): string?
	local changed = report.bricksChanged or 0
	local refused = report.bricksUntrusted or 0
	local gone = report.bricksNotFound or 0
	if refused == 0 and gone == 0 then
		return nil
	end
	local parts = { `Colored {plural(changed, "rail mount", "rail mounts")} by block.` }
	if refused > 0 then
		table.insert(
			parts,
			`{plural(refused, "mount wasn't", "mounts weren't")} colored: you don't have build `
				.. `trust on {if refused == 1 then "it" else "them"}.`
		)
	end
	if gone > 0 then
		table.insert(
			parts,
			`{plural(gone, "mount was", "mounts were")} removed before the coloring ran.`
		)
	end
	return table.concat(parts, " ")
end

-- A color tool. deps:
--   network() -> the network in use, or nil; pending() -> whether a build is under way
--   colorOf(block) -> r, g, b; color(r, g, b) -> ByteColor
--   transaction(mergeTag, description) -> Transaction
--   message(player, text); wake() starts the tick task that calls step
--   log(text), optional (default the mod's log)
local Tool = {}
Tool.__index = Tool

function ColorTool.new(deps)
	return setmetatable({ deps = deps, jobs = {}, busy = {}, seq = 0 }, Tool)
end

-- The key a player's job is kept under: their account id where the game gives one.
local function keyOf(player)
	local ok, id = pcall(function()
		return player.userId
	end)
	return if ok and id ~= nil then id else player
end

function Tool:say(player, text: string): string
	pcall(self.deps.message, player, text)
	return text
end

-- Handles player hitting component c (a rail mount). Returns the message sent, or nil.
function Tool:hit(player, c): string?
	if not player or not c then
		return nil
	end
	if self.busy[keyOf(player)] then
		self.deps.wake()
		return self:say(player, "Your last rail coloring is still being prepared. Wait a moment.")
	end
	local net = self.deps.network()
	local M = net and net.mounts[c]
	if not M then
		if self.deps.pending() then
			return self:say(
				player,
				"The rail network is being rebuilt. Shoot the mount again in a moment."
			)
		end
		return self:say(
			player,
			"This rail mount's track has no blocks to color: it needs at least one signal."
		)
	end
	self.seq += 1
	local job = newJob(net, M, player, self.seq)
	self.busy[keyOf(player)] = job
	table.insert(self.jobs, job)
	self.deps.wake()
	return nil
end

-- Works on the first job until deadline, and runs its transaction once its list is
-- complete. Returns whether jobs remain.
function Tool:step(deadline: number): boolean
	local job = self.jobs[1]
	if not job then
		return false
	end
	if not ColorTool.advance(job, deadline, self.deps.colorOf) then
		return true
	end
	table.remove(self.jobs, 1)
	self.busy[keyOf(job.player)] = nil
	if #job.entries == 0 then
		if job.already == 0 then
			self:say(job.player, "No rail mounts here are in a block yet.")
		end
	else
		local result, err = ColorTool.commit(job, self.deps.transaction, self.deps.color)
		if result then
			local text = ColorTool.summary(result)
			if text then
				self:say(job.player, text)
			end
		else
			local log = self.deps.log or report
			log("the rail coloring failed: " .. tostring(err))
			self:say(job.player, "The rail coloring failed.")
		end
	end
	job.done = true
	return #self.jobs > 0
end

-- The server's tool ------------------------------------------------------------------------

local tool
local ticker
local share
local subs = {}

local function tick()
	if not tool or #tool.jobs == 0 then
		return
	end
	local left = share:left()
	if left <= 0 then
		return
	end
	local t0 = os.clock()
	local more = tool:step(t0 + left)
	share:spend(os.clock() - t0)
	if not more then
		-- stop the task once it is idle, unless a job came in meanwhile
		task.defer(function()
			if #tool.jobs == 0 then
				ticker:stop()
			end
		end)
	end
end

-- Where a shot from character along direction lands on a brick: the trace hit, or nil.
function ColorTool.shot(character, direction: Vector3)
	local reach = ColorTool.REACH * (character.scale or 1)
	return Game.Raycast(
		character.eyePosition,
		direction:Normalized(),
		reach,
		nil,
		Enum.TraceTarget.Brick
	)
end

-- The brick a shot from character along direction lands on, or nil.
function ColorTool.shotBrick(character, direction: Vector3)
	local hit = ColorTool.shot(character, direction)
	return hit and hit.brick
end

-- Creates the server's tool and listens for shots of the weapon. Its jobs draw on
-- modShare, the mod's share of the time pool, which the mod's own tick releases. Safe to
-- call again.
function ColorTool.start(modShare)
	for _, sub in subs do
		pcall(function()
			sub:Disconnect()
		end)
	end
	subs = {}
	if ticker then
		ticker:stop()
	end
	share = modShare
	ticker = Helpers.ticker(tick, { frame = Helpers.frame })
	tool = ColorTool.new({
		network = Network.current,
		pending = Network.pending,
		colorOf = Network.colorOf,
		color = function(r, g, b)
			return ByteColor(r, g, b, 255)
		end,
		transaction = function(tag, description)
			return Transaction(tag, description)
		end,
		message = function(player, text)
			player:Message(text)
		end,
		wake = function()
			ticker:ensure()
		end,
	})
	local weapon = Content.Weapon.Get(ColorTool.WEAPON)
	if not weapon then
		report("the Rail Block Color Tool isn't defined; load a world again")
		return
	end
	-- The server hears about every shot. The event's start may come from the player's
	-- client, so the trace starts at the character's eye as the server sees it.
	table.insert(
		subs,
		weapon.Fired:Observe(function(ev)
			local character = ev.character
			local player = character and character.player
			if not player then
				return
			end
			local c = ColorTool.mountOn(ColorTool.shotBrick(character, ev.direction))
			if c then
				tool:hit(player, c)
			end
		end)
	)
end

return ColorTool
