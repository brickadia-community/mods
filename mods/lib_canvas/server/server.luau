--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- font.luau's Normal font: glyphs of the Hitachi HD44780 character ROM (A00), license unknown
-- display.luau's FONT_GEOMETRY: heightmap2brz (MIT):
--   https://github.com/brickadia-community/heightmap2brz
-- the line rasterizer (lineSpans): Alois Zingl's plotLine (MIT):
--   https://github.com/zingl/Bresenham; LICENSES/Bresenham.txt

local Helpers = require("@lib_helpers/server/api")
local Api = require("./api")
local Display = require("./display")
local Gates = require("./gates")
local Keep = require("./keep")

Display.start(Helpers)
Gates.start(Helpers)
Api.start(Helpers)
Keep.start({ keeper = "lib_canvas:keeper" })

Helpers.addTests("lib_canvas", function()
	return require("./tests")
end)
