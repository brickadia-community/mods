--!nonstrict
-- Input coercion: turns whatever a field holds (an integer, a number, a string, nil or a
-- game value) into what a gate's call expects. Each never fails.

local Coerce = {}

-- integer fields read back as their own integer type
function Coerce.plain(v): any
	if typeof(v) == "integer" then
		return integer.tonumber(v)
	end
	return v
end

-- A whole number: integers and numbers rounded down, numeric strings parsed. NaN,
-- infinities and anything else give 0.
function Coerce.int(v): number
	if typeof(v) == "integer" then
		return integer.tonumber(v)
	end
	v = tonumber(v) or 0
	if v ~= v or v == math.huge or v == -math.huge then
		return 0
	end
	return math.floor(v)
end

-- A finite number, fraction kept: integers converted; NaN, infinities, strings and
-- anything else give 0.
function Coerce.finite(v): number
	if typeof(v) == "integer" then
		v = integer.tonumber(v)
	end
	if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
		return 0
	end
	return v
end

-- Text: nil gives "", anything else goes through tostring.
function Coerce.str(v): string
	if v == nil then
		return ""
	end
	return tostring(v)
end

-- Only a string: anything that isn't one gives "".
function Coerce.text(v): string
	return if type(v) == "string" then v else ""
end

-- The X and Y of a Vector3 field, each through finite; anything else gives 0, 0.
function Coerce.xy(v): (number, number)
	if typeof(v) == "Vector3" then
		return Coerce.finite(v.x), Coerce.finite(v.y)
	end
	return 0, 0
end

-- Whether v is a finite number: an integer, or a number that is neither NaN nor an infinity.
function Coerce.isFinite(v): boolean
	if type(v) == "number" then
		-- NaN and the infinities give NaN
		return v - v == 0
	end
	return typeof(v) == "integer"
end

-- v as a plain number when it is a whole number from lo to hi (each optional, inclusive):
-- an integer, or a finite number with no fraction. Anything else, numeric strings
-- included, gives nil.
function Coerce.whole(v, lo: number?, hi: number?): number?
	if type(v) ~= "number" then
		if typeof(v) ~= "integer" then
			return nil
		end
		v = integer.tonumber(v)
	end
	-- NaN and the infinities leave NaN here too
	if v % 1 ~= 0 or (lo and v < lo) or (hi and v > hi) then
		return nil
	end
	return v
end

return Coerce
