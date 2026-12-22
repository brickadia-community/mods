--!nonstrict
-- Queries in a subset of the jq language, with jq 1.8's results and error messages: compile,
-- query, setRegex and compare, which api.luau puts in the Lua API next to json.luau's.
--
--   local q = Json.compile(".players[] | select(.score > 10) | .name")
--   local names = q:run(Json.decode(text))       --> { "ExamplePlayer", ... }
--
-- Filters are compiled to Luau closures that pass each output to a continuation: a
-- continuation returns true to stop the producer (first, limit, isempty and the like).
--
-- This file holds the prelude (builtins written in jq) and the API, and builds the jq_* parts
-- into one instance that the functions below forward to: jq_values (work limits, values,
-- order, and UTF-8), jq_parser, jq_paths (indexing, paths, and arithmetic), jq_compiler,
-- jq_builtins, and jq_strings (formats and regular expressions). A reload of any part
-- rebuilds them all, and so does a reload of json.luau, which makes a new Json.null; a
-- query compiled before it keeps the code it was compiled with. jq_stamp tells this file
-- when a part has loaded again.
--
-- The definitions in PRELUDE come from jq's src/builtin.jq, several builtins follow jq's
-- C code (jv_set, jv_dels, delpaths_sorted, and parse_slice, in jq_paths.luau, which has
-- this notice too), and the error messages are jq's.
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

local Helpers = require("@lib_helpers/server/api")
local Json = require("./json")
local Stamp = require("./jq_stamp")
local Values = require("./jq_values")
local Parser = require("./jq_parser")
local Paths = require("./jq_paths")
local Compiler = require("./jq_compiler")
local Builtins = require("./jq_builtins")
local Strings = require("./jq_strings")

local Jq = {}

local format = string.format

-- Lexing, parsing and building closures take about 4 times as long per token and per node
-- as a run takes per step, so compiling charges them at that rate.
local COMPILE_STEPS = 4

-- A regex step takes about half as long as a query step, so a query's searches share a budget
-- of this many regex steps for each step it may take.
local REGEX_STEPS = 2

------------------------------------------------------------------------------
-- Builtins written in jq

local PRELUDE = [==[
def paths: path(..) | select(length > 0);
def paths(node_filter): path(.. | select(node_filter)) | select(length > 0);
def transpose: [range(0; map(length) | max // 0) as $i | [.[][$i]]];
def del(f): delpaths([path(f)]);
def pick(pathexps): . as $top | reduce path(pathexps) as $p (null; setpath($p; $top | getpath($p)));
def reverse: [.[length - 1 - range(0; length)]];
def in(xs): . as $x | xs | has($x);
def first: .[0];
def last: .[-1];
def nth($n): .[$n];
def walk(f):
  def w: if type == "object" then map_values(w) elif type == "array" then map(w) else . end | f;
  w;
def IN(s): any(s == .; .);
def IN(src; s): any(src == s; .);
def INDEX(stream; idx_expr): reduce stream as $row ({}; .[$row | idx_expr | tostring] |= $row);
def INDEX(idx_expr): INDEX(.[]; idx_expr);
def combinations:
  if length == 0 then [] else .[0][] as $x | (.[1:] | combinations) as $w | [$x] + $w end;
def combinations(n): . as $dot | [range(n)] | map($dot) | combinations;
def abs: if . < 0 then - . else . end;
def JOIN($idx; idx_expr): [.[] | [., $idx[idx_expr]]];
def JOIN($idx; stream; idx_expr): stream | [., $idx[idx_expr]];
def JOIN($idx; stream; idx_expr; join_expr): stream | [., $idx[idx_expr]] | join_expr;
def finites: select(isinfinite or isnan | not);
def normals: select(isnormal);
def debug(msg): .;
]==]

------------------------------------------------------------------------------
-- API: one instance's compile, query, compare, and query objects

local function makeApi(P)
	local null, raise, newError = Json.null, Json.raise, Json.newError
	local isStackOverflow = Helpers.isStackOverflow
	local run = P.run
	local V = P.values
	local compare, newArray, objectFrom, sanitize = V.compare, V.newArray, V.objectFrom, V.sanitize
	local spend, tick, work = V.spend, V.tick, V.work
	local Pa = P.parser
	local lex, nestError, newParser, parse = Pa.lex, Pa.nestError, Pa.newParser, Pa.parse
	local setLexDepth = Pa.setLexDepth
	local C = P.compiler
	local compileFilter, defineFunc, setCounting = C.compile, C.defineFunc, C.setCounting
	local S = P.strings
	local regexCache, withRegexBudget = S.regexCache, S.withRegexBudget

	local preludeScope = nil

	local function buildPrelude()
		setLexDepth(math.huge)
		local toks = lex(PRELUDE .. " .", 1, false, 1, 0)
		local p = newParser(toks, { depth = 0, max = math.huge, deepest = 0 })
		local scope = nil
		-- prelude functions need no frame of their own: they see only their arguments
		local static = { v = true }
		while p:isKw("def") do
			scope = defineFunc(p:funcDef(), scope, static)
		end
		preludeScope = scope
	end

	local Query = {}
	Query.__index = Query

	-- Compiled filters by their text. The closures take about 75 bytes of memory per byte of
	-- filter, so the cache holds at most 256 filters and 256 KB of filter text, and starts
	-- over when either is full.
	local cache = Helpers.cache({ count = 256, bytes = 262144 })

	local function compile(filter: string, opts)
		if type(filter) ~= "string" then
			raise("TypeError", "a filter must be a string, not " .. typeof(filter))
		end
		opts = opts or {}
		local maxFilterBytes = opts.maxFilterBytes or Json.limits.filterBytes
		if #filter > maxFilterBytes then
			raise(
				"RangeError",
				format(
					"filter is %d bytes, more than the %d a filter may be",
					#filter,
					maxFilterBytes
				)
			)
		end
		local maxDepth = opts.maxFilterDepth or Json.limits.filterDepth
		local hit = cache:get(filter)
		if hit then
			if hit.depth > maxDepth then
				nestError(maxDepth)
			end
			return hit, 0
		end
		if not preludeScope then
			work.begin(0, math.huge, 1)
			buildPrelude()
		end
		work.begin(0, (opts.maxSteps or Json.limits.steps) / COMPILE_STEPS, COMPILE_STEPS)
		setCounting(true)
		local ok, q = pcall(function()
			local nest = { depth = 0, max = maxDepth, deepest = 0 }
			local tree = parse(filter, nest)
			return setmetatable(
				{ filter = filter, fn = compileFilter(tree, preludeScope), depth = nest.deepest },
				Query
			)
		end)
		setCounting(false)
		work.scale(1)
		local spent = work.steps() * COMPILE_STEPS
		if not ok then
			if not Json.isError(q) then
				if not isStackOverflow(tostring(q)) then
					error(q, 0)
				end
				q = newError("RangeError", "filter nested too deeply (recursion)")
			end
			error(q, 0)
		end
		cache:set(filter, q)
		return q, spent
	end

	-- A deep copy of a Lua value as query input: tables tagged, integers as numbers, nil as null.
	local function normalize(v, depth: number)
		local t = type(v)
		if t == "string" then
			-- lone surrogates (kept by Json.decode) read as U+FFFD, as jq reads them
			return sanitize(v)
		elseif t == "boolean" then
			return v
		elseif t == "number" then
			return v
		elseif t == "nil" then
			return null
		elseif t ~= "table" then
			if typeof(v) == "integer" then
				return integer.tonumber(v)
			end
			raise("TypeError", "a query input can't hold a " .. typeof(v))
		end
		if depth > run.depth then
			raise(
				"RangeError",
				format("value is nested more than %d levels deep, or holds itself", run.depth)
			)
		end
		tick()
		local k = Json.typeOf(v)
		if k == "null" then
			return null
		elseif k == "array" then
			local n = Json.arrayLength(v)
			spend(n)
			local out = table.create(n)
			for i = 1, n do
				out[i] = normalize(v[i], depth + 1)
			end
			return newArray(out)
		elseif k == "object" then
			local keys = Json.keys(v)
			spend(#keys)
			local map = {}
			local out = table.create(#keys)
			for i, key in keys do
				local nk = sanitize(key)
				if map[nk] == nil then
					out[#out + 1] = nk
				end
				map[nk] = normalize(v[key], depth + 1)
			end
			return objectFrom(out, map)
		end
		raise("TypeError", "a query input can't hold this table")
		return nil
	end

	local running = false

	-- Runs the filter on input and returns its outputs as a list, and the steps taken. opts
	-- (defaults from Json.limits): maxSteps, maxResults, maxBytes (the longest string the query
	-- makes), maxDepth (the deepest value input and fromjson take), spentSteps (steps already
	-- taken toward maxSteps, such as compiling), trusted (input is already a decoded value:
	-- skip the copy).
	function Query:run(input, opts)
		opts = opts or {}
		local maxSteps = opts.maxSteps or Json.limits.steps
		if running then
			raise("TypeError", "a query can't run inside another query")
		end
		local limits = Json.limits
		work.begin(opts.spentSteps or 0, maxSteps, 1, opts.maxBytes or limits.outputBytes)
		regexCache:clear()
		local maxResults = opts.maxResults or limits.results
		run.depth, run.results = opts.maxDepth or limits.depth, maxResults
		run.decode = { replaceSurrogates = true, maxDepth = run.depth }
		running = true
		local results = {}
		local function body()
			local value = if opts.trusted then input else normalize(input, 0)
			self.fn(value, nil, function(v)
				if #results >= maxResults then
					raise("RangeError", format("query gave more than %d results", maxResults))
				end
				results[#results + 1] = v
				return false
			end)
		end
		local ok, err
		withRegexBudget(maxSteps * REGEX_STEPS, function()
			ok, err = pcall(body)
		end)
		running = false
		if not ok then
			if not Json.isError(err) then
				if not isStackOverflow(tostring(err)) then
					error(err, 0)
				end
				err = newError("RangeError", "query nested too deeply (recursion)")
			end
			-- the outputs before the error
			err.results = results
			error(err, 0)
		end
		return results, work.steps()
	end

	local function query(filter: string, input, opts)
		local q, spent = compile(filter, opts)
		if spent > 0 then
			opts = table.clone(opts or {})
			opts.spentSteps = (opts.spentSteps or 0) + spent
		end
		local results = q:run(input, opts)
		return results
	end

	local function compareValues(a, b): number
		if running then
			raise("TypeError", "compare can't run inside a query")
		end
		work.begin(0, math.huge, 1)
		run.depth = Json.limits.depth
		return compare(normalize(a, 0), normalize(b, 0))
	end

	return {
		compile = compile,
		query = query,
		compare = compareValues,
		setRegex = P.strings.setRegex,
	}
end

------------------------------------------------------------------------------
-- The build

-- the instance the functions below forward to, the parts' load time and the Json.null it
-- was built from, and the regex API setRegex was given, which each build gets
local inst
local madeStamp, madeNull
local regex = nil

local function build()
	madeStamp, madeNull = Stamp.loaded, Json.null
	local P = {
		-- the current run's deepest input value, its most results, and how fromjson reads text
		run = {
			depth = Json.limits.depth,
			results = Json.limits.results,
			decode = { replaceSurrogates = true, maxDepth = Json.limits.depth },
		},
	}
	P.values = Values.make(P)
	P.parser = Parser.make(P)
	P.paths = Paths.make(P)
	P.compiler = Compiler.make(P)
	P.builtins = Builtins.make(P)
	P.strings = Strings.make(P)
	P.strings.setRegex(regex)
	inst = makeApi(P)
end

build()

------------------------------------------------------------------------------
-- The functions
--
-- Each one first rebuilds when a reload has changed a part or Json.null. A build that fails
-- keeps the instance it had and isn't tried again until one of them changes once more.

-- Compiles a filter once; run it with q:run(input). Raises a SyntaxError for a bad filter.
-- opts: maxSteps, the work compiling may take (default Json.limits.steps; past it, a Budget
-- error), maxFilterDepth, how deep the filter may nest (default Json.limits.filterDepth;
-- past it, a RangeError), and maxFilterBytes, the longest filter text (default
-- Json.limits.filterBytes; past it, a RangeError). Returns the query and the steps
-- compiling took, which is 0 when the filter was compiled before; pass them to q:run as
-- spentSteps to count them in the run's maxSteps.
function Jq.compile(filter: string, opts)
	if Stamp.loaded ~= madeStamp or Json.null ~= madeNull then
		build()
	end
	return inst.compile(filter, opts)
end

-- Runs filter on input (a Lua value); returns the list of outputs (and only that, so
-- Json.encode(Json.query(...)) works). opts as Jq.compile and q:run; compiling counts
-- toward maxSteps.
function Jq.query(filter: string, input, opts)
	if Stamp.loaded ~= madeStamp or Json.null ~= madeNull then
		build()
	end
	return inst.query(filter, input, opts)
end

-- jq's order of two values (Lua values, as a query takes them): -1, 0 or 1
function Jq.compare(a, b): number
	if Stamp.loaded ~= madeStamp or Json.null ~= madeNull then
		build()
	end
	return inst.compare(a, b)
end

-- Gives test, match, capture, scan, splits, sub, and gsub the regex API (nil: they fail
-- with a message that says regex is needed).
function Jq.setRegex(api)
	if Stamp.loaded ~= madeStamp or Json.null ~= madeNull then
		build()
	end
	regex = api
	Jq.regex = api
	inst.setRegex(api)
end

return Jq
