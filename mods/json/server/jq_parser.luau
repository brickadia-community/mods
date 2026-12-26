--!nonstrict
-- The lexer and the parser: filter text to a tree of { k = kind, ... } nodes.

-- tells query.luau that this part has loaded again
require("./jq_stamp").loaded = os.clock()

local Json = require("./json")

local byte, sub, find, format = string.byte, string.sub, string.find, string.format
local concat, insert = table.concat, table.insert

local M = {}

function M.make(parts)
	local null, raise, utf8Encode = Json.null, Json.raise, Json.utf8Encode
	local V = parts.values
	local newArray, sanitize, tick = V.newArray, V.sanitize, V.tick

	------------------------------------------------------------------------------
	-- Lexer

	local KEYWORDS = {}
	for _, k in
		string.split(
			"def if then elif else end as reduce foreach try catch label import include and or"
				.. " __loc__",
			" "
		)
	do
		KEYWORDS[k] = true
	end

	local function syntaxError(msg: string)
		raise("SyntaxError", msg)
	end

	local OPS = {
		"?//=",
		"?//",
		"//=",
		"|=",
		"+=",
		"-=",
		"*=",
		"/=",
		"%=",
		"==",
		"!=",
		"<=",
		">=",
		"//",
		"..",
		"|",
		",",
		"+",
		"-",
		"*",
		"/",
		"%",
		"=",
		"<",
		">",
		".",
		"[",
		"]",
		"{",
		"}",
		"(",
		")",
		":",
		";",
		"?",
		"$",
	}

	-- the operators by their first character, in OPS's order
	local OPS_BY_FIRST = {}
	for _, o in OPS do
		local c = sub(o, 1, 1)
		OPS_BY_FIRST[c] = OPS_BY_FIRST[c] or {}
		insert(OPS_BY_FIRST[c], o)
	end

	-- how deep string interpolations may nest while lexing (set by parse, and by query.luau
	-- for the prelude)
	local lexMaxDepth = 0

	local function setLexDepth(n: number)
		lexMaxDepth = n
	end

	local function nestError(max: number)
		raise("RangeError", format("filter is nested more than %d levels deep", max))
	end

	local lex

	local STRING_ESCAPES = {
		['"'] = '"',
		["\\"] = "\\",
		["/"] = "/",
		b = "\b",
		f = "\f",
		n = "\n",
		r = "\r",
		t = "\t",
	}

	-- the string literal whose quote is at i: { t = "str", parts }, parts holding text and
	-- interpolated token lists; and the index after it
	local function lexString(src: string, i: number, line: number, depth: number)
		local parts = {}
		local buf = {}
		local j = i + 1
		while true do
			local k = find(src, '["\\\n]', j)
			if not k then
				syntaxError("unterminated string literal")
			end
			if k > j then
				-- bad UTF-8 reads as U+FFFD, as jq reads a filter's text
				insert(buf, sanitize(sub(src, j, k - 1)))
			end
			local c = byte(src, k)
			if c == 34 then
				insert(parts, concat(buf))
				return { t = "str", parts = parts, line = line }, k + 1
			elseif c == 10 then
				line += 1
				insert(buf, "\n")
				j = k + 1
			else
				local e = sub(src, k + 1, k + 1)
				if e == "(" then
					insert(parts, concat(buf))
					buf = {}
					if depth >= lexMaxDepth then
						nestError(lexMaxDepth)
					end
					local toks, after = lex(src, k + 2, true, line, depth + 1)
					insert(parts, toks)
					j = after
				elseif e == "u" then
					local h = sub(src, k + 2, k + 5)
					if not find(h, "^%x%x%x%x$") then
						syntaxError("invalid \\u escape in string literal")
					end
					local cp = tonumber(h, 16) :: number
					j = k + 6
					if
						cp >= 0xD800
						and cp < 0xDC00
						and sub(src, j, j + 1) == "\\u"
						and find(sub(src, j + 2, j + 5), "^%x%x%x%x$")
					then
						local lo = tonumber(sub(src, j + 2, j + 5), 16) :: number
						if lo >= 0xDC00 and lo < 0xE000 then
							cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
							j += 6
						end
					end
					if cp >= 0xD800 and cp < 0xE000 then
						cp = 0xFFFD
					end
					insert(buf, utf8Encode(cp))
				else
					local m = STRING_ESCAPES[e]
					if not m then
						syntaxError("invalid escape \\" .. e .. " in string literal")
					end
					insert(buf, m)
					j = k + 2
				end
			end
		end
	end

	-- Tokens from i; with inner set, stops at the ")" that closes a "\(" and returns the
	-- index after it. nest counts the interpolations this one is inside. Each token is a step.
	function lex(src: string, i: number, inner: boolean, line: number, nest: number)
		local toks = {}
		local depth = 0
		-- open brackets: each one nests the parser at least a level, so too many fail here,
		-- before the rest is read
		local open = 0
		local n = #src
		while true do
			tick()
			local _, e = find(src, "^[ \t\r]*", i)
			i = e + 1
			local c = sub(src, i, i)
			if c == "" then
				if inner then
					syntaxError("unterminated string interpolation")
				end
				insert(toks, { t = "eof", line = line })
				return toks, i
			elseif c == "\n" then
				line += 1
				i += 1
			elseif c == "#" then
				-- to the end of the line, or of the next one when a backslash comes last; a
				-- backslash before a backslash is only text
				local stop = find(src, "[\\\n]", i)
				while stop and byte(src, stop) == 92 do
					local _, ending = find(src, "^\r?\n", stop + 1)
					if ending then
						line += 1
					elseif byte(src, stop + 1) == 92 then
						ending = stop + 1
					end
					stop = find(src, "[\\\n]", (ending or stop) + 1)
				end
				i = stop or n + 1
			elseif c == '"' then
				local tok, after = lexString(src, i, line, nest)
				insert(toks, tok)
				i = after
			elseif find(c, "^[%a_]") then
				local s, e2 = find(src, "^[%a_][%w_]*", i)
				local word = sub(src, s, e2)
				while
					sub(src, e2 + 1, e2 + 2) == "::" and find(sub(src, e2 + 3, e2 + 3), "^[%a_]")
				do
					local _, e3 = find(src, "^[%a_][%w_]*", e2 + 3)
					word = sub(src, s, e3)
					e2 = e3
				end
				insert(
					toks,
					{ t = if KEYWORDS[word] then "kw" else "ident", v = word, line = line }
				)
				i = e2 + 1
			elseif find(c, "^%d") or (c == "." and find(sub(src, i + 1, i + 1), "^%d")) then
				local s, e2 = find(src, "^%d*%.?%d*", i)
				local _, e3 = find(src, "^[eE][-+]?%d+", e2 + 1)
				if e3 then
					e2 = e3
				end
				local text = sub(src, s, e2)
				insert(toks, { t = "num", v = tonumber(text), line = line })
				i = e2 + 1
			elseif c == "." and find(sub(src, i + 1, i + 1), "^[%a_]") then
				local _, e2 = find(src, "^[%a_][%w_]*", i + 1)
				insert(toks, { t = "field", v = sub(src, i + 1, e2), line = line })
				i = e2 + 1
			elseif c == "@" then
				local _, e2 = find(src, "^[%w_]+", i + 1)
				if not e2 then
					syntaxError("a format needs a name after @")
				end
				insert(toks, { t = "format", v = sub(src, i + 1, e2), line = line })
				i = e2 + 1
			elseif c == "$" and find(sub(src, i + 1, i + 1), "^[%a_]") then
				local _, e2 = find(src, "^[%a_][%w_]*", i + 1)
				local name = sub(src, i + 1, e2)
				while sub(src, e2 + 1, e2 + 2) == "::" do
					local _, e3 = find(src, "^[%a_][%w_]*", e2 + 3)
					if not e3 then
						break
					end
					name = sub(src, i + 1, e3)
					e2 = e3
				end
				insert(toks, { t = "var", v = name, line = line })
				i = e2 + 1
			else
				local op
				local list = OPS_BY_FIRST[c]
				if list then
					for _, o in list do
						if sub(src, i, i + #o - 1) == o then
							op = o
							break
						end
					end
				end
				if not op then
					syntaxError(format("unexpected character %q", c))
				end
				if op == "(" or op == "[" or op == "{" then
					open += 1
					if open > lexMaxDepth then
						nestError(lexMaxDepth)
					end
				elseif (op == ")" or op == "]" or op == "}") and open > 0 then
					open -= 1
				end
				if inner then
					if op == "(" then
						depth += 1
					elseif op == ")" then
						if depth == 0 then
							insert(toks, { t = "eof", line = line })
							return toks, i + 1
						end
						depth -= 1
					end
				end
				insert(toks, { t = "op", v = op, line = line })
				i += #op
			end
		end
	end

	------------------------------------------------------------------------------
	-- Parser: tokens to a tree of { k = kind, ... } nodes

	local P = {}
	P.__index = P

	-- nest: { depth, max, deepest }, shared with the parsers of interpolated strings
	local function newParser(toks, nest)
		return setmetatable({ toks = toks, i = 1, nest = nest }, P)
	end

	-- Nesting: each pipe, and each operand an operator or keyword nests (unary minus, the
	-- right side of //, try and catch bodies, reduce and foreach sources, object values,
	-- destructuring patterns), is one level.
	function P:enter()
		local nest = self.nest
		local d = nest.depth + 1
		if d > nest.max then
			nestError(nest.max)
		end
		nest.depth = d
		if d > nest.deepest then
			nest.deepest = d
		end
	end

	function P:leave()
		self.nest.depth -= 1
	end

	function P:peek(k: number?)
		return self.toks[self.i + (k or 0)]
	end

	function P:next()
		local t = self.toks[self.i]
		self.i += 1
		return t
	end

	function P:isOp(v: string): boolean
		local t = self.toks[self.i]
		return t.t == "op" and t.v == v
	end

	function P:isKw(v: string): boolean
		local t = self.toks[self.i]
		return t.t == "kw" and t.v == v
	end

	local function describe(t): string
		if t.t == "eof" then
			return "end of filter"
		elseif t.t == "str" then
			return "a string"
		elseif t.t == "num" then
			return "a number"
		elseif t.t == "field" then
			return "." .. t.v
		elseif t.t == "var" then
			return "$" .. t.v
		elseif t.t == "format" then
			return "@" .. t.v
		end
		return t.v
	end

	function P:fail(what: string?)
		local t = self:peek()
		syntaxError(
			format(
				"syntax error: unexpected %s%s at line %d",
				describe(t),
				if what then ", expecting " .. what else "",
				t.line
			)
		)
	end

	function P:expectOp(v: string)
		if not self:isOp(v) then
			self:fail("'" .. v .. "'")
		end
		self:next()
	end

	function P:expectKw(v: string)
		if not self:isKw(v) then
			self:fail(v)
		end
		self:next()
	end

	local BINARY = {
		-- operator = { precedence, associativity }
		["//"] = { 3, "right" },
		["="] = { 4, "none" },
		["|="] = { 4, "none" },
		["+="] = { 4, "none" },
		["-="] = { 4, "none" },
		["*="] = { 4, "none" },
		["/="] = { 4, "none" },
		["%="] = { 4, "none" },
		["//="] = { 4, "none" },
		["or"] = { 5, "left" },
		["and"] = { 6, "left" },
		["=="] = { 7, "none" },
		["!="] = { 7, "none" },
		["<"] = { 7, "none" },
		["<="] = { 7, "none" },
		[">"] = { 7, "none" },
		[">="] = { 7, "none" },
		["+"] = { 8, "left" },
		["-"] = { 8, "left" },
		["*"] = { 9, "left" },
		["/"] = { 9, "left" },
		["%"] = { 9, "left" },
	}

	-- Pipe: the lowest level. A def can start it.
	function P:pipe()
		self:enter()
		local e = self:pipeBody()
		self:leave()
		return e
	end

	function P:pipeBody()
		if self:isKw("def") then
			local def = self:funcDef()
			return { k = "def", def = def, body = self:pipe() }
		end
		local a = self:comma()
		if self:isOp("|") then
			self:next()
			return { k = "pipe", a = a, b = self:pipe() }
		end
		return a
	end

	function P:comma()
		local a = self:asExpr()
		while self:isOp(",") do
			self:next()
			local b
			if self:isKw("def") then
				local def = self:funcDef()
				b = { k = "def", def = def, body = self:pipe() }
			else
				b = self:asExpr()
			end
			a = { k = "comma", a = a, b = b }
		end
		return a
	end

	-- e as $pattern | body: binds everything above the comma, and the body runs to the end
	function P:asExpr()
		local a = self:binary(3)
		if not self:isKw("as") then
			return a
		end
		self:next()
		local pat = self:pattern()
		if self:isOp("?//") then
			syntaxError("destructuring alternatives (?//) are not supported")
		end
		self:expectOp("|")
		return { k = "as", src = a, pat = pat, body = self:pipe() }
	end

	function P:binOp()
		local t = self:peek()
		if t.t == "op" or (t.t == "kw" and (t.v == "and" or t.v == "or")) then
			return BINARY[t.v], t.v
		end
		return nil, nil
	end

	function P:binary(minPrec: number)
		local a = self:unary()
		while true do
			local info, op = self:binOp()
			if not info or info[1] < minPrec then
				return a
			end
			self:next()
			local prec = info[1]
			local b
			if info[2] == "right" then
				self:enter()
				b = self:binary(prec)
				self:leave()
			else
				b = self:binary(prec + 1)
			end
			a = { k = "bin", op = op, a = a, b = b }
			if info[2] == "none" then
				local next = self:binOp()
				if next and next[1] == prec then
					self:fail()
				end
			end
		end
	end

	-- Unary minus binds tighter than any operator.
	function P:unary()
		if self:isOp("-") then
			self:next()
			self:enter()
			local a = self:unary()
			self:leave()
			return { k = "neg", a = a }
		end
		return self:postfix()
	end

	-- A term and its suffixes: .name, ."name", [e], [e:f], [] and ?. A ? right after an index
	-- or iteration makes only that step optional; after anything else it is try.
	function P:postfix()
		local t0 = self:peek()
		local stepped = t0.t == "field" or (t0.t == "op" and t0.v == ".")
		local a = self:term()
		while true do
			local t = self:peek()
			if t.t == "field" then
				self:next()
				a = { k = "index", a = a, key = { k = "lit", v = t.v } }
				stepped = true
			elseif t.t == "op" and t.v == "." and self:peek(1).t == "str" then
				self:next()
				a = { k = "index", a = a, key = self:stringNode(self:next(), nil) }
				stepped = true
			elseif
				t.t == "op"
				and t.v == "."
				and self:peek(1).t == "op"
				and self:peek(1).v == "["
			then
				self:next()
				a = self:bracket(a)
				stepped = true
			elseif t.t == "op" and t.v == "[" then
				a = self:bracket(a)
				stepped = true
			elseif t.t == "op" and t.v == "?" then
				self:next()
				if
					stepped
					and (a.k == "index" or a.k == "slice" or a.k == "each")
					and not a.opt
				then
					a.opt = true
				else
					a = { k = "try", a = a }
				end
				stepped = false
			else
				return a
			end
		end
	end

	-- [ ], [e], [e:], [:e], [e:e] after a
	function P:bracket(a)
		self:expectOp("[")
		if self:isOp("]") then
			self:next()
			return { k = "each", a = a }
		end
		if self:isOp(":") then
			self:next()
			local hi = self:pipe()
			self:expectOp("]")
			return { k = "slice", a = a, hi = hi }
		end
		local e = self:pipe()
		if self:isOp(":") then
			self:next()
			local hi = nil
			if not self:isOp("]") then
				hi = self:pipe()
			end
			self:expectOp("]")
			return { k = "slice", a = a, lo = e, hi = hi }
		end
		self:expectOp("]")
		return { k = "index", a = a, key = e }
	end

	-- a string token as a node; format applies to interpolated values
	function P:stringNode(t, fmt: string?)
		local parts = {}
		local simple = true
		for _, p in t.parts do
			if type(p) == "string" then
				insert(parts, p)
			else
				simple = false
				local sp = newParser(p, self.nest)
				local e = sp:pipe()
				if sp:peek().t ~= "eof" then
					sp:fail("')'")
				end
				insert(parts, e)
			end
		end
		if simple then
			return { k = "lit", v = concat(parts) }
		end
		return { k = "interp", parts = parts, fmt = fmt or "text" }
	end

	function P:funcDef()
		self:expectKw("def")
		local t = self:next()
		if t.t ~= "ident" and t.t ~= "kw" then
			self.i -= 1
			self:fail("a function name")
		end
		local params = {}
		if self:isOp("(") then
			self:next()
			repeat
				local p = self:next()
				if p.t == "var" then
					insert(params, { name = p.v, var = true })
				elseif p.t == "ident" or p.t == "kw" then
					insert(params, { name = p.v, var = false })
				else
					self.i -= 1
					self:fail("a parameter")
				end
				local more = self:isOp(";")
				if more then
					self:next()
				end
			until not more
			self:expectOp(")")
		end
		self:expectOp(":")
		local body = self:pipe()
		self:expectOp(";")
		return { name = t.v, params = params, body = body }
	end

	function P:pattern()
		self:enter()
		local pat = self:patternBody()
		self:leave()
		return pat
	end

	function P:patternBody()
		local t = self:peek()
		if t.t == "var" then
			self:next()
			return { k = "pvar", name = t.v }
		elseif t.t == "op" and t.v == "[" then
			self:next()
			local items = {}
			if self:isOp("]") then
				self:fail("a pattern")
			end
			do
				repeat
					insert(items, self:pattern())
					local more = self:isOp(",")
					if more then
						self:next()
					end
				until not more
			end
			self:expectOp("]")
			return { k = "parray", items = items }
		elseif t.t == "op" and t.v == "{" then
			self:next()
			local entries = {}
			repeat
				local e = self:peek()
				if e.t == "var" then
					self:next()
					local entry = { key = { k = "lit", v = e.v }, var = e.v }
					if self:isOp(":") then
						self:next()
						entry.pat = self:pattern()
					end
					insert(entries, entry)
				elseif e.t == "ident" or e.t == "kw" then
					self:next()
					self:expectOp(":")
					insert(entries, { key = { k = "lit", v = e.v }, pat = self:pattern() })
				elseif e.t == "str" then
					self:next()
					local key = self:stringNode(e, nil)
					self:expectOp(":")
					insert(entries, { key = key, pat = self:pattern() })
				elseif e.t == "op" and e.v == "(" then
					self:next()
					local key = self:pipe()
					self:expectOp(")")
					self:expectOp(":")
					insert(entries, { key = key, pat = self:pattern() })
				else
					self:fail("an object pattern key")
				end
				local more = self:isOp(",")
				if more then
					self:next()
				end
			until not more
			self:expectOp("}")
			return { k = "pobject", entries = entries }
		end
		self:fail("a pattern")
		return nil
	end

	function P:args()
		local args = {}
		self:expectOp("(")
		repeat
			insert(args, self:pipe())
			local more = self:isOp(";")
			if more then
				self:next()
			end
		until not more
		self:expectOp(")")
		return args
	end

	function P:term()
		tick()
		local t = self:next()
		local tt = t.t
		if tt == "num" then
			return { k = "lit", v = t.v }
		elseif tt == "str" then
			return self:stringNode(t, nil)
		elseif tt == "format" then
			if self:peek().t == "str" then
				return self:stringNode(self:next(), t.v)
			end
			return { k = "format", name = t.v }
		elseif tt == "field" then
			return { k = "index", a = { k = "id" }, key = { k = "lit", v = t.v } }
		elseif tt == "var" then
			if t.v == "__loc__" then
				return { k = "loc", line = t.line }
			end
			return { k = "var", name = t.v }
		elseif tt == "op" then
			local v = t.v
			if v == "." then
				local n = self:peek()
				if n.t == "str" then
					self:next()
					return { k = "index", a = { k = "id" }, key = self:stringNode(n, nil) }
				elseif n.t == "op" and n.v == "[" then
					return self:bracket({ k = "id" })
				end
				return { k = "id" }
			elseif v == ".." then
				return { k = "call", name = "recurse", args = {} }
			elseif v == "(" then
				local e = self:pipe()
				self:expectOp(")")
				return e
			elseif v == "[" then
				if self:isOp("]") then
					self:next()
					return { k = "lit", v = newArray({}) }
				end
				local e = self:pipe()
				self:expectOp("]")
				return { k = "collect", a = e }
			elseif v == "{" then
				return self:objectCons()
			elseif v == "$" and self:isKw("__loc__") then
				self:next()
				return { k = "loc", line = t.line }
			end
		elseif tt == "kw" then
			local v = t.v
			if v == "if" then
				local cond = self:pipe()
				self:expectKw("then")
				local th = self:pipe()
				local branches = { { cond, th } }
				local els = nil
				while true do
					if self:isKw("elif") then
						self:next()
						local c = self:pipe()
						self:expectKw("then")
						insert(branches, { c, self:pipe() })
					elseif self:isKw("else") then
						self:next()
						els = self:pipe()
						self:expectKw("end")
						break
					else
						self:expectKw("end")
						break
					end
				end
				return { k = "if", branches = branches, els = els }
			elseif v == "try" then
				local body = self:postBody()
				local catch = nil
				if self:isKw("catch") then
					self:next()
					catch = self:postBody()
				end
				return { k = "try", a = body, catch = catch }
			elseif v == "reduce" or v == "foreach" then
				self:enter()
				local src = self:binary(3)
				self:leave()
				self:expectKw("as")
				local pat = self:pattern()
				self:expectOp("(")
				local init = self:pipe()
				self:expectOp(";")
				local update = self:pipe()
				local extract = nil
				if v == "foreach" and self:isOp(";") then
					self:next()
					extract = self:pipe()
				end
				self:expectOp(")")
				return {
					k = v,
					src = src,
					pat = pat,
					init = init,
					update = update,
					extract = extract,
				}
			elseif v == "label" then
				syntaxError("label and break are not supported")
			elseif v == "import" or v == "include" then
				syntaxError("modules (import and include) are not supported")
			end
		elseif tt == "ident" then
			local name = t.v
			if name == "true" then
				return { k = "lit", v = true }
			elseif name == "false" then
				return { k = "lit", v = false }
			elseif name == "null" then
				return { k = "lit", v = null }
			elseif name == "break" then
				syntaxError("label and break are not supported")
			end
			local args = {}
			if self:isOp("(") then
				args = self:args()
			end
			return { k = "call", name = name, args = args, line = t.line }
		end
		self.i -= 1
		self:fail()
		return nil
	end

	-- the body of try or catch: a postfix term, which binds tighter than any operator
	function P:postBody()
		self:enter()
		local e
		if self:isOp("-") then
			self:next()
			e = { k = "neg", a = self:postBody() }
		else
			e = self:postfix()
		end
		self:leave()
		return e
	end

	function P:objectCons()
		local entries = {}
		if self:isOp("}") then
			self:next()
			return { k = "object", entries = entries }
		end
		repeat
			local t = self:next()
			local key, value
			if t.t == "var" then
				if t.v == "__loc__" then
					key = { k = "lit", v = "__loc__" }
					value = { k = "loc", line = t.line }
				elseif self:isOp(":") then
					key = { k = "var", name = t.v }
				else
					key = { k = "lit", v = t.v }
					value = { k = "var", name = t.v }
				end
			elseif t.t == "op" and t.v == "$" and self:isKw("__loc__") then
				self:next()
				key = { k = "lit", v = "__loc__" }
				value = { k = "loc", line = t.line }
			elseif t.t == "ident" or t.t == "kw" then
				key = { k = "lit", v = t.v }
			elseif t.t == "num" then
				syntaxError("an object key can't be a number; put it in quotes")
			elseif t.t == "str" then
				key = self:stringNode(t, nil)
			elseif t.t == "format" and self:peek().t == "str" then
				key = self:stringNode(self:next(), t.v)
			elseif t.t == "op" and t.v == "(" then
				key = self:pipe()
				self:expectOp(")")
				if not self:isOp(":") then
					self:fail("':'")
				end
			else
				self.i -= 1
				self:fail("an object key")
			end
			if self:isOp(":") then
				self:next()
				value = self:objectValue()
			elseif value == nil then
				value = { k = "index", a = { k = "id" }, key = key }
			end
			insert(entries, { key, value })
			local more = self:isOp(",")
			if more then
				self:next()
			end
		until not more
		self:expectOp("}")
		return { k = "object", entries = entries }
	end

	-- an object value: no comma, no "as" and no def
	function P:objectValue()
		self:enter()
		local a = self:binary(3)
		if self:isOp("|") then
			self:next()
			a = { k = "pipe", a = a, b = self:objectValue() }
		end
		self:leave()
		return a
	end

	-- nest: { depth = 0, max, deepest = 0 }; deepest is left at the filter's deepest level
	local function parse(src: string, nest)
		if type(src) ~= "string" then
			raise("TypeError", "a filter must be a string, not " .. typeof(src))
		end
		lexMaxDepth = nest.max
		local toks = lex(src, 1, false, 1, 0)
		local p = newParser(toks, nest)
		if p:peek().t == "eof" then
			return { k = "id" }
		end
		local tree = p:pipe()
		if p:peek().t ~= "eof" then
			p:fail()
		end
		return tree
	end

	return {
		lex = lex,
		nestError = nestError,
		newParser = newParser,
		parse = parse,
		setLexDepth = setLexDepth,
		syntaxError = syntaxError,
	}
end

return M
