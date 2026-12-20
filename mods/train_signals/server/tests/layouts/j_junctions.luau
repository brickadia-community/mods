--!nonstrict
-- Layout J: a loop whose bottom side runs through three junctions in a row, each guarded by
-- a Chain Signal, with a Rail Signal past the third: one chain about 300 studs long, so a
-- train passing the first Chain Signal reserves blocks far past where its walks look at
-- low speed. Each junction's other branch is a short dead-end siding no train takes. Five
-- trains run at 20 studs per second; the sixth runs on a Motor at Speed 0 under a vehicle
-- engine, so the mod reads no top speed for it.

return {
	J = {
		origin = { 48000, -16000 },
		nodes = {
			{ "D1", 800, 0, "E" },
			{ "D2", 1800, 0, "E" },
			{ "D3", 2800, 0, "E" },
			{ "E1", 3800, 0, "E" },
			{ "Y1", 1400, 300, "E" },
			{ "Y2", 2400, 300, "E" },
			{ "Y3", 3400, 300, "E" },
			{ "R0", 4600, 800, "N" },
			{ "R2", 4600, 1600, "N" },
			{ "R1", 4600, 2400, "N" },
			{ "T0", 3800, 3200, "W" },
			{ "T1", 2300, 3200, "W" },
			{ "T2", 800, 3200, "W" },
			{ "L0", 0, 2400, "S" },
			{ "L2", 0, 1600, "S" },
			{ "L1", 0, 800, "S" },
		},
		chains = {
			{ "D1", "D2", "D3", "E1", "R0", "R2", "R1", "T0", "T1", "T2", "L0", "L2", "L1", "D1" },
			{ "D1", "Y1" },
			{ "D2", "Y2" },
			{ "D3", "Y3" },
		},
		links = {},
		chainSignals = {
			{ "D1", "F" },
			{ "D2", "F" },
			{ "D3", "F" },
		},
		signals = {
			{ "E1", "F" },
			{ "R2", "F" },
			{ "R1", "F" },
			{ "T1", "F" },
			{ "T2", "F" },
			{ "L2", "F" },
			{ "L1", "F" },
		},
		-- leaving each junction heading east, branch 0 is the main line (the siding is on +Y)
		branches = { { "D1", "F", 0 }, { "D2", "F", 0 }, { "D3", "F", 0 } },
		lap = "D1",
		trains = {
			{ name = "J1", at = { 3100, 3200 }, head = "W", cars = { "mm", "f" }, speed = 20 },
			{ name = "J2", at = { 4600, 1500 }, head = "N", cars = { "mm", "f" }, speed = 20 },
			{ name = "J5", at = { 4600, 2350 }, head = "N", cars = { "mm", "f" }, speed = 20 },
			{ name = "J3", at = { 0, 1700 }, head = "S", cars = { "mm", "f" }, speed = 20 },
			{ name = "J6", at = { 0, 850 }, head = "S", cars = { "mm", "f" }, speed = 20 },
			{ name = "J4", at = { 1600, 3200 }, head = "W", cars = { "mm", "f" }, engine = true },
		},
	},
}
