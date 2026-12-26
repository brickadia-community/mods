--!nonstrict
-- MessagePack (https://github.com/msgpack/msgpack/blob/master/spec.md), with the timestamp
-- extension. Integers and floats are written in their shortest exact form.
--
-- Options (encode and decode):
--   typed  numbers are always floats and the game's integers always integers, so a round
--          trip keeps the difference; decoding gives integer values for MessagePack integers
--   game   Vector3, Rotator, Quat, Color and ByteColor as extension types 1 to 5

local Slice = require("./slice")
local Num = require("./num")
local Values = require("./values")
local Writer = require("./writer")

local fail, check = Slice.fail, Slice.check
local kindOf, null = Values.kindOf, Values.null
local sbyte, ssub, sunpack, spack = string.byte, string.sub, string.unpack, string.pack

local MsgPack = {}

local TWO32 = 4294967296

-- the game value types and their extension numbers
local GAME_EXT = { Vector3 = 1, Rotator = 2, Quat = 3, Color = 4, ByteColor = 5 }

local function gameData(v, t: string): string
	if t == "Vector3" then
		return spack(">ddd", v.x, v.y, v.z)
	elseif t == "Rotator" then
		return spack(">ddd", v.pitch, v.yaw, v.roll)
	elseif t == "Quat" then
		return spack(">dddd", v.x, v.y, v.z, v.w)
	elseif t == "Color" then
		return spack(">dddd", v.r, v.g, v.b, v.a)
	end
	return spack("BBBB", v.r, v.g, v.b, v.a)
end

local function gameValue(kind: number, data: string)
	local n = #data
	if kind == 1 and n == 24 then
		local x, y, z = sunpack(">ddd", data)
		return Vector3(x, y, z)
	elseif kind == 2 and n == 24 then
		local p, y, r = sunpack(">ddd", data)
		return Rotator(p, y, r)
	elseif kind == 3 and n == 32 then
		local x, y, z, w = sunpack(">dddd", data)
		return Quat(x, y, z, w)
	elseif kind == 4 and n == 32 then
		local r, g, b, a = sunpack(">dddd", data)
		return Color(r, g, b, a)
	elseif kind == 5 and n == 4 then
		local r, g, b, a = sunpack("BBBB", data)
		return ByteColor(r, g, b, a)
	end
	fail("extension type " .. kind .. " with " .. n .. " bytes isn't a game value")
	return nil
end
MsgPack.gameValue = gameValue
MsgPack.GAME_EXT = GAME_EXT

-- Map keys in a fixed order: numbers, then strings, then booleans.
local RANK = { number = 1, integer = 1, string = 2, boolean = 3 }
local function keyLess(a, b): boolean
	local ta, tb = typeof(a), typeof(b)
	local ra, rb = RANK[ta], RANK[tb]
	if ra ~= rb then
		return ra < rb
	end
	if ra == 1 then
		local x = if ta == "integer" then integer.tonumber(a) else a
		local y = if tb == "integer" then integer.tonumber(b) else b
		if x ~= y then
			return x < y
		end
		return ta == "integer" and tb ~= "integer"
	elseif ra == 3 then
		return a == false and b == true
	end
	return a < b
end

-- The keys of a map in writing order. Raises for key types the order can't place, and
-- for more keys than the output limit has room for (each entry takes at least 2 bytes).
local function mapKeys(t, limit: number)
	local order = Values.mapKeys(t)
	local out, n = {}, 0
	local seen = nil
	if order then
		seen = {}
		for _, k in order do
			if rawget(t, k) ~= nil and not seen[k] then
				seen[k] = true
				n += 1
				out[n] = k
			end
			if n * 2 > limit then
				fail("output is over " .. limit .. " bytes")
			end
		end
	end
	-- strings on their own, which sort much faster in their usual order
	local strings, rest = {}, {}
	for k in t do
		if not (seen and seen[k]) then
			local rank = RANK[typeof(k)]
			if rank == nil then
				fail("map keys must be strings, numbers or booleans, not " .. typeof(k))
			end
			table.insert(if rank == 2 then strings else rest, k)
			if (n + #rest + #strings) * 2 > limit then
				fail("output is over " .. limit .. " bytes")
			end
		end
	end
	check()
	table.sort(strings)
	check()
	table.sort(rest, keyLess)
	local added = false
	for _, k in rest do
		if RANK[typeof(k)] == 3 and not added then
			table.move(strings, 1, #strings, n + 1, out)
			n += #strings
			added = true
		end
		n += 1
		out[n] = k
	end
	if not added then
		table.move(strings, 1, #strings, n + 1, out)
		n += #strings
	end
	return out, n
end
MsgPack.mapKeys = mapKeys

-- The length of a list with no holes and no other keys, or nil when t isn't a list.
-- Raises for more items than the output limit has room for.
local function listLength(t, limit: number): number?
	local n = #t
	if n > limit then
		fail("output is over " .. limit .. " bytes")
	end
	local count = 0
	for _ in t do
		count += 1
		if count > n then
			return nil
		end
	end
	if count == n then
		return n
	end
	return nil
end
MsgPack.listLength = listLength

local function isArray(t, kind): boolean
	if kind == "array" then
		return true
	elseif kind == "map" then
		return false
	end
	return next(t) == nil or rawget(t, 1) ~= nil
end
MsgPack.isArray = isArray

local function writeInt(w, v)
	local neg, hi, lo = Num.split(v)
	if not neg then
		if hi == 0 then
			if lo < 128 then
				w:u8(lo)
			elseif lo < 256 then
				w:u8(0xcc)
				w:u8(lo)
			elseif lo < 65536 then
				w:u8(0xcd)
				w:u16(lo)
			else
				w:u8(0xce)
				w:u32(lo)
			end
		else
			w:u8(0xcf)
			w:u32(hi)
			w:u32(lo)
		end
		return
	end
	-- negative: lo is -1 - v
	if hi == 0 and lo < 32 then
		w:u8(0xff - lo)
	elseif hi == 0 and lo < 128 then
		w:u8(0xd0)
		w:u8(255 - lo)
	elseif hi == 0 and lo < 32768 then
		w:u8(0xd1)
		w:u16(65535 - lo)
	elseif hi == 0 and lo < 2147483648 then
		w:u8(0xd2)
		w:u32(TWO32 - 1 - lo)
	elseif hi < 2147483648 then
		w:u8(0xd3)
		w:u32(TWO32 - 1 - hi)
		w:u32(TWO32 - 1 - lo)
	else
		fail("integer below -2^63 can't be written as a MessagePack integer")
	end
end

local function writeFloat(w, x: number)
	if Num.fitsFloat32(x) then
		w:u8(0xca)
		w:pack(">f", x)
	else
		w:u8(0xcb)
		w:pack(">d", x)
	end
end

local function writeNumber(w, v, typed: boolean)
	if typeof(v) == "integer" then
		writeInt(w, v)
	elseif typed or not Num.isWhole(v) or v < -9223372036854775808 then
		writeFloat(w, v)
	else
		writeInt(w, v)
	end
end

-- fix: the one-byte form's base (0x90 arrays, 0x80 maps); wide: the 16-bit form's byte
local function writeHeader(w, fix: number, wide: number, n: number)
	if n <= 15 then
		w:u8(fix + n)
	elseif n < 65536 then
		w:u8(wide)
		w:u16(n)
	else
		w:u8(wide + 1)
		w:u32(n)
	end
end

local function writeStr(w, s: string)
	local n = #s
	if n < 32 then
		w:u8(0xa0 + n)
	elseif n < 256 then
		w:u8(0xd9)
		w:u8(n)
	elseif n < 65536 then
		w:u8(0xda)
		w:u16(n)
	else
		w:u8(0xdb)
		w:u32(n)
	end
	w:str(s)
end

local function writeBin(w, s: string)
	local n = #s
	if n < 256 then
		w:u8(0xc4)
		w:u8(n)
	elseif n < 65536 then
		w:u8(0xc5)
		w:u16(n)
	else
		w:u8(0xc6)
		w:u32(n)
	end
	w:str(s)
end

local FIXEXT = { [1] = 0xd4, [2] = 0xd5, [4] = 0xd6, [8] = 0xd7, [16] = 0xd8 }

local function writeExt(w, kind: number, data: string)
	local n = #data
	local fixed = FIXEXT[n]
	if fixed then
		w:u8(fixed)
	elseif n < 256 then
		w:u8(0xc7)
		w:u8(n)
	elseif n < 65536 then
		w:u8(0xc8)
		w:u16(n)
	else
		w:u8(0xc9)
		w:u32(n)
	end
	w:u8(kind % 256)
	w:str(data)
end

local function encodeValue(w, v, depth: number, opts, state)
	state.count += 1
	if state.count >= 4096 then
		state.count = 0
		check()
	end
	local t = typeof(v)
	if v == nil then
		w:u8(0xc0)
	elseif t == "boolean" then
		w:u8(if v then 0xc3 else 0xc2)
	elseif t == "number" or t == "integer" then
		writeNumber(w, v, opts.typed)
	elseif t == "string" then
		if utf8.len(v) then
			writeStr(w, v)
		else
			writeBin(w, v)
		end
	elseif t == "buffer" then
		writeBin(w, buffer.tostring(v))
	elseif t == "table" then
		local kind = kindOf(v)
		if kind == "null" then
			w:u8(0xc0)
		elseif kind == "float" then
			writeFloat(w, v.value)
		elseif kind == "bytes" then
			writeBin(w, v.value)
		elseif kind == "ext" then
			writeExt(w, v.type, v.data)
		elseif kind == "tag" or kind == "simple" or kind == "undefined" then
			fail("a CBOR " .. kind .. " has no MessagePack form")
		elseif kind ~= nil and kind ~= "array" and kind ~= "map" then
			fail("can't encode a value tagged " .. tostring(kind))
		else
			if depth >= opts.maxDepth then
				fail(
					"nested deeper than "
						.. opts.maxDepth
						.. " levels (or a table that holds itself)"
				)
			end
			if isArray(v, kind) then
				local n = listLength(v, w.limit)
				if not n then
					fail("a list can't have holes or other keys (use Pack.null for nil)")
				end
				writeHeader(w, 0x90, 0xdc, n)
				for i = 1, n do
					encodeValue(w, v[i], depth + 1, opts, state)
				end
			else
				local keys, n = mapKeys(v, w.limit)
				writeHeader(w, 0x80, 0xde, n)
				for i = 1, n do
					local k = keys[i]
					encodeValue(w, k, depth + 1, opts, state)
					encodeValue(w, v[k], depth + 1, opts, state)
				end
			end
		end
	elseif opts.game and GAME_EXT[t] then
		writeExt(w, GAME_EXT[t], gameData(v, t))
	else
		fail(
			"can't encode a value of type "
				.. t
				.. (if GAME_EXT[t] then " without the game option" else "")
		)
	end
end

function MsgPack.encode(v, opts, limit: number): string
	local w = Writer.new(limit)
	encodeValue(w, v, 0, opts, { count = 0 })
	return w:result()
end

-- Decoding -------------------------------------------------------------------

-- big-endian unsigned integers at p, for decodeValue (which moves p past them)
local function readU8(s: string, p: number, n: number): number
	if p > n then
		fail("unexpected end of data")
	end
	return sbyte(s, p)
end

local function readU16(s: string, p: number, n: number): number
	if p + 1 > n then
		fail("unexpected end of data")
	end
	local x, y = sbyte(s, p, p + 1)
	return x * 256 + y
end

local function readU32(s: string, p: number, n: number): number
	if p + 3 > n then
		fail("unexpected end of data")
	end
	local x, y, z, q = sbyte(s, p, p + 3)
	return ((x * 256 + y) * 256 + z) * 256 + q
end

-- Counts bytes that a header says its elements need at least. Each element has bytes of its
-- own, so in valid data all headers together claim no more than its n bytes. Without this,
-- nested headers could each claim the rest of the data, and a short text could reserve
-- gigabytes of table slots.
function MsgPack.claim(state, bytes: number, n: number)
	state.claimed += bytes
	if state.claimed > n then
		fail("unexpected end of data")
	end
end
local claim = MsgPack.claim

local function decodeValue(s: string, p: number, n: number, depth: number, opts, state)
	if p > n then
		fail("unexpected end of data")
	end
	state.count += 1
	if state.count >= 4096 then
		state.count = 0
		check()
	end
	local b = sbyte(s, p)
	p += 1
	local typed = opts.typed
	if b < 0x80 then
		return if typed then integer.create(b) else b, p
	elseif b >= 0xe0 then
		local v = b - 256
		return if typed then integer.create(v) else v, p
	end
	local len, what
	if b <= 0x8f then
		len, what = b - 0x80, "map"
	elseif b <= 0x9f then
		len, what = b - 0x90, "array"
	elseif b <= 0xbf then
		len, what = b - 0xa0, "str"
	elseif b == 0xc0 then
		return null, p
	elseif b == 0xc1 then
		fail("byte 0xc1 is never used in MessagePack")
	elseif b == 0xc2 then
		return false, p
	elseif b == 0xc3 then
		return true, p
	else
		if b == 0xc4 then
			len, what = readU8(s, p, n), "bin"
			p += 1
		elseif b == 0xc5 then
			len, what = readU16(s, p, n), "bin"
			p += 2
		elseif b == 0xc6 then
			len, what = readU32(s, p, n), "bin"
			p += 4
		elseif b == 0xc7 then
			len, what = readU8(s, p, n), "ext"
			p += 1
		elseif b == 0xc8 then
			len, what = readU16(s, p, n), "ext"
			p += 2
		elseif b == 0xc9 then
			len, what = readU32(s, p, n), "ext"
			p += 4
		elseif b == 0xca then
			if p + 3 > n then
				fail("unexpected end of data")
			end
			local x = sunpack(">f", s, p)
			return x, p + 4
		elseif b == 0xcb then
			if p + 7 > n then
				fail("unexpected end of data")
			end
			local x = sunpack(">d", s, p)
			return x, p + 8
		elseif b == 0xcc then
			local v = readU8(s, p, n)
			p += 1
			return if typed then integer.create(v) else v, p
		elseif b == 0xcd then
			local v = readU16(s, p, n)
			p += 2
			return if typed then integer.create(v) else v, p
		elseif b == 0xce then
			local v = readU32(s, p, n)
			p += 4
			return if typed then integer.create(v) else v, p
		elseif b == 0xcf then
			local hi = readU32(s, p, n)
			p += 4
			return Num.join(false, hi, readU32(s, p, n), typed), p + 4
		elseif b == 0xd0 then
			local v = readU8(s, p, n)
			p += 1
			v = if v >= 128 then v - 256 else v
			return if typed then integer.create(v) else v, p
		elseif b == 0xd1 then
			local v = readU16(s, p, n)
			p += 2
			v = if v >= 32768 then v - 65536 else v
			return if typed then integer.create(v) else v, p
		elseif b == 0xd2 then
			local v = readU32(s, p, n)
			p += 4
			v = if v >= 2147483648 then v - TWO32 else v
			return if typed then integer.create(v) else v, p
		elseif b == 0xd3 then
			local hi = readU32(s, p, n)
			p += 4
			return Num.signed(hi, readU32(s, p, n), typed), p + 4
		elseif b >= 0xd4 and b <= 0xd8 then
			len, what = 2 ^ (b - 0xd4), "ext"
		elseif b == 0xd9 then
			len, what = readU8(s, p, n), "str"
			p += 1
		elseif b == 0xda then
			len, what = readU16(s, p, n), "str"
			p += 2
		elseif b == 0xdb then
			len, what = readU32(s, p, n), "str"
			p += 4
		elseif b == 0xdc then
			len, what = readU16(s, p, n), "array"
			p += 2
		elseif b == 0xdd then
			len, what = readU32(s, p, n), "array"
			p += 4
		elseif b == 0xde then
			len, what = readU16(s, p, n), "map"
			p += 2
		else
			len, what = readU32(s, p, n), "map"
			p += 4
		end
	end
	local left = n - p + 1
	if what == "str" or what == "bin" then
		if len > left then
			fail("unexpected end of data")
		end
		return ssub(s, p, p + len - 1), p + len
	elseif what == "ext" then
		if len + 1 > left then
			fail("unexpected end of data")
		end
		local kind = sbyte(s, p)
		if kind >= 128 then
			kind -= 256
		end
		local data = ssub(s, p + 1, p + len)
		p += len + 1
		if opts.game and kind >= 1 and kind <= 5 then
			return gameValue(kind, data), p
		end
		return Values.ext(kind, data), p
	end
	if depth >= opts.maxDepth then
		fail("nested deeper than " .. opts.maxDepth .. " levels")
	end
	if what == "array" then
		if len > left then
			fail("unexpected end of data")
		end
		claim(state, len, n)
		local t = table.create(len)
		for i = 1, len do
			t[i], p = decodeValue(s, p, n, depth + 1, opts, state)
		end
		return Values.array(t), p
	end
	if len * 2 > left then
		fail("unexpected end of data")
	end
	claim(state, len * 2, n)
	local t = {}
	local keys = table.create(len)
	for i = 1, len do
		local k
		k, p = decodeValue(s, p, n, depth + 1, opts, state)
		if k ~= k then
			fail("a map key is NaN")
		end
		if rawget(t, k) ~= nil then
			fail("a map has the key " .. tostring(k) .. " twice")
		end
		keys[i] = k
		t[k], p = decodeValue(s, p, n, depth + 1, opts, state)
	end
	return Values.map(t, keys), p
end

function MsgPack.decode(s: string, opts)
	local v, p = decodeValue(s, 1, #s, 0, opts, { count = 0, claimed = 0 })
	if p <= #s then
		fail(string.format("%d bytes after the end of the value", #s - p + 1))
	end
	return v
end

-- Timestamps (extension type -1) ----------------------------------------------

function MsgPack.timestamp(seconds, nanoseconds)
	nanoseconds = nanoseconds or 0
	local sec = Values.plain(seconds)
	local nsec = Values.plain(nanoseconds)
	if typeof(sec) ~= "number" or sec % 1 ~= 0 or math.abs(sec) >= 2 ^ 63 then
		error("Pack.msgpack.timestamp: seconds must be a whole number", 2)
	end
	if typeof(nsec) ~= "number" or nsec % 1 ~= 0 or nsec < 0 or nsec > 999999999 then
		error("Pack.msgpack.timestamp: nanoseconds must be a whole number from 0 to 999999999", 2)
	end
	if sec >= 0 and sec < 17179869184 then
		if nsec == 0 and sec < TWO32 then
			return Values.ext(-1, spack(">I4", sec))
		end
		local hi = nsec * 4 + sec // TWO32
		return Values.ext(-1, spack(">I4I4", hi, sec % TWO32))
	end
	local neg, hi, lo = Num.split(sec)
	if neg then
		hi, lo = TWO32 - 1 - hi, TWO32 - 1 - lo
	end
	return Values.ext(-1, spack(">I4I4I4", nsec, hi, lo))
end

-- The seconds and nanoseconds of a timestamp extension, or nil and the reason.
function MsgPack.readTimestamp(ext): (number?, any)
	if kindOf(ext) ~= "ext" or ext.type ~= -1 then
		return nil, "not a timestamp extension (type -1)"
	end
	local d = ext.data
	if #d == 4 then
		return (sunpack(">I4", d)), 0
	elseif #d == 8 then
		local hi, lo = sunpack(">I4I4", d)
		local nsec = hi // 4
		if nsec > 999999999 then
			return nil, "nanoseconds over 999999999"
		end
		return (hi % 4) * TWO32 + lo, nsec
	elseif #d == 12 then
		local nsec, hi, lo = sunpack(">I4I4I4", d)
		if nsec > 999999999 then
			return nil, "nanoseconds over 999999999"
		end
		return Values.plain(Num.signed(hi, lo)), nsec
	end
	return nil, "a timestamp has 4, 8 or 12 bytes"
end

return MsgPack
