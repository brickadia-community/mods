--!nonstrict
-- Layout T: a loop whose bottom side runs through a passing loop: diverge TJ, the main line
-- (M1, M2, M3), a shallow branch (B1, B2) 24 studs to the side, and merge TM. The branch
-- leaves TJ so gently that it runs within 6 studs of the main line for about 70 studs,
-- past mount M1, so the two share TJ's block that far. The signals follow the docs' "Where
-- to put signals": a Chain Signal where trains enter each junction (TA, M3, and B2), a
-- Rail Signal on each track that leaves it where the tracks are 6 studs apart or more (M2,
-- B1, and R0), none at M1, and Rail Signals a train length or more apart around the loop.
-- Three trains take the first free track of the passing loop.

return {
	T = {
		origin = { 24000, -16000 },
		nodes = {
			{ "Ba", 0, 0, "E" },
			{ "TA", 1600, 0, "E" },
			{ "TJ", 3200, 0, "E" },
			{ "M1", 3600, 0, "E" },
			{ "M2", 5600, 0, "E" },
			{ "M3", 8000, 0, "E" },
			{ "B1", 6400, 240, "E" },
			{ "B2", 8800, 240, "E" },
			{ "TM", 10400, 0, "E" },
			{ "R0", 11200, 800, "N" },
			{ "R1", 11200, 3200, "N" },
			{ "T0", 10400, 4000, "W" },
			{ "T1", 5600, 4000, "W" },
			{ "T2", 0, 4000, "W" },
			{ "L0", -800, 3200, "S" },
			{ "L1", -800, 800, "S" },
		},
		chains = {
			{
				"Ba",
				"TA",
				"TJ",
				"M1",
				"M2",
				"M3",
				"TM",
				"R0",
				"R1",
				"T0",
				"T1",
				"T2",
				"L0",
				"L1",
				"Ba",
			},
			{ "TJ", "B1", "B2", "TM" },
		},
		links = {},
		-- the branch touches the main line past M1
		crossings = { { "TJ", "B1", "M1", "M2" } },
		chainSignals = {
			{ "TA", "F" },
			{ "M3", "F" },
			{ "B2", "F" },
		},
		signals = {
			{ "M2", "F" },
			{ "B1", "F" },
			{ "R0", "F" },
			{ "T1", "F" },
			{ "L1", "F" },
		},
		-- leaving TJ heading east, branch 0 is the main line (the branch is on +Y)
		lanes = { TJ = { "M2", "B1" } },
		trains = {
			{ name = "TR1", at = { 8000, 4000 }, head = "W", cars = { "mm", "f" } },
			{ name = "TR2", at = { 7400, 0 }, head = "E", cars = { "mm", "f" } },
			{ name = "TR3", at = { -800, 2200 }, head = "S", cars = { "mm", "f" } },
		},
	},
}
