--!nonstrict
-- Runs the cases tests/convert.mjs makes from the official suites (MessagePack test suite,
-- CBOR Appendix A from RFC 8949 and cbor/test-vectors, Z85 from ZeroMQ RFC 32). Returns a
-- summary line, then the first failures and every case that isn't exact in Luau.
--
--   local run = require("./suites"); print(run(Pack, require("./cases")(Pack)))

local Test = require("@lib_helpers/server/test")
local hex = Test.hex

return function(P, cases): string
	local tally, inexact = Test.checks(20), {}
	local counts = { msgpack = 0, cbor = 0, z85 = 0 }
	local function check(group: string, name: string, ok: boolean, why: string?)
		counts[group] += 1
		tally.check(group .. " " .. name, ok, why)
	end
	local TYPED = { typed = true }

	for _, c in cases.msgpack do
		for _, enc in c.encodings do
			if c.value ~= nil then
				local v, err = P.msgpack.decode(enc)
				check(
					"msgpack",
					c.name .. " decode " .. hex(enc),
					v ~= nil and P.equal(v, c.value),
					err
				)
				local t, err2 = P.msgpack.decode(enc, TYPED)
				check(
					"msgpack",
					c.name .. " typed decode " .. hex(enc),
					t ~= nil and P.equal(t, c.value),
					err2
				)
			end
			if c.timestamp then
				local v = P.msgpack.decode(enc)
				local sec, nsec = P.msgpack.readTimestamp(v)
				check(
					"msgpack",
					c.name .. " timestamp " .. hex(enc),
					sec == c.timestamp[1] and nsec == c.timestamp[2],
					tostring(sec) .. " " .. tostring(nsec)
				)
			end
		end
		if c.encode ~= nil then
			local got, err = P.msgpack.encode(c.encode)
			local found = false
			for _, enc in c.encodings do
				if got == enc then
					found = true
				end
			end
			check("msgpack", c.name .. " encode", found, if got then hex(got) else err)
		end
		if c.note then
			table.insert(inexact, "msgpack " .. c.name .. ": " .. c.note)
		end
	end

	local BYTES = { bytes = true }
	local TYPED_BYTES = { typed = true, bytes = true }
	for _, c in cases.cbor do
		local v, err = P.cbor.decode(c.bytes, BYTES)
		if c.invalid then
			check("cbor", c.name .. " rejected", v == nil, "decoded as " .. tostring(v))
		else
			check(
				"cbor",
				c.name .. " decode",
				v ~= nil and P.equal(v, c.value),
				err or ("got " .. tostring(v))
			)
		end
		if c.roundtrip then
			local t = P.cbor.decode(c.bytes, TYPED_BYTES)
			local e = t ~= nil and P.cbor.encode(t, TYPED)
			if e ~= c.bytes then
				-- integers outside signed 64 bits are numbers, which typed mode writes as floats
				e = v ~= nil and P.cbor.encode(v)
			end
			check(
				"cbor",
				c.name .. " roundtrip",
				e == c.bytes,
				if e then hex(e) else "encode failed"
			)
		end
		if c.note then
			table.insert(inexact, "cbor " .. c.name .. ": " .. c.note)
		end
	end

	for _, c in cases.z85 do
		if c.text == nil then
			check("z85", c.name .. " refused", P.z85.encode(c.bytes) == nil)
		elseif c.text == false then
			check("z85", c.name .. " round trip", P.z85.decode(P.z85.encode(c.bytes)) == c.bytes)
		else
			check("z85", c.name .. " encode", P.z85.encode(c.bytes) == c.text)
			check("z85", c.name .. " decode", P.z85.decode(c.text) == c.bytes)
		end
	end

	local summary = string.format(
		"[lib_pack] suites: %d passed, %d failed (msgpack %d, cbor %d, z85 %d checks)\n",
		tally.passed,
		tally.failed,
		counts.msgpack,
		counts.cbor,
		counts.z85
	)
	local notes = table.concat(tally.notes, "\n") .. (if #tally.notes > 0 then "\n" else "")
	return summary
		.. notes
		.. "not exact in Luau, checked against the nearest number:\n  "
		.. table.concat(inexact, "\n  ")
end
