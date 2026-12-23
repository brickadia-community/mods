--!nonstrict
-- The Lua API other scripts require as "@train_signals/server/api". See docs/api.md.

local Network = require("./network")
local Signals = require("./signals")
local TrainList = require("./trains")
local Control = require("./control")
local Routing = require("./routing")
local Stats = require("./stats")
local Stations = require("./stations")
local Events = require("./events")

local Trains = {}

Trains.FRONT, Trains.BACK = Network.FRONT, Network.BACK

local function sideOf(side): number
	if side == "Front" or side == "front" then
		return Network.FRONT
	elseif side == "Back" or side == "back" then
		return Network.BACK
	elseif side == 1 or side == 2 then
		return side
	end
	error('side must be "Front", "Back", Trains.FRONT, or Trains.BACK', 3)
end

local function mountRecord(mount)
	local n = Network.current()
	return n and n.mounts[mount]
end

-- A junction's state: { branch, branches, heldBy }, where heldBy is the id of the train
-- that has it locked, or nil.
function Trains.junction(mount, side)
	local s = sideOf(side)
	local M = mountRecord(mount)
	local e = Control.lockOf(mount, s)
	return {
		branch = if M then Control.branchIndex(M, s) else 0,
		branches = if M then #M.sides[s] else 0,
		heldBy = if e then e.train.id else nil,
	}
end

-- Sets a junction's branch (whole, and within its branches), unless mount isn't a rail
-- mount, a train has it locked, or its signal has Branch Override set: true, or false and
-- the reason.
function Trains.setBranch(mount, side, index: number): (boolean, string?)
	local s = sideOf(side)
	local M = mountRecord(mount)
	local from = if M then Control.branchIndex(M, s) else 0
	local ok, why = Control.setBranch(mount, s, index)
	local to = if M
		then Network.clampBranch(M, s, index)
		else Network.clampIndex(index, Network.railCount(mount, s))
	Control.logStep(mount, s, from, to, ok)
	return ok, why
end

-- Sets the function asked for a junction's branch when a train reserves the block it is
-- in, before the junction locks: fn(trainId, mount, side, branches) returns the branch
-- (from 0 at the left), or nil to leave it to the train's route. nil removes the function.
function Trains.setRouteHook(fn: ((number, any, number, number) -> number?)?)
	if fn ~= nil and type(fn) ~= "function" then
		error("give a function that picks a branch, or nil to remove it", 2)
	end
	Routing.setHook(fn)
end

-- Sets the Stations routes lead to, beside the Station gates: a list of { id, name, mount,
-- side, limit, priority, enabled }, where mount is a rail mount component and side, when
-- given, the side a train leaves the mount through as it arrives. id is the Station's own,
-- kept as a string (default: its place in the list), limit the train limit (nil or -1:
-- none; 0 closes the Station), priority 0 to 255 (default 50), and enabled false closes it.
-- Stations with one name share it; a Station is full when that many trains' routes end at
-- it, or stand at it to leave. Entries with no name or no mount are left out; returns how
-- many were. Two entries with one id raise an error. Calling it again with the same
-- Stations changes only their limits, priorities, and enabled, so routes stay; a Station
-- added, removed, or given another name, mount, or side makes every train look again.
function Trains.setStops(list: { any }): number
	local out = {}
	local skipped = 0
	local seen = {}
	for i, st in list do
		local name = type(st) == "table" and st.name
		if type(name) ~= "string" or name == "" or st.mount == nil then
			skipped += 1
			continue
		end
		local id = tostring(if st.id ~= nil then st.id else i)
		if seen[id] then
			error(`two Stations have the id {id}`, 2)
		end
		seen[id] = true
		local limit = Network.num(st.limit)
		local priority = Network.num(st.priority)
		table.insert(out, {
			id = "api:" .. id,
			name = name,
			mount = st.mount,
			side = if st.side ~= nil then sideOf(st.side) else nil,
			limit = if limit == nil or limit < 0 then nil else math.floor(limit),
			priority = if priority then math.clamp(math.floor(priority), 0, 255) else nil,
			enabled = st.enabled ~= false,
		})
	end
	Stations.setApiStops(out)
	return skipped
end

-- Sends train id to the station named name (nil: none). The train's route sets each
-- junction it reserves; Trains.trains() shows the route's state. A train standing at its
-- station leaves. A train with a Train Controller takes its front controller's Station
-- instead.
function Trains.setStation(id: number, name: string?)
	local T = TrainList.all()[id]
	if not T then
		return false
	end
	Control.setStation(T, name)
	return true
end

-- Calls fn(event) each time a train stops at a Station, until the function it returns is
-- called: event is { train, name, station, mount, time }, with the train's id and its Train
-- Controller's Name, the Station's name and rail mount, and os.clock() when it stopped.
function Trains.onArrived(fn: (Events.Event) -> ()): () -> ()
	return Events.subscribe("arrived", fn)
end

-- Calls fn(event) each time a train leaves a Station it stood at, as onArrived does.
function Trains.onDeparted(fn: (Events.Event) -> ()): () -> ()
	return Events.subscribe("departed", fn)
end

-- The id of the block the rails leaving mount's side are in, or nil.
function Trains.blockOf(mount, side): number?
	local M = mountRecord(mount)
	local L = M and M.sides[sideOf(side)][1]
	return L and L.block.id
end

local function trainInfo(T)
	local held = {}
	for B in T.held do
		table.insert(held, B.id)
	end
	table.sort(held)
	local fs = {}
	for _, F in T.followers do
		table.insert(fs, {
			kind = F.kind,
			x = F.x,
			y = F.y,
			z = F.z,
			rail = F.link and F.link.id or nil,
			block = F.link and F.link.block.id or nil,
			grid = F.grid,
			scale = F.scale,
		})
	end
	return {
		id = T.id,
		name = T.name,
		managed = T.managed == true,
		speed = T.speed or 0,
		cap = if T.cap and T.cap < 1e8 then T.cap else nil,
		limit = T.limit and T.limit.kind or nil,
		signal = T.limit and T.limit.signal and T.limit.signal.c or nil,
		distance = if T.D and T.D < 1e8 then T.D / 10 else nil,
		front = if T.lead then Control.frontAhead(T, T.lead, os.clock()) / 10 else nil,
		braking = Control.brakingOf(T),
		followRate = T.k,
		blocked = T.blocked == true,
		waitingFor = Stations.waitingFor(T),
		error = T.error,
		station = T.station,
		route = T.routeStatus,
		routedTo = T.stopComp,
		parked = if T.parked then T.parked.station else nil,
		passing = if T.passing then T.passing.M.c else nil,
		stopDistance = if T.stopDistance and T.stopDistance >= 0 then T.stopDistance else nil,
		lastStation = T.lastStation,
		held = held,
		followers = fs,
		grids = T.grids,
	}
end

-- Every train the mod knows, as docs/api.md lists the fields. Speeds are in studs per
-- second, braking in studs per second per second, followRate per second, and distance and
-- stopDistance in studs; signal is the gate at the limit point, or nil.
function Trains.trains(): { any }
	local out = {}
	for _, T in TrainList.all() do
		table.insert(out, trainInfo(T))
	end
	table.sort(out, function(a, b)
		return a.id < b.id
	end)
	return out
end

-- The train holding block id, or nil.
function Trains.holderOf(blockId: number): number?
	local n = Network.current()
	local B = n and n.blocks[blockId]
	local T = B and Control.holderOf(B)
	return T and T.id
end

-- Every pair of rails that cross or touch with no mount between them, so they share a
-- block: { x, y, rails = { id, id }, block, gap, crossing }.
function Trains.crossings(): { any }
	local n = Network.current()
	local out = {}
	for _, c in if n then n.crossings else {} do
		table.insert(out, {
			x = c.x,
			y = c.y,
			rails = { c.a.id, c.b.id },
			block = c.a.block.id,
			-- studs between the center lines, and whether they cross
			gap = (c.gap or 0) / 10,
			crossing = c.crossing ~= false,
		})
	end
	return out
end

-- Turns the coloring of rail mounts by block on or off while the server runs, in place of
-- the Train Settings rule's Color Rails by Block; nil goes back to the rule. When off,
-- mounts keep their colors.
function Trains.setColoring(on: boolean?)
	Network.setColoring(on)
end

-- Network sizes and build times.
function Trains.network()
	return Network.stats()
end

-- Milliseconds each part of the tick loop took, and poll and walk counts.
function Trains.stats()
	local s = Control.stats
	return {
		ticks = Stats.read(),
		polls = s.polls,
		pollMs = s.pollSeconds * 1000,
		walks = s.walks,
		walkMs = s.walkSeconds * 1000,
		walkHits = s.walkHits,
		pollMaxMs = s.pollMax * 1000,
		locks = Control.lockCount(),
		tickSeconds = Control.tickSeconds(),
		routes = if Control.router then Control.router.stats else nil,
	}
end

function Trains.resetStats()
	Stats.reset()
	local s = Control.stats
	s.polls, s.pollSeconds, s.walks, s.walkSeconds, s.walkHits, s.pollMax = 0, 0, 0, 0, 0, 0
end

-- Turns the event log on or off; Trains.events() takes the events logged since the last call.
function Trains.record(on: boolean)
	Control.record(on)
end

function Trains.events(): { any }
	return Control.takeEvents()
end

-- Every mount of the network in use, as { id, component, block, colorBlock, color = { r,
-- g, b }, shown = { r, g, b } }: its block, the block whose color it shows and that color
-- (nil when it keeps its own), and the color the brick shows.
function Trains.mounts(): { any }
	local n = Network.current()
	local out = {}
	if not n then
		return out
	end
	for _, M in n.mountList do
		local e = { id = M.id, component = M.c, block = M.block and M.block.id }
		local C = Network.mountBlock(M)
		if C then
			local r, g, b = Network.colorOf(C)
			e.colorBlock = C.id
			e.color = { r, g, b }
		end
		local ok, c = pcall(function()
			return M.brick.color
		end)
		if ok and c then
			e.shown = { c.r, c.g, c.b }
		end
		table.insert(out, e)
	end
	return out
end

-- Every signal: { component, kind, chain, mount, side, block, light, free, train }, where
-- kind is its gate's component type, light "green", "yellow", "red", or "blue", free whether
-- its own block is free and its Force Red off, and train the id of the train coming up to it.
function Trains.signals(): { any }
	return Signals.infos(Network.current())
end

-- The signals trains reach next past signal, a signal gate's component: those at the ends
-- of its block, over every branch, as Trains.signals() gives them.
function Trains.signalsAfter(signal): { any }
	local list = Signals.infosAfter(signal, Network.current())
	if not list then
		error("give a signal gate's component", 2)
	end
	return list
end

-- Makes gate, the component type of a gate with the ports in define/signal_ports.luau, a
-- signal like a Rail Signal. options.holds(signal), when given, is asked whether to hold
-- trains there though the block is free: it returns true, or a text for Waiting For, to
-- hold them, and false or nil to let them past. It is asked when the signal, or one that
-- it looked at with Trains.signalsAfter, changes, and about once a second. It can't wait.
-- Adding a gate again replaces its options. Returns a function that takes the kind away.
function Trains.addSignalKind(gate: string, options: { holds: ((any) -> any)? }?): () -> ()
	if type(gate) ~= "string" or not Content.Component.Get(gate) then
		error(`there is no component {tostring(gate)}`, 2)
	elseif Signals.isOwn(gate) then
		error(`{gate} is a signal already`, 2)
	elseif options ~= nil and type(options) ~= "table" then
		error("give options as a table", 2)
	end
	Signals.notInCheck()
	local holds = options and options.holds
	if holds ~= nil and type(holds) ~= "function" then
		error("options.holds is a function", 2)
	end
	return Signals.addKind(gate, holds)
end

-- Starts a train scan now instead of waiting for the next one.
function Trains.rescan()
	TrainList.rescanSoon()
end

-- Asks for the network to be built again.
function Trains.rebuild()
	Signals.notInCheck()
	Network.invalidate()
end

return Trains
