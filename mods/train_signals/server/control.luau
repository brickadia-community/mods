--!nonstrict
-- Following trains, reserving blocks, locking junctions, and limiting speed.
--
-- Each look at a train (a poll) places every follower on its rail: the nearest point of
-- the rails at its last rail's two mounts, or of the rails near it in the spatial index.
-- A follower's direction along its rail comes from how it moved. The blocks the followers
-- are on are occupied by the train.
--
-- From each follower, a walk follows the rails ahead through the branch each junction is
-- set to, across the blocks the train holds, to its limit point: the first mount past
-- which lies a block it doesn't hold, a dead end, a signal with Force Red on, or a side
-- the train may not leave through because the mount's only signal sits on its other side
-- (signals make track one-way; a train there is blocked and goes no further). The
-- follower nearest its limit point leads. When the lead comes within its stopping
-- distance (plus a margin and a poll of travel) of a limit point whose block is free, the
-- train reserves the block. Past a Chain Signal it reserves the whole chain at once: every
-- block on its path up to and including the block past the next Rail Signal, or none of
-- them, so it never waits inside a junction. A reservation locks every junction on its
-- path through the blocks it holds at the branch the route hook or the train's route picks
-- (or the one it is set to), until the train lets the block go. It lets go only of blocks
-- behind it: every follower has been in the block and none is in it now. A block is never
-- let go while a follower still has to pass one of its junctions, so a train never splits,
-- and never while another train stands in it: that train takes the block and its locks.
-- A train that turns around (it goes a few studs the other way, or stands still with its
-- followers set to drive it the other way) lets go of the blocks it doesn't stand in and
-- reserves again the way it now runs. One that moves onto a block another train holds is
-- stopped there with an error until it leaves it or the other train lets the block go.
--
-- A train's speed ramps at its acceleration and braking rates toward the fastest speed
-- from which braking at that rate stops it short of its limit point: v with
-- v^2 / (2 decel) + v tau = D - margin, where D is the lead's distance to the limit point
-- and tau the time the followers take to follow the command (1 / k, k the braking rate the
-- mod measures while the train slows) plus the time until the next poll acts. speed.luau
-- writes the limits onto the followers.

local Helpers = require("@lib_helpers/server/api")
local Network = require("./network")
local Geometry = require("./geometry")
local Trains = require("./trains")
local Routing = require("./routing")
local Speed = require("./speed")
local Util = require("./util")
local readRule = require("./rule")

local function settings()
	return require("./settings")
end

local Control = {}

-- The Train Settings rule's values: read again once a tick (Control.readRule), so each look
-- at a train, and every stopping distance worked out in a tick, use the same rates.
local rates = readRule()

-- Reads the Train Settings rule again, at once with fresh, and returns its values.
function Control.readRule(fresh: boolean?)
	rates = readRule(fresh)
	return rates
end

local FRONT, BACK = Network.FRONT, Network.BACK
local BRANCH_FIELD = Network.BRANCH_FIELD
local num = Network.num
local away = Network.away
local nodeOf = Routing.nodeOf
local field, write, getField = Util.field, Util.write, Util.getField
local HUGE = Speed.HUGE
local WALK_STEPS = 512
local WALK_UNITS = 200000
-- units a follower must be past a junction's mount before the branch it took counts
local PASS_UNITS = 300
-- seconds over which a follower's speed is measured
local SPEED_WINDOW = 0.15
-- units within which two rails count as equally near a follower
local TIE_UNITS = 6
-- units by which another branch must be nearer than the junction's branch to count
local BRANCH_UNITS = 25
-- studs short of its stopping point a train standing at its Station may be and still arrive
local STOP_STUDS = 6
-- studs short of its Station's mount a train stops
local STOP_SHORT_STUDS = 1
-- studs per second under which the train's speed must stay, for STILL_SECONDS, and under
-- which the speed the mod gives it must be, for a train to count as stopped; one standing
-- still that long under a higher speed, as when it can't move, counts once STUCK_SECONDS
-- have gone by
local STILL_SPEED = 0.1
local STILL_SECONDS = 0.3
local STUCK_SECONDS = 1
-- studs left to where it stops within which a train slowing for its Station that gets a
-- new Station stops at the old one first, then heads for the new one
local STOP_FIRST_STUDS = 30
-- for a train stopping first that went past where it stops: the most studs it backs up,
-- the fastest it backs up in studs per second, the studs from the stopping point at which
-- it no longer backs, and the most seconds it may take
local BACK_MOST_STUDS = 24
local BACK_SPEED = 2
local BACK_NEAR_STUDS = 0.25
local BACK_SECONDS = 20
-- studs per second over the speed from which a train stops at its braking rate that it
-- may go and still stop for a new Station; any faster, it drives past
local PASS_SLACK = 0.05
-- the lowest braking rate forced stops may bring a train's measured rate down to
local K_FLOOR = 0.2
-- a train runs a little under the speed its followers are given (the heavier, the more):
-- the studs per second under which the mod makes that gap up, how fast it learns the gap
-- (per second of it), the most studs per second per second the gap may fall by, which
-- adds to the braking, and the most it makes up
local GAP_SPEED = 8
local GAP_RATE = 0.7
local GAP_FALL = 0.3
local GAP_MOST = 3
-- studs before the point a train stops at from which its followers are given no speed
local STOP_END_STUDS = 0.5
-- studs every follower of a train must go the other way before the train counts as turned
-- around, so a train rocking or settling as it stops keeps what it holds
local TURN_STUDS = 3
-- the same when the followers' own Speed drives them the other way
local TURN_DRIVEN_STUDS = 0.5
-- units before a merge from which it is set to the track a follower comes by
local MERGE_UNITS = 10
-- units past a mount within which a follower may still be on it, or roll back over it
local MERGE_CLEAR_UNITS = 60
-- the least share of a follower's heading that must lie along its rail for its Speed to say
-- which way it drives
local TURN_AXIS = 0.5
-- bytes of a player's name that go into a message
local NAME_BYTES = 48

-- The messages a train's Error shows.
local OVERRIDE = "A rail follower on this train has Branch Override set, so the train is "
	.. "stopped. Set Branch Override back to -1."
local DETACHED = "A rail follower on this train is detached, so the train is stopped."
local OFF_RAIL = "A rail follower on this train isn't on a rail, so the train is stopped."
local RAN_ONTO = "This train moved onto track another train has reserved, so it is stopped "
	.. "until that train leaves it."
local STEP_ROUTED = "The train is on its way to a Station. Empty its Station to switch "
	.. "junctions yourself."
local STEP_NO_RAIL = "The train isn't on a rail."
local STEP_NONE = "No junction is ahead of the train."
local STEP_OVERRIDE = "The next junction's signal has Branch Override set."
local STEP_CLOSE = "The train is too close to the next junction to switch it."
local STEP_NOT_CLEAR = "Too late to switch: the train can't stop before that branch, and the "
	.. "track past it isn't free."
local NOT_A_MOUNT = "That isn't a rail mount."
Control.MESSAGES = {
	NOT_A_MOUNT = NOT_A_MOUNT,
	OVERRIDE = OVERRIDE,
	DETACHED = DETACHED,
	OFF_RAIL = OFF_RAIL,
	RAN_ONTO = RAN_ONTO,
	STEP_ROUTED = STEP_ROUTED,
	STEP_NO_RAIL = STEP_NO_RAIL,
	STEP_NONE = STEP_NONE,
	STEP_OVERRIDE = STEP_OVERRIDE,
	STEP_CLOSE = STEP_CLOSE,
	STEP_NOT_CLEAR = STEP_NOT_CLEAR,
}
-- units short of a junction's mount within which a follower may already be on its branch
local STEP_CLOSE_UNITS = 30

local report = Helpers.logger()

-- block -> train holding it; mount component -> { [side] = lock }; every lock. Kept across
-- reloads, as the trains that hold them are.
local held = Helpers.keep("train_signals:holds", function()
	return { holders = {}, locks = {}, list = {} }
end)
local holders = held.holders
local locks = held.locks
local lockList = held.list
-- block -> the locks in it, and each lock's place in lockList (lock.at), so letting a block
-- go touches only its own locks; made again from lockList after a reload
local blockLocks = {}
local function indexLocks()
	table.clear(blockLocks)
	for i, e in lockList do
		e.at = i
		local l = blockLocks[e.block]
		if not l then
			l = {}
			blockLocks[e.block] = l
		end
		table.insert(l, e)
	end
end
indexLocks()
-- ticks over which every lock is checked once, besides those trains may reach soon
local ENFORCE_TICKS = 30

-- the event log for tests: nil while off
local events = nil
local EVENT_LIMIT = 20000

-- bumped each time the log starts, so state logged on change is logged again
Control.recordEpoch = 0

function Control.record(on: boolean)
	events = if on then {} else nil
	if on then
		Control.recordEpoch += 1
	end
end

-- Whether the event log is on. Hot paths check it before building an event's fields.
local function recording(): boolean
	return events ~= nil
end
Control.recording = recording

function Control.takeEvents(): { any }
	local e = events or {}
	if events then
		events = {}
	end
	return e
end

local function log(kind: string, fields)
	if not events then
		return
	end
	fields.kind = kind
	fields.t = os.clock()
	if #events < EVENT_LIMIT then
		table.insert(events, fields)
	end
end
Control.log = log

-- tick length, measured
local tickSeconds = Util.tickSeconds

function Control.tickSeconds(): number
	return tickSeconds()
end

function Control.holderOf(B)
	return holders[B]
end

-- How errors and the log name train T: its Train Controller's Name (cut short), else
-- "train" and its id.
function Control.trainLabel(T): string
	return if T.name then Helpers.cut(T.name, NAME_BYTES, "…") else `train {T.id}`
end

-- Occupancy ------------------------------------------------------------------------------

-- block -> the lowest-id train with a follower in it; block -> { [train] = true }; rail ->
-- the followers on it, as { train, s, dir } entries
local occupiedBy = {}
local occupants = {}
local onRail = {}
function Control.occupied(B): boolean
	return occupiedBy[B] ~= nil
end

-- The train occupying block B, or nil.
function Control.occupantOf(B)
	return occupiedBy[B]
end

-- Whether a train other than T has a follower in block B.
local function otherIn(B, T): boolean
	local set = occupants[B]
	if not set then
		return false
	end
	for U in set do
		if U ~= T then
			return true
		end
	end
	return false
end

-- The train that has waited longest for a block takes it first once it is free, so two
-- trains running nose to tail can't keep a third waiting: wants[B] = { T, at }, kept while
-- that train keeps asking.
local wants = {}
local WANT_SECONDS = 0.5

-- Whether train T may not reserve block B now: another train holds it or has cars in it,
-- or another train has waited for it longer.
local function taken(T, B): boolean
	if holders[B] == T then
		return otherIn(B, T)
	end
	local now = os.clock()
	local w = wants[B]
	if w and (now - w.at > WANT_SECONDS or w.T == T) then
		wants[B] = nil
		w = nil
	end
	local h = holders[B]
	if (h and h ~= T) or otherIn(B, T) then
		wants[B] = w or { T = T, at = now }
		return true
	end
	return w ~= nil
end

-- The train that keeps train T out of block B, as taken finds it: the one holding B, one with
-- cars in it, or the one that has waited for it longer. Nil when none does.
local function inTheWay(T, B)
	local h = holders[B]
	if h and h ~= T then
		return h
	end
	local first = nil
	for U in occupants[B] or {} do
		if U ~= T and (first == nil or U.id < first.id) then
			first = U
		end
	end
	if first or h == T then
		return first
	end
	local w = wants[B]
	return if w and w.T ~= T then w.T else nil
end

-- Notes why train T can't reserve its way on, for Control.waitOf: what is "train" (U is in
-- the way), "red" (Force Red), "against" (a signal facing the other way), "full" (no room at
-- its Station), or "route" (it has no way there yet).
local function refuse(T, what: string?, U)
	T.waitWhat, T.waitTrain = what, U
end

-- Whether signal s is red whatever its block holds: its Force Red is on, or its kind holds
-- trains there (Signals.addKind).
local function stops(s): boolean
	return s ~= nil and (s.forceRed == true or (s.hold or false) ~= false)
end

-- Why signal s stops: "red", or "hold" and what its kind says a train waits for.
local function whyStops(s): (string, any)
	if s and not s.forceRed and s.hold then
		return "hold", s.hold
	end
	return "red", nil
end

-- Whether block B is free for train T: no other train holds it or has cars in it. With no
-- T, whether no train does.
local function openTo(B, T): boolean
	local h = holders[B]
	return (h == nil or h == T) and not otherIn(B, T)
end
Control.openTo = openTo

-- blocks whose holder, occupancy, or junction locks changed since Control.takeDirty() last
-- ran; signals whose approaching train or its route changed since Control.takeTouched()
local dirty = {}
local touched = {}
function Control.takeDirty()
	local d = dirty
	dirty = {}
	return d
end
function Control.takeTouched()
	local t = touched
	touched = {}
	return t
end

-- Has the light of every Chain Signal on network n worked out again: the Stations changed.
function Control.stopsMoved(n)
	for _, M in if n then n.mountList else {} do
		for _, sig in M.sig do
			if sig.chain then
				touched[sig] = true
			end
		end
	end
end

-- The branch junction (M, side) is set to, within its branches. While a train on a balloon
-- loop has it set to the track it came by (holdBack), the one the train goes out by.
local function branchIndex(M, side: number): number
	local n = #M.sides[side]
	if n <= 1 then
		return 0
	end
	local row = locks[M.c]
	local e = row and row[side]
	if e and e.back then
		return e.index
	end
	local ok, v = pcall(getField, M.c, BRANCH_FIELD[side])
	return Network.clampBranch(M, side, if ok then num(v) else nil)
end
Control.branchIndex = branchIndex

-- The rail a follower takes leaving mount M through side, and that rail's direction
-- (+1 when it runs from M).
local function nextRail(M, side: number)
	local list = M.sides[side]
	local count = #list
	if count == 0 then
		return nil, 0
	end
	local L = if count == 1 then list[1] else list[branchIndex(M, side) + 1]
	return L, away(L, M, side)
end

-- The mount and side a follower on L heading dir arrives through.
local function arrival(L, dir: number)
	if dir > 0 then
		return L.b, L.bs
	end
	return L.a, L.as
end

-- Whether a train at mount M leaving through side stands at train T's Station: the one it
-- is heading for, facing that side (or either, for a Station with no side), unless the
-- train is driving past it (decideStop).
local function isStop(T, M, side: number): boolean
	return T.stopM == M
		and (T.stopSide == nil or T.stopSide == side)
		and not (T.passing and T.passing.M == M)
end

-- route -> the rail length from each of its nodes to its end, in units
local suffixes = setmetatable({}, { __mode = "k" })

-- Studs left to train T's Station along its route, from its lead follower: the walk's own
-- distance once the Station is the limit point, 0 while it stands there, the last distance
-- while a search runs, and -1 with no route. limit and D are the lead's walk and distance.
local function stopDistance(T, lead, limit, D: number, S): number
	if not T.station then
		return -1
	end
	if T.parked then
		return 0
	end
	if not lead or not lead.link then
		return -1
	end
	if limit and limit.kind == "stop" then
		local d = D - (S.marginStuds - STOP_SHORT_STUDS) * 10 * (lead.scale or 1)
		return math.max(0, d) / 10
	end
	local router = Control.router
	local r = router and router:current(T.id)
	-- while a search runs (after a rebuild drops the routes), the last distance stands
	local last = if router and router:pending(T.id) and T.stopDistance then T.stopDistance else -1
	if not (r and r.status == "found" and r.edges) then
		return last
	end
	local L = lead.link
	local node, rest
	if lead.dir > 0 then
		node, rest = nodeOf(L.b, 3 - L.bs), L.len - lead.s
	else
		node, rest = nodeOf(L.a, 3 - L.as), lead.s
	end
	local i = r.at[node]
	if not i then
		return last
	end
	local suf = suffixes[r]
	if not suf then
		suf = {}
		local sum = 0
		for k = #r.edges, 1, -1 do
			sum += r.edges[k].len
			suf[k] = sum
		end
		suffixes[r] = suf
	end
	return (rest + (suf[i] or 0)) / 10
end

-- bumped when a signal's Force Red or a junction's branch changes: every cached walk is
-- stale then
local epoch = 0

function Control.bump()
	epoch += 1
end

-- Writes a junction's branch, and the Mount output of the signal on that side too: a
-- Luau write to a wired branch input lasts until the wire's source writes again, so the
-- signal must carry the same index. With quiet, cached walks stay: none crosses it.
local function writeBranch(M, side: number, index: number, quiet: boolean?)
	local name = BRANCH_FIELD[side]
	local ok, cur = pcall(getField, M.c, name)
	if not (ok and num(cur) == index) then
		if not quiet then
			epoch += 1
		end
		write(M.c, name, index)
	end
	local s = M.sig and M.sig[side]
	if s and s.c and s.c.alive then
		Util.show(s, "Mount", index)
	end
end

-- Locks ----------------------------------------------------------------------------------

-- The lock on mount component c's side, or nil.
function Control.lockOf(c, side: number)
	local row = locks[c]
	return row and row[side]
end

local function lockOf(M, side: number)
	local row = locks[M.c]
	return row and row[side]
end

-- Locks junction (M, side) for train T at the branch it is set to, as part of block B. A
-- junction another train has locked keeps that lock.
local function lock(T, M, side: number, B)
	local row = locks[M.c]
	if not row then
		row = {}
		locks[M.c] = row
	end
	if row[side] then
		return
	end
	local index = branchIndex(M, side)
	local L = M.sides[side][index + 1]
	local e = { train = T, index = index, block = B, M = M, side = side, rail = L }
	row[side] = e
	table.insert(lockList, e)
	e.at = #lockList
	local l = blockLocks[B]
	if not l then
		l = {}
		blockLocks[B] = l
	end
	table.insert(l, e)
	-- a Chain Signal's way out may run through this junction
	dirty[B] = true
	if events then
		log("lock", { train = T.id, mount = M.id, side = side, index = index })
	end
end

-- Drops train T's locks in block B: all of them, or the ones in only.
local function unlockBlock(T, B, only: { [any]: boolean }?)
	local l = blockLocks[B]
	if not l then
		return
	end
	local i = 1
	while i <= #l do
		local e = l[i]
		if e.train == T and (not only or only[e]) then
			local row = locks[e.M.c]
			if row and row[e.side] == e then
				row[e.side] = nil
			end
			dirty[B] = true
			-- out of lockList and the block's list, the last entry taking its place
			local n = #lockList
			local last = lockList[n]
			lockList[e.at] = last
			last.at = e.at
			lockList[n] = nil
			l[i] = l[#l]
			l[#l] = nil
			if events then
				log("unlock", { train = T.id, mount = e.M.id, side = e.side })
			end
		else
			i += 1
		end
	end
	if #l == 0 then
		blockLocks[B] = nil
	end
end

-- Writes locked junction e back to its locked branch if something changed it.
local function enforce(e)
	local c = e.M.c
	if c.alive then
		local ok, v = pcall(getField, c, BRANCH_FIELD[e.side])
		local index = e.back or e.index
		if ok and v ~= nil and num(v) ~= index then
			writeBranch(e.M, e.side, index)
			log("restore", { train = e.train.id, mount = e.M.id, side = e.side })
		end
	end
end

local enforceAt = 1

-- Writes locked junctions back to their locked branch where something changed them: every
-- tick those a train may reach soon (in an occupied block, or past a mount whose rails in
-- are occupied), and the rest in turn, all of them within ENFORCE_TICKS.
function Control.enforceLocks()
	local count = #lockList
	if count == 0 then
		return
	end
	if enforceAt > count then
		enforceAt = 1
	end
	local last = enforceAt + math.ceil(count / ENFORCE_TICKS) - 1
	for i, e in lockList do
		local due = (i >= enforceAt and i <= last) or occupiedBy[e.block] ~= nil
		if not due then
			for _, L in e.M.sides[3 - e.side] do
				if occupiedBy[L.block] ~= nil then
					due = true
					break
				end
			end
		end
		if due then
			enforce(e)
		end
	end
	enforceAt = last + 1
end

-- Whether the rail at index of mount M's side leads a train against a signal before it
-- reaches the next signal or junction.
local function leadsAgainst(M, side: number, index: number): boolean
	local L = M.sides[side][index + 1]
	for _ = 1, 64 do
		if not L then
			return false
		end
		local N, ns = arrival(L, away(L, M, side))
		local out = 3 - ns
		if not Routing.mayLeave(N, out) then
			return true
		end
		if N.sig[out] or #N.sides[out] ~= 1 then
			return false
		end
		M, side, L = N, out, N.sides[out][1]
	end
	return false
end

-- The branch the route hook (Control.routeHook: the router's choice, which asks the Lua
-- API's hook first) picks for train T at junction (M, side), or nil.
local function hookBranch(T, M, side: number, count: number): number?
	local hook = Control.routeHook
	if hook then
		local want = hook(T.id, M.c, side, count)
		if type(want) == "number" then
			return Network.clampBranch(M, side, want)
		end
	end
	-- no choice made: keep the junction's branch, unless it leads against a signal and
	-- another branch doesn't
	local cur = branchIndex(M, side)
	if leadsAgainst(M, side, cur) then
		for i = 0, count - 1 do
			if i ~= cur and not leadsAgainst(M, side, i) then
				return i
			end
		end
	end
	return nil
end

local function lockSide(T, B, M, side: number)
	local list = M.sides[side]
	if #list > 1 and list[1].block == B then
		lock(T, M, side, B)
	end
end

-- Locks every junction whose branches lie in block B (a junction's mount can sit at the
-- block's edge, when a signal stands on it).
local function lockAll(T, B)
	for _, L in B.links do
		lockSide(T, B, L.a, L.as)
		lockSide(T, B, L.b, L.bs)
	end
end

-- Locks each junction on the path from mount M's side through the blocks train T holds,
-- at the branch choices gives (keyed by Routing.nodeOf), else the route hook's, and stops
-- at the first block it doesn't hold. So a path that leaves a held block and comes back
-- into it locks the junctions of both passes. A junction in a block a train stands in
-- keeps its branch: a follower may be on it. With ahead, the path starts at the train's
-- lead follower, and the junctions on it that aren't locked are clear of its cars.
local function lockPath(T, M, side: number, choices, ahead: boolean?)
	local seen = {}
	local crossed = {}
	for _ = 1, WALK_STEPS do
		local key = nodeOf(M, side)
		if seen[key] then
			return
		end
		seen[key] = true
		local L, dir = nextRail(M, side)
		if not L or not T.held[L.block] then
			return
		end
		crossed[L.block] = true
		-- every branch of a side is in one block, so a hook's choice stays in it
		local count = #M.sides[side]
		if count > 1 then
			local free = if ahead then not otherIn(L.block, T) else not occupants[L.block]
			if free and not lockOf(M, side) then
				local want = choices and choices[key]
				if want == nil then
					want = hookBranch(T, M, side, count)
				end
				if want ~= nil then
					writeBranch(M, side, want)
					L, dir = nextRail(M, side)
				end
			end
			lock(T, M, side, L.block)
		end
		local N, ns = arrival(L, dir)
		M, side = N, 3 - ns
	end
	-- a path longer than a walk: lock every junction of the blocks it crossed where it is
	for B in crossed do
		lockAll(T, B)
	end
end
Control.lockPath = lockPath

local function alongDir(F): number
	return F.dir
end

local function againstWay(F): number
	return -(F.way or F.dir)
end

local function withWay(F): number
	return F.way or F.dir
end

-- Units follower F is past mount M, which the train leaves through side: negative on a
-- rail on M's other side, nil on a rail that doesn't meet M.
local function pastMount(F, M, side: number): number?
	local L = F.link
	if not L then
		return nil
	end
	if L.a == M and L.as == side then
		return F.s
	elseif L.b == M and L.bs == side then
		return L.len - F.s
	elseif L.a == M and L.as == 3 - side then
		return -F.s
	elseif L.b == M and L.bs == 3 - side then
		return -(L.len - F.s)
	end
	return nil
end

-- How a train's cars stand on the track, looking the way dirOf(F) gives for each follower:
-- cars, by rail, the followers on it; front, the rail of the first car; and gaps, one for
-- each two rails with cars next to each other: { from, to, steps }, where steps are the
-- mounts between them as { M, side a car arrives through, rail it comes from }.
local function layoutOf(followers, dirOf)
	local cars, order = {}, {}
	for _, F in followers do
		local L = F.link
		if L then
			if not cars[L] then
				cars[L] = {}
				table.insert(order, L)
			end
			table.insert(cars[L], F)
		end
	end
	local out = { cars = cars, front = nil, gaps = {} }
	local widest, widestDist = nil, -1
	for _, from in order do
		local dir = dirOf(cars[from][1])
		local L, d, dist, steps = from, dir, 0, {}
		local found = false
		for _ = 1, WALK_STEPS do
			local M, as = arrival(L, d)
			table.insert(steps, { M, as, L })
			L, d = nextRail(M, 3 - as)
			if not L or L == from then
				break
			elseif cars[L] then
				-- a car that heads the other way there isn't the next one: on a reversing loop,
				-- the first car's way leads back to the last one
				found = dirOf(cars[L][1]) == d
				break
			end
			dist += L.len
		end
		if found then
			-- from the foremost car on one rail to the rearmost on the other
			local ahead, behind = HUGE, HUGE
			for _, F in cars[from] do
				ahead = math.min(ahead, if dir > 0 then from.len - F.s else F.s)
			end
			for _, F in cars[L] do
				behind = math.min(behind, if d > 0 then F.s else L.len - F.s)
			end
			dist += ahead + behind
			table.insert(out.gaps, { from = from, to = L, steps = steps })
			if dist > widestDist then
				widest, widestDist = #out.gaps, dist
			end
		else
			out.front = from
		end
	end
	-- on a ring the first car's way leads round to the last one: the widest gap isn't between
	-- cars next to each other
	if not out.front and widest then
		out.front = table.remove(out.gaps, widest).from
	end
	return out
end

-- The foremost follower of a layout, the way dirOf gives, or nil.
local function foremost(layout, dirOf)
	local best, bestS = nil, -HUGE
	for _, F in layout.front and layout.cars[layout.front] or {} do
		local s = F.s * dirOf(F)
		if s > bestS then
			best, bestS = F, s
		end
	end
	return best
end

-- Whether the track, as its junctions are set, joins all cars of a layout.
local function joinsAll(layout): boolean
	local rails = 0
	for _ in layout.cars do
		rails += 1
	end
	return #layout.gaps == rails - 1
end

-- Drops the locks of a train that stands still on the junctions ahead of its first car in the
-- blocks it holds, on every branch, so a search can take another way there. The ones between
-- its cars stay, and so do the ones in a block another train stands in.
local function freeAhead(T)
	local layout = layoutOf(T.followers, alongDir)
	local F = foremost(layout, alongDir)
	if not F then
		return
	end
	local between = {}
	for _, gap in layout.gaps do
		for _, st in gap.steps do
			between[nodeOf(st[1], 3 - st[2])] = true
		end
	end
	local first, as = arrival(F.link, F.dir)
	local open, seen, free = { { first, 3 - as } }, {}, {}
	while #open > 0 do
		local at = table.remove(open)
		local M, side = at[1], at[2]
		local key = nodeOf(M, side)
		if not seen[key] then
			seen[key] = true
			local e = lockOf(M, side)
			if e and e.train == T and not between[key] and not otherIn(e.block, T) then
				free[e.block] = free[e.block] or {}
				free[e.block][e] = true
			end
			for _, L in M.sides[side] do
				if T.held[L.block] and not layout.cars[L] then
					local N, ns = arrival(L, away(L, M, side))
					table.insert(open, { N, 3 - ns })
				end
			end
		end
	end
	for B, only in free do
		unlockBlock(T, B, only)
	end
end

-- Locks the junctions ahead of train T's first car again, each at the branch its way takes,
-- when freeAhead dropped them. Any other junction of the blocks it stands in is locked where
-- it is.
local function lockAhead(T)
	if not T.freed then
		return
	end
	T.freed = nil
	local F = foremost(layoutOf(T.followers, alongDir), alongDir)
	if F then
		local M, as = arrival(F.link, F.dir)
		lockPath(T, M, 3 - as, nil, true)
	end
	for _, G in T.followers do
		if G.link and T.held[G.link.block] then
			lockAll(T, G.link.block)
		end
	end
end

-- Sets the merge at mount M's side to the rail from, which cars of train T came by, and
-- locks it there, so they go back the way they came. Its old branch is noted in T.merges for
-- settleMerges to put back. Does nothing when another train has the junction.
local function setMerge(T, M, side: number, from)
	local list, B = M.sides[side], from.block
	local e = lockOf(M, side)
	if #list < 2 or not T.held[B] or (e and e.train ~= T) then
		return
	end
	local index, was = table.find(list, from) - 1, branchIndex(M, side)
	if e and e.index ~= index then
		unlockBlock(T, e.block, { [e] = true })
	end
	if was ~= index then
		T.merges = T.merges or {}
		local noted = nil
		for _, m in T.merges do
			if m.c == M.c and m.side == side then
				noted = m
			end
		end
		if noted then
			noted.index = index
		else
			table.insert(T.merges, { c = M.c, side = side, index = index, was = was })
		end
		-- only T's own walks come this way, in a block it holds alone
		T.version += 1
		writeBranch(M, side, index, not otherIn(B, T))
	end
	lock(T, M, side, B)
end

-- Whether a car of train T goes back against the way it runs.
local function goesBack(T): boolean
	for _, F in T.followers do
		if F.link and F.dir ~= withWay(F) then
			return true
		end
	end
	return false
end

-- Whether train T is going out of mount M through side now: with a car on its way to M or
-- just past it, or between two of its cars. The second result says the same of coming in.
local function crossing(T, M, side: number, layout): (boolean, boolean)
	local out, into = false, false
	for _, F in T.followers do
		if F.link then
			local way = withWay(F)
			local N, as = arrival(F.link, way)
			if N == M then
				out, into = out or as ~= side, into or as == side
			end
			-- one that has just crossed it
			N, as = arrival(F.link, -way)
			if N == M then
				local past = if F.link.a == M and F.link.as == as then F.s else F.link.len - F.s
				if past < MERGE_CLEAR_UNITS * (F.scale or 1) then
					out, into = out or as == side, into or as ~= side
				end
			end
		end
	end
	for _, gap in layout.gaps do
		for _, st in gap.steps do
			if st[1] == M then
				out, into = out or st[2] ~= side, into or st[2] == side
			end
		end
	end
	return out, into
end

-- Whether train T goes out of mount M through side later, on the track it holds ahead.
local function leavesLater(T, M, side: number, layout): boolean
	local F = foremost(layout, withWay)
	if not F then
		return false
	end
	local L, dir = F.link, withWay(F)
	for _ = 1, WALK_STEPS do
		local N, as = arrival(L, dir)
		if N == M and as ~= side then
			return true
		end
		L, dir = nextRail(N, 3 - as)
		-- a balloon loop brings it back over the rail it is on, the other way
		local round = L == F.link and dir == withWay(F)
		if not L or round or not T.held[L.block] then
			return false
		end
	end
	return false
end

-- Sets the merge at mount M's side, which train T goes out by later, to the rail from that
-- its cars come by, until they are past it (settleBacks). Its lock keeps the branch the
-- train goes out by, which walks and routes go on using.
local function holdBack(T, M, side: number, from)
	lock(T, M, side, from.block)
	local e = lockOf(M, side)
	if e.train ~= T or not T.held[from.block] then
		return
	end
	e.back = table.find(M.sides[side], from) - 1
	writeBranch(M, side, e.back, true)
	T.backs = T.backs or {}
	if not table.find(T.backs, e) then
		table.insert(T.backs, e)
	end
end

-- Whether a follower of train T may still be on mount M, or roll back over it, on either
-- side of its junction side.
local function nearMount(T, M, side: number): boolean
	for _, F in T.followers do
		local past = pastMount(F, M, side)
		if past and math.abs(past) < MERGE_CLEAR_UNITS * (F.scale or 1) then
			return true
		end
	end
	return false
end

-- Sets the merges of holdBack to the branch train T goes out by again, once its cars are
-- past them, or when they come to go out by them: round the loop, or turned around.
local function settleBacks(T)
	local layout = layoutOf(T.followers, withWay)
	local back = goesBack(T)
	-- the mount and side the train comes to next
	local front = foremost(layout, withWay)
	local N, as = nil, nil
	if front and joinsAll(layout) then
		N, as = arrival(front.link, withWay(front))
	end
	for i = #T.backs, 1, -1 do
		local e = T.backs[i]
		local now = lockOf(e.M, e.side)
		local out, into = crossing(T, e.M, e.side, layout)
		-- the whole train is past it, and goes out by it next
		local leaves = N == e.M and as ~= e.side and not into
		local keep = back or (into and not out) or (not leaves and nearMount(T, e.M, e.side))
		if now ~= e or e.train ~= T or not keep then
			table.remove(T.backs, i)
			local was = e.back
			e.back = nil
			-- let go of since: put back, unless something else switched it
			if now == e or (not now and branchIndex(e.M, e.side) == was) then
				writeBranch(e.M, e.side, e.index, now == e)
			end
		end
	end
	if #T.backs == 0 then
		T.backs = nil
	end
end

-- Sets each merge that followers of train T crossed at this look (F.came), or are about to
-- cross, to the track they come by: a train that reverses only turns around once it has gone
-- back TURN_STUDS, and a car nearer than that to the merge rolls back over it before. A merge
-- the train is going out by, on a reversing loop, stays. So do all of them while a car goes
-- back.
local function holdMerges(T)
	if T.backs then
		settleBacks(T)
	end
	for _, F in T.followers do
		local M, side, from = nil, nil, F.link
		if F.came then
			M, side, from = F.came.M, F.came.side, F.came.from
			F.came = nil
		elseif from then
			local dir, s = F.way or F.dir, F.s
			if (if dir > 0 then from.len - s else s) < MERGE_UNITS * (F.scale or 1) then
				M, side = arrival(from, dir)
			end
		end
		if
			M
			and #M.sides[side] > 1
			and M.sides[side][branchIndex(M, side) + 1] ~= from
			and not otherIn(from.block, T)
			and not goesBack(T)
		then
			local layout = layoutOf(T.followers, withWay)
			if not crossing(T, M, side, layout) then
				if leavesLater(T, M, side, layout) then
					holdBack(T, M, side, from)
				else
					setMerge(T, M, side, from)
				end
			end
		end
	end
end

-- for the in-game tests
Control.holdMerges = holdMerges

-- Puts the merges set for train T back to their old branch, once it has let go of them and
-- no follower can roll back over them; with all, all it has let go of. One that was
-- switched or locked by another train since is left alone.
local function settleMerges(T, n, all: boolean?)
	local merges = T.merges
	if not merges then
		return
	end
	for i = #merges, 1, -1 do
		local m = merges[i]
		local M = n and n.mounts[m.c]
		local e = M and lockOf(M, m.side)
		local near = M and not all and nearMount(T, M, m.side)
		if not (near or (e and e.train == T)) then
			table.remove(merges, i)
			if M and not e and #M.sides[m.side] > 1 and branchIndex(M, m.side) == m.index then
				-- no walk crosses a block that no train holds or stands in
				local B = M.sides[m.side][1].block
				local free = holders[B] == nil and not occupants[B]
				writeBranch(M, m.side, Network.clampBranch(M, m.side, m.was), free)
			end
		end
	end
	if #merges == 0 then
		T.merges = nil
	end
end

-- Train T now runs the other way, F.way of each follower. Each place where tracks came
-- together between its cars is a junction for it now: it is set to the track they came by,
-- and locked there. One in a block the train doesn't hold yet is set once it does (T.unset,
-- see poll). Returns the blocks between the cars, each with the followers that are past it
-- already, the ones ahead of it the new way.
local function setBehind(T, followers): { [any]: { [any]: boolean } }
	T.unset = nil
	local layout = layoutOf(followers, againstWay)
	local past, counts, before = {}, {}, {}
	for _, gap in layout.gaps do
		before[gap.to] = gap.from
	end
	for _, gap in layout.gaps do
		-- the cars up to this gap, the old way
		local set, count, L = {}, 0, gap.from
		for _ = 1, #followers do
			for _, F in layout.cars[L] do
				set[F] = true
				count += 1
			end
			L = before[L]
			if not L then
				break
			end
		end
		for _, st in gap.steps do
			local M, side, from = st[1], st[2], st[3]
			local B = from.block
			-- in a block between several cars, the ones past all of it
			if not past[B] or count < counts[B] then
				past[B], counts[B] = set, count
			end
			setMerge(T, M, side, from)
			if #M.sides[side] > 1 and not T.held[B] then
				T.unset = T.version
			end
		end
	end
	return past
end

-- Holding blocks --------------------------------------------------------------------------

local function hold(T, B, how: string)
	holders[B] = T
	dirty[B] = true
	T.held[B] = true
	if T.been then
		T.been[B] = nil
	end
	T.version += 1
	if events then
		log(how, { train = T.id, block = B.id })
	end
end

-- The middle of the placed followers in list, or nil.
local function middleOf(list)
	local x, y, z, k = 0, 0, 0, 0
	for _, F in list or {} do
		if F.x then
			x, y, z, k = x + F.x, y + F.y, z + F.z, k + 1
		end
	end
	if k == 0 then
		return nil
	end
	return { x / k, y / k, z / k }
end

-- Whether train T is ahead of train U along the way U runs: true, false, or nil when it
-- can't tell (no follower placed).
local function aheadOf(T, U, uFollowers): boolean?
	local us = uFollowers or U.followers
	local a, b = middleOf(T.followers), middleOf(us)
	-- the way the train ran: a follower's rail tangent, along its direction
	local way = nil
	for _, F in us or {} do
		if not way and F.link and F.seg and F.dir then
			local tx, ty, tz = Geometry.tangent(F.link, F.seg)
			way = { tx * F.dir, ty * F.dir, tz * F.dir }
		end
	end
	if not (a and b and way) then
		return nil
	end
	return (a[1] - b[1]) * way[1] + (a[2] - b[2]) * way[2] + (a[3] - b[3]) * way[3] > 0
end

-- Whether train V is in front of train U, the two running the same way: V is ahead along
-- the way U runs, and U isn't ahead along the way V runs. Of two trains facing each other,
-- each is ahead of the other, so neither is in front.
local function inFrontOf(V, U): boolean
	return aheadOf(V, U) == true and aheadOf(U, V) == false
end

-- The train in front of the trains in list, which runs first: the one no other train in
-- the list runs ahead of the same way, the lowest id first; nil for an empty list.
local function frontOf(list)
	table.sort(list, function(a, b)
		return a.id < b.id
	end)
	for _, U in list do
		local behind = false
		for _, V in list do
			if V ~= U and inFrontOf(V, U) then
				behind = true
				break
			end
		end
		if not behind then
			return U
		end
	end
	return list[1]
end

-- The train other than T with a follower in block B that runs in front of the others, or
-- nil.
local function heirOf(B, T)
	local list = {}
	for U in occupants[B] or {} do
		if U ~= T then
			table.insert(list, U)
		end
	end
	return frontOf(list)
end

-- Whether follower F, going on the way it runs through the junctions as they are set,
-- comes to block B within span units.
local function reaches(F, B, span: number): boolean
	local L, dir = F.link, F.dir or 1
	if L.block == B then
		return true
	end
	local dist = if dir > 0 then L.len - F.s else F.s
	for _ = 1, WALK_STEPS do
		if dist > span then
			return false
		end
		local M, as = arrival(L, dir)
		local N, nd = nextRail(M, 3 - as)
		if not N then
			return false
		end
		if N.block == B then
			return true
		end
		dist += N.len
		L, dir = N, nd
	end
	return false
end

-- The ones of a train's followers fs that are past block B, which it stands in: those that
-- don't come to B within the train's length (twice its widest span, which allows for curves).
local function pastOf(fs, B)
	local span = 0
	for i, F in fs do
		for j = i + 1, #fs do
			local G = fs[j]
			if F.x and G.x then
				local d = math.sqrt((F.x - G.x) ^ 2 + (F.y - G.y) ^ 2 + (F.z - G.z) ^ 2)
				span = math.max(span, d)
			end
		end
	end
	span = 2 * span + 200
	local set = {}
	for _, F in fs do
		if F.link and not reaches(F, B, span) then
			set[F] = true
		end
	end
	return set
end

-- The ones of a train's followers that have been in block B: those in it, those ahead of
-- them, and those pastOf gives. On a small ring, the first car comes to B again within the
-- train's length, and only its place in the train tells that it has been there.
local function beenThrough(followers, B)
	local all = true
	for _, F in followers do
		all = all and F.link ~= nil and F.link.block == B
	end
	local set = {}
	if all then
		for _, F in followers do
			set[F] = true
		end
		return set
	end
	set = pastOf(followers, B)
	local layout = layoutOf(followers, withWay)
	local ahead = {}
	for _, gap in layout.gaps do
		ahead[gap.from] = gap.to
	end
	for L in layout.cars do
		local K = if L.block == B then L else nil
		for _ = 1, #followers do
			if not K then
				break
			end
			for _, F in layout.cars[K] do
				set[F] = true
			end
			K = ahead[K]
		end
	end
	return set
end

-- Train T hands block B, which train U stands in, to U, with T's locks in it, so a
-- junction U is on stays locked. U's followers in B, and those past it, count
-- as having been in it.
local function handOver(T, B, U)
	holders[B] = U
	dirty[B] = true
	T.held[B] = nil
	if T.been then
		T.been[B] = nil
	end
	U.held[B] = true
	U.been = U.been or {}
	U.been[B] = beenThrough(U.followers or {}, B)
	U.version += 1
	for _, e in lockList do
		if e.train == T and e.block == B then
			e.train = U
		end
	end
	T.version += 1
	if events then
		log("hand_over", { train = T.id, to = U.id, block = B.id })
	end
end

-- Train T lets go of block B. When other trains stand in it, the one in front takes the
-- block and T's locks in it, so a junction it is on stays locked.
local function release(T, B)
	local heir = if holders[B] == T then heirOf(B, T) else nil
	if heir then
		handOver(T, B, heir)
	else
		if holders[B] == T then
			holders[B] = nil
			dirty[B] = true
		end
		T.held[B] = nil
		if T.been then
			T.been[B] = nil
		end
		unlockBlock(T, B)
		T.version += 1
	end
	if events then
		log("release", { train = T.id, block = B.id })
	end
end

local function releaseAll(T)
	for B in T.held do
		release(T, B)
	end
end

-- Train T takes block B, which it stands in and no train holds. At the train's first look
-- on a network, the followers in B, and those past it, count as having been in it: a train
-- first seen across a signal lets go of the block its rear stood in once the rear leaves.
local function claim(T, B)
	hold(T, B, "claim")
	lockAll(T, B)
	if not T.claimed then
		T.been[B] = beenThrough(T.followers, B)
	end
end

-- for the in-game tests
Control.hold = hold
Control.release = release
Control.claim = claim

-- Walks ------------------------------------------------------------------------------------

-- The walk from the end of rail L heading dir: { dist, kind, block, M, side, signal,
-- blocks, order, at }, where dist is from L's arrival end to the limit point (kind "stop"
-- at the train's own Station), blocks lists the blocks it crossed, order has them in the
-- order met, and at[B] is how far from L's arrival end it enters block B. It crosses the
-- blocks the train holds, and the ones it stands in that another train holds (just split
-- off it, the train is in that one's block), up to far units (default the train's horizon).
local function walk(T, L, dir: number, far: number?)
	local dist = 0
	local blocks = { [L.block] = true }
	local order = { L.block }
	local at = { [L.block] = 0 }
	local r
	local cur, cd = L, dir
	for _ = 1, WALK_STEPS do
		local M, as = arrival(cur, cd)
		local side = 3 - as
		if isStop(T, M, side) then
			r = { dist = dist, kind = "stop", M = M, side = side }
			break
		end
		local N, nd = nextRail(M, side)
		if not N then
			r = { dist = dist, kind = "end", M = M, side = side }
			break
		end
		if not Routing.mayLeave(M, side) then
			r = { dist = dist, kind = "against", M = M, side = side }
			break
		end
		if not T.held[N.block] and not (T.occ and T.occ[N.block] and holders[N.block] ~= nil) then
			local s = M.sig[side]
			r = {
				dist = dist,
				kind = if stops(s) then "red" else "block",
				block = N.block,
				M = M,
				side = side,
				signal = s,
			}
			break
		end
		if not blocks[N.block] then
			blocks[N.block] = true
			table.insert(order, N.block)
			at[N.block] = dist
		end
		dist += N.len
		-- no further than the train could need to see: on a short loop a walk would
		-- otherwise come round to the blocks behind the train and keep them held
		if dist > (far or T.horizon or WALK_UNITS) then
			r = { dist = HUGE, kind = "clear" }
			break
		end
		cur, cd = N, nd
	end
	-- out of steps on held track: stop where the walk got to
	r = r or { dist = dist, kind = "end" }
	r.blocks, r.order, r.at = blocks, order, at
	return r
end

-- The blocks train T reserves at once from the limit point at (M, side), as { B, M, side }
-- entries (each block with the side of a mount it is entered through), and the junction
-- branches its path takes; nil when one of them is held by another train, Force Red, or
-- left against a signal. Past a Rail Signal that is the block past it; past a Chain Signal,
-- every block on the path through to the block past the next Rail Signal, or to the block
-- the train's Station is in, whichever comes first. Nil too for a train whose Stations are
-- all full, and past a Chain Signal for one whose first route is still being searched.
local function planFrom(T, M, side: number)
	local first = M.sides[side][1]
	if not first then
		return nil, nil
	end
	local s = M.sig[side]
	-- a train whose Stations are all full holds at the next signal (Factorio's
	-- "Destination full"), and one still waiting for its first route to a new Station
	-- reserves no chain: the chain could lead past the Station it is about to get
	if T.station and not T.stopM then
		local st = T.routeStatus
		if st == "full" or (st == "pending" and s and s.chain) then
			refuse(T, if st == "full" then "full" else "route")
			return nil, nil
		end
	end
	if not (s and s.chain) then
		if taken(T, first.block) then
			refuse(T, "train", inTheWay(T, first.block))
			return nil, nil
		end
		return { { B = first.block, M = M, side = side } }, nil
	end
	local steps, choices, seen = {}, {}, {}
	local B = nil
	for _ = 1, WALK_STEPS do
		local key = nodeOf(M, side)
		if seen[key] then
			break
		end
		seen[key] = true
		local list = M.sides[side]
		local count = #list
		if count == 0 or (B ~= nil and isStop(T, M, side)) then
			break
		end
		if not Routing.mayLeave(M, side) then
			refuse(T, "against")
			return nil, nil
		end
		local index = 0
		if count > 1 then
			local e = lockOf(M, side)
			if e then
				index = e.index
			else
				index = hookBranch(T, M, side, count) or branchIndex(M, side)
				choices[key] = index
			end
		end
		local L = list[index + 1]
		local dir = away(L, M, side)
		if L.block ~= B then
			local sig = M.sig[side]
			if B ~= nil and stops(sig) and not T.held[L.block] then
				refuse(T, whyStops(sig))
				return nil, nil
			end
			if taken(T, L.block) then
				refuse(T, "train", inTheWay(T, L.block))
				return nil, nil
			end
			table.insert(steps, { B = L.block, M = M, side = side })
			if B ~= nil and not (sig and sig.chain) then
				break
			end
			B = L.block
		end
		local N, ns = arrival(L, dir)
		M, side = N, 3 - ns
	end
	return steps, choices
end
Control.planFrom = planFrom

-- What train T, standing with somewhere to go, waits for: "train" and that train, or what
-- refuse lists; nil when nothing it has asked for was refused.
function Control.waitOf(T): (string?, any)
	local limit = T.limit
	local p = T.parked
	if p then
		-- told to leave its Station: wayOut asks for the track ahead once its route is found
		if T.routeStatus == "full" then
			return "full", nil
		elseif T.routeStatus ~= "found" then
			return "route", nil
		end
	elseif limit and limit.kind == "train" then
		return "train", limit.train
	elseif limit and limit.kind ~= "block" then
		if limit.kind == "red" then
			return whyStops(limit.signal)
		end
		return if limit.kind == "against" then "against" else nil, nil
	end
	if T.waitWhat == nil then
		-- in a block another train holds, it reserves nothing until that train lets it go
		for B in T.occ or {} do
			local h = holders[B]
			if h and h ~= T then
				return "train", h
			end
		end
	end
	return T.waitWhat, T.waitTrain
end

-- The search behind Control.chainExits, as module functions over the state below, so a
-- search makes no closures. A search never calls another.
-- cxAgainst counts the ways that run into the back of a signal, and cxRound and cxRoundFree
-- those that go on past the search's reach, as round a loop, and the free ones of them.
-- cxStops and cxStopsFree count the Stations met while no train approaches.
local cxT, cxTotal, cxFree, cxVisits, cxLimit = nil, 0, 0, 0, 512
local cxAgainst, cxRound, cxRoundFree = 0, 0, 0
local cxStops, cxStopsFree = 0, 0

-- Whether a train may enter block B now (the approaching train's own holds count as free).
local function cxOpen(B): boolean
	local h = holders[B]
	return (h == nil or h == cxT) and not otherIn(B, cxT)
end

local function cxExit(ok: boolean)
	cxTotal += 1
	if ok then
		cxFree += 1
	end
end

local function cxExplore(M, side: number, B, clear: boolean, depth: number)
	cxVisits += 1
	if cxVisits > cxLimit or depth > WALK_STEPS then
		cxRound += 1
		if clear then
			cxRoundFree += 1
		end
		return
	end
	local list = M.sides[side]
	local T = cxT
	if #list == 0 or (T and B ~= nil and isStop(T, M, side)) then
		if B ~= nil then
			cxTotal += 1
			if clear then
				cxFree += 1
			end
		end
		return
	end
	if T == nil and B ~= nil and Control.router and Control.router:stopAt(M, side) then
		cxStops += 1
		if clear then
			cxStopsFree += 1
		end
	end
	if not Routing.mayLeave(M, side) then
		cxAgainst += 1
		return
	end
	local pick = nil
	if #list > 1 then
		local e = lockOf(M, side)
		if e then
			pick = e.index
		elseif T and Control.routeBranch then
			pick = Control.routeBranch(T, M, side)
		end
	end
	for i, L in list do
		if pick == nil or pick == i - 1 then
			local N, ns = arrival(L, away(L, M, side))
			if L.block ~= B then
				local sig = M.sig[side]
				local ok = clear and cxOpen(L.block) and not stops(sig)
				if B ~= nil and not (sig and sig.chain) then
					cxExit(ok)
				else
					cxExplore(N, 3 - ns, L.block, ok, depth + 1)
				end
			else
				cxExplore(N, 3 - ns, B, clear, depth + 1)
			end
		end
	end
end

-- Exits of the chain past Chain Signal s: { total, free }, the Rail Signals (and dead ends,
-- and the approaching train's Station) its blocks lead to, and how many of them a train may
-- reach now with every block on the way free. Junctions follow their lock, the branch the
-- approaching train's route takes, or every branch. T is that train (its own holds count as
-- free), or nil. A chain with no such exit counts, instead, the Stations on it while no train
-- approaches, else the ways that go round a loop of Chain Signals, else one exit that isn't
-- free when each way faces the back of a signal.
function Control.chainExits(s, net, T): (number, number)
	local M0 = net and net.mounts[s.mount]
	if not M0 or not s.side then
		return 0, 0
	end
	cxT, cxTotal, cxFree, cxVisits, cxLimit = T, 0, 0, 0, 512
	cxAgainst, cxRound, cxRoundFree = 0, 0, 0
	cxStops, cxStopsFree = 0, 0
	cxExplore(M0, s.side, nil, true, 0)
	cxT = nil
	if cxTotal > 0 then
		return cxTotal, cxFree
	elseif cxStops > 0 then
		return cxStops, cxStopsFree
	elseif cxRound > 0 then
		return cxRound, cxRoundFree
	end
	return if cxAgainst > 0 then 1 else 0, 0
end

-- the most mount sides a listing of a Chain Signal's blocks visits in all
local CHAIN_LIST_VISITS = 8192

-- A listing of every block Chain Signal s's color can depend on: the blocks its chain
-- searches can reach through any branch, their exits included. Control.chainBlocksStep
-- runs it a slice at a time. Nil when s has no mount on the network (no blocks).
function Control.chainBlocksJob(s, net)
	local M0 = net and net.mounts[s.mount]
	if not M0 or not s.side then
		return nil
	end
	-- a stack of (mount, side, block or false, depth); seen holds the sides of mounts the
	-- listing has been through, as the blocks past one don't depend on the way there
	return { stack = { M0, s.side, false, 0 }, n = 4, seen = {}, out = {}, visits = 0 }
end

-- Goes on with listing job for at most budget visits. Returns true and the blocks as a set
-- once it is done, nil for them when there are too many to list (such a signal is
-- refreshed on every change); false while it has more to do.
function Control.chainBlocksStep(job, budget: number): (boolean, { [any]: boolean }?)
	local stack, seen, out = job.stack, job.seen, job.out
	local n = job.n
	local spent = 0
	while n > 0 do
		if spent >= budget then
			job.n = n
			return false, nil
		end
		local M, side, B, depth = stack[n - 3], stack[n - 2], stack[n - 1], stack[n]
		stack[n - 3], stack[n - 2], stack[n - 1], stack[n] = nil, nil, nil, nil
		n -= 4
		spent += 1
		job.visits += 1
		if job.visits > CHAIN_LIST_VISITS then
			job.n = 0
			return true, nil
		end
		local key = nodeOf(M, side)
		if depth <= WALK_STEPS and not seen[key] then
			seen[key] = true
			local list = M.sides[side]
			if #list > 0 and Routing.mayLeave(M, side) then
				-- pushed last to first, so the first branch is listed first
				for i = #list, 1, -1 do
					local L = list[i]
					local N, ns = arrival(L, away(L, M, side))
					local into = B
					if L.block ~= B then
						out[L.block] = true
						local sig = M.sig[side]
						into = if B and not (sig and sig.chain) then nil else L.block
					end
					if into ~= nil then
						stack[n + 1], stack[n + 2], stack[n + 3], stack[n + 4] =
							N, 3 - ns, into, depth + 1
						n += 4
					end
				end
			end
		end
	end
	job.n = 0
	return true, out
end

-- Every block Chain Signal s's color can depend on, in one go (see chainBlocksJob).
function Control.chainBlocks(s, net)
	local job = Control.chainBlocksJob(s, net)
	if not job then
		return {}
	end
	local _, out = Control.chainBlocksStep(job, math.huge)
	return out
end

local function walkFrom(T, F)
	local key = F.link.id * 2 + (if F.dir > 0 then 1 else 0)
	local w = T.walks[key]
	if w and T.walkVersion == T.version and T.walkEpoch == epoch then
		Control.stats.walkHits += 1
		return w
	end
	if T.walkVersion ~= T.version or T.walkEpoch ~= epoch then
		T.walks = {}
		T.walkVersion = T.version
		T.walkEpoch = epoch
	end
	local t0 = os.clock()
	w = walk(T, F.link, F.dir)
	Control.stats.walks += 1
	Control.stats.walkSeconds += os.clock() - t0
	T.walks[key] = w
	return w
end

-- Units from follower F of train T, along its walk w, to the nearest follower of another
-- train ahead on the blocks the walk crosses, that train, and whether it runs the same
-- way; nil when there is none.
local function trainAhead(T, F, w): (number?, any, boolean)
	local any = otherIn(F.link.block, T)
	if not any then
		for B in w.blocks do
			if otherIn(B, T) then
				any = true
				break
			end
		end
	end
	if not any then
		return nil, nil, false
	end
	local best, who, sameWay = nil, nil, false
	local function look(L, startS: number, dir: number, base: number)
		for _, e in onRail[L] or {} do
			if e[1] ~= T then
				local ahead = if dir > 0 then e[2] - startS else startS - e[2]
				if ahead >= 0 and (not best or base + ahead < best) then
					best, who, sameWay = base + ahead, e[1], e[3] == dir
				end
			end
		end
	end
	look(F.link, F.s, F.dir, 0)
	local dist = if F.dir > 0 then F.link.len - F.s else F.s
	local cur, cd = F.link, F.dir
	for _ = 1, WALK_STEPS do
		if best or dist > w.dist + 1 or dist > (T.horizon or WALK_UNITS) then
			break
		end
		local M, as = arrival(cur, cd)
		local N, nd = nextRail(M, 3 - as)
		if not N then
			break
		end
		look(N, if nd > 0 then 0 else N.len, nd, dist)
		dist += N.len
		cur, cd = N, nd
	end
	return best, who, sameWay
end

-- Placing followers ------------------------------------------------------------------------

-- Whether point (x, y) is more than r from the rectangle around rail L, seen from above.
local function farFrom(L, x: number, y: number, r: number): boolean
	local b = L.bounds
	if not b then
		b = { math.huge, math.huge, -math.huge, -math.huge }
		for i, px in L.px do
			local py = L.py[i]
			b[1], b[2] = math.min(b[1], px), math.min(b[2], py)
			b[3], b[4] = math.max(b[3], px), math.max(b[4], py)
		end
		L.bounds = b
	end
	return x < b[1] - r or y < b[2] - r or x > b[3] + r or y > b[4] + r
end

local function try(F, L, x, y, z, best)
	-- a rail further than this is neither the nearest nor one of the nearly as near
	if best.L and farFrom(L, x, y, math.sqrt(best.d) + best.reach) then
		return
	end
	local d, s, i = Geometry.nearest(L, x, y, z, if L == F.link then F.seg else nil)
	if d < best.d then
		best.second = best.d
		best.d, best.L, best.s, best.i = d, L, s, i
	end
	if best.ties then
		table.insert(best.ties, { d = d, L = L, s = s, i = i })
	end
end

local function toWorldVector(grid, v)
	return grid:ToWorldVector(v)
end

-- The direction along rail L (segment i) follower F drives: its brick's X axis, turned
-- around when its speed is negative.
local function facing(F, L, i: number): number
	local fx, fy = Geometry.heading(F.brick, nil)
	local ok, w = pcall(toWorldVector, F.grid, Vector3(fx, fy, 0))
	if not ok then
		return 1
	end
	local tx, ty, tz = Geometry.tangent(L, i)
	local d = w.x * tx + w.y * ty + w.z * tz
	local sp = 1
	-- its own Speed, as the one it has now may be the mod's while the train is slowed; a
	-- servo's Top Speed doesn't say which way it goes
	local v = if F.kind == "motor" or F.kind == "rigid" then Speed.ownSpeed(F) else nil
	if v and v < 0 then
		sp = -1
	end
	return if d * sp >= 0 then 1 else -1
end

-- The mount and side rail L leaves through where it meets rail old across a mount (old
-- ends at the mount's other side), or nil.
local function crossingTo(old, L)
	if (old.a == L.a and old.as == 3 - L.as) or (old.b == L.a and old.bs == 3 - L.as) then
		return L.a, L.as
	end
	if (old.a == L.b and old.as == 3 - L.bs) or (old.b == L.b and old.bs == 3 - L.bs) then
		return L.b, L.bs
	end
	return nil, nil
end

-- The rail a follower takes leaving mount M through side: the locked branch, else the one
-- the junction is set to.
local function expectedRail(M, side: number)
	local list = M.sides[side]
	if #list == 1 then
		return list[1]
	end
	local e = lockOf(M, side)
	if e then
		return if e.back then list[e.back + 1] else e.rail
	end
	return list[branchIndex(M, side) + 1]
end

-- Places follower F at world (x, y, z) on net n; returns false when no rail is near.
local function place(F, n, x, y, z): boolean
	local sc = F.scale or 1
	local snap = settings().snapUnits * sc
	local best = { d = math.huge, ties = {}, reach = BRANCH_UNITS * sc }
	local L = F.link
	if L and F.net == n then
		try(F, L, x, y, z, best)
		for _, M in { L.a, L.b } do
			for side = FRONT, BACK do
				for _, K in M.sides[side] do
					if K ~= L then
						try(F, K, x, y, z, best)
					end
				end
			end
		end
	end
	if best.d > snap * snap then
		best = { d = math.huge, ties = {}, reach = BRANCH_UNITS * sc }
		local list = Network.near(n, x, y)
		if list then
			for _, K in list do
				try(F, K, x, y, z, best)
			end
		end
	end
	if best.d > snap * snap then
		return false
	end
	-- Nearly as near rails: just past a junction its branches run side by side, so the
	-- branch the junction is set to wins unless another is clearly nearer, from the look
	-- that crosses the junction's mount on; otherwise keep the rail the follower is on.
	local bd = math.sqrt(best.d)
	local want = F.pass and F.pass.expect
	local wantPick, curPick = nil, nil
	for _, c in best.ties do
		local gap = math.sqrt(c.d) - bd
		local expected = c.L == want
		if not expected and L and F.net == n and F.dir and c.L ~= L then
			-- only through the mount the follower is heading into
			local M, side = crossingTo(L, c.L)
			local aM, as = arrival(L, F.dir)
			expected = M == aM
				and side == 3 - as
				and #M.sides[side] > 1
				and expectedRail(M, side) == c.L
		end
		if expected and gap <= BRANCH_UNITS * sc then
			wantPick = c
		elseif c.L == F.link and gap <= TIE_UNITS * sc then
			curPick = c
		end
	end
	local pick = wantPick or curPick or best
	local old, oldS = F.link, F.s
	-- units moved the way the train ran (F.way), negative going the other way
	local went = 0
	F.link, F.s, F.seg, F.net = pick.L, pick.s, pick.i, n
	if old and old ~= pick.L and F.net == n then
		-- crossed a mount: the mount both rails share
		local P = pick.L
		local M, side = nil, nil
		if P.a == old.a or P.a == old.b then
			M, side = P.a, P.as
		end
		if P.b == old.a or P.b == old.b then
			M, side = P.b, P.bs
		end
		if M then
			local outward = if P.a == M and P.as == side then 1 else -1
			local onSame = (old.a == M and old.as == side) or (old.b == M and old.bs == side)
			if onSame and F.dir then
				-- two rails at the same side of M: the follower didn't cross M, so it keeps
				-- heading toward M or away from it
				local fromA = old.a == M and old.as == side
				local wasAway = if fromA then F.dir > 0 else F.dir < 0
				F.dir = if wasAway then outward else -outward
				if F.way then
					local wayAway = if fromA then F.way > 0 else F.way < 0
					F.way = if wayAway then outward else -outward
				end
			else
				F.dir = outward
				if F.way and oldS then
					-- across M from old's end at M's other side: the way it ran carries on
					-- past M, unless it was running away from M
					local atA = old.a == M and old.as == 3 - side
					local toM = if atA then F.way < 0 else F.way > 0
					local before = if atA then oldS else old.len - oldS
					local past = if P.a == M and P.as == side then pick.s else P.len - pick.s
					went = if toM then before + past else -(before + past)
					F.way = if toM then outward else -outward
				end
			end
			if onSame and F.pass and F.pass.M == M then
				-- the nearest of two branches changed while they still run side by side
				F.pass.L = P
			elseif not onSame then
				if #M.sides[1] > 1 or #M.sides[2] > 1 then
					F.crossed = M.id
				end
				if #M.sides[3 - side] > 1 then
					F.came = { M = M, side = 3 - side, from = old }
				end
				-- for the test log: how far past the mount the follower is
				F.passedMount = M.id
				F.passedBy = if P.a == M then pick.s else P.len - pick.s
				if #M.sides[side] > 1 then
					local e = lockOf(M, side)
					F.pass = {
						M = M,
						side = side,
						L = P,
						expect = expectedRail(M, side),
						locked = e ~= nil,
					}
				else
					F.pass = nil
				end
			end
		end
	elseif old == pick.L and oldS then
		local ds = pick.s - oldS
		if math.abs(ds) > 2 then
			F.dir = if ds > 0 then 1 else -1
		end
		if F.way then
			went = ds * F.way
		end
	end
	if not F.dir then
		F.dir = facing(F, pick.L, pick.i)
	end
	if not F.way then
		F.way, F.back, F.fresh = F.dir, 0, true
	end
	-- how far it has gone back against the way the train ran, less what it came forward
	F.back = math.max(0, (F.back or 0) - went)
	return true
end

-- for the in-game tests
Control.place = place

-- The direction along its rail that follower F's own Speed drives it: 1 or -1, or nil when it
-- doesn't say (no Speed of its own, Speed 0, or turned across its rail).
local function drivesAlong(F): number?
	if not (F.kind == "motor" or F.kind == "rigid") or not (F.link and F.seg and F.brick) then
		return nil
	end
	local top = Speed.ownSpeed(F)
	if not top or top == 0 then
		return nil
	end
	local fx, fy, known = Geometry.heading(F.brick, nil)
	if not known then
		return nil
	end
	local ok, w = pcall(toWorldVector, F.grid, Vector3(fx, fy, 0))
	if not ok then
		return nil
	end
	local tx, ty, tz = Geometry.tangent(F.link, F.seg)
	local d = w.x * tx + w.y * ty + w.z * tz
	if math.abs(d) < TURN_AXIS then
		return nil
	end
	return if (d > 0) == (top > 0) then 1 else -1
end

-- the most rails looked through from one follower of a train for the next
local ALIGN_RAILS = 128

-- How well follower F shows which way its train runs: best by moving, then by its own Speed,
-- then as a motor at Speed 0, which its engine drives; and better once it has been on the
-- rails. With drive, only its Speed counts before that.
local function headingRank(F, drive: boolean): number
	if not drive and not F.fresh and (F.v or 0) / 10 >= STILL_SPEED then
		return 7
	end
	local rank = if drivesAlong(F) then 4 elseif F.kind == "motor" then 2 else 0
	return rank + (if F.fresh then 1 else 2)
end

-- Heads every follower of train T on network n the way the train runs, so it can turn
-- around: one alone was headed the way its brick faces, which may be backward. The way is
-- that of the follower that shows it best (headingRank), or with drive the way its Speed
-- drives it. From there it goes to the nearest follower along the track, on from that one
-- to the nearest left, and so on, so a train on a reversing loop, whose rails can be
-- reached both ways, gets each car's way from the car beside it. One the track doesn't lead
-- to, as on the other of two branches that still run side by side, heads as the nearest one
-- it leads to does. Gives the followers it turned, or nil when all of them headed that way.
local function alignWays(T, n, drive: boolean): { [any]: boolean }?
	local ref, rank = nil, 0
	-- rail -> the followers on it still to head
	local waiting, left = {}, 0
	for _, F in T.followers do
		if F.link and F.net == n and F.way then
			local r = headingRank(F, drive)
			if r > rank then
				ref, rank = F, r
			end
			waiting[F.link] = waiting[F.link] or {}
			waiting[F.link][F] = true
			left += 1
		end
	end
	if not ref then
		return nil
	end
	local turned = nil
	local headed = {}
	local function head(F, way: number)
		if F.way ~= way then
			F.dir, F.way, F.back, F.pass = way, way, 0, nil
			turned = turned or {}
			turned[F] = true
		end
		waiting[F.link][F] = nil
		left -= 1
		table.insert(headed, F)
	end
	head(ref, drive and drivesAlong(ref) or ref.way)
	-- What the search has yet to look at, each dist past the last follower it headed: a
	-- follower and its way, or a rail to go along in direction dir, where the train runs
	-- the way dir * s.
	local open = {}
	local function onto(M, side: number, dist: number, s: number)
		for _, K in M.sides[side] do
			table.insert(open, { dist = dist, L = K, dir = away(K, M, side), s = s })
		end
	end
	local function from(F)
		for G in waiting[F.link] do
			table.insert(open, { dist = math.abs(G.s - F.s), F = G, way = F.way })
		end
		for s = -1, 1, 2 do
			local dir = F.way * s
			local M, as = arrival(F.link, dir)
			onto(M, 3 - as, if dir > 0 then F.link.len - F.s else F.s, s)
		end
	end
	from(ref)
	-- rail -> the directions it was gone along since the last follower
	local seen, looked = {}, 0
	while left > 0 and looked < ALIGN_RAILS do
		local at = nil
		for i, e in open do
			if not at or e.dist < open[at].dist then
				at = i
			end
		end
		if not at then
			break
		end
		local e = open[at]
		open[at] = open[#open]
		open[#open] = nil
		local L = e.L
		if e.F then
			if waiting[e.F.link][e.F] then
				head(e.F, e.way)
				from(e.F)
				seen, looked = {}, 0
			end
		elseif not (seen[L] and seen[L][e.dir]) then
			seen[L] = seen[L] or {}
			seen[L][e.dir] = true
			looked += 1
			for G in waiting[L] or {} do
				local past = if e.dir > 0 then G.s else L.len - G.s
				table.insert(open, { dist = e.dist + past, F = G, way = e.dir * e.s })
			end
			local M, as = arrival(L, e.dir)
			onto(M, 3 - as, e.dist + L.len, e.s)
		end
	end
	local reached = table.clone(headed)
	for _, F in if left > 0 then T.followers else {} do
		if F.link and waiting[F.link] and waiting[F.link][F] and F.seg then
			local G, best = nil, math.huge
			for _, H in reached do
				local d = (H.x - F.x) ^ 2 + (H.y - F.y) ^ 2 + (H.z - F.z) ^ 2
				if d < best and H.seg then
					G, best = H, d
				end
			end
			if G then
				local ax, ay, az = Geometry.tangent(G.link, G.seg)
				local bx, by, bz = Geometry.tangent(F.link, F.seg)
				local same = ax * bx + ay * by + az * bz >= 0
				head(F, if same then G.way else -G.way)
			end
		end
	end
	return turned
end

-- for the in-game tests
Control.alignWays = alignWays

-- Heads train T's followers, just placed on network n, one way (alignWays) when some are new
-- on the rails or in the train, or when Control.headAgain asks. Whether the train now runs
-- the other way than it reserved track.
local function alignTrain(T, n): boolean
	local again = T.headAgain == true
	local due = again or T.aligned ~= T.followers
	for _, F in T.followers do
		due = due or F.fresh == true
	end
	if not due then
		return false
	end
	local turned = alignWays(T, n, again)
	local back = false
	for F in turned or {} do
		back = back or not F.fresh
	end
	for _, F in T.followers do
		F.fresh, F.turned = nil, nil
	end
	T.aligned, T.headAgain = T.followers, nil
	return back
end

-- Heads train T the way its followers' own Speeds drive it, at its next look: a loaded world
-- gives those back once the train is on the rails.
function Control.headAgain(T)
	T.headAgain = true
end

-- Records the branch follower F of train T took at its last junction, once it is past.
local function settlePass(T, F)
	local p = F.pass
	if not p or F.link ~= p.L then
		return
	end
	local fromM = if F.dir > 0 then F.s else F.link.len - F.s
	if F.link.a ~= p.M and F.link.b ~= p.M then
		return
	end
	if fromM < math.min(PASS_UNITS * (F.scale or 1), F.link.len * 0.6) then
		return
	end
	F.pass = nil
	local key = nodeOf(p.M, p.side)
	local q = T.passages[key]
	if not q or q.seen[F] then
		q = { L = F.link, seen = {}, n = 0, Mc = p.M.c, side = p.side }
		T.passages[key] = q
	end
	q.seen[F] = true
	q.n += 1
	if events then
		log("pass", {
			train = T.id,
			mount = p.M.id,
			side = p.side,
			rail = F.link.id,
			first = q.n == 1,
			split = q.L ~= F.link,
			locked = p.locked,
			expected = if p.expect then p.expect.id else nil,
		})
	end
	if q.n >= #T.followers then
		T.passages[key] = nil
	end
end

-- Rates --------------------------------------------------------------------------------------

-- The scale of train T's smallest follower: 1 on full-size rails, a fifth on micro rails.
local function minScale(T): number
	local scale = 1
	for _, F in T.followers do
		scale = math.min(scale, F.scale or 1)
	end
	return scale
end

-- Train T's braking rate in studs per second per second: its front Train Controller's
-- Braking, else the Train Settings rule's, scaled for its rails.
local function brakingOf(T, scale: number?): number
	return (T.setBraking or rates.braking) * (scale or minScale(T))
end
Control.brakingOf = brakingOf

-- The rate, per second, at which train T's followers follow a lower command.
local function followRate(T, S): number
	if T.rigid then
		return 20
	end
	return (T.k or S.brakingRate) * S.brakingShare
end

-- How far ahead of its lead train T reserves at speed v, in units: its stopping distance
-- at its braking rate, with tau the followers' lag plus lag ticks until the next poll acts,
-- the margins, the extra reach, and a poll of travel. Also returns tau.
local function reachFor(T, v: number, lag: number, S): (number, number)
	local scale = minScale(T)
	local decel = brakingOf(T, scale)
	local tau = 1 / followRate(T, S) + (lag + 2) * tickSeconds()
	local reach = (v * v / (2 * decel) + v * tau) * 10
		+ S.marginStuds * 10 * scale
		+ S.reserveExtraStuds * 10 * scale
		+ v * 10 * lag * tickSeconds()
	return reach, tau
end

-- Units train U needs to stop at twice its braking rate (its emergency limit), the most
-- room a train behind it can count on.
local function stopRoomOf(U): number
	local v = U.speed or 0
	return v * v / (4 * brakingOf(U)) * 10
end
Control.stopRoomOf = stopRoomOf

-- The poll ----------------------------------------------------------------------------------

Control.stats =
	{ polls = 0, pollSeconds = 0, walks = 0, walkSeconds = 0, walkHits = 0, pollMax = 0 }

-- Train T leaves the Station it stands at: its Station changed and a Station of the new
-- name has room, it was pushed off, or it was lifted, removed, or coupled to another.
local function depart(T)
	local p = T.parked
	if not p then
		return
	end
	T.parked = nil
	T.offStop = nil
	T.version += 1
	if Control.router then
		Control.router:unpark(T.id)
	end
	log("leave", { train = T.id, station = p.station })
	if Control.onStop then
		local ok, err = pcall(Control.onStop, T, "leave", p)
		if not ok then
			report(`a Station departure failed: {err}`)
		end
	end
end

-- Follower F, lifted off its rail, is placed afresh from where it is once it is back on one:
-- the rail, the direction it ran, and its speed window are forgotten.
local function liftFollower(F)
	F.link, F.s, F.seg, F.net, F.dir = nil, nil, nil, nil, nil
	F.way, F.back, F.fresh = nil, nil, nil
	F.pass, F.crossed, F.came, F.passedMount, F.passedBy = nil, nil, nil, nil, nil
	F.at, F.v = nil, nil
end

-- Train T, lifted off the rails, lets go of every block it holds and of its Station's
-- reservation, and leaves the Station it stands at. Put back on the rails, it takes the
-- blocks it stands in then and searches its route from there.
local function unmanage(T)
	-- one that was never run holds track too, when it joined or split off one that did
	if T.managed or next(T.held) then
		T.managed = false
		T.lifted = true
		-- a train lifted while it stops first at its old Station takes its new one
		T.backing = nil
		local first = T.stopFirst
		if first then
			T.stopFirst = nil
			Control.setStation(T, first.name)
		end
		depart(T)
		releaseAll(T)
		Speed.releasePowered(T)
		-- a lifted train no longer counts toward its Station's limit
		if Control.router then
			Control.router:forget(T.id)
		end
		T.routeStatus = nil
		T.stopComp, T.stopSide, T.stopRec, T.stopM = nil, nil, nil, nil
		T.stopDecided, T.decidedFor, T.passing = nil, nil, nil
		T.chainWait, T.blocked, T.braking = nil, nil, nil
		T.limit, T.lead, T.D, T.cap, T.stopDistance = nil, nil, nil, nil, nil
		T.ramp, T.rampAt, T.gap = nil, nil, nil
		T.claimed, T.been, T.occ, T.ranOnto = nil, {}, nil, nil
		T.passages = {}
		for _, F in T.followers do
			F.back = 0
		end
		T.version += 1
		log("unmanaged", { train = T.id })
	end
end

-- After a new network, no train reserves on a part of it until every train on that part
-- has been looked at once there: waitParts holds those parts, and waitAll is set while a
-- train with no follower placed on the new network is still to be looked at.
local waitParts = {}
local waitAll = false

-- Whether a train may reserve block B now.
local function mayReserve(B): boolean
	local part = B and B.part
	return not waitAll and not (part and waitParts[part]) and not Network.pendingAt(part)
end

-- Lets go of the blocks behind train T on network n, its followers in the blocks occ:
-- where every follower has been and none is now. Blocks ahead are kept however far they
-- reach, so a chain stays reserved to its end. A walk round a loop meets blocks the train
-- has been through again; those within far (the distance it needs to stop) stay, and the
-- rest go, so a train waiting for one gets it before this train asks for it again.
local function letGo(T, n, occ, far: number)
	local behind = {}
	local any = false
	for B, set in T.been do
		if T.held[B] and not occ[B] then
			local all = true
			for _, F in T.followers do
				if not set[F] then
					all = false
					break
				end
			end
			if all then
				behind[B] = true
				any = true
			end
		end
	end
	if not any then
		return
	end
	for _, F in T.followers do
		if F.link and F.net == n then
			local w = walkFrom(T, F)
			local rest = if F.dir > 0 then F.link.len - F.s else F.s
			for _, B in w.order do
				if rest + w.at[B] > far then
					break
				end
				behind[B] = nil
			end
		end
	end
	for B in behind do
		release(T, B)
	end
end
Control.letGo = letGo

-- Lets go of the blocks train T holds that none of its followers stands in or reaches on its
-- walks now, and that aren't between them: blocks reserved past a Station the train has just
-- learned of, ahead on a branch it no longer takes, or cut off by a rail taken away. The walks
-- go on past its horizon: a chain through a long single line may end beyond it, and has to
-- stay whole. A block some followers have been in stays when no track joins them all, or
-- while one goes back.
local function letGoAhead(T, n)
	local keep = {}
	for _, F in T.followers do
		if F.link and F.net == n then
			for B in walk(T, F.link, F.dir, WALK_UNITS).blocks do
				keep[B] = true
			end
		end
	end
	local layout = layoutOf(T.followers, withWay)
	local joined = joinsAll(layout) and not goesBack(T)
	for _, gap in layout.gaps do
		for _, st in gap.steps do
			keep[st[3].block] = true
		end
	end
	local drop = {}
	for B in T.held do
		local been = T.been and T.been[B]
		local entered = been and next(been) ~= nil
		if not keep[B] and not (T.occ and T.occ[B]) and (joined or not entered) then
			table.insert(drop, B)
		end
	end
	for _, B in drop do
		release(T, B)
	end
end
Control.letGoAhead = letGoAhead

-- After the junctions ahead of standing train T were set for another way: when it holds track
-- that this way doesn't take, it lets go of all it reserved ahead, and reserves the new way
-- whole from the next signal. Keeping a part could stop it inside a junction.
local function startAhead(T, n)
	local keep = {}
	for _, F in T.followers do
		if F.link and F.net == n then
			for B in walk(T, F.link, F.dir, WALK_UNITS).blocks do
				keep[B] = true
			end
		end
	end
	local ahead, stray = {}, false
	for B in T.held do
		local been = T.been and T.been[B]
		if not (T.occ and T.occ[B]) and not (been and next(been)) then
			table.insert(ahead, B)
			stray = stray or not keep[B]
		end
	end
	if stray then
		for _, B in ahead do
			release(T, B)
		end
	end
end

-- The Station mount and side a route r ends at on network n.
local function routeStop(r, n)
	local m = r.stop.mount
	local comp = if type(m) == "table" and m.c then m.c else m
	return comp, comp and n.mounts[comp] or nil
end

-- Whether parked train T, told to leave, may go: its route's Station is known and it holds
-- the track past the next signal ahead, which it reserves here when it can, so it never
-- starts toward a signal it would have to stop at at once. F is its lead follower.
-- One that couldn't move stays: it has an error, stands in a block another train holds, or
-- its track is being rebuilt.
local function wayOut(T, n, F, ctx): boolean
	if ctx.err or not ctx.safe then
		return false
	end
	local r = Control.router and Control.router:current(T.id)
	if not (r and r.status == "found" and r.stop) then
		return false
	end
	if not (F and F.link and F.net == n) then
		return true
	end
	local oldM, oldSide = T.stopM, T.stopSide
	local _, M = routeStop(r, n)
	T.stopM, T.stopSide = M, r.stop.side
	local w = walk(T, F.link, F.dir)
	local ok = w.kind ~= "red"
	refuse(T, nil)
	if not ok then
		refuse(T, whyStops(w.signal))
	end
	if w.kind == "block" then
		local steps, choices = nil, nil
		if mayReserve(w.block) then
			steps, choices = planFrom(T, w.M, w.side)
		end
		if steps then
			for _, st in steps do
				if not T.held[st.B] then
					hold(T, st.B, "reserve")
				end
			end
			lockPath(T, steps[1].M, steps[1].side, choices)
		else
			ok = false
		end
	end
	T.stopM, T.stopSide = oldM, oldSide
	return ok
end

-- A grid's speed in studs per second.
local function gridSpeed(g): number
	local v = g.velocity
	return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) / 10
end

-- The steps of a poll share ctx, a table made per poll: the settings S, the time now,
-- the ticks late, and what each step works out for the steps after it.

-- 1. Places every follower of train T on network n: ctx.placed, ctx.detached, ctx.offRail
-- (followers no rail is near), ctx.override (one has Branch Override set), ctx.occ (the
-- blocks they are in), and ctx.v (the train's speed).
local function placeFollowers(T, n, ctx)
	local now = ctx.now
	local placed, detached, offRail = 0, 0, 0
	local occ = {}
	local moved, count = 0, 0
	-- the followers on the rails
	local onGrid = 0
	local gridSum, gridCount = 0, 0
	local override = false
	local rec = events ~= nil
	for i, F in T.followers do
		local c = F.c
		local bo = num(field(c, "branchOverride"))
		if bo and bo >= 0 then
			override = true
		end
		if c.alive and F.grid then
			local p = F.grid:ToWorld(F.localPos)
			if field(c, "attached") == false then
				detached += 1
				liftFollower(F)
				F.x, F.y, F.z = p.x, p.y, p.z
			else
				onGrid += 1
				-- grids don't move every tick, so speed is measured over a window
				if not F.at then
					F.at, F.ax, F.ay, F.az = now, p.x, p.y, p.z
				elseif now - F.at >= SPEED_WINDOW then
					local d = math.sqrt((p.x - F.ax) ^ 2 + (p.y - F.ay) ^ 2 + (p.z - F.az) ^ 2)
					F.v = d / (now - F.at)
					F.at, F.ax, F.ay, F.az = now, p.x, p.y, p.z
				end
				if F.v then
					moved += F.v
					count += 1
				end
				F.x, F.y, F.z = p.x, p.y, p.z
				if rec then
					-- the grids' own speed, logged beside the measured one
					local okG, gs = pcall(gridSpeed, F.grid)
					if okG then
						gridSum += gs
						gridCount += 1
					end
				end
				if place(F, n, p.x, p.y, p.z) then
					placed += 1
					occ[F.link.block] = true
					if F.crossed then
						if rec then
							log("cross", { train = T.id, mount = F.crossed, f = i })
						end
						F.crossed = nil
					end
					if F.passedMount then
						local pass = T.passing
						if pass and pass.M.id == F.passedMount then
							pass.crossed[F] = true
						end
						if rec then
							log("mount_pass", {
								train = T.id,
								mount = F.passedMount,
								f = i,
								past = F.passedBy / 10,
								v = (F.v or 0) / 10,
							})
						end
						F.passedMount = nil
					end
					settlePass(T, F)
				else
					-- headed afresh once it is back on a rail
					F.link, F.s, F.seg, F.dir, F.way = nil, nil, nil, nil, nil
					offRail += 1
				end
			end
		end
	end
	ctx.realigned = alignTrain(T, n)
	T.placeStamp = (T.placeStamp or 0) + 1
	ctx.placed, ctx.detached, ctx.offRail, ctx.override = placed, detached, offRail, override
	ctx.occ = occ
	ctx.v = if count > 0 then moved / count / 10 else 0
	ctx.vg = if gridCount > 0 then gridSum / gridCount else ctx.v
	-- standing still: every follower on the rails measured, and slower than STILL_SPEED on
	-- the whole
	if onGrid > 0 and count == onGrid and ctx.v < STILL_SPEED then
		T.stillSince = T.stillSince or now
	else
		T.stillSince = nil
	end
end

-- Whether train T has stopped: it has stood still for STILL_SECONDS, and the mod gives it
-- no speed (or it has stood still for STUCK_SECONDS).
local function stopped(T, now: number): boolean
	local since = T.stillSince
	if since == nil then
		return false
	end
	local still = now - since
	return still >= STUCK_SECONDS or (still >= STILL_SECONDS and (T.ramp or 0) < STILL_SPEED)
end
Control.stopped = stopped

-- 2. Claims the free blocks train T stands in, and records which followers have been in
-- each block it holds: a block every follower has been in, and none is in now, is behind
-- the train. ctx.safe is false while a follower isn't placed or stands in a block another
-- train holds.
local function occupy(T, n, ctx)
	local occ = ctx.occ
	local safe = ctx.placed == #T.followers
	T.been = T.been or {}
	-- the blocks it stands in that another train holds: its walks cross them, so they start
	-- over when these change
	local shared, sharedCount = nil, 0
	for B in occ do
		local h = holders[B]
		if h ~= T then
			-- entered without holding it; a train standing in a block it shares since a
			-- split (or since the last rebuild) entered nothing
			local entered = T.claimed and not (T.occ and T.occ[B])
			if events and entered then
				log("enter_unheld", { train = T.id, block = B.id, holder = h and h.id or nil })
			end
			if not h then
				claim(T, B)
			else
				safe = false
				shared = shared or {}
				shared[B] = true
				sharedCount += 1
				if entered then
					-- moved onto another train's track (pushed, or backed past a signal):
					-- stopped with an error until it leaves it or is given it
					T.ranOnto = T.ranOnto or {}
					T.ranOnto[B] = true
				end
			end
		end
		-- shown at once; Control.tick works out the rest of the occupancy
		if occupiedBy[B] == nil then
			occupiedBy[B] = T
			dirty[B] = true
		end
	end
	for _, F in T.followers do
		local B = F.link and F.net == n and F.link.block
		if B and T.held[B] then
			local set = T.been[B]
			if not set then
				set = {}
				T.been[B] = set
			end
			set[F] = true
		end
	end
	local onto = T.ranOnto
	if onto then
		for B in onto do
			local h = holders[B]
			if not occ[B] or h == T or h == nil then
				onto[B] = nil
			end
		end
		if next(onto) == nil then
			T.ranOnto = nil
		end
	end
	if shared or T.shared then
		local same = sharedCount == (T.sharedCount or 0)
		for B in T.shared or {} do
			same = same and shared ~= nil and shared[B] == true
		end
		if not same then
			T.version += 1
		end
		T.shared, T.sharedCount = shared, sharedCount
	end
	T.claimed = true
	for B in T.occ or {} do
		if not occ[B] and T.held[B] then
			-- it may be neither ahead nor between the cars any more (letGoAhead)
			T.trim = true
		end
	end
	T.occ = occ
	ctx.safe = safe
end

-- 2a. Turning around. A train whose followers have all gone TURN_STUDS the other way (it was
-- pushed back), or one that stands still or has gone TURN_DRIVEN_STUDS, and whose Motor and
-- Rigid followers are all set to drive it the other way, turns around: it lets go of every
-- block it holds but doesn't stand in, with their locks, and of its route, and reserves
-- and searches again from where it is, as a train put back on the rails does. Of the
-- blocks it stands in, it lets go once the last car has backed out: only the cars in them, or
-- past them the new way, count as having been in them.

-- Whether follower F's own Speed drives it against the way its train ran: 1 for yes, 0 for
-- no, and nil when it doesn't say.
local function drivesBack(F): number?
	local drives = F.way and drivesAlong(F)
	if not drives then
		return nil
	end
	return if drives == F.way then 0 else 1
end

-- How train T turns around now: "moved" once every follower has gone back far enough,
-- "set" when it stands still, or has begun to go back, and every follower whose Speed says
-- which way it drives drives it back; else nil.
local function turnOf(T, ctx): string?
	if ctx.placed ~= #T.followers or T.backing then
		return nil
	end
	-- the least any follower has gone back, in studs
	local gone = math.huge
	for _, F in T.followers do
		gone = math.min(gone, (F.back or 0) / (10 * (F.scale or 1)))
	end
	if gone >= TURN_STUDS then
		return "moved"
	end
	if gone < TURN_DRIVEN_STUDS and not stopped(T, ctx.now) then
		return nil
	end
	local back = false
	for _, F in T.followers do
		local b = drivesBack(F)
		if b == 0 then
			return nil
		elseif b == 1 then
			back = true
		end
	end
	return if back then "set" else nil
end

-- Train T, now headed the other way, lets go of the track it reserved ahead and of its
-- route, and starts over from where it is. followers are the ones that ran with it, and occ
-- the blocks they are in.
local function startOver(T, followers, occ, why: string)
	local between = setBehind(T, followers)
	local drop = {}
	for B in T.held do
		if not occ[B] and not between[B] then
			table.insert(drop, B)
		end
	end
	for _, B in drop do
		release(T, B)
	end
	T.been = {}
	for B in occ do
		if T.held[B] then
			T.been[B] = beenThrough(followers, B)
		end
	end
	for B, past in between do
		if T.held[B] and not occ[B] then
			T.been[B] = table.clone(past)
		end
	end
	T.passages = {}
	-- it came through the junctions now ahead of it the other way, so they may not be locked:
	-- its next search sets and locks them (lockAhead)
	T.freed = T.freed or -1
	-- a train stopping first at its old Station takes its new one
	local first = T.stopFirst
	if first then
		T.stopFirst = nil
		Control.setStation(T, first.name)
	end
	-- a train at its Station stays there until it has left it (arriveOrLeave)
	if not T.parked then
		if Control.router then
			Control.router:forget(T.id, true)
		end
		T.routeStatus = if T.station then "pending" else nil
		T.stopComp, T.stopSide, T.stopRec, T.stopM = nil, nil, nil, nil
	end
	T.stopDecided, T.decidedFor, T.passing = nil, nil, nil
	T.chainWait, T.blocked = nil, nil
	T.version += 1
	log("turn", { train = T.id, why = why, dropped = #drop })
end

local function turnAround(T, ctx, why: string)
	for _, F in T.followers do
		F.way = -F.way
		F.dir, F.back, F.pass = F.way, 0, nil
	end
	startOver(T, T.followers, ctx.occ, why)
	if T.backs then
		settleBacks(T)
	end
end
Control.turnOf, Control.turnAround = turnOf, turnAround

-- 3. Finds the Station train T heads for on network n: its route's, kept while a search
-- runs, and kept while the train stands at it.
local function headFor(T, n)
	local router = Control.router
	if T.station and router and not T.parked then
		local r = router:current(T.id)
		if r and r.status == "found" and r.stop then
			T.stopComp = routeStop(r, n)
			T.stopSide = r.stop.side
			T.stopRec = r.stop
		elseif r and (r.status == "none" or r.status == "full") then
			T.stopComp, T.stopSide, T.stopRec = nil, nil, nil
		end
	elseif not T.station then
		T.stopComp, T.stopSide, T.stopRec = nil, nil, nil
	end
	local stopM = T.stopComp and n.mounts[T.stopComp] or nil
	if stopM ~= T.stopM then
		T.stopM = stopM
		T.stopDecided, T.passing = nil, nil
		T.version += 1
		-- a chain reserved before the Station was known may reach past it: let go of once
		-- decideStop knows whether the train can still stop there
		T.trim = T.trim or stopM ~= nil
	end
end

-- The train's front ---------------------------------------------------------------------

-- the most studs a train's front may be ahead of its lead follower, set or measured
local FRONT_MOST_STUDS = 200
-- seconds between two looks at a grid's live brick count, which tells its bounds changed
local FRONT_SECONDS = 1

-- grid -> { at, n, cx, cy, cz, ex, ey, ez }: its bounds in its own space, the live bricks
-- they were read at, and when the count was last read
local boundsOf = setmetatable({}, { __mode = "k" })

local function readBounds(g)
	local b = g.localBounds
	local c, e = b.center, b.extent
	return c.x, c.y, c.z, e.x, e.y, e.z
end

local function readCount(g): number
	return g.liveCount
end

-- Grid g's bounds, read again when its live brick count changed.
local function gridBounds(g, now: number)
	local e = boundsOf[g]
	if e and now - e.at < FRONT_SECONDS then
		return e
	end
	local okN, count = pcall(readCount, g)
	if e and okN and count == e.n then
		e.at = now
		return e
	end
	local ok, cx, cy, cz, ex, ey, ez = pcall(readBounds, g)
	e = { at = now, n = if okN then count else nil, ok = ok }
	if ok then
		e.cx, e.cy, e.cz, e.ex, e.ey, e.ez = cx, cy, cz, ex, ey, ez
	end
	boundsOf[g] = e
	return e
end

local function toLocalVector(g, x: number, y: number, z: number)
	return g:ToLocalVector(Vector3(x, y, z))
end

-- How far, in units, the bricks of follower F's car reach ahead of it the way it runs:
-- along the axis of its grid nearest that way, from the follower to the far face of the
-- grid's bounds. Taking the axis, not the exact way, keeps the front steady on curves and
-- leaves a car's width out of it. The axis is found again when F moves onto another rail or
-- turns around, so a train running the other way measures from its other end. 0 for a
-- follower with no grid.
local function carReach(F, now: number): number
	local g, L = F.grid, F.link
	if not (g and L and F.localPos) then
		return 0
	end
	local b = gridBounds(g, now)
	if not b.ok then
		return 0
	end
	if F.axisLink ~= L or F.axisDir ~= F.dir then
		local tx, ty, tz = Geometry.tangent(L, F.seg or 1)
		local d = F.dir or 1
		local ok, v = pcall(toLocalVector, g, tx * d, ty * d, tz * d)
		if not ok then
			return 0
		end
		local ax, ay, az = math.abs(v.x), math.abs(v.y), math.abs(v.z)
		if ax >= ay and ax >= az then
			F.axis, F.axisSign = 1, if v.x >= 0 then 1 else -1
		elseif ay >= az then
			F.axis, F.axisSign = 2, if v.y >= 0 then 1 else -1
		else
			F.axis, F.axisSign = 3, if v.z >= 0 then 1 else -1
		end
		F.axisLink, F.axisDir = L, F.dir
	end
	local p, k, sg = F.localPos, F.axis, F.axisSign
	local c, e, at
	if k == 1 then
		c, e, at = b.cx, b.ex, p.x
	elseif k == 2 then
		c, e, at = b.cy, b.ey, p.y
	else
		c, e, at = b.cz, b.ez, p.z
	end
	return math.clamp(sg * (c - at) + e, 0, FRONT_MOST_STUDS * 10)
end
Control.carReach = carReach

-- How far train T's front is ahead of follower F, in units: the Train Controller's Front
-- Offset when it sets one, else how far F's car reaches ahead of it.
local function frontAhead(T, F, now: number): number
	local set = T.setFront
	if set then
		return math.clamp(set, 0, FRONT_MOST_STUDS) * 10
	end
	return carReach(F, now)
end
Control.frontAhead = frontAhead
Control.FRONT_MOST_STUDS = FRONT_MOST_STUDS

-- 4. Walks from every follower of train T on network n: the distance D in units from the
-- train's front to its limit point (the distance from each follower less how far the front
-- is ahead of it, the least of them), the lead follower, and its walk.
local function measure(T, n, S)
	local D, lead, limit = HUGE, nil, nil
	local leadTo = HUGE
	local now = os.clock()
	for _, F in T.followers do
		if F.link and F.net == n then
			local w = walkFrom(T, F)
			local rest = if F.dir > 0 then F.link.len - F.s else F.s
			local d = rest + w.dist
			if w.kind == "stop" then
				-- a train draws up to its Station, closer than to a signal
				d += (S.marginStuds - STOP_SHORT_STUDS) * 10 * (F.scale or 1)
			end
			-- another train's cars ahead, in a block this train holds or is in
			local ahead, U, sameWay = trainAhead(T, F, w)
			if ahead then
				local to = ahead
				local gap = S.carStuds * 10 * (F.scale or 1)
				-- a train ahead running the same way can't stop quicker than at twice its
				-- own braking rate, so its stopping distance at that rate is room too: a
				-- train left behind it in its block (split off it, or after a rebuild)
				-- brakes no harder than it must
				if sameWay and U and U.managed and not U.error and (U.speed or 0) > 0 then
					ahead += stopRoomOf(U)
				end
				if ahead - gap < d then
					d = math.max(0, ahead - gap)
					-- with the train ahead, how far ahead its cars are, and where the walk
					-- enters each block, for yieldAhead
					w = {
						dist = d - rest,
						kind = "train",
						blocks = w.blocks,
						at = w.at,
						train = U,
						sameWay = sameWay,
						to = to,
						rest = rest,
					}
				end
			end
			-- followers of one car measure the same: the one nearest to the limit leads
			local to = d
			d -= frontAhead(T, F, now)
			if not lead or d < D - 0.01 or (d < D + 0.01 and to < leadTo) then
				D, lead, limit, leadTo = if lead then math.min(d, D + 0.01) else d, F, w, to
			end
		end
	end
	return D, lead, limit
end
Control.measure = measure

-- 5. Measures train T's braking rate while it slows toward a lower command.
local function learnBraking(T, ctx)
	local now, v = ctx.now, ctx.v
	local wdt = if T.wAt then now - T.wAt else 0
	local v0, c0 = nil, nil
	if wdt >= SPEED_WINDOW then
		v0, c0 = T.wV, T.wCmd
		T.wAt, T.wV, T.wCmd = now, v, T.cmd
	elseif not T.wAt then
		T.wAt, T.wV, T.wCmd = now, v, T.cmd
	end
	if v0 and c0 and v0 - c0 > 2 and v < v0 then
		local ks = (v0 - v) / (wdt * (v0 - c0))
		if ks > 0 and ks < 100 then
			T.kSamples = (T.kSamples or 0) + 1
			T.kMeasured = if T.kMeasured then T.kMeasured * 0.7 + ks * 0.3 else ks
			if T.kSamples >= 3 then
				T.k = T.kMeasured
			end
		end
	end
end

-- 6. Why the mod stops train T, or nil: a follower picks its own branch at every junction,
-- or isn't on a rail, or the train moved onto a block another train holds. Such a train
-- stops and reserves nothing.
local function trainError(T, ctx): string?
	local err = nil
	if ctx.override then
		err = OVERRIDE
	elseif ctx.detached > 0 then
		err = DETACHED
	elseif ctx.offRail > 0 then
		err = OFF_RAIL
	elseif T.ranOnto then
		err = RAN_ONTO
	end
	if err ~= T.error then
		T.error = err
		if err then
			log("train_error", { train = T.id, err = err })
		end
	end
	return err
end
Control.placeFollowers, Control.trainError = placeFollowers, trainError

-- 7a. Train T, held up by another train U that runs ahead of it the same way and stands
-- in a block T holds (split off it, put on the rails there, or left there by a rebuild),
-- lets U run first once T would have to brake for it: T hands U the blocks U stands in,
-- with their locks, and lets go of the blocks it reserved past U. T then stops, as a train
-- in a block another holds does, and takes each block back as U leaves it. Trains that
-- face each other in one block stay as they are: neither can pass the other.
local function yieldAhead(T, n, ctx)
	local limit = ctx.limit
	local U = limit and limit.kind == "train" and limit.sameWay and limit.train
	if not U or not U.managed or ctx.D > ctx.reach then
		return
	end
	local give = {}
	for B in T.held do
		if holders[B] == T and occupants[B] and occupants[B][U] then
			table.insert(give, B)
		end
	end
	if #give == 0 then
		return
	end
	for _, B in give do
		handOver(T, B, U)
	end
	-- the blocks ahead that the walk enters no nearer than U's cars, or doesn't reach
	local drop = {}
	for B in T.held do
		local been = T.been and T.been[B]
		local at = limit.at and limit.at[B]
		if
			not (T.occ and T.occ[B])
			and not (been and next(been))
			and (at == nil or limit.rest + at >= limit.to)
		then
			table.insert(drop, B)
		end
	end
	for _, B in drop do
		release(T, B)
	end
	log("yield", { train = T.id, to = U.id, blocks = #give, dropped = #drop })
	ctx.safe = false
	ctx.D, ctx.lead, ctx.limit = measure(T, n, ctx.S)
end
Control.yieldAhead = yieldAhead

-- the longest a train let past waits for that look, in seconds
local LOOK_SECONDS = 2

-- Whether train T, let past by the signal of another mod's kind that held it, waits a
-- moment more for its route: the way it chose before it waited may still be taken, so it
-- looks once for one that is free now, as a train at a Chain Signal does.
local function looksAgain(T, ctx): boolean
	local limit = ctx.limit
	local s = limit and limit.signal
	if limit and limit.kind == "red" and whyStops(s) == "hold" then
		T.heldBy, T.looked = s, nil
		return false
	elseif T.heldBy == nil then
		return false
	end
	local router = Control.router
	if router and T.station and limit and limit.kind == "block" and s == T.heldBy then
		if not T.looked then
			T.looked = ctx.now
			T.chainWait = ctx.now
			return true
		elseif router:pending(T.id) and ctx.now - T.looked < LOOK_SECONDS then
			return true
		end
	end
	T.heldBy, T.looked, T.chainWait = nil, nil, nil
	return false
end

Control.looksAgain = looksAgain

-- 7. Reserves ahead of train T: far enough to stop at its own braking rate.
local function reserveAhead(T, n, ctx)
	local tries = 0
	refuse(T, nil)
	local looks = looksAgain(T, ctx)
	while
		not looks
		and ctx.safe
		and not ctx.err
		and ctx.limit
		and ctx.limit.kind == "block"
		and ctx.D <= ctx.reach
		and mayReserve(ctx.limit.block)
		and tries < 16
	do
		tries += 1
		local limit = ctx.limit
		local steps, choices = planFrom(T, limit.M, limit.side)
		if not steps then
			if limit.signal and limit.signal.chain then
				T.chainWait = T.chainWait or ctx.now
			end
			break
		end
		T.chainWait = nil
		for _, st in steps do
			if not T.held[st.B] then
				hold(T, st.B, "reserve")
			end
		end
		lockPath(T, steps[1].M, steps[1].side, choices)
		ctx.D, ctx.lead, ctx.limit = measure(T, n, ctx.S)
	end
	if ctx.limit and ctx.limit.kind ~= "block" then
		T.chainWait = nil
	end
	T.blocked = ctx.limit ~= nil and ctx.limit.kind == "against"
end

-- The fastest speed from which braking at rate a stops short of the limit point.
local function allowedAt(ctx, a: number): number
	local limit = ctx.limit
	if not limit or limit.kind == "clear" then
		return HUGE
	end
	local tau = ctx.tau
	local room = math.max(0, (ctx.D - ctx.margin) / 10)
	return math.max(0, a * (-tau + math.sqrt(tau * tau + 2 * room / a)))
end

-- 7b. A train that gets a Station it can't stop for at its braking rate (a new Station,
-- or a new route, met too close at speed) doesn't brake harder: it drives on past it, and
-- once every follower is past, its route leads back to it (route() searches again from
-- there). A train that can stop for its Station keeps it. Decided once for each Station
-- mount, the first time the train's walk ends there. Returns true when the train drives
-- past, with ctx measured again.
local function decideStop(T, n, ctx): boolean
	local limit = ctx.limit
	local M = T.stopM
	if
		not (limit and limit.kind == "stop" and M)
		or not ctx.safe
		or ctx.err
		or (T.stopDecided == M and T.decidedFor == T.station)
	then
		return false
	end
	T.stopDecided, T.decidedFor = M, T.station
	local allowed = allowedAt(ctx, ctx.decel)
	if ctx.vr <= allowed + PASS_SLACK then
		return false
	end
	T.passing = { M = M, crossed = {}, left = ctx.D, went = 0, at = ctx.now }
	T.version += 1
	log("stop_pass", {
		train = T.id,
		station = T.station,
		mount = M.id,
		speed = ctx.vr,
		allowed = allowed,
		dist = ctx.D / 10,
	})
	ctx.D, ctx.lead, ctx.limit = measure(T, n, ctx.S)
	return true
end

-- Whether train T, driving past its Station, is past it: every follower has crossed the
-- Station's mount, or the train has gone well past it by its speed (a follower may cross
-- more than one mount between two looks). Clears T.passing then, and the decision, so the
-- train looks at the Station afresh when it comes round to it.
local function passedStop(T, ctx)
	local p = T.passing
	if not p then
		return
	end
	p.went += ctx.v * 10 * math.max(0, ctx.now - p.at)
	p.at = ctx.now
	local all = true
	for _, F in T.followers do
		if not p.crossed[F] then
			all = false
			break
		end
	end
	local scale = minScale(T)
	local beyond = p.left + (#T.followers + 2) * ctx.S.carStuds * 10 * scale * 2
	if all or p.went > beyond then
		T.passing, T.stopDecided, T.decidedFor = nil, nil, nil
		T.version += 1
		log("stop_passed", { train = T.id, station = T.station, mount = p.M.id })
	end
end
Control.decideStop, Control.passedStop = decideStop, passedStop

-- 8. Sets train T's speed on network n: the fastest that still stops before the limit point
-- at the braking rate, reached by ramping at the train's acceleration and braking rates.
local function setSpeed(T, n, ctx)
	local S, now, v, D = ctx.S, ctx.now, ctx.v, ctx.D
	local scale, decel, accel, margin = ctx.scale, ctx.decel, ctx.accel, ctx.margin
	local target = allowedAt(ctx, decel)
	local held = not ctx.safe or ctx.err or ctx.hold
	if held then
		target = 0
	end
	local room = (D - margin) / (10 * scale)
	local top = Speed.topOf(T, v, scale)
	ctx.top = top
	target = math.min(target, top)
	T.heldTop = target
	-- how far ahead walks look: well past the stopping distance at the highest top speed
	-- the train has had, so a train standing under an engine still looks far ahead
	T.topHigh = math.max(T.topHigh or 0, top)
	local high = T.topHigh
	local horizon = (high * high / (2 * decel) + high * ctx.tau) * 15
		+ margin
		+ S.reserveExtraStuds * 10 * scale
		+ 1000 * scale
	if not T.horizon or math.abs(horizon - T.horizon) > 0.1 * T.horizon then
		T.horizon = horizon
		T.version += 1
	end
	local dt = math.clamp(if T.rampAt then now - T.rampAt else 0, 0, 0.5)
	T.rampAt = now
	local ramp = T.ramp or v
	local was = ramp
	if target >= ramp then
		-- a little under the acceleration, so the measured speed, which wavers by a few
		-- percent, stays within it
		local rate = accel * S.rampShare
		ramp = math.min(target, Speed.rampUp(T, n, v, ramp, rate, decel, dt, S))
		-- whether it rose at the full rate, for rampUp's next look
		T.rampFree = dt > 0 and ramp >= was + rate * dt * 0.999
	else
		T.rampFree = false
		ramp = math.max(target, ramp - decel * dt)
	end
	-- never slower to stop than an emergency stop at twice the braking rate allows
	local emergency = allowedAt(ctx, 2 * decel)
	if T.rampFresh or T.ramp == nil then
		-- the first look at a train just split off or joined to another: the mod never
		-- commanded the speed it has, so it goes straight to the speed from which it stops
		-- at its braking rate, which is no ramp error. Starting from the emergency speed
		-- instead, it would have to keep braking harder than its rate.
		if ramp > target then
			log("ramp_settle", { train = T.id, ramp = ramp, to = target, dist = D })
			ramp = target
		end
		T.gap = nil
	elseif ramp > emergency then
		-- a train already as slow as that brakes no harder: only a moving one is clamped
		if v > emergency + STILL_SPEED then
			log("ramp_clamped", { train = T.id, ramp = ramp, to = emergency, dist = D })
		end
		ramp = emergency
	end
	T.rampFresh = nil
	T.ramp = ramp
	-- Under GAP_SPEED with the ramp falling or at its target, the followers get the
	-- ramp plus the gap the train falls short of the speed it's given by (its cars pull it
	-- back), so it keeps to its ramp and doesn't stand still short of where it stops while
	-- still given a little speed. The gap is learned as the train moves, away from mounts.
	-- Over the last STOP_END_STUDS it makes up less, down to none at the point the train
	-- stops at, which holds a train standing there against its cars without pushing it
	-- past. A ramp still on its way up to its target gets none: rampUp allows for the lag
	-- there.
	local given = ramp
	if
		not held
		and ramp < math.min(top - 1e-6, GAP_SPEED * scale)
		and (ramp < was - 1e-6 or ramp >= target - 1e-3)
	then
		local gap = T.gap or 0
		if
			target > 0
			and not T.parked
			and dt > 0
			and v > 3 * STILL_SPEED
			and not Speed.nearMount(T, n, v, S.rampMountSeconds)
		then
			local step = math.clamp(ramp - v, -GAP_MOST, GAP_MOST) * GAP_RATE * dt
			gap = math.clamp(gap + math.max(step, -GAP_FALL * scale * dt), 0, GAP_MOST * scale)
			T.gap = gap
		end
		given = math.min(top, ramp + gap * math.clamp(room / STOP_END_STUDS, 0, 1))
	end
	-- at its top speed with nothing ahead, the followers keep the player's speed
	local cap = if ramp >= top - 1e-6 and not T.setTopSpeed then HUGE else Util.tenths(given)
	local lastD = T.D
	T.cap, T.D, T.limit, T.lead = cap, D, ctx.limit, ctx.lead
	if events and (not T.sampleAt or now - T.sampleAt >= S.speedSampleSeconds) then
		T.sampleAt = now
		log("speed", {
			train = T.id,
			v = v,
			gv = ctx.vg,
			a = accel,
			d = decel,
			ramp = if ramp < HUGE then ramp else nil,
			cap = if target < HUGE then target else nil,
			dist = if D < HUGE then D / 10 else nil,
			kc = Speed.curvatureUnder(T, n),
			usualLag = T.lagUsual,
			gap = T.gap,
		})
	end
	local drivers = 0
	local cmd = HUGE
	T.rigid = false
	for _, F in T.followers do
		if F.kind ~= "free" then
			drivers += 1
			local given = Speed.limitFollower(F, cap)
			if given and F.kind ~= "servo" and given < cmd then
				cmd = given
			end
		end
		if F.kind == "rigid" then
			T.rigid = true
		end
	end
	-- under a limited train a powered mount's speed is limited too, and put back once the
	-- train has left it
	Speed.limitPowered(T, n, cap)
	if drivers == 0 and cap < HUGE and v > cap + 0.5 and v > 0 then
		Speed.scaleGrids(T, cap / v)
	end
	-- only a train still drawing nearer: one rolling back from the point (as down a slope,
	-- standing past it) needs no stop
	if
		ctx.safe
		and ctx.limit
		and ctx.limit.kind ~= "clear"
		and D < margin * 0.5
		and v > 1
		and (lastD == nil or D < lastD)
	then
		Speed.scaleGrids(T, 0)
		T.k = math.max((T.k or S.brakingRate) * 0.7, K_FLOOR)
		log("forced_stop", { train = T.id, dist = D, speed = v })
	end
	T.cmd = if cmd < HUGE then cmd else nil
	T.braking = target < top - 1e-6
end

-- Stopping first ----------------------------------------------------------------------------

-- A train slowing for its Station that gets a new one STOP_FIRST_STUDS or less before
-- where it stops keeps T.stopFirst = { name, M, side, at }: the new Station's name, and
-- the old Station's mount and side. It stops at the old Station, backing up to where it
-- stops there if it went past (T.backing), and then heads for the new one. It doesn't
-- arrive at the old one: that is no longer its Station.

-- seconds a train may take to stop at its old Station before it heads for its new one
-- anyway, as when something keeps it from getting there
local STOP_FIRST_SECONDS = 30

-- The follower of train T whose front is furthest past mount M (leaving it through side,
-- or either side for nil), that side, how far past the front is, and how far the front is
-- ahead of that follower; nil when no front is past M.
local function furthestPast(T, M, side: number?)
	local best, bestSide, far, ahead = nil, nil, 0, 0
	local now = os.clock()
	for s = FRONT, BACK do
		if side == nil or side == s then
			for _, F in T.followers do
				local d = pastMount(F, M, s)
				if d then
					local f = frontAhead(T, F, now)
					if d + f > far then
						best, bestSide, far, ahead = F, s, d + f, f
					end
				end
			end
		end
	end
	return best, bestSide, far, ahead
end

-- How train T, stopped past its old Station, backs up to where it stops there:
-- { M, side, F, ahead, since, dirs }, with F the follower whose front is furthest past the
-- Station's mount, ahead how far that front is ahead of F (measured now, heading on, as
-- backing turns the followers around), and dirs each follower's rail and direction now.
-- nil when it went more than BACK_MOST_STUDS past, or can't back up safely: the Station's
-- mount or a mount it backs over is a junction, it would back into a block it doesn't
-- hold, it stands on a powered rail mount, or a follower can't be driven backward.
local function backPlan(T, ctx)
	local first = T.stopFirst
	local M = first.M
	local F0, side, far, ahead = furthestPast(T, M, first.side)
	if not F0 then
		return nil
	end
	local scale = ctx.scale
	local need = far + STOP_SHORT_STUDS * 10 * scale
	if
		need > BACK_MOST_STUDS * 10 * scale
		or #M.sides[FRONT] ~= 1
		or #M.sides[BACK] ~= 1
		or next(T.powered or {}) ~= nil
	then
		return nil
	end
	-- room to spare behind each follower, past what it backs
	local want = need + 10 * scale
	local drivers = 0
	for _, F in T.followers do
		local L = F.link
		if not (L and F.dir) or F.kind == "servo" then
			return nil
		end
		if F.kind ~= "free" then
			drivers += 1
		end
		local behind = if F.dir > 0 then F.s else L.len - F.s
		if behind < want then
			-- the one rail behind it, in a block the train holds, with no junction between
			local Mb, s = L.a, L.as
			if F.dir < 0 then
				Mb, s = L.b, L.bs
			end
			local back = Mb.sides[3 - s]
			local R = back[1]
			if
				#back ~= 1
				or #Mb.sides[s] ~= 1
				or not (R.block == L.block or T.held[R.block])
				or behind + R.len < want
			then
				return nil
			end
		end
	end
	if drivers == 0 then
		return nil
	end
	return { M = M, side = side, F = F0, ahead = ahead, since = ctx.now }
end

-- Train T, stopped at its old Station, heads for its new one.
local function goOnAfterStop(T)
	local first = T.stopFirst
	if first then
		T.stopFirst = nil
		Control.setStation(T, first.name, true)
	end
end

-- Ends train T's backing up: each follower heads the way it did before, and the train
-- heads for its new Station.
local function endBacking(T, why: string)
	local b = T.backing
	T.backing = nil
	for _, F in T.followers do
		Speed.limitFollower(F, 0)
		-- backing up isn't turning around: the train runs on the way it did
		F.dir, F.back = F.way, 0
	end
	T.ramp = 0
	T.version += 1
	local d = pastMount(b.F, b.M, b.side)
	log("back_done", {
		train = T.id,
		station = T.station,
		why = why,
		past = if d then (d + b.ahead) / 10 + STOP_SHORT_STUDS * minScale(T) else nil,
	})
	goOnAfterStop(T)
end

-- 8a. Train T stopping first at its old Station: it stops there and heads for its new
-- Station (ctx.went), or stops where it is (ctx.hold) once it is past it, and backs up
-- when it can.
local function stopFirst(T, ctx)
	local first = T.stopFirst
	if not first or T.parked then
		return
	end
	if ctx.err or T.stopM ~= first.M or ctx.now - first.at > STOP_FIRST_SECONDS then
		ctx.went = true
		goOnAfterStop(T)
		return
	end
	local limit = ctx.limit
	if limit and limit.kind == "stop" and ctx.D <= ctx.margin + STOP_STUDS * 10 * ctx.scale then
		if stopped(T, ctx.now) then
			log(
				"stopped_first",
				{ train = T.id, station = T.station, dist = (ctx.D - ctx.margin) / 10 }
			)
			ctx.went = true
			goOnAfterStop(T)
		end
		return
	end
	if not furthestPast(T, first.M, first.side) then
		return
	end
	ctx.hold = true
	if stopped(T, ctx.now) then
		local b = backPlan(T, ctx)
		if b then
			T.backing = b
			log("back_up", { train = T.id, station = T.station })
		else
			log("back_skip", { train = T.id, station = T.station })
			ctx.went = true
			goOnAfterStop(T)
		end
	end
end

-- Train T backing up to where it stops at its old Station: slows to stop there, and once
-- it stands there, or can't back any further, heads for its new Station.
local function backUp(T, ctx)
	local b = T.backing
	local scale = ctx.scale
	local d = pastMount(b.F, b.M, b.side)
	if d == nil or ctx.err or not ctx.safe then
		endBacking(T, "lost")
		return
	end
	if ctx.now - b.since > BACK_SECONDS then
		endBacking(T, "slow")
		return
	end
	-- studs left to where it stops, its front STOP_SHORT_STUDS short of the mount
	local left = (d + (b.ahead or 0) + STOP_SHORT_STUDS * 10 * scale) / 10
	local speed = 0
	if left > BACK_NEAR_STUDS * scale then
		local a, tau = ctx.decel, ctx.tau
		speed = math.min(BACK_SPEED * scale, a * (-tau + math.sqrt(tau * tau + 2 * left / a)))
	elseif stopped(T, ctx.now) then
		endBacking(T, "done")
		return
	end
	speed = Util.tenths(speed)
	for _, F in T.followers do
		if F.kind ~= "free" and not Speed.backFollower(F, speed) then
			endBacking(T, "can't")
			return
		end
	end
	T.ramp, T.cap, T.heldTop = speed, speed, 0
end
Control.stopFirst, Control.backUp, Control.backPlan = stopFirst, backUp, backPlan

-- 9. Arriving at the Station: stopped within STOP_STUDS of where the train stops for it.
-- A train pushed off its Station leaves it.
local function arriveOrLeave(T, n, ctx)
	local limit, lead, D, now = ctx.limit, ctx.lead, ctx.D, ctx.now
	if
		not T.parked
		and not T.stopFirst
		and not ctx.went
		and limit
		and limit.kind == "stop"
		and D <= ctx.margin + STOP_STUDS * 10 * ctx.scale
		and stopped(T, now)
	then
		T.parked = {
			station = T.station,
			stop = T.stopRec,
			mount = T.stopComp,
			since = now,
		}
		log("arrive", { train = T.id, station = T.station, dist = D / 10, v = ctx.v })
		if Control.onStop then
			local ok, err = pcall(Control.onStop, T, "arrive", T.parked)
			if not ok then
				report(`a Station arrival failed: {err}`)
			end
		end
		letGoAhead(T, n)
	elseif T.parked and lead and lead.link and lead.net == n then
		-- pushed off its Station, past it or well back from it, for half a second: it no
		-- longer stands there
		local w = walkFrom(T, lead)
		local rest = if lead.dir > 0 then lead.link.len - lead.s else lead.s
		local back = rest + w.dist - frontAhead(T, lead, now)
		if w.kind ~= "stop" or back > 4 * STOP_STUDS * 10 * ctx.scale then
			T.offStop = T.offStop or now
			if now - T.offStop >= 0.5 then
				depart(T)
			end
		else
			T.offStop = nil
		end
	end
end
Control.arriveOrLeave = arriveOrLeave

-- 10. Routing: a train with a Station keeps a route, searched again while held at a Chain
-- Signal (as soon as it waits there, then every few seconds) and on a timer.
local function route(T, n, ctx)
	local router = Control.router
	if not (router and T.station) then
		lockAhead(T)
		return
	end
	local F = ctx.lead or T.followers[1]
	local p = T.parked
	-- standing at its Station, it keeps it and searches no more
	local standing = p ~= nil and p.station == T.station
	if standing or not (F and F.link and F.net == n) then
		lockAhead(T)
		return
	end
	-- a train that stands with no way to its Station may be set at the wrong branch of a
	-- junction in the track it holds: the search may take any of them
	local cur = router:current(T.id)
	local still = ctx.v < STILL_SPEED and (T.ramp or 0) < STILL_SPEED and not ctx.err
	if still and not (cur and cur.status == "found") then
		if T.freed ~= T.version then
			freeAhead(T)
			T.freed = T.version
		end
	end
	-- a Station closer than the train can brake for at its rate ranks last, so a train sent
	-- to a new Station at speed never has to brake harder than that rate
	local vr = ctx.vr
	local brake = if vr > 0 then (vr * vr / (2 * ctx.decel) + vr * ctx.tau) * 10 + ctx.margin else 0
	-- held at a Chain Signal, a train takes a way through the chain that is free now, and
	-- one another mod's signal has just let past, a way through the block after it
	local chain = nil
	local limit = ctx.limit
	local sig = limit and limit.kind == "block" and limit.signal
	if T.chainWait and sig and (sig.chain or sig == T.heldBy) then
		chain = {
			mount = limit.M,
			side = limit.side,
			free = function(B)
				return openTo(B, T)
			end,
		}
	end
	local status, r, reason = router:reroute(T.id, F, T.station, {
		held = T.chainWait ~= nil,
		heldAt = T.chainWait,
		chain = chain,
		now = ctx.now,
		brake = brake,
	})
	if events and status ~= T.routeStatus and status ~= "pending" then
		local st = r and r.stop
		log("route", {
			train = T.id,
			status = status,
			station = T.station,
			stop = st and st.id and tostring(st.id) or nil,
			reason = reason,
		})
	end
	T.routeStatus = status
	if T.freed and (status == "found" or not still) then
		lockAhead(T)
		startAhead(T, n)
	end
	-- told to leave: it goes once a Station of its next name has room and the track past
	-- the next signal is free
	if p and status == "found" and wayOut(T, n, F, ctx) then
		depart(T)
	end
end

-- The tick train T's next poll is due on, gap ticks or fewer after frame: on a gap over
-- one, in the train's own slot of each gap (its phase), so trains placed together don't
-- poll on the same ticks.
local function nextPoll(T, frame: number, gap: number): number
	if gap <= 1 then
		return frame + gap
	end
	local slot = math.floor((T.phase or 0) * gap)
	return frame + gap - ((frame + slot) % gap)
end
Control.nextPoll = nextPoll

-- 11. When to look at train T again.
local function schedule(T, ctx, frame: number)
	local S = ctx.S
	local near = ctx.D < 2 * ctx.reach + 300
	local busy = false
	for _, F in T.followers do
		if F.pass then
			busy = true
			break
		end
	end
	-- ramping trains are looked at every tick, so their speed steps smoothly
	if T.ramp and T.ramp < ctx.top - 1e-6 then
		busy = true
	end
	T.fast = near or busy
	local gap = if T.fast then S.pollFast elseif ctx.v > 0.3 then S.pollMoving else S.pollStill
	T.next = nextPoll(T, frame, gap)
	T.gapTicks = T.next - frame
end

local function poll(T, n, frame: number)
	local S = settings()
	local now = os.clock()
	local ctx = { S = S, now = now }
	-- ticks this look came late by
	local late = 0
	if T.at and T.gapTicks then
		late = math.clamp((now - T.at) / tickSeconds() - T.gapTicks, 0, 30)
		if late >= 2 then
			log("late_poll", { train = T.id, ticks = late })
		end
	end
	T.at = now
	placeFollowers(T, n, ctx)
	if ctx.placed == 0 or ctx.detached > 0 then
		-- lifted off the rails: a follower is detached, or none is on a rail. The train lets
		-- go of all it holds; still partly on the rails, it stays stopped, and off them
		-- altogether the mod leaves it alone.
		trainError(T, ctx)
		unmanage(T)
		if T.backs then
			settleBacks(T)
		end
		settleMerges(T, n, true)
		local stand = ctx.placed > 0
		for _, F in T.followers do
			if not F.link then
				liftFollower(F)
			end
			if stand then
				Speed.limitFollower(F, 0)
			else
				Speed.restoreFollower(F)
			end
		end
		T.speed = ctx.v
		T.next = nextPoll(T, frame, S.pollStill)
		T.gapTicks = T.next - frame
		return
	end
	if not T.managed then
		T.managed = true
		T.k = nil
		if T.lifted then
			-- back on the rails: no chain is reserved until the search from here ends
			T.lifted = nil
			T.routeStatus = if T.station then "pending" else nil
		end
		for _, F in T.followers do
			F.back = 0
		end
		log("managed", { train = T.id, followers = #T.followers })
	end
	T.speed = ctx.v
	occupy(T, n, ctx)
	if T.unset and T.unset ~= T.version then
		setBehind(T, T.followers)
	end
	holdMerges(T)
	local turn = turnOf(T, ctx)
	if turn then
		turnAround(T, ctx, turn)
	elseif ctx.realigned then
		T.backing = nil
		startOver(T, T.followers, ctx.occ, "aligned")
	end
	headFor(T, n)
	ctx.D, ctx.lead, ctx.limit = measure(T, n, S)
	learnBraking(T, ctx)
	ctx.err = trainError(T, ctx)
	local scale = minScale(T)
	ctx.scale = scale
	ctx.decel = brakingOf(T, scale)
	ctx.accel = (T.setAcceleration or rates.acceleration) * scale
	-- ticks until the next look acts: the poll interval, plus the ticks the last look came
	-- late by when the tick budget ran out
	local lag = (if T.fast then S.pollFast else S.pollMoving) + late
	ctx.margin = S.marginStuds * 10 * scale
	ctx.vr = math.max(ctx.v, T.ramp or 0)
	-- the followers trail the command by about 1/k seconds, and the mod looks again after lag
	ctx.reach, ctx.tau = reachFor(T, ctx.vr, lag, S)
	if T.backing then
		backUp(T, ctx)
		T.stopDistance = 0
		T.fast = true
		T.next = nextPoll(T, frame, S.pollFast)
		T.gapTicks = T.next - frame
		return
	end
	yieldAhead(T, n, ctx)
	passedStop(T, ctx)
	decideStop(T, n, ctx)
	if T.trim and ctx.placed == #T.followers and not goesBack(T) then
		T.trim = nil
		letGoAhead(T, n)
	end
	reserveAhead(T, n, ctx)
	-- the Station may come into the walk only once the blocks before it are reserved
	if decideStop(T, n, ctx) then
		reserveAhead(T, n, ctx)
	end
	if ctx.placed == #T.followers then
		letGo(T, n, ctx.occ, ctx.reach)
	end
	stopFirst(T, ctx)
	setSpeed(T, n, ctx)
	arriveOrLeave(T, n, ctx)
	route(T, n, ctx)
	T.stopDistance = stopDistance(T, ctx.lead, ctx.limit, ctx.D, S)
	if T.merges then
		settleMerges(T, n)
	end
	schedule(T, ctx, frame)
end
-- for the in-game tests
Control.poll = poll

-- Polls the trains that are due, most overdue first, until deadline. Returns true when a
-- train was left waiting.
local polled = 0

-- How many trains the last Control.pollDue looked at.
function Control.polledLast(): number
	return polled
end

local function dueFirst(a, b): boolean
	local x, y = a.next or -1, b.next or -1
	if x ~= y then
		return x < y
	end
	-- trains not looked at yet (after a rebuild): in phase order, so a deadline cuts the
	-- round at the same place each time
	if a.next == nil then
		local p, q = a.phase or 0, b.phase or 0
		if p ~= q then
			return p < q
		end
	end
	return a.id < b.id
end

local function stopFollowers(T)
	for _, F in T.followers do
		Speed.limitFollower(F, 0)
	end
end

function Control.pollDue(frame: number, deadline: number, share, ownerOf): boolean
	polled = 0
	local n = Network.current()
	if not n then
		return false
	end
	local due = {}
	for _, T in Trains.all() do
		if not T.next or T.next <= frame then
			table.insert(due, T)
		end
	end
	table.sort(due, dueFirst)
	-- no train reserves on a part until every train on it has been looked at on this
	-- network once
	table.clear(waitParts)
	waitAll = false
	for _, T in Trains.all() do
		if T.polledNet ~= n then
			local placedHere = false
			for _, F in T.followers or {} do
				if F.link and F.net == n then
					placedHere = true
					local part = F.link.block and F.link.block.part
					if part then
						waitParts[part] = true
					end
				end
			end
			if not placedHere then
				waitAll = true
			end
		end
	end
	for i, T in due do
		if i > 1 and os.clock() > deadline then
			return true
		end
		local t0 = os.clock()
		local ok, err = pcall(poll, T, n, frame)
		T.polledNet = n
		if not ok then
			-- stop the train and look again later; one error a train until it clears
			T.next = frame + settings().pollStill
			T.gapTicks = nil
			pcall(stopFollowers, T)
			if T.pollError ~= tostring(err) then
				T.pollError = tostring(err)
				log(
					"poll_error",
					{ train = T.id, name = T.name, err = string.sub(tostring(err), 1, 200) }
				)
				report(`poll failed for {Control.trainLabel(T)}: {err}`)
			end
		else
			T.pollError = nil
		end
		polled += 1
		local spent = os.clock() - t0
		Control.stats.polls += 1
		Control.stats.pollSeconds += spent
		if spent > Control.stats.pollMax then
			Control.stats.pollMax = spent
		end
		if share then
			share:spend(spent, ownerOf and T.followers[1] and ownerOf(T.followers[1].c) or nil)
		end
	end
	return false
end

-- What routing needs to know of train T in a block: "parked" (standing at its Station),
-- "stuck" (blocked against a signal), "waiting" (held at a signal; waited is the seconds),
-- "arriving" (slowing for its Station or a signal), or "moving".
function Control.routeState(T): (string, number?)
	if T.parked then
		return "parked", nil
	end
	if T.blocked then
		return "stuck", nil
	end
	local w = T.chainWait or T.stillSince
	local kind = T.limit and T.limit.kind
	if w and (kind == "block" or kind == "red") and (T.speed or 0) < 0.3 then
		return "waiting", os.clock() - w
	end
	if T.braking and T.limit and T.limit.kind ~= "clear" then
		return "arriving", nil
	end
	return "moving", nil
end

-- Sends train T to the Station named name (nil: none). A train standing at a Station
-- leaves when the name changes: at once for none, else once a Station of the new name has
-- room (Factorio's "Destination full"); until then it stays and counts toward its
-- Station's limit. A train slowing for its Station, STOP_FIRST_STUDS or less from where it
-- stops, stops there first (T.stopFirst), unless now is true.
function Control.setStation(T, name: string?, now: boolean?)
	if name == "" then
		name = nil
	end
	local first = T.stopFirst
	if first then
		-- stopping at its old Station first: the newest name waits for that
		first.name = name
		return
	end
	if T.station == name then
		return
	end
	if
		not now
		and not T.parked
		and T.station
		and T.stopM
		and T.braking
		and T.limit
		and T.limit.kind == "stop"
		and T.stopDistance
		and T.stopDistance >= 0
		and T.stopDistance <= STOP_FIRST_STUDS * minScale(T)
	then
		T.stopFirst = { name = name, M = T.stopM, side = T.stopSide, at = os.clock() }
		log("stop_first", { train = T.id, station = T.station, after = name or "" })
		return
	end
	local p = T.parked
	T.station = name
	T.stepError = nil
	-- no chain is reserved until the first search for the new Station ends
	T.routeStatus = if name then "pending" else nil
	T.version += 1
	if Control.router then
		Control.router:forget(T.id, true)
	end
	log("heading", { train = T.id, station = name or "" })
	if p and name ~= nil then
		if Control.router and p.stop then
			Control.router:park(T.id, p.stop)
		end
		return
	end
	T.stopComp, T.stopSide, T.stopRec = nil, nil, nil
	depart(T)
end

-- the train each signal is the limit point of, and what its color depended on last tick:
-- that train, its route, and its Station
local approach = setmetatable({}, { __mode = "k" })
local approachSeen = setmetatable({}, { __mode = "k" })

-- The train whose next limit point is signal s, or nil.
function Control.approachOf(s)
	return approach[s]
end

-- Occupancy, kept per train: train -> { stamp, followers, blocks = { [B] = true }, entries }
-- where entries are its { train, s, dir, rail, follower } entries in onRail. A train's
-- part is worked out again only when a poll placed its followers again, its followers
-- changed, or one of them is gone.
local occTrains = {}
local occNet = nil

local function setOccupant(B)
	local best = nil
	for U in occupants[B] or {} do
		if best == nil or U.id < best.id then
			best = U
		end
	end
	if occupiedBy[B] ~= best then
		occupiedBy[B] = best
		dirty[B] = true
	end
end

local function dropTrain(T, rec)
	for B in rec.blocks do
		local set = occupants[B]
		if set then
			set[T] = nil
			if next(set) == nil then
				occupants[B] = nil
			end
		end
	end
	for _, e in rec.entries do
		local list = onRail[e[4]]
		if list then
			local i = table.find(list, e)
			if i then
				list[i] = list[#list]
				list[#list] = nil
			end
			if #list == 0 then
				onRail[e[4]] = nil
			end
		end
	end
	table.clear(rec.blocks)
	table.clear(rec.entries)
end

local function addTrain(T, n, rec)
	rec.stamp, rec.followers = T.placeStamp, T.followers
	for _, F in T.followers do
		if F.link and F.net == n and F.c.alive then
			local B = F.link.block
			local set = occupants[B]
			if not set then
				set = {}
				occupants[B] = set
			end
			set[T] = true
			rec.blocks[B] = true
			local list = onRail[F.link]
			if not list then
				list = {}
				onRail[F.link] = list
			end
			local e = { T, F.s, F.dir or 0, F.link, F }
			table.insert(list, e)
			table.insert(rec.entries, e)
		end
	end
end

-- Whether train T's part of the occupancy is out of date.
local function stale(T, rec): boolean
	if rec.stamp ~= T.placeStamp or rec.followers ~= T.followers then
		return true
	end
	for _, e in rec.entries do
		if not e[5].c.alive then
			return true
		end
	end
	return false
end

-- Finds the blocks the followers of the trains in list stand in on network n, from
-- scratch. Every train's followers count, managed or not: a train just split off another
-- still stands where the other's followers were placed.
function Control.occupancy(list, n)
	local was = occupiedBy
	occupiedBy = {}
	table.clear(occupants)
	table.clear(onRail)
	table.clear(occTrains)
	occNet = n
	for _, T in list do
		local rec = { blocks = {}, entries = {} }
		occTrains[T] = rec
		addTrain(T, n, rec)
	end
	for B in occupants do
		setOccupant(B)
	end
	for B, T in was do
		if occupiedBy[B] ~= T then
			dirty[B] = true
		end
	end
end

-- Brings the occupancy up to date for the trains in list on network n: only the trains
-- whose followers moved or changed are worked out again.
local function updateOccupancy(list, n)
	if n ~= occNet then
		Control.occupancy(list, n)
		return
	end
	local changed = {}
	local seen = {}
	for _, T in list do
		seen[T] = true
		local rec = occTrains[T]
		if not rec then
			rec = { blocks = {}, entries = {} }
			occTrains[T] = rec
			addTrain(T, n, rec)
			for B in rec.blocks do
				changed[B] = true
			end
		elseif stale(T, rec) then
			local old = table.clone(rec.blocks)
			dropTrain(T, rec)
			addTrain(T, n, rec)
			for B in old do
				if not rec.blocks[B] then
					changed[B] = true
				end
			end
			for B in rec.blocks do
				if not old[B] then
					changed[B] = true
				end
			end
		end
	end
	for T, rec in occTrains do
		if not seen[T] then
			for B in rec.blocks do
				changed[B] = true
			end
			dropTrain(T, rec)
			occTrains[T] = nil
		end
	end
	for B in changed do
		dirty[B] = true
		setOccupant(B)
	end
	-- a block a poll marked occupied that its train isn't in at the tick's start
	for B, T in occupiedBy do
		if not (occupants[B] and occupants[B][T]) then
			setOccupant(B)
		end
	end
end

-- Called once a tick with the tick's length.
function Control.tick()
	local now = os.clock()
	Control.readRule()
	Util.markTick()
	table.clear(approach)
	local router = Control.router
	for _, T in Trains.all() do
		local sig = T.managed and T.limit and T.limit.signal
		if sig then
			approach[sig] = T
			-- a Chain Signal's color follows the approaching train's route and Station
			local r = router and router:current(T.id)
			local seen = approachSeen[sig]
			if not seen or seen.T ~= T or seen.r ~= r or seen.stopM ~= T.stopM then
				approachSeen[sig] = { T = T, r = r, stopM = T.stopM }
				touched[sig] = true
			end
		end
		if T.managed and (T.speed or 0) < 0.3 then
			T.stillSince = T.stillSince or now
		else
			T.stillSince = nil
		end
	end
	for sig in approachSeen do
		if not approach[sig] then
			approachSeen[sig] = nil
			touched[sig] = true
		end
	end
	updateOccupancy(Trains.all(), Network.current())
end

-- Rebuilds -------------------------------------------------------------------------------

-- The rail of network n that joins the same mount components and sides as rail L of an
-- older network, or nil.
local function sameRail(n, L)
	if not L then
		return nil
	end
	local M = n.mounts[L.a.c]
	if not M then
		return nil
	end
	local bc, bs, as = L.b.c, L.bs, L.as
	for _, R in M.sides[as] do
		if R.a == M and R.as == as then
			if R.b.c == bc and R.bs == bs then
				return R
			end
		elseif R.b == M and R.bs == as and R.a.c == bc and R.as == bs then
			return R
		end
	end
	return nil
end

-- A new network replaced the old one. Holds and locks carry over: each held block maps to
-- the new blocks its rails are in, found by their mounts' components and sides, and each
-- lock to its rail's new index. A new block goes first to a train standing in it, the one
-- in front when several do, then to one that only reserved it, the lowest train id among
-- several. A train left in a block another holds stops, and its locks there stay, held by
-- the block's holder, so a junction it is on can't turn. Until every train on a part of the
-- new network has been looked at once there, no train reserves on that part. trains is the
-- list of trains (tests pass their own; by default every train).
function Control.replaced(n, trains)
	local oldLocks = table.clone(lockList)
	table.clear(wants)
	table.clear(holders)
	table.clear(locks)
	table.clear(lockList)
	table.clear(blockLocks)
	local list = {}
	for _, T in trains or Trains.all() do
		table.insert(list, T)
	end
	table.sort(list, function(a, b)
		return a.id < b.id
	end)
	-- where each train stands on the new network, and the new blocks its holds map to, each
	-- with the followers that have been in every old block mapping to it
	local standing, mapped = {}, {}
	for _, T in list do
		local here = {}
		for _, F in T.followers or {} do
			local p = F.pass
			if p then
				local M = n.mounts[p.M.c]
				local L = sameRail(n, p.L)
				if M and L then
					p.M, p.L, p.expect = M, L, sameRail(n, p.expect)
				else
					F.pass = nil
				end
			end
			-- the same rail on the new network, so placement keeps to the branch it is on
			local old = F.link
			local R = sameRail(n, old)
			F.link, F.net = R, if R then n else nil
			if not R then
				F.s, F.seg, F.dir, F.way = nil, nil, nil, nil
			elseif (R.a.c ~= old.a.c or R.as ~= old.as) and F.s then
				-- it runs from its other end now
				F.s = R.len - F.s
				F.seg = F.seg and math.max(1, #R.px - F.seg)
				F.dir, F.way = F.dir and -F.dir, F.way and -F.way
			end
			if F.link then
				here[F.link.block] = true
			end
		end
		T.placeStamp = (T.placeStamp or 0) + 1
		standing[T] = here
		local been = {}
		for B in T.held do
			local set = T.been and T.been[B] or {}
			local seen = {}
			for _, L in B.links or {} do
				local K = sameRail(n, L)
				if K and not seen[K.block] then
					seen[K.block] = true
					local had = been[K.block]
					if not had then
						been[K.block] = table.clone(set)
					else
						for F in had do
							if not set[F] then
								had[F] = nil
							end
						end
					end
				end
			end
		end
		mapped[T] = been
		T.held = {}
		T.been = {}
	end
	local function give(T, B)
		holders[B] = T
		T.held[B] = true
		T.been[B] = mapped[T][B]
		dirty[B] = true
	end
	local standers = {}
	for _, T in list do
		for B in mapped[T] do
			if standing[T][B] then
				standers[B] = standers[B] or {}
				table.insert(standers[B], T)
			end
		end
	end
	for B, those in standers do
		give(frontOf(those), B)
	end
	for _, T in list do
		for B in mapped[T] do
			if holders[B] == nil then
				give(T, B)
			end
		end
	end
	for _, T in list do
		-- passages through a junction go on with the same rails on the new network
		local passages = {}
		for _, q in T.passages or {} do
			local M = q.Mc and n.mounts[q.Mc]
			local L = sameRail(n, q.L)
			if M and L then
				q.L = L
				passages[nodeOf(M, q.side)] = q
			end
		end
		T.passages = passages
		T.walks = {}
		T.version += 1
		T.claimed = false
		T.backs = nil
		T.trim = true
		T.next = nil
		T.polledNet = nil
	end
	-- a lock stays when its train holds the rail's new block, or stands in it: then the
	-- block's holder keeps it
	for _, e in oldLocks do
		local M = n.mounts[e.M.c]
		local K = M and sameRail(n, e.rail)
		local owner = nil
		if K then
			local h = holders[K.block]
			if h == e.train or (h and standing[e.train] and standing[e.train][K.block]) then
				owner = h
			end
		end
		if
			K
			and not owner
			and holders[K.block] == nil
			and standing[e.train]
			and standing[e.train][K.block]
		then
			-- no train's holds map to the block the train stands in: it takes it
			give(e.train, K.block)
			owner = e.train
		end
		if owner and not lockOf(M, e.side) then
			for i, R in M.sides[e.side] do
				if R == K then
					writeBranch(M, e.side, i - 1)
					lock(owner, M, e.side, K.block)
				end
			end
			local from = e.back and sameRail(n, e.M.sides[e.side][e.back + 1])
			if from and owner == e.train then
				holdBack(owner, M, e.side, from)
			end
		end
	end
	-- A rail added beside one a train's cars are on makes a junction between them. The next look
	-- places a car near it by the branch it is set to, so it is set now, and once more then
	-- (T.unset), for cars whose rail is new.
	for _, T in list do
		setBehind(T, T.followers or {})
		T.unset = -1
	end
	log("network", { version = n.version, mounts = #n.mountList, blocks = #n.blocks })
	if events then
		for _, M in n.colorConflicts or {} do
			-- for information only: such a mount shows one block's color on both
			log("color_conflict", { mount = M.id, level = "debug" })
		end
	end
end

-- A train left (its grids are gone): it leaves its Station, and frees what it held.
function Control.gone(T)
	depart(T)
	releaseAll(T)
	if T.backs then
		settleBacks(T)
	end
	settleMerges(T, Network.current(), true)
	pcall(Speed.releasePowered, T)
	log("gone", { train = T.id })
end

-- The blocks train T holds that are behind its followers (by default all of them): every
-- one has been in them, and none stands in them.
local function behindOf(T, followers)
	local out = {}
	for B, set in T.been or {} do
		local all = T.held[B] == true
		for _, F in followers or T.followers or {} do
			if not set[F] or (F.link and F.link.block == B) then
				all = false
			end
		end
		if all then
			out[B] = true
		end
	end
	return out
end

-- Heads the followers of train into, which from was just coupled into, one way (alignWays).
-- A train that was headed the other way starts over before what it held is handed on, so
-- nobody keeps the track it reserved ahead. When several trains are coupled at once, into
-- has all their followers at the first call: F.turned keeps, for the later ones, which
-- followers were turned. Returns whether any were at this call.
local function alignMerged(from, into): boolean
	local n = nil
	for _, F in into.followers or {} do
		n = n or (F.link and F.net)
	end
	for F in n and alignWays(into, n, false) or {} do
		F.turned = true
	end
	local function restart(T, followers)
		local turned, occ = false, {}
		for _, F in followers do
			turned = turned or F.turned == true
			F.turned = nil
			if F.link then
				occ[F.link.block] = true
			end
		end
		if turned then
			T.backing = nil
			startOver(T, followers, occ, "merged")
		end
		return turned
	end
	-- the followers into had at its last look, which reserved its track
	local still, own = {}, {}
	for _, F in into.followers or {} do
		still[F] = true
	end
	for _, F in into.aligned or {} do
		if still[F] then
			table.insert(own, F)
		end
	end
	local a = restart(into, own)
	local b = restart(from, from.followers or {})
	return a or b
end

-- Train from was coupled into train into: it leaves its Station, and what it held, and its
-- locks, go to into. The blocks behind the part at the back stay behind the whole train,
-- so the followers of the part ahead count as having been in them; with no way to tell
-- which part is at the back, the joined train lets go of a block only once every follower
-- has been in it.
function Control.merged(from, into)
	depart(from)
	-- into's followers already include from's: its own are the others
	local joined = {}
	for _, F in from.followers or {} do
		joined[F] = true
	end
	local own = {}
	for _, F in into.followers or {} do
		if not joined[F] then
			table.insert(own, F)
		end
	end
	local turned = alignMerged(from, into)
	local fromAhead = aheadOf(from, into, own)
	local rearBehind = {}
	if fromAhead == true then
		rearBehind = behindOf(into, own)
	elseif fromAhead == false then
		rearBehind = behindOf(from)
	end
	into.been = into.been or {}
	for B, set in from.been or {} do
		local mine = into.been[B]
		if mine then
			for F in set do
				mine[F] = true
			end
		else
			into.been[B] = table.clone(set)
		end
	end
	for B in from.held do
		if holders[B] == from or holders[B] == nil then
			holders[B] = into
			into.held[B] = true
			dirty[B] = true
		end
	end
	from.held = {}
	from.been = {}
	-- the cars ahead are past the blocks the part at the back stands in, or has been in
	for B, set in into.been do
		if into.held[B] and next(set) then
			for F in beenThrough(into.followers or {}, B) do
				set[F] = true
			end
		end
	end
	for B in rearBehind do
		local set = into.been[B]
		if set and into.held[B] then
			for _, F in into.followers or {} do
				set[F] = true
			end
		end
	end
	for _, e in lockList do
		if e.train == from then
			e.train = into
		end
	end
	if turned then
		setBehind(into, into.followers)
	end
	into.freed = into.freed or from.freed
	for _, e in from.backs or {} do
		into.backs = into.backs or {}
		table.insert(into.backs, e)
	end
	from.backs = nil
	for _, m in from.merges or {} do
		into.merges = into.merges or {}
		table.insert(into.merges, m)
	end
	into.version += 1
	-- the cars that joined stand where they stood: the next look claims the free blocks
	-- they are in, as for a train that just appeared
	into.claimed = false
	into.rampFresh = true
	log("merged", { train = from.id, into = into.id })
end

-- Train T split off train U. The half ahead keeps every block and lock, so it runs on; the
-- half behind stands in blocks the other holds, so it is stopped at once, and waits: as
-- the half ahead lets go of each block, the half behind takes it with its locks. With no
-- way to tell which half is ahead, U keeps everything, and hands it on if it turns out to
-- be behind (yieldAhead).
function Control.split(T, U)
	local ahead = aheadOf(T, U) == true
	if ahead then
		for B in U.held do
			if holders[B] == U then
				holders[B] = T
				T.held[B] = true
				dirty[B] = true
			end
		end
		U.held = {}
		for _, e in lockList do
			if e.train == U then
				e.train = T
			end
		end
		T.been, U.been = U.been, {}
		T.freed, U.freed = U.freed, nil
		T.backs, U.backs = U.backs, nil
		T.merges, U.merges = U.merges, nil
		T.version += 1
		U.version += 1
		U.rampFresh = true
	end
	log("split", { train = T.id, from = U.id, ahead = ahead })
end

-- Junctions from the Lua API -----------------------------------------------------------------

-- Sets a junction's branch, clamped to its branches, unless c isn't a rail mount, a train
-- has it locked, or the signal on that side has Branch Override set. n is the network
-- (default the current one); a mount it doesn't have yet is clamped to the rails its wires
-- show. Returns true, or false and why.
function Control.setBranch(c, side: number, index: number, n): (boolean, string?)
	n = n or Network.current()
	local M = n and n.mounts[c]
	if not M and not Network.isMount(c) then
		return false, NOT_A_MOUNT
	end
	local e = Control.lockOf(c, side)
	if e then
		return false, `The junction is reserved by {Control.trainLabel(e.train)}.`
	end
	local sig = M and M.sig and M.sig[side]
	if sig and sig.branch ~= nil then
		return false, STEP_OVERRIDE
	end
	if M then
		writeBranch(M, side, Network.clampBranch(M, side, index))
	else
		write(c, BRANCH_FIELD[side], Network.clampIndex(index, Network.railCount(c, side)))
		epoch += 1
	end
	return true, nil
end

-- Logs a request to change a junction's branch (a signal's Branch input or the Lua API):
-- from and to are the indexes, ok whether it took effect.
function Control.logStep(mountComponent, side: number, from: number, to: number, ok: boolean)
	if not events then
		return
	end
	local n = Network.current()
	local M = n and n.mounts[mountComponent]
	local e = Control.lockOf(mountComponent, side)
	log("branch_step", {
		mount = M and M.id or nil,
		side = side,
		dir = if to > from then 1 elseif to < from then -1 else 0,
		from = from,
		to = to,
		ok = ok,
		heldBy = e and e.train.id or nil,
	})
end

-- Branch Up and Branch Down ----------------------------------------------------------------

-- How far ahead of its lead train T reserves (see reachFor), as a look at the train counts.
local function reachOf(T): number
	local S = settings()
	local v = math.max(T.speed or 0, T.ramp or 0)
	return (reachFor(T, v, if T.fast then S.pollFast else S.pollMoving, S))
end

-- The first junction ahead of train T's lead that none of its followers has reached: its
-- mount, side, and distance from the lead in units; or nil and why not.
local function junctionAhead(T, n)
	local lead = T.lead
	if not (lead and lead.link and lead.net == n) then
		lead = nil
		for _, F in T.followers do
			if F.link and F.net == n then
				lead = F
				break
			end
		end
	end
	if not lead then
		return nil, nil, nil, nil, STEP_NO_RAIL
	end
	local on = {}
	for _, F in T.followers do
		if F.link and F.net == n then
			on[F.link] = true
		end
	end
	local L, d = lead.link, lead.dir
	local dist = if d > 0 then L.len - lead.s else lead.s
	local seen = {}
	for _ = 1, WALK_STEPS do
		local M, as = arrival(L, d)
		local side = 3 - as
		local key = nodeOf(M, side)
		if seen[key] or dist > WALK_UNITS then
			break
		end
		seen[key] = true
		local list = M.sides[side]
		if #list > 1 then
			local reached = false
			for _, R in list do
				if on[R] then
					reached = true
				end
			end
			if not reached then
				return M, side, dist, lead, nil
			end
		end
		local N, nd = nextRail(M, side)
		if not N then
			break
		end
		dist += N.len
		L, d = N, nd
	end
	return nil, nil, nil, lead, STEP_NONE
end

-- Switches junction (M, side), in a block train T holds, to branch `to` when the train can
-- still take it: it has room to stop before the end of the track it holds past the new
-- branch, or reserves the track past it now. Moves T's lock there to the new branch, and
-- lets go of the blocks it held only for the old one. Returns true, or false and why.
local function switchHeld(T, n, lead, M, side: number, to: number)
	local from = branchIndex(M, side)
	writeBranch(M, side, to)
	local w = walk(T, lead.link, lead.dir)
	local rest = if lead.dir > 0 then lead.link.len - lead.s else lead.s
	local ok = w.kind == "clear" or w.kind == "stop" or rest + w.dist > reachOf(T)
	local steps, choices = nil, nil
	if not ok and w.kind == "block" and mayReserve(w.block) then
		steps, choices = planFrom(T, w.M, w.side)
		ok = steps ~= nil
	end
	if not ok then
		writeBranch(M, side, from)
		return false, STEP_NOT_CLEAR
	end
	local e = lockOf(M, side)
	if e and e.train == T then
		e.index = to
		e.rail = M.sides[side][to + 1]
		dirty[e.block] = true
	end
	if steps then
		for _, st in steps do
			if not T.held[st.B] then
				hold(T, st.B, "reserve")
			end
		end
	end
	-- also the junctions of the new branch in the blocks it held already
	lockPath(T, M, side, choices)
	-- the blocks reserved ahead for the old branch
	letGoAhead(T, n)
	T.version += 1
	return true, nil
end

-- Steps the first junction ahead of train T that none of its followers has reached one
-- branch up (dir 1) or down (dir -1), clamped to its branches, for Branch Up and Branch
-- Down on a Train Controller. It fails on a junction another train has locked or whose
-- signal has Branch Override set, for a train with a Station (its route sets the
-- junctions), and when the train is too close to the junction to switch it safely. n is
-- the network (default the current one). Returns true, or false and why.
function Control.stepBranch(T, dir: number, n): (boolean, string?)
	n = n or Network.current()
	if T.station then
		return false, STEP_ROUTED
	end
	if not n then
		return false, STEP_NO_RAIL
	end
	local M, side, dist, lead, why = junctionAhead(T, n)
	if not M then
		return false, why
	end
	local from = branchIndex(M, side)
	local to = Network.clampBranch(M, side, from + (if dir > 0 then 1 else -1))
	local e = lockOf(M, side)
	local sig = M.sig and M.sig[side]
	local function done(ok: boolean, err: string?)
		log("branch_step", {
			train = T.id,
			mount = M.id,
			side = side,
			dir = if dir > 0 then 1 else -1,
			from = from,
			to = if ok then to else from,
			ok = ok,
			heldBy = e and e.train.id or nil,
			err = err,
		})
		return ok, err
	end
	if e and e.train ~= T then
		return done(false, `The next junction is reserved by {Control.trainLabel(e.train)}.`)
	end
	if sig and sig.branch ~= nil then
		return done(false, STEP_OVERRIDE)
	end
	-- a follower within a poll of travel of the mount may cross it before the mod looks
	local S = settings()
	local v = math.max(T.speed or 0, T.ramp or 0)
	local close = STEP_CLOSE_UNITS * (lead.scale or 1) + v * 10 * (S.pollMoving + 2) * tickSeconds()
	if dist < close then
		return done(false, STEP_CLOSE)
	end
	if to == from then
		return done(true, nil)
	end
	if e or T.held[M.sides[side][1].block] then
		local ok, err = switchHeld(T, n, lead, M, side, to)
		return done(ok, err)
	end
	writeBranch(M, side, to)
	return done(true, nil)
end

function Control.lockCount(): number
	return #lockList
end

-- The holds, locks, and waits as they are, and putting them back (for the in-game tests,
-- which start from none).
function Control.snapshot()
	local row = {}
	for c, r in locks do
		row[c] = table.clone(r)
	end
	return {
		holders = table.clone(holders),
		locks = row,
		list = table.clone(lockList),
		wants = table.clone(wants),
	}
end

function Control.restore(snap)
	table.clear(holders)
	table.clear(locks)
	table.clear(lockList)
	table.clear(wants)
	for B, w in snap.wants do
		wants[B] = w
	end
	for B, T in snap.holders do
		holders[B] = T
	end
	for c, r in snap.locks do
		locks[c] = r
	end
	table.move(snap.list, 1, #snap.list, 1, lockList)
	indexLocks()
end

-- for the in-game tests
Control.rampUp = Speed.rampUp
Control.curvatureAt = Speed.curvatureAt

return Control
