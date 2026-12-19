--!nonstrict
-- Number notations shared by Format and Num: the suffix and letter tables, and the reader
-- that every parse goes through.
--
-- A tier t stands for 10^(3t). Suffixes: K (t = 1), M, B, T, Qa, Qi, Sx, Sp, Oc, No, then
-- Dc (10^33) and from there a unit prefix (U, D, T, Qa, Qi, Sx, Sp, Oc, No) before a tens
-- name: Ud, Dd ... Nod, Vg (10^63), Uvg ... Novg, Tg, ... Nonog (10^300), and Ce (10^303)
-- last. Letters: a (10^3) to z (10^78), then aa, ab, ... with no end.

local Helpers = require("@lib_helpers/server/api")
local Big = require("./big")
local Text = require("./text")

local Notation = {}

local SMALL = { "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No" }
local UNITS = { "U", "D", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No" }
local TENS = { "Dc", "Vg", "Tg", "Qag", "Qig", "Sxg", "Spg", "Ocg", "Nog" }
local TENS_AFTER_UNIT = { "d", "vg", "tg", "qag", "qig", "sxg", "spg", "ocg", "nog" }

-- tier -> suffix, 1..101
Notation.SUFFIXES = {}
for t = 1, 10 do
	Notation.SUFFIXES[t] = SMALL[t]
end
-- tier t is the (t - 1)-illion: Dc is the 10th
for illion = 10, 99 do
	local u, tens = illion % 10, illion // 10
	Notation.SUFFIXES[illion + 1] = if u == 0 then TENS[tens] else UNITS[u] .. TENS_AFTER_UNIT[tens]
end
Notation.SUFFIXES[101] = "Ce"
Notation.LAST_SUFFIX_TIER = 101

local TIER_OF = {}
for t, name in Notation.SUFFIXES do
	TIER_OF[name] = t
end

-- Most letters a letter tier may have; 11 already passes 10^(2^53).
Notation.MAX_LETTERS = 11

-- 1 -> "a", 26 -> "z", 27 -> "aa"
function Notation.letters(t: number): string
	local out = {}
	while t > 0 do
		t -= 1
		local d = t % 26
		table.insert(out, 1, string.char(97 + d))
		t = (t - d) / 26
	end
	return table.concat(out)
end

local function letterTier(s: string): number?
	if #s > Notation.MAX_LETTERS or not string.match(s, "^%l+$") then
		return nil
	end
	local t = 0
	for i = 1, #s do
		t = t * 26 + (string.byte(s, i) - 96)
	end
	return t
end

function Notation.suffixTier(name: string): number?
	return TIER_OF[name]
end

local snippet = Helpers.snippet

-- Reads a number in any notation the formatter writes, and plain ones: an optional sign,
-- digits (commas or underscores may group them), an optional fraction, then an optional
-- exponent (e12, E-3) or suffix (K, Qa) or letters (aa), with spaces allowed around it and
-- before a suffix. Returns:
--   neg: whether it has a minus sign
--   digits: the digits without the point or leading zeros ("" for zero)
--   power: the power of ten of the last digit, without the exponent or suffix
--   exact: whether it is an integer written in digits only (no point, exponent or suffix)
--   scale: the power of ten from the exponent or suffix, so the value is
--          digits * 10^(power + scale); kept apart because it may be near 2^53, where
--          adding a small power to it in a double would round
-- or nil and a message.
function Notation.read(text: string): (boolean?, any, number?, boolean?, number?)
	if type(text) ~= "string" then
		return nil, "Not a number: a " .. typeof(text)
	end
	local s = Text.trim(text)
	local bad = "Not a number: " .. snippet(text)
	local sign, rest = string.match(s, "^([+-]?)(.*)$")
	local int, tail = string.match(rest :: string, "^([%d,_]*)(.*)$")
	int = int :: string
	tail = tail :: string
	if int ~= "" then
		if
			not string.match(int, "^%d")
			or string.match(int, "[,_]$")
			or string.find(int, "[,_][,_]")
		then
			return nil, bad
		end
		int = string.gsub(int, "[,_]", "")
	end
	local frac = ""
	local point = false
	if string.sub(tail, 1, 1) == "." then
		point = true
		frac, tail = string.match(string.sub(tail, 2), "^(%d*)(.*)$")
	end
	if int == "" and frac == "" then
		return nil, bad
	end
	local power = -#frac
	local scale = 0
	local bigScale = nil
	local exact = not point
	if tail ~= "" then
		exact = false
		local e = string.match(tail, "^[eE]([+-]?%d+)$")
		if e then
			if #e > 18 then
				return nil, "Exponent out of range: " .. snippet(text)
			end
			scale = tonumber(e) :: number
			if math.abs(scale) >= 2 ^ 52 then
				bigScale = Big.parse(e)
			end
		else
			local name = string.match(tail, "^%s*(%a+)$")
			if not name then
				return nil, bad
			end
			local t = TIER_OF[name] or letterTier(name)
			if not t then
				return nil, "Unknown suffix " .. snippet(name)
			end
			scale = 3 * t
			if scale >= 2 ^ 52 then
				bigScale = Big.mul(t, 3)
			end
		end
	end
	local digits = int .. frac
	local lead = string.find(digits, "[1-9]")
	if not lead then
		return sign == "-", "", 0, exact, 0
	end
	digits = string.sub(digits, lead)
	-- trailing zeros go into the power
	local last = #digits
	while string.byte(digits, last) == 48 do
		last -= 1
	end
	power += #digits - last
	digits = string.sub(digits, 1, last)
	if bigScale then
		-- the first digit's exponent, exact, then a scale Num can add exactly: past the
		-- range by a margin, or the exact value with power moved into it
		local first = Big.add(bigScale, power + last - 1)
		local limit = 2 ^ 53
		if Big.compare(first, limit) > 0 then
			scale, power = limit + 2 ^ 21, 0
		elseif Big.compare(first, -limit) < 0 then
			scale, power = -limit - 2 ^ 21, 0
		else
			scale, power = Big.tonumber(first), -(last - 1)
		end
	end
	return sign == "-", digits, power, exact, scale
end

return Notation
