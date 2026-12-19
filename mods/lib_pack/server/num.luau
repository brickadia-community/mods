--!nonstrict
-- 64-bit integers and short floats for the MessagePack and CBOR codecs. Doubles hold whole
-- numbers exactly up to 2^53; the game's integer type holds signed 64-bit values exactly.

local Num = {}

local TWO32 = 4294967296
local MASK32 = integer.create(4294967295)
local I32 = integer.create(32)
local spack, sunpack = string.pack, string.unpack

-- Whether v is a whole number the integer encodings can carry: a number from -2^64 to just
-- under 2^64, or an integer value. -0 counts as a float.
function Num.isWhole(v): boolean
	if typeof(v) == "integer" then
		return true
	end
	return v % 1 == 0
		and v >= -18446744073709551616
		and v < 18446744073709551616
		and not (v == 0 and 1 / v < 0)
end

-- Splits a whole value into a sign and the high and low 32 bits of its argument: v itself
-- when v >= 0, else -1 - v (the CBOR form of a negative integer).
function Num.split(v): (boolean, number, number)
	if typeof(v) == "integer" then
		if integer.lt(v, integer.create(0)) then
			local u = integer.bnot(v)
			return true,
				integer.tonumber(integer.rshift(u, I32)),
				integer.tonumber(integer.band(u, MASK32))
		end
		return false,
			integer.tonumber(integer.rshift(v, I32)),
			integer.tonumber(integer.band(v, MASK32))
	end
	if v >= 0 then
		return false, v // TWO32, v % TWO32
	end
	local m = -v
	local hi, lo = m // TWO32, m % TWO32
	if lo > 0 then
		lo -= 1
	else
		lo = TWO32 - 1
		hi -= 1
	end
	return true, hi, lo
end

local function int64(hi: number, lo: number)
	return integer.bor(integer.lshift(integer.create(hi), I32), integer.create(lo))
end

-- The value of a sign and a 64-bit argument (the inverse of split). Within 2^53 it is a
-- number, or an integer when typed is true; past that an integer when it fits in signed 64
-- bits, else the nearest number.
function Num.join(neg: boolean, hi: number, lo: number, typed: boolean?)
	if hi < 2097152 then
		local n = hi * TWO32 + lo
		if neg then
			n = -1 - n
		end
		return if typed then integer.create(n) else n
	end
	if hi < 2147483648 then
		local u = int64(hi, lo)
		return if neg then integer.bnot(u) else u
	end
	local n = hi * TWO32 + lo
	return if neg then -1 - n else n
end

-- the signed 64-bit value of two's complement words
function Num.signed(hi: number, lo: number, typed: boolean?)
	if hi < 2147483648 then
		return Num.join(false, hi, lo, typed)
	end
	return Num.join(true, TWO32 - 1 - hi, TWO32 - 1 - lo, typed)
end

-- Whether x survives a round trip through a 32-bit float (NaN and infinities do).
function Num.fitsFloat32(x: number): boolean
	if x ~= x then
		return true
	end
	return sunpack(">f", spack(">f", x)) == x
end

-- The IEEE half-precision bits of x when x is exactly a half, else nil.
function Num.toHalf(x: number): number?
	if x ~= x then
		return 0x7e00
	end
	local sign = if x < 0 or (x == 0 and 1 / x < 0) then 0x8000 else 0
	local a = math.abs(x)
	if a == 0 then
		return sign
	elseif a == math.huge then
		return sign + 0x7c00
	end
	if a < 2 ^ -14 then
		local m = a * 2 ^ 24
		if m % 1 == 0 and m < 1024 then
			return sign + m
		end
		return nil
	end
	local m, e = math.frexp(a)
	local exp = e - 1 + 15
	if exp > 30 then
		return nil
	end
	local frac = (m * 2 - 1) * 1024
	if frac % 1 ~= 0 then
		return nil
	end
	return sign + exp * 1024 + frac
end

function Num.fromHalf(h: number): number
	local sign = if h >= 0x8000 then -1 else 1
	local exp = (h // 1024) % 32
	local frac = h % 1024
	if exp == 0 then
		return sign * frac * 2 ^ -24
	elseif exp == 31 then
		if frac == 0 then
			return sign * math.huge
		end
		return 0 / 0
	end
	return sign * (1 + frac / 1024) * 2 ^ (exp - 15)
end

return Num
