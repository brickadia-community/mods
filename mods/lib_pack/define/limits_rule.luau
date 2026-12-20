--!strict
-- The Pack Limits rule, which hosts add in Edit Game to change the Pack gates' limits.
-- define.luau defines it, and server/rule.luau reads it.

return {
	name = "Pack Limits",
	summary = "Sets how much work the Pack gates may do.",
	tags = "limits time tick bytes performance pack compress",
	icon = "gauge",
	fields = {
		{
			name = "gateMs",
			type = "number",
			default = 3,
			min = 0.1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that all Pack gates together may "
				.. "use. A run that needs more goes on in the next ticks.",
		},
		{
			name = "unpackBytes",
			type = "integer",
			default = 262144,
			min = 1024,
			max = 1048576,
			unit = "Bytes",
			displayName = "Most Unpacked Bytes",
			tooltip = "The most bytes Unpack Array and Unpack Map decompress, so a short "
				.. "text can't unpack into a huge one.",
		},
	},
}
