--!nonstrict
-- Text helpers: what a string field takes, cutting text at a character boundary, trimming,
-- percent-encoding, and escaping the game's markup.

local Text = {}

-- A Lua write to a string field keeps only its first 32,768 bytes.
local FIELD_BYTES = 32768
Text.FIELD_BYTES = FIELD_BYTES

-- An error value's text: its message field when it is a table with one, else tostring(err).
function Text.message(err): string
	if type(err) == "table" and type(err.message) == "string" then
		return err.message
	end
	return tostring(err)
end

local sbyte, sfind, ssub, gsub = string.byte, string.find, string.sub, string.gsub

local FFFD = "\239\191\189"
-- bytes that are never part of a character: each is one U+FFFD, as is a null character
local LONE_BAD = "^[%z\128-\193\245-\255]+"
local SURROGATE = "\237[\160-\191]"

-- The bytes the character at i spans, and whether it is a character a string field takes.
-- A lead byte whose sequence is cut short spans itself and the continuation bytes it has.
local function charAt(s: string, i: number): (number, boolean)
	local c = string.byte(s, i)
	local len = if c < 0x80
		then 1
		elseif c >= 0xC2 and c <= 0xDF then 2
		elseif c >= 0xE0 and c <= 0xEF then 3
		elseif c >= 0xF0 and c <= 0xF4 then 4
		else 0
	if len == 0 then
		return 1, false
	end
	local cp = if len == 2
		then c - 0xC0
		elseif len == 3 then c - 0xE0
		elseif len == 4 then c - 0xF0
		else c
	for j = 1, len - 1 do
		local b = string.byte(s, i + j)
		if not b or b < 0x80 or b > 0xBF then
			return j, false
		end
		cp = cp * 64 + (b - 0x80)
	end
	if
		len > 1
		and (
			cp < (if len == 2 then 0x80 elseif len == 3 then 0x800 else 0x10000)
			or (cp >= 0xD800 and cp <= 0xDFFF)
			or cp > 0x10FFFF
		)
	then
		return len, false
	end
	return len, c ~= 0
end

-- s as a string field can hold it: null characters and bytes that aren't UTF-8 (lone
-- surrogates and overlong forms included) become U+FFFD, and it is cut to FIELD_BYTES
-- bytes at a character boundary. Text between bad bytes is copied a run at a time.
function Text.fieldText(s: string): string
	if
		#s <= FIELD_BYTES
		and not string.find(s, "%z")
		and utf8.len(s)
		and not string.find(s, SURROGATE)
	then
		return s
	end
	local out, size = {}, 0
	local i, n = 1, #s
	-- the next null character and lone surrogate at or after i (n + 1: none)
	local nextNull, nextSurrogate = 0, 0
	while i <= n do
		if nextNull < i then
			nextNull = string.find(s, "%z", i) or n + 1
		end
		if nextSurrogate < i then
			nextSurrogate = string.find(s, SURROGATE, i, false) or n + 1
		end
		local room = FIELD_BYTES - size
		-- the characters from i up to the next bad byte, cut to what fits
		local last = math.min(nextNull - 1, nextSurrogate - 1, i + room - 1, n)
		if last >= i then
			local _, bad = utf8.len(s, i, last)
			if bad then
				last = bad - 1
			else
				-- the last character that starts at or before last may end after it
				local k = last
				while k > i and string.byte(s, k) >= 0x80 and string.byte(s, k) <= 0xBF do
					k -= 1
				end
				last = k + charAt(s, k) - 1
				if last - i + 1 > room then
					last = i + room
					while string.byte(s, last) >= 0x80 and string.byte(s, last) <= 0xBF do
						last -= 1
					end
					last -= 1
				end
			end
			if last >= i then
				out[#out + 1] = string.sub(s, i, last)
				size += last - i + 1
				i = last + 1
				if i > n then
					break
				end
			end
		end
		if size >= FIELD_BYTES then
			break
		end
		-- i is at a bad byte, or at a character that didn't fit
		local _, runEnd = string.find(s, LONE_BAD, i)
		if runEnd then
			local count = math.min(runEnd - i + 1, (FIELD_BYTES - size) // 3)
			if count == 0 then
				break
			end
			out[#out + 1] = string.rep(FFFD, count)
			size += 3 * count
			i += count
		else
			local len, good = charAt(s, i)
			local piece = if good then string.sub(s, i, i + len - 1) else FFFD
			if size + #piece > FIELD_BYTES then
				break
			end
			out[#out + 1] = piece
			size += #piece
			i += len
		end
	end
	return table.concat(out)
end

-- Whether s is UTF-8 with no encoded surrogate: utf8.len refuses bad sequences and overlong
-- forms but lets surrogates through. Null characters are allowed.
function Text.isUtf8(s: string): boolean
	return utf8.len(s) ~= nil and not sfind(s, SURROGATE)
end

-- Whether a string field takes s as it is: a string with no null character, valid UTF-8 and
-- no encoded surrogate. The length isn't checked (a longer text is cut, not refused).
function Text.isFieldText(s: any): boolean
	return type(s) == "string"
		and not sfind(s, "%z")
		and utf8.len(s) ~= nil
		and not sfind(s, SURROGATE)
end

local function isContinuation(b: number): boolean
	return b >= 0x80 and b < 0xC0
end

-- s cut to at most n bytes, suffix included, without splitting a character. Text of n
-- bytes or fewer comes back as it is, without the suffix; n shorter than the suffix gives
-- the suffix alone.
function Text.cut(s: string, n: number, suffix: string?): string
	if #s <= n then
		return s
	end
	local tail = suffix or ""
	local last = math.max(0, n - #tail)
	-- a character is at most 4 bytes, so back up over at most 3 continuation bytes; text
	-- with a longer run of them isn't UTF-8 and is cut where it is
	local stop = math.max(0, last - 3)
	local k = last
	while k > stop and isContinuation(sbyte(s, k + 1)) do
		k -= 1
	end
	if not isContinuation(sbyte(s, k + 1)) then
		last = k
	end
	return ssub(s, 1, last) .. tail
end

-- s quoted for a message (string.format's %q), cut to n bytes (default 40) with "...".
function Text.snippet(s: string, n: number?): string
	return string.format("%q", Text.cut(s, n or 40, "..."))
end

local function isSpace(b: number): boolean
	return b == 32 or (b >= 9 and b <= 13)
end

-- s without the white space (what %s matches) at either end, in time linear in #s. A
-- pattern such as "^%s*(.-)%s*$" takes time quadratic in a run of spaces inside the text.
function Text.trim(s: string): string
	local first = sfind(s, "%S")
	if not first then
		return ""
	end
	local last = #s
	while isSpace(sbyte(s, last)) do
		last -= 1
	end
	if first == 1 and last == #s then
		return s
	end
	return ssub(s, first, last)
end

-- Lookup tables, so that gsub replaces each match without calling back into Luau.
local ESCAPE, UNESCAPE = {}, {}
do
	local digits = "0123456789ABCDEFabcdef"
	for b = 0, 255 do
		ESCAPE[string.char(b)] = string.format("%%%02X", b)
	end
	for i = 1, #digits do
		for j = 1, #digits do
			local h = ssub(digits, i, i) .. ssub(digits, j, j)
			UNESCAPE[h] = string.char(tonumber(h, 16) :: number)
		end
	end
end

-- s with each byte that the pattern class set matches written as %XX (upper case hex), such
-- as "[^%w%-_%.~]" for a URI component. Put "%%" in set so "%" itself is encoded.
function Text.percentEncode(s: string, set: string): string
	return (gsub(s, set, ESCAPE))
end

-- s with each %XX (either case) read back as its byte. Other text, a "%" not followed by
-- two hex digits included, stays as it is; with strict, such a "%" gives nil instead.
function Text.percentDecode(s: string, strict: boolean?): string?
	if not sfind(s, "%", 1, true) then
		return s
	end
	if strict and (sfind(s, "%%%x?%X") or sfind(s, "%%%x?$")) then
		return nil
	end
	return (gsub(s, "%%(%x%x)", UNESCAPE))
end

-- the game's own entities for the characters its rich text reads as markup
local MARKUP = { ["<"] = "&lt;", [">"] = "&gt;", ["_"] = "&und;" }

-- s for a place that shows rich text, with nothing in it read as markup. Escaped text comes
-- back as it is.
function Text.escapeMarkup(s: string): string
	return (gsub(s, "[<>_]", MARKUP))
end

return Text
