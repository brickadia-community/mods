--!nonstrict
-- Layouts A to D, each its own network:
--   A: two loops sharing a section: merge M, shared track, diverge D. Train A1 always
--      takes the inner loop and A2 the outer, so they cross at both junctions.
--   B: a parking lot: three lanes between entry junction D2 and exit merge M2, on a
--      loop. Trains take the first free lane; B3 is a rigid car pulling a wagon.
--   C: a dogbone: a two-way line with a reversing loop at each end, joined by a
--      Back-to-Back rail on the line and Front-to-Front rails at the loops.
--   D: C again with those three links drawn from their other ends, so every
--      Back-to-Back and Front-to-Front link is tested in both wire directions.

local A = {
	origin = { 0, 0 },
	nodes = {
		{ "M", 0, 0, "E" },
		{ "S1", 1600, 0, "E" },
		{ "D", 3200, 0, "E" },
		{ "I1", 4000, 800, "N" },
		{ "I2", 4000, 2400, "N" },
		{ "I3", 3200, 3200, "W" },
		{ "I4", 0, 3200, "W" },
		{ "I5", -800, 2400, "S" },
		{ "I6", -800, 800, "S" },
		{ "O1", 4800, 0, "E" },
		{ "O2", 5600, 800, "N" },
		{ "O3", 5600, 4000, "N" },
		{ "O4", 4800, 4800, "W" },
		{ "O5", -1600, 4800, "W" },
		{ "O6", -2400, 4000, "S" },
		{ "O7", -2400, 800, "S" },
		{ "O8", -1600, 0, "E" },
	},
	chains = {
		{ "M", "S1", "D", "I1", "I2", "I3", "I4", "I5", "I6", "M" },
		{ "D", "O1", "O2", "O3", "O4", "O5", "O6", "O7", "O8", "M" },
	},
	links = {},
	signals = {
		{ "I6", "F" },
		{ "O8", "F" },
		{ "I1", "F" },
		{ "O1", "F" },
		{ "I3", "F" },
		{ "O4", "F" },
	},
	trains = {
		{
			name = "A1",
			at = { 2000, 3200 },
			head = "W",
			cars = { "mm", "f" },
			route = { D = "I1" },
		},
		{
			name = "A2",
			at = { 1000, 4800 },
			head = "W",
			cars = { "mm", "f" },
			route = { D = "O1" },
		},
	},
}

local B = {
	origin = { 0, 12000 },
	nodes = {
		{ "D2", 0, 0, "E" },
		{ "L10", 1600, -800, "E" },
		{ "L20", 1600, 0, "E" },
		{ "L30", 1600, 800, "E" },
		{ "L11", 4000, -800, "E" },
		{ "L21", 4000, 0, "E" },
		{ "L31", 4000, 800, "E" },
		{ "M2", 5600, 0, "E" },
		{ "R1", 6400, 800, "N" },
		{ "R2", 6400, 3200, "N" },
		{ "R3", 5600, 4000, "W" },
		{ "R4", 0, 4000, "W" },
		{ "R5", -800, 3200, "S" },
		{ "R6", -800, 800, "S" },
	},
	chains = {
		{ "D2", "L10", "L11", "M2" },
		{ "D2", "L20", "L21", "M2" },
		{ "D2", "L30", "L31", "M2" },
		{ "M2", "R1", "R2", "R3", "R4", "R5", "R6", "D2" },
	},
	links = {},
	signals = {
		{ "R6", "F" },
		{ "L10", "F" },
		{ "L20", "F" },
		{ "L30", "F" },
		{ "L11", "F" },
		{ "L21", "F" },
		{ "L31", "F" },
		{ "R1", "F" },
		{ "R3", "F" },
	},
	lanes = { D2 = { "L10", "L20", "L30" } },
	trains = {
		{ name = "B1", at = { 3200, -800 }, head = "E", cars = { "mm", "f" } },
		{ name = "B2", at = { 3200, 0 }, head = "E", cars = { "mm" } },
		{ name = "B3", at = { 3200, 800 }, head = "E", cars = { "r", "f" } },
	},
}

local C = {
	origin = { 0, -12000 },
	nodes = {
		{ "JW", 0, 0, "W" },
		{ "Mid", 1600, 0, "E" },
		{ "JE", 3200, 0, "E" },
		{ "ER", 4800, 800, "E" },
		{ "EC", 5600, 0, "S" },
		{ "EL", 4800, -800, "W" },
		{ "WR", -1600, -800, "W" },
		{ "WC", -2400, 0, "N" },
		{ "WL", -1600, 800, "E" },
	},
	chains = {
		{ "Mid", "JE", "ER", "EC", "EL" },
		{ "JW", "WR", "WC", "WL" },
	},
	-- Front-to-Front at both loops, Back-to-Back on the line
	links = { { "EL", "F", "JE", "F" }, { "WL", "F", "JW", "F" }, { "JW", "B", "Mid", "B" } },
	signals = {
		{ "JE", "F" },
		{ "JE", "B" },
		{ "Mid", "F" },
		{ "Mid", "B" },
		{ "JW", "F" },
		{ "JW", "B" },
	},
	branches = { { "JE", "F", 1 }, { "JW", "F", 1 } },
	trains = {
		{ name = "C1", at = { 1100, 0 }, head = "E", cars = { "mm", "s" } },
	},
}

-- D: layout C with its Back-to-Back and Front-to-Front links drawn the other way
local D = table.clone(C)
D.origin = { 0, -20000 }
D.links = { { "JE", "F", "EL", "F" }, { "JW", "F", "WL", "F" }, { "Mid", "B", "JW", "B" } }
D.trains = {
	{ name = "D1", at = { 1100, 0 }, head = "E", cars = { "mm", "s" } },
}

return { A = A, B = B, C = C, D = D }
