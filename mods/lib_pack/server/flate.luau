--!nonstrict
-- DEFLATE with its three framings: raw (RFC 1951), zlib (RFC 1950, Adler-32) and gzip
-- (RFC 1952, CRC-32 from lib_crypto). Strings in, strings out; bad data raises Slice.fail.

local Slice = require("./slice")
local Bytes = require("./bytes")
local Deflate = require("./deflate")
local Deps = require("./deps")
local Inflate = require("./inflate")

local fail, check = Slice.fail, Slice.check
local toTable, toString = Bytes.toTable, Bytes.toString

local Flate = {}

-- Adler-32 of t[1..n], continued from adler (default 1).
function Flate.adler32(t, n: number, adler: number?): number
	local a = adler or 1
	local s1, s2 = a % 65536, a // 65536
	local i = 1
	while i <= n do
		local stop = math.min(i + 5551, n)
		for k = i, stop do
			s1 += t[k]
			s2 += s1
		end
		s1 %= 65521
		s2 %= 65521
		i = stop + 1
		check()
	end
	return s2 * 65536 + s1
end

-- bytes per lib_crypto call, with a check between them: about 0.2 ms each
local CRC_PIECE = 16384

local function crc32(s: string): number
	local crypto = Deps.crypto
	if not crypto then
		fail("gzip needs lib_crypto, which isn't loaded")
	end
	if #s <= CRC_PIECE then
		return crypto.crc32(s)
	end
	local crc = nil
	for i = 1, #s, CRC_PIECE do
		crc = crypto.crc32(string.sub(s, i, i + CRC_PIECE - 1), crc)
		check()
	end
	return crc
end

local function u32be(v: number)
	return v // 16777216, (v // 65536) % 256, (v // 256) % 256, v % 256
end

local function u32le(v: number)
	return v % 256, (v // 256) % 256, (v // 65536) % 256, v // 16777216
end

function Flate.compress(format: string, s: string, level: number): string
	local n = #s
	local t = toTable(s)
	check()
	local out, o = Deflate.run(t, n, level)
	local body = toString(out, o)
	if format == "raw" then
		return body
	elseif format == "zlib" then
		-- CMF 0x78: deflate with a 32 KiB window; FLEVEL from the level; FCHECK makes it /31
		local flevel = if level <= 1 then 0 elseif level <= 5 then 1 elseif level == 6 then 2 else 3
		local flg = flevel * 64
		flg += 31 - (0x78 * 256 + flg) % 31
		return string.char(0x78, flg) .. body .. string.char(u32be(Flate.adler32(t, n)))
	else
		local xfl = if level == 9 then 2 elseif level == 1 then 4 else 0
		-- no name, no time stamp; OS 255 is "unknown"
		local header = string.char(0x1f, 0x8b, 8, 0, 0, 0, 0, 0, xfl, 255)
		return header .. body .. string.char(u32le(crc32(s))) .. string.char(u32le(n % 4294967296))
	end
end

-- Inflates the raw stream at t[pos]; returns the output string, the next position, the
-- output length and the output table.
local function inflateAt(t, n: number, pos: number, cap: number)
	local out, o, nextPos = Inflate.run(t, n, pos, cap)
	return toString(out, o), nextPos, o, out
end

local function rawDecompress(t, n: number, cap: number): string
	local s, pos = inflateAt(t, n, 1, cap)
	if pos <= n then
		fail(string.format("%d bytes after the end of the deflate stream", n - pos + 1))
	end
	return s
end

-- pad: how many zero bytes may follow the stream (Z85 text pads to 4 bytes)
local function zlibDecompress(t, n: number, cap: number, pad: number?): string
	if n < 2 then
		fail("unexpected end of data")
	end
	local cmf, flg = t[1], t[2]
	if (cmf * 256 + flg) % 31 ~= 0 then
		fail("incorrect header check")
	end
	if cmf % 16 ~= 8 then
		fail("unknown compression method")
	end
	if cmf // 16 > 7 then
		fail("invalid window size")
	end
	if (flg // 32) % 2 == 1 then
		fail("needs a preset dictionary, which isn't supported")
	end
	local s, pos, o, out = inflateAt(t, n, 3, cap)
	if pos + 3 > n then
		fail("unexpected end of data")
	end
	local want = ((t[pos] * 256 + t[pos + 1]) * 256 + t[pos + 2]) * 256 + t[pos + 3]
	if Flate.adler32(out, o) ~= want then
		fail("incorrect data check")
	end
	pos += 4
	local extra = n - pos + 1
	if extra > 0 then
		local zeros = true
		for k = pos, n do
			if t[k] ~= 0 then
				zeros = false
				break
			end
		end
		if not (zeros and extra <= (pad or 0)) then
			fail(string.format("%d bytes after the end of the zlib stream", extra))
		end
	end
	return s
end

local function gzipDecompress(t, n: number, cap: number): string
	local parts = {}
	local total = 0
	local pos = 1
	repeat
		if pos + 9 > n then
			fail("unexpected end of data")
		end
		if t[pos] ~= 0x1f or t[pos + 1] ~= 0x8b then
			fail("not gzip data (wrong magic bytes)")
		end
		if t[pos + 2] ~= 8 then
			fail("unknown compression method")
		end
		local flg = t[pos + 3]
		if flg >= 32 then
			fail("unknown header flags set")
		end
		local start = pos
		pos += 10
		if (flg // 4) % 2 == 1 then
			if pos + 1 > n then
				fail("unexpected end of data")
			end
			pos += 2 + t[pos] + t[pos + 1] * 256
		end
		for _, bit in { 8, 16 } do
			if (flg // bit) % 2 == 1 then
				while pos <= n and t[pos] ~= 0 do
					pos += 1
				end
				pos += 1
			end
		end
		if (flg // 2) % 2 == 1 then
			if pos + 1 > n then
				fail("unexpected end of data")
			end
			local crc = crc32(toString(t, pos - 1, start)) % 65536
			if crc ~= t[pos] + t[pos + 1] * 256 then
				fail("header crc mismatch")
			end
			pos += 2
		end
		if pos > n then
			fail("unexpected end of data")
		end
		check()
		local s, nextPos, o = inflateAt(t, n, pos, cap - total)
		pos = nextPos
		if pos + 7 > n then
			fail("unexpected end of data")
		end
		local want = t[pos] + t[pos + 1] * 256 + t[pos + 2] * 65536 + t[pos + 3] * 16777216
		if crc32(s) ~= want then
			fail("incorrect data check")
		end
		local size = t[pos + 4] + t[pos + 5] * 256 + t[pos + 6] * 65536 + t[pos + 7] * 16777216
		if size ~= o % 4294967296 then
			fail("incorrect length check")
		end
		pos += 8
		total += o
		parts[#parts + 1] = s
		-- zero bytes after a member are padding, as gzip tools allow
		while pos <= n and t[pos] == 0 do
			pos += 1
		end
	until pos > n
	return table.concat(parts)
end

-- format: "raw", "zlib", "gzip" or "auto" (gzip or zlib by the first bytes)
function Flate.decompress(format: string, s: string, cap: number, pad: number?): string
	local n = #s
	local t = toTable(s)
	check()
	if format == "auto" then
		format = if n >= 2 and t[1] == 0x1f and t[2] == 0x8b then "gzip" else "zlib"
	end
	if format == "raw" then
		return rawDecompress(t, n, cap)
	elseif format == "zlib" then
		return zlibDecompress(t, n, cap, pad)
	end
	return gzipDecompress(t, n, cap)
end

return Flate
