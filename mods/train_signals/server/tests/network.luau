--!nonstrict
-- The network build's tests, on stand-in rail mounts: which mounts and rails it finds from
-- the signals, its blocks, which of two signals on one side counts, and ids that stay the
-- same from one build to the next.

local Network = require("../network")

local FRONT, BACK = Network.FRONT, Network.BACK
local STEP = 400

-- A stand-in rail mount component at (x, y), Front along +X, standing upright.
local function mount(x: number, y: number)
	local grid = {
		ToWorld = function(_, v)
			return v
		end,
	}
	return {
		alive = true,
		type = { name = "BrickComponentType_RailMount" },
		brick = {
			grid = grid,
			position = Vector3(x, y, 0),
			orientation = Enum.Orientation.Z_Positive_0,
			asset = "PB_RailMount",
		},
		outputWires = {},
		inputWires = {},
		forwardBranch = 0,
		backwardBranch = 0,
	}
end

-- A rail from a's Front to b's Back, as the game wires it.
local function link(a, b)
	table.insert(
		a.outputWires,
		{ output = { name = "front" }, target = b, input = { name = "back" } }
	)
	table.insert(
		b.inputWires,
		{ input = { name = "back" }, source = a, output = { name = "front" } }
	)
end

local seq = 0
local function signal(c, side: number?)
	seq += 1
	return { id = seq, c = { alive = true }, mount = c, side = side or FRONT, chain = false }
end

-- count mounts STEP apart along +X, each linked to the next.
local function line(count: number)
	local ms = {}
	for i = 1, count do
		ms[i] = mount((i - 1) * STEP, 0)
		if i > 1 then
			link(ms[i - 1], ms[i])
		end
	end
	return ms
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("network build", function()
		it("finds every mount and rail a signal's track reaches", function()
			local ms = line(5)
			local n = Network.buildNow({ signal(ms[3]) })
			expect(#n.mountList).toBe(5)
			expect(#n.links).toBe(4)
			for _, L in n.links do
				expect(L.len).toBeCloseTo(STEP, 1)
			end
		end)
		it("leaves out track no signal reaches", function()
			local ms = line(3)
			local other = line(2)
			local n = Network.buildNow({ signal(ms[1]) })
			expect(n.mounts[other[1]]).toBeNil()
			expect(#n.mountList).toBe(3)
		end)
		it("splits blocks at the signals", function()
			local ms = line(5)
			local n = Network.buildNow({ signal(ms[2]), signal(ms[4]) })
			local blocks = {}
			for _, L in n.links do
				blocks[L.block] = true
			end
			local count = 0
			for _ in blocks do
				count += 1
			end
			expect(count).toBe(3)
			local M1, M2 = n.mounts[ms[1]], n.mounts[ms[2]]
			expect(M1.sides[FRONT][1].block.id).never.toBe(M2.sides[FRONT][1].block.id)
			expect(n.mounts[ms[3]].sides[BACK][1].block.id).toBe(M2.sides[FRONT][1].block.id)
		end)
		it("keeps a side for the signal placed first", function()
			local ms = line(3)
			local first, second = signal(ms[2]), signal(ms[2])
			for _ = 1, 3 do
				local n = Network.buildNow({ first, second })
				expect(n.mounts[ms[2]].sig[FRONT] == first).toBe(true)
				expect(n.sigErr[first]).toBeNil()
				expect(n.sigErr[second]).never.toBeNil()
			end
		end)
		it("gives the same ids in every build", function()
			local ms = line(6)
			local sigs = { signal(ms[2]), signal(ms[5]), signal(ms[3]) }
			local function ids()
				local n = Network.buildNow(sigs)
				local out = {}
				for i, c in ms do
					local M = n.mounts[c]
					local L = M.sides[FRONT][1]
					out[i] = `{M.id}:{L and L.id or 0}:{L and L.block.id or 0}`
				end
				return table.concat(out, ",")
			end
			local a = ids()
			for _ = 1, 4 do
				expect(ids()).toBe(a)
			end
		end)
	end)

	describe("network steps", function()
		it("tries a failed build again later", function()
			while Network.stats().building do
				Network.step(os.clock() + 1, {})
			end
			local bad = setmetatable({}, {
				__index = function()
					error("a signal the build can't read")
				end,
			})
			Network.invalidate({})
			local before = Network.current()
			expect(Network.step(os.clock() + 1, { bad })).toBe(true)
			expect(Network.stats().building).toBe(false)
			expect(Network.pending()).toBe(true)
			-- not at once
			expect(Network.step(os.clock() + 1, { bad })).toBe(false)
			expect(Network.current() == before).toBe(true)
		end)
		it("builds past a mount removed while it runs", function()
			local ms = line(4)
			local reads = 0
			local removed = ms[3]
			ms[3] = nil
			local wires = removed.outputWires
			removed.outputWires = nil
			setmetatable(removed, {
				__index = function(_, k)
					if k == "outputWires" then
						reads += 1
						return wires
					end
					return nil
				end,
			})
			-- removed once the build has queued it
			local brick = removed.brick
			removed.brick = nil
			local mt = getmetatable(removed)
			local index = mt.__index
			mt.__index = function(t, k)
				if k == "brick" then
					t.alive = false
					return brick
				end
				return index(t, k)
			end
			local n = Network.buildNow({ signal(ms[1]) })
			expect(reads).toBe(0)
			expect(#n.mounts[removed].wires).toBe(0)
			expect(#n.mountList).toBe(3)
		end)
	end)

	describe("branch clamping", function()
		local M = { sides = { { 1, 2, 3 }, {} } }
		it("keeps a whole index within the junction's branches", function()
			expect(Network.clampBranch(M, FRONT, 1)).toBe(1)
			expect(Network.clampBranch(M, FRONT, 7)).toBe(2)
			expect(Network.clampBranch(M, FRONT, -2)).toBe(0)
			expect(Network.clampBranch(M, FRONT, 1.8)).toBe(1)
		end)
		it("gives 0 for anything that isn't a number, and on a side with no rails", function()
			expect(Network.clampBranch(M, FRONT, nil)).toBe(0)
			expect(Network.clampBranch(M, FRONT, 0 / 0)).toBe(0)
			expect(Network.clampBranch(M, BACK, 3)).toBe(0)
		end)
	end)
end
