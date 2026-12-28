--!nonstrict
-- Checks of lib_canvas's drawing code, text mode encoder, command lines and color helpers on
-- canvases in memory: no display is placed. Helpers.test("lib_canvas") runs them.

local Raster = require("../raster")
local Ops = require("../ops")
local TextEnc = require("../textenc")
local Api = require("../api")

local W, H = 64, 48
local WHITE, RED, BLACK = 0xffffff, 0xff0000, 0x000000

local function fresh(w: number?, h: number?)
	local c = Raster.new(w or W, h or H, BLACK)
	c:set("fillStyle", "#ffffff")
	c:set("strokeStyle", "#ffffff")
	return c
end

local function count(c, rgb: number): number
	local n = 0
	for y = 0, c.h - 1 do
		for x = 0, c.w - 1 do
			if c:getPixel(x, y) == rgb then
				n += 1
			end
		end
	end
	return n
end

-- how many pixels of a and b differ
local function differ(a, b): number
	local n = 0
	for y = 0, a.h - 1 do
		for x = 0, a.w - 1 do
			if a:getPixel(x, y) ~= b:getPixel(x, y) then
				n += 1
			end
		end
	end
	return n
end

local function bbox(c, rgb: number): string
	local x0, y0, x1, y1 = math.huge, math.huge, -1, -1
	for y = 0, c.h - 1 do
		for x = 0, c.w - 1 do
			if c:getPixel(x, y) == rgb then
				x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y)
			end
		end
	end
	return string.format("%d,%d..%d,%d", x0, y0, x1, y1)
end

-- shapes drawn with their own path, which must leave the user's path alone
local SHAPES = {
	{
		"line",
		function(c)
			c:line(20, 40, 60, 44)
		end,
	},
	{
		"thick line",
		function(c)
			c:set("lineWidth", 3)
			c:line(20, 30, 60, 36)
		end,
	},
	{
		"fillTriangle",
		function(c)
			c:fillTriangle(40, 2, 60, 2, 50, 14)
		end,
	},
	{
		"fillTriangle radius",
		function(c)
			c:fillTriangle(40, 18, 62, 18, 50, 30, 3)
		end,
	},
	{
		"rotated strokeRect",
		function(c)
			c:translate(44, 30)
			c:rotate(0.4)
			c:set("lineWidth", 2)
			c:strokeRect(-8, -6, 16, 12)
		end,
	},
	{
		"rotated fillCircle",
		function(c)
			c:translate(44, 30)
			c:rotate(0.4)
			c:fillCircle(0, 0, 9)
		end,
	},
	{
		"rotated strokeCircle",
		function(c)
			c:translate(44, 30)
			c:rotate(0.4)
			c:set("lineWidth", 2)
			c:strokeCircle(0, 0, 9)
		end,
	},
	{
		"rotated fillEllipse",
		function(c)
			c:translate(44, 30)
			c:rotate(0.4)
			c:fillEllipse(0, 0, 12, 6)
		end,
	},
	{
		"rotated strokeEllipse",
		function(c)
			c:translate(44, 30)
			c:rotate(0.4)
			c:strokeEllipse(0, 0, 12, 6)
		end,
	},
	{
		"rotated fillRoundRect",
		function(c)
			c:translate(44, 30)
			c:rotate(0.4)
			c:fillRoundRect(-10, -6, 20, 12, 4)
		end,
	},
	{
		"rotated strokeRoundRect",
		function(c)
			c:translate(44, 30)
			c:rotate(0.4)
			c:set("lineWidth", 2)
			c:strokeRoundRect(-10, -6, 20, 12, 4)
		end,
	},
}

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("pixels", function()
		it("fillRect covers its pixels", function()
			local c = fresh()
			c:fillRect(2, 3, 10, 5)
			expect(count(c, WHITE)).toBe(50)
			expect(bbox(c, WHITE)).toBe("2,3..11,7")
			c:clearRect(4, 4, 2, 2)
			expect(count(c, WHITE)).toBe(46)
		end)
		it("clipRect limits drawing", function()
			local c = fresh()
			c:clipRect(10, 10, 4, 3)
			c:fillRect(0, 0, W, H)
			expect(count(c, WHITE)).toBe(12)
			expect(bbox(c, WHITE)).toBe("10,10..13,12")
		end)
		it("fill colors and getPixel outside the canvas", function()
			local c = fresh(4, 4)
			c:set("fillStyle", "#f80")
			c:fillRect(0, 0, 1, 1)
			expect(c:getPixel(0, 0)).toBe(0xff8800)
			expect(c:getPixel(1, 0)).toBe(BLACK)
			expect(c:getPixel(4, 0)).toBeNil()
			expect(c:getPixel(-1, 0)).toBeNil()
			expect(c:getPixel(0 / 0, 0)).toBeNil()
			expect(c:getPixel(0, 0 / 0)).toBeNil()
		end)
		it("a color with a NaN channel is no color", function()
			expect(Raster.parseColor({ r = 0 / 0, g = 0, b = 0 })).toBeNil()
			expect(Raster.parseColor({ r = 1, g = 2, b = 3, a = 0 / 0 })).toBeNil()
			expect(Raster.parseColor({ r = 1, g = 2, b = 3 })).toBe(0x010203)
		end)
	end)

	describe("shapes keep the path", function()
		for _, s in SHAPES do
			local name, draw = s[1], s[2]
			it(name, function()
				local b = fresh()
				b:save()
				draw(b)
				b:restore()
				local a = fresh()
				a:beginPath()
				a:rect(2, 2, 12, 12)
				a:save()
				draw(a)
				a:restore()
				a:set("fillStyle", "#ff0000")
				a:fill()
				local bad, red = 0, 0
				for y = 0, H - 1 do
					for x = 0, W - 1 do
						local inRect = x >= 2 and x < 14 and y >= 2 and y < 14
						local want = if inRect then RED else b:getPixel(x, y)
						local got = a:getPixel(x, y)
						if got == RED and inRect then
							red += 1
						end
						if got ~= want then
							bad += 1
						end
					end
				end
				expect(red).toBe(144)
				expect(bad).toBe(0)
			end)
		end
		it("the current point carries on after line", function()
			local a, r = fresh(), fresh()
			for _, c in { a, r } do
				c:set("strokeStyle", "#ff0000")
				c:beginPath()
				c:moveTo(4, 20)
				c:lineTo(14, 20)
			end
			a:save()
			a:set("strokeStyle", "#ffffff")
			a:line(30, 30, 50, 30)
			a:restore()
			r:save()
			r:set("strokeStyle", "#ffffff")
			r:line(30, 30, 50, 30)
			r:restore()
			-- r rebuilds the path after the line, which is what a kept path amounts to
			r:beginPath()
			r:moveTo(4, 20)
			r:lineTo(14, 20)
			a:lineTo(14, 30)
			a:stroke()
			r:lineTo(14, 30)
			r:stroke()
			expect(differ(a, r)).toBe(0)
			expect(count(a, RED)).toBeTruthy()
		end)
	end)

	describe("text and the transform", function()
		local TEXT = "AB12"
		it("translation only matches the rounded origin", function()
			local t = fresh()
			t:setTransform(1, 0, 0, 1, 3.4, 5.6)
			t:fillText(TEXT, 2, 3)
			local plain = fresh()
			plain:fillText(TEXT, 5, 9)
			expect(differ(t, plain)).toBe(0)
			expect(count(t, WHITE) > 0).toBe(true)
		end)
		it("scale(2) draws like the 2x font", function()
			local s = fresh()
			s:scale(2, 2)
			s:fillText(TEXT, 3, 4)
			local r = fresh()
			r:set("font", "2x Normal")
			r:fillText(TEXT, 6, 8)
			local base = fresh()
			base:fillText(TEXT, 3, 4)
			expect(differ(s, r)).toBe(0)
			expect(count(s, WHITE)).toBe(4 * count(base, WHITE))
		end)
		it("scale(3, 1) triples the width only", function()
			local s3 = fresh()
			s3:scale(3, 1)
			s3:fillText("AB", 1, 1)
			local b3 = fresh()
			b3:fillText("AB", 1, 1)
			expect(count(s3, WHITE)).toBe(3 * count(b3, WHITE))
		end)
		it("rotate(90 degrees) turns the glyphs", function()
			local u = fresh()
			u:fillText(TEXT, 0, 0)
			local q = fresh()
			q:translate(40, 4)
			q:rotate(math.pi / 2)
			q:fillText(TEXT, 0, 0)
			local missing = 0
			for y = 0, H - 1 do
				for x = 0, W - 1 do
					if u:getPixel(x, y) == WHITE then
						local dx, dy = 39 - y, 4 + x
						if dx < 0 or dy >= H or q:getPixel(dx, dy) ~= WHITE then
							missing += 1
						end
					end
				end
			end
			expect(missing).toBe(0)
			expect(count(q, WHITE)).toBe(count(u, WHITE))
		end)
		it("scale(-1, 1) mirrors the glyphs", function()
			local u = fresh()
			u:fillText(TEXT, 0, 0)
			local f = fresh()
			f:translate(40, 0)
			f:scale(-1, 1)
			f:fillText(TEXT, 0, 2)
			local missing = 0
			for y = 0, H - 1 do
				for x = 0, W - 1 do
					if
						u:getPixel(x, y) == WHITE
						and (y + 2 >= H or f:getPixel(39 - x, y + 2) ~= WHITE)
					then
						missing += 1
					end
				end
			end
			expect(missing).toBe(0)
			expect(count(f, WHITE)).toBe(count(u, WHITE))
		end)
		it("long rotated text draws without errors", function()
			local long = Raster.new(256, 256, BLACK)
			long:set("fillStyle", "#ffffff")
			long:translate(128, 128)
			long:rotate(0.3)
			long:scale(2, 2)
			long:fillText(string.rep("Brick ", 170), -60, 0)
			expect(long.errors).toBe(0)
			expect(count(long, WHITE) > 0).toBe(true)
		end)
		it("fillText returns the width it drew", function()
			local c = Raster.new(64, 48, 0)
			local w = c:fillText("HELLO", 0, 0)
			expect(w).toBe(c:measureText("HELLO").width)
			expect(w > 0).toBe(true)
		end)
	end)

	describe("limits", function()
		it("a curve after a closed shape begins at its start", function()
			local function curve(c)
				c:quadraticCurveTo(2, 40, 40, 40)
				c:stroke()
			end
			local a, b = fresh(), fresh()
			a:beginPath()
			a:moveTo(2, 2)
			a:lineTo(30, 2)
			a:lineTo(30, 12)
			a:closePath()
			curve(a)
			b:beginPath()
			b:moveTo(2, 2)
			b:lineTo(30, 2)
			b:lineTo(30, 12)
			b:closePath()
			b:moveTo(2, 2)
			curve(b)
			expect(differ(a, b)).toBe(0)
		end)
		it("a thin outline counts the pixels it covers", function()
			local c = fresh(64, 256)
			c:beginPath()
			for i = 0, 299 do
				c:lineTo(i % 64, if i % 2 == 0 then 0 else 255)
			end
			c:stroke()
			expect(tostring(c.lastError)).toContain("too complex")
			expect(count(c, WHITE)).toBe(0)
			c = fresh(256, 256)
			c:beginPath()
			for i = 0, 999 do
				c:lineTo(if i % 2 == 0 then 0 else 255, i % 256)
			end
			c:stroke()
			expect(tostring(c.lastError)).toContain("too complex")
			expect(count(c, WHITE)).toBe(0)
			-- a chart that is mostly beside the canvas draws
			c = fresh(256, 256)
			c:beginPath()
			for i = 0, 1999 do
				c:lineTo(i - 1744, if i % 2 == 0 then 0 else 200)
			end
			c:stroke()
			expect(c.errors).toBe(0)
			-- lines above the canvas count for one each
			c = fresh(64, 256)
			c:beginPath()
			for i = 0, 1999 do
				c:lineTo(i % 64, if i % 2 == 0 then -1000 else -20)
			end
			c:lineTo(10, 10)
			c:stroke()
			expect(c.errors).toBe(0)
		end)
		it("a path holds at most 16,384 points", function()
			local c = Raster.new(64, 48, 0)
			c:beginPath()
			for sp = 1, 64 do
				c:moveTo(sp % 64, 0)
				for i = 1, 1000 do
					c:lineTo(i % 64, (i * 7) % 48)
				end
			end
			local stored = 0
			for _, s in c.path do
				stored += #s.pts // 2
			end
			expect(stored).toBe(16384)
			expect(c.errors).toBe(1)
			expect(tostring(c.lastError)).toContain("a path holds at most 16384 points")
			c:beginPath()
			c:moveTo(1, 1)
			c:lineTo(5, 5)
			stored = 0
			for _, s in c.path do
				stored += #s.pts // 2
			end
			expect(stored).toBe(2)
		end)
		it("raster's table holds no table a reload rebuilds", function()
			-- the game freezes a module's tables for a mod that requires it
			for k, v in Raster do
				if type(v) == "table" then
					expect(k).toBe("NAMED")
				end
			end
			expect(require("../display").states).toBeNil()
		end)
		it("every counted error has a message", function()
			local c = Raster.new(8, 8, 0)
			for _ = 1, 65 do
				c:save()
			end
			expect(c.errors).toBe(1)
			expect(tostring(c.lastError)).toContain("save: at most 64 states")
			c:putIndexed(0, 0, 2, 2, "AAAAAA")
			expect(tostring(c.lastError)).toContain("putIndexed: no palette is set")
			c:setPalette("AAAA")
			c:putIndexed(0, 0, 0 / 0, 2, "AAAAAA")
			expect(tostring(c.lastError)).toContain("putIndexed: w and h must be at least 1")
			c:setPalette("!")
			expect(tostring(c.lastError)).toContain("setPalette: not base64url text")
			c:fillText("a\200b", 0, 0)
			expect(tostring(c.lastError)).toContain("fillText: the text isn't valid UTF-8")
			expect(c.errors).toBe(5)
		end)
		it("measureText of text that isn't UTF-8 counts an error", function()
			local c = Raster.new(8, 8, 0)
			local m = c:measureText("a\200b")
			expect(m.width).toBe(0)
			expect(m.height).toBe(7)
			expect(c.errors).toBe(1)
			expect(tostring(c.lastError)).toContain("measureText: the text isn't valid UTF-8")
		end)
		it("command lines take at most 16 arguments", function()
			local c = fresh()
			local l16 = "fillRect 1 1 4 4" .. string.rep(" 0", 12)
			expect(Ops.runLine(c, l16)).toBe(true)
			local ok, err = Ops.runLine(c, l16 .. " 0")
			expect(ok).toBe(false)
			expect(err).toBe("fillRect: too many arguments")
			expect(Ops.runLine(c, "set fillStyle #ff0000")).toBe(true)
		end)
	end)

	describe("command lines", function()
		it("runs methods and set", function()
			local c = fresh()
			expect(Ops.runLine(c, "set fillStyle #ff0000")).toBe(true)
			expect(Ops.runLine(c, "fillRect 0 0 3 2")).toBe(true)
			expect(count(c, RED)).toBe(6)
			expect(Ops.runLine(c, "present")).toBe("present")
		end)
		it("refuses what doesn't parse", function()
			local c = fresh()
			expect({ Ops.runLine(c, "explode 1 2") }).toEqual({ false, "unknown method explode" })
			expect({ Ops.runLine(c, "set shade #ffffff") }).toEqual({
				false,
				"set: unknown property shade",
			})
			expect({ Ops.runLine(c, "fillRect 1 x 2 2") }).toEqual({
				false,
				"fillRect: bad argument 2",
			})
		end)
		it("text escapes round-trip", function()
			for _, s in { "Hello there", "100% {a=b}, [c]", "tab\tnew\nline", "café" } do
				local e = Ops.escape(s)
				expect(string.find(e, "[ ,=%[%]{}\t\n]")).toBeNil()
				expect(Ops.unescape(e)).toBe(s)
			end
			expect(Ops.parseArg("'Hello%20there")).toBe("Hello there")
			expect(Ops.parseArg("-3.5")).toBe(-3.5)
			expect(Ops.parseArg("true")).toBe(true)
		end)
	end)

	describe("text mode encoder", function()
		it("tags use #rgb when they can", function()
			expect(TextEnc.tag(0xff8800)).toBe('<color="F80">')
			expect(TextEnc.tag(0x123456)).toBe('<color="123456">')
			expect(TextEnc.quantize(0x123456)).toBe(0x113355)
		end)
		it("one block per pixel, a tag where the color changes", function()
			local fb = buffer.create(3 * 2 * 4)
			for i, rgb in { 0xff0000, 0xff0000, 0x00ff00, 0x00ff00, 0x00ff00, 0x000000 } do
				buffer.writeu32(fb, (i - 1) * 4, rgb)
			end
			local B = TextEnc.BLOCK
			expect(TextEnc.encodeTile(fb, 3, 0, 0, 3, 2)).toBe(
				'<color="F00">'
					.. B
					.. B
					.. '<color="0F0">'
					.. B
					.. "\n"
					.. B
					.. B
					.. '<color="000">'
					.. B
			)
			expect(TextEnc.encodeTile(fb, 3, 1, 1, 2, 1, nil, 0x000000)).toBe(
				'<color="0F0">' .. B .. " "
			)
		end)
		it("decodes back to the pixels", function()
			local r = T.seeded(20261216, 1)
			for _ = 1, 20 do
				local w, h = r.int(1, 24), r.int(1, 24)
				local fb = buffer.create(w * h * 4)
				local palette = {
					0x000000,
					0xffffff,
					0x112233,
					0xff8800,
					r.int(0, 0xffffff),
					r.int(0, 0xffffff),
				}
				for i = 0, w * h - 1 do
					buffer.writeu32(fb, i * 4, palette[r.int(1, #palette)])
				end
				local tw, th = r.int(1, w), r.int(1, h)
				local x0, y0 = r.int(0, w - tw), r.int(0, h - th)
				local short = r.chance(0.5)
				local got =
					TextEnc.decodeTile(TextEnc.encodeTile(fb, w, x0, y0, tw, th, short), tw, th)
				local bad = 0
				for y = 0, th - 1 do
					for x = 0, tw - 1 do
						local c = buffer.readu32(fb, ((y0 + y) * w + x0 + x) * 4)
						if short then
							c = TextEnc.quantize(c)
						end
						if got[y * tw + x + 1] ~= c then
							bad += 1
						end
					end
				end
				expect(bad).toBe(0)
			end
		end)
	end)

	describe("color helpers", function()
		it("rgb", function()
			expect(Api.rgb(255, 128, 0)).toBe("#ff8000ff")
			expect(Api.rgb(0, 0, 0, 0.5)).toBe("#00000080")
			expect(Api.rgb(300, -5, 12.4)).toBe("#ff000cff")
			expect(Api.rgb(0 / 0, 0, 0)).toBe("#000000ff")
		end)
		it("hsv", function()
			expect(Api.hsv(0, 1, 1)).toBe("#ff0000ff")
			expect(Api.hsv(0.5, 1, 1)).toBe("#00ffffff")
			expect(Api.hsv(1.5, 1, 1)).toBe("#00ffffff")
			expect(Api.hsv(0, 0, 0.5, 0)).toBe("#80808000")
			expect(#Api.hsv(math.huge, 1, 1)).toBe(9)
		end)
		it("mix", function()
			expect(Api.mix("#f00", "#00f", 0.25)).toBe("#bf0040ff")
			expect(Api.mix("#ff000000", "#ff0000ff", 0.5)).toBe("#ff000080")
			expect(Api.mix("#f00", "#00f", 2)).toBe("#0000ffff")
			expect(function()
				Api.mix("red", "#000", 0)
			end).toThrow("lib_canvas: not a #rgb, #rgba, #rrggbb or #rrggbbaa color: red")
		end)
	end)
end
