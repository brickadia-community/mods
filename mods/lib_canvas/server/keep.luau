--!nonstrict
-- Deletes the keeper bricks older saves of a mod hold: hidden bricks of the mod's own, in
-- one block of slots far from any build, that described its bricks before those saved
-- with the world. Each world is checked once, when it loads; one with nothing in the
-- block costs a single box query. Add lib_canvas to your bundle.json dependencies and call:
--
--   local Keep = require("@lib_canvas/server/keep")
--   Keep.start({ keeper = "my_mod:keeper" }) -- the hidden keeper brick asset
--
-- The mod still defines the keeper asset, so the keepers load and can be found.

local Keep = {}

-- the block of slots keepers were placed in
local ORIGIN = Vector3i(-480000, -480000, 240000)
local SPACING = 4
local ROW = 256
local LAYERS = 4
local REGION_MIN = ORIGIN - Vector3i(2, 2, 2)
local REGION_MAX = ORIGIN + Vector3i(ROW * SPACING + 2, ROW * SPACING + 2, LAYERS * SPACING + 2)

function Keep.start(cfg)
	local keeperAsset =
		assert(Content.BrickAsset.Get(cfg.keeper), "keep: no brick asset " .. cfg.keeper)

	local function sweep()
		local grid = Game.globalGrid
		if not grid:AnyInBox(REGION_MIN, REGION_MAX) then
			return
		end
		local n = 0
		for _, b in grid:InBox(REGION_MIN, REGION_MAX, 0) do
			if b.asset == keeperAsset then
				b:Delete()
				n += 1
			end
		end
		if n > 0 then
			print(string.format("[keep] %s: deleted %d keepers", cfg.keeper, n))
		end
	end

	local function run()
		local ok, err = pcall(sweep)
		if not ok then
			print("[keep] " .. cfg.keeper .. ": " .. tostring(err))
		end
	end

	run()
	Game.Loaded:Observe(run)
end

return Keep
