--!nonstrict
-- The Rail Signal and Chain Signal gates. A signal finds its mount and side through its
-- Mount output's wire: into a mount's Forward Branch input, it lets trains leave that
-- mount's Front; into Backward Branch, its Back. The network reads the signals to split
-- its blocks; the tick loop writes each signal's outputs from its block's state, only when
-- one changed. Mount carries the junction's branch: a train's while it holds the junction,
-- else the signal's Branch Override input (field Branch) when it is 0 or more, else
-- the index the side has.
--
-- A signal is refreshed when its block changes, and a Chain Signal when a block its chain
-- reaches changes (Control.chainBlocksJob), its approaching train or that train's route
-- changes, or a signal in its chain turns Force Red on or off. A slow pass refreshes every
-- signal about once a second as well, within the tick's time; it doesn't search again the
-- chain of a Chain Signal whose blocks are listed.

local Helpers = require("@lib_helpers/server/api")
local Network = require("./network")
local Util = require("./util")

local Signals = {}

local IDS = { "train_signals:rail_signal", "train_signals:chain_signal" }
local CHAIN = "train_signals:chain_signal"
local SIDE_OF_INPUT = { forwardBranch = Network.FRONT, backwardBranch = Network.BACK }
local BRANCH_FIELD = Network.BRANCH_FIELD
local num = Network.num
local field, show = Util.field, Util.show

local GREEN = Color(0, 1, 0, 1)
local YELLOW = Color(1, 0.8, 0, 1)
local RED = Color(1, 0, 0, 1)
local BLUE = Color(0, 0.35, 1, 1)
local COLOR_NAME = { [GREEN] = "green", [YELLOW] = "yellow", [RED] = "red", [BLUE] = "blue" }

-- The Icon output's text for each state, a Font Awesome icon in rich text
local function icon(color: string, name: string): string
	return `<color="{color}"><icon>{name}</></>`
end
local ICONS = {
	error = icon("ff4", "triangle-exclamation"),
	noNetwork = icon("999", "plug-circle-xmark"),
	forceRed = icon("f44", "ban"),
	occupied = icon("f44", "circle-stop"),
	reserved = icon("fb3", "circle-play"),
	clear = icon("4f4", "circle-check"),
	someFree = icon("48f", "circle-dot"),
	noneFree = icon("f44", "circle-xmark"),
}

local NOT_WIRED = "Wire Mount Branch into a rail mount's Forward Branch or Backward Branch input."
local TWO_SIDES = "Mount Branch is wired into more than one Forward Branch or Backward Branch "
	.. "input. Wire it into only one."
local NOT_UPRIGHT =
	"Place the rail mount upright. To tilt or turn the rail, set the mount's Rail Angle."
local NO_RAILS = "No rail is linked to this side of the rail mount."
Signals.MESSAGES = {
	NOT_WIRED = NOT_WIRED,
	TWO_SIDES = TWO_SIDES,
	NOT_UPRIGHT = NOT_UPRIGHT,
	NO_RAILS = NO_RAILS,
}

-- the fields a signal reads: a change to any other field is the mod's own output
local INPUTS = {}
do
	local Spec = require("@lib_helpers/define/spec")
	for _, g in require("../define/gate_specs") :: { any } do
		for _, entry in g.ports do
			local p = Spec.port(entry)
			if not p.output then
				INPUTS[p.name] = true
			end
		end
	end
end

-- component -> signal record
local signals = {}
local list = {}
local checkAt = 1

Signals.all = signals

-- The mount and side signal component c's Mount wire goes into, and whether it goes into
-- more than one.
local function mountWire(c)
	local mount, side, two = nil, nil, false
	for _, w in c.outputWires do
		if w.output.name == "Mount" then
			local t = w.target
			local sd = SIDE_OF_INPUT[w.input.name]
			if t and sd and Network.isMount(t) then
				if mount and (mount ~= t or side ~= sd) then
					two = true
				end
				mount, side = mount or t, side or sd
			end
		end
	end
	return mount, side, two
end

-- Re-reads where s's Mount wire goes; returns true when its mount or side changed.
local function resolve(s): boolean
	local ok, mount, side, two = pcall(mountWire, s.c)
	local err = ""
	if not ok then
		mount, side, two = nil, nil, false
	end
	if two then
		mount, side, err = nil, nil, TWO_SIDES
	elseif not mount then
		err = NOT_WIRED
	end
	s.wireErr = err
	local changed = s.mount ~= mount or s.side ~= side
	s.mount, s.side = mount, side
	return changed
end
Signals.resolve = resolve

-- Reads s's inputs; returns whether its Branch input changed, and whether Force Red did.
local function readInputs(s): (boolean, boolean)
	local red = field(s.c, "ForceRed") == true
	local redChanged = red ~= s.forceRed
	if redChanged and Signals.control then
		-- cached walks saw the old state
		Signals.control.bump()
	end
	s.forceRed = red
	-- Branch Override: a branch index, or off below 0
	local branch = num(field(s.c, "Branch"))
	if branch and branch < 0 then
		branch = nil
	end
	local changed = branch ~= s.branch
	s.branch = branch
	return changed, redChanged
end

local seq = 0

local function add(c)
	if signals[c] then
		Network.invalidate({ signals[c].mount })
		return signals[c]
	end
	seq += 1
	local chain = Helpers.typeName(c) == CHAIN
	local s = { id = seq, c = c, chain = chain, mount = nil, side = nil, wireErr = "", shown = {} }
	signals[c] = s
	table.insert(list, s)
	resolve(s)
	readInputs(s)
	Network.invalidate({ s.mount })
	return s
end

local function dropDead()
	local keep, at = {}, {}
	for _, s in list do
		if s.c.alive then
			table.insert(keep, s)
		else
			signals[s.c] = nil
			if s.mount then
				table.insert(at, s.mount)
			end
		end
	end
	list = keep
	checkAt = 1
	Network.invalidate(at)
end

-- Rechecks each signal's wire until deadline, a slice at a time; asks for a new network
-- when one moved. Returns true when there was work.
function Signals.check(deadline: number): boolean
	if #list == 0 then
		return false
	end
	local n = 0
	while os.clock() < deadline and n < #list do
		if checkAt > #list then
			checkAt = 1
		end
		local s = list[checkAt]
		checkAt += 1
		n += 1
		if not s.c.alive then
			dropDead()
			return true
		end
		local was = s.mount
		if resolve(s) then
			Network.invalidate({ was, s.mount })
		end
		if n >= 16 then
			break
		end
	end
	return true
end

-- The error a signal shows, given the network in use.
local function errorOf(s, net): string
	if s.wireErr ~= "" then
		return s.wireErr
	end
	local dup = net and net.sigErr[s]
	if dup then
		return dup
	end
	local M = net and net.mounts[s.mount]
	if not M then
		return ""
	end
	if not M.upright then
		return NOT_UPRIGHT
	end
	if #M.sides[s.side] == 0 then
		return NO_RAILS
	end
	return ""
end
Signals.errorOf = errorOf

-- Hooks into Control, set by server.luau: lockOf(mount, side), chainExits(s, net, T),
-- chainBlocksJob(s, net) and chainBlocksStep(job, visits), approachOf(s), bump(), and
-- logStep and log for events.
Signals.control = nil

-- Writes signal s's outputs from its block's state. With keepChain, a Chain Signal whose
-- blocks are all clear keeps the chain's state from its last search instead of searching
-- again: the slow pass passes it for the Chain Signals whose blocks are listed, as a change
-- in one of those blocks refreshes them anyway.
local function refresh(s, net, holderOf, occupied, keepChain: boolean?)
	if not s.c.alive then
		return
	end
	local C = Signals.control
	local err = errorOf(s, net)
	local active = net and net.signals[s.c] == s
	local B = active and net.sigBlock[s]
	local holder = B and holderOf(B)
	local occ = B ~= nil and occupied(B)
	local res = holder ~= nil and not occ
	show(s, "Occupied", occ)
	show(s, "Reserved", res)
	show(s, "Error", err)
	local color = GREEN
	local state = "clear"
	local free, total = 0, 0
	if err ~= "" then
		state = "error"
	elseif not B then
		state = "noNetwork"
	elseif s.forceRed then
		state = "forceRed"
	elseif occ then
		state = "occupied"
	end
	if state ~= "clear" then
		color = RED
	elseif res then
		color = YELLOW
		state = "reserved"
	elseif s.chain and C then
		local last = s.chainState
		if keepChain and last then
			total, free = last[1], last[2]
		else
			total, free = C.chainExits(s, net, C.approachOf(s))
			if last then
				last[1], last[2] = total, free
			else
				s.chainState = { total, free }
			end
		end
		if free == total then
			color = GREEN
		elseif free == 0 then
			color = RED
			state = "noneFree"
		else
			color = BLUE
			state = "someFree"
		end
	end
	if s.chain and s.shown.Color ~= color and C then
		local M = net and net.mounts[s.mount]
		C.log("chain_color", {
			signal = s.id,
			mount = M and M.id or nil,
			side = s.side,
			color = COLOR_NAME[color],
			free = free,
			total = total,
		})
	end
	show(s, "Color", color)
	-- one light output per color, for signals with a lamp per color
	show(s, "Green", color == GREEN)
	show(s, "Yellow", color == YELLOW)
	show(s, "Red", color == RED)
	if s.chain then
		show(s, "Blue", color == BLUE)
	end
	show(s, "Icon", ICONS[state])
	local M = active and net.mounts[s.mount]
	if M then
		local e = C and C.lockOf(s.mount, s.side)
		local v
		if e then
			v = e.index
		elseif s.branch ~= nil then
			v = Network.clampBranch(M, s.side, s.branch)
		else
			v = field(s.mount, BRANCH_FIELD[s.side])
		end
		if v ~= nil then
			show(s, "Mount", v)
		end
	end
end

-- for the tests: refresh(s, net, holderOf, occupied) and the light colors
Signals.refresh = refresh
Signals.COLORS = { Green = GREEN, Yellow = YELLOW, Red = RED, Blue = BLUE }
Signals.ICONS = ICONS

-- the signals at the start of each block of the network in use, and the Chain Signals
-- whose chains reach each block
local byBlock, byBlockNet = {}, nil
local chainsByBlock = {}
-- Chain Signals whose blocks aren't listed yet (or are too many to list): refreshed on any
-- change, as Control.chainBlocksJob says nothing about them; the listing in progress
local unlisted = {}
local toList, toListAt = {}, 1
local listing = nil
-- mount sides listings visit between two looks at the clock, and at most per tick
local LIST_VISITS = 256
local LIST_TICK_VISITS = 2048
-- signals to refresh before the slow pass
local due = {}
local refreshAt = 1

local function addTo(map, B, s)
	local l = map[B]
	if not l then
		l = {}
		map[B] = l
	end
	table.insert(l, s)
end

-- Lists the blocks of the Chain Signals still to list, until deadline; a listing that runs
-- past it goes on in the next call.
local function listChains(net, deadline: number)
	local C = Signals.control
	if not (C and C.chainBlocksJob) then
		return
	end
	local left = LIST_TICK_VISITS
	while left > 0 and os.clock() < deadline do
		if not listing then
			if toListAt > #toList then
				return
			end
			local s = toList[toListAt]
			toListAt += 1
			if s.c.alive then
				listing = { s = s, job = C.chainBlocksJob(s, net) }
			end
		else
			local done, blocks = true, {}
			local job = listing.job
			if job then
				local before = job.visits
				done, blocks = C.chainBlocksStep(job, math.min(LIST_VISITS, left))
				left -= math.max(1, job.visits - before)
			end
			if done then
				local s = listing.s
				listing = nil
				if blocks then
					for B in blocks do
						addTo(chainsByBlock, B, s)
					end
					unlisted[s] = nil
				end
			end
		end
	end
end

-- Marks the Chain Signals whose chains reach block B for a refresh.
local function chainsThrough(B)
	for _, s in chainsByBlock[B] or {} do
		due[s] = true
	end
end

-- Refreshes the signals whose blocks changed (dirtyBlocks: block -> true), the Chain
-- Signals touched (signal -> true: their approaching train or its route changed) or whose
-- chains reach a changed block, and the rest in turn, a few per tick, so a network with
-- many signals costs little while trains stand still.
function Signals.update(net, holderOf, occupied, dirtyBlocks, touchedSignals, deadline: number)
	if net ~= byBlockNet then
		byBlockNet = net
		byBlock, chainsByBlock, unlisted = {}, {}, {}
		toList, toListAt, listing = {}, 1, nil
		if net then
			for sig, B in net.sigBlock do
				addTo(byBlock, B, sig)
			end
		end
		-- every signal's error or block may have changed
		for _, sig in list do
			due[sig] = true
			if sig.chain then
				unlisted[sig] = true
				table.insert(toList, sig)
			end
		end
	end
	local anyDirty = false
	for B in dirtyBlocks do
		anyDirty = true
		for _, sig in byBlock[B] or {} do
			due[sig] = true
		end
		chainsThrough(B)
	end
	for sig in touchedSignals or {} do
		if sig.chain then
			due[sig] = true
		end
	end
	if anyDirty then
		for sig in unlisted do
			due[sig] = true
		end
	end
	for sig in due do
		refresh(sig, net, holderOf, occupied)
		due[sig] = nil
		if os.clock() > deadline then
			return true
		end
	end
	if net and (listing or toListAt <= #toList) then
		listChains(net, deadline)
	end
	-- the slow pass: branch mirrors and anything missed, a full round about every second
	-- while there is time, at least one signal a tick
	local n = math.max(4, math.ceil(#list * Util.tickSeconds()))
	for _ = 1, math.min(n, #list) do
		if refreshAt > #list then
			refreshAt = 1
		end
		local sig = list[refreshAt]
		refreshAt += 1
		refresh(sig, net, holderOf, occupied, sig.chain and not unlisted[sig])
		if os.clock() > deadline then
			break
		end
	end
	return listing ~= nil or toListAt <= #toList
end

-- Hooks the signal components; safe to call again.
local subs = {}
function Signals.start(onChange)
	for _, sub in subs do
		pcall(function()
			sub:Disconnect()
		end)
	end
	subs = {}
	local function changed(ev)
		local s = signals[ev.component]
		if not s or (ev.field and not INPUTS[ev.field]) then
			return
		end
		local before = s.branch
		local branchChanged, redChanged = readInputs(s)
		local n = Network.current()
		if redChanged and n and n.sigBlock[s] then
			-- a chain through this signal's block sees its Force Red
			chainsThrough(n.sigBlock[s])
		end
		if branchChanged and s.branch ~= nil then
			local C = Signals.control
			local M = n and s.mount and n.mounts[s.mount]
			if C then
				C.bump()
			end
			if C and M then
				local to = Network.clampBranch(M, s.side, s.branch)
				local from = num(field(s.mount, BRANCH_FIELD[s.side])) or (before or 0)
				C.logStep(s.mount, s.side, from, to, C.lockOf(s.mount, s.side) == nil)
			end
		end
		due[s] = true
		onChange()
	end
	for _, id in IDS do
		local def = assert(Content.Component.Get(id), "no component " .. id)
		table.insert(
			subs,
			def.Attached:Observe(function(ev)
				-- a gate removed in the tick it was placed comes with no component
				if ev.component then
					add(ev.component)
					onChange()
				end
			end)
		)
		table.insert(
			subs,
			def.Detached:Observe(function()
				dropDead()
				onChange()
			end)
		)
		table.insert(subs, def.Changed:Observe(changed))
		table.insert(subs, def.Execute:Observe(changed))
	end
end

-- Every signal record, in the order the signals were placed.
function Signals.list()
	return list
end

return Signals
