--!nonstrict
-- train_signals' layout tests: each builds a layout in the world, runs its trains for a
-- minute or two, and counts what went wrong from the mod's events and its own watch
-- (run.luau). They need the test cars of world tsm2_cars, and take about twenty minutes in
-- all; server.luau registers them with a timeout of 25 minutes:
--
--   Helpers.test("train_signals_layouts")
--   Helpers.test("train_signals_layouts", { layouts = { "T" } })
--
-- Options: layouts, the names of the runs to make (default all); keep, to leave the last
-- run's layout and trains in the world; records, a table to get each run's records.

local Run = require("@self/run")

local LAYOUTS = {}
for _, file in
	{
		require("@self/loops"),
		require("@self/x_crossing"),
		require("@self/s_stations"),
		require("@self/p_parking"),
		require("@self/q_lot"),
		require("@self/r_reversing"),
		require("@self/j_junctions"),
		require("@self/t_junction"),
		require("@self/u_turning"),
		require("@self/pre_signals"),
	}
do
	for key, L in file do
		LAYOUTS[key] = L
	end
end

-- The runs, in order (run.luau lists their fields).
local RUNS = {
	{ name = "soak", keys = { "A", "B", "C", "D" }, seconds = 90, crossings = 30 },
	{
		name = "split",
		keys = { "A", "B", "C" },
		seconds = 120,
		least = 90,
		crossings = 10,
		-- A1 gets motors in both halves
		cars = { A1 = { "mm", "mm" } },
		split = { train = "A1", seconds = 25, apart = 20 },
		rebuild = 15,
	},
	{ name = "S", keys = { "S" }, seconds = 120, stops = true },
	-- five trains share the depot's three platforms: each station needs a stop, not each train
	{ name = "P", keys = { "P" }, seconds = 90, crossings = 3, stops = true, trainStops = false },
	-- six trains share four lanes with no Limit: none waits long at the lot with a lane free
	{ name = "Q", keys = { "Q" }, seconds = 240, least = 180, crossings = 6, stops = true },
	{ name = "J", keys = { "J" }, seconds = 90, crossings = 3 },
	{ name = "R", keys = { "R" }, seconds = 90, crossings = 8 },
	{ name = "X", keys = { "X" }, seconds = 90, crossings = 6 },
	{ name = "RS", keys = { "RS" }, seconds = 90, crossings = 5, stops = true },
	{ name = "T", keys = { "T" }, seconds = 90, crossings = 4 },
	-- a train holding a chain backs away from it, and the train waiting for it takes it
	{ name = "U", keys = { "U" }, seconds = 60 },
	-- signal kinds another mod adds: only in a world that requires train_pre_signals
	{
		name = "PS",
		keys = { "PS" },
		seconds = 240,
		stops = true,
		trainStops = false,
		needs = "train_pre_signals:entry_signal",
	},
	{
		name = "PL",
		keys = { "PL" },
		seconds = 90,
		crossings = 2,
		needs = "train_pre_signals:entry_signal",
	},
}

return Run.suite(LAYOUTS, RUNS, "train_signals_layouts")
