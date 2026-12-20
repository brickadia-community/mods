--!strict
-- The Luau Helpers Limits rule: the time and memory limits every mod built on lib_helpers
-- shares. define.luau defines it, and server/config.luau reads it.

return {
	name = "Luau Helpers Limits",
	summary = "Sets how much of each server tick and how much memory the logic gates of mods "
		.. "built on Luau Helpers may use, and whether owners without the Bypass Applicator "
		.. "Limits permission get lower limits.",
	tags = "limits time tick memory performance lib_helpers",
	icon = "gauge",
	fields = {
		{
			name = "gateMs",
			type = "number",
			default = 6,
			min = 1,
			max = 100,
			unit = "Milliseconds",
			displayName = "Gate Time Per Tick",
			tooltip = "Milliseconds of each server tick that the logic gates of all these mods "
				.. "may use together. Each mod also has a limit of its own.",
		},
		{
			name = "enforceLimits",
			type = "boolean",
			default = false,
			displayName = "Limit Restricted Owners",
			tooltip = "Gives owners without the Bypass Applicator Limits permission, and owners "
				.. "who are offline, lower limits in some gates and the memory limits below.",
		},
		{
			name = "ownerMegabytes",
			type = "integer",
			default = 32,
			min = 1,
			max = 4096,
			unit = "Megabytes",
			displayName = "Memory Per Owner",
			tooltip = "Megabytes the gates of one restricted owner may hold, across all these "
				.. "mods, while Limit Restricted Owners is on.",
		},
		{
			name = "publicMegabytes",
			type = "integer",
			default = 32,
			min = 1,
			max = 4096,
			unit = "Megabytes",
			displayName = "Memory For PUBLIC",
			tooltip = "Megabytes the gates of PUBLIC bricks may hold together, across all "
				.. "these mods, while Limit Restricted Owners is on.",
		},
		{
			name = "serverMegabytes",
			type = "integer",
			default = 512,
			min = 1,
			max = 65536,
			unit = "Megabytes",
			displayName = "Memory For Everyone",
			tooltip = "Megabytes the gates of all restricted owners and PUBLIC may hold "
				.. "together, while Limit Restricted Owners is on.",
		},
	},
}
