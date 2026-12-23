--!nonstrict
-- The docs' "Two trains in one junction": two loops side by side, 13 studs apart, with
-- a crossover from the inner to the outer on the south side, and one back on the north side.
-- A Chain Signal halfway along each crossover splits its junction into a block per track, so
-- trains keeping to their own tracks go through at the same time, and a train crossing over
-- takes both blocks.
--   CA runs round the inner loop, CB round the outer, and CC takes every crossover.

local Trains = require("../../api")
local Build = require("./build")

-- seconds both loops' trains must be seen in the split junction at once, and the times the
-- crossing train must take a crossover
local SHARED_SECONDS = 2
local CROSSED = 2
local SAMPLE = 0.1

local crossover = {
	origin = { 0, 72000 },
	nodes = {
		-- the outer loop, counterclockwise
		{ "Oa", 3200, 0, "E" },
		{ "Om", 4800, 0, "E" },
		{ "Ob", 6400, 0, "E" },
		{ "O1", 8000, 0, "E" },
		{ "O2", 8800, 800, "N" },
		{ "O3", 8800, 3200, "N" },
		{ "Oc", 8000, 4000, "W" },
		{ "Oj", 4800, 4000, "W" },
		{ "Od", 3200, 4000, "W" },
		{ "O4", 0, 4000, "W" },
		{ "O5", -800, 3200, "S" },
		{ "O6", -800, 800, "S" },
		{ "O7", 0, 0, "E" },
		-- the inner loop
		{ "Ia", 1600, 130, "E" },
		{ "Ij", 3200, 130, "E" },
		{ "Ib", 4800, 130, "E" },
		{ "I1", 8000, 130, "E" },
		{ "I2", 8670, 800, "N" },
		{ "I3", 8670, 3200, "N" },
		{ "I4", 8000, 3870, "W" },
		{ "Ic", 4800, 3870, "W" },
		{ "Im", 3200, 3870, "W" },
		{ "Id", 1600, 3870, "W" },
		{ "I5", 0, 3870, "W" },
		{ "I6", -670, 3200, "S" },
		{ "I7", -670, 800, "S" },
		{ "I8", 0, 130, "E" },
		-- halfway along each crossover
		{ "Xs", 4000, 65, "E" },
		{ "Xn", 4000, 3935, "W" },
	},
	chains = {
		{ "Oa", "Om", "Ob", "O1", "O2", "O3", "Oc", "Oj", "Od", "O4", "O5", "O6", "O7", "Oa" },
		{
			"Ia",
			"Ij",
			"Ib",
			"I1",
			"I2",
			"I3",
			"I4",
			"Ic",
			"Im",
			"Id",
			"I5",
			"I6",
			"I7",
			"I8",
			"Ia",
		},
		{ "Ij", "Xs", "Om" },
		{ "Oj", "Xn", "Im" },
	},
	links = {},
	chainSignals = {
		{ "Oa", "F" },
		{ "Ia", "F" },
		{ "Xs", "F" },
		{ "Oc", "F" },
		{ "Ic", "F" },
		{ "Xn", "F" },
	},
	signals = {
		{ "Ob", "F" },
		{ "Ib", "F" },
		{ "Od", "F" },
		{ "Id", "F" },
		{ "O2", "F" },
		{ "O5", "F" },
		{ "I2", "F" },
		{ "I6", "F" },
	},
	-- they start well short of the junctions, so the watch steers them from the first one on
	trains = {
		{
			name = "CA",
			at = { -670, 2200 },
			head = "S",
			cars = { "mm", "f" },
			route = { Ij = "Ib" },
		},
		{
			name = "CB",
			at = { -800, 2200 },
			head = "S",
			cars = { "mm", "f" },
			route = { Oj = "Od" },
		},
		{
			name = "CC",
			at = { 8800, 1700 },
			head = "N",
			cars = { "mm", "f" },
			route = { Ij = "Xs", Oj = "Xn" },
		},
	},
}

crossover.check = {
	start = function(W, _M, B)
		-- each junction's block on the inner and on the outer track, and the one of them where
		-- a train starts to cross over
		local halves = {
			{ Trains.blockOf(B.m.Ia, "Front"), Trains.blockOf(B.m.Oa, "Front"), 1 },
			{ Trains.blockOf(B.m.Ic, "Front"), Trains.blockOf(B.m.Oc, "Front"), 2 },
		}
		local S =
			{ running = true, split = true, shared = 0, crossed = 0, unheld = 0, problems = {} }
		for _, h in halves do
			S.split = S.split and h[1] ~= nil and h[2] ~= nil and h[1] ~= h[2]
		end
		task.spawn(function()
			local inBoth = false
			while S.running do
				task.wait(SAMPLE)
				local at, crossing = {}, nil
				for _, t in Trains.trains() do
					local name = Build.nameOf(W, t)
					if name == "CC" then
						crossing = t.id
					end
					for _, F in t.followers do
						if name and F.block then
							at[name] = at[name] or {}
							at[name][F.block] = true
						end
					end
				end
				local both = false
				for _, h in halves do
					-- the Chain Signals let CC in only with both blocks its own
					local into, out = h[h[3]], h[3 - h[3]]
					if at.CC and at.CC[into] and not at.CC[out] then
						if Trains.holderOf(out) ~= crossing then
							S.unheld += 1
						end
					end
					if at.CA and at.CB and at.CA[h[1]] and at.CB[h[2]] then
						S.shared += SAMPLE
					end
					both = both or (at.CC ~= nil and at.CC[h[1]] == true and at.CC[h[2]] == true)
				end
				if both and not inBoth then
					S.crossed += 1
				end
				inBoth = both
			end
		end)
		return S
	end,
	done = function(S)
		return S.shared >= SHARED_SECONDS and S.crossed >= CROSSED
	end,
	finish = function(S)
		S.running = false
		local problems = S.problems
		if not S.split then
			table.insert(problems, "a junction is one block")
		end
		if S.shared < SHARED_SECONDS then
			table.insert(
				problems,
				string.format("two trains shared a junction for %.1f s", S.shared)
			)
		end
		if S.unheld > 0 then
			table.insert(
				problems,
				`CC was in a junction without the block it crosses to {S.unheld} times`
			)
		end
		if S.crossed < CROSSED then
			table.insert(problems, `CC crossed over {S.crossed} times, not {CROSSED}`)
		end
		return problems,
			string.format(
				"shared a junction for %.1f s, crossed over %d times",
				S.shared,
				S.crossed
			)
	end,
}

return crossover
