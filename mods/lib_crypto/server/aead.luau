--!nonstrict
-- ChaCha20-Poly1305 (RFC 8439 section 2.8) and XChaCha20-Poly1305
-- (draft-irtf-cfrg-xchacha). Arguments and results are buffers.

local ChaCha = require("./chacha20")
local Poly1305 = require("./poly1305")
local Bytes = require("./bytes")

local bcreate, blen, bcopy, writeu32 = buffer.create, buffer.len, buffer.copy, buffer.writeu32

local Aead = {}

-- The Poly1305 key is the first 32 bytes of keystream block 0.
local function polyKey(key: buffer, nonce: buffer): buffer
	local otk = bcreate(32)
	ChaCha.xorInto(key, nonce, 0, bcreate(32), 0, 32, otk, 0)
	return otk
end

-- aad || pad16 || ciphertext || pad16 || le64(len aad) || le64(len ciphertext)
local function tagOf(otk: buffer, aad: buffer, ct: buffer): buffer
	local aLen, cLen = blen(aad), blen(ct)
	local aPad = (aLen + 15) // 16 * 16
	local cPad = (cLen + 15) // 16 * 16
	local m = bcreate(aPad + cPad + 16)
	bcopy(m, 0, aad, 0, aLen)
	bcopy(m, aPad, ct, 0, cLen)
	-- Lengths stay far below 2^32, so the high words are zero.
	writeu32(m, aPad + cPad, aLen)
	writeu32(m, aPad + cPad + 8, cLen)
	return Poly1305.mac(otk, m)
end

-- Returns ciphertext, tag (16 bytes).
function Aead.encrypt(key: buffer, nonce: buffer, plain: buffer, aad: buffer): (buffer, buffer)
	local otk = polyKey(key, nonce)
	local ct = ChaCha.xor(key, nonce, 1, plain)
	return ct, tagOf(otk, aad, ct)
end

-- Returns the plaintext, or nil when the tag doesn't match. Nothing is
-- decrypted before the tag checks out.
function Aead.decrypt(key: buffer, nonce: buffer, ct: buffer, tag: buffer, aad: buffer): buffer?
	local otk = polyKey(key, nonce)
	if blen(tag) ~= 16 or not Bytes.equal(tagOf(otk, aad, ct), tag) then
		return nil
	end
	return ChaCha.xor(key, nonce, 1, ct)
end

-- XChaCha20-Poly1305: HChaCha20 turns the key and the first 16 nonce bytes
-- into a subkey, then the last 8 nonce bytes make a 12-byte nonce.
function Aead.xencrypt(key: buffer, nonce: buffer, plain: buffer, aad: buffer): (buffer, buffer)
	local subkey, nonce12 = ChaCha.xsetup(key, nonce)
	return Aead.encrypt(subkey, nonce12, plain, aad)
end

function Aead.xdecrypt(key: buffer, nonce: buffer, ct: buffer, tag: buffer, aad: buffer): buffer?
	local subkey, nonce12 = ChaCha.xsetup(key, nonce)
	return Aead.decrypt(subkey, nonce12, ct, tag, aad)
end

return Aead
