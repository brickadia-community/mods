--!nonstrict
-- The layout runs' checker (tests/layouts/check.luau) on records written by hand: it counts
-- what goes wrong, and none of what doesn't.

local Check = require("./layouts/check")

-- The value of count name in Check.counts of recs.
local function countOf(recs, name: string, options)
	local o = { followers = {}, stall = 60, stations = true }
	for k, v in options or {} do
		o[k] = v
	end
	for _, c in Check.counts(recs, o) do
		if c[1] == name then
			return c[2]
		end
	end
	error("no count " .. name)
end

-- Speed records of train 1 every half second from t = 0, with v and ramp from the lists,
-- a usual lag of 2.5 studs/s, and its acceleration and braking rates of 4 and 5.
local function speeds(vs: { number }, ramps: { number })
	local recs = {}
	for i, v in vs do
		table.insert(recs, {
			kind = "speed",
			t = (i - 1) * 0.5,
			train = 1,
			v = v,
			ramp = ramps[i],
			a = 4,
			d = 5,
			usualLag = 2.5,
		})
	end
	return recs
end

local function pass(t: number, rail: number)
	return { kind = "pass", t = t, train = 1, mount = 30, side = 1, rail = rail, first = false }
end

-- A stop of train 1 at station A, with the Station's Arrived and Departed pulses.
local function stop(controller: boolean)
	return {
		{ kind = "cars_expected", t = 0, train = 1, controllers = controller },
		{ kind = "pulse", t = 9.5, gate = "station", port = "Arrived", train = 1, station = "A" },
		{
			kind = "halt",
			t = 10,
			since = 9,
			train = 1,
			station = "A",
			stop = "S.SA",
			heading = "A",
			dist = 0,
		},
		{ kind = "leave", t = 14, train = 1, station = "A" },
		{ kind = "pulse", t = 14, gate = "station", port = "Departed", train = 1, station = "A" },
		{ kind = "depart", t = 15, train = 1, station = "A", stop = "S.SA" },
		{ kind = "still", t = 30, train = 9 },
	}
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("layout checker", function()
		it("counts no split when a later car's pass comes first, on the same rail", function()
			-- one car passed before the train split off; a lap later both pass on rail 20
			local recs = { pass(0, 31), pass(87, 20), pass(87.5, 20) }
			expect(countOf(recs, "splits", { followers = { [1] = 2 } })).toBe(0)
		end)
		it("counts a split when two cars of one passage take two rails", function()
			local recs = { pass(0, 20), pass(0.5, 31) }
			expect(countOf(recs, "splits", { followers = { [1] = 2 } })).toBe(1)
		end)
		it("wants no controller Arrived pulse from a train with no Train Controller", function()
			expect(countOf(stop(false), "Arrived and Departed pulse errors")).toBe(0)
		end)
		it("wants controller Arrived and Departed pulses from a train with one", function()
			expect(countOf(stop(true), "Arrived and Departed pulse errors")).toBe(2)
			local recs = stop(true)
			table.insert(recs, {
				kind = "pulse",
				t = 9.5,
				gate = "controller",
				port = "Arrived",
				train = 1,
				station = "A",
			})
			table.insert(recs, {
				kind = "pulse",
				t = 14,
				gate = "controller",
				port = "Departed",
				train = 1,
				station = "A",
			})
			table.sort(recs, function(a, b)
				return a.t < b.t
			end)
			expect(countOf(recs, "Arrived and Departed pulse errors")).toBe(0)
		end)
		it("counts no miss for a Station the train couldn't brake for", function()
			local function passed(planned, speed)
				local recs = {
					{ kind = "heading", t = 0, train = 1, station = "A" },
					{
						kind = "stop_pass",
						t = 1,
						train = 1,
						station = "A",
						speed = speed,
						allowed = 30,
					},
					{
						kind = "pass_stop",
						t = 2,
						train = 1,
						station = "A",
						stop = "S.SA",
						speed = 60,
						heading = "A",
						passing = planned,
					},
				}
				return countOf(recs, "station stop misses")
			end
			expect(passed(true, 60)).toBe(0)
			-- the mod drove it past, but it could have braked
			expect(passed(true, 20)).toBe(1)
			expect(passed(false, 60)).toBe(1)
		end)
		it("counts no miss for another platform of a Station it was passing", function()
			local function passed(routedTo, gap)
				local recs = {
					{ kind = "heading", t = 0, train = 1, station = "A" },
					{
						kind = "stop_pass",
						t = 0.5,
						train = 1,
						station = "A",
						speed = 60,
						allowed = 30,
					},
					{
						kind = "pass_stop",
						t = 1,
						train = 1,
						station = "A",
						stop = "S.SA1",
						speed = 60,
						heading = "A",
						routedTo = "S.SA1",
						passing = true,
					},
					{
						kind = "pass_stop",
						t = 1 + gap,
						train = 1,
						station = "A",
						stop = "S.SA2",
						speed = 60,
						heading = "A",
						routedTo = routedTo,
					},
				}
				return countOf(recs, "station stop misses")
			end
			expect(passed("S.SA1", 2)).toBe(0)
			expect(passed("", 2)).toBe(0)
			-- routed to the platform it passes
			expect(passed("S.SA2", 2)).toBe(1)
			-- long after it passed the Station
			expect(passed("S.SA1", 90)).toBe(1)
			-- routed past it to another of the Station's platforms
			local recs = {
				{
					kind = "pass_stop",
					t = 1,
					train = 1,
					station = "A",
					stop = "S.SA2",
					speed = 60,
					heading = "A",
					routedTo = "S.SA1",
					routedStation = "A",
				},
			}
			expect(countOf(recs, "station stop misses")).toBe(0)
			recs[1].routedTo, recs[1].routedStation = "", nil
			expect(countOf(recs, "station stop misses")).toBe(1)
		end)
		it("counts a junction crossing once every follower is past", function()
			local recs = {}
			for f = 1, 5 do
				table.insert(recs, { kind = "cross", t = f, train = 4, mount = 7, f = f })
			end
			expect(Check.crossings(recs, { [4] = 3 })).toBe(1)
			expect(Check.crossings({}, {})).toBe(0)
		end)
		it("finds two trains waiting on each other as one deadlock", function()
			local recs = {}
			for t = 0, 12 do
				table.insert(recs, { kind = "still", t = t, train = 1, holder = 2 })
				table.insert(recs, { kind = "still", t = t + 0.5, train = 2, holder = 1 })
			end
			expect(countOf(recs, "deadlocks")).toBe(1)
			expect(countOf(recs, "stalls", { stall = 10 })).toBe(2)
		end)
		it("leaves out time a test turned every signal red from a stall", function()
			local recs = {}
			for t = 0, 16 do
				table.insert(recs, { kind = "still", t = t, train = 1 })
			end
			table.insert(recs, { kind = "chaos", t = 2, action = "all_red", on = true })
			table.insert(recs, { kind = "chaos", t = 10, action = "all_red", on = false })
			table.sort(recs, function(a, b)
				return a.t < b.t
			end)
			-- 16 s still, 8 of them with every signal red
			expect(countOf(recs, "stalls", { stall = 10 })).toBe(0)
			expect(countOf(recs, "stalls", { stall = 8 })).toBe(1)
		end)
		it("counts no stop that was missed", function()
			expect(countOf(stop(false), "station stop misses")).toBe(0)
			expect(Check.short(stop(false), 1, true)).toBe(0)
			expect(Check.short({ { kind = "cars_expected", t = 0, train = 1 } }, 1, true)).toBe(1)
		end)
		it("counts a train speeding up too fast while it keeps to its command", function()
			local recs = speeds({ 26.8, 29.05, 31.3, 33.55, 35.8 }, { 30, 31.9, 33.8, 35.7, 37.6 })
			expect(countOf(recs, "measured speed ramp windows")).toBe(1)
		end)
		it("counts no window of a train catching up to a command within its rate", function()
			-- a mount kick left it 6 studs/s under its command, 3.5 more than its usual lag
			local recs = speeds({ 24, 26.4, 28.8, 31.1, 33.5 }, { 30, 31, 32, 33, 34 })
			expect(countOf(recs, "measured speed ramp windows")).toBe(0)
		end)
		it("counts no window where the rails push a train past its command", function()
			local recs = speeds({ 6, 8.5, 11, 13.5, 16 }, { 10, 11, 12, 13, 14 })
			expect(countOf(recs, "measured speed ramp windows")).toBe(0)
		end)
		it("counts a train braking too fast while it keeps above its command", function()
			local recs = speeds({ 32.2, 29.3, 26.4, 23.5, 20.6 }, { 30, 27.6, 25.2, 22.8, 20.4 })
			expect(countOf(recs, "measured speed ramp windows")).toBe(1)
		end)
		it("counts no window where the rails slow a train under its command", function()
			local recs = speeds({ 36, 35, 33, 26, 22 }, { 33, 31.5, 30, 28.5, 27 })
			expect(countOf(recs, "measured speed ramp windows")).toBe(0)
		end)
		it("counts an arrival the mod logged while the train still moved", function()
			local recs = {
				{ kind = "arrive", t = 1, train = 1, station = "A", v = 0.02 },
				{ kind = "arrive", t = 5, train = 1, station = "B", v = 1.5 },
			}
			expect(countOf(recs, "arrivals while moving", { stations = false })).toBe(1)
		end)
	end)
end
