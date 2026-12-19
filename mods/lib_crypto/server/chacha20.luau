--!nonstrict
-- ChaCha20 (RFC 8439), HChaCha20 and XChaCha20 (draft-irtf-cfrg-xchacha) on
-- 32-bit words held in numbers, with bit32.

local bxor, lrotate = bit32.bxor, bit32.lrotate
local bcreate, blen, readu32, writeu32, readu8, writeu8 =
	buffer.create, buffer.len, buffer.readu32, buffer.writeu32, buffer.readu8, buffer.writeu8

local M32 = 4294967296
-- "expand 32-byte k"
local C0, C1, C2, C3 = 0x61707865, 0x3320646e, 0x79622d32, 0x6b206574

-- The 20 rounds. Sums are left unreduced: bit32 reduces its arguments mod
-- 2^32, and each word gains less than 2^38 over 20 rounds, so the values stay
-- exact. Callers reduce the words they output.
-- stylua: ignore
local function rounds(x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14, x15)
	for _ = 1, 10 do
		-- columns
		x0 += x4; x12 = lrotate(bxor(x12, x0), 16); x8 += x12; x4 = lrotate(bxor(x4, x8), 12)
		x0 += x4; x12 = lrotate(bxor(x12, x0), 8); x8 += x12; x4 = lrotate(bxor(x4, x8), 7)
		x1 += x5; x13 = lrotate(bxor(x13, x1), 16); x9 += x13; x5 = lrotate(bxor(x5, x9), 12)
		x1 += x5; x13 = lrotate(bxor(x13, x1), 8); x9 += x13; x5 = lrotate(bxor(x5, x9), 7)
		x2 += x6; x14 = lrotate(bxor(x14, x2), 16); x10 += x14; x6 = lrotate(bxor(x6, x10), 12)
		x2 += x6; x14 = lrotate(bxor(x14, x2), 8); x10 += x14; x6 = lrotate(bxor(x6, x10), 7)
		x3 += x7; x15 = lrotate(bxor(x15, x3), 16); x11 += x15; x7 = lrotate(bxor(x7, x11), 12)
		x3 += x7; x15 = lrotate(bxor(x15, x3), 8); x11 += x15; x7 = lrotate(bxor(x7, x11), 7)
		-- diagonals
		x0 += x5; x15 = lrotate(bxor(x15, x0), 16); x10 += x15; x5 = lrotate(bxor(x5, x10), 12)
		x0 += x5; x15 = lrotate(bxor(x15, x0), 8); x10 += x15; x5 = lrotate(bxor(x5, x10), 7)
		x1 += x6; x12 = lrotate(bxor(x12, x1), 16); x11 += x12; x6 = lrotate(bxor(x6, x11), 12)
		x1 += x6; x12 = lrotate(bxor(x12, x1), 8); x11 += x12; x6 = lrotate(bxor(x6, x11), 7)
		x2 += x7; x13 = lrotate(bxor(x13, x2), 16); x8 += x13; x7 = lrotate(bxor(x7, x8), 12)
		x2 += x7; x13 = lrotate(bxor(x13, x2), 8); x8 += x13; x7 = lrotate(bxor(x7, x8), 7)
		x3 += x4; x14 = lrotate(bxor(x14, x3), 16); x9 += x14; x4 = lrotate(bxor(x4, x9), 12)
		x3 += x4; x14 = lrotate(bxor(x14, x3), 8); x9 += x14; x4 = lrotate(bxor(x4, x9), 7)
	end
	return x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14, x15
end

local ChaCha = {}

local function check(b: buffer, n: number, what: string)
	if blen(b) ~= n then
		error(string.format("%s must be %d bytes, got %d", what, n, blen(b)), 3)
	end
end

-- XORs `len` bytes of `src` from `srcOff` with the keystream for (key, nonce)
-- starting at block `counter`, into `dst` at `dstOff`.
function ChaCha.xorInto(
	key: buffer,
	nonce: buffer,
	counter: number,
	src: buffer,
	srcOff: number,
	len: number,
	dst: buffer,
	dstOff: number
)
	check(key, 32, "key")
	check(nonce, 12, "nonce")
	local blocks = (len + 63) // 64
	if counter < 0 or counter % 1 ~= 0 or counter + blocks > M32 then
		error("block counter out of range", 2)
	end
	local k0, k1, k2, k3 = readu32(key, 0), readu32(key, 4), readu32(key, 8), readu32(key, 12)
	local k4, k5, k6, k7 = readu32(key, 16), readu32(key, 20), readu32(key, 24), readu32(key, 28)
	local n0, n1, n2 = readu32(nonce, 0), readu32(nonce, 4), readu32(nonce, 8)
	local ctr = counter
	local full = len // 64
	local s, d = srcOff, dstOff
	for _ = 1, full do
		local x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14, x15 =
			rounds(C0, C1, C2, C3, k0, k1, k2, k3, k4, k5, k6, k7, ctr, n0, n1, n2)
		-- bxor reduces the keystream words mod 2^32 for us.
		writeu32(dst, d, bxor(readu32(src, s), x0 + C0))
		writeu32(dst, d + 4, bxor(readu32(src, s + 4), x1 + C1))
		writeu32(dst, d + 8, bxor(readu32(src, s + 8), x2 + C2))
		writeu32(dst, d + 12, bxor(readu32(src, s + 12), x3 + C3))
		writeu32(dst, d + 16, bxor(readu32(src, s + 16), x4 + k0))
		writeu32(dst, d + 20, bxor(readu32(src, s + 20), x5 + k1))
		writeu32(dst, d + 24, bxor(readu32(src, s + 24), x6 + k2))
		writeu32(dst, d + 28, bxor(readu32(src, s + 28), x7 + k3))
		writeu32(dst, d + 32, bxor(readu32(src, s + 32), x8 + k4))
		writeu32(dst, d + 36, bxor(readu32(src, s + 36), x9 + k5))
		writeu32(dst, d + 40, bxor(readu32(src, s + 40), x10 + k6))
		writeu32(dst, d + 44, bxor(readu32(src, s + 44), x11 + k7))
		writeu32(dst, d + 48, bxor(readu32(src, s + 48), x12 + ctr))
		writeu32(dst, d + 52, bxor(readu32(src, s + 52), x13 + n0))
		writeu32(dst, d + 56, bxor(readu32(src, s + 56), x14 + n1))
		writeu32(dst, d + 60, bxor(readu32(src, s + 60), x15 + n2))
		ctr += 1
		s += 64
		d += 64
	end
	local rest = len - full * 64
	if rest > 0 then
		local x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, x10, x11, x12, x13, x14, x15 =
			rounds(C0, C1, C2, C3, k0, k1, k2, k3, k4, k5, k6, k7, ctr, n0, n1, n2)
		local ks = bcreate(64)
		local words = {
			x0 + C0,
			x1 + C1,
			x2 + C2,
			x3 + C3,
			x4 + k0,
			x5 + k1,
			x6 + k2,
			x7 + k3,
			x8 + k4,
			x9 + k5,
			x10 + k6,
			x11 + k7,
			x12 + ctr,
			x13 + n0,
			x14 + n1,
			x15 + n2,
		}
		for i = 1, 16 do
			writeu32(ks, i * 4 - 4, words[i] % M32)
		end
		for i = 0, rest - 1 do
			writeu8(dst, d + i, bxor(readu8(src, s + i), readu8(ks, i)))
		end
	end
end

-- Returns `data` XORed with the keystream; encryption and decryption are the
-- same operation.
function ChaCha.xor(key: buffer, nonce: buffer, counter: number, data: buffer): buffer
	local n = blen(data)
	local out = bcreate(n)
	ChaCha.xorInto(key, nonce, counter, data, 0, n, out, 0)
	return out
end

-- One 64-byte keystream block.
function ChaCha.block(key: buffer, nonce: buffer, counter: number): buffer
	return ChaCha.xor(key, nonce, counter, bcreate(64))
end

-- HChaCha20: a 32-byte subkey from a key and a 16-byte nonce.
function ChaCha.hchacha(key: buffer, nonce: buffer): buffer
	check(key, 32, "key")
	check(nonce, 16, "nonce")
	local x0, x1, x2, x3, _, _, _, _, _, _, _, _, x12, x13, x14, x15 = rounds(
		C0,
		C1,
		C2,
		C3,
		readu32(key, 0),
		readu32(key, 4),
		readu32(key, 8),
		readu32(key, 12),
		readu32(key, 16),
		readu32(key, 20),
		readu32(key, 24),
		readu32(key, 28),
		readu32(nonce, 0),
		readu32(nonce, 4),
		readu32(nonce, 8),
		readu32(nonce, 12)
	)
	local out = bcreate(32)
	local words = { x0, x1, x2, x3, x12, x13, x14, x15 }
	for i = 1, 8 do
		writeu32(out, i * 4 - 4, words[i] % M32)
	end
	return out
end

-- XChaCha20's subkey and 12-byte nonce for a 24-byte nonce.
function ChaCha.xsetup(key: buffer, nonce: buffer): (buffer, buffer)
	check(nonce, 24, "nonce")
	local head = bcreate(16)
	buffer.copy(head, 0, nonce, 0, 16)
	local nonce12 = bcreate(12)
	buffer.copy(nonce12, 4, nonce, 16, 8)
	return ChaCha.hchacha(key, head), nonce12
end

function ChaCha.xxor(key: buffer, nonce: buffer, counter: number, data: buffer): buffer
	local subkey, nonce12 = ChaCha.xsetup(key, nonce)
	return ChaCha.xor(subkey, nonce12, counter, data)
end

return ChaCha
