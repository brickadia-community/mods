--!nonstrict
-- DEFLATE encoder (RFC 1951). LZ77 with hash chains, greedy at levels 1 to 3 and lazy at 4
-- to 9 (zlib's tuning table), then each block is written stored, fixed or dynamic, whichever
-- is smallest. Level 0 writes stored blocks only. It reads a byte table and writes a byte
-- table; the whole input stays in memory, so no window sliding is needed.
--
-- The tuning table is zlib's configuration_table, and the matcher is ported from zlib's
-- deflate.c: longest_match (a shorter chain past good_length, the check of the byte at the
-- best length first, the stop at nice_length), the greedy deflate_fast with its
-- max_insert_length, and the lazy deflate_slow with its TOO_FAR rule. The run-length coding
-- of code lengths follows scan_tree and send_tree in zlib's trees.c. It is an altered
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
--
-- The code-length limit in codeLengths follows miniz's
-- tdefl_huffman_enforce_max_code_size (https://github.com/richgel999/miniz), which is
-- under the MIT License:
--
--   Copyright 2013-2014 RAD Game Tools and Valve Software
--   Copyright 2010-2014 Rich Geldreich and Tenacious Software LLC
--
--   All Rights Reserved.
--
--   Permission is hereby granted, free of charge, to any person obtaining a copy
--   of this software and associated documentation files (the "Software"), to deal
--   in the Software without restriction, including without limitation the rights
--   to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
--   copies of the Software, and to permit persons to whom the Software is
--   furnished to do so, subject to the following conditions:
--
--   The above copyright notice and this permission notice shall be included in
--   all copies or substantial portions of the Software.
--
--   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
--   IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
--   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
--   AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
--   LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
--   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
--   THE SOFTWARE.

local Slice = require("./slice")

local check = Slice.check

local Deflate = {}

local P = table.create(53)
for i = 0, 52 do
	P[i + 1] = 2 ^ i
end

local WINDOW = 32768
local MIN_MATCH, MAX_MATCH = 3, 258
local HASH_SIZE = 32768
local BLOCK_SYMBOLS = 16383

-- good length, max lazy, nice length, max chain (zlib's configuration_table)
local LEVELS = {
	[1] = { 4, 4, 8, 4, false },
	[2] = { 4, 5, 16, 8, false },
	[3] = { 4, 6, 32, 32, false },
	[4] = { 4, 4, 16, 16, true },
	[5] = { 8, 16, 32, 32, true },
	[6] = { 8, 16, 128, 128, true },
	[7] = { 8, 32, 128, 256, true },
	[8] = { 32, 128, 258, 1024, true },
	[9] = { 32, 258, 258, 4096, true },
}

-- length 3..258 -> code 257..285 and its extra bits; distance 1..32768 -> code 0..29
local LEN_CODE = table.create(258, 0)
local LEN_XBITS = table.create(258, 0)
local LEN_XVAL = table.create(258, 0)
do
	local base = {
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
	local extra =
		{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
	for c = 1, 29 do
		local hi = if c == 29 then 258 elseif c == 28 then 257 else base[c + 1] - 1
		for len = base[c], hi do
			LEN_CODE[len] = 256 + c
			LEN_XBITS[len] = extra[c]
			LEN_XVAL[len] = len - base[c]
		end
	end
end
local DIST_CODE = table.create(WINDOW, 0)
local DIST_XBITS = table.create(WINDOW, 0)
local DIST_XVAL = table.create(WINDOW, 0)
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
do
	local base = 1
	for c = 0, 29 do
		local x = DIST_EXTRA[c + 1]
		for d = base, base + P[x + 1] - 1 do
			DIST_CODE[d] = c
			DIST_XBITS[d] = x
			DIST_XVAL[d] = d - base
		end
		base += P[x + 1]
	end
end

local CL_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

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

-- Huffman code lengths for freq[1..n] (n at most 286), at most maxBits long. At least two
-- symbols get a code, so every tree is complete (some decoders refuse a one-code tree).
local function codeLengths(freq, n: number, maxBits: number)
	-- symbols by frequency, then by symbol: a key is frequency * 512 + symbol
	local keys = {}
	local m = 0
	for i = 1, n do
		local f = freq[i]
		if f > 0 then
			m += 1
			keys[m] = f * 512 + i
		end
	end
	local k = 1
	while m < 2 do
		if freq[k] == 0 then
			m += 1
			keys[m] = 512 + k
		end
		k += 1
	end
	table.sort(keys)
	-- two-queue Huffman: leaves 1..m in order, internal nodes m+1.. as they are made
	local syms = table.create(m, 0)
	local weight = table.create(2 * m, 0)
	local parent = table.create(2 * m, 0)
	for i = 1, m do
		local key = keys[i]
		syms[i] = key % 512
		weight[i] = key // 512
	end
	local leaf, node, nextNode = 1, m + 1, m + 1
	for _ = 1, m - 1 do
		local a, b
		if leaf <= m and (node >= nextNode or weight[leaf] <= weight[node]) then
			a = leaf
			leaf += 1
		else
			a = node
			node += 1
		end
		if leaf <= m and (node >= nextNode or weight[leaf] <= weight[node]) then
			b = leaf
			leaf += 1
		else
			b = node
			node += 1
		end
		weight[nextNode] = weight[a] + weight[b]
		parent[a] = nextNode
		parent[b] = nextNode
		nextNode += 1
	end
	local root = nextNode - 1
	local depth = table.create(2 * m, 0)
	depth[root] = 0
	for i = root - 1, 1, -1 do
		depth[i] = depth[parent[i]] + 1
	end
	-- count codes per length; fold lengths past maxBits back in (miniz's method)
	local count = table.create(64, 0)
	for i = 1, m do
		local d = depth[i]
		if d > maxBits then
			d = maxBits
		end
		count[d] += 1
	end
	local total = 0
	for len = 1, maxBits do
		total += count[len] * P[maxBits - len + 1]
	end
	local full = P[maxBits + 1]
	while total > full do
		count[maxBits] -= 1
		for len = maxBits - 1, 1, -1 do
			if count[len] > 0 then
				count[len] -= 1
				count[len + 1] += 2
				break
			end
		end
		total -= 1
	end
	-- the least frequent symbols get the longest codes
	local lengths = table.create(n, 0)
	local i = 1
	for len = maxBits, 1, -1 do
		for _ = 1, count[len] do
			lengths[syms[i]] = len
			i += 1
		end
	end
	return lengths
end

-- reversed canonical codes for lengths[1..n]
local function codes(lengths, n: number)
	local bl = table.create(16, 0)
	for i = 1, n do
		local l = lengths[i]
		if l > 0 then
			bl[l] += 1
		end
	end
	local nextCode = table.create(16, 0)
	local code = 0
	for len = 1, 15 do
		code = (code + (if len > 1 then bl[len - 1] else 0)) * 2
		nextCode[len] = code
	end
	local out = table.create(n, 0)
	for i = 1, n do
		local l = lengths[i]
		if l > 0 then
			out[i] = reverse(nextCode[l], l)
			nextCode[l] += 1
		end
	end
	return out
end

local FIXED_LL_LEN = table.create(288, 0)
for i = 1, 288 do
	FIXED_LL_LEN[i] = if i <= 144 then 8 elseif i <= 256 then 9 elseif i <= 280 then 7 else 8
end
local FIXED_LL_CODE = codes(FIXED_LL_LEN, 288)
local FIXED_D_LEN = table.create(30, 5)
local FIXED_D_CODE = codes(FIXED_D_LEN, 30)

-- Tables a compression uses while it runs: the hash heads, the chain links, and the symbols
-- of a block. Heads hold a position plus the set's base, and the base grows by a run's
-- length and the window when the run gives the set back, so entries left by earlier runs
-- read as WINDOW or more before position 0, out of the window of every position, and the
-- heads never need clearing; links and symbols are written before they are read. A run
-- takes a set for itself, so two runs never share one, and a run that fails or stops
-- leaves its set to the collector.
local sets = {}
local KEEP_SETS = 2
-- the most chain links a kept set holds; a bigger input gets a table of its own
local KEEP_PREV = 65536
local MAX_BASE = 2 ^ 48

-- heads are indexed by the hash, 0 to HASH_SIZE - 1
local function newHead()
	local head = table.create(HASH_SIZE, 0)
	head[0] = 0
	return head
end

local function takeSet()
	local set = table.remove(sets)
	if set then
		return set
	end
	Slice.room((HASH_SIZE + 2 * BLOCK_SYMBOLS) * Slice.SLOT_SECONDS)
	return {
		head = newHead(),
		base = WINDOW,
		prev = {},
		prevSize = 0,
		sl = table.create(BLOCK_SYMBOLS + 1, 0),
		sd = table.create(BLOCK_SYMBOLS + 1, 0),
	}
end

local function giveSet(set, n: number)
	set.base += n + WINDOW
	if set.base > MAX_BASE then
		set.head = newHead()
		set.base = WINDOW
	end
	if #sets < KEEP_SETS then
		table.insert(sets, set)
	end
end

-- Compresses inp[1..n] at level 0..9. Returns a byte table and its length.
function Deflate.run(inp, n: number, level: number)
	Slice.room(n * Slice.SLOT_SECONDS)
	local out = table.create(n + 64 + 5 * (n // 16384))
	local o = 0
	local acc, nb = 0, 0

	local function put(v: number, bits: number)
		acc += v * P[nb + 1]
		nb += bits
		while nb >= 8 do
			o += 1
			out[o] = acc % 256
			acc //= 256
			nb -= 8
		end
	end

	-- stored blocks for inp[from..to]; the last one is final when final is true
	local function stored(from: number, to: number, final: boolean)
		repeat
			local len = math.min(to - from + 1, 65535)
			local last = final and from + len > to
			put(if last then 1 else 0, 3)
			if nb > 0 then
				o += 1
				out[o] = acc
				acc, nb = 0, 0
			end
			out[o + 1] = len % 256
			out[o + 2] = len // 256
			out[o + 3] = 255 - len % 256
			out[o + 4] = 255 - len // 256
			o += 4
			if len > 0 then
				table.move(inp, from, from + len - 1, o + 1, out)
			end
			o += len
			from += len
		until from > to
	end

	if level == 0 or n == 0 then
		stored(1, n, true)
		if nb > 0 then
			o += 1
			out[o] = acc
		end
		return out, o
	end

	local cfg = LEVELS[level]
	local good, maxLazy, nice, maxChain, lazy = cfg[1], cfg[2], cfg[3], cfg[4], cfg[5]

	local set = takeSet()
	local head, base = set.head, set.base
	local prev = set.prev
	if n > set.prevSize then
		if n <= KEEP_PREV then
			local size = math.min(KEEP_PREV, math.max(n, 2 * set.prevSize, 4096))
			Slice.room(size * Slice.SLOT_SECONDS)
			prev = table.create(size, 0)
			set.prev, set.prevSize = prev, size
		else
			Slice.room(n * Slice.SLOT_SECONDS)
			prev = table.create(n, 0)
		end
	end

	-- symbols of the block being collected: sl is a literal byte, or 256 + match length;
	-- sd is the distance of a match (not written for literals); xbits counts the extra bits
	-- of the matches
	local sl, sd = set.sl, set.sd
	local ns = 0
	local xbits = 0
	local llFreq = table.create(286, 0)
	local dFreq = table.create(30, 0)
	local blockStart = 1

	local function writeBlock(blockEnd: number, final: boolean)
		llFreq[257] = 1
		-- dynamic code lengths and the header that sends them
		local llLen = codeLengths(llFreq, 286, 15)
		local dLen = codeLengths(dFreq, 30, 15)
		-- the bits of the symbols with the fixed codes and with these
		local fixedBits, dynBits = 3 + xbits, 3 + 14 + xbits
		for i = 1, 286 do
			local f = llFreq[i]
			if f > 0 then
				fixedBits += f * FIXED_LL_LEN[i]
				dynBits += f * llLen[i]
			end
		end
		for i = 1, 30 do
			local f = dFreq[i]
			if f > 0 then
				fixedBits += f * 5
				dynBits += f * dLen[i]
			end
		end
		local nlen = 286
		while nlen > 257 and llLen[nlen] == 0 do
			nlen -= 1
		end
		local ndist = 30
		while ndist > 1 and dLen[ndist] == 0 do
			ndist -= 1
		end
		local seq = table.create(nlen + ndist, 0)
		table.move(llLen, 1, nlen, 1, seq)
		table.move(dLen, 1, ndist, nlen + 1, seq)
		-- run-length code: rs is the symbol (0..18), rx its extra value
		local rs, rx, nr = {}, {}, 0
		local clFreq = table.create(19, 0)
		local i = 1
		local total = nlen + ndist
		while i <= total do
			local v = seq[i]
			local run = 1
			while i + run <= total and seq[i + run] == v do
				run += 1
			end
			if v == 0 and run >= 3 then
				local r = math.min(run, 138)
				nr += 1
				if r >= 11 then
					rs[nr], rx[nr] = 18, r - 11
				else
					rs[nr], rx[nr] = 17, r - 3
				end
				clFreq[rs[nr] + 1] += 1
				i += r
			elseif v ~= 0 and run >= 4 then
				nr += 1
				rs[nr], rx[nr] = v, 0
				clFreq[v + 1] += 1
				local r = math.min(run - 1, 6)
				nr += 1
				rs[nr], rx[nr] = 16, r - 3
				clFreq[17] += 1
				i += 1 + r
			else
				nr += 1
				rs[nr], rx[nr] = v, 0
				clFreq[v + 1] += 1
				i += 1
			end
		end
		local clLen = codeLengths(clFreq, 19, 7)
		local ncode = 19
		while ncode > 4 and clLen[CL_ORDER[ncode] + 1] == 0 do
			ncode -= 1
		end
		dynBits += 3 * ncode
		for k = 1, nr do
			local s = rs[k]
			dynBits += clLen[s + 1] + (if s == 16
				then 2
				elseif s == 17 then 3
				elseif s == 18 then 7
				else 0)
		end
		local bytes = blockEnd - blockStart + 1
		local storedBits = (math.max(1, math.ceil(bytes / 65535))) * 40 + 8 * bytes + 7

		if storedBits <= fixedBits and storedBits <= dynBits then
			stored(blockStart, blockEnd, final)
		else
			local llCode, llL, dCode, dL
			if fixedBits <= dynBits then
				put(if final then 3 else 2, 3)
				llCode, llL, dCode, dL = FIXED_LL_CODE, FIXED_LL_LEN, FIXED_D_CODE, FIXED_D_LEN
			else
				put(if final then 5 else 4, 3)
				put(nlen - 257, 5)
				put(ndist - 1, 5)
				put(ncode - 4, 4)
				for k = 1, ncode do
					put(clLen[CL_ORDER[k] + 1], 3)
				end
				local clCode = codes(clLen, 19)
				for k = 1, nr do
					local s = rs[k]
					put(clCode[s + 1], clLen[s + 1])
					if s == 16 then
						put(rx[k], 2)
					elseif s == 17 then
						put(rx[k], 3)
					elseif s == 18 then
						put(rx[k], 7)
					end
				end
				llCode, llL, dCode, dL = codes(llLen, 286), llLen, codes(dLen, 30), dLen
			end
			-- the symbols, with the bit writer in locals: a holds the b bits not yet
			-- written, fewer than 32 before each field and fewer than 53 after it
			local a, b, q = acc, nb, o
			for from = 1, ns, 2048 do
				for k = from, math.min(from + 2047, ns) do
					local s = sl[k]
					if s < 256 then
						a += llCode[s + 1] * P[b + 1]
						b += llL[s + 1]
						if b >= 32 then
							local lo = a % 65536
							local hi = (a - lo) / 65536 % 65536
							out[q + 1] = lo % 256
							out[q + 2] = lo // 256
							out[q + 3] = hi % 256
							out[q + 4] = hi // 256
							a = a // 4294967296
							b -= 32
							q += 4
						end
					else
						local d = sd[k]
						local len = s - 256
						local c = LEN_CODE[len] + 1
						a += llCode[c] * P[b + 1]
						b += llL[c]
						a += LEN_XVAL[len] * P[b + 1]
						b += LEN_XBITS[len]
						if b >= 32 then
							local lo = a % 65536
							local hi = (a - lo) / 65536 % 65536
							out[q + 1] = lo % 256
							out[q + 2] = lo // 256
							out[q + 3] = hi % 256
							out[q + 4] = hi // 256
							a = a // 4294967296
							b -= 32
							q += 4
						end
						c = DIST_CODE[d] + 1
						a += dCode[c] * P[b + 1]
						b += dL[c]
						if b >= 32 then
							local lo = a % 65536
							local hi = (a - lo) / 65536 % 65536
							out[q + 1] = lo % 256
							out[q + 2] = lo // 256
							out[q + 3] = hi % 256
							out[q + 4] = hi // 256
							a = a // 4294967296
							b -= 32
							q += 4
						end
						a += DIST_XVAL[d] * P[b + 1]
						b += DIST_XBITS[d]
						if b >= 32 then
							local lo = a % 65536
							local hi = (a - lo) / 65536 % 65536
							out[q + 1] = lo % 256
							out[q + 2] = lo // 256
							out[q + 3] = hi % 256
							out[q + 4] = hi // 256
							a = a // 4294967296
							b -= 32
							q += 4
						end
					end
				end
				check()
			end
			acc, nb, o = a, b, q
			put(llCode[257], llL[257])
		end
		ns = 0
		xbits = 0
		llFreq = table.create(286, 0)
		dFreq = table.create(30, 0)
		blockStart = blockEnd + 1
		check()
	end

	local last3 = n - 2 -- the last position with three bytes to hash
	local nearEnd = n - MAX_MATCH + 1 -- the last position a match of MAX_MATCH fits at

	-- The hash of a position's three bytes is (1024 a + 32 b + c) % HASH_SIZE, so the next
	-- position's is (32 h + its third byte) % HASH_SIZE; h is the hash of the position before
	-- pos. A position goes in at the front of its chain, and prev keeps the old front (a
	-- position out of the window when there is none). The search for the longest match is
	-- longest_match, written out in each loop.
	local pos = 1
	local h = if n >= 3 then inp[1] * 32 + inp[2] else 0
	if not lazy then
		-- the symbol count of the next check, and of the block's end when it comes first
		local nextCheck = 256
		while pos <= last3 do
			local c0, c2 = inp[pos], inp[pos + 2]
			h = (h * 32 + c2) % HASH_SIZE
			local cand = head[h] - base
			prev[pos] = cand
			head[h] = pos + base
			local best, dist = MIN_MATCH - 1, 0
			local lowest = pos - WINDOW
			if cand > lowest then
				local maxLen = if pos <= nearEnd then MAX_MATCH else n - pos + 1
				local c1, bEnd = inp[pos + 1], c2
				for _ = 1, maxChain do
					if inp[cand + best] == bEnd and inp[cand] == c0 and inp[cand + 1] == c1 then
						local l = 2
						while l < maxLen and inp[cand + l] == inp[pos + l] do
							l += 1
						end
						if l > best then
							best = l
							dist = pos - cand
							if l >= nice or l >= maxLen then
								break
							end
							bEnd = inp[pos + l]
						end
					end
					cand = prev[cand]
					if cand <= lowest then
						break
					end
				end
			end
			ns += 1
			if dist > 0 then
				local stop = pos + best - 1
				sl[ns] = 256 + best
				sd[ns] = dist
				llFreq[LEN_CODE[best] + 1] += 1
				dFreq[DIST_CODE[dist] + 1] += 1
				xbits += LEN_XBITS[best] + DIST_XBITS[dist]
				if best <= maxLazy then
					for q = pos + 1, if stop < last3 then stop else last3 do
						h = (h * 32 + inp[q + 2]) % HASH_SIZE
						prev[q] = head[h] - base
						head[h] = q + base
					end
				elseif stop < last3 then
					h = inp[stop + 1] * 32 + inp[stop + 2]
				end
				pos = stop + 1
			else
				sl[ns] = c0
				llFreq[c0 + 1] += 1
				pos += 1
			end
			if ns >= nextCheck then
				if ns >= BLOCK_SYMBOLS then
					writeBlock(pos - 1, false)
				end
				check()
				nextCheck = math.min(ns + 256, BLOCK_SYMBOLS)
			end
		end
		-- the last two bytes, when no match covered them
		while pos <= n do
			local c = inp[pos]
			ns += 1
			sl[ns] = c
			llFreq[c + 1] += 1
			if ns >= BLOCK_SYMBOLS then
				writeBlock(pos, false)
			end
			pos += 1
		end
	else
		-- positions and match candidates looked at since the last check
		local work = 0
		local prevLen, prevDist = MIN_MATCH - 1, 0
		local available = false
		while pos <= n do
			local cand = -WINDOW
			if pos <= last3 then
				h = (h * 32 + inp[pos + 2]) % HASH_SIZE
				cand = head[h] - base
				prev[pos] = cand
				head[h] = pos + base
			end
			local len, dist = MIN_MATCH - 1, 0
			local lowest = pos - WINDOW
			if cand > lowest and prevLen < maxLazy then
				local best = prevLen
				local chain = if best >= good then maxChain // 4 else maxChain
				local maxLen = if pos <= nearEnd then MAX_MATCH else n - pos + 1
				local b0, b1, bEnd = inp[pos], inp[pos + 1], inp[pos + best]
				local steps = chain
				for k = 1, chain do
					if inp[cand + best] == bEnd and inp[cand] == b0 and inp[cand + 1] == b1 then
						local l = 2
						while l < maxLen and inp[cand + l] == inp[pos + l] do
							l += 1
						end
						if l > best then
							best = l
							dist = pos - cand
							if l >= nice or l >= maxLen then
								steps = k
								break
							end
							bEnd = inp[pos + l]
						end
					end
					cand = prev[cand]
					if cand <= lowest then
						steps = k
						break
					end
				end
				work += steps // 4
				if dist > 0 then
					-- a match of three bytes that far back costs more than three literals
					if best == MIN_MATCH and dist > 4096 then
						dist = 0
					else
						len = best
					end
				end
			end
			if prevLen >= MIN_MATCH and len <= prevLen then
				-- the match found at pos - 1 wins; it covers pos - 1 .. pos + prevLen - 2
				local stop = pos + prevLen - 2
				ns += 1
				sl[ns] = 256 + prevLen
				sd[ns] = prevDist
				llFreq[LEN_CODE[prevLen] + 1] += 1
				dFreq[DIST_CODE[prevDist] + 1] += 1
				xbits += LEN_XBITS[prevLen] + DIST_XBITS[prevDist]
				if ns >= BLOCK_SYMBOLS then
					writeBlock(stop, false)
				end
				for q = pos + 1, if stop < last3 then stop else last3 do
					h = (h * 32 + inp[q + 2]) % HASH_SIZE
					prev[q] = head[h] - base
					head[h] = q + base
				end
				pos = stop + 1
				available = false
				prevLen, prevDist = MIN_MATCH - 1, 0
			else
				if available then
					local c = inp[pos - 1]
					ns += 1
					sl[ns] = c
					llFreq[c + 1] += 1
					if ns >= BLOCK_SYMBOLS then
						writeBlock(pos - 1, false)
					end
				end
				available = true
				prevLen, prevDist = len, dist
				pos += 1
			end
			work += 1
			if work >= 1024 then
				work = 0
				check()
			end
		end
		if available then
			local c = inp[n]
			ns += 1
			sl[ns] = c
			llFreq[c + 1] += 1
			if ns >= BLOCK_SYMBOLS then
				writeBlock(n, false)
			end
		end
	end
	writeBlock(n, true)
	giveSet(set, n)
	if nb > 0 then
		o += 1
		out[o] = acc
	end
	return out, o
end

return Deflate
