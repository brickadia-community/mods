--!nonstrict
-- Colors, the span buffer, the Canvas core (dirty rectangles, errors), blending (blit,
-- paint and soft shadows), and the span producers that turn shapes into spans.
--
-- The line rasterizer in server/raster_fill.luau (lineSpans) follows plotLine from Alois
-- Zingl's "A Rasterizing Algorithm for Drawing Curves". The code is at
-- https://github.com/zingl/Bresenham and is under this license:
--
-- MIT License
--
-- Copyright (c) 2020 zingl
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.

local Helpers = require("@lib_helpers/server/api")
local Font = require("./font")

local floor, ceil, min, max, abs, sqrt =
	math.floor, math.ceil, math.min, math.max, math.abs, math.sqrt
local readu8, readu32, writeu32 = buffer.readu8, buffer.readu32, buffer.writeu32

local M = {}

function M.make(P)
	local Canvas, Class, NAMED = P.Canvas, P.Class, P.NAMED
	local refresh = P.refresh

	local MAX_EDGES = 8192
	local MAX_ROW_EDGES = 1024 -- path edges crossing one row

	------------------------------------------------------------------------------
	-- Colors

	local function toSrgb(c: number): number
		c = math.clamp(c, 0, 1)
		if c <= 0.0031308 then
			return floor(c * 12.92 * 255 + 0.5)
		end
		return floor((1.055 * c ^ (1 / 2.4) - 0.055) * 255 + 0.5)
	end

	-- Returns packed rgb and alpha 0..1, or nil for "none" / unparseable input.
	local function parseColor(v: any): (number?, number)
		local t = type(v)
		if t == "number" then
			if not Helpers.isFinite(v) then
				return nil, 0
			end
			return floor(v) % 0x1000000, 1
		elseif t == "string" then
			local s = string.lower(string.gsub(v, "%s", ""))
			if s == "none" or s == "transparent" or s == "" then
				return nil, 0
			end
			if NAMED[s] then
				return NAMED[s], 1
			end
			s = string.gsub(s, "^#", "")
			if not string.match(s, "^%x+$") then
				local r, g, b, a =
					string.match(s, "^rgba?%(([%d.]+),([%d.]+),([%d.]+),?([%d.]*)%)$")
				if r then
					local function ch(x)
						local n = tonumber(x) or 0
						return floor(math.clamp(if n == n then n else 0, 0, 255))
					end
					local rgb = ch(r) * 65536 + ch(g) * 256 + ch(b)
					return rgb, if a ~= "" then math.clamp(tonumber(a) or 1, 0, 1) else 1
				end
				return nil, 0
			end
			if #s == 3 or #s == 4 then
				local e = ""
				for i = 1, #s do
					local c = string.sub(s, i, i)
					e ..= c .. c
				end
				s = e
			end
			if #s == 6 then
				return tonumber(s, 16), 1
			elseif #s == 8 then
				return tonumber(string.sub(s, 1, 6), 16), tonumber(string.sub(s, 7, 8), 16) / 255
			end
			return nil, 0
		elseif t == "table" or t == "userdata" or t == "vector" then
			local ok, r = pcall(function()
				return v.r
			end)
			if not ok or r == nil then
				return nil, 0
			end
			local g, b, a = v.g, v.b, v.a
			-- a NaN channel or alpha makes no color
			if r ~= r or g ~= g or b ~= b or a ~= a then
				return nil, 0
			end
			if typeof(v) == "Color" then
				return toSrgb(r) * 65536 + toSrgb(g) * 256 + toSrgb(b),
					if a == nil then 1 else math.clamp(a, 0, 1)
			end
			if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then
				return nil, 0
			end
			local rgb = floor(math.clamp(r, 0, 255)) * 65536
				+ floor(math.clamp(g, 0, 255)) * 256
				+ floor(math.clamp(b, 0, 255))
			return rgb, if type(a) ~= "number" then 1 else math.clamp(a / 255, 0, 1)
		end
		return nil, 0
	end

	-- "#rrggbb", or "#rrggbbaa" when alpha (0..1) is below 1.
	local function hex(rgb: number, a: number?): string
		if a and a < 1 then
			return string.format("#%06x%02x", rgb, floor(math.clamp(a, 0, 1) * 255 + 0.5))
		end
		return string.format("#%06x", rgb)
	end

	------------------------------------------------------------------------------
	-- Span buffer: shapes become runs of pixels [x0, x1) on row y.

	local SY, SX0, SX1 = {}, {}, {}
	local nSpans = 0

	-- The canvas being drawn: spans outside it are dropped here, and every span
	-- producer limits its loops to it, so a huge or infinite coordinate costs
	-- no more than the canvas size.
	local WIN_W, WIN_H = 0, 0

	local function span(y: number, x0: number, x1: number)
		-- also false for a NaN
		if not (y >= 0 and y < WIN_H) then
			return
		end
		if x0 < 0 then
			x0 = 0
		end
		if x1 > WIN_W then
			x1 = WIN_W
		end
		if x1 > x0 then
			nSpans += 1
			SY[nSpans], SX0[nSpans], SX1[nSpans] = y, x0, x1
		end
	end

	-- Adds pixel (x, y), joined to the last span when that one ends there.
	local function pixelSpan(y: number, x: number)
		if nSpans > 0 and SY[nSpans] == y and SX1[nSpans] == x then
			SX1[nSpans] += 1
		else
			span(y, x, x + 1)
		end
	end

	local function resetSpans()
		nSpans = 0
	end

	local function spanCount(): number
		return nSpans
	end

	local function setSpanCount(k: number)
		nSpans = k
	end

	local function setWindow(w: number, h: number)
		WIN_W, WIN_H = w, h
	end

	local function spansForTest(): ({ number }, { number }, { number }, number)
		return SY, SX0, SX1, nSpans
	end

	------------------------------------------------------------------------------
	-- Canvas

	local function defaultState()
		return {
			fill = 0xffffff,
			fillA = 1,
			stroke = 0xffffff,
			strokeA = 1,
			lineWidth = 1,
			lineCap = "butt",
			lineJoin = "miter",
			miterLimit = 10,
			alpha = 1,
			blend = "normal",
			-- device = (a*x + c*y + e, b*x + d*y + f)
			a = 1,
			b = 0,
			c = 0,
			d = 1,
			e = 0,
			f = 0,
			clipX0 = -math.huge,
			clipY0 = -math.huge,
			clipX1 = math.huge,
			clipY1 = math.huge,
			font = Font.default,
			fontScale = 1,
			fontSpec = "Normal",
			textAlign = "left",
			textBaseline = "top",
			shadow = 0x000000,
			shadowA = 0,
			shadowX = 0,
			shadowY = 0,
			shadowBlur = 0,
		}
	end

	local function copyState(s)
		local t = {}
		for k, v in s do
			t[k] = v
		end
		return t
	end

	local function new(w: number, h: number, background: any?)
		local bg = parseColor(background or 0x000000) or 0
		local self = setmetatable({
			w = w,
			h = h,
			fb = buffer.create(w * h * 4),
			background = bg,
			state = defaultState(),
			stack = {},
			path = {},
			version = 0,
			-- dirty rectangle since the last takeDirty, exclusive max
			dx0 = 0,
			dy0 = 0,
			dx1 = w,
			dy1 = h,
			errors = 0,
		}, Class)
		self:clear()
		return self
	end

	function Canvas:markDirty(x0: number, y0: number, x1: number, y1: number)
		if self.dx1 <= self.dx0 then
			self.dx0, self.dy0, self.dx1, self.dy1 = x0, y0, x1, y1
		else
			self.dx0, self.dy0 = min(self.dx0, x0), min(self.dy0, y0)
			self.dx1, self.dy1 = max(self.dx1, x1), max(self.dy1, y1)
		end
		self.version += 1
	end

	-- Counts an error and keeps its message, which the display shows as its last error.
	function Canvas:fail(message: string)
		self.errors += 1
		self.lastError = message
	end

	-- Returns and resets the dirty rectangle (x0, y0, x1, y1), or nil when clean.
	function Canvas:takeDirty()
		-- a present picks up parts reloaded since the last one
		refresh()
		if self.dx1 <= self.dx0 or self.dy1 <= self.dy0 then
			return nil
		end
		local a, b, c, d = self.dx0, self.dy0, self.dx1, self.dy1
		self.dx0, self.dy0, self.dx1, self.dy1 = 0, 0, 0, 0
		return a, b, c, d
	end

	-- Blend tables: for one color, alpha and blend mode, the new value of each channel of a
	-- destination pixel, by that channel's old value. Entries 0..255 hold red (shifted into
	-- place), 256..511 green, 512..767 blue, so a blended pixel is the sum of three reads.
	local LUT_BYTES = 3072

	local function fillLut(
		lut,
		base: number,
		r: number,
		g: number,
		b: number,
		a: number,
		blend: string
	)
		for v = 0, 255 do
			local nr, ng, nb
			if blend == "normal" then
				nr, ng, nb = v + (r - v) * a, v + (g - v) * a, v + (b - v) * a
			elseif blend == "add" then
				nr, ng, nb = v + r * a, v + g * a, v + b * a
			else -- multiply
				nr = v + (v * r / 255 - v) * a
				ng = v + (v * g / 255 - v) * a
				nb = v + (v * b / 255 - v) * a
			end
			local o = base + v * 4
			writeu32(lut, o, min(255, floor(nr + 0.5)) * 65536)
			writeu32(lut, o + 1024, min(255, floor(ng + 0.5)) * 256)
			writeu32(lut, o + 2048, min(255, floor(nb + 0.5)))
		end
	end

	-- The table blit used last, kept while its color, alpha and blend mode stay the same.
	local BLIT_LUT = buffer.create(LUT_BYTES)
	local lutRgb, lutA, lutBlend = -1, -1, ""

	-- Write spans in rgb at alpha a with the current blend mode and clip.
	function Canvas:blit(
		rgb: number,
		a: number,
		blend: string,
		dx: number?,
		dy: number?,
		n: number?
	)
		local st = self.state
		local w, h, fb = self.w, self.h, self.fb
		local cx0 = max(0, st.clipX0)
		local cy0 = max(0, st.clipY0)
		local cx1 = min(w, st.clipX1)
		local cy1 = min(h, st.clipY1)
		dx, dy = dx or 0, dy or 0
		local count = n or nSpans
		if a <= 0 and blend ~= "replace" then
			return
		end
		local bx0, by0, bx1, by1 = math.huge, math.huge, -math.huge, -math.huge
		local solid = blend == "replace" or (blend == "normal" and a >= 1)
		local lut = BLIT_LUT
		if not solid and (rgb ~= lutRgb or a ~= lutA or blend ~= lutBlend) then
			fillLut(lut, 0, floor(rgb / 65536), floor(rgb / 256) % 256, rgb % 256, a, blend)
			lutRgb, lutA, lutBlend = rgb, a, blend
		end
		for i = 1, count do
			local y = SY[i] + dy
			if y >= cy0 and y < cy1 then
				local x0 = max(SX0[i] + dx, cx0)
				local x1 = min(SX1[i] + dx, cx1)
				if x1 > x0 then
					if x0 < bx0 then
						bx0 = x0
					end
					if x1 > bx1 then
						bx1 = x1
					end
					if y < by0 then
						by0 = y
					end
					if y + 1 > by1 then
						by1 = y + 1
					end
					local o0, o1 = (y * w + x0) * 4, (y * w + x1 - 1) * 4
					if solid then
						for o = o0, o1, 4 do
							writeu32(fb, o, rgb)
						end
					else
						-- runs of one color blend once
						local pd, pn = -1, 0
						for o = o0, o1, 4 do
							local d = readu32(fb, o)
							if d ~= pd then
								pd = d
								pn = readu32(lut, d // 65536 * 4)
									+ readu32(lut, 1024 + d // 256 % 256 * 4)
									+ readu32(lut, 2048 + d % 256 * 4)
							end
							writeu32(fb, o, pn)
						end
					end
				end
			end
		end
		if bx1 > bx0 then
			self:markDirty(bx0, by0, bx1, by1)
		end
	end

	local function spanBounds(count: number): (number, number, number, number)
		local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
		for i = 1, count do
			local y = SY[i]
			if y < y0 then
				y0 = y
			end
			if y + 1 > y1 then
				y1 = y + 1
			end
			if SX0[i] < x0 then
				x0 = SX0[i]
			end
			if SX1[i] > x1 then
				x1 = SX1[i]
			end
		end
		return x0, y0, x1, y1
	end

	-- Shadow, then the shape, for the spans in the span buffer.
	function Canvas:paint(rgb: number?, a: number)
		if rgb == nil or nSpans == 0 then
			nSpans = 0
			return
		end
		local st = self.state
		local alpha = a * st.alpha
		local count = nSpans
		if st.shadowA > 0 and (st.shadowX ~= 0 or st.shadowY ~= 0 or st.shadowBlur > 0) then
			local ox, oy = floor(st.shadowX + 0.5), floor(st.shadowY + 0.5)
			local sa = st.shadowA * alpha
			local blur = floor(math.clamp(st.shadowBlur, 0, 8))
			if blur <= 0 then
				self:blit(st.shadow, sa, "normal", ox, oy, count)
			else
				self:blurShadow(count, ox, oy, blur, sa)
			end
		end
		self:blit(rgb, alpha, st.blend, 0, 0, count)
		nSpans = 0
	end

	-- Soft shadows. The shadow is the shape's mask box-blurred three times each way with radius
	-- r, over the mask's bounds plus twice the blur, with its coverage rounded to quarters.
	-- Three box passes are one pass with the kernel K (the box convolved with itself three
	-- times, 6r + 1 wide), and the work is kept in whole numbers: each way's sums are the
	-- coverage times k^3 (k = 2r + 1), so each pixel's level comes out exact.
	--
	-- Rows: a row made of runs of the mask is, between runs' ends, either 0 or k^3, so it is
	-- filled with those and only the 6r pixels around each end are worked out (from the
	-- running total of K). Columns: three running sums each, over the rows the column's sums
	-- reach; a column like the one before it reuses its results.

	-- Scratch kept from call to call, sized for the largest mask: the mask (a byte a pixel),
	-- the row sums (a u32 a pixel), three lines of sums, k^3 and 1 repeated (for filling rows),
	-- each row's span count, first span and extent, the merged runs of one row, and the four
	-- shadow levels' blend tables.
	local MAX_MASK = 65536
	-- a mask is at least 3 pixels each way, so a row or column is at most this long
	local MAX_LINE = MAX_MASK // 3
	local MASK = buffer.create(MAX_MASK)
	local ROWS = buffer.create(MAX_MASK * 4)
	local COL1, COL2, COL3 =
		buffer.create(MAX_LINE * 4), buffer.create(MAX_LINE * 4), buffer.create(MAX_LINE * 4)
	local FULL = buffer.create(MAX_LINE * 4)
	local ONES = buffer.create(MAX_LINE * 4)
	for i = 0, MAX_LINE - 1 do
		writeu32(ONES, i * 4, 1)
	end
	local fullValue, fullLen = -1, 0
	local rowN, rowA, rowB, rowLo, rowHi = {}, {}, {}, {}, {}
	local runA, runB = {}, {}
	local SHADOW_LUT = buffer.create(4 * LUT_BYTES)
	local shadowRgb, shadowA = -1, -1

	-- For radius r: EDGE[u + 3r] (u = -3r .. 3r - 1) is how a row's sum at u pixels from the
	-- start of a run differs from the run's step (0 before it, k^3 from it on).
	local EDGE, edgeR = {}, -1
	local function edgeTable(r: number)
		if r == edgeR then
			return EDGE
		end
		local k = 2 * r + 1
		-- K: three boxes of width k, 6r + 1 wide
		local kern = { 1 }
		for _ = 1, 3 do
			local nk = table.create(#kern + k - 1, 0)
			for i, v in kern do
				for j = 0, k - 1 do
					nk[i + j] += v
				end
			end
			kern = nk
		end
		local full = k * k * k
		local t = {}
		local cum = 0
		for u = -3 * r, 3 * r - 1 do
			cum += kern[u + 3 * r + 1]
			t[u + 3 * r] = cum - (if u >= 0 then full else 0)
		end
		EDGE, edgeR = t, r
		return t
	end

	-- One box pass along a line of n values: dst[k] = the sum of src[k - r .. k + r] that lie on
	-- the line, where value k is a u32 at byte s0 + k * ss of src and at d0 + k * ds of dst.
	local function boxLine(
		src,
		s0: number,
		ss: number,
		dst,
		d0: number,
		ds: number,
		n: number,
		r: number
	)
		local acc = 0
		for k = 0, min(r, n - 1) do
			acc += readu32(src, s0 + k * ss)
		end
		-- value k + r + 1 comes in for k < n - 1 - r, value k - r goes out for k >= r
		local inEnd, outStart = n - 1 - r, r
		local p = math.clamp(min(inEnd, outStart), 0, n)
		local q = math.clamp(max(inEnd, outStart), 0, n)
		local inOff, outOff = (r + 1) * ss, -r * ss
		local so, d = s0, d0
		for _ = 0, p - 1 do
			writeu32(dst, d, acc)
			acc += readu32(src, so + inOff)
			so += ss
			d += ds
		end
		if outStart < inEnd then
			for _ = p, q - 1 do
				writeu32(dst, d, acc)
				acc += readu32(src, so + inOff) - readu32(src, so + outOff)
				so += ss
				d += ds
			end
		else
			for _ = p, q - 1 do
				writeu32(dst, d, acc)
				so += ss
				d += ds
			end
		end
		for _ = q, n - 1 do
			writeu32(dst, d, acc)
			acc -= readu32(src, so + outOff)
			so += ss
			d += ds
		end
	end

	-- Row sums for the runs [runA[i], runB[i]) (i = 1 .. n, apart and in order) at row offset
	-- base (bytes) of ROWS, which holds zeros there. Each run's edges are added in one step, so
	-- no sum ever goes below zero.
	local function rowFromRuns(base: number, n: number, mw: number, r: number, edge)
		for i = 1, n do
			local a, b = runA[i], runB[i]
			buffer.copy(ROWS, base + a * 4, FULL, 0, (b - a) * 4)
		end
		local r3 = 3 * r
		for i = 1, n do
			local a, b = runA[i], runB[i]
			if b - a >= 2 * r3 then
				-- the start adds its edge, the end takes its own away
				local o = base + max(0, a - r3) * 4
				for x = max(0, a - r3), min(mw, a + r3) - 1 do
					writeu32(ROWS, o, readu32(ROWS, o) + edge[x - a + r3])
					o += 4
				end
				o = base + max(0, b - r3) * 4
				for x = max(0, b - r3), min(mw, b + r3) - 1 do
					writeu32(ROWS, o, readu32(ROWS, o) - edge[x - b + r3])
					o += 4
				end
			else
				-- a short run: its two edges overlap
				local o = base + max(0, a - r3) * 4
				for x = max(0, a - r3), min(mw, b + r3) - 1 do
					local ua, ub = x - a, x - b
					local e = (if ua < r3 then edge[ua + r3] else 0)
						- (if ub >= -r3 then edge[ub + r3] else 0)
					writeu32(ROWS, o, readu32(ROWS, o) + e)
					o += 4
				end
			end
		end
	end

	-- Whether mask rows a and b (byte offsets, n bytes each) are the same.
	local function sameRow(a: number, b: number, n: number): boolean
		local k = 0
		while k + 4 <= n do
			if readu32(MASK, a + k) ~= readu32(MASK, b + k) then
				return false
			end
			k += 4
		end
		while k < n do
			if readu8(MASK, a + k) ~= readu8(MASK, b + k) then
				return false
			end
			k += 1
		end
		return true
	end

	function Canvas:blurShadow(count: number, ox: number, oy: number, blur: number, sa: number)
		local x0, y0, x1, y1 = spanBounds(count)
		local pad = blur * 2
		x0, y0, x1, y1 = x0 - pad, y0 - pad, x1 + pad, y1 + pad
		local mw, mh = x1 - x0, y1 - y0
		local st = self.state
		if mw * mh > MAX_MASK then
			self:blit(st.shadow, sa, "normal", ox, oy, count)
			return
		end
		if sa <= 0 then
			-- every level would be drawn at alpha 0
			return
		end
		local r = max(1, floor(blur / 2 + 0.5))
		local r3 = 3 * r
		local k = 2 * r + 1
		local k3 = k * k * k
		local edge = edgeTable(r)
		if fullValue ~= k3 or fullLen < mw then
			for x = 0, mw - 1 do
				writeu32(FULL, x * 4, k3)
			end
			fullValue, fullLen = k3, mw
		end

		-- the mask, and each row's spans
		buffer.fill(MASK, 0, 0, mw * mh)
		for y = 0, mh - 1 do
			rowN[y] = 0
		end
		for i = 1, count do
			local y, a, b = SY[i] - y0, SX0[i] - x0, SX1[i] - x0
			buffer.fill(MASK, y * mw + a, 1, b - a)
			local n = rowN[y]
			if n == 0 then
				rowA[y], rowB[y], rowLo[y], rowHi[y] = a, b, a, b
			else
				if a < rowLo[y] then
					rowLo[y] = a
				end
				if b > rowHi[y] then
					rowHi[y] = b
				end
			end
			rowN[y] = n + 1
		end

		-- rows: zero, like the row above, one span, or the runs the mask row holds
		buffer.fill(ROWS, 0, 0, mw * mh * 4)
		local prev = -1
		for y = pad, mh - pad - 1 do
			local n = rowN[y]
			if n == 0 then
				prev = -1
			else
				local base = y * mw * 4
				if
					prev >= 0
					and n == 1
					and rowN[prev] == 1
					and rowA[prev] == rowA[y]
					and rowB[prev] == rowB[y]
				then
					buffer.copy(ROWS, base, ROWS, prev * mw * 4, mw * 4)
				elseif n == 1 then
					runA[1], runB[1] = rowA[y], rowB[y]
					rowFromRuns(base, 1, mw, r, edge)
				elseif prev >= 0 and rowN[prev] > 1 and sameRow(prev * mw, y * mw, mw) then
					buffer.copy(ROWS, base, ROWS, prev * mw * 4, mw * 4)
				else
					-- merge the spans into runs from the mask row
					local runs = 0
					local x, hi = rowLo[y], rowHi[y]
					local m = y * mw
					while x < hi do
						if readu8(MASK, m + x) ~= 0 then
							local s = x
							while x < hi and readu8(MASK, m + x) ~= 0 do
								x += 1
							end
							runs += 1
							runA[runs], runB[runs] = s, x
						else
							x += 1
						end
					end
					if runs * 2 * r < mw then
						rowFromRuns(base, runs, mw, r, edge)
					else
						-- many short runs: three running sums over the whole row are less work
						buffer.fill(COL1, 0, 0, mw * 4)
						for i = 1, runs do
							buffer.copy(COL1, runA[i] * 4, ONES, 0, (runB[i] - runA[i]) * 4)
						end
						boxLine(COL1, 0, 4, COL2, 0, 4, mw, r)
						boxLine(COL2, 0, 4, COL3, 0, 4, mw, r)
						boxLine(COL3, 0, 4, ROWS, base, 4, mw, r)
					end
				end
				prev = y
			end
		end

		local shadow = st.shadow
		local lut = SHADOW_LUT
		if shadow ~= shadowRgb or sa ~= shadowA then
			local sr, sg, sb = floor(shadow / 65536), floor(shadow / 256) % 256, shadow % 256
			for level = 1, 4 do
				fillLut(lut, (level - 1) * LUT_BYTES, sr, sg, sb, sa * level / 4, "normal")
			end
			shadowRgb, shadowA = shadow, sa
		end
		-- level l (1..4) covers sums from the coverage (l - 0.5) / 4 times k^6, never a whole
		-- number since k^6 is odd
		local D = k3 * k3
		local t1, t2, t3, t4 =
			floor(D / 8) + 1, floor(3 * D / 8) + 1, floor(5 * D / 8) + 1, floor(7 * D / 8) + 1
		local w, fb = self.w, self.fb
		local cx0 = max(0, st.clipX0)
		local cy0 = max(0, st.clipY0)
		local cx1 = min(w, st.clipX1)
		local cy1 = min(self.h, st.clipY1)
		-- mask pixel (x, y) lands on canvas pixel (x + sx, y + sy)
		local sx, sy = x0 + ox, y0 + oy
		local ys, ye = max(0, cy0 - sy), min(mh, cy1 - sy)
		if ys >= ye then
			return
		end
		local stride = mw * 4
		local wstride = w * 4
		local bx0, by0, bx1, by1 = math.huge, math.huge, -math.huge, -math.huge
		-- the levels drawn (a level is noted when a pixel's blend is worked out)
		local used = { false, false, false, false }
		local pd, pl, pn = -1, 0, 0
		-- the last column worked out: its x, and the rows its sums cover
		local px, plo, phi = -2, 0, 0
		-- columns: the row sums reach pad - 3r pixels from the mask's edge
		for x = max(max(0, pad - r3), cx0 - sx), min(min(mw, mw - pad + r3), cx1 - sx) - 1 do
			local col = x * 4
			-- the column's nonzero rows
			local ylo, yhi = pad, mh - pad - 1
			while ylo <= yhi and readu32(ROWS, ylo * stride + col) == 0 do
				ylo += 1
			end
			while yhi >= ylo and readu32(ROWS, yhi * stride + col) == 0 do
				yhi -= 1
			end
			if ylo > yhi then
				px = -2
			else
				local vlo, vhi = max(0, ylo - r3), min(mh, yhi + 1 + r3)
				local same = px == x - 1 and vlo == plo and vhi == phi
				if same then
					local o = vlo * stride + col
					for _ = vlo, vhi - 1 do
						if readu32(ROWS, o) ~= readu32(ROWS, o - 4) then
							same = false
							break
						end
						o += stride
					end
				end
				if not same then
					local n = vhi - vlo
					boxLine(ROWS, vlo * stride + col, stride, COL1, 0, 4, n, r)
					boxLine(COL1, 0, 4, COL2, 0, 4, n, r)
					boxLine(COL2, 0, 4, COL3, 0, 4, n, r)
				end
				px, plo, phi = x, vlo, vhi
				-- the rows drawn: from the first to the last with a level, within the clip
				local fy0, fy1 = max(vlo, ys), min(vhi, ye) - 1
				while fy0 <= fy1 and readu32(COL3, (fy0 - vlo) * 4) < t1 do
					fy0 += 1
				end
				while fy1 >= fy0 and readu32(COL3, (fy1 - vlo) * 4) < t1 do
					fy1 -= 1
				end
				if fy0 <= fy1 then
					local src = (fy0 - vlo) * 4
					local o = ((fy0 + sy) * w + x + sx) * 4
					for _ = fy0, fy1 do
						local v = readu32(COL3, src)
						if v >= t1 then
							local level = if v >= t3
								then (if v >= t4 then 4 else 3)
								elseif v >= t2 then 2
								else 1
							local d = readu32(fb, o)
							if d ~= pd or level ~= pl then
								pd, pl = d, level
								used[level] = true
								local base = (level - 1) * LUT_BYTES
								pn = readu32(lut, base + d // 65536 * 4)
									+ readu32(lut, base + 1024 + d // 256 % 256 * 4)
									+ readu32(lut, base + 2048 + d % 256 * 4)
							end
							writeu32(fb, o, pn)
						end
						src += 4
						o += wstride
					end
					if x + sx < bx0 then
						bx0 = x + sx
					end
					bx1 = x + sx + 1
					if fy0 + sy < by0 then
						by0 = fy0 + sy
					end
					if fy1 + sy + 1 > by1 then
						by1 = fy1 + sy + 1
					end
				end
			end
		end
		if bx1 > bx0 then
			-- as drawing each level on its own would: one dirty mark (and version) per level drawn
			self:markDirty(bx0, by0, bx1, by1)
			local levels = (if used[1] then 1 else 0)
				+ (if used[2] then 1 else 0)
				+ (if used[3] then 1 else 0)
				+ (if used[4] then 1 else 0)
			self.version += levels - 1
		end
	end

	------------------------------------------------------------------------------
	-- Transform helpers

	function Canvas:tx(x: number, y: number): (number, number)
		WIN_W, WIN_H = self.w, self.h
		local s = self.state
		return s.a * x + s.c * y + s.e, s.b * x + s.d * y + s.f
	end

	-- Whether the transform keeps axes aligned (translate and scale only).
	function Canvas:axisAligned(): boolean
		local s = self.state
		return s.b == 0 and s.c == 0
	end

	function Canvas:scaleFactor(): number
		local s = self.state
		return sqrt(abs(s.a * s.d - s.b * s.c))
	end

	------------------------------------------------------------------------------
	-- Span producers (device coordinates)

	-- Pixel centers with x + 0.5 in [x0, x1).
	local function cover(x0: number, x1: number): (number, number)
		return ceil(x0 - 0.5), ceil(x1 - 0.5)
	end

	local function rectSpans(x0: number, y0: number, x1: number, y1: number)
		if x1 < x0 then
			x0, x1 = x1, x0
		end
		if y1 < y0 then
			y0, y1 = y1, y0
		end
		local ys, ye = cover(y0, y1)
		local xs, xe = cover(x0, x1)
		for y = max(ys, 0), min(ye, WIN_H) - 1 do
			span(y, xs, xe)
		end
	end

	-- Row extent of an axis-aligned ellipse at row center yc, inclusive pixels.
	local function ellipseRow(
		cx: number,
		cy: number,
		rx: number,
		ry: number,
		yc: number
	): (number?, number?)
		if rx <= 0 or ry <= 0 then
			return nil, nil
		end
		local t = (yc - cy) / ry
		if t * t > 1 then
			return nil, nil
		end
		local half = rx * sqrt(1 - t * t)
		local xs, xe = ceil(cx - half - 0.5), floor(cx + half - 0.5)
		if xe < xs then
			return nil, nil
		end
		return xs, xe + 1
	end

	local function ellipseSpans(cx: number, cy: number, rx: number, ry: number)
		for y = max(0, ceil(cy - ry - 0.5)), min(WIN_H - 1, floor(cy + ry - 0.5)) do
			local xs, xe = ellipseRow(cx, cy, rx, ry, y + 0.5)
			if xs then
				span(y, xs, xe)
			end
		end
	end

	-- Inner ring: inside (rx, ry), outside (rx - w, ry - w).
	local function ellipseRingSpans(cx: number, cy: number, rx: number, ry: number, w: number)
		for y = max(0, ceil(cy - ry - 0.5)), min(WIN_H - 1, floor(cy + ry - 0.5)) do
			local yc = y + 0.5
			local os, oe = ellipseRow(cx, cy, rx, ry, yc)
			if os then
				local is, ie = ellipseRow(cx, cy, rx - w, ry - w, yc)
				if is then
					span(y, os, is)
					span(y, ie, oe)
				else
					span(y, os, oe)
				end
			end
		end
	end

	-- Canvas roundRect radius scaling: shrink all radii by one factor when
	-- adjacent radii don't fit on a side.
	local function fitRadii(w: number, h: number, tl: number, tr: number, br: number, bl: number)
		tl, tr, br, bl = max(0, tl), max(0, tr), max(0, br), max(0, bl)
		local f = 1
		if tl + tr > 0 then
			f = min(f, w / (tl + tr))
		end
		if bl + br > 0 then
			f = min(f, w / (bl + br))
		end
		if tl + bl > 0 then
			f = min(f, h / (tl + bl))
		end
		if tr + br > 0 then
			f = min(f, h / (tr + br))
		end
		return tl * f, tr * f, br * f, bl * f
	end

	-- Left and right boundary of a round rect at row center yc.
	local function roundRectRow(x0, y0, x1, y1, tl, tr, br, bl, yc): (number?, number?)
		if yc < y0 or yc >= y1 then
			return nil, nil
		end
		local lx, rx = x0, x1
		if tl > 0 and yc < y0 + tl then
			local dy = y0 + tl - yc
			lx = x0 + tl - sqrt(max(0, tl * tl - dy * dy))
		elseif bl > 0 and yc > y1 - bl then
			local dy = yc - (y1 - bl)
			lx = x0 + bl - sqrt(max(0, bl * bl - dy * dy))
		end
		if tr > 0 and yc < y0 + tr then
			local dy = y0 + tr - yc
			rx = x1 - tr + sqrt(max(0, tr * tr - dy * dy))
		elseif br > 0 and yc > y1 - br then
			local dy = yc - (y1 - br)
			rx = x1 - br + sqrt(max(0, br * br - dy * dy))
		end
		local xs, xe = cover(lx, rx)
		if xe <= xs then
			return nil, nil
		end
		return xs, xe
	end

	local function roundRectSpans(x0, y0, x1, y1, tl, tr, br, bl, inset: number?)
		local ys, ye = cover(y0, y1)
		for y = max(ys, 0), min(ye, WIN_H) - 1 do
			local yc = y + 0.5
			local os, oe = roundRectRow(x0, y0, x1, y1, tl, tr, br, bl, yc)
			if os then
				if inset then
					local w = inset
					local is, ie = roundRectRow(
						x0 + w,
						y0 + w,
						x1 - w,
						y1 - w,
						max(0, tl - w),
						max(0, tr - w),
						max(0, br - w),
						max(0, bl - w),
						yc
					)
					if is and x1 - x0 > 2 * w and y1 - y0 > 2 * w then
						span(y, os, max(os, is))
						span(y, min(oe, ie), oe)
					else
						span(y, os, oe)
					end
				else
					span(y, os, oe)
				end
			end
		end
	end

	-- Scanline fill of polygons (flat {x1, y1, x2, y2, ...} arrays, implicitly
	-- closed) sampling pixel centers. rule: "nonzero" or "evenodd".
	local EX0, EY0, EX1, EY1, EDIR, EEND = {}, {}, {}, {}, {}, {}
	-- per pixel column of a row with many crossings, the sum of their directions there
	local WINDS = {}

	-- Returns false and why when the shapes are past a limit; maxRows caps the edge rows.
	local function polySpans(
		polys,
		rule: string,
		rowMin: number,
		rowMax: number,
		maxRows: number?
	): (boolean, string?)
		local nE = 0
		local rows = 0
		local rowLimit = maxRows or math.huge
		local buckets = {}
		local yMinAll, yMaxAll = math.huge, -math.huge
		for _, pts in polys do
			local n = #pts // 2
			if n >= 2 then
				for i = 1, n do
					local j = if i == n then 1 else i + 1
					local x0, y0, x1, y1 = pts[2 * i - 1], pts[2 * i], pts[2 * j - 1], pts[2 * j]
					if y0 ~= y1 then
						local dir = 1
						if y1 < y0 then
							x0, y0, x1, y1 = x1, y1, x0, y0
							dir = -1
						end
						local rs, re = cover(y0, y1)
						rs, re = max(rs, rowMin), min(re, rowMax)
						if re > rs then
							nE += 1
							if nE > MAX_EDGES then
								return false, `more than {MAX_EDGES} edges`
							end
							rows += re - rs
							if rows > rowLimit then
								return false,
									`its edges cross more than {rowLimit} `
										.. "pixel rows in all (maxEdgeRows)"
							end
							EX0[nE], EY0[nE], EX1[nE], EY1[nE], EDIR[nE], EEND[nE] =
								x0, y0, x1, y1, dir, re
							local bkt = buckets[rs]
							if not bkt then
								bkt = {}
								buckets[rs] = bkt
							end
							table.insert(bkt, nE)
							if rs < yMinAll then
								yMinAll = rs
							end
							if re > yMaxAll then
								yMaxAll = re
							end
						end
					end
				end
			end
		end
		if nE == 0 then
			return true
		end
		local active = {}
		local xs, ds = {}, {}
		local evenodd = rule == "evenodd"
		local W = WIN_W
		for c = #WINDS + 1, W + 1 do
			WINDS[c] = 0
		end
		for y = yMinAll, yMaxAll - 1 do
			local bkt = buckets[y]
			if bkt then
				for _, e in bkt do
					table.insert(active, e)
				end
			end
			if #active > MAX_ROW_EDGES then
				-- more crossings on one row than any real shape has
				return false, `more than {MAX_ROW_EDGES} edges cross one row`
			end
			local yc = y + 0.5
			local k = 0
			local i = 1
			local many = #active > 32
			local lo, hi = W, -1
			while i <= #active do
				local e = active[i]
				if EEND[e] <= y then
					active[i] = active[#active]
					active[#active] = nil
				else
					local x = EX0[e] + (yc - EY0[e]) * (EX1[e] - EX0[e]) / (EY1[e] - EY0[e])
					if many then
						-- the first pixel whose center is right of the crossing; one right of
						-- the canvas (or NaN) changes no pixel on it
						local col = ceil(x - 0.5)
						if col < W then
							if col < 0 then
								col = 0
							end
							WINDS[col + 1] += if evenodd then 1 else EDIR[e]
							if col < lo then
								lo = col
							end
							if col > hi then
								hi = col
							end
						end
					else
						k += 1
						-- insertion sort by x
						local p = k
						while p > 1 and xs[p - 1] > x do
							xs[p], ds[p] = xs[p - 1], ds[p - 1]
							p -= 1
						end
						xs[p], ds[p] = x, EDIR[e]
					end
					i += 1
				end
			end
			if many then
				-- a pixel is inside when the crossings left of its center wind around it:
				-- walk the columns where the winding changes, no sort needed
				local wind, from = 0, 0
				for col = lo, hi do
					local d = WINDS[col + 1]
					if d ~= 0 then
						WINDS[col + 1] = 0
						local was = if evenodd then wind % 2 ~= 0 else wind ~= 0
						wind += d
						local now = if evenodd then wind % 2 ~= 0 else wind ~= 0
						if now and not was then
							from = col
						elseif was and not now then
							span(y, from, col)
						end
					end
				end
				if if evenodd then wind % 2 ~= 0 else wind ~= 0 then
					span(y, from, W)
				end
			else
				local wind = 0
				for c = 1, k - 1 do
					wind += ds[c]
					local inside = if evenodd then wind % 2 ~= 0 else wind ~= 0
					if inside then
						local s, e2 = cover(xs[c], xs[c + 1])
						span(y, s, e2)
					end
				end
			end
		end
		return true
	end

	-- Bresenham between pixel cells, both ends included. skipFirst leaves out
	-- the first pixel so polylines don't paint shared corners twice.
	-- Clip a segment to the box [lo, hi] (Liang-Barsky). Returns nil when it
	-- misses the box.
	local function clipSegment(x0, y0, x1, y1, lo, xhi, yhi)
		local t0, t1 = 0, 1
		local dx, dy = x1 - x0, y1 - y0
		local function edge(pp, qq)
			if pp == 0 then
				return qq >= 0
			end
			local r = qq / pp
			if pp < 0 then
				if r > t1 then
					return false
				end
				if r > t0 then
					t0 = r
				end
			else
				if r < t0 then
					return false
				end
				if r < t1 then
					t1 = r
				end
			end
			return true
		end
		if
			edge(-dx, x0 - lo)
			and edge(dx, xhi - x0)
			and edge(-dy, y0 - lo)
			and edge(dy, yhi - y0)
		then
			return x0 + t0 * dx, y0 + t0 * dy, x0 + t1 * dx, y0 + t1 * dy
		end
		return nil
	end

	local function lineSpans(x0: number, y0: number, x1: number, y1: number, skipFirst: boolean?)
		if not (x0 == x0 and y0 == y0 and x1 == x1 and y1 == y1) then
			return
		end
		local inside = x0 >= -1
			and x0 <= WIN_W + 1
			and y0 >= -1
			and y0 <= WIN_H + 1
			and x1 >= -1
			and x1 <= WIN_W + 1
			and y1 >= -1
			and y1 <= WIN_H + 1
		if not inside then
			local a, b, c, d = clipSegment(x0, y0, x1, y1, -1, WIN_W + 1, WIN_H + 1)
			if not a then
				return
			end
			-- a clipped start is not the shared joint with the previous segment
			if a ~= x0 or b ~= y0 then
				skipFirst = false
			end
			x0, y0, x1, y1 = a, b, c, d
			if not (x0 == x0 and y0 == y0 and x1 == x1 and y1 == y1) then
				return
			end
		end
		x0, y0, x1, y1 = floor(x0), floor(y0), floor(x1), floor(y1)
		local dx, dy = abs(x1 - x0), -abs(y1 - y0)
		local sx = if x0 < x1 then 1 else -1
		local sy = if y0 < y1 then 1 else -1
		local err = dx + dy
		local first = true
		local guard = 0
		while true do
			if not (first and skipFirst) then
				span(y0, x0, x0 + 1)
			end
			first = false
			if x0 == x1 and y0 == y1 then
				break
			end
			guard += 1
			-- a clipped line crosses the window at most once
			if guard > 2 * (WIN_W + WIN_H) + 8 then
				break
			end
			local e2 = 2 * err
			if e2 >= dy then
				err += dy
				x0 += sx
			end
			if e2 <= dx then
				err += dx
				y0 += sy
			end
		end
	end

	return {
		parseColor = parseColor,
		hex = hex,
		new = new,
		defaultState = defaultState,
		copyState = copyState,
		span = span,
		pixelSpan = pixelSpan,
		resetSpans = resetSpans,
		spanCount = spanCount,
		setSpanCount = setSpanCount,
		setWindow = setWindow,
		spansForTest = spansForTest,
		SY = SY,
		SX0 = SX0,
		SX1 = SX1,
		cover = cover,
		rectSpans = rectSpans,
		ellipseSpans = ellipseSpans,
		ellipseRingSpans = ellipseRingSpans,
		fitRadii = fitRadii,
		roundRectSpans = roundRectSpans,
		polySpans = polySpans,
		lineSpans = lineSpans,
		MAX_EDGES = MAX_EDGES,
		MAX_ROW_EDGES = MAX_ROW_EDGES,
	}
end

return M
