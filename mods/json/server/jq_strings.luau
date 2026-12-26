--!nonstrict
-- Formats (@base64, @uri, @csv, and the rest) and regular expressions (test, match,
-- capture, scan, splits, sub, and gsub), through regex when setRegex has been given it.

-- tells query.luau that this part has loaded again
require("./jq_stamp").loaded = os.clock()

local Helpers = require("@lib_helpers/server/api")
local Json = require("./json")

local sub, find, format = string.sub, string.find, string.format
local concat = table.concat

local M = {}

function M.make(P)
	local null, raise, jqNumber = Json.null, Json.raise, Json.jqNumber
	local percentEncode, percentDecode, isUtf8 =
		Helpers.percentEncode, Helpers.percentDecode, Helpers.isUtf8
	local run = P.run
	local V = P.values
	local byteCursor, checkBytes, cpLength, dumpTrunc, jqFail =
		V.byteCursor, V.checkBytes, V.cpLength, V.dumpTrunc, V.jqFail
	local kind, newArray, objectFrom, sanitize = V.kind, V.newArray, V.objectFrom, V.sanitize
	local spend, tick, tojson, typeError = V.spend, V.tick, V.tojson, V.typeError
	local walk = V.walk
	local Pt = P.paths
	local add = Pt.add
	local C = P.compiler
	local BUILTINS, FORMATS, collect = C.BUILTINS, C.FORMATS, C.collect

	-- Formats

	local base64, unbase64 = Helpers.base64, Helpers.unbase64
	local LOOSE_BASE64 = table.freeze({ loose = true })

	local function textOf(v): string
		if kind(v) == "string" then
			return v
		end
		return tojson(v)
	end

	FORMATS.text = textOf
	FORMATS.json = tojson
	FORMATS.base64 = function(v)
		local s = textOf(v)
		spend((#s + 2) // 3)
		return base64(s)
	end
	-- read as jq reads it: up to the first "=", with no padding needed and the last
	-- character's unused bits ignored
	FORMATS.base64d = function(v)
		local s = textOf(v)
		spend(#s // 4 * 3)
		local out = unbase64(s, LOOSE_BASE64)
		if out == nil then
			local text = string.match(s, "^[^=]*")
			typeError(
				s,
				if find(text, "[^%w+/]")
					then "is not valid base64 data"
					else "trailing base64 byte found"
			)
		end
		return sanitize(out)
	end
	-- a format's text: its size checked and its bytes charged
	local function formatted(s: string): string
		checkBytes(#s)
		walk(#s)
		return s
	end

	FORMATS.html = function(v)
		local s = textOf(v)
		spend(#s // 8)
		return formatted((string.gsub(s, "[<>&'\"]", {
			["<"] = "&lt;",
			[">"] = "&gt;",
			["&"] = "&amp;",
			["'"] = "&apos;",
			['"'] = "&quot;",
		})))
	end
	FORMATS.urid = function(v)
		local s = textOf(v)
		spend(#s // 8)
		local out = percentDecode(s, true)
		if not out or not isUtf8(out) then
			typeError(s, "is not a valid uri encoding")
		end
		return out
	end
	FORMATS.uri = function(v)
		local s = textOf(v)
		spend(#s // 8)
		return formatted(percentEncode(s, "[^%w%-_%.~]"))
	end
	local function rowItems(v, name: string)
		if kind(v) ~= "array" then
			typeError(v, "cannot be " .. name .. "-formatted, only array")
		end
		return v
	end
	-- charges a row's cell and checks the row's size so far, which starts at -1 (a row has one
	-- separator fewer than cells)
	local function cell(size: number, text: string): number
		tick()
		walk(#text)
		size += #text + 1
		checkBytes(size)
		return size
	end

	FORMATS.csv = function(v)
		local out = {}
		local size = -1
		for i, x in rowItems(v, "csv") do
			local k = kind(x)
			if k == "number" then
				out[i] = jqNumber(x)
			elseif k == "string" then
				spend(#x // 8)
				out[i] = '"' .. string.gsub(x, '"', '""') .. '"'
			elseif k == "boolean" then
				out[i] = if x then "true" else "false"
			elseif k == "null" then
				out[i] = ""
			else
				typeError(x, "is not valid in a csv row")
			end
			size = cell(size, out[i])
		end
		return concat(out, ",")
	end
	FORMATS.tsv = function(v)
		local out = {}
		local size = -1
		for i, x in rowItems(v, "tsv") do
			local k = kind(x)
			if k == "number" then
				out[i] = jqNumber(x)
			elseif k == "string" then
				spend(#x // 8)
				out[i] = (
					string.gsub(
						x,
						"[\\\t\n\r]",
						{ ["\\"] = "\\\\", ["\t"] = "\\t", ["\n"] = "\\n", ["\r"] = "\\r" }
					)
				)
			elseif k == "boolean" then
				out[i] = if x then "true" else "false"
			elseif k == "null" then
				out[i] = ""
			else
				typeError(x, "is not valid in a csv row")
			end
			size = cell(size, out[i])
		end
		return concat(out, "\t")
	end
	FORMATS.sh = function(v)
		local items = if kind(v) == "array" then v else { v }
		local out = {}
		local size = -1
		for i, x in items do
			local k = kind(x)
			if k == "string" then
				spend(#x // 8)
				out[i] = "'" .. string.gsub(x, "'", "'\\''") .. "'"
			elseif k == "array" or k == "object" then
				typeError(x, "can not be escaped for shell")
			else
				out[i] = tojson(x)
			end
			size = cell(size, out[i])
		end
		return concat(out, " ")
	end

	------------------------------------------------------------------------------
	-- Regular expressions, through regex (setRegex). Patterns use JavaScript syntax.

	local Regex = nil

	-- What compiling a pattern charges: this many steps, and as many again for each byte
	local PATTERN_STEPS, PATTERN_BYTE_STEPS = 100, 4
	-- What a search charges, on top of the regex steps it takes; a match found charges one more
	-- step for each of its groups
	local SEARCH_STEPS = 3

	-- Runs fn() with every search in it sharing one budget of steps regex steps.
	local function withRegexBudget(steps: number, fn)
		if Regex then
			Regex.budget({ steps = steps }, fn)
		else
			fn()
		end
	end

	local function setRegex(api)
		Regex = api
	end

	-- the name of each capture group, by group number
	local function groupNames(src: string)
		local names = {}
		local n = 0
		local i, len = 1, #src
		local inClass = false
		while i <= len do
			local c = sub(src, i, i)
			if c == "\\" then
				i += 2
			elseif inClass then
				if c == "]" then
					inClass = false
				end
				i += 1
			elseif c == "[" then
				inClass = true
				i += 1
			elseif c == "(" then
				if sub(src, i + 1, i + 1) ~= "?" then
					n += 1
				else
					local name = string.match(src, "^%(%?<([%a_$][%w_$]*)>", i)
					if name then
						n += 1
						names[n] = name
					end
				end
				i += 1
			else
				i += 1
			end
		end
		return names
	end

	-- the x flag: drops white space and # comments outside character classes
	local function stripExtended(src: string): string
		local out = {}
		local i, len = 1, #src
		local inClass = false
		while i <= len do
			local c = sub(src, i, i)
			if c == "\\" then
				out[#out + 1] = sub(src, i, i + 1)
				i += 2
			elseif inClass then
				if c == "]" then
					inClass = false
				end
				out[#out + 1] = c
				i += 1
			elseif c == "[" then
				inClass = true
				out[#out + 1] = c
				i += 1
			elseif c == "#" then
				local stop = find(src, "\n", i, true)
				i = if stop then stop + 1 else len + 1
			elseif find(c, "^%s") then
				i += 1
			else
				out[#out + 1] = c
				i += 1
			end
		end
		return concat(out)
	end

	local function regexFailure(err)
		if type(err) == "table" and err.kind == "Budget" then
			raise("Budget", tostring(err.message))
		end
		jqFail(tostring(if type(err) == "table" and err.message then err.message else err))
	end

	-- compiled patterns of the current run, by flags and pattern
	local regexCache = Helpers.cache({ count = 64 })

	-- The compiled pattern for jq flags: g (every match) and n (skip empty matches) are
	-- handled here, i is JavaScript's i, p is JavaScript's s, x drops white space.
	local function regexOf(pattern, flags, fnName: string)
		if not Regex then
			jqFail(fnName .. " needs the regex mod")
		end
		if kind(pattern) ~= "string" then
			typeError(pattern, "cannot be matched, as it is not a string")
		end
		-- making the key copies both
		walk(#pattern + if kind(flags) == "string" then #flags else 0)
		local key = nil
		if flags == null then
			key = "\0" .. pattern
		elseif kind(flags) == "string" and not find(flags, "\0", 1, true) then
			key = flags .. "\0" .. pattern
		end
		local hit = key and regexCache:get(key)
		if hit then
			return hit
		end
		local js = "dgu"
		local global, skipEmpty, extended = false, false, false
		if flags ~= null then
			if kind(flags) ~= "string" then
				typeError(flags, "is not a string")
			end
			spend(#flags)
			local shown = if #flags > 24 then dumpTrunc(flags) else flags
			for c in string.gmatch(flags, ".") do
				if c == "g" then
					global = true
				elseif c == "n" then
					skipEmpty = true
				elseif c == "i" then
					js ..= "i"
				elseif c == "p" then
					js ..= "s"
				elseif c == "x" then
					extended = true
				elseif c == "s" then
					-- JavaScript's $ already matches only at the very end
				elseif c == "l" then
					jqFail(shown .. " is not a valid modifier string: the l flag is not supported")
				else
					jqFail(shown .. " is not a valid modifier string")
				end
			end
		end
		spend(PATTERN_STEPS + PATTERN_BYTE_STEPS * #pattern)
		local src = if extended then stripExtended(pattern) else pattern
		local ok, re = pcall(Regex.new, src, js)
		if not ok then
			jqFail(
				format(
					"%s (at offset 0) is not a valid regex: %s",
					pattern,
					tostring(if type(re) == "table" and re.message then re.message else re)
				)
			)
		end
		local rx = { re = re, names = groupNames(src), global = global, skipEmpty = skipEmpty }
		if key then
			regexCache:set(key, rx, 0)
		end
		return rx
	end

	-- every match of the compiled pattern in s (only the first with onlyFirst), as jq match
	-- objects; lengths come from the d flag's indices
	local function matches(s, rx, onlyFirst: boolean?)
		if kind(s) ~= "string" then
			typeError(s, "cannot be matched, as it is not a string")
		end
		local re, names = rx.re, rx.names
		local global = rx.global and not onlyFirst
		local out = {}
		re.lastIndex = 0
		walk(#s)
		local len = cpLength(s)
		local ok, err = pcall(function()
			while true do
				spend(SEARCH_STEPS)
				local m = re:exec(s)
				if not m then
					break
				end
				spend(m.n)
				local whole = m.indices[0]
				local mlen = whole[2] - whole[1]
				if not (rx.skipEmpty and mlen == 0) then
					local caps = table.create(m.n)
					for k = 1, m.n do
						local text = m[k]
						local name = names[k] or null
						if text == nil then
							caps[k] = objectFrom(
								{ "offset", "string", "length", "name" },
								{ offset = -1, string = null, length = 0, name = name }
							)
						else
							local at = m.indices[k]
							caps[k] = objectFrom({ "offset", "length", "string", "name" }, {
								offset = at[1],
								length = at[2] - at[1],
								string = text,
								name = name,
							})
						end
					end
					out[#out + 1] = objectFrom({ "offset", "length", "string", "captures" }, {
						offset = m.index,
						length = mlen,
						string = m[0],
						captures = newArray(caps),
					})
					if #out > run.results then
						raise(
							"RangeError",
							format("a pattern matched more than %d times", run.results)
						)
					end
				end
				if not global then
					break
				end
				if mlen == 0 then
					if re.lastIndex >= len then
						break
					end
					re.lastIndex += 1
				end
			end
		end)
		if not ok then
			if Json.isError(err) then
				error(err, 0)
			end
			regexFailure(err)
		end
		return out
	end

	local function regexBuiltin(name: string, arity: number, body)
		BUILTINS[name .. "/" .. arity] = function(input, env, emit, args)
			tick()
			local vals = {}
			local function step(i)
				if i > arity then
					return body(input, env, emit, args, vals[1], vals[2])
				end
				return args[i](input, env, function(v)
					vals[i] = v
					return step(i + 1)
				end)
			end
			return step(1)
		end
	end

	-- match($val), test($val), capture($val): a pattern, or [pattern, flags]
	local function patternArg(v)
		local k = kind(v)
		if k == "string" then
			return v, null
		elseif k == "array" and #v > 1 then
			return v[1], v[2]
		elseif k == "array" and #v > 0 then
			return v[1], null
		end
		jqFail(k .. " not a string or array")
		return nil, nil
	end

	local function matchList(input, re, flags, name: string)
		return matches(input, regexOf(re, flags, name))
	end

	local function captureObject(m)
		local keys, map = {}, {}
		for _, cap in m.captures do
			if cap.name ~= null then
				if map[cap.name] == nil then
					keys[#keys + 1] = cap.name
				end
				map[cap.name] = cap.string
			end
		end
		return objectFrom(keys, map)
	end

	local function emitAll(list, emit)
		for _, v in list do
			if emit(v) then
				return true
			end
		end
		return false
	end

	local function testBody(input, re, flags)
		return #matches(input, regexOf(re, flags, "test"), true) > 0
	end
	local function captureList(input, re, flags)
		local out = {}
		for i, m in matchList(input, re, flags, "capture") do
			out[i] = captureObject(m)
		end
		return out
	end

	regexBuiltin("test", 2, function(input, env, emit, args, re, flags)
		return emit(testBody(input, re, flags))
	end)
	regexBuiltin("test", 1, function(input, env, emit, args, val)
		return emit(testBody(input, patternArg(val)))
	end)
	regexBuiltin("match", 2, function(input, env, emit, args, re, flags)
		return emitAll(matchList(input, re, flags, "match"), emit)
	end)
	regexBuiltin("match", 1, function(input, env, emit, args, val)
		local re, flags = patternArg(val)
		return emitAll(matchList(input, re, flags, "match"), emit)
	end)
	regexBuiltin("capture", 2, function(input, env, emit, args, re, flags)
		return emitAll(captureList(input, re, flags), emit)
	end)
	regexBuiltin("capture", 1, function(input, env, emit, args, val)
		return emitAll(captureList(input, patternArg(val)), emit)
	end)

	local function scanList(input, re, flags)
		local out = {}
		for i, m in matchList(input, re, add("g", flags), "scan") do
			if #m.captures > 0 then
				local caps = {}
				for j, cap in m.captures do
					caps[j] = cap.string
				end
				out[i] = newArray(caps)
			else
				out[i] = m.string
			end
		end
		return out
	end
	regexBuiltin("scan", 2, function(input, env, emit, args, re, flags)
		return emitAll(scanList(input, re, flags), emit)
	end)
	regexBuiltin("scan", 1, function(input, env, emit, args, re)
		return emitAll(scanList(input, re, null), emit)
	end)

	-- split($re; flags): the pieces between the matches
	local function splitList(input, re, flags)
		local ms = matchList(input, re, add("g", flags), "split")
		local at = byteCursor(input)
		local out, prev = table.create(#ms + 1), 1
		for _, m in ms do
			out[#out + 1] = sub(input, prev, at(m.offset) - 1)
			prev = at(m.offset + m.length)
		end
		out[#out + 1] = sub(input, prev)
		walk(#input)
		return out
	end
	regexBuiltin("split", 2, function(input, env, emit, args, re, flags)
		return emit(newArray(splitList(input, re, flags)))
	end)
	regexBuiltin("splits", 2, function(input, env, emit, args, re, flags)
		return emitAll(splitList(input, re, flags), emit)
	end)
	regexBuiltin("splits", 1, function(input, env, emit, args, re)
		return emitAll(splitList(input, re, null), emit)
	end)

	-- sub($re; str; $flags) as jq 1.8 defines it: the k-th output of each replacement goes
	-- into the k-th result, and no match gives the input back.
	local function subRun(input, env, emit, str, re, flags)
		-- results[ix]: the pieces of the ix-th result, and sizes[ix] their bytes
		local results, sizes = {}, {}
		local count = 0
		local at = byteCursor(input)
		local previous = 1
		for _, m in matchList(input, re, flags, "sub") do
			local gap = sub(input, previous, at(m.offset) - 1)
			local inserts = collect(str, captureObject(m), env)
			for ix, ins in inserts do
				local piece = add(gap, ins)
				local parts = results[ix]
				if parts == nil then
					parts = {}
					results[ix], sizes[ix] = parts, 0
				end
				parts[#parts + 1] = piece
				sizes[ix] += #piece
				checkBytes(sizes[ix])
				spend(#piece // 64)
			end
			count = math.max(count, #inserts)
			previous = at(m.offset + m.length)
		end
		walk(#input)
		if count == 0 then
			return emit(input)
		end
		local tail = sub(input, previous)
		for ix = 1, count do
			if emit(add(concat(results[ix]), tail)) then
				return true
			end
		end
		return false
	end

	local function subBuiltin(name: string, arity: number, global: boolean)
		BUILTINS[name .. "/" .. arity] = function(input, env, emit, args)
			tick()
			return args[1](input, env, function(re)
				local function withFlags(flags)
					if global then
						flags = add(flags, "g")
					end
					return subRun(input, env, emit, args[2], re, flags)
				end
				if arity == 3 then
					return args[3](input, env, withFlags)
				end
				return withFlags("")
			end)
		end
	end
	subBuiltin("sub", 2, false)
	subBuiltin("sub", 3, false)
	subBuiltin("gsub", 2, true)
	subBuiltin("gsub", 3, true)

	return {
		regexCache = regexCache,
		setRegex = setRegex,
		withRegexBudget = withRegexBudget,
	}
end

return M
