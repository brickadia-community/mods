--!strict
-- The Walker, Leg, and Arm gates, as plain data. define.luau makes them.

export type Port = {
	name: string,
	type: string,
	out: boolean?,
	-- without a physical port on the gate: it is wired from the gate's own wire menu
	optional: boolean?,
	default: any,
	label: string?,
	min: number?,
	max: number?,
	tip: string,
}

local OUT, OPTIONAL = true, true

return {
	{
		id = "walker",
		name = "IK Controller",
		icon = "spider",
		summary = "Controls the current physics object as an IK Walker, with the legs of the IK "
			.. "Leg gates wired to it.",
		tags = "ik leg walk robot spider mech walker climb inverse kinematics",
		ports = {
			{
				name = "Forward",
				type = "number",
				default = 0,
				tip = "Walking speed forward, from -1 for backward to 1.",
			},
			{
				name = "Strafe",
				type = "number",
				default = 0,
				tip = "Walking speed to the right, from -1 for left to 1.",
			},
			{
				name = "Turn",
				type = "number",
				default = 0,
				tip = "Turning speed to the right, from -1 for left to 1.",
			},
			{
				name = "MouseTurn",
				type = "number",
				default = 0,
				tip = "The Input Yaw output of a Seat Control Splitter. Turns the walker with "
					.. "the mouse.",
			},
			{
				name = "MouseTilt",
				type = "number",
				default = 0,
				label = "Mouse Pitch",
				tip = "The Input Pitch output of a Seat Control Splitter. Pitches the walker "
					.. "with the mouse.",
			},
			{
				name = "Up",
				type = "number",
				default = 0,
				label = "Jump / Crouch",
				tip = "Jumps when it goes from 1 to 0, higher the longer it was 1. Crouches at "
					.. "-1.",
			},
			{
				name = "Sprint",
				type = "boolean",
				default = false,
				tip = "Whether the walker sprints.",
			},
			{
				name = "Enabled",
				type = "boolean",
				default = true,
				optional = OPTIONAL,
				tip = "Whether the walker moves. When off, its joints go back to how the legs were "
					.. "attached, so that you can build on it.",
			},
			{
				name = "Speed",
				type = "number",
				default = 1,
				min = 0.1,
				max = 20,
				optional = OPTIONAL,
				tip = "Multiplies the walking speed.",
			},
			{
				name = "JumpPower",
				type = "number",
				default = 1,
				min = 0.1,
				max = 50,
				optional = OPTIONAL,
				label = "Jump Power",
				tip = "Multiplies the jump height.",
			},
			{
				name = "BodyOffset",
				type = "Vector3",
				optional = OPTIONAL,
				label = "Body Offset",
				tip = "Moves the body from where it rests over its feet, in units: X to the front, "
					.. "Y to the right, and Z up.",
			},
			{
				name = "StepLength",
				type = "number",
				default = 1,
				min = 0.5,
				max = 10,
				optional = OPTIONAL,
				label = "Step Length",
				tip = "Multiplies the length of each step, up to the reach of the legs. At 10 "
					.. "the walker takes the longest steps it can, also when it walks slowly.",
			},
			{
				name = "LegsAtOnce",
				type = "integer",
				default = 0,
				min = 0,
				max = 12,
				optional = OPTIONAL,
				label = "Legs at Once",
				tip = "The most legs that step at the same time. 0 uses half of the legs. "
					.. "Fewer can slow the walker down.",
			},
			{
				name = "KeepPitch",
				type = "boolean",
				default = true,
				optional = OPTIONAL,
				label = "Keep Pitch",
				tip = "Whether the walker keeps its pitch. When off, it returns to its resting "
					.. "angle when the mouse stops.",
			},
			{
				name = "MinPitch",
				type = "number",
				default = -25,
				min = -60,
				max = 60,
				optional = OPTIONAL,
				label = "Min Pitch",
				tip = "The lowest pitch, in degrees.",
			},
			{
				name = "MaxPitch",
				type = "number",
				default = 25,
				min = -60,
				max = 60,
				optional = OPTIONAL,
				label = "Max Pitch",
				tip = "The highest pitch, in degrees.",
			},
			{
				name = "CanJump",
				type = "boolean",
				default = true,
				optional = OPTIONAL,
				label = "Can Jump",
				tip = "Whether the walker jumps.",
			},
			{
				name = "CanLeap",
				type = "boolean",
				default = true,
				optional = OPTIONAL,
				label = "Can Leap",
				tip = "Whether jumps go in the direction of movement. When off, they go "
					.. "straight up.",
			},
			{
				name = "CanCrouch",
				type = "boolean",
				default = true,
				optional = OPTIONAL,
				label = "Can Crouch",
				tip = "Whether the walker crouches.",
			},
			{
				name = "CrouchHeight",
				type = "number",
				default = 0.6,
				min = 0.3,
				max = 1,
				optional = OPTIONAL,
				label = "Crouch Height",
				tip = "How high the walker stays while it crouches. 1 is its usual height, and 0.5 "
					.. "is half of it. With two legs, it stays at 0.5 or higher.",
			},
			{
				name = "CanClimb",
				type = "boolean",
				default = true,
				optional = OPTIONAL,
				label = "Can Climb",
				tip = "Whether the walker climbs walls and ceilings. When off, it stays on the "
					.. "ground and falls off ledges.",
			},
			{
				name = "FixCollision",
				type = "boolean",
				default = false,
				optional = OPTIONAL,
				label = "Fix Leg Collision",
				tip = "Toggle to fix physics collision for the legs, so that they don't bump into "
					.. "the ground. This setting will uncheck itself after applying.",
			},
			{
				name = "Legs",
				type = "Component",
				out = OUT,
				tip = "Plugs into the IK Controller input of every IK Leg gate.",
			},
			{
				name = "Error",
				type = "string",
				default = "",
				out = OUT,
				optional = OPTIONAL,
				tip = "Why the walker can't walk, or empty.",
			},
		},
	},
	{
		id = "leg",
		name = "IK Leg",
		icon = "shoe-prints",
		summary = "Turns the hip and knee joints of one leg of an IK Walker. The joints can be "
			.. "Ball Joints (Servo) or Ball Joints (Rigid).",
		tags = "ik leg walk robot spider mech hip knee foot inverse kinematics",
		ports = {
			{
				name = "Walker",
				type = "Component",
				label = "IK Controller",
				tip = "The Legs output of an IK Controller gate.",
			},
			{
				name = "Hip",
				type = "Rotator",
				out = OUT,
				label = "Hip Joint Target Rotation",
				tip = "Plugs into Target Rotation of the hip joint.",
			},
			{
				name = "Knee",
				type = "Rotator",
				out = OUT,
				label = "Knee Joint Target Rotation",
				tip = "Plugs into Target Rotation of the knee joint.",
			},
			{
				name = "FootOffset",
				type = "Vector3",
				optional = OPTIONAL,
				label = "Foot Offset",
				tip = "Moves where the foot stands, in units: X to the front of the walker, Y to "
					.. "the right, and Z up.",
			},
			{
				name = "FootDistance",
				type = "number",
				default = 1,
				min = 0,
				max = 2,
				optional = OPTIONAL,
				label = "Foot Distance",
				tip = "Multiplies how far from the hip the foot stands, up to the reach of the "
					.. "leg.",
			},
			{
				name = "StepHeight",
				type = "number",
				default = 1,
				min = 0,
				max = 4,
				optional = OPTIONAL,
				label = "Step Height",
				tip = "Multiplies how high the foot goes in a step.",
			},
			{
				name = "StepGroup",
				type = "integer",
				default = 0,
				min = 0,
				max = 2,
				optional = OPTIONAL,
				label = "Step Group",
				tip = "The legs that this one steps together with, 1 or 2. 0 picks a group by the "
					.. "leg's place.",
			},
			{
				name = "Standing",
				type = "boolean",
				default = false,
				out = OUT,
				optional = OPTIONAL,
				tip = "On while the foot stands on something. Off while it is in the air during a "
					.. "step or a jump, and while the walker hangs or falls.",
			},
			{
				name = "JustStepped",
				type = "exec",
				out = OUT,
				optional = OPTIONAL,
				label = "Just Stepped",
				tip = "Fires once each time the foot comes down, from a step or a jump. Wire a "
					.. "sound or an effect to it.",
			},
			{
				name = "Error",
				type = "string",
				default = "",
				out = OUT,
				optional = OPTIONAL,
				tip = "What the leg is missing, or empty.",
			},
		},
	},
	{
		id = "arm",
		name = "IK Arm",
		icon = "hand",
		summary = "Turns the joints of an arm so that its hand goes to a goal. The joints can be "
			.. "Ball Joints (Servo) or Ball Joints (Rigid).",
		tags = "ik arm hand reach robot crane grab shoulder elbow wrist inverse kinematics",
		ports = {
			{
				name = "Goal",
				type = "Vector3",
				tip = "Where the hand goes, as a position in the world.",
			},
			{
				name = "GoalNormal",
				type = "Vector3",
				label = "Goal Normal",
				tip = "The direction that the surface at the goal faces. The hand points against "
					.. "it. 0, 0, 0 lets the hand point any way.",
			},
			{
				name = "Shoulder",
				type = "Rotator",
				out = OUT,
				label = "Shoulder Joint Target Rotation",
				tip = "Plugs into Target Rotation of the shoulder joint.",
			},
			{
				name = "Elbow",
				type = "Rotator",
				out = OUT,
				label = "Elbow Joint Target Rotation",
				tip = "Plugs into Target Rotation of the elbow joint.",
			},
			{
				name = "Wrist",
				type = "Rotator",
				out = OUT,
				label = "Wrist Joint Target Rotation",
				tip = "Plugs into Target Rotation of the wrist joint. An arm also works without a "
					.. "wrist.",
			},
			{
				name = "Enabled",
				type = "boolean",
				default = true,
				optional = OPTIONAL,
				tip = "Whether the arm moves. When off, its joints go back to how the arm was "
					.. "attached, so that you can build on it.",
			},
			{
				name = "Speed",
				type = "number",
				default = 1,
				min = 0.1,
				max = 20,
				optional = OPTIONAL,
				tip = "Multiplies how fast the hand moves.",
			},
			{
				name = "Threshold",
				type = "number",
				default = 5,
				min = 0.1,
				max = 1000,
				optional = OPTIONAL,
				tip = "How close to the goal the hand has to be for Reached, in units.",
			},
			{
				name = "GoalDistance",
				type = "number",
				default = 0,
				min = -1000,
				max = 1000,
				optional = OPTIONAL,
				label = "Goal Distance",
				tip = "How far from the goal the hand stops, in units.",
			},
			{
				name = "ElbowDirection",
				type = "Vector3",
				optional = OPTIONAL,
				label = "Elbow Direction",
				tip = "Which way the elbow points: X to the front of the gate, Y to the right, and "
					.. "Z up. 0, 0, 0 is up.",
			},
			{
				name = "RelativeGoal",
				type = "boolean",
				default = false,
				optional = OPTIONAL,
				label = "Relative Goal",
				tip = "When on, Goal and Goal Normal are measured from the shoulder and move with "
					.. "the arm: X to the front of the gate, Y to the right, and Z up.",
			},
			{
				name = "Reached",
				type = "boolean",
				default = false,
				out = OUT,
				optional = OPTIONAL,
				tip = "Turns on when the hand gets to the goal, and off when the goal or the hand "
					.. "moves away.",
			},
			{
				name = "Distance",
				type = "number",
				default = 0,
				out = OUT,
				optional = OPTIONAL,
				tip = "How far the hand still has to go, in units.",
			},
			{
				name = "Error",
				type = "string",
				default = "",
				out = OUT,
				optional = OPTIONAL,
				tip = "What the arm is missing, or empty.",
			},
		},
	},
} :: {
	{
		id: string,
		name: string,
		icon: string,
		summary: string,
		tags: string,
		ports: { Port },
	}
}
