--!nonstrict
-- The Station and Train Controller gates.
--
-- A Station finds its rail mount through the wire into its Mount input (from the mount's
-- Train Nearby output). Trains sent to its Station Name stop there when they leave the
-- mount through its Front: a train heading for that name stops with its front at the
-- mount, and trains heading the other way pass it. Its Limit, Priority, and Enabled go to
-- the router with it.
--
-- A train needs one Train Controller, on any car: cars joined by joints are one train
-- (trains.luau). Controllers may also chain from car to car, each one's Next Car into the
-- Previous Car of the controller on the car behind, which joins cars no joint connects; the
-- one with no Previous Car heads the chain. The head controller's inputs drive the train,
-- and its Name names it in errors and the log: Station sends it to a Station (and changing
-- it makes the train leave the one it stands at); Top Speed, when not 0, caps the
-- followers' speed, Acceleration and Braking, when not 0, replace the Train Settings
-- rule's, and Front Offset, when 0 or more, sets how far the train's front is ahead of its
-- front follower instead of the mod measuring it from the cars. Branch Up and Branch
-- Down, on any controller of a train with no Station, step the first junction ahead that
-- none of its cars has reached (Control.stepBranch). Every controller of the train shows
-- its state; the head one pulses Arrived and Departed, in the same update as the Lua API's
-- events.

local Helpers = require("@lib_helpers/server/api")
local Network = require("./network")
local Trains = require("./trains")
local Control = require("./control")
local Events = require("./events")
local Speed = require("./speed")
local Util = require("./util")

local Stations = {}

local STATION = "train_signals:station"
local CONTROLLER = "train_signals:train_controller"
local FRONT, BACK = Network.FRONT, Network.BACK
-- ticks between two looks at a gate's wires, and between two reads of a gate's inputs
-- that no change has marked (a Train Controller's Station is read every tick)
local WIRE_TICKS = 30
local READ_TICKS = 30

local NO_MOUNT = "Wire a rail mount's Train Nearby output into Mount Nearby Train."
local NO_NAME = "Give the Station a Station Name."
local NOT_UPRIGHT =
	"Place the rail mount upright. To tilt or turn the rail, set the mount's Rail Angle."
local NO_RAILS = "No rail is linked to this rail mount's Back, so no train can arrive here."
local NO_TRAIN = "This car has no rail follower, and no joint connects it to a car that has one."
local TWO_CONTROLLERS = "This train has another Train Controller. Remove one of them, or wire "
	.. "the Next Car of the one in front into the Previous Car of the one behind."
-- bytes of a player's name that go into an error, and the most an error may have
local NAME_BYTES = 48
local ERROR_BYTES = 256

local read, show, num = Util.field, Util.show, Network.num
local typeName = Helpers.typeName

local function pulse(r, name: string)
	Util.write(r.c, name, true)
end

-- name, cut short for a message.
local function nameIn(name: string): string
	return Helpers.cut(name, NAME_BYTES, "…")
end

-- The messages Stations and Train Controllers show, and those built from a name.
Stations.MESSAGES = {
	NO_MOUNT = NO_MOUNT,
	NO_NAME = NO_NAME,
	NOT_UPRIGHT = NOT_UPRIGHT,
	NO_RAILS = NO_RAILS,
	NO_TRAIN = NO_TRAIN,
	TWO_CONTROLLERS = TWO_CONTROLLERS,
}
local function noTrack(station: string): string
	return `No track leads to a Station named {nameIn(station)}.`
end
local function allFull(station: string): string
	return `Every Station named {nameIn(station)} is full or closed. The train waits until one `
		.. "has room."
end
Stations.noTrack, Stations.allFull = noTrack, allFull

-- What Waiting For shows when it isn't a train's name
local FORCE_RED = "a signal with Force Red on"
local FACING_AWAY = "a signal that faces the other way"
local RED_SIGNAL = "a red signal"
Stations.WAITS = {
	FORCE_RED = FORCE_RED,
	FACING_AWAY = FACING_AWAY,
	RED_SIGNAL = RED_SIGNAL,
}
local function roomAt(station: string): string
	return `room at {nameIn(station)}`
end
local function wayTo(station: string): string
	return `a way to {nameIn(station)}`
end
Stations.roomAt, Stations.wayTo = roomAt, wayTo

-- The error a Train Controller of the train named trainName shows for err: the name first.
local function controllerError(trainName: string?, err: string): string
	if err ~= "" and trainName then
		err = `{nameIn(trainName)}: {err}`
	end
	return Helpers.cut(err, ERROR_BYTES, "…")
end
Stations.controllerError = controllerError

-- the fields each gate reads: a change to any other field is the mod's own output; and
-- the most each number input may be, by field name
local INPUTS = {}
local MAX = {}
do
	local Spec = require("@lib_helpers/define/spec")
	for _, g in require("../define/train_specs") :: { any } do
		local set = {}
		for _, entry in g.ports do
			if entry.exec then
				if entry.input then
					set[entry.exec] = true
				end
			else
				local p = Spec.port(entry)
				if not p.output then
					set[p.name] = true
					if p.extra and type(p.extra.max) == "number" then
						MAX[p.name] = p.extra.max
					end
				end
			end
		end
		INPUTS["train_signals:" .. g.id] = set
	end
end

-- component -> record
local stations = {}
local controllers = {}
local seq = 0
-- the Stations Trains.setStops gave, and the list the router has; stopsDirty is set when a
-- Station's name or mount may have changed, or a Station came or went
local apiStops = {}
local stopKey = nil
local stopsDirty = true
-- arrivals and departures from Control, handled in the next update
local queue = {}

Stations.all = stations
Stations.controllers = controllers

-- Stations ---------------------------------------------------------------------------------

-- Re-reads where station r's Mount wire comes from.
local function resolveStation(r)
	local mount = nil
	pcall(function()
		for _, w in r.c.inputWires do
			if w.input.name == "Mount" and w.source and Network.isMount(w.source) then
				mount = w.source
			end
		end
	end)
	r.mount = mount
end

local function readStation(r)
	local name = read(r.c, "StationName")
	r.name = if type(name) == "string" then name else ""
	local limit = num(read(r.c, "Limit"))
	r.limit = if limit == nil or limit < 0 then nil else math.floor(limit)
	local p = num(read(r.c, "Priority")) or 50
	r.priority = math.clamp(math.floor(p), 0, 255)
	r.enabled = read(r.c, "Enabled") ~= false
end

-- The router's Stations: every Station gate with a mount and a name, then the Lua API's.
-- Limits, priorities, and Enabled go into the records in place; the list goes to the
-- router only when it changed.
local function syncStops()
	for _, r in stations do
		local s = r.stop
		if s and r.c.alive and r.mount and r.name ~= "" then
			if s.name ~= r.name or s.mount ~= r.mount then
				stopsDirty = true
			end
			-- read in place by the router's searches
			local opened = (s.enabled == false and r.enabled)
				or (s.limit ~= nil and (r.limit == nil or r.limit > s.limit))
			s.limit, s.priority, s.enabled = r.limit, r.priority, r.enabled
			if opened and Control.router then
				Control.router:stopsChanged()
			end
		elseif s or (r.c.alive and r.mount and r.name ~= "") then
			stopsDirty = true
		end
	end
	if not stopsDirty then
		return
	end
	stopsDirty = false
	-- a name, mount, or side change shows as a new stop record, so the key names records
	local list, parts = {}, {}
	for _, r in stations do
		if r.c.alive and r.mount and r.name ~= "" then
			local s = r.stop
			if not s or s.name ~= r.name or s.mount ~= r.mount then
				s = { id = r.id, name = r.name, mount = r.mount, side = FRONT }
				r.stop = s
			end
			s.limit, s.priority, s.enabled = r.limit, r.priority, r.enabled
			table.insert(list, s)
			table.insert(parts, tostring(s))
		else
			r.stop = nil
		end
	end
	for _, s in apiStops do
		table.insert(list, s)
		table.insert(parts, tostring(s))
	end
	table.sort(parts)
	local key = table.concat(parts, "\n")
	if key ~= stopKey and Control.router then
		stopKey = key
		table.sort(list, function(a, b)
			return tostring(a.id) < tostring(b.id)
		end)
		Control.router:setStops(list)
		Control.stopsMoved(Network.current())
	end
end

-- Sets the Stations of the Lua API (Trains.setStops): { id, name, mount, side, limit,
-- priority, enabled }, each id once. A Station whose id, name, mount, and side stay the
-- same keeps its record, its limit, priority, and enabled changing in place; the router
-- gets the list again only when a Station came, went, or changed one of those.
function Stations.setApiStops(list)
	local old = {}
	for _, s in apiStops do
		old[s.id] = s
	end
	local out = {}
	local changed = #list ~= #apiStops
	local opened = false
	for _, e in list do
		local s = old[e.id]
		if s and s.name == e.name and s.mount == e.mount and s.side == e.side then
			if
				(s.enabled == false and e.enabled ~= false)
				or (s.limit ~= nil and (e.limit == nil or e.limit > s.limit))
			then
				opened = true
			end
			s.limit, s.priority, s.enabled = e.limit, e.priority, e.enabled
		else
			s = e
			changed = true
		end
		table.insert(out, s)
	end
	apiStops = out
	if opened and Control.router then
		Control.router:stopsChanged()
	end
	if changed then
		stopsDirty = true
	end
	syncStops()
end

local function stationError(r, net): string
	if not r.mount then
		return NO_MOUNT
	end
	if r.name == "" then
		return NO_NAME
	end
	local M = net and net.mounts[r.mount]
	if M and not M.upright then
		return NOT_UPRIGHT
	end
	if M and #M.sides[BACK] == 0 then
		return NO_RAILS
	end
	return ""
end

local function refreshStation(r, net)
	local s = r.stop
	local router = Control.router
	local heading = if s and router then router:reserved(s) else 0
	local present = r.present ~= nil
	local M = net and r.mount and net.mounts[r.mount]
	local L = M and M.sides[BACK][1]
	show(r, "Present", present)
	show(r, "Heading", heading)
	show(r, "Coming", heading > (if present then 1 else 0))
	show(r, "Occupied", L ~= nil and Control.occupied(L.block))
	show(r, "Full", s ~= nil and r.limit ~= nil and heading >= r.limit)
	show(r, "Error", stationError(r, net))
end

-- The Station gate record of router record s, or nil.
local function stationOf(s)
	for _, r in stations do
		if r.stop == s then
			return r
		end
	end
	return nil
end

-- Whether a Station other than s with this name is open.
local function otherOpen(name: string, s): boolean
	for _, r in stations do
		local t = r.stop
		if t and t ~= s and t.name == name and t.enabled ~= false and t.limit ~= 0 then
			return true
		end
	end
	for _, t in apiStops do
		if t ~= s and t.name == name and t.enabled ~= false and t.limit ~= 0 then
			return true
		end
	end
	return false
end

-- Whether no Station of parked train T's name is open but the one it stands at.
function Stations.onlyStop(T): boolean
	local p = T.parked
	return p ~= nil and p.station ~= nil and not otherOpen(p.station, p.stop)
end

-- Controllers ------------------------------------------------------------------------------

-- Re-reads controller r's chain wires: the controller ahead, and those behind.
local function resolveController(r)
	local prev, nexts = nil, {}
	pcall(function()
		for _, w in r.c.inputWires do
			local src = w.source
			if
				w.input.name == "PreviousCar"
				and src
				and src.alive
				and typeName(src) == CONTROLLER
			then
				prev = src
			end
		end
		for _, w in r.c.outputWires do
			local t = w.target
			if w.output.name == "NextCar" and t and t.alive and typeName(t) == CONTROLLER then
				table.insert(nexts, t)
			end
		end
	end)
	r.prev, r.nexts = prev, nexts
	local ok, g = pcall(function()
		return r.c.brick.grid
	end)
	r.grid = if ok then g else nil
end

-- The controllers from head along Next Car wires, in order, with byComponent the records
-- by component (default every controller's); a loop ends the chain.
local function chainFrom(head, byComponent)
	local records = byComponent or controllers
	local out, seen = {}, {}
	local r = head
	while r and not seen[r] do
		seen[r] = true
		table.insert(out, r)
		local nx = nil
		for _, c in r.nexts or {} do
			nx = nx or records[c]
		end
		r = nx
	end
	return out
end

local function errorOf(T): string
	if T.error then
		return T.error
	end
	if T.station and T.routeStatus == "none" then
		return noTrack(T.station)
	end
	if T.station and T.routeStatus == "full" then
		return allFull(T.station)
	end
	return T.stepError or ""
end

-- The own speeds of the followers the mod slows, kept in the head controller's hidden
-- OwnSpeeds field so a saved world gets them back (speed.luau). Entries a controller kept
-- that no follower has taken yet stay for PENDING_SECONDS, for cars that join the train
-- late as a world loads.
local OWN = "OwnSpeeds"
local PENDING_SECONDS = 60

local function keepOwnSpeeds(T, head, list, net, now: number)
	-- a controller's saved entries, read once
	for _, r in list do
		if r.ownPending == nil then
			local text = read(r.c, OWN)
			r.ownPending = if type(text) == "string" and text ~= ""
				then Speed.parseOwn(text)
				else {}
			r.ownSince = now
			T.ownWritten = nil
		end
	end
	if T.ownFor ~= T.followers then
		T.ownFor = T.followers
		if Speed.needsRestore(T) then
			local entries = {}
			for _, r in list do
				for _, e in r.ownPending do
					table.insert(entries, e)
				end
				r.ownPending = {}
			end
			head.ownPending = Speed.restoreOwn(T, entries, head.grid, net)
			if #head.ownPending < #entries then
				-- a saved Speed below 0 drives it backward
				Control.headAgain(T)
			end
			T.ownWritten = nil
		end
	end
	local v = Speed.ownVersion()
	if T.ownWritten == v and T.ownHead == head then
		return
	end
	T.ownWritten, T.ownHead = v, head
	local extra = {}
	for _, r in list do
		if #r.ownPending > 0 and now - r.ownSince > PENDING_SECONDS then
			r.ownPending = {}
		end
		for _, e in r.ownPending do
			table.insert(extra, e.text)
		end
	end
	local text, key = Speed.ownText(T, head.grid, extra)
	if key ~= head.ownKey then
		head.ownKey = key
		Util.write(head.c, OWN, text)
	end
	for _, r in list do
		if r ~= head and r.ownKey ~= "" then
			r.ownKey = ""
			Util.write(r.c, OWN, "")
		end
	end
end
Stations.keepOwnSpeeds = keepOwnSpeeds

-- Branch Up and Branch Down pulses, as { component, dir }, run at the next update
local steps = {}

local function runSteps(trainOf)
	local list = steps
	steps = {}
	for _, e in list do
		local r = controllers[e[1]]
		local T = r and r.grid and trainOf[r.grid]
		if T then
			local ok, why = Control.stepBranch(T, e[2])
			T.stepError = if ok then nil else why
		end
	end
end

local function blockedOf(T): boolean
	local p = T.parked
	-- told to leave its stop, it waits there for room at its next station
	if p and T.station and p.station ~= T.station then
		return T.managed == true
	end
	local k = T.limit and T.limit.kind
	return T.managed == true
		and not T.parked
		and (T.speed or 0) < 0.3
		and (k == "block" or k == "red" or k == "train" or k == "against")
end

-- What a Train Controller's Waiting For shows for train T: nothing while Blocked is off, or
-- when Error says why the mod stopped the train.
local function waitingFor(T): string
	if T.error or not blockedOf(T) then
		return ""
	end
	local what, U = Control.waitOf(T)
	if what == "train" and U then
		return Control.trainLabel(U)
	elseif what == "red" then
		return FORCE_RED
	elseif what == "hold" then
		-- a signal of another mod: what its check says the train waits for
		return if type(U) == "string" then U else RED_SIGNAL
	elseif what == "against" then
		return FACING_AWAY
	elseif what == "full" and T.station then
		return roomAt(T.station)
	elseif what == "route" and T.station then
		return wayTo(T.station)
	end
	return ""
end

-- The update -------------------------------------------------------------------------------

local tick = 0

-- A Train Controller's Top Speed, Acceleration, or Braking (name) from its field value v:
-- nil for 0 or less (use the followers' speed or the Train Settings rule), else no more
-- than the field's max.
local function setRate(v, name: string): number?
	local x = num(v)
	if not x or x ~= x or x <= 0 then
		return nil
	end
	return math.min(x, MAX[name] or math.huge)
end
Stations.setRate = setRate

-- A Train Controller's Front Offset from its field value v, in studs: nil below 0 (the mod
-- measures the train's front from its cars), else no more than the field's max.
local function setFront(v): number?
	local x = num(v)
	if not x or x ~= x or x < 0 then
		return nil
	end
	return math.min(x, MAX.FrontOffset or math.huge)
end
Stations.setFront = setFront

local function handleQueue()
	local q = queue
	queue = {}
	for _, e in q do
		local T, what, p = e[1], e[2], e[3]
		local r = p.stop and stationOf(p.stop)
		if what == "arrive" then
			T.lastStation = p.station
			if r then
				r.present = T
				pulse(r, "Arrived")
				Control.log("pulse", {
					gate = "station",
					port = "Arrived",
					train = T.id,
					station = p.station,
				})
			end
			local head = T.headController
			if head then
				pulse(head, "Arrived")
				Control.log("pulse", {
					gate = "controller",
					port = "Arrived",
					train = T.id,
					station = p.station,
				})
			end
		elseif what == "leave" then
			if r then
				if r.present == T then
					r.present = nil
				end
				pulse(r, "Departed")
				Control.log("pulse", {
					gate = "station",
					port = "Departed",
					train = T.id,
					station = p.station,
				})
			end
			local head = T.headController
			if head then
				pulse(head, "Departed")
				Control.log("pulse", {
					gate = "controller",
					port = "Departed",
					train = T.id,
					station = p.station,
				})
			end
		end
		Events.fire(if what == "arrive" then "arrived" else "departed", {
			train = T.id,
			name = T.name,
			station = p.station,
			mount = p.mount,
			time = e[4] or os.clock(),
		})
	end
end
-- for the tests: handles the arrivals and departures queued so far
Stations.handleQueue = handleQueue
-- for the tests
Stations.readStation, Stations.stationError = readStation, stationError
Stations.trainError, Stations.blockedOf, Stations.chainFrom = errorOf, blockedOf, chainFrom
Stations.waitingFor = waitingFor

local function bySeq(a, b): boolean
	return a.seq < b.seq
end

-- Reads the Stations' and Train Controllers' inputs that changed, and the rest in turn, and
-- writes their outputs; once a tick.
function Stations.update()
	tick += 1
	local now = os.clock()
	local net = Network.current()
	for c, r in stations do
		if not c.alive then
			stations[c] = nil
			stopKey = nil
			stopsDirty = true
		else
			if (tick + r.seq) % WIRE_TICKS == 0 then
				resolveStation(r)
			end
			if r.inputsChanged or (tick + r.seq) % READ_TICKS == 0 then
				r.inputsChanged = false
				readStation(r)
			end
		end
	end
	syncStops()
	handleQueue()
	-- a train that left or was removed no longer stands here
	for _, r in stations do
		local T = r.present
		if T and (Trains.all()[T.id] ~= T or not T.parked) then
			r.present = nil
		end
		refreshStation(r, net)
	end
	-- controllers by train
	local trainOf = {}
	for _, T in Trains.all() do
		for _, g in T.grids or {} do
			trainOf[g] = T
		end
	end
	runSteps(trainOf)
	local byTrain = {}
	local lone = {}
	for c, r in controllers do
		if not c.alive then
			controllers[c] = nil
		else
			if (tick + r.seq) % WIRE_TICKS == 0 or r.grid == nil then
				resolveController(r)
			end
			local T = r.grid and trainOf[r.grid]
			if T then
				local l = byTrain[T]
				if not l then
					l = {}
					byTrain[T] = l
				end
				table.insert(l, r)
			else
				table.insert(lone, r)
			end
		end
	end
	for _, r in lone do
		show(r, "Error", NO_TRAIN)
		show(r, "Failed", true)
		show(r, "NextCar", 0)
		show(r, "SecondsAtStation", 0)
		show(r, "LastStation", "")
		show(r, "Blocked", false)
		show(r, "WaitingFor", "")
		show(r, "Speed", 0)
		show(r, "HeldTopSpeed", 0)
		show(r, "DistanceToStation", -1)
	end
	for T, list in byTrain do
		table.sort(list, bySeq)
		local head = nil
		for _, r in list do
			if not (r.prev and controllers[r.prev]) and not head then
				head = r
			end
		end
		head = head or list[1]
		local fresh = T.headController ~= head
			or head.inputsChanged
			or (tick + head.seq) % READ_TICKS == 0
		T.headController = head
		local chain = chainFrom(head)
		local place = {}
		for i, r in chain do
			place[r] = i
		end
		-- the front controller drives the train, and its Name names it; its Station is read
		-- every tick, so a train sent on leaves at once
		if fresh then
			head.inputsChanged = false
			local trainName = read(head.c, "TrainName")
			T.name = if type(trainName) == "string" and trainName ~= "" then trainName else nil
			T.setTopSpeed = setRate(read(head.c, "TopSpeed"), "TopSpeed")
			T.setAcceleration = setRate(read(head.c, "Acceleration"), "Acceleration")
			T.setBraking = setRate(read(head.c, "Braking"), "Braking")
			T.setFront = setFront(read(head.c, "FrontOffset"))
		end
		local station = read(head.c, "Station")
		Control.setStation(T, if type(station) == "string" then station else nil)
		keepOwnSpeeds(T, head, list, net, now)
		local err = errorOf(T)
		local blocked = blockedOf(T)
		local waiting = waitingFor(T)
		if blocked ~= (T.wasBlocked == true) then
			T.wasBlocked = blocked
			Control.log("blocked", { train = T.id, name = T.name, on = blocked })
		end
		local tenths = Util.tenths
		local seconds = if T.parked then tenths(now - T.parked.since) else 0
		local speed = tenths(T.speed or 0)
		local ht = T.heldTop
		local heldTop = if ht and ht < math.huge then tenths(ht) else 0
		local distance = if T.stopDistance and T.stopDistance >= 0
			then tenths(T.stopDistance)
			else -1
		for _, r in list do
			local e = err
			if r ~= head and not place[r] and not (r.prev and controllers[r.prev]) then
				e = TWO_CONTROLLERS
			end
			e = controllerError(T.name, e)
			show(r, "NextCar", place[r] or 0)
			show(r, "SecondsAtStation", seconds)
			show(r, "LastStation", T.lastStation or "")
			show(r, "Blocked", blocked)
			show(r, "WaitingFor", waiting)
			show(r, "Speed", speed)
			show(r, "HeldTopSpeed", heldTop)
			show(r, "DistanceToStation", distance)
			show(r, "Error", e)
			show(r, "Failed", e ~= "")
		end
		-- for the test log: the chain against the joints (how many of the train's
		-- controllers each finds), and the grids and followers the train has, when any
		-- changes
		local shape = if Control.recording()
			then #chain .. ":" .. #(T.grids or {}) .. ":" .. #T.followers
			else nil
		if shape and shape .. ":" .. Control.recordEpoch ~= T.carsShape then
			T.carsShape = shape .. ":" .. Control.recordEpoch
			local jointGrids = head.grid and Trains.jointGroup(T, head.grid) or {}
			local joints = 0
			for _, r in list do
				if r.grid and jointGrids[r.grid] then
					joints += 1
				end
			end
			Control.log("cars", {
				train = T.id,
				chain = #chain,
				joints = joints,
				grids = #(T.grids or {}),
				followers = #T.followers,
			})
		end
	end
	-- trains whose controllers are gone keep the station the controller last gave, as the
	-- Lua API may set it
	for _, T in Trains.all() do
		if T.headController and not byTrain[T] then
			T.headController = nil
			T.setTopSpeed, T.setAcceleration, T.setBraking = nil, nil, nil
			T.setFront = nil
		end
	end
end

-- Hooks the gates' components; safe to call again.
local subs = {}
function Stations.start(onChange)
	for _, sub in subs do
		pcall(function()
			sub:Disconnect()
		end)
	end
	subs = {}
	-- a reloaded server.luau has a new router that needs the stops
	stopKey = nil
	stopsDirty = true
	Control.onStop = function(T, what, p)
		table.insert(queue, { T, what, p, os.clock() })
	end
	local function add(c)
		local name = typeName(c)
		seq += 1
		if name == STATION and not stations[c] then
			-- the stop's id is its brick's, so it stays when the mod reloads
			local brick = read(c, "brick")
			local id = brick and read(brick, "id")
			local r = {
				id = "station:" .. (if id ~= nil then tostring(id) else tostring(seq)),
				seq = seq,
				c = c,
				shown = {},
			}
			resolveStation(r)
			readStation(r)
			stations[c] = r
			stopKey = nil
			stopsDirty = true
		elseif name == CONTROLLER and not controllers[c] then
			local r = { seq = seq, c = c, shown = {} }
			resolveController(r)
			controllers[c] = r
			Trains.rescanSoon()
		end
	end
	local CT = assert(Content.Component.Get(CONTROLLER), "no component " .. CONTROLLER)
	table.insert(
		subs,
		CT.Execute:Intercept(function(ev)
			local c = ev.component
			local up = read(c, "BranchUp") == true
			local down = read(c, "BranchDown") == true
			if up ~= down then
				table.insert(steps, { c, if up then 1 else -1 })
				onChange()
			end
		end)
	)
	for _, id in { STATION, CONTROLLER } do
		local def = assert(Content.Component.Get(id), "no component " .. id)
		local inputs = INPUTS[id]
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
			def.Changed:Observe(function(ev)
				-- the gate's own outputs, which the mod writes, change nothing it reads
				if ev.field and not inputs[ev.field] then
					return
				end
				-- an input's wire may have changed
				local c = ev.component
				if stations[c] then
					local r = stations[c]
					resolveStation(r)
					r.inputsChanged = true
					stopsDirty = true
				elseif controllers[c] then
					local r = controllers[c]
					r.inputsChanged = true
					resolveController(r)
					-- the chain may have changed: the trains read their grids again
					Trains.gridChanged(r.grid)
					for _, t in r.nexts or {} do
						local o = controllers[t]
						Trains.gridChanged(o and o.grid)
					end
				end
				onChange()
			end)
		)
	end
end

return Stations
