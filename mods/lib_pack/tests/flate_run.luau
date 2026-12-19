--!nonstrict
-- Runs one chunk of the DEFLATE oracle (tests/flate_oracle.py) in game:
--
--   "ours"    compresses each input at `level` as raw, zlib and gzip, checks that lib_pack
--             reads each stream back, and returns them as lines of name, format, level and
--             base64 for flate_oracle.py check
--   "theirs"  decompresses each stream Python made and compares the sha256 of the output
--   "fuzz"    decompresses each mutated stream and compares accept or refuse, and the output
--
-- Pack is lib_pack's API, Crypto lib_crypto's. The summary counts the type of each stream's
-- first block (stored, fixed or dynamic), to show which block types were read.

local Test = require("@lib_helpers/server/test")

-- the BTYPE of the first block of a raw, zlib or gzip stream, or nil when the header is cut
local function firstBlockType(data: string, fmt: string): number?
	local at = 1
	if fmt == "zlib" then
		at = 3
	elseif fmt == "gzip" then
		local flg = string.byte(data, 4)
		if not flg then
			return nil
		end
		at = 11
		if bit32.btest(flg, 4) then
			local lo, hi = string.byte(data, at, at + 1)
			if not hi then
				return nil
			end
			at += 2 + lo + hi * 256
		end
		for _, flag in { 8, 16 } do
			if bit32.btest(flg, flag) then
				local zero = string.find(data, "\0", at, true)
				if not zero then
					return nil
				end
				at = zero + 1
			end
		end
		if bit32.btest(flg, 2) then
			at += 2
		end
	end
	local b = string.byte(data, at)
	return if b then (b // 2) % 4 else nil
end

return function(Pack, Crypto, mode: string, cases, level: number?): string
	local tally, lines = Test.checks(12), {}
	local check = tally.check
	local COMPRESS = { raw = Pack.deflate, zlib = Pack.zlib.compress, gzip = Pack.gzip.compress }
	local DECOMPRESS =
		{ raw = Pack.inflate, zlib = Pack.zlib.decompress, gzip = Pack.gzip.decompress }
	local blocks = { 0, 0, 0 }
	local function count(stream: string, fmt: string)
		local t = firstBlockType(stream, fmt)
		if t and t < 3 then
			blocks[t + 1] += 1
		end
	end
	for _, c in cases do
		local data = assert(Crypto.base64.decode(c.data), c.name)
		if mode == "ours" then
			for _, fmt in { "raw", "zlib", "gzip" } do
				local z, err = COMPRESS[fmt](data, level)
				check(c.name .. " " .. fmt .. " L" .. level .. " compress", z ~= nil, err)
				if z then
					count(z, fmt)
					local back, err2 = DECOMPRESS[fmt](z)
					check(c.name .. " " .. fmt .. " L" .. level .. " self", back == data, err2)
					table.insert(
						lines,
						c.name .. "\t" .. fmt .. "\t" .. level .. "\t" .. Crypto.base64.encode(z)
					)
				end
			end
		else
			local out, err = DECOMPRESS[c.fmt](data)
			if out ~= nil then
				count(data, c.fmt)
			end
			if c.sha == false then
				check(c.name, out == nil, "accepted a stream Python refuses")
			elseif out == nil then
				check(c.name, false, err)
			else
				check(
					c.name,
					Crypto.hex(Crypto.sha256(out)) == c.sha and (c.size == nil or #out == c.size),
					"output differs"
				)
			end
		end
	end
	local head = string.format(
		"[lib_pack] flate %s: %d passed, %d failed; "
			.. "first blocks read stored %d fixed %d dynamic %d",
		mode,
		tally.passed,
		tally.failed,
		blocks[1],
		blocks[2],
		blocks[3]
	)
	return head .. "\n" .. table.concat(tally.notes, "\n") .. "\n@@\n" .. table.concat(lines, "\n")
end
