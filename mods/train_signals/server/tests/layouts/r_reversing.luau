--!nonstrict
-- Layout R: a two-way line with a passing loop in the middle and a reversing loop at each
-- end. The east loop closes with a Front-to-Front rail (EL -> JE) and the west loop with a
-- Back-to-Back rail (WA -> WC), so trains come back along the line facing the other way.
-- Two trains start heading opposite ways; eastbound trains take the passing loop's
-- straight track and westbound ones its siding, the only ways its signals let them go.
-- The single track at each end, with its reversing loop, is two-way, so every signal onto
-- and along it is a Chain Signal: a train goes on only when the single track, the loop,
-- and the junction blocks on the way are free, so two trains never meet head on there,
-- and none waits in a junction block for the other.
--
-- Mounts rf0 to rf11 copy a reference layout built in the client, scaled up 20 times: two
-- loops of mounts that all face the same way, each closed by a Front-to-Front hairpin at
-- one end and a Back-to-Back hairpin at the other. No trains run there.

local R = {
	origin = { 48000, 16000 },
	nodes = {
		{ "JW", 0, 0, "E" },
		{ "Ln1", 1600, 0, "E" },
		{ "PS", 3200, 0, "E" },
		{ "Ln2", 4800, 0, "E" },
		{ "Ln3", 8000, 0, "E" },
		{ "PM", 9600, 0, "E" },
		{ "Ln4", 11200, 0, "E" },
		{ "JE", 12800, 0, "E" },
		{ "Sd1", 4800, 800, "E" },
		{ "Sd2", 8000, 800, "E" },
		{ "ER", 14400, 800, "E" },
		{ "EC", 15200, 0, "S" },
		{ "EL", 14400, -800, "W" },
		{ "WA", -1600, -800, "E" },
		{ "WC", -2400, 0, "N" },
		{ "WB", -1600, 800, "E" },
		-- the reference loops: columns 800 apart, rows at 0, 1000, and 1800, facing -Y
		{ "rf0", 0, 4000, "S" },
		{ "rf1", 800, 4000, "S" },
		{ "rf2", 1600, 4000, "S" },
		{ "rf3", 2400, 4000, "S" },
		{ "rf4", 0, 5000, "S" },
		{ "rf5", 800, 5000, "S" },
		{ "rf6", 1600, 5000, "S" },
		{ "rf7", 2400, 5000, "S" },
		{ "rf8", 0, 5800, "S" },
		{ "rf9", 800, 5800, "S" },
		{ "rf10", 1600, 5800, "S" },
		{ "rf11", 2400, 5800, "S" },
	},
	chains = {
		{ "JW", "Ln1", "PS", "Ln2", "Ln3", "PM", "Ln4", "JE", "ER", "EC", "EL" },
		{ "PS", "Sd1", "Sd2", "PM" },
		{ "WC", "WB", "JW" },
		{ "WA", "JW" },
		{ "rf8", "rf4", "rf0" },
		{ "rf9", "rf5", "rf1" },
		{ "rf10", "rf6", "rf2" },
		{ "rf11", "rf7", "rf3" },
	},
	links = {
		{ "EL", "F", "JE", "F" },
		{ "WA", "B", "WC", "B" },
		{ "rf1", "F", "rf0", "F" },
		{ "rf2", "F", "rf3", "F" },
		{ "rf9", "B", "rf8", "B" },
		{ "rf10", "B", "rf11", "B" },
	},
	-- onto and along the two-way single track and its loop at each end
	chainSignals = {
		{ "Sd1", "B" },
		{ "Ln1", "B" },
		{ "JW", "B" },
		{ "JW", "F" },
		{ "Ln3", "F" },
		{ "Ln4", "F" },
		{ "JE", "F" },
		{ "JE", "B" },
	},
	signals = {
		{ "Ln1", "F" },
		-- signals make track one-way: eastbound trains run the straight track (Ln2 to
		-- Ln3) and westbound ones the siding (Sd2 to Sd1)
		{ "Ln2", "F" },
		{ "Sd2", "B" },
		{ "Ln4", "B" },
		{ "EC", "F" },
		{ "WC", "F" },
		{ "rf4", "F" },
		{ "rf6", "F" },
	},
	branches = { { "JE", "F", 1 }, { "JW", "B", 1 } },
	lap = "JE",
	trains = {
		{ name = "R1", at = { 1300, 0 }, head = "E", cars = { "mm", "f" } },
		{ name = "R2", at = { 5500, 800 }, head = "W", cars = { "mm", "f" } },
	},
}

-- Layout RS: the same track with two stops for eastbound trains, E at Ln1 and X at Ln3,
-- and the trains on wired E -> X schedules. Coming back west, a train heading for E passes
-- Ln1 against its Front, which it must not stop for. The stops have no train limit: on
-- this single line a train standing at E for room at X would hold up the train bound for X.
local RS = table.clone(R)
RS.stations = {
	{ name = "E", node = "Ln1", limit = -1 },
	{ name = "X", node = "Ln3", limit = -1 },
}
RS.trains = {
	{
		name = "RS1",
		at = { 1300, 0 },
		head = "E",
		cars = { "mm", "f" },
		controllers = true,
		schedule = { "E", "X" },
	},
	{
		name = "RS2",
		at = { 5500, 800 },
		head = "W",
		cars = { "mm", "f" },
		controllers = true,
		schedule = { "X", "E" },
	},
}
return { R = R, RS = RS }
