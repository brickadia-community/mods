--!nonstrict
-- Text in the built-in pixel fonts, and pixels: putPixels, palettes, putIndexed, getPixel.

local Helpers = require("@lib_helpers/server/api")
local Font = require("./font")

local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
local readu32, writeu32 = buffer.readu32, buffer.writeu32

local M = {}

function M.make(P)
	local Raster, Canvas = P.Raster, P.Canvas
	local F = P.fill
	local parseColor, span, pixelSpan, polySpans = F.parseColor, F.span, F.pixelSpan, F.polySpans
	local resetSpans, setWindow = F.resetSpans, F.setWindow

	------------------------------------------------------------------------------
	-- Text (built-in pixel fonts). Each lit glyph pixel is a square in user
	-- space, so the transform moves, scales and rotates text like any shape.

	function Canvas:measureText(text: string)
		local st = self.state
		text = tostring(text)
		if not utf8.len(text) then
			self:fail("measureText: the text isn't valid UTF-8")
			text = ""
		end
		local w, h = Font.measure(st.font, st.fontScale, text)
		return { width = w, height = h }
	end

	-- Returns the width drawn, which leaves out text past the 1024-byte limit.
	function Canvas:fillText(text: string, x: number, y: number): number
		local st = self.state
		text = tostring(text)
		if #text > 1024 then
			-- cut at a character boundary so the rest still decodes
			local cut = 1025
			while cut > 1 do
				local byte = string.byte(text, cut)
				if byte < 0x80 or byte >= 0xC0 then
					break
				end
				cut -= 1
			end
			text = string.sub(text, 1, cut - 1)
			self:fail("fillText: text past 1024 bytes was left out")
		end
		if not utf8.len(text) then
			self:fail("fillText: the text isn't valid UTF-8")
			return 0
		end
		local font, s = st.font, st.fontScale
		local w, h = Font.measure(font, s, text)
		local ox, oy = 0, 0
		if st.textAlign == "center" then
			ox = -floor(w / 2)
		elseif st.textAlign == "right" then
			ox = -w
		end
		if st.textBaseline == "middle" then
			oy = -floor(h / 2)
		elseif st.textBaseline == "bottom" then
			oy = -h
		end
		-- translation only: whole canvas pixels from the rounded origin
		local shifted = st.a == 1 and st.b == 0 and st.c == 0 and st.d == 1
		local dx, dy = 0, 0
		if shifted then
			dx, dy = self:tx(x, y)
			dx, dy = floor(dx + 0.5) + ox, floor(dy + 0.5) + oy
		else
			x += ox
			y += oy
		end
		setWindow(self.w, self.h)
		local W, H = self.w, self.h
		local gh = font.height * s
		local pen = 0
		for _, c in utf8.codes(text) do
			local g = font.glyphs[c] or font.fallback
			local cells = {}
			-- a glyph wholly off the canvas has no spans: skip it before making them
			local gw = g.w * s
			local off
			if shifted then
				local gx = dx + pen
				off = gx >= W or gx + gw <= 0 or dy >= H or dy + gh <= 0
			else
				local ax, ay = self:tx(x + pen, y)
				local bx, by = self:tx(x + pen + gw, y)
				local cx, cy = self:tx(x + pen + gw, y + gh)
				local ex, ey = self:tx(x + pen, y + gh)
				local sum = ax + bx + cx + ex + ay + by + cy + ey
				off = sum == sum
					and (
						max(ax, bx, cx, ex) <= 0
						or min(ax, bx, cx, ex) >= W
						or max(ay, by, cy, ey) <= 0
						or min(ay, by, cy, ey) >= H
					)
			end
			for r = 1, if off then 0 else font.height do
				local m = g.rows[r]
				if m ~= 0 then
					local col = 0
					while col < g.w do
						if bit32.btest(m, bit32.lshift(1, col)) then
							local startCol = col
							while col < g.w and bit32.btest(m, bit32.lshift(1, col)) do
								col += 1
							end
							local x0, x1 = pen + startCol * s, pen + col * s
							local y0 = (r - 1) * s
							if shifted then
								for sy = 0, s - 1 do
									span(dy + y0 + sy, dx + x0, dx + x1)
								end
							else
								local y1 = y0 + s
								local ax, ay = self:tx(x + x0, y + y0)
								local bx, by = self:tx(x + x1, y + y0)
								local cx, cy = self:tx(x + x1, y + y1)
								local ex, ey = self:tx(x + x0, y + y1)
								table.insert(cells, { ax, ay, bx, by, cx, cy, ex, ey })
							end
						else
							col += 1
						end
					end
				end
			end
			-- the cells don't overlap, so one fill per glyph covers each pixel once
			if #cells > 0 and not polySpans(cells, "nonzero", 0, self.h) then
				self:fail("fillText: a glyph is too complex to draw")
			end
			pen += (g.w + font.spacing) * s
		end
		self:paint(st.fill, st.fillA)
		return w
	end

	------------------------------------------------------------------------------
	-- Pixels

	-- Blit a w-wide image at (x, y). The transform places the corner only: the
	-- image is one canvas pixel per pixel, never scaled or rotated. data is a list of
	-- colors (false = transparent) or a string whose characters are keys of
	-- palette; characters the palette doesn't name are transparent.
	function Canvas:putPixels(x: number, y: number, w: number, data: any, palette: any?)
		local dx, dy = self:tx(x, y)
		dx, dy = floor(dx + 0.5), floor(dy + 0.5)
		w = max(1, floor(w))
		local st = self.state
		local colors = {}
		local n
		if type(data) == "string" then
			n = #data
			if n > 65536 then
				self:fail("putPixels: an image holds at most 65536 pixels")
				return
			end
			local pal = {}
			if type(palette) == "table" then
				for k, v in palette do
					local rgb, a = parseColor(v)
					if rgb then
						pal[tostring(k)] = { rgb, a }
					end
				end
			end
			for i = 1, n do
				local ch = string.sub(data, i, i)
				colors[i] = pal[ch] or false
			end
		elseif type(data) == "table" then
			n = #data
			if n > 65536 then
				self:fail("putPixels: an image holds at most 65536 pixels")
				return
			end
			for i = 1, n do
				local v = data[i]
				if v then
					local rgb, a = parseColor(v)
					colors[i] = if rgb then { rgb, a } else false
				else
					colors[i] = false
				end
			end
		else
			self:fail("putPixels: data must be text or a list of colors")
			return
		end
		-- one paint per color, as row runs
		local groups = {}
		for i = 1, n do
			local c = colors[i]
			if c then
				local key = c[1] * 256 + floor(c[2] * 255)
				local g = groups[key]
				if not g then
					g = { c = c, cells = {} }
					groups[key] = g
				end
				table.insert(g.cells, i - 1)
			end
		end
		for _, g in groups do
			resetSpans()
			for _, idx in g.cells do
				local px, py = idx % w, idx // w
				pixelSpan(dy + py, dx + px)
			end
			self:paint(g.c[1], g.c[2])
		end
	end

	-- Palette-indexed pixels, for emulators and video (lib_doom).
	-- Both take base64url text (A-Z a-z 0-9 - _, no padding). setPalette takes
	-- up to 256 colors as r, g, b bytes; it belongs to the writer's drawing
	-- state like a fill style. putIndexed writes w x h palette indices, one byte
	-- each, row by row, at (x, y) in device pixels: no transform, alpha or
	-- blending, cut to the clip rectangle and the canvas. Only the rows that
	-- changed are marked dirty, so a present re-sends only those.

	local unbase64 = Helpers.unbase64
	local B64URL = table.freeze({ url = true, loose = true, buffer = true })

	-- Decode base64url text into a new buffer of exactly n bytes, or nil.
	local function decodeB64url(text: string, n: number): buffer?
		if type(text) ~= "string" or #text ~= (n * 4 + 2) // 3 then
			return nil
		end
		local out = unbase64(text, B64URL)
		if out == nil or buffer.len(out) ~= n then
			return nil
		end
		return out
	end

	function Canvas:setPalette(text: string)
		local n = if type(text) == "string" then (#text * 3) // 4 else 0
		n -= n % 3
		local bytes = n > 0 and n <= 768 and decodeB64url(text, n)
		if not bytes then
			self:fail("setPalette: not base64url text of 1 to 256 colors")
			return
		end
		local pal = table.create(256, 0)
		for i = 0, n // 3 - 1 do
			local r, g, b =
				buffer.readu8(bytes, i * 3),
				buffer.readu8(bytes, i * 3 + 1),
				buffer.readu8(bytes, i * 3 + 2)
			pal[i + 1] = r * 65536 + g * 256 + b
		end
		self.state.palette = pal
	end

	function Canvas:putIndexed(x: number, y: number, w: number, h: number, text: string)
		local pal = self.state.palette
		if
			type(x) ~= "number"
			or type(y) ~= "number"
			or type(w) ~= "number"
			or type(h) ~= "number"
		then
			self:fail("putIndexed: x, y, w and h must be numbers")
			return
		end
		x, y, w, h = floor(x), floor(y), floor(w), floor(h)
		if not pal then
			self:fail("putIndexed: no palette is set (setPalette)")
			return
		end
		if not (w >= 1 and h >= 1 and w * h <= Raster.MAX_INDEXED) then
			self:fail(
				"putIndexed: w and h must be at least 1, and w * h at most " .. Raster.MAX_INDEXED
			)
			return
		end
		local src = decodeB64url(text, w * h)
		if not src then
			self:fail("putIndexed: the text isn't w * h bytes of base64url")
			return
		end
		local st = self.state
		local cw = self.w
		local x0 = max(x, 0, st.clipX0 > -math.huge and ceil(st.clipX0) or 0)
		local y0 = max(y, 0, st.clipY0 > -math.huge and ceil(st.clipY0) or 0)
		local x1 = min(x + w, cw, st.clipX1 < math.huge and floor(st.clipX1) or cw)
		local y1 = min(y + h, self.h, st.clipY1 < math.huge and floor(st.clipY1) or self.h)
		if x1 <= x0 or y1 <= y0 then
			return
		end
		local fb = self.fb
		local readu8 = buffer.readu8
		local dy0, dy1 = nil, nil
		for yy = y0, y1 - 1 do
			local s = (yy - y) * w - x
			local base = yy * cw
			local changed = false
			for xx = x0, x1 - 1 do
				local rgb = pal[readu8(src, s + xx) + 1]
				local o = (base + xx) * 4
				if readu32(fb, o) ~= rgb then
					writeu32(fb, o, rgb)
					changed = true
				end
			end
			if changed then
				dy0 = dy0 or yy
				dy1 = yy + 1
			end
		end
		if dy0 then
			self:markDirty(x0, dy0, x1, dy1)
		end
	end

	function Canvas:getPixel(x: number, y: number): number?
		x, y = floor(x), floor(y)
		-- written so that NaN is off the canvas too
		if not (x >= 0 and y >= 0 and x < self.w and y < self.h) then
			return nil
		end
		return readu32(self.fb, (y * self.w + x) * 4)
	end

	return {
		decodeB64url = decodeB64url,
	}
end

return M
