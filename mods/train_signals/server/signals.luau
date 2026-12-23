--!nonstrict
-- The Rail Signal and Chain Signal gates, and the signal gates other mods add
-- (Signals.addKind). A signal finds its mount and side through its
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
local Routing = require("./routing")
local Util = require("./util")

local Signals = {}

local IDS = { "train_signals:rail_signal", "train_signals:chain_signal" }
local CHAIN = "train_signals:chain_signal"
local SIDE_OF_INPUT = { forwardBranch = Network.FRONT, backwardBranch = Network.BACK }
local BRANCH_FIELD = Network.BRANCH_FIELD
local num = Network.num
local away, mayLeave = Network.away, Routing.mayLeave
local field, show = Util.field, Util.show
local report = Helpers.logger()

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
	held = icon("f44", "circle-xmark"),
}

local NOT_WIRED = "Wire Mount Branch into a rail mount's Forward Branch or Backward Branch input."
local TWO_SIDES = "Mount Branch is wired into more than one Forward Branch or Backward Branch "
	.. "input. Wire it into only one."
local NOT_UPRIGHT =
	"Place the rail mount upright. To tilt or turn the rail, set the mount's Rail Angle."
local NO_RAILS = "No rail is linked to this side of the rail mount."
local CHECK_FAILED = "The mod this signal comes from couldn't check it, so it stays red. See the "
	.. "server's log."
Signals.MESSAGES = {
	NOT_WIRED = NOT_WIRED,
	TWO_SIDES = TWO_SIDES,
	NOT_UPRIGHT = NOT_UPRIGHT,
	NO_RAILS = NO_RAILS,
	CHECK_FAILED = CHECK_FAILED,
}

-- the most bytes of what a kind's check says a signal waits for
local HOLD_BYTES = 80
-- the slow pass asks a signal's kind this many seconds after it was last asked
local ASK_SECONDS = 1
-- seconds from one report of a kind's failed checks to the next, when the reason changed
local REPORT_SECONDS = 10

-- the fields this mod writes on every signal: a change to any other field is an input's
local OUTPUTS = {}
do
	local Spec = require("@lib_helpers/define/spec")
	for _, g in require("../define/gate_specs") :: { any } do
		for _, entry in g.ports do
			local p = Spec.port(entry)
			if p.output then
				OUTPUTS[p.name] = true
			end
		end
	end
end

-- component -> signal record
local signals = {}
local list = {}
local checkAt = 1

-- the kinds other mods added: component type -> { holds = function or nil, subs }
local kinds = {}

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
	local kind = Helpers.typeName(c)
	local k = kinds[kind]
	local s = {
		id = seq,
		c = c,
		kind = kind,
		chain = kind == CHAIN,
		mount = nil,
		side = nil,
		wireErr = "",
		-- whether its kind holds trains here: true, or what a train waits for as text.
		-- Until its first check, a signal with one lets nobody past.
		hold = k ~= nil and k.holds ~= nil,
		shown = {},
	}
	signals[c] = s
	table.insert(list, s)
	resolve(s)
	readInputs(s)
	Network.invalidate({ s.mount })
	return s
end

-- Forgets the signals whose component is gone, and those of kind gone when given.
local function dropDead(gone: string?)
	local keep, at = {}, {}
	for _, s in list do
		if s.c.alive and s.kind ~= gone then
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
-- chainBlocksJob(s, net) and chainBlocksStep(job, visits), approachOf(s), openTo(B, T),
-- bump(), and logStep and log for events.
Signals.control = nil

-- Added kinds ------------------------------------------------------------------------------

-- the signal whose kind is checking it now, and by signal, the signals whose checks looked
-- at it on this network: they are checked again when it changes
local checking = nil
local watchers = {}
-- signals to refresh once the ones due now are done
local again = {}
-- what was reported about each kind's check and when, as { text, at }, so a check that
-- keeps failing doesn't fill the log
local reported = {}

-- Whether signal s's kind has a check.
local function asks(s): boolean
	local k = kinds[s.kind]
	return k ~= nil and k.holds ~= nil
end

-- The signals trains reach next past signal s on network net: those they leave its block
-- by, over every branch, in the order the walk meets them. The list is kept until the
-- network changes.
local function after(s, net): { any }
	if s.after and s.afterNet == net then
		return s.after
	end
	local out = {}
	local M0, B = net and net.mounts[s.mount], net and net.sigBlock[s]
	if not (M0 and B) then
		return out
	end
	local seen = { [M0] = { [s.side] = true } }
	local queue, at = { { M0, s.side } }, 1
	while at <= #queue do
		local M, side = queue[at][1], queue[at][2]
		at += 1
		for _, L in M.sides[side] do
			local toB = away(L, M, side) > 0
			local N, ns = if toB then L.b else L.a, if toB then L.bs else L.as
			local leave = 3 - ns
			local been = seen[N]
			if not been then
				been = {}
				seen[N] = been
			end
			if not been[leave] then
				been[leave] = true
				local sig = N.sig[leave]
				if sig then
					table.insert(out, sig)
				elseif mayLeave(N, leave) then
					table.insert(queue, { N, leave })
				end
			end
		end
	end
	s.after, s.afterNet = out, net
	return out
end

Signals.after = after

-- Signal s for other mods (docs/api.md lists the fields). free says whether its own block
-- is, whatever its kind's check says: a check that asks another signal's light could keep
-- two signals green on each other's word. During a check, the blocks of the train coming up
-- to the signal being checked are free to it, or it could wait for itself.
local function info(s, net)
	local C = Signals.control
	local B = net and net.sigBlock[s]
	local T = C and C.approachOf(s)
	return {
		component = s.c,
		kind = s.kind,
		chain = s.chain == true,
		mount = s.mount,
		side = s.side,
		block = B and B.id,
		light = COLOR_NAME[s.shown.Color] or "red",
		free = B ~= nil and signals[s.c] == s and not s.forceRed and not s.failed and errorOf(
			s,
			net
		) == "" and C ~= nil and C.openTo(B, if checking then C.approachOf(checking) else nil),
		train = T and T.id,
	}
end

-- Every signal, as info gives them.
function Signals.infos(net): { any }
	local out = {}
	for _, s in list do
		table.insert(out, info(s, net))
	end
	return out
end

-- The signals after the one with component c, as info gives them; nil when c is no signal.
function Signals.infosAfter(c, net): { any }?
	-- one removed since net was built still has its place on it
	local s = signals[c] or (net and net.signals[c])
	if not s then
		return nil
	end
	local out = {}
	for _, x in after(s, net) do
		if checking then
			watchers[x] = watchers[x] or {}
			watchers[x][checking] = true
		end
		table.insert(out, info(x, net))
	end
	return out
end

-- Asks signal s's kind whether it holds trains there: false, true, or what a train waits
-- for as text; and whether the check failed, which holds them. It runs in a coroutine: a
-- check that waits would stop the tick loop.
local function askKind(s, net): (boolean | string, boolean)
	local k = kinds[s.kind]
	if not (k and k.holds) then
		return false, false
	end
	local outer = checking
	checking = s
	local co = coroutine.create(k.holds)
	local ok, r = coroutine.resume(co, info(s, net))
	checking = outer
	if coroutine.status(co) == "suspended" then
		pcall(coroutine.close, co)
		ok, r = false, "holds can't wait"
	elseif ok and not (r == nil or type(r) == "boolean" or type(r) == "string") then
		ok, r = false, `holds gave a {type(r)}: return true, false, or a text`
	end
	if not ok then
		local told, text = pcall(tostring, r)
		text = if told then text else "an error with no text"
		local last, now = reported[s.kind], os.clock()
		if not last or (last.text ~= text and now - last.at > REPORT_SECONDS) then
			reported[s.kind] = { text = text, at = now }
			report(`checking a signal of {s.kind} failed: {text}`)
		end
		return true, true
	end
	if type(r) == "string" then
		return if r == "" then true else Helpers.cut(r, HOLD_BYTES, "…"), false
	end
	return r == true, false
end
Signals.askKind = askKind

-- the Chain Signals whose chains reach each block of the network in use
local chainsByBlock = {}

-- Writes signal s's outputs from its block's state. With keep, a Chain Signal whose blocks
-- are all clear keeps the chain's state from its last search instead of searching again, and
-- a signal of an added kind what its kind said less than ASK_SECONDS ago: the slow pass
-- passes it, as a change in what they looked at refreshes them anyway (for a Chain Signal,
-- once its blocks are listed).
local function refresh(s, net, holderOf, occupied, keep: boolean?)
	if not s.c.alive then
		return
	end
	local C = Signals.control
	local err = errorOf(s, net)
	local active = net and net.signals[s.c] == s
	local B = active and net.sigBlock[s]
	-- one with a check lets nobody past before it was asked on this network
	local hold, failed = asks(s), false
	if not hold or not B or err ~= "" then
		s.askedAt = nil
	else
		local now = os.clock()
		if keep and s.askedAt and now - s.askedAt < ASK_SECONDS then
			hold, failed = s.hold, s.failed
		else
			s.askedAt = now
			hold, failed = askKind(s, net)
		end
		if failed then
			err = CHECK_FAILED
		end
	end
	local held = (s.hold or false) ~= false
	s.hold, s.failed = hold, failed
	if (hold ~= false) ~= held then
		if C then
			-- cached walks, and the chains through this signal, saw the old state
			C.bump()
		end
		for _, x in B and chainsByBlock[B] or {} do
			again[x] = true
		end
	end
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
	elseif hold then
		color = RED
		state = "held"
	elseif s.chain and C then
		local last = s.chainState
		if keep and last then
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
	if s.state ~= state then
		s.state = state
		for x in watchers[s] or {} do
			again[x] = true
		end
	end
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

-- for the tests: refresh(s, net, holderOf, occupied), whether signal s is to be refreshed
-- again because of another, and the light colors
Signals.refresh = refresh
function Signals.isDueAgain(s): boolean
	return again[s] == true
end
Signals.COLORS = { Green = GREEN, Yellow = YELLOW, Red = RED, Blue = BLUE }
Signals.ICONS = ICONS

-- the signals at the start of each block of the network in use
local byBlock, byBlockNet = {}, nil
-- Chain Signals whose blocks aren't listed yet (or are too many to list): refreshed on any
-- change, as Control.chainBlocksJob says nothing about them; the listing in progress
local unlisted = {}
local toList, toListAt = {}, 1
local listing = nil
-- mount sides listings visit between two looks at the clock, and at most per tick
local LIST_VISITS = 256
local LIST_TICK_VISITS = 2048
-- signals to refresh before the slow pass, and how many times in a tick the signals that
-- look at one that changed are refreshed after it
local due = {}
local CHANGE_ROUNDS = 8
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

-- Refreshes the signals whose blocks changed (dirtyBlocks: block -> true) and those that
-- looked at them, the Chain Signals and the signals with a check touched (signal -> true:
-- their approaching train or its route changed), the Chain Signals whose chains reach a
-- changed block, and the rest in turn, a few per tick, so a network with many signals costs
-- little while trains stand still.
function Signals.update(net, holderOf, occupied, dirtyBlocks, touchedSignals, deadline: number)
	if net ~= byBlockNet then
		byBlockNet = net
		byBlock, chainsByBlock, unlisted, watchers = {}, {}, {}, {}
		toList, toListAt, listing = {}, 1, nil
		if net then
			for sig, B in net.sigBlock do
				addTo(byBlock, B, sig)
			end
		end
		-- every signal's error or block may have changed
		for _, sig in list do
			due[sig] = true
			sig.after, sig.afterNet = nil, nil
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
			-- another train may be in the way now, with the signal as red as before
			for x in watchers[sig] or {} do
				due[x] = true
			end
		end
		chainsThrough(B)
	end
	for sig in touchedSignals or {} do
		if sig.chain or asks(sig) then
			due[sig] = true
		end
	end
	if anyDirty then
		for sig in unlisted do
			due[sig] = true
		end
	end
	for _ = 1, CHANGE_ROUNDS do
		local late = false
		for sig in due do
			refresh(sig, net, holderOf, occupied)
			due[sig] = nil
			if os.clock() > deadline then
				late = true
				break
			end
		end
		for sig in again do
			due[sig] = true
		end
		table.clear(again)
		if late then
			return true
		elseif next(due) == nil then
			break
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
		refresh(sig, net, holderOf, occupied, not unlisted[sig])
		if os.clock() > deadline then
			break
		end
	end
	return listing ~= nil or toListAt <= #toList
end

-- Hooking the components --------------------------------------------------------------------

local function disconnect(subs)
	for _, sub in subs do
		pcall(function()
			sub:Disconnect()
		end)
	end
	table.clear(subs)
end

-- what Signals.start was given: called when a signal is placed, removed, or changed
local onChange = nil

local function changed(ev)
	local s = signals[ev.component]
	if not s or (ev.field and OUTPUTS[ev.field]) then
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

-- Hooks the components of type id, those already placed included, and adds the hooks to
-- subs; does nothing when there is no such component.
local function hook(id: string, subs)
	local def = Content.Component.Get(id)
	if not def then
		return
	end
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

-- Hooks the signal components, and those of the kinds added before; safe to call again.
local ownSubs = {}
function Signals.start(fn)
	onChange = fn
	disconnect(ownSubs)
	for _, id in IDS do
		assert(Content.Component.Get(id), "no component " .. id)
		hook(id, ownSubs)
	end
	for id, k in kinds do
		disconnect(k.subs)
		hook(id, k.subs)
	end
end

-- Whether component c is a signal, of any kind.
function Signals.isSignal(c): boolean
	return signals[c] ~= nil
end

-- Raises an error at the caller's caller while a kind's check runs: what is a signal, and
-- the network, can't change under it.
function Signals.notInCheck()
	if checking then
		error("holds can't change the signals", 3)
	end
end

-- Darkens alive signal s, which is about to stop being one, to a red light.
local function putOut(s)
	for name, value in
		{
			Color = RED,
			Green = false,
			Yellow = false,
			Red = true,
			Occupied = false,
			Reserved = false,
			Error = "",
			Icon = ICONS.noNetwork,
		} :: { [string]: any }
	do
		show(s, name, value)
	end
end

-- Makes the components of type id signals too: they split blocks as Rail Signals do, and
-- holds(signal), when given, may hold trains there (askKind). Adding id again replaces its
-- holds. Returns a function that takes the kind away again, unless id was added again since.
function Signals.addKind(id: string, holds: ((any) -> (boolean | string)?)?): () -> ()
	Signals.notInCheck()
	local old = kinds[id]
	if old then
		disconnect(old.subs)
	end
	local k = { holds = holds, subs = {} }
	kinds[id] = k
	reported[id] = nil
	for _, s in list do
		if s.kind == id then
			due[s] = true
		end
	end
	if onChange then
		hook(id, k.subs)
	end
	return function()
		Signals.notInCheck()
		if kinds[id] ~= k then
			return
		end
		disconnect(k.subs)
		kinds[id] = nil
		for _, s in list do
			if s.kind == id then
				due[s], again[s] = nil, nil
				if s.c.alive then
					putOut(s)
				end
			end
		end
		dropDead(id)
		if onChange then
			onChange()
		end
	end
end

-- Whether id is the type of one of the mod's own signals.
function Signals.isOwn(id: string): boolean
	return table.find(IDS, id) ~= nil
end

-- Every signal record, in the order the signals were placed.
function Signals.list()
	return list
end

return Signals
