--!nonstrict
-- CBOR (RFC 8949). The encoder uses preferred serialization: the shortest head for every
-- length and integer, and the shortest float (half, single or double) that keeps the value.
-- The decoder takes definite and indefinite lengths and checks that text is UTF-8.
--
-- Options (encode and decode):
--   typed  numbers are always floats and the game's integers always integers; decoding
--          gives integer values for CBOR integers
--   bytes  (decode) byte strings come back as Pack.bytes values instead of strings

local Slice = require("./slice")
local MsgPack = require("./msgpack")
local Num = require("./num")
local Values = require("./values")
local Writer = require("./writer")

local fail, check = Slice.fail, Slice.check
local kindOf, null, undefined = Values.kindOf, Values.null, Values.undefined
local sbyte, ssub, sunpack = string.byte, string.sub, string.unpack

local Cbor = {}

local TWO32 = 4294967296

-- the head of a data item: major type and its argument (hi, lo for 64-bit arguments)
local function head(w, major: number, hi: number, lo: number)
	local m = major * 32
	if hi > 0 then
		w:u8(m + 27)
		w:u32(hi)
		w:u32(lo)
	elseif lo < 24 then
		w:u8(m + lo)
	elseif lo < 256 then
		w:u8(m + 24)
		w:u8(lo)
	elseif lo < 65536 then
		w:u8(m + 25)
		w:u16(lo)
	else
		w:u8(m + 26)
		w:u32(lo)
	end
end

local function writeFloat(w, x: number)
	local h = Num.toHalf(x)
	if h then
		w:u8(0xf9)
		w:u16(h)
	elseif Num.fitsFloat32(x) then
		w:u8(0xfa)
		w:pack(">f", x)
	else
		w:u8(0xfb)
		w:pack(">d", x)
	end
end

local function writeNumber(w, v, typed: boolean)
	if typeof(v) == "integer" or (not typed and Num.isWhole(v)) then
		local neg, hi, lo = Num.split(v)
		head(w, if neg then 1 else 0, hi, lo)
	else
		writeFloat(w, v)
	end
end

local function writeString(w, major: number, s: string)
	head(w, major, 0, #s)
	w:str(s)
end

local function encodeValue(w, v, depth: number, opts, state)
	state.count += 1
	if state.count >= 4096 then
		state.count = 0
		check()
	end
	local t = typeof(v)
	if v == nil then
		w:u8(0xf6)
	elseif t == "boolean" then
		w:u8(if v then 0xf5 else 0xf4)
	elseif t == "number" or t == "integer" then
		writeNumber(w, v, opts.typed)
	elseif t == "string" then
		writeString(w, if utf8.len(v) then 3 else 2, v)
	elseif t == "buffer" then
		writeString(w, 2, buffer.tostring(v))
	elseif t == "table" then
		local kind = kindOf(v)
		if kind == "null" then
			w:u8(0xf6)
		elseif kind == "undefined" then
			w:u8(0xf7)
		elseif kind == "float" then
			writeFloat(w, v.value)
		elseif kind == "bytes" then
			writeString(w, 2, v.value)
		elseif kind == "simple" then
			local n = v.value
			if n < 24 then
				w:u8(0xe0 + n)
			else
				w:u8(0xf8)
				w:u8(n)
			end
		elseif kind == "tag" or kind == "array" or kind == "map" or kind == nil then
			if depth >= opts.maxDepth then
				fail(
					"nested deeper than "
						.. opts.maxDepth
						.. " levels (or a table that holds itself)"
				)
			end
			if kind == "tag" then
				head(w, 6, v.tag // TWO32, v.tag % TWO32)
				encodeValue(w, v.value, depth + 1, opts, state)
			elseif MsgPack.isArray(v, kind) then
				local n = MsgPack.listLength(v, w.limit)
				if not n then
					fail("a list can't have holes or other keys (use Pack.null for nil)")
				end
				head(w, 4, 0, n)
				for i = 1, n do
					encodeValue(w, v[i], depth + 1, opts, state)
				end
			else
				local keys, n = MsgPack.mapKeys(v, w.limit)
				head(w, 5, 0, n)
				for i = 1, n do
					local k = keys[i]
					encodeValue(w, k, depth + 1, opts, state)
					encodeValue(w, v[k], depth + 1, opts, state)
				end
			end
		else
			fail("a MessagePack " .. tostring(kind) .. " has no CBOR form")
		end
	else
		fail("can't encode a value of type " .. t)
	end
end

function Cbor.encode(v, opts, limit: number): string
	local w = Writer.new(limit)
	encodeValue(w, v, 0, opts, { count = 0 })
	return w:result()
end

-- Decoding -------------------------------------------------------------------

local BREAK = {}

-- Reads a head at p. Returns major, additional info, hi, lo and the next position; hi and
-- lo are nil for an indefinite length (additional info 31).
local function readHead(s: string, p: number, n: number)
	if p > n then
		fail("unexpected end of data")
	end
	local b = sbyte(s, p)
	local major, ai = b // 32, b % 32
	p += 1
	if ai < 24 then
		return major, ai, 0, ai, p
	elseif ai == 24 then
		if p > n then
			fail("unexpected end of data")
		end
		return major, ai, 0, sbyte(s, p), p + 1
	elseif ai == 25 then
		if p + 1 > n then
			fail("unexpected end of data")
		end
		local x, y = sbyte(s, p, p + 1)
		return major, ai, 0, x * 256 + y, p + 2
	elseif ai == 26 then
		if p + 3 > n then
			fail("unexpected end of data")
		end
		local x, y, z, q = sbyte(s, p, p + 3)
		return major, ai, 0, ((x * 256 + y) * 256 + z) * 256 + q, p + 4
	elseif ai == 27 then
		if p + 7 > n then
			fail("unexpected end of data")
		end
		local a, b2, c, d, e, f, g, h = sbyte(s, p, p + 7)
		return major,
			ai,
			((a * 256 + b2) * 256 + c) * 256 + d,
			((e * 256 + f) * 256 + g) * 256 + h,
			p + 8
	elseif ai == 31 then
		return major, ai, nil, nil, p
	end
	fail("reserved additional information " .. ai)
	return 0, 0, 0, 0, p
end

local decodeValue

-- a definite length argument as a number, checked against the bytes left
local function length(hi, lo, p: number, n: number, per: number): number
	if hi > 0 or lo * per > n - p + 1 then
		fail("unexpected end of data")
	end
	return lo
end

local function readString(s: string, p: number, n: number, major: number, hi, lo)
	if hi == nil then
		-- indefinite: definite chunks of the same major type until a break
		local parts = {}
		while true do
			if p > n then
				fail("unexpected end of data")
			end
			if sbyte(s, p) == 0xff then
				p += 1
				break
			end
			local m, _, chi, clo
			m, _, chi, clo, p = readHead(s, p, n)
			if m ~= major or chi == nil then
				fail(
					"an indefinite-length string holds something "
						.. "other than a definite string of its type"
				)
			end
			local len = length(chi, clo, p, n, 1)
			local chunk = ssub(s, p, p + len - 1)
			if major == 3 and not utf8.len(chunk) then
				fail("text string isn't valid UTF-8")
			end
			table.insert(parts, chunk)
			p += len
			if #parts % 256 == 0 then
				check()
			end
		end
		return table.concat(parts), p
	end
	local len = length(hi, lo, p, n, 1)
	local str = ssub(s, p, p + len - 1)
	if major == 3 and not utf8.len(str) then
		fail("text string isn't valid UTF-8")
	end
	return str, p + len
end

decodeValue = function(s: string, p: number, n: number, depth: number, opts, state)
	state.count += 1
	if state.count >= 4096 then
		state.count = 0
		check()
	end
	local major, ai, hi, lo
	major, ai, hi, lo, p = readHead(s, p, n)
	local typed = opts.typed
	if major == 0 or major == 1 then
		if hi == nil then
			fail("an integer can't have an indefinite length")
		end
		return Num.join(major == 1, hi, lo, typed), p
	elseif major == 2 or major == 3 then
		local str
		str, p = readString(s, p, n, major, hi, lo)
		if major == 2 and opts.bytes then
			return Values.bytes(str), p
		end
		return str, p
	elseif major == 7 then
		if ai < 20 then
			return Values.simple(ai), p
		elseif ai == 20 then
			return false, p
		elseif ai == 21 then
			return true, p
		elseif ai == 22 then
			return null, p
		elseif ai == 23 then
			return undefined, p
		elseif ai == 24 then
			if lo < 32 then
				fail("simple value " .. lo .. " must use the one-byte form")
			end
			return Values.simple(lo), p
		elseif ai == 25 then
			return Num.fromHalf(lo), p
		elseif ai == 26 then
			return (sunpack(">f", s, p - 4)), p
		elseif ai == 27 then
			return (sunpack(">d", s, p - 8)), p
		end
		return BREAK, p
	end
	if depth >= opts.maxDepth then
		fail("nested deeper than " .. opts.maxDepth .. " levels")
	end
	if major == 6 then
		if hi == nil then
			fail("a tag can't have an indefinite length")
		end
		if hi >= 2097152 then
			fail("tag number over 2^53")
		end
		local v
		v, p = decodeValue(s, p, n, depth + 1, opts, state)
		if v == BREAK then
			fail("unexpected break")
		end
		return Values.tag(hi * TWO32 + lo, v), p
	elseif major == 4 then
		local t = {}
		if hi == nil then
			local i = 0
			while true do
				local v
				v, p = decodeValue(s, p, n, depth + 1, opts, state)
				if v == BREAK then
					break
				end
				i += 1
				t[i] = v
			end
		else
			local len = length(hi, lo, p, n, 1)
			MsgPack.claim(state, len, n)
			t = table.create(len)
			for i = 1, len do
				local v
				v, p = decodeValue(s, p, n, depth + 1, opts, state)
				if v == BREAK then
					fail("unexpected break")
				end
				t[i] = v
			end
		end
		return Values.array(t), p
	end
	-- major 5: a map
	local t, keys = {}, {}
	local count = if hi == nil then math.huge else length(hi, lo, p, n, 2)
	local i = 0
	while i < count do
		local k
		k, p = decodeValue(s, p, n, depth + 1, opts, state)
		if k == BREAK then
			if hi == nil then
				break
			end
			fail("unexpected break")
		end
		if k ~= k then
			fail("a map key is NaN")
		end
		if rawget(t, k) ~= nil then
			fail("a map has the key " .. tostring(k) .. " twice")
		end
		local v
		v, p = decodeValue(s, p, n, depth + 1, opts, state)
		if v == BREAK then
			fail("unexpected break")
		end
		i += 1
		keys[i] = k
		t[k] = v
	end
	return Values.map(t, keys), p
end

function Cbor.decode(s: string, opts)
	local v, p = decodeValue(s, 1, #s, 0, opts, { count = 0, claimed = 0 })
	if v == BREAK then
		fail("unexpected break")
	end
	if p <= #s then
		fail(string.format("%d bytes after the end of the value", #s - p + 1))
	end
	return v
end

return Cbor
