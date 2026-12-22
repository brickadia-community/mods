--!nonstrict
-- Text mode tile encoding: one "█" per pixel, with a <color="..."> tag where
-- the color changes. A tag stays in effect across rows.

local readu32, writeu8, writestring = buffer.readu32, buffer.writeu8, buffer.writestring

local TextEnc = {}

local BLOCK = "\u{2588}"
TextEnc.BLOCK = BLOCK

local function short(rgb: number): string?
	local r, g, b = rgb // 65536, (rgb // 256) % 256, rgb % 256
	if r % 17 == 0 and g % 17 == 0 and b % 17 == 0 then
		return string.format("%X%X%X", r // 17, g // 17, b // 17)
	end
	return nil
end

-- Round each channel to the nearest #rgb step.
function TextEnc.quantize(rgb: number): number
	local r, g, b = rgb // 65536, (rgb // 256) % 256, rgb % 256
	r, g, b =
		math.floor(r / 17 + 0.5) * 17, math.floor(g / 17 + 0.5) * 17, math.floor(b / 17 + 0.5) * 17
	return r * 65536 + g * 256 + b
end

function TextEnc.tag(rgb: number): string
	return '<color="' .. (short(rgb) or string.format("%06X", rgb)) .. '">'
end

-- tags made already, by color, emptied when it gets big
local tags, tagCount = {}, 0
local MAX_TAGS = 4096

local function tagOf(rgb: number): string
	local t = tags[rgb]
	if not t then
		if tagCount >= MAX_TAGS then
			table.clear(tags)
			tagCount = 0
		end
		t = TextEnc.tag(rgb)
		tags[rgb] = t
		tagCount += 1
	end
	return t
end

-- written into one buffer, kept between calls: a pixel takes at most a tag (18 bytes
-- for any u32) and a 3-byte block, and each row but the first a newline
local out = buffer.create(0)
local PIXEL_BYTES = 21

-- skip: a color drawn as a space (transparent), or nil.
function TextEnc.encodeTile(
	fb: buffer,
	fbw: number,
	x0: number,
	y0: number,
	tw: number,
	th: number,
	shortHex: boolean?,
	skip: number?
): string
	local size = tw * th * PIXEL_BYTES + th
	if buffer.len(out) < size then
		out = buffer.create(size)
	end
	local o = out
	local n = 0
	local last = -1
	for y = y0, y0 + th - 1 do
		if y > y0 then
			writeu8(o, n, 10)
			n += 1
		end
		local base = y * fbw
		for x = x0, x0 + tw - 1 do
			local c = readu32(fb, (base + x) * 4)
			if c == skip then
				writeu8(o, n, 32)
				n += 1
			else
				if shortHex then
					c = TextEnc.quantize(c)
				end
				if c ~= last then
					local tag = tagOf(c)
					writestring(o, n, tag)
					n += #tag
					last = c
				end
				-- BLOCK, U+2588
				writeu8(o, n, 0xE2)
				writeu8(o, n + 1, 0x96)
				writeu8(o, n + 2, 0x88)
				n += 3
			end
		end
	end
	return buffer.readstring(o, 0, n)
end

-- Inverse of encodeTile for tests: fills a tw x th table of colors (nil = space).
function TextEnc.decodeTile(text: string, tw: number, th: number)
	local out = {}
	local cur = 0xffffff
	local x, y = 0, 0
	local i = 1
	local n = #text
	while i <= n do
		local c = string.sub(text, i, i)
		if c == "<" then
			local close = string.find(text, ">", i, true)
			local hex = string.match(string.sub(text, i, close), '^<color="(%x+)">$')
			if #hex == 3 then
				local r, g, b =
					tonumber(string.sub(hex, 1, 1), 16),
					tonumber(string.sub(hex, 2, 2), 16),
					tonumber(string.sub(hex, 3, 3), 16)
				cur = r * 17 * 65536 + g * 17 * 256 + b * 17
			else
				cur = tonumber(hex, 16)
			end
			i = close + 1
		elseif c == "\n" then
			x, y = 0, y + 1
			i += 1
		elseif c == " " then
			x += 1
			i += 1
		else
			out[y * tw + x + 1] = cur
			x += 1
			i += #BLOCK
		end
	end
	return out
end

return TextEnc
