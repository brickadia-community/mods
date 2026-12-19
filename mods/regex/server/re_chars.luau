--!nonstrict
-- Strings and code points (decoding, the decode cache, and slices), the case classes and
-- the ID_Start and ID_Continue tests built from re_tables, and character sets: sorted
-- lists of ranges and the built-in classes.

-- tells regex.luau that this part has loaded again
require("./re_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local T = P.tables
	local CASE_CLASSES_U, CASE_CLASSES = T.CASE_CLASSES_U, T.CASE_CLASSES
	local ID_START_RANGES, ID_CONTINUE_RANGES = T.ID_START_RANGES, T.ID_CONTINUE_RANGES

	local function decodeRanges(s: string): { number }
		local out, prev = {}, -1
		for gap, len in string.gmatch(s, "(%w+)%.(%w+)") do
			local a = prev + 1 + tonumber(gap, 36)
			local b = a + tonumber(len, 36)
			table.insert(out, a)
			table.insert(out, b)
			prev = b
		end
		return out
	end

	-- Case classes: for each member, rep[x] is the class's smallest member and
	-- others[x] lists the other members.
	local caseTables = {}
	local function caseTable(unicode: boolean)
		local key = if unicode then "u" else "nu"
		local t = caseTables[key]
		if t then
			return t
		end
		local rep, members = {}, {}
		for group in string.gmatch(if unicode then CASE_CLASSES_U else CASE_CLASSES, "[^;]+") do
			local list = {}
			for m in string.gmatch(group, "[^,]+") do
				table.insert(list, tonumber(m, 36))
			end
			table.sort(list)
			for _, x in list do
				rep[x] = list[1]
				members[x] = list
			end
		end
		t = { rep = rep, members = members }
		caseTables[key] = t
		return t
	end

	local function inRanges(r: { number }, x: number): boolean
		local lo, hi = 1, #r // 2
		while lo <= hi do
			local mid = (lo + hi) // 2
			if x < r[2 * mid - 1] then
				hi = mid - 1
			elseif x > r[2 * mid] then
				lo = mid + 1
			else
				return true
			end
		end
		return false
	end

	local idStart, idContinue
	local function isIdStart(c: number): boolean
		if c == 36 or c == 95 then
			return true
		end
		idStart = idStart or decodeRanges(ID_START_RANGES)
		return inRanges(idStart, c)
	end
	local function isIdPart(c: number): boolean
		if c == 36 or c == 0x200C or c == 0x200D then
			return true
		end
		idContinue = idContinue or decodeRanges(ID_CONTINUE_RANGES)
		return inRanges(idContinue, c)
	end

	------------------------------------------------------------------------------
	-- Strings: decoding to code points and back

	local function utf8char(c: number): string
		if c < 0x80 then
			return string.char(c)
		elseif c < 0x800 then
			return string.char(0xC0 + c // 64, 0x80 + c % 64)
		elseif c < 0x10000 then
			return string.char(0xE0 + c // 4096, 0x80 + (c // 64) % 64, 0x80 + c % 64)
		end
		return string.char(
			0xF0 + c // 262144,
			0x80 + (c // 4096) % 64,
			0x80 + (c // 64) % 64,
			0x80 + c % 64
		)
	end

	-- Decodes s into code points (1-based) and, unless s is ASCII, the byte offset of
	-- each one (offs[n + 1] = #s + 1). Bytes that are not UTF-8 read as U+FFFD; WTF-8
	-- surrogates are kept.
	local function decode(s: string): ({ number }, number, { number }?)
		local nb = #s
		if not string.find(s, "[\128-\255]") then
			local cp = table.create(nb)
			for i = 1, nb, 4000 do
				local j = math.min(i + 3999, nb)
				table.move({ string.byte(s, i, j) }, 1, j - i + 1, i, cp)
			end
			return cp, nb, nil
		end
		local cp, offs = table.create(nb), table.create(nb + 1)
		local byte = string.byte
		local i, k = 1, 0
		while i <= nb do
			local b = byte(s, i)
			k += 1
			offs[k] = i
			if b < 0x80 then
				cp[k] = b
				i += 1
			else
				local c, len = 0xFFFD, 1
				if b >= 0xC2 and b <= 0xDF then
					local b2 = byte(s, i + 1)
					if b2 and b2 >= 0x80 and b2 <= 0xBF then
						c, len = (b - 0xC0) * 64 + (b2 - 0x80), 2
					end
				elseif b >= 0xE0 and b <= 0xEF then
					local b2, b3 = byte(s, i + 1, i + 2)
					if b2 and b3 and b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF then
						local v = (b - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80)
						if v >= 0x800 then
							c, len = v, 3
						end
					end
				elseif b >= 0xF0 and b <= 0xF4 then
					local b2, b3, b4 = byte(s, i + 1, i + 3)
					if
						b2
						and b3
						and b4
						and b2 >= 0x80
						and b2 <= 0xBF
						and b3 >= 0x80
						and b3 <= 0xBF
						and b4 >= 0x80
						and b4 <= 0xBF
					then
						local v = (b - 0xF0) * 262144
							+ (b2 - 0x80) * 4096
							+ (b3 - 0x80) * 64
							+ (b4 - 0x80)
						if v >= 0x10000 and v <= 0x10FFFF then
							c, len = v, 4
						end
					end
				end
				cp[k] = c
				i += len
			end
		end
		offs[k + 1] = nb + 1
		return cp, k, offs
	end

	-- The two latest decoded inputs are kept: global calls run many matches on one string,
	-- and a Lua loop over them may run Regex on another string in between.
	local lastS, lastCp, lastN, lastOffs = nil, nil, 0, nil
	local prevS, prevCp, prevN, prevOffs = nil, nil, 0, nil
	local function input(s: string)
		if s ~= lastS then
			if s == prevS then
				lastS, lastCp, lastN, lastOffs, prevS, prevCp, prevN, prevOffs =
					prevS, prevCp, prevN, prevOffs, lastS, lastCp, lastN, lastOffs
			else
				prevS, prevCp, prevN, prevOffs = lastS, lastCp, lastN, lastOffs
				lastCp, lastN, lastOffs = decode(s)
				lastS = s
			end
		end
		return lastCp, lastN, lastOffs
	end

	-- Substring from code point position a (1-based, inclusive) to b (exclusive).
	local function slice(s: string, offs, a: number, b: number): string
		if offs then
			return string.sub(s, offs[a], offs[b] - 1)
		end
		return string.sub(s, a, b - 1)
	end

	local function toByte(s: string, index: number): number
		local _, n, offs = input(s)
		index = math.clamp(math.floor(index), 0, n)
		if offs then
			return offs[index + 1]
		end
		return index + 1
	end

	local function length(s: string): number
		local _, n = input(s)
		return n
	end

	------------------------------------------------------------------------------
	-- Character sets: sorted lists of inclusive ranges { a1, b1, a2, b2, ... }

	local function normalize(list: { number }): { number }
		local pairs_ = {}
		for i = 1, #list, 2 do
			table.insert(pairs_, { list[i], list[i + 1] })
		end
		table.sort(pairs_, function(x, y)
			return x[1] < y[1]
		end)
		local out = {}
		for _, p in pairs_ do
			local n = #out
			if n > 0 and p[1] <= out[n] + 1 then
				if p[2] > out[n] then
					out[n] = p[2]
				end
			else
				table.insert(out, p[1])
				table.insert(out, p[2])
			end
		end
		return out
	end

	local function invert(r: { number }): { number }
		local out, prev = {}, 0
		for i = 1, #r, 2 do
			if r[i] > prev then
				table.insert(out, prev)
				table.insert(out, r[i] - 1)
			end
			prev = r[i + 1] + 1
		end
		if prev <= 0x10FFFF then
			table.insert(out, prev)
			table.insert(out, 0x10FFFF)
		end
		return out
	end

	local DIGITS = { 48, 57 }
	local WORD = { 48, 57, 65, 90, 95, 95, 97, 122 }
	local WORD_UI = { 48, 57, 65, 90, 95, 95, 97, 122, 0x17F, 0x17F, 0x212A, 0x212A }
	local SPACE = normalize({
		9,
		13,
		32,
		32,
		0xA0,
		0xA0,
		0x1680,
		0x1680,
		0x2000,
		0x200A,
		0x2028,
		0x2029,
		0x202F,
		0x202F,
		0x205F,
		0x205F,
		0x3000,
		0x3000,
		0xFEFF,
		0xFEFF,
	})
	local LINE_TERMINATORS = { [10] = true, [13] = true, [0x2028] = true, [0x2029] = true }
	local WORD_ASCII = {}
	for x = 0, 127 do
		WORD_ASCII[x] = inRanges(WORD, x)
	end

	return {
		caseTable = caseTable,
		inRanges = inRanges,
		isIdStart = isIdStart,
		isIdPart = isIdPart,
		utf8char = utf8char,
		decode = decode,
		input = input,
		slice = slice,
		toByte = toByte,
		length = length,
		normalize = normalize,
		invert = invert,
		DIGITS = DIGITS,
		WORD = WORD,
		WORD_UI = WORD_UI,
		SPACE = SPACE,
		LINE_TERMINATORS = LINE_TERMINATORS,
		WORD_ASCII = WORD_ASCII,
	}
end

return M
