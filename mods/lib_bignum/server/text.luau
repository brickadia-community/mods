--!nonstrict
-- Text helpers that walk the bytes once. Patterns such as "^%s*(.-)%s*$" and
-- "^(%d-)0*$" backtrack, taking time quadratic in a long run of spaces or zeros.

local Helpers = require("@lib_helpers/server/api")

local Text = {}

local sbyte = string.byte

-- s without the spaces (what %s matches) at either end.
Text.trim = Helpers.trim

-- s without the zeros at its end.
function Text.dropTrailingZeros(s: string): string
	local last = #s
	while last > 0 and sbyte(s, last) == 48 do
		last -= 1
	end
	return string.sub(s, 1, last)
end

return Text
