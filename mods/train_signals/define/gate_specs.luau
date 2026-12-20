--!strict
-- The Rail Signal and Chain Signal gates, as plain data in lib_helpers' gate spec format.
-- define.luau turns them into components and gate bricks; server/signals.luau reads the
-- same ports.

local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

local OPTIONAL = { optional = true }

-- The ports both signals have; colorTip describes the Color output, and chain adds the
-- Blue light. optional marks the ports a gate doesn't always need: the gate brick has
-- physical ports for the others, and optional ones are wired from the gate's own wire
-- menu. The light outputs and Icon come last, so saved wires keep their ports.
local function ports(colorTip: string, chain: boolean)
	local list = {
		In.bool(
			"ForceRed",
			false,
			"Keeps the signal red, so no train goes past it. A train that already has the "
				.. "block still goes.",
			OPTIONAL
		),
		In.int(
			"Branch",
			-1,
			"Sets the junction's branch: 0 is the leftmost, 1 the next, and so on; -1 (the "
				.. "default) is off. While set, the rail's branch inputs and Branch Up and Down "
				.. "can't switch it, but a train with a Station still takes its route's branch.",
			{ optional = true, label = "Branch Override" }
		),
		Out.int(
			"Mount",
			0,
			"Wire into a rail mount's Forward Branch input to start a block past the mount's "
				.. "Front, or into Backward Branch for its Back.",
			{ saved = true, label = "Mount Branch" }
		),
		Out.color("Color", { r = 1, g = 0, b = 0, a = 1 }, colorTip),
		Out.bool("Occupied", false, "Whether a train is in the block past the signal.", OPTIONAL),
		Out.bool(
			"Reserved",
			false,
			"Whether a train has reserved the block but isn't in it yet.",
			OPTIONAL
		),
		Out.str("Error", "", "Why the signal doesn't work, or empty.", OPTIONAL),
		Out.bool(
			"Green",
			false,
			"On while the signal is green. One light is on at a time.",
			OPTIONAL
		),
		Out.bool(
			"Yellow",
			false,
			"On while the signal is yellow. One light is on at a time.",
			OPTIONAL
		),
		Out.bool("Red", true, "On while the signal is red. One light is on at a time.", OPTIONAL),
	}
	if chain then
		table.insert(
			list,
			Out.bool(
				"Blue",
				false,
				"On while the signal is blue. One light is on at a time.",
				OPTIONAL
			)
		)
	end
	-- after every light, so saved wires keep their ports on both signals
	table.insert(
		list,
		Out.str(
			"Icon",
			'<color="999"><icon>plug-circle-xmark</></>',
			"The signal's state as a colored icon, for text on a sign or a display.",
			OPTIONAL
		)
	)
	return list
end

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
