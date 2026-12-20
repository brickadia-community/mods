--!strict
-- The texts define.luau and guide.luau hand the game besides the gate specs': the tools',
-- the signal prefabs', and the /trains command's.

return {
	colorTool = {
		name = "Rail Block Color Tool",
		category = "Tools",
		summary = "Shoot a rail mount to color every mount of its rail network by its block.",
	},
	signalTool = {
		name = "Rail Signal Tool",
		category = "Tools",
		summary = "Shoot near a rail mount to put a Rail Signal there, or right click for a "
			.. "Chain Signal. Shoot it again to switch or remove it.",
	},
	prefabs = {
		rail_signal = "Rail Signal",
		chain_signal = "Chain Signal",
	},
	trainsCommand = "Shows a short guide to Train Signals. Add a topic for one page, such as "
		.. "/trains signals.",
}
