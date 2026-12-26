--!nonstrict
-- The tokenizer, the parser, SELECT parsing, and the parse cache.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local Helpers = require("@lib_helpers/server/api")

local M = {}

function M.make(Parts)
	local NULL, fail, failAt, LIMITS = Parts.NULL, Parts.fail, Parts.failAt, Parts.LIMITS
	local V = Parts.values
	local I0, I1, I4, INT_MIN = V.I0, V.I1, V.I4, V.INT_MIN
	local intFromText, isInt, overTime, TYPE_NAMES =
		V.intFromText, V.isInt, V.overTime, V.TYPE_NAMES

	------------------------------------------------------------------------------
	-- Tokenizer

	local KEYWORDS = {}
	for _, k in
		string.split(
			"ABORT ADD ALL ALTER AND AS ASC BETWEEN BY CASE CAST COLLATE COLUMN CONFLICT "
				.. "CREATE CROSS DEFAULT DELETE DESC DISTINCT DO DROP ELSE END ESCAPE EXCEPT "
				.. "EXISTS FALSE FROM GLOB GROUP HAVING IF IN INDEX INNER INSERT INTERSECT "
				.. "INTO IS ISNULL JOIN KEY LEFT LIKE LIMIT NOT NOTHING NOTNULL NULL "
				.. "OFFSET ON OR ORDER OUTER PRIMARY REGEXP REPLACE RIGHT SELECT SET STRICT "
				.. "TABLE THEN TRUE UNION UNIQUE UPDATE USING VALUES WHEN WHERE WITHOUT",
			" "
		)
	do
		KEYWORDS[k] = true
	end

	local OPS3 = { ["->>"] = true }
	local OPS2 = {
		["||"] = true,
		["->"] = true,
		["<="] = true,
		[">="] = true,
		["<>"] = true,
		["!="] = true,
		["=="] = true,
		["<<"] = true,
		[">>"] = true,
	}
	local OPS1 = {}
	for c in string.gmatch("(),;+-*/%<>=.&|~", ".") do
		OPS1[c] = true
	end

	-- The highest parameter number, as in SQLite.
	local MAX_PARAM = 32766

	-- With a clock, every token counts one unit against it. The tokens' field params lists the
	-- parameters, a name used again only once, or is nil when there are none.
	local function tokenize(src: string, ck)
		local toks = {}
		local i, n = 1, #src
		local nextParam = 0
		-- the number of each named parameter, by its spelling with the sign: SQLite gives a name
		-- used again the number it got the first time
		local named = {}
		-- the number of the parameter at s, which has none of its own: one past the highest so far
		local function newParam(s: number): number
			if nextParam >= MAX_PARAM then
				failAt(s, "too many SQL variables")
			end
			nextParam += 1
			return nextParam
		end
		local params = nil
		local function addParam(tok, first: boolean)
			table.insert(toks, tok)
			if first then
				params = params or {}
				table.insert(params, tok)
				toks.params = params
			end
		end
		-- a number ends at e: name characters (letters, digits, _, $, and bytes of 128 and up)
		-- right after it make it, with all of them, a token that is no number, as in SQLite
		local function notNumber(s: number, e: number)
			local _, last = string.find(src, "^[%w_%$\128-\255]+", e + 1)
			if last then
				failAt(s, "unrecognized token: %q", string.sub(src, s, last))
			end
		end
		while i <= n do
			if ck then
				local u = ck.n + 1
				ck.n = u
				if u % 256 == 0 and os.clock() > ck.deadline then
					overTime(ck)
				end
			end
			local c = string.sub(src, i, i)
			if string.find(c, "^%s") then
				i += 1
			elseif c == "-" and string.sub(src, i + 1, i + 1) == "-" then
				local e = string.find(src, "\n", i, true)
				i = if e then e + 1 else n + 1
			elseif c == "/" and string.sub(src, i + 1, i + 1) == "*" then
				local e = string.find(src, "*/", i + 2, true)
				if not e then
					failAt(i, "unfinished comment")
				end
				i = e + 2
			elseif (c == "x" or c == "X") and string.sub(src, i + 1, i + 1) == "'" then
				failAt(i, "blob literals such as x'41' are not supported: write the text instead")
			elseif string.find(c, "^[%a_\128-\255]") then
				local s, e = string.find(src, "^[%w_%$\128-\255]+", i)
				local word = string.sub(src, s, e)
				local up = string.upper(word)
				table.insert(toks, {
					t = if KEYWORDS[up] then "kw" else "id",
					v = if KEYWORDS[up] then up else word,
					s = s,
					e = e,
				})
				i = e + 1
			elseif
				string.find(c, "^%d")
				or (c == "." and string.find(string.sub(src, i + 1, i + 1), "^%d"))
			then
				local s = i
				local hex = string.match(src, "^0[xX](%x+)", i)
				if hex then
					-- 64-bit two's complement, as SQLite: 0xFFFFFFFFFFFFFFFF is -1
					local e = i + 1 + #hex
					-- as SQLite reads it: letters right after the digits make it no number
					notNumber(s, e)
					local digits = string.match(hex, "^0*(.*)$") :: string
					if #digits > 16 then
						failAt(s, "hex literal too big: %s", string.sub(src, s, e))
					end
					local v = I0
					for j = 1, #digits do
						v = integer.bor(
							integer.lshift(v, I4),
							integer.create(tonumber(string.sub(digits, j, j), 16) :: number)
						)
					end
					table.insert(toks, { t = "num", v = v, s = s, e = e, hex = true })
					i = e + 1
				else
					local _, e = string.find(src, "^%d*", i)
					local isReal = false
					if string.sub(src, e + 1, e + 1) == "." then
						isReal = true
						_, e = string.find(src, "^%d*", e + 2)
					end
					-- an exponent is e, a sign or none, and digits; an e without them is part of
					-- what makes it no number
					local _, e2 = string.find(src, "^[eE][+-]?%d+", e + 1)
					if e2 then
						isReal = true
						e = e2
					end
					local text = string.sub(src, s, e)
					notNumber(s, e)
					local v, big
					if not isReal then
						v = intFromText(text)
						if v == nil then
							-- too big for an integer; "-9223372036854775808" still is one
							big = string.match(text, "^0*(.*)$")
						end
					end
					if v == nil then
						v = tonumber(text)
					end
					table.insert(toks, { t = "num", v = v, s = s, e = e, big = big })
					i = e + 1
				end
			elseif c == "'" then
				local s = i
				local parts = {}
				i += 1
				while true do
					local e = string.find(src, "'", i, true)
					if not e then
						failAt(s, "unrecognized token: unfinished string")
					end
					table.insert(parts, string.sub(src, i, e - 1))
					if string.sub(src, e + 1, e + 1) == "'" then
						table.insert(parts, "'")
						i = e + 2
					else
						i = e + 1
						break
					end
				end
				table.insert(toks, { t = "str", v = table.concat(parts), s = s, e = i - 1 })
			elseif c == "[" then
				local e = string.find(src, "]", i + 1, true)
				if not e then
					failAt(i, "unrecognized token: unfinished name")
				end
				table.insert(
					toks,
					{ t = "id", v = string.sub(src, i + 1, e - 1), s = i, e = e, quoted = true }
				)
				i = e + 1
			elseif c == '"' or c == "`" then
				-- a doubled quote inside the name stands for one quote
				local s = i
				local parts = {}
				i += 1
				while true do
					local e = string.find(src, c, i, true)
					if not e then
						failAt(s, "unrecognized token: unfinished name")
					end
					table.insert(parts, string.sub(src, i, e - 1))
					if string.sub(src, e + 1, e + 1) == c then
						table.insert(parts, c)
						i = e + 2
					else
						i = e + 1
						break
					end
				end
				table.insert(
					toks,
					{ t = "id", v = table.concat(parts), s = s, e = i - 1, quoted = true }
				)
			elseif c == "?" then
				local s = i
				local digits = string.match(src, "^%d+", i + 1)
				local idx
				if digits then
					idx = tonumber(digits)
					i += 1 + #digits
					if idx < 1 or idx > MAX_PARAM then
						failAt(s, "variable number must be between ?1 and ?%d", MAX_PARAM)
					end
				else
					i += 1
				end
				if not idx then
					idx = newParam(s)
				elseif idx > nextParam then
					nextParam = idx
				end
				addParam({ t = "param", v = idx, s = s, e = i - 1 }, true)
			elseif c == ":" or c == "@" or c == "$" then
				local s = i
				local name = string.match(src, "^[%w_%$\128-\255]+", i + 1)
				if not name then
					failAt(i, "unrecognized token: %q", c)
				end
				local pos = named[c .. name]
				local first = not pos
				if first then
					pos = newParam(s)
					named[c .. name] = pos
				end
				addParam({ t = "param", v = name, s = s, e = i + #name, pos = pos }, first)
				i += 1 + #name
			else
				local three = string.sub(src, i, i + 2)
				local two = string.sub(src, i, i + 1)
				if OPS3[three] then
					table.insert(toks, { t = "op", v = three, s = i, e = i + 2 })
					i += 3
				elseif OPS2[two] then
					table.insert(toks, { t = "op", v = two, s = i, e = i + 1 })
					i += 2
				elseif OPS1[c] then
					table.insert(toks, { t = "op", v = c, s = i, e = i })
					i += 1
				else
					failAt(i, "unrecognized token: %q", c)
				end
			end
		end
		table.insert(toks, { t = "eof", v = "", s = n + 1, e = n + 1 })
		return toks
	end

	------------------------------------------------------------------------------
	-- Parser

	local P = {}
	P.__index = P

	-- How deep expressions may nest: parentheses, function calls, CASE, CAST, and NOT and the
	-- unary operators each hold one more level. Deeper fails, so the parser doesn't recurse far.
	-- The steps after it walk the tree, whose height LIMITS.depth bounds (node below).
	local MAX_DEPTH = 256

	-- ck, the statement's clock or nil: parsing counts against its time limit.
	-- Nodes made by the statement being parsed; parsing never yields, so one count serves.
	local nodeCount = 0

	local function newParser(src: string, ck)
		nodeCount = 0
		return setmetatable({
			src = src,
			toks = tokenize(src, ck),
			i = 1,
			ck = ck,
			depth = 0,
			subDepth = 0,
			subqs = 0,
		}, P)
	end

	local function tooDeep()
		fail("expression nested too deeply: the most is %d levels", MAX_DEPTH)
	end

	function P:peek(k: number?)
		return self.toks[self.i + (k or 0)]
	end

	function P:next()
		local t = self.toks[self.i]
		self.i += 1
		return t
	end

	function P:near()
		local t = self:peek()
		if t.t == "eof" then
			return "incomplete input"
		end
		return string.format('near "%s": syntax error', string.sub(self.src, t.s, t.e))
	end

	-- Fails at the next token: near its text, or for the end of the text "incomplete input".
	function P:syntaxError()
		failAt(self:peek().s, "%s", self:near())
	end

	-- Fails at the next token with a message of its own.
	function P:failHere(msg: string, ...)
		failAt(self:peek().s, msg, ...)
	end

	function P:isKw(k: string, off: number?)
		local t = self:peek(off)
		return t.t == "kw" and t.v == k
	end

	-- Whether the next token (or the one off after it) is this word, which isn't a keyword (k in
	-- capitals).
	function P:isWord(k: string, off: number?): boolean
		local t = self:peek(off)
		return t.t == "id" and not t.quoted and string.upper(t.v) == k
	end

	-- Whether a WITH clause starts here: WITH, then a name or RECURSIVE.
	function P:isWith(): boolean
		return self:isWord("WITH") and self:peek(1).t == "id"
	end

	-- Whether a SELECT starts here, with or without a WITH clause.
	function P:isSelect(): boolean
		return self:isKw("SELECT") or self:isWith()
	end

	function P:acceptKw(k: string)
		if self:isKw(k) then
			self.i += 1
			return true
		end
		return false
	end

	function P:expectKw(k: string)
		if not self:acceptKw(k) then
			self:syntaxError()
		end
	end

	function P:isOp(o: string, off: number?)
		local t = self:peek(off)
		return t.t == "op" and t.v == o
	end

	function P:acceptOp(o: string)
		if self:isOp(o) then
			self.i += 1
			return true
		end
		return false
	end

	function P:expectOp(o: string)
		if not self:acceptOp(o) then
			self:syntaxError()
		end
	end

	-- An identifier; some keywords are allowed as names when quoted only.
	function P:name(): string
		local t = self:peek()
		if t.t == "id" then
			self.i += 1
			return t.v
		end
		if
			t.t == "kw"
			and (
				t.v == "KEY"
				or t.v == "REPLACE"
				or t.v == "DO"
				or t.v == "NOTHING"
				or t.v == "CONFLICT"
				or t.v == "STRICT"
			)
		then
			self.i += 1
			return t.v
		end
		self:syntaxError()
	end

	-- A node of an expression tree. h is its height: one more than its tallest child's, where
	-- fields.kids is the tallest of the children other than a and b.
	local function node(k: string, s: number, e: number, fields)
		local n = nodeCount + 1
		nodeCount = n
		if n > LIMITS.nodes then
			fail("statement too large: it has more than %d terms and operators", LIMITS.nodes)
		end
		local a, b, kids = fields.a, fields.b, fields.kids
		local h = if a then a.h else 0
		if b and b.h > h then
			h = b.h
		end
		if kids and kids > h then
			h = kids
		end
		h += 1
		if h > LIMITS.depth then
			fail("Expression tree is too large (maximum depth %d)", LIMITS.depth)
		end
		fields.k, fields.s, fields.e, fields.h = k, s, e, h
		return fields
	end

	-- The height of the tallest node in a list, at least h.
	function P.tallest(list, h: number): number
		for _, x in list do
			if x and x.h > h then
				h = x.h
			end
		end
		return h
	end

	function P:expr()
		local d = self.depth + 1
		if d > MAX_DEPTH then
			tooDeep()
		end
		self.depth = d
		local a = self:orExpr()
		self.depth = d - 1
		return a
	end

	function P:orExpr()
		local a = self:andExpr()
		while self:isKw("OR") do
			self:next()
			local b = self:andExpr()
			a = node("or", a.s, b.e, { a = a, b = b })
		end
		return a
	end

	function P:andExpr()
		local a = self:notExpr()
		while self:isKw("AND") do
			self:next()
			local b = self:notExpr()
			a = node("and", a.s, b.e, { a = a, b = b })
		end
		return a
	end

	function P:notExpr()
		if self:isKw("NOT") then
			local t = self:next()
			local d = self.depth + 1
			if d > MAX_DEPTH then
				tooDeep()
			end
			self.depth = d
			local a = self:notExpr()
			self.depth = d - 1
			return node("not", t.s, a.e, { a = a })
		end
		return self:equality()
	end

	function P:equality()
		local a = self:comparison()
		while true do
			local t = self:peek()
			if t.t == "op" and (t.v == "=" or t.v == "==" or t.v == "!=" or t.v == "<>") then
				self:next()
				local b = self:comparison()
				a = node("cmp", a.s, b.e, {
					op = if t.v == "==" then "=" elseif t.v == "<>" then "!=" else t.v,
					a = a,
					b = b,
				})
			elseif self:isKw("IS") then
				self:next()
				local neg = self:acceptKw("NOT")
				if self:acceptKw("DISTINCT") then
					self:expectKw("FROM")
					neg = not neg
				end
				local b = self:comparison()
				local right = b
				while right.k == "paren" or right.k == "collate" do
					right = right.a
				end
				-- truth: x IS TRUE and x IS FALSE ask for the truth of x
				local truth = if right.k == "lit" and right.bool then right.v == I1 else nil
				a = node("is", a.s, b.e, { neg = neg, a = a, b = b, truth = truth })
			elseif self:isKw("ISNULL") or self:isKw("NOTNULL") then
				local tk = self:next()
				a = node("isnull", a.s, tk.e, { neg = tk.v == "NOTNULL", a = a })
			elseif self:isKw("NOT") and self:isKw("NULL", 1) then
				self:next()
				local tk = self:next()
				a = node("isnull", a.s, tk.e, { neg = true, a = a })
			elseif self:isKw("IN") or (self:isKw("NOT") and self:isKw("IN", 1)) then
				local neg = self:acceptKw("NOT")
				self:next()
				self:expectOp("(")
				local list = {}
				if self:isSelect() then
					local sel = self:subSelect()
					local close = self:peek()
					self:expectOp(")")
					a = node("insel", a.s, close.e, { neg = neg, a = a, sel = sel, kids = sel.h })
					continue
				end
				if not self:isOp(")") then
					repeat
						table.insert(list, self:expr())
					until not self:acceptOp(",")
				end
				local close = self:peek()
				self:expectOp(")")
				local only = list[1]
				while only and only.k == "paren" do
					only = only.a
				end
				if #list == 1 and only.k == "subq" then
					-- as SQLite, x IN ((SELECT ...)) is x IN (SELECT ...)
					local sel = only.sel
					a = node("insel", a.s, close.e, { neg = neg, a = a, sel = sel, kids = sel.h })
					continue
				end
				a = node(
					"in",
					a.s,
					close.e,
					{ neg = neg, a = a, list = list, kids = P.tallest(list, 0) }
				)
			elseif self:isKw("BETWEEN") or (self:isKw("NOT") and self:isKw("BETWEEN", 1)) then
				local neg = self:acceptKw("NOT")
				self:next()
				local lo = self:comparison()
				self:expectKw("AND")
				local hi = self:comparison()
				a = node(
					"between",
					a.s,
					hi.e,
					{ neg = neg, a = a, lo = lo, hi = hi, kids = math.max(lo.h, hi.h) }
				)
			elseif
				self:isKw("LIKE")
				or (self:isKw("NOT") and self:isKw("LIKE", 1))
				or self:isKw("GLOB")
				or (self:isKw("NOT") and self:isKw("GLOB", 1))
			then
				local neg = self:acceptKw("NOT")
				local which = self:next().v
				local pat = self:comparison()
				local escE, e = nil, pat.e
				if self:acceptKw("ESCAPE") then
					escE = self:comparison()
					e = escE.e
				end
				a = node("like", a.s, e, {
					neg = neg,
					a = a,
					pat = pat,
					esc = escE,
					glob = which == "GLOB",
					kids = P.tallest({ pat, escE or false }, 0),
				})
			elseif self:isKw("REGEXP") or (self:isKw("NOT") and self:isKw("REGEXP", 1)) then
				local neg = self:acceptKw("NOT")
				self:next()
				local pat = self:comparison()
				a = node("regexp", a.s, pat.e, { neg = neg, a = a, pat = pat, kids = pat.h })
			else
				return a
			end
		end
	end

	function P:comparison()
		local a = self:bitwise()
		while true do
			local t = self:peek()
			if t.t == "op" and (t.v == "<" or t.v == "<=" or t.v == ">" or t.v == ">=") then
				self:next()
				local b = self:bitwise()
				a = node("cmp", a.s, b.e, { op = t.v, a = a, b = b })
			else
				return a
			end
		end
	end

	function P:bitwise()
		local a = self:additive()
		while true do
			local t = self:peek()
			if t.t == "op" and (t.v == "<<" or t.v == ">>" or t.v == "&" or t.v == "|") then
				self:next()
				local b = self:additive()
				a = node("bin", a.s, b.e, { op = t.v, a = a, b = b })
			else
				return a
			end
		end
	end

	function P:additive()
		local a = self:multiplicative()
		while true do
			local t = self:peek()
			if t.t == "op" and (t.v == "+" or t.v == "-") then
				self:next()
				local b = self:multiplicative()
				a = node("bin", a.s, b.e, { op = t.v, a = a, b = b })
			else
				return a
			end
		end
	end

	function P:multiplicative()
		local a = self:concat()
		while true do
			local t = self:peek()
			if t.t == "op" and (t.v == "*" or t.v == "/" or t.v == "%") then
				self:next()
				local b = self:concat()
				a = node("bin", a.s, b.e, { op = t.v, a = a, b = b })
			else
				return a
			end
		end
	end

	function P:concat()
		local a = self:unary()
		while self:isOp("||") or self:isOp("->") or self:isOp("->>") do
			local op = self:next().v
			local b = self:unary()
			a = node("bin", a.s, b.e, { op = op, a = a, b = b })
		end
		return a
	end

	function P:unary()
		-- NOT where an operand starts, as SQLite reads it: it takes what follows up to the next
		-- AND or OR, so 1 + NOT 0 = 0 is 1 + (NOT (0 = 0))
		if self:isKw("NOT") then
			return self:notExpr()
		end
		local t = self:peek()
		if t.t == "op" and (t.v == "-" or t.v == "+" or t.v == "~") then
			self:next()
			local d = self.depth + 1
			if d > MAX_DEPTH then
				tooDeep()
			end
			self.depth = d
			local a = self:unary()
			self.depth = d - 1
			if t.v == "-" then
				-- as SQLite, -9223372036854775808 is an integer (also with spaces or parentheses)
				-- and the negative of the hex literal 0x8000000000000000 is an error
				local inner = a
				while inner.k == "paren" do
					inner = inner.a
				end
				if inner.k == "lit" and inner.big == "9223372036854775808" then
					return node("lit", t.s, a.e, { v = INT_MIN })
				elseif inner.k == "lit" and inner.hex and inner.v == INT_MIN then
					failAt(t.s, "hex literal too big: -%s", string.sub(self.src, inner.s, inner.e))
				end
			end
			if
				t.v == "-"
				and a.k == "lit"
				and not a.bool
				and (isInt(a.v) or type(a.v) == "number")
				and a.s == t.e + 1
			then
				return node("lit", t.s, a.e, { v = -a.v })
			end
			return node("un", t.s, a.e, { op = t.v, a = a })
		end
		return self:postfix()
	end

	function P:postfix()
		local a = self:primary()
		while self:isKw("COLLATE") do
			self:next()
			local t = self:peek()
			local name = string.upper(self:name())
			if name == "NOCASE" or name == "RTRIM" then
				failAt(
					t.s,
					"COLLATE %s is not supported: compare lower(x) or rtrim(x) instead",
					name
				)
			elseif name ~= "BINARY" then
				failAt(t.s, "no such collation sequence: %s", name)
			end
			a = node("collate", a.s, t.e, { a = a, coll = name })
		end
		return a
	end

	function P:typeName()
		local t = self:peek()
		local name = string.upper(self:name())
		local ty = TYPE_NAMES[name]
		if not ty then
			failAt(t.s, "unknown datatype for column: %q", name)
		end
		-- sizes such as VARCHAR(20) are not supported; INTEGER(n) neither
		if self:isOp("(") then
			self:syntaxError()
		end
		return ty, t
	end

	local CURRENT_WORDS = { current_date = true, current_time = true, current_timestamp = true }

	function P:primary()
		-- a term counts 8 units against the clock, about the work of 8 tokens; the deadline is
		-- checked each time the count passes a multiple of 256
		local ck = self.ck
		if ck then
			local n = ck.n + 8
			ck.n = n
			if n % 256 < 8 and os.clock() > ck.deadline then
				overTime(ck)
			end
		end
		local t = self:peek()
		if t.t == "num" then
			self:next()
			return node("lit", t.s, t.e, { v = t.v, big = t.big, hex = t.hex })
		elseif t.t == "str" then
			self:next()
			return node("lit", t.s, t.e, { v = t.v })
		elseif t.t == "param" then
			self:next()
			return node("param", t.s, t.e, { name = t.v, pos = t.pos })
		elseif t.t == "op" and t.v == "(" then
			self:next()
			if self:isSelect() then
				local sel = self:subSelect()
				local close = self:peek()
				self:expectOp(")")
				return node("subq", t.s, close.e, { sel = sel, kids = sel.h })
			end
			local a = self:expr()
			if self:isOp(",") then
				failAt(t.s, "row values are not supported")
			end
			local close = self:peek()
			self:expectOp(")")
			return node("paren", t.s, close.e, { a = a })
		elseif t.t == "kw" then
			if t.v == "NULL" then
				self:next()
				return node("lit", t.s, t.e, { v = NULL })
			elseif t.v == "TRUE" or t.v == "FALSE" then
				self:next()
				-- bool: a constant, never a result column's number in ORDER BY or GROUP BY
				return node("lit", t.s, t.e, { v = if t.v == "TRUE" then I1 else I0, bool = true })
			elseif t.v == "CASE" then
				self:next()
				local base
				if not self:isKw("WHEN") then
					base = self:expr()
				end
				local whens = {}
				while self:acceptKw("WHEN") do
					local w = self:expr()
					self:expectKw("THEN")
					local th = self:expr()
					table.insert(whens, { w, th })
				end
				if #whens == 0 then
					self:syntaxError()
				end
				local els
				if self:acceptKw("ELSE") then
					els = self:expr()
				end
				local close = self:peek()
				self:expectKw("END")
				local kids = P.tallest({ base or false, els or false }, 0)
				for _, w in whens do
					kids = P.tallest(w, kids)
				end
				return node(
					"case",
					t.s,
					close.e,
					{ base = base, whens = whens, els = els, kids = kids }
				)
			elseif t.v == "CAST" then
				self:next()
				self:expectOp("(")
				local a = self:expr()
				self:expectKw("AS")
				local ty = self:typeName()
				local close = self:peek()
				self:expectOp(")")
				return node("cast", t.s, close.e, { a = a, type = ty })
			elseif t.v == "EXISTS" then
				self:next()
				self:expectOp("(")
				if not self:isSelect() then
					self:syntaxError()
				end
				local sel = self:subSelect()
				local close = self:peek()
				self:expectOp(")")
				return node("exists", t.s, close.e, { sel = sel, kids = sel.h })
			elseif t.v == "REPLACE" or t.v == "LIKE" or t.v == "GLOB" then
				-- function names that are keywords
				if self:peek(1).t == "op" and self:peek(1).v == "(" then
					self:next()
					return self:call(t, string.lower(t.v))
				end
			end
			self:syntaxError()
		elseif t.t == "id" then
			self:next()
			if self:isOp("(") and not t.quoted then
				return self:call(t, string.lower(t.v))
			end
			if not t.quoted and CURRENT_WORDS[string.lower(t.v)] and not self:isOp(".") then
				-- CURRENT_DATE, CURRENT_TIME, and CURRENT_TIMESTAMP: calls with no arguments
				return node("call", t.s, t.e, {
					name = string.lower(t.v),
					args = {},
					star = false,
					distinct = false,
					kids = 0,
				})
			end
			if self:isOp(".") then
				self:next()
				local c = self:peek()
				if c.t == "op" and c.v == "*" then
					self:next()
					return node("star", t.s, c.e, { tbl = t.v })
				end
				local col = self:name()
				-- te: where the table's name ends; cs: where the column's starts
				return node(
					"col",
					t.s,
					self:peek(-1).e,
					{ tbl = t.v, name = col, te = t.e, cs = c.s }
				)
			end
			return node("col", t.s, t.e, { name = t.v })
		end
		self:syntaxError()
	end

	function P:call(t, name: string)
		self:expectOp("(")
		local args, star, distinct = {}, false, false
		if self:isOp("*") then
			self:next()
			star = true
		elseif not self:isOp(")") then
			distinct = self:acceptKw("DISTINCT")
			repeat
				if #args >= LIMITS.args then
					failAt(t.s, "too many arguments on function %s", name)
				end
				table.insert(args, self:expr())
			until not self:acceptOp(",")
		end
		local close = self:peek()
		self:expectOp(")")
		-- either word is a name for the column when nothing that belongs to it follows
		if
			(self:isWord("OVER") and (self:isOp("(", 1) or self:peek(1).t == "id"))
			or (self:isWord("FILTER") and self:isOp("(", 1))
		then
			self:failHere("window functions are not supported")
		end
		return node("call", t.s, close.e, {
			name = name,
			-- the name as written, for messages, when that isn't name
			written = if t.v ~= name then t.v else nil,
			args = args,
			star = star,
			distinct = distinct,
			kids = P.tallest(args, 0),
		})
	end

	-- SELECT ---------------------------------------------------------------------

	function P.addSource(st, src)
		if #st.from >= LIMITS.sources then
			fail("too many tables in one SELECT: the most is %d, joins included", LIMITS.sources)
		end
		table.insert(st.from, src)
	end

	-- The result columns of a SELECT or RETURNING: { star, tbl } or { e, alias, text }.
	function P:resultColumns()
		local cols = {}
		repeat
			local t = self:peek()
			if t.t == "op" and t.v == "*" then
				self:next()
				table.insert(cols, { star = true, at = t.s })
			else
				local e = self:expr()
				if e.k == "star" then
					table.insert(cols, { star = true, tbl = e.tbl, at = e.s })
				else
					local alias
					if self:acceptKw("AS") then
						-- as in SQLite, a string literal names a column too
						alias = if self:peek().t == "str" then self:next().v else self:name()
					elseif self:peek().t == "id" and not self:isWord("RETURNING") then
						-- RETURNING ends the SELECT of an INSERT
						alias = self:name()
					elseif self:peek().t == "str" then
						alias = self:next().v
					end
					table.insert(
						cols,
						{ e = e, alias = alias, text = string.sub(self.src, e.s, e.e) }
					)
				end
			end
		until not self:acceptOp(",")
		return cols
	end

	-- A SELECT inside an expression, FROM, or WITH, compound selects included.
	function P:subSelect()
		local d = self.subDepth + 1
		if d > LIMITS.subqueries then
			fail("subqueries nested too deeply: the most is %d levels", LIMITS.subqueries)
		end
		self.subDepth = d
		self.subqs += 1
		local sel = self:selectStmt()
		self.subDepth = d - 1
		return sel
	end

	local function isCompoundOp(self): boolean
		return self:isKw("UNION") or self:isKw("EXCEPT") or self:isKw("INTERSECT")
	end

	-- A compound select of parts[from..to] (ops[i] joins parts[i] to the ones before it), with
	-- no ORDER BY or LIMIT of its own.
	local function compoundOf(parts, ops, from: number, to: number)
		local st = { k = "select", compound = true, parts = {}, ops = {}, order = {} }
		local h = 0
		for i = from, to do
			table.insert(st.parts, parts[i])
			table.insert(st.ops, if i == from then false else ops[i])
			h = math.max(h, parts[i].h)
		end
		st.h = h
		return st
	end

	-- The body of a WITH table: a SELECT, or a recursive one, "initial UNION [ALL] recursive",
	-- where each recursive SELECT reads the table once in its FROM. As in SQLite, the recursive
	-- SELECTs are the last ones, joined by the same operator, UNION ALL or UNION, and the
	-- SELECTs before them make the initial rows. ORDER BY, LIMIT, and OFFSET after it belong
	-- to the whole table.
	function P:withBody(name: string)
		local body = self:subSelect()
		if not body.compound then
			return { sel = body }
		end
		local parts, ops = body.parts, body.ops
		local lastOp = ops[#ops]
		local first = nil
		if lastOp == "UNION" or lastOp == "UNION ALL" then
			local lname = string.lower(name)
			for i = #parts, 2, -1 do
				if ops[i] ~= lastOp then
					break
				end
				local refs = 0
				for _, f in parts[i].from do
					if f.table and string.lower(f.table) == lname then
						refs += 1
					end
				end
				if refs > 1 then
					fail("multiple references to recursive table: %s", name)
				elseif refs == 0 then
					break
				end
				first = i
			end
		end
		if not first then
			return { sel = body }
		end
		local init = if first == 2 then parts[1] else compoundOf(parts, ops, 1, first - 1)
		-- a WITH clause of the body is seen by the initial SELECTs
		if body.with then
			init.with = body.with
		end
		local recs = table.move(parts, first, #parts, 1, {})
		return {
			sel = init,
			recs = recs,
			distinct = lastOp == "UNION",
			order = body.order,
			limit = body.limit,
			offset = body.offset,
		}
	end

	-- WITH [RECURSIVE] name [(columns)] AS [[NOT] MATERIALIZED] (select), ...: the tables as
	-- { list, byName } (by lowercase name), each { name, cols, sel, recs, distinct, order,
	-- limit, offset }.
	function P:withClause()
		self:next()
		if self:isWord("RECURSIVE") then
			self:next()
		end
		local list, byName = {}, {}
		repeat
			local at = self:peek().s
			local name = self:name()
			local lname = string.lower(name)
			if byName[lname] then
				failAt(at, "duplicate WITH table name: %s", name)
			end
			local cols
			if self:acceptOp("(") then
				cols = {}
				repeat
					table.insert(cols, self:name())
				until not self:acceptOp(",")
				self:expectOp(")")
			end
			self:expectKw("AS")
			if self:acceptKw("NOT") then
				if not self:isWord("MATERIALIZED") then
					self:syntaxError()
				end
				self:next()
			elseif self:isWord("MATERIALIZED") then
				self:next()
			end
			self:expectOp("(")
			if not self:isSelect() then
				self:syntaxError()
			end
			local body = self:withBody(name)
			self:expectOp(")")
			body.name, body.cols = name, cols
			byName[lname] = body
			table.insert(list, body)
		until not self:acceptOp(",")
		return { list = list, byName = byName }
	end

	-- The tallest of h and the trees of a WITH clause's tables.
	local function withHeight(with, h: number): number
		for _, w in with.list do
			h = math.max(h, w.sel.h)
			for _, r in w.recs or {} do
				h = math.max(h, r.h)
			end
		end
		return h
	end

	local function checkHeight(h: number): number
		if h > LIMITS.depth then
			fail("Expression tree is too large (maximum depth %d)", LIMITS.depth)
		end
		return h
	end

	-- The tallest of h and the trees of st's ORDER BY, LIMIT, and OFFSET.
	local function orderHeight(st, h: number): number
		for _, o in st.order do
			if o.e.h > h then
				h = o.e.h
			end
		end
		if st.limit and st.limit.h > h then
			h = st.limit.h
		end
		if st.offset and st.offset.h > h then
			h = st.offset.h
		end
		return h
	end

	-- The height of a SELECT: its tallest expression, subqueries in FROM included, so that the
	-- trees of a statement and all its subqueries together stay within LIMITS.depth.
	local function selectHeight(st): number
		local h = 0
		for _, c in st.cols do
			if c.e and c.e.h > h then
				h = c.e.h
			end
		end
		local parts = { st.where or false, st.having or false }
		for _, x in parts do
			if x and x.h > h then
				h = x.h
			end
		end
		h = P.tallest(st.group or {}, h)
		h = orderHeight(st, h)
		for _, f in st.from do
			if f.on and f.on.h > h then
				h = f.on.h
			end
			if f.sel and f.sel.h > h then
				h = f.sel.h
			end
		end
		if st.with then
			h = withHeight(st.with, h)
		end
		return checkHeight(h)
	end

	-- ORDER BY and LIMIT ... [OFFSET ...], when they come next, into st.
	function P:orderLimit(st)
		if self:acceptKw("ORDER") then
			self:expectKw("BY")
			repeat
				local e = self:expr()
				local desc = false
				if self:acceptKw("DESC") then
					desc = true
				else
					self:acceptKw("ASC")
				end
				local nulls
				if self:peek().t == "id" and string.upper(self:peek().v) == "NULLS" then
					self:next()
					nulls = if self:isWord("FIRST")
						then "first"
						elseif self:isWord("LAST") then "last"
						else self:syntaxError()
					self:next()
				end
				table.insert(st.order, { e = e, desc = desc, nulls = nulls })
			until not self:acceptOp(",")
		end
		if self:acceptKw("LIMIT") then
			st.limit = self:expr()
			if self:acceptKw("OFFSET") then
				st.offset = self:expr()
			elseif self:acceptOp(",") then
				st.offset = st.limit
				st.limit = self:expr()
			end
		end
	end

	-- One SELECT, up to its HAVING.
	function P:selectCore()
		local st = { k = "select", cols = {}, from = {}, order = {} }
		self:expectKw("SELECT")
		if self:acceptKw("DISTINCT") then
			st.distinct = true
		else
			self:acceptKw("ALL")
		end
		st.cols = self:resultColumns()
		if self:acceptKw("FROM") then
			self:fromClause(st)
		end
		if self:acceptKw("WHERE") then
			st.where = self:expr()
		end
		if self:acceptKw("GROUP") then
			self:expectKw("BY")
			st.group = {}
			repeat
				table.insert(st.group, self:expr())
			until not self:acceptOp(",")
		end
		if self:acceptKw("HAVING") then
			st.having = self:expr()
		end
		return st
	end

	-- A SELECT, or a compound select: SELECTs joined by UNION, UNION ALL, INTERSECT, and
	-- EXCEPT, { compound = true, parts, ops, order, limit, offset }, where ops[i] joins parts[i]
	-- to the ones before it and ORDER BY, LIMIT, and OFFSET are the whole result's. with: a
	-- WITH clause parsed before the statement started (see statement).
	function P:selectStmt(with)
		if not with and self:isWith() then
			with = self:withClause()
		end
		local st = self:selectCore()
		self:orderLimit(st)
		if not isCompoundOp(self) then
			st.with = with
			st.h = selectHeight(st)
			return st
		end
		local parts, ops = { st }, { false }
		while isCompoundOp(self) do
			local op = self:next().v
			if op == "UNION" and self:acceptKw("ALL") then
				op = "UNION ALL"
			end
			if #parts >= LIMITS.compound then
				fail("too many terms in compound SELECT")
			end
			local part = self:selectCore()
			self:orderLimit(part)
			table.insert(parts, part)
			table.insert(ops, op)
		end
		-- as SQLite reports it: the last SELECT before the end that has ORDER BY or LIMIT
		for i = #parts - 1, 1, -1 do
			local p = parts[i]
			if #p.order > 0 or p.limit then
				fail(
					"%s clause should come after %s not before",
					if #p.order > 0 then "ORDER BY" else "LIMIT",
					ops[i + 1]
				)
			end
		end
		local last = parts[#parts]
		local order, limit, offset = last.order, last.limit, last.offset
		last.order, last.limit, last.offset = {}, nil, nil
		for _, p in parts do
			p.h = selectHeight(p)
		end
		local cst = compoundOf(parts, ops, 1, #parts)
		cst.order, cst.limit, cst.offset, cst.with = order, limit, offset, with
		local h = orderHeight(cst, cst.h)
		if with then
			h = withHeight(with, h)
		end
		cst.h = checkHeight(h)
		return cst
	end

	-- The tables after FROM, with their joins, into st.from.
	function P:fromClause(st)
		local first = true
		repeat
			local join = if first then "first" else "cross"
			local src = self:source(join)
			P.addSource(st, src)
			first = false
			while true do
				local kind
				if self:acceptKw("JOIN") then
					kind = "inner"
				elseif self:isKw("INNER") then
					self:next()
					self:expectKw("JOIN")
					kind = "inner"
				elseif self:isKw("CROSS") then
					self:next()
					self:expectKw("JOIN")
					kind = "cross"
				elseif self:isKw("LEFT") then
					self:next()
					self:acceptKw("OUTER")
					self:expectKw("JOIN")
					kind = "left"
				elseif self:isKw("RIGHT") or self:isWord("FULL") then
					self:failHere("RIGHT and FULL joins are not supported")
				else
					break
				end
				local s = self:source(kind)
				if self:acceptKw("ON") then
					s.on = self:expr()
				elseif self:acceptKw("USING") then
					failAt(self:peek(-1).s, "JOIN ... USING is not supported; use ON")
				end
				P.addSource(st, s)
			end
		until not self:acceptOp(",")
	end

	function P:source(join: string)
		local name, sel
		local at = self:peek().s
		if self:isOp("(") then
			self:next()
			if not self:isSelect() then
				self:failHere("only a SELECT can be in parentheses in FROM")
			end
			sel = self:subSelect()
			self:expectOp(")")
		else
			name = self:name()
		end
		local alias
		if self:acceptKw("AS") then
			alias = self:name()
		elseif
			self:peek().t == "id"
			and not self:isWord("FULL")
			and not self:isWord("RETURNING")
		then
			-- RETURNING ends the FROM tables of an UPDATE or an INSERT's SELECT
			-- NATURAL and FULL aren't keywords, so "t NATURAL JOIN u" and "t FULL JOIN u" would
			-- otherwise read as joins of t, given that name, and u
			local natural = self:isWord("NATURAL")
			local aliasAt = self:peek().s
			alias = self:name()
			if
				natural
				and (
					self:isKw("JOIN")
					or self:isKw("LEFT")
					or self:isKw("INNER")
					or self:isKw("CROSS")
					or self:isKw("OUTER")
					or self:isKw("RIGHT")
					or self:isWord("FULL")
				)
			then
				failAt(aliasAt, "NATURAL joins are not supported; use JOIN ... ON")
			end
		end
		return { table = name, sel = sel, alias = alias, join = join, at = at }
	end

	-- other statements ----------------------------------------------------------------------

	function P:literalValue()
		local neg = false
		if self:acceptOp("-") then
			neg = true
		elseif self:acceptOp("+") then
		end
		local t = self:peek()
		if t.t == "num" then
			self:next()
			if neg then
				return -t.v
			end
			return t.v
		elseif not neg and t.t == "str" then
			self:next()
			return t.v
		elseif not neg and t.t == "kw" and (t.v == "NULL" or t.v == "TRUE" or t.v == "FALSE") then
			self:next()
			return if t.v == "NULL" then NULL elseif t.v == "TRUE" then I1 else I0
		end
		self:syntaxError()
	end

	local AUTOINCREMENT_ONLY = "AUTOINCREMENT is only allowed on an INTEGER PRIMARY KEY"

	-- Whether expression n reads a column, a parameter, or a subquery, which a default can't.
	local function notConstant(n): boolean
		local k = n.k
		if
			k == "col"
			or k == "param"
			or k == "star"
			or k == "subq"
			or k == "exists"
			or k == "insel"
		then
			return true
		end
		for _, v in n do
			if type(v) == "table" and notConstant(v) then
				return true
			end
		end
		return false
	end

	-- The columns expression n reads by name, as its "col" nodes in the order they are written.
	local function columnRefs(n)
		local out = {}
		local function visit(x)
			if x.k == "col" then
				table.insert(out, x)
				return
			end
			for _, v in x do
				if type(v) == "table" then
					visit(v)
				end
			end
		end
		visit(n)
		table.sort(out, function(a, b)
			return a.s < b.s
		end)
		return out
	end

	-- CONSTRAINT and a name, when they come next. As in SQLite, the name is that of the
	-- constraints after it up to the next column or the comma after a table constraint, a
	-- string literal can be one, and nothing has to follow it.
	function P:constraintName(): boolean
		if not self:isWord("CONSTRAINT") then
			return false
		end
		self:next()
		self.constraint = if self:peek().t == "str" then self:next().v else self:name()
		return true
	end

	-- CHECK (expression), when it comes next: { name, sql, e }, where sql is the text between
	-- the parentheses.
	function P:checkConstraint()
		if not self:isWord("CHECK") then
			return nil
		end
		self:next()
		local open = self:peek()
		self:expectOp("(")
		local e = self:expr()
		local close = self:peek()
		self:expectOp(")")
		local sql = Helpers.trim(string.sub(self.src, open.e + 1, close.s - 1))
		return { name = self.constraint, sql = sql, e = e }
	end

	-- What to do with the rows that point at a row that goes away or changes its key: nil for
	-- NO ACTION, "restrict", "cascade", or for SET, "null" or "default". NO ACTION and RESTRICT
	-- both refuse it: NO ACTION once the statement is done, and RESTRICT at once.
	function P:foreignAction(): string?
		local action
		if self:isWord("NO") then
			self:next()
			if not self:isWord("ACTION") then
				self:syntaxError()
			end
		elseif self:isWord("RESTRICT") then
			action = "restrict"
		elseif self:isWord("CASCADE") then
			action = "cascade"
		elseif self:acceptKw("SET") then
			if self:isKw("NULL") then
				action = "null"
			elseif self:isKw("DEFAULT") then
				action = "default"
			else
				self:syntaxError()
			end
		else
			self:syntaxError()
		end
		self:next()
		return action
	end

	-- [NOT] DEFERRABLE and when the key is checked, when they come next. Every key is checked
	-- at the end of its statement, so only DEFERRABLE INITIALLY DEFERRED would change that.
	function P:deferrable(): boolean
		local at = self:peek().s
		local isNot = self:isKw("NOT")
		if not self:isWord("DEFERRABLE", if isNot then 1 else 0) then
			return false
		end
		if isNot then
			self:next()
		end
		self:next()
		if self:isWord("INITIALLY") then
			self:next()
			if self:isWord("DEFERRED") then
				if not isNot then
					failAt(at, "DEFERRABLE INITIALLY DEFERRED is not supported")
				end
			elseif not self:isWord("IMMEDIATE") then
				self:syntaxError()
			end
			self:next()
		end
		return true
	end

	-- REFERENCES and what follows it: { parent, to (the parent's columns, nil when none are
	-- named), toAt (where those are in the text), del, upd (see foreignAction) }.
	function P:references()
		self:next()
		local fk = { parent = self:name() }
		if self:isOp("(") then
			fk.to, fk.toAt = self:plainNames()
		end
		while true do
			if self:acceptKw("ON") then
				if self:acceptKw("DELETE") then
					fk.del = self:foreignAction()
				else
					self:expectKw("UPDATE")
					fk.upd = self:foreignAction()
				end
			elseif self:isWord("MATCH") then
				self:next()
				if not self:isWord("SIMPLE") then
					self:failHere("only MATCH SIMPLE is supported")
				end
				self:next()
			else
				return fk
			end
		end
	end

	-- Fails when a key has more columns than a table can; at is where each is in the text.
	local function checkKey(at)
		if #at > LIMITS.columns then
			failAt(
				at[LIMITS.columns + 1],
				"too many columns in a key: the most is %d",
				LIMITS.columns
			)
		end
	end

	-- A list of names in parentheses, and where each is in the text.
	function P:plainNames()
		self:expectOp("(")
		local list, at = {}, {}
		repeat
			table.insert(at, self:peek().s)
			table.insert(list, self:name())
		until not self:acceptOp(",")
		self:expectOp(")")
		checkKey(at)
		return list, at
	end

	function P:columnDef()
		self.constraint = nil
		local at = self:peek().s
		local col = { name = self:name(), at = at, checks = {}, fkeys = {} }
		local ty, tt = self:typeName()
		col.type = ty
		-- only the type name INTEGER makes a row id that AUTOINCREMENT can take, as in SQLite
		col.integerWord = string.upper(tt.v) == "INTEGER"
		while true do
			if self:acceptKw("PRIMARY") then
				self:expectKw("KEY")
				local desc = false
				if not self:acceptKw("ASC") then
					desc = self:acceptKw("DESC")
				end
				if self:isWord("AUTOINCREMENT") then
					local auto = self:next()
					if desc or not col.integerWord then
						failAt(auto.s, AUTOINCREMENT_ONLY)
					end
					col.autoinc = true
				end
				col.pk = true
			elseif self:deferrable() then
			elseif self:acceptKw("NOT") then
				self:expectKw("NULL")
				col.notnull = true
			elseif self:acceptKw("NULL") then
			elseif self:acceptKw("UNIQUE") then
				col.unique = true
			elseif self:acceptKw("DEFAULT") then
				if self:acceptOp("(") then
					local e = self:expr()
					if notConstant(e) then
						failAt(e.s, "default value of column [%s] is not constant", col.name)
					end
					self:expectOp(")")
					col.defaultExpr = e
				elseif
					self:peek().t == "id"
					and not self:peek().quoted
					and CURRENT_WORDS[string.lower(self:peek().v)]
				then
					col.defaultExpr = self:primary()
				else
					col.default = self:literalValue()
				end
				if col.defaultExpr then
					col.defaultText = string.sub(self.src, col.defaultExpr.s, col.defaultExpr.e)
				end
				col.hasDefault = true
			elseif self:isWord("REFERENCES") then
				local fk = self:references()
				if fk.to and #fk.to ~= 1 then
					failAt(
						fk.toAt[2],
						"foreign key on %s should reference only one column of table %s",
						col.name,
						fk.parent
					)
				end
				table.insert(col.fkeys, fk)
			elseif self:isKw("COLLATE") then
				self:failHere("COLLATE on columns is not supported")
			elseif not self:constraintName() then
				local check = self:checkConstraint()
				if not check then
					break
				end
				table.insert(col.checks, check)
			end
		end
		return col
	end

	-- A list of names in parentheses, each with ASC or DESC. With autoinc set (a table's
	-- PRIMARY KEY), a name can take AUTOINCREMENT. Returns the names, where each is in the text,
	-- and whether one has AUTOINCREMENT.
	function P:nameList(autoinc: boolean?)
		self:expectOp("(")
		local list, at = {}, {}
		local auto = false
		repeat
			table.insert(at, self:peek().s)
			table.insert(list, self:name())
			if not self:acceptKw("ASC") then
				self:acceptKw("DESC")
			end
			if autoinc and self:isWord("AUTOINCREMENT") then
				self:next()
				auto = true
			end
		until not self:acceptOp(",")
		self:expectOp(")")
		checkKey(at)
		return list, at, auto
	end

	-- A table constraint of CREATE TABLE st, when one comes next.
	function P:tableConstraint(st): boolean
		if self:acceptKw("PRIMARY") then
			self:expectKw("KEY")
			if st.pk then
				self:failHere("table %s has more than one primary key", st.name)
			end
			st.pk, st.pkAt, st.pkAutoinc = self:nameList(true)
			-- its place among the UNIQUE constraints
			st.pkPlace = #st.uniques + 1
			return true
		elseif self:acceptKw("UNIQUE") then
			local names, at = self:nameList()
			table.insert(st.uniques, names)
			table.insert(st.uniquesAt, at)
			return true
		elseif self:isWord("FOREIGN") then
			self:next()
			self:expectKw("KEY")
			local names, at = self:plainNames()
			if not self:isWord("REFERENCES") then
				self:syntaxError()
			end
			local fk = self:references()
			self:deferrable()
			fk.cols, fk.colsAt = names, at
			if fk.to and #fk.to ~= #names then
				failAt(
					fk.toAt[1],
					"number of columns in foreign key does not match the number of columns in "
						.. "the referenced table"
				)
			end
			table.insert(st.fkeys, fk)
			return true
		elseif self:constraintName() then
			return true
		end
		local check = self:checkConstraint()
		if check then
			table.insert(st.checks, check)
		end
		return check ~= nil
	end

	function P:createStmt()
		self:expectKw("CREATE")
		local unique = self:acceptKw("UNIQUE")
		if self:acceptKw("INDEX") then
			local st = { k = "createIndex", unique = unique }
			if self:acceptKw("IF") then
				self:expectKw("NOT")
				self:expectKw("EXISTS")
				st.ifNotExists = true
			end
			st.nameAt = self:peek().s
			st.name = self:name()
			self:expectKw("ON")
			st.tableAt = self:peek().s
			st.table = self:name()
			st.cols, st.colsAt = self:nameList()
			if self:isKw("WHERE") then
				self:failHere("partial indexes are not supported")
			end
			return st
		end
		if unique then
			self:syntaxError()
		end
		if
			self:peek().t == "id"
			and (
				string.upper(self:peek().v) == "TEMP"
				or string.upper(self:peek().v) == "TEMPORARY"
				or string.upper(self:peek().v) == "VIEW"
			)
		then
			self:failHere("%s is not supported", string.upper(self:peek().v))
		end
		if self:peek().t == "id" and string.upper(self:peek().v) == "TRIGGER" then
			self:failHere(
				"CREATE TRIGGER is not supported:\n"
					.. "use a SQL Trigger gate, or table:onChange in Lua"
			)
		end
		self:expectKw("TABLE")
		local st = { k = "createTable", cols = {}, uniques = {}, uniquesAt = {}, checks = {} }
		st.fkeys = {}
		if self:acceptKw("IF") then
			self:expectKw("NOT")
			self:expectKw("EXISTS")
			st.ifNotExists = true
		end
		st.nameAt = self:peek().s
		st.name = self:name()
		if self:acceptKw("AS") then
			if not self:isSelect() then
				self:syntaxError()
			end
			st.as = self:selectStmt()
			return st
		end
		self:expectOp("(")
		repeat
			if self:tableConstraint(st) then
				-- as in SQLite, the comma between table constraints can be left out
				while self:tableConstraint(st) do
				end
				self.constraint = nil
			else
				table.insert(st.cols, self:columnDef())
			end
		until not self:acceptOp(",")
		self:expectOp(")")
		while self:acceptKw("STRICT") or self:acceptKw("WITHOUT") do
			if self:peek(-1).v == "WITHOUT" then
				failAt(self:peek(-1).s, "WITHOUT ROWID tables are not supported")
			end
			self:acceptOp(",")
		end
		return st
	end

	function P:dropStmt()
		self:expectKw("DROP")
		local st
		if self:acceptKw("TABLE") then
			st = { k = "dropTable" }
		elseif self:acceptKw("INDEX") then
			st = { k = "dropIndex" }
		else
			self:syntaxError()
		end
		if self:acceptKw("IF") then
			self:expectKw("EXISTS")
			st.ifExists = true
		end
		st.nameAt = self:peek().s
		st.name = self:name()
		return st
	end

	local OR_ACTIONS = { IGNORE = true, REPLACE = true, ABORT = true, FAIL = true, ROLLBACK = true }

	-- What comes after INSERT OR and UPDATE OR, in lowercase.
	function P:orAction(): string
		local t = self:peek()
		local w = if t.t == "kw" or t.t == "id" then string.upper(t.v) else ""
		if not OR_ACTIONS[w] then
			self:syntaxError()
		end
		self:next()
		return string.lower(w)
	end

	function P:insertStmt()
		local st = { k = "insert" }
		if self:acceptKw("REPLACE") then
			st.orAction = "replace"
		else
			self:expectKw("INSERT")
			if self:acceptKw("OR") then
				st.orAction = self:orAction()
			end
		end
		self:expectKw("INTO")
		st.tableAt = self:peek().s
		st.table = self:name()
		if self:acceptKw("AS") then
			st.alias = self:name()
		end
		if self:isOp("(") then
			st.cols, st.colsAt = self:nameList()
		end
		if self:acceptKw("DEFAULT") then
			self:expectKw("VALUES")
			st.rows = { {} }
			st.defaultValues = true
		elseif self:isSelect() then
			local sel = self:selectStmt()
			-- as in SQLite, ON after a SELECT that ends with its FROM tables is the last table's
			-- ON, so an upsert there needs a WHERE (WHERE true) before it
			local tail = if sel.compound then sel.parts[#sel.parts] else sel
			local last = tail.from[#tail.from]
			if
				self:isKw("ON")
				and last
				and not last.on
				and not (tail.where or tail.group or tail.having or sel.limit)
				and #sel.order == 0
			then
				-- the DO of its ON CONFLICT is what SQLite stops at
				local i = self.i
				while
					self.toks[i].t ~= "eof"
					and not (self.toks[i].t == "kw" and self.toks[i].v == "DO")
				do
					i += 1
				end
				failAt(self.toks[i].s, 'near "DO": syntax error')
			end
			st.select = sel
		else
			self:expectKw("VALUES")
			st.rows = {}
			local before = self.subqs
			repeat
				self:expectOp("(")
				local row = {}
				repeat
					table.insert(row, self:expr())
				until not self:acceptOp(",")
				self:expectOp(")")
				table.insert(st.rows, row)
			until not self:acceptOp(",")
			-- values that read tables are all worked out before the first row goes in, as SQLite
			-- does
			st.valuesRead = self.subqs ~= before
		end
		if self:acceptKw("ON") then
			self:expectKw("CONFLICT")
			local up = {}
			if self:isOp("(") then
				up.target, up.targetAt = self:nameList()
				if self:acceptKw("WHERE") then
					up.targetWhere = self:expr()
				end
			end
			self:expectKw("DO")
			if self:acceptKw("NOTHING") then
				up.nothing = true
			else
				self:expectKw("UPDATE")
				self:expectKw("SET")
				up.sets = self:setList()
				if self:acceptKw("WHERE") then
					up.where = self:expr()
				end
			end
			st.upsert = up
			if self:isKw("ON") then
				self:failHere("only one ON CONFLICT clause is supported")
			end
		end
		self:returning(st)
		return st
	end

	-- RETURNING: result columns of the changed rows, as a SELECT has.
	function P:returning(st)
		if not self:isWord("RETURNING") then
			return
		end
		self:next()
		local cols = self:resultColumns()
		for _, c in cols do
			if c.tbl then
				failAt(c.at, 'RETURNING may not use "TABLE.*" wildcards')
			end
		end
		st.returning = cols
	end

	function P:setList()
		local sets = {}
		repeat
			if self:isOp("(") then
				self:failHere("row values are not supported")
			end
			local at = self:peek().s
			local col = self:name()
			self:expectOp("=")
			table.insert(sets, { col = col, at = at, e = self:expr() })
		until not self:acceptOp(",")
		return sets
	end

	function P:updateStmt()
		self:expectKw("UPDATE")
		local st = { k = "update" }
		if self:acceptKw("OR") then
			st.orAction = self:orAction()
		end
		st.tableAt = self:peek().s
		st.table = self:name()
		if self:acceptKw("AS") then
			st.alias = self:name()
		end
		self:expectKw("SET")
		st.sets = self:setList()
		if self:acceptKw("FROM") then
			-- the changed table is one of the SELECT's tables, which LIMITS.sources counts
			local holder = { from = { false } }
			self:fromClause(holder)
			table.remove(holder.from, 1)
			st.from = holder.from
		end
		if self:acceptKw("WHERE") then
			st.where = self:expr()
		end
		self:returning(st)
		return st
	end

	function P:deleteStmt()
		self:expectKw("DELETE")
		self:expectKw("FROM")
		local at = self:peek().s
		local st = { k = "delete", table = self:name(), tableAt = at }
		if self:acceptKw("AS") then
			st.alias = self:name()
		end
		if self:acceptKw("WHERE") then
			st.where = self:expr()
		end
		self:returning(st)
		return st
	end

	function P:alterStmt()
		self:expectKw("ALTER")
		self:expectKw("TABLE")
		local at = self:peek().s
		local st = { k = "alter", table = self:name(), tableAt = at }
		if self:acceptKw("ADD") then
			if
				not self:acceptKw("COLUMN")
				and (self:isWord("CONSTRAINT") or self:isWord("FOREIGN") or self:isWord("CHECK"))
			then
				self:failHere(
					"a constraint can't be added to a table that exists:\n"
						.. "make a new table with it, and copy the rows"
				)
			end
			st.action = "addColumn"
			st.col = self:columnDef()
			return st
		elseif self:isWord("RENAME") then
			self:next()
			if self:isWord("TO") then
				self:next()
				st.newNameAt = self:peek().s
				st.action, st.newName = "renameTable", self:name()
				return st
			end
			self:acceptKw("COLUMN")
			st.colAt = self:peek().s
			st.action, st.colName = "renameColumn", self:name()
			if not self:isWord("TO") then
				self:syntaxError()
			end
			self:next()
			st.newNameAt, st.newNameQuoted = self:peek().s, self:peek().quoted
			st.newName = self:name()
			return st
		elseif self:acceptKw("DROP") then
			self:acceptKw("COLUMN")
			st.colAt = self:peek().s
			st.action, st.colName = "dropColumn", self:name()
			return st
		end
		self:failHere("only ALTER TABLE ... ADD COLUMN, RENAME, and DROP COLUMN are supported")
	end

	-- The words that start a transaction statement (END is a keyword).
	local TX_WORDS =
		{ BEGIN = true, COMMIT = true, ROLLBACK = true, SAVEPOINT = true, RELEASE = true }
	-- The keywords that can be a savepoint's name, as in SQLite: the ones a name takes and
	-- the join words.
	local NAME_KWS = {
		KEY = true,
		REPLACE = true,
		DO = true,
		NOTHING = true,
		CONFLICT = true,
		STRICT = true,
		LEFT = true,
		RIGHT = true,
		INNER = true,
		CROSS = true,
		OUTER = true,
	}

	-- Whether the next token can be a savepoint's name: a name, a string or one of NAME_KWS,
	-- but not TO, which SQLite keeps for ROLLBACK ... TO.
	function P:atSavepointName(): boolean
		local t = self:peek()
		if t.t == "str" or (t.t == "kw" and NAME_KWS[t.v]) then
			return true
		end
		return t.t == "id" and (t.quoted or string.upper(t.v) ~= "TO")
	end

	function P:savepointName(): string
		if not self:atSavepointName() then
			self:syntaxError()
		end
		local t = self:next()
		return if t.t == "kw" then string.sub(self.src, t.s, t.e) else t.v
	end

	-- BEGIN [DEFERRED | IMMEDIATE | EXCLUSIVE] [TRANSACTION [name]], COMMIT and END
	-- [TRANSACTION [name]], ROLLBACK [TRANSACTION [name]] [TO [SAVEPOINT] name], SAVEPOINT
	-- name, and RELEASE [SAVEPOINT] name. The name after TRANSACTION means nothing, as in SQLite.
	function P:transactionStmt()
		local t = self:next()
		local w = if t.t == "kw" then t.v else string.upper(t.v)
		local st
		if w == "BEGIN" then
			st = { k = "begin" }
			if self:isWord("DEFERRED") or self:isWord("IMMEDIATE") or self:isWord("EXCLUSIVE") then
				st.mode = string.lower(self:next().v)
			end
		elseif w == "COMMIT" or w == "END" then
			st = { k = "commit" }
		elseif w == "ROLLBACK" then
			st = { k = "rollback" }
		elseif w == "SAVEPOINT" then
			return { k = "savepoint", name = self:savepointName() }
		else
			if self:isWord("SAVEPOINT") then
				self:next()
			end
			return { k = "release", name = self:savepointName() }
		end
		if self:isWord("TRANSACTION") then
			self:next()
			if self:atSavepointName() then
				self:next()
			end
		end
		if w == "ROLLBACK" and self:isWord("TO") then
			self:next()
			if self:isWord("SAVEPOINT") then
				self:next()
			end
			st = { k = "rollbackTo", name = self:savepointName() }
		end
		return st
	end

	function P:statement()
		local with
		if self:isWith() then
			with = self:withClause()
		end
		local t = self:peek()
		local st
		if
			with
			and not (
				t.t == "kw"
				and (
					t.v == "SELECT"
					or t.v == "INSERT"
					or t.v == "REPLACE"
					or t.v == "UPDATE"
					or t.v == "DELETE"
				)
			)
		then
			self:syntaxError()
		end
		if t.t == "kw" and t.v == "SELECT" then
			st = self:selectStmt(with)
			with = nil
		elseif t.t == "kw" and t.v == "CREATE" then
			st = self:createStmt()
		elseif t.t == "kw" and t.v == "DROP" then
			st = self:dropStmt()
		elseif t.t == "kw" and (t.v == "INSERT" or t.v == "REPLACE") then
			st = self:insertStmt()
		elseif t.t == "kw" and t.v == "UPDATE" then
			st = self:updateStmt()
		elseif t.t == "kw" and t.v == "DELETE" then
			st = self:deleteStmt()
		elseif t.t == "kw" and t.v == "ALTER" then
			st = self:alterStmt()
		elseif
			(t.t == "id" and not t.quoted and TX_WORDS[string.upper(t.v)])
			or (t.t == "kw" and t.v == "END")
		then
			st = self:transactionStmt()
		elseif t.t == "eof" then
			fail("empty statement")
		else
			self:syntaxError()
		end
		if with then
			st.with = with
		end
		self:acceptOp(";")
		if self:peek().t ~= "eof" then
			if self:peek(-1).t == "op" and self:peek(-1).v == ";" then
				self:failHere("only one statement at a time")
			end
			self:syntaxError()
		end
		return st
	end

	-- Parsed statements by their text: at most 500, 1 MiB of text and 65,536 nodes in all. A
	-- statement over either size alone isn't kept. A plain table, as a lookup here costs less
	-- than a call into a shared cache, and every query starts with one.
	local PARSE_CACHE_COUNT, PARSE_CACHE_BYTES, PARSE_CACHE_NODES = 500, 1024 * 1024, 65536
	local parseCache, parseCount, parseBytes, parseNodes = {}, 0, 0, 0

	-- Parses one statement. With a clock (db_values' newClock), the work counts against its time
	-- limit.
	local function parse(sql: string, ck)
		local st = parseCache[sql]
		if st then
			return st
		end
		local p = newParser(sql, ck)
		st = p:statement()
		st.src, st.params = sql, p.toks.params
		-- whether it can call regex: only a statement whose text has REGEXP in it can
		st.usesRegex = string.find(sql, "[Rr][Ee][Gg][Ee][Xx][Pp]") ~= nil
		local nodes = nodeCount
		if nodes > PARSE_CACHE_NODES or #sql > PARSE_CACHE_BYTES then
			return st
		end
		if
			parseCount >= PARSE_CACHE_COUNT
			or parseBytes + #sql > PARSE_CACHE_BYTES
			or parseNodes + nodes > PARSE_CACHE_NODES
		then
			parseCache, parseCount, parseBytes, parseNodes = {}, 0, 0, 0
		end
		parseCache[sql] = st
		parseCount += 1
		parseBytes += #sql
		parseNodes += nodes
		return st
	end

	-- Parses the text of one expression, for one kept in a table's header. Not cached.
	local function parseExpr(sql: string, ck)
		local p = newParser(sql, ck)
		local e = p:expr()
		if p:peek().t ~= "eof" then
			p:syntaxError()
		end
		return e
	end

	-- Whether name, unquoted in an expression, is read as a column's name.
	local function plainName(name: string): boolean
		return string.find(name, "^[%a_\128-\255][%w_%$\128-\255]*$") ~= nil
			and not KEYWORDS[string.upper(name)]
			and not CURRENT_WORDS[string.lower(name)]
	end

	-- The statements of a text, split at each semicolon outside strings, quoted names, and
	-- comments, as SQLite reads them; a piece of only spaces and comments is left out. An
	-- unfinished string or name runs to the end, where parsing it reports it. With a clock,
	-- every 256 steps check its time limit. The splits of at most 256 texts and 1 MiB of text
	-- are kept. Also returns where each statement's text starts.
	local SPLIT_COUNT, SPLIT_BYTES = 256, 1024 * 1024
	local splitCache, splitCount, splitBytes = {}, 0, 0

	local function split(src: string, ck): ({ string }, { number })
		local known = splitCache[src]
		if known then
			return known[1], known[2]
		end
		local out, starts = {}, {}
		local n = #src
		local start, i, seen, steps = 1, 1, false, 0
		while true do
			steps += 1
			if ck and steps % 256 == 0 and os.clock() > ck.deadline then
				overTime(ck)
			end
			local s = string.find(src, "[;'\"`%[%-/]", i)
			if not seen then
				local p = string.find(src, "%S", i)
				if p and (not s or p < s) then
					seen = true
				end
			end
			if not s then
				break
			end
			local c = string.sub(src, s, s)
			if c == ";" then
				if seen then
					table.insert(out, string.sub(src, start, s - 1))
					table.insert(starts, start)
				end
				start, i, seen = s + 1, s + 1, false
			elseif c == "-" or c == "/" then
				local nxt = string.sub(src, s + 1, s + 1)
				if c == "-" and nxt == "-" then
					local e = string.find(src, "\n", s + 2, true)
					i = if e then e + 1 else n + 1
				elseif c == "/" and nxt == "*" then
					local e = string.find(src, "*/", s + 2, true)
					i = if e then e + 2 else n + 1
				else
					seen, i = true, s + 1
				end
			else
				-- a doubled quote ends the text and starts it again, which splits the same
				local e = string.find(src, if c == "[" then "]" else c, s + 1, true)
				seen, i = true, if e then e + 1 else n + 1
			end
		end
		if seen then
			table.insert(out, string.sub(src, start))
			table.insert(starts, start)
		end
		if #src <= SPLIT_BYTES then
			if splitCount >= SPLIT_COUNT or splitBytes + #src > SPLIT_BYTES then
				splitCache, splitCount, splitBytes = {}, 0, 0
			end
			splitCache[src] = { out, starts }
			splitCount += 1
			splitBytes += #src
		end
		return out, starts
	end

	return {
		columnRefs = columnRefs,
		notConstant = notConstant,
		parse = parse,
		parseExpr = parseExpr,
		plainName = plainName,
		split = split,
	}
end

return M
