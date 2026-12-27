--!nonstrict
-- Route search: the cheapest path from a train to any open Station of a name, over the
-- rail network that network.luau builds. The router calls each Station a stop (a record
-- with a name, a mount, and its limits); the stops of one name form a group.
--
-- The search runs over the sides of mounts. Node (M, side) is a train at mount M about to
-- leave through side; a rail from that side arrives at its other mount through one side
-- and the train leaves that mount through the other, so its direction can flip across a
-- rail (Back to Back and Front to Front links). Several rails on one side are a junction,
-- ordered left to right as network.luau sorts them: the route takes branch i - 1 through
-- the i-th rail, and a junction whose branch is fixed (locked by the train itself) offers
-- only its clamped index. A lock lasts only while the train holds the blocks ahead of it,
-- so the search keeps to the locks only until its path first leaves those blocks: a path
-- that comes back round to a locked junction may take another branch there (each node has
-- a second copy for that first stretch, numbered past the graph's own nodes).
--
-- Signals make track one-way: a train may leave a mount through a side with a signal,
-- or through either side of a mount with no signal, but never through the side opposite
-- a mount's only signal, so the search has no edge there.
--
-- A path costs what it does in Factorio (https://wiki.factorio.com/Railway/Train_path_finding):
-- its rail length plus penalties, in units (10 units are a stud), counted in car lengths
-- (the carStuds setting, smaller on micro rails): an occupied block 2 x its length divided
-- by how many blocks it is from the start, a train arriving, waiting at a signal (growing
-- with the seconds it waited), parked at a Station, or stuck in a block, a signal with
-- Force Red on, each Station the train passes without stopping, and each other train on its
-- way to or standing at the Station the path ends at. Factorio counts its penalties in
-- tiles, and a car length stands for a wagon's 7 tiles, so its 2000 for a train stop on the
-- path is the 285 car lengths in settings.luau.
--
-- Stations with one name share it, with train limits and priorities as Factorio's
-- (https://wiki.factorio.com/Train_stop): a Station counts every train whose route ends
-- there, driving to it or parked at it, and a Station at its limit or closed is no
-- destination for other trains. Of the open Stations the highest priority wins, then the
-- cheapest path (the trains already heading for a Station count against it, so trains
-- spread over Stations with no limit), then the lowest id; a Station closer along the path
-- than the train needs to stop (the brake option) ranks below every Station it can brake
-- for. A train with no open Station gets "full", and searches again as soon as a
-- reservation is let go.
--
-- The search is A* (https://en.wikipedia.org/wiki/A*_search_algorithm): a node's key is
-- its cost so far plus the straight distance, seen from above, from its mount to the
-- nearest open Station's. A rail is never shorter than that distance (the graph scales it
-- down for one that is) and no penalty is below 0, so the key never overestimates, and the
-- search finds the cost Dijkstra's would while it takes fewer nodes off its queue.
--
-- The route hook (Routing.setHook) comes first: a junction's branch is the hook's answer
-- when it gives one, else the train's route.
--
-- Searches are tasks: router:step(deadline) runs them a slice at a time within the time
-- the caller has left of its share, so one can span ticks, and route() tells "pending"
-- from "none" (no path) and "full" (every Station closed or at its limit). The graph (each
-- side's rails and their lengths, each block's length) and every train's route are cached
-- for the network and its version, and dropped only when either changes; reservations
-- stay. A fresh search (router:reroute: while held at a Chain Signal, and on a timer)
-- replaces a train's route only when it is at least 10% cheaper than what is left of the
-- current one, or the current one can no longer be driven. A train held at a Chain Signal
-- takes the best way whose blocks through the chain are free now, whatever it costs, when
-- the way of its current route isn't; with no free way, it keeps its route and waits.

local Helpers = require("@lib_helpers/server/api")
local Network = require("./network")

local Routing = {}
Routing.__index = Routing

local HUGE = math.huge

-- The route penalties in car lengths, from the settings (see settings.luau's routing), the
-- units in a car length, and the other knobs. Routing.new's options.penalties replace any
-- of them.
local S = require("./settings")
Routing.DEFAULTS = table.clone(S.routing)
Routing.DEFAULTS.carUnits = S.carStuds * 10
Routing.DEFAULTS.rerouteWaitSeconds = S.rerouteWaitSeconds
Routing.DEFAULTS.rerouteSeconds = S.rerouteSeconds
-- nodes a search takes off its queue between two looks at the clock
Routing.DEFAULTS.checkEvery = 16
-- whether searches add the straight distance to the nearest Station to a node's key (A*);
-- off, they are Dijkstra's
Routing.DEFAULTS.estimate = true

local report = Helpers.logger("routing")

local FRONT, BACK = 1, 2
Routing.FRONT, Routing.BACK = FRONT, BACK

local function nodeOf(M, side: number): number
	return (M.id - 1) * 2 + side
end
Routing.nodeOf = nodeOf

-- The side of mount M that node u stands for.
local function sideOfNode(M, u: number): number
	return u - (M.id - 1) * 2
end

-- The length of rail L: the network's sampled length, or the straight distance between
-- its mounts when it has none.
function Routing.linkLength(L): number
	if type(L.len) == "number" then
		return L.len
	end
	local a, b = L.a, L.b
	local dx, dy, dz = b.x - a.x, b.y - a.y, (b.z or 0) - (a.z or 0)
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Whether a train may leave mount M through side: not when the mount's only signal is on
-- its other side.
function Routing.mayLeave(M, side: number): boolean
	local sig = M.sig
	if not sig then
		return true
	end
	return sig[side] ~= nil or sig[3 - side] == nil
end

-- Heap ------------------------------------------------------------------------------------

local function heap()
	return { k = {}, v = {}, n = 0 }
end

local function push(h, k: number, v: number)
	local hk, hv = h.k, h.v
	local i = h.n + 1
	h.n = i
	while i > 1 do
		local p = i // 2
		if hk[p] <= k then
			break
		end
		hk[i], hv[i] = hk[p], hv[p]
		i = p
	end
	hk[i], hv[i] = k, v
end

local function pop(h): (number, number)
	local hk, hv = h.k, h.v
	local n = h.n
	local k, v = hk[1], hv[1]
	local lk, lv = hk[n], hv[n]
	hk[n], hv[n] = nil, nil
	n -= 1
	h.n = n
	if n > 0 then
		local i = 1
		while true do
			local c = i * 2
			if c > n then
				break
			end
			if c < n and hk[c + 1] < hk[c] then
				c += 1
			end
			if hk[c] >= lk then
				break
			end
			hk[i], hv[i] = hk[c], hv[c]
			i = c
		end
		hk[i], hv[i] = lk, lv
	end
	return k, v
end

-- The router ----------------------------------------------------------------------------

-- A router for network (a network table, or a function that returns the current one).
-- options:
--   penalties: values that replace Routing.DEFAULTS;
--   blockTrains(B): the trains in block B, as a list of { id, state, waited, onlyStop }
--     with state "moving", "arriving", "waiting", "parked", or "stuck" (waited: seconds at
--     the signal; onlyStop: a parked train whose group has no other open stop);
--   forceRed(signal): whether a signal has Force Red on (default: signal.forceRed);
--   branchFixed(M, side, train): the index a junction is fixed at for this train (locked by
--     the train itself), or nil when the route may choose;
--   holds(B, train): whether the train holds block B; a path keeps to branchFixed only
--     through blocks the train holds from its start (without holds, everywhere);
--   onSwitch(key, old, new, oldCost, reason): called when a fresh search replaces a train's
--     route; reason is reroute's ("chain_wait" or "timer"), or nil;
--   onSearch(last): called when a search that step ran ends, with stats.last (cold: it
--     built the graph first).
function Routing.new(network, options)
	local opts = options or {}
	local P = table.clone(Routing.DEFAULTS)
	for k, v in opts.penalties or {} do
		P[k] = v
	end
	local self = setmetatable({
		source = network,
		net = nil,
		version = nil,
		P = P,
		blockTrains = opts.blockTrains,
		forceRed = opts.forceRed or function(s)
			return s.forceRed == true
		end,
		branchFixed = opts.branchFixed,
		holds = opts.holds,
		onSwitch = opts.onSwitch,
		onSearch = opts.onSearch,
		graph = nil,
		stopList = {},
		stopIndex = nil,
		stopSides = nil,
		routes = {},
		searches = {},
		queue = {},
		-- reservations: the stop each train's route ends at, and how many trains each stop
		-- has; frees counts reservations let go (and stops opened), so a cached "full"
		-- result knows a stop may have opened since
		held = {},
		count = {},
		frees = 0,
		-- trains standing at a stop their route no longer ends at (Routing:park), and how
		-- many each stop has: they count toward its limit until they leave
		standing = {},
		stand = {},
		-- reroute's timers: { at, group, reason } per train
		timers = {},
		stats = {
			searches = 0,
			hits = 0,
			switches = 0,
			kept = 0,
			pops = 0,
			seconds = 0,
			maxSlice = 0,
			graphSeconds = 0,
			restarts = 0,
			-- the longest a search's setup and its finish took, and the most a slice ran past
			-- its deadline before it looked at the clock, in seconds
			beginMax = 0,
			finishMax = 0,
			overMax = 0,
			last = nil,
		},
	}, Routing)
	self:sync()
	return self
end

-- Drops every cached route, search, and the graph. Reservations stay: stops outlive the
-- network.
function Routing:clear()
	self.graph = nil
	self.stopIndex = nil
	table.clear(self.routes)
	table.clear(self.searches)
	table.clear(self.queue)
end

-- Picks up the current network; a new one, or a new version, drops the caches.
function Routing:sync()
	local n = self.source
	if type(n) == "function" then
		n = n()
	end
	if n ~= self.net or (n and n.version ~= self.version) then
		self.net = n
		self.version = n and n.version
		self:clear()
	end
	return n
end

-- Reservations ------------------------------------------------------------------------------

local function release(self, key)
	local s = self.held[key]
	if s == nil then
		return
	end
	self.held[key] = nil
	local n = (self.count[s] or 1) - 1
	self.count[s] = if n > 0 then n else nil
	self.frees += 1
end

local function unpark(self, key)
	local s = self.standing[key]
	if s == nil then
		return
	end
	self.standing[key] = nil
	local n = (self.stand[s] or 1) - 1
	self.stand[s] = if n > 0 then n else nil
	self.frees += 1
end

local function reserve(self, key, s)
	if self.held[key] == s then
		return
	end
	release(self, key)
	self.held[key] = s
	self.count[s] = (self.count[s] or 0) + 1
end

-- Whether stop s takes train key: not when closed, nor at its train limit unless key's
-- route already ends there (or key holds it as holding: a stop or stop id).
local function isOpen(self, s, key, holding): boolean
	if s.enabled == false then
		return false
	end
	if key ~= nil and self.held[key] == s then
		return true
	end
	if holding ~= nil and (holding == s or holding == s.id) then
		return true
	end
	local limit = s.limit
	return limit == nil or (s.trains or 0) + (self.count[s] or 0) + (self.stand[s] or 0) < limit
end

-- How many trains stop s counts toward its limit: those whose routes end at it, and those
-- still standing at it with a route elsewhere.
function Routing:reserved(s): number
	return (self.count[s] or 0) + (self.stand[s] or 0)
end

-- Counts train key toward stop s's limit while it stands there with its route leading
-- elsewhere (a train told to leave whose next station is full), until Routing:unpark or
-- Routing:forget; s nil just lets go.
function Routing:park(key, s)
	unpark(self, key)
	if s ~= nil then
		self.standing[key] = s
		self.stand[s] = (self.stand[s] or 0) + 1
	end
end

function Routing:unpark(key)
	unpark(self, key)
end

-- The stop train key's route ends at, or nil.
function Routing:holding(key)
	return self.held[key]
end

-- Tells the router a stop may have opened (its limit raised, or enabled again), so trains
-- that found every stop full search again on their next route call.
function Routing:stopsChanged()
	self.frees += 1
end

-- The stops: a list of { id, name, mount, side?, limit?, trains?, priority?, enabled? }.
-- id is the stop's own, kept while it exists (default: its place in the list). mount is a
-- mount component or a network mount record; side, when given, is the side the train
-- leaves the mount through as it arrives (its direction of travel), else either. limit is
-- the train limit (nil: none; 0 closes the stop as enabled false does), trains how many
-- trains the router doesn't route count toward it, priority 0 to 255 (default 50), and
-- enabled false closes the stop. Those four are read when a search runs, so they may
-- change in place (call stopsChanged when one opens a stop); a stop added, removed,
-- renamed, or moved needs setStops again, which drops the cached routes. Reservations move
-- to the new stop with the same id and name, and are let go where there is none.
function Routing:setStops(list)
	list = list or {}
	local byId = {}
	for i, s in list do
		if s.id == nil then
			s.id = i
		end
		byId[s.id] = s
	end
	self.stopList = list
	self.stopIndex, self.stopSides = nil, nil
	table.clear(self.routes)
	table.clear(self.searches)
	table.clear(self.queue)
	local held = self.held
	self.held, self.count = {}, {}
	for key, s in held do
		local s2 = byId[s.id]
		if s2 and s2.name == s.name then
			reserve(self, key, s2)
		else
			self.frees += 1
		end
	end
	local standing = self.standing
	self.standing, self.stand = {}, {}
	for key, s in standing do
		local s2 = byId[s.id]
		if s2 and s2.name == s.name then
			self:park(key, s2)
		else
			self.frees += 1
		end
	end
end

local function stopMount(net, s)
	local m = s.mount
	if m == nil then
		return nil
	end
	local M = net.mounts and net.mounts[m]
	if M then
		return M
	end
	if type(m) == "table" and m.id and m.sides then
		return m
	end
	return nil
end

local function stopIndex(self)
	local idx = self.stopIndex
	if idx then
		return idx
	end
	idx = { byName = {}, atNode = {} }
	for _, s in self.stopList do
		local M = self.net and stopMount(self.net, s)
		if M then
			local name = s.name or ""
			local group = idx.byName[name]
			if not group then
				group = {}
				idx.byName[name] = group
			end
			table.insert(group, s)
			local sides = if s.side then { s.side } else { FRONT, BACK }
			for _, side in sides do
				local u = nodeOf(M, side)
				local at = idx.atNode[u]
				if not at then
					at = {}
					idx.atNode[u] = at
				end
				table.insert(at, s)
			end
		end
	end
	self.stopIndex = idx
	return idx
end

-- Whether a train at mount M leaving through side stands at any Station. By the mounts'
-- components, so on any network, as one newer than the router's.
function Routing:stopAt(M, side: number): boolean
	local sides = self.stopSides
	if not sides then
		sides = {}
		for _, s in self.stopList do
			if s.mount ~= nil then
				local at = sides[s.mount] or {}
				sides[s.mount] = at
				for i = FRONT, BACK do
					at[i] = at[i] or s.side == nil or s.side == i
				end
			end
		end
		self.stopSides = sides
	end
	local at = sides[M.c]
	return at ~= nil and at[side]
end

-- The graph ------------------------------------------------------------------------------

local function newGraph(net)
	local list = net.mountList or {}
	return {
		version = net.version,
		mounts = list,
		-- the graph's node count: node u + nodes is u on a path still keeping to the train's
		-- locks
		nodes = 2 * #list,
		at = 1,
		-- the search table buildGraph fills next (FILL), and its next entry
		fill = 1,
		fillAt = 1,
		done = false,
		byNode = {},
		adj = {},
		len = {},
		blockLen = {},
		-- one-edge lists for junctions fixed at one branch, by node and branch
		one = {},
		edges = 0,
		-- the least ratio of a rail's length to the straight distance between its mounts
		-- seen from above, at most 1: the estimate is scaled by it, so it never
		-- overestimates on a network whose rails were given shorter lengths
		ratio = 1,
	}
end

-- The tables graph g's searches keep their state in, indexed by node: dist, nb, blk, prev,
-- via, len, and ph (the path's place in a chain, see chainStep) up to 2 x nodes (see
-- newGraph), est by mount node. An entry counts only when its stamp is the running
-- search's (gen); est has its own stamps. buildGraph gives every
-- node its entries, a slice at a time once the mounts are in, and they are kept for the
-- graph's life, so a search makes no tables and grows none. One search runs at a time
-- (Routing:step), so they share one set.
local function workOf(g)
	local w = g.work
	if not w then
		w = {
			gen = 0,
			stamp = {},
			dist = {},
			nb = {},
			blk = {},
			prev = {},
			via = {},
			len = {},
			ph = {},
			est = {},
			estAt = {},
			heap = heap(),
		}
		g.work = w
	end
	return w
end

-- The search tables buildGraph fills: name, value, and how many entries per node.
local FILL = {
	{ "stamp", 0, 2 },
	{ "dist", 0, 2 },
	{ "nb", 0, 2 },
	{ "blk", false, 2 },
	{ "prev", 0, 2 },
	{ "via", false, 2 },
	{ "len", 0, 2 },
	{ "ph", 0, 2 },
	{ "est", 0, 1 },
	{ "estAt", 0, 1 },
}
-- entries filled between two looks at the clock
local FILL_CHUNK = 1024

-- Builds graph g until deadline (at least one mount per call); true when done.
local function buildGraph(self, g, deadline: number): boolean
	local list = g.mounts
	local lenOf, blockLen = g.len, g.blockLen
	while g.at <= #list do
		local M = list[g.at]
		g.at += 1
		for side = FRONT, BACK do
			local u = nodeOf(M, side)
			g.byNode[u] = M
			local out = {}
			-- leaving against a signal: no edge, but the rails' lengths still count
			local open = Routing.mayLeave(M, side)
			for i, L in M.sides[side] do
				local len = lenOf[L]
				if not len then
					len = Routing.linkLength(L)
					lenOf[L] = len
					if L.block then
						blockLen[L.block] = (blockLen[L.block] or 0) + len
					end
					local a, b = L.a, L.b
					if a.x and b.x then
						local d = math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
						if d > 0 and len < d * g.ratio then
							g.ratio = len / d
						end
					end
				end
				local N, ns
				if L.a == M and L.as == side then
					N, ns = L.b, L.bs
				else
					N, ns = L.a, L.as
				end
				if open then
					out[i] =
						{ v = nodeOf(N, 3 - ns), L = L, branch = i - 1, len = len, B = L.block }
					g.edges += 1
				end
			end
			g.adj[u] = out
		end
		if os.clock() > deadline then
			return false
		end
	end
	-- then the search tables' entries, one table at a time, so no two grow in one slice
	local w = workOf(g)
	while g.fill <= #FILL do
		local f = FILL[g.fill]
		local t = w[f[1]]
		local value = f[2]
		local top = f[3] * g.nodes
		while g.fillAt <= top do
			local last = math.min(top, g.fillAt + FILL_CHUNK - 1)
			for i = g.fillAt, last do
				t[i] = value
			end
			g.fillAt = last + 1
			if os.clock() > deadline then
				return false
			end
		end
		g.fill += 1
		g.fillAt = 1
	end
	g.done = true
	return true
end

-- Costs ----------------------------------------------------------------------------------

-- The penalty of entering block B as the k-th block from the start.
local function blockPenalty(ctx, B, k: number): number
	if not B then
		return 0
	end
	local p = ctx.pen[B]
	if not p then
		local router = ctx.self
		local P = router.P
		local car = P.carUnits * (B.scale or 1)
		local occ, extra = 0, 0
		local list = router.blockTrains and router.blockTrains(B)
		if list then
			for _, e in list do
				if e.id ~= ctx.train then
					occ = P.occupied * (router.graph.blockLen[B] or 0)
					local st = e.state
					if st == "arriving" then
						extra += P.arriving * car
					elseif st == "waiting" then
						local w = P.waiting + P.waitingPerSecond * (e.waited or 0)
						extra += math.min(w, P.waitingMax) * car
					elseif st == "parked" then
						extra += (if e.onlyStop then P.parkedOnly else P.parked) * car
					elseif st == "stuck" then
						extra += P.stuck * car
					end
				end
			end
		end
		p = { occ, extra }
		ctx.pen[B] = p
	end
	return p[1] / k + p[2]
end

-- The penalty of leaving node u = (M, side): stops passed there, and a Force Red signal.
local function leavePenalty(self, M, side: number, u: number): number
	local c = 0
	local car = self.P.carUnits * (M.scale or 1)
	local at = self.stopIndex.atNode[u]
	if at then
		c += self.P.stopOnPath * car * #at
	end
	local s = M.sig and M.sig[side]
	if s and self.forceRed(s) then
		c += self.P.forceRed * car
	end
	return c
end

-- The penalty of ending at stop s for train key: each other train on its way to s or
-- standing at it, so trains sent to Stations that share a name spread over them with no
-- Limit too. Factorio charges a train arriving at a stop in a block; here a train counts
-- from when its route ends at the stop.
local function stopPenalty(self, s, key, holding): number
	local n = (s.trains or 0) + (self.count[s] or 0) + (self.stand[s] or 0)
	if
		(key ~= nil and (self.held[key] == s or self.standing[key] == s))
		or (holding ~= nil and (holding == s or holding == s.id))
	then
		n -= 1
	end
	if n <= 0 then
		return 0
	end
	local M = self.net and stopMount(self.net, s)
	return self.P.heading * self.P.carUnits * (M and M.scale or 1) * n
end

-- A path's place in the chain past the Chain Signal a train waits at (the chain search
-- option): 0 before the signal, 1 leaving it, 2 in the chain, and 3 past it. A path through
-- the chain enters only free blocks, through to the block past the next Rail Signal, as a
-- train reserves a chain (Control.planFrom). Gives the place after taking edge e from node
-- u = (M, side) at place p, in block B0, or nil when e enters a block that isn't free.
local function chainStep(self, chain, p: number, u: number, M, side: number, e, B0): number?
	if p == 0 then
		if u ~= chain.node then
			return 0
		end
		p = 1
	end
	local B = e.B
	if p == 1 then
		return if B == nil or chain.free(B) then 2 else nil
	end
	if p == 2 and B ~= B0 then
		local sig = M.sig and M.sig[side]
		if (B ~= nil and not chain.free(B)) or (sig and (self.forceRed(sig) or sig.hold)) then
			return nil
		end
		return if sig and sig.chain then 2 else 3
	end
	return p
end

-- Whether a path that keeps to the train's locks still does in block B: while it stays in
-- blocks the train holds (every block, without the holds option).
local function inHeld(ctx, B): boolean
	local holds = ctx.self.holds
	if holds == nil or B == nil then
		return true
	end
	local c = ctx.held[B]
	if c == nil then
		c = holds(B, ctx.train) == true
		ctx.held[B] = c
	end
	return c
end

-- The edges a train may take from node u: one when the junction is fixed.
local function edgesFrom(self, g, M, side: number, u: number, train)
	local out = g.adj[u]
	if out and #out > 1 and self.branchFixed then
		local fixed = self.branchFixed(M, side, train)
		if type(fixed) == "number" then
			local one = g.one[u]
			if not one then
				one = {}
				g.one[u] = one
			end
			local i = Network.clampBranch(M, side, fixed)
			local list = one[i]
			if not list then
				list = { out[i + 1] }
				one[i] = list
			end
			return list
		end
	end
	return out
end

-- Where a search starts: the node, the cost to reach it, and the block it starts in; nil
-- when from isn't on the current network (a follower not yet placed on a rebuilt one).
-- from is a follower-like { link, dir, s } (dir +1 heads from the link's a to its b, s is
-- the distance from a) or { mount, side } (side: the side the train leaves through).
local function startOf(self, from)
	local net = self.net
	if not net or type(from) ~= "table" then
		return nil
	end
	local L = from.link
	if L then
		if not net.links or net.links[L.id] ~= L then
			return nil
		end
		local len = (self.graph and self.graph.len[L]) or Routing.linkLength(L)
		local s = math.clamp(from.s or 0, 0, len)
		if (from.dir or 1) > 0 then
			return nodeOf(L.b, 3 - L.bs), len - s, L.block
		end
		return nodeOf(L.a, 3 - L.as), s, L.block
	end
	local M = from.mount
	if M ~= nil and net.mounts and net.mounts[M] then
		M = net.mounts[M]
	end
	local side = from.side
	if type(M) ~= "table" or not M.id or (side ~= FRONT and side ~= BACK) then
		return nil
	end
	if not net.mountList or net.mountList[M.id] ~= M then
		return nil
	end
	local first = M.sides[side][1]
	return nodeOf(M, side), 0, first and first.block
end

-- What is left of route r from node u (reached at cost0, in block0), costed now; nil when it
-- can no longer be driven (the train is off it, a junction on it is fixed another way, or
-- its stop closed), or, with chain (see chainStep), when its way through the chain isn't
-- free.
local function costFrom(self, r, u, cost0: number, block0, train, holding, chain): number?
	if not r or r.status ~= "found" or r.version ~= self.version or not self.graph then
		return nil
	end
	if not isOpen(self, r.stop, r.key, holding) then
		return nil
	end
	local i = u and r.at[u]
	if not i then
		return nil
	end
	stopIndex(self)
	local g = self.graph
	-- the penalties of each block, read once
	local ctx = { self = self, train = if train ~= nil then train else r.key, pen = {}, held = {} }
	local c, k, B0 = cost0, 1, block0
	local locked = self.branchFixed ~= nil and inHeld(ctx, block0)
	local p = 0
	for j = i, #r.edges do
		local v = r.nodes[j]
		local e = r.edges[j]
		local M = g.byNode[v]
		local side = sideOfNode(M, v)
		if locked then
			local out = edgesFrom(self, g, M, side, v, ctx.train)
			if #out == 1 and out[1] ~= e then
				return nil
			end
		end
		if chain then
			p = chainStep(self, chain, p, v, M, side, e, B0)
			if p == nil then
				return nil
			end
		end
		c += leavePenalty(self, M, side, v) + e.len
		if e.B ~= B0 then
			k += 1
			c += blockPenalty(ctx, e.B, k)
			B0 = e.B
			locked = locked and inHeld(ctx, e.B)
		end
	end
	return c + stopPenalty(self, r.stop, r.key, holding)
end

-- Searches ----------------------------------------------------------------------------------

local function finish(self, q, status: string, route)
	q.done = true
	if self.searches[q.key] == q then
		self.searches[q.key] = nil
	end
	local st = self.stats
	st.last = {
		key = q.key,
		status = status,
		pops = q.pops,
		seconds = q.seconds,
		slices = q.slices,
		maxSlice = q.maxSlice,
		cost = route and route.cost,
		cold = q.cold == true,
	}
	local old = self.routes[q.key]
	if old and old.status == "found" and old.group == q.group then
		-- what is left of the current route, costed now from where the search started
		local oldCost
		if q.start then
			oldCost = costFrom(self, old, q.start, q.cost0, q.block0, q.train, q.holding, q.chain)
		else
			oldCost = self:costOf(old, q.from, q.train, q.holding)
		end
		if oldCost then
			if not route or route.cost > self.P.switchShare * oldCost then
				st.kept += 1
				old.checked = os.clock()
				old.lastCost = oldCost
				return
			end
		end
		if route then
			st.switches += 1
			route.switched = true
			if self.onSwitch then
				local ok, err = pcall(self.onSwitch, q.key, old, route, oldCost, q.reason)
				if not ok then
					report(`onSwitch failed: {err}`)
				end
			end
		end
	end
	if route then
		self.routes[q.key] = route
		reserve(self, q.key, route.stop)
	else
		release(self, q.key)
		self.routes[q.key] =
			{ status = status, group = q.group, made = os.clock(), frees = self.frees }
	end
end

local function buildRoute(self, q, target: number, stop, cost: number)
	local g = self.graph
	local w = q.w
	local via, prev = w.via, w.prev
	local nodes, edges = {}, {}
	local OFF = g.nodes
	local u = target
	while u do
		table.insert(nodes, if u > OFF then u - OFF else u)
		local e = via[u]
		if not e then
			break
		end
		table.insert(edges, e)
		u = prev[u]
	end
	-- reverse into travel order
	local n, m = #nodes, #edges
	for i = 1, n // 2 do
		nodes[i], nodes[n + 1 - i] = nodes[n + 1 - i], nodes[i]
	end
	for i = 1, m // 2 do
		edges[i], edges[m + 1 - i] = edges[m + 1 - i], edges[i]
	end
	-- a path that comes back round to a junction meets its nodes twice: at gives the first
	-- time (where the train is now), branches the last (the choice once the lock is gone)
	local at, branches, blocks, seen = {}, {}, {}, {}
	local length = q.cost0
	for i, v in nodes do
		if not at[v] then
			at[v] = i
		end
	end
	if q.block0 then
		table.insert(blocks, q.block0)
		seen[q.block0] = true
	end
	for i, e in edges do
		length += e.len
		local from = nodes[i]
		if #g.adj[from] > 1 then
			branches[from] = e.branch
		end
		if e.B and not seen[e.B] then
			seen[e.B] = true
			table.insert(blocks, e.B)
		end
	end
	local steps = table.create(m)
	for i, e in edges do
		local M = g.byNode[nodes[i]]
		steps[i] = { M = M, side = sideOfNode(M, nodes[i]), link = e.L, branch = e.branch }
	end
	return {
		status = "found",
		key = q.key,
		group = q.group,
		stop = stop,
		cost = cost,
		length = length,
		nodes = nodes,
		edges = edges,
		steps = steps,
		at = at,
		branches = branches,
		blocks = blocks,
		version = self.version,
		made = os.clock(),
	}
end

-- The key estimate of node u for search q: the straight distance, seen from above, from
-- its mount to the nearest open Station's, times the graph's ratio and a little short so
-- rounding can't push it over the true cost. 0 when the search has no estimate.
local function estimate(q, g, u: number): number
	local w = q.w
	if w.estAt[u] == q.gen then
		return w.est[u]
	end
	local h = 0
	local pts = q.points
	local M = g.byNode[u]
	if pts and M and M.x then
		local x, y = M.x, M.y
		local best = HUGE
		for i = 1, #pts, 2 do
			local dx, dy = pts[i] - x, pts[i + 1] - y
			local d = dx * dx + dy * dy
			if d < best then
				best = d
			end
		end
		h = math.sqrt(best) * g.ratio * (1 - 1e-9)
	end
	w.est[u], w.estAt[u] = h, q.gen
	return h
end

-- the least seconds a slice keeps for building the route and costing the old one once a
-- search has its answer, and for setting up a search; the router keeps a little more than
-- the longest it has seen of each. With less left, that waits for the next slice.
local FINISH_RESERVE = 0.0005
local BEGIN_RESERVE = 0.0002
local RESERVE_MOST = 0.0015

local function reserveFor(longest: number, least: number): number
	return math.clamp(longest * 1.2, least, RESERVE_MOST)
end

-- Runs search q until deadline; true when it ended. Once its queue tells it the answer,
-- it marks the search ended, and builds the route on the next call when less than the
-- finish reserve is left before the deadline.
local function run(self, q, deadline: number): boolean
	local g = self.graph
	local P = self.P
	local w = q.w
	local gen = q.gen
	local h, stamp, dist, nb, blk, prev, via = w.heap, w.stamp, w.dist, w.nb, w.blk, w.prev, w.via
	local len, brake, est, ph = w.len, q.brake, w.est, w.ph
	local targets, ctx, chain = q.targets, q.ctx, q.chain
	local OFF = g.nodes
	local every = P.checkEvery
	local count = 0
	local wasEnded = q.ended
	while not q.ended and h.n > 0 do
		-- x is node u, or u + OFF on a path still keeping to the train's locks
		local f, x = pop(h)
		local locked = x > OFF
		local u = if locked then x - OFF else x
		local d = dist[x]
		if f <= d + est[u] then
			q.pops += 1
			local here = targets[u]
			if here then
				-- a Station the train can't brake for from where the search starts
				local near = brake ~= nil and len[x] < brake
				for _, s in here do
					if q.open[s] and not q.found[s] then
						q.found[s] = true
						local pr = s.priority or 50
						q.unfound[pr] -= 1
						local c = d + stopPenalty(self, s, q.key, q.holding)
						local b = q.best
						local better
						if not b then
							better = true
						elseif b.near ~= near then
							better = not near
						elseif pr ~= b.priority then
							better = pr > b.priority
						else
							better = c < b.cost
								or (c == b.cost and tostring(s.id) < tostring(b.stop.id))
						end
						if better then
							q.best = { stop = s, node = x, cost = c, priority = pr, near = near }
						end
					end
				end
			end
			local b = q.best
			if b then
				-- keep looking for a Station of higher priority, or for any Station while the
				-- best is too near to brake for
				local higher = false
				for pr, n in q.unfound do
					if n > 0 and (b.near or pr > b.priority) then
						higher = true
						break
					end
				end
				if not higher and (h.n == 0 or h.k[1] > b.cost) then
					break
				end
			end
			local M = g.byNode[u]
			local side = sideOfNode(M, u)
			local out = if locked then edgesFrom(self, g, M, side, u, q.train) else g.adj[u]
			if out and #out > 0 then
				local base = d + leavePenalty(self, M, side, u)
				local k0, B0, p0 = nb[x], blk[x], ph[x]
				for _, e in out do
					-- a path through the chain the train waits at enters only free blocks
					local p = if chain then chainStep(self, chain, p0, u, M, side, e, B0) else 0
					if p ~= nil then
						local v = e.v
						local c = base + e.len
						local k = k0
						local B = e.B
						if B ~= B0 then
							k += 1
							c += blockPenalty(ctx, B, k)
						end
						local y = if locked and (B == B0 or inHeld(ctx, B)) then v + OFF else v
						if stamp[y] ~= gen or c < dist[y] then
							stamp[y] = gen
							dist[y], nb[y], blk[y], prev[y], via[y] = c, k, B, x, e
							len[y], ph[y] = len[x] + e.len, p
							push(h, c + estimate(q, g, v), y)
						end
					end
				end
			end
		end
		count += 1
		if count >= every then
			count = 0
			local now = os.clock()
			if now > deadline then
				local st = self.stats
				st.overMax = math.max(st.overMax, now - deadline)
				return false
			end
		end
	end
	q.ended = true
	local st = self.stats
	if not wasEnded and os.clock() > deadline - reserveFor(st.finishMax, FINISH_RESERVE) then
		return false
	end
	local t0 = os.clock()
	local b = q.best
	if not b and q.chain then
		-- no way through the chain is free: search again without it, for the best way there
		-- is, which the train keeps waiting for
		q.chain = nil
		q.started = false
		return false
	end
	if b and not isOpen(self, b.stop, q.key, q.holding) then
		-- the Station closed or filled while this search ran: start over
		q.started = false
		q.restarts += 1
		self.stats.restarts += 1
		return false
	end
	if b then
		finish(self, q, "found", buildRoute(self, q, b.node, b.stop, b.cost))
	else
		finish(self, q, "none", nil)
	end
	st.finishMax = math.max(st.finishMax, os.clock() - t0)
	return true
end

local function startSearch(self, key, from, group, opts)
	local q = {
		key = key,
		group = group,
		from = from,
		train = if opts.train ~= nil then opts.train else key,
		holding = opts.holding,
		reason = opts.reason,
		brake = if opts.brake and opts.brake > 0 then opts.brake else nil,
		chain = opts.chain,
		started = false,
		done = false,
		restarts = 0,
		pops = 0,
		seconds = 0,
		slices = 0,
		maxSlice = 0,
	}
	self.searches[key] = q
	table.insert(self.queue, q)
	self.stats.searches += 1
	return q
end

-- Sets up search q once the graph is ready: its start, its targets, and its heap.
local function begin(self, q): boolean
	q.started = true
	q.ended = false
	local idx = stopIndex(self)
	local list = if type(q.group) == "table" then q.group else idx.byName[q.group]
	if not list or #list == 0 then
		finish(self, q, "none", nil)
		return false
	end
	local targets, open, unfound, points = {}, {}, {}, {}
	local any = false
	for _, s in list do
		local M = stopMount(self.net, s)
		if M and isOpen(self, s, q.key, q.holding) then
			any = true
			open[s] = true
			local pr = s.priority or 50
			unfound[pr] = (unfound[pr] or 0) + 1
			if points and M.x and M.y then
				table.insert(points, M.x)
				table.insert(points, M.y)
			else
				points = nil
			end
			local sides = if s.side then { s.side } else { FRONT, BACK }
			for _, side in sides do
				local u = nodeOf(M, side)
				local at = targets[u]
				if not at then
					at = {}
					targets[u] = at
				end
				table.insert(at, s)
			end
		end
	end
	if not any then
		finish(self, q, "full", nil)
		return false
	end
	local u, cost0, block0 = startOf(self, q.from)
	if not u or not self.graph.byNode[u] then
		finish(self, q, "none", nil)
		return false
	end
	q.start, q.cost0, q.block0 = u, cost0, block0
	local chain = q.chain
	if chain and chain.node == nil then
		local net = self.net
		local M = chain.mount
		if M ~= nil and net.mounts and net.mounts[M] then
			M = net.mounts[M]
		end
		if type(M) == "table" and M.id and net.mountList[M.id] == M then
			q.chain = { node = nodeOf(M, chain.side), free = chain.free }
		else
			q.chain = nil
		end
	end
	q.targets, q.open, q.found, q.unfound, q.best = targets, open, {}, unfound, nil
	q.points = if self.P.estimate then points else nil
	q.ctx = { self = self, train = q.train, pen = {}, held = {} }
	local g = self.graph
	local w = workOf(g)
	w.gen += 1
	local gen = w.gen
	q.w, q.gen = w, gen
	-- the search starts keeping to the train's locks while the train holds its block
	local x = if self.branchFixed and inHeld(q.ctx, block0) then u + g.nodes else u
	w.stamp[x] = gen
	w.dist[x], w.nb[x], w.blk[x], w.prev[x], w.via[x] = cost0, 1, block0, 0, false
	w.len[x], w.ph[x] = cost0, 0
	-- what a search before left past the heap's end is never read
	local h = w.heap
	h.n = 0
	push(h, cost0 + estimate(q, g, u), x)
	return true
end

-- What is left of route r from `from` (see route), costed now; nil when it can no longer
-- be driven.
function Routing:costOf(r, from, train, holding): number?
	self:sync()
	if not self.graph then
		return nil
	end
	local u, cost0, block0 = startOf(self, from)
	if not u then
		return nil
	end
	return costFrom(self, r, u, cost0, block0, train, holding)
end

-- The route API ------------------------------------------------------------------------------

-- The route for train key from `from` (see startOf) to the stops of group (a stop name, or
-- a list of stop records). Returns status and the route:
--   "found", route: the route to drive;
--   "pending", route?: a search is running, or from isn't on the current network yet;
--     route is the current one while a fresh search for it runs, else nil;
--   "none": no stop of the group exists or none can be reached;
--   "full": every stop of the group is closed or at its train limit.
-- A cached route is returned while the network is unchanged and `from` lies on it. opts:
--   fresh: search again even with a route (reroute sets it); the result replaces the
--     route only when at least 10% cheaper, or when the route can no longer be driven;
--   train: the train's id in blockTrains entries (default key);
--   holding: a stop (or stop id) open to the train even when full, as the stop its route
--     ends at always is;
--   reason: passed to onSwitch when the search replaces the route;
--   brake: units of rail the train needs to stop in; a stop nearer than that along its
--     path ranks below every stop the train can brake for;
--   chain: { mount, side, free }, for a train waiting at the Chain Signal on that side of
--     mount (a component or a mount record): the search takes only a way whose blocks
--     through the chain are free now (free(B) says whether block B is), and a route whose
--     way isn't free counts as one that can't be driven, so the new one replaces it
--     whatever it costs. When no way through is free, the search runs again without chain.
-- A "none" or "full" result is kept for the retrySeconds setting, or until a reservation is
-- let go or stopsChanged is called. A route to another group lets go of the reservation.
function Routing:route(key, from, group, opts)
	self:sync()
	opts = opts or {}
	local cur = self.routes[key]
	if cur and cur.group ~= group then
		self.routes[key] = nil
		cur = nil
	end
	local held = self.held[key]
	if held ~= nil and held.name ~= group and type(group) ~= "table" then
		release(self, key)
	end
	local q = self.searches[key]
	if q and q.group ~= group then
		self.searches[key] = nil
		q.done = true
		q = nil
	end
	local live = if cur and cur.status == "found" then cur else nil
	if q then
		return "pending", live
	end
	local u = startOf(self, from)
	if not u then
		return "pending", live
	end
	if cur and not opts.fresh then
		if live then
			if live.at[u] and isOpen(self, live.stop, key, opts.holding) then
				self.stats.hits += 1
				return "found", live
			end
		elseif os.clock() - cur.made < self.P.retrySeconds and cur.frees == self.frees then
			self.stats.hits += 1
			return cur.status, nil
		end
	end
	startSearch(self, key, from, group, opts)
	return "pending", live
end

-- The branch index train key's route takes at a junction: mount (a component or a mount
-- record) and the side it leaves through. Nil when the route doesn't cross it. For
-- Control.routeHook.
function Routing:branch(key, mount, side: number): number?
	local r = self.routes[key]
	if not r or r.status ~= "found" then
		return nil
	end
	local M = mount
	if self.net and self.net.mounts and self.net.mounts[mount] then
		M = self.net.mounts[mount]
	end
	if type(M) ~= "table" or not M.id then
		return nil
	end
	return r.branches[nodeOf(M, side)]
end

-- The route hook: fn(trainId, mount, side, branches) returns a junction's branch, or nil
-- to leave it to the train's route. One hook serves every router; nil removes it.
local hook = nil

function Routing.setHook(fn)
	hook = fn
end

-- The branch train key takes at a junction it reserves: the route hook's answer when it
-- gives one, else the route's. Nil leaves the junction as it is. For Control.routeHook.
function Routing:choose(key, mount, side: number, branches: number): number?
	if hook then
		-- in a coroutine: a hook that waits would stop the reservation it is asked for halfway,
		-- and another train could take the same track meanwhile
		local co = coroutine.create(hook)
		local ok, want = coroutine.resume(co, key, mount, side, branches)
		if coroutine.status(co) == "suspended" then
			pcall(coroutine.close, co)
			ok, want = false, "it can't wait"
		end
		if not ok then
			report(`the route hook failed: {want}`)
		elseif type(want) == "number" and want == want then
			return want
		end
	end
	return self:branch(key, mount, side)
end

-- The cached route of train key, if any (any status).
function Routing:current(key)
	return self.routes[key]
end

-- Whether a search for key is running.
function Routing:pending(key): boolean
	return self.searches[key] ~= nil
end

-- Searches again for train key when it is due: while it is held at a Chain Signal
-- (opts.held), as soon as it starts waiting there (opts.heldAt, on opts.now's clock) and
-- every rerouteWaitSeconds after, with route's chain option (opts.chain), and every
-- rerouteSeconds otherwise. Takes route's arguments and options, and opts.now (default
-- os.clock()); the first search for a train
-- runs at once, and while a search runs the timers wait. A numeric key's first timer starts
-- part of the way through, so trains that start together don't all search again in one
-- tick; after a new Station, the next timed search comes in the same slot, at least half an
-- interval later. Returns route's status and route, and the reason it
-- searched again ("chain_wait" or "timer"), or nil when it didn't.
function Routing:reroute(key, from, group, opts)
	opts = opts or {}
	local q = self.searches[key]
	if q and q.group == group then
		local status, r = self:route(key, from, group, opts)
		return status, r, nil
	end
	local now = opts.now or os.clock()
	local t = self.timers[key]
	if not t then
		-- the golden ratio spreads consecutive ids evenly over the interval
		local u = if type(key) == "number" then (key * 0.6180339887) % 1 else 0
		t = { at = now - u * self.P.rerouteSeconds, group = group, reason = nil }
		self.timers[key] = t
	elseif t.group ~= group then
		-- a new Station: the route search for it runs now, so the next timed one waits at
		-- least half an interval, in the train's own slot of the interval, which keeps the
		-- trains' timed searches spread out when they get new Stations together
		local R = self.P.rerouteSeconds
		local slots = math.max(1, math.ceil((now + R / 2 - t.at) / R))
		t.at, t.group, t.reason = t.at + (slots - 1) * R, group, nil
	end
	local since = now - t.at
	local reason = nil
	local held = opts.held == true
	if held and (since >= self.P.rerouteWaitSeconds or (opts.heldAt or -HUGE) > t.at) then
		reason = "chain_wait"
	elseif since >= self.P.rerouteSeconds then
		reason = "timer"
	end
	local cur = self.routes[key]
	local fresh = reason ~= nil and cur ~= nil and cur.group == group
	local status, r = self:route(key, from, group, {
		fresh = fresh,
		train = opts.train,
		holding = opts.holding,
		reason = if fresh then reason else nil,
		brake = opts.brake,
		chain = if held then opts.chain else nil,
	})
	if reason then
		t.at, t.reason = now, reason
	end
	return status, r, if fresh then reason else nil
end

-- Forgets train key's route, search, reservation, standing, and timer (it left, or was
-- unmanaged). keepTimer keeps the timer, for a train sent to a new Station: reroute
-- moves it on then.
function Routing:forget(key, keepTimer: boolean?)
	release(self, key)
	unpark(self, key)
	if not keepTimer then
		self.timers[key] = nil
	end
	self.routes[key] = nil
	local q = self.searches[key]
	if q then
		q.done = true
		self.searches[key] = nil
	end
end

-- Whether a search or the graph build waits for time.
function Routing:busy(): boolean
	for _, q in self.queue do
		if not q.done then
			return true
		end
	end
	return false
end

-- Runs the searches, oldest first, until deadline: every call makes progress (part of the
-- graph, a search's setup, or checkEvery nodes of a search). Returns true when work is left,
-- and the error of a search that failed, if one did (that search ends with no route).
function Routing:step(deadline: number): (boolean, string?)
	self:sync()
	local queue = self.queue
	if not self.net then
		return false, nil
	end
	local st = self.stats
	-- whether this call has already run a slice: a call always makes some progress, even
	-- with its deadline past
	local progressed = false
	while #queue > 0 do
		local q = queue[1]
		if q.done then
			table.remove(queue, 1)
		else
			local t0 = os.clock()
			local g = self.graph
			if not g or g.version ~= self.version then
				g = newGraph(self.net)
				self.graph = g
			end
			local worked = false
			if not g.done then
				q.cold = true
				worked = true
				local built = buildGraph(self, g, deadline)
				st.graphSeconds += os.clock() - t0
				if not built or os.clock() > deadline then
					local spent = os.clock() - t0
					q.seconds += spent
					q.slices += 1
					st.seconds += spent
					st.maxSlice = math.max(st.maxSlice, spent)
					return true, nil
				end
			end
			local ended = false
			local ok, err = true, nil
			if not q.started then
				-- too little time left to set the search up: on the next slice
				if
					progressed
					and os.clock() > deadline - reserveFor(st.beginMax, BEGIN_RESERVE)
				then
					return true, nil
				end
				worked = true
				local tb = os.clock()
				ok, err = pcall(begin, self, q)
				st.beginMax = math.max(st.beginMax, os.clock() - tb)
				ended = ok and not err
				if ok then
					err = nil
				end
			end
			if ok and not ended and not (worked and os.clock() > deadline) then
				local before = q.pops
				ok, err = pcall(run, self, q, deadline)
				if ok then
					ended, err = err, nil
				end
				st.pops += q.pops - before
			end
			if not ok then
				-- a search that raised ends with no route, so the train doesn't wait on it
				self.searches[q.key] = nil
				pcall(finish, self, q, "none", nil)
				q.done = true
				ended = true
			end
			local spent = os.clock() - t0
			q.seconds += spent
			q.slices += 1
			q.maxSlice = math.max(q.maxSlice, spent)
			st.seconds += spent
			st.maxSlice = math.max(st.maxSlice, spent)
			if st.last and st.last.key == q.key and q.done and self.onSearch then
				st.last.seconds, st.last.slices, st.last.maxSlice = q.seconds, q.slices, q.maxSlice
				local okS, errS = pcall(self.onSearch, st.last)
				if not okS then
					report(`onSearch failed: {errS}`)
				end
			end
			if not ok then
				table.remove(queue, 1)
				return #queue > 0, tostring(err)
			end
			if not ended then
				return true, nil
			end
			table.remove(queue, 1)
			progressed = true
			if os.clock() > deadline then
				return #queue > 0, nil
			end
		end
	end
	return false, nil
end

return Routing
