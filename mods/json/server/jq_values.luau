--!nonstrict
-- Work limits (the step and byte counters), values (every table tagged), order and
-- equality as jq has them, and UTF-8.

-- tells query.luau that this part has loaded again
require("./jq_stamp").loaded = os.clock()

local Json = require("./json")

local byte, char, sub, find, format =
	string.byte, string.char, string.sub, string.find, string.format
local concat = table.concat

local M = {}

function M.make(P)
	local null, raise, newError, quoteString =
		Json.null, Json.raise, Json.newError, Json.quoteString
	local jqNumber = Json.jqNumber

	local ARRAY_MT = getmetatable(Json.array())

	local function newArray(list)
		return setmetatable(list or {}, ARRAY_MT)
	end

	------------------------------------------------------------------------------
	-- Work limits. One run at a time: query.luau sets them (work.begin) when a run or a
	-- compile starts.

	local steps, maxSteps = 0, 0
	-- what one counted step is worth: query.luau's COMPILE_STEPS while a filter compiles, else 1
	local stepScale = 1
	local maxBytes = 0

	local function budget()
		raise(
			"Budget",
			format("query too complex: it took more than %d steps", maxSteps * stepScale)
		)
	end

	local function tick()
		steps += 1
		if steps > maxSteps then
			budget()
		end
	end

	local function spend(n: number)
		steps += n
		if steps > maxSteps then
			budget()
		end
	end

	-- what a part costs that only hands values on (a pipe, a filter argument, select), each time
	-- it starts and for each value that goes through it: enough that a filter of many such parts
	-- inside each other can't do much work in few steps
	local LAYER_STEPS = 0.25

	local function layer()
		steps += LAYER_STEPS
		if steps > maxSteps then
			budget()
		end
	end

	-- work that reads a string of n bytes once
	local function walk(n: number)
		if n >= 32 then
			spend(n // 32)
		end
	end

	-- work a plain-text search may take: a needle of m bytes can be compared at each of the
	-- haystack's n bytes
	local function searchCost(n: number, m: number)
		spend((n // 32) * (1 + m // 32))
	end

	local function checkBytes(n: number)
		if n > maxBytes then
			raise(
				"RangeError",
				format("query made a string of %d bytes, more than %d", n, maxBytes)
			)
		end
	end

	-- The counters above, for query.luau: begin sets them for a run or a compile (bytes, when
	-- given, is the longest string the query may make), scale changes what a step is worth, and
	-- steps reads the count.
	local work = {
		begin = function(spent: number, max: number, scale: number, bytes: number?)
			steps, maxSteps, stepScale = spent, max, scale
			if bytes then
				maxBytes = bytes
			end
		end,
		scale = function(scale: number)
			stepScale = scale
		end,
		steps = function(): number
			return math.ceil(steps)
		end,
	}

	------------------------------------------------------------------------------
	-- Values (normalized: every table is tagged)

	local function kind(v): string
		local t = type(v)
		if t == "table" then
			return getmetatable(v).__json
		end
		return t
	end

	local function keysOf(o)
		return getmetatable(o).keys
	end

	local function objectFrom(keys, map)
		return setmetatable(map, { __json = "object", keys = keys })
	end

	-- a copy of o with k set to v
	local function objSet(o, k: string, v)
		local keys = keysOf(o)
		spend(#keys)
		local nk = table.clone(keys)
		local map = {}
		for _, key in keys do
			map[key] = o[key]
		end
		if map[k] == nil then
			nk[#nk + 1] = k
		end
		map[k] = v
		return objectFrom(nk, map)
	end

	local function objDelete(o, k: string)
		if o[k] == nil then
			return o
		end
		local nk, map = {}, {}
		spend(#keysOf(o))
		for _, key in keysOf(o) do
			if key ~= k then
				nk[#nk + 1] = key
				map[key] = o[key]
			end
		end
		return objectFrom(nk, map)
	end

	-- s without a character cut off at its end
	local function utf8Prefix(s: string): string
		local n = #s
		for back = 0, math.min(3, n - 1) do
			local c = byte(s, n - back)
			if c < 0x80 then
				return s
			elseif c >= 0xC0 then
				local need = if c >= 0xF0 then 4 elseif c >= 0xE0 then 3 else 2
				return if back + 1 >= need then s else sub(s, 1, n - back - 1)
			end
		end
		return s
	end

	-- jq's dump of v, cut after limit bytes (nil: whole); past 10000 levels jq writes a marker
	local function dump(v, limit: number?): string
		local out, size = {}, 0
		local stop = limit or math.huge
		-- a string longer than the limit is cut before it is quoted, still past the limit
		local function quoted(s: string): string
			return quoteString(if #s > stop + 4 then utf8Prefix(sub(s, 1, stop + 4)) else s, true)
		end
		local function put(s: string)
			out[#out + 1] = s
			size += #s
			if size > stop then
				error("cut", 0)
			end
		end
		local function go(x, depth: number)
			local k = kind(x)
			if depth > 10000 and (k == "array" or k == "object") then
				put("<skipped: too deep>")
			elseif k == "string" then
				put(quoted(x))
			elseif k == "number" then
				put(jqNumber(x))
			elseif k == "boolean" then
				put(if x then "true" else "false")
			elseif k == "null" then
				put("null")
			elseif k == "array" then
				put("[")
				for i, y in x do
					if i > 1 then
						put(",")
					end
					go(y, depth + 1)
				end
				put("]")
			else
				put("{")
				for i, key in keysOf(x) do
					if i > 1 then
						put(",")
					end
					put(quoted(key))
					put(":")
					go(x[key], depth + 1)
				end
				put("}")
			end
		end
		local ok, err = pcall(go, v, 0)
		if not ok and err ~= "cut" then
			error(err, 0)
		end
		return concat(out)
	end

	-- jq's dump for error messages: past 29 bytes, the first 25, "..." and the closing mark
	local function dumpTrunc(v): string
		local s = dump(v, 40)
		if #s <= 29 then
			return s
		end
		local k = kind(v)
		return utf8Prefix(sub(s, 1, 25))
			.. "..."
			.. (
				if k == "array"
					then "]"
					elseif k == "object" then "}"
					elseif k == "string" then '"'
					else ""
			)
	end

	-- what making and catching an error costs, in steps
	local FAIL_STEPS = 30

	local function jqFail(msg: string)
		spend(FAIL_STEPS)
		error(newError("QueryError", msg, { value = msg }), 0)
	end

	local function typeError(v, msg: string)
		jqFail(format("%s (%s) %s", kind(v), dumpTrunc(v), msg))
	end

	local function typeError2(a, b, msg: string)
		jqFail(format("%s (%s) and %s (%s) %s", kind(a), dumpTrunc(a), kind(b), dumpTrunc(b), msg))
	end

	local function tojson(v): string
		-- no more than the steps left can pay for
		local s = if type(v) == "number"
			then jqNumber(v)
			else dump(v, math.min(maxBytes, 2 * math.max(maxSteps - steps, 0) + 2))
		spend(#s // 2)
		checkBytes(#s)
		return s
	end

	------------------------------------------------------------------------------
	-- Order and equality, as jq: null < false < true < numbers < strings < arrays < objects

	local RANK = { null = 0, number = 3, string = 4, array = 5, object = 6 }

	local function rank(v, k: string): number
		if k == "boolean" then
			return if v then 2 else 1
		end
		return RANK[k]
	end

	local compare

	local function sortedKeys(o)
		local keys = table.clone(keysOf(o))
		spend(#keys)
		table.sort(keys)
		return keys
	end

	function compare(a, b): number
		local ka, kb = kind(a), kind(b)
		local ra, rb = rank(a, ka), rank(b, kb)
		if ra ~= rb then
			return if ra < rb then -1 else 1
		end
		if ka == "number" then
			-- NaN sorts below every number, itself included
			if a ~= a then
				return -1
			elseif b ~= b then
				return 1
			end
			return if a < b then -1 elseif a == b then 0 else 1
		elseif ka == "string" then
			if a == b then
				return 0
			end
			local n = #a
			if n > 256 and #b > 256 then
				spend(math.min(n, #b) // 64)
			end
			return if a < b then -1 else 1
		elseif ka == "array" then
			local n = math.min(#a, #b)
			spend(n)
			for i = 1, n do
				local c = compare(a[i], b[i])
				if c ~= 0 then
					return c
				end
			end
			return if #a < #b then -1 elseif #a == #b then 0 else 1
		elseif ka == "object" then
			local sa, sb = sortedKeys(a), sortedKeys(b)
			local n = math.min(#sa, #sb)
			for i = 1, n do
				if sa[i] ~= sb[i] then
					return if sa[i] < sb[i] then -1 else 1
				end
			end
			if #sa ~= #sb then
				return if #sa < #sb then -1 else 1
			end
			for _, k in sa do
				local c = compare(a[k], b[k])
				if c ~= 0 then
					return c
				end
			end
			return 0
		end
		return 0
	end

	local function equal(a, b): boolean
		if a == b then
			return a == a or kind(a) ~= "number"
		end
		local ka = kind(a)
		if ka ~= "array" and ka ~= "object" then
			return false
		end
		if kind(b) ~= ka then
			return false
		end
		return compare(a, b) == 0
	end

	-- stable merge sort of list by less (cmp < 0)
	local function stableSort(list, cmp)
		local n = #list
		spend(n * math.ceil(math.log(n + 1, 2)))
		if n < 2 then
			return list
		end
		local src, dst = list, table.create(n)
		local width = 1
		while width < n do
			local i = 1
			while i <= n do
				local mid = math.min(i + width, n + 1)
				local hi = math.min(i + 2 * width, n + 1)
				local a, b, k = i, mid, i
				while a < mid and b < hi do
					if cmp(src[b], src[a]) < 0 then
						dst[k] = src[b]
						b += 1
					else
						dst[k] = src[a]
						a += 1
					end
					k += 1
				end
				while a < mid do
					dst[k] = src[a]
					a += 1
					k += 1
				end
				while b < hi do
					dst[k] = src[b]
					b += 1
					k += 1
				end
				i += 2 * width
			end
			src, dst = dst, src
			width *= 2
			spend(n)
		end
		return src
	end

	local function truthy(v): boolean
		return v ~= false and v ~= null
	end

	------------------------------------------------------------------------------
	-- UTF-8

	local function codepoints(s: string)
		local out = {}
		for _, c in utf8.codes(s) do
			out[#out + 1] = c
		end
		return out
	end

	local function cpLength(s: string): number
		local n = utf8.len(s)
		if n then
			return n
		end
		-- invalid UTF-8: count lead bytes
		local _, count = string.gsub(s, "[^\128-\191]", "")
		return count
	end

	-- s with bad UTF-8 replaced by U+FFFD the way jq reads bytes: a lead byte and the
	-- continuation bytes after it (up to the length the lead promises) make one character.
	local LEAD = table.create(256, 0)
	for c = 0xC2, 0xDF do
		LEAD[c + 1] = 2
	end
	for c = 0xE0, 0xEF do
		LEAD[c + 1] = 3
	end
	for c = 0xF0, 0xF4 do
		LEAD[c + 1] = 4
	end
	local FIRST = { 0, 0x80, 0x800, 0x10000 }
	local function sanitize(s: string): string
		if not find(s, "[\128-\255]") then
			return s
		end
		if utf8.len(s) and not find(s, "\237[\160-\191]") then
			return s
		end
		local out = {}
		local i, n = 1, #s
		while i <= n do
			local c = byte(s, i)
			if c < 0x80 then
				out[#out + 1] = char(c)
				i += 1
			else
				local len = LEAD[c + 1]
				local cp = -1
				if len == 0 then
					len = 1
				elseif i + len - 1 > n then
					len = n - i + 1
				else
					cp = c % (if len == 2 then 0x20 elseif len == 3 then 0x10 else 0x08)
					for j = 1, len - 1 do
						local b = byte(s, i + j)
						if b < 0x80 or b > 0xBF then
							cp = -1
							len = j
							break
						end
						cp = cp * 64 + (b - 0x80)
					end
					if
						cp ~= -1
						and (cp < FIRST[len] or (cp >= 0xD800 and cp <= 0xDFFF) or cp > 0x10FFFF)
					then
						cp = -1
					end
				end
				out[#out + 1] = if cp == -1 then "\239\191\189" else sub(s, i, i + len - 1)
				i += len
			end
		end
		return concat(out)
	end

	-- the code points in bytes a to b of s: the bytes there that don't continue a character
	local function leadBytes(s: string, a: number, b: number): number
		if b < a then
			return 0
		end
		local n = utf8.len(s, a, b)
		if n then
			return n
		end
		local _, count = string.gsub(sub(s, a, b), "[^\128-\191]", "")
		return count
	end

	-- byte positions in s of code point offsets (from 0) that never go down, in one pass
	local function byteCursor(s: string)
		local cp, pos = 0, 1
		return function(target: number): number
			if target > cp then
				pos = utf8.offset(s, target - cp + 1, pos) or (#s + 1)
				cp = target
			end
			return pos
		end
	end

	-- the codepoint slice [from, to) of s, from 0
	local function cpSlice(s: string, from: number, to: number): string
		if from >= to then
			return ""
		end
		local bs = utf8.offset(s, from + 1) or (#s + 1)
		local be = utf8.offset(s, to + 1) or (#s + 1)
		return sub(s, bs, be - 1)
	end

	return {
		byteCursor = byteCursor,
		checkBytes = checkBytes,
		codepoints = codepoints,
		compare = compare,
		cpLength = cpLength,
		cpSlice = cpSlice,
		dumpTrunc = dumpTrunc,
		FAIL_STEPS = FAIL_STEPS,
		equal = equal,
		jqFail = jqFail,
		keysOf = keysOf,
		kind = kind,
		layer = layer,
		leadBytes = leadBytes,
		newArray = newArray,
		objDelete = objDelete,
		objSet = objSet,
		objectFrom = objectFrom,
		sanitize = sanitize,
		searchCost = searchCost,
		spend = spend,
		stableSort = stableSort,
		tick = tick,
		tojson = tojson,
		truthy = truthy,
		typeError = typeError,
		typeError2 = typeError2,
		walk = walk,
		work = work,
	}
end

return M
