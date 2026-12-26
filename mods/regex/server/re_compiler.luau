--!nonstrict
-- The compiler: analysis helpers, then compileProgram, which turns a parsed tree into the
-- matcher (closures over its locals) and the program that runs it.

local INF = math.huge

-- tells regex.luau that this part has loaded again
require("./re_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local Regex, throw, OVER, COMPILE_MESSAGE = P.Regex, P.throw, P.OVER, P.COMPILE_MESSAGE
	local C = P.chars
	local caseTable, inRanges, utf8char = C.caseTable, C.inRanges, C.utf8char
	local LINE_TERMINATORS, WORD_ASCII = C.LINE_TERMINATORS, C.WORD_ASCII

	------------------------------------------------------------------------------
	-- Analysis helpers

	-- capture range inside a node: first and last index, or nil. memo keeps each
	-- node's range, so nested loops cost linear time to compile.
	local function captureRange(node, memo): (number?, number?)
		local m = memo[node]
		if m then
			return m[1], m[2]
		end
		local lo, hi = nil, nil
		local function merge(a: number?, b: number?)
			if a then
				lo = if lo then math.min(lo, a) else a
				hi = if hi then math.max(hi, b :: number) else b
			end
		end
		local t = node.t
		if t == "cap" then
			merge(node.g, node.g)
			merge(captureRange(node.body, memo))
		elseif t == "seq" then
			for _, it in node.items do
				merge(captureRange(it, memo))
			end
		elseif t == "alt" then
			for _, it in node.alts do
				merge(captureRange(it, memo))
			end
		elseif t == "quant" or t == "look" then
			merge(captureRange(node.body, memo))
		end
		memo[node] = { lo, hi }
		return lo, hi
	end

	------------------------------------------------------------------------------
	-- Compiler: the tree becomes Luau closures, one per node, each called with
	-- a position (1-based code point index) and calling the next node's closure.
	-- They return true when the whole match succeeded. Captures live in one
	-- shared array; every node undoes its changes when it fails.

	local function compileProgram(tree, ngroups: number, fl)
		local cp: { number } = {}
		local curS = ""
		local n = 0
		local caps = table.create(2 * ngroups + 2, 0)
		local budget = 0
		local matchEnd = 0
		local unicode = fl.u

		local function over()
			error(OVER, 0)
		end

		local folds = nil
		local function foldTable()
			folds = folds or caseTable(unicode)
			return folds
		end

		-- Compile work is counted, so a pattern that is slow to compile fails like one
		-- that is slow to match.
		local work = Regex.limits.compileSteps
		local rangeMemo = {}

		-- epoch changes with the input; per-input lookups compare it
		local epoch = 0
		local textEpoch, textFound = -1, {}
		-- whether the input holds lit, looked up once per input and charged for the scan
		local function hasText(lit: string): boolean
			if textEpoch ~= epoch then
				textEpoch = epoch
				table.clear(textFound)
			end
			local v = textFound[lit]
			if v == nil then
				local p = string.find(curS, lit, 1, true)
				budget -= 1 + (p or #curS) // 256
				if budget < 0 then
					over()
				end
				v = p ~= nil
				textFound[lit] = v
			end
			return v
		end
		local function spend(k: number)
			work -= k
			if work < 0 then
				throw("Budget", COMPILE_MESSAGE)
			end
		end

		-- ASCII membership of a class, shared by classes with the same ranges
		local asciiTables = {}
		local function asciiTable(r: { number }, neg: boolean, members): { boolean }
			local key = nil
			if #r <= 16 then
				key = table.concat(r, ",")
					.. (if neg then "n" else "")
					.. (if members then "i" else "")
				local hit = asciiTables[key]
				if hit then
					return hit
				end
			end
			spend(16)
			local asc = table.create(128, false)
			asc[0] = false
			for k = 1, #r, 2 do
				local a = r[k]
				if a > 127 then
					break
				end
				for x = a, math.min(r[k + 1], 127) do
					asc[x] = true
				end
			end
			if members then
				for x = 0, 127 do
					local others = members[x]
					if others and not asc[x] then
						for _, m in others do
							if m ~= x and inRanges(r, m) then
								asc[x] = true
								break
							end
						end
					end
				end
			end
			if neg then
				for x = 0, 127 do
					asc[x] = not asc[x]
				end
			end
			if key then
				asciiTables[key] = asc
			end
			return asc
		end

		-- Single-character predicates: (x: number?) -> boolean
		local function charPred(node): (any) -> boolean
			local t = node.t
			if t == "dot" then
				if node.s then
					return function(x)
						return x ~= nil
					end
				end
				return function(x)
					return x ~= nil and x ~= 10 and x ~= 13 and x ~= 0x2028 and x ~= 0x2029
				end
			elseif t == "char" then
				local c = node.c
				local others = node.i and foldTable().members[c]
				if not others then
					return function(x)
						return x == c
					end
				end
				if #others == 2 then
					local a, b = others[1], others[2]
					return function(x)
						return x == a or x == b
					end
				end
				local set = {}
				for _, m in others do
					set[m] = true
				end
				return function(x)
					return x ~= nil and set[x] == true
				end
			elseif t == "class" then
				local r, neg = node.r, node.neg
				local members = node.i and foldTable().members
				local function has(x: number): boolean
					if inRanges(r, x) then
						return true
					end
					local others = members and members[x]
					if others then
						for _, m in others do
							if m ~= x and inRanges(r, m) then
								return true
							end
						end
					end
					return false
				end
				local asc = asciiTable(r, neg, members)
				-- no members past ASCII and no folding into ASCII: a constant
				local highConst: boolean? = nil
				if (#r == 0 or r[#r] < 128) and not (members and unicode) then
					highConst = neg
				end
				if highConst ~= nil then
					local hc = highConst
					return function(x)
						if x == nil then
							return false
						end
						if x < 128 then
							return asc[x]
						end
						return hc
					end
				end
				return function(x)
					if x == nil then
						return false
					end
					if x < 128 then
						return asc[x]
					end
					return has(x) ~= neg
				end
			end
			error("not a single character node: " .. tostring(t))
		end

		local function isSingle(node): boolean
			local t = node.t
			return t == "dot" or t == "char" or t == "class"
		end

		-- whether a node can only match the empty string, kept on the node so nested
		-- loops cost linear time to compile
		local function zeroWidth(node): boolean
			local z = node.zeroWidth
			if z ~= nil then
				return z
			end
			local t = node.t
			z = false
			if t == "empty" or t == "bol" or t == "eol" or t == "wordb" or t == "look" then
				z = true
			elseif t == "cap" then
				z = zeroWidth(node.body)
			elseif t == "quant" then
				z = node.max == 0 or zeroWidth(node.body)
			elseif t == "seq" or t == "alt" then
				z = true
				for _, it in (if t == "seq" then node.items else node.alts) do
					if not zeroWidth(it) then
						z = false
						break
					end
				end
			end
			node.zeroWidth = z
			return z
		end

		-- the code point a node must start with (no folding), for skipping
		local function literalHead(node): number?
			if node.t == "char" and not node.i then
				return node.c
			elseif node.t == "seq" then
				return literalHead(node.items[1])
			elseif node.t == "cap" then
				return literalHead(node.body)
			elseif node.t == "quant" and node.min > 0 then
				return literalHead(node.body)
			end
			return nil
		end

		local comp

		local function compLiteral(chars: { number }, fold: boolean, nxt, dir: number)
			local len = #chars
			if fold then
				local rep = foldTable().rep
				local want = table.create(len)
				for k, c in chars do
					want[k] = rep[c] or c
				end
				if dir == 1 then
					return function(i)
						budget -= len
						if budget < 0 then
							over()
						end
						for k = 1, len do
							local x = cp[i + k - 1]
							if x == nil or (rep[x] or x) ~= want[k] then
								return false
							end
						end
						return nxt(i + len)
					end
				end
				return function(i)
					budget -= len
					if budget < 0 then
						over()
					end
					local base = i - len - 1
					if base < 0 then
						return false
					end
					for k = 1, len do
						local x = cp[base + k]
						if (rep[x] or x) ~= want[k] then
							return false
						end
					end
					return nxt(i - len)
				end
			end
			if len == 1 then
				local c = chars[1]
				if dir == 1 then
					return function(i)
						budget -= 1
						if budget < 0 then
							over()
						end
						if cp[i] == c then
							return nxt(i + 1)
						end
						return false
					end
				end
				return function(i)
					budget -= 1
					if budget < 0 then
						over()
					end
					if cp[i - 1] == c then
						return nxt(i - 1)
					end
					return false
				end
			end
			if dir == 1 then
				return function(i)
					budget -= len
					if budget < 0 then
						over()
					end
					for k = 1, len do
						if cp[i + k - 1] ~= chars[k] then
							return false
						end
					end
					return nxt(i + len)
				end
			end
			return function(i)
				budget -= len
				if budget < 0 then
					over()
				end
				local base = i - len - 1
				if base < 0 then
					return false
				end
				for k = 1, len do
					if cp[base + k] ~= chars[k] then
						return false
					end
				end
				return nxt(i - len)
			end
		end

		local function compSingle(node, nxt, dir: number)
			local pred = charPred(node)
			if dir == 1 then
				return function(i)
					budget -= 1
					if budget < 0 then
						over()
					end
					if pred(cp[i]) then
						return nxt(i + 1)
					end
					return false
				end
			end
			return function(i)
				budget -= 1
				if budget < 0 then
					over()
				end
				if pred(cp[i - 1]) then
					return nxt(i - 1)
				end
				return false
			end
		end

		-- a quantified single character: a loop instead of recursion. The scan is
		-- charged before the minimum is checked, and a loop that cannot reach its
		-- minimum in what is left of the input fails at once.
		local function compCharLoop(node, nxt, dir: number, hint: number?)
			local pred = charPred(node.body)
			local min, max, greedy = node.min, node.max, node.greedy
			if dir == 1 then
				if greedy then
					return function(i)
						if i + min > n + 1 then
							budget -= 1
							if budget < 0 then
								over()
							end
							return false
						end
						local lim = n + 1
						if max ~= INF and i + max < lim then
							lim = i + max
						end
						local j = i
						while j < lim and pred(cp[j]) do
							j += 1
						end
						budget -= j - i + 1
						if budget < 0 then
							over()
						end
						local stop = i + min
						if j < stop then
							return false
						end
						if hint then
							while true do
								if cp[j] == hint and nxt(j) then
									return true
								end
								if j <= stop then
									return false
								end
								j -= 1
							end
						end
						while true do
							if nxt(j) then
								return true
							end
							if j <= stop then
								return false
							end
							j -= 1
							budget -= 1
							if budget < 0 then
								over()
							end
						end
					end
				end
				return function(i)
					if i + min > n + 1 then
						budget -= 1
						if budget < 0 then
							over()
						end
						return false
					end
					local j = i
					local stop = i + min
					while j < stop and pred(cp[j]) do
						j += 1
					end
					budget -= j - i + 1
					if budget < 0 then
						over()
					end
					if j < stop then
						return false
					end
					local count = min
					while true do
						budget -= 1
						if budget < 0 then
							over()
						end
						if (not hint or cp[j] == hint) and nxt(j) then
							return true
						end
						if count >= max or not pred(cp[j]) then
							return false
						end
						j += 1
						count += 1
					end
				end
			end
			if greedy then
				return function(i)
					if i - min < 1 then
						budget -= 1
						if budget < 0 then
							over()
						end
						return false
					end
					local lim = 1
					if max ~= INF and i - max > lim then
						lim = i - max
					end
					local j = i
					while j > lim and pred(cp[j - 1]) do
						j -= 1
					end
					budget -= i - j + 1
					if budget < 0 then
						over()
					end
					local stop = i - min
					if j > stop then
						return false
					end
					while true do
						if nxt(j) then
							return true
						end
						if j >= stop then
							return false
						end
						j += 1
						budget -= 1
						if budget < 0 then
							over()
						end
					end
				end
			end
			return function(i)
				if i - min < 1 then
					budget -= 1
					if budget < 0 then
						over()
					end
					return false
				end
				local j = i
				local stop = i - min
				while j > stop and pred(cp[j - 1]) do
					j -= 1
				end
				budget -= i - j + 1
				if budget < 0 then
					over()
				end
				if j > stop then
					return false
				end
				local count = min
				while true do
					budget -= 1
					if budget < 0 then
						over()
					end
					if nxt(j) then
						return true
					end
					if count >= max or not pred(cp[j - 1]) then
						return false
					end
					j -= 1
					count += 1
				end
			end
		end
		-- A loop body that is one or more alternatives of fixed runs of single
		-- characters, optionally inside one capture group: the alternatives as
		-- predicate lists, and the group. nil for any other body.
		local function simpleBody(body)
			local g = nil
			if body.t == "cap" then
				g = body.g
				body = body.body
			end
			local alts = if body.t == "alt" then body.alts else { body }
			local list = {}
			for k, a in alts do
				local items = if a.t == "seq" then a.items else { a }
				if #items == 0 then
					return nil, nil
				end
				for _, it in items do
					if not isSingle(it) then
						return nil, nil
					end
				end
				local preds = {}
				for j, it in items do
					preds[j] = charPred(it)
				end
				list[k] = preds
			end
			return list, g
		end

		-- A quantified simple body, run with an explicit stack instead of one call
		-- per iteration, so long runs don't hit the call depth limit. It tries the
		-- same paths in the same order as compQuant's recursion.
		local function compSimpleLoop(node, alts, g, nxt, dir: number)
			local min, max, greedy = node.min, node.max, node.greedy
			local nalts = #alts
			local cs, ce = 0, 0
			if g then
				cs, ce = 2 * g - 1, 2 * g
			end
			local cost = if g then 3 else 1
			-- the group as the loop leaves it after d iterations
			local function setCaps(d: number, ps, os: number, oe: number)
				if d == 0 then
					caps[cs], caps[ce] = os, oe
				elseif dir == 1 then
					caps[cs], caps[ce] = ps[d], ps[d + 1]
				else
					caps[cs], caps[ce] = ps[d + 1], ps[d]
				end
			end
			local function step(k: number, i: number): number?
				local preds = alts[k]
				local w = #preds
				budget -= w
				if budget < 0 then
					over()
				end
				local base = if dir == 1 then i - 1 else i - w - 1
				for j = 1, w do
					if not preds[j](cp[base + j]) then
						return nil
					end
				end
				return if dir == 1 then i + w else i - w
			end
			return function(i)
				local os, oe = 0, 0
				if g then
					os, oe = caps[cs], caps[ce]
				end
				local ps, ks = { i }, { 0 }
				local d = 0
				while true do
					local pos = ps[d + 1]
					local k = ks[d + 1]
					if k == 0 then
						budget -= cost
						if budget < 0 then
							over()
						end
						if not greedy and d >= min then
							if g then
								setCaps(d, ps, os, oe)
							end
							if nxt(pos) then
								return true
							end
						end
					end
					local deeper = false
					if d < max then
						while k < nalts do
							k += 1
							local np = step(k, pos)
							if np then
								ks[d + 1] = k
								d += 1
								ps[d + 1] = np
								ks[d + 1] = 0
								deeper = true
								break
							end
						end
					end
					if not deeper then
						if greedy and d >= min then
							if g then
								setCaps(d, ps, os, oe)
							end
							if nxt(pos) then
								return true
							end
						end
						if d == 0 then
							if g then
								caps[cs], caps[ce] = os, oe
							end
							return false
						end
						d -= 1
					end
				end
			end
		end

		local function compQuant(node, nxt, dir: number, hint: number?)
			local min, max, greedy = node.min, node.max, node.greedy
			if max == 0 then
				return nxt
			end
			-- A body that only matches empty does the same at each repeat, and a repeat
			-- past the minimum that matches empty fails, so once stands for the minimum
			-- of them, as in JavaScript (where (?:\b){4294967295} matches).
			if min > 0 and zeroWidth(node.body) then
				return comp(node.body, nxt, dir, hint)
			end
			if isSingle(node.body) then
				return compCharLoop(node, nxt, dir, hint)
			end
			local alts, g = simpleBody(node.body)
			if alts then
				return compSimpleLoop(node, alts, g, nxt, dir)
			end
			local c1, c2 = captureRange(node.body, rangeMemo)
			local lo, hi = 0, -1
			if c1 then
				lo, hi = 2 * c1 - 1, 2 * c2
			end
			local width = hi - lo + 1
			local count, iterStart = 0, 0
			local body
			local cost = 1 + width
			local function try(i)
				budget -= cost
				if budget < 0 then
					over()
				end
				if count == max then
					return nxt(i)
				end
				if count >= min and not greedy then
					if nxt(i) then
						return true
					end
				end
				local savedStart = iterStart
				iterStart = i
				local saved
				if width > 0 then
					saved = table.move(caps, lo, hi, 1, table.create(width))
					for k = lo, hi do
						caps[k] = 0
					end
				end
				if body(i) then
					return true
				end
				if width > 0 then
					table.move(saved, 1, width, lo, caps)
				end
				iterStart = savedStart
				if count >= min and greedy then
					return nxt(i)
				end
				return false
			end
			local function loop(i)
				if count >= min and i == iterStart then
					return false
				end
				local c, s = count, iterStart
				count = c + 1
				if try(i) then
					return true
				end
				count, iterStart = c, s
				return false
			end
			body = comp(node.body, loop, dir, nil)
			return function(i)
				local c, s = count, iterStart
				count = 0
				local r = try(i)
				count, iterStart = c, s
				return r
			end
		end

		-- hint, the character that must follow, holds for the body too: closing the
		-- group takes no characters
		local function compCapture(node, nxt, dir: number, hint: number?)
			local s, e = 2 * node.g - 1, 2 * node.g
			local tmp = 0
			local function close(i)
				local os, oe = caps[s], caps[e]
				if dir == 1 then
					caps[s], caps[e] = tmp, i
				else
					caps[s], caps[e] = i, tmp
				end
				if nxt(i) then
					return true
				end
				caps[s], caps[e] = os, oe
				return false
			end
			local body = comp(node.body, close, dir, if dir == 1 then hint else nil)
			return function(i)
				budget -= 1
				if budget < 0 then
					over()
				end
				local old = tmp
				tmp = i
				if body(i) then
					return true
				end
				tmp = old
				return false
			end
		end

		local function compBackref(node, nxt, dir: number)
			local groups = node.g
			local fold = node.i
			local rep = fold and foldTable().rep
			local cost = math.max(#groups, 1)
			return function(i)
				budget -= cost
				if budget < 0 then
					over()
				end
				local s, e = 0, 0
				for _, g in groups do
					if caps[2 * g] ~= 0 then
						s, e = caps[2 * g - 1], caps[2 * g]
						break
					end
				end
				if e == 0 then
					return nxt(i)
				end
				local len = e - s
				budget -= len
				if budget < 0 then
					over()
				end
				local base
				if dir == 1 then
					if i + len - 1 > n then
						return false
					end
					base = i
				else
					base = i - len
					if base < 1 then
						return false
					end
				end
				if rep then
					for k = 0, len - 1 do
						local a, b = cp[s + k], cp[base + k]
						if (rep[a] or a) ~= (rep[b] or b) then
							return false
						end
					end
				else
					for k = 0, len - 1 do
						if cp[s + k] ~= cp[base + k] then
							return false
						end
					end
				end
				return nxt(if dir == 1 then i + len else i - len)
			end
		end

		local function acceptLook(_)
			return true
		end

		local function compLook(node, nxt)
			local body = comp(node.body, acceptLook, if node.behind then -1 else 1, nil)
			local c1, c2 = captureRange(node.body, rangeMemo)
			local lo, hi = 0, -1
			if c1 then
				lo, hi = 2 * c1 - 1, 2 * c2
			end
			local width = hi - lo + 1
			-- moving numbers in bulk is cheap: a step for every two groups
			local cost = 1 + width // 4
			if node.neg then
				return function(i)
					budget -= cost
					if budget < 0 then
						over()
					end
					local saved = width > 0 and table.move(caps, lo, hi, 1, table.create(width))
					if body(i) then
						if saved then
							table.move(saved, 1, width, lo, caps)
						end
						return false
					end
					return nxt(i)
				end
			end
			return function(i)
				budget -= cost
				if budget < 0 then
					over()
				end
				local saved = width > 0 and table.move(caps, lo, hi, 1, table.create(width))
				if not body(i) then
					return false
				end
				if nxt(i) then
					return true
				end
				if saved then
					table.move(saved, 1, width, lo, caps)
				end
				return false
			end
		end

		local function compWordBoundary(node, nxt)
			local asc = WORD_ASCII
			local extra = node.i and node.u
			local function isWord(x): boolean
				if x == nil then
					return false
				end
				if x < 128 then
					return asc[x]
				end
				return extra == true and (x == 0x17F or x == 0x212A)
			end
			local neg = node.neg
			return function(i)
				budget -= 1
				if budget < 0 then
					over()
				end
				if (isWord(cp[i - 1]) ~= isWord(cp[i])) ~= neg then
					return nxt(i)
				end
				return false
			end
		end

		local function compAlt(node, nxt, dir: number, hint: number?)
			local list = {}
			for k, a in node.alts do
				list[k] = comp(a, nxt, dir, hint)
			end
			local count = #list
			if count == 2 then
				local a, b = list[1], list[2]
				return function(i)
					budget -= 2
					if budget < 0 then
						over()
					end
					return a(i) or b(i)
				end
			end
			return function(i)
				budget -= count
				if budget < 0 then
					over()
				end
				for k = 1, count do
					if list[k](i) then
						return true
					end
				end
				return false
			end
		end

		-- literal text a node needs somewhere in the input to match
		local function plainChar(it): boolean
			return it.t == "char" and not (it.i and foldTable().members[it.c] ~= nil)
		end
		-- at most MAX_REQUIRED texts per node, each node's list computed once
		local MAX_REQUIRED = 8
		local requiredMemo = {}
		local function requiredOf(node)
			local hit = requiredMemo[node]
			if hit then
				return hit
			end
			spend(1)
			local out = {}
			local function add(list)
				for _, v in list do
					if #out >= MAX_REQUIRED then
						return
					end
					if not table.find(out, v) then
						table.insert(out, v)
					end
				end
			end
			local t = node.t
			if t == "seq" then
				local run = {}
				local function flush()
					if #run >= 1 then
						add({ table.concat(run) })
					end
					run = {}
				end
				for _, it in node.items do
					if plainChar(it) then
						table.insert(run, utf8char(it.c))
					else
						flush()
						add(requiredOf(it))
					end
				end
				flush()
			elseif t == "char" then
				if plainChar(node) then
					table.insert(out, utf8char(node.c))
				end
			elseif t == "cap" then
				add(requiredOf(node.body))
			elseif t == "quant" and node.min > 0 then
				add(requiredOf(node.body))
			elseif t == "look" and not node.neg then
				add(requiredOf(node.body))
			end
			requiredMemo[node] = out
			return out
		end

		local function compSeq(node, nxt, dir: number, hint: number?)
			local items = node.items
			-- an empty class can never match, so neither can the sequence
			for _, it in items do
				if it.t == "class" and not it.neg and #it.r == 0 then
					return function(_)
						return false
					end
				end
			end
			-- runs of plain characters become literal nodes
			local merged = {}
			local k = 1
			while k <= #items do
				local it = items[k]
				if it.t == "char" then
					local chars = { it.c }
					local fold = it.i and foldTable().members[it.c] ~= nil
					local j = k + 1
					while
						j <= #items
						and items[j].t == "char"
						and (items[j].i and foldTable().members[items[j].c] ~= nil) == fold
					do
						table.insert(chars, items[j].c)
						j += 1
					end
					table.insert(merged, { t = "lit", chars = chars, fold = fold })
					k = j
				else
					table.insert(merged, it)
					k += 1
				end
			end
			local m = nxt
			local count = #merged
			local need = requiredOf(node)
			if dir == 1 then
				local h = hint
				for j = count, 1, -1 do
					local it = merged[j]
					local nh
					if it.t == "lit" and not it.fold then
						nh = it.chars[1]
					end
					m = comp(it, m, dir, h)
					h = nh
				end
			else
				for j = 1, count do
					m = comp(merged[j], m, dir, nil)
				end
			end
			if #need == 0 then
				return m
			end
			-- an alternative whose text is not in the input fails at once
			local seenEpoch, ok = -1, true
			local inner = m
			return function(i)
				if epoch ~= seenEpoch then
					seenEpoch, ok = epoch, true
					for _, lit in need do
						if not hasText(lit) then
							ok = false
							break
						end
					end
				end
				if not ok then
					return false
				end
				return inner(i)
			end
		end

		function comp(node, nxt, dir: number, hint: number?)
			spend(1)
			local t = node.t
			if t == "lit" then
				return compLiteral(node.chars, node.fold, nxt, dir)
			elseif t == "char" then
				local fold = node.i and foldTable().members[node.c] ~= nil
				if fold then
					return compSingle(node, nxt, dir)
				end
				return compLiteral({ node.c }, false, nxt, dir)
			elseif t == "dot" or t == "class" then
				return compSingle(node, nxt, dir)
			elseif t == "seq" then
				return compSeq(node, nxt, dir, hint)
			elseif t == "alt" then
				return compAlt(node, nxt, dir, hint)
			elseif t == "quant" then
				return compQuant(node, nxt, dir, hint)
			elseif t == "cap" then
				return compCapture(node, nxt, dir, hint)
			elseif t == "bref" then
				return compBackref(node, nxt, dir)
			elseif t == "look" then
				return compLook(node, nxt)
			elseif t == "bol" then
				if node.m then
					return function(i)
						budget -= 1
						if budget < 0 then
							over()
						end
						if i == 1 or LINE_TERMINATORS[cp[i - 1]] then
							return nxt(i)
						end
						return false
					end
				end
				return function(i)
					budget -= 1
					if budget < 0 then
						over()
					end
					if i == 1 then
						return nxt(i)
					end
					return false
				end
			elseif t == "eol" then
				if node.m then
					return function(i)
						budget -= 1
						if budget < 0 then
							over()
						end
						if i == n + 1 or LINE_TERMINATORS[cp[i]] then
							return nxt(i)
						end
						return false
					end
				end
				return function(i)
					budget -= 1
					if budget < 0 then
						over()
					end
					if i == n + 1 then
						return nxt(i)
					end
					return false
				end
			elseif t == "wordb" then
				return compWordBoundary(node, nxt)
			elseif t == "empty" then
				return nxt
			end
			error("unknown node " .. tostring(t))
		end

		local main = comp(tree, function(i)
			matchEnd = i
			return true
		end, 1, nil)

		-- how the search may skip start positions
		local anchored = false
		local first = tree
		while first.t == "seq" or first.t == "cap" do
			first = if first.t == "seq" then first.items[1] else first.body
		end
		if first.t == "bol" and not first.m then
			anchored = true
		end
		-- a pattern that starts with ^ in multiline mode starts only at line starts
		local lineStart = first.t == "bol" and first.m == true
		local head = literalHead(tree)
		local headPred = nil
		if not head then
			local f = tree
			while f.t == "seq" or f.t == "cap" or (f.t == "quant" and f.min > 0) do
				f = if f.t == "seq" then f.items[1] else f.body
			end
			if isSingle(f) then
				headPred = charPred(f)
			end
		end
		-- A pattern that starts with an unbounded loop of one character class, such as
		-- \w+@, tried at p and failed: every start inside the loop's run fails too,
		-- since its loop can only end where the loop from p could. With no
		-- backreferences, nothing after the loop depends on where it started.
		local leadPred = nil
		do
			local f = tree
			while f.t == "seq" or f.t == "cap" do
				f = if f.t == "seq" then f.items[1] else f.body
			end
			local function has(node, kind: string): boolean
				if node.t == kind then
					return true
				end
				for _, v in node do
					if type(v) == "table" then
						if v.t then
							if has(v, kind) then
								return true
							end
						else
							for _, w in v do
								if type(w) == "table" and w.t and has(w, kind) then
									return true
								end
							end
						end
					end
				end
				return false
			end
			if f.t == "quant" and f.max == INF and isSingle(f.body) and not has(tree, "bref") then
				leadPred = charPred(f.body)
			end
		end

		-- the literal prefix, for string.find on ASCII inputs
		local prefix = nil
		do
			local f = tree
			while f.t == "cap" do
				f = f.body
			end
			local items = if f.t == "seq" then f.items else { f }
			local chars = {}
			for _, it in items do
				if it.t == "char" and not it.i and it.c < 128 then
					table.insert(chars, string.char(it.c))
				else
					break
				end
			end
			if #chars >= 2 then
				prefix = table.concat(chars)
			end
		end

		local required = requiredOf(tree)

		-- the fewest characters a match takes, so starts too near the end are skipped
		local function minWidth(node): number
			local t = node.t
			if t == "char" or t == "dot" or t == "class" then
				return 1
			elseif t == "seq" then
				local w = 0
				for _, it in node.items do
					w += minWidth(it)
				end
				return w
			elseif t == "alt" then
				local w = INF
				for _, it in node.alts do
					w = math.min(w, minWidth(it))
				end
				return w
			elseif t == "quant" then
				local w = if node.min == 0 then 0 else minWidth(node.body)
				-- a minimum read as infinity times a body that can match empty is 0, not NaN
				return if w == 0 then 0 else node.min * w
			elseif t == "cap" then
				return minWidth(node.body)
			end
			return 0
		end
		local minLen = minWidth(tree)

		local prog = {}

		-- Runs one match attempt from start (1-based), as RegExpBuiltinExec does.
		-- Returns the match start and end, or nil; caps holds the captures.
		function prog.run(
			s: string,
			cpIn,
			nIn: number,
			ascii: boolean,
			start: number,
			sticky: boolean,
			steps: number
		)
			if cpIn ~= cp then
				epoch += 1
			end
			cp, n, budget, curS = cpIn, nIn, steps - 1 - 2 * ngroups, s
			if budget < 0 then
				over()
			end
			for k = 1, 2 * ngroups do
				caps[k] = 0
			end
			for _, lit in required do
				if not hasText(lit) then
					return nil, nil, budget
				end
			end
			local last = n + 1 - minLen
			if sticky then
				if start <= last and main(start) then
					return start, matchEnd, budget
				end
				return nil, nil, budget
			end
			if anchored then
				if start == 1 and 1 <= last and main(1) then
					return 1, matchEnd, budget
				end
				return nil, nil, budget
			end
			local st = start
			if prefix and ascii then
				local find = string.find
				while st <= last do
					local p = find(s, prefix, st, true)
					if not p or p > last then
						return nil, nil, budget
					end
					budget -= 1
					if budget < 0 then
						over()
					end
					if main(p) then
						return p, matchEnd, budget
					end
					st = p + 1
				end
				return nil, nil, budget
			end
			local stop = math.min(n, last)
			-- a step per 16 characters passed over on the way to a start
			local from = st
			if head then
				while st <= stop do
					if cp[st] == head then
						budget -= 1
						if budget < 0 then
							over()
						end
						if main(st) then
							return st, matchEnd, budget - (st - from) // 16
						end
					end
					st += 1
				end
				return nil, nil, budget - (st - from) // 16
			end
			if headPred then
				while st <= stop do
					if headPred(cp[st]) then
						budget -= 1
						if budget < 0 then
							over()
						end
						if main(st) then
							return st, matchEnd, budget - (st - from) // 16
						end
						if leadPred then
							st += 1
							while st <= n and leadPred(cp[st]) do
								st += 1
							end
						end
					end
					st += 1
				end
				return nil, nil, budget - (st - from) // 16
			end
			while st <= last do
				if lineStart and st > 1 and not LINE_TERMINATORS[cp[st - 1]] then
					st += 1
					continue
				end
				budget -= 1
				if budget < 0 then
					over()
				end
				if main(st) then
					return st, matchEnd, budget - (st - from) // 16
				end
				if leadPred and st <= n and leadPred(cp[st]) then
					st += 1
					while st <= n and leadPred(cp[st]) do
						st += 1
					end
				end
				st += 1
			end
			return nil, nil, budget - (st - from) // 16
		end

		-- drops the input, so a cached program does not keep it alive between calls
		local EMPTY = {}
		function prog.release()
			cp, curS, n = EMPTY, "", 0
			epoch += 1
			table.clear(textFound)
		end
		prog.caps = caps
		return prog
	end

	return {
		compileProgram = compileProgram,
	}
end

return M
