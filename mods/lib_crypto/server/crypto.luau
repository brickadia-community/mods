--!nonstrict
-- Public Lua API of the crypto library. Inputs are byte strings or buffers;
-- results are byte strings (use Crypto.hex or Crypto.base64url for text).
--
--   local Crypto = require("./crypto")
--   Crypto.hex(Crypto.sha256("abc"))       -- "ba7816bf..."
--   Crypto.hmac("sha256", key, message)    -- 32 raw bytes
--   Crypto.equal(tagA, tagB)               -- constant-time compare
--   local ct, tag = Crypto.xchacha20poly1305.encrypt(key, nonce24, plain, aad)
--   Crypto.xchacha20poly1305.decrypt(key, nonce24, ct, tag, aad) -- nil if changed
--
-- Wrong key or nonce sizes raise an error; a failed tag check returns nil.
-- Calls over the size and work limits below return nil and a message, so one
-- call never stalls the server for long; Crypto.pbkdf2Job spreads PBKDF2
-- over several ticks.

local Helpers = require("@lib_helpers/server/api")
local Bytes = require("./bytes")
local crc32 = require("./crc32")
local Sha256 = require("./sha256")
local Sha512 = require("./sha512")
local Sha1 = require("./sha1")
local Md5 = require("./md5")
local Mac = require("./mac")
local ChaCha = require("./chacha20")
local Poly1305 = require("./poly1305")
local Aead = require("./aead")

local buf, tostr = Bytes.buf, buffer.tostring
-- the game's integer type reads as a plain number wherever a call takes a number
local plain, whole = Helpers.plain, Helpers.whole

-- MD5 and SHA-1 are broken (practical collisions): they are here for formats that
-- name them, such as UUID versions 3 and 5 and HMAC-SHA1 for TOTP.
local HASHES = { sha256 = Sha256, sha512 = Sha512, sha1 = Sha1, md5 = Md5 }

local function hashOf(name: string)
	local H = HASHES[name]
	if H == nil then
		error("unknown hash '" .. tostring(name) .. "' (expected sha256, sha512, sha1, or md5)", 3)
	end
	return H
end

local function optBuf(v)
	if v == nil then
		return nil
	end
	return buf(v)
end

local Crypto = {}

-- Bytes one call hashes, MACs or encrypts, all inputs together: about 0.1 s
-- of SHA-256, the slowest of them.
Crypto.MAX_BYTES = 262144
-- PBKDF2 limits: iterations times output blocks (hash outputs) that
-- Crypto.pbkdf2 runs in one call (about 0.2 s), and the longest key.
Crypto.MAX_PBKDF2_WORK = 4096
Crypto.MAX_PBKDF2_LENGTH = 1024

local function size(v): number
	local t = type(v)
	if t == "string" then
		return #v
	elseif t == "buffer" then
		return buffer.len(v)
	end
	return 0 -- nil, or a type buf() refuses with its own error
end

-- nil when n bytes of input fit in MAX_BYTES, else the message to return.
local function overLimit(name: string, n: number): string?
	if n > Crypto.MAX_BYTES then
		return string.format(
			"%s: %d bytes of input, over Crypto.MAX_BYTES (%d)",
			name,
			n,
			Crypto.MAX_BYTES
		)
	end
	return nil
end

-- The same for the inputs together.
local function tooBig(name: string, ...): string?
	local n = 0
	for i = 1, select("#", ...) do
		n += size((select(i, ...)))
	end
	return overLimit(name, n)
end

-- The bytes of an input that is hashed again for each block of len bytes of output.
local function perBlock(H, v, len: number): number
	return size(v) * math.max(math.ceil(len / H.SIZE), 1)
end

Crypto.hex = Bytes.hex
Crypto.unhex = Bytes.unhex
Crypto.base64 = Bytes.base64
Crypto.base64url = Bytes.base64url
Crypto.equal = Bytes.equal
Crypto.crc32 = crc32

function Crypto.sha256(data): (string?, string?)
	local err = tooBig("sha256", data)
	if err then
		return nil, err
	end
	return tostr(Sha256.digest(buf(data)))
end

function Crypto.sha512(data): (string?, string?)
	local err = tooBig("sha512", data)
	if err then
		return nil, err
	end
	return tostr(Sha512.digest(buf(data)))
end

-- Legacy hashes, for compatibility only: never use them to protect anything.
function Crypto.sha1(data): (string?, string?)
	local err = tooBig("sha1", data)
	if err then
		return nil, err
	end
	return tostr(Sha1.digest(buf(data)))
end

function Crypto.md5(data): (string?, string?)
	local err = tooBig("md5", data)
	if err then
		return nil, err
	end
	return tostr(Md5.digest(buf(data)))
end

-- `name` is "sha256", "sha512", "sha1", or "md5".
function Crypto.hash(name: string, data): (string?, string?)
	local H = hashOf(name)
	local err = tooBig("hash", data)
	if err then
		return nil, err
	end
	return tostr(H.digest(buf(data)))
end

function Crypto.hmac(name: string, key, data): (string?, string?)
	local H = hashOf(name)
	local err = tooBig("hmac", key, data)
	if err then
		return nil, err
	end
	return tostr(Mac.hmac(H, buf(key), buf(data)))
end

-- length as a plain number; anything else raises, as a wrong argument type does.
local function lengthOf(name: string, length): number
	local n = plain(length)
	if type(n) ~= "number" then
		error(name .. ": expected a number of bytes for length, got " .. typeof(n), 3)
	end
	return n
end

-- HKDF-Extract then Expand. An empty or nil salt means a block of zeros, as
-- RFC 5869 says. Returns nil when `length` is over 255 hash outputs.
function Crypto.hkdf(name: string, ikm, salt, info, length: number): (string?, string?)
	local H = hashOf(name)
	local len = lengthOf("hkdf", length)
	local err = overLimit("hkdf", size(ikm) + size(salt) + perBlock(H, info, len))
	if err then
		return nil, err
	end
	local out = Mac.hkdf(H, buf(ikm), optBuf(salt), optBuf(info), len)
	return out and tostr(out)
end

function Crypto.hkdfExtract(name: string, salt, ikm): (string?, string?)
	local H = hashOf(name)
	local err = tooBig("hkdfExtract", salt, ikm)
	if err then
		return nil, err
	end
	return tostr(Mac.hkdfExtract(H, optBuf(salt), buf(ikm)))
end

function Crypto.hkdfExpand(name: string, prk, info, length: number): (string?, string?)
	local H = hashOf(name)
	local len = lengthOf("hkdfExpand", length)
	local err = overLimit("hkdfExpand", size(prk) + perBlock(H, info, len))
	if err then
		return nil, err
	end
	local out = Mac.hkdfExpand(H, buf(prk), optBuf(info), len)
	return out and tostr(out)
end

-- The checks pbkdf2 and pbkdf2Job share: the message to return, or nil when the arguments
-- are good, then the iteration count and length as plain numbers.
local function pbkdf2Problem(
	H,
	name: string,
	password,
	salt,
	iterations,
	length
): (string?, number, number)
	local n, len = whole(iterations, 1), whole(length, 1)
	if not n then
		return name .. ": iterations must be a whole number of at least 1", 0, 0
	end
	if not len then
		return name .. ": length must be a whole number of at least 1", 0, 0
	end
	if len > Crypto.MAX_PBKDF2_LENGTH then
		return string.format(
			"%s: length %d is over Crypto.MAX_PBKDF2_LENGTH (%d)",
			name,
			len,
			Crypto.MAX_PBKDF2_LENGTH
		),
			0,
			0
	end
	return overLimit(name, size(password) + perBlock(H, salt, len)), n, len
end

-- Slow by design: each iteration is two compressions, and it runs to the end
-- before it returns. Work over MAX_PBKDF2_WORK returns nil and a message:
-- use pbkdf2Job for that. Returns nil for a bad iteration count or length.
function Crypto.pbkdf2(
	name: string,
	password,
	salt,
	iterations: number,
	length: number
): (string?, string?)
	local H = hashOf(name)
	local err
	err, iterations, length = pbkdf2Problem(H, "pbkdf2", password, salt, iterations, length)
	if err then
		return nil, err
	end
	local work = iterations * math.ceil(length / H.SIZE)
	if work > Crypto.MAX_PBKDF2_WORK then
		return nil,
			string.format(
				"pbkdf2: %d iterations x %d blocks is over "
					.. "Crypto.MAX_PBKDF2_WORK (%d); use Crypto.pbkdf2Job",
				iterations,
				math.ceil(length / H.SIZE),
				Crypto.MAX_PBKDF2_WORK
			)
	end
	local out = Mac.pbkdf2(H, buf(password), buf(salt), iterations, length)
	return out and tostr(out)
end

-- PBKDF2 in steps, for keys too slow to derive in one tick:
--
--   local job = Crypto.pbkdf2Job("sha256", password, salt, 100000, 32)
--   while not job:step(250) do task.wait() end -- about 13 ms a tick
--   local key = job.result
--
-- job:step(n) runs at most n iterations (n rounded down) and returns true once
-- job.result (a byte string) is ready. job:save() returns the progress as a table of
-- strings and numbers; pass it as `resume` to a new job with the same
-- arguments to carry on from there. Returns nil and a message for a bad
-- iteration count or length, or inputs over the limits.
local Job = {}
Job.__index = Job

function Job:step(n: number): boolean
	if self.result then
		return true
	end
	n = plain(n)
	if type(n) ~= "number" or n ~= n then
		error("step: expected a number of iterations, got " .. typeof(n), 2)
	end
	if self.job:step(n) then
		self.result = tostr(self.job.result)
		self.job = nil
		return true
	end
	return false
end

function Job:save()
	if self.result then
		return nil
	end
	return self.job:save()
end

local function checkResume(H, iterations: number, length: number, r)
	local size = H.SIZE
	local blocks = math.ceil(length / size)
	local ok = type(r) == "table"
		and type(r.index) == "number"
		and r.index % 1 == 0
		and r.index >= 1
		and r.index <= blocks
		and type(r.done) == "number"
		and r.done % 1 == 0
		and r.done >= 0
		and r.done < iterations
		and type(r.u) == "string"
		and #r.u == size
		and type(r.acc) == "string"
		and #r.acc == size
		and type(r.out) == "string"
		and #r.out == blocks * size
	if not ok then
		error("pbkdf2Job: resume is not the save() of a job with these arguments", 3)
	end
end

function Crypto.pbkdf2Job(name: string, password, salt, iterations: number, length: number, resume)
	local H = hashOf(name)
	local err
	err, iterations, length = pbkdf2Problem(H, "pbkdf2Job", password, salt, iterations, length)
	if err then
		return nil, err
	end
	if resume ~= nil then
		checkResume(H, iterations, length, resume)
	end
	local job = Mac.pbkdf2Job(H, buf(password), buf(salt), iterations, length, resume)
	if job == nil then
		return nil, "pbkdf2Job: bad iteration count or length"
	end
	return setmetatable({ job = job, result = nil }, Job)
end

-- Raw stream ciphers: `data` XORed with the keystream from block `counter`
-- (default 0). Keys are 32 bytes; nonces 12 (ChaCha20) or 24 (XChaCha20).
function Crypto.chacha20(key, nonce, data, counter: number?): (string?, string?)
	local err = tooBig("chacha20", data)
	if err then
		return nil, err
	end
	return tostr(ChaCha.xor(buf(key), buf(nonce), plain(counter) or 0, buf(data)))
end

function Crypto.xchacha20(key, nonce, data, counter: number?): (string?, string?)
	local err = tooBig("xchacha20", data)
	if err then
		return nil, err
	end
	return tostr(ChaCha.xxor(buf(key), buf(nonce), plain(counter) or 0, buf(data)))
end

-- A 32-byte subkey from a 32-byte key and a 16-byte nonce.
function Crypto.hchacha20(key, nonce): string
	return tostr(ChaCha.hchacha(buf(key), buf(nonce)))
end

-- One-time authenticator: never reuse a key for two messages.
function Crypto.poly1305(key, data): (string?, string?)
	local err = tooBig("poly1305", data)
	if err then
		return nil, err
	end
	return tostr(Poly1305.mac(buf(key), buf(data)))
end

local function aeadApi(encrypt, decrypt)
	return {
		-- Returns ciphertext, tag (16 bytes). Over MAX_BYTES: nil, nil and a
		-- message, so the message is never taken for a tag.
		encrypt = function(key, nonce, plain, aad): (string?, string?, string?)
			local err = tooBig("encrypt", plain, aad)
			if err then
				return nil, nil, err
			end
			local ct, tag = encrypt(buf(key), buf(nonce), buf(plain), buf(aad or ""))
			return tostr(ct), tostr(tag)
		end,
		-- Returns the plaintext, or nil when anything was changed.
		decrypt = function(key, nonce, ct, tag, aad): (string?, string?)
			local err = tooBig("decrypt", ct, aad)
			if err then
				return nil, err
			end
			local plain = decrypt(buf(key), buf(nonce), buf(ct), buf(tag), buf(aad or ""))
			return plain and tostr(plain)
		end,
	}
end

-- RFC 8439, 12-byte nonce: for interop. Random nonces are unsafe at this size.
Crypto.chacha20poly1305 = aeadApi(Aead.encrypt, Aead.decrypt)
-- 24-byte nonce, safe to pick at random: the default AEAD.
Crypto.xchacha20poly1305 = aeadApi(Aead.xencrypt, Aead.xdecrypt)

return Crypto
