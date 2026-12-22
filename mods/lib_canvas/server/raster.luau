--!nonstrict
-- Software rasterizer modeled on the Canvas 2D context. No anti-aliasing: a
-- shape covers a pixel when the pixel's center is inside it. Pixels are
-- packed 0xRRGGBB in a buffer, one u32 each.
-- This file builds the raster_* parts into one instance and forwards to it. A reload of any
-- part rebuilds them all into the same Canvas class, so existing canvases get the new code.

local Fill = require("./raster_fill")
local Shapes = require("./raster_shapes")
local Paths = require("./raster_paths")
local Text = require("./raster_text")

local Raster = {}
-- The canvases' metatable, which each build fills in place. It stays off Raster: the game
-- freezes a module's tables for a mod that requires it, and a frozen one can't be rebuilt.
local Canvas = {}
Canvas.__index = Canvas

local NAMED = {
	black = 0x000000,
	white = 0xffffff,
	red = 0xff0000,
	lime = 0x00ff00,
	green = 0x008000,
	blue = 0x0000ff,
	yellow = 0xffff00,
	cyan = 0x00ffff,
	aqua = 0x00ffff,
	magenta = 0xff00ff,
	fuchsia = 0xff00ff,
	gray = 0x808080,
	grey = 0x808080,
	silver = 0xc0c0c0,
	maroon = 0x800000,
	olive = 0x808000,
	purple = 0x800080,
	teal = 0x008080,
	navy = 0x000080,
	orange = 0xffa500,
	pink = 0xffc0cb,
	brown = 0xa52a2a,
	gold = 0xffd700,
	violet = 0xee82ee,
	indigo = 0x4b0082,
}
Raster.NAMED = NAMED
Raster.MAX_INDEXED = 65536

-- the instance's functions, and the makes it was built from
local inst
local made = {}

-- Empties dst and copies src into it, so a table other modules hold stays the same table.
local function replace(dst, src)
	table.clear(dst)
	for k, v in src do
		dst[k] = v
	end
end

local refresh

local function build()
	local P = {
		Raster = Raster,
		NAMED = Raster.NAMED,
		-- canvases' metatable; the parts add their methods to Canvas, copied in at the end
		Class = Canvas,
		Canvas = {},
		refresh = refresh,
	}
	made = { Fill.make, Shapes.make, Paths.make, Text.make }
	P.fill = Fill.make(P)
	P.shapes = Shapes.make(P)
	P.paths = Paths.make(P)
	P.text = Text.make(P)
	replace(Canvas, P.Canvas)
	Canvas.__index = Canvas
	local F = P.fill
	inst = {
		new = F.new,
		parseColor = F.parseColor,
		hex = F.hex,
		spansForTest = F.spansForTest,
		decodeB64url = P.text.decodeB64url,
	}
end

-- Rebuilds when a reload has changed any part. A build that fails keeps the instance it
-- had and isn't tried again until a part changes once more.
function refresh()
	if
		Fill.make ~= made[1]
		or Shapes.make ~= made[2]
		or Paths.make ~= made[3]
		or Text.make ~= made[4]
	then
		build()
	end
end

build()

function Raster.new(w: number, h: number, background: any?)
	refresh()
	return inst.new(w, h, background)
end

-- Returns packed rgb and alpha 0..1, or nil for "none" / unparseable input.
function Raster.parseColor(v: any): (number?, number)
	refresh()
	return inst.parseColor(v)
end

-- "#rrggbb", or "#rrggbbaa" when alpha (0..1) is below 1.
function Raster.hex(rgb: number, a: number?): string
	refresh()
	return inst.hex(rgb, a)
end

-- Decode base64url text into a new buffer of exactly n bytes, or nil.
function Raster.decodeB64url(text: string, n: number): buffer?
	refresh()
	return inst.decodeB64url(text, n)
end

-- The span buffer: its rows, starts, ends, and count.
function Raster.spansForTest(): ({ number }, { number }, { number }, number)
	refresh()
	return inst.spansForTest()
end

return Raster
