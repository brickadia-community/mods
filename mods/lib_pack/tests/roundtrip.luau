--!nonstrict
-- Seeded random round trips through every lib_pack codec. Case i is made from (SEED, i)
-- alone, so any range of cases can run in its own eval and a failure names a case that
-- can be run again by itself.
--
--   local run = require("./roundtrip")
--   print(run(Pack, 1, 2000))   -- cases 1 to 2000
--
-- Each case checks that decoding the encoding gives the value back (Pack.equal) and that
-- encoding that again gives the same bytes. Cases by number:
--   msgpack, typed with game values   i % 10 == 0, 1
--   msgpack, plain                    i % 10 == 2, 3
--   CBOR, typed with byte strings     i % 10 == 4
--   CBOR, plain                       i % 10 == 5
--   Z85                               i % 10 == 6
--   raw, zlib and gzip at a random level, every fifth one as a Pack.job   i % 10 == 7, 8
--   compressText or packText, base64 or Z85                                i % 10 == 9

local Test = require("@lib_helpers/server/test")

local SEED = 20261215
local TWO32 = 4294967296

local WORDS = {
	"a",
	"red",
	"blue",
	"team",
	"ExamplePlayer",
	"score",
	"brick",
	"wire",
	"zone",
	"x",
	"é",
	"日本",
	"🙂",
}

-- data for the compressors: text, random bytes, runs, and mixes of them
local function flateData(r): string
	local kind = r.int(1, 5)
	local n = if r.chance(0.3) then r.int(0, 64) else r.int(65, 20000)
	if kind == 1 then
		return r.text(n, WORDS)
	elseif kind == 2 then
		return r.bytes(n)
	elseif kind == 3 then
		return string.rep(r.bytes(r.int(1, 300)), r.int(1, 80))
	elseif kind == 4 then
		return string.rep(string.char(r.int(0, 255)), n)
	end
	local parts = {}
	for _ = 1, r.int(1, 12) do
		table.insert(
			parts,
			if r.chance(0.5) then r.text(r.int(1, 2000), WORDS) else r.bytes(r.int(1, 500))
		)
	end
	return table.concat(parts)
end

local function bigInteger(r)
	-- a signed 64-bit value from two random halves
	local hi = integer.create(r.u32() - 2147483648)
	return integer.add(integer.mul(hi, integer.create(TWO32)), integer.create(r.u32()))
end

-- A random value for one codec mode. mode fields: typed, game (msgpack), cbor, bytes.
local function value(P, r, depth: number, mode)
	local roll = r.int(1, if depth < 4 then 24 else 16)
	if roll == 1 then
		return P.null
	elseif roll == 2 then
		return r.chance(0.5)
	elseif roll == 3 then
		return r.int(-40, 300)
	elseif roll == 4 then
		return r.int(-2 ^ 40, 2 ^ 40)
	elseif roll == 5 then
		return (r.u32() * 2097152 + r.u32() % 2097152) * (if r.chance(0.5) then 1 else -1)
	elseif roll == 6 then
		return bigInteger(r)
	elseif roll == 7 then
		return (r.u32() - 2147483648) / r.pick({ 1, 2, 3, 7, 1024, 1e6, 1e-6, 3.5e300 })
	elseif roll == 8 then
		return r.pick({
			0.5,
			-0.0,
			1 / 0,
			-1 / 0,
			0 / 0,
			65504,
			1e-310,
			2 ^ 53,
			-2 ^ 63,
			2 ^ 64,
			1.1,
		})
	elseif roll == 9 then
		return if mode.typed then P.float(r.int(-1000, 1000)) else r.int(-1000, 1000) + 0.25
	elseif roll == 10 then
		return r.text(r.int(0, 40), WORDS)
	elseif roll == 11 then
		local n = r.pick({ 0, 31, 32, 255, 256, r.int(0, 600), if depth == 0 then 70000 else 1000 })
		return r.text(n, WORDS)
	elseif roll == 12 then
		-- invalid UTF-8: MessagePack writes bin and reads a string back; CBOR in bytes mode
		-- needs it tagged as bytes to compare
		local s = "\xff" .. r.bytes(r.int(0, 40))
		if mode.cbor and mode.bytes then
			return P.bytes(s)
		end
		return s
	elseif roll == 13 then
		if mode.cbor then
			return if mode.bytes
				then P.bytes(r.bytes(r.int(0, 300)))
				else P.cbor.simple(r.pick({ 0, 19, 32, 255 }))
		end
		local kind = r.int(-128, 127)
		if mode.game and kind >= 1 and kind <= 5 then
			kind = 6
		end
		if kind == -1 then
			return P.msgpack.timestamp(r.u32(), r.int(0, 999999999))
		end
		return P.ext(kind, r.bytes(r.pick({ 0, 1, 2, 3, 4, 8, 16, 17, 255, 256, r.int(0, 100) })))
	elseif roll == 14 then
		if mode.cbor then
			return r.pick({
				P.cbor.undefined,
				P.cbor.tag(r.pick({ 0, 1, 24, 1000, 2 ^ 40 }), r.text(5, WORDS)),
			})
		end
		if mode.game then
			local k = r.int(1, 5)
			local function f()
				return (r.u32() - 2147483648) / 256
			end
			if k == 1 then
				return Vector3(f(), f(), f())
			elseif k == 2 then
				return Rotator(f(), f(), f())
			elseif k == 3 then
				return Quat(f(), f(), f(), f())
			elseif k == 4 then
				return Color(f(), f(), f(), f())
			end
			return ByteColor(r.int(0, 255), r.int(0, 255), r.int(0, 255), r.int(0, 255))
		end
		return r.int(0, 2 ^ 32)
	elseif roll <= 16 then
		return ""
	elseif roll <= 20 then
		local n = r.pick({ 0, 1, 3, 15, 16, r.int(0, 8) })
		local t = table.create(n)
		for k = 1, n do
			t[k] = value(P, r, depth + 1, mode)
		end
		return if n == 0 or r.chance(0.5) then P.array(t) else t
	end
	local n = r.pick({ 0, 1, 2, 15, 16, r.int(0, 8) })
	local t, keys = {}, {}
	for _ = 1, n do
		local kroll = r.int(1, 4)
		local k
		if kroll == 1 then
			k = r.int(-50, 50)
		elseif kroll == 2 and not mode.typed then
			k = r.int(-1000, 1000) + 0.5
		elseif kroll == 3 then
			k = r.chance(0.5)
		else
			k = r.text(r.int(0, 8), WORDS)
		end
		if t[k] == nil then
			t[k] = value(P, r, depth + 1, mode)
			table.insert(keys, k)
		end
	end
	if r.chance(0.5) then
		return P.map(t, keys)
	end
	if next(t) == nil or t[1] ~= nil then
		-- a plain table with a [1] is a list
		return P.map(t)
	end
	return t
end

-- whether v holds a game value (compared by its bytes alone)
local function hasGame(v): boolean
	local t = typeof(v)
	if t == "Vector3" or t == "Rotator" or t == "Quat" or t == "Color" or t == "ByteColor" then
		return true
	end
	if t == "table" then
		for k, x in v do
			if hasGame(x) then
				return true
			end
		end
	end
	return false
end

return function(P, from: number, to: number): string
	local tally = Test.checks(15)
	local counts = { msgpack = 0, cbor = 0, z85 = 0, flate = 0, text = 0 }
	local function check(group: string, i: number, ok: boolean, why: string?)
		counts[group] += 1
		tally.check(`case {i} {group}`, ok, why or "differs")
	end
	local MODES = {
		{ codec = P.msgpack, opts = { typed = true, game = true }, typed = true, game = true },
		{ codec = P.msgpack, opts = nil },
		{
			codec = P.cbor,
			opts = { typed = true, bytes = true },
			typed = true,
			cbor = true,
			bytes = true,
		},
		{ codec = P.cbor, opts = nil, cbor = true },
	}
	local FLATE = {
		{ P.deflate, P.inflate },
		{ P.zlib.compress, P.zlib.decompress },
		{ P.gzip.compress, P.gzip.decompress },
	}
	for i = from, to do
		local r = Test.seeded(SEED, i)
		local slot = i % 10
		if slot <= 5 then
			local mode =
				MODES[if slot <= 1 then 1 elseif slot <= 3 then 2 elseif slot == 4 then 3 else 4]
			local group = if mode.cbor then "cbor" else "msgpack"
			local v = value(P, r, 0, mode)
			local enc, err = mode.codec.encode(v, mode.opts)
			if not enc then
				check(group, i, false, "encode: " .. tostring(err))
			else
				local back, err2 = mode.codec.decode(enc, mode.opts)
				if back == nil then
					check(
						group,
						i,
						false,
						"decode: " .. tostring(err2) .. " of " .. Test.hex(enc, 40)
					)
				else
					local again = mode.codec.encode(back, mode.opts)
					local same = hasGame(v) or P.equal(back, v)
					check(
						group,
						i,
						same and again == enc,
						if same
							then "re-encoded " .. Test.hex(again or "", 40) .. " vs " .. Test.hex(
								enc,
								40
							)
							else "value differs, bytes " .. Test.hex(enc, 40)
					)
				end
			end
		elseif slot == 6 then
			local s = r.bytes(4 * r.int(0, 300))
			local t = P.z85.encode(s)
			check("z85", i, t ~= nil and #t == #s * 5 // 4 and P.z85.decode(t) == s)
		elseif slot <= 8 then
			local s = flateData(r)
			local f = FLATE[r.int(1, 3)]
			local lv = r.int(0, 9)
			local z, err
			if i % 50 == 7 then
				local job = P.job(f[1], s, lv)
				while not job:step(0.001) do
				end
				z, err = job.result, job.error
			else
				z, err = f[1](s, lv)
			end
			if not z then
				check("flate", i, false, "compress: " .. tostring(err))
			else
				local back, err2 = f[2](z)
				local auto = if f[1] == P.deflate then back else P.decompress(z)
				check("flate", i, back == s and auto == s, "decompress: " .. tostring(err2))
			end
		else
			local z85 = r.chance(0.5)
			local lv = r.int(0, 9)
			if r.chance(0.5) then
				local s = r.text(r.int(0, 5000), WORDS)
				local t, err = P.compressText(s, lv, z85)
				check("text", i, t ~= nil and P.decompressText(t) == s, tostring(err))
			else
				local mode = MODES[1]
				local v = value(P, r, 1, mode)
				local t, err = P.packText(v, lv, z85)
				local back = t and P.unpackText(t)
				local again = back ~= nil and P.packText(back, lv, z85)
				check(
					"text",
					i,
					back ~= nil and again == t and (hasGame(v) or P.equal(back, v)),
					tostring(err)
				)
			end
		end
	end
	return string.format(
		"[lib_pack] roundtrip %d-%d: %d passed, %d failed (msgpack %d, "
			.. "cbor %d, z85 %d, flate %d, text %d)\n",
		from,
		to,
		tally.passed,
		tally.failed,
		counts.msgpack,
		counts.cbor,
		counts.z85,
		counts.flate,
		counts.text
	) .. table.concat(tally.notes, "\n")
end
