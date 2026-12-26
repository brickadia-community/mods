--!nonstrict
-- Indexing, slices, paths (getpath, setpath, delpaths), and arithmetic. Several of these
-- follow jq's C code (parse_slice, jv_set, jv_dels, and delpaths_sorted).
--
-- jq (https://github.com/jqlang/jq) is under the MIT License:
--
--   jq is copyright (C) 2012 Stephen Dolan
--
--   Permission is hereby granted, free of charge, to any person obtaining
--   a copy of this software and associated documentation files (the
--   "Software"), to deal in the Software without restriction, including
--   without limitation the rights to use, copy, modify, merge, publish,
--   distribute, sublicense, and/or sell copies of the Software, and to
--   permit persons to whom the Software is furnished to do so, subject to
--   the following conditions:
--
--   The above copyright notice and this permission notice shall be
--   included in all copies or substantial portions of the Software.
--
--   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
--   EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
--   MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
--   NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
--   LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
--   OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
--   WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

-- tells query.luau that this part has loaded again
require("./jq_stamp").loaded = os.clock()

local Json = require("./json")

local sub, find, format, rep = string.sub, string.find, string.format, string.rep
local insert = table.insert
local floor = math.floor

local M = {}

function M.make(P)
	local null, raise, utf8Encode = Json.null, Json.raise, Json.utf8Encode
	local V = P.values
	local checkBytes, compare, cpLength, cpSlice = V.checkBytes, V.compare, V.cpLength, V.cpSlice
	local dumpTrunc, equal, jqFail, keysOf = V.dumpTrunc, V.equal, V.jqFail, V.keysOf
	local kind, newArray, objDelete, objSet = V.kind, V.newArray, V.objDelete, V.objSet
	local objectFrom, sanitize, searchCost, spend, stableSort =
		V.objectFrom, V.sanitize, V.searchCost, V.spend, V.stableSort
	local tick, typeError, typeError2, walk = V.tick, V.typeError, V.typeError2, V.walk

	------------------------------------------------------------------------------
	-- Indexing and paths

	-- jq's int cast: truncates toward 0
	local function toInt(x: number): number
		if x >= 0 then
			return floor(x)
		end
		return -floor(-x)
	end

	-- the [start, end) bounds of a slice of a sequence of length len, as jq's parse_slice
	local function sliceBounds(len: number, lo, hi): (number, number)
		local dstart = if lo == null then 0 else lo
		local dend = if hi == null then len else hi
		if kind(dstart) ~= "number" or kind(dend) ~= "number" then
			jqFail("Array/string slice indices must be integers")
		end
		if dstart ~= dstart then
			dstart = 0
		end
		if dstart < 0 then
			dstart += len
		end
		if dstart < 0 then
			dstart = 0
		end
		if dstart > len then
			dstart = len
		end
		local start = floor(dstart)
		if dend ~= dend then
			dend = len
		end
		if dend < 0 then
			dend += len
		end
		if dend < 0 then
			dend = start
		end
		local e = if dend > 2147483647 then 2147483647 else floor(dend)
		if e > len then
			e = len
		end
		if e < len and e < dend then
			e += 1
		end
		if e < start then
			e = start
		end
		return start, e
	end

	local function sliceObject(lo, hi)
		local keys = { "start", "end" }
		return objectFrom(keys, { start = lo, ["end"] = hi })
	end

	local function indicesOf(t, sub_)
		local out = newArray({})
		local n, m = #t, #sub_
		if m == 0 then
			return null
		end
		for i = 1, n - m + 1 do
			local ok = true
			local j = 1
			while j <= m do
				if not equal(t[i + j - 1], sub_[j]) then
					ok = false
					break
				end
				j += 1
			end
			spend(j)
			if ok then
				out[#out + 1] = i - 1
			end
		end
		return out
	end

	-- t[k], as jq's INDEX
	local function index(t, k)
		local kt, kk = kind(t), kind(k)
		if kt == "object" and kk == "string" then
			local v = t[k]
			return if v == nil then null else v
		elseif kt == "array" and kk == "number" then
			if k ~= k then
				return null
			end
			local i = toInt(k)
			if i < 0 then
				i += #t
				if i < 0 then
					return null
				end
			end
			local v = t[i + 1]
			return if v == nil then null else v
		elseif kt == "array" and kk == "object" then
			local s, e = sliceBounds(#t, k.start, k["end"])
			if e > s then
				spend(e - s)
			end
			return newArray(table.move(t, s + 1, e, 1, {}))
		elseif kt == "string" and kk == "object" then
			walk(#t)
			local len = cpLength(t)
			local s, e = sliceBounds(len, k.start, k["end"])
			return cpSlice(t, s, e)
		elseif kt == "array" and kk == "array" then
			return indicesOf(t, k)
		elseif kt == "null" and (kk == "string" or kk == "number" or kk == "object") then
			return null
		end
		jqFail(format("Cannot index %s with %s (%s)", kt, kk, dumpTrunc(k)))
		return nil
	end

	-- t with t[k] = v, as jq's jv_set. owned (optional) is the set of tables only the caller
	-- holds: those are changed in place, and the copies made here are added to it.
	local function setIndex(t, k, v, owned)
		local kt, kk = kind(t), kind(k)
		local mine = owned ~= nil and owned[t] == true
		local function made(new)
			if owned then
				owned[new] = true
			end
			return new
		end
		if kk == "string" and (kt == "object" or kt == "null") then
			if kt == "null" then
				return made(objectFrom({ k }, { [k] = v }))
			elseif mine then
				if t[k] == nil then
					insert(keysOf(t), k)
				end
				t[k] = v
				return t
			end
			return made(objSet(t, k, v))
		elseif kk == "number" and (kt == "array" or kt == "null") then
			if k ~= k then
				jqFail("Cannot set array element at NaN index")
			end
			local list = if mine then t elseif kt == "array" then table.clone(t) else {}
			local n = #list
			if not mine then
				spend(n)
			end
			local i = if k >= 2147483647 then 2147483647 else toInt(k)
			if i < 0 then
				i += n
				if i < 0 then
					jqFail("Out of bounds negative array index")
				end
			end
			if i > 536870911 then
				jqFail("Array index too large")
			end
			if i >= n then
				if i - n > 1e6 then
					raise("RangeError", format("an array index of %d is too far past the end", i))
				end
				spend(i - n)
				for j = n + 1, i do
					list[j] = null
				end
			end
			list[i + 1] = v
			return if mine then list else made(newArray(list))
		elseif kk == "object" and (kt == "array" or kt == "null") then
			local list = if kt == "array" then t else {}
			local s, e = sliceBounds(#list, k.start, k["end"])
			if kind(v) ~= "array" then
				jqFail("A slice of an array can only be assigned another array")
			end
			local out = {}
			table.move(list, 1, s, 1, out)
			table.move(v, 1, #v, s + 1, out)
			table.move(list, e + 1, #list, s + #v + 1, out)
			spend(#out)
			return made(newArray(out))
		elseif kk == "object" and kt == "string" then
			jqFail("Cannot update string slices")
		end
		jqFail(format("Cannot update field at %s index of %s", kk, kt))
		return nil
	end

	local MAX_PATH = 10000

	local function getpath(t, path)
		if kind(path) ~= "array" then
			jqFail("Path must be specified as an array")
		end
		if #path > MAX_PATH then
			jqFail("Path too deep")
		end
		spend(#path)
		local v = t
		for _, k in path do
			if v == null then
				return null
			end
			v = index(v, k)
		end
		return v
	end

	-- t with the value at path set; owned as in setIndex
	local function setpath(t, path, value, from: number?, owned)
		if kind(path) ~= "array" then
			jqFail("Path must be specified as an array")
		end
		if #path > MAX_PATH then
			jqFail("Path too deep")
		end
		local i = from or 1
		if i > #path then
			return value
		end
		tick()
		local k = path[i]
		local child = if t == null then null else index(t, k)
		return setIndex(t, k, setpath(child, path, value, i + 1, owned), owned)
	end

	-- t without the keys (one level), as jq's jv_dels: indices count in the array as it was
	local function dels(t, keys)
		local kt = kind(t)
		if kt == "null" or #keys == 0 then
			return t
		elseif kt == "array" then
			local neg, nonneg, starts, ends = {}, {}, {}, {}
			for _, key in keys do
				local kk = kind(key)
				if kk == "number" then
					if key == key then
						insert(if key < 0 then neg else nonneg, key)
					end
				elseif kk == "object" then
					local a, b = sliceBounds(#t, key.start, key["end"])
					insert(starts, a)
					insert(ends, b)
				else
					jqFail(format("Cannot delete %s element of array", kk))
				end
			end
			local len = #t
			-- covered[i + 1]: the slices that start at element i less those that end there.
			-- Its running sum counts the slices around each element in one pass.
			local covered = nil
			if #starts > 0 then
				covered = table.create(len + 1, 0)
				for j = 1, #starts do
					if starts[j] < ends[j] then
						covered[starts[j] + 1] += 1
						covered[ends[j] + 1] -= 1
					end
				end
				spend(#starts)
			end
			local inSlices = 0
			local out = {}
			local ni, pi = 1, 1
			for i = 0, len - 1 do
				local del = false
				while ni <= #neg do
					local d = len + toInt(neg[ni])
					if i == d then
						del = true
					end
					if i < d then
						break
					end
					ni += 1
				end
				while pi <= #nonneg do
					local d = toInt(nonneg[pi])
					if i == d then
						del = true
					end
					if i < d then
						break
					end
					pi += 1
				end
				if covered then
					inSlices += covered[i + 1]
					if inSlices > 0 then
						del = true
					end
				end
				if not del then
					out[#out + 1] = t[i + 1]
				end
			end
			spend(len)
			return newArray(out)
		elseif kt == "object" then
			for _, key in keys do
				if kind(key) ~= "string" then
					jqFail(format("Cannot delete field at index of %s", kind(key)))
				end
				t = objDelete(t, key)
			end
			return t
		end
		jqFail(format("Cannot delete fields from %s", kt))
		return nil
	end

	-- obj without the sorted paths, from position start of each, as jq's delpaths_sorted
	local function delSorted(obj, paths, start: number)
		local delkeys = {}
		local i, n = 1, #paths
		while i <= n do
			tick()
			local key = paths[i][start + 1]
			local whole = #paths[i] == start + 1
			local j = i + 1
			while j <= n and equal(key, paths[j][start + 1]) do
				j += 1
			end
			if whole then
				delkeys[#delkeys + 1] = key
			else
				local sub_ = index(obj, key)
				if sub_ ~= null then
					obj = setIndex(
						obj,
						key,
						delSorted(sub_, table.move(paths, i, j - 1, 1, {}), start + 1)
					)
				end
			end
			i = j
		end
		return dels(obj, delkeys)
	end

	local function delpaths(t, paths)
		if kind(paths) ~= "array" then
			jqFail("Paths must be specified as an array")
		end
		local list = stableSort(table.clone(paths), compare)
		for _, p in list do
			if kind(p) ~= "array" then
				jqFail("Path must be specified as an array")
			end
			if #p > MAX_PATH then
				jqFail("Path too deep")
			end
		end
		if #list == 0 then
			return t
		elseif #list[1] == 0 then
			return null
		end
		return delSorted(t, list, 0)
	end

	------------------------------------------------------------------------------
	-- Arithmetic

	local function add(a, b)
		if a == null then
			return b
		elseif b == null then
			return a
		end
		local ka, kb = kind(a), kind(b)
		if ka == "number" and kb == "number" then
			return a + b
		elseif ka == "string" and kb == "string" then
			checkBytes(#a + #b)
			spend((#a + #b) // 64)
			return a .. b
		elseif ka == "array" and kb == "array" then
			local out = table.clone(a)
			table.move(b, 1, #b, #a + 1, out)
			spend(1 + #out)
			return newArray(out)
		elseif ka == "object" and kb == "object" then
			local keys = table.clone(keysOf(a))
			local map = {}
			for _, k in keys do
				map[k] = a[k]
			end
			for _, k in keysOf(b) do
				if map[k] == nil then
					keys[#keys + 1] = k
				end
				map[k] = b[k]
			end
			spend(1 + #keys)
			return objectFrom(keys, map)
		end
		typeError2(a, b, "cannot be added")
		return nil
	end

	local function subtract(a, b)
		local ka, kb = kind(a), kind(b)
		if ka == "number" and kb == "number" then
			return a - b
		elseif ka == "array" and kb == "array" then
			local out = {}
			spend(#a * math.max(#b, 1))
			for _, x in a do
				local keep = true
				for _, y in b do
					if equal(x, y) then
						keep = false
						break
					end
				end
				if keep then
					out[#out + 1] = x
				end
			end
			return newArray(out)
		end
		typeError2(a, b, "cannot be subtracted")
		return nil
	end

	local function deepMerge(a, b)
		local keys = table.clone(keysOf(a))
		spend(#keys + #keysOf(b))
		local map = {}
		for _, k in keys do
			map[k] = a[k]
		end
		for _, k in keysOf(b) do
			local bv = b[k]
			local av = map[k]
			if av == nil then
				keys[#keys + 1] = k
				map[k] = bv
			elseif kind(av) == "object" and kind(bv) == "object" then
				map[k] = deepMerge(av, bv)
			else
				map[k] = bv
			end
		end
		tick()
		return objectFrom(keys, map)
	end

	local function multiply(a, b)
		local ka, kb = kind(a), kind(b)
		if ka == "number" and kb == "number" then
			return a * b
		elseif (ka == "string" and kb == "number") or (ka == "number" and kb == "string") then
			local s, n = a, b
			if ka == "number" then
				s, n = b, a
			end
			if n ~= n or n < 0 then
				return null
			end
			local times = if n > 2147483647 then 2147483647 else floor(n)
			if times == 0 or #s == 0 then
				return ""
			end
			-- jq's own cut-off lies between 2^30 and 2^31 bytes; outputBytes stops far sooner
			if #s * times > 1073741824 then
				jqFail("Repeat string result too long")
			end
			checkBytes(#s * times)
			spend(#s * times // 64)
			return rep(s, times)
		elseif ka == "object" and kb == "object" then
			return deepMerge(a, b)
		end
		typeError2(a, b, "cannot be multiplied")
		return nil
	end

	local function splitString(s: string, sep: string)
		local out = {}
		if s == "" then
			return newArray(out)
		end
		if sep == "" then
			spend(utf8.len(s) or #s)
			for _, c in utf8.codes(sanitize(s)) do
				out[#out + 1] = utf8Encode(c)
			end
			return newArray(out)
		end
		searchCost(#s, #sep)
		local i = 1
		while true do
			tick()
			local j = find(s, sep, i, true)
			if not j then
				out[#out + 1] = sub(s, i)
				break
			end
			out[#out + 1] = sub(s, i, j - 1)
			i = j + #sep
		end
		return newArray(out)
	end

	local function divide(a, b)
		local ka, kb = kind(a), kind(b)
		if ka == "number" and kb == "number" then
			if b == 0 then
				typeError2(a, b, "cannot be divided because the divisor is zero")
			end
			return a / b
		elseif ka == "string" and kb == "string" then
			return splitString(a, b)
		end
		typeError2(a, b, "cannot be divided")
		return nil
	end

	local INT_MAX = integer.fromstring("9223372036854775807")
	local INT_MIN = integer.fromstring("-9223372036854775808")

	-- jq's cast of a double to intmax_t, clamped
	local function dtoi(n: number)
		if n <= -9223372036854775808 then
			return INT_MIN
		elseif n >= 9223372036854775807 then
			return INT_MAX
		end
		return integer.create(toInt(n))
	end

	local function modulo(a, b)
		local ka, kb = kind(a), kind(b)
		if ka == "number" and kb == "number" then
			if a ~= a or b ~= b then
				return 0 / 0
			end
			local bi = dtoi(b)
			if bi == integer.create(0) then
				typeError2(a, b, "cannot be divided (remainder) because the divisor is zero")
			end
			if bi == integer.create(-1) then
				return 0
			end
			return integer.tonumber(integer.rem(dtoi(a), bi))
		end
		typeError2(a, b, "cannot be divided (remainder)")
		return nil
	end

	local ARITH =
		{ ["+"] = add, ["-"] = subtract, ["*"] = multiply, ["/"] = divide, ["%"] = modulo }

	local CMP = {
		["=="] = function(a, b)
			return equal(a, b)
		end,
		["!="] = function(a, b)
			return not equal(a, b)
		end,
		["<"] = function(a, b)
			return compare(a, b) < 0
		end,
		["<="] = function(a, b)
			return compare(a, b) <= 0
		end,
		[">"] = function(a, b)
			return compare(a, b) > 0
		end,
		[">="] = function(a, b)
			return compare(a, b) >= 0
		end,
	}

	local function negate(v)
		if kind(v) ~= "number" then
			typeError(v, "cannot be negated")
		end
		return -v
	end

	local function length(v)
		local k = kind(v)
		if k == "null" then
			return 0
		elseif k == "boolean" then
			typeError(v, "has no length")
		elseif k == "number" then
			return math.abs(v)
		elseif k == "string" then
			walk(#v)
			return cpLength(v)
		elseif k == "array" then
			return #v
		end
		return #keysOf(v)
	end

	local function keysList(v, sorted: boolean)
		local k = kind(v)
		if k == "object" then
			local keys = table.clone(keysOf(v))
			if sorted then
				table.sort(keys)
			end
			spend(#keys)
			return newArray(keys)
		elseif k == "array" then
			local out = table.create(#v)
			for i = 1, #v do
				out[i] = i - 1
			end
			spend(#v)
			return newArray(out)
		end
		typeError(v, "has no keys")
		return nil
	end

	local function has(t, k)
		local kt, kk = kind(t), kind(k)
		if kt == "object" and kk == "string" then
			return t[k] ~= nil
		elseif kt == "array" and kk == "number" then
			local i = toInt(k)
			return i >= 0 and i < #t
		end
		if kt == "null" then
			return false
		end
		jqFail(format("Cannot check whether %s has a %s key", kt, kk))
		return false
	end

	local function contains(a, b): boolean
		local ka, kb = kind(a), kind(b)
		tick()
		if ka == "object" and kb == "object" then
			for _, k in keysOf(b) do
				local av, bv = a[k], b[k]
				if av == nil or kind(av) ~= kind(bv) or not contains(av, bv) then
					return false
				end
			end
			return true
		elseif ka == "array" and kb == "array" then
			for _, y in b do
				local found = false
				spend(#a)
				for _, x in a do
					if kind(x) == kind(y) and contains(x, y) then
						found = true
						break
					end
				end
				if not found then
					return false
				end
			end
			return true
		elseif ka == "string" and kb == "string" then
			searchCost(#a, #b)
			return find(a, b, 1, true) ~= nil
		elseif ka == kb or (ka == "boolean" and kb == "boolean") then
			return equal(a, b)
		end
		typeError2(a, b, "cannot have their containment checked")
		return false
	end

	return {
		ARITH = ARITH,
		CMP = CMP,
		add = add,
		contains = contains,
		delpaths = delpaths,
		getpath = getpath,
		has = has,
		index = index,
		keysList = keysList,
		length = length,
		negate = negate,
		setpath = setpath,
		sliceObject = sliceObject,
		splitString = splitString,
		subtract = subtract,
		toInt = toInt,
	}
end

return M
