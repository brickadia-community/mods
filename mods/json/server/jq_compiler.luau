--!nonstrict
-- The compiler: a parsed filter to Luau closures, in value mode and in path mode. It owns
-- the registries the builtins fill (BUILTINS, PATH_BUILTINS, and FORMATS).

-- tells query.luau that this part has loaded again
require("./jq_stamp").loaded = os.clock()

local Json = require("./json")

local sub, format = string.sub, string.format
local concat, insert = table.concat, table.insert

local M = {}

function M.make(P)
	local null = Json.null
	local V = P.values
	local checkBytes, dumpTrunc, jqFail, keysOf = V.checkBytes, V.dumpTrunc, V.jqFail, V.keysOf
	local kind, newArray, objectFrom, spend = V.kind, V.newArray, V.objectFrom, V.spend
	local layer, tick, tojson, truthy = V.layer, V.tick, V.tojson, V.truthy
	local Pa = P.parser
	local syntaxError = Pa.syntaxError
	local Pt = P.paths
	local ARITH, CMP, delpaths, getpath = Pt.ARITH, Pt.CMP, Pt.delpaths, Pt.getpath
	local index, negate, setpath, sliceObject = Pt.index, Pt.negate, Pt.setpath, Pt.sliceObject

	------------------------------------------------------------------------------
	-- Compiler. A compiled filter is f(input, env, emit) -> stop; emit(v) -> stop. A path
	-- filter is f(input, path, env, emit) with emit(v, path) -> stop. env is a chain of
	-- frames { v, up }.

	local compile, compilePath
	-- set while Jq.compile runs: compiling counts a step per node then. A function body compiled
	-- on its first call, during a run, doesn't count, so a run takes the same steps every time.
	local counting = false

	local function setCounting(on: boolean)
		counting = on
	end

	-- The path of a value that is not a place in the input (path(1), path(tojson)). jq only
	-- complains when such a value is indexed or comes out of path(f).
	local NOT_PATH = table.freeze({})

	local function realPath(v, p)
		if p == NOT_PATH then
			jqFail(format("Invalid path expression with result %s", dumpTrunc(v)))
		end
		return p
	end

	local function checkAccess(t, p, key)
		if p == NOT_PATH then
			jqFail(
				format(
					"Invalid path expression near attempt to access element %s of %s",
					dumpTrunc(key),
					dumpTrunc(t)
				)
			)
		end
	end

	local function checkIterate(t, p)
		if p == NOT_PATH then
			jqFail(
				format("Invalid path expression near attempt to iterate through %s", dumpTrunc(t))
			)
		end
	end

	local function extend(path, k)
		spend(#path)
		local p = table.clone(path)
		p[#p + 1] = k
		return p
	end

	local function frameAt(env, depth: number)
		if depth >= 8 then
			spend(depth // 8)
		end
		for _ = 1, depth do
			env = env.up
		end
		return env
	end

	-- a name's distance from its use, which looking it up walks
	local function lookupCost(depth: number)
		if counting and depth >= 8 then
			spend(depth // 8)
		end
	end

	-- Scopes at compile time: { kind = "var"|"func"|"param", name, arity, up, ... }; each
	-- entry but static functions stands for one runtime frame.
	local function lookupVar(scope, name: string)
		local depth = 0
		while scope do
			if scope.kind == "var" and scope.name == name then
				lookupCost(depth)
				return depth
			end
			if not scope.static then
				depth += 1
			end
			scope = scope.up
		end
		lookupCost(depth)
		return nil
	end

	local function lookupFunc(scope, name: string, arity: number)
		local depth = 0
		while scope do
			if
				(scope.kind == "func" or scope.kind == "param")
				and scope.name == name
				and scope.arity == arity
			then
				lookupCost(depth)
				return scope, depth
			end
			if not scope.static then
				depth += 1
			end
			scope = scope.up
		end
		lookupCost(depth)
		return nil, nil
	end

	local BUILTINS = {} -- "name/arity" -> function(input, env, emit, args)
	local PATH_BUILTINS = {} -- "name/arity" -> function(input, path, env, emit, args)

	-- the outputs of f on input, as a list
	local function collect(f, input, env)
		local out = {}
		f(input, env, function(v)
			out[#out + 1] = v
			return false
		end)
		return out
	end

	-- parts that are one value, and pay for it as soon as they run. A part that starts with one
	-- pays nothing itself to start; any other pays layer(), so that starting many parts inside
	-- each other is never free.
	local ONE_VALUE = { id = true, lit = true, var = true }

	-- binary operators with generator operands: the right side runs outermost
	local function binaryGen(node, scope, op)
		local fa, fb = compile(node.a, scope), compile(node.b, scope)
		local paid = ONE_VALUE[node.b.k]
		return function(input, env, emit)
			if not paid then
				layer()
			end
			return fb(input, env, function(b)
				return fa(input, env, function(a)
					tick()
					return emit(op(a, b))
				end)
			end)
		end
	end

	-- the format function for @name
	local FORMATS = {}

	local function applyFormat(name: string, v)
		local f = FORMATS[name]
		if not f then
			jqFail(name .. " is not a valid format")
		end
		return f(v)
	end

	-- a key that is a constant but not a string fails at compile time, as in jq
	local function constantKey(node)
		if node.k == "lit" and kind(node.v) ~= "string" then
			syntaxError(format("Cannot use %s (%s) as object key", kind(node.v), dumpTrunc(node.v)))
		end
	end

	-- Returns the scope after binding pat's variables and binder(value, input, env, k), which
	-- calls k with the new env. As jq: array elements bind from the last, object entries in
	-- order, and the first binding of a repeated name is the one the body sees.
	local function bindPattern(pat, scope, seen)
		seen = seen or {}
		local function varScope(name: string, up)
			local first = not seen[name]
			seen[name] = true
			return { kind = "var", name = if first then name else "\0" .. name, up = up }
		end
		if pat.k == "pvar" then
			return varScope(pat.name, scope),
				function(value, input, env, k)
					return k({ v = value, up = env })
				end
		elseif pat.k == "parray" then
			local n = #pat.items
			local binders = {}
			local s = scope
			for i = n, 1, -1 do
				s, binders[i] = bindPattern(pat.items[i], s, seen)
			end
			return s,
				function(value, input, env, k)
					spend(n)
					local function step(i, e)
						if i < 1 then
							return k(e)
						end
						return binders[i](index(value, i - 1), input, e, function(e2)
							return step(i - 1, e2)
						end)
					end
					return step(n, env)
				end
		end
		local parts = {}
		local s = scope
		for i, entry in pat.entries do
			constantKey(entry.key)
			local keyF = compile(entry.key, s)
			local hasVar, sub_ = false, nil
			if entry.var then
				s = varScope(entry.var, s)
				hasVar = true
			end
			if entry.pat then
				s, sub_ = bindPattern(entry.pat, s, seen)
			end
			parts[i] = { keyF, hasVar, sub_ }
		end
		return s,
			function(value, input, env, k)
				local function step(i, e)
					if i > #parts then
						return k(e)
					end
					local p = parts[i]
					return p[1](input, e, function(key)
						if kind(key) ~= "string" then
							jqFail(format("Cannot index %s with %s", kind(value), kind(key)))
						end
						local v = index(value, key)
						local e2 = e
						if p[2] then
							e2 = { v = v, up = e2 }
						end
						if p[3] then
							return p[3](v, input, e2, function(e3)
								return step(i + 1, e3)
							end)
						end
						return step(i + 1, e2)
					end)
				end
				return step(1, env)
			end
	end

	local function tryWrap(f, catchF)
		-- errors raised by the continuation pass through: only f's own errors are caught
		return function(input, env, emit)
			tick()
			local token = {}
			local ok, res = pcall(f, input, env, function(v)
				tick()
				local ok2, r2 = pcall(emit, v)
				if ok2 then
					return r2
				end
				error({ passthrough = r2, token = token }, 0)
			end)
			if ok then
				return res
			end
			if type(res) == "table" and res.token == token then
				spend(V.FAIL_STEPS)
				error(res.passthrough, 0)
			end
			-- an outer try's passthrough, a work limit or a Lua error: not for this try
			if not Json.isError(res) or res.kind ~= "QueryError" then
				error(res, 0)
			end
			if catchF then
				return catchF(res.value, env, emit)
			end
			return false
		end
	end

	-- f compiled in path mode on first use: most arguments never run as paths
	local function lazyPath(node, scope)
		local fp = nil
		return function(input, path, env, emit)
			if not fp then
				fp = compilePath(node, scope)
			end
			return fp(input, path, env, emit)
		end
	end

	local function compileCall(node, scope)
		local name, args = node.name, node.args
		local arity = #args
		local entry, depth = lookupFunc(scope, name, arity)
		if entry then
			if entry.kind == "param" then
				-- a filter parameter: { fn, env } in the frame
				return function(input, env, emit)
					layer()
					local cl = frameAt(env, depth).v
					return cl[1](input, cl[2], emit)
				end
			end
			local argFns, argPaths = {}, {}
			for i, a in args do
				argFns[i] = compile(a, scope)
				argPaths[i] = lazyPath(a, scope)
			end
			local def = entry
			local cost = 1 + arity // 2
			return function(input, env, emit)
				spend(cost)
				local defEnv = if def.static then def.static else frameAt(env, depth)
				local callEnv = defEnv
				for i = 1, arity do
					callEnv = { v = { argFns[i], env, argPaths[i] }, up = callEnv }
				end
				return def.body(input, callEnv, emit)
			end
		end
		local key = name .. "/" .. arity
		local native = BUILTINS[key]
		if not native then
			syntaxError(format("%s/%d is not defined", name, arity))
		end
		local argFns = {}
		for i, a in args do
			argFns[i] = compile(a, scope)
		end
		return function(input, env, emit)
			return native(input, env, emit, argFns)
		end
	end

	-- Defines a function in scope; returns the new scope (the entry). Its path-mode body
	-- compiles on first use.
	local function defineFunc(def, scope, static)
		local entry =
			{ kind = "func", name = def.name, arity = #def.params, up = scope, static = static }
		local bodyScope = entry
		for _, p in def.params do
			bodyScope = { kind = "param", name = p.name, arity = 0, up = bodyScope }
		end
		local varNames = {}
		for i, p in def.params do
			if p.var then
				insert(varNames, { i, p.name })
			end
		end
		for _, vn in varNames do
			bodyScope = { kind = "var", name = vn[2], up = bodyScope }
		end
		local compiled = nil
		local pathCompiled = nil
		local nparams = #def.params
		local function bindVars(input, env, k)
			-- $params: run each argument (first outermost) and bind its values
			local function step(i, e)
				if i > #varNames then
					return k(e)
				end
				local idx = varNames[i][1]
				-- the param frame for argument idx sits (nparams - idx) frames above the base
				local cl = frameAt(e, (i - 1) + (nparams - idx)).v
				return cl[1](input, cl[2], function(v)
					return step(i + 1, { v = v, up = e })
				end)
			end
			return step(1, env)
		end
		entry.body = function(input, env, emit)
			if not compiled then
				compiled = compile(def.body, bodyScope)
			end
			if #varNames == 0 then
				return compiled(input, env, emit)
			end
			return bindVars(input, env, function(e)
				return compiled(input, e, emit)
			end)
		end
		entry.pathBody = function(input, path, env, emit)
			if not pathCompiled then
				pathCompiled = compilePath(def.body, bodyScope)
			end
			if #varNames == 0 then
				return pathCompiled(input, path, env, emit)
			end
			return bindVars(input, env, function(e)
				return pathCompiled(input, path, e, emit)
			end)
		end
		-- compiled now, so an unknown name fails at compile time; calls to itself find entry
		compiled = compile(def.body, bodyScope)
		return entry
	end

	local function reduceNode(node, scope)
		local srcF = compile(node.src, scope)
		local initF = compile(node.init, scope)
		local s, binder = bindPattern(node.pat, scope)
		local updF = compile(node.update, s)
		return function(input, env, emit)
			layer()
			return initF(input, env, function(init)
				local state = init
				srcF(input, env, function(x)
					return binder(x, input, env, function(e)
						local last = nil
						updF(state, e, function(v)
							last = v
							return false
						end)
						state = if last == nil then null else last
						return false
					end)
				end)
				return emit(state)
			end)
		end
	end

	local function foreachNode(node, scope)
		local srcF = compile(node.src, scope)
		local initF = compile(node.init, scope)
		local s, binder = bindPattern(node.pat, scope)
		local updF = compile(node.update, s)
		local extF = if node.extract then compile(node.extract, s) else nil
		return function(input, env, emit)
			layer()
			return initF(input, env, function(init)
				local state = init
				return srcF(input, env, function(x)
					return binder(x, input, env, function(e)
						return updF(state, e, function(v)
							state = v
							if extF then
								return extF(v, e, emit)
							end
							layer()
							return emit(v)
						end)
					end)
				end)
			end)
		end
	end

	local function objectNode(node, scope)
		local entries = {}
		for i, e in node.entries do
			constantKey(e[1])
			entries[i] = { compile(e[1], scope), compile(e[2], scope) }
		end
		local n = #entries
		if n == 0 then
			return function(input, env, emit)
				tick()
				return emit(objectFrom({}, {}))
			end
		end
		return function(input, env, emit)
			tick()
			local keys, vals = table.create(n), table.create(n)
			-- the entries pay for the first object by running; each one after that pays here
			local again = false
			local function step(i)
				if i > n then
					if again then
						spend(n)
					end
					again = true
					local ks, map = {}, {}
					for j = 1, n do
						local k = keys[j]
						if map[k] == nil then
							ks[#ks + 1] = k
						end
						map[k] = vals[j]
					end
					return emit(objectFrom(ks, map))
				end
				local en = entries[i]
				return en[1](input, env, function(k)
					return en[2](input, env, function(v)
						if kind(k) ~= "string" then
							jqFail(
								format("Cannot use %s (%s) as object key", kind(k), dumpTrunc(k))
							)
						end
						keys[i], vals[i] = k, v
						return step(i + 1)
					end)
				end)
			end
			return step(1)
		end
	end

	local function interpNode(node, scope)
		local parts = {}
		for i, p in node.parts do
			parts[i] = if type(p) == "string" then p else compile(p, scope)
		end
		local fmt = node.fmt
		local n = #parts
		return function(input, env, emit)
			tick()
			local vals = table.create(n)
			-- as in objectNode, each text after the first pays for its parts
			local again = false
			-- the last interpolation runs outermost
			local function step(i)
				if i < 1 then
					if again then
						spend(n)
					end
					again = true
					local size = 0
					for j = 1, n do
						size += #vals[j]
					end
					checkBytes(size)
					spend(size // 64)
					return emit(concat(vals))
				end
				local p = parts[i]
				if type(p) == "string" then
					vals[i] = p
					return step(i - 1)
				end
				return p(input, env, function(v)
					vals[i] = if fmt == "text"
						then (if kind(v) == "string" then v else tojson(v))
						else applyFormat(fmt, v)
					return step(i - 1)
				end)
			end
			return step(n)
		end
	end

	-- path(f) for each update operator: _modify, _assign and the arithmetic forms
	local function updateNode(node, scope)
		local op = node.op
		local lhsP = compilePath(node.a, scope)
		local rhs = compile(node.b, scope)
		local function pathsOf(input, env)
			local paths = {}
			lhsP(input, newArray({}), env, function(v, p)
				paths[#paths + 1] = newArray(realPath(v, p))
				return false
			end)
			return paths
		end
		-- The value at p in state, for an expression that may keep it. owned holds the tables
		-- this update made, which setpath changes in place; every table above an owned one is
		-- owned too. So a value that isn't owned holds none, unless a slice made it. Otherwise
		-- owned is emptied, so that the tables in the value are copied before they change.
		local function read(state, p, owned)
			local v = getpath(state, p)
			if type(v) == "table" and v ~= null and next(owned) ~= nil then
				local shared = owned[v] == true
				for _, k in p do
					shared = shared or type(k) == "table"
				end
				if shared then
					table.clear(owned)
				end
			end
			return v
		end
		if op == "|=" then
			return function(input, env, emit)
				tick()
				local paths = pathsOf(input, env)
				local state, owned = input, {}
				local dels = {}
				for _, p in paths do
					tick()
					local first = nil
					rhs(read(state, p, owned), env, function(v)
						first = v
						return true
					end)
					if first == nil then
						dels[#dels + 1] = p
					else
						state = setpath(state, p, first, 1, owned)
					end
				end
				if #dels > 0 then
					state = delpaths(state, newArray(dels))
				end
				return emit(state)
			end
		end
		local arith = if op == "=" then nil else (if op == "//=" then "//" else sub(op, 1, 1))
		return function(input, env, emit)
			tick()
			return rhs(input, env, function(v)
				local paths = pathsOf(input, env)
				local state, owned = input, {}
				for _, p in paths do
					tick()
					local new
					if arith == nil then
						new = v
					elseif arith == "//" then
						local cur = read(state, p, owned)
						new = if truthy(cur) then cur else v
					else
						new = ARITH[arith](read(state, p, owned), v)
					end
					state = setpath(state, p, new, 1, owned)
				end
				return emit(state)
			end)
		end
	end

	-- index(t, key) for a step marked optional with ?: false when it raises a jq error
	local function tryIndex(t, key)
		local ok, v = pcall(index, t, key)
		if ok then
			return true, v
		end
		if Json.isError(v) and v.kind == "QueryError" then
			return false, nil
		end
		error(v, 0)
		return false, nil
	end

	-- a slice makes an object of its two ends, and a new value
	local SLICE_STEPS = 2

	local function iterError(t)
		local kt = kind(t)
		jqFail(
			format(
				"Cannot iterate over %s%s",
				kt,
				if kt == "null" then " (null)" else " (" .. dumpTrunc(t) .. ")"
			)
		)
	end

	local function compileNode(node, scope)
		local k = node.k
		if k == "id" then
			return function(input, env, emit)
				tick()
				return emit(input)
			end
		elseif k == "lit" then
			local v = node.v
			return function(input, env, emit)
				tick()
				return emit(v)
			end
		elseif k == "pipe" then
			local fa, fb = compile(node.a, scope), compile(node.b, scope)
			return function(input, env, emit)
				layer()
				return fa(input, env, function(v)
					return fb(v, env, emit)
				end)
			end
		elseif k == "comma" then
			local fa, fb = compile(node.a, scope), compile(node.b, scope)
			return function(input, env, emit)
				layer()
				return fa(input, env, emit) or fb(input, env, emit)
			end
		elseif k == "neg" then
			local fa = compile(node.a, scope)
			return function(input, env, emit)
				layer()
				return fa(input, env, function(v)
					tick()
					return emit(negate(v))
				end)
			end
		elseif k == "index" then
			local fa, fk = compile(node.a, scope), compile(node.key, scope)
			local opt = node.opt
			local paid = ONE_VALUE[node.key.k]
			return function(input, env, emit)
				if not paid then
					layer()
				end
				return fk(input, env, function(key)
					return fa(input, env, function(t)
						tick()
						if opt then
							local ok, v = tryIndex(t, key)
							return ok and emit(v)
						end
						return emit(index(t, key))
					end)
				end)
			end
		elseif k == "slice" then
			local fa = compile(node.a, scope)
			local flo = if node.lo then compile(node.lo, scope) else nil
			local fhi = if node.hi then compile(node.hi, scope) else nil
			local nullF = function(_, _, e)
				return e(null)
			end
			flo = flo or nullF
			fhi = fhi or nullF
			local opt = node.opt
			return function(input, env, emit)
				layer()
				return flo(input, env, function(lo)
					return fhi(input, env, function(hi)
						return fa(input, env, function(t)
							spend(SLICE_STEPS)
							if opt then
								local ok, v = tryIndex(t, sliceObject(lo, hi))
								return ok and emit(v)
							end
							return emit(index(t, sliceObject(lo, hi)))
						end)
					end)
				end)
			end
		elseif k == "each" then
			local fa = compile(node.a, scope)
			local opt = node.opt
			return function(input, env, emit)
				layer()
				return fa(input, env, function(t)
					layer()
					local kt = kind(t)
					if kt == "array" then
						for i = 1, #t do
							tick()
							if emit(t[i]) then
								return true
							end
						end
						return false
					elseif kt == "object" then
						for _, key in keysOf(t) do
							tick()
							if emit(t[key]) then
								return true
							end
						end
						return false
					end
					if not opt then
						iterError(t)
					end
					return false
				end)
			end
		elseif k == "try" then
			local fa = compile(node.a, scope)
			local fc = if node.catch then compile(node.catch, scope) else nil
			return tryWrap(fa, fc)
		elseif k == "collect" then
			local fa = compile(node.a, scope)
			return function(input, env, emit)
				tick()
				local out = {}
				fa(input, env, function(v)
					out[#out + 1] = v
					return false
				end)
				return emit(newArray(out))
			end
		elseif k == "object" then
			return objectNode(node, scope)
		elseif k == "interp" then
			return interpNode(node, scope)
		elseif k == "format" then
			local name = node.name
			return function(input, env, emit)
				tick()
				return emit(applyFormat(name, input))
			end
		elseif k == "var" then
			local name = node.name
			if name == "ENV" then
				return function(input, env, emit)
					tick()
					return emit(objectFrom({}, {}))
				end
			end
			local depth = lookupVar(scope, name)
			if depth == nil then
				syntaxError(format("$%s is not defined", name))
			end
			return function(input, env, emit)
				tick()
				return emit(frameAt(env, depth).v)
			end
		elseif k == "loc" then
			local line = node.line
			return function(input, env, emit)
				tick()
				return emit(objectFrom({ "file", "line" }, { file = "<top-level>", line = line }))
			end
		elseif k == "bin" then
			local op = node.op
			if op == "and" or op == "or" then
				local fa, fb = compile(node.a, scope), compile(node.b, scope)
				local isAnd = op == "and"
				return function(input, env, emit)
					layer()
					return fa(input, env, function(a)
						if truthy(a) ~= isAnd then
							tick()
							return emit(not isAnd)
						end
						return fb(input, env, function(b)
							tick()
							return emit(truthy(b))
						end)
					end)
				end
			elseif op == "//" then
				local fa, fb = compile(node.a, scope), compile(node.b, scope)
				return function(input, env, emit)
					layer()
					local any = false
					local stop = fa(input, env, function(v)
						tick()
						if truthy(v) then
							any = true
							return emit(v)
						end
						return false
					end)
					if stop then
						return true
					end
					if any then
						return false
					end
					return fb(input, env, emit)
				end
			elseif ARITH[op] then
				return binaryGen(node, scope, ARITH[op])
			elseif CMP[op] then
				return binaryGen(node, scope, CMP[op])
			end
			return updateNode(node, scope)
		elseif k == "if" then
			local branches = {}
			for i, b in node.branches do
				branches[i] = { compile(b[1], scope), compile(b[2], scope) }
			end
			local els = if node.els then compile(node.els, scope) else nil
			local function run(i, input, env, emit)
				local br = branches[i]
				if not br then
					if els then
						return els(input, env, emit)
					end
					layer()
					return emit(input)
				end
				return br[1](input, env, function(c)
					if truthy(c) then
						return br[2](input, env, emit)
					end
					return run(i + 1, input, env, emit)
				end)
			end
			return function(input, env, emit)
				tick()
				return run(1, input, env, emit)
			end
		elseif k == "as" then
			local src = compile(node.src, scope)
			local s, binder = bindPattern(node.pat, scope)
			local body = compile(node.body, s)
			return function(input, env, emit)
				layer()
				return src(input, env, function(v)
					return binder(v, input, env, function(e)
						return body(input, e, emit)
					end)
				end)
			end
		elseif k == "def" then
			local entry = defineFunc(node.def, scope)
			local body = compile(node.body, entry)
			return function(input, env, emit)
				layer()
				return body(input, { v = true, up = env }, emit)
			end
		elseif k == "reduce" then
			return reduceNode(node, scope)
		elseif k == "foreach" then
			return foreachNode(node, scope)
		elseif k == "call" then
			return compileCall(node, scope)
		end
		syntaxError("can't compile " .. tostring(k))
		return nil
	end

	-- Path mode: emits each output's value and its path from the input.

	-- Filters that hand back their input itself when they change nothing; jq keeps the path
	-- of such a result.
	local SAME_STRING = { tostring = true, ltrimstr = true, rtrimstr = true, trimstr = true }

	-- f is not a path expression: its outputs have no path, unless an output is the input
	-- itself: null, a boolean or a number equal to it, the same table, or for a string a
	-- variable's value or tostring and the trims that change nothing (jq compares strings
	-- by identity, numbers by value)
	local function notPath(f, node)
		local keepScalars = node.k == "var"
			or (node.k == "call" and SAME_STRING[node.name])
			or (node.k == "format" and node.name == "text")
		return function(input, path, env, emit)
			return f(input, env, function(v)
				local same = rawequal(v, input)
				if same then
					local kv = type(v)
					if kv == "string" then
						same = keepScalars
					elseif kv == "number" and v == 0 then
						same = 1 / v == 1 / input
					end
				end
				return emit(v, if same then path else NOT_PATH)
			end)
		end
	end

	local function compilePathNode(node, scope)
		local k = node.k
		if k == "id" then
			return function(input, path, env, emit)
				tick()
				return emit(input, path)
			end
		elseif k == "pipe" then
			local fa, fb = compilePath(node.a, scope), compilePath(node.b, scope)
			return function(input, path, env, emit)
				layer()
				return fa(input, path, env, function(v, p)
					return fb(v, p, env, emit)
				end)
			end
		elseif k == "comma" then
			local fa, fb = compilePath(node.a, scope), compilePath(node.b, scope)
			return function(input, path, env, emit)
				layer()
				return fa(input, path, env, emit) or fb(input, path, env, emit)
			end
		elseif k == "index" then
			local fa, fk = compilePath(node.a, scope), compile(node.key, scope)
			local opt = node.opt
			local paid = ONE_VALUE[node.key.k]
			return function(input, path, env, emit)
				if not paid then
					layer()
				end
				return fk(input, env, function(key)
					return fa(input, path, env, function(t, p)
						tick()
						checkAccess(t, p, key)
						if opt then
							local ok, v = tryIndex(t, key)
							return ok and emit(v, extend(p, key))
						end
						return emit(index(t, key), extend(p, key))
					end)
				end)
			end
		elseif k == "slice" then
			local fa = compilePath(node.a, scope)
			local flo = if node.lo then compile(node.lo, scope) else nil
			local fhi = if node.hi then compile(node.hi, scope) else nil
			local nullF = function(_, _, e)
				return e(null)
			end
			flo = flo or nullF
			fhi = fhi or nullF
			local opt = node.opt
			return function(input, path, env, emit)
				layer()
				return flo(input, env, function(lo)
					return fhi(input, env, function(hi)
						return fa(input, path, env, function(t, p)
							spend(SLICE_STEPS)
							local key = sliceObject(lo, hi)
							checkAccess(t, p, key)
							if opt then
								local ok, v = tryIndex(t, key)
								return ok and emit(v, extend(p, key))
							end
							return emit(index(t, key), extend(p, key))
						end)
					end)
				end)
			end
		elseif k == "each" then
			local fa = compilePath(node.a, scope)
			return function(input, path, env, emit)
				layer()
				return fa(input, path, env, function(t, p)
					layer()
					checkIterate(t, p)
					local kt = kind(t)
					if kt == "array" then
						for i = 1, #t do
							tick()
							if emit(t[i], extend(p, i - 1)) then
								return true
							end
						end
						return false
					elseif kt == "object" then
						for _, key in keysOf(t) do
							tick()
							if emit(t[key], extend(p, key)) then
								return true
							end
						end
						return false
					end
					if not node.opt then
						iterError(t)
					end
					return false
				end)
			end
		elseif k == "try" then
			local fa = compilePath(node.a, scope)
			local fc = if node.catch then compile(node.catch, scope) else nil
			local wrapped = tryWrap(
				function(input, env, emit)
					return fa(input[1], input[2], env, function(v, p)
						return emit({ v, p })
					end)
				end,
				if fc
					then function(err, env, emit)
						return fc(err, env, function(v)
							jqFail(format("Invalid path expression with result %s", dumpTrunc(v)))
							return true
						end)
					end
					else nil
			)
			return function(input, path, env, emit)
				return wrapped({ input, path }, env, function(pair)
					return emit(pair[1], pair[2])
				end)
			end
		elseif k == "if" then
			local branches = {}
			for i, b in node.branches do
				branches[i] = { compile(b[1], scope), compilePath(b[2], scope) }
			end
			local els = if node.els then compilePath(node.els, scope) else nil
			local function run(i, input, path, env, emit)
				local br = branches[i]
				if not br then
					if els then
						return els(input, path, env, emit)
					end
					layer()
					return emit(input, path)
				end
				return br[1](input, env, function(c)
					if truthy(c) then
						return br[2](input, path, env, emit)
					end
					return run(i + 1, input, path, env, emit)
				end)
			end
			return function(input, path, env, emit)
				tick()
				return run(1, input, path, env, emit)
			end
		elseif k == "bin" and node.op == "//" then
			local fa, fb = compilePath(node.a, scope), compilePath(node.b, scope)
			return function(input, path, env, emit)
				layer()
				local any = false
				local stop = fa(input, path, env, function(v, p)
					tick()
					if truthy(v) then
						any = true
						return emit(v, p)
					end
					return false
				end)
				if stop then
					return true
				end
				if any then
					return false
				end
				return fb(input, path, env, emit)
			end
		elseif k == "as" then
			local src = compile(node.src, scope)
			local s, binder = bindPattern(node.pat, scope)
			local body = compilePath(node.body, s)
			return function(input, path, env, emit)
				layer()
				return src(input, env, function(v)
					return binder(v, input, env, function(e)
						return body(input, path, e, emit)
					end)
				end)
			end
		elseif k == "def" then
			local entry = defineFunc(node.def, scope)
			local body = compilePath(node.body, entry)
			return function(input, path, env, emit)
				layer()
				return body(input, path, { v = true, up = env }, emit)
			end
		elseif k == "reduce" or k == "foreach" then
			local src = compile(node.src, scope)
			local initP = compilePath(node.init, scope)
			local s, binder = bindPattern(node.pat, scope)
			local updP = compilePath(node.update, s)
			local extP = if node.extract then compilePath(node.extract, s) else nil
			local isReduce = k == "reduce"
			return function(input, path, env, emit)
				layer()
				return initP(input, path, env, function(iv, ip)
					local sv, sp = iv, ip
					local stop = src(input, env, function(x)
						return binder(x, input, env, function(e)
							local lastV, lastP = nil, nil
							local r = updP(sv, sp, e, function(v, p)
								if isReduce then
									lastV, lastP = v, p
									return false
								end
								sv, sp = v, p
								if extP then
									return extP(v, p, e, emit)
								end
								layer()
								return emit(v, p)
							end)
							if isReduce then
								if lastV == nil then
									sv, sp = null, sp
								else
									sv, sp = lastV, lastP
								end
							end
							return r
						end)
					end)
					if stop then
						return true
					end
					if isReduce then
						return emit(sv, sp)
					end
					return false
				end)
			end
		elseif k == "call" then
			local name, args = node.name, node.args
			local arity = #args
			local entry, depth = lookupFunc(scope, name, arity)
			if entry then
				if entry.kind == "param" then
					-- a filter argument in path mode: its own path closure
					return function(input, path, env, emit)
						layer()
						local cl = frameAt(env, depth).v
						local pf = cl[3]
						if not pf then
							jqFail("Invalid path expression")
						end
						return pf(input, path, cl[2], emit)
					end
				end
				local argFns, argPaths = {}, {}
				for i, a in args do
					argFns[i] = compile(a, scope)
					argPaths[i] = lazyPath(a, scope)
				end
				local cost = 1 + arity // 2
				return function(input, path, env, emit)
					spend(cost)
					local defEnv = if entry.static then entry.static else frameAt(env, depth)
					local callEnv = defEnv
					for i = 1, arity do
						callEnv = { v = { argFns[i], env, argPaths[i] }, up = callEnv }
					end
					return entry.pathBody(input, path, callEnv, emit)
				end
			end
			local pb = PATH_BUILTINS[name .. "/" .. arity]
			if pb then
				local argFns, argPaths = {}, {}
				for i, a in args do
					argFns[i] = compile(a, scope)
					argPaths[i] = lazyPath(a, scope)
				end
				return function(input, path, env, emit)
					return pb(input, path, env, emit, argFns, argPaths)
				end
			end
			return notPath(compile(node, scope), node)
		end
		return notPath(compile(node, scope), node)
	end

	-- A node compiles once in each mode and keeps the closure: value mode and path mode ask for
	-- the same parts again, and a part always sees the same names.
	function compile(node, scope)
		local f = node.valueFn
		if not f then
			if counting then
				tick()
			end
			f = compileNode(node, scope)
			node.valueFn = f
		end
		return f
	end

	function compilePath(node, scope)
		local f = node.pathFn
		if not f then
			if counting then
				tick()
			end
			f = compilePathNode(node, scope)
			node.pathFn = f
		end
		return f
	end

	-- compiles path(f) specially: f in path mode
	local basePathCall = compileCall
	compileCall = function(node, scope)
		if node.name == "path" and #node.args == 1 and not lookupFunc(scope, "path", 1) then
			local fp = compilePath(node.args[1], scope)
			return function(input, env, emit)
				tick()
				return fp(input, newArray({}), env, function(v, p)
					local at = realPath(v, p)
					spend(#at // 8)
					return emit(newArray(table.clone(at)))
				end)
			end
		end
		return basePathCall(node, scope)
	end

	return {
		BUILTINS = BUILTINS,
		FORMATS = FORMATS,
		PATH_BUILTINS = PATH_BUILTINS,
		checkIterate = checkIterate,
		collect = collect,
		compile = compile,
		defineFunc = defineFunc,
		extend = extend,
		realPath = realPath,
		setCounting = setCounting,
	}
end

return M
