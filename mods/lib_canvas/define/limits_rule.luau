--!strict
-- The Canvas Limits rule, which hosts add in Edit Game to change the Canvas gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "Canvas Limits",
	summary = "Sets how much of each server tick the Canvas gates and displays may use, "
		.. "and how much they may send players.",
	tags = "limits time tick bricks text performance canvas display",
	icon = "gauge",
	fields = {
		{
			name = "gateMs",
			type = "number",
			default = 4,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that all Canvas gates together may "
				.. "use. Gates past it wait for the next tick.",
		},
		{
			name = "commandMs",
			type = "number",
			default = 4,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Command Time Per Tick",
			tooltip = "Milliseconds of each server tick that all displays together may "
				.. "spend running the drawing commands other mods send.",
		},
		{
			name = "meshMs",
			type = "number",
			default = 2,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Merge Time Per Tick",
			tooltip = "Milliseconds of each server tick that Merge Bricks displays may "
				.. "spend building their bricks, and all displays putting back what "
				.. "players changed on their bricks.",
		},
		{
			name = "brickChanges",
			type = "integer",
			default = 1000,
			min = 16,
			max = 100000,
			displayName = "Brick Changes Per Tick",
			tooltip = "Brick places, deletes and recolors that all displays together may "
				.. "send players each tick.",
		},
		{
			name = "textBytes",
			type = "integer",
			default = 65536,
			min = 4096,
			max = 1048576,
			unit = "Bytes",
			displayName = "Text Per Tick",
			tooltip = "Bytes of text tile updates that all displays together may send "
				.. "players each tick.",
		},
	},
}
