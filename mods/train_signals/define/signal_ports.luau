--!strict
-- The ports every signal gate has, in lib_helpers' gate spec format: the ones the mod reads
-- and writes on a Rail Signal, a Chain Signal, and each gate another mod adds with
-- Trains.addSignalKind (see docs/api.md).

local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

local OPTIONAL = { optional = true }

-- The ports of a signal; colorTip describes the Color output, and blue adds the Blue light.
-- optional marks the ports a gate doesn't always need: the gate brick has
-- physical ports for the others, and optional ones are wired from the gate's own wire
-- menu. The light outputs and Icon come last, so saved wires keep their ports.
local function ports(colorTip: string, blue: boolean?): { any }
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
	if blue then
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

return ports
