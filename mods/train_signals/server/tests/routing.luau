--!nonstrict
-- train_signals' route search tests, on synthetic networks shaped like network.luau's:
-- mounts with two sides, rails between sides, junction branches sorted left to right, and
-- blocks split at mounts that carry a signal.

local Geometry = require("../geometry")
local Routing = require("../routing")

local FRONT, BACK = Routing.FRONT, Routing.BACK

-- Networks ------------------------------------------------------------------------------

local versions = 0

local function newNet()
	versions += 1
	return { version = versions, mounts = {}, mountList = {}, links = {}, blocks = {} }
end

-- A mount at (x, y) whose Front heads along (fx, fy) (default +X). It stands in for its own
-- component in net.mounts, so tests pass mount records where the mod passes components.
local function mount(n, x: number, y: number, fx: number?, fy: number?)
	local M = {
		id = #n.mountList + 1,
		x = x,
		y = y,
		z = 0,
		fx = fx or 1,
		fy = fy or 0,
		sides = { {}, {} },
		sig = {},
	}
	table.insert(n.mountList, M)
	n.mounts[M] = M
	return M
end

-- A rail from a's side as to b's side bs, as long as its sampled curve (as network.luau
-- measures it) unless len is given.
local function link(n, a, as: number, b, bs: number, len: number?)
	if len == nil then
		local sa = if as == FRONT then 1 else -1
		local sb = if bs == BACK then 1 else -1
		local _, _, _, _, l = Geometry.curve(
			a.x,
			a.y,
			a.z,
			a.fx * sa,
			a.fy * sa,
			b.x,
			b.y,
			b.z,
			b.fx * sb,
			b.fy * sb,
			20
		)
		len = l
	end
	local L = { id = #n.links + 1, a = a, as = as, b = b, bs = bs, len = len }
	table.insert(n.links, L)
	table.insert(a.sides[as], L)
	table.insert(b.sides[bs], L)
	return L
end

local function signal(M, side: number?)
	local s = { forceRed = false }
	M.sig[side or FRONT] = s
	return s
end

-- Sorts junction branches and splits blocks the way network.luau does.
local function finish(n)
	for _, M in n.mountList do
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
	local byRoot = {}
	for _, L in n.links do
		local r = find(L)
		local B = byRoot[r]
		if not B then
			B = { id = #n.blocks + 1, links = {}, mounts = {}, signals = {} }
			byRoot[r] = B
			table.insert(n.blocks, B)
		end
		L.block = B
		table.insert(B.links, L)
	end
	return n
end

-- A line of count mounts STEP apart along +X, each Front linked to the next one's Back.
local STEP = 400
local function line(n, count: number, x0: number?, y0: number?)
	local ms = {}
	for i = 1, count do
		ms[i] = mount(n, (x0 or 0) + (i - 1) * STEP, y0 or 0)
		if i > 1 then
			link(n, ms[i - 1], FRONT, ms[i], BACK)
		end
	end
	return ms
end

local function stop(id, name: string, M, extra)
	local s = { id = id, name = name, mount = M }
	for k, v in extra or {} do
		s[k] = v
	end
	return s
end

-- Runs router's searches to the end for key; gives the cached status and route.
local function solve(router, key, from, group, opts)
	local status, r = router:route(key, from, group, opts)
	local calls = 0
	while router:pending(key) and calls < 100000 do
		router:step(os.clock() + 1)
		calls += 1
	end
	local cur = router:current(key)
	if cur then
		return cur.status, if cur.status == "found" then cur else nil, calls
	end
	return status, r, calls
end

local function near(a: number, b: number, eps: number?): boolean
	return math.abs(a - b) <= (eps or 0.01)
end

-- The 5,000-mount lattice: ROWS rows of COLS mounts heading +X, crossovers to the row above
-- and below every few mounts (staggered from row to row), each row's end linked on to the
-- next row's start (one big cycle), and a signal on every other mount.
local ROWS, COLS = 50, 100
local function lattice()
	local n = newNet()
	local grid = {}
	for r = 1, ROWS do
		grid[r] = {}
		for c = 1, COLS do
			grid[r][c] = mount(n, c * STEP, r * STEP)
		end
	end
	for r = 1, ROWS do
		for c = 1, COLS do
			local M = grid[r][c]
			if c < COLS then
				link(n, M, FRONT, grid[r][c + 1], BACK)
				if (c + r) % 5 == 0 and r < ROWS then
					link(n, M, FRONT, grid[r + 1][c + 1], BACK)
				end
				if (c + r) % 5 == 2 and r > 1 then
					link(n, M, FRONT, grid[r - 1][c + 1], BACK)
				end
			else
				link(n, M, FRONT, grid[r % ROWS + 1][1], BACK)
			end
			if c % 2 == 0 then
				signal(M)
			end
		end
	end
	return finish(n), grid
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("routing: lengths", function()
		it("are pin to pin on straight track", function()
			local n = newNet()
			local ms = line(n, 2)
			expect(near(Routing.linkLength(n.links[1]), STEP)).toBe(true)
		end)
		it("are the chord when the network gives none", function()
			local n = newNet()
			local a, b = mount(n, 0, 0), mount(n, 300, 400)
			local L = { id = 1, a = a, as = FRONT, b = b, bs = BACK }
			expect(near(Routing.linkLength(L), 500)).toBe(true)
		end)
		it("take the network's sampled length when it has one", function()
			local n = newNet()
			local a, b = mount(n, 0, 0), mount(n, 400, 0)
			expect(Routing.linkLength(link(n, a, FRONT, b, BACK, 1234))).toBe(1234)
		end)
	end)

	describe("routing: straight line", function()
		local n = newNet()
		local ms = line(n, 4)
		finish(n)
		local D = stop(1, "D", ms[4])
		it("reaches the stop at the far end", function()
			local router = Routing.new(n)
			router:setStops({ D })
			local first = router:route("t", { mount = ms[1], side = FRONT }, "D")
			expect(first).toBe("pending")
			local status, r = solve(router, "t", { mount = ms[1], side = FRONT }, "D")
			expect(status).toBe("found")
			expect(near(r.cost, 3 * STEP)).toBe(true)
			expect(near(r.length, 3 * STEP)).toBe(true)
			expect(#r.steps).toBe(3)
			expect(r.stop == D).toBe(true)
			expect(#r.blocks).toBe(1)
		end)
		it("starts partway along a rail", function()
			local router = Routing.new(n)
			router:setStops({ D })
			local from = { link = n.links[1], dir = 1, s = 100 }
			local status, r = solve(router, "t", from, "D")
			expect(status).toBe("found")
			expect(near(r.cost, 3 * STEP - 100)).toBe(true)
		end)
		it("finds no path facing away from the stop", function()
			local router = Routing.new(n)
			router:setStops({ D })
			local status = solve(router, "t", { mount = ms[2], side = BACK }, "D")
			expect(status).toBe("none")
		end)
		it("honors a stop's direction", function()
			local router = Routing.new(n)
			router:setStops({ stop(1, "D", ms[4], { side = BACK }) })
			expect(solve(router, "t", { mount = ms[1], side = FRONT }, "D")).toBe("none")
			router:setStops({ stop(1, "D", ms[4], { side = FRONT }) })
			expect(solve(router, "t", { mount = ms[1], side = FRONT }, "D")).toBe("found")
		end)
		it("knows which mounts have a Station, and on which side", function()
			local router = Routing.new(n)
			for _, M in ms do
				M.c = M.c or {}
			end
			router:setStops({ stop(1, "D", ms[4].c, { side = FRONT }), stop(2, "D", ms[2].c) })
			expect(router:stopAt(ms[4], FRONT)).toBe(true)
			expect(router:stopAt(ms[4], BACK)).toBe(false)
			expect(router:stopAt(ms[2], BACK)).toBe(true)
			expect(router:stopAt(ms[1], FRONT)).toBe(false)
			router:setStops({ stop(1, "D", ms[1].c) })
			expect(router:stopAt(ms[1], FRONT)).toBe(true)
			expect(router:stopAt(ms[4], FRONT)).toBe(false)
		end)
		it("tells a missing group from pending", function()
			local router = Routing.new(n)
			router:setStops({ D })
			expect(solve(router, "t", { mount = ms[1], side = FRONT }, "Nowhere")).toBe("none")
		end)
	end)

	describe("routing: junction", function()
		-- J's Front branches to a mount on its left (-Y), straight on, and on its right (+Y)
		local n = newNet()
		local S = mount(n, -STEP, 0)
		local J = mount(n, 0, 0)
		link(n, S, FRONT, J, BACK)
		local right = mount(n, 2 * STEP, STEP)
		local straight = mount(n, 2 * STEP, 0)
		local left = mount(n, 2 * STEP, -STEP)
		-- linked in an order other than the branch order, which finish() sorts
		link(n, J, FRONT, right, BACK)
		link(n, J, FRONT, straight, BACK)
		link(n, J, FRONT, left, BACK)
		finish(n)
		local stops = {
			stop(1, "left", left),
			stop(2, "straight", straight),
			stop(3, "right", right),
		}
		local from = { mount = S, side = FRONT }
		local fixed = nil
		local function router()
			local r = Routing.new(n, {
				branchFixed = function(M, side)
					if M == J and side == FRONT then
						return fixed
					end
					return nil
				end,
			})
			r:setStops(stops)
			return r
		end
		it("orders branches from the left", function()
			local o = J.sides[FRONT]
			expect(o[1].b == left).toBe(true)
			expect(o[2].b == straight).toBe(true)
			expect(o[3].b == right).toBe(true)
		end)
		it("takes the branch each stop needs", function()
			fixed = nil
			local R = router()
			for i, name in { "left", "straight", "right" } do
				local status, r = solve(R, name, from, name)
				expect(status).toBe("found")
				expect(R:branch(name, J, FRONT)).toBe(i - 1)
				expect(r.branches[Routing.nodeOf(J, FRONT)]).toBe(i - 1)
				expect(R:branch(name, S, FRONT)).toBeNil()
			end
		end)
		it("keeps to a fixed junction, clamping its index", function()
			local R = router()
			fixed = 7
			expect(solve(R, "a", from, "right")).toBe("found")
			expect(solve(R, "b", from, "left")).toBe("none")
			R = router()
			fixed = -3
			expect(solve(R, "c", from, "left")).toBe("found")
			expect(solve(R, "d", from, "straight")).toBe("none")
			fixed = nil
		end)
	end)

	describe("routing: a junction the train has locked", function()
		-- a loop through a passing loop: S, then J's Front branches to platforms P0 (branch 0)
		-- and P1 (branch 1), which merge at K, and the loop leads round to S again. The train
		-- on S -> J holds J's block and has locked J at branch 1, but its Station's only open
		-- platform is P0.
		local n = newNet()
		local S = mount(n, 0, 0)
		local J = mount(n, STEP, 0)
		local P0 = mount(n, 3 * STEP, -STEP)
		local P1 = mount(n, 3 * STEP, STEP)
		local K = mount(n, 5 * STEP, 0)
		local R1 = mount(n, 7 * STEP, 2 * STEP, 0, 1)
		local R2 = mount(n, 5 * STEP, 4 * STEP, -1, 0)
		local R3 = mount(n, 0, 4 * STEP, -1, 0)
		local L1 = mount(n, -2 * STEP, 2 * STEP, 0, -1)
		local start = link(n, S, FRONT, J, BACK)
		link(n, J, FRONT, P0, BACK)
		link(n, J, FRONT, P1, BACK)
		link(n, P0, FRONT, K, BACK)
		link(n, P1, FRONT, K, BACK)
		link(n, K, FRONT, R1, BACK)
		link(n, R1, FRONT, R2, BACK)
		link(n, R2, FRONT, R3, BACK)
		link(n, R3, FRONT, L1, BACK)
		link(n, L1, FRONT, S, BACK)
		for _, M in { S, P0, P1, R2 } do
			signal(M)
		end
		finish(n)
		local held = start.block
		local stops = {
			stop(1, "X", P0),
			stop(2, "X", P1, { enabled = false }),
		}
		local from = { link = start, dir = 1, s = 100 }
		local function router(withHolds: boolean)
			local r = Routing.new(n, {
				branchFixed = function(M, side)
					if M == J and side == FRONT then
						return 1
					end
					return nil
				end,
				holds = if withHolds
					then function(B)
						return B == held
					end
					else nil,
			})
			r:setStops(stops)
			return r
		end
		it("keeps to the lock everywhere without holds", function()
			expect(solve(router(false), "t", from, "X")).toBe("none")
		end)
		it("takes the locked branch, then comes round to the open platform", function()
			local R = router(true)
			local status, r = solve(R, "t", from, "X")
			expect(status).toBe("found")
			expect(r.stop == stops[1]).toBe(true)
			local at = {}
			for _, st in r.steps do
				if st.M == J then
					table.insert(at, st.branch)
				end
			end
			expect(table.concat(at, ",")).toBe("1,0")
			-- the junction's choice once the lock is gone
			expect(R:branch("t", J, FRONT)).toBe(0)
			-- what is left of the route is costed from the train's own place on it
			local cost = R:costOf(r, from, "t")
			expect(cost ~= nil and near(cost, r.cost)).toBe(true)
		end)
	end)

	describe("routing: reversing loop", function()
		-- S - A, and a balloon from A's Front: A -> P1 -> P2 -> A's Front (Front to Front)
		local n = newNet()
		local S = mount(n, 0, 0)
		local A = mount(n, STEP, 0)
		local P1 = mount(n, 3 * STEP, -STEP)
		local P2 = mount(n, 3 * STEP, STEP, -1, 0)
		link(n, S, FRONT, A, BACK)
		link(n, A, FRONT, P1, BACK)
		link(n, P1, FRONT, P2, BACK, 2 * STEP)
		link(n, P2, FRONT, A, FRONT)
		finish(n)
		it("turns the train around to a stop behind it", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "home", S, { side = BACK }) })
			local status, r = solve(R, "t", { mount = S, side = FRONT }, "home")
			expect(status).toBe("found")
			expect(r.at[Routing.nodeOf(A, FRONT)]).never.toBeNil()
			expect(r.at[Routing.nodeOf(A, BACK)]).never.toBeNil()
			expect(r.nodes[#r.nodes]).toBe(Routing.nodeOf(S, BACK))
			-- S-A twice, the loop's three rails once
			expect(#r.steps).toBe(5)
		end)
		it("reaches a stop inside the loop in either direction", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "p", P1, { side = BACK }) })
			-- P1 left through its Back: around the loop the other way, via P2
			local status, r = solve(R, "t", { mount = S, side = FRONT }, "p")
			expect(status).toBe("found")
			expect(r.at[Routing.nodeOf(P2, BACK)]).never.toBeNil()
		end)
	end)

	describe("routing: one-way track", function()
		-- the reversing loop again, one-way: P1 and P2 carry signals on their Fronts, so the
		-- loop runs A -> P1 -> P2 -> A and never A -> P2 -> P1
		local n = newNet()
		local S = mount(n, 0, 0)
		local A = mount(n, STEP, 0)
		local P1 = mount(n, 3 * STEP, -STEP)
		local P2 = mount(n, 3 * STEP, STEP, -1, 0)
		link(n, S, FRONT, A, BACK)
		link(n, A, FRONT, P1, BACK)
		link(n, P1, FRONT, P2, BACK, 2 * STEP)
		link(n, P2, FRONT, A, FRONT)
		signal(P1, FRONT)
		signal(P2, FRONT)
		finish(n)
		it("lets a train leave only through a side a signal guards, or past no signal", function()
			expect(Routing.mayLeave(P1, FRONT)).toBe(true)
			expect(Routing.mayLeave(P1, BACK)).toBe(false)
			expect(Routing.mayLeave(A, FRONT)).toBe(true)
			expect(Routing.mayLeave(A, BACK)).toBe(true)
		end)
		it("turns around through the loop the way its signals face", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "home", S, { side = BACK }) })
			local status, r = solve(R, "t", { mount = S, side = FRONT }, "home")
			expect(status).toBe("found")
			expect(r.at[Routing.nodeOf(P1, FRONT)]).never.toBeNil()
			expect(r.at[Routing.nodeOf(P2, FRONT)]).never.toBeNil()
			expect(r.at[Routing.nodeOf(P2, BACK)]).toBeNil()
			expect(r.at[Routing.nodeOf(P1, BACK)]).toBeNil()
			expect(R:branch("t", A, FRONT)).toBe(r.branches[Routing.nodeOf(A, FRONT)])
		end)
		it("never enters the loop backward, even to a stop that faces that way", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "p", P1, { side = BACK }) })
			expect(solve(R, "t", { mount = S, side = FRONT }, "p")).toBe("none")
			-- a train already inside, heading against the signals, goes nowhere
			R:setStops({ stop(1, "home", S, { side = BACK }) })
			expect(solve(R, "u", { mount = P2, side = BACK }, "home")).toBe("none")
		end)
	end)

	describe("routing: two-way line with a passing loop", function()
		-- W - J1 = two lanes = J2 - E, one track either side of the loop; lane U is on the
		-- left of a train heading east, lane D on its right
		local function build(paired: boolean)
			local n = newNet()
			local W = mount(n, 0, 0)
			local J1 = mount(n, STEP, 0)
			local U1 = mount(n, 3 * STEP, -STEP)
			local U2 = mount(n, 5 * STEP, -STEP)
			local D1 = mount(n, 3 * STEP, STEP)
			local D2 = mount(n, 5 * STEP, STEP)
			local J2 = mount(n, 7 * STEP, 0)
			local E = mount(n, 8 * STEP, 0)
			link(n, W, FRONT, J1, BACK)
			link(n, J1, FRONT, U1, BACK)
			link(n, J1, FRONT, D1, BACK)
			link(n, U1, FRONT, U2, BACK)
			link(n, D1, FRONT, D2, BACK)
			link(n, U2, FRONT, J2, BACK)
			link(n, D2, FRONT, J2, BACK)
			link(n, J2, FRONT, E, BACK)
			-- each lane is a block: signals at its two ends, for one or both directions
			for _, M in { U1, D1 } do
				signal(M, FRONT)
				if paired then
					signal(M, BACK)
				end
			end
			for _, M in { U2, D2 } do
				signal(M, FRONT)
				if paired then
					signal(M, BACK)
				end
			end
			finish(n)
			local m = { W = W, J1 = J1, U1 = U1, U2 = U2, D1 = D1, D2 = D2, J2 = J2, E = E }
			return n, m
		end
		it("passes trains both ways with paired signals, one in each lane", function()
			local n, m = build(true)
			local laneU = m.U1.sides[FRONT][1].block
			local laneD = m.D1.sides[FRONT][1].block
			local trains = {}
			local R = Routing.new(n, {
				penalties = { carUnits = 1 },
				blockTrains = function(B)
					return trains[B]
				end,
			})
			R:setStops({
				stop(1, "east", m.E, { side = FRONT }),
				stop(2, "west", m.W, { side = BACK }),
			})
			local se, east = solve(R, "eastbound", { mount = m.W, side = FRONT }, "east")
			expect(se).toBe("found")
			local tookU = east.at[Routing.nodeOf(m.U1, FRONT)] ~= nil
			-- the eastbound train is in its lane: the westbound one takes the other
			trains[if tookU then laneU else laneD] = { { id = "eastbound", state = "waiting" } }
			local sw, west = solve(R, "westbound", { mount = m.E, side = BACK }, "west")
			expect(sw).toBe("found")
			local westU = west.at[Routing.nodeOf(m.U2, BACK)] ~= nil
			local westD = west.at[Routing.nodeOf(m.D2, BACK)] ~= nil
			expect(westU ~= westD).toBe(true)
			expect(westU).toBe(not tookU)
		end)
		it("has no way back with signals for one direction only", function()
			local n, m = build(false)
			local R = Routing.new(n)
			R:setStops({
				stop(1, "east", m.E, { side = FRONT }),
				stop(2, "west", m.W, { side = BACK }),
			})
			expect(solve(R, "eastbound", { mount = m.W, side = FRONT }, "east")).toBe("found")
			expect(solve(R, "westbound", { mount = m.E, side = BACK }, "west")).toBe("none")
		end)
	end)

	describe("routing: route hook", function()
		local n = newNet()
		local S = mount(n, -STEP, 0)
		local J = mount(n, 0, 0)
		link(n, S, FRONT, J, BACK)
		local left = mount(n, 2 * STEP, -STEP)
		local right = mount(n, 2 * STEP, STEP)
		link(n, J, FRONT, left, BACK)
		link(n, J, FRONT, right, BACK)
		finish(n)
		it("answers first, and the route answers when the hook gives nil", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "right", right) })
			solve(R, "t", { mount = S, side = FRONT }, "right")
			expect(R:choose("t", J, FRONT, 2)).toBe(1)
			Routing.setHook(function(id)
				return if id == "t" then 0 else nil
			end)
			expect(R:choose("t", J, FRONT, 2)).toBe(0)
			Routing.setHook(function()
				return nil
			end)
			expect(R:choose("t", J, FRONT, 2)).toBe(1)
			-- one that waits answers nothing
			Routing.setHook(function()
				task.wait()
				return 0
			end)
			expect(R:choose("t", J, FRONT, 2)).toBe(1)
			Routing.setHook(nil)
			expect(R:choose("other", J, FRONT, 2)).toBeNil()
		end)
	end)

	describe("routing: cycle", function()
		-- a ring of six mounts, each Front to the next one's Back
		local n = newNet()
		local ring = {}
		for i = 1, 6 do
			local a = (i - 1) * math.pi / 3
			ring[i] = mount(n, 1000 * math.cos(a), 1000 * math.sin(a), -math.sin(a), math.cos(a))
		end
		for i = 1, 6 do
			link(n, ring[i], FRONT, ring[i % 6 + 1], BACK)
		end
		local other = line(n, 2, 0, 5000)
		finish(n)
		it("goes around to a stop just behind the train", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "one", ring[1]) })
			local from = { link = n.links[1], dir = 1, s = 50 }
			local status, r = solve(R, "t", from, "one")
			expect(status).toBe("found")
			local want = Routing.linkLength(n.links[1]) - 50
			for i = 2, 6 do
				want += Routing.linkLength(n.links[i])
			end
			expect(near(r.cost, want)).toBe(true)
			expect(#r.steps).toBe(5)
		end)
		it("ends with no path to a stop off the ring", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "off", other[2]) })
			local status = solve(R, "t", { mount = ring[1], side = FRONT }, "off")
			expect(status).toBe("none")
		end)
	end)

	describe("routing: same-named stops", function()
		-- S -> J, and J's three branches to platforms; the outer two are as far as each other
		local n = newNet()
		local S = mount(n, -STEP, 0)
		local J = mount(n, 0, 0)
		link(n, S, FRONT, J, BACK, 1000)
		local P1 = mount(n, 2 * STEP, -STEP)
		local P2 = mount(n, 2 * STEP, 0)
		local P3 = mount(n, 2 * STEP, STEP)
		link(n, J, FRONT, P1, BACK, 1500)
		link(n, J, FRONT, P2, BACK, 1000)
		link(n, J, FRONT, P3, BACK, 1500)
		finish(n)
		local from = { mount = S, side = FRONT }
		local s1 = stop(1, "Lot", P1)
		local s2 = stop(2, "Lot", P2, { limit = 1, trains = 0 })
		local s3 = stop(3, "Lot", P3)
		local function reset()
			s1.limit, s1.trains, s1.priority, s1.enabled = nil, nil, nil, nil
			s2.limit, s2.trains, s2.priority, s2.enabled = 1, 0, nil, nil
			s3.limit, s3.trains, s3.priority, s3.enabled = nil, nil, nil, nil
		end
		local function pick(opts)
			local R = Routing.new(n)
			R:setStops({ s3, s2, s1 })
			local status, r = solve(R, "t", from, "Lot", opts)
			return status, r and r.stop
		end
		it("takes the cheapest open stop", function()
			reset()
			local status, s = pick()
			expect(status).toBe("found")
			expect(s == s2).toBe(true)
		end)
		it("skips a stop at its train limit", function()
			reset()
			s2.trains = 1
			local _, s = pick()
			-- s1 and s3 cost the same: the lower id wins
			expect(s == s1).toBe(true)
		end)
		it("keeps a full stop open to the train that holds it", function()
			reset()
			s2.trains = 1
			local _, s = pick({ holding = 2 })
			expect(s == s2).toBe(true)
		end)
		it("prefers priority over cost", function()
			reset()
			s3.priority = 60
			local _, s = pick()
			expect(s == s3).toBe(true)
		end)
		it("skips a closed stop", function()
			reset()
			s2.enabled = false
			local _, s = pick()
			expect(s == s1).toBe(true)
		end)
		it("ranks a stop too near to brake for below the rest", function()
			reset()
			-- s2 is 2000 units on, s1 and s3 2500
			local _, s = pick({ brake = 2200 })
			expect(s == s1).toBe(true)
		end)
		it("ranks a stop too near to brake for below one of lower priority", function()
			reset()
			s2.priority = 60
			local _, s = pick({ brake = 2200 })
			expect(s == s1).toBe(true)
		end)
		it("still takes the cheapest stop when it can brake for none", function()
			reset()
			local _, s = pick({ brake = 3000 })
			expect(s == s2).toBe(true)
		end)
		it("says full when every stop is closed or full", function()
			reset()
			s1.limit, s1.trains = 0, 0
			s2.trains = 1
			s3.enabled = false
			local status = pick()
			expect(status).toBe("full")
		end)
		it("charges for stops passed on the way", function()
			reset()
			-- a stop of another group at J costs stopOnPath
			local R = Routing.new(n, { penalties = { carUnits = 1 } })
			R:setStops({ s2, stop(9, "Other", J, { side = FRONT }) })
			local _, r = solve(R, "t", from, "Lot")
			expect(near(r.cost, 2000 + Routing.DEFAULTS.stopOnPath)).toBe(true)
		end)
	end)

	-- two ways from J to K: short through block X (J-X1-X2-K) and long through block Y
	-- (J-Y1-Y2-Y3-K); signals on X1, X2, Y1, and Y3 split them into blocks of their own
	local function detourNet()
		local n = newNet()
		local S = mount(n, -STEP, 0)
		local J = mount(n, 0, 0)
		local X1, X2 = mount(n, STEP, -STEP), mount(n, 2 * STEP, -STEP)
		local Y1, Y2, Y3 = mount(n, STEP, STEP), mount(n, 2 * STEP, STEP), mount(n, 3 * STEP, STEP)
		local K = mount(n, 4 * STEP, 0)
		local E = mount(n, 5 * STEP, 0)
		link(n, S, FRONT, J, BACK, 400)
		link(n, J, FRONT, X1, BACK, 400)
		local lx = link(n, X1, FRONT, X2, BACK, 800)
		local lc = link(n, X2, FRONT, K, BACK, 400)
		link(n, J, FRONT, Y1, BACK, 400)
		local ly = link(n, Y1, FRONT, Y2, BACK, 500)
		link(n, Y2, FRONT, Y3, BACK, 500)
		link(n, Y3, FRONT, K, BACK, 400)
		link(n, K, FRONT, E, BACK, 400)
		for _, M in { X1, X2, Y1, Y3 } do
			signal(M)
		end
		finish(n)
		return n, S, E, lx.block, ly.block, X1, Y1, lc.block, K
	end

	describe("routing: penalties", function()
		-- with a car length of 1 unit, penalties add as they read in settings.luau. The short
		-- way runs S-J-X1-X2-K-E (2400), the long way S-J-Y1-Y2-Y3-K-E (2600); X's block (800
		-- long) and Y's (1000) are the second from the start, and C (X2-K, Y3-K, K-E: 1200
		-- long), which both ways share, the third
		local n, S, E, BX, BY, X1, _, BC, K = detourNet()
		local from = { mount = S, side = FRONT }
		local blocks = { X = BX, Y = BY, C = BC }
		local function moving(id)
			return { id = id or "other", state = "moving" }
		end
		local cases = {
			{ name = "costs the rail length with no train about", cost = 2400 },
			{ name = "ignores the train's own occupancy", C = { moving("t") }, cost = 2400 },
			-- 2 x 1200 / 3 = 800 for an occupied C
			{ name = "charges an occupied block", C = { moving() }, cost = 3200 },
			{
				name = "detours around an occupied block",
				X = { moving() },
				-- X: 2400 + 2 x 800 / 2 = 3200, so the long way's 2600 wins
				cost = 2600,
				via = "Y",
			},
			{
				name = "divides each occupied block by its distance in blocks",
				X = { moving() },
				Y = { moving() },
				-- short 2400 + 800, long 2600 + 1000
				cost = 3200,
			},
			{
				name = "charges a train arriving",
				C = { { id = "o", state = "arriving" } },
				cost = 3215,
			},
			{
				name = "charges a train waiting at a signal",
				C = { { id = "o", state = "waiting", waited = 0 } },
				cost = 3215,
			},
			{
				name = "charges more the longer it waited",
				C = { { id = "o", state = "waiting", waited = 50 } },
				cost = 3265,
			},
			{
				name = "caps the wait at waitingMax",
				C = { { id = "o", state = "waiting", waited = 500 } },
				cost = 3340,
			},
			{
				name = "charges a parked train",
				C = { { id = "o", state = "parked" } },
				cost = 3270,
			},
			{
				name = "charges more for a parked train with no other stop",
				C = { { id = "o", state = "parked", onlyStop = true } },
				cost = 3340,
			},
			{ name = "charges a stuck train", C = { { id = "o", state = "stuck" } }, cost = 4200 },
			{
				name = "counts a block's occupancy once and each train's extra",
				C = { moving(), { id = "p", state = "parked" } },
				cost = 3270,
			},
			{
				name = "scales the extra with a micro block",
				C = { { id = "o", state = "stuck" } },
				scale = 0.2,
				cost = 3400,
			},
			{ name = "charges a Force Red signal", forceRed = true, cost = 2540 },
			{
				name = "detours around a Force Red signal that costs more",
				forceRed = true,
				penalties = { forceRed = 300 },
				cost = 2600,
				via = "Y",
			},
			{ name = "charges a stop on the way", stopAt = X1, cost = 2600, via = "Y" },
			{ name = "charges a stop both ways pass", stopAt = K, cost = 2685 },
		}
		for _, case in cases do
			it(case.name, function()
				local trains = {}
				for name, B in blocks do
					trains[B] = case[name]
				end
				local penalties = { carUnits = 1 }
				for k, v in case.penalties or {} do
					penalties[k] = v
				end
				BC.scale = case.scale
				X1.sig[FRONT].forceRed = case.forceRed == true
				local R = Routing.new(n, {
					penalties = penalties,
					blockTrains = function(B)
						return trains[B]
					end,
				})
				local stops = { stop(1, "E", E) }
				if case.stopAt then
					table.insert(stops, stop(2, "other", case.stopAt, { side = FRONT }))
				end
				R:setStops(stops)
				local status, r = solve(R, "t", from, "E")
				BC.scale = nil
				X1.sig[FRONT].forceRed = false
				expect(status).toBe("found")
				expect(r.cost).toBeCloseTo(case.cost, 2)
				local wantX = (case.via or "X") == "X"
				expect(r.at[Routing.nodeOf(X1, FRONT)] ~= nil).toBe(wantX)
			end)
		end
		it("charges each other train heading for the stop", function()
			local R = Routing.new(n, { penalties = { carUnits = 1 } })
			local E2 = stop(1, "E", E)
			R:setStops({ E2 })
			expect(select(2, solve(R, "u", from, "E")).cost).toBeCloseTo(2400, 2)
			expect(select(2, solve(R, "v", from, "E")).cost).toBeCloseTo(2415, 2)
			-- its own reservation doesn't count, and one standing there does
			local _, r = solve(R, "u", from, "E")
			expect(R:costOf(r, from)).toBeCloseTo(2415, 2)
			R:forget("v")
			R:park("v", E2)
			local _, r2 = solve(R, "w", from, "E")
			expect(r2.cost).toBeCloseTo(2430, 2)
		end)
		it("match Factorio's at a wagon's 7 tiles a car length", function()
			-- https://wiki.factorio.com/Railway/Train_path_finding, in tiles; waiting is 0.1 a
			-- tick at 60 ticks a second
			local factorio = {
				stopOnPath = 2000,
				parked = 500,
				parkedOnly = 1000,
				arriving = 100,
				waiting = 100,
				waitingPerSecond = 6,
				heading = 100,
				forceRed = 1000,
				stuck = 7000,
			}
			for k, tiles in factorio do
				local ours = Routing.DEFAULTS[k] * 7
				expect(math.abs(ours - tiles) <= 0.2 * tiles).toBe(true)
			end
			expect(Routing.DEFAULTS.occupied).toBe(2)
		end)
	end)

	-- S -> J (1000), then J -> A1 -> P1 (500 + 500) or J -> A2 -> P2 (500 + p2 - 1500), with
	-- signals on A1 and A2 so each platform is its own block
	local function twoPlatforms(p2: number)
		local n = newNet()
		local S, J = mount(n, -STEP, 0), mount(n, 0, 0)
		local A1, P1 = mount(n, STEP, -STEP), mount(n, 2 * STEP, -STEP)
		local A2, P2 = mount(n, STEP, STEP), mount(n, 2 * STEP, STEP)
		link(n, S, FRONT, J, BACK, 1000)
		link(n, J, FRONT, A1, BACK, 500)
		local l1 = link(n, A1, FRONT, P1, BACK, 500)
		link(n, J, FRONT, A2, BACK, 500)
		local l2 = link(n, A2, FRONT, P2, BACK, p2 - 1500)
		signal(A1)
		signal(A2)
		finish(n)
		return n, S, P1, P2, l1.block, l2.block
	end

	-- every penalty but a waiting train's seconds and a stuck train is off
	local SWITCH_PENALTIES = {
		carUnits = 1,
		occupied = 0,
		arriving = 0,
		waiting = 0,
		waitingPerSecond = 1,
		waitingMax = 1e9,
		stuck = 1000,
	}

	describe("routing: switching routes", function()
		-- the first route goes to P1 (2000) while a stuck train makes P2 dearer; then P2's
		-- block clears, a train waits w seconds in P1's, and a fresh search runs: P1 costs
		-- 2000 + w, P2 p2, and the train switches only when p2 <= 0.9 x (2000 + w)
		local cases = {
			{ name = "keeps a route 5% dearer", p2 = 1900, w = 0, switch = false },
			{ name = "keeps one just under 10% dearer", p2 = 1801, w = 0, switch = false },
			{ name = "switches to one exactly 10% cheaper", p2 = 1800, w = 0, switch = true },
			{
				name = "keeps it when a wait leaves the other under 10% cheaper",
				p2 = 2100,
				w = 300,
				switch = false,
			},
			{
				name = "switches when a wait makes the other 10% cheaper",
				p2 = 2100,
				w = 400,
				switch = true,
			},
		}
		for _, case in cases do
			it(case.name, function()
				local n, S, P1, P2, B1, B2 = twoPlatforms(case.p2)
				local trains = { [B2] = { { id = "x", state = "stuck" } } }
				local switched = {}
				local R = Routing.new(n, {
					penalties = SWITCH_PENALTIES,
					blockTrains = function(B)
						return trains[B]
					end,
					onSwitch = function(key, _, _, oldCost, reason)
						table.insert(switched, { key = key, oldCost = oldCost, reason = reason })
					end,
				})
				local s1, s2 = stop(1, "Lot", P1), stop(2, "Lot", P2)
				R:setStops({ s1, s2 })
				local from = { mount = S, side = FRONT }
				local _, first = solve(R, "t", from, "Lot")
				expect(first.stop == s1).toBe(true)
				expect(first.cost).toBeCloseTo(2000, 2)
				trains = { [B1] = { { id = "y", state = "waiting", waited = case.w } } }
				local _, r = solve(R, "t", from, "Lot", { fresh = true, reason = "timer" })
				local want = if case.switch then s2 else s1
				expect(r.stop == want).toBe(true)
				expect(R:holding("t") == want).toBe(true)
				expect(R:reserved(s1) + R:reserved(s2)).toBe(1)
				if case.switch then
					expect(r.switched).toBe(true)
					expect(#switched).toBe(1)
					expect(switched[1].reason).toBe("timer")
					expect(switched[1].oldCost).toBeCloseTo(2000 + case.w, 2)
				else
					expect(r == first).toBe(true)
					expect(#switched).toBe(0)
					expect(R.stats.kept).toBe(1)
				end
			end)
		end
		it("switches whatever the cost when its stop closes", function()
			local n, S, P1, P2 = twoPlatforms(2100)
			local R = Routing.new(n, { penalties = SWITCH_PENALTIES })
			local s1, s2 = stop(1, "Lot", P1), stop(2, "Lot", P2)
			R:setStops({ s1, s2 })
			local from = { mount = S, side = FRONT }
			local _, r = solve(R, "t", from, "Lot")
			expect(r.stop == s1).toBe(true)
			s1.enabled = false
			local _, r2 = solve(R, "t", from, "Lot")
			expect(r2.stop == s2).toBe(true)
			expect(R:reserved(s1)).toBe(0)
			expect(R:reserved(s2)).toBe(1)
		end)
	end)

	describe("routing: rerouting", function()
		-- times in seconds from the first call, whether the train is held at a Chain Signal,
		-- and the reason reroute gives for searching again (nil: it didn't)
		local steps = {
			{ 0, false, nil },
			{ 1, false, nil },
			{ 9.5, false, nil },
			{ 10, false, "timer" },
			{ 11, true, nil },
			{ 12, true, "chain_wait" },
			{ 13, true, nil },
			{ 14, true, "chain_wait" },
			{ 20, false, nil },
			{ 24, false, "timer" },
		}
		it("searches again while held at a Chain Signal and on a timer", function()
			local n, S, P1, P2 = twoPlatforms(2100)
			local penalties = table.clone(SWITCH_PENALTIES)
			penalties.rerouteWaitSeconds, penalties.rerouteSeconds = 2, 10
			local R = Routing.new(n, { penalties = penalties })
			R:setStops({ stop(1, "Lot", P1), stop(2, "Lot", P2) })
			local from = { mount = S, side = FRONT }
			for _, st in steps do
				local searches = R.stats.searches
				local _, _, reason = R:reroute("t", from, "Lot", { now = st[1], held = st[2] })
				expect(reason).toBe(st[3])
				local searched = R.stats.searches > searches
				-- the first call searches without a reason; later ones only with one
				expect(searched).toBe(st[1] == 0 or st[3] ~= nil)
				solve(R, "t", from, "Lot")
			end
		end)
		it("leaves its timers alone while a search runs", function()
			local n, S, P1 = twoPlatforms(2100)
			local R = Routing.new(n, { penalties = SWITCH_PENALTIES })
			R:setStops({ stop(1, "Lot", P1) })
			local from = { mount = S, side = FRONT }
			R:reroute("t", from, "Lot", { now = 0 })
			solve(R, "t", from, "Lot")
			expect(select(3, R:reroute("t", from, "Lot", { now = 50 }))).toBe("timer")
			-- still running: no reason, and the timer doesn't move
			expect(select(3, R:reroute("t", from, "Lot", { now = 70 }))).toBeNil()
			solve(R, "t", from, "Lot")
			expect(select(3, R:reroute("t", from, "Lot", { now = 59 }))).toBeNil()
			expect(select(3, R:reroute("t", from, "Lot", { now = 60 }))).toBe("timer")
		end)
		it("passes the reason to onSwitch", function()
			local n, S, P1, P2, B1 = twoPlatforms(2100)
			local trains = {}
			local got = nil
			local R = Routing.new(n, {
				penalties = SWITCH_PENALTIES,
				blockTrains = function(B)
					return trains[B]
				end,
				onSwitch = function(_, _, _, _, reason)
					got = reason
				end,
			})
			local s2 = stop(2, "Lot", P2)
			R:setStops({ stop(1, "Lot", P1), s2 })
			local from = { mount = S, side = FRONT }
			R:reroute("t", from, "Lot", { now = 0 })
			solve(R, "t", from, "Lot")
			trains[B1] = { { id = "y", state = "waiting", waited = 1000 } }
			R:reroute("t", from, "Lot", { now = 3, held = true })
			local _, r = solve(R, "t", from, "Lot")
			expect(got).toBe("chain_wait")
			expect(r.stop == s2).toBe(true)
		end)
		it("starts its timers over for a new station", function()
			local n, S, P1, P2 = twoPlatforms(2100)
			local R = Routing.new(n, { penalties = SWITCH_PENALTIES })
			R:setStops({ stop(1, "A", P1), stop(2, "B", P2) })
			local from = { mount = S, side = FRONT }
			R:reroute("t", from, "A", { now = 0 })
			solve(R, "t", from, "A")
			local _, _, reason = R:reroute("t", from, "B", { now = 1 })
			expect(reason).toBeNil()
			local _, r = solve(R, "t", from, "B")
			expect(r.stop.name).toBe("B")
			expect(R:reserved(R.stopList[1])).toBe(0)
		end)
	end)

	describe("routing: Stations with no limit", function()
		it("send a second train to the other Station", function()
			local n, S, P1, P2 = twoPlatforms(2100)
			local R = Routing.new(n)
			local s1, s2 = stop(1, "Lot", P1), stop(2, "Lot", P2)
			R:setStops({ s1, s2 })
			local from = { mount = S, side = FRONT }
			local _, r1 = solve(R, "t1", from, "Lot")
			local _, r2 = solve(R, "t2", from, "Lot")
			expect(r1.stop == s1).toBe(true)
			expect(r2.stop == s2).toBe(true)
			-- a third goes where fewer trains are heading, then the cheaper one
			local _, r3 = solve(R, "t3", from, "Lot")
			expect(r3.stop == s1).toBe(true)
			-- and t1 keeps its Station when it searches again
			local _, again = solve(R, "t1", from, "Lot", { fresh = true })
			expect(again.stop == s1).toBe(true)
		end)
	end)

	describe("routing: held at a Chain Signal", function()
		-- twoPlatforms with a Chain Signal on S's Front: the chain runs through J to the
		-- Rail Signals on A1 and A2 and on into each platform's block
		local function chained()
			local n, S, P1, P2, B1, B2 = twoPlatforms(2100)
			signal(S).chain = true
			local R = Routing.new(n, { penalties = SWITCH_PENALTIES })
			local s1, s2 = stop(1, "Lot", P1), stop(2, "Lot", P2)
			R:setStops({ s1, s2 })
			return R, { mount = S, side = FRONT }, s1, s2, B1, B2, S
		end
		it("switches to a free platform at once, however little cheaper", function()
			local R, from, s1, s2, B1, _, S = chained()
			R:reroute("t", from, "Lot", { now = 0 })
			local _, r = solve(R, "t", from, "Lot")
			expect(r.stop == s1).toBe(true)
			-- another train reserves P1's block: the way to P1 through the chain isn't free
			local chain = {
				mount = S,
				side = FRONT,
				free = function(B)
					return B ~= B1
				end,
			}
			local _, _, reason =
				R:reroute("t", from, "Lot", { now = 0.5, held = true, heldAt = 0.4, chain = chain })
			expect(reason).toBe("chain_wait")
			local _, r2 = solve(R, "t", from, "Lot")
			expect(r2.stop == s2).toBe(true)
			expect(R:holding("t") == s2).toBe(true)
			expect(R:reserved(s1)).toBe(0)
		end)
		it("keeps its route and waits when no way through is free", function()
			local R, from, s1, _, B1, B2, S = chained()
			R:reroute("t", from, "Lot", { now = 0 })
			local _, r = solve(R, "t", from, "Lot")
			local chain = {
				mount = S,
				side = FRONT,
				free = function(B)
					return B ~= B1 and B ~= B2
				end,
			}
			R:reroute("t", from, "Lot", { now = 3, held = true, chain = chain })
			local status, r2 = solve(R, "t", from, "Lot")
			expect(status).toBe("found")
			expect(r2 == r).toBe(true)
			expect(R:holding("t") == s1).toBe(true)
		end)
		it("checks a way only past the signal the train waits at", function()
			-- a chain past P2's mount, which the way to P1 never reaches: P1 stays
			local R, from, s1, s2, B1 = chained()
			R:reroute("t", from, "Lot", { now = 0 })
			solve(R, "t", from, "Lot")
			local chain = {
				mount = s2.mount,
				side = FRONT,
				free = function(B)
					return B ~= B1
				end,
			}
			R:reroute("t", from, "Lot", { now = 3, held = true, chain = chain })
			local _, r2 = solve(R, "t", from, "Lot")
			expect(r2.stop == s1).toBe(true)
		end)
	end)

	describe("routing: timers after a new station", function()
		it("wait at least half an interval, in the train's own slot", function()
			local n, S, P1, P2 = twoPlatforms(2100)
			local R = Routing.new(n, { penalties = SWITCH_PENALTIES })
			R:setStops({ stop(1, "A", P1), stop(2, "B", P2) })
			local from = { mount = S, side = FRONT }
			R:reroute("t", from, "A", { now = 0 })
			solve(R, "t", from, "A")
			-- sent to B 7 s in, as Control.setStation does: its slot at 10 s is too soon
			R:forget("t", true)
			R:reroute("t", from, "B", { now = 7 })
			solve(R, "t", from, "B")
			expect(select(3, R:reroute("t", from, "B", { now = 17 }))).toBeNil()
			expect(select(3, R:reroute("t", from, "B", { now = 20 }))).toBe("timer")
		end)
		it("keep the next slot when it is far enough off", function()
			local n, S, P1, P2 = twoPlatforms(2100)
			local R = Routing.new(n, { penalties = SWITCH_PENALTIES })
			R:setStops({ stop(1, "A", P1), stop(2, "B", P2) })
			local from = { mount = S, side = FRONT }
			R:reroute("t", from, "A", { now = 0 })
			solve(R, "t", from, "A")
			R:forget("t", true)
			R:reroute("t", from, "B", { now = 2 })
			solve(R, "t", from, "B")
			expect(select(3, R:reroute("t", from, "B", { now = 10 }))).toBe("timer")
		end)
	end)

	describe("routing: parking lot", function()
		-- S -> J, and J's three branches to platforms P1, P2, and P3 (2000, 2100, and 2200 from
		-- S), each a stop of the station "Lot" in a block of its own; five trains at S go there
		-- one after another
		local n = newNet()
		local S, J = mount(n, -STEP, 0), mount(n, 0, 0)
		link(n, S, FRONT, J, BACK, 1000)
		local P, PB = {}, {}
		for i = 1, 3 do
			local A = mount(n, STEP, (i - 2) * STEP)
			P[i] = mount(n, 2 * STEP, (i - 2) * STEP)
			link(n, J, FRONT, A, BACK, 500)
			PB[i] = link(n, A, FRONT, P[i], BACK, 400 + 100 * i)
			signal(A)
		end
		finish(n)
		for i = 1, 3 do
			PB[i] = PB[i].block
		end
		local from = { mount = S, side = FRONT }
		local TRAINS = { "t1", "t2", "t3", "t4", "t5" }

		-- the stops for a case: limits, priorities, enabled, and trains, by platform
		local function lot(case)
			local stops = {}
			for i = 1, 3 do
				stops[i] = stop(i, "Lot", P[i], {
					limit = case.limits and case.limits[i],
					priority = case.priority and case.priority[i],
					enabled = case.enabled and case.enabled[i],
					trains = case.trains and case.trains[i],
				})
			end
			return stops
		end

		-- no stop takes more trains than its limit
		local function withinLimits(R, stops)
			for _, s in stops do
				if s.limit then
					expect(R:reserved(s) + (s.trains or 0) <= s.limit).toBe(true)
				end
			end
		end

		-- where each train goes: a platform number, or "full"
		local cases = {
			{
				name = "fills each platform to its limit and leaves the rest full",
				limits = { 1, 1, 1 },
				want = { 1, 2, 3, "full", "full" },
			},
			{
				name = "takes the highest priority first",
				limits = { 1, 1, 1 },
				priority = { nil, nil, 60 },
				want = { 3, 1, 2, "full", "full" },
			},
			{
				name = "takes a lower priority only once the higher ones are full",
				limits = { 1, 1, 1 },
				priority = { 40, 40, nil },
				want = { 3, 1, 2, "full", "full" },
			},
			{
				name = "puts a second train at a platform with a limit of 2 once the rest are full",
				limits = { 2, 1, 1 },
				want = { 1, 2, 3, 1, "full" },
			},
			{
				name = "skips a closed platform",
				limits = { 1, 1, 1 },
				enabled = { nil, false, nil },
				want = { 1, 3, "full", "full", "full" },
			},
			{
				name = "takes a limit of 0 as closed",
				limits = { 0, 1, 1 },
				want = { 2, 3, "full", "full", "full" },
			},
			{
				name = "counts trains it doesn't route toward the limit",
				limits = { 2, 1, 1 },
				trains = { 1, nil, nil },
				want = { 2, 3, 1, "full", "full" },
			},
			{
				name = "sends the trains the full platforms leave to one with no limit",
				limits = { nil, 1, 1 },
				want = { 1, 2, 3, 1, 1 },
			},
			{
				name = "spreads trains over platforms with no limit",
				want = { 1, 2, 3, 1, 2 },
			},
		}
		for _, case in cases do
			it(case.name, function()
				local stops = lot(case)
				local R = Routing.new(n)
				R:setStops(stops)
				for i, key in TRAINS do
					local status, r = solve(R, key, from, "Lot")
					local want = case.want[i]
					if want == "full" then
						expect(status).toBe("full")
						expect(R:holding(key)).toBeNil()
					else
						expect(status).toBe("found")
						expect(r.stop == stops[want]).toBe(true)
						expect(R:holding(key) == stops[want]).toBe(true)
					end
					withinLimits(R, stops)
				end
			end)
		end
		it("gives a freed platform to a waiting train at once", function()
			local stops = lot({ limits = { 1, 1, 1 } })
			local R = Routing.new(n)
			R:setStops(stops)
			for _, key in TRAINS do
				solve(R, key, from, "Lot")
			end
			-- a full result is kept while nothing frees
			local searches = R.stats.searches
			expect(R:route("t4", from, "Lot")).toBe("full")
			expect(R.stats.searches).toBe(searches)
			-- t1 leaves for another station: t4 gets P1 on its next call, not after retrySeconds
			R:route("t1", from, "Away")
			expect(R:reserved(stops[1])).toBe(0)
			expect(R:route("t4", from, "Lot")).toBe("pending")
			local s4, r4 = solve(R, "t4", from, "Lot")
			expect(s4).toBe("found")
			expect(r4.stop == stops[1]).toBe(true)
			withinLimits(R, stops)
			-- t2 is gone: t5 gets P2
			R:forget("t2")
			local s5, r5 = solve(R, "t5", from, "Lot")
			expect(s5).toBe("found")
			expect(r5.stop == stops[2]).toBe(true)
			withinLimits(R, stops)
			-- t1 comes back to a full lot
			expect(solve(R, "t1", from, "Lot")).toBe("full")
		end)
		it("counts a train standing at a platform to leave until it goes", function()
			local stops = lot({ limits = { 1, 1, 1 } })
			local R = Routing.new(n)
			R:setStops(stops)
			for _, key in { "t1", "t2", "t3" } do
				solve(R, key, from, "Lot")
			end
			-- t1 is sent away but still stands at P1: the lot stays full
			local p1 = R:holding("t1")
			R:forget("t1")
			R:park("t1", p1)
			expect(R:reserved(p1)).toBe(1)
			expect(solve(R, "t4", from, "Lot")).toBe("full")
			-- setStops keeps it standing there
			R:setStops(stops)
			expect(R:reserved(p1)).toBe(1)
			-- once it leaves, t4 takes P1
			R:unpark("t1")
			expect(R:reserved(p1)).toBe(0)
			local s4, r4 = solve(R, "t4", from, "Lot")
			expect(s4).toBe("found")
			expect(r4.stop == p1).toBe(true)
			withinLimits(R, stops)
		end)
		it("keeps a platform for its train when the train searches again", function()
			local stops = lot({ limits = { 1, 1, 1 } })
			local R = Routing.new(n)
			R:setStops(stops)
			for _, key in TRAINS do
				solve(R, key, from, "Lot")
			end
			for _, key in { "t1", "t2", "t3" } do
				local status, r = solve(R, key, from, "Lot", { fresh = true })
				expect(status).toBe("found")
				expect(r.stop == R:holding(key)).toBe(true)
			end
			withinLimits(R, stops)
		end)
		it("opens a platform whose limit went up after stopsChanged", function()
			local stops = lot({ limits = { 1, 1, 1 } })
			local R = Routing.new(n)
			R:setStops(stops)
			for _, key in TRAINS do
				solve(R, key, from, "Lot")
			end
			stops[3].limit = 2
			R:stopsChanged()
			local status, r = solve(R, "t4", from, "Lot")
			expect(status).toBe("found")
			expect(r.stop == stops[3]).toBe(true)
			expect(solve(R, "t5", from, "Lot")).toBe("full")
			withinLimits(R, stops)
		end)
		it("moves a waiting train from a blocked platform to a free one", function()
			-- P1 takes two trains; t1 parks there and t2, waiting behind it, takes P3
			local stops = lot({ limits = { 2, 1, 1 } })
			local trains = {}
			local R = Routing.new(n, {
				penalties = { carUnits = 1 },
				blockTrains = function(B)
					return trains[B]
				end,
			})
			R:setStops(stops)
			for _, key in { "t1", "t2", "t3" } do
				solve(R, key, from, "Lot")
			end
			expect(R:holding("t2") == stops[1]).toBe(true)
			trains[PB[1]] = { { id = "t1", state = "parked" } }
			-- P1: 2000 + 2 x 500 / 2 + 70 = 2570; P3 2200 is more than 10% cheaper
			R:reroute("t2", from, "Lot", { now = 0 })
			local _, _, reason = R:reroute("t2", from, "Lot", { now = R.P.rerouteSeconds })
			expect(reason).toBe("timer")
			local _, r = solve(R, "t2", from, "Lot")
			expect(r.stop == stops[3]).toBe(true)
			expect(R:reserved(stops[1])).toBe(1)
			expect(R:reserved(stops[3])).toBe(1)
			withinLimits(R, stops)
		end)
		it("starts a search over when its platform fills while it runs", function()
			local stops = lot({ limits = { 1, 1, 1 } })
			local R = Routing.new(n, { penalties = { checkEvery = 1 } })
			R:setStops(stops)
			R:route("t1", from, "Lot")
			-- the search finds P1, then P1 fills with a train the router doesn't route
			while not R.searches.t1.best do
				R:step(0)
			end
			expect(R:pending("t1")).toBe(true)
			stops[1].trains = 1
			local status, r = solve(R, "t1", from, "Lot")
			expect(status).toBe("found")
			expect(r.stop == stops[2]).toBe(true)
			expect(R.stats.restarts).toBe(1)
		end)
	end)

	describe("routing: cache", function()
		local n = newNet()
		local ms = line(n, 5)
		finish(n)
		local trains = {}
		local current = n
		local R = Routing.new(function()
			return current
		end, {
			blockTrains = function(B)
				return trains[B]
			end,
		})
		R:setStops({ stop(1, "end", ms[5]) })
		local from = { mount = ms[1], side = FRONT }
		it("gives the cached route while the network is unchanged", function()
			local _, r = solve(R, "t", from, "end")
			local searches, hits = R.stats.searches, R.stats.hits
			local status, again = R:route("t", from, "end")
			expect(status).toBe("found")
			expect(again == r).toBe(true)
			-- further along the route, and with other trains about, it is still cached
			trains = { [n.blocks[1]] = { { id = "x", state = "moving" } } }
			local status2, again2 = R:route("t", { mount = ms[3], side = FRONT }, "end")
			expect(status2).toBe("found")
			expect(again2 == r).toBe(true)
			expect(R.stats.searches).toBe(searches)
			expect(R.stats.hits).toBe(hits + 2)
			trains = {}
		end)
		it("searches again from off the route", function()
			expect(R:route("t", { mount = ms[1], side = BACK }, "end")).toBe("pending")
			-- facing the dead end, there is no path, and that replaces the route
			expect(solve(R, "t", { mount = ms[1], side = BACK }, "end")).toBe("none")
			expect(solve(R, "t", from, "end", { fresh = true })).toBe("found")
		end)
		it("drops routes and the graph when the network's version changes", function()
			local _, r = solve(R, "t", from, "end")
			local graph = R.graph
			n.version += 1000
			local status, live = R:route("t", from, "end")
			expect(status).toBe("pending")
			expect(live).toBeNil()
			local _, r2 = solve(R, "t", from, "end")
			expect(r2 ~= r).toBe(true)
			expect(R.graph ~= graph).toBe(true)
			expect(r2.version).toBe(n.version)
		end)
		it("drops them when another network replaces it", function()
			local _, r = solve(R, "t", from, "end")
			local m = newNet()
			local ms2 = line(m, 3)
			finish(m)
			current = m
			R:setStops({ stop(1, "end", ms2[3]) })
			local status = R:route("t", { mount = ms2[1], side = FRONT }, "end")
			expect(status).toBe("pending")
			local _, r2 = solve(R, "t", { mount = ms2[1], side = FRONT }, "end")
			expect(r2 ~= r).toBe(true)
			expect(near(r2.cost, 2 * STEP)).toBe(true)
			current = n
		end)
		it("waits for a train still placed on an older network", function()
			local m = newNet()
			local old = line(m, 2)
			finish(m)
			local searches = R.stats.searches
			local status, live = R:route("s", { link = m.links[1], dir = 1, s = 0 }, "end")
			expect(status).toBe("pending")
			expect(live).toBeNil()
			expect(R:pending("s")).toBe(false)
			expect(R.stats.searches).toBe(searches)
			local _ = old
		end)
		it("keeps a no-path result until a fresh search", function()
			local m = newNet()
			local a = line(m, 2)
			local b = line(m, 2, 0, 4000)
			finish(m)
			current = m
			R:setStops({ stop(1, "far", b[2]) })
			local f = { mount = a[1], side = FRONT }
			expect(solve(R, "t", f, "far")).toBe("none")
			local searches = R.stats.searches
			expect(R:route("t", f, "far")).toBe("none")
			expect(R.stats.searches).toBe(searches)
			expect(R:route("t", f, "far", { fresh = true })).toBe("pending")
			current = n
		end)
	end)

	describe("routing: reservations", function()
		local n = newNet()
		local ms = line(n, 5)
		finish(n)
		local from = { mount = ms[1], side = FRONT }
		local R = Routing.new(n)
		local s1 = stop(1, "end", ms[5], { limit = 1 })
		R:setStops({ s1 })
		it("stay when the network's version changes", function()
			expect(solve(R, "t", from, "end")).toBe("found")
			expect(R:reserved(s1)).toBe(1)
			n.version += 1000
			expect(R:route("t", from, "end")).toBe("pending")
			expect(R:reserved(s1)).toBe(1)
			expect(solve(R, "u", from, "end")).toBe("full")
			local status, r = solve(R, "t", from, "end")
			expect(status).toBe("found")
			expect(r.stop == s1).toBe(true)
			expect(r.version).toBe(n.version)
		end)
		it("move to the stop with the same id and name in a new list", function()
			local s2 = stop(1, "end", ms[5], { limit = 1 })
			R:setStops({ s2 })
			expect(R:holding("t") == s2).toBe(true)
			expect(R:reserved(s2)).toBe(1)
			expect(solve(R, "u", from, "end")).toBe("full")
		end)
		it("are let go when their stop is gone", function()
			local s3 = stop(2, "end", ms[4], { limit = 1 })
			R:setStops({ s3 })
			expect(R:holding("t")).toBeNil()
			local status, r = solve(R, "u", from, "end")
			expect(status).toBe("found")
			expect(r.stop == s3).toBe(true)
			expect(solve(R, "t", from, "end")).toBe("full")
		end)
	end)

	describe("routing: slices", function()
		local n, grid = lattice()
		local target = grid[ROWS][COLS - 1]
		local from = { mount = grid[1][1], side = FRONT }
		it("gives the same route whole or in many slices", function()
			local R = Routing.new(n)
			R:setStops({ stop(1, "far", target) })
			local _, r = solve(R, "t", from, "far")
			local S = Routing.new(n)
			S:setStops({ stop(1, "far", target) })
			expect(S:route("t", from, "far")).toBe("pending")
			local calls = 0
			-- a deadline already past still does checkEvery nodes per call
			while S:pending("t") and calls < 100000 do
				S:step(0)
				calls += 1
				if S:pending("t") then
					expect(S:route("t", from, "far")).toBe("pending")
				end
			end
			local r2 = S:current("t")
			expect(calls > 10).toBe(true)
			expect(r2.status).toBe("found")
			expect(near(r2.cost, r.cost)).toBe(true)
			expect(#r2.nodes).toBe(#r.nodes)
		end)
	end)

	describe("routing: 5,000 mounts", function()
		local n, grid
		-- the time a tick gives the mod, which route searches share with the rest
		local share = require("../settings").tickSeconds
		-- Runs key's search a slice at a time, each slice given share; gives the status, the
		-- route, the seconds in all, the slices, and the longest slice.
		local function sliced(R, key, from, group, opts)
			R:route(key, from, group, opts)
			local total, slices, longest = 0, 0, 0
			while R:pending(key) and slices < 100000 do
				local t0 = os.clock()
				R:step(t0 + share)
				local dt = os.clock() - t0
				total += dt
				slices += 1
				longest = math.max(longest, dt)
			end
			local cur = R:current(key)
			return cur.status, cur, total, slices, longest
		end
		local function ms(seconds: number): string
			return string.format("%.2f ms", seconds * 1000)
		end
		it("builds the lattice", function()
			n, grid = lattice()
			expect(#n.mountList).toBe(ROWS * COLS)
		end)
		it("finds the far stop cold and warm, a slice at a time", function()
			local trains = {}
			for i, B in n.blocks do
				if i % 7 == 0 then
					trains[B] = { { id = "other", state = "moving" } }
				end
			end
			local stops = {
				stop(1, "far", grid[ROWS][COLS - 1]),
				stop(2, "far", grid[ROWS // 2][COLS - 1]),
				stop(3, "far", grid[ROWS][COLS // 2], { limit = 1, trains = 1 }),
			}
			local from = { mount = grid[1][1], side = FRONT }
			local R = Routing.new(n, {
				blockTrains = function(B)
					return trains[B]
				end,
			})
			R:setStops(stops)
			-- cold: the graph is built first, in the same slices
			local status, r, cold, coldSlices, coldLongest = sliced(R, "t", from, "far")
			expect(status).toBe("found")
			expect(r.stop.id == 1 or r.stop.id == 2).toBe(true)
			local graph = R.stats.graphSeconds
			-- warm: the graph is cached and a fresh search runs
			local status2, r2, warm, warmSlices, warmLongest =
				sliced(R, "t", from, "far", { fresh = true })
			expect(status2).toBe("found")
			expect(r2.cost).toBeCloseTo(r.cost, 2)
			local warmPops = R.stats.last.pops
			-- cached: the route stands, with no search
			local t0 = os.clock()
			local hits = 1000
			for _ = 1, hits do
				R:route("t", from, "far")
			end
			local cached = (os.clock() - t0) / hits
			-- the worst case: a stop no train can reach facing this way, so every node is
			-- searched
			R:setStops({ stop(9, "hidden", grid[ROWS][COLS], { side = BACK }) })
			local status3, _, all, allSlices, allLongest = sliced(R, "h", from, "hidden")
			expect(status3).toBe("none")
			local allPops = R.stats.last.pops
			local longest = math.max(coldLongest, warmLongest, allLongest)
			print(
				string.format(
					"routing %d mounts, %d rails, %d blocks, %s slices: "
						.. "cold %s in %d slices (graph %s), warm %s in %d slices (%d nodes), "
						.. "every node %s in %d slices (%d nodes), cached %.4f ms, "
						.. "longest slice %s",
					#n.mountList,
					#n.links,
					#n.blocks,
					ms(share),
					ms(cold),
					coldSlices,
					ms(graph),
					ms(warm),
					warmSlices,
					warmPops,
					ms(all),
					allSlices,
					allPops,
					cached * 1000,
					ms(longest)
				)
			)
			expect(coldSlices > 1).toBe(true)
			-- no slice runs over twice its time share
			expect(longest <= 2 * share).toBe(true)
		end)
		it("finds the costs Dijkstra's search finds, taking fewer nodes", function()
			local trains = {}
			for i, B in n.blocks do
				if i % 5 == 0 then
					trains[B] = {
						{
							id = "other",
							state = if i % 2 == 0 then "moving" else "waiting",
							waited = 30,
						},
					}
				end
			end
			local function router(estimate: boolean)
				local R = Routing.new(n, {
					penalties = { estimate = estimate },
					blockTrains = function(B)
						return trains[B]
					end,
				})
				R:setStops({
					stop(1, "far", grid[ROWS][COLS - 1]),
					stop(2, "far", grid[ROWS // 2][COLS - 1]),
					stop(3, "mid", grid[ROWS // 2][COLS // 2]),
					stop(4, "near", grid[2][3]),
				})
				return R
			end
			local A, D = router(true), router(false)
			local fewer = 0
			for _, start in { { 1, 1 }, { ROWS, 1 }, { ROWS // 3, 2 } } do
				for _, group in { "far", "mid", "near" } do
					local from = { mount = grid[start[1]][start[2]], side = FRONT }
					local key = `{start[1]}:{start[2]}:{group}`
					local sa, ra = solve(A, key, from, group)
					local pa = A.stats.last.pops
					local sd, rd = solve(D, key, from, group)
					local pd = D.stats.last.pops
					expect(sa).toBe(sd)
					if ra and rd then
						expect(ra.cost).toBeCloseTo(rd.cost, 3)
						expect(ra.stop.id).toBe(rd.stop.id)
					end
					expect(pa <= pd).toBe(true)
					if pa < pd then
						fewer += 1
					end
				end
			end
			expect(fewer > 0).toBe(true)
		end)
	end)
end
