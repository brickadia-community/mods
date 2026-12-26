--!nonstrict
-- The compile cache, RegExp objects, the per-call step budget, match, matchAll, and
-- search, and the output text: replace, split, and escape.

local Helpers = require("@lib_helpers/server/api")

local INF = math.huge
-- steps a replace template is charged per "$", for each match: the slowest
-- expansion ("$99" without that group) takes as long as about 7.5 steps
local DOLLAR_STEPS = 8
-- steps an empty match costs in a global call (Match All, Replace All, Split) on top of the
-- engine's: it moves on without reading a character, but takes as long as one that does
local EMPTY_STEPS = 3

-- tells regex.luau that this part has loaded again
require("./re_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local Regex, Class, RegExp = P.Regex, P.Class, P.RegExp
	local throw, OVER = P.throw, P.OVER
	local BUDGET_MESSAGE, COMPILE_MESSAGE = P.BUDGET_MESSAGE, P.COMPILE_MESSAGE
	local C = P.chars
	local decode, utf8char, input, slice = C.decode, C.utf8char, C.input, C.slice
	local inRanges, SPACE = C.inRanges, C.SPACE
	local Pa = P.parser
	local parse, syntax, SYNTAX_CHARS = Pa.parse, Pa.syntax, Pa.SYNTAX_CHARS
	local B, C_BSL, C_LB, C_RB = Pa.B, Pa.C_BSL, Pa.C_LB, Pa.C_RB
	local compileProgram = P.compiler.compileProgram

	-- the public functions, which regex.luau forwards to
	local R = {}

	------------------------------------------------------------------------------
	-- Compile cache: an LRU of programs keyed by flags and source

	-- at most 256 programs and 65,536 pattern bytes in all, so the cache's memory stays bounded
	local cache = Helpers.cache({ count = 256, bytes = 65536, lru = true })
	local cacheGet = cache.get
	local isStackOverflow = Helpers.isStackOverflow

	local FLAG_ORDER = "dgimsuvy"

	local function parseFlags(flags: string)
		local fl = {}
		for k = 1, #flags do
			local c = string.sub(flags, k, k)
			if not string.find(FLAG_ORDER, c, 1, true) or fl[c] then
				throw(
					"SyntaxError",
					"Invalid flags supplied to RegExp constructor '" .. flags .. "'"
				)
			end
			fl[c] = true
		end
		if fl.u and fl.v then
			throw("SyntaxError", "Invalid flags supplied to RegExp constructor '" .. flags .. "'")
		end
		return fl
	end

	local function canonicalFlags(fl): string
		local out = {}
		for k = 1, #FLAG_ORDER do
			local c = string.sub(FLAG_ORDER, k, k)
			if fl[c] then
				table.insert(out, c)
			end
		end
		return table.concat(out)
	end

	local function compile(source: string, flags: string)
		local key = flags .. "/" .. source
		local hit = cacheGet(cache, key)
		-- flags holding "/" can spell another entry's key, so the hit must have these flags
		if hit and hit.rawFlags == flags then
			return hit
		end
		local fl = parseFlags(flags)
		if fl.v then
			syntax(source, flags, "the v flag is not supported")
		end
		local _, plen = decode(source)
		if plen > Regex.limits.patternLength then
			syntax(
				source,
				flags,
				"Pattern longer than " .. Regex.limits.patternLength .. " characters"
			)
		end
		local ok, tree, ngroups, names, nameOrder = pcall(parse, source, flags, fl)
		local prog
		if ok then
			ok, prog = pcall(compileProgram, tree, ngroups, fl)
			if not ok then
				tree = prog
			end
		end
		if not ok then
			if isStackOverflow(tree) then
				throw("Budget", COMPILE_MESSAGE)
			end
			error(tree, 0)
		end
		local entry = {
			prog = prog,
			ngroups = ngroups,
			names = names,
			nameOrder = nameOrder,
			hasNames = #nameOrder > 0,
			fl = fl,
			flags = canonicalFlags(fl),
			rawFlags = flags,
		}
		cache:set(key, entry, #source)
		return entry
	end

	function R.cacheSize(): number
		return cache:count()
	end
	function R.clearCache()
		cache:clear()
	end

	------------------------------------------------------------------------------
	-- RegExp objects

	-- source as RegExp.prototype.source shows it
	local function escapeSource(source: string): string
		if source == "" then
			return "(?:)"
		end
		local out = {}
		local inClass = false
		local cps, n = decode(source)
		local k = 1
		while k <= n do
			local c = cps[k]
			if c == C_BSL then
				local d = cps[k + 1]
				if d == 10 then
					table.insert(out, "\\n")
				elseif d == 13 then
					table.insert(out, "\\r")
				elseif d == 0x2028 then
					table.insert(out, "\\u2028")
				elseif d == 0x2029 then
					table.insert(out, "\\u2029")
				elseif d then
					table.insert(out, "\\" .. utf8char(d))
				else
					table.insert(out, "\\")
				end
				k += 2
			else
				if c == B("/") and not inClass then
					table.insert(out, "\\/")
				elseif c == C_LB then
					inClass = true
					table.insert(out, "[")
				elseif c == C_RB then
					inClass = false
					table.insert(out, "]")
				elseif c == 10 then
					table.insert(out, "\\n")
				elseif c == 13 then
					table.insert(out, "\\r")
				elseif c == 0x2028 then
					table.insert(out, "\\u2028")
				elseif c == 0x2029 then
					table.insert(out, "\\u2029")
				else
					table.insert(out, utf8char(c))
				end
				k += 1
			end
		end
		return table.concat(out)
	end

	function R.new(source: string, flags: string?)
		if type(source) ~= "string" then
			throw("TypeError", "pattern must be a string")
		end
		flags = flags or ""
		if type(flags) ~= "string" then
			throw("TypeError", "flags must be a string")
		end
		local entry = compile(source, flags :: string)
		local fl = entry.fl
		entry.source = entry.source or escapeSource(source)
		return setmetatable({
			source = entry.source,
			pattern = source,
			flags = entry.flags,
			global = fl.g == true,
			ignoreCase = fl.i == true,
			multiline = fl.m == true,
			dotAll = fl.s == true,
			unicode = fl.u == true,
			unicodeSets = false,
			sticky = fl.y == true,
			hasIndices = fl.d == true,
			lastIndex = 0,
			groupCount = entry.ngroups,
			_entry = entry,
		}, Class)
	end

	function R.isRegExp(v): boolean
		return type(v) == "table" and getmetatable(v) == Class
	end

	local function toLength(v): number
		v = tonumber(v) or 0
		if v ~= v or v <= 0 then
			return 0
		end
		return math.floor(v)
	end

	-- A call with a budget: its thread, whether it still runs, the steps it has left, and the
	-- most bytes its replace output may hold.
	type Call = { thread: thread, open: boolean, steps: number, output: number }
	-- The current call; nil outside one. A function given to Regex.budget or Regex.replace may
	-- wait, and other threads' calls get their own budget then.
	local call: Call? = nil
	-- programs run in the current call, which drop their input when it ends
	local touched = {}

	local function charge(k: number)
		local mine = call :: Call
		mine.steps -= k
		if mine.steps < 0 then
			error(OVER, 0)
		end
	end

	-- Runs a compiled program on the current call's steps. A search that fails has none left.
	local function runProgram(prog, s: string, cp, n: number, ascii: boolean, at, sticky: boolean)
		touched[prog] = true
		local mine = call :: Call
		local steps = mine.steps
		mine.steps = 0
		local st, en, left = prog.run(s, cp, n, ascii, at, sticky, steps)
		mine.steps = left
		return st, en
	end

	local function run(steps: number, outputBytes: number, fn, ...)
		local outer = call
		local mine =
			{ thread = coroutine.running(), open = true, steps = steps, output = outputBytes }
		call = mine
		local ok, a, b = pcall(fn, ...)
		mine.open = false
		if call == mine then
			call = if outer and outer.open then outer else nil
		end
		for prog in touched do
			prog.release()
		end
		table.clear(touched)
		if not ok then
			if isStackOverflow(a) then
				throw("Budget", BUDGET_MESSAGE)
			end
			error(a, 0)
		end
		if b == nil then
			return a
		end
		return a, b
	end

	-- Whether this thread is inside a call that has a budget.
	local function inCall(): boolean
		return call ~= nil and call.thread == coroutine.running()
	end

	local function protect(fn, ...)
		if inCall() then
			return fn(...)
		end
		return run(Regex.limits.steps, Regex.limits.outputBytes, fn, ...)
	end

	local function readLimit(options, name: string): number?
		local v = options[name]
		if v ~= nil and (type(v) ~= "number" or v ~= v or v < 0) then
			throw("TypeError", "options." .. name .. " must be a number from 0")
		end
		return v
	end

	-- protect, with options { steps, outputBytes } in place of Regex.limits for this call.
	-- Inside another call's budget only outputBytes applies: the steps are that budget's.
	local function protectWith(options, fn, ...)
		if options == nil then
			return protect(fn, ...)
		end
		if type(options) ~= "table" then
			throw("TypeError", "options must be a table")
		end
		local steps, outputBytes = readLimit(options, "steps"), readLimit(options, "outputBytes")
		if not inCall() then
			return run(
				steps or Regex.limits.steps,
				outputBytes or Regex.limits.outputBytes,
				fn,
				...
			)
		end
		if outputBytes == nil then
			return fn(...)
		end
		local mine = call :: Call
		local saved = mine.output
		mine.output = outputBytes
		local ok, a, b = pcall(fn, ...)
		mine.output = saved
		if not ok then
			error(a, 0)
		end
		if b == nil then
			return a
		end
		return a, b
	end

	function R.budget(options, ...)
		if type(options) == "function" then
			return protect(options, ...)
		end
		if type(options) ~= "table" then
			throw("TypeError", "expected options or a function")
		end
		return protectWith(options, ...)
	end

	local function checkInput(s)
		if type(s) ~= "string" then
			s = tostring(s)
		end
		if #s > Regex.limits.inputBytes then
			throw("RangeError", "Input longer than " .. Regex.limits.inputBytes .. " bytes")
		end
		return s
	end

	-- RegExpBuiltinExec: returns start, end (1-based code point positions) or nil.
	local function rawExec(re, s: string)
		local entry = re._entry
		local fl = entry.fl
		local cp, n, offs = input(s)
		local lastIndex = toLength(re.lastIndex)
		local gy = fl.g or fl.y
		if not gy then
			lastIndex = 0
		end
		if lastIndex > n then
			if gy then
				re.lastIndex = 0
			end
			return nil
		end
		local st, en = runProgram(entry.prog, s, cp, n, offs == nil, lastIndex + 1, fl.y == true)
		if not st then
			if gy then
				re.lastIndex = 0
			end
			return nil
		end
		if gy then
			re.lastIndex = en - 1
		end
		return st, en
	end

	local function buildMatch(re, s: string, st: number, en: number)
		local entry = re._entry
		local _, _, offs = input(s)
		local caps = entry.prog.caps
		local ng = entry.ngroups
		-- a step per group, and one per 64 characters copied out
		local cost = 1 + ng + #entry.nameOrder + (en - st) // 64
		for g = 1, ng do
			local b = caps[2 * g]
			if b ~= 0 then
				cost += (b - caps[2 * g - 1]) // 64
			end
		end
		charge(cost)
		local m = { [0] = slice(s, offs, st, en), n = ng, index = st - 1, input = s }
		local indices = re.hasIndices and { [0] = { st - 1, en - 1 }, n = ng } or nil
		for g = 1, ng do
			local a, b = caps[2 * g - 1], caps[2 * g]
			if b ~= 0 then
				m[g] = slice(s, offs, a, b)
				if indices then
					indices[g] = { a - 1, b - 1 }
				end
			end
		end
		if entry.hasNames then
			local groups, igroups = {}, indices and {}
			for _, name in entry.nameOrder do
				for _, g in entry.names[name] do
					if m[g] ~= nil then
						groups[name] = m[g]
						if igroups then
							igroups[name] = indices[g]
						end
						break
					end
				end
			end
			m.groups = groups
			if indices then
				indices.groups = igroups
			end
		end
		m.indices = indices
		return m
	end

	local function execInner(re, s)
		local st, en = rawExec(re, s)
		if not st then
			return nil
		end
		return buildMatch(re, s, st, en)
	end

	-- execInner for a step of a global call, which pays for an empty match
	local function execGlobal(re, s)
		local m = execInner(re, s)
		if m and m[0] == "" then
			charge(EMPTY_STEPS)
		end
		return m
	end

	function RegExp.exec(re, s: string)
		s = checkInput(s)
		return protect(execInner, re, s)
	end

	function RegExp.test(re, s: string): boolean
		s = checkInput(s)
		return protect(function()
			return rawExec(re, s) ~= nil
		end)
	end

	function RegExp.__tostring(re)
		return "/" .. re.source .. "/" .. re.flags
	end

	local function toRegExp(re, global: boolean?)
		if R.isRegExp(re) then
			return re
		end
		if type(re) == "string" then
			return R.new(re, if global then "g" else "")
		end
		throw("TypeError", "expected a RegExp or a pattern string")
		return nil
	end

	-- RegExp objects for string arguments of replace and split match the text itself
	local function literalRegExp(re, global: boolean)
		if R.isRegExp(re) then
			return re
		end
		if type(re) == "string" then
			return R.new(R.escape(re), if global then "g" else "")
		end
		throw("TypeError", "expected a RegExp or a string")
		return nil
	end

	-- advance after an empty match
	local function advance(re)
		re.lastIndex = toLength(re.lastIndex) + 1
	end

	-- every match of a global RegExp from lastIndex 0, as @@match / @@replace collect them
	local function collectGlobal(re, s: string, keepMatches: boolean)
		re.lastIndex = 0
		local list = {}
		while true do
			local st, en = rawExec(re, s)
			if not st then
				return list
			end
			if #list >= Regex.limits.results then
				throw("RangeError", "More than " .. Regex.limits.results .. " matches")
			end
			if keepMatches then
				table.insert(list, { st, en, buildMatch(re, s, st, en) })
			else
				table.insert(list, { st, en })
			end
			if st == en then
				charge(EMPTY_STEPS)
				advance(re)
			end
		end
	end

	function R.match(s: string, re)
		s = checkInput(s)
		re = toRegExp(re)
		return protect(function()
			if not re.global then
				return execInner(re, s)
			end
			local list = collectGlobal(re, s, false)
			if #list == 0 then
				return nil
			end
			local _, _, offs = input(s)
			local out = table.create(#list)
			for k, p in list do
				out[k] = slice(s, offs, p[1], p[2])
			end
			return out
		end)
	end

	function R.matchAll(s: string, re)
		s = checkInput(s)
		re = toRegExp(re, true)
		if not re.global then
			throw("TypeError", "String.prototype.matchAll called with a non-global RegExp argument")
		end
		local clone = R.new(re.pattern, re.flags)
		clone.lastIndex = toLength(re.lastIndex)
		local done = false
		local count = 0
		return function()
			if done then
				return nil
			end
			local m = protect(execGlobal, clone, s)
			if not m then
				done = true
				return nil
			end
			count += 1
			if count > Regex.limits.results then
				throw("RangeError", "More than " .. Regex.limits.results .. " matches")
			end
			if m[0] == "" then
				advance(clone)
			end
			return m
		end
	end

	function R.search(s: string, re): number
		s = checkInput(s)
		re = toRegExp(re)
		return protect(function()
			local previous = re.lastIndex
			re.lastIndex = 0
			local st = rawExec(re, s)
			re.lastIndex = previous
			return if st then st - 1 else -1
		end)
	end

	-- Output text, kept under the call's output limit
	local function outputError()
		throw("RangeError", "Output longer than " .. (call :: Call).output .. " bytes")
	end
	local function emit(out, total: number, piece: string): number
		if piece == "" then
			return total
		end
		total += #piece
		if total > (call :: Call).output then
			outputError()
		end
		table.insert(out, piece)
		return total
	end
	-- s from byte a to b, appended once its length is known to fit
	local function emitSub(out, total: number, s: string, a: number, b: number): number
		if b >= a then
			total += b - a + 1
			if total > (call :: Call).output then
				outputError()
			end
			table.insert(out, string.sub(s, a, b))
		end
		return total
	end

	-- GetSubstitution: $$ $& $` $' $n $nn $<name>. Appends to out; position and
	-- tail are the byte positions of the match's start and end. lastGt is the
	-- position of the template's last ">" (0 if none): a "$<" after it has no name.
	local function substitute(
		template: string,
		m,
		s: string,
		position: number,
		tail: number,
		out,
		total: number,
		lastGt: number
	): number
		local i, len = 1, #template
		local ng = m.n
		while i <= len do
			local d = string.find(template, "$", i, true)
			if not d then
				total = emitSub(out, total, template, i, len)
				break
			end
			total = emitSub(out, total, template, i, d - 1)
			local c = string.sub(template, d + 1, d + 1)
			if c == "$" then
				total = emit(out, total, "$")
				i = d + 2
			elseif c == "&" then
				total = emit(out, total, m[0])
				i = d + 2
			elseif c == "`" then
				total = emitSub(out, total, s, 1, position - 1)
				i = d + 2
			elseif c == "'" then
				total = emitSub(out, total, s, tail, #s)
				i = d + 2
			elseif string.find(c, "^%d") then
				local two = string.match(template, "^%d%d", d + 1)
				local digits = two or c
				local index = tonumber(digits) :: number
				if index > ng and two then
					digits = c
					index = tonumber(c) :: number
				end
				if index >= 1 and index <= ng then
					total = emit(out, total, m[index] or "")
				else
					total = emit(out, total, "$" .. digits)
				end
				i = d + 1 + #digits
			elseif c == "<" then
				if m.groups == nil or d + 2 > lastGt then
					total = emit(out, total, "$<")
					i = d + 2
				else
					local gt = string.find(template, ">", d + 2, true)
					if not gt then
						total = emit(out, total, "$<")
						i = d + 2
					else
						local name = string.sub(template, d + 2, gt - 1)
						total = emit(out, total, m.groups[name] or "")
						i = gt + 1
					end
				end
			else
				total = emit(out, total, "$")
				i = d + 1
			end
		end
		return total
	end

	local function replaceWith(s: string, re, replacement, all: boolean)
		local _, n, offs = input(s)
		local results
		if re.global then
			results = collectGlobal(re, s, true)
		else
			local st, en = rawExec(re, s)
			results = if st then { { st, en, buildMatch(re, s, st, en) } } else {}
		end
		local out = {}
		local total = 0
		local nextPos = 1 -- code point position
		local isFn = type(replacement) == "function"
		-- each template substitution costs a step, plus DOLLAR_STEPS per "$" in the
		-- template and one per 64 bytes of it
		local cost, dollars, lastGt = 1, 0, 0
		if not isFn then
			replacement = tostring(replacement)
			dollars = select(2, string.gsub(replacement, "%$", ""))
			cost += dollars * DOLLAR_STEPS + #replacement // 64
			lastGt = string.find(replacement, ">[^>]*$") or 0
		end
		local function byte(p: number): number
			return if offs then offs[p] else p
		end
		for _, r in results do
			local st, en, m = r[1], r[2], r[3]
			if st >= nextPos then
				total = emitSub(out, total, s, byte(nextPos), byte(st) - 1)
				if isFn then
					local args = { m[0] }
					for g = 1, m.n do
						args[g + 1] = m[g]
					end
					args[m.n + 2] = m.index
					args[m.n + 3] = s
					local count = m.n + 3
					if m.groups then
						count += 1
						args[count] = m.groups
					end
					local mine = call
					local text = tostring(replacement(table.unpack(args, 1, count)))
					-- if it waited, another thread's call may have begun
					call = mine
					total = emit(out, total, text)
				else
					charge(cost)
					if dollars == 0 then
						total = emit(out, total, replacement)
					else
						total =
							substitute(replacement, m, s, byte(st), byte(en), out, total, lastGt)
					end
				end
				nextPos = en
			end
		end
		if nextPos <= n then
			total = emitSub(out, total, s, byte(nextPos), #s)
		end
		return table.concat(out), #results
	end

	function R.replace(s: string, re, replacement, options)
		s = checkInput(s)
		re = literalRegExp(re, false)
		return protectWith(options, replaceWith, s, re, replacement, false)
	end

	function R.replaceAll(s: string, re, replacement, options)
		s = checkInput(s)
		if R.isRegExp(re) and not re.global then
			throw(
				"TypeError",
				"String.prototype.replaceAll called with a non-global RegExp argument"
			)
		end
		re = literalRegExp(re, true)
		return protectWith(options, replaceWith, s, re, replacement, true)
	end

	-- ToUint32, as split reads its limit: -1 means all parts; NaN and infinities give 0
	local function toUint32(v): number
		v = tonumber(v) or 0
		if v ~= v or v == INF or v == -INF then
			return 0
		end
		v = if v < 0 then -math.floor(-v) else math.floor(v)
		return v % 4294967296
	end

	function R.split(s: string, re, limit: number?)
		s = checkInput(s)
		re = literalRegExp(re, false)
		return protect(function()
			local lim = if limit == nil then 4294967295 else toUint32(limit)
			local out = { n = 0 }
			if lim == 0 then
				return out
			end
			local entry = re._entry
			local cp, n, offs = input(s)
			local bytes = 0
			-- appends the text from code point a to b (exclusive), or a nil hole. A step
			-- per 64 characters copied, as buildMatch charges, and the parts' bytes in
			-- all count against the call's output limit.
			local function push(a: number?, b: number?)
				out.n += 1
				if out.n > Regex.limits.results then
					throw("RangeError", "More than " .. Regex.limits.results .. " parts")
				end
				if a and b then
					bytes += if offs then offs[b] - offs[a] else b - a
					if bytes > (call :: Call).output then
						outputError()
					end
					charge((b - a) // 64)
					out[out.n] = slice(s, offs, a, b)
				end
			end
			local prog = entry.prog
			local ng = entry.ngroups
			-- The spec tries a sticky match at each position from q; the first one that
			-- matches is the first match a search from q finds.
			local function search(q: number, sticky: boolean)
				return runProgram(prog, s, cp, n, offs == nil, q, sticky)
			end
			if n == 0 then
				if search(1, true) then
					return out
				end
				push(1, 1)
				return out
			end
			local p, q = 1, 1
			while q <= n do
				local st, en = search(q, false)
				if not st or st > n then
					break
				end
				local e = math.min(en, n + 1)
				if e == p then
					-- an empty match where the last part ended: no part, try the next position
					charge(EMPTY_STEPS)
					q = st + 1
				else
					charge(1 + ng)
					push(p, st)
					if out.n == lim then
						return out
					end
					p = e
					local caps = prog.caps
					for g = 1, ng do
						local a, b = caps[2 * g - 1], caps[2 * g]
						if b ~= 0 then
							push(a, b)
						else
							push(nil, nil)
						end
						if out.n == lim then
							return out
						end
					end
					q = p
				end
			end
			push(p, n + 1)
			return out
		end)
	end

	-- Regex.escape's replacement for each ASCII character it escapes, and a Lua pattern class
	-- that matches them
	local ESCAPE_ASCII = {}
	do
		local named = { [9] = "\\t", [10] = "\\n", [11] = "\\v", [12] = "\\f", [13] = "\\r" }
		for c = 0, 127 do
			local r
			if SYNTAX_CHARS[c] then
				r = "\\" .. string.char(c)
			elseif named[c] then
				r = named[c]
			elseif
				string.find(",-=<>#&!%:;@~'`\"", string.char(c), 1, true) or inRanges(SPACE, c)
			then
				r = string.format("\\x%02x", c)
			end
			if r then
				ESCAPE_ASCII[string.char(c)] = r
			end
		end
		-- as ranges, which gsub tests much faster than a long list
		local class = {}
		local c = 0
		while c <= 127 do
			if ESCAPE_ASCII[string.char(c)] then
				local e = c
				while e < 127 and ESCAPE_ASCII[string.char(e + 1)] do
					e += 1
				end
				table.insert(
					class,
					if e == c
						then "%" .. string.char(c)
						else string.char(c) .. "-" .. string.char(e)
				)
				c = e + 1
			else
				c += 1
			end
		end
		ESCAPE_ASCII.class = "[" .. table.concat(class) .. "]"
		for b = 0, 127 do
			assert(
				(string.find(string.char(b), ESCAPE_ASCII.class) ~= nil)
					== (ESCAPE_ASCII[string.char(b)] ~= nil)
			)
		end
	end
	-- the white space past ASCII, as UTF-8, and its escape; SPACE_LEADS matches a character
	-- that starts with one of their first bytes
	local ESCAPE_SPACE = {}
	for i = 1, #SPACE, 2 do
		for c = math.max(SPACE[i], 0x80), SPACE[i + 1] do
			ESCAPE_SPACE[utf8char(c)] = if c <= 0xFF
				then string.format("\\x%02x", c)
				else string.format("\\u%04x", c)
		end
	end
	local SPACE_LEADS = "[\194\225\226\227\239][\128-\191]+"

	-- steps Regex.escape is charged: per 2 bytes of UTF-8 and per character it escapes there,
	-- and per byte of other input, which it reads one code point at a time. They match the
	-- time the engine takes per step.
	local ESCAPE_SLOW_STEPS = 2

	-- Regex.escape for input that isn't UTF-8, or holds WTF-8 surrogates: one code point at a
	-- time, bytes that aren't UTF-8 as U+FFFD
	local function escapeSlow(s: string): string
		local cps, n = decode(s)
		local out = table.create(n)
		for k = 1, n do
			local c = cps[k]
			local r
			if c < 128 then
				local ch = string.char(c)
				r = if k == 1 and string.find(ch, "^%w")
					then string.format("\\x%02x", c)
					else ESCAPE_ASCII[ch] or ch
			elseif c >= 0xD800 and c <= 0xDFFF then
				r = string.format("\\u%04x", c)
			else
				r = utf8char(c)
				r = ESCAPE_SPACE[r] or r
			end
			out[k] = r
		end
		return table.concat(out)
	end

	function R.escape(s: string): string
		s = checkInput(s)
		return protect(function()
			local n = #s
			if not utf8.len(s) or string.find(s, "\237[\160-\191]") then
				charge(1 + n * ESCAPE_SLOW_STEPS)
				return escapeSlow(s)
			end
			charge(1 + n // 2)
			local head, rest = "", s
			if string.find(s, "^%w") then
				head, rest = string.format("\\x%02x", string.byte(s)), string.sub(s, 2)
			end
			local count
			rest, count = string.gsub(rest, ESCAPE_ASCII.class, ESCAPE_ASCII)
			charge(count)
			if string.find(rest, "[\194\225\226\227\239]") then
				rest, count = string.gsub(rest, SPACE_LEADS, ESCAPE_SPACE)
				charge(count)
			end
			return head .. rest
		end)
	end

	function R.check(source: string, flags: string?): number
		return R.new(source, flags).groupCount
	end

	return R
end

return M
