--!nonstrict
-- DEFLATE decoder (RFC 1951). It reads a byte table and writes a byte table; tables are
-- several times faster than buffers in the game's Luau. It accepts what zlib accepts:
-- incomplete codes only for a single one-bit code, no distance past the start of the output.
-- The output stops at a cap, so a small input can't expand without bound.
--
-- The decoder is ported from zlib's inflate.c and inftrees.c: the header and code-length
-- checks, the test for over-subscribed and incomplete codes (by code type), the root table
-- of 9 bits with subtables for longer codes, and the error messages. It is an altered
-- version, rewritten in Luau, and is not the original zlib. zlib (https://zlib.net) is
-- under this license:
--
--   Copyright (C) 1995-2026 Jean-loup Gailly and Mark Adler
--
--   This software is provided 'as-is', without any express or implied
--   warranty.  In no event will the authors be held liable for any damages
--   arising from the use of this software.
--
--   Permission is granted to anyone to use this software for any purpose,
--   including commercial applications, and to alter it and redistribute it
--   freely, subject to the following restrictions:
--
--   1. The origin of this software must not be misrepresented; you must not
--      claim that you wrote the original software. If you use this software
--      in a product, an acknowledgment in the product documentation would be
--      appreciated but is not required.
--   2. Altered source versions must be plainly marked as such, and must not be
--      misrepresented as being the original software.
--   3. This notice may not be removed or altered from any source distribution.
--
--   Jean-loup Gailly        Mark Adler
--   jloup@gzip.org          madler@alumni.caltech.edu

local Slice = require("./slice")

local fail, check = Slice.fail, Slice.check

local Inflate = {}

local P = table.create(41)
for i = 0, 40 do
	P[i + 1] = 2 ^ i
end

local LEN_BASE = {
	3,
	4,
	5,
	6,
	7,
	8,
	9,
	10,
	11,
	13,
	15,
	17,
	19,
	23,
	27,
	31,
	35,
	43,
	51,
	59,
	67,
	83,
	99,
	115,
	131,
	163,
	195,
	227,
	258,
}
local LEN_EXTRA =
	{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DIST_BASE = {
	1,
	2,
	3,
	4,
	5,
	7,
	9,
	13,
	17,
	25,
	33,
	49,
	65,
	97,
	129,
	193,
	257,
	385,
	513,
	769,
	1025,
	1537,
	2049,
	3073,
	4097,
	6145,
	8193,
	12289,
	16385,
	24577,
}
local DIST_EXTRA = {
	0,
	0,
	0,
	0,
	1,
	1,
	2,
	2,
	3,
	3,
	4,
	4,
	5,
	5,
	6,
	6,
	7,
	7,
	8,
	8,
	9,
	9,
	10,
	10,
	11,
	11,
	12,
	12,
	13,
	13,
}
local CL_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }
-- 2 to the power of each code's extra bits
local LEN_DIV, DIST_DIV = table.create(29), table.create(30)
for i = 1, 29 do
	LEN_DIV[i] = P[LEN_EXTRA[i] + 1]
end
for i = 1, 30 do
	DIST_DIV[i] = P[DIST_EXTRA[i] + 1]
end

local FAST = 9
local FAST_SIZE = 512

-- A decode table reads the next bits (as many as its longest code, at most FAST) as an
-- index below size: sym[i] is the symbol, div[i] is 2 to the power of its code length and
-- len[i] the length. sym[i] is SUB + k for subtable k (a code longer than FAST bits, which
-- takes no bits here) and NONE for a bit pattern no code has. Subtables are
-- { size, entries... }, with entries of symbol * 16 + code length, or 0 for none.
local SUB, NONE = 1024, 2048

-- REV8[b + 1] is byte b with its bits in reverse order
local REV8 = table.create(256, 0)
for b = 0, 255 do
	local r, v = 0, b
	for _ = 1, 8 do
		r = r * 2 + v % 2
		v //= 2
	end
	REV8[b + 1] = r
end

-- the low len bits of code (at most 15) in reverse order
local function reverse(code: number, len: number): number
	return (REV8[code % 256 + 1] * 256 + REV8[code // 256 + 1]) // P[17 - len]
end

-- kind: "codes" (code-length codes), "lens" or "dists". Returns the table, or nil when the
-- lengths are invalid.
local function build(lengths, first: number, count: number, kind: string)
	local bl = table.create(16, 0)
	local maxLen = 0
	for i = first, first + count - 1 do
		local l = lengths[i]
		if l > 0 then
			bl[l] += 1
			if l > maxLen then
				maxLen = l
			end
		end
	end
	local size = if maxLen >= FAST then FAST_SIZE else P[maxLen + 1]
	local syms = table.create(size, NONE)
	local divs = table.create(size, 1)
	local lens = table.create(size, 0)
	local subs = {}
	local tab = { size = size, sym = syms, div = divs, len = lens, subs = subs }
	if maxLen == 0 then
		return tab
	end
	local left = 1
	for len = 1, 15 do
		left = left * 2 - bl[len]
		if left < 0 then
			return nil
		end
	end
	if left > 0 and (kind == "codes" or maxLen ~= 1) then
		return nil
	end
	-- canonical codes: the first code of each length (RFC 1951, 3.2.2)
	local nextCode = table.create(16, 0)
	local code = 0
	for len = 1, 15 do
		code = (code + (if len > 1 then bl[len - 1] else 0)) * 2
		nextCode[len] = code
	end
	local subLen = {}
	local codes = table.create(count, 0)
	for i = 0, count - 1 do
		local l = lengths[first + i]
		if l > 0 then
			local c = nextCode[l]
			nextCode[l] = c + 1
			local r = reverse(c, l)
			codes[i + 1] = r
			if l > FAST then
				local p = r % FAST_SIZE
				local s = l - FAST
				if (subLen[p] or 0) < s then
					subLen[p] = s
				end
			end
		end
	end
	for p, s in subLen do
		local size = P[s + 1]
		local t = table.create(size + 1, 0)
		t[1] = size
		table.insert(subs, t)
		syms[p + 1] = SUB + #subs
	end
	for i = 0, count - 1 do
		local l = lengths[first + i]
		if l > 0 then
			local r = codes[i + 1]
			if l <= FAST then
				local step = P[l + 1]
				for k = r + 1, size, step do
					syms[k] = i
					divs[k] = step
					lens[k] = l
				end
			else
				local t = subs[syms[r % FAST_SIZE + 1] - SUB]
				local e = i * 16 + l
				local step = P[l - FAST + 1]
				for k = r // FAST_SIZE, t[1] - 1, step do
					t[k + 2] = e
				end
			end
		end
	end
	return tab
end

-- the fixed codes of block type 1
local FIXED_LL, FIXED_D
do
	local l = table.create(288, 0)
	for i = 1, 144 do
		l[i] = 8
	end
	for i = 145, 256 do
		l[i] = 9
	end
	for i = 257, 280 do
		l[i] = 7
	end
	for i = 281, 288 do
		l[i] = 8
	end
	FIXED_LL = build(l, 1, 288, "lens")
	local d = table.create(32, 5)
	FIXED_D = build(d, 1, 32, "dists")
end

-- A bigger output table: table.move into slots past a table's preallocated size is slow.
-- Moves in pieces with a check between them: a big table takes milliseconds to fill.
local function grow(out, o: number, need: number, cap: number)
	local size = math.min(cap, math.max(need, (o + 1) * 2))
	Slice.room(size * Slice.SLOT_SECONDS)
	local t = table.create(size)
	for i = 1, o, 65536 do
		table.move(out, i, math.min(o, i + 65535), i, t)
		check()
	end
	return t, size
end

-- output bytes between checks
local CHECK_BYTES = 4096

-- Inflates the raw DEFLATE stream that starts at inp[start] (inp holds n bytes). Writes at
-- most cap bytes into a new table. Returns the output table, its length and the index of the
-- first byte after the stream. Raises Slice.fail errors for bad data.
function Inflate.run(inp, n: number, start: number, cap: number)
	-- start small and grow: a gzip input can hold thousands of tiny members, each its own run
	local size = math.min(cap, math.max(256, math.min((n - start + 1) * 4, 16384)))
	local out = table.create(size)
	local o = 0
	local pos = start
	local bitbuf, bitcnt = 0, 0
	local limit = n + 8
	-- the output length of the next check; never past cap, so a literal checks cap there
	local mark = if CHECK_BYTES < cap then CHECK_BYTES else cap

	local final = 0
	repeat
		-- block header: BFINAL, BTYPE
		while bitcnt < 3 do
			bitbuf += (inp[pos] or 0) * P[bitcnt + 1]
			pos += 1
			bitcnt += 8
		end
		final = bitbuf % 2
		local btype = (bitbuf // 2) % 4
		bitbuf //= 8
		bitcnt -= 3
		if btype == 0 then
			-- stored: drop to a byte boundary, hand back whole bytes still in bitbuf
			local drop = bitcnt % 8
			bitbuf //= P[drop + 1]
			bitcnt -= drop
			pos -= bitcnt // 8
			bitbuf, bitcnt = 0, 0
			if pos + 3 > n then
				fail("unexpected end of data")
			end
			local len = inp[pos] + inp[pos + 1] * 256
			local nlen = inp[pos + 2] + inp[pos + 3] * 256
			pos += 4
			if len + nlen ~= 65535 then
				fail("invalid stored block lengths")
			end
			if pos + len - 1 > n then
				fail("unexpected end of data")
			end
			if o + len > cap then
				fail("output is over " .. cap .. " bytes")
			end
			if o + len > size then
				out, size = grow(out, o, o + len, cap)
			end
			table.move(inp, pos, pos + len - 1, o + 1, out)
			o += len
			pos += len
		elseif btype == 3 then
			fail("invalid block type")
		else
			local ll, dd
			if btype == 1 then
				ll, dd = FIXED_LL, FIXED_D
			else
				while bitcnt < 14 do
					bitbuf += (inp[pos] or 0) * P[bitcnt + 1]
					pos += 1
					bitcnt += 8
				end
				local nlen = bitbuf % 32 + 257
				local ndist = (bitbuf // 32) % 32 + 1
				local ncode = (bitbuf // 1024) % 16 + 4
				bitbuf //= 16384
				bitcnt -= 14
				if nlen > 286 or ndist > 30 then
					fail("too many length or distance symbols")
				end
				local cl = table.create(19, 0)
				for i = 1, ncode do
					if bitcnt < 3 then
						bitbuf += (inp[pos] or 0) * P[bitcnt + 1]
						pos += 1
						bitcnt += 8
					end
					cl[CL_ORDER[i] + 1] = bitbuf % 8
					bitbuf //= 8
					bitcnt -= 3
				end
				if pos > limit then
					fail("unexpected end of data")
				end
				local ct = build(cl, 1, 19, "codes")
				if not ct then
					fail("invalid code lengths set")
				end
				-- code-length codes are at most 7 bits long, so ct has no subtables
				local ctSize, ctS, ctD, ctN = ct.size, ct.sym, ct.div, ct.len
				local total = nlen + ndist
				local lens = table.create(total, 0)
				local have = 0
				while have < total do
					while bitcnt < 14 do
						bitbuf += (inp[pos] or 0) * P[bitcnt + 1]
						pos += 1
						bitcnt += 8
					end
					if pos > limit then
						fail("unexpected end of data")
					end
					local idx = bitbuf % ctSize + 1
					local sym = ctS[idx]
					if sym >= SUB then
						fail("invalid code lengths set")
					end
					bitbuf //= ctD[idx]
					bitcnt -= ctN[idx]
					if sym < 16 then
						have += 1
						lens[have] = sym
					else
						local rep, val
						if sym == 16 then
							if have == 0 then
								fail("invalid bit length repeat")
							end
							val = lens[have]
							rep = 3 + bitbuf % 4
							bitbuf //= 4
							bitcnt -= 2
						elseif sym == 17 then
							val = 0
							rep = 3 + bitbuf % 8
							bitbuf //= 8
							bitcnt -= 3
						else
							val = 0
							rep = 11 + bitbuf % 128
							bitbuf //= 128
							bitcnt -= 7
						end
						if have + rep > total then
							fail("invalid bit length repeat")
						end
						for _ = 1, rep do
							have += 1
							lens[have] = val
						end
					end
				end
				if lens[257] == 0 then
					fail("invalid code -- missing end-of-block")
				end
				ll = build(lens, 1, nlen, "lens")
				if not ll then
					fail("invalid literal/lengths set")
				end
				dd = build(lens, nlen + 1, ndist, "dists")
				if not dd then
					fail("invalid distances set")
				end
			end
			local llSize, llS, llD, llN, llSubs = ll.size, ll.sym, ll.div, ll.len, ll.subs
			local ddSize, ddS, ddD, ddN, ddSubs = dd.size, dd.sym, dd.div, dd.len, dd.subs
			-- the symbols of one block
			while true do
				if bitcnt < 32 then
					repeat
						bitbuf += (inp[pos] or 0) * P[bitcnt + 1]
						pos += 1
						bitcnt += 8
					until bitcnt >= 32
					if pos > limit then
						fail("unexpected end of data")
					end
				end
				local idx = bitbuf % llSize + 1
				local sym = llS[idx]
				bitbuf //= llD[idx]
				bitcnt -= llN[idx]
				if sym > 285 then
					-- a code longer than FAST bits, or one no stream may use
					if sym < SUB or sym >= NONE then
						fail("invalid literal/length code")
					end
					local t = llSubs[sym - SUB]
					local e = t[(bitbuf // FAST_SIZE) % t[1] + 2]
					local len = e % 16
					if len == 0 then
						fail("invalid literal/length code")
					end
					sym = e // 16
					bitbuf //= P[len + 1]
					bitcnt -= len
					if sym > 285 then
						fail("invalid literal/length code")
					end
				end
				if sym < 256 then
					if o >= mark then
						if o >= cap then
							fail("output is over " .. cap .. " bytes")
						end
						check()
						mark = if o + CHECK_BYTES < cap then o + CHECK_BYTES else cap
					end
					o += 1
					out[o] = sym
				elseif sym == 256 then
					break
				else
					-- extra bits taken without a branch: none is a divisor of 1
					sym -= 256
					local div = LEN_DIV[sym]
					local length = LEN_BASE[sym] + bitbuf % div
					bitbuf //= div
					bitcnt -= LEN_EXTRA[sym]
					if bitcnt < 28 then
						repeat
							bitbuf += (inp[pos] or 0) * P[bitcnt + 1]
							pos += 1
							bitcnt += 8
						until bitcnt >= 32
					end
					idx = bitbuf % ddSize + 1
					local dsym = ddS[idx]
					bitbuf //= ddD[idx]
					bitcnt -= ddN[idx]
					if dsym > 29 then
						if dsym < SUB or dsym >= NONE then
							fail("invalid distance code")
						end
						local t = ddSubs[dsym - SUB]
						local d = t[(bitbuf // FAST_SIZE) % t[1] + 2]
						local dl = d % 16
						if dl == 0 then
							fail("invalid distance code")
						end
						dsym = d // 16
						if dsym > 29 then
							fail("invalid distance code")
						end
						bitbuf //= P[dl + 1]
						bitcnt -= dl
					end
					dsym += 1
					div = DIST_DIV[dsym]
					local dist = DIST_BASE[dsym] + bitbuf % div
					bitbuf //= div
					bitcnt -= DIST_EXTRA[dsym]
					if dist > o then
						fail("invalid distance too far back")
					end
					if o + length > cap then
						fail("output is over " .. cap .. " bytes")
					end
					if o + length > size then
						out, size = grow(out, o, o + length, cap)
					end
					local src = o - dist
					if dist >= length then
						table.move(out, src + 1, src + length, o + 1, out)
					elseif length <= 16 then
						for k = 1, length do
							out[o + k] = out[src + k]
						end
					else
						-- the copy repeats with period dist, so each move can take twice as much
						local done = 0
						while done < length do
							local m = math.min(o + done - src, length - done)
							table.move(out, src + 1, src + m, o + done + 1, out)
							done += m
						end
					end
					o += length
					if o >= mark then
						check()
						mark = if o + CHECK_BYTES < cap then o + CHECK_BYTES else cap
					end
				end
			end
		end
		check()
	until final == 1
	-- whole bytes still in bitbuf were read ahead; the rest of the last byte is padding
	pos -= bitcnt // 8
	if pos > n + 1 then
		fail("unexpected end of data")
	end
	return out, o, pos
end

return Inflate
