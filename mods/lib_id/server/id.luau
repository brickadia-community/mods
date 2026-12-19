--!nonstrict
-- UUIDs (RFC 9562: versions 3, 4, 5 and 7, Nil and Max) and ULIDs, in pure Luau.
--
-- SHA-256, SHA-1, MD5, and ChaCha20 come from lib_crypto, which server.luau fetches into
-- deps.luau before it requires this file.
--
-- IDs are unique, not secret. The generator is seeded from timing jitter, which
-- an observer may be able to guess, v7 UUIDs and ULIDs show when they were made,
-- and a monotonic ULID is the previous one plus 1. Never use an ID from this
-- library as a password, invite code or bearer token.
--
-- Functions that can fail return nil and a message.

local Deps = require("./deps")
local Crypto = assert(Deps.crypto, "lib_id needs lib_crypto, loaded before it")
local sha256, chacha20, sha1, md5 = Crypto.sha256, Crypto.chacha20, Crypto.sha1, Crypto.md5
-- the game's integer type reads as a plain number wherever a call takes a number
local plain = assert(Deps.helpers, "lib_id needs lib_helpers, loaded before it").plain

local bcreate, bcopy, bfill = buffer.create, buffer.copy, buffer.fill
local readu8, writeu8, readu32, writeu32, writef64 =
	buffer.readu8, buffer.writeu8, buffer.readu32, buffer.writeu32, buffer.writef64
local bfromstring, btostring, writestring = buffer.fromstring, buffer.tostring, buffer.writestring
local band, bor, byteswap = bit32.band, bit32.bor, bit32.byteswap
local sbyte, smatch, slower, ssub = string.byte, string.match, string.lower, string.sub
local floor = math.floor
local clock, ostime = os.clock, os.time

local Id = {}

local P8, P16, P24, P32, P40 = 256, 65536, 16777216, 4294967296, 1099511627776

------------------------------------------------------------------------------
-- Clock: Unix time in milliseconds

-- os.time() has whole seconds and os.clock() an arbitrary baseline. Every
-- reading of both narrows down `base`, the os.clock() value at which os.time()
-- turned T0, kept as the range [lo, hi]: os.time() == T at os.clock() == c means
-- c - (T + 1 - T0) < base <= c - (T - T0).
local lo = clock() - 1
local T0 = ostime()
local hi = clock()
local lastMs = 0
-- Until the anchor is first good to 0.2 ms, Id.now reports the latest time the
-- readings allow (from lo), so a fresh copy never stamps earlier than the truth
-- and IDs made after a reload sort after the ones made before it.
local settled = false
local refining = false
local anchoredAt = -math.huge
local spun = 0

-- os.clock() can drift from os.time() (or the system time can be set), so a narrow anchor
-- is widened and refined again this often, in seconds.
local REANCHOR = 600
local DRIFT_ALLOWANCE = 0.005

local function observe(c: number, t: number)
	local newLo, newHi = c - (t + 1 - T0), c - (t - T0)
	-- When the reading contradicts the range, the clocks drifted apart (or os.time was
	-- set): move the range just inside the newest reading and keep its width.
	if newLo > hi then
		lo, hi = newLo, math.min(newLo + (hi - lo), newHi)
	elseif newHi < lo then
		lo, hi = math.max(newHi - (hi - lo), newLo), newHi
	else
		if newLo > lo then
			lo = newLo
		end
		if newHi < hi then
			hi = newHi
		end
	end
end

-- Run once a frame by a task: a reading narrows the anchor to about a frame within
-- the first second. Once it is that narrow, spins at most SPIN seconds in the frames
-- where os.time() should tick over, until the anchor is good to 0.2 ms. The readings
-- Id.now takes narrow the anchor too, without spinning.
local SPIN = 0.004
local SPIN_WINDOW = 0.02
local GOOD = 0.0002
local function refineStep(): boolean
	local c = clock()
	local t = ostime()
	observe(c, t)
	if hi - lo < GOOD then
		return true
	end
	local edge = lo + (t + 1 - T0)
	if edge - c > SPIN or hi - lo > SPIN_WINDOW then
		return false
	end
	local start = c
	local stop = c + SPIN
	local before = t
	while true do
		c = clock()
		t = ostime()
		observe(c, t)
		if t ~= before or c > stop then
			break
		end
	end
	spun += c - start
	return hi - lo < GOOD
end

local function startRefining()
	if refining or not task then
		return
	end
	refining = true
	if hi - lo < DRIFT_ALLOWANCE then
		lo -= DRIFT_ALLOWANCE / 2
		hi += DRIFT_ALLOWANCE / 2
	end
	task.defer(function()
		local frames = 0
		while frames < 3600 do
			if refineStep() then
				break
			end
			task.wait()
			frames += 1
		end
		anchoredAt = clock()
		refining = false
	end)
end

-- Unix time in milliseconds, with a fraction. Never goes backward, and never
-- earlier than the truth until the anchor is good to 0.2 ms.
function Id.now(): number
	local c = clock()
	observe(c, ostime())
	if not refining and c - anchoredAt > REANCHOR then
		startRefining()
	end
	if not settled and hi - lo < GOOD then
		settled = true
	end
	local ms = (T0 + c - (if settled then (lo + hi) * 0.5 else lo)) * 1000
	if ms < lastMs then
		return lastMs
	end
	lastMs = ms
	return ms
end

-- How far the anchor can be off, in milliseconds, not counting drift since it was
-- last refined.
function Id.clockError(): number
	return (hi - lo) * 500
end

------------------------------------------------------------------------------
-- Random bytes: ChaCha20 with fast key erasure

local POOL = 992
local key = bcreate(32)
local NONCE = bcreate(12)
local ZERO = bcreate(POOL + 32)
local stream = bcreate(POOL + 32)
local pool = bcreate(POOL)
local poolPos = POOL
local lastSeed = 0
local RESEED_SECONDS = 10

-- Samples of os.clock() taken back to back, as 8-byte floats, into `b` at `off`.
local function jitter(b: buffer, off: number, count: number)
	for i = 0, count - 1 do
		writef64(b, off + i * 8, clock())
	end
end

local function extras(): string
	local parts = { tostring(ostime()), tostring({}), tostring(function() end), tostring(clock()) }
	local ok, up = pcall(function()
		return Game.uptime
	end)
	if ok then
		table.insert(parts, tostring(up))
	end
	return table.concat(parts, "|")
end

-- The new key is SHA-256 over the old key, `samples` jitter samples and the
-- extras.
local function rekey(samples: number)
	local ex = extras()
	local n = 32 + samples * 8
	local b = bcreate(n + #ex)
	bcopy(b, 0, key, 0, 32)
	jitter(b, 32, samples)
	writestring(b, n, ex)
	key = bfromstring((assert(sha256(b))))
	bfill(pool, 0, 0, POOL)
	poolPos = POOL
	lastSeed = clock()
end

local function refill()
	if clock() - lastSeed >= RESEED_SECONDS then
		rekey(256)
	end
	writestring(stream, 0, (assert(chacha20(key, NONCE, ZERO))))
	bcopy(key, 0, stream, 0, 32)
	bcopy(pool, 0, stream, 32, POOL)
	bfill(stream, 0, 0, POOL + 32)
	poolPos = 0
end

-- Copies `n` random bytes (at most 992) into `dst` at `off`.
local function randomInto(dst: buffer, off: number, n: number)
	if poolPos + n > POOL or clock() - lastSeed >= RESEED_SECONDS then
		refill()
	end
	bcopy(dst, off, pool, poolPos, n)
	bfill(pool, poolPos, 0, n)
	poolPos += n
end

-- A buffer of `n` random bytes.
function Id.random(n: number): buffer
	local out = bcreate(n)
	local off = 0
	while off < n do
		local k = math.min(n - off, 256)
		randomInto(out, off, k)
		off += k
	end
	return out
end

local HEXVAL = {}
for i = 0, 9 do
	HEXVAL[48 + i] = i
end
for i = 0, 5 do
	HEXVAL[97 + i] = 10 + i
	HEXVAL[65 + i] = 10 + i
end

------------------------------------------------------------------------------
-- Text forms

local HEX, HEXU = table.create(256), table.create(256)
for i = 0, 255 do
	HEX[i] = string.format("%02x", i)
	HEXU[i] = string.format("%02X", i)
end

local function format(b: buffer): string
	local h = HEX
	return h[readu8(b, 0)]
		.. h[readu8(b, 1)]
		.. h[readu8(b, 2)]
		.. h[readu8(b, 3)]
		.. "-"
		.. h[readu8(b, 4)]
		.. h[readu8(b, 5)]
		.. "-"
		.. h[readu8(b, 6)]
		.. h[readu8(b, 7)]
		.. "-"
		.. h[readu8(b, 8)]
		.. h[readu8(b, 9)]
		.. "-"
		.. h[readu8(b, 10)]
		.. h[readu8(b, 11)]
		.. h[readu8(b, 12)]
		.. h[readu8(b, 13)]
		.. h[readu8(b, 14)]
		.. h[readu8(b, 15)]
end

local CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
local B32VAL = {}
for i = 1, 32 do
	local ch = sbyte(CROCKFORD, i)
	B32VAL[ch] = i - 1
	if ch >= 65 then
		B32VAL[ch + 32] = i - 1
	end
end
-- every 10-bit value as two characters
local PAIR = table.create(1024)
for i = 0, 1023 do
	local a, b = i // 32 + 1, i % 32 + 1
	PAIR[i] = ssub(CROCKFORD, a, a) .. ssub(CROCKFORD, b, b)
end

local function enc40(x: number): string
	local p = PAIR
	return p[x // 1073741824] .. p[(x // P16 // 16) % 1024] .. p[(x // 1024) % 1024] .. p[x % 1024]
end

-- 48-bit time as 10 characters
local function encTime(t: number): string
	local p = PAIR
	return p[t // P40] .. enc40(t % P40)
end

-- An ID as three numbers: the first 48 bits, then two 40-bit halves.
local function tripleOf(b: buffer): (number, number, number)
	local t = readu8(b, 0) * P40 + byteswap(readu32(b, 1)) * P8 + readu8(b, 5)
	local a = byteswap(readu32(b, 6)) * P8 + readu8(b, 10)
	local c = byteswap(readu32(b, 11)) * P8 + readu8(b, 15)
	return t, a, c
end

local function writeTriple(b: buffer, off: number, t: number, a: number, c: number)
	writeu8(b, off, t // P40)
	writeu32(b, off + 1, byteswap((t // P8) % P32))
	writeu8(b, off + 5, t % P8)
	writeu32(b, off + 6, byteswap(a // P8))
	writeu8(b, off + 10, a % P8)
	writeu32(b, off + 11, byteswap(c // P8))
	writeu8(b, off + 15, c % P8)
end

local function uuidText(t: number, a: number, c: number): string
	return string.format(
		"%08x-%04x-%04x-%04x-%04x%08x",
		t // P16,
		t % P16,
		a // P24,
		(a // P8) % P16,
		(a % P8) * P8 + c // P32,
		c % P32
	)
end

local function ulidText(t: number, a: number, c: number): string
	return encTime(t) .. enc40(a) .. enc40(c)
end

local UUID_PATTERN =
	"^(%x%x%x%x%x%x%x%x)%-(%x%x%x%x)%-(%x%x%x%x)%-(%x%x%x%x)%-(%x%x%x%x)(%x%x%x%x%x%x%x%x)$"

-- Reads a UUID (canonical, uppercase, braced or URN) or a ULID. Returns
-- (kind, t, a, c) or nil and a message.
local function decode(s): (string?, any, number?, number?)
	if type(s) ~= "string" then
		return nil, "ID must be a string"
	end
	local n = #s
	if n == 26 then
		local v = B32VAL
		local t = 0
		for i = 1, 10 do
			local d = v[sbyte(s, i)]
			if not d then
				return nil, "ULID has a character outside Crockford Base32"
			end
			t = t * 32 + d
		end
		if t >= 281474976710656 then
			return nil, "ULID is larger than 128 bits (its first character must be 0 to 7)"
		end
		local a, c = 0, 0
		for i = 11, 18 do
			local d = v[sbyte(s, i)]
			if not d then
				return nil, "ULID has a character outside Crockford Base32"
			end
			a = a * 32 + d
		end
		for i = 19, 26 do
			local d = v[sbyte(s, i)]
			if not d then
				return nil, "ULID has a character outside Crockford Base32"
			end
			c = c * 32 + d
		end
		return "ulid", t, a, c
	end
	local body = s
	if n == 38 then
		if sbyte(s, 1) ~= 123 or sbyte(s, 38) ~= 125 then
			return nil, "a 38-character UUID must be in braces"
		end
		body = ssub(s, 2, 37)
	elseif n == 45 then
		if slower(ssub(s, 1, 9)) ~= "urn:uuid:" then
			return nil, "a 45-character UUID must start with urn:uuid:"
		end
		body = ssub(s, 10)
	elseif n ~= 36 then
		return nil, "not a UUID (36 characters) or a ULID (26 characters)"
	end
	local g1, g2, g3, g4, g5, g6 = smatch(body, UUID_PATTERN)
	if not g1 then
		return nil, "UUID must be 32 hex digits in groups of 8-4-4-4-12"
	end
	local n1, n2, n3, n4, n5, n6 =
		tonumber(g1, 16),
		tonumber(g2, 16),
		tonumber(g3, 16),
		tonumber(g4, 16),
		tonumber(g5, 16),
		tonumber(g6, 16)
	local t = n1 * P16 + n2
	local a = n3 * P24 + n4 * P8 + n5 // P8
	local c = (n5 % P8) * P32 + n6
	return "uuid", t, a, c
end

local VARIANTS = {
	"ncs",
	"ncs",
	"ncs",
	"ncs",
	"ncs",
	"ncs",
	"ncs",
	"ncs",
	"rfc",
	"rfc",
	"rfc",
	"rfc",
	"microsoft",
	"microsoft",
	"future",
	"future",
}

-- Reads an ID. Returns { kind = "uuid" | "ulid", version, variant, time,
-- canonical } or nil and a message. version and variant are set for UUIDs;
-- time (Unix milliseconds) for v7 UUIDs and ULIDs.
function Id.parse(s)
	local kind, t, a, c = decode(s)
	if not kind then
		return nil, t
	end
	if kind == "ulid" then
		return { kind = "ulid", time = t, canonical = ulidText(t, a, c) }
	end
	local version = a // 2 ^ 36
	local variant = VARIANTS[(a // 2 ^ 20) % 16 + 1]
	return {
		kind = "uuid",
		version = version,
		variant = variant,
		time = if version == 7 and variant == "rfc" then t else nil,
		canonical = uuidText(t, a, c),
	}
end

-- Whether s is a UUID or ULID in a form Id.parse reads.
function Id.isValid(s): boolean
	return decode(s) ~= nil
end

-- The same 128 bits as a canonical UUID. Takes a ULID or a UUID.
function Id.toUuid(s): (string?, string?)
	local kind, t, a, c = decode(s)
	if not kind then
		return nil, t
	end
	return uuidText(t, a, c)
end

-- The same 128 bits as a ULID. Takes a UUID or a ULID.
function Id.toUlid(s): (string?, string?)
	local kind, t, a, c = decode(s)
	if not kind then
		return nil, t
	end
	return ulidText(t, a, c)
end

-- A ULID's time in Unix milliseconds.
function Id.ulidTime(s): (number?, string?)
	if type(s) ~= "string" or #s ~= 26 then
		return nil, "not a ULID (26 characters)"
	end
	local kind, t = decode(s)
	if not kind then
		return nil, t
	end
	return t
end

-- -1, 0 or 1 by the 128-bit values, which is time order for v7 UUIDs and
-- ULIDs. A UUID and a ULID with the same bits compare equal.
function Id.compare(x, y): (number?, string?)
	local kx, t1, a1, c1 = decode(x)
	if not kx then
		return nil, "first ID: " .. t1
	end
	local ky, t2, a2, c2 = decode(y)
	if not ky then
		return nil, "second ID: " .. t2
	end
	if t1 ~= t2 then
		return if t1 < t2 then -1 else 1
	elseif a1 ~= a2 then
		return if a1 < a2 then -1 else 1
	elseif c1 ~= c2 then
		return if c1 < c2 then -1 else 1
	end
	return 0
end

------------------------------------------------------------------------------
-- Generators

Id.NIL = "00000000-0000-0000-0000-000000000000"
Id.MAX = "ffffffff-ffff-ffff-ffff-ffffffffffff"
Id.NS = {
	dns = "6ba7b810-9dad-11d1-80b4-00c04fd430c8",
	url = "6ba7b811-9dad-11d1-80b4-00c04fd430c8",
	oid = "6ba7b812-9dad-11d1-80b4-00c04fd430c8",
	x500 = "6ba7b814-9dad-11d1-80b4-00c04fd430c8",
}

local B = bcreate(16)

-- A random UUID.
function Id.uuid4(): string
	randomInto(B, 0, 16)
	writeu8(B, 6, bor(band(readu8(B, 6), 0x0f), 0x40))
	writeu8(B, 8, bor(band(readu8(B, 8), 0x3f), 0x80))
	return format(B)
end

local last7, counter7 = -1, 0

-- A UUID that sorts by creation time: 48-bit Unix ms, a 12-bit counter that
-- starts at a random value below 2048 each millisecond (RFC 9562 section 6.2,
-- method 1), then 62 random bits. When the counter runs out the timestamp
-- moves one millisecond ahead.
function Id.uuid7(): string
	local ms = floor(Id.now())
	randomInto(B, 6, 10)
	if ms > last7 then
		last7 = ms
		counter7 = band(readu8(B, 6) * 256 + readu8(B, 7), 0x7ff)
	else
		counter7 += 1
		if counter7 > 0xfff then
			last7 += 1
			counter7 = band(readu8(B, 6) * 256 + readu8(B, 7), 0x7ff)
		end
	end
	local t = last7
	writeu8(B, 0, t // P40)
	writeu32(B, 1, byteswap((t // P8) % P32))
	writeu8(B, 5, t % P8)
	writeu8(B, 6, 0x70 + counter7 // 256)
	writeu8(B, 7, counter7 % 256)
	writeu8(B, 8, bor(band(readu8(B, 8), 0x3f), 0x80))
	return format(B)
end

local function resolveNamespace(ns)
	if type(ns) == "string" then
		local named = Id.NS[slower(ns)]
		if named then
			ns = named
		end
	end
	local kind, t, a, c = decode(ns)
	if not kind then
		return nil, "Namespace: " .. t
	end
	return t, a, c
end

-- The longest name hashed unless the caller passes a larger limit.
Id.NAME_LIMIT = 4096

local function nameBased(ns, name, hash, version: number, limit): (string?, string?)
	local t, a, c = resolveNamespace(ns)
	if not t then
		return nil, a
	end
	if type(name) ~= "string" then
		return nil, "Name must be a string"
	end
	limit = plain(limit)
	if limit == nil then
		limit = Id.NAME_LIMIT
	elseif type(limit) ~= "number" or limit ~= limit then
		return nil, "the name limit must be a number of bytes"
	end
	if #name > limit then
		return nil, string.format("Name is %d bytes, over the limit of %d", #name, limit)
	end
	local b = bcreate(16 + #name)
	writeTriple(b, 0, t, a, c)
	writestring(b, 16, name)
	local digest, err = hash(b)
	if digest == nil then
		return nil, err
	end
	local d = bfromstring(digest)
	writeu8(d, 6, bor(band(readu8(d, 6), 0x0f), version * 16))
	writeu8(d, 8, bor(band(readu8(d, 8), 0x3f), 0x80))
	return format(d)
end

-- The UUID of a name in a namespace (a UUID, or dns, url, oid or x500),
-- the same everywhere: version 5 hashes with SHA-1, version 3 with MD5. Names
-- longer than `limit` bytes (a number or integer, default Id.NAME_LIMIT) fail.
function Id.uuid5(ns, name: string, limit: number?): (string?, string?)
	return nameBased(ns, name, sha1, 5, limit)
end

function Id.uuid3(ns, name: string, limit: number?): (string?, string?)
	return nameBased(ns, name, md5, 3, limit)
end

local lastU = -1
local hiU, loU = 0, 0
local prefixU = ""

-- A ULID: 48-bit Unix ms then 80 random bits. Monotonic (the default): within
-- one millisecond each ULID adds one to the previous random part, and fails if
-- that would overflow. { monotonic = false } draws fresh random bits every time.
function Id.ulid(options: { monotonic: boolean? }?): (string?, string?)
	local ms = floor(Id.now())
	if type(options) == "table" and options.monotonic == false then
		randomInto(B, 6, 10)
		local _, a, c = tripleOf(B)
		return encTime(ms) .. enc40(a) .. enc40(c)
	end
	if ms > lastU then
		randomInto(B, 6, 10)
		local _, a, c = tripleOf(B)
		lastU, hiU, loU = ms, a, c
		prefixU = encTime(ms)
	else
		if loU < P40 - 1 then
			loU += 1
		elseif hiU < P40 - 1 then
			hiU, loU = hiU + 1, 0
		else
			return nil, "monotonic ULID overflow: too many ULIDs in one millisecond"
		end
	end
	return prefixU .. enc40(hiU) .. enc40(loU)
end

------------------------------------------------------------------------------
-- Startup: seed from 2,048 jitter samples, then refine the clock anchor

do
	local t = clock()
	rekey(2048)
	Id.seedSeconds = clock() - t
end
startRefining()

-- internals for tests
Id._clockState = function()
	return { T0 = T0, lo = lo, hi = hi, refining = refining, settled = settled, spun = spun }
end
Id._refineStep = refineStep
Id._decode = decode
Id._rekey = rekey

return Id
