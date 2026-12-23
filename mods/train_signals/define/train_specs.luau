--!strict
-- The Station and Train Controller gates, as plain data in lib_helpers' gate spec format,
-- plus exec ports, which the spec format has no call for: Exec.input and Exec.output make
-- { exec = name, input, tip, optional } entries in the port list. define.luau turns them
-- into components and gate bricks; server/stations.luau reads the same ports. optional marks
-- the ports a gate doesn't always need: the gate brick has physical ports for the others,
-- and optional ones are wired from the gate's own wire menu.

local Spec = require("@lib_helpers/define/spec")
local Rule = require("./settings_rule")
local In, Out = Spec.In, Spec.Out

local OPTIONAL = { optional = true }

-- the Train Settings rule's field name
local function ruleField(name: string): { [string]: any }
	for _, f in Rule.fields do
		if f.name == name then
			return f
		end
	end
	error("no Train Settings field " .. name)
end

-- the most a Train Controller's Top Speed may be, in studs per second; its Acceleration
-- and Braking go as high as the Train Settings rule's
local TOP_SPEED_MAX = 200
-- the most a Train Controller's Front Offset may be, in studs (server/control.luau's
-- FRONT_MOST_STUDS)
local FRONT_MAX = 200
local ACCEL, BRAKE = ruleField("acceleration"), ruleField("braking")

local Exec = {
	input = function(name: string, tip: string, options: { optional: boolean? }?)
		return { exec = name, input = true, tip = tip, optional = options and options.optional }
	end,
	output = function(name: string, tip: string, options: { optional: boolean? }?)
		return { exec = name, input = false, tip = tip, optional = options and options.optional }
	end,
}

return {
	{
		id = "station",
		name = "Station",
		category = "Trains",
		icon = "signs-post",
		summary = "Makes a rail mount a Station. Trains sent to its Station Name stop with "
			.. "their front at the mount, heading out through its Front.",
		tags = "rail train station stop platform schedule limit priority",
		ports = {
			In.bool(
				"Enabled",
				true,
				"Whether trains come here. Off, trains pass by, and a train already standing "
					.. "here stays until it is sent on.",
				OPTIONAL
			),
			In.bool(
				"Mount",
				false,
				"Wire the rail mount's Train Nearby output in here. Trains stop with their "
					.. "front at this mount. It only tells the Station which mount it is at.",
				{ label = "Mount Nearby Train" }
			),
			In.str(
				"StationName",
				"",
				"The name a Train Controller's Station input uses to send trains here. "
					.. "Stations with the same name share the trains sent to that name."
			),
			In.int(
				"Limit",
				-1,
				"How many trains may come here at once, counting the one standing here. "
					.. "0 closes the Station, and -1 means no limit.",
				OPTIONAL
			),
			In.int(
				"Priority",
				50,
				"From 0 to 255. Of the Stations with one name, trains pick the highest "
					.. "Priority first, then the nearest.",
				OPTIONAL
			),
			Exec.output("Arrived", "Pulses once a train has come to a full stop here."),
			Exec.output("Departed", "Pulses when the train that arrived here departs."),
			Out.bool("Present", false, "Whether a train is standing here."),
			Out.bool("Full", false, "Whether as many trains are coming here as Limit allows."),
			Out.bool(
				"Coming",
				false,
				"Whether a train is on its way here and hasn't arrived yet.",
				OPTIONAL
			),
			Out.bool(
				"Occupied",
				false,
				"Whether a train is in the block just before this Station.",
				OPTIONAL
			),
			Out.int(
				"Heading",
				0,
				"How many trains are coming here, counting the one standing here.",
				OPTIONAL
			),
			Out.str("Error", "", "Why trains can't stop here, or empty.", OPTIONAL),
		},
	},
	{
		id = "train_controller",
		name = "Train Controller",
		category = "Trains",
		icon = "train",
		summary = "Sends its train to a Station and shows what the train is doing. Put one "
			.. "on any car of the train.",
		tags = "rail train controller schedule station speed car engine",
		ports = {
			In.str(
				"Station",
				"",
				"The Station the train goes to. Change it to send the train on; a train about "
					.. "to stop at a Station stops there first. Empty, the train goes nowhere by "
					.. "itself."
			),
			In.int(
				"PreviousCar",
				0,
				"Only for cars that no joint connects: wire the Next Car output of the "
					.. "controller on the car ahead in here.",
				OPTIONAL
			),
			In.str(
				"TrainName",
				"",
				"A name for the train, shown in Error and in the server log, to tell your "
					.. "trains apart.",
				{ label = "Name", optional = true }
			),
			In.num(
				"TopSpeed",
				0,
				`The train's top speed, in studs per second, up to {TOP_SPEED_MAX}. 0 keeps `
					.. "the speed its rail followers are set to. A fifth of this on micro rails.",
				{ optional = true, min = 0, max = TOP_SPEED_MAX }
			),
			In.num(
				"Acceleration",
				0,
				`How fast the train speeds up, in studs per second per second, up to {ACCEL.max}. `
					.. "0 uses the Train Settings rule's Acceleration "
					.. `({ACCEL.default} unless the host changed it). A fifth of this on micro `
					.. "rails.",
				{ optional = true, min = 0, max = ACCEL.max }
			),
			In.num(
				"Braking",
				0,
				`How fast the train slows down, in studs per second per second, up to {BRAKE.max}. `
					.. "0 uses the Train Settings rule's Braking "
					.. `({BRAKE.default} unless the host changed it). A fifth of this on micro `
					.. "rails.",
				{ optional = true, min = 0, max = BRAKE.max }
			),
			Exec.input(
				"BranchUp",
				"For a train you drive yourself (Station empty): switches the next junction "
					.. "ahead of the train to its next branch up. Doesn't work while another "
					.. "train is on that junction.",
				OPTIONAL
			),
			Exec.input(
				"BranchDown",
				"For a train you drive yourself (Station empty): switches the next junction "
					.. "ahead of the train to its next branch down. Doesn't work while another "
					.. "train is on that junction.",
				OPTIONAL
			),
			Out.int(
				"NextCar",
				0,
				"Only for cars that no joint connects: wire into the Previous Car input of "
					.. "the controller on the car behind.",
				OPTIONAL
			),
			Exec.output("Arrived", "Pulses once the train has come to a full stop at its Station."),
			Out.bool(
				"Blocked",
				false,
				"Whether the train is waiting at a signal, behind another train, or for room "
					.. "at its Station.",
				OPTIONAL
			),
			Out.str("LastStation", "", "The last Station the train stopped at."),
			Out.num(
				"SecondsAtStation",
				0,
				"Seconds the train has stood at its Station; 0 while it isn't at one.",
				{ label = "Seconds at Station" }
			),
			Out.num("Speed", 0, "The train's speed, in studs per second.", OPTIONAL),
			Out.num(
				"HeldTopSpeed",
				0,
				"The fastest the train may go right now, in studs per second: its Top Speed, "
					.. "lowered so it can stop in time for what is ahead.",
				{ label = "Speed Limit", optional = true }
			),
			Out.num(
				"DistanceToStation",
				-1,
				"Studs left to the train's Station along its route; -1 when it has none.",
				{ label = "Distance to Station", optional = true }
			),
			Out.bool("Failed", false, "Whether Error has a message.", OPTIONAL),
			Out.str(
				"Error",
				"",
				"Why the controller can't drive the train, why the train waits, or why the last "
					.. "Branch Up or Branch Down didn't work, or empty."
			),
			-- after the other outputs, so the wires of saved trains keep their ports
			Exec.output(
				"Departed",
				"Pulses when the train departs from the Station it arrived at."
			),
			-- after every other port, so the wires of saved trains keep their ports
			In.num(
				"FrontOffset",
				-1,
				"Studs from the train's front rail follower to its front, where it stops at "
					.. `Stations and signals, up to {FRONT_MAX}. -1 measures it from the cars at `
					.. "each end of the train.",
				{ label = "Front Offset", optional = true, min = -1, max = FRONT_MAX }
			),
			Out.str(
				"WaitingFor",
				"",
				"What the train waits for while Blocked is on: the name of the train in its way, "
					.. "or what else holds it up. Empty while Blocked is off.",
				{ label = "Waiting For", optional = true }
			),
		},
	},
}
