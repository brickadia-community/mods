--!nonstrict
-- The Lua API of lib_pack. Data arguments are strings or buffers; results are strings.
--
--   local z = Pack.zlib.compress(text, 9)          -- zlib bytes
--   local back = Pack.zlib.decompress(z)           -- text again
--   local s = Pack.compressText(text)              -- what Compress Text writes
--   local bytes = Pack.msgpack.encode({ score = 12, name = "ExamplePlayer" })
--   task.spawn(function()
--       local z = Pack.gzip.compress(big, 6)       -- in a task: spread over ticks
--   end)
--   local job = Pack.job(Pack.gzip.compress, big, 6)  -- stepped by the caller
--
-- In a task every call runs in slices of the tick's time and waits with task.wait() when
-- the slice is used up, up to Pack.MAX_JOB_BYTES. Anywhere else (hook handlers, the top of
-- server.luau, a coroutine a script made itself) a call runs to the end, up to
-- Pack.MAX_BYTES.
--
-- Bad data and sizes over the limits return nil and a message; wrong argument types and
-- out-of-range levels raise an error.

local Budget = require("./budget")
local Bytes = require("./bytes")
local Cbor = require("./cbor")
local Deps = require("./deps")
local Flate = require("./flate")
local MsgPack = require("./msgpack")
local Values = require("./values")
local Z85 = require("./z85")

local Pack = {}

-- Bytes a call that can't wait reads or writes: about 0.1 s of level 9 compression on text.
Pack.MAX_BYTES = 131072
-- Bytes a call in a task, or a job, reads or writes.
Pack.MAX_JOB_BYTES = 1048576
-- Arrays and maps inside each other.
Pack.MAX_DEPTH = 256
-- Seconds of each tick that all calls in tasks may use together, and that job:step runs
-- when given no time. Calls in tasks also draw on lib_helpers' time pool of all mods, as
-- the "lib_pack:lua" share, so they wait when the other mods have used the tick's time.
Pack.STEP_SECONDS = 0.003

Pack.null = Values.null
Pack.array = Values.array
Pack.map = Values.map
Pack.float = Values.float
Pack.bytes = Values.bytes
Pack.ext = Values.ext
Pack.equal = Values.equal
Pack.kindOf = Values.kindOf

-- Arguments ----------------------------------------------------------------------

local function level(v, name: string): number
	if v == nil then
		return 6
	end
	if typeof(v) == "integer" then
		v = integer.tonumber(v)
	end
	if type(v) ~= "number" or v % 1 ~= 0 or v < 0 or v > 9 then
		error(name .. ": level must be a whole number from 0 to 9", 4)
	end
	return v
end

local function maxBytes(v, name: string): number?
	if v == nil then
		return nil
	end
	if typeof(v) == "integer" then
		v = integer.tonumber(v)
	end
	if type(v) ~= "number" or v % 1 ~= 0 or v < 0 then
		error(name .. ": maxBytes must be a whole number of bytes", 4)
	end
	return v
end

local OPTION_KEYS = { typed = true, game = true, bytes = true }

local function options(v, name: string)
	if v == nil then
		return { maxDepth = Pack.MAX_DEPTH }
	end
	if type(v) ~= "table" then
		error(name .. ": options must be a table", 4)
	end
	local o = { maxDepth = Pack.MAX_DEPTH }
	for k, x in v do
		if not OPTION_KEYS[k] then
			error(name .. ": unknown option " .. tostring(k), 4)
		end
		o[k] = x == true
	end
	return o
end

local function data(v, name: string): string
	return Bytes.arg(v, name, 4)
end

-- the limit name for messages
local function limitName(limit: number): string
	return if limit == Pack.MAX_BYTES then "Pack.MAX_BYTES" else "Pack.MAX_JOB_BYTES"
end

local function hint(limit: number): string
	return if limit == Pack.MAX_BYTES then "; in a task the limit is Pack.MAX_JOB_BYTES" else ""
end

local function within(s: string, limit: number, what: string)
	if #s > limit then
		Budget.fail(
			string.format(
				"%s is %d bytes, over %s (%d)%s",
				what,
				#s,
				limitName(limit),
				limit,
				hint(limit)
			)
		)
	end
end

local function cap(want: number?, limit: number): number
	if want == nil then
		return limit
	end
	if want > limit then
		Budget.fail(
			string.format(
				"maxBytes %d is over %s (%d)%s",
				want,
				limitName(limit),
				limit,
				hint(limit)
			)
		)
	end
	return want
end

-- Operations: check normalizes the arguments (and raises for wrong ones), run does the
-- work under a byte limit and raises Budget.fail for bad data. A call in a task runs them
-- in slices from the pool with MAX_JOB_BYTES; a call inside work that already runs in
-- slices (a gate run) joins its slice; a call that can't wait runs them to the end with
-- MAX_BYTES; Pack.job runs them in its own coroutine with MAX_JOB_BYTES.
local JOBS = {}

-- the time per tick that calls in tasks share, a share of lib_helpers' pool
local apiShare = nil
local pool = Budget.pool(function()
	return Pack.STEP_SECONDS
end, function()
	if not apiShare and Deps.helpers then
		apiShare = Deps.helpers.share("lib_pack:lua", {
			seconds = function()
				return Pack.STEP_SECONDS
			end,
		})
	end
	return apiShare
end)

local function protect(ok: boolean, ...)
	if ok then
		return ...
	end
	local e = ...
	if Budget.isFail(e) then
		return nil, e.message
	end
	error(e, 0)
end

local function op(check, run)
	local fn = function(...)
		local mode = Budget.mode()
		if mode == "slice" then
			return protect(pcall(run, Pack.MAX_JOB_BYTES, check(...)))
		elseif mode == "task" then
			return protect(Budget.inTask(pool, run, Pack.MAX_JOB_BYTES, check(...)))
		end
		return protect(Budget.plain(run, Pack.MAX_BYTES, check(...)))
	end
	JOBS[fn] = { check = check, run = run }
	return fn
end

local function compressor(format: string, name: string)
	return op(function(s, lv)
		return data(s, name), level(lv, name)
	end, function(limit, s, lv)
		within(s, limit, "the input")
		return Flate.compress(format, s, lv)
	end)
end

local function decompressor(format: string, name: string)
	return op(function(s, mb)
		return data(s, name), maxBytes(mb, name)
	end, function(limit, s, mb)
		within(s, limit, "the input")
		return Flate.decompress(format, s, cap(mb, limit))
	end)
end

Pack.deflate = compressor("raw", "Pack.deflate")
Pack.inflate = decompressor("raw", "Pack.inflate")
Pack.zlib = {
	compress = compressor("zlib", "Pack.zlib.compress"),
	decompress = decompressor("zlib", "Pack.zlib.decompress"),
}
Pack.gzip = {
	compress = compressor("gzip", "Pack.gzip.compress"),
	decompress = decompressor("gzip", "Pack.gzip.decompress"),
}
-- gzip or zlib, told apart by the first bytes
Pack.decompress = decompressor("auto", "Pack.decompress")

local function codec(C, name: string)
	return {
		encode = op(function(v, opts)
			return v, options(opts, name .. ".encode")
		end, function(limit, v, opts)
			return C.encode(v, opts, limit)
		end),
		decode = op(function(s, opts)
			return data(s, name .. ".decode"), options(opts, name .. ".decode")
		end, function(limit, s, opts)
			within(s, limit, "the input")
			return C.decode(s, opts)
		end),
	}
end

Pack.msgpack = codec(MsgPack, "Pack.msgpack")
Pack.msgpack.timestamp = MsgPack.timestamp
Pack.msgpack.readTimestamp = MsgPack.readTimestamp

Pack.cbor = codec(Cbor, "Pack.cbor")
Pack.cbor.tag = Values.tag
Pack.cbor.simple = Values.simple
Pack.cbor.undefined = Values.undefined

Pack.z85 = {
	encode = op(function(s)
		return data(s, "Pack.z85.encode")
	end, function(limit, s)
		within(s, limit, "the input")
		return Z85.encode(s)
	end),
	decode = op(function(s)
		return data(s, "Pack.z85.decode")
	end, function(limit, s)
		within(s, limit, "the input")
		return Z85.decode(s)
	end),
}

-- Base64 comes from lib_helpers. In a task, long data goes through it in pieces, with a
-- check between them, so it can wait for the next tick like the codecs.
local base64, unbase64 = Deps.helpers.base64, Deps.helpers.unbase64
local URL = table.freeze({ url = true })

-- bytes per encode call (a multiple of 3, so only the last piece is padded) and characters
-- per decode call (a multiple of 4): about 0.2 ms and 0.4 ms each
local ENCODE_PIECE = 12288
local DECODE_PIECE = 16384

local function encodePieces(enc, s: string): string
	if #s <= ENCODE_PIECE then
		return enc(s)
	end
	local parts = {}
	for i = 1, #s, ENCODE_PIECE do
		parts[#parts + 1] = enc(string.sub(s, i, i + ENCODE_PIECE - 1))
		Budget.check()
	end
	return table.concat(parts)
end

local function decodePieces(dec, s: string): string?
	local n = #s
	if n <= DECODE_PIECE then
		return dec(s)
	end
	-- padding belongs only at the end, which a piece can't tell
	local eq = string.find(s, "=", 1, true)
	if eq and eq < n - 1 then
		return nil
	end
	local parts = {}
	for i = 1, n, DECODE_PIECE do
		local part = dec(string.sub(s, i, i + DECODE_PIECE - 1))
		if part == nil then
			return nil
		end
		parts[#parts + 1] = part
		Budget.check()
	end
	return table.concat(parts)
end

local function textCodec(options)
	local function enc(s)
		return base64(s, options)
	end
	local function dec(s)
		return unbase64(s, options)
	end
	local function inTask(pieces, direct, s)
		if type(s) == "buffer" then
			s = buffer.tostring(s)
		end
		local mode = if type(s) == "string" and #s > DECODE_PIECE then Budget.mode() else nil
		if mode == nil then
			return direct(s)
		end
		local ok, r
		if mode == "slice" then
			ok, r = pcall(pieces, direct, s)
		else
			ok, r = Budget.inTask(pool, pieces, direct, s)
		end
		if not ok then
			error(r, 0)
		end
		return r
	end
	return {
		encode = function(s)
			return inTask(encodePieces, enc, s)
		end,
		decode = function(s)
			return inTask(decodePieces, dec, s)
		end,
	}
end

Pack.base64 = textCodec(nil)
Pack.base64url = textCodec(URL)

-- Text: what the gates read and write -----------------------------------------------
--
-- Compressed text is zlib data as standard base64 (padded), or as Z85 after up to three
-- zero bytes that make it a multiple of 4. Packed text is the same around MessagePack
-- (typed, with game values).

local function toText(z: string, z85: boolean): string
	if z85 then
		local pad = (4 - #z % 4) % 4
		return Z85.encode(z .. string.rep("\0", pad))
	end
	return encodePieces(base64, z)
end

-- s without the spaces around it, in linear time
local trim = Deps.helpers.trim

-- The readings of text: its bytes as base64, and as Z85 (which may carry up to three bytes
-- of zero padding). Each is nil when the text isn't in that form; Z85 is decoded only when
-- it is needed.
local function asBase64(text: string): string?
	-- strict decoding gives nil for any character outside the alphabet and for misplaced
	-- padding, so it needs no check of the characters first
	if #text % 4 == 0 then
		return decodePieces(unbase64, text)
	end
	return nil
end

-- Whether text is Z85; b64 is its base64 reading, whose characters are all in the Z85 set.
local function isZ85(text: string, b64: string?): boolean
	if b64 then
		return #text % 5 == 0
	end
	return Z85.isText(text)
end

-- decompresses trimmed text, as base64 (b64: its reading, already made) and then as Z85
local function inflateText(text: string, limit: number, b64: string?): string
	-- with no base64 reading, the Z85 one is made now: it is nil when the text isn't Z85
	local z85Bytes = nil
	local z85
	if b64 then
		z85 = #text % 5 == 0
	else
		z85Bytes = Z85.decode(text, true)
		z85 = z85Bytes ~= nil
	end
	if not b64 and not z85 then
		Budget.fail("the text isn't base64 or Z85")
	end
	local firstErr
	for pass = 1, 2 do
		local bytes, pad
		if pass == 1 then
			bytes, pad = b64, 0
		elseif z85 then
			bytes, pad = z85Bytes or Z85.decode(text), 3
		end
		if bytes then
			local isGzip = #bytes >= 2
				and string.byte(bytes, 1) == 0x1f
				and string.byte(bytes, 2) == 0x8b
			local ok, r =
				pcall(Flate.decompress, if isGzip then "gzip" else "zlib", bytes, limit, pad)
			if ok then
				return r
			end
			if not Budget.isFail(r) then
				error(r, 0)
			end
			firstErr = firstErr or r
		end
	end
	error(firstErr, 0)
	return ""
end

Pack.compressText = op(function(s, lv, z85)
	return data(s, "Pack.compressText"), level(lv, "Pack.compressText"), z85 == true
end, function(limit, s, lv, z85)
	within(s, limit, "the input")
	return toText(Flate.compress("zlib", s, lv), z85)
end)

Pack.decompressText = op(function(s, mb)
	return data(s, "Pack.decompressText"), maxBytes(mb, "Pack.decompressText")
end, function(limit, s, mb)
	within(s, limit, "the input")
	local text = trim(s)
	return inflateText(text, cap(mb, limit), asBase64(text))
end)

local PACKED = { typed = true, game = true, maxDepth = 256 }

Pack.packText = op(function(v, lv, z85)
	return v, level(lv, "Pack.packText"), z85 == true
end, function(limit, v, lv, z85)
	PACKED.maxDepth = Pack.MAX_DEPTH
	local m = MsgPack.encode(v, PACKED, limit)
	return toText(Flate.compress("zlib", m, lv), z85)
end)

-- the first byte of a MessagePack array or map, which no zlib or gzip stream starts with
local function isPacked(b: number?): boolean
	return b ~= nil and ((b >= 0x80 and b <= 0x9f) or (b >= 0xdc and b <= 0xdf))
end

Pack.unpackText = op(function(s, mb)
	return data(s, "Pack.unpackText"), maxBytes(mb, "Pack.unpackText")
end, function(limit, s, mb)
	within(s, limit, "the input")
	local size = cap(mb, limit)
	local text = trim(s)
	local b64 = asBase64(text)
	local m
	if b64 and isPacked(string.byte(b64, 1)) then
		m = b64
	elseif isZ85(text, b64) and isPacked(string.byte(Z85.decode(string.sub(text, 1, 5)), 1)) then
		m = Z85.decode(text)
	else
		m = inflateText(text, size, b64)
	end
	within(m, size, "the packed data")
	PACKED.maxDepth = Pack.MAX_DEPTH
	return MsgPack.decode(m, PACKED)
end)

-- Jobs ---------------------------------------------------------------------------------

local Job = {}
Job.__index = Job

local function message(e): string
	if Budget.isFail(e) then
		return e.message
	end
	return tostring(e)
end

-- Runs fn(...) over several ticks. fn is one of the functions above, such as
-- Pack.gzip.compress or Pack.msgpack.decode. Raises for any other function and for wrong
-- arguments, as the plain call does.
function Pack.job(fn, ...)
	local entry = JOBS[fn]
	if not entry then
		error(
			"Pack.job: expected one of Pack's encode, decode, compress or decompress functions",
			2
		)
	end
	local args = table.pack(entry.check(...))
	local co = Budget.sliced(function()
		return entry.run(Pack.MAX_JOB_BYTES, table.unpack(args, 1, args.n))
	end)
	return setmetatable({ co = co, done = false, result = nil, error = nil }, Job)
end

-- Runs the job for up to seconds (default Pack.STEP_SECONDS). Returns true once it has
-- finished: then job.result holds the result, or job.error the reason it failed.
function Job:step(seconds: number?): boolean
	if self.done then
		return true
	end
	if seconds ~= nil and (type(seconds) ~= "number" or seconds ~= seconds) then
		error("job:step: expected a number of seconds, got " .. typeof(seconds), 2)
	end
	local ok, r = Budget.resume(self.co, seconds or Pack.STEP_SECONDS)
	if not ok then
		self.done, self.error, self.co = true, message(r), nil
	elseif coroutine.status(self.co) == "dead" then
		self.done, self.result, self.co = true, r, nil
	end
	return self.done
end

-- Steps the job once per tick until it finishes, then returns job.result, job.error. Call
-- it from a task (task.spawn), never from a gate's or hook's handler. A plain call in a
-- task does the same with less code.
function Job:wait(seconds: number?)
	while not self:step(seconds) do
		task.wait()
	end
	return self.result, self.error
end

function Job:cancel()
	if not self.done then
		self.done, self.error, self.co = true, "canceled", nil
	end
end

return Pack
