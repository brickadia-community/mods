--!nonstrict
-- SHA-512 (FIPS 180-4) on the game's native 64-bit `integer` type, whose
-- arithmetic wraps, so the code follows the spec with no word splitting.
--
-- Same state interface as sha256.luau: a table of eight words.

local band, bxor, rrotate, rshift, bswap =
	integer.band, integer.bxor, integer.rrotate, integer.rshift, integer.bswap
local bcreate, blen, bcopy, readinteger, writeinteger, writeu32, writeu8 =
	buffer.create,
	buffer.len,
	buffer.copy,
	buffer.readinteger,
	buffer.writeinteger,
	buffer.writeu32,
	buffer.writeu8
local byteswap = bit32.byteswap

-- stylua: ignore
local K = {
	0x428a2f98d728ae22i, 0x7137449123ef65cdi, 0xb5c0fbcfec4d3b2fi, 0xe9b5dba58189dbbci,
	0x3956c25bf348b538i, 0x59f111f1b605d019i, 0x923f82a4af194f9bi, 0xab1c5ed5da6d8118i,
	0xd807aa98a3030242i, 0x12835b0145706fbei, 0x243185be4ee4b28ci, 0x550c7dc3d5ffb4e2i,
	0x72be5d74f27b896fi, 0x80deb1fe3b1696b1i, 0x9bdc06a725c71235i, 0xc19bf174cf692694i,
	0xe49b69c19ef14ad2i, 0xefbe4786384f25e3i, 0x0fc19dc68b8cd5b5i, 0x240ca1cc77ac9c65i,
	0x2de92c6f592b0275i, 0x4a7484aa6ea6e483i, 0x5cb0a9dcbd41fbd4i, 0x76f988da831153b5i,
	0x983e5152ee66dfabi, 0xa831c66d2db43210i, 0xb00327c898fb213fi, 0xbf597fc7beef0ee4i,
	0xc6e00bf33da88fc2i, 0xd5a79147930aa725i, 0x06ca6351e003826fi, 0x142929670a0e6e70i,
	0x27b70a8546d22ffci, 0x2e1b21385c26c926i, 0x4d2c6dfc5ac42aedi, 0x53380d139d95b3dfi,
	0x650a73548baf63dei, 0x766a0abb3c77b2a8i, 0x81c2c92e47edaee6i, 0x92722c851482353bi,
	0xa2bfe8a14cf10364i, 0xa81a664bbc423001i, 0xc24b8b70d0f89791i, 0xc76c51a30654be30i,
	0xd192e819d6ef5218i, 0xd69906245565a910i, 0xf40e35855771202ai, 0x106aa07032bbd1b8i,
	0x19a4c116b8d2d0c8i, 0x1e376c085141ab53i, 0x2748774cdf8eeb99i, 0x34b0bcb5e19b48a8i,
	0x391c0cb3c5c95a63i, 0x4ed8aa4ae3418acbi, 0x5b9cca4f7763e373i, 0x682e6ff3d6b2b8a3i,
	0x748f82ee5defb2fci, 0x78a5636f43172f60i, 0x84c87814a1f0ab72i, 0x8cc702081a6439eci,
	0x90befffa23631e28i, 0xa4506cebde82bde9i, 0xbef9a3f7b2c67915i, 0xc67178f2e372532bi,
	0xca273eceea26619ci, 0xd186b8c721c0c207i, 0xeada7dd6cde0eb1ei, 0xf57d4f7fee6ed178i,
	0x06f067aa72176fbai, 0x0a637dc5a2c898a6i, 0x113f9804bef90daei, 0x1b710b35131c471bi,
	0x28db77f523047d84i, 0x32caab7b40c72493i, 0x3c9ebe0a15c9bebci, 0x431d67c49c100d4ci,
	0x4cc5d4becb3e42b6i, 0x597f299cfc657e2ai, 0x5fcb6fab3ad6faeci, 0x6c44198c4a475817i,
}

-- stylua: ignore
local IV = {
	0x6a09e667f3bcc908i, 0xbb67ae8584caa73bi, 0x3c6ef372fe94f82bi, 0xa54ff53a5f1d36f1i,
	0x510e527fade682d1i, 0x9b05688c2b3e6c1fi, 0x1f83d9abfb41bd6bi, 0x5be0cd19137e2179i,
}

local W = table.create(80, 0i)

local Sha512 = { BLOCK = 128, SIZE = 64, NAME = "sha512" }

function Sha512.init()
	return table.clone(IV)
end

function Sha512.copy(dst, src)
	table.move(src, 1, 8, 1, dst)
end

function Sha512.compress(state, buf: buffer, off: number, count: number)
	local h0, h1, h2, h3, h4, h5, h6, h7 =
		state[1], state[2], state[3], state[4], state[5], state[6], state[7], state[8]
	for blockStart = off, off + (count - 1) * 128, 128 do
		for i = 1, 16 do
			W[i] = bswap(readinteger(buf, blockStart + i * 8 - 8))
		end
		for i = 17, 80 do
			local w15, w2 = W[i - 15], W[i - 2]
			W[i] = W[i - 16]
				+ bxor(rrotate(w15, 1i), rrotate(w15, 8i), rshift(w15, 7i))
				+ W[i - 7]
				+ bxor(rrotate(w2, 19i), rrotate(w2, 61i), rshift(w2, 6i))
		end
		local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
		for i = 1, 80 do
			local t1 = h
				+ bxor(rrotate(e, 14i), rrotate(e, 18i), rrotate(e, 41i))
				+ bxor(g, band(e, bxor(f, g)))
				+ K[i]
				+ W[i]
			local t2 = bxor(rrotate(a, 28i), rrotate(a, 34i), rrotate(a, 39i))
				+ bxor(band(a, b), band(a, c), band(b, c))
			h, g, f = g, f, e
			e = d + t1
			d, c, b = c, b, a
			a = t1 + t2
		end
		h0, h1, h2, h3 = h0 + a, h1 + b, h2 + c, h3 + d
		h4, h5, h6, h7 = h4 + e, h5 + f, h6 + g, h7 + h
	end
	state[1], state[2], state[3], state[4], state[5], state[6], state[7], state[8] =
		h0, h1, h2, h3, h4, h5, h6, h7
end

function Sha512.write(state, out: buffer, off: number)
	for i = 1, 8 do
		writeinteger(out, off + i * 8 - 8, bswap(state[i]))
	end
end

-- See Sha256.finish; `prefixLen` is a multiple of 128 here.
function Sha512.finish(state, buf: buffer, off: number, len: number, prefixLen: number): buffer
	local full = len // 128
	if full > 0 then
		Sha512.compress(state, buf, off, full)
	end
	local rest = len - full * 128
	local tailLen = if rest < 112 then 128 else 256
	local tail = bcreate(tailLen)
	bcopy(tail, 0, buf, off + full * 128, rest)
	writeu8(tail, rest, 0x80)
	-- The length field is 128 bits; byte counts stay far below 2^53, so the
	-- top 64 bits are zero.
	local bits = (prefixLen + len) * 8
	writeu32(tail, tailLen - 8, byteswap(bits // 4294967296))
	writeu32(tail, tailLen - 4, byteswap(bits % 4294967296))
	Sha512.compress(state, tail, 0, tailLen // 128)
	local out = bcreate(64)
	Sha512.write(state, out, 0)
	return out
end

function Sha512.digest(buf: buffer): buffer
	return Sha512.finish(Sha512.init(), buf, 0, blen(buf), 0)
end

return Sha512
