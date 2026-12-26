--!nonstrict
-- Hand-written checks of lib_pack's edges: limits, zip bombs, malformed data, wrong
-- arguments and jobs. Helpers.test("lib_pack") runs them.

local P = require("../api")

return function(T)
	local check = T.check
	-- a call that returns nil and a reason containing want
	local function refuses(name: string, want: string, fn, ...)
		local r = table.pack(pcall(fn, ...))
		if not r[1] then
			check(name, false, "raised " .. tostring(r[2]))
		else
			check(
				name,
				r[2] == nil and type(r[3]) == "string" and string.find(r[3], want, 1, true) ~= nil,
				tostring(r[2]) .. " / " .. tostring(r[3])
			)
		end
	end
	-- a call that raises an error containing want
	local function raises(name: string, want: string, fn, ...)
		local ok, err = pcall(fn, ...)
		check(
			name,
			not ok and string.find(tostring(err), want, 1, true) ~= nil,
			if ok then "did not raise" else err
		)
	end
	local function hex(h: string): string
		return (string.gsub(h, "%x%x", function(x)
			return string.char(tonumber(x, 16))
		end))
	end
	-- Steps job until it ends, each step in a describe of its own, so a run spread over
	-- ticks can wait between them. A step that raises counts as a failure and ends it.
	local function stepAll(name: string, job, seconds: number)
		local done, ran = false, true
		while ran and not done do
			ran = false
			T.describe(name, function()
				done = job:step(seconds)
				ran = true
			end)
		end
	end

	-- DEFLATE, zlib and gzip ---------------------------------------------------------
	local text = string.rep("ExamplePlayer joined the game. ", 200)
	for _, f in
		{
			{ P.deflate, P.inflate },
			{ P.zlib.compress, P.zlib.decompress },
			{ P.gzip.compress, P.gzip.decompress },
		}
	do
		for lv = 0, 9 do
			check("round trip level " .. lv, f[2](f[1](text, lv)) == text)
		end
	end
	check("empty input", P.zlib.decompress(P.zlib.compress("")) == "")
	check("buffer input", P.zlib.decompress(P.zlib.compress(buffer.fromstring("abc"))) == "abc")
	check("zlib header", string.sub(P.zlib.compress("x", 6), 1, 2) == "\x78\x9c")
	check("gzip header", string.sub(P.gzip.compress("x"), 1, 3) == "\x1f\x8b\x08")
	check("auto zlib", P.decompress(P.zlib.compress(text)) == text)
	check("auto gzip", P.decompress(P.gzip.compress(text)) == text)
	check(
		"python zlib stream",
		P.zlib.decompress(hex("789ccb48cdc9c95728cf2fca4901001a0b045d")) == "hello world"
	)
	check("fixed block", P.inflate(hex("cb48cdc9c95728cf2fca490100")) == "hello world")
	check("gzip padding", P.gzip.decompress(P.gzip.compress("pad") .. "\0\0\0") == "pad")
	check(
		"gzip two members",
		P.gzip.decompress(P.gzip.compress("ab") .. P.gzip.compress("cd")) == "abcd"
	)

	-- a zip bomb: 1 MiB of zeros is about 1 KB of zlib data
	local bombJob = P.job(P.zlib.compress, string.rep("\0", P.MAX_JOB_BYTES), 9)
	stepAll("bomb job", bombJob, 0.01)
	local bomb = bombJob.result
	check("bomb is small", bomb ~= nil and #bomb < 2000, bomb and #bomb)
	refuses(
		"bomb over MAX_BYTES",
		"output is over " .. P.MAX_BYTES .. " bytes",
		P.zlib.decompress,
		bomb
	)
	refuses("bomb over maxBytes", "output is over 1000 bytes", P.zlib.decompress, bomb, 1000)
	refuses("bomb text", "output is over 5000 bytes", P.decompressText, P.base64.encode(bomb), 5000)
	local job = P.job(P.zlib.decompress, bomb)
	stepAll("bomb in a job", job, 0.004)
	check("bomb in a job", job.result and #job.result == P.MAX_JOB_BYTES, job.error)

	refuses(
		"trailing bytes",
		"1 bytes after the end of the zlib stream",
		P.zlib.decompress,
		P.zlib.compress("abc") .. "x"
	)
	refuses(
		"raw trailing bytes",
		"1 bytes after the end of the deflate stream",
		P.inflate,
		P.deflate("abc") .. "x"
	)
	refuses(
		"bad check",
		"incorrect data check",
		P.zlib.decompress,
		string.sub(P.zlib.compress("abc"), 1, -2) .. "\0"
	)
	refuses("bad header", "incorrect header check", P.zlib.decompress, "\x78\x00\x00")
	refuses("dictionary", "preset dictionary", P.zlib.decompress, hex("78bb00000000"))
	refuses("truncated", "unexpected end of data", P.inflate, string.sub(P.deflate(text), 1, 20))
	refuses("block type 3", "invalid block type", P.inflate, "\x07")
	refuses("too far back", "invalid distance too far back", P.inflate, hex("030200"))
	refuses(
		"gzip crc",
		"incorrect data check",
		P.gzip.decompress,
		(string.gsub(P.gzip.compress("abc"), ".....$", "\0\0\0\0\3"))
	)
	refuses(
		"not gzip",
		"not gzip data (wrong magic bytes)",
		P.gzip.decompress,
		"PK\3\4" .. string.rep("\0", 20)
	)
	refuses("empty gzip", "unexpected end of data", P.gzip.decompress, "")
	refuses(
		"input over MAX_BYTES",
		"in a task the limit is Pack.MAX_JOB_BYTES",
		P.zlib.compress,
		string.rep("a", P.MAX_BYTES + 1)
	)
	refuses(
		"maxBytes over limit",
		"maxBytes 300000 is over Pack.MAX_BYTES",
		P.zlib.decompress,
		bomb,
		300000
	)
	raises(
		"level 10",
		"Pack.zlib.compress: level must be a whole number from 0 to 9",
		P.zlib.compress,
		"x",
		10
	)
	raises("level 1.5", "level must be a whole number", P.deflate, "x", 1.5)
	raises(
		"number input",
		"Pack.gzip.compress: expected a string or a buffer, got number",
		P.gzip.compress,
		5
	)
	raises("negative maxBytes", "maxBytes must be a whole number", P.inflate, "", -1)

	-- MessagePack ------------------------------------------------------------------
	local mp = P.msgpack
	check("mp nil", mp.encode(nil) == "\xc0")
	check("mp null in a list", mp.encode({ 1, P.null, 3 }) == "\x93\x01\xc0\x03")
	check(
		"mp shortest int",
		mp.encode(255) == "\xcc\xff" and mp.encode(-32) == "\xe0" and mp.encode(-33) == "\xd0\xdf"
	)
	check("mp float32", mp.encode(0.5) == "\xca\x3f\x00\x00\x00")
	check("mp typed float", mp.encode(3, { typed = true }) == "\xca\x40\x40\x00\x00")
	check("mp integer type", mp.encode(integer.create(3), { typed = true }) == "\x03")
	check("mp sorted keys", mp.encode({ b = 1, a = 2 }) == "\x82\xa1a\x02\xa1b\x01")
	check(
		"mp key order",
		mp.encode(P.map({ b = 1, a = 2 }, { "b", "a" })) == "\x82\xa1b\x01\xa1a\x02"
	)
	check("mp bin", mp.encode("\xff") == "\xc4\x01\xff")
	check("mp bytes", mp.encode(P.bytes("hi")) == "\xc4\x02hi")
	check("mp ext", mp.encode(P.ext(7, "abcd")) == "\xd6\x07abcd")
	check(
		"mp game",
		mp.encode(Vector3(1, 2, 3), { game = true })
			== "\xc7\x18\x01" .. string.pack(">ddd", 1, 2, 3)
	)
	local v3 = mp.decode(mp.encode(Vector3(1, 2, 3), { game = true }), { game = true })
	check("mp game back", typeof(v3) == "Vector3" and v3.x == 1 and v3.z == 3)
	check(
		"mp ext without game",
		typeof(mp.decode(mp.encode(Vector3(1, 2, 3), { game = true }))) == "table"
	)
	check("mp int64", tostring(mp.decode("\xd3\x80\0\0\0\0\0\0\0")) == "-9223372036854775808")
	check("mp uint64 max", mp.decode("\xcf\xff\xff\xff\xff\xff\xff\xff\xff") == 2 ^ 64)
	local arr = mp.decode("\x92\x01\xc0")
	check("mp decoded null", arr[2] == P.null and #arr == 2)
	local ts = mp.decode(mp.encode(mp.timestamp(1700000000, 5)))
	local sec, nsec = mp.readTimestamp(ts)
	check("mp timestamp", sec == 1700000000 and nsec == 5)
	refuses("mp unused byte", "0xc1", mp.decode, "\xc1")
	refuses("mp truncated", "", mp.decode, "\x92\x01")
	refuses("mp trailing", "1 bytes after the end of the value", mp.decode, "\x01\x02")
	refuses("mp duplicate key", "a map has the key a twice", mp.decode, "\x82\xa1a\x01\xa1a\x02")
	refuses("mp length past end", "", mp.decode, "\xdb\xff\xff\xff\xff")
	local deep = {}
	local node = deep
	for _ = 1, 300 do
		local nxt = {}
		node[1] = nxt
		node = nxt
	end
	refuses("mp too deep", "nested deeper than 256", mp.encode, deep)
	local cyc = {}
	cyc[1] = cyc
	refuses("mp cycle", "holds itself", mp.encode, cyc)
	refuses("mp holes", "holes", mp.encode, { 1, nil, 3 })
	refuses("mp function", "can't encode a value of type function", mp.encode, print)
	refuses("mp deep decode", "nested deeper", mp.decode, string.rep("\x91", 300) .. "\x01")
	-- nested headers that each claim the rest of the data
	for _, c in { { "mp", mp, "\xdd", "\xc0" }, { "cbor", P.cbor, "\x9a", "\xf6" } } do
		local parts, left = {}, 4096
		for _ = 1, 100 do
			left -= 5
			table.insert(parts, c[3] .. string.pack(">I4", left))
		end
		local nested = table.concat(parts) .. string.rep(c[4], left)
		refuses(c[1] .. " nested claims", "unexpected end of data", c[2].decode, nested)
	end
	-- valid data whose headers claim nearly all of its bytes
	for _, c in { { "mp", mp }, { "cbor", P.cbor } } do
		local full = {}
		for i = 1, 2000 do
			full[i] = if i % 2 == 0 then { true, false } else { a = true }
		end
		local bytes = c[2].encode(full)
		local back = c[2].decode(bytes)
		check(c[1] .. " full claims", back ~= nil and c[2].encode(back) == bytes)
	end
	refuses("mp huge list", "output is over", mp.encode, table.create(P.MAX_BYTES + 1, true))
	raises(
		"mp bad option",
		"Pack.msgpack.encode: unknown option speed",
		mp.encode,
		1,
		{ speed = true }
	)

	-- CBOR ------------------------------------------------------------------------
	local cb = P.cbor
	check("cbor half", cb.encode(1.5) == "\xf9\x3e\x00")
	check("cbor int", cb.encode(1000000) == "\x1a\x00\x0f\x42\x40")
	check("cbor tag", cb.encode(cb.tag(1, 1363896240)) == "\xc1\x1a\x51\x4b\x67\xb0")
	check("cbor undefined", cb.encode(cb.undefined) == "\xf7")
	check("cbor indefinite", cb.decode("\x9f\x01\x02\xff")[2] == 2)
	check("cbor bytes mode", typeof(cb.decode("\x42hi", { bytes = true })) == "table")
	check("cbor text", cb.decode("\x42hi") == "hi")
	refuses("cbor break", "", cb.decode, "\xff")
	refuses("cbor bad utf8", "UTF-8", cb.decode, "\x61\xff")
	refuses("cbor simple 24 short", "", cb.decode, "\xf8\x10")
	refuses("cbor trailing", "1 bytes after the end of the value", cb.decode, "\x01\x01")
	refuses("cbor nested indefinite text", "", cb.decode, "\x7f\x7f\xff\xff")
	refuses("cbor ext", "no CBOR form", cb.encode, P.ext(1, ""))
	raises("cbor simple range", "Pack.cbor.simple: expected 0 to 19 or 32 to 255", cb.simple, 24)

	-- Z85 -------------------------------------------------------------------------
	-- from tests/z85_ref.py
	local z85Cases = {
		{ "zeros", "\x00\x00\x00\x00", "00000" },
		{ "ones", "\xff\xff\xff\xff", "%nSc0" },
		{ "largest digit", "\x03\x1c\x84\xb0", "0####" },
		{
			"groups",
			"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f",
			"009c61o!#m2NH?C3>iWS",
		},
		{ "text", "lib_pack", "y?Wu=Aa9l(" },
	}
	for _, c in z85Cases do
		check("z85 " .. c[1], P.z85.encode(c[2]) == c[3] and P.z85.decode(c[3]) == c[2])
	end
	refuses("z85 length", "multiple of 4", P.z85.encode, "abc")
	refuses("z85 text length", "multiple of 5", P.z85.decode, "0000")
	refuses("z85 bad char", "", P.z85.decode, "00000 0000")
	refuses("z85 overflow", "", P.z85.decode, "%%%%%")
	refuses("z85 smallest overflow", "", P.z85.decode, "%nSc1")

	-- base64 from lib_crypto --------------------------------------------------------
	check("base64", P.base64.encode("hi") == "aGk=" and P.base64.decode("aGk=") == "hi")
	check("base64url", P.base64url.encode("\xfb\xff") == "-_8")

	-- text ------------------------------------------------------------------------
	local t = P.compressText(text, 9)
	check("compressText", t ~= nil and #t < 200 and P.decompressText(t) == text)
	local tz = P.compressText(text, 9, true)
	check("compressText z85", tz ~= nil and #tz < #t and P.decompressText(tz) == text)
	check("decompressText spaces", P.decompressText("  " .. t .. "\n") == text)
	check("decompressText gzip", P.decompressText(P.base64.encode(P.gzip.compress("gz"))) == "gz")
	refuses("decompressText junk", "isn't base64 or Z85", P.decompressText, "not compressed!")
	local pt = P.packText({ name = "ExamplePlayer", spawn = Vector3(0, 0, 100), scores = { 3, 5 } })
	local back = P.unpackText(pt)
	check(
		"packText",
		back and back.name == "ExamplePlayer" and back.spawn.z == 100 and back.scores[2] == 5
	)
	check(
		"unpackText raw msgpack",
		P.equal(P.unpackText(P.base64.encode(P.msgpack.encode({ 1, 2 }))), { 1, 2 })
	)
	local big = integer.fromstring("9007199254740993")
	check(
		"equal takes an integer key for the number it equals",
		P.equal({
			[1i] = "a",
			[7i] = "b",
		}, { [1] = "a", [7] = "b" })
			and P.equal({ [1] = "a", [7] = "b" }, {
				[1i] = "a",
				[7i] = "b",
			})
			and P.equal({ [integer.create(2 ^ 60)] = 1 }, { [2 ^ 60] = 1 })
			and P.equal({ [2 ^ 60] = 1 }, { [integer.create(2 ^ 60)] = 1 })
			and P.equal({ [big] = 1 }, { [big] = 1 })
	)
	check(
		"2^53 + 1 isn't 2^53",
		not P.equal(big, 2 ^ 53)
			and P.equal(integer.create(2 ^ 53), 2 ^ 53)
			and tostring(P.msgpack.decode(P.msgpack.encode(big))) == "9007199254740993"
			and tostring(P.cbor.decode(P.cbor.encode(big))) == "9007199254740993"
	)
	check(
		"equal tells other keys apart",
		not P.equal({
				[1i] = "a",
			}, { [2] = "a" })
			and not P.equal({
				[1i] = "a",
			}, { ["1"] = "a" })
			and not P.equal({
				[1i] = "a",
				x = 1,
			}, { [1] = "a" })
			and not P.equal({ [big] = 1 }, { [2 ^ 53] = 1 })
			and not P.equal({ [2 ^ 53] = 1 }, { [big] = 1 })
	)

	-- jobs ------------------------------------------------------------------------
	local j = P.job(P.msgpack.encode, { 1, 2, 3 })
	check("job runs", j:step() and j.result == "\x93\x01\x02\x03" and j.error == nil)
	local bad = P.job(P.msgpack.decode, "\xc1")
	bad:step()
	check(
		"job error",
		bad.done and bad.result == nil and string.find(bad.error, "0xc1", 1, true) ~= nil,
		bad.error
	)
	local cancel = P.job(P.zlib.compress, string.rep("abcdefgh", 100000), 9)
	cancel:step(0.001)
	cancel:cancel()
	check("job cancel", cancel.done and cancel.error == "canceled" and cancel:step())
	raises("job wrong function", "Pack.job: expected one of Pack's", P.job, print)
	raises("job bad args", "Pack.zlib.compress: level must be", P.job, P.zlib.compress, "x", 11)
	local big = P.job(P.zlib.compress, string.rep("x", P.MAX_JOB_BYTES + 1))
	big:step()
	check(
		"job input limit",
		big.done and string.find(big.error or "", "MAX_JOB_BYTES", 1, true) ~= nil,
		big.error
	)
end
