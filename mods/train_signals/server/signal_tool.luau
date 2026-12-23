--!nonstrict
-- The Rail Signal Tool (define/define.luau): a player who shoots near a rail mount with it
-- puts a Rail Signal there, or a Chain Signal with a right click, as one undo step. A shot
-- of the same kind at a mount that already has that signal from the tool removes it, and a
-- shot of the other kind switches it.
--
-- The signals are prefabs (signal_prefabs.luau) made from ones built in game, with their
-- own rail mount taken out. The tool lines the prefab up so that mount would sit on the
-- real one, places it as the player, then wires the placed signal's Mount Branch into the
-- real mount under the same merge tag. The side is the one whose trains go the way the
-- player faces. A signal the tool placed is known by where its bricks sit around the mount.

local Helpers = require("@lib_helpers/server/api")
local Network = require("./network")
local Geometry = require("./geometry")
local ColorTool = require("./color_tool")
local Util = require("./util")
local Prefabs = require("./signal_prefabs")
local Signals = require("./signals")

local report = Helpers.logger()

local SignalTool = {}

SignalTool.WEAPON = "train_signals:rail_signal_tool"
SignalTool.MERGE_TAG = "train_signals.place_signal"
SignalTool.PREFABS = Prefabs

-- The prefab each button places: a shot, and a right click.
SignalTool.KIND_OF_EVENT = { primary = "rail_signal", secondary = "chain_signal" }

-- Units from where a shot lands that a rail mount may be and still count as shot.
SignalTool.NEAR = 30

-- Ticks to wait for a placed signal, or its wire, to show up before giving up on it.
local FIND_TICKS = 10

local FRONT, BACK = Network.FRONT, Network.BACK
local SIDE_NAME = { front = FRONT, back = BACK }
local GATE_KIND = {
	["train_signals:rail_signal"] = "rail_signal",
	["train_signals:chain_signal"] = "chain_signal",
}
local NAME = { rail_signal = "Rail Signal", chain_signal = "Chain Signal" }

SignalTool.MESSAGES = {
	NO_MOUNT = "Shoot a rail mount, or close to one.",
	MICRO = "The Rail Signal Tool's signals only fit full-size rail mounts.",
	NOT_UPRIGHT = "Place the rail mount upright first.",
	TAKEN = "Another signal is already wired to this side of the rail mount.",
	BLOCKED = "Something is in the way of the signal here.",
	UNTRUSTED = "You don't have build trust here.",
	NOT_WIRED = "The signal was placed, but it couldn't be wired to the rail mount.",
	BUSY = "Your last signal is still being placed. Wait a moment.",
	FAILED = "Placing the signal failed.",
}
local MESSAGES = SignalTool.MESSAGES

-- Pure logic ------------------------------------------------------------------------------

-- v ({ x, y, z }) turned q quarter turns about Z, the way the game turns a prefab: a
-- quarter turn takes +X to +Y.
function SignalTool.turn(v: { number }, q: number): { number }
	q %= 4
	local x, y = v[1], v[2]
	if q == 1 then
		x, y = -y, x
	elseif q == 2 then
		x, y = -x, -y
	elseif q == 3 then
		x, y = y, -x
	end
	return { x, y, v[3] }
end

-- The quarter turns (0 to 3) nearest to heading (fx, fy).
function SignalTool.quarter(fx: number, fy: number): number
	return math.round(math.atan2(fy, fx) / (math.pi / 2)) % 4
end

-- The side of a mount heading (fx, fy) whose trains go the way (dx, dy) points: Front
-- when they go toward its Front, Back otherwise.
function SignalTool.sideFor(fx: number, fy: number, dx: number, dy: number): number
	return if fx * dx + fy * dy >= 0 then FRONT else BACK
end

-- Where prefab spec goes to guard side of a mount at mountAt ({ x, y, z }) heading
-- quarter turns: { position, quarter, bricks = { { asset, at, size } }, gateAt }.
function SignalTool.layout(spec, mountAt: { number }, quarter: number, side: number)
	local q = quarter - spec.mountYaw // 90
	if SIDE_NAME[spec.side] ~= side then
		q += 2
	end
	q %= 4
	local m = SignalTool.turn(spec.mountAt, q)
	local p = { mountAt[1] - m[1], mountAt[2] - m[2], mountAt[3] - m[3] }
	local bricks, gateAt = {}, nil
	for _, b in spec.bricks do
		local o = SignalTool.turn(b.at, q)
		local at = { p[1] + o[1], p[2] + o[2], p[3] + o[3] }
		table.insert(bricks, { asset = b.asset, at = at, size = b.size })
		if b.asset == spec.gate then
			gateAt = at
		end
	end
	return { position = p, quarter = q, bricks = bricks, gateAt = gateAt }
end

-- What a shot placing kind does where found describes the signal already wired to that
-- side ({ kind, ours }, or nil for none): "place", "remove", "convert", or "taken".
function SignalTool.decide(kind: string, found): string
	if not found then
		return "place"
	end
	if not found.ours then
		return "taken"
	end
	return if found.kind == kind then "remove" else "convert"
end

-- The undo history's description of action on kind (and the kind before, to convert).
function SignalTool.description(action: string, kind: string, from: string?): string
	if action == "remove" then
		return `Remove a {NAME[kind]}`
	elseif action == "convert" then
		return `Switch a {NAME[from or kind]} to a {NAME[kind]}`
	end
	return `Place a {NAME[kind]}`
end

-- Reading the world ------------------------------------------------------------------------

local function v3(a: { number })
	return Vector3i(a[1], a[2], a[3])
end

local function samePos(p, a: { number }): boolean
	return p.x == a[1] and p.y == a[2] and p.z == a[3]
end

-- The game's name for brick asset id, as a placed brick's asset gives it; cached.
local assetNames = {}
local function assetName(id: string): string?
	local a = assetNames[id]
	if a == nil then
		local asset = Content.BrickAsset.Get(id)
		a = if asset then asset.name else false
		assetNames[id] = a
	end
	return a or nil
end

local function isAsset(br, id: string): boolean
	local ok, name = pcall(function()
		return br.asset.name
	end)
	return ok and name ~= nil and name == assetName(id)
end

local function portNamed(list, name: string)
	local want = string.lower(name)
	for _, p in list do
		if string.lower(p.name) == want then
			return p
		end
	end
	return nil
end

-- The rail mount a hit lands on, or the nearest within SignalTool.NEAR of it; nil when
-- none.
function SignalTool.mountNear(hit)
	if not hit then
		return nil
	end
	local c = ColorTool.mountOn(hit.brick)
	if c then
		return c
	end
	local grid = (hit.brick and hit.brick.grid) or Game.globalGrid
	if not grid then
		return nil
	end
	local p = grid:ToLocal(hit.position)
	local best, bestD = nil, math.huge
	for _, b in grid:InSphere(p, SignalTool.NEAR) do
		local m = ColorTool.mountOn(b)
		if m then
			local q = b.position
			local d = Vector3(q.x, q.y, q.z):Dist(p)
			if d < bestD then
				best, bestD = m, d
			end
		end
	end
	return best
end

-- The signal component wired into side of mount c, or nil.
local function signalAt(c, side: number)
	local branch = Network.BRANCH_FIELD[side]
	for _, w in c.inputWires do
		local s = w.source
		if
			s
			and w.input.name == branch
			and (GATE_KIND[Helpers.typeName(s)] or Signals.isSignal(s))
		then
			return s
		end
	end
	return nil
end

-- The bricks of layout L on grid: those that sit where L puts one, with its asset. Gives
-- the bricks and how many of L's weren't found.
local function bricksOf(L, grid)
	local found, missing = {}, 0
	for _, b in L.bricks do
		local at = v3(b.at)
		local hit = nil
		for _, br in grid:InBox(at, at) do
			if isAsset(br, b.asset) and samePos(br.position, b.at) then
				hit = br
				break
			end
		end
		if hit then
			table.insert(found, hit)
		else
			missing += 1
		end
	end
	return found, missing
end

-- What is at side of mount c: { mount, side, quarter, grid, existing = { kind, ours,
-- bricks } or nil }, or nil and a message when the tool can't work there.
function SignalTool.survey(c, side: number)
	local brick = c.brick
	if Geometry.scaleOf(brick) ~= 1 then
		return nil, MESSAGES.MICRO
	end
	local fx, fy, ok = Geometry.heading(brick, Util.field(c, "railAngle"))
	if not ok then
		return nil, MESSAGES.NOT_UPRIGHT
	end
	local quarter = SignalTool.quarter(fx, fy)
	local grid = brick.grid
	local s = {
		mount = c,
		side = side,
		quarter = quarter,
		grid = grid,
		heading = { fx, fy },
		existing = nil,
	}
	local sig = signalAt(c, side)
	local kind = sig and GATE_KIND[Helpers.typeName(sig)]
	if sig and not kind then
		-- another mod's signal, which the tool leaves alone
		s.existing = { ours = false }
	elseif sig then
		local p = brick.position
		local L = SignalTool.layout(Prefabs[kind], { p.x, p.y, p.z }, quarter, side)
		local gb = sig.brick
		local ours = gb.grid == grid and samePos(gb.position, L.gateAt)
		local list = nil
		if ours then
			list = bricksOf(L, grid)
		end
		s.existing = { kind = kind, ours = ours, bricks = list }
	end
	return s
end

-- Doing it --------------------------------------------------------------------------------
-- A doer carries out a shot's changes:
--   doer.build(player, tag, description, deletes, place) deletes bricks and places
--     place = { prefab, position, orientation, grid } (either may be empty), and gives a
--     report: bricksPlaced, bricksDeleted, bricksBlocked, bricksUntrusted, messages
--   doer.wire(player, tag, description, gate, output, mount, input) gives true once wired
-- SignalTool.transactions is the doer the tool uses: both steps are Transactions executed
-- as the player, under one merge tag, so the game checks the player's build trust and
-- Ctrl+Z undoes the shot in one step.

local ORIENTATIONS = {
	[0] = Enum.Orientation.Z_Positive_0,
	[1] = Enum.Orientation.Z_Positive_90,
	[2] = Enum.Orientation.Z_Positive_180,
	[3] = Enum.Orientation.Z_Positive_270,
}

SignalTool.transactions = {
	build = function(player, tag, description, deletes, place)
		local tx = Transaction(tag, description)
		for _, b in deletes do
			tx:Delete(b.id)
		end
		if place then
			local gridId = nil
			if place.grid and place.grid ~= Game.globalGrid then
				gridId = place.grid.id
			end
			if not tx:PlacePrefab(place.prefab, place.position, place.orientation, gridId) then
				return nil
			end
		end
		return tx:Execute(player)
	end,
	wire = function(player, tag, description, gate, output, mount, input)
		local tx = Transaction(tag, description)
		tx:Connect(gate.brick.id, output, mount.brick.id, input)
		tx:Execute(player)
		-- the wire may show up a tick later, as a placed prefab's own wires do
		for _ = 1, FIND_TICKS do
			for _, w in gate.outputWires do
				if w.target == mount and w.input.name == input.name then
					return true
				end
			end
			task.wait()
		end
		return false
	end,
}

-- The placed signal gate of layout L on grid, waiting a few ticks for it.
local function placedGate(L, grid, kind: string)
	local at = v3(L.gateAt)
	for _ = 1, FIND_TICKS do
		for _, br in grid:InBox(at, at) do
			if isAsset(br, Prefabs[kind].gate) and samePos(br.position, L.gateAt) then
				for _, comp in br.components do
					if GATE_KIND[Helpers.typeName(comp)] == kind then
						return comp
					end
				end
			end
		end
		task.wait()
	end
	return nil
end

-- Carries out a shot placing kind at survey s for player, with doer (default
-- SignalTool.transactions) and merge tag tag. Returns the action taken and the message
-- for the player, or nil when it worked. Waits for ticks, so it runs in a task.
function SignalTool.apply(player, s, kind: string, tag: string, doer)
	doer = doer or SignalTool.transactions
	local ex = s.existing
	local action = SignalTool.decide(kind, ex)
	if action == "taken" then
		return action, MESSAGES.TAKEN
	end
	local description = SignalTool.description(action, kind, ex and ex.kind)
	local deletes = if ex and ex.ours then ex.bricks or {} else {}
	local place, L = nil, nil
	if action ~= "remove" then
		local p = s.mount.brick.position
		L = SignalTool.layout(Prefabs[kind], { p.x, p.y, p.z }, s.quarter, s.side)
		local prefab = Content.Prefab.Get(Prefabs[kind].prefab)
		if not prefab then
			return action, MESSAGES.FAILED
		end
		place = {
			prefab = prefab,
			position = v3(L.position),
			orientation = ORIENTATIONS[L.quarter],
			grid = s.grid,
		}
	end
	local r = doer.build(player, tag, description, deletes, place)
	if not r then
		return action, MESSAGES.FAILED
	end
	if action == "remove" then
		if (r.bricksDeleted or 0) == 0 and (r.bricksUntrusted or 0) > 0 then
			return action, MESSAGES.UNTRUSTED
		end
		return action, nil
	end
	if (r.bricksPlaced or 0) == 0 then
		if (r.bricksUntrusted or 0) > 0 then
			return action, MESSAGES.UNTRUSTED
		end
		local m = r.messages and r.messages[1]
		return action, if (r.bricksBlocked or 0) > 0 or not m then MESSAGES.BLOCKED else m
	end
	local gate = placedGate(L, s.grid, kind)
	local output = gate and portNamed(gate.type.outputs, "Mount")
	local input = portNamed(s.mount.type.inputs, Network.BRANCH_FIELD[s.side])
	if not (gate and output and input) then
		return action, MESSAGES.NOT_WIRED
	end
	if not doer.wire(player, tag, description, gate, output, s.mount, input) then
		return action, MESSAGES.NOT_WIRED
	end
	return action, nil
end

-- The server's tool ------------------------------------------------------------------------

local subs = {}
local busy = {}
local seq = 0

local function keyOf(player)
	local ok, id = pcall(function()
		return player.userId
	end)
	return if ok and id ~= nil then id else player
end

local function say(player, text: string)
	pcall(function()
		player:Message(text)
	end)
end

-- Handles a shot of event ("primary" or "secondary") by character along direction.
function SignalTool.shoot(player, character, direction: Vector3, event: string)
	local kind = SignalTool.KIND_OF_EVENT[event]
	if not kind or not player then
		return
	end
	local key = keyOf(player)
	if busy[key] then
		say(player, MESSAGES.BUSY)
		return
	end
	local c = SignalTool.mountNear(ColorTool.shot(character, direction))
	if not c then
		say(player, MESSAGES.NO_MOUNT)
		return
	end
	local fx, fy = Geometry.heading(c.brick, Util.field(c, "railAngle"))
	local side = SignalTool.sideFor(fx, fy, direction.x, direction.y)
	local s, err = SignalTool.survey(c, side)
	if not s then
		say(player, err)
		return
	end
	seq += 1
	local tag = `{SignalTool.MERGE_TAG}.{seq}`
	busy[key] = true
	task.spawn(function()
		local ok, action, message = pcall(SignalTool.apply, player, s, kind, tag)
		busy[key] = nil
		if not ok then
			report("the Rail Signal Tool failed: " .. tostring(action))
			say(player, MESSAGES.FAILED)
		elseif message then
			say(player, message)
		end
	end)
end

-- Listens for the tool's shots. Safe to call again.
function SignalTool.start()
	for _, sub in subs do
		pcall(function()
			sub:Disconnect()
		end)
	end
	subs = {}
	busy = {}
	local weapon = Content.Weapon.Get(SignalTool.WEAPON)
	if not weapon then
		report("the Rail Signal Tool isn't defined; load a world again")
		return
	end
	-- The trace starts at the character's eye as the server sees it, as the color tool's.
	table.insert(
		subs,
		weapon.Triggered:Observe(function(ev)
			local character = ev.character
			local player = character and character.player
			if player then
				SignalTool.shoot(player, character, ev.aimDirection, ev.event)
			end
		end)
	)
end

return SignalTool
