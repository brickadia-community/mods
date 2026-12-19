--!nonstrict
-- The parser: the syntax helpers and parse, which turns a pattern and its flags into a
-- tree.
--
-- This parser is ported from V8's src/regexp/regexp-parser.cc: its scan for captures, its
-- escapes, quantifiers, and group names, and its errors and their order, changed to build
-- this module's tree. V8 (https://v8.dev) is under this license:
--
--   Copyright 2014, the V8 project authors. All rights reserved.
--   Redistribution and use in source and binary forms, with or without
--   modification, are permitted provided that the following conditions are
--   met:
--
--       * Redistributions of source code must retain the above copyright
--         notice, this list of conditions and the following disclaimer.
--       * Redistributions in binary form must reproduce the above
--         copyright notice, this list of conditions and the following
--         disclaimer in the documentation and/or other materials provided
--         with the distribution.
--       * Neither the name of Google Inc. nor the names of its
--         contributors may be used to endorse or promote products derived
--         from this software without specific prior written permission.
--
--   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
--   "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
--   LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
--   A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
--   OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
--   SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
--   LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
--   DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
--   THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
--   (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
--   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

local INF = math.huge
local EOF = -1

-- tells regex.luau that this part has loaded again
require("./re_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local throw = P.throw
	local C = P.chars
	local decode, utf8char, isIdStart, isIdPart = C.decode, C.utf8char, C.isIdStart, C.isIdPart
	local normalize, invert = C.normalize, C.invert
	local DIGITS, WORD, WORD_UI, SPACE = C.DIGITS, C.WORD, C.WORD_UI, C.SPACE

	------------------------------------------------------------------------------
	-- Parser: pattern and flags to a tree. Follows V8's parser so errors carry
	-- the same messages and come in the same order.

	local function syntax(source: string, flags: string, message: string)
		throw(
			"SyntaxError",
			"Invalid regular expression: /" .. source .. "/" .. flags .. ": " .. message
		)
	end

	local function isDigit(c: number): boolean
		return c >= 48 and c <= 57
	end
	local function hexValue(c: number): number?
		if c >= 48 and c <= 57 then
			return c - 48
		elseif c >= 65 and c <= 70 then
			return c - 55
		elseif c >= 97 and c <= 102 then
			return c - 87
		end
		return nil
	end

	local SYNTAX_CHARS = {}
	for _, c in { "^", "$", "\\", ".", "*", "+", "?", "(", ")", "[", "]", "{", "}", "|", "/" } do
		SYNTAX_CHARS[string.byte(c)] = true
	end

	local B = string.byte
	local C_BSL, C_LP, C_RP, C_LB, C_RB, C_LC, C_RC =
		B("\\"), B("("), B(")"), B("["), B("]"), B("{"), B("}")
	local C_STAR, C_PLUS, C_Q, C_BAR, C_CARET, C_DOLLAR, C_DOT =
		B("*"), B("+"), B("?"), B("|"), B("^"), B("$"), B(".")
	local C_MINUS, C_LT, C_GT, C_EQ, C_BANG, C_COLON, C_COMMA =
		B("-"), B("<"), B(">"), B("="), B("!"), B(":"), B(",")

	local function parse(source: string, flagStr: string, fl)
		local P, PN = decode(source)
		local pos = 1
		local umode = fl.u
		local capturesStarted = 0
		local captureCount: number? = nil -- after a scan of the whole pattern
		local hasNamed: boolean? = nil
		local openCaps = {} -- stack of { index, name }
		local names = {} -- name -> { indices }, in order of first appearance
		local nameOrder = {}
		local namedRefs = {}
		local states = {} -- open disjunctions: { ci, a, b } capture intervals for duplicate names

		local function fail(msg: string)
			syntax(source, flagStr, msg)
		end
		local function cur(): number
			return P[pos] or EOF
		end
		local function peek(): number
			return P[pos + 1] or EOF
		end

		local function scanCaptures()
			local count = 0
			local named = false
			local i = 1
			while i <= PN do
				local c = P[i]
				i += 1
				if c == C_BSL then
					i += 1
				elseif c == C_LB then
					while i <= PN do
						local d = P[i]
						i += 1
						if d == C_BSL then
							i += 1
						elseif d == C_RB then
							break
						end
					end
				elseif c == C_LP then
					if P[i] == C_Q then
						if P[i + 1] == C_LT and P[i + 2] ~= C_EQ and P[i + 2] ~= C_BANG then
							named = true
							count += 1
						end
					else
						count += 1
					end
				end
			end
			captureCount, hasNamed = count, named
		end
		local function hasNamedCaptures(): boolean
			if hasNamed == nil then
				scanCaptures()
			end
			return hasNamed :: boolean
		end

		-- {n}, {n,}, {n,m} at pos; returns min, max and moves past it, or nil and stays.
		local function tryInterval(): (number?, number?)
			local start = pos
			pos += 1
			if not isDigit(cur()) then
				pos = start
				return nil, nil
			end
			local min = 0
			while isDigit(cur()) do
				min = min * 10 + cur() - 48
				pos += 1
			end
			if min > 2147483647 then
				min = INF
			end
			local max
			if cur() == C_RC then
				max = min
				pos += 1
			elseif cur() == C_COMMA then
				pos += 1
				if cur() == C_RC then
					max = INF
					pos += 1
				else
					if not isDigit(cur()) then
						pos = start
						return nil, nil
					end
					max = 0
					while isDigit(cur()) do
						max = max * 10 + cur() - 48
						pos += 1
					end
					if max > 2147483647 then
						max = INF
					end
					if cur() ~= C_RC then
						pos = start
						return nil, nil
					end
					pos += 1
				end
			else
				pos = start
				return nil, nil
			end
			return min, max
		end

		-- n hex digits exactly at pos
		local function hexDigits(count: number): number?
			local v = 0
			for k = 0, count - 1 do
				local h = hexValue(P[pos + k] or EOF)
				if not h then
					return nil
				end
				v = v * 16 + h
			end
			pos += count
			return v
		end

		-- after "\u": \uXXXX (and a surrogate pair \uXXXX\uXXXX), or \u{...} in u mode
		local function unicodeEscape(forceU: boolean): number?
			local u = umode or forceU
			if cur() == C_LC and u then
				local start = pos
				pos += 1
				local v, any = 0, false
				while true do
					local h = hexValue(cur())
					if not h then
						break
					end
					v = v * 16 + h
					any = true
					if v > 0x10FFFF then
						pos = start
						return nil
					end
					pos += 1
				end
				if any and cur() == C_RC then
					pos += 1
					return v
				end
				pos = start
				return nil
			end
			local v = hexDigits(4)
			if v and v >= 0xD800 and v <= 0xDBFF and cur() == C_BSL and peek() == B("u") then
				local start = pos
				pos += 2
				local t = hexDigits(4)
				if t and t >= 0xDC00 and t <= 0xDFFF then
					return 0x10000 + (v - 0xD800) * 1024 + (t - 0xDC00)
				end
				pos = start
			end
			return v
		end

		local function octal(): number
			local v = cur() - 48
			pos += 1
			local c = cur()
			if c >= 48 and c <= 55 then
				v = v * 8 + c - 48
				pos += 1
				c = cur()
				if v < 32 and c >= 48 and c <= 55 then
					v = v * 8 + c - 48
					pos += 1
				end
			end
			return v
		end

		-- at "\" (not a class escape); returns the character
		local function characterEscape(inClass: boolean): number
			pos += 1
			local c = cur()
			if c == B("f") then
				pos += 1
				return 12
			elseif c == B("n") then
				pos += 1
				return 10
			elseif c == B("r") then
				pos += 1
				return 13
			elseif c == B("t") then
				pos += 1
				return 9
			elseif c == B("v") then
				pos += 1
				return 11
			elseif c == B("c") then
				local L = peek()
				local letter = bit32.band(math.max(L, 0), bit32.bnot(0x20))
				if letter >= 65 and letter <= 90 then
					pos += 2
					return L % 32
				end
				if umode then
					fail("Invalid Unicode escape")
				end
				if inClass and (isDigit(L) or L == 95) then
					pos += 2
					return L % 32
				end
				return C_BSL
			elseif c >= 48 and c <= 55 then
				if c == 48 and not isDigit(peek()) then
					pos += 1
					return 0
				end
				if umode then
					fail("Invalid decimal escape")
				end
				return octal()
			elseif c == B("x") then
				pos += 1
				local v = hexDigits(2)
				if v then
					return v
				end
				if umode then
					fail("Invalid escape")
				end
				return B("x")
			elseif c == B("u") then
				pos += 1
				local v = unicodeEscape(false)
				if v then
					return v
				end
				if umode then
					fail("Invalid Unicode escape")
				end
				return B("u")
			end
			if not umode then
				if c == B("k") and inClass and hasNamedCaptures() then
					fail("Invalid escape")
				end
				pos += 1
				return c
			end
			if SYNTAX_CHARS[c] then
				pos += 1
				return c
			end
			fail("Invalid escape")
			return 0
		end

		-- after "<": the name up to ">", as a UTF-8 string
		local function groupName(): string
			local parts = {}
			local atStart = true
			while true do
				local c = cur()
				pos += 1
				if c == C_BSL and cur() == B("u") then
					pos += 1
					local v = unicodeEscape(true)
					if not v then
						fail("Invalid Unicode escape")
					end
					c = v :: number
				elseif c == C_BSL then
					fail("Invalid capture group name")
				end
				if atStart then
					if c == EOF or not isIdStart(c) then
						fail("Invalid capture group name")
					end
					atStart = false
				elseif c == C_GT then
					break
				elseif c == EOF or not isIdPart(c) then
					fail("Invalid capture group name")
				end
				table.insert(parts, utf8char(c))
			end
			return table.concat(parts)
		end

		local function insideCapture(index: number?, name: string?): boolean
			for _, g in openCaps do
				if (index and g[1] == index) or (name and g[2] == name) then
					return true
				end
			end
			return false
		end

		-- "\1".. at pos: a back reference index, or nil (pos unchanged)
		local function backrefIndex(): number?
			local start = pos
			local v = peek() - 48
			pos += 2
			while isDigit(cur()) do
				v = v * 10 + cur() - 48
				if v > 65536 then
					pos = start
					return nil
				end
				pos += 1
			end
			if v > capturesStarted then
				if captureCount == nil then
					scanCaptures()
				end
				if v > (captureCount :: number) then
					pos = start
					return nil
				end
			end
			return v
		end

		local function ignoreCaseOf()
			return fl.i
		end

		local function charNode(c: number)
			return { t = "char", c = c, i = ignoreCaseOf() }
		end
		local function classNode(ranges: { number }, neg: boolean)
			return { t = "class", r = ranges, neg = neg, i = ignoreCaseOf(), u = umode }
		end
		local function escapeClass(c: number): { number }?
			if c == B("d") then
				return DIGITS
			elseif c == B("D") then
				return invert(DIGITS)
			elseif c == B("s") then
				return SPACE
			elseif c == B("S") then
				return invert(SPACE)
			elseif c == B("w") then
				return if fl.i and umode then WORD_UI else WORD
			elseif c == B("W") then
				return invert(if fl.i and umode then WORD_UI else WORD)
			end
			return nil
		end

		local function propertyUnsupported()
			fail("\\p{...} and \\P{...} are not supported")
		end

		-- at "[": a class node
		local function parseClass()
			pos += 1
			local neg = false
			if cur() == C_CARET then
				neg = true
				pos += 1
			end
			local list = {}
			local function add(a: number, b: number)
				table.insert(list, a)
				table.insert(list, b)
			end
			local function addSet(r: { number })
				for k = 1, #r do
					table.insert(list, r[k])
				end
			end
			-- one class atom: returns the character, or nil and the set it added
			local function classEscape(): (number?, { number }?)
				if cur() ~= C_BSL then
					local c = cur()
					pos += 1
					return c, nil
				end
				local d = peek()
				if d == B("b") then
					pos += 2
					return 8, nil
				elseif d == C_MINUS and umode then
					pos += 2
					return C_MINUS, nil
				elseif d == EOF then
					fail("\\ at end of pattern")
				end
				local set = escapeClass(d)
				if set then
					pos += 2
					return nil, set
				end
				if (d == B("p") or d == B("P")) and umode then
					propertyUnsupported()
				end
				return characterEscape(true), nil
			end
			while pos <= PN and cur() ~= C_RB do
				local c1, set1 = classEscape()
				if cur() == C_MINUS then
					pos += 1
					if cur() == EOF then
						if set1 then
							addSet(set1)
						else
							add(c1 :: number, c1 :: number)
						end
						break
					elseif cur() == C_RB then
						if set1 then
							addSet(set1)
						else
							add(c1 :: number, c1 :: number)
						end
						add(C_MINUS, C_MINUS)
						break
					end
					local c2, set2 = classEscape()
					if set1 or set2 then
						if umode then
							fail("Invalid character class")
						end
						if set1 then
							addSet(set1)
						else
							add(c1 :: number, c1 :: number)
						end
						add(C_MINUS, C_MINUS)
						if set2 then
							addSet(set2)
						else
							add(c2 :: number, c2 :: number)
						end
					else
						if (c1 :: number) > (c2 :: number) then
							fail("Range out of order in character class")
						end
						add(c1 :: number, c2 :: number)
					end
				else
					if set1 then
						addSet(set1)
					else
						add(c1 :: number, c1 :: number)
					end
				end
			end
			if pos > PN then
				fail("Unterminated character class")
			end
			pos += 1
			return classNode(normalize(list), neg)
		end

		local parseDisjunction

		-- at "(": a group, lookaround or capture node
		local function parseGroup()
			pos += 1
			local kind, behind, negative, name = "capture", false, false, nil
			if cur() == C_Q then
				local d = peek()
				if d == C_COLON then
					pos += 2
					kind = "group"
				elseif d == C_EQ or d == C_BANG then
					pos += 2
					kind, negative = "look", d == C_BANG
				elseif d == C_LT then
					pos += 1
					local e = peek()
					if e == C_EQ or e == C_BANG then
						pos += 2
						kind, behind, negative = "look", true, e == C_BANG
					else
						pos += 1
						kind = "named"
					end
				elseif d == C_MINUS or d == B("i") or d == B("m") or d == B("s") then
					fail("modifiers (?ims-ims:...) are not supported")
				else
					fail("Invalid group")
				end
			end
			local index
			if kind == "capture" or kind == "named" then
				capturesStarted += 1
				index = capturesStarted
				if kind == "named" then
					name = groupName()
				end
				table.insert(openCaps, { index, name })
			end
			-- V8's rule for duplicate names, checked when a group closes: the other group
			-- may not enclose it, and must fall in the captures its disjunction has
			-- passed at a "|" (after index a, up to b)
			if name then
				local list = names[name]
				if list then
					table.insert(list, index)
				else
					names[name] = { index }
					table.insert(nameOrder, name)
				end
			end
			local parent = states[#states]
			local st = { ci = index or capturesStarted, a = parent.a, b = parent.b }
			local body = parseDisjunction(true, st)
			pos += 1 -- ")"
			if index then
				table.remove(openCaps)
				if name then
					for _, other in names[name] do
						if
							other ~= index
							and (insideCapture(other, nil) or other <= st.a or other > st.b)
						then
							fail("Duplicate capture group name")
						end
					end
				end
				return { t = "cap", g = index, body = body, name = name }
			elseif kind == "look" then
				return { t = "look", behind = behind, neg = negative, body = body }
			end
			return { t = "ncg", body = body }
		end

		local function seqNode(items)
			if #items == 0 then
				return { t = "empty" }
			elseif #items == 1 then
				return items[1]
			end
			return { t = "seq", items = items }
		end

		function parseDisjunction(inGroup: boolean, st)
			table.insert(states, st)
			local alts = {}
			local items = {}
			while true do
				local c = cur()
				local atom
				if c == EOF then
					if inGroup then
						fail("Unterminated group")
					end
					break
				elseif c == C_RP then
					if not inGroup then
						fail("Unmatched ')'")
					end
					break
				elseif c == C_BAR then
					pos += 1
					table.insert(alts, seqNode(items))
					items = {}
					if st.b ~= 0 then
						st.b = capturesStarted
					else
						st.a, st.b = st.ci, capturesStarted
					end
					continue
				elseif c == C_STAR or c == C_PLUS or c == C_Q then
					fail("Nothing to repeat")
				elseif c == C_CARET then
					pos += 1
					table.insert(items, { t = "bol", m = fl.m })
					continue
				elseif c == C_DOLLAR then
					pos += 1
					table.insert(items, { t = "eol", m = fl.m })
					continue
				elseif c == C_DOT then
					pos += 1
					atom = { t = "dot", s = fl.s }
				elseif c == C_LP then
					atom = parseGroup()
				elseif c == C_LB then
					atom = parseClass()
				elseif c == C_BSL then
					local d = peek()
					if d == EOF then
						fail("\\ at end of pattern")
					elseif d == B("b") or d == B("B") then
						pos += 2
						table.insert(items, { t = "wordb", neg = d == B("B"), i = fl.i, u = umode })
						continue
					end
					local set = escapeClass(d)
					if set then
						pos += 2
						atom = classNode(set, false)
					elseif (d == B("p") or d == B("P")) and umode then
						propertyUnsupported()
					elseif d >= 49 and d <= 57 then
						local index = backrefIndex()
						if index then
							if insideCapture(index, nil) then
								atom = { t = "empty" }
							else
								atom = { t = "bref", g = { index }, i = fl.i }
							end
						else
							if umode then
								fail("Invalid escape")
							end
							if d == 56 or d == 57 then
								pos += 2
								atom = charNode(d)
							else
								pos += 1
								atom = charNode(octal())
							end
						end
					elseif d == 48 then
						pos += 1
						if umode and isDigit(peek()) then
							fail("Invalid decimal escape")
						end
						atom = charNode(octal())
					elseif d == B("k") and (umode or hasNamedCaptures()) then
						pos += 2
						if cur() ~= C_LT then
							fail("Invalid named reference")
						end
						pos += 1
						local name = groupName()
						if insideCapture(nil, name) then
							atom = { t = "empty" }
						else
							atom = { t = "bref", name = name, i = fl.i }
							table.insert(namedRefs, atom)
						end
					else
						atom = charNode(characterEscape(false))
					end
				elseif c == C_LC then
					if tryInterval() then
						fail("Nothing to repeat")
					end
					if umode then
						fail("Lone quantifier brackets")
					end
					pos += 1
					atom = charNode(c)
				elseif c == C_RC or c == C_RB then
					if umode then
						fail("Lone quantifier brackets")
					end
					pos += 1
					atom = charNode(c)
				else
					pos += 1
					atom = charNode(c)
				end

				local q = cur()
				local min, max
				if q == C_STAR then
					min, max = 0, INF
					pos += 1
				elseif q == C_PLUS then
					min, max = 1, INF
					pos += 1
				elseif q == C_Q then
					min, max = 0, 1
					pos += 1
				elseif q == C_LC then
					min, max = tryInterval()
					if min then
						if (max :: number) < min then
							fail("numbers out of order in {} quantifier")
						end
					elseif umode then
						fail("Incomplete quantifier")
					end
				end
				if min then
					local greedy = true
					if cur() == C_Q then
						greedy = false
						pos += 1
					end
					if atom.t == "look" and (umode or atom.behind) then
						fail("Invalid quantifier")
					end
					if atom.t == "ncg" then
						atom = atom.body
					end
					if atom.t ~= "empty" then
						atom = { t = "quant", min = min, max = max, greedy = greedy, body = atom }
					end
				elseif atom.t == "ncg" then
					atom = atom.body
				end
				table.insert(items, atom)
			end
			table.insert(alts, seqNode(items))
			table.remove(states)
			if #alts == 1 then
				return alts[1]
			end
			return { t = "alt", alts = alts }
		end

		local tree = parseDisjunction(false, { ci = 0, a = 0, b = 0 })
		table.sort(nameOrder, function(x, y)
			return math.min(table.unpack(names[x])) < math.min(table.unpack(names[y]))
		end)
		for _, ref in namedRefs do
			local list = names[ref.name]
			if not list then
				fail("Invalid named capture referenced")
			end
			ref.g = list
		end
		return tree, capturesStarted, names, nameOrder
	end

	return {
		syntax = syntax,
		SYNTAX_CHARS = SYNTAX_CHARS,
		B = B,
		C_BSL = C_BSL,
		C_LB = C_LB,
		C_RB = C_RB,
		parse = parse,
	}
end

return M
