--!nonstrict
-- The builtins written in Luau, which this part adds to the compiler's registries.

-- tells query.luau that this part has loaded again
require("./jq_stamp").loaded = os.clock()

local Json = require("./json")

local byte, sub, find, format = string.byte, string.sub, string.find, string.format
local concat = table.concat
local floor = math.floor

local M = {}

function M.make(P)
	local null, newError, utf8Encode = Json.null, Json.newError, Json.utf8Encode
	local run = P.run
	local V = P.values
	local checkBytes, codepoints, compare, dumpTrunc =
		V.checkBytes, V.codepoints, V.compare, V.dumpTrunc
	local equal, jqFail, keysOf, kind = V.equal, V.jqFail, V.keysOf, V.kind
	local leadBytes, newArray, objectFrom, sanitize =
		V.leadBytes, V.newArray, V.objectFrom, V.sanitize
	local searchCost, spend, stableSort, tick = V.searchCost, V.spend, V.stableSort, V.tick
	local tojson, truthy, typeError, typeError2 = V.tojson, V.truthy, V.typeError, V.typeError2
	local layer, walk = V.layer, V.walk
	local Pt = P.paths
	local add, contains, delpaths, getpath = Pt.add, Pt.contains, Pt.delpaths, Pt.getpath
	local has, index, keysList, length = Pt.has, Pt.index, Pt.keysList, Pt.length
	local setpath, sliceObject, splitString = Pt.setpath, Pt.sliceObject, Pt.splitString
	local subtract, toInt = Pt.subtract, Pt.toInt
	local C = P.compiler
	local BUILTINS, PATH_BUILTINS, checkIterate, collect =
		C.BUILTINS, C.PATH_BUILTINS, C.checkIterate, C.collect
	local extend, realPath = C.extend, C.realPath

	------------------------------------------------------------------------------
	-- Builtins

	local function def(name: string, arity: number, f)
		BUILTINS[name .. "/" .. arity] = f
	end

	local function pure(name: string, f)
		BUILTINS[name .. "/0"] = function(input, env, emit)
			tick()
			return emit(f(input))
		end
	end

	-- a builtin whose arguments are all values ($a; $b): the first argument runs outermost
	local function valued(name: string, arity: number, f)
		BUILTINS[name .. "/" .. arity] = function(input, env, emit, args)
			tick()
			local vals = table.create(arity)
			-- each call after the first, for more outputs of an argument, pays here
			local again = false
			local function step(i)
				if i > arity then
					if again then
						tick()
					end
					again = true
					return emit(f(input, table.unpack(vals, 1, arity)))
				end
				return args[i](input, env, function(v)
					vals[i] = v
					return step(i + 1)
				end)
			end
			return step(1)
		end
	end

	def("empty", 0, function()
		tick()
		return false
	end)
	PATH_BUILTINS["empty/0"] = function()
		tick()
		return false
	end

	local function raiseValue(v)
		spend(V.FAIL_STEPS)
		local msg = if kind(v) == "string" then v else tojson(v) .. " (not a string)"
		error(newError("QueryError", msg, { value = v }), 0)
	end
	def("error", 0, raiseValue)
	def("error", 1, function(input, env, emit, args)
		layer()
		return args[1](input, env, raiseValue)
	end)
	PATH_BUILTINS["error/0"] = function(input)
		return BUILTINS["error/0"](input)
	end
	PATH_BUILTINS["error/1"] = function(input, path, env, emit, args)
		return BUILTINS["error/1"](input, env, emit, args)
	end

	pure("not", function(v)
		return not truthy(v)
	end)
	pure("length", length)
	pure("utf8bytelength", function(v)
		if kind(v) ~= "string" then
			typeError(v, "only strings have UTF-8 byte length")
		end
		return #v
	end)
	pure("type", kind)
	pure("keys", function(v)
		return keysList(v, true)
	end)
	pure("keys_unsorted", function(v)
		return keysList(v, false)
	end)
	valued("has", 1, has)
	valued("contains", 1, function(a, b)
		return contains(a, b)
	end)
	valued("setpath", 2, function(t, p, v)
		return setpath(t, p, v)
	end)
	valued("delpaths", 1, delpaths)
	valued("getpath", 1, getpath)
	PATH_BUILTINS["getpath/1"] = function(input, path, env, emit, args)
		layer()
		return args[1](input, env, function(p)
			tick()
			local v = getpath(input, p)
			spend(#realPath(input, path) // 8)
			local np = table.clone(path)
			for _, k in p do
				np[#np + 1] = k
			end
			return emit(v, np)
		end)
	end

	pure("tostring", function(v)
		if kind(v) == "string" then
			return v
		end
		return tojson(v)
	end)
	pure("tojson", tojson)
	pure("toboolean", function(v)
		if v == "true" then
			return true
		elseif v == "false" then
			return false
		elseif kind(v) == "boolean" then
			return v
		end
		typeError(v, "cannot be parsed as a boolean")
		return nil
	end)
	valued("bsearch", 1, function(list, target)
		if kind(list) ~= "array" then
			typeError(list, "cannot be searched from")
		end
		local lo, hi = 0, #list
		while lo < hi do
			tick()
			local mid = (lo + hi) // 2
			local c = compare(list[mid + 1], target)
			if c == 0 then
				return mid
			elseif c < 0 then
				lo = mid + 1
			else
				hi = mid
			end
		end
		return -1 - lo
	end)
	pure("fromjson", function(v)
		if kind(v) ~= "string" then
			typeError(v, "only strings can be parsed")
		end
		spend(#v // 2)
		-- jq also reads nan
		if find(v, "^%s*%-?[Nn]a[Nn]%s*$") then
			return 0 / 0
		end
		local ok, r = pcall(Json.decode, v, run.decode)
		if not ok then
			local msg = if Json.isError(r) then r.message else tostring(r)
			if find(msg, "levels deep", 1, true) then
				msg = "Exceeds depth limit for parsing"
			end
			jqFail(format("%s (while parsing '%s')", msg, v))
		end
		return r
	end)

	-- jq's tonumber: a whole string as a number, also nan and infinity
	pure("tonumber", function(v)
		local k = kind(v)
		if k == "number" then
			return v
		elseif k ~= "string" then
			typeError(v, "cannot be parsed as a number")
		end
		local s = v
		walk(#s)
		local sign, rest = string.match(s, "^([+-]?)(.*)$")
		local low = string.lower(rest)
		if low == "nan" then
			return 0 / 0
		elseif low == "inf" or low == "infinity" then
			return if sign == "-" then -math.huge else math.huge
		end
		-- the digits, then what is left: two runs of digits side by side in one pattern take
		-- time quadratic in their length
		local whole, after = string.match(rest, "^(%d*)(.*)$")
		local dot, part, tail = string.match(after, "^(%.?)(%d*)(.*)$")
		if
			(whole ~= "" or (dot ~= "" and part ~= ""))
			and (tail == "" or find(tail, "^[eE][+-]?%d+$"))
		then
			local n = tonumber(rest) :: number
			return if sign == "-" then -n else n
		end
		typeError(v, "cannot be parsed as a number")
		return nil
	end)

	local function explode(v)
		if kind(v) ~= "string" then
			jqFail("explode input must be a string")
		end
		spend(utf8.len(v) or #v)
		return newArray(codepoints(sanitize(v)))
	end
	pure("explode", explode)
	local function implode(v)
		if kind(v) ~= "array" then
			jqFail("implode input must be an array")
		end
		local out = table.create(#v)
		for i, c in v do
			if kind(c) ~= "number" then
				typeError(c, "can't be imploded, unicode codepoint needs to be numeric")
			end
			local cp = toInt(c)
			if cp < 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp < 0xE000) or c ~= c then
				cp = 0xFFFD
			end
			out[i] = utf8Encode(cp)
		end
		spend(#v)
		return concat(out)
	end
	pure("implode", implode)
	pure("ascii_downcase", function(v)
		if kind(v) ~= "string" then
			jqFail("explode input must be a string")
		end
		walk(#v)
		return string.lower(v)
	end)
	pure("ascii_upcase", function(v)
		if kind(v) ~= "string" then
			jqFail("explode input must be a string")
		end
		walk(#v)
		return string.upper(v)
	end)

	local function needStrings(name: string, a, b)
		if kind(a) ~= "string" or kind(b) ~= "string" then
			jqFail(name .. "() requires string inputs")
		end
	end
	valued("startswith", 1, function(s, x)
		needStrings("startswith", s, x)
		walk(#x)
		return sub(s, 1, #x) == x
	end)
	valued("endswith", 1, function(s, x)
		needStrings("endswith", s, x)
		walk(#x)
		return #x <= #s and sub(s, #s - #x + 1) == x
	end)
	valued("ltrimstr", 1, function(s, x)
		needStrings("startswith", s, x)
		if #x > 0 and sub(s, 1, #x) == x then
			walk(#s)
			return sub(s, #x + 1)
		end
		walk(#x)
		return s
	end)
	valued("rtrimstr", 1, function(s, x)
		needStrings("endswith", s, x)
		if #x > 0 and #x <= #s and sub(s, #s - #x + 1) == x then
			walk(#s)
			return sub(s, 1, #s - #x)
		end
		walk(#x)
		return s
	end)
	valued("trimstr", 1, function(s, x)
		needStrings("startswith", s, x)
		walk(#s + #x)
		if #x > 0 and sub(s, 1, #x) == x then
			s = sub(s, #x + 1)
		end
		if #x > 0 and #x <= #s and sub(s, #s - #x + 1) == x then
			s = sub(s, 1, #s - #x)
		end
		return s
	end)
	-- the white space jq's trim removes (Unicode White_Space)
	local SPACE = {}
	for _, c in
		{
			0x09,
			0x0A,
			0x0B,
			0x0C,
			0x0D,
			0x20,
			0x85,
			0xA0,
			0x1680,
			0x2000,
			0x2001,
			0x2002,
			0x2003,
			0x2004,
			0x2005,
			0x2006,
			0x2007,
			0x2008,
			0x2009,
			0x200A,
			0x2028,
			0x2029,
			0x202F,
			0x205F,
			0x3000,
		}
	do
		SPACE[c] = true
	end
	-- charges for the white space that trimming steps over, 64 characters at a time
	local function stepOver(seen: number): number
		if seen % 64 == 63 then
			spend(32)
		end
		return seen + 1
	end
	local function trimmer(name: string, left: boolean, right: boolean)
		pure(name, function(v)
			if kind(v) ~= "string" then
				jqFail("trim input must be a string")
			end
			walk(#v)
			local s = sanitize(v)
			local n = #s
			-- a: the first byte kept; b: the last
			local a, b = n + 1, 0
			local seen = 0
			for pos, c in utf8.codes(s) do
				if not (left and SPACE[c]) then
					a = pos
					break
				end
				seen = stepOver(seen)
			end
			if a <= n then
				b = n
				if right then
					while b >= a do
						local start = b
						while byte(s, start) >= 0x80 and byte(s, start) < 0xC0 do
							start -= 1
						end
						if not SPACE[utf8.codepoint(s, start)] then
							break
						end
						b = start - 1
						seen = stepOver(seen)
					end
				end
			end
			if a > b then
				return ""
			elseif a == 1 and b == n then
				return v
			end
			return sub(s, a, b)
		end)
	end
	trimmer("trim", true, true)
	trimmer("ltrim", true, false)
	trimmer("rtrim", false, true)

	valued("split", 1, function(s, sep)
		if kind(s) ~= "string" or kind(sep) ~= "string" then
			jqFail("split input and separator must be strings")
		end
		return splitString(s, sep)
	end)

	valued("join", 1, function(list, sep)
		-- reduce .[] as $i (null; (if .==null then "" else .+$x end) + ($i | if .==null then ""
		-- elif type=="boolean" or type=="number" then tojson else . end)) // ""
		local k = kind(list)
		local items
		if k == "array" then
			items = list
		elseif k == "object" then
			items = {}
			for _, key in keysOf(list) do
				items[#items + 1] = list[key]
			end
		else
			jqFail(
				format(
					"Cannot iterate over %s%s",
					k,
					if k == "null" then " (null)" else " (" .. dumpTrunc(list) .. ")"
				)
			)
		end
		local ks = kind(sep)
		if ks ~= "string" and ks ~= "null" and #items > 1 then
			-- fails at the second item, as jq does: with the text so far in the message
			local acc = null
			for _, x in items do
				tick()
				local left = if acc == null then "" else add(acc, sep)
				local kx = kind(x)
				acc = add(
					left,
					if x == null
						then ""
						elseif kx == "boolean" or kx == "number" then tojson(x)
						else x
				)
			end
			return if truthy(acc) then acc else ""
		end
		local gap = if ks == "string" then sep else ""
		local parts = table.create(2 * #items)
		local np, size = 0, 0
		for i, x in items do
			tick()
			local kx = kind(x)
			local piece = if x == null
				then ""
				elseif kx == "boolean" or kx == "number" then tojson(x)
				else x
			if kind(piece) ~= "string" then
				local sofar = concat(parts, "", 1, np)
				return add(if i > 1 then sofar .. gap else "", piece)
			end
			if i > 1 then
				np += 1
				parts[np] = gap
				size += #gap
				checkBytes(size)
			end
			np += 1
			parts[np] = piece
			size += #piece
			checkBytes(size)
		end
		spend(size // 64)
		return concat(parts, "", 1, np)
	end)

	local function needArray(v, what: string)
		if kind(v) ~= "array" then
			typeError(v, "cannot be " .. what .. ", as it is not an array")
		end
	end

	pure("sort", function(v)
		needArray(v, "sorted")
		return newArray(stableSort(table.clone(v), compare))
	end)

	-- [map([f])] keys for the _by functions
	local function byKeys(input, env, f)
		local k = kind(input)
		if k ~= "array" and k ~= "object" then
			jqFail(
				format(
					"Cannot iterate over %s%s",
					k,
					if k == "null" then " (null)" else " (" .. dumpTrunc(input) .. ")"
				)
			)
		end
		local items = {}
		spend(1 + if k == "array" then #input else #keysOf(input))
		if k == "array" then
			items = table.clone(input)
		else
			for _, key in keysOf(input) do
				items[#items + 1] = input[key]
			end
		end
		local keys = table.create(#items)
		for i, x in items do
			tick()
			keys[i] = newArray(collect(f, x, env))
		end
		return items, keys
	end

	local function sortBy(input, env, f)
		local items, keys = byKeys(input, env, f)
		if kind(input) ~= "array" then
			typeError2(input, newArray(keys), "cannot be sorted, as they are not both arrays")
		end
		local idx = table.create(#items)
		for i = 1, #items do
			idx[i] = i
		end
		idx = stableSort(idx, function(a, b)
			return compare(keys[a], keys[b])
		end)
		return items, keys, idx
	end

	def("sort_by", 1, function(input, env, emit, args)
		local items, _, idx = sortBy(input, env, args[1])
		local out = table.create(#idx)
		for i, j in idx do
			out[i] = items[j]
		end
		return emit(newArray(out))
	end)
	def("group_by", 1, function(input, env, emit, args)
		local items, keys, idx = sortBy(input, env, args[1])
		local out, cur, curKey = {}, nil, nil
		for _, j in idx do
			if cur and compare(keys[j], curKey) == 0 then
				cur[#cur + 1] = items[j]
			else
				cur = newArray({ items[j] })
				curKey = keys[j]
				out[#out + 1] = cur
			end
		end
		return emit(newArray(out))
	end)
	def("unique_by", 1, function(input, env, emit, args)
		local items, keys, idx = sortBy(input, env, args[1])
		local out, curKey = {}, nil
		for n, j in idx do
			if n == 1 or compare(keys[j], curKey) ~= 0 then
				out[#out + 1] = items[j]
				curKey = keys[j]
			end
		end
		return emit(newArray(out))
	end)
	pure("unique", function(v)
		needArray(v, "sorted")
		local sorted = stableSort(table.clone(v), compare)
		local out = {}
		for i, x in sorted do
			if i == 1 or compare(x, out[#out]) ~= 0 then
				out[#out + 1] = x
			end
		end
		return newArray(out)
	end)

	local function minmax(items, keys, isMin: boolean)
		local best, bestKey = null, nil
		for i, x in items do
			local key = keys[i]
			if bestKey == nil then
				best, bestKey = x, key
			else
				local c = compare(key, bestKey)
				if (isMin and c < 0) or (not isMin and c >= 0) then
					best, bestKey = x, key
				end
			end
		end
		return best
	end
	for _, spec in { { "min", true }, { "max", false } } do
		pure(spec[1], function(v)
			if kind(v) ~= "array" then
				typeError2(v, v, "cannot be iterated over")
			end
			spend(#v)
			return minmax(v, v, spec[2])
		end)
		def(spec[1] .. "_by", 1, function(input, env, emit, args)
			local items, keys = byKeys(input, env, args[1])
			if kind(input) ~= "array" then
				typeError2(input, newArray(keys), "cannot be iterated over")
			end
			return emit(minmax(items, keys, spec[2]))
		end)
	end

	def("select", 1, function(input, env, emit, args)
		layer()
		return args[1](input, env, function(c)
			layer()
			if truthy(c) then
				return emit(input)
			end
			return false
		end)
	end)
	PATH_BUILTINS["select/1"] = function(input, path, env, emit, args)
		layer()
		return args[1](input, env, function(c)
			layer()
			if truthy(c) then
				return emit(input, path)
			end
			return false
		end)
	end

	local function iterate(v, fn)
		local k = kind(v)
		if k == "array" then
			for i = 1, #v do
				tick()
				if fn(v[i], i - 1) then
					return true
				end
			end
			return false
		elseif k == "object" then
			for _, key in keysOf(v) do
				tick()
				if fn(v[key], key) then
					return true
				end
			end
			return false
		end
		jqFail(
			format(
				"Cannot iterate over %s%s",
				k,
				if k == "null" then " (null)" else " (" .. dumpTrunc(v) .. ")"
			)
		)
		return false
	end

	def("map", 1, function(input, env, emit, args)
		tick()
		local out = {}
		iterate(input, function(x)
			args[1](x, env, function(v)
				out[#out + 1] = v
				return false
			end)
			return false
		end)
		return emit(newArray(out))
	end)

	def("map_values", 1, function(input, env, emit, args)
		tick()
		local k = kind(input)
		if k == "array" then
			local out = {}
			for i = 1, #input do
				tick()
				local first = nil
				args[1](input[i], env, function(v)
					first = v
					return true
				end)
				if first ~= nil then
					out[#out + 1] = first
				end
			end
			return emit(newArray(out))
		elseif k == "object" then
			local keys, map = {}, {}
			for _, key in keysOf(input) do
				tick()
				local first = nil
				args[1](input[key], env, function(v)
					first = v
					return true
				end)
				if first ~= nil then
					keys[#keys + 1] = key
					map[key] = first
				end
			end
			return emit(objectFrom(keys, map))
		end
		jqFail(
			format(
				"Cannot iterate over %s%s",
				k,
				if k == "null" then " (null)" else " (" .. dumpTrunc(input) .. ")"
			)
		)
		return false
	end)

	-- recurse(f): ., (f | recurse(f)); recurse is recurse(.[]?)
	local function recurseWith(input, env, emit, f)
		local function r(v)
			tick()
			if emit(v) then
				return true
			end
			return f(v, env, r)
		end
		return r(input)
	end
	local function eachOpt(v, env, fn)
		local k = kind(v)
		if k == "array" then
			for i = 1, #v do
				if fn(v[i]) then
					return true
				end
			end
		elseif k == "object" then
			for _, key in keysOf(v) do
				if fn(v[key]) then
					return true
				end
			end
		end
		return false
	end
	def("recurse", 0, function(input, env, emit)
		return recurseWith(input, env, emit, eachOpt)
	end)
	def("recurse", 1, function(input, env, emit, args)
		return recurseWith(input, env, emit, args[1])
	end)
	def("recurse", 2, function(input, env, emit, args)
		local f, cond = args[1], args[2]
		local function r(v)
			tick()
			if emit(v) then
				return true
			end
			return f(v, env, function(x)
				return cond(x, env, function(c)
					if truthy(c) then
						return r(x)
					end
					return false
				end)
			end)
		end
		return r(input)
	end)
	PATH_BUILTINS["recurse/0"] = function(input, path, env, emit)
		local function r(v, p)
			tick()
			if emit(v, p) then
				return true
			end
			checkIterate(v, p)
			local k = kind(v)
			if k == "array" then
				for i = 1, #v do
					if r(v[i], extend(p, i - 1)) then
						return true
					end
				end
			elseif k == "object" then
				for _, key in keysOf(v) do
					if r(v[key], extend(p, key)) then
						return true
					end
				end
			end
			return false
		end
		return r(input, path)
	end
	PATH_BUILTINS["recurse/2"] = function(input, path, env, emit, args, argPaths)
		local fp, cond = argPaths[1], args[2]
		local function r(v, p)
			tick()
			if emit(v, p) then
				return true
			end
			return fp(v, p, env, function(x, xp)
				return cond(x, env, function(c)
					if truthy(c) then
						return r(x, xp)
					end
					return false
				end)
			end)
		end
		return r(input, path)
	end
	PATH_BUILTINS["recurse/1"] = function(input, path, env, emit, args, argPaths)
		local fp = argPaths[1]
		local function r(v, p)
			tick()
			if emit(v, p) then
				return true
			end
			return fp(v, p, env, r)
		end
		return r(input, path)
	end

	-- first(f), last(f): one output, with its path in path mode
	local function pickOne(isLast: boolean)
		return function(input, env, emit, args)
			layer()
			local got = nil
			args[1](input, env, function(v)
				got = v
				return not isLast
			end)
			if got == nil then
				return false
			end
			return emit(got)
		end, function(input, path, env, emit, args, argPaths)
			layer()
			local gv, gp = nil, nil
			argPaths[1](input, path, env, function(v, p)
				gv, gp = v, p
				return not isLast
			end)
			if gv == nil then
				return false
			end
			return emit(gv, gp)
		end
	end
	BUILTINS["first/1"], PATH_BUILTINS["first/1"] = pickOne(false)
	BUILTINS["last/1"] = pickOne(true)

	-- limit($n; f), as jq: counts $n down by 1 per output, stopping at 0 or below
	local function limitRun(n, run, emitOne)
		if compare(n, 0) > 0 then
			local left = n
			local stopped = false
			run(function(...)
				tick()
				left = subtract(left, 1)
				if emitOne(...) then
					stopped = true
					return true
				end
				return compare(left, 0) <= 0
			end)
			return stopped
		elseif equal(n, 0) then
			return false
		end
		jqFail("limit doesn't support negative count")
		return false
	end
	def("limit", 2, function(input, env, emit, args)
		layer()
		return args[1](input, env, function(n)
			return limitRun(n, function(fn)
				return args[2](input, env, fn)
			end, emit)
		end)
	end)
	PATH_BUILTINS["limit/2"] = function(input, path, env, emit, args, argPaths)
		layer()
		return args[1](input, env, function(n)
			return limitRun(n, function(fn)
				return argPaths[2](input, path, env, fn)
			end, emit)
		end)
	end
	-- skip($n; f), and nth($n; f) = first(skip($n; f)), counting as jq does. emitOne returns
	-- true to stop; with onlyFirst the run stops after the first output it passes on.
	local function skipRun(n, run, emitOne, onlyFirst: boolean)
		if compare(n, 0) > 0 then
			local left = n
			run(function(...)
				tick()
				left = subtract(left, 1)
				if compare(left, 0) < 0 then
					return emitOne(...) or onlyFirst
				end
				return false
			end)
		elseif equal(n, 0) then
			run(function(...)
				tick()
				return emitOne(...) or onlyFirst
			end)
		else
			jqFail("skip doesn't support negative count")
		end
	end
	for _, spec in { { "skip", false }, { "nth", true } } do
		local name, onlyFirst = spec[1], spec[2]
		BUILTINS[name .. "/2"] = function(input, env, emit, args)
			layer()
			return args[1](input, env, function(n)
				if onlyFirst and compare(n, 0) < 0 then
					jqFail("nth doesn't support negative indices")
				end
				local stop = false
				skipRun(n, function(fn)
					return args[2](input, env, fn)
				end, function(v)
					stop = emit(v)
					return stop
				end, onlyFirst)
				return stop
			end)
		end
		PATH_BUILTINS[name .. "/2"] = function(input, path, env, emit, args, argPaths)
			layer()
			return args[1](input, env, function(n)
				if onlyFirst and compare(n, 0) < 0 then
					jqFail("nth doesn't support negative indices")
				end
				local stop = false
				skipRun(n, function(fn)
					return argPaths[2](input, path, env, fn)
				end, function(v, p)
					stop = emit(v, p)
					return stop
				end, onlyFirst)
				return stop
			end)
		end
	end
	def("until", 2, function(input, env, emit, args)
		local cond, update = args[1], args[2]
		local function u(v)
			tick()
			return cond(v, env, function(c)
				layer()
				if truthy(c) then
					return emit(v)
				end
				return update(v, env, u)
			end)
		end
		return u(input)
	end)
	def("while", 2, function(input, env, emit, args)
		local cond, update = args[1], args[2]
		local function w(v)
			tick()
			return cond(v, env, function(c)
				layer()
				if truthy(c) then
					if emit(v) then
						return true
					end
					return update(v, env, w)
				end
				return false
			end)
		end
		return w(input)
	end)
	-- repeat(f): jq 1.8 gives f's outputs for the same input over and over
	def("repeat", 1, function(input, env, emit, args)
		local f = args[1]
		while true do
			tick()
			if f(input, env, emit) then
				return true
			end
		end
	end)
	def("isempty", 1, function(input, env, emit, args)
		tick()
		local any = false
		args[1](input, env, function()
			any = true
			return true
		end)
		return emit(not any)
	end)

	local function anyAll(gen, cond, input, env, isAny: boolean)
		local found = false
		gen(input, env, function(x)
			local stop = false
			cond(x, env, function(c)
				if truthy(c) == isAny then
					found = true
					stop = true
					return true
				end
				return false
			end)
			return stop
		end)
		if isAny then
			return found
		end
		return not found
	end
	local EACH_NODE = function(input, env, emit)
		return iterate(input, emit)
	end
	local ID_FN = function(input, env, emit)
		return emit(input)
	end
	for _, spec in { { "any", true }, { "all", false } } do
		local name, isAny = spec[1], spec[2]
		def(name, 0, function(input, env, emit)
			tick()
			return emit(anyAll(EACH_NODE, ID_FN, input, env, isAny))
		end)
		def(name, 1, function(input, env, emit, args)
			tick()
			return emit(anyAll(EACH_NODE, args[1], input, env, isAny))
		end)
		def(name, 2, function(input, env, emit, args)
			tick()
			return emit(anyAll(args[1], args[2], input, env, isAny))
		end)
	end

	local function rangeLoop(from, upto, by, emit)
		if by > 0 then
			local x = from
			while x < upto do
				tick()
				if emit(x) then
					return true
				end
				x += by
			end
		elseif by < 0 then
			local x = from
			while x > upto do
				tick()
				if emit(x) then
					return true
				end
				x += by
			end
		end
		return false
	end
	local function needNumbers(...)
		for i = 1, select("#", ...) do
			if kind((select(i, ...))) ~= "number" then
				jqFail("Range bounds must be numeric")
			end
		end
	end
	def("range", 1, function(input, env, emit, args)
		layer()
		return args[1](input, env, function(upto)
			layer()
			needNumbers(upto)
			return rangeLoop(0, upto, 1, emit)
		end)
	end)
	def("range", 2, function(input, env, emit, args)
		layer()
		return args[1](input, env, function(from)
			return args[2](input, env, function(upto)
				layer()
				needNumbers(from, upto)
				return rangeLoop(from, upto, 1, emit)
			end)
		end)
	end)
	-- range($from; $upto; $by):
	--   $from | while(($by > 0 and . < $upto) or ($by < 0 and . > $upto); . + $by)
	def("range", 3, function(input, env, emit, args)
		layer()
		return args[1](input, env, function(from)
			return args[2](input, env, function(upto)
				return args[3](input, env, function(by)
					layer()
					if
						kind(from) == "number"
						and kind(upto) == "number"
						and kind(by) == "number"
					then
						return rangeLoop(from, upto, by, emit)
					end
					local x = from
					while
						(compare(by, 0) > 0 and compare(x, upto) < 0)
						or (compare(by, 0) < 0 and compare(x, upto) > 0)
					do
						tick()
						if emit(x) then
							return true
						end
						x = add(x, by)
					end
					return false
				end)
			end)
		end)
	end)

	-- add, add(f): reduce f as $x (null; . + $x), with strings, arrays and objects built in
	-- one pass instead of copied at each step
	local function addAll(input, env, f)
		local acc = null
		-- while acc is being built: its kind and the pieces so far
		local building, parts, np, size, keys, map = nil, nil, 0, 0, nil, nil
		local function settle()
			if building == "string" then
				acc = concat(parts, "", 1, np)
			elseif building == "array" then
				acc = newArray(parts)
			elseif building == "object" then
				acc = objectFrom(keys, map)
			end
			building = nil
		end
		f(input, env, function(v)
			tick()
			if v == null then
				return false
			elseif building == nil and type(v) == "number" and type(acc) == "number" then
				acc += v
				return false
			end
			local kv = kind(v)
			if building ~= nil and kv ~= building then
				settle()
			end
			if building == "string" then
				np += 1
				parts[np] = v
				size += #v
				checkBytes(size)
				spend(#v // 64)
			elseif building == "array" then
				spend(#v)
				table.move(v, 1, #v, np + 1, parts)
				np += #v
			elseif building == "object" then
				local vk = keysOf(v)
				spend(#vk)
				for _, key in vk do
					if map[key] == nil then
						keys[#keys + 1] = key
					end
					map[key] = v[key]
				end
			elseif
				acc ~= null
				and kind(acc) == kv
				and (kv == "string" or kv == "array" or kv == "object")
			then
				-- the second piece of a kind starts a build
				building = kv
				if kv == "string" then
					parts, np, size = { acc, v }, 2, #acc + #v
					checkBytes(size)
					spend(size // 64)
				elseif kv == "array" then
					parts = table.clone(acc)
					table.move(v, 1, #v, #acc + 1, parts)
					np = #parts
					spend(np)
				else
					keys, map = table.clone(keysOf(acc)), {}
					for _, key in keys do
						map[key] = acc[key]
					end
					for _, key in keysOf(v) do
						if map[key] == nil then
							keys[#keys + 1] = key
						end
						map[key] = v[key]
					end
					spend(#keys)
				end
			else
				acc = add(acc, v)
			end
			return false
		end)
		settle()
		return acc
	end
	def("add", 0, function(input, env, emit)
		tick()
		return emit(addAll(input, env, EACH_NODE))
	end)
	def("add", 1, function(input, env, emit, args)
		tick()
		return emit(addAll(input, env, args[1]))
	end)

	pure("to_entries", function(v)
		local keys = keysList(v, false)
		-- an entry is an object with a key list of its own
		spend(#keys)
		local out = table.create(#keys)
		for i, k in keys do
			out[i] = objectFrom({ "key", "value" }, { key = k, value = index(v, k) })
		end
		return newArray(out)
	end)

	local function fromEntries(v)
		local keys, map = {}, {}
		iterate(v, function(x)
			local key = null
			for _, name in { "key", "Key", "name", "Name" } do
				local c = index(x, name)
				if truthy(c) then
					key = c
					break
				end
			end
			if kind(key) ~= "string" then
				jqFail(format("Cannot use %s (%s) as object key", kind(key), dumpTrunc(key)))
			end
			local value = if x.value ~= nil then x.value else index(x, "Value")
			if map[key] == nil then
				keys[#keys + 1] = key
			end
			map[key] = value
			return false
		end)
		return objectFrom(keys, map)
	end
	pure("from_entries", fromEntries)
	def("with_entries", 1, function(input, env, emit, args)
		local entries = BUILTINS["to_entries/0"]
		local list = nil
		entries(input, env, function(v)
			list = v
			return true
		end)
		local out = {}
		for _, e in list do
			tick()
			args[1](e, env, function(v)
				out[#out + 1] = v
				return false
			end)
		end
		return emit(fromEntries(newArray(out)))
	end)

	local function flattenTo(v, depth)
		local out = {}
		local function go(list, d)
			iterate(list, function(x)
				if kind(x) == "array" and not equal(d, 0) then
					go(x, subtract(d, 1))
				else
					out[#out + 1] = x
				end
				return false
			end)
		end
		go(v, depth)
		return newArray(out)
	end
	valued("flatten", 1, function(v, depth)
		if compare(depth, 0) < 0 then
			jqFail("flatten depth must not be negative")
		end
		return flattenTo(v, depth)
	end)
	pure("flatten", function(v)
		return flattenTo(v, -1)
	end)

	-- string positions in codepoints, as jq 1.8
	local function strIndices(s: string, x: string)
		local out = {}
		if x == "" then
			return newArray(out)
		end
		searchCost(#s, #x)
		local i, counted, count = 1, 1, 0
		while true do
			tick()
			local j = find(s, x, i, true)
			if not j then
				break
			end
			count += leadBytes(s, counted, j - 1)
			counted = j
			out[#out + 1] = count
			i = j + 1
		end
		return newArray(out)
	end
	valued("indices", 1, function(v, x)
		local kv, kx = kind(v), kind(x)
		if kv == "string" and kx == "string" then
			return strIndices(v, x)
		elseif kv == "array" and kx == "array" then
			return index(v, x)
		elseif kv == "array" then
			return index(v, newArray({ x }))
		end
		return index(v, x)
	end)
	local function firstLast(name: string, pickLast: boolean)
		valued(name, 1, function(v, x)
			local list = BUILTINS["indices/1"]
			local got = null
			list(v, nil, function(r)
				got = r
				return true
			end, {
				function(_, _, e)
					return e(x)
				end,
			})
			if pickLast then
				got = index(got, sliceObject(-1, null))
			end
			return index(got, 0)
		end)
	end
	firstLast("index", false)
	firstLast("rindex", true)
	valued("inside", 1, function(a, b)
		return contains(b, a)
	end)

	pure("floor", function(v)
		if kind(v) ~= "number" then
			typeError(v, "number required")
		end
		return floor(v)
	end)
	local function mathFn(name: string, f)
		pure(name, function(v)
			if kind(v) ~= "number" then
				typeError(v, "number required")
			end
			return f(v)
		end)
	end
	mathFn("sqrt", math.sqrt)
	mathFn("ceil", math.ceil)
	mathFn("round", function(x)
		if x ~= x or x == math.huge or x == -math.huge then
			return x
		end
		return if x >= 0 then floor(x + 0.5) else -floor(-x + 0.5)
	end)
	mathFn("fabs", math.abs)
	mathFn("trunc", toInt)
	mathFn("log", math.log)
	mathFn("log10", math.log10)
	mathFn("log2", function(x)
		return math.log(x, 2)
	end)
	mathFn("exp", math.exp)
	mathFn("exp2", function(x)
		return 2 ^ x
	end)
	mathFn("exp10", function(x)
		return 10 ^ x
	end)
	mathFn("sin", math.sin)
	mathFn("cos", math.cos)
	mathFn("tan", math.tan)
	mathFn("asin", math.asin)
	mathFn("acos", math.acos)
	mathFn("atan", math.atan)
	mathFn("sinh", math.sinh)
	mathFn("cosh", math.cosh)
	mathFn("tanh", math.tanh)
	valued("pow", 2, function(_, a, b)
		if kind(a) ~= "number" or kind(b) ~= "number" then
			jqFail("pow requires numbers")
		end
		return a ^ b
	end)
	valued("atan2", 2, function(_, a, b)
		if kind(a) ~= "number" or kind(b) ~= "number" then
			jqFail("atan2 requires numbers")
		end
		return math.atan2(a, b)
	end)
	pure("infinite", function()
		return math.huge
	end)
	pure("nan", function()
		return 0 / 0
	end)
	pure("isinfinite", function(v)
		if kind(v) ~= "number" then
			return false
		end
		return v == math.huge or v == -math.huge
	end)
	pure("isnan", function(v)
		if kind(v) ~= "number" then
			return false
		end
		return v ~= v
	end)
	pure("isnormal", function(v)
		if kind(v) ~= "number" then
			return false
		end
		local a = math.abs(v)
		return a == a and a ~= math.huge and a >= 2.2250738585072014e-308
	end)
	pure("env", function()
		return objectFrom({}, {})
	end)
	pure("debug", function(v)
		return v
	end)
	pure("stderr", function(v)
		return v
	end)
	pure("input_line_number", function()
		jqFail("Unknown input line number")
	end)

	-- type filters
	for _, spec in
		{
			{ "arrays", "array" },
			{ "objects", "object" },
			{ "booleans", "boolean" },
			{ "numbers", "number" },
			{ "strings", "string" },
			{ "nulls", "null" },
		}
	do
		local want = spec[2]
		def(spec[1], 0, function(input, env, emit)
			tick()
			if kind(input) == want then
				return emit(input)
			end
			return false
		end)
	end
	def("iterables", 0, function(input, env, emit)
		tick()
		local k = kind(input)
		if k == "array" or k == "object" then
			return emit(input)
		end
		return false
	end)
	def("scalars", 0, function(input, env, emit)
		tick()
		local k = kind(input)
		if k ~= "array" and k ~= "object" then
			return emit(input)
		end
		return false
	end)
	def("values", 0, function(input, env, emit)
		tick()
		if input ~= null then
			return emit(input)
		end
		return false
	end)
	for _, name in
		{
			"arrays",
			"objects",
			"booleans",
			"numbers",
			"strings",
			"nulls",
			"iterables",
			"scalars",
			"values",
		}
	do
		local f = BUILTINS[name .. "/0"]
		PATH_BUILTINS[name .. "/0"] = function(input, path, env, emit)
			return f(input, env, function(v)
				return emit(v, path)
			end)
		end
	end

	return {}
end

return M
