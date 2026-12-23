--!strict
-- The Rail Signal and Chain Signal gates, as plain data in lib_helpers' gate spec format.
-- define.luau turns them into components and gate bricks; server/signals.luau reads the
-- same ports, which signal_ports.luau lists.

local ports = require("./signal_ports")

return {
	{
		id = "rail_signal",
		name = "Rail Signal",
		category = "Trains",
		icon = "traffic-light",
		exec = false,
		summary = "Splits the rails into blocks at a rail mount, and lets one train at a "
			.. "time into the block past it.",
		tags = "rail signal block train track railway stop",
		ports = ports(
			"The signal's light: green when the block is free, yellow when a train has "
				.. "reserved it, and red when a train is in it, Force Red is on, or the signal "
				.. "has an error.",
			false
		),
	},
	{
		id = "chain_signal",
		name = "Chain Signal",
		category = "Trains",
		icon = "traffic-light",
		exec = false,
		summary = "Lets a train past only when the track is clear all the way to the block "
			.. "past the next Rail Signal, so the train never stops inside a junction.",
		tags = "rail chain signal block train junction crossing path",
		ports = ports(
			"The signal's light: green when every way out ahead is free, blue when only some "
				.. "are, yellow when a train has reserved the block, and red when no way out is "
				.. "free, a train is in the block, Force Red is on, or the signal has an error.",
			true
		),
	},
}
