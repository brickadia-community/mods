--!nonstrict
-- The value model the MessagePack and CBOR codecs share. Tags live in metatables (__pack), so
-- values made before a content reload still read correctly after it.
--
--   null       Pack.null, for nil inside arrays and maps (decoders return it for nil)
--   array      a list; Pack.array(list) marks one, also an empty one
--   map        a table of keys and values; Pack.map(t, keys?) marks one and can fix the key order
--   float      Pack.float(n): n written as a float even when it is whole
--   bytes      Pack.bytes(s): s written as binary (MessagePack bin, CBOR byte string)
--   ext        Pack.ext(type, data): a MessagePack extension
--   tag        a CBOR tag around a value
--   simple     a CBOR simple value
--   undefined  CBOR undefined

local Values = {}

-- how print shows each tagged value
local SHOW = {
	float = function(v)
		return tostring(v.value)
	end,
	bytes = function(v)
		return "bytes(" .. #v.value .. ")"
	end,
	ext = function(v)
		return "ext(" .. v.type .. ", " .. #v.data .. " bytes)"
	end,
	tag = function(v)
		return "tag(" .. v.tag .. ")"
	end,
	simple = function(v)
		return "simple(" .. v.value .. ")"
	end,
}

-- one shared metatable for each kind of tagged value
local TAGGED_MT = {}
for kind, show in SHOW do
	TAGGED_MT[kind] = table.freeze({ __pack = kind, __tostring = show })
end

local function tagged(kind: string, fields)
	return setmetatable(fields or {}, TAGGED_MT[kind])
end

local Sentinels = require("./sentinels")
Values.null = Sentinels.null
Values.undefined = Sentinels.undefined

local ARRAY_MT = { __pack = "array" }

function Values.kindOf(v): string?
	local m = getmetatable(v)
	if type(m) == "table" then
		return rawget(m, "__pack")
	end
	return nil
end
local kindOf = Values.kindOf

function Values.array(list)
	list = list or {}
	if type(list) ~= "table" then
		error("Pack.array: expected a table, got " .. typeof(list), 2)
	end
	return setmetatable(list, ARRAY_MT)
end

-- keys, if given, is the order the keys are written in; keys missing from it come after,
-- sorted.
function Values.map(t, keys)
	t = t or {}
	if type(t) ~= "table" then
		error("Pack.map: expected a table, got " .. typeof(t), 2)
	end
	if keys ~= nil and type(keys) ~= "table" then
		error("Pack.map: keys must be a list", 2)
	end
	return setmetatable(t, { __pack = "map", keys = keys })
end

function Values.mapKeys(t)
	local m = getmetatable(t)
	return type(m) == "table" and rawget(m, "keys") or nil
end

local function number(v, name: string): number
	if typeof(v) == "integer" then
		return integer.tonumber(v)
	end
	if type(v) ~= "number" then
		error(name .. ": expected a number, got " .. typeof(v), 3)
	end
	return v
end

function Values.float(n)
	return table.freeze(tagged("float", { value = number(n, "Pack.float") }))
end

function Values.bytes(s)
	if type(s) == "buffer" then
		s = buffer.tostring(s)
	end
	if type(s) ~= "string" then
		error("Pack.bytes: expected a string or a buffer, got " .. typeof(s), 2)
	end
	return table.freeze(tagged("bytes", { value = s }))
end

local whole = require("./deps").helpers.whole

function Values.ext(kind, data)
	kind = whole(kind, -128, 127)
	if not kind then
		error("Pack.ext: type must be a whole number from -128 to 127", 2)
	end
	if type(data) == "buffer" then
		data = buffer.tostring(data)
	end
	if type(data) ~= "string" then
		error("Pack.ext: data must be a string or a buffer, got " .. typeof(data), 2)
	end
	return table.freeze(tagged("ext", { type = kind, data = data }))
end

function Values.tag(n, value)
	n = whole(n, 0, 2 ^ 53)
	if not n then
		error("Pack.cbor.tag: the tag number must be a whole number from 0 to 2^53", 2)
	end
	return table.freeze(tagged("tag", { tag = n, value = value }))
end

function Values.simple(n)
	n = whole(n, 0, 255)
	if not n or (n >= 20 and n <= 31) then
		error("Pack.cbor.simple: expected 0 to 19 or 32 to 255", 2)
	end
	return table.freeze(tagged("simple", { value = n }))
end

-- Turns the game's integer type into a number when it fits a double exactly; anything else
-- stays as it is.
function Values.plain(v)
	if typeof(v) == "integer" then
		local n = integer.tonumber(v)
		-- 2^53 + 1 reads as 2^53 too
		if n >= -2 ^ 53 and n <= 2 ^ 53 and integer.create(n) == v then
			return n
		end
	end
	return v
end

-- One key for an integer and the number equal to it: the number up to 2^53, and past it, where
-- a number can't hold every integer, the integer.
local function keyOf(k)
	if
		type(k) == "number"
		and k % 1 == 0
		and math.abs(k) > 2 ^ 53
		and k >= -2 ^ 63
		and k < 2 ^ 63
	then
		return integer.create(k)
	end
	return Values.plain(k)
end

-- Deep equality of decoded values: tags and kinds must match, NaN equals NaN, integers and
-- Pack.float values equal the numbers they hold.
local function equal(a, b, depth: number): boolean
	if depth > 256 then
		error("Pack.equal: nested deeper than 256 levels (or a table that holds itself)", 0)
	end
	if typeof(a) == "integer" then
		a = Values.plain(a)
	elseif kindOf(a) == "float" then
		a = a.value
	end
	if typeof(b) == "integer" then
		b = Values.plain(b)
	elseif kindOf(b) == "float" then
		b = b.value
	end
	if a == b then
		return true
	end
	local ta, tb = typeof(a), typeof(b)
	if ta == "number" and tb == "number" then
		return a ~= a and b ~= b
	end
	if ta ~= "table" or tb ~= "table" then
		-- an integer past 2^53 equals a number only when the number holds it exactly
		if ta == "number" and tb == "integer" then
			a, b, ta, tb = b, a, tb, ta
		end
		if ta == "integer" and tb == "number" and b % 1 == 0 and b >= -2 ^ 63 and b < 2 ^ 63 then
			b, tb = integer.create(b), "integer"
		end
		if ta == "integer" and tb == "integer" then
			return integer.tonumber(integer.sub(a, b)) == 0
		end
		return false
	end
	local ka, kb = kindOf(a), kindOf(b)
	local function listy(k)
		return k == nil or k == "array" or k == "map"
	end
	if ka ~= kb and not (listy(ka) and listy(kb)) then
		return false
	end
	if ka == "float" or ka == "bytes" or ka == "simple" then
		return equal(a.value, b.value, depth + 1)
	elseif ka == "ext" then
		return a.type == b.type and a.data == b.data
	elseif ka == "tag" then
		return a.tag == b.tag and equal(a.value, b.value, depth + 1)
	elseif ka == "null" or ka == "undefined" then
		return true
	end
	-- an integer key and the number it equals are the same key
	local byKey = b
	for k in b do
		if typeof(keyOf(k)) ~= typeof(k) then
			byKey = {}
			for key, v in b do
				byKey[keyOf(key)] = v
			end
			break
		end
	end
	local n = 0
	for k, v in a do
		n += 1
		local w = byKey[keyOf(k)]
		if w == nil or not equal(v, w, depth + 1) then
			return false
		end
	end
	for _ in b do
		n -= 1
	end
	return n == 0
end

function Values.equal(a, b): boolean
	return equal(a, b, 0)
end

return Values
