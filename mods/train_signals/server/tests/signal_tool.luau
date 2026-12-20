--!nonstrict
-- The Rail Signal Tool's tests: the prefab layout math, the side a shot picks, what a shot
-- does at a mount, and a shot carried out by a fake doer on fake bricks, which records what
-- it was asked to do.

local SignalTool = require("../signal_tool")
local Network = require("../network")

local FRONT, BACK = Network.FRONT, Network.BACK
local MESSAGES = SignalTool.MESSAGES

-- A fake mount at p ({ x, y, z }) heading quarter turns, its survey's grid holding bricks.
local function survey(p, quarter: number, side: number, existing, bricks)
	local grid = {
		bricks = bricks or {},
	}
	function grid:InBox(a, _b)
		local out = {}
		for _, br in self.bricks do
			if br.position == a then
				table.insert(out, br)
			end
		end
		return out
	end
	local mount = {
		brick = { position = Vector3i(p[1], p[2], p[3]) },
		type = { inputs = { { name = "forwardBranch" }, { name = "backwardBranch" } } },
	}
	return {
		mount = mount,
		side = side,
		quarter = quarter,
		grid = grid,
		existing = existing,
	}
end

-- A fake gate brick of kind at at ({ x, y, z }).
local function gateBrick(kind: string, at)
	local comp = {
		type = { name = "train_signals:" .. kind, outputs = { { name = "Mount" } } },
		outputWires = {},
	}
	local br = {
		asset = Content.BrickAsset.Get(SignalTool.PREFABS[kind].gate),
		position = Vector3i(at[1], at[2], at[3]),
		components = { comp },
	}
	comp.brick = br
	return br, comp
end

-- A doer that records each call; build gives report (default: everything placed), and
-- wire gives wired (default true). onBuild(place), optional, runs before build answers.
local function doer(report, wired, onBuild)
	local d = { builds = {}, wires = {} }
	d.build = function(_player, tag, description, deletes, place)
		table.insert(
			d.builds,
			{ tag = tag, description = description, deletes = deletes, place = place }
		)
		if onBuild then
			onBuild(place)
		end
		return report or { bricksPlaced = 10, bricksDeleted = #deletes, messages = {} }
	end
	d.wire = function(_player, tag, description, gate, output, mount, input)
		table.insert(d.wires, {
			tag = tag,
			description = description,
			gate = gate,
			output = output,
			mount = mount,
			input = input,
		})
		return if wired == nil then true else wired
	end
	return d
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("signal tool layout", function()
		it("turns a quarter turn from +X to +Y", function()
			local v = SignalTool.turn({ 10, 0, 5 }, 1)
			expect(v[1]).toBe(0)
			expect(v[2]).toBe(10)
			expect(v[3]).toBe(5)
			local w = SignalTool.turn({ 0, -40, 0 }, 1)
			expect(w[1]).toBe(40)
			expect(w[2]).toBe(0)
		end)
		it("turns four quarter turns back to the start", function()
			local v = SignalTool.turn({ 3, -7, 2 }, 4)
			expect(v[1]).toBe(3)
			expect(v[2]).toBe(-7)
		end)
		it("rounds a heading to the nearest quarter turn", function()
			expect(SignalTool.quarter(1, 0)).toBe(0)
			expect(SignalTool.quarter(0, 1)).toBe(1)
			expect(SignalTool.quarter(-1, 0)).toBe(2)
			expect(SignalTool.quarter(0, -1)).toBe(3)
			expect(SignalTool.quarter(0.9, 0.3)).toBe(0)
		end)
		for kind, spec in SignalTool.PREFABS do
			it(
				`lines {kind}'s missing mount up with the real one on every heading and side`,
				function()
					for q = 0, 3 do
						for _, side in { FRONT, BACK } do
							local L = SignalTool.layout(spec, { 1000, -2000, 100 }, q, side)
							local m = SignalTool.turn(spec.mountAt, L.quarter)
							expect(L.position[1] + m[1]).toBe(1000)
							expect(L.position[2] + m[2]).toBe(-2000)
							expect(L.position[3] + m[3]).toBe(100)
							expect(#L.bricks).toBe(#spec.bricks)
						end
					end
				end
			)
			it(`turns {kind} half round for the other side`, function()
				local f = SignalTool.layout(spec, { 0, 0, 100 }, 0, FRONT)
				local b = SignalTool.layout(spec, { 0, 0, 100 }, 0, BACK)
				expect((b.quarter - f.quarter) % 4).toBe(2)
				-- the gate stands on the other side of the track, mirrored through the mount
				expect(b.gateAt[1]).toBe(-f.gateAt[1])
				expect(b.gateAt[2]).toBe(-f.gateAt[2])
				expect(b.gateAt[3]).toBe(f.gateAt[3])
			end)
			it(`has one {kind} gate in its prefab`, function()
				local gates = 0
				for _, b in spec.bricks do
					if b.asset == spec.gate then
						gates += 1
					end
				end
				expect(gates).toBe(1)
				expect(spec.side == "front" or spec.side == "back").toBe(true)
			end)
		end
	end)

	describe("signal tool side", function()
		it("picks the Front when the player faces the way the Front points", function()
			expect(SignalTool.sideFor(1, 0, 0.9, 0.1)).toBe(FRONT)
			expect(SignalTool.sideFor(0, 1, 0.2, 0.8)).toBe(FRONT)
		end)
		it("picks the Back when the player faces the other way", function()
			expect(SignalTool.sideFor(1, 0, -0.9, 0.3)).toBe(BACK)
			expect(SignalTool.sideFor(0, -1, 0, 1)).toBe(BACK)
		end)
		it("picks the Front facing straight across the track", function()
			expect(SignalTool.sideFor(1, 0, 0, 1)).toBe(FRONT)
		end)
	end)

	describe("signal tool decisions", function()
		it("places where no signal is wired", function()
			expect(SignalTool.decide("rail_signal", nil)).toBe("place")
		end)
		it("removes its own signal of the same kind", function()
			expect(SignalTool.decide("rail_signal", { kind = "rail_signal", ours = true })).toBe(
				"remove"
			)
			expect(SignalTool.decide("chain_signal", { kind = "chain_signal", ours = true })).toBe(
				"remove"
			)
		end)
		it("switches its own signal of the other kind", function()
			expect(SignalTool.decide("chain_signal", { kind = "rail_signal", ours = true })).toBe(
				"convert"
			)
			expect(SignalTool.decide("rail_signal", { kind = "chain_signal", ours = true })).toBe(
				"convert"
			)
		end)
		it("leaves a signal it didn't place alone", function()
			expect(SignalTool.decide("rail_signal", { kind = "rail_signal", ours = false })).toBe(
				"taken"
			)
			expect(SignalTool.decide("chain_signal", { kind = "rail_signal", ours = false })).toBe(
				"taken"
			)
		end)
		it("describes each action for the undo history", function()
			expect(SignalTool.description("place", "rail_signal")).toBe("Place a Rail Signal")
			expect(SignalTool.description("remove", "chain_signal")).toBe("Remove a Chain Signal")
			expect(SignalTool.description("convert", "chain_signal", "rail_signal")).toBe(
				"Switch a Rail Signal to a Chain Signal"
			)
		end)
	end)

	describe("signal tool shots", function()
		local P = { 500, 700, 100 }

		it("places and wires a Rail Signal under one merge tag", function()
			local s = survey(P, 1, FRONT)
			local L = SignalTool.layout(SignalTool.PREFABS.rail_signal, P, 1, FRONT)
			local gb = gateBrick("rail_signal", L.gateAt)
			local d = doer(nil, nil, function()
				table.insert(s.grid.bricks, gb)
			end)
			local action, message = SignalTool.apply(nil, s, "rail_signal", "tag.1", d)
			expect(action).toBe("place")
			expect(message).toBe(nil)
			expect(#d.builds).toBe(1)
			expect(#d.builds[1].deletes).toBe(0)
			expect(d.builds[1].place.position).toBe(
				Vector3i(L.position[1], L.position[2], L.position[3])
			)
			expect(d.builds[1].place.orientation).toBe(Enum.Orientation.Z_Positive_90)
			expect(#d.wires).toBe(1)
			expect(d.wires[1].tag).toBe("tag.1")
			expect(d.builds[1].tag).toBe("tag.1")
			expect(d.wires[1].input.name).toBe("forwardBranch")
			expect(d.wires[1].output.name).toBe("Mount")
			expect(d.wires[1].mount == s.mount).toBe(true)
		end)
		it("wires a signal on the Back into Backward Branch", function()
			local s = survey(P, 0, BACK)
			local L = SignalTool.layout(SignalTool.PREFABS.chain_signal, P, 0, BACK)
			local gb = gateBrick("chain_signal", L.gateAt)
			local d = doer(nil, nil, function()
				table.insert(s.grid.bricks, gb)
			end)
			local _, message = SignalTool.apply(nil, s, "chain_signal", "tag.2", d)
			expect(message).toBe(nil)
			expect(d.wires[1].input.name).toBe("backwardBranch")
			expect(d.builds[1].place.orientation).toBe(Enum.Orientation.Z_Positive_180)
		end)
		it("removes its own signal of the same kind without placing", function()
			local own = { { id = 1 }, { id = 2 }, { id = 3 } }
			local s = survey(P, 0, FRONT, { kind = "rail_signal", ours = true, bricks = own })
			local d = doer({ bricksDeleted = 3, messages = {} })
			local action, message = SignalTool.apply(nil, s, "rail_signal", "tag.3", d)
			expect(action).toBe("remove")
			expect(message).toBe(nil)
			expect(#d.builds[1].deletes).toBe(3)
			expect(d.builds[1].place).toBe(nil)
			expect(#d.wires).toBe(0)
		end)
		it("switches a signal by deleting it and placing the other in one step", function()
			local own = { { id = 1 }, { id = 2 } }
			local s = survey(P, 2, FRONT, { kind = "rail_signal", ours = true, bricks = own })
			local L = SignalTool.layout(SignalTool.PREFABS.chain_signal, P, 2, FRONT)
			local gb = gateBrick("chain_signal", L.gateAt)
			local d = doer(nil, nil, function()
				table.insert(s.grid.bricks, gb)
			end)
			local action, message = SignalTool.apply(nil, s, "chain_signal", "tag.4", d)
			expect(action).toBe("convert")
			expect(message).toBe(nil)
			expect(#d.builds).toBe(1)
			expect(#d.builds[1].deletes).toBe(2)
			expect(d.builds[1].place ~= nil).toBe(true)
			expect(d.builds[1].description).toBe("Switch a Rail Signal to a Chain Signal")
			expect(#d.wires).toBe(1)
		end)
		it("refuses a side another signal is wired to", function()
			local s = survey(P, 0, FRONT, { kind = "chain_signal", ours = false })
			local d = doer()
			local action, message = SignalTool.apply(nil, s, "rail_signal", "tag.5", d)
			expect(action).toBe("taken")
			expect(message).toBe(MESSAGES.TAKEN)
			expect(#d.builds).toBe(0)
		end)
		it("says so when something is in the way", function()
			local s = survey(P, 0, FRONT)
			local d = doer({ bricksPlaced = 0, bricksBlocked = 4, messages = {} })
			local _, message = SignalTool.apply(nil, s, "rail_signal", "tag.6", d)
			expect(message).toBe(MESSAGES.BLOCKED)
			expect(#d.wires).toBe(0)
		end)
		it("says so without build trust", function()
			local s = survey(P, 0, FRONT)
			local d = doer({ bricksPlaced = 0, bricksUntrusted = 10, messages = {} })
			local _, message = SignalTool.apply(nil, s, "rail_signal", "tag.7", d)
			expect(message).toBe(MESSAGES.UNTRUSTED)
		end)
		it("says so when the wire doesn't take", function()
			local s = survey(P, 0, FRONT)
			local L = SignalTool.layout(SignalTool.PREFABS.rail_signal, P, 0, FRONT)
			local gb = gateBrick("rail_signal", L.gateAt)
			local d = doer(nil, false, function()
				table.insert(s.grid.bricks, gb)
			end)
			local _, message = SignalTool.apply(nil, s, "rail_signal", "tag.8", d)
			expect(message).toBe(MESSAGES.NOT_WIRED)
		end)
	end)
end
