--!nonstrict
-- JSON for server Luau: a codec that matches JavaScript's JSON.parse and JSON.stringify, and
-- queries in a subset of the jq language (query.luau). Plain Luau with no game API.
--
--   local v = Json.decode('{"name": "ExamplePlayer", "scores": [3, 5]}')
--   print(v.name, v.scores[2])                      --> ExamplePlayer  5
--   print(Json.encode(v, { indent = 2 }))
--
-- Values: JSON null is Json.null, arrays are lists tagged with Json.array, objects are tables
-- tagged with Json.object (which also remember their key order), strings, numbers and
-- booleans are themselves. Plain tables encode too: a list as an array, string keys as an
-- object (keys sorted), and an empty table as [].

local Json = {}

local byte, char, sub, find, format, rep =
	string.byte, string.char, string.sub, string.find, string.format, string.rep
local concat, insert = table.concat, table.insert

-- The defaults for calls that don't pass their own limits. Every mod that uses json
-- shares this table, so pass limits as options (maxDepth, maxBytes, maxSteps, maxResults,
-- maxFilterDepth, maxFilterBytes) rather than change it.
Json.limits = {
	depth = 512, -- arrays and objects inside each other
	textBytes = 1048576, -- the longest JSON text decode reads
	outputBytes = 1048576, -- the longest JSON text encode writes, and the longest query string
	steps = 2000000, -- query work units per call, compiling the filter included (see query.luau)
	results = 10000, -- query results per call
	filterDepth = 256, -- brackets, operators and the like inside each other in a filter
	filterBytes = 65536, -- the longest filter text compile takes
}

------------------------------------------------------------------------------
-- Errors

local ERROR_MT = {}
ERROR_MT.__index = ERROR_MT
ERROR_MT.__tostring = function(e)
	return e.message
end
ERROR_MT.__json = "error"

-- kind: "SyntaxError" (bad JSON text or filter), "TypeError" (a value of the wrong kind),
-- "RangeError" (past a limit), "Budget" (a query that did too much work) or "QueryError"
-- (a query that raised an error, with the raised value in .value).
local function newError(kind: string, message: string, extra)
	local e = setmetatable(extra or {}, ERROR_MT)
	e.kind = kind
	e.message = message
	return e
end
Json.newError = newError

function Json.isError(e): boolean
	if type(e) ~= "table" then
		return false
	end
	local m = getmetatable(e)
	return type(m) == "table" and rawget(m, "__json") == "error"
end

local function raise(kind: string, message: string, extra)
	error(newError(kind, message, extra), 0)
end
Json.raise = raise

------------------------------------------------------------------------------
-- Values. Tags live in metatables (__json), so values made before a content reload still
-- read correctly after it.

local NULL_MT = { __json = "null" }
NULL_MT.__tostring = function()
	return "null"
end
local null = setmetatable({}, NULL_MT)
table.freeze(null)
Json.null = null

local ARRAY_MT = { __json = "array" }

-- Tags a list as a JSON array (also an empty one) and returns it.
function Json.array(list)
	list = list or {}
	setmetatable(list, ARRAY_MT)
	return list
end

-- Tags a table as a JSON object and returns it. keys, if given, is the order to write its
-- keys in; keys missing from it are written after them, sorted.
function Json.object(t, keys)
	t = t or {}
	if not keys then
		keys = {}
		for k in t do
			if type(k) == "string" then
				insert(keys, k)
			end
		end
		table.sort(keys)
	end
	setmetatable(t, { __json = "object", keys = keys })
	return t
end

local function newObject()
	local keys = {}
	return setmetatable({}, { __json = "object", keys = keys }), keys
end
Json.newObject = newObject

local function tagOf(v)
	local m = getmetatable(v)
	if type(m) == "table" then
		return rawget(m, "__json")
	end
	return nil
end

-- "null", "boolean", "number", "string", "array" or "object"; nil for anything else.
local function typeOf(v): string?
	local t = type(v)
	if t == "string" or t == "number" or t == "boolean" then
		return t
	elseif t == "table" then
		local tag = tagOf(v)
		if tag == "null" or tag == "array" or tag == "object" then
			return tag
		elseif tag ~= nil then
			return nil
		end
		if next(v) == nil or rawget(v, 1) ~= nil then
			return "array"
		end
		return "object"
	elseif t == "nil" then
		return "null"
	elseif typeof(v) == "integer" then
		return "number"
	end
	return nil
end
Json.typeOf = typeOf

function Json.isNull(v): boolean
	return v == nil or tagOf(v) == "null"
end

function Json.isArray(v): boolean
	return type(v) == "table" and typeOf(v) == "array"
end

function Json.isObject(v): boolean
	return type(v) == "table" and typeOf(v) == "object"
end

-- The keys of an object in the order they are written: its recorded order, then any other
-- string keys, sorted. A plain table gives its string keys sorted.
local function objectKeys(t)
	local m = getmetatable(t)
	local order = type(m) == "table" and rawget(m, "keys")
	local out, n = {}, 0
	if order then
		local seen = {}
		for _, k in order do
			if rawget(t, k) ~= nil and not seen[k] then
				seen[k] = true
				n += 1
				out[n] = k
			end
		end
		local count = 0
		for _ in t do
			count += 1
		end
		if count == n then
			return out
		end
		local extra = {}
		for k in t do
			if not seen[k] then
				if type(k) ~= "string" then
					raise("TypeError", "object keys must be strings, not " .. typeof(k))
				end
				insert(extra, k)
			end
		end
		table.sort(extra)
		for _, k in extra do
			n += 1
			out[n] = k
		end
		return out
	end
	for k in t do
		if type(k) ~= "string" then
			raise("TypeError", "a table with string keys can't also have " .. typeof(k) .. " keys")
		end
		n += 1
		out[n] = k
	end
	table.sort(out)
	return out
end
Json.keys = objectKeys

-- The length of an array, checked to have no holes and no other keys.
local function arrayLength(t): number
	local n = #t
	local count = 0
	for _ in t do
		count += 1
	end
	if count ~= n then
		for k in t do
			if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then
				raise("TypeError", "a list can't also have the key " .. tostring(k))
			end
		end
		raise("TypeError", "a list can't have holes (nil values)")
	end
	return n
end
Json.arrayLength = arrayLength

------------------------------------------------------------------------------
-- Numbers

-- The shortest digits that read back as x (x finite and above 0), and n, the position of
-- the decimal point: x is 0.<digits> * 10^n.
local function shortest(x: number): (string, number)
	local s
	-- a subnormal number can need fewer digits than 15
	for p = if x < 2.2250738585072014e-308 then 0 else 14, 16 do
		s = format("%." .. p .. "e", x)
		if tonumber(s) == x then
			break
		end
	end
	local m, e = string.match(s, "^(%d[%.%d]*)e([-+]%d+)$")
	local digits = string.gsub(m, "%.", "")
	digits = string.match(digits, "^(.-)0*$")
	if digits == "" then
		digits = "0"
	end
	return digits, (tonumber(e) :: number) + 1
end

-- A number as JavaScript's Number.prototype.toString writes it.
local function jsNumber(x: number): string
	if x == 0 then
		return "0"
	elseif x < 0 then
		return "-" .. jsNumber(-x)
	elseif x < 9007199254740992 and x % 1 == 0 then
		return format("%d", x)
	end
	local d, n = shortest(x)
	local k = #d
	if k <= n and n <= 21 then
		return d .. rep("0", n - k)
	elseif 0 < n and n <= 21 then
		return sub(d, 1, n) .. "." .. sub(d, n + 1)
	elseif -6 < n and n <= 0 then
		return "0." .. rep("0", -n) .. d
	end
	local e = n - 1
	local es = if e < 0 then "-" .. tostring(-e) else "+" .. tostring(e)
	if k == 1 then
		return d .. "e" .. es
	end
	return sub(d, 1, 1) .. "." .. sub(d, 2) .. "e" .. es
end
Json.jsNumber = jsNumber

-- A number as jq writes it: NaN as null, infinities as the largest finite number, an
-- exponent past 17 digits or below 1e-4.
local function jqNumber(x: number): string
	if x ~= x then
		return "null"
	elseif x == math.huge then
		return "1.7976931348623157e+308"
	elseif x == -math.huge then
		return "-1.7976931348623157e+308"
	elseif x == 0 then
		return if 1 / x < 0 then "-0" else "0"
	elseif x < 0 then
		return "-" .. jqNumber(-x)
	elseif x < 1e17 and x % 1 == 0 then
		return format("%d", x)
	end
	local d, n = shortest(x)
	local k = #d
	if n <= -4 or n > k + 15 then
		local e = n - 1
		local es = if e < 0 then "-" .. format("%02d", -e) else "+" .. format("%02d", e)
		if k == 1 then
			return d .. "e" .. es
		end
		return sub(d, 1, 1) .. "." .. sub(d, 2) .. "e" .. es
	elseif n <= 0 then
		return "0." .. rep("0", -n) .. d
	elseif n >= k then
		return d .. rep("0", n - k)
	end
	return sub(d, 1, n) .. "." .. sub(d, n + 1)
end
Json.jqNumber = jqNumber

------------------------------------------------------------------------------
-- Encoding

local ESCAPES = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
	["\127"] = "\127",
}
for c = 0, 31 do
	local ch = char(c)
	if not ESCAPES[ch] then
		ESCAPES[ch] = format("\\u%04x", c)
	end
end
local JQ_ESCAPES = table.clone(ESCAPES)
JQ_ESCAPES["\127"] = "\\u007f"

-- A lone surrogate (from a "\ud800" escape) is kept as its three-byte form, and written
-- back as an escape, as JSON.stringify does.
local function surrogateEscape(b2: string, b3: string): string
	local cp = 0xD000 + (byte(b2) - 0x80) * 64 + (byte(b3) - 0x80)
	return format("\\u%04x", cp)
end

local function quoteString(s: string, jq: boolean?): string
	if find(s, '[%c"\\]') then
		s = string.gsub(s, '[%c"\\]', if jq then JQ_ESCAPES else ESCAPES)
	end
	if find(s, "\237[\160-\191]") then
		s = string.gsub(s, "\237([\160-\191])([\128-\191])", surrogateEscape)
	end
	return '"' .. s .. '"'
end
Json.quoteString = quoteString

function Json.quote(s: string): string
	if type(s) ~= "string" then
		raise("TypeError", "quote takes a string, not " .. typeof(s))
	end
	return quoteString(s)
end

-- Index-like keys ("0" to "4294967294") come first in JavaScript objects, in number order.
local function isIndexKey(k: string): boolean
	if k == "0" then
		return true
	end
	if not find(k, "^[1-9]%d*$") or #k > 10 then
		return false
	end
	return (tonumber(k) :: number) <= 4294967294
end

local function jsOrder(keys)
	local idx, rest = {}, {}
	for _, k in keys do
		if isIndexKey(k) then
			insert(idx, k)
		else
			insert(rest, k)
		end
	end
	if #idx == 0 then
		return keys
	end
	table.sort(idx, function(a, b)
		return (tonumber(a) :: number) < (tonumber(b) :: number)
	end)
	table.move(rest, 1, #rest, #idx + 1, idx)
	return idx
end

-- opts: indent (a number of spaces up to 10, or a string of up to 10 characters), order
-- ("insertion", "sorted" or "js"), style ("js" for JSON.stringify's numbers, "jq" for
-- jq's), maxBytes and maxDepth (default Json.limits.outputBytes and depth). Writing stops
-- as soon as the text passes maxBytes.
function Json.encode(value, opts): string
	if opts ~= nil and type(opts) ~= "table" then
		raise("TypeError", "encode options must be a table, not " .. typeof(opts))
	end
	opts = opts or {}
	local limits = Json.limits
	local indent = opts.indent
	if type(indent) == "number" or typeof(indent) == "integer" then
		indent = rep(" ", math.clamp(math.floor(tonumber(indent) or 0), 0, 10))
	elseif type(indent) == "string" then
		indent = sub(indent, 1, 10)
	elseif indent ~= nil then
		raise("TypeError", "indent must be a number or a string")
	end
	if indent == "" then
		indent = nil
	end
	local order = opts.order or "insertion"
	if order ~= "insertion" and order ~= "sorted" and order ~= "js" then
		raise("TypeError", "order must be insertion, sorted or js")
	end
	local jq = opts.style == "jq"
	local maxBytes = opts.maxBytes or limits.outputBytes
	local maxDepth = opts.maxDepth or limits.depth
	local out, n, size = {}, 0, 0
	local function put(s: string)
		n += 1
		out[n] = s
		size += #s
		if size > maxBytes then
			raise("RangeError", format("JSON text would be more than %d bytes", maxBytes))
		end
	end
	local function write(v, depth: number)
		local t = type(v)
		if t == "string" then
			put(quoteString(v, jq))
			return
		elseif t == "number" then
			if jq then
				put(jqNumber(v))
			elseif v ~= v or v == math.huge or v == -math.huge then
				raise("TypeError", "JSON can't hold " .. tostring(v) .. ": only finite numbers")
			else
				put(jsNumber(v))
			end
			return
		elseif t == "boolean" then
			put(if v then "true" else "false")
			return
		elseif t == "nil" then
			put("null")
			return
		elseif t ~= "table" then
			if typeof(v) == "integer" then
				put(tostring(v))
				return
			end
			raise("TypeError", "JSON can't hold a " .. typeof(v))
		end
		local kind = typeOf(v)
		if kind == "null" then
			put("null")
			return
		elseif kind == nil then
			raise("TypeError", "JSON can't hold a " .. tostring(tagOf(v)))
		end
		if depth >= maxDepth then
			raise(
				"RangeError",
				format("value is nested more than %d levels deep, or holds itself", maxDepth)
			)
		end
		local inner = if indent then "\n" .. rep(indent, depth + 1) else nil
		if kind == "array" then
			local len = arrayLength(v)
			if len == 0 then
				put("[]")
				return
			end
			put("[")
			for i = 1, len do
				if i > 1 then
					put(",")
				end
				if inner then
					put(inner)
				end
				write(v[i], depth + 1)
			end
			if inner then
				put("\n" .. rep(indent, depth))
			end
			put("]")
			return
		end
		local keys = objectKeys(v)
		if #keys == 0 then
			put("{}")
			return
		end
		if order == "sorted" then
			keys = table.clone(keys)
			table.sort(keys)
		elseif order == "js" then
			keys = jsOrder(keys)
		end
		put("{")
		for i, k in keys do
			if i > 1 then
				put(",")
			end
			if inner then
				put(inner)
			end
			put(quoteString(k, jq))
			put(if indent then ": " else ":")
			write(v[k], depth + 1)
		end
		if inner then
			put("\n" .. rep(indent, depth))
		end
		put("}")
	end
	write(value, 0)
	return concat(out)
end

------------------------------------------------------------------------------
-- Decoding, with JSON.parse's rules and error messages. Positions in messages count
-- UTF-16 units from 0, as JavaScript does.

-- UTF-16 units in s before byte i
local function units(s: string, i: number): number
	local u = 0
	local j = 1
	while j < i do
		local c = byte(s, j)
		if c < 0x80 then
			j += 1
		elseif c >= 0xF0 and c < 0xF8 then
			j += 4
			u += 1
		elseif c >= 0xE0 and c < 0xF0 then
			j += 3
		elseif c >= 0xC0 then
			j += 2
		else
			j += 1
		end
		u += 1
	end
	return u
end

-- Each UTF-16 unit of s as { text, isHighHalf, isLowHalf }.
local function unitList(s: string)
	local list = {}
	local j, n = 1, #s
	while j <= n do
		local c = byte(s, j)
		local len = if c < 0x80
			then 1
			elseif c >= 0xF0 and c < 0xF8 then 4
			elseif c >= 0xE0 and c < 0xF0 then 3
			elseif c >= 0xC0 then 2
			else 1
		local text = sub(s, j, j + len - 1)
		if len == 4 then
			insert(list, { text, true, false })
			insert(list, { text, false, true })
		else
			insert(list, { text })
		end
		j += len
	end
	return list
end

local REPLACEMENT = "\239\191\189"

-- Units a (inclusive) to b (exclusive), from 0, with a cut surrogate pair as U+FFFD.
local function unitSlice(list, a: number, b: number): string
	local out = {}
	local k = a + 1
	while k <= b do
		local u = list[k]
		if not u then
			break
		end
		if u[2] then
			if k + 1 <= b then
				insert(out, u[1])
				k += 2
			else
				insert(out, REPLACEMENT)
				k += 1
			end
		elseif u[3] then
			insert(out, REPLACEMENT)
			k += 1
		else
			insert(out, u[1])
			k += 1
		end
	end
	return concat(out)
end

local function lineColumn(list, pos: number): (number, number)
	local line, last = 1, 0
	local k = 0
	while k < pos do
		local t = list[k + 1][1]
		if t == "\r" and k < pos - 1 and list[k + 2][1] == "\n" then
			k += 1
			t = "\n"
		end
		if t == "\r" or t == "\n" then
			line += 1
			last = k + 1
		end
		k += 1
	end
	return line, 1 + pos - last
end

local SPECIAL = { NaN = true, Infinity = true, undefined = true, ["[object Object]"] = true }

-- The error JSON.parse raises at byte i. msg is the message for "in JSON at position ...",
-- or nil for the generic unexpected-token message.
local function parseError(s: string, i: number, msg: string?)
	local n = #s
	local pos = units(s, i)
	if msg == nil then
		if i > n then
			raise("SyntaxError", "Unexpected end of JSON input", { position = pos })
		end
		local c = byte(s, i)
		if c == 34 then
			msg = "Unexpected string in JSON"
		elseif c == 45 or (c >= 48 and c <= 57) then
			msg = "Unexpected number in JSON"
		else
			if SPECIAL[s] then
				raise("SyntaxError", format('"%s" is not valid JSON', s), { position = pos })
			end
			local list = unitList(s)
			local total = #list
			local tok = unitSlice(list, pos, pos + 1)
			local text
			if total < 21 then
				text = format("Unexpected token '%s', \"%s\" is not valid JSON", tok, s)
			elseif pos < 10 then
				text = format(
					"Unexpected token '%s', \"%s\"... is not valid JSON",
					tok,
					unitSlice(list, 0, pos + 10)
				)
			elseif pos < total - 10 then
				text = format(
					"Unexpected token '%s', ...\"%s\"... is not valid JSON",
					tok,
					unitSlice(list, pos - 10, pos + 10)
				)
			else
				text = format(
					"Unexpected token '%s', ...\"%s\" is not valid JSON",
					tok,
					unitSlice(list, pos - 10, total)
				)
			end
			raise("SyntaxError", text, { position = pos })
		end
	end
	local line, column = lineColumn(unitList(sub(s, 1, i - 1)), pos)
	raise(
		"SyntaxError",
		format("%s at position %d (line %d column %d)", msg, pos, line, column),
		{ position = pos }
	)
end

local HEX = {}
for c = 48, 57 do
	HEX[c] = c - 48
end
for c = 65, 70 do
	HEX[c] = c - 55
end
for c = 97, 102 do
	HEX[c] = c - 87
end

local SIMPLE_ESCAPES = {
	[34] = '"',
	[92] = "\\",
	[47] = "/",
	[98] = "\b",
	[102] = "\f",
	[110] = "\n",
	[114] = "\r",
	[116] = "\t",
}

local function utf8Encode(cp: number): string
	if cp < 0x80 then
		return char(cp)
	elseif cp < 0x800 then
		return char(0xC0 + cp // 64, 0x80 + cp % 64)
	elseif cp < 0x10000 then
		return char(0xE0 + cp // 4096, 0x80 + (cp // 64) % 64, 0x80 + cp % 64)
	end
	return char(
		0xF0 + cp // 262144,
		0x80 + (cp // 4096) % 64,
		0x80 + (cp // 64) % 64,
		0x80 + cp % 64
	)
end
Json.utf8Encode = utf8Encode

-- Parses text. raw = true builds a lossless tree instead (see Json.tree); options:
-- replaceSurrogates reads a lone surrogate escape as U+FFFD; maxBytes and maxDepth
-- (default Json.limits.textBytes and depth).
local function parse(s: string, raw: boolean, options)
	if type(s) ~= "string" then
		raise("TypeError", "decode takes a string, not " .. typeof(s))
	end
	if options ~= nil and type(options) ~= "table" then
		raise("TypeError", "decode options must be a table, not " .. typeof(options))
	end
	local n = #s
	local limits = Json.limits
	local maxBytes = options and options.maxBytes or limits.textBytes
	if n > maxBytes then
		raise("RangeError", format("JSON text is %d bytes, more than %d", n, maxBytes))
	end
	local maxDepth = options and options.maxDepth or limits.depth
	local replaceLone = options ~= nil and options.replaceSurrogates == true
	local i = 1

	local function hex4(j: number): number
		local v = 0
		for k = j, j + 3 do
			local h = HEX[byte(s, k) or 0]
			if h == nil then
				parseError(s, k, "Bad Unicode escape in JSON")
			end
			v = v * 16 + h
		end
		return v
	end

	-- the string whose opening quote is at i; leaves i after its closing quote
	local function str(): string
		local j = i + 1
		local parts, np = nil, 0
		while true do
			local k = find(s, '[%z\1-\31"\\]', j)
			if not k then
				parseError(s, n + 1, "Unterminated string in JSON")
			end
			local c = byte(s, k)
			if c == 34 then
				i = k + 1
				if not parts then
					return sub(s, j, k - 1)
				end
				np += 1
				parts[np] = sub(s, j, k - 1)
				return concat(parts)
			elseif c ~= 92 then
				parseError(s, k, "Bad control character in string literal in JSON")
			end
			parts = parts or {}
			np += 1
			parts[np] = sub(s, j, k - 1)
			local e = byte(s, k + 1)
			if e == nil then
				parseError(s, n + 1)
			end
			local simple = SIMPLE_ESCAPES[e]
			if simple then
				np += 1
				parts[np] = simple
				j = k + 2
			elseif e == 117 then
				local cp = hex4(k + 2)
				j = k + 6
				if cp >= 0xD800 and cp < 0xDC00 and byte(s, j) == 92 and byte(s, j + 1) == 117 then
					local lowOk = true
					local lo = 0
					for q = j + 2, j + 5 do
						local h = HEX[byte(s, q) or 0]
						if h == nil then
							lowOk = false
							break
						end
						lo = lo * 16 + h
					end
					if lowOk and lo >= 0xDC00 and lo < 0xE000 then
						cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
						j += 6
					end
				end
				np += 1
				parts[np] = if replaceLone
						and cp >= 0xD800
						and cp < 0xE000
					then "\239\191\189"
					else utf8Encode(cp)
			elseif e >= 0xC4 then
				-- JavaScript names characters past U+00FF as an unexpected token instead
				parseError(s, k + 1)
			else
				parseError(s, k + 1, "Bad escaped character in JSON")
			end
		end
	end

	local function ws()
		local _, e = find(s, "^[ \t\n\r]*", i)
		i = e + 1
	end

	local function literal(word: string, value)
		local len = #word
		if sub(s, i, i + len - 1) == word then
			i += len
			return value
		end
		for k = 2, len do
			if byte(s, i + k - 1) ~= byte(word, k) then
				parseError(s, i + k - 1)
			end
		end
		parseError(s, n + 1)
		return nil
	end

	local function number()
		local start = i
		local c = byte(s, i)
		if c == 45 then
			i += 1
			c = byte(s, i)
		end
		if c == 48 then
			i += 1
			c = byte(s, i)
			if c and c >= 48 and c <= 57 then
				parseError(s, i)
			end
		else
			local _, e = find(s, "^%d+", i)
			if not e then
				parseError(s, i, "No number after minus sign in JSON")
			end
			i = e + 1
			c = byte(s, i)
		end
		if c == 46 then
			local _, e = find(s, "^%d+", i + 1)
			if not e then
				parseError(s, i + 1, "Unterminated fractional number in JSON")
			end
			i = e + 1
			c = byte(s, i)
		end
		if c == 101 or c == 69 then
			i += 1
			c = byte(s, i)
			if c == 43 or c == 45 then
				i += 1
			end
			local _, e = find(s, "^%d+", i)
			if not e then
				parseError(s, i, "Exponent part is missing a number in JSON")
			end
			i = e + 1
		end
		local text = sub(s, start, i - 1)
		local v = tonumber(text) :: number
		if raw then
			return { t = "number", raw = text, v = v }
		end
		return v
	end

	local value

	local function deeper(depth: number)
		if depth >= maxDepth then
			raise(
				"RangeError",
				format("JSON is nested more than %d levels deep", maxDepth),
				{ position = units(s, i) }
			)
		end
	end

	function value(depth: number)
		ws()
		local c = byte(s, i)
		if c == 34 then
			if raw then
				local start = i
				local v = str()
				return { t = "string", raw = sub(s, start, i - 1), v = v }
			end
			return str()
		elseif c == 123 then
			deeper(depth)
			i += 1
			local obj, keys, nk
			if raw then
				obj = { t = "object", n = 0, keys = {}, names = {}, vals = {} }
			else
				obj, keys = newObject()
			end
			nk = 0
			ws()
			if byte(s, i) == 125 then
				i += 1
				return obj
			end
			if byte(s, i) ~= 34 then
				parseError(s, i, "Expected property name or '}' in JSON")
			end
			while true do
				local kstart = i
				local k = str()
				local kraw = if raw then sub(s, kstart, i - 1) else nil
				ws()
				if byte(s, i) ~= 58 then
					parseError(s, i, "Expected ':' after property name in JSON")
				end
				i += 1
				local v = value(depth + 1)
				nk += 1
				if raw then
					obj.keys[nk] = kraw
					obj.names[nk] = k
					obj.vals[nk] = v
				else
					if obj[k] == nil then
						keys[#keys + 1] = k
					end
					obj[k] = v
				end
				ws()
				c = byte(s, i)
				if c == 44 then
					i += 1
					ws()
					if byte(s, i) ~= 34 then
						parseError(s, i, "Expected double-quoted property name in JSON")
					end
				elseif c == 125 then
					i += 1
					if raw then
						obj.n = nk
					end
					return obj
				else
					parseError(s, i, "Expected ',' or '}' after property value in JSON")
				end
			end
		elseif c == 91 then
			deeper(depth)
			i += 1
			local arr = if raw then { t = "array" } else setmetatable({}, ARRAY_MT)
			local len = 0
			ws()
			if byte(s, i) == 93 then
				i += 1
				if raw then
					arr.n = 0
				end
				return arr
			end
			while true do
				len += 1
				arr[len] = value(depth + 1)
				ws()
				c = byte(s, i)
				if c == 44 then
					i += 1
				elseif c == 93 then
					i += 1
					if raw then
						arr.n = len
					end
					return arr
				else
					parseError(s, i, "Expected ',' or ']' after array element in JSON")
				end
			end
		elseif c == 45 or (c and c >= 48 and c <= 57) then
			return number()
		elseif c == 116 then
			return literal("true", if raw then { t = "true" } else true)
		elseif c == 102 then
			return literal("false", if raw then { t = "false" } else false)
		elseif c == 110 then
			return literal("null", if raw then { t = "null" } else null)
		end
		parseError(s, i)
		return nil
	end

	local v = value(0)
	ws()
	if i <= n then
		parseError(s, i, "Unexpected non-whitespace character after JSON")
	end
	return v
end

-- options: replaceSurrogates reads each lone surrogate escape as U+FFFD, as jq does;
-- maxBytes and maxDepth (default Json.limits.textBytes and depth).
function Json.decode(
	text: string,
	options: { replaceSurrogates: boolean?, maxBytes: number?, maxDepth: number? }?
)
	return parse(text, false, options)
end

-- Whether text is valid JSON, and the error when it isn't. options as Json.decode.
function Json.valid(text: string, options): (boolean, any)
	local ok, err = pcall(parse, text, false, options)
	if ok then
		return true, nil
	end
	return false, err
end

-- The string a JSON string literal stands for. Raises a TypeError when text holds
-- another kind of JSON value. options as Json.decode.
function Json.unquote(text: string, options): string
	local v = parse(text, false, options)
	if type(v) ~= "string" then
		local kind = typeOf(v)
		raise(
			"TypeError",
			"JSON text holds "
				.. (if kind == "array" or kind == "object"
					then "an " .. kind
					elseif kind == "null" then "null"
					else "a " .. tostring(kind))
				.. ", not a string"
		)
	end
	return v
end

------------------------------------------------------------------------------
-- Lossless trees: every number and string keeps its text, objects keep duplicate keys.
-- Nodes: { t = "null" | "true" | "false" }, { t = "number", raw, v }, { t = "string", raw,
-- v }, { t = "array", n, [1..n] = node }, { t = "object", n, keys = { raw key text },
-- names = { key }, vals = { node } }.

-- options: maxBytes and maxDepth, as Json.decode.
function Json.tree(text: string, options)
	return parse(text, true, options)
end

return Json
