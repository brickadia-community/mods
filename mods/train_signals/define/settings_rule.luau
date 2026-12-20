--!strict
-- The Train Settings rule, which hosts add in Edit Game to change how trains run on the
-- whole server. define.luau defines it, and server/rule.luau reads it.

return {
	name = "Train Settings",
	summary = "Sets how fast trains speed up and slow down, and whether rails show their "
		.. "block's color.",
	tags = "trains rails signals acceleration braking color blocks",
	icon = "train",
	fields = {
		{
			name = "colorRails",
			type = "boolean",
			default = false,
			displayName = "Color Rails by Block",
			tooltip = "Colors every rail mount, and so the rails leaving its front, by its "
				.. "block. When off, mounts keep their colors, and the Rail Block Color Tool "
				.. "still colors them.",
		},
		{
			name = "acceleration",
			type = "number",
			default = 4,
			min = 0.5,
			max = 50,
			displayName = "Acceleration",
			tooltip = "How fast trains speed up, in studs per second per second, unless their "
				.. "Train Controller sets its own Acceleration. A fifth of this on micro rails.",
		},
		{
			name = "braking",
			type = "number",
			default = 5,
			min = 0.5,
			max = 50,
			displayName = "Braking",
			tooltip = "How fast trains slow down, in studs per second per second, unless their "
				.. "Train Controller sets its own Braking. Trains plan their stops at Stations "
				.. "and red signals from it. A fifth of this on micro rails.",
		},
	},
}
