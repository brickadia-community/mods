--!strict
-- Generated from the signal prefabs built in game; don't edit by hand. Per prefab: the
-- shipped prefab's content id, its signal gate, the side of the anchor rail mount the
-- gate's Mount Branch goes into, and where the anchor mount (taken out of the shipped
-- prefab) and every shipped brick land relative to the position the prefab is placed at,
-- unturned, in units. size is the half size of a procedural brick, nil for others.

return {
	rail_signal = {
		prefab = "train_signals:prefabs/rail_signal",
		gate = "train_signals:rail_signal_gate",
		side = "front",
		mountAt = { 0, -40, -76 },
		mountYaw = 0,
		bricks = {
			{ asset = "train_signals:rail_signal_gate", at = { -5, 15, -80 } },
			{ asset = "PB_DefaultOcto", at = { 0, 40, -76 }, size = { 10, 10, 6 } },
			{ asset = "PB_DefaultOcto", at = { -1, 25, 32 }, size = { 10, 10, 2 } },
			{ asset = "PB_DefaultOcto", at = { -1, 25, 52 }, size = { 10, 10, 2 } },
			{ asset = "PB_DefaultOcto", at = { -1, 25, 72 }, size = { 10, 10, 2 } },
			{ asset = "PB_DefaultOcto", at = { 0, 40, -14 }, size = { 5, 5, 36 } },
			{ asset = "PB_DefaultBrick", at = { 3, 25, 52 }, size = { 30, 10, 2 } },
			{ asset = "PB_DefaultBrick", at = { 0, 10, -84 }, size = { 10, 40, 2 } },
			{ asset = "PB_DefaultBrick", at = { 0, 40, 52 }, size = { 5, 5, 30 } },
			{ asset = "PB_DefaultBrick", at = { 0, 30, 84 }, size = { 5, 15, 2 } },
			{ asset = "B_2x_Octo_Cone", at = { 0, 40, -60 } },
		},
	},
	chain_signal = {
		prefab = "train_signals:prefabs/chain_signal",
		gate = "train_signals:chain_signal_gate",
		side = "front",
		mountAt = { 0, -40, -60 },
		mountYaw = 0,
		bricks = {
			{ asset = "train_signals:chain_signal_gate", at = { -5, 15, -64 } },
			{ asset = "PB_DefaultWedge", at = { 0, 30, 66 }, size = { 15, 5, 4 } },
			{ asset = "PB_DefaultOcto", at = { 0, 40, -60 }, size = { 10, 10, 6 } },
			{ asset = "PB_DefaultOcto", at = { -1, 25, 48 }, size = { 10, 10, 2 } },
			{ asset = "PB_DefaultOcto", at = { 0, 40, 2 }, size = { 5, 5, 36 } },
			{ asset = "PB_DefaultBrick", at = { 0, 40, 48 }, size = { 5, 5, 10 } },
			{ asset = "PB_DefaultBrick", at = { 0, 10, -68 }, size = { 10, 40, 2 } },
			{ asset = "PB_DefaultBrick", at = { 3, 25, 48 }, size = { 10, 10, 2 } },
			{ asset = "PB_DefaultBrick", at = { 0, 30, 60 }, size = { 5, 15, 2 } },
			{ asset = "B_2x_Octo_Cone", at = { 0, 40, -44 } },
		},
	},
}
