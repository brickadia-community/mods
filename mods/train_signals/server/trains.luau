--!nonstrict
-- Finding trains: a train is one or more grids joined by joints or by chained Train
-- Controllers (a Next Car wire to the car behind), and every rail follower brick on them
-- (free, motor, rigid, or servo). A scan of the world's grids runs every
-- trainScanSeconds as a task, a slice per tick; a grid's bricks are read again only when
-- its brick count changed, or every RESCAN_SECONDS for joints that came or went.
--
-- A train's id is the lowest grid number among its grids, numbered in the order the scan
-- first saw them, so it stays the same while that grid is part of the train.

local Helpers = require("@lib_helpers/server/api")
local Geometry = require("./geometry")
local Util = require("./util")

local S = require("./settings")

local report = Helpers.logger()

local Trains = {}

local RESCAN_SECONDS = 5

local CONTROLLER = "train_signals:train_controller"

local KIND = {
	RailFollower = "free",
	RailFollowerMotor = "motor",
	RailFollowerRigid = "rigid",
	RailFollowerServo = "servo",
}

-- grid -> { grid, seq, count, followers = { follower }, joints = { grid }, chained = { grid },
-- at }: chained holds the grids of the cars behind its controllers' Next Car wires
local grids = setmetatable({}, { __mode = "k" })
local gridSeq = 0
-- follower component -> follower record (kept while the component lives)
local followers = setmetatable({}, { __mode = "k" })
-- id -> train
local trains = {}
local scan = nil
local scanAt = -math.huge
local listeners = {}

-- trains made so far: each new train's phase, the slot of a poll gap it is looked at in,
-- comes from it
local made = 0

function Trains.all()
	return trains
end

function Trains.onChanged(fn)
	table.insert(listeners, fn)
end

-- The grids the Next Car wires of controller c lead to.
local function chainedFrom(c, isGrid, out)
	pcall(function()
		for _, w in c.outputWires do
			local t = w.target
			if w.output.name == "NextCar" and t and t.alive then
				local g = t.brick.grid
				if isGrid[g] then
					table.insert(out, g)
				end
			end
		end
	end)
end

-- Reads grid record G's bricks: its followers, the grids its joints hold, and the grids its
-- Train Controllers chain to.
local function readGrid(G, isGrid)
	local fs, js, cs = {}, {}, {}
	for _, b in G.grid:Bricks() do
		local jt = b.jointTarget
		if jt and isGrid[jt] then
			table.insert(js, jt)
		end
		for _, c in b.components do
			local tn = Helpers.typeName(c)
			if tn == CONTROLLER then
				chainedFrom(c, isGrid, cs)
			end
			local kind = tn and KIND[tn]
			if kind then
				local F = followers[c]
				if not F then
					local p = b.position
					F = {
						c = c,
						brick = b,
						kind = kind,
						grid = G.grid,
						localPos = Vector3(p.x, p.y, p.z),
						scale = Geometry.scaleOf(b),
					}
					followers[c] = F
				end
				F.grid = G.grid
				table.insert(fs, F)
			end
		end
	end
	G.followers, G.joints, G.chained = fs, js, cs
	G.count = G.grid.count
	G.at = os.clock()
end

local function runScan(pace)
	local list = Game.Grids()
	local global = Game.globalGrid
	local isGrid = {}
	for _, g in list do
		isGrid[g] = true
	end
	local now = os.clock()
	local live = {}
	for _, g in list do
		if g ~= global then
			local G = grids[g]
			if not G then
				gridSeq += 1
				G = {
					grid = g,
					seq = gridSeq,
					count = -1,
					followers = {},
					joints = {},
					chained = {},
					at = -math.huge,
				}
				grids[g] = G
			end
			if G.count ~= g.count or now - G.at > RESCAN_SECONDS then
				readGrid(G, isGrid)
			end
			table.insert(live, G)
		end
		pace()
	end
	-- union grids joined by joints or chained controllers
	local find, union = Util.unionFind("seq")
	local function join(G, list)
		for _, jg in list do
			local H = grids[jg]
			if H then
				union(G, H)
			end
		end
	end
	for _, G in live do
		join(G, G.joints)
		join(G, G.chained)
	end
	local groups = {}
	for _, G in live do
		local r = find(G)
		local grp = groups[r]
		if not grp then
			grp = { grids = {}, followers = {} }
			groups[r] = grp
		end
		table.insert(grp.grids, G.grid)
		for _, F in G.followers do
			table.insert(grp.followers, F)
		end
	end
	-- the train each follower rode in before this scan, to tell a split
	local before = {}
	for _, T in trains do
		for _, F in T.followers or {} do
			before[F] = T
		end
	end
	local seenIds = {}
	local born = {}
	for r, grp in groups do
		if #grp.followers > 0 then
			local id = r.seq
			seenIds[id] = true
			local T = trains[id]
			if not T then
				made += 1
				-- the golden ratio spreads trains made one after another over the gap
				local phase = (made * 0.6180339887) % 1
				T = { id = id, phase = phase, held = {}, walks = {}, version = 0, passages = {} }
				trains[id] = T
				table.insert(born, T)
			end
			local same = T.followers and #T.followers == #grp.followers
			if same then
				local had = {}
				for _, F in T.followers do
					had[F] = true
				end
				for _, F in grp.followers do
					if not had[F] then
						same = false
					end
				end
			end
			T.grids = grp.grids
			if not same then
				T.followers = grp.followers
				T.version += 1
				T.claimed = false
			end
		end
	end
	-- a new train whose followers rode in a train that is still there split off it
	for _, T in born do
		local from = T.followers and T.followers[1] and before[T.followers[1]]
		if from and from ~= T and seenIds[from.id] then
			for _, fn in listeners do
				fn("split", T, from)
			end
		end
	end
	-- a train whose followers now ride in another was coupled into it
	local trainOf = {}
	for _, T in trains do
		if seenIds[T.id] then
			for _, F in T.followers do
				trainOf[F] = T
			end
		end
	end
	for id, T in trains do
		if not seenIds[id] then
			trains[id] = nil
			local into = nil
			for _, F in T.followers or {} do
				into = into or trainOf[F]
			end
			for _, fn in listeners do
				if into then
					fn("merged", T, into)
				else
					fn("gone", T)
				end
			end
		end
	end
end

-- Runs the train scan until deadline; returns true when there was work to do.
function Trains.step(deadline: number): boolean
	if not scan then
		if os.clock() - scanAt < S.trainScanSeconds then
			return false
		end
		scanAt = os.clock()
		local s = { done = false }
		s.co = coroutine.create(function()
			runScan(function()
				if os.clock() > s.deadline then
					coroutine.yield()
				end
			end)
			s.done = true
		end)
		scan = s
	end
	scan.deadline = deadline
	local ok, err = coroutine.resume(scan.co)
	if not ok then
		report("the train scan failed: " .. tostring(err))
		scan = nil
		return true
	end
	if scan.done then
		scan = nil
	end
	return true
end

-- The grids of train T reachable from its grid g through joints alone (the cross-check of
-- the controller chain), as a set.
function Trains.jointGroup(T, g)
	local seen = { [g] = true }
	local stack = { g }
	while #stack > 0 do
		local h = table.remove(stack)
		local H = grids[h]
		for _, other in T.grids or {} do
			local O = grids[other]
			-- a joint is listed on the grid holding it, so look both ways
			local linked = (H and table.find(H.joints, other) ~= nil)
				or (O and table.find(O.joints, h) ~= nil)
			if not seen[other] and linked then
				seen[other] = true
				table.insert(stack, other)
			end
		end
	end
	return seen
end

-- Starts a scan on the next step, whatever the time since the last one.
function Trains.rescanSoon()
	scanAt = -math.huge
end

-- Reads grid g again at the next scan, which starts soon: a Train Controller on it was
-- wired or unwired.
function Trains.gridChanged(g)
	local G = g and grids[g]
	if G then
		G.count = -1
	end
	scanAt = -math.huge
end

return Trains
