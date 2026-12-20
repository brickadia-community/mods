--!nonstrict
-- train_signals' rail geometry tests: the curve model against rails traced in game, and
-- which rails touch so their trains share a block.

local Geometry = require("../geometry")
local Network = require("../network")
local TRACED = require("./traced")

-- the units of the step between two samples of a rail, as settings.luau has it
local STEP = 20
-- the most a traced position may sit from the model, in units: the model's own polyline
-- cuts corners by up to about half a unit on the longest, tightest rails here
local TOLERANCE = 1.5

-- The settings Network.touching reads: 10-stud clearance, 200-unit height difference.
local SETTINGS = { clearanceStuds = 10, crossingHeight = 200, cellUnits = 400 }

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("curve model", function()
		for _, c in TRACED do
			it(`matches the traced rail {c.name}`, function()
				local da, b, db = c.da, c.b, c.db
				local px, py, pz, cum, len = Geometry.curve(
					0,
					0,
					0,
					da[1],
					da[2],
					b[1],
					b[2],
					b[3],
					db[1],
					db[2],
					STEP,
					da[3],
					db[3]
				)
				local L = { px = px, py = py, pz = pz, cum = cum, len = len }
				local worst = 0
				for _, p in c.pts do
					local d = Geometry.nearest(L, p[1], p[2], p[3])
					worst = math.max(worst, math.sqrt(d))
				end
				expect(worst <= TOLERANCE).toBe(true)
				-- and the exit bound: 1% of the rail or half a stud, whichever is larger
				expect(worst <= math.max(0.01 * len, 5)).toBe(true)
			end)
		end
	end)

	describe("segment gap", function()
		it("is 0 where two segments cross", function()
			local d, t, u = Geometry.gap(0, 0, 100, 0, 50, -50, 50, 50)
			expect(d).toBe(0)
			expect(math.abs(t - 0.5) < 1e-9 and math.abs(u - 0.5) < 1e-9).toBe(true)
		end)
		it("is the offset between parallel segments", function()
			local d = Geometry.gap(0, 0, 100, 0, 20, 30, 80, 30)
			expect(math.abs(d - 30) < 1e-9).toBe(true)
		end)
		it("is the distance between the nearest ends of segments in a row", function()
			local d, t, u = Geometry.gap(0, 0, 100, 0, 130, 40, 200, 40)
			expect(math.abs(d - 50) < 1e-9).toBe(true)
			expect(t).toBe(1)
			expect(u).toBe(0)
		end)
	end)

	describe("touching rails", function()
		-- a fake network: mounts with sides and scales, rails from A's Front to B's Back
		local function build(spec)
			local mounts, links, ids = {}, {}, 0
			local function mount(name: string)
				local M = mounts[name]
				if not M then
					ids += 1
					M = { id = ids, name = name, scale = spec.scale or 1, sides = { {}, {} } }
					mounts[name] = M
				end
				return M
			end
			for _, r in spec.rails do
				-- { A, B, ax, ay, az, bx, by, bz, heading x, heading y } (default: along the
				-- chord)
				local A, B = mount(r[1]), mount(r[2])
				local s = spec.scale or 1
				local ax, ay, az = r[3] * s, r[4] * s, r[5] * s
				local bx, by, bz = r[6] * s, r[7] * s, r[8] * s
				local hx, hy = r[9], r[10]
				if not hx then
					local n = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
					hx, hy = (bx - ax) / n, (by - ay) / n
				end
				local L = { id = #links + 1, a = A, as = 1, b = B, bs = 2 }
				L.px, L.py, L.pz, L.cum, L.len =
					Geometry.curve(ax, ay, az, hx, hy, bx, by, bz, hx, hy, STEP)
				table.insert(links, L)
				table.insert(A.sides[1], L)
				table.insert(B.sides[2], L)
			end
			return links
		end
		local CASES = {
			{
				name = "an X crossing",
				rails = {
					{ "W", "E", 0, 0, 0, 800, 0, 0 },
					{ "S", "N", 400, -400, 0, 400, 400, 0 },
				},
				want = 1,
				crossing = true,
			},
			{
				name = "parallel rails 9 studs apart",
				rails = { { "A", "B", 0, 0, 0, 800, 0, 0 }, { "C", "D", 0, 90, 0, 800, 90, 0 } },
				want = 1,
				crossing = false,
			},
			{
				name = "parallel rails 11 studs apart",
				rails = { { "A", "B", 0, 0, 0, 800, 0, 0 }, { "C", "D", 0, 110, 0, 800, 110, 0 } },
				want = 0,
			},
			{
				name = "a rail converging on another with no mount",
				rails = {
					{ "A", "B", 0, 0, 0, 800, 0, 0 },
					{ "C", "D", 0, 400, 0, 800, 60, 0, 1, 0 },
				},
				want = 1,
				crossing = false,
			},
			{
				name = "two rails converging on one mount",
				rails = {
					{ "A", "B", 0, 0, 0, 800, 0, 0, 1, 0 },
					{ "C", "B", 0, 400, 0, 800, 0, 0, 1, 0 },
				},
				want = 0,
			},
			{
				name = "rails crossing at levels 40 studs apart",
				rails = {
					{ "W", "E", 0, 0, 0, 800, 0, 0 },
					{ "S", "N", 400, -400, 400, 400, 400, 400 },
				},
				want = 0,
			},
			{
				name = "rails crossing at levels 15 studs apart",
				rails = {
					{ "W", "E", 0, 0, 0, 800, 0, 0 },
					{ "S", "N", 400, -400, 150, 400, 400, 150 },
				},
				want = 1,
				crossing = true,
			},
			{
				name = "a line running on through a short rail",
				rails = {
					{ "A", "B", 0, 0, 0, 800, 0, 0 },
					{ "B", "C", 800, 0, 0, 850, 0, 0 },
					{ "C", "D", 850, 0, 0, 1600, 0, 0 },
				},
				want = 0,
			},
			{
				-- the branches part at M, but run within the clearance past its two ends: the
				-- rails beyond them touch each other and the other branch
				name = "branches that part without a mount",
				rails = {
					{ "M", "X", 0, 0, 0, 800, 0, 0, 1, 0 },
					{ "M", "Y", 0, 0, 0, 800, 60, 0, 1, 0 },
					{ "X", "X2", 800, 0, 0, 1600, 0, 0 },
					{ "Y", "Y2", 800, 60, 0, 1600, 60, 0 },
				},
				want = 3,
				crossing = false,
			},
			{
				name = "micro rails 1.8 studs apart",
				scale = 0.2,
				rails = { { "A", "B", 0, 0, 0, 800, 0, 0 }, { "C", "D", 0, 90, 0, 800, 90, 0 } },
				want = 1,
				crossing = false,
			},
			{
				name = "micro rails 2.2 studs apart",
				scale = 0.2,
				rails = { { "A", "B", 0, 0, 0, 800, 0, 0 }, { "C", "D", 0, 110, 0, 800, 110, 0 } },
				want = 0,
			},
			{
				name = "a micro X crossing",
				scale = 0.2,
				rails = {
					{ "W", "E", 0, 0, 0, 800, 0, 0 },
					{ "S", "N", 400, -400, 0, 400, 400, 0 },
				},
				want = 1,
				crossing = true,
			},
		}
		for _, c in CASES do
			it(`finds {c.want} touching pair(s) in {c.name}`, function()
				local found = Network.touching(build(c), SETTINGS)
				expect(#found).toBe(c.want)
				for _, p in found do
					expect(p.crossing).toBe(c.crossing)
					expect(p.a.id < p.b.id).toBe(true)
				end
			end)
		end
		it("gives the crossing point and paces after each segment", function()
			local links = build(CASES[1])
			local segments, paced = 0, 0
			for _, L in links do
				segments += #L.px - 1
			end
			local found = Network.touching(links, SETTINGS, nil, function()
				paced += 1
			end)
			expect(paced).toBe(segments)
			expect(math.abs(found[1].x - 400) < 1e-6 and math.abs(found[1].y) < 1e-6).toBe(true)
		end)
	end)
end
