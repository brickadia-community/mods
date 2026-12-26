--!nonstrict
-- Aggregates, column lookup, affinity, and compiling expressions to closures.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local NULL, fail, failAt, LIMITS, MAX_TEXT, run =
		P.NULL, P.fail, P.failAt, P.LIMITS, P.MAX_TEXT, P.run
	local V = P.values
	local asReal, BOOL, charge, compare = V.asReal, V.BOOL, V.charge, V.compare
	local convert, fromLua, I0, I1 = V.convert, V.fromLua, V.I0, V.I1
	local INT, INT_MIN, isInt, kindOf = V.INT, V.INT_MIN, V.isInt, V.kindOf
	local newClock, numeric, REAL, TEXT = V.newClock, V.numeric, V.REAL, V.TEXT
	local textOf, tick, toInt, truthy = V.textOf, V.tick, V.toInt, V.truthy
	local overTime, wholeNumber = V.overTime, V.wholeNumber
	local ROWID_NAMES = P.storage.ROWID_NAMES
	local F = P.functions
	local arith, bitop, chargeArgs, checkSize = F.arith, F.bitop, F.chargeArgs, F.checkSize
	local FUNC_ARITY, FUNCS, likeDone, likeRun = F.FUNC_ARITY, F.FUNCS, F.likeDone, F.likeRun
	local VOLATILE, NEEDS, STABLE = F.VOLATILE, F.NEEDS, F.STABLE
	local likeTokens, needRegex, piecesMatch = F.likeTokens, F.needRegex, F.piecesMatch
	local regexTest, textArg, toIntValue, utf8len = F.regexTest, F.textArg, F.toIntValue, F.utf8len
	local wildcardPieces = F.wildcardPieces
	local J = P.json
	local ARROWS, JSON_FUNCS, jsonForm, needJson = J.ARROWS, J.JSON_FUNCS, J.jsonForm, J.needJson

	-- Aggregates: init() -> state, step(state, value, second argument's value, the aggregate's
	-- record in ctx.aggs), final(state) -> value. The state of min and max holds the best value
	-- so far as best.

	-- The compensated sum of sum() and total(): ported from kahanBabuskaNeumaierStep in
	-- SQLite's func.c (public domain; see docs/README.md, Credits).
	local function kbnAdd(st, x: number)
		local s = st.sum
		local t = s + x
		if math.abs(s) > math.abs(x) then
			st.comp += (s - t) + x
		else
			st.comp += (x - t) + s
		end
		st.sum = t
	end

	-- The sum with its correction, as SQLite: a correction that isn't a number is left out, and
	-- a sum that isn't one (Inf + -Inf) is NULL.
	local function realSum(st)
		local r = st.sum
		if st.comp == st.comp then
			r += st.comp
		end
		return if r ~= r then NULL else r
	end

	local function sumStep(st, v)
		if v == NULL then
			return
		end
		if type(v) == "string" then
			-- as SQLite: text that is all a number adds as that number, other text as a REAL
			charge(#v)
			local n = wholeNumber(v)
			v = if n == nil then asReal(numeric(v)) else n
		else
			v = numeric(v)
		end
		st.n += 1
		if isInt(v) and not st.real then
			local r = st.int + v
			if (st.int >= I0) == (v >= I0) and (r >= I0) ~= (st.int >= I0) then
				st.overflow = true
				st.real = true
				st.sum, st.comp = integer.tonumber(st.int), 0
				kbnAdd(st, integer.tonumber(v))
			else
				st.int = r
			end
		else
			if not st.real then
				st.real = true
				st.sum, st.comp = integer.tonumber(st.int), 0
			end
			kbnAdd(st, asReal(v))
		end
	end

	local AGGS = {
		count = {
			init = function()
				return { n = 0 }
			end,
			step = function(st, v)
				if v ~= NULL then
					st.n += 1
				end
			end,
			final = function(st)
				return toInt(st.n)
			end,
		},
		sum = {
			init = function()
				return { n = 0, int = I0, real = false, sum = 0, comp = 0 }
			end,
			step = sumStep,
			final = function(st)
				if st.n == 0 then
					return NULL
				end
				if st.overflow then
					fail("integer overflow")
				end
				if st.real then
					return realSum(st)
				end
				return st.int
			end,
		},
		total = {
			init = function()
				return { n = 0, int = I0, real = false, sum = 0, comp = 0 }
			end,
			step = sumStep,
			final = function(st)
				if st.real then
					return realSum(st)
				end
				return integer.tonumber(st.int)
			end,
		},
		avg = {
			init = function()
				return { n = 0, int = I0, real = false, sum = 0, comp = 0 }
			end,
			step = sumStep,
			final = function(st)
				if st.n == 0 then
					return NULL
				end
				local s = if st.real then realSum(st) else integer.tonumber(st.int)
				if s == NULL then
					return NULL
				end
				return s / st.n
			end,
		},
		min = {
			init = function()
				return { best = NULL }
			end,
			step = function(st, v)
				if v ~= NULL and (st.best == NULL or compare(v, st.best) < 0) then
					st.best = v
				end
			end,
			final = function(st)
				return st.best
			end,
		},
		max = {
			init = function()
				return { best = NULL }
			end,
			step = function(st, v)
				if v ~= NULL and (st.best == NULL or compare(v, st.best) > 0) then
					st.best = v
				end
			end,
			final = function(st)
				return st.best
			end,
		},
		group_concat = {
			init = function()
				return { parts = {}, size = 0 }
			end,
			step = function(st, v, sep)
				if v ~= NULL then
					if #st.parts > 0 then
						local s = ","
						if sep ~= nil then
							s = if sep == NULL then "" else textArg(sep)
						end
						table.insert(st.parts, s)
						st.size += #s
					end
					local s = textArg(v)
					charge(#s)
					table.insert(st.parts, s)
					st.size += #s
					checkSize(st.size)
				end
			end,
			final = function(st)
				if #st.parts == 0 then
					return NULL
				end
				return table.concat(st.parts)
			end,
		},
		-- the JSON aggregates (through json): agg.flags[i] tells whether argument i came from a
		-- JSON function as JSON text, as the JSON functions' isJson does
		json_group_array = {
			init = function()
				return { parts = {}, size = 1 }
			end,
			step = function(st, v, _, agg)
				local part = J.toJsonIn(v, agg.flags[1])
				charge(#part)
				st.size += #part + 1
				checkSize(st.size)
				table.insert(st.parts, part)
			end,
			final = function(st)
				return "[" .. table.concat(st.parts, ",") .. "]"
			end,
		},
		json_group_object = {
			init = function()
				return { parts = {}, size = 1 }
			end,
			-- as SQLite, a NULL label is written as nothing
			step = function(st, label, v, agg)
				local key = if label == NULL then "" else J.quoteKey(textArg(label))
				local part = key .. ":" .. J.toJsonIn(v, agg.flags[2])
				charge(#part)
				st.size += #part + 1
				checkSize(st.size)
				table.insert(st.parts, part)
			end,
			final = function(st)
				return "{" .. table.concat(st.parts, ",") .. "}"
			end,
		},
	}
	AGGS.string_agg = AGGS.group_concat
	local JSON_AGGS = { json_group_array = 1, json_group_object = 2 }

	local function isAggCall(n): boolean
		if n.k ~= "call" then
			return false
		end
		if n.name == "min" or n.name == "max" then
			return #n.args == 1
		end
		return AGGS[n.name] ~= nil
	end

	local function hasAgg(n): boolean
		if type(n) ~= "table" then
			return false
		end
		if n.k == "call" and isAggCall(n) then
			return true
		end
		-- a subquery's aggregates are its own; IN (SELECT ...) still has its left side
		if n.k == "subq" or n.k == "exists" then
			return false
		elseif n.k == "insel" then
			return hasAgg(n.a)
		end
		for k, v in n do
			if type(v) == "table" and k ~= "tbl" then
				if v.k then
					if hasAgg(v) then
						return true
					end
				else
					for _, x in v do
						if type(x) == "table" then
							if x.k then
								if hasAgg(x) then
									return true
								end
							else
								-- a list of lists, such as CASE's when/then pairs
								for _, y in x do
									if type(y) == "table" and y.k and hasAgg(y) then
										return true
									end
								end
							end
						end
					end
				end
			end
		end
		return false
	end

	-- Whether a result column alias's expression has an aggregate, worked out once for each
	-- (a parsed statement is kept and never changed), as a statement may use an alias many
	-- times.
	local AGG_OF = setmetatable({}, { __mode = "k" })
	local function aliasAgg(a): boolean
		local v = AGG_OF[a]
		if v == nil then
			v = hasAgg(a)
			AGG_OF[a] = v
		end
		return v
	end

	-- The result column alias expressions that call a volatile function (set as the result
	-- columns compile). Each use of one compiles a copy of its own, as SQLite copies an
	-- alias's expression for each use: an uncorrelated subquery in it then runs once for each
	-- use, not once for all of them.
	local FRESH = setmetatable({}, { __mode = "k" })

	-- An alias's compiled form for one of its uses. A use works the whole expression out
	-- again, so each call counts as work by the expression's size, and many uses of a large
	-- alias stop at the time limit as one large expression does.
	local function aliasUse(a, fn)
		local k = a.k
		if k == "col" or k == "lit" or k == "param" then
			return fn
		end
		local bytes = math.max((a.e or 0) - (a.s or 0) + 1, 1) * 64
		return function(e)
			charge(bytes)
			return fn(e)
		end
	end

	-- Scope: the sources a statement reads, for column lookups, and parent, the scope of the
	-- query a subquery is in. A lookup with a table name finds its source through
	-- scope.byAlias, made on the first one. Returns the source index, the column index and
	-- the source, or nil when this scope has no such column.
	local function lookupIn(scope, tblName: string?, lname: string, name: string, at: number?)
		if tblName then
			local byAlias = scope.byAlias
			if not byAlias then
				byAlias = {}
				for si, src in scope.sources do
					if byAlias[src.alias] == nil then
						byAlias[src.alias] = si
					else
						byAlias[src.alias] = false
					end
				end
				scope.byAlias = byAlias
			end
			local si = byAlias[string.lower(tblName)]
			if si then
				local src = scope.sources[si]
				local ci = src.tbl.colIdx[lname]
				if ci == nil and ROWID_NAMES[lname] and not src.tbl.noRowid then
					ci = 0
				end
				if ci == nil then
					return nil
				end
				return si, ci, src
			elseif si == nil then
				-- the new row of an upsert, in the SET and WHERE of its DO UPDATE: its values
				-- are env.excluded
				local new = scope.excluded
				if new and string.lower(tblName) == "excluded" then
					local ci = new.tbl.colIdx[lname] or (if ROWID_NAMES[lname] then 0 else nil)
					if ci then
						return "excluded", ci, new
					end
				end
				return nil
			end
		end
		local found, foundSrc, foundIdx = nil, nil, nil
		for si, src in scope.sources do
			if tblName == nil or string.lower(tblName) == src.alias then
				local ci = src.tbl.colIdx[lname]
				if ci == nil and ROWID_NAMES[lname] and not src.tbl.noRowid then
					ci = 0
				end
				if ci ~= nil then
					if found then
						failAt(
							at,
							"ambiguous column name: %s",
							if tblName then tblName .. "." .. name else name
						)
					end
					found, foundSrc, foundIdx = src, si, ci
				end
			end
		end
		if not found then
			return nil
		end
		return foundSrc, foundIdx, found
	end

	-- Finds a column in the scope, or else in the scopes of the queries around it. Returns the
	-- source index, the column index, the source, and how many scopes up it was found (0 for
	-- this one). While a scope's limit is set (in an ON clause), a column of a later source
	-- of it is an error. With aliases set, a subquery in HAVING, ORDER BY, or GROUP BY also
	-- finds a result column alias of a query around it, as in SQLite: a query sets
	-- scope.outerAliases, { exprs, fns, ctx }, while those compile, and an alias comes after
	-- the columns of its query's tables. The fifth result is then the scope whose alias it
	-- is, and the first three are nil. at is where the name is in the statement's text, for
	-- errors.
	local function findColumn(scope, tblName: string?, name: string, aliases: boolean?, at: number?)
		local lname = string.lower(name)
		local depth = 0
		local s = scope
		while s do
			local si, ci, src = lookupIn(s, tblName, lname, name, at)
			if si then
				if s.limit and si > s.limit then
					failAt(at, "ON clause references tables to its right")
				end
				return si, ci, src, depth, nil
			end
			local oa = aliases and s.outerAliases
			if oa and depth > 0 and not tblName and oa.exprs[lname] then
				return nil, nil, nil, depth, s
			end
			s = s.parent
			depth += 1
		end
		if tblName then
			failAt(at, "no such column: %s.%s", tblName, name)
		end
		failAt(at, "no such column: %s", name)
	end

	-- Whether a source of this scope itself (not of an outer one) has a column of this name.
	-- A name that two of its sources have is ambiguous, as in SQLite, and an alias doesn't
	-- stand in for it.
	local function hasLocal(scope, name: string): boolean
		return lookupIn(scope, nil, string.lower(name), name) ~= nil
	end

	-- Calls fn on each node right under n: the fields that are nodes, lists of nodes, and a
	-- CASE's { WHEN, THEN } pairs.
	local function eachKid(n, fn)
		for key, v in n do
			if type(v) == "table" and key ~= "tbl" then
				if v.k then
					fn(v)
				else
					for _, x in v do
						if type(x) == "table" then
							if x.k then
								fn(x)
							else
								for _, y in x do
									if type(y) == "table" and y.k then
										fn(y)
									end
								end
							end
						end
					end
				end
			end
		end
	end

	local NULL_NODE = { k = "lit", v = NULL, s = 0, e = 0, h = 1 }
	local NO_ALIASES = table.freeze({})

	-- A WHERE or ON (n) of a SELECT with result column aliases (by lowercase name), as SQLite
	-- reads it: a name that no source of the SELECT's scope has but an alias does stands for
	-- the alias's expression, worked out again at each use. Only the nodes on the way to such
	-- a name are copied. A subquery finds the aliases through scope.outerAliases instead. In a
	-- grouped SELECT, an aggregate there, as written or through an alias, is an error that
	-- SQLite finds only after the rest of the statement: it becomes NULL and found.bad is set.
	local function withAliases(n, scope, aliases, grouped: boolean, found)
		local k = n.k
		if k == "col" then
			if n.tbl then
				return n
			end
			local lname = string.lower(n.name)
			local a = aliases[lname]
			if a == nil then
				return n
			end
			-- a column of the sources comes first; an ambiguous one fails as it compiles
			local ok, si = pcall(lookupIn, scope, nil, lname, n.name)
			if not ok or si then
				return n
			end
			if grouped and aliasAgg(a) then
				found.bad = true
				return NULL_NODE
			end
			return a
		elseif k == "lit" or k == "param" or k == "subq" or k == "exists" then
			return n
		elseif k == "call" and grouped and isAggCall(n) then
			found.bad = true
			return NULL_NODE
		elseif k == "insel" then
			local a = withAliases(n.a, scope, aliases, grouped, found)
			if a == n.a then
				return n
			end
			local c = table.clone(n)
			c.a = a
			return c
		end
		local out = nil
		for key, v in n do
			if type(v) == "table" and key ~= "tbl" then
				if v.k then
					local x = withAliases(v, scope, aliases, grouped, found)
					if x ~= v then
						out = out or table.clone(n)
						out[key] = x
					end
				else
					local list = nil
					for i, x in v do
						if type(x) == "table" then
							local y = x
							if x.k then
								y = withAliases(x, scope, aliases, grouped, found)
							else
								for j, z in x do
									if type(z) == "table" and z.k then
										local w = withAliases(z, scope, aliases, grouped, found)
										if w ~= z then
											if y == x then
												y = table.clone(x)
											end
											y[j] = w
										end
									end
								end
							end
							if y ~= x then
								list = list or table.clone(v)
								list[i] = y
							end
						end
					end
					if list then
						out = out or table.clone(n)
						out[key] = list
					end
				end
			end
		end
		return out or n
	end

	-- The aggregate that SQLite's "misuse of aggregate" names for a grouped SELECT's WHERE and
	-- ON, given their AND terms in order (WHERE's, then each ON's): SQLite codes the terms
	-- that read no column of the SELECT first, and stops after them when one fails, then the
	-- others; the last aggregate it codes is the one named. Returns its call's node, or nil when
	-- only subqueries have one.
	local function misusedCall(terms, scope, aliases)
		local first, other = nil, nil
		-- what each alias's expression gives on its own: { call, its position, reads }, so an
		-- alias used many times is walked once
		local inAlias = {}
		for _, t in terms do
			local best, bestPos, bestSub, reads = nil, -1, -1, false
			-- pos: where the alias n is part of was named, or nil outside an alias
			local function visit(n, pos: number?)
				local k = n.k
				if k == "lit" or k == "param" or k == "subq" or k == "exists" then
					return
				elseif k == "col" then
					local lname = string.lower(n.name)
					local ok, si = pcall(lookupIn, scope, n.tbl, lname, n.name)
					if not ok or si then
						reads = true
						return
					end
					local a = pos == nil and not n.tbl and aliases[lname]
					if a then
						local s = inAlias[a]
						if not s then
							local b, bp, bs, r = best, bestPos, bestSub, reads
							best, bestPos, bestSub, reads = nil, -1, -1, false
							visit(a, 0)
							s = { best, bestSub, reads }
							inAlias[a] = s
							best, bestPos, bestSub, reads = b, bp, bs, r
						end
						-- every aggregate in it counts as named where the alias is
						local p, sub = n.s, s[2]
						if s[1] and (p > bestPos or (p == bestPos and sub > bestSub)) then
							best, bestPos, bestSub = s[1], p, sub
						end
						if s[3] then
							reads = true
						end
					end
					return
				elseif k == "call" and isAggCall(n) then
					local p, sub = pos or n.s, if pos then n.s else 0
					if p > bestPos or (p == bestPos and sub > bestSub) then
						best, bestPos, bestSub = n, p, sub
					end
				elseif k == "insel" then
					visit(n.a, pos)
					return
				end
				eachKid(n, function(x)
					visit(x, pos)
				end)
			end
			visit(t, nil)
			if best then
				if reads then
					other = best
				else
					first = best
				end
			end
		end
		return first or other
	end

	-- The affinity of column ci of src, as affinityOf gives it.
	local function colAffinity(src, ci: number): (string?, boolean?, boolean?)
		if ci == 0 then
			return "num"
		end
		local col = src.tbl.cols[ci]
		local ty = col.type
		if ty == INT or ty == REAL or ty == BOOL then
			return "num", col.mixed, ty == REAL or col.real
		elseif ty == TEXT then
			return "text", col.mixed
		end
		return if col.blob then "blob" else nil
	end

	local function numAff(v)
		if type(v) == "string" then
			charge(#v)
			local n = wholeNumber(v)
			if n ~= nil then
				return n
			end
		end
		return v
	end

	local function textAff(v)
		local t = typeof(v)
		if t == "integer" or t == "number" then
			return textOf(v)
		end
		return v
	end

	local compile

	-- What the running statement found compiling subquery node n: its compiled SELECT (sel) and
	-- whether that reads columns of the queries around it (correlated), or nil.
	local function subInfo(n)
		local ctx = run.ctx
		local subs = ctx and ctx.subs
		return subs and subs[n]
	end

	-- The affinity of n: "num", "text", nil for none, or "blob" for a column of a subquery in
	-- FROM or a WITH table whose SELECTs give numbers and text, which takes no other side's
	-- text affinity. Then whether n's values can have other types than that says, as a
	-- subquery's can when it is a compound select, and whether the affinity is SQLite's REAL,
	-- which a subquery in FROM turns its column's integers into REALs for. aliases: the result
	-- columns' expressions by alias, where an alias stands for its expression (which reads
	-- table columns only)
	local function affinityOf(n, scope, aliases): (string?, boolean?, boolean?)
		if n.k == "col" then
			local a = aliases and not n.tbl and aliases[string.lower(n.name)]
			if a and not hasLocal(scope, n.name) then
				return affinityOf(a, scope)
			end
			local _, ci, src, _, as = findColumn(scope, n.tbl, n.name, true, n.s)
			if as then
				return affinityOf(as.outerAliases.exprs[string.lower(n.name)], as)
			end
			return colAffinity(src, ci)
		elseif n.k == "subq" then
			-- worked out anew each time, as the columns of a recursive WITH table that it reads
			-- get their types one by one
			local info = subInfo(n)
			if info then
				return P.exec.subAffinity(info.sel)
			end
		elseif n.k == "paren" or n.k == "collate" then
			return affinityOf(n.a, scope, aliases)
		elseif n.k == "cast" then
			if n.type == INT or n.type == REAL or n.type == BOOL then
				return "num", nil, n.type == REAL
			elseif n.type == TEXT then
				return "text"
			end
		end
		return nil
	end

	-- The affinity SQLite compares two sides with whose own are aa and ab: "num" or "text", or
	-- nil when it converts neither.
	local function pairAffinity(aa: string?, ab: string?): string?
		if aa and ab then
			return if aa == "num" or ab == "num" then "num" else nil
		end
		local aff = aa or ab
		return if aff == "blob" then nil else aff
	end

	-- What converts a side with affinity own, and mixed as affinityOf gives it, to the
	-- affinity aff of a comparison, or nil when its values need none.
	local function sideConv(aff: string?, own: string?, mixed: boolean?)
		if not aff or (own == aff and not mixed) then
			return nil
		end
		return if aff == "num" then numAff else textAff
	end

	-- compare() for two values with text affinity that can both be numbers, which SQLite then
	-- compares as numbers.
	local function compareText(a, b): number
		if type(a) == "string" or type(b) == "string" then
			return compare(textAff(a), textAff(b))
		end
		return compare(a, b)
	end

	-- What SQLite's affinity rules convert the values of a and of b with before it compares
	-- them: a function for each side that needs it, or nil, and what compares them then. Call it
	-- once both are compiled: a subquery's affinity is only known then.
	local function conversions(a, b, ctx)
		local aa, ma = affinityOf(a, ctx.scope, ctx.aliases)
		local ab, mb = affinityOf(b, ctx.scope, ctx.aliases)
		local aff = pairAffinity(aa, ab)
		if aff == "text" and (ma or mb) then
			return nil, nil, compareText
		end
		return sideConv(aff, aa, ma), sideConv(aff, ab, mb), compare
	end

	-- The compiled expression f with its value converted by conv, if there is one.
	local function converted(f, conv)
		if not conv then
			return f
		end
		return function(e)
			return conv(f(e))
		end
	end

	-- Whether n is the same for every row: literals and parameters, and operators on them.
	local function constNode(n): boolean
		local k = n.k
		if k == "lit" or k == "param" then
			return true
		elseif k == "paren" or k == "collate" or k == "cast" or k == "un" then
			return constNode(n.a)
		elseif k == "bin" then
			return constNode(n.a) and constNode(n.b)
		end
		return false
	end

	-- The AND term that compileTerms is compiling, whose sides shareTerm looks after.
	local term = nil

	-- f, the compiled form of x, which node n compares with other as its part side. When n is an
	-- AND term that a lookup may use (see termValue), the check of each row reads x's value where
	-- the lookup left it: a subquery runs once, and random() gives the lookup and the check the
	-- same number.
	local function shareTerm(n, side: any, x, f, other, ctx)
		local t = term
		if not t or t.n ~= n or constNode(x) then
			return f
		end
		while other.k == "paren" do
			other = other.a
		end
		if other.k ~= "col" then
			return f
		elseif x.k == "col" and findColumn(ctx.scope, x.tbl, x.name, true, x.s) then
			return f
		end
		local cell = { on = false, v = nil, fn = f }
		t.cells = t.cells or {}
		t.cells[side] = cell
		return function(e)
			if cell.on then
				return cell.v
			end
			return f(e)
		end
	end

	-- The value of x, part side of AND term t, for a lookup of rows: a function that works it out
	-- once for all the rows it finds, and the cell it leaves the value in for their check, or nil
	-- when the check works it out by itself.
	local function termValue(t, side: any, x, ctx)
		local cell = t.cells and t.cells[side]
		if not cell then
			return compile(x, ctx), nil
		end
		local f = cell.fn
		return function(e)
			local v = f(e)
			cell.v, cell.on = v, true
			return v
		end, cell
	end

	-- Compiles both sides of comparison n with SQLite's affinity rules applied, and returns them
	-- and what compares their values.
	local function comparePair(n, ctx)
		local a, b = n.a, n.b
		local fa, fb = compile(a, ctx), compile(b, ctx)
		fa, fb = shareTerm(n, "a", a, fa, b, ctx), shareTerm(n, "b", b, fb, a, ctx)
		local ca, cb, comp = conversions(a, b, ctx)
		return converted(fa, ca), converted(fb, cb), comp
	end

	local CMP = {
		["="] = function(c)
			return c == 0
		end,
		["!="] = function(c)
			return c ~= 0
		end,
		["<"] = function(c)
			return c < 0
		end,
		["<="] = function(c)
			return c <= 0
		end,
		[">"] = function(c)
			return c > 0
		end,
		[">="] = function(c)
			return c >= 0
		end,
	}

	local function castTo(ty: string, v)
		if v == NULL then
			return NULL
		end
		if ty == INT then
			return toIntValue(v)
		elseif ty == REAL then
			local n = numeric(v)
			return asReal(n)
		elseif ty == TEXT then
			return textOf(v)
		elseif ty == BOOL then
			return truthy(v)
		end
		local c = convert(ty, v)
		if c == nil then
			fail("can't convert a %s value to %s", string.upper(kindOf(v)), ty)
		end
		return c
	end

	-- A hash key that values comparing equal share: numbers (and booleans) by their REAL
	-- value, text as itself, others by their text with a prefix. NaN keys are not equal to
	-- themselves, so callers fall back to comparing one by one.
	local function hashKey(v)
		local t = typeof(v)
		if t == "integer" then
			return integer.tonumber(v)
		elseif t == "number" or t == "string" then
			return v
		elseif t == "boolean" then
			return if v then 1 else 0
		end
		return "\0" .. kindOf(v) .. (textOf(v) :: string)
	end

	local function paramValue(params, n)
		local v
		if type(n.name) == "number" then
			v = params and params[n.name]
		else
			-- test each spelling with ~= nil: a parameter of false is a value
			if params then
				for _, key in { n.name, ":" .. n.name, "@" .. n.name, "$" .. n.name } do
					v = params[key]
					if v ~= nil then
						break
					end
				end
			end
			if v == nil and params and n.pos then
				v = params[n.pos]
			end
		end
		-- as SQLite binds them: text longer than a value may be is refused, so that no function
		-- or LIKE works on more
		if type(v) == "string" and #v > MAX_TEXT then
			fail(
				"string or blob too big: parameter %s holds %d bytes, the most is %d",
				if type(n.name) == "number" then "?" .. n.name else n.name,
				#v,
				MAX_TEXT
			)
		end
		return fromLua(v)
	end

	-- Notes in scope s that it reads column ci of source si of the query `up` scopes above it,
	-- in s.outerRefs: { { up, si, ci } }, or false once they are too many to key a result by.
	local MAX_OUTER_REFS = 8
	local function noteOuter(s, up: number, si: number, ci: number)
		local refs = s.outerRefs
		if refs == false then
			return
		end
		if refs == nil then
			refs = {}
			s.outerRefs = refs
		end
		for _, r in refs do
			if r[1] == up and r[2] == si and r[3] == ci then
				return
			end
		end
		if #refs >= MAX_OUTER_REFS then
			s.outerRefs = false
			return
		end
		table.insert(refs, { up, si, ci })
	end

	-- A copy of alias expression a of its own for one use (see FRESH), compiled in ctx as the
	-- result columns are: without the aliases.
	local function freshCopy(a, ctx)
		local scope = ctx.scope
		local al, fns, names, memo = ctx.aliases, ctx.aliasFns, ctx.aliasNames, ctx.aliasMemo
		local oa = scope.outerAliases
		if al ~= nil or fns ~= nil or names ~= nil or memo ~= nil then
			ctx.aliases, ctx.aliasFns, ctx.aliasNames, ctx.aliasMemo = nil, nil, nil, nil
		end
		scope.outerAliases = nil
		local f = compile(a, ctx)
		if al ~= nil or fns ~= nil or names ~= nil or memo ~= nil then
			ctx.aliases, ctx.aliasFns, ctx.aliasNames, ctx.aliasMemo = al, fns, names, memo
		end
		scope.outerAliases = oa
		return f
	end

	compile = function(n, ctx)
		-- each node compiled counts as work, so compiling is held to the time limit too
		local ck = ctx.clock
		if ck then
			local u = ck.n + 1
			ck.n = u
			if u % 256 == 0 and os.clock() > ck.deadline then
				overTime(ck)
			end
		end
		-- an alias's expression put in WHERE or ON (see withAliases) compiles once, but for
		-- one marked true (see FRESH)
		local memo = ctx.aliasMemo
		if memo then
			local f = memo[n]
			if f == true then
				return aliasUse(n, freshCopy(n, ctx))
			elseif f then
				return aliasUse(n, f)
			elseif f == false then
				memo[n] = nil
				f = compile(n, ctx)
				memo[n] = f
				return aliasUse(n, f)
			end
		end
		local k = n.k
		if k == "lit" then
			local v = n.v
			return function()
				return v
			end
		elseif k == "param" then
			if ctx.check then
				failAt(n.s, "parameters prohibited in CHECK constraints")
			end
			local v = paramValue(ctx.params, n)
			return function()
				return v
			end
		elseif k == "paren" or k == "collate" then
			return compile(n.a, ctx)
		elseif k == "col" then
			-- a result column's alias, where no column of the tables has the name: its compiled
			-- form (made once, without the aliases, as an alias stands for its expression)
			if ctx.aliases and not n.tbl then
				local lname = string.lower(n.name)
				local a = ctx.aliases[lname]
				if a and not hasLocal(ctx.scope, n.name) then
					-- in an aggregate's arguments, an alias of an aggregate is an error
					if ctx.inAgg and aliasAgg(a) then
						failAt(
							n.s,
							"misuse of aliased aggregate %s",
							ctx.aliasNames and ctx.aliasNames[lname] or n.name
						)
					end
					if FRESH[a] and not ctx.sharedAliases then
						return aliasUse(a, freshCopy(a, ctx))
					end
					return aliasUse(a, ctx.aliasFns[lname])
				end
			end
			local si, ci, _, depth, as = findColumn(ctx.scope, n.tbl, n.name, true, n.s)
			local refs = ctx.aggRefs
			if as then
				-- an alias of the query `depth` scopes up, worked out on that query's row
				local lname = string.lower(n.name)
				local oa = as.outerAliases
				local a = oa.exprs[lname]
				-- in an aggregate's arguments of that query, as in the query's own
				if as.inAggArgs and aliasAgg(a) then
					failAt(
						n.s,
						"misuse of aliased aggregate %s",
						oa.names and oa.names[lname] or n.name
					)
				end
				if oa.grouped and aliasAgg(a) then
					-- in that query's WHERE or ON: an error once that query has compiled
					local why = oa.misuse and oa.misuse[lname]
					if why == nil then
						why = misusedCall({ a }, as, NO_ALIASES) or false
						oa.misuse = oa.misuse or {}
						oa.misuse[lname] = why
					end
					oa.bad = why or oa.bad
					return function()
						return NULL
					end
				end
				local fn = oa.fns and oa.fns[lname]
				if FRESH[a] and not oa.shared then
					fn = freshCopy(a, oa.ctx)
				elseif not fn then
					-- compiled once for every use
					local memo = oa.memo
					if not memo then
						memo = {}
						oa.memo = memo
					end
					fn = memo[lname]
					if not fn then
						fn = compile(a, oa.ctx)
						memo[lname] = fn
					end
				end
				if refs then
					refs.outer = true
				end
				local s = ctx.scope
				for _ = 1, depth do
					s.correlated, s.outerRefs = true, false
					s = s.parent
				end
				-- each call works the alias out again, which an alias of aliases makes grow
				-- with each level, so a call counts as the work of a function call and of the
				-- expression's size (see aliasUse)
				local bytes = math.max((a.e or 0) - (a.s or 0) + 1, 1) * 64
				return function(e)
					charge(bytes)
					local x = e
					for _ = 1, depth do
						x = x.up
					end
					return fn(x)
				end
			end
			if depth == 0 then
				if refs then
					refs.here = true
				end
				return function(e)
					return e[si][ci]
				end
			end
			-- a column of a query around this one: every scope in between reads it, and the
			-- row comes from the env of the query that has it, `up` once per scope
			if refs then
				refs.outer = true
			end
			local s = ctx.scope
			for j = 1, depth do
				s.correlated = true
				noteOuter(s, depth - j + 1, si, ci)
				s = s.parent
			end
			if depth == 1 then
				return function(e)
					return e.up[si][ci]
				end
			end
			return function(e)
				local x = e
				for _ = 1, depth do
					x = x.up
				end
				return x[si][ci]
			end
		elseif k == "star" then
			failAt(n.s, "%s.* is only allowed in a result column list", n.tbl)
		elseif k == "un" then
			local f = compile(n.a, ctx)
			if n.op == "-" then
				return function(e)
					local v = f(e)
					if v == NULL then
						return NULL
					end
					v = numeric(v)
					if isInt(v) then
						if v == INT_MIN then
							return -integer.tonumber(v)
						end
						return -v
					end
					return -v
				end
			elseif n.op == "+" then
				return f
			end
			return function(e)
				local v = f(e)
				if v == NULL then
					return NULL
				end
				return integer.bnot(toIntValue(v))
			end
		elseif k == "bin" then
			local op = n.op
			if ARROWS[op] then
				needJson("the " .. op .. " operator", n.s)
			end
			local fa, fb = compile(n.a, ctx), compile(n.b, ctx)
			if ARROWS[op] then
				return jsonForm(n, ARROWS[op], { n.a, n.b }, { fa, fb })
			end
			if op == "||" then
				return function(e)
					local a, b = fa(e), fb(e)
					if a == NULL or b == NULL then
						return NULL
					end
					local x, y = textArg(a), textArg(b)
					checkSize(#x + #y)
					charge(#x + #y)
					return x .. y
				end
			elseif op == "&" or op == "|" or op == "<<" or op == ">>" then
				return function(e)
					return bitop(op, fa(e), fb(e))
				end
			end
			return function(e)
				return arith(op, fa(e), fb(e))
			end
		elseif k == "cmp" then
			local fa, fb, comp = comparePair(n, ctx)
			local test = CMP[n.op]
			return function(e)
				local a, b = fa(e), fb(e)
				if a == NULL or b == NULL then
					return NULL
				end
				return if test(comp(a, b)) then I1 else I0
			end
		elseif k == "is" and n.truth ~= nil then
			-- IS TRUE and IS FALSE test for truth, as WHERE does, and never give NULL
			local f = compile(n.a, ctx)
			local want, neg = n.truth, n.neg
			return function(e)
				local v = f(e)
				return if (v ~= NULL and truthy(v) == want) ~= neg then I1 else I0
			end
		elseif k == "is" then
			local fa, fb, comp = comparePair(n, ctx)
			local neg = n.neg
			return function(e)
				local a, b = fa(e), fb(e)
				local same
				if a == NULL or b == NULL then
					same = a == b
				else
					same = comp(a, b) == 0
				end
				return if same ~= neg then I1 else I0
			end
		elseif k == "isnull" then
			local f = compile(n.a, ctx)
			local neg = n.neg
			return function(e)
				return if (f(e) == NULL) ~= neg then I1 else I0
			end
		elseif k == "and" or k == "or" then
			local fa, fb = compile(n.a, ctx), compile(n.b, ctx)
			local isAnd = k == "and"
			return function(e)
				local a = fa(e)
				local an = a == NULL
				local at = not an and truthy(a)
				if isAnd and not an and not at then
					return I0
				elseif not isAnd and at then
					return I1
				end
				local b = fb(e)
				local bn = b == NULL
				local bt = not bn and truthy(b)
				if isAnd then
					if not bn and not bt then
						return I0
					end
					if an or bn then
						return NULL
					end
					return I1
				end
				if bt then
					return I1
				end
				if an or bn then
					return NULL
				end
				return I0
			end
		elseif k == "not" then
			local f = compile(n.a, ctx)
			return function(e)
				local v = f(e)
				if v == NULL then
					return NULL
				end
				return if truthy(v) then I0 else I1
			end
		elseif k == "in" then
			local fa = compile(n.a, ctx)
			local neg = n.neg
			local ck = ctx.clock or newClock()
			local allConst = #n.list > 0
			for _, x in n.list do
				if not constNode(x) then
					allConst = false
				end
			end
			-- the left side alone decides how each value is converted
			local own, mixed = affinityOf(n.a, ctx.scope, ctx.aliases)
			local aff = pairAffinity(own, nil)
			local comp = compare
			if aff == "text" and mixed and (#n.list < 3 or not allConst) then
				-- SQLite compares with each value of such a list, and looks others up as text
				aff, comp, allConst = nil, compareText, false
			end
			fa = converted(fa, sideConv(aff, own, mixed))
			local fs = {}
			for i, x in n.list do
				local f = shareTerm(n, i, x, compile(x, ctx), n.a, ctx)
				fs[i] = converted(f, sideConv(aff, affinityOf(x, ctx.scope, ctx.aliases)))
			end
			-- a list of constants becomes a hash set, built on the first row
			local buckets, listNull, listNaN = nil, false, false
			local function build(e)
				buckets = {}
				for _, f in fs do
					local v = f(e)
					if v == NULL then
						listNull = true
					else
						local key = hashKey(v)
						if key ~= key then
							listNaN = true
						else
							local b = buckets[key]
							if not b then
								b = {}
								buckets[key] = b
							end
							table.insert(b, v)
						end
					end
				end
			end
			return function(e)
				if #fs == 0 then
					return if neg then I1 else I0
				end
				local a = fa(e)
				if a == NULL then
					return NULL
				end
				if allConst then
					if not buckets then
						build(e)
					end
					local key = hashKey(a)
					if key == key and not listNaN then
						local b = buckets[key]
						if b then
							for _, v in b do
								if compare(a, v) == 0 then
									return if neg then I0 else I1
								end
							end
						end
						if listNull then
							return NULL
						end
						return if neg then I1 else I0
					end
				end
				local sawNull = false
				for _, f in fs do
					tick(ck)
					local v = f(e)
					if v == NULL then
						sawNull = true
					elseif comp(a, v) == 0 then
						return if neg then I0 else I1
					end
				end
				if sawNull then
					return NULL
				end
				return if neg then I1 else I0
			end
		elseif k == "between" then
			-- each bound may convert the value in its own way
			local fa, flo, fhi = compile(n.a, ctx), compile(n.lo, ctx), compile(n.hi, ctx)
			flo = shareTerm(n, "lo", n.lo, flo, n.a, ctx)
			fhi = shareTerm(n, "hi", n.hi, fhi, n.a, ctx)
			local low, clo, compLow = conversions(n.a, n.lo, ctx)
			local high, chi, compHigh = conversions(n.a, n.hi, ctx)
			flo, fhi = converted(flo, clo), converted(fhi, chi)
			local neg = n.neg
			return function(e)
				local a, lo, hi = fa(e), flo(e), fhi(e)
				local r1 = if a == NULL or lo == NULL
					then NULL
					elseif compLow(if low then low(a) else a, lo) >= 0 then I1
					else I0
				local r2 = if a == NULL or hi == NULL
					then NULL
					elseif compHigh(if high then high(a) else a, hi) <= 0 then I1
					else I0
				local r
				if r1 == I0 or r2 == I0 then
					r = I0
				elseif r1 == NULL or r2 == NULL then
					r = NULL
				else
					r = I1
				end
				if neg and r ~= NULL then
					r = if r == I1 then I0 else I1
				end
				return r
			end
		elseif k == "like" then
			local fa, fp = compile(n.a, ctx), compile(n.pat, ctx)
			local fe = n.esc and compile(n.esc, ctx)
			local neg, glob = n.neg, n.glob
			local lastPat, lastPieces = nil, nil
			local tokPat, tokEsc, tokList = nil, nil, nil
			local ck = ctx.clock or newClock()
			return function(e)
				local a, p = fa(e), fp(e)
				if a == NULL or p == NULL then
					return NULL
				end
				if not fe then
					-- the common case: no ESCAPE and no single-character wildcard
					local pat = textArg(p)
					if pat ~= lastPat then
						lastPat = pat
						lastPieces = wildcardPieces(if glob then pat else string.lower(pat), glob)
							or false
					end
					if lastPieces then
						local s = textArg(a)
						-- counted as likeRun would count it at least: a step per byte
						charge(#s + #pat)
						likeDone(ck, #s)
						if not glob then
							s = string.lower(s)
						end
						return if piecesMatch(s, lastPieces) ~= neg then I1 else I0
					end
				end
				local es
				if fe then
					local ev = fe(e)
					if ev == NULL then
						return NULL
					end
					es = textArg(ev)
					if utf8len(es) ~= 1 then
						fail("ESCAPE expression must be a single character")
					end
				end
				local pat = textArg(p)
				if pat ~= tokPat or es ~= tokEsc then
					tokPat, tokEsc = pat, es
					tokList = likeTokens(pat, es, glob) or false
				end
				local m = false
				local s = textArg(a)
				charge(#s + #pat)
				if tokList then
					if not glob then
						s = string.lower(s)
					end
					m = likeRun(s, tokList, ck)
				end
				return if m ~= neg then I1 else I0
			end
		elseif k == "regexp" then
			needRegex("REGEXP", n.s)
			local fa, fp = compile(n.a, ctx), compile(n.pat, ctx)
			local neg = n.neg
			return function(e)
				local a, p = fa(e), fp(e)
				if a == NULL or p == NULL then
					return NULL
				end
				local s, pat = textArg(a), textArg(p)
				-- a match reads the whole text first, which the step budget doesn't count
				charge(#s + #pat)
				return if regexTest(s, pat, "") ~= neg then I1 else I0
			end
		elseif k == "case" then
			local base = n.base and compile(n.base, ctx)
			local ws = {}
			for i, w in n.whens do
				local fw, ft = compile(w[1], ctx), compile(w[2], ctx)
				local cb, cw, comp = nil, nil, nil
				if base then
					cb, cw, comp = conversions(n.base, w[1], ctx)
				end
				ws[i] = { converted(fw, cw), ft, cb, comp }
			end
			local els = if n.els then compile(n.els, ctx) else nil
			return function(e)
				local b = base and base(e)
				for _, w in ws do
					local v = w[1](e)
					if base then
						local conv = w[3]
						if
							b ~= NULL
							and v ~= NULL
							and w[4](if conv then conv(b) else b, v) == 0
						then
							return w[2](e)
						end
					elseif truthy(v) then
						return w[2](e)
					end
				end
				if els then
					return els(e)
				end
				return NULL
			end
		elseif k == "cast" then
			local f = compile(n.a, ctx)
			local ty = n.type
			return function(e)
				return castTo(ty, f(e))
			end
		elseif k == "call" then
			local name = n.name
			if isAggCall(n) then
				if not ctx.aggs or ctx.inAgg then
					failAt(n.s, "misuse of aggregate function %s()", n.written or name)
				end
				local inner = table.clone(ctx)
				inner.aggs, inner.inAgg, inner.aggRefs, inner.aliasMemo = nil, true, {}, nil
				local argFns = {}
				-- a subquery in the arguments finds this query's aliases through its scope
				local sc = ctx.scope
				local wasIn = sc.inAggArgs
				sc.inAggArgs = true
				for i, a in n.args do
					argFns[i] = compile(a, inner)
				end
				sc.inAggArgs = wasIn
				if inner.aggRefs.outer and not inner.aggRefs.here then
					-- SQLite would count it in the outer query
					failAt(
						n.s,
						"an aggregate of only an outer query's columns is not supported %s",
						"in a subquery"
					)
				end
				if name == "count" and not n.star and #argFns ~= 1 then
					failAt(n.s, "wrong number of arguments to function count()")
				end
				if
					(
						name == "sum"
						or name == "total"
						or name == "avg"
						or name == "min"
						or name == "max"
					) and #argFns ~= 1
				then
					failAt(n.s, "wrong number of arguments to function %s()", name)
				end
				if name == "group_concat" or name == "string_agg" then
					if #argFns < 1 or #argFns > 2 then
						failAt(n.s, "wrong number of arguments to function %s()", name)
					end
				end
				local jsonArgs = JSON_AGGS[name]
				local flags = nil
				if jsonArgs then
					needJson(name, n.s)
					if n.star or #argFns ~= jsonArgs then
						failAt(n.s, "wrong number of arguments to function %s()", name)
					end
					if n.distinct and jsonArgs > 1 then
						failAt(n.s, "DISTINCT aggregates must have exactly one argument")
					end
					-- each argument's form that tells whether it is JSON text, as jsonForm reads
					-- them, sets its flag as the row's value is read
					flags = { false, false }
					for i, a in n.args do
						local form = J.jsonFormOf(a)
						if form then
							argFns[i] = function(e)
								local v, isJson = form(e)
								flags[i] = isJson
								return v
							end
						end
					end
				end
				table.insert(ctx.aggs, {
					name = name,
					args = argFns,
					star = n.star,
					distinct = n.distinct,
					node = n,
					flags = flags,
				})
				local slot = #ctx.aggs
				local function get(e)
					return e.aggv[slot]
				end
				if jsonArgs then
					J.markJson(n, get)
				end
				return get
			end
			local fn = FUNCS[name]
			if not fn then
				failAt(n.s, "no such function: %s", name)
			end
			local vol = VOLATILE[name]
			-- a CHECK constraint must give the same answer for a row each time; a call that may
			-- read the clock or a time zone fails when it does (see db_dates.luau)
			local pure = ctx.check and vol
			if pure and (vol == true or vol(n, true)) then
				failAt(n.s, "non-deterministic use of %s() in a CHECK constraint", name)
			end
			local f = if pure
				then function(args, count)
					return fn(args, count, name)
				end
				else fn
			if vol == true or (vol and vol(n)) then
				-- a query that calls it, and every query around it, gives other rows each run
				local s = ctx.scope
				while s do
					s.volatile = true
					s = s.parent
				end
			end
			local need = NEEDS[name]
			if need then
				need(name, n.s)
			end
			FUNC_ARITY[name](#n.args, n.s)
			local argFns = {}
			for i, a in n.args do
				argFns[i] = compile(a, ctx)
			end
			if JSON_FUNCS[name] then
				return jsonForm(n, f, n.args, argFns)
			end
			local count = #argFns
			if name == "coalesce" or name == "ifnull" or name == "iif" then
				return function(e)
					charge(0)
					if name == "iif" then
						if truthy(argFns[1](e)) then
							return argFns[2](e)
						end
						return argFns[3](e)
					end
					for i = 1, count do
						local v = argFns[i](e)
						if v ~= NULL then
							return v
						end
					end
					return NULL
				end
			end
			local function call(e)
				local args = table.create(count)
				local bytes = 0
				for i = 1, count do
					local v = argFns[i](e)
					args[i] = v
					if type(v) == "string" then
						bytes += #v
					end
				end
				chargeArgs(name, bytes)
				return f(args, count)
			end
			if STABLE[name] then
				for _, a in n.args do
					if not constNode(a) then
						return call
					end
				end
				-- the value of the statement it was worked out in (run.ctx)
				local memoCtx, memo = nil, nil
				return function(e)
					local c = run.ctx
					if c ~= nil and c == memoCtx then
						return memo
					end
					local v = call(e)
					memoCtx, memo = c, v
					return v
				end
			end
			return call
		elseif k == "subq" or k == "exists" or k == "insel" then
			if ctx.check then
				failAt(n.s, "subqueries prohibited in CHECK constraints")
			end
			return P.exec.subquery(n, ctx)
		end
		fail("can't evaluate %s", tostring(k))
	end

	-- Whether n reads no column of the sources from index `from` on.
	local function independent(n, scope, from: number): boolean
		if type(n) ~= "table" then
			return true
		end
		local ck = run.clock
		if ck then
			tick(ck)
		end
		if n.k == "col" then
			local ok, si, _, _, depth = pcall(findColumn, scope, n.tbl, n.name)
			if not ok then
				return false
			end
			-- a column of an outer query stays the same while this one runs
			return depth > 0 or si < from
		end
		if n.k == "call" and isAggCall(n) then
			return false
		end
		if n.k == "subq" or n.k == "exists" or n.k == "insel" then
			-- only a subquery that reads no outer query, compiled by this statement
			local info = subInfo(n)
			if not info or info.correlated then
				return false
			end
			return n.k ~= "insel" or independent(n.a, scope, from)
		end
		for key, v in n do
			if type(v) == "table" and key ~= "tbl" then
				if v.k then
					if not independent(v, scope, from) then
						return false
					end
				else
					for _, x in v do
						if type(x) == "table" then
							if x.k then
								if not independent(x, scope, from) then
									return false
								end
							else
								for _, y in x do
									if
										type(y) == "table"
										and y.k
										and not independent(y, scope, from)
									then
										return false
									end
								end
							end
						end
					end
				end
			end
		end
		return true
	end

	local function conjuncts(n, out)
		if not n then
			return out
		end
		if n.k == "and" then
			conjuncts(n.a, out)
			conjuncts(n.b, out)
		elseif n.k == "paren" then
			conjuncts(n.a, out)
		else
			if #out >= LIMITS.conjuncts then
				fail("too many AND terms in one WHERE or ON: the most is %d", LIMITS.conjuncts)
			end
			table.insert(out, n)
		end
		return out
	end

	-- The AND terms of n, a WHERE or ON (nil for none), compiled in ctx: a list of { n (its node),
	-- f (its compiled form), cells (see shareTerm) }.
	local function compileTerms(n, ctx)
		local terms = conjuncts(n, {})
		local outer = term
		for i, c in terms do
			local t = { n = c, f = nil, cells = nil }
			local k = c.k
			local shared = (k == "cmp" and c.op ~= "!=")
				or ((k == "between" or k == "in") and not c.neg)
			term = if shared then t else nil
			t.f = compile(c, ctx)
			terms[i] = t
		end
		term = outer
		return terms
	end

	return {
		affinityOf = affinityOf,
		AGGS = AGGS,
		aliasAgg = aliasAgg,
		colAffinity = colAffinity,
		compile = compile,
		compileTerms = compileTerms,
		conjuncts = conjuncts,
		findColumn = findColumn,
		FRESH = FRESH,
		hashKey = hashKey,
		hasAgg = hasAgg,
		independent = independent,
		misusedCall = misusedCall,
		numAff = numAff,
		pairAffinity = pairAffinity,
		sideConv = sideConv,
		termValue = termValue,
		withAliases = withAliases,
	}
end

return M
