--!nonstrict
-- train_signals' reservation tests, on small synthetic networks shaped like network.luau's:
-- which blocks a train reserves past a signal, which it lets go of, who keeps a block when
-- trains share it, which junctions lock, and which junctions Branch Up and Branch Down may
-- step. Each test puts the mod's holds and locks back as they were.

local Geometry = require("../geometry")
local Control = require("../control")
local Speed = require("../speed")

local FRONT, BACK = 1, 2
local STEP = 400

-- Networks ------------------------------------------------------------------------------

local function newNet()
	return { mounts = {}, mountList = {}, links = {}, blocks = {}, parts = 0 }
end

-- A mount at (x, y) whose Front heads along +X. Its component is a plain table with the
-- two branch fields; c lets two networks share a mount's component, as a rebuild does.
local function mount(n, x: number, y: number, c)
	local M = {
		id = #n.mountList + 1,
		c = c or { forwardBranch = 0, backwardBranch = 0 },
		x = x,
		y = y,
		z = 0,
		fx = 1,
		fy = 0,
		sides = { {}, {} },
		sig = {},
	}
	table.insert(n.mountList, M)
	n.mounts[M.c] = M
	return M
end

-- A rail from a's Front to b's Back, with its sampled curve.
local function link(n, a, b)
	local L = { id = #n.links + 1, a = a, as = FRONT, b = b, bs = BACK }
	L.px, L.py, L.pz, L.cum, L.len = Geometry.curve(a.x, a.y, 0, 1, 0, b.x, b.y, 0, 1, 0, 20)
	table.insert(n.links, L)
	table.insert(a.sides[FRONT], L)
	table.insert(b.sides[BACK], L)
	return L
end

-- A signal guarding mount M's Front.
local function signal(M, chain: boolean?)
	local s = { chain = chain == true, forceRed = false }
	M.sig[FRONT] = s
	return s
end

-- Sorts branches and splits blocks and parts the way network.luau does; same lists pairs
-- of rails that share a block anyway (a flat crossing).
local function finish(n, same)
	for _, M in n.mountList do
		for side = FRONT, BACK do
			local list = M.sides[side]
			if #list > 1 then
				local sgn = if side == FRONT then 1 else -1
				local angle = {}
				for _, L in list do
					local o = if L.a == M and L.as == side then L.b else L.a
					angle[L] = Geometry.branchAngle(M.x, M.y, M.fx * sgn, M.fy * sgn, o.x, o.y)
				end
				table.sort(list, function(p, q)
					if angle[p] ~= angle[q] then
						return angle[p] < angle[q]
					end
					return p.id < q.id
				end)
			end
		end
	end
	local parent = {}
	local function find(L)
		while parent[L] do
			L = parent[L]
		end
		return L
	end
	local function union(p, q)
		local rp, rq = find(p), find(q)
		if rp ~= rq then
			if rp.id < rq.id then
				parent[rq] = rp
			else
				parent[rp] = rq
			end
		end
	end
	for _, M in n.mountList do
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
	end
	for _, pair in same or {} do
		union(pair[1], pair[2])
	end
	n.blocks = {}
	local byRoot = {}
	for _, L in n.links do
		local r = find(L)
		local B = byRoot[r]
		if not B then
			B = { id = #n.blocks + 1, links = {}, mounts = {}, signals = {}, part = 1 }
			byRoot[r] = B
			table.insert(n.blocks, B)
		end
		L.block = B
		table.insert(B.links, L)
	end
	n.parts = 1
	return n
end

-- Trains ---------------------------------------------------------------------------------

local seq = 1000000

-- A test train with a follower at each { rail, units along it, direction } spot.
local function train(n, spots)
	seq += 1
	local T =
		{ id = seq, held = {}, been = {}, walks = {}, version = 0, passages = {}, followers = {} }
	for _, p in spots do
		local L, s = p[1], p[2]
		local i = math.max(1, math.min(#L.px, math.floor(s / 20) + 1))
		table.insert(T.followers, {
			link = L,
			s = s,
			seg = math.min(i, #L.px - 1),
			dir = p[3] or 1,
			net = n,
			c = { alive = true },
			scale = 1,
			x = L.px[i],
			y = L.py[i],
			z = 0,
		})
	end
	return T
end

-- A train of two motor followers 20 studs apart, the front one at x along +X, on cars the
-- test can move and lift: follower i's grid is at its .at. Sent to Station "A".
local function car(n, x: number)
	local spots = {}
	for _, fx in { x, x - 200 } do
		local i = math.floor(fx / STEP) + 1
		table.insert(spots, { n.links[i], fx - (i - 1) * STEP })
	end
	local T = train(n, spots)
	for _, F in T.followers do
		F.kind, F.brick, F.localPos = "motor", { orientation = 0 }, Vector3(0, 0, 0)
		F.c.attached, F.c.speed, F.c.canDecreaseSpeed = true, 10, true
		F.grid = {
			at = Vector3(F.x, F.y, 0),
			ToWorld = function(self)
				return self.at
			end,
			ToWorldVector = function(_, v)
				return v
			end,
		}
	end
	T.managed, T.station = true, "A"
	return T
end

local function moveTo(T, x: number)
	T.followers[1].grid.at = Vector3(x, 0, 0)
	T.followers[2].grid.at = Vector3(x - 200, 0, 0)
end

-- Records that every follower of T has been in block B.
local function beenIn(T, B)
	local set = {}
	for _, F in T.followers do
		set[F] = true
	end
	T.been[B] = set
end

-- The blocks T's followers stand in.
local function occOf(T)
	local occ = {}
	for _, F in T.followers do
		occ[F.link.block] = true
	end
	return occ
end

-- Runs fn(...) with the route hook off and the mod's holds and locks put back after.
local function isolated(fn)
	local snap = Control.snapshot()
	Control.restore({ holders = {}, locks = {}, list = {}, wants = {} })
	local hook = Control.routeHook
	Control.routeHook = nil
	local ok, err = pcall(fn)
	Control.routeHook = hook
	Control.restore(snap)
	if not ok then
		error(err, 0)
	end
end

-- Holds blocks for T as a reservation does: hold each, then lock the path from (M, side).
local function reserve(T, steps, choices)
	for _, st in steps do
		if not T.held[st.B] then
			Control.hold(T, st.B, "reserve")
		end
	end
	Control.lockPath(T, steps[1].M, steps[1].side, choices)
end

local function heldIds(T, n)
	local out = {}
	for _, B in n.blocks do
		if T.held[B] then
			table.insert(out, B.id)
		end
	end
	return table.concat(out, ",")
end

-- Layouts -------------------------------------------------------------------------------

-- A chain over three junction blocks, about 300 studs long in all: mounts 1 to 10 along
-- +X. Chain Signals at 1, 3, and 5, a Rail Signal at 7 and 9, so the chain past 1 is
-- blocks 1 (rails 1-2), 2 (3-4), 3 (5-6), and 4 (7-8), the block past the Rail Signal.
local function chainLine()
	local n = newNet()
	local ms = {}
	for i = 1, 10 do
		ms[i] = mount(n, (i - 1) * STEP, 0)
		if i > 1 then
			link(n, ms[i - 1], ms[i])
		end
	end
	signal(ms[1], true)
	signal(ms[3], true)
	signal(ms[5], true)
	signal(ms[7])
	signal(ms[9])
	return finish(n), ms
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("reservations: planFrom", function()
		local n, ms = chainLine()
		local B = n.blocks
		local cases = {
			{
				name = "reserves a whole chain to the block past the next Rail Signal",
				from = 1,
				want = "1,2,3,4",
			},
			{ name = "reserves the one block past a Rail Signal", from = 7, want = "4" },
			{
				name = "reserves nothing when a block of the chain is held",
				from = 1,
				heldBy = 3,
				want = nil,
			},
			{
				name = "reserves nothing when the exit is occupied",
				from = 1,
				standIn = 4,
				want = nil,
			},
			{
				name = "reserves nothing past a Force Red Chain Signal",
				from = 1,
				red = 5,
				want = nil,
			},
			{
				name = "reserves nothing past a Rail Signal another mod's check holds",
				from = 1,
				hold = 7,
				want = nil,
			},
			{
				name = "counts the blocks it holds itself as free",
				from = 1,
				own = 2,
				want = "1,2,3,4",
			},
		}
		for _, case in cases do
			it(case.name, function()
				isolated(function()
					local me = train(n, { { n.links[9], 10 } })
					local other = nil
					if case.heldBy then
						other = train(n, { { n.links[9], 10 } })
						Control.hold(other, B[case.heldBy], "reserve")
					end
					if case.standIn then
						other = train(n, { { B[case.standIn].links[1], 100 } })
					end
					if case.own then
						Control.hold(me, B[case.own], "reserve")
					end
					if case.red then
						ms[case.red].sig[FRONT].forceRed = true
					end
					if case.hold then
						ms[case.hold].sig[FRONT].hold = true
					end
					Control.occupancy({ me, other }, n)
					local steps = Control.planFrom(me, ms[case.from], FRONT)
					if case.red then
						ms[case.red].sig[FRONT].forceRed = false
					end
					if case.hold then
						ms[case.hold].sig[FRONT].hold = nil
					end
					if case.want == nil then
						expect(steps).toBeNil()
					else
						local ids = {}
						for _, st in steps do
							table.insert(ids, st.B.id)
						end
						expect(table.concat(ids, ",")).toBe(case.want)
					end
				end)
			end)
		end
	end)

	describe("reservations: a train waiting for a stop", function()
		local n, ms = chainLine()
		it("reserves nothing while every stop of its station is full", function()
			isolated(function()
				local me = train(n, { { n.links[9], 10 } })
				me.station, me.routeStatus = "Depot", "full"
				Control.occupancy({ me }, n)
				expect(Control.planFrom(me, ms[1], FRONT)).toBeNil()
				expect(Control.planFrom(me, ms[7], FRONT)).toBeNil()
			end)
		end)
		it("reserves no chain, only the block past a Rail Signal, while it searches", function()
			isolated(function()
				local me = train(n, { { n.links[9], 10 } })
				me.station, me.routeStatus = "Depot", "pending"
				Control.occupancy({ me }, n)
				expect(Control.planFrom(me, ms[1], FRONT)).toBeNil()
				expect(#Control.planFrom(me, ms[7], FRONT)).toBe(1)
			end)
		end)
		it("lets go of a chain reserved past the stop it learns of", function()
			isolated(function()
				local me = train(n, { { n.links[1], 10 } })
				Control.occupancy({ me }, n)
				me.occ = occOf(me)
				reserve(me, Control.planFrom(me, ms[1], FRONT), nil)
				expect(heldIds(me, n)).toBe("1,2,3,4")
				me.stopM, me.stopSide = ms[3], FRONT
				Control.letGoAhead(me, n)
				expect(heldIds(me, n)).toBe("1")
			end)
		end)
	end)

	describe("reservations: a train's stop", function()
		local n, ms = chainLine()
		local B = n.blocks
		local cases = {
			{
				name = "ends a chain at the block the stop is in",
				stop = 4,
				want = "1,2",
				exits = "1/1",
			},
			{
				name = "ends it at the block before a stop at a block's first mount",
				stop = 3,
				want = "1",
				exits = "1/1",
			},
			{
				name = "passes a stop facing the other way",
				stop = 4,
				side = BACK,
				exits = "0/1",
			},
		}
		for _, case in cases do
			it(case.name, function()
				isolated(function()
					local me = train(n, { { n.links[9], 10 } })
					me.stopM, me.stopSide = ms[case.stop], case.side or FRONT
					-- another train holds the block past the stop
					local other = train(n, { { n.links[9], 10 } })
					Control.hold(other, B[3], "reserve")
					Control.occupancy({ me, other }, n)
					local steps = Control.planFrom(me, ms[1], FRONT)
					local ids = {}
					for _, st in steps or {} do
						table.insert(ids, st.B.id)
					end
					local s = ms[1].sig[FRONT]
					s.mount, s.side = ms[1].c, FRONT
					local total, free = Control.chainExits(s, n, me)
					if case.want == nil then
						-- block 3 is held, so the whole chain can't be had
						expect(steps).toBeNil()
					else
						expect(table.concat(ids, ",")).toBe(case.want)
					end
					expect(`{free}/{total}`).toBe(case.exits)
				end)
			end)
		end
	end)

	-- a train on mounts 1 to 6 along +X with its front follower at x: kinds is a letter
	-- per follower from the front (m motor, f Rail Follower), speed the motors' Speed,
	-- and flipped the followers whose bricks face the other way. With signals, each rail
	-- is a block.
	local function firstSeen(kinds: string, speed: number, flipped, signals: boolean?)
		local n = newNet()
		local ms = {}
		for i = 1, 6 do
			ms[i] = mount(n, (i - 1) * STEP, 0)
			if i > 1 then
				link(n, ms[i - 1], ms[i])
			end
			if signals then
				signal(ms[i])
			end
		end
		finish(n)
		local spots = {}
		for i = 1, #kinds do
			local x = 1500 - (i - 1) * 300
			table.insert(spots, { n.links[x // STEP + 1], x % STEP })
		end
		local T = train(n, spots)
		for i, F in T.followers do
			local motor = string.sub(kinds, i, i) == "m"
			F.kind = if motor then "motor" else "free"
			F.brick = { orientation = Enum.Orientation.Z_Positive_0 }
			if flipped and flipped[i] then
				F.brick.orientation = Enum.Orientation.Z_Positive_180
			end
			F.c.attached = true
			if motor then
				F.c.speed, F.c.canDecreaseSpeed = speed, true
			end
			local at = Vector3(F.x, F.y, 0)
			F.localPos = Vector3(0, 0, 0)
			F.grid = {
				ToWorld = function()
					return at
				end,
				ToWorldVector = function(_, v)
					return v
				end,
			}
			F.s, F.dir, F.way = nil, nil, nil
		end
		return n, T
	end

	describe("a train first seen on the rails", function()
		local function ways(T): string
			local out = {}
			for _, F in T.followers do
				table.insert(out, F.way .. (if F.dir == F.way then "" else "!"))
			end
			return table.concat(out, " ")
		end
		local cases = {
			{ "runs the way its Motors drive", "mmf", 10, nil, "1 1 1" },
			{ "runs backward at a Speed below 0, cars and all", "mmf", -10, nil, "-1 -1 -1" },
			{ "runs one way with a follower built backward", "mff", 10, { [2] = true }, "1 1 1" },
			{
				"goes by a Motor at Speed 0, its engine's",
				"fmf",
				0,
				{ true, false, true },
				"1 1 1",
			},
			{ "goes by its first follower with no Motor", "fff", 0, { [3] = true }, "1 1 1" },
		}
		for _, case in cases do
			it(case[1], function()
				isolated(function()
					local n, T = firstSeen(case[2], case[3], case[4])
					Control.placeFollowers(T, n, { now = os.clock() })
					expect(ways(T)).toBe(case[5])
				end)
			end)
		end
		it("runs the way of its Motors' own Speed while the mod holds them at 0", function()
			isolated(function()
				local n, T = firstSeen("mmf", -10, nil)
				for _, F in T.followers do
					Speed.limitFollower(F, 0)
				end
				Control.placeFollowers(T, n, { now = os.clock() })
				expect(ways(T)).toBe("-1 -1 -1")
			end)
		end)
		it("turns around whole once its Motors are set the other way", function()
			isolated(function()
				local n, T = firstSeen("mmf", -10, nil)
				local ctx = { now = os.clock() }
				Control.placeFollowers(T, n, ctx)
				for _, F in T.followers do
					if F.kind == "motor" then
						F.c.speed = 10
					end
				end
				T.stillSince, T.ramp = ctx.now - 60, 0
				expect(Control.turnOf(T, ctx)).toBe("set")
				Control.turnAround(T, ctx, "set")
				expect(ways(T)).toBe("1 1 1")
			end)
		end)
		it("keeps the way of a train that gets a new car", function()
			isolated(function()
				local n, T = firstSeen("mff", 10, { [3] = true })
				local tail = table.remove(T.followers)
				Control.placeFollowers(T, n, { now = os.clock() })
				for _, F in T.followers do
					F.c.speed = 0
				end
				table.insert(T.followers, 1, tail)
				Control.placeFollowers(T, n, { now = os.clock() })
				expect(ways(T)).toBe("1 1 1")
			end)
		end)
	end)

	describe("the way of a train's cars", function()
		local function ways(T): string
			local out = {}
			for _, F in T.followers do
				table.insert(out, tostring(F.way))
			end
			return table.concat(out, " ")
		end
		local function look(T, n)
			local ctx = { now = os.clock() }
			Control.placeFollowers(T, n, ctx)
			return ctx
		end

		it("is one way once two trains are joined, whichever keeps its number", function()
			for _, carKeeps in { false, true } do
				isolated(function()
					-- a car built facing +X ahead of two Motors that drive along -X
					local n, loco = firstSeen("fmm", -10, nil, true)
					local lone = train(n, {})
					lone.followers = { table.remove(loco.followers, 1) }
					look(lone, n)
					look(loco, n)
					expect(ways(lone) .. ", " .. ways(loco)).toBe("1, -1 -1")
					-- each has reserved the block ahead of it
					local before, past = n.links[2].block, n.links[5].block
					Control.hold(lone, past, "reserve")
					Control.hold(loco, before, "reserve")
					local from, into = lone, loco
					if carKeeps then
						from, into = loco, lone
					end
					local all = table.clone(into.followers)
					for _, F in from.followers do
						table.insert(all, F)
					end
					into.followers = all
					Control.merged(from, into)
					expect(ways(into)).toBe("-1 -1 -1")
					expect(Control.holderOf(past)).toBeNil()
					expect(Control.holderOf(before) == into).toBe(true)
				end)
			end
		end)
		it("is one way once three trains are joined at once", function()
			isolated(function()
				-- the lone car, joined last, is the one headed the other way
				local n, all = firstSeen("fmm", -10, nil, true)
				local parts = {}
				for i, F in all.followers do
					parts[i] = train(n, {})
					parts[i].followers = { F }
					look(parts[i], n)
				end
				local lone, back, into = parts[1], parts[2], parts[3]
				local before, past = n.links[2].block, n.links[5].block
				Control.hold(lone, past, "reserve")
				Control.hold(into, before, "reserve")
				into.followers = all.followers
				Control.merged(back, into)
				expect(Control.holderOf(before) == into).toBe(true)
				Control.merged(lone, into)
				expect(ways(into)).toBe("-1 -1 -1")
				expect(Control.holderOf(past)).toBeNil()
				expect(Control.holderOf(before) == into).toBe(true)
				expect(look(into, n).realigned).toBe(false)
			end)
		end)
		it("stays that of the train that moves when it picks up a car", function()
			isolated(function()
				-- Motors at Speed 0 run by an engine, and a car whose Motor is set backward
				local n, T = firstSeen("mmm", 0)
				local all = T.followers
				all[3].c.speed = -10
				local lone = train(n, {})
				lone.followers = { all[3] }
				look(lone, n)
				T.followers = { all[1], all[2] }
				look(T, n)
				for _, F in T.followers do
					F.v = 200
				end
				T.followers = all
				Control.merged(lone, T)
				expect(ways(T)).toBe("1 1 1")
			end)
		end)
		it("is the nearest car's where the track doesn't lead to one", function()
			isolated(function()
				-- two branches of a junction side by side, with a car on each
				local n = newNet()
				local j = mount(n, 0, 0)
				local left, right = mount(n, STEP, -5), mount(n, STEP, 5)
				local a, b = link(n, j, left), link(n, j, right)
				finish(n)
				local T = train(n, { { a, 60, -1 }, { b, 40, 1 } })
				for _, F in T.followers do
					F.way, F.kind = F.dir, "free"
				end
				Control.alignWays(T, n, false)
				expect(ways(T)).toBe("-1 -1")
			end)
		end)
		it("is its new Motors' once a car on the rails gets them", function()
			isolated(function()
				local n, T = firstSeen("fmm", -10)
				local all = T.followers
				T.followers = { all[1] }
				expect(look(T, n).realigned).toBe(false)
				T.followers = all
				expect(look(T, n).realigned).toBe(true)
				expect(ways(T)).toBe("-1 -1 -1")
				expect(look(T, n).realigned).toBe(false)
			end)
		end)
		it("is its Motors' own once a loaded world gives their Speed back", function()
			isolated(function()
				local n, T = firstSeen("mmf", 0)
				look(T, n)
				expect(ways(T)).toBe("1 1 1")
				for _, F in T.followers do
					F.c.speed = if F.kind == "motor" then -10 else nil
				end
				Control.headAgain(T)
				expect(look(T, n).realigned).toBe(true)
				expect(ways(T)).toBe("-1 -1 -1")
			end)
		end)
		it("is that of the rest for a car that was off the rails", function()
			isolated(function()
				local n, T = firstSeen("mmf", -10)
				n.cells = setmetatable({}, {
					__index = function()
						return n.links
					end,
				})
				look(T, n)
				local grid = T.followers[3].grid
				local on = grid.ToWorld
				grid.ToWorld = function()
					return Vector3(900, 5000, 0)
				end
				expect(look(T, n).offRail).toBe(1)
				grid.ToWorld = on
				expect(look(T, n).offRail).toBe(0)
				expect(ways(T)).toBe("-1 -1 -1")
			end)
		end)
		it("stays the same on a rail that runs from its other end after a rebuild", function()
			isolated(function()
				local n, T = firstSeen("mmf", 10)
				look(T, n)
				local spots = {}
				for i, F in T.followers do
					spots[i] = F.s
				end
				-- the same mounts and rails, each rail from its Back end to its Front end
				local new = newNet()
				local js = {}
				for _, M in n.mountList do
					js[M.id] = mount(new, M.x, M.y, M.c)
				end
				for i, L in n.links do
					local a, b = js[L.b.id], js[L.a.id]
					local R = { id = i, a = a, as = BACK, b = b, bs = FRONT }
					R.px, R.py, R.pz, R.cum, R.len =
						Geometry.curve(a.x, a.y, 0, -1, 0, b.x, b.y, 0, -1, 0, 20)
					table.insert(new.links, R)
					table.insert(a.sides[BACK], R)
					table.insert(b.sides[FRONT], R)
				end
				finish(new)
				Control.replaced(new, { T })
				for i, F in T.followers do
					expect(math.abs(F.s - (F.link.len - spots[i])) < 0.01).toBe(true)
				end
				expect(look(T, new).realigned).toBe(false)
				for _, F in T.followers do
					expect(F.dir).toBe(-1)
					expect(F.back).toBe(0)
				end
				expect(ways(T)).toBe("-1 -1 -1")
			end)
		end)
		it("goes from car to car on a reversing loop", function()
			isolated(function()
				-- a stem to a junction whose two branches are the ends of one loop, and a
				-- train that leaves the loop by the stem: its last car still heads away from
				-- the junction, on the branch the loop starts with
				local n = newNet()
				local p, j, q = mount(n, 0, 0), mount(n, STEP, 0), mount(n, 2 * STEP, 0)
				local function rail(a, as: number, b, bs: number)
					local L = { id = #n.links + 1, a = a, as = as, b = b, bs = bs, len = 400 }
					L.block = { id = 1 }
					table.insert(n.links, L)
					table.insert(a.sides[as], L)
					table.insert(b.sides[bs], L)
					return L
				end
				local stem = rail(p, FRONT, j, BACK)
				local out, home = rail(j, FRONT, q, BACK), rail(j, FRONT, q, FRONT)
				local T = { followers = {} }
				for _, spot in { { stem, 300, -1, "motor" }, { home, 200, 1 }, { out, 300, -1 } } do
					table.insert(T.followers, {
						link = spot[1],
						s = spot[2],
						dir = spot[3],
						way = spot[3],
						kind = spot[4] or "free",
						net = n,
						c = { speed = 0 },
					})
				end
				Control.alignWays(T, n, false)
				expect(ways(T)).toBe("-1 -1 1")
			end)
		end)
	end)

	describe("what a train waits for", function()
		-- "what id" of Control.waitOf for a train refused the chain past mount 1, after
		-- setup(n, ms, me, other) with another train held off the line
		local function waits(setup): string
			local got = ""
			isolated(function()
				local n, ms = chainLine()
				local me = train(n, { { n.links[9], 10 } })
				local other = train(n, { { n.links[9], 200 } })
				other.held, me.limit = {}, { kind = "block" }
				Control.occupancy({ me, other }, n)
				setup(n, ms, me, other)
				expect(Control.planFrom(me, ms[1], FRONT)).toBeNil()
				local what, U = Control.waitOf(me)
				got = tostring(what)
					.. (if U == other then " other" elseif U ~= nil then ` {U}` else "")
			end)
			return got
		end
		it("is the train holding a block further along the chain", function()
			expect(waits(function(n, _, _, other)
				Control.hold(other, n.blocks[3], "reserve")
			end)).toBe("train other")
		end)
		it("is the train standing in a block nobody holds", function()
			expect(waits(function(n, _, me, other)
				local F = other.followers[1]
				F.link, F.s = n.blocks[2].links[1], 10
				Control.occupancy({ me, other }, n)
			end)).toBe("train other")
		end)
		it("is the train that has waited longer for the block", function()
			expect(waits(function(n, ms, me, other)
				local third = train(n, { { n.links[9], 10 } })
				Control.hold(third, n.blocks[1], "reserve")
				Control.planFrom(other, ms[1], FRONT)
				Control.release(third, n.blocks[1])
			end)).toBe("train other")
		end)
		it("is Force Red on a signal further along the chain", function()
			expect(waits(function(_, ms)
				ms[3].sig[FRONT].forceRed = true
			end)).toBe("red")
		end)
		it("is what another mod's signal says, or that signal", function()
			expect(waits(function(_, ms)
				ms[7].sig[FRONT].hold = "a free exit"
			end)).toBe("hold a free exit")
			expect(waits(function(_, ms)
				ms[7].sig[FRONT].hold = true
			end)).toBe("hold true")
			-- Force Red is the player's own, so it is named first
			expect(waits(function(_, ms)
				local s = ms[7].sig[FRONT]
				s.hold, s.forceRed = "a free exit", true
			end)).toBe("red")
		end)
		it("is a signal further along that faces the other way", function()
			expect(waits(function(_, ms)
				ms[4].sig[BACK] = { chain = false, forceRed = false }
			end)).toBe("against")
		end)
		it("is room at its Station, or a way there", function()
			expect(waits(function(_, _, me)
				me.station, me.routeStatus = "Depot", "full"
			end)).toBe("full")
			expect(waits(function(_, _, me)
				me.station, me.routeStatus = "Depot", "pending"
			end)).toBe("route")
		end)
		it("is the train holding the block it stands in", function()
			isolated(function()
				local n = chainLine()
				local me = train(n, { { n.links[1], 10 } })
				local other = train(n, { { n.links[9], 10 } })
				me.limit = { kind = "block" }
				Control.hold(other, n.blocks[1], "reserve")
				me.occ = occOf(me)
				local what, U = Control.waitOf(me)
				expect(what).toBe("train")
				expect(U == other).toBe(true)
			end)
		end)
	end)

	describe("a train another mod's signal held", function()
		-- what looksAgain says at each step, for a train with a Station (or none), where
		-- searching says whether its route search still runs
		-- (for more than two seconds with still)
		local function steps(station: string?, still: boolean?)
			local out = {}
			local searching = false
			local router = Control.router
			Control.router = {
				pending = function()
					return searching
				end,
			}
			local s = { hold = "a free exit" }
			local T = { id = 1, station = station }
			local ctx = { now = 5, limit = { kind = "red", signal = s } }
			local ok, err = pcall(function()
				local function step()
					table.insert(out, tostring(Control.looksAgain(T, ctx)))
				end
				step()
				s.hold, ctx.limit.kind = false, "block"
				step()
				table.insert(out, tostring(T.chainWait))
				searching = true
				step()
				searching = still == true
				ctx.now += if still then 3 else 0
				step()
				table.insert(out, tostring(T.chainWait))
				step()
			end)
			Control.router = router
			assert(ok, err)
			return table.concat(out, " ")
		end
		it("looks once for a way that is free now before it goes", function()
			expect(steps("Depot")).toBe("false true 5 true false nil false")
		end)
		it("goes the way it had when the search takes long", function()
			expect(steps("Depot", true)).toBe("false true 5 true false nil false")
		end)
		it("goes at once with no Station to find a way to", function()
			expect(steps(nil)).toBe("false false nil false false nil false")
		end)
	end)

	describe("a Chain Signal's exits", function()
		-- "free/total" of the Chain Signal at mount M's Front, for approaching train T or nil
		local function exits(n, M, T): string
			local s = M.sig[FRONT]
			s.mount, s.side = M.c, FRONT
			local total, free = Control.chainExits(s, n, T)
			return `{free}/{total}`
		end
		-- a signal at mount M's Back alone: trains can't leave through its Front
		local function against(M)
			M.sig[BACK] = { chain = false, forceRed = false }
		end
		-- a Chain Signal at mount 1, a junction at mount 2, and two ways out of it, to
		-- mounts 3 and 4, each with a rail past it
		local function fork()
			local n = newNet()
			local a, j = mount(n, 0, 0), mount(n, STEP, 0)
			local up, down = mount(n, 2 * STEP, 200), mount(n, 2 * STEP, -200)
			link(n, a, j)
			link(n, j, up)
			link(n, j, down)
			link(n, up, mount(n, 3 * STEP, 200))
			link(n, down, mount(n, 3 * STEP, -200))
			signal(a, true)
			return n, a, up, down
		end
		-- a ring of Chain Signals at mounts 1 to 3, which no Rail Signal ends, and a mount
		-- before it that leads in
		local function ring()
			local n = newNet()
			local ms = {}
			for i = 1, 3 do
				ms[i] = mount(n, i * STEP, 0)
				signal(ms[i], true)
			end
			for i = 1, 3 do
				link(n, ms[i], ms[i % 3 + 1])
			end
			finish(n)
			return n, ms
		end

		it("has none free when the only way faces the back of a signal", function()
			isolated(function()
				local n = newNet()
				local a, b, c = mount(n, 0, 0), mount(n, STEP, 0), mount(n, 2 * STEP, 0)
				local first = link(n, a, b)
				link(n, b, c)
				signal(a, true)
				against(b)
				finish(n)
				expect(exits(n, a, nil)).toBe("0/1")
				-- and no train can reserve its way there
				local me = train(n, { { first, 10 } })
				Control.occupancy({ me }, n)
				expect(Control.planFrom(me, a, FRONT)).toBeNil()
			end)
		end)
		it("has none free when every way faces the back of a signal", function()
			isolated(function()
				local n, a, up, down = fork()
				against(up)
				against(down)
				finish(n)
				expect(exits(n, a, nil)).toBe("0/1")
			end)
		end)
		it("leaves out a way that faces the back of a signal while another is open", function()
			isolated(function()
				local n, a, up, down = fork()
				against(up)
				signal(down)
				finish(n)
				expect(exits(n, a, nil)).toBe("1/1")
			end)
		end)
		it("counts a Station before the back of a signal while no train approaches", function()
			isolated(function()
				local n = newNet()
				local a, b, c = mount(n, 0, 0), mount(n, STEP, 0), mount(n, 2 * STEP, 0)
				link(n, a, b)
				link(n, b, c)
				link(n, c, mount(n, 3 * STEP, 0))
				signal(a, true)
				against(c)
				finish(n)
				local real = Control.router
				Control.router = {
					stopAt = function(_, M, side)
						return M == b and side == FRONT
					end,
				}
				local ok, got = pcall(exits, n, a, nil)
				Control.router = real
				expect(ok).toBe(true)
				expect(got).toBe("1/1")
			end)
		end)
		it("counts a ring of Chain Signals as free while every block of it is", function()
			isolated(function()
				local n, ms = ring()
				local free, total = string.match(exits(n, ms[1], nil), "(%d+)/(%d+)")
				expect(tonumber(total) > 0).toBe(true)
				expect(free).toBe(total)
			end)
		end)
		it("has none free on a ring of Chain Signals with a train in it", function()
			isolated(function()
				local n, ms = ring()
				local other = train(n, { { n.links[3], 10 } })
				Control.occupancy({ other }, n)
				local free, total = string.match(exits(n, ms[1], nil), "(%d+)/(%d+)")
				expect(tonumber(total) > 0).toBe(true)
				expect(free).toBe("0")
			end)
		end)
	end)

	describe("a Station the train can't brake for", function()
		local S = require("../settings")
		-- mounts 1 to 6 along +X with no signals, so one block; a train 110 studs short of
		-- its Station at mount 4, holding the block, going v studs per second
		local function setup(v: number)
			local n = newNet()
			local ms = {}
			for i = 1, 6 do
				ms[i] = mount(n, (i - 1) * STEP, 0)
				if i > 1 then
					link(n, ms[i - 1], ms[i])
				end
			end
			finish(n)
			local me = train(n, { { n.links[1], 100 } })
			me.held[n.blocks[1]] = true
			me.station = "Testville"
			me.stopM, me.stopSide = ms[4], FRONT
			local ctx =
				{ S = S, safe = true, decel = 5, tau = 0.2, margin = 60, v = v, vr = v, now = 0 }
			ctx.D, ctx.lead, ctx.limit = Control.measure(me, n, S)
			return n, ms, me, ctx
		end

		it("is passed: the train doesn't brake harder than its rate", function()
			isolated(function()
				local n, ms, me, ctx = setup(60)
				expect(ctx.limit.kind).toBe("stop")
				expect(Control.decideStop(me, n, ctx)).toBe(true)
				expect(me.passing.M == ms[4]).toBe(true)
				-- the walk runs on past the Station, to the end of the track
				expect(ctx.limit.kind).toBe("end")
			end)
		end)

		it("is kept when the train can stop for it", function()
			isolated(function()
				local n, _, me, ctx = setup(20)
				expect(Control.decideStop(me, n, ctx)).toBe(false)
				expect(me.passing).toBeNil()
				expect(ctx.limit.kind).toBe("stop")
			end)
		end)

		it("is kept once the train has started stopping for it, even if it speeds up", function()
			isolated(function()
				local n, _, me, ctx = setup(20)
				Control.decideStop(me, n, ctx)
				ctx.vr = 60
				expect(Control.decideStop(me, n, ctx)).toBe(false)
				expect(me.passing).toBeNil()
			end)
		end)

		it("is a Station again once every follower is past it", function()
			isolated(function()
				local n, ms, me, ctx = setup(60)
				Control.decideStop(me, n, ctx)
				Control.passedStop(me, ctx)
				expect(me.passing ~= nil).toBe(true)
				me.passing.crossed[me.followers[1]] = true
				Control.passedStop(me, ctx)
				expect(me.passing).toBeNil()
				-- it looks at the Station afresh when it comes round to it
				me.followers[1].s = 300
				ctx.vr = 5
				ctx.D, ctx.lead, ctx.limit = Control.measure(me, n, S)
				expect(ctx.limit.kind).toBe("stop")
				expect(ctx.limit.M == ms[4]).toBe(true)
				expect(Control.decideStop(me, n, ctx)).toBe(false)
			end)
		end)

		it("is decided again for a new Station", function()
			isolated(function()
				local n, _, me, ctx = setup(20)
				Control.decideStop(me, n, ctx)
				me.station = "Exampleton"
				me.version += 1
				ctx.vr = 60
				expect(Control.decideStop(me, n, ctx)).toBe(true)
			end)
		end)
	end)

	describe("reservations: letting go", function()
		local n, ms = chainLine()
		local B = n.blocks
		it("keeps every block of a chain however far it reaches", function()
			isolated(function()
				-- a train under an engine standing just past the first Chain Signal, its walks
				-- cut short well before the chain's end
				local me = train(n, { { n.links[1], 60 }, { n.links[1], 20 } })
				me.horizon = 300
				Control.occupancy({ me }, n)
				local steps = Control.planFrom(me, ms[1], FRONT)
				reserve(me, steps, nil)
				beenIn(me, B[1])
				Control.letGo(me, n, occOf(me), 200)
				expect(heldIds(me, n)).toBe("1,2,3,4")
			end)
		end)
		local cases = {
			{
				name = "lets go of a block every follower has left",
				been = { 1, 2 },
				stand = 2,
				want = "2,3",
			},
			{
				name = "keeps a block a follower hasn't reached yet",
				been = { 1 },
				partly = 2,
				stand = 3,
				want = "2,3",
			},
			{
				name = "keeps the block a follower stands in",
				been = { 1, 2 },
				stand = 2,
				rear = 1,
				want = "1,2,3",
			},
		}
		it("lets go of the block a train first seen across a signal had its rear in", function()
			isolated(function()
				-- first seen with its lead in block 2 and its rear in block 1
				local me = train(n, { { B[2].links[1], 100 }, { B[1].links[2], 20 } })
				Control.claim(me, B[1])
				Control.claim(me, B[2])
				me.claimed = true
				-- the rear has crossed into block 2
				local rear = me.followers[2]
				rear.link, rear.s = B[2].links[1], 20
				Control.occupancy({ me }, n)
				Control.letGo(me, n, occOf(me), 100)
				expect(heldIds(me, n)).toBe("2")
			end)
		end)
		for _, case in cases do
			it(case.name, function()
				isolated(function()
					local lead = B[case.stand].links[1]
					local spots = { { lead, 100 } }
					local rear = if case.rear then B[case.rear].links[2] else lead
					table.insert(spots, { rear, 20 })
					local me = train(n, spots)
					for i = 1, 3 do
						Control.hold(me, B[i], "reserve")
					end
					for _, id in case.been do
						beenIn(me, B[id])
					end
					if case.partly then
						me.been[B[case.partly]] = { [me.followers[1]] = true }
					end
					Control.occupancy({ me }, n)
					Control.letGo(me, n, occOf(me), 100)
					expect(heldIds(me, n)).toBe(case.want)
				end)
			end)
		end
	end)

	describe("reservations: trains sharing a block", function()
		local n, ms = chainLine()
		local B = n.blocks
		it("hands a block and its locks to the train still standing in it", function()
			isolated(function()
				-- a junction in block 2: a second rail from mount 3 to a mount off the line
				local m = newNet()
				local js = {}
				for i = 1, 6 do
					js[i] = mount(m, (i - 1) * STEP, 0)
					if i > 1 then
						link(m, js[i - 1], js[i])
					end
				end
				local spur = mount(m, 3 * STEP, 300)
				link(m, js[3], spur)
				signal(js[1])
				signal(js[3])
				signal(js[5])
				finish(m)
				local J = m.blocks[2]
				local front = train(m, { { m.links[5], 100 } })
				local back = train(m, { { m.links[3], 50 } })
				Control.hold(front, J, "reserve")
				Control.lockPath(front, js[3], FRONT, nil)
				expect(Control.lockOf(js[3].c, FRONT).train == front).toBe(true)
				Control.occupancy({ front, back }, m)
				Control.release(front, J)
				expect(Control.holderOf(J) == back).toBe(true)
				expect(back.held[J]).toBe(true)
				local e = Control.lockOf(js[3].c, FRONT)
				expect(e ~= nil and e.train == back).toBe(true)
			end)
		end)
		it("frees a block nobody stands in, and its locks", function()
			isolated(function()
				local me = train(n, { { n.links[9], 10 } })
				Control.hold(me, B[2], "reserve")
				Control.occupancy({ me }, n)
				Control.release(me, B[2])
				expect(Control.holderOf(B[2])).toBeNil()
			end)
		end)
		it("hands a block to the train in front of the ones standing in it", function()
			isolated(function()
				-- the train behind has the lower id
				local behind = train(n, { { n.links[3], 50 } })
				local front = train(n, { { n.links[3], 300 } })
				local gone = train(n, { { n.links[5], 100 } })
				Control.hold(gone, B[2], "reserve")
				Control.occupancy({ gone, behind, front }, n)
				Control.release(gone, B[2])
				expect(Control.holderOf(B[2]) == front).toBe(true)
				expect(behind.held[B[2]]).toBeNil()
			end)
		end)
		-- a rebuild that drops the signal at mount 3 merges blocks 1 and 2
		local function rebuilt(old)
			local m = newNet()
			local js = {}
			for _, M in old.mountList do
				js[M.id] = mount(m, M.x, M.y, M.c)
				if M.sig[FRONT] and M.id ~= 3 then
					js[M.id].sig[FRONT] = M.sig[FRONT]
				end
			end
			for _, L in old.links do
				link(m, js[L.a.id], js[L.b.id])
			end
			return finish(m), js
		end
		local cases = {
			{
				name = "gives a merged block to the train standing in it over one that reserved it",
				first = { 9, 50 },
				want = "stander",
			},
			{
				name = "gives a merged block both stand in to the train in front, with the locks",
				first = { 1, 50 },
				want = "stander",
			},
			{
				name = "gives a merged block to the train in front when it has the lower id",
				first = { 4, 100 },
				want = "first",
			},
		}
		for _, case in cases do
			it(case.name, function()
				isolated(function()
					local old, oms = chainLine()
					-- a second rail from mount 4 makes a junction in block 2
					local spur = mount(old, 3 * STEP, 300)
					link(old, oms[4], spur)
					finish(old)
					local first = train(old, { { old.links[case.first[1]], case.first[2] } })
					local stander = train(old, { { old.links[3], 200 } })
					Control.hold(first, old.blocks[1], "reserve")
					Control.hold(stander, old.blocks[2], "claim")
					Control.lockPath(stander, oms[4], FRONT, nil)
					local new, nms = rebuilt(old)
					Control.replaced(new, { first, stander })
					local merged = nms[2].sides[FRONT][1].block
					local h = Control.holderOf(merged)
					if case.want == "stander" then
						expect(h == stander).toBe(true)
						expect(first.held[merged]).toBeNil()
					else
						expect(h == first).toBe(true)
					end
					local e = Control.lockOf(nms[4].c, FRONT)
					expect(e ~= nil and e.train == h).toBe(true)
				end)
			end)
		end
	end)

	describe("reservations: split", function()
		local cases = {
			{ name = "gives the half ahead every block and lock", newAhead = true, want = "new" },
			{
				name = "leaves the half ahead its blocks when the new half is behind",
				newAhead = false,
				want = "old",
			},
		}
		for _, case in cases do
			it(case.name, function()
				isolated(function()
					local n = chainLine()
					local aheadAt, behindAt = 300, 60
					local old =
						train(n, { { n.links[3], if case.newAhead then behindAt else aheadAt } })
					local new =
						train(n, { { n.links[3], if case.newAhead then aheadAt else behindAt } })
					Control.hold(old, n.blocks[2], "reserve")
					Control.hold(old, n.blocks[3], "reserve")
					Control.split(new, old)
					local who = if case.want == "new" then new else old
					expect(Control.holderOf(n.blocks[3]) == who).toBe(true)
					expect(who.held[n.blocks[2]]).toBe(true)
				end)
			end)
		end
	end)

	describe("reservations: a train ahead in a block another holds", function()
		local S = require("../settings")
		-- The train behind stands in block 2 and holds blocks 2, 3, and 4; the train ahead
		-- stands in block 2 and, with its front follower, in block 3, and holds none. way is
		-- the way the train ahead runs, and reach how far ahead the train behind reserves.
		local function setup(way: number, reach: number)
			local n = chainLine()
			local B = n.blocks
			local back = train(n, { { n.links[3], 50 } })
			local front = train(n, { { n.links[4], 300, way }, { n.links[5], 100, way } })
			front.managed, front.speed = true, 0
			Control.hold(back, B[2], "claim")
			Control.hold(back, B[3], "reserve")
			Control.hold(back, B[4], "reserve")
			Control.occupancy({ back, front }, n)
			local D, lead, limit = Control.measure(back, n, S)
			local ctx = { S = S, D = D, lead = lead, limit = limit, reach = reach, safe = true }
			Control.yieldAhead(back, n, ctx)
			return n, back, front, ctx
		end
		it("gets the blocks it stands in once the train behind would brake for it", function()
			isolated(function()
				local n, back, front, ctx = setup(1, math.huge)
				local B = n.blocks
				expect(Control.holderOf(B[2]) == front).toBe(true)
				expect(Control.holderOf(B[3]) == front).toBe(true)
				-- the block past it is let go of, for it to reserve itself
				expect(Control.holderOf(B[4])).toBeNil()
				expect(heldIds(back, n)).toBe("")
				expect(ctx.safe).toBe(false)
				-- its follower in block 3 has been in block 2; the one in block 2 counts once
				-- the train's look sees it there
				expect(front.been[B[2]][front.followers[2]]).toBe(true)
				expect(front.been[B[2]][front.followers[1]]).toBeNil()
				-- it doesn't hand them back: the train behind isn't ahead of it
				local D, lead, limit = Control.measure(front, n, S)
				expect(limit.kind).toBe("block")
				local again = { S = S, D = D, lead = lead, limit = limit, reach = math.huge }
				Control.yieldAhead(front, n, again)
				expect(Control.holderOf(B[2]) == front).toBe(true)
			end)
		end)
		it("gives block 2 back to the train behind once it has left it", function()
			isolated(function()
				local n, back, front = setup(1, math.huge)
				local B = n.blocks
				-- as the train's look records it standing there, then both followers in block 3
				front.been[B[2]][front.followers[1]] = true
				local F1, F2 = front.followers[1], front.followers[2]
				F1.link, F1.s, F1.x = n.links[5], 300, 1900
				F2.link, F2.s, F2.x = n.links[6], 100, 2100
				Control.occupancy({ back, front }, n)
				Control.letGo(front, n, occOf(front), 0)
				expect(Control.holderOf(B[2]) == back).toBe(true)
				expect(Control.holderOf(B[3]) == front).toBe(true)
			end)
		end)
		it("gets nothing while the train behind is still far off", function()
			isolated(function()
				local n, back = setup(1, 0)
				expect(Control.holderOf(n.blocks[2]) == back).toBe(true)
				expect(heldIds(back, n)).toBe("2,3,4")
			end)
		end)
		it("gets nothing when the two trains face each other", function()
			isolated(function()
				local n, back, _, ctx = setup(-1, math.huge)
				expect(ctx.limit.kind).toBe("train")
				expect(Control.holderOf(n.blocks[2]) == back).toBe(true)
				expect(heldIds(back, n)).toBe("2,3,4")
			end)
		end)
	end)

	describe("reservations: junctions met again", function()
		-- mounts 1 to 4 along +X with Rail Signals at 1, 2, and 3; a junction at mount 4 into
		-- mounts 5 and 6. Rail 1 (mount 1 to 2) crosses rail 3 (3 to 4) flat, so they share
		-- block B with the junction's rails; rail 2 (2 to 3) is block C. A train's path from
		-- mount 1 runs through B, then C, then B again.
		local function figure()
			local n = newNet()
			local ms = {}
			for i = 1, 4 do
				ms[i] = mount(n, (i - 1) * STEP, 0)
			end
			ms[5] = mount(n, 4 * STEP, 0)
			ms[6] = mount(n, 4 * STEP, 300)
			local r1 = link(n, ms[1], ms[2])
			link(n, ms[2], ms[3])
			local r3 = link(n, ms[3], ms[4])
			link(n, ms[4], ms[5])
			link(n, ms[4], ms[6])
			signal(ms[1])
			signal(ms[2])
			signal(ms[3])
			return finish(n, { { r1, r3 } }), ms
		end
		it("locks a junction of a held block once the path comes back into it", function()
			isolated(function()
				local n, ms = figure()
				local me = train(n, { { n.links[1], 10 } })
				Control.occupancy({ me }, n)
				local first = Control.planFrom(me, ms[1], FRONT)
				reserve(me, first, nil)
				-- the junction is past block C, which the train doesn't hold yet
				expect(Control.lockOf(ms[4].c, FRONT)).toBeNil()
				local second = Control.planFrom(me, ms[2], FRONT)
				expect(#second).toBe(1)
				reserve(me, second, nil)
				local e = Control.lockOf(ms[4].c, FRONT)
				expect(e ~= nil and e.train == me).toBe(true)
			end)
		end)
		it("locks it at once when a chain reserves both passes", function()
			isolated(function()
				local n, ms = figure()
				ms[2].sig[FRONT].chain = true
				ms[1].sig[FRONT].chain = true
				local me = train(n, { { n.links[1], 10 } })
				Control.occupancy({ me }, n)
				local steps, choices = Control.planFrom(me, ms[1], FRONT)
				reserve(me, steps, choices)
				local e = Control.lockOf(ms[4].c, FRONT)
				expect(e ~= nil and e.train == me).toBe(true)
			end)
		end)
	end)

	describe("Branch Up and Branch Down", function()
		-- mounts 1 to 3 along +X with a Rail Signal at 2; a junction at mount 3 into mounts 4
		-- and 5. Rail 1 (mount 1 to 2) is block 1; rail 2 (2 to 3) and the junction's rails
		-- are block 2.
		-- override also puts a Rail Signal at the junction's mount
		local function fork(override: boolean?)
			local n = newNet()
			local ms = {}
			for i = 1, 3 do
				ms[i] = mount(n, (i - 1) * STEP, 0)
			end
			ms[4] = mount(n, 3 * STEP, 0)
			ms[5] = mount(n, 3 * STEP, 300)
			link(n, ms[1], ms[2])
			link(n, ms[2], ms[3])
			link(n, ms[3], ms[4])
			link(n, ms[3], ms[5])
			signal(ms[2])
			if override then
				signal(ms[3])
			end
			return finish(n), ms
		end
		local function branch(ms): number
			return ms[3].c.forwardBranch
		end
		it("steps a free junction up and down, and stops at its last branch", function()
			isolated(function()
				local n, ms = fork()
				local me = train(n, { { n.links[1], 10 } })
				Control.occupancy({ me }, n)
				expect((Control.stepBranch(me, 1, n))).toBe(true)
				expect(branch(ms)).toBe(1)
				expect((Control.stepBranch(me, 1, n))).toBe(true)
				expect(branch(ms)).toBe(1)
				expect((Control.stepBranch(me, -1, n))).toBe(true)
				expect(branch(ms)).toBe(0)
			end)
		end)
		it("fails on a junction another train holds and leaves it as it is", function()
			isolated(function()
				local n, ms = fork()
				local other = train(n, { { n.links[1], 300 } })
				local me = train(n, { { n.links[1], 10 } })
				Control.occupancy({ me, other }, n)
				reserve(other, Control.planFrom(other, ms[2], FRONT), nil)
				expect(Control.lockOf(ms[3].c, FRONT) ~= nil).toBe(true)
				local ok, why = Control.stepBranch(me, 1, n)
				expect(ok).toBe(false)
				expect(string.find(why or "", "reserved by train", 1, true) ~= nil).toBe(true)
				expect(branch(ms)).toBe(0)
			end)
		end)
		it("moves the train's own lock when it can still stop short of the new branch", function()
			isolated(function()
				local n, ms = fork()
				local me = train(n, { { n.links[1], 10 } })
				Control.occupancy({ me }, n)
				reserve(me, Control.planFrom(me, ms[2], FRONT), nil)
				expect((Control.stepBranch(me, 1, n))).toBe(true)
				expect(branch(ms)).toBe(1)
				local e = Control.lockOf(ms[3].c, FRONT)
				expect(e ~= nil and e.train == me and e.index == 1).toBe(true)
			end)
		end)
		it(
			"keeps the train's own lock when it is too fast to stop short of the new branch",
			function()
				isolated(function()
					local n, ms = fork()
					local me = train(n, { { n.links[1], 10 } })
					me.speed = 200
					Control.occupancy({ me }, n)
					reserve(me, Control.planFrom(me, ms[2], FRONT), nil)
					expect((Control.stepBranch(me, 1, n))).toBe(false)
					expect(branch(ms)).toBe(0)
					expect(Control.lockOf(ms[3].c, FRONT).index).toBe(0)
				end)
			end
		)
		it("passes over a junction a follower has reached", function()
			isolated(function()
				local n, ms = fork()
				local me = train(n, { { n.links[2], 100 }, { n.links[3], 100 } })
				Control.occupancy({ me }, n)
				expect((Control.stepBranch(me, 1, n))).toBe(false)
				expect(branch(ms)).toBe(0)
			end)
		end)
		it("fails when the train is about to cross the junction", function()
			isolated(function()
				local n, ms = fork()
				local me = train(n, { { n.links[2], 395 } })
				Control.occupancy({ me }, n)
				expect((Control.stepBranch(me, 1, n))).toBe(false)
				expect(branch(ms)).toBe(0)
			end)
		end)
		it(
			"fails at a junction whose signal has Branch Override set, and works with it off",
			function()
				isolated(function()
					local n, ms = fork(true)
					local me = train(n, { { n.links[1], 10 } })
					Control.occupancy({ me }, n)
					local s = ms[3].sig[FRONT]
					-- the signal's Branch Override at 0 or more; -1 reads as off (nil)
					s.branch = 0
					local ok, why = Control.stepBranch(me, 1, n)
					expect(ok).toBe(false)
					expect(why).toBe("The next junction's signal has Branch Override set.")
					expect(branch(ms)).toBe(0)
					expect((Control.stepBranch(me, -1, n))).toBe(false)
					s.branch = nil
					expect((Control.stepBranch(me, 1, n))).toBe(true)
					expect(branch(ms)).toBe(1)
				end)
			end
		)
		it("refuses to set a junction whose signal has Branch Override set", function()
			isolated(function()
				local n, ms = fork(true)
				local s = ms[3].sig[FRONT]
				s.branch = 0
				local ok, why = Control.setBranch(ms[3].c, FRONT, 1, n)
				expect(ok).toBe(false)
				expect(why).toBe(Control.MESSAGES.STEP_OVERRIDE)
				expect(branch(ms)).toBe(0)
				s.branch = nil
				expect((Control.setBranch(ms[3].c, FRONT, 1, n))).toBe(true)
				expect(branch(ms)).toBe(1)
			end)
		end)
		it("sets a junction to its nearest branch", function()
			isolated(function()
				local n, ms = fork()
				expect((Control.setBranch(ms[3].c, FRONT, 9, n))).toBe(true)
				expect(branch(ms)).toBe(1)
				expect((Control.setBranch(ms[3].c, FRONT, -3, n))).toBe(true)
				expect(branch(ms)).toBe(0)
				expect((Control.setBranch(ms[3].c, FRONT, 0 / 0, n))).toBe(true)
				expect(branch(ms)).toBe(0)
			end)
		end)
		it("fails for a train with a station, whose route sets the junctions", function()
			isolated(function()
				local n, ms = fork()
				local me = train(n, { { n.links[1], 10 } })
				me.station = "Depot"
				Control.occupancy({ me }, n)
				expect((Control.stepBranch(me, 1, n))).toBe(false)
				expect(branch(ms)).toBe(0)
			end)
		end)
	end)

	describe("following a train", function()
		local S = require("../settings")
		-- T at the start of the chain holds blocks 1 and 2; U runs ahead of it in block 2
		local function setup(braking: number?)
			local n = chainLine()
			local me = train(n, { { n.links[1], 10 } })
			local ahead = train(n, { { n.links[3], 200 } })
			ahead.managed, ahead.speed, ahead.setBraking = true, 20, braking
			Control.occupancy({ me, ahead }, n)
			Control.hold(me, n.blocks[1], "reserve")
			Control.hold(me, n.blocks[2], "reserve")
			return n, me, ahead
		end
		it("counts on the train ahead stopping at its own Braking", function()
			isolated(function()
				local braking = Control.readRule(true).braking
				local n, me = setup(nil)
				local slow = Control.measure(me, n, S)
				local n2, me2, ahead2 = setup(20)
				local quick = Control.measure(me2, n2, S)
				-- at 20 studs per second the room is v * v / (4 * braking) studs, and 10 units
				-- a stud: at the Train Settings rule's Braking, and at a Braking of 20
				local room = function(b)
					return 20 * 20 / (4 * b) * 10
				end
				expect(slow - quick).toBeCloseTo(room(braking) - room(20), 3)
				expect(Control.stopRoomOf(ahead2)).toBeCloseTo(room(20), 3)
			end)
		end)
		it("scales the room for a train on micro rails", function()
			local U = { speed = 4, setBraking = 20, followers = { { scale = 0.2 } } }
			expect(Control.stopRoomOf(U)).toBeCloseTo(4 * 4 / (4 * 20 * 0.2) * 10, 3)
		end)
	end)

	describe("trains that can't be driven", function()
		local S = require("../settings")
		local function follower(c, grid)
			return { c = c, grid = grid, localPos = Vector3(0, 0, 0), scale = 1 }
		end
		local far = {
			ToWorld = function()
				return Vector3(1e6, 1e6, 0)
			end,
		}
		it("says a follower is detached", function()
			local n = chainLine()
			local T = { id = 1, followers = { follower({ alive = true, attached = false }, far) } }
			local ctx = { S = S, now = os.clock() }
			Control.placeFollowers(T, n, ctx)
			expect(ctx.detached).toBe(1)
			expect(Control.trainError(T, ctx)).toBe(Control.MESSAGES.DETACHED)
			expect(T.error).toBe(Control.MESSAGES.DETACHED)
		end)
		it("says a follower is off its rail", function()
			local n = chainLine()
			n.cells = {}
			local T = { id = 2, followers = { follower({ alive = true }, far) } }
			local ctx = { S = S, now = os.clock() }
			Control.placeFollowers(T, n, ctx)
			expect(ctx.offRail).toBe(1)
			expect(Control.trainError(T, ctx)).toBe(Control.MESSAGES.OFF_RAIL)
		end)
		it("puts Branch Override first, and clears the error once all is well", function()
			local T = { id = 3, followers = {} }
			local ctx = { override = true, detached = 1, offRail = 1 }
			expect(Control.trainError(T, ctx)).toBe(Control.MESSAGES.OVERRIDE)
			ctx = { override = false, detached = 0, offRail = 0 }
			expect(Control.trainError(T, ctx)).toBeNil()
			expect(T.error).toBeNil()
		end)
	end)

	describe("departing from a Station", function()
		local function parked(n)
			local T = train(n, { { n.links[1], 10 } })
			T.parked = { station = "Depot", since = 0 }
			return T
		end
		local function watch(fn)
			local got = {}
			local saved = Control.onStop
			Control.onStop = function(T, what, p)
				table.insert(got, { T = T, what = what, station = p.station })
			end
			local ok, err = pcall(fn)
			Control.onStop = saved
			assert(ok, err)
			return got
		end
		it("sends Departed for a parked train that is deleted", function()
			isolated(function()
				local n = chainLine()
				local T = parked(n)
				local got = watch(function()
					Control.gone(T)
				end)
				expect(#got).toBe(1)
				expect(got[1].what).toBe("leave")
				expect(got[1].station).toBe("Depot")
				expect(T.parked).toBeNil()
			end)
		end)
		it("sends Departed for a parked train coupled to another", function()
			isolated(function()
				local n = chainLine()
				local T = parked(n)
				local into = train(n, { { n.links[2], 10 } })
				for _, F in T.followers do
					table.insert(into.followers, F)
				end
				local got = watch(function()
					Control.merged(T, into)
				end)
				expect(#got).toBe(1)
				expect(got[1].T == T).toBe(true)
				expect(got[1].what).toBe("leave")
			end)
		end)
		it("sends nothing for a train that wasn't parked", function()
			isolated(function()
				local n = chainLine()
				local T = train(n, { { n.links[1], 10 } })
				local got = watch(function()
					Control.gone(T)
				end)
				expect(#got).toBe(0)
			end)
		end)
	end)

	describe("a train lifted off the rails", function()
		local Routing = require("../routing")
		local versions = 0
		-- chainLine with a Station "A" (limit 1) at mount 8, a router on it, and every rail
		-- near every point, as Network.near finds them
		local function setup()
			local n, ms = chainLine()
			versions += 1
			n.version = -versions
			n.cells = setmetatable({}, {
				__index = function()
					return n.links
				end,
			})
			local router = Routing.new(n)
			local A = { id = 1, name = "A", mount = ms[8].c, limit = 1 }
			router:setStops({ A })
			return n, ms, router, A
		end
		local function search(router, key)
			local calls = 0
			while router:pending(key) and calls < 10000 do
				router:step(os.clock() + 1)
				calls += 1
			end
		end
		-- Runs fn(leaves) with router as the mod's; leaves lists the Station departures sent.
		local function withRouter(router, fn)
			local real, onStop = Control.router, Control.onStop
			local leaves = {}
			Control.router = router
			Control.onStop = function(_, what, p)
				table.insert(leaves, what .. " " .. tostring(p.station))
			end
			local ok, err = pcall(fn, leaves)
			Control.router, Control.onStop = real, onStop
			if not ok then
				error(err, 0)
			end
		end
		-- T, parked at A's mount (in block 4) with its route there, holding blocks 4 and 5
		local function parkedAtA(n, router, A)
			local T = car(n, 2780)
			Control.hold(T, n.blocks[4], "claim")
			Control.hold(T, n.blocks[5], "reserve")
			search(router, T.id)
			router:route(T.id, T.followers[1], "A")
			search(router, T.id)
			T.parked = { station = "A", stop = A, mount = A.mount, since = 0 }
			T.stopComp = A.mount
			return T
		end

		it("lets go of its blocks and its Station when a follower is detached", function()
			isolated(function()
				local n, _, router, A = setup()
				withRouter(router, function(leaves)
					local T = parkedAtA(n, router, A)
					expect(router:reserved(A)).toBe(1)
					-- a second train finds the Station full
					local U = car(n, 300)
					search(router, U.id)
					router:route(U.id, U.followers[1], "A")
					search(router, U.id)
					expect(router:current(U.id).status).toBe("full")
					local F1, F2 = T.followers[1], T.followers[2]
					F2.c.attached = false
					Control.poll(T, n, 1)
					expect(T.error).toBe(Control.MESSAGES.DETACHED)
					expect(T.managed).toBe(false)
					expect(heldIds(T, n)).toBe("")
					expect(Control.holderOf(n.blocks[4])).toBeNil()
					expect(Control.holderOf(n.blocks[5])).toBeNil()
					expect(T.parked).toBeNil()
					expect(table.concat(leaves, ",")).toBe("leave A")
					expect(router:reserved(A)).toBe(0)
					expect(router:current(T.id)).toBeNil()
					-- the lifted follower is off the rail; the other still stands, stopped
					expect(F2.link).toBeNil()
					expect(F1.link ~= nil).toBe(true)
					expect(F1.c.speed).toBe(0)
					-- the second train gets the Station now
					router:route(U.id, U.followers[1], "A")
					search(router, U.id)
					expect(router:current(U.id).status).toBe("found")
					-- still lifted on the next look: nothing changes
					Control.poll(T, n, 2)
					expect(T.error).toBe(Control.MESSAGES.DETACHED)
					expect(heldIds(T, n)).toBe("")
					expect(#leaves).toBe(1)
				end)
			end)
		end)

		it("lets go when no follower is on a rail, says so, and leaves the speeds alone", function()
			isolated(function()
				local n, _, router, A = setup()
				withRouter(router, function(leaves)
					local T = parkedAtA(n, router, A)
					-- the mod had them slowed
					Control.poll(T, n, 1)
					moveTo(T, 1e6)
					Control.poll(T, n, 2)
					expect(T.error).toBe(Control.MESSAGES.OFF_RAIL)
					expect(T.managed).toBe(false)
					expect(heldIds(T, n)).toBe("")
					expect(router:reserved(A)).toBe(0)
					expect(table.concat(leaves, ",")).toBe("leave A")
					for _, F in T.followers do
						expect(F.link).toBeNil()
						expect(F.c.speed).toBe(10)
					end
					-- every follower detached says it is detached
					for _, F in T.followers do
						F.c.attached = false
					end
					Control.poll(T, n, 3)
					expect(T.error).toBe(Control.MESSAGES.DETACHED)
				end)
			end)
		end)

		it("put back elsewhere, takes the block it stands in and searches at once", function()
			isolated(function()
				local n, ms, router, A = setup()
				withRouter(router, function(leaves)
					local T = parkedAtA(n, router, A)
					T.lastStation = "A"
					for _, F in T.followers do
						F.c.attached = false
					end
					Control.poll(T, n, 1)
					expect(heldIds(T, n)).toBe("")
					-- attached again in block 2, past the Chain Signal at mount 3
					moveTo(T, 1500)
					for _, F in T.followers do
						F.c.attached = true
					end
					Control.poll(T, n, 2)
					expect(T.managed).toBe(true)
					expect(T.error).toBeNil()
					expect(T.followers[1].link.block == n.blocks[2]).toBe(true)
					expect(T.followers[1].dir).toBe(1)
					expect(heldIds(T, n)).toBe("2")
					expect(router:pending(T.id)).toBe(true)
					expect(router:reserved(A)).toBe(0)
					search(router, T.id)
					Control.poll(T, n, 3)
					expect(T.routeStatus).toBe("found")
					expect(T.stopM == ms[8]).toBe(true)
					expect(router:reserved(A)).toBe(1)
					expect(T.lastStation).toBe("A")
					expect(#leaves).toBe(1)
				end)
			end)
		end)

		it("put back in a block another train holds, waits there", function()
			isolated(function()
				local n, _, router = setup()
				withRouter(router, function()
					local T = car(n, 2780)
					Control.hold(T, n.blocks[4], "claim")
					for _, F in T.followers do
						F.c.attached = false
					end
					Control.poll(T, n, 1)
					local U = train(n, { { n.links[3], 300 } })
					Control.hold(U, n.blocks[2], "claim")
					moveTo(T, 1500)
					for _, F in T.followers do
						F.c.attached = true
					end
					Control.poll(T, n, 2)
					expect(T.managed).toBe(true)
					expect(Control.holderOf(n.blocks[2]) == U).toBe(true)
					expect(heldIds(T, n)).toBe("")
					for _, F in T.followers do
						expect(F.c.speed).toBe(0)
					end
				end)
			end)
		end)
	end)

	describe("a train that turns around", function()
		-- mounts 1 to 9 along +X with two-way Rail Signals at 3, 5, and 7, so blocks 1
		-- (rails 1-2), 2 (3-4), 3 (5-6, and a siding off mount 5's Front), and 4 (7-8)
		local function twoWay()
			local n = newNet()
			local ms = {}
			for i = 1, 9 do
				ms[i] = mount(n, (i - 1) * STEP, 0)
				if i > 1 then
					link(n, ms[i - 1], ms[i])
				end
			end
			link(n, ms[5], mount(n, 5 * STEP, 300))
			for _, i in { 3, 5, 7 } do
				signal(ms[i])
				ms[i].sig[BACK] = { chain = false, forceRed = false }
			end
			finish(n)
			n.cells = setmetatable({}, {
				__index = function()
					return n.links
				end,
			})
			return n, ms
		end
		-- A train with no Station in block 2, running +X, that holds blocks 2 to 4 with
		-- mount 5's junction locked for it.
		local function running(n, ms)
			local T = car(n, 1500)
			T.station = nil
			Control.hold(T, n.blocks[2], "claim")
			Control.hold(T, n.blocks[3], "reserve")
			Control.hold(T, n.blocks[4], "reserve")
			Control.lockPath(T, ms[5], FRONT, nil)
			moveTo(T, 1500)
			Control.poll(T, n, 1)
			return T
		end
		-- Runs fn with no router, as on a world with no Stations.
		local function alone(fn)
			isolated(function()
				local real = Control.router
				Control.router = nil
				local ok, err = pcall(fn)
				Control.router = real
				if not ok then
					error(err, 0)
				end
			end)
		end

		it("backed up a few studs, lets go of what it held ahead and reserves behind", function()
			alone(function()
				local n, ms = twoWay()
				local T = running(n, ms)
				expect(heldIds(T, n)).toBe("2,3,4")
				expect(Control.lockOf(ms[5].c, FRONT) ~= nil).toBe(true)
				-- 2 studs back: not yet
				moveTo(T, 1480)
				Control.poll(T, n, 2)
				expect(heldIds(T, n)).toBe("2,3,4")
				moveTo(T, 1460)
				Control.poll(T, n, 3)
				expect(heldIds(T, n)).toBe("2")
				expect(Control.lockOf(ms[5].c, FRONT)).toBeNil()
				expect(Control.holderOf(n.blocks[3])).toBeNil()
				-- backing on toward mount 3, it reserves block 1 before it gets there
				moveTo(T, 1040)
				Control.poll(T, n, 4)
				expect(heldIds(T, n)).toBe("1,2")
				-- and lets block 2 go once it has backed out of it
				moveTo(T, 700)
				Control.poll(T, n, 5)
				expect(heldIds(T, n)).toBe("1")
				expect(T.error).toBeNil()
			end)
		end)

		it("keeps what it holds when it only rocks back and forth", function()
			alone(function()
				local n, ms = twoWay()
				local T = running(n, ms)
				for i, x in { 1485, 1500, 1480, 1490, 1482 } do
					moveTo(T, x)
					Control.poll(T, n, 1 + i)
				end
				expect(heldIds(T, n)).toBe("2,3,4")
				expect(Control.lockOf(ms[5].c, FRONT) ~= nil).toBe(true)
			end)
		end)

		it("set to drive back while standing still, turns around at once", function()
			alone(function()
				local n, ms = twoWay()
				local T = running(n, ms)
				local function still()
					for _, F in T.followers do
						F.brick = { orientation = Enum.Orientation.Z_Positive_0 }
						F.v, F.at = 0, os.clock()
					end
					T.stillSince = os.clock() - 2
				end
				-- standing still, set to drive on: it keeps what it holds
				still()
				Control.poll(T, n, 2)
				expect(heldIds(T, n)).toBe("2,3,4")
				for _, F in T.followers do
					F.c.speed = -10
				end
				still()
				Control.poll(T, n, 3)
				expect(heldIds(T, n)).toBe("2")
				for _, F in T.followers do
					expect(F.dir).toBe(-1)
				end
			end)
		end)

		it("takes a free block it backs into", function()
			alone(function()
				local n, ms = twoWay()
				local T = running(n, ms)
				moveTo(T, 1480)
				Control.poll(T, n, 2)
				moveTo(T, 1460)
				Control.poll(T, n, 3)
				-- the back car jumps into block 1 before the train could reserve it
				moveTo(T, 900)
				Control.poll(T, n, 4)
				expect(heldIds(T, n)).toBe("1,2")
				expect(T.error).toBeNil()
			end)
		end)

		it("backed into a block another train holds, stops with an error", function()
			alone(function()
				local n, ms = twoWay()
				local U = train(n, { { n.links[1], 200 } })
				Control.hold(U, n.blocks[1], "claim")
				local T = running(n, ms)
				moveTo(T, 1480)
				Control.poll(T, n, 2)
				moveTo(T, 1460)
				Control.poll(T, n, 3)
				moveTo(T, 900)
				Control.poll(T, n, 4)
				expect(T.error).toBe(Control.MESSAGES.RAN_ONTO)
				expect(Control.holderOf(n.blocks[1]) == U).toBe(true)
				expect(heldIds(T, n)).toBe("2")
				-- the train holding the block stops for it
				Control.occupancy({ T, U }, n)
				local _, _, limit = Control.measure(U, n, require("../settings"))
				expect(limit.kind).toBe("train")
				expect(limit.train == T).toBe(true)
				-- once that train lets the block go, this one has it and may go on
				Control.release(U, n.blocks[1])
				Control.poll(T, n, 5)
				expect(Control.holderOf(n.blocks[1]) == T).toBe(true)
				expect(T.error).toBeNil()
			end)
		end)
	end)

	describe("the train's front", function()
		-- a stand-in for a car's grid: its bounds in its own space, its live brick count, and
		-- a turn of angle about Z from world to grid space
		local function grid(cx: number, ex: number, ey: number, angle: number?)
			local g = {
				liveCount = 4,
				localBounds = { center = Vector3(cx, 0, 0), extent = Vector3(ex, ey, 20) },
			}
			local a = angle or 0
			function g:ToLocalVector(v)
				local c, s = math.cos(a), math.sin(a)
				return Vector3(c * v.x + s * v.y, -s * v.x + c * v.y, v.z)
			end
			return g
		end
		-- a follower on a rail along +X, at x in its car's grid
		local function follower(g, x: number, dir: number?)
			local n = newNet()
			local a, b = mount(n, 0, 0), mount(n, STEP, 0)
			local L = link(n, a, b)
			return { grid = g, localPos = Vector3(x, 0, 0), link = L, seg = 1, dir = dir or 1 }
		end

		it("reaches the far face of the car the way the train runs", function()
			local g = grid(30, 80, 20)
			expect(Control.carReach(follower(g, 0), 0)).toBeCloseTo(110, 3)
			expect(Control.carReach(follower(g, 0, -1), 0)).toBeCloseTo(50, 3)
		end)
		it("leaves a wide car's width out", function()
			expect(Control.carReach(follower(grid(0, 30, 400), 0), 0)).toBeCloseTo(30, 3)
		end)
		it("stays the same on a curve", function()
			local g = grid(30, 80, 400, math.rad(30))
			expect(Control.carReach(follower(g, 0), 0)).toBeCloseTo(110, 3)
		end)
		it("measures from a follower near the back of a long car", function()
			-- a 120-stud car with its follower 10 studs from its back
			local g = grid(0, 600, 30)
			expect(Control.carReach(follower(g, -500), 0)).toBeCloseTo(1100, 3)
			expect(Control.carReach(follower(g, -500, -1), 0)).toBeCloseTo(100, 3)
		end)
		it("reads the bounds again once the car's bricks change", function()
			local g = grid(0, 50, 20)
			local F = follower(g, 0)
			expect(Control.carReach(F, 0)).toBeCloseTo(50, 3)
			g.localBounds = { center = Vector3(0, 0, 0), extent = Vector3(90, 20, 20) }
			-- the count is read once a second, and the bounds only when it changed
			expect(Control.carReach(F, 0.5)).toBeCloseTo(50, 3)
			expect(Control.carReach(F, 2)).toBeCloseTo(50, 3)
			g.liveCount = 5
			expect(Control.carReach(F, 4)).toBeCloseTo(90, 3)
		end)
		it("gives 0 for a follower with no car and the Front Offset when one is set", function()
			local F = follower(nil, 0)
			expect(Control.carReach(F, 0)).toBe(0)
			local F2 = follower(grid(0, 50, 20), 0)
			expect(Control.frontAhead({ setFront = 7 }, F2, 0)).toBe(70)
			expect(Control.frontAhead({ setFront = 0 }, F2, 0)).toBe(0)
			expect(Control.frontAhead({}, F2, 0)).toBeCloseTo(50, 3)
		end)
	end)

	describe("stopping at a Station", function()
		local S = require("../settings")
		local margin = S.marginStuds * 10
		-- mounts 1 to 6 along +X 40 studs apart with no signals, so one block, and a
		-- train of two motor followers 20 studs apart, the front one at units s along rail
		-- r, holding the block, sent to its Station "A" at mount 4 (rail 3 ends there)
		local function setup(r: number, s: number)
			local n = newNet()
			local ms = {}
			for i = 1, 6 do
				ms[i] = mount(n, (i - 1) * STEP, 0)
				if i > 1 then
					link(n, ms[i - 1], ms[i])
				end
			end
			finish(n)
			local back, bs = r, s - 200
			if bs < 0 then
				back, bs = r - 1, bs + STEP
			end
			local me = train(n, { { n.links[r], s }, { n.links[back], bs } })
			for _, F in me.followers do
				F.kind = "motor"
				F.c.speed, F.c.canDecreaseSpeed = 10, true
			end
			me.held[n.blocks[1]] = true
			me.managed = true
			me.station = "A"
			me.stopM, me.stopSide = ms[4], FRONT
			local ctx =
				{ S = S, safe = true, decel = 5, tau = 0.2, margin = margin, now = os.clock() }
			ctx.scale = 1
			ctx.D, ctx.lead, ctx.limit = Control.measure(me, n, S)
			return n, ms, me, ctx
		end
		-- Calls fn with the Station arrivals and departures the mod sends.
		local function stops(fn)
			local got = {}
			local saved = Control.onStop
			Control.onStop = function(T, what, p)
				table.insert(got, what .. " " .. tostring(p.station))
			end
			local ok, err = pcall(fn)
			Control.onStop = saved
			assert(ok, err)
			return table.concat(got, ",")
		end

		it("arrives only once the train has stopped", function()
			isolated(function()
				local n, _, me, ctx = setup(3, 395)
				expect(ctx.limit.kind).toBe("stop")
				local got = stops(function()
					-- moving, then standing still for less than a moment
					me.stillSince, me.ramp = nil, 0
					Control.arriveOrLeave(me, n, ctx)
					expect(me.parked).toBeNil()
					me.stillSince = ctx.now - 0.1
					Control.arriveOrLeave(me, n, ctx)
					expect(me.parked).toBeNil()
					-- still, but given a speed to creep up to where it stops
					me.stillSince, me.ramp = ctx.now - 0.5, 1
					Control.arriveOrLeave(me, n, ctx)
					expect(me.parked).toBeNil()
					me.ramp = 0
					Control.arriveOrLeave(me, n, ctx)
					expect(me.parked ~= nil).toBe(true)
				end)
				expect(got).toBe("arrive A")
			end)
		end)

		it("arrives standing still for a while under a speed it can't move at", function()
			isolated(function()
				local n, _, me, ctx = setup(3, 395)
				me.stillSince, me.ramp = ctx.now - 3, 1
				Control.arriveOrLeave(me, n, ctx)
				expect(me.parked ~= nil).toBe(true)
			end)
		end)

		it(
			"stops at the old Station first when its Station changes in the last few studs",
			function()
				isolated(function()
					local n, _, me, ctx = setup(3, 300)
					me.braking, me.limit, me.stopDistance = true, ctx.limit, 10
					Control.setStation(me, "B")
					expect(me.station).toBe("A")
					expect(me.stopFirst and me.stopFirst.name).toBe("B")
					-- the newest name waits too
					Control.setStation(me, "C")
					expect(me.stopFirst and me.stopFirst.name).toBe("C")
					local got = stops(function()
						-- still moving: it keeps stopping for the old Station
						me.stillSince, me.ramp = nil, 1
						Control.stopFirst(me, ctx)
						Control.arriveOrLeave(me, n, ctx)
						expect(me.station).toBe("A")
						-- stopped there: it heads for the new Station without arriving
						me.followers[1].s = 395
						ctx.D, ctx.lead, ctx.limit = Control.measure(me, n, S)
						me.stillSince, me.ramp = ctx.now - 1, 0
						Control.stopFirst(me, ctx)
						Control.arriveOrLeave(me, n, ctx)
					end)
					expect(got).toBe("")
					expect(me.station).toBe("C")
					expect(me.stopFirst).toBeNil()
					expect(me.parked).toBeNil()
				end)
			end
		)

		it("heads for a new Station at once when it comes earlier", function()
			isolated(function()
				local _, _, me, ctx = setup(2, 100)
				me.braking, me.limit, me.stopDistance = true, ctx.limit, 50
				Control.setStation(me, "B")
				expect(me.station).toBe("B")
				expect(me.stopFirst).toBeNil()
			end)
		end)

		it("backs up to the old Station when it stopped past it", function()
			isolated(function()
				local n, ms, me, ctx = setup(4, 30)
				local F1, F2 = me.followers[1], me.followers[2]
				me.stopFirst = { name = "B", M = ms[4], side = FRONT, at = ctx.now }
				F1.way, F2.way = 1, 1
				-- still rolling: it stops where it is
				me.stillSince, me.ramp = nil, 1
				Control.stopFirst(me, ctx)
				expect(ctx.hold).toBe(true)
				expect(me.backing).toBeNil()
				-- stopped 3 studs past the mount: it backs up
				me.stillSince, me.ramp = ctx.now - 1, 0
				Control.stopFirst(me, ctx)
				expect(me.backing ~= nil).toBe(true)
				Control.backUp(me, ctx)
				expect(F1.c.speed).toBe(-2)
				expect(F2.c.speed).toBe(-2)
				-- back over the mount and slowing, 0.5 studs from where it stops
				F1.link, F1.s, F1.dir = n.links[3], 395, -1
				F2.s = 195
				me.stillSince = nil
				Control.backUp(me, ctx)
				expect(F1.c.speed < 0 and F1.c.speed > -2).toBe(true)
				-- there, and stopped: it heads for the new Station the way it went before
				F1.s, F2.s = 391, 191
				Control.backUp(me, ctx)
				expect(me.backing ~= nil).toBe(true)
				me.stillSince = ctx.now - 1
				local got = stops(function()
					Control.backUp(me, ctx)
				end)
				expect(got).toBe("")
				expect(me.backing).toBeNil()
				expect(F1.dir).toBe(1)
				expect(F2.dir).toBe(1)
				expect(F1.c.speed).toBe(0)
				expect(me.station).toBe("B")
				expect(me.parked).toBeNil()
			end)
		end)

		it("doesn't back up past a junction, and heads for the new Station from there", function()
			isolated(function()
				local n, ms, me, ctx = setup(4, 30)
				-- a siding off mount 3: the train would back over a junction
				local side = mount(n, 2 * STEP + 200, 400)
				link(n, ms[3], side)
				finish(n)
				me.held[n.links[2].block] = true
				me.stopFirst = { name = "B", M = ms[4], side = FRONT, at = ctx.now }
				me.followers[2].link, me.followers[2].s = n.links[3], 5
				me.stillSince, me.ramp = ctx.now - 1, 0
				Control.stopFirst(me, ctx)
				expect(me.backing).toBeNil()
				expect(me.station).toBe("B")
			end)
		end)
	end)
end
