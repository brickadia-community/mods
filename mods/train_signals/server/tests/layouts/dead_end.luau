--!nonstrict
-- The docs' "Stations at the end of a line": a single track with a platform at its west end
-- and two at its east end, all dead ends, and two trains that turn around at each stop. The
-- Stations are on the last mounts, which face the end of the track. Each platform's entrance
-- has a Rail Signal in and a Chain Signal out, onto the two-way track. The trains' Motors
-- get a Speed below 0 while they are sent to West.

return {
	origin = { 24000, 72000 },
	nodes = {
		{ "W", 0, 0, "W" },
		{ "Wp", 1600, 0, "E" },
		{ "M", 3200, 0, "E" },
		{ "J", 4800, 0, "E" },
		{ "Ap", 6400, 0, "E" },
		{ "A", 8000, 0, "E" },
		{ "Bp", 6400, 800, "E" },
		{ "B", 8000, 800, "E" },
	},
	chains = { { "Wp", "M", "J", "Ap", "A" }, { "J", "Bp", "B" } },
	links = { { "Wp", "B", "W", "B" } },
	chainSignals = { { "Wp", "F" }, { "Ap", "B" }, { "Bp", "B" } },
	signals = { { "Wp", "B" }, { "Ap", "F" }, { "Bp", "F" } },
	-- DE2 stands at A as the check of the build starts, so DE1 has set out for B by then
	branches = { { "J", "F", 1 } },
	stations = {
		{ name = "West", node = "W", limit = 1 },
		{ name = "East", node = "A", limit = 1 },
		{ name = "East", node = "B", limit = 1 },
	},
	trains = {
		{
			name = "DE1",
			label = "DE1",
			at = { 1200, 0 },
			head = "E",
			cars = { "mm", "f" },
			controllers = 1,
			schedule = { "East", "West" },
			back = "West",
			speed = 70,
			dwell = 4,
			buffer = true,
		},
		{
			name = "DE2",
			label = "DE2",
			at = { 7700, 0 },
			head = "E",
			cars = { "mm", "f" },
			controllers = 1,
			schedule = { "West", "East" },
			back = "West",
			speed = -70,
			dwell = 4,
			buffer = true,
		},
	},
}
