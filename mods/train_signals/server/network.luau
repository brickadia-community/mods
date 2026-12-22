--!nonstrict
-- The rail network: the mounts reachable along rails from any Rail Signal's mount, the
-- rails between them, and the blocks the signals split them into.
--
-- A network is built as a task that runs a slice of each tick, within the time the tick
-- loop hands it, and replaces the network in use only once it is complete. Until then the
-- old one stays in use. Each connected piece of track (a part) is pending while a change
-- to it waits for the build, so trains on it take no new reservations; trains on the other
-- parts go on reserving. A sweep reads every known mount's rails again, a slice per tick,
-- and asks for a rebuild of a mount's part when a mount or a rail was added, removed, or
-- moved.
--
-- Sides are numbers: 1 is a mount's Front and 2 its Back. A rail joins a side of mount a to
-- a side of mount b; its curve runs from a to b. A follower that arrives at a mount through
-- one side leaves through the other, so the walk runs over (mount, exit side) pairs. A
-- mount with a signal is a block boundary: the rails on its Front are in one block and
-- the rails on its Back in another. A mount without one joins every rail at it into one
-- block.

local Helpers = require("@lib_helpers/server/api")
local Geometry = require("./geometry")
local Util = require("./util")
local readRule = require("./rule")

local function settings()
	return require("./settings")
end

local Network = {}

local FRONT, BACK = 1, 2
Network.FRONT, Network.BACK = FRONT, BACK

local SIDE_OF = { front = FRONT, back = BACK }

-- the branch input of a mount's Front and Back
Network.BRANCH_FIELD = { "forwardBranch", "backwardBranch" }

local report = Helpers.logger()

-- A field value as a number: integer fields read as the integer type.
function Network.num(v): number?
	if type(v) == "number" then
		return v
	end
	if v == nil then
		return nil
	end
	local ok, r = pcall(integer.tonumber, v)
	return if ok then r else nil
end

-- The direction along rail L of a follower leaving mount M through side: +1 when L runs
-- from that end.
function Network.away(L, M, side: number): number
	return if L.a == M and L.as == side then 1 else -1
end

-- A branch index for the junction at mount M's side: whole, and from 0 to its last
-- branch. Anything that isn't a number gives 0.
function Network.clampBranch(M, side: number, index: number?): number
	return Network.clampIndex(index, #M.sides[side])
end

-- index as a branch of a side with count rails: whole, from 0 to the last branch.
function Network.clampIndex(index: number?, count: number): number
	local i = Network.num(index) or 0
	if i ~= i then
		i = 0
	end
	return math.clamp(math.floor(i), 0, math.max(0, count - 1))
end

-- the network in use, and the build in progress
local net = nil
local build = nil
-- a fresh load builds at once, even when the signals' module kept its state
local wanted = true
local version = 0
-- what the wanted build changes: every part (unknown), or the ids of the parts of the
-- network in use that it changes
local changesAll = true
local changedParts = {}

-- the sweep: an index into net.mountList, and when the current pass started
local sweepAt, sweepStarted = 1, -math.huge

-- called with a network that replaced another (trains re-place their followers)
local listener = nil

-- A build that failed is tried again after this long, so an error that keeps coming back
-- doesn't run every tick.
local RETRY_SECONDS = 1
local retryAt = -math.huge
-- the last failure logged since a build worked, to log each one once
local failure = nil

local function empty()
	return {
		version = version,
		mounts = {},
		mountList = {},
		links = {},
		blocks = {},
		cells = {},
		crossings = {},
		colorConflicts = {},
		parts = 0,
		signals = {},
		sigBlock = {},
		sigErr = {},
	}
end

-- Whether component c is a rail mount (plain or powered).
function Network.isMount(c): boolean
	local name = Helpers.typeName(c)
	return type(name) == "string" and string.find(name, "RailMount", 1, true) ~= nil
end

-- The rails at c's link ports: { side, other mount, other side } each. A mount's
-- outputWires list the links at both its ports, whichever end they were drawn from;
-- inputWires are read too in case a link shows up there. The build drops duplicates.
local function linkWires(c): { any }
	local out = {}
	for _, w in c.outputWires do
		local s = SIDE_OF[w.output.name]
		if s then
			local t = w.target
			local ts = t and SIDE_OF[w.input.name]
			if ts then
				table.insert(out, { s, t, ts })
			end
		end
	end
	for _, w in c.inputWires do
		local s = SIDE_OF[w.input.name]
		if s then
			local t = w.source
			local ts = t and SIDE_OF[w.output.name]
			if ts then
				table.insert(out, { s, t, ts })
			end
		end
	end
	return out
end

-- How many rails leave mount component c's side, read from its wires: for a mount the
-- network doesn't have yet.
function Network.railCount(c, side: number): number
	local ok, list = pcall(linkWires, c)
	if not ok then
		return 0
	end
	local seen, count = {}, 0
	for _, w in list do
		if w[1] == side then
			local other = seen[w[2]]
			if not other then
				other = {}
				seen[w[2]] = other
			end
			if not other[w[3]] then
				other[w[3]] = true
				count += 1
			end
		end
	end
	return count
end

local function cellKey(cx: number, cy: number): number
	return (cx + 32768) * 65536 + (cy + 32768)
end

-- Adds each rail of links to every cell of side cell units within pad units of one of its
-- segments, in cells (cell key -> rails). pace, when given, is called after each rail.
local function indexCells(links, pad: number, cell: number, cells, pace)
	for _, L in links do
		local px, py = L.px, L.py
		local mark = {}
		for i = 1, math.max(1, #px - 1) do
			local j = math.min(i + 1, #px)
			local x0 = math.floor((math.min(px[i], px[j]) - pad) / cell)
			local x1 = math.floor((math.max(px[i], px[j]) + pad) / cell)
			local y0 = math.floor((math.min(py[i], py[j]) - pad) / cell)
			local y1 = math.floor((math.max(py[i], py[j]) + pad) / cell)
			for cx = x0, x1 do
				for cy = y0, y1 do
					local k = cellKey(cx, cy)
					if not mark[k] then
						mark[k] = true
						local list = cells[k]
						if not list then
							list = {}
							cells[k] = list
						end
						table.insert(list, L)
					end
				end
			end
		end
		if pace then
			pace()
		end
	end
	return cells
end

-- Pairs of rails whose trains would touch, so they share a block (as Factorio and
-- Satisfactory do: "When 2 rails pieces overlap each other then they are forced to be in
-- the same rail block", https://forums.factorio.com/116415; "Rails which touch or clip
-- through other rails will be considered part of the same block",
-- https://satisfactory.wiki.gg/wiki/Block_Signal). Two rails touch where their center
-- lines, seen from above, come closer than the clearance (S.clearanceStuds, scaled by the
-- two rails' mounts) at heights no more than S.crossingHeight apart: flat crossings, rails
-- side by side, and rails that meet or part without a mount. Rails that share a mount
-- don't count, since the mount already joins them, and nor do two points the track joins
-- within twice the clearance: that is one line of track running on through a short rail.
--
-- links are rail records with ids, end mounts a and b (with scale and sides), and the
-- sampled curve px, py, pz, cum, len. cells is the spatial index of stage 5, or nil to build
-- one here. pace, when given, is called after each segment. Returns one record per pair,
-- ordered by rail ids: { a, b, x, y, gap, crossing }, where (x, y) is the nearest point on
-- rail a, gap the distance there, and crossing whether the center lines cross.
function Network.touching(links, S, cells, pace): { any }
	local clear = S.clearanceStuds * 10
	local high = S.crossingHeight
	local cell = S.cellUnits
	if not cells then
		cells = indexCells(links, clear, cell, {}, nil)
	end
	local function shares(L, K): boolean
		return L.a == K.a or L.a == K.b or L.b == K.a or L.b == K.b
	end
	-- the track distance from each mount to the mounts within 2 * clear of it
	local reach = {}
	local function within(M)
		local got = reach[M]
		if got then
			return got
		end
		got = { [M] = 0 }
		local open = { M }
		while #open > 0 do
			-- the nearest open mount (few mounts lie this close)
			local bi = 1
			for i = 2, #open do
				if got[open[i]] < got[open[bi]] then
					bi = i
				end
			end
			local N = table.remove(open, bi)
			local d = got[N]
			for side = 1, 2 do
				for _, R in N.sides[side] do
					local O = if R.a == N then R.b else R.a
					local e = d + R.len
					if e <= 2 * clear and (got[O] == nil or e < got[O]) then
						if got[O] == nil then
							table.insert(open, O)
						end
						got[O] = e
					end
				end
			end
		end
		reach[M] = got
		return got
	end
	-- whether the track joins point s of rail L and point r of rail K within limit
	local function joined(L, s: number, K, r: number, limit: number): boolean
		for _, e in { { L.a, s }, { L.b, L.len - s } } do
			for _, f in { { K.a, r }, { K.b, K.len - r } } do
				local near = e[2] + f[2]
				if near < limit then
					local d = within(e[1])[f[1]]
					if d and near + d < limit then
						return true
					end
				end
			end
		end
		return false
	end
	local best = {}
	local found = {}
	for _, L in links do
		local px, py, pz, cum = L.px, L.py, L.pz, L.cum
		for i = 1, #px - 1 do
			local ax, ay, bx, by = px[i], py[i], px[i + 1], py[i + 1]
			local lx, hx = math.min(ax, bx), math.max(ax, bx)
			local ly, hy = math.min(ay, by), math.max(ay, by)
			local cands = {}
			for cx = math.floor((lx - clear) / cell), math.floor((hx + clear) / cell) do
				for cy = math.floor((ly - clear) / cell), math.floor((hy + clear) / cell) do
					for _, K in cells[cellKey(cx, cy)] or {} do
						cands[K] = true
					end
				end
			end
			for K in cands do
				if K.id > L.id and not shares(L, K) then
					local cl = clear * (L.a.scale + K.a.scale) / 2
					local hz = high * math.min(L.a.scale, K.a.scale)
					local kx, ky, kz, kc = K.px, K.py, K.pz, K.cum
					local key = L.id * 65536 + K.id
					for j = 1, #kx - 1 do
						local cx, cy, dx, dy = kx[j], ky[j], kx[j + 1], ky[j + 1]
						if
							math.max(cx, dx) > lx - cl
							and math.min(cx, dx) < hx + cl
							and math.max(cy, dy) > ly - cl
							and math.min(cy, dy) < hy + cl
						then
							local d, t, u = Geometry.gap(ax, ay, bx, by, cx, cy, dx, dy)
							local rec = best[key]
							if d < cl and (rec == nil or d < rec.gap) then
								local zl = pz[i] + (pz[i + 1] - pz[i]) * t
								local zk = kz[j] + (kz[j + 1] - kz[j]) * u
								local s = cum[i] + (cum[i + 1] - cum[i]) * t
								local r = kc[j] + (kc[j + 1] - kc[j]) * u
								if math.abs(zl - zk) <= hz and not joined(L, s, K, r, 2 * cl) then
									if not rec then
										rec = { a = L, b = K }
										best[key] = rec
										table.insert(found, rec)
									end
									rec.x, rec.y = ax + (bx - ax) * t, ay + (by - ay) * t
									rec.gap, rec.crossing = d, d == 0
								end
							end
						end
					end
				end
			end
			if pace then
				pace()
			end
		end
	end
	table.sort(found, function(p, q)
		if p.a.id ~= q.a.id then
			return p.a.id < q.a.id
		end
		return p.b.id < q.b.id
	end)
	return found
end

-- The build, as a function run in a coroutine: pace() yields when the slice is used up.
-- signals is the list of signal records in the order they were placed, so ids, colors, and
-- which of two signals on one side counts don't change from one build to the next.
local function runBuild(b, signals, pace)
	local new = b.net
	local S = settings()
	local seq = 0
	local function mountOf(c)
		local M = new.mounts[c]
		if M then
			return M
		end
		local brick = c.brick
		local grid = brick.grid
		local p = brick.position
		local wp = grid:ToWorld(Vector3(p.x, p.y, p.z))
		local railAngle = Util.field(c, "railAngle")
		local fx, fy, ok = Geometry.heading(brick, railAngle)
		local pc, ps = Geometry.slope(railAngle)
		seq += 1
		M = {
			id = seq,
			c = c,
			brick = brick,
			x = wp.x,
			y = wp.y,
			z = wp.z,
			fx = fx,
			fy = fy,
			-- the cosine and sine of the rail axis's pitch
			pc = pc,
			ps = ps,
			upright = ok,
			pos = p,
			orientation = brick.orientation,
			railAngle = railAngle,
			sides = { {}, {} },
			sig = {},
			wires = nil,
			powered = string.find(c.type.name, "Powered", 1, true) ~= nil,
			scale = Geometry.scaleOf(brick),
		}
		new.mounts[c] = M
		table.insert(new.mountList, M)
		return M
	end

	b.stage = 1
	-- 1. every mount reachable from a signal's mount
	local queue, head = {}, 1
	for _, s in signals do
		if s.mount and s.mount.alive and s.c.alive then
			local M = mountOf(s.mount)
			if not M.queued then
				M.queued = true
				table.insert(queue, M)
			end
		end
	end
	local seen = {}
	while head <= #queue do
		local M = queue[head]
		head += 1
		-- a mount removed since it was queued has no rails; the sweep finds that it changed
		M.wires = if M.c.alive then linkWires(M.c) else {}
		for _, w in M.wires do
			local t = w[2]
			if t.alive then
				local N = mountOf(t)
				if not N.queued then
					N.queued = true
					table.insert(queue, N)
				end
				local a, as, bm, bs = M, w[1], N, w[3]
				if bm.id < a.id or (bm.id == a.id and bs < as) then
					a, as, bm, bs = bm, bs, a, as
				end
				local key = a.id * 8 + as * 2 + bs
				local row = seen[key]
				if not row then
					row = {}
					seen[key] = row
				end
				if not row[bm.id] then
					row[bm.id] = true
					table.insert(
						new.links,
						{ id = #new.links + 1, a = a, as = as, b = bm, bs = bs }
					)
				end
			end
			pace()
		end
		pace()
	end

	b.stage = 2
	-- 2. each rail's curve, and the rails at each side of a mount
	local step = S.sampleUnits
	for _, L in new.links do
		local a, bm = L.a, L.b
		-- leaving a through its Front heads along +X; through its Back, along -X
		local sa = if L.as == FRONT then 1 else -1
		-- arriving at b through its Back means heading along +X there
		local sb = if L.bs == BACK then 1 else -1
		L.px, L.py, L.pz, L.cum, L.len = Geometry.curve(
			a.x,
			a.y,
			a.z,
			a.fx * a.pc * sa,
			a.fy * a.pc * sa,
			bm.x,
			bm.y,
			bm.z,
			bm.fx * bm.pc * sb,
			bm.fy * bm.pc * sb,
			step,
			a.ps * sa,
			bm.ps * sb
		)
		table.insert(a.sides[L.as], L)
		table.insert(bm.sides[L.bs], L)
		pace()
	end

	b.stage = 3
	-- 3. branch order: left to right as a follower leaving the side sees it
	for _, M in new.mountList do
		for side = FRONT, BACK do
			local list = M.sides[side]
			if #list > 1 then
				local s = if side == FRONT then 1 else -1
				local dx, dy = M.fx * s, M.fy * s
				local angle = {}
				for _, L in list do
					local o = if L.a == M and L.as == side then L.b else L.a
					angle[L] = Geometry.branchAngle(M.x, M.y, dx, dy, o.x, o.y)
				end
				table.sort(list, function(p, q)
					if angle[p] ~= angle[q] then
						return angle[p] < angle[q]
					end
					return p.id < q.id
				end)
			end
		end
		pace()
	end

	b.stage = 4
	-- 4. signals on their mounts: the first placed keeps a side
	for _, s in signals do
		local c = s.c
		local M = s.mount and new.mounts[s.mount]
		if M and s.side and c.alive then
			if M.sig[s.side] and M.sig[s.side] ~= s then
				new.sigErr[s] = "Another signal is already wired to this side of the rail mount."
			else
				M.sig[s.side] = s
				new.signals[c] = s
			end
		end
		pace()
	end

	b.stage = 5
	-- 5. the spatial index of rail segments: every cell within snap of a segment
	indexCells(new.links, S.snapUnits, S.cellUnits, new.cells, pace)

	b.stage = 6
	-- 6. touching rails: rails with no mount between them that come close enough for
	-- their trains to touch (see Network.touching)
	new.crossings = Network.touching(new.links, S, new.cells, pace)

	b.stage = 7
	-- 7. blocks: union the rails each mount joins, and touching rails
	local find, union = Util.unionFind()
	for _, M in new.mountList do
		local f, k = M.sides[FRONT], M.sides[BACK]
		for i = 2, #f do
			union(f[1], f[i])
		end
		for i = 2, #k do
			union(k[1], k[i])
		end
		if not (M.sig[FRONT] or M.sig[BACK]) and f[1] and k[1] then
			union(f[1], k[1])
		end
		pace()
	end
	for _, c in new.crossings do
		union(c.a, c.b)
		pace()
	end
	-- parts: the rails joined through any mount, signal or not, or by touching
	local top, join = Util.unionFind()
	for _, L in new.links do
		join(L, find(L))
	end
	for _, M in new.mountList do
		local f, k = M.sides[FRONT][1], M.sides[BACK][1]
		if f and k then
			join(f, k)
		end
		pace()
	end
	local partOf = {}
	local byRoot = {}
	for _, L in new.links do
		local r = find(L)
		local B = byRoot[r]
		if not B then
			B = {
				id = #new.blocks + 1,
				links = {},
				mounts = {},
				signals = {},
				near = {},
				scale = L.a.scale,
			}
			byRoot[r] = B
			table.insert(new.blocks, B)
		end
		local pr = top(L)
		local part = partOf[pr]
		if not part then
			new.parts += 1
			part = new.parts
			partOf[pr] = part
		end
		B.part = part
		L.block = B
		table.insert(B.links, L)
		pace()
	end
	for _, M in new.mountList do
		local f, k = M.sides[FRONT][1], M.sides[BACK][1]
		M.block = (f and f.block) or (k and k.block)
		-- The color a mount shows: a rail takes its link wire's source mount's color, and
		-- Luau can't tell which end a link was drawn from. Front-to-Back links count as
		-- drawn from the Front; Front-to-Front and Back-to-Back links could be from either
		-- end. The mount shows its Front rails' block first; one that may be the source of
		-- rails in two blocks is a conflict, and one that can be the source of none keeps
		-- its color.
		local color, other = nil, nil
		for _, L in M.sides[FRONT] do
			color = color or L.block
			if L.block ~= color then
				other = L.block
			end
		end
		for _, L in M.sides[BACK] do
			if L.as == BACK and L.bs == BACK then
				color = color or L.block
				if L.block ~= color then
					other = L.block
				end
			end
		end
		M.colorBlock = color
		if other then
			table.insert(new.colorConflicts, M)
		end
		if not M.block then
			M.block = color
		end
		for side = FRONT, BACK do
			local s = M.sig[side]
			local first = M.sides[side][1]
			if s then
				new.sigBlock[s] = first and first.block
				if first then
					table.insert(first.block.signals, s)
				end
			end
		end
		if f and k and f.block ~= k.block then
			f.block.near[k.block] = true
			k.block.near[f.block] = true
		end
		if M.block then
			table.insert(M.block.mounts, M)
			M.part = M.block.part
		end
		pace()
	end

	b.stage = 8
	-- 8. colors: the lowest palette entry no neighboring block uses
	local palette = S.palette
	for _, B in new.blocks do
		local used = {}
		for N in B.near do
			if N.color then
				used[N.color] = true
			end
		end
		local pick = 1 + (B.id - 1) % #palette
		for i = 1, #palette do
			if not used[i] then
				pick = i
				break
			end
		end
		B.color = pick
		pace()
	end

	b.done = true
end

-- Builds a network from signals at once, leaving the one in use alone (for the tests).
function Network.buildNow(signals)
	local b = { net = empty(), done = false }
	runBuild(b, signals, function() end)
	return b.net
end

-- The rails within snap units of (x, y), from the spatial index.
function Network.near(n, x, y): { any }?
	local cell = settings().cellUnits
	return n.cells[cellKey(math.floor(x / cell), math.floor(y / cell))]
end

-- The block whose color mount M shows (see the build's blocks stage), or nil when the
-- mount is the source of no rails and keeps its color.
function Network.mountBlock(M)
	return M.colorBlock
end

-- The RGB bytes of block B's color.
function Network.colorOf(B): (number, number, number)
	local c = settings().palette[B.color]
	return c[1], c[2], c[3]
end

-- Marks the part mount component c is in, and the parts its rails lead to, as changed.
local function markMount(c)
	local M = net and net.mounts[c]
	if M then
		if M.part then
			changedParts[M.part] = true
		end
	end
	-- rails the network in use doesn't have yet lead from a new mount into a known part
	pcall(function()
		for _, w in linkWires(c) do
			local N = net and net.mounts[w[2]]
			if N and N.part then
				changedParts[N.part] = true
			end
		end
	end)
end

-- Asks for a new build of the network. mounts lists the mount components the change is
-- at; without it, the change may be anywhere. A mount the network in use doesn't know
-- (one no signal's track reaches) changes no part of it.
function Network.invalidate(mounts: { any }?)
	wanted = true
	if not net or mounts == nil then
		changesAll = true
		return
	end
	for _, c in mounts do
		markMount(c)
	end
end

-- Whether a build is wanted or running.
function Network.pending(): boolean
	return wanted or build ~= nil
end

-- Whether a wanted or running build changes part p of the network in use: trains there
-- take no new reservations meanwhile.
function Network.pendingAt(p: number?): boolean
	if not (wanted or build ~= nil) then
		return false
	end
	return changesAll or p == nil or changedParts[p] == true
end

function Network.current()
	return net
end

-- Runs fn() with n as the network in use, then puts the real one back (for the in-game
-- tests: fn must not yield).
function Network.withNetwork(n, fn)
	local real = net
	net = n
	local ok, err = pcall(fn)
	net = real
	if not ok then
		error(err, 0)
	end
end

-- Calls fn(network) when a new network is in use, in place of the function set before: a
-- reload of server.luau sets it again.
function Network.onReplaced(fn)
	listener = fn
end

-- the mounts whose colors still need writing, after a build
local paintQueue, paintAt = {}, 1

-- Runs the build until deadline, over signals (the signal records, in the order they were
-- placed); returns true when there was work to do.
function Network.step(deadline: number, signals): boolean
	if not build then
		if not wanted or os.clock() < retryAt then
			return false
		end
		wanted = false
		local b = { net = empty(), done = false, err = nil }
		b.co = coroutine.create(function()
			runBuild(b, signals, function()
				if os.clock() > b.deadline then
					coroutine.yield()
				end
			end)
		end)
		b.started = os.clock()
		b.spent = 0
		build = b
	end
	local b = build
	b.deadline = deadline
	local t0 = os.clock()
	local stage = b.stage
	local ok, err = coroutine.resume(b.co)
	local spent = os.clock() - t0
	b.spent += spent
	if spent > (b.maxSlice or 0) then
		b.maxSlice, b.maxStage = spent, stage
	end
	b.slices = (b.slices or 0) + 1
	if not ok then
		-- the changes it was for are still to be built, so trains there keep waiting
		build = nil
		wanted = true
		retryAt = os.clock() + RETRY_SECONDS
		local text = tostring(err)
		if text ~= failure then
			failure = text
			report("the rail network build failed, and will be tried again: " .. text)
		end
		return true
	end
	if b.done then
		build = nil
		failure = nil
		if wanted then
			-- something changed while it ran: build again
			return true
		end
		version += 1
		b.net.version = version
		b.net.buildSeconds = b.spent
		b.net.buildSlices = b.slices
		b.net.maxSlice, b.net.maxStage = b.maxSlice or 0, b.maxStage or 0
		net = b.net
		changesAll = false
		changedParts = {}
		sweepAt, sweepStarted = 1, os.clock()
		paintQueue, paintAt = net.mountList, 1
		if listener then
			listener(net)
		end
	end
	return true
end

-- whether the mod colors mounts: the Train Settings rule's Color Rails by Block, unless
-- Network.setColoring changed it
local coloring: boolean? = nil
-- whether it colored them at the last paint, to paint every mount again once it turns on
local painted = false

function Network.setColoring(on: boolean?)
	coloring = on
end

function Network.coloring(): boolean
	if coloring ~= nil then
		return coloring
	end
	return readRule().colorRails == true
end

-- Writes block colors onto mounts until deadline; returns true when there was work.
function Network.paint(deadline: number): boolean
	local on = Network.coloring()
	if on and not painted and net then
		-- paint every mount again
		paintQueue, paintAt = net.mountList, 1
	end
	painted = on
	if paintAt > #paintQueue or not on then
		return false
	end
	while paintAt <= #paintQueue and os.clock() < deadline do
		local M = paintQueue[paintAt]
		paintAt += 1
		local B = Network.mountBlock(M)
		if B and M.brick.alive then
			local r, g, bl = Network.colorOf(B)
			local c = M.brick.color
			if c.r ~= r or c.g ~= g or c.b ~= bl then
				Util.write(M.brick, "color", ByteColor(r, g, bl, 255))
			end
		end
	end
	return true
end

-- Whether mount record M still matches the world.
local function unchanged(M): boolean
	local c = M.c
	if not c.alive or not M.brick.alive then
		return false
	end
	local p = M.brick.position
	local q = M.pos
	if p.x ~= q.x or p.y ~= q.y or p.z ~= q.z or M.brick.orientation ~= M.orientation then
		return false
	end
	-- a Rail Angle change turns the rails' ends
	if Util.field(c, "railAngle") ~= M.railAngle then
		return false
	end
	local w = linkWires(c)
	local old = M.wires
	if #w ~= #old then
		return false
	end
	for i, e in w do
		local o = old[i]
		if e[1] ~= o[1] or e[2] ~= o[2] or e[3] ~= o[3] then
			return false
		end
	end
	return true
end

-- Checks known mounts for changes until deadline; returns true when there was work.
function Network.sweep(deadline: number): boolean
	if not net or build or wanted then
		return false
	end
	local list = net.mountList
	if sweepAt > #list then
		if os.clock() - sweepStarted < settings().sweepSeconds then
			return false
		end
		sweepAt, sweepStarted = 1, os.clock()
	end
	-- a round spreads over the sweep time, so a big network costs a little every tick
	local perTick = #list * Util.tickSeconds() / settings().sweepSeconds
	local stop = sweepAt + math.max(16, math.ceil(perTick))
	while sweepAt <= #list and sweepAt < stop and os.clock() < deadline do
		local M = list[sweepAt]
		sweepAt += 1
		if not unchanged(M) then
			wanted = true
			markMount(M.c)
			return true
		end
	end
	return sweepAt <= #list
end

-- Network state for tests and the debug API.
function Network.stats()
	local b = build
	return {
		version = version,
		pending = Network.pending(),
		mounts = net and #net.mountList or 0,
		links = net and #net.links or 0,
		blocks = net and #net.blocks or 0,
		buildSeconds = net and net.buildSeconds or 0,
		buildSlices = net and net.buildSlices or 0,
		crossings = net and #net.crossings or 0,
		parts = net and net.parts or 0,
		colorConflicts = net and #net.colorConflicts or 0,
		maxSliceSeconds = net and net.maxSlice or 0,
		maxSliceStage = net and net.maxStage or 0,
		building = b ~= nil,
	}
end

return Network
