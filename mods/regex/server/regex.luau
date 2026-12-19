--!nonstrict
-- JavaScript regular expressions in pure Luau: the RegExp API (test, exec,
-- lastIndex, flags d g i m s u y) and the string methods that take one
-- (match, matchAll, search, replace, replaceAll, split), plus RegExp.escape.
--
-- Indices count code points from 0, as the game's string gates do; JS counts
-- UTF-16 units, which only differs after an astral character. Every call has
-- a step budget, so a pattern like (a+)+$ fails with a "Budget" error instead
-- of hanging. Errors are raised as RegexError tables:
--   { kind = "SyntaxError" | "TypeError" | "RangeError" | "Budget", message = string }
--
-- Other mods require it as "@regex/server/api"; inside this mod:
--   local Regex = require("./regex")
--   local re = Regex.new("(?<y>\\d{4})-(?<m>\\d\\d)", "g")
--   local m = re:exec("on 2027-01-15")  -- m[0], m[1], m.index, m.groups.y
--
-- This file holds the limits and the errors, and builds the re_* parts into one instance
-- that the functions below forward to: re_tables (the generated Unicode tables), re_chars
-- (strings, code points, and character sets), re_parser, re_compiler, and re_objects
-- (RegExp objects, the compile cache, and the output text). A reload of any part rebuilds
-- them all, and RegExp objects made before it get the new code; re_stamp tells this file
-- when a part has loaded again.
-- The parser is ported from V8 (BSD-3-Clause); the notice is at the top of re_parser.luau.

local Stamp = require("./re_stamp")
local Tables = require("./re_tables")
local Chars = require("./re_chars")
local Parser = require("./re_parser")
local Compiler = require("./re_compiler")
local Objects = require("./re_objects")

local Regex = {}

local MAX_PATTERN = 4096 -- characters
local MAX_INPUT = 32768 -- bytes
local MAX_RESULTS = 10000 -- per matchAll, match with g, replace with g and split
local MAX_OUTPUT = 1048576 -- bytes of replace output

Regex.limits = {
	steps = 90000,
	compileSteps = 100000,
	patternLength = MAX_PATTERN,
	inputBytes = MAX_INPUT,
	results = MAX_RESULTS,
	outputBytes = MAX_OUTPUT,
}

------------------------------------------------------------------------------
-- Errors

local ErrorMeta = {}
ErrorMeta.__index = ErrorMeta
ErrorMeta.__tostring = function(e)
	return e.kind .. ": " .. e.message
end

local function newError(kind: string, message: string)
	return setmetatable({ kind = kind, message = message }, ErrorMeta)
end
Regex.newError = newError

function Regex.isError(v): boolean
	return type(v) == "table" and getmetatable(v) == ErrorMeta
end

local function throw(kind: string, message: string)
	error(newError(kind, message), 0)
end

local BUDGET_MESSAGE = "Pattern too complex for this input"
local OVER = newError("Budget", BUDGET_MESSAGE)
local COMPILE_MESSAGE = "Pattern too complex to compile"

------------------------------------------------------------------------------
-- The build

-- the instance's functions and RegExp methods, and the parts' load time they were built from
local inst
local exec, test, toString
local madeStamp

-- RegExp objects' metatable. The game freezes the tables a mod's API reaches, this one too,
-- so its methods forward to the current build's, as the Regex functions below do.
local RegExp = {}
RegExp.__index = RegExp
Regex.RegExp = RegExp

--- re:exec(s): the match table, or nil. With g or y it starts at re.lastIndex
--- and moves it.
function RegExp.exec(re, s: string)
	return exec(re, s)
end

--- re:test(s): whether it matches. With g or y it starts at re.lastIndex and moves it.
function RegExp.test(re, s: string): boolean
	return test(re, s)
end

function RegExp.__tostring(re)
	return toString(re)
end

local function build()
	local P = {
		Regex = Regex,
		throw = throw,
		OVER = OVER,
		BUDGET_MESSAGE = BUDGET_MESSAGE,
		COMPILE_MESSAGE = COMPILE_MESSAGE,
		MAX_OUTPUT = MAX_OUTPUT,
		Class = RegExp,
		-- the parts add RegExp's methods here, which RegExp forwards to
		RegExp = {},
	}
	madeStamp = Stamp.loaded
	P.tables = Tables.make()
	P.chars = Chars.make(P)
	P.parser = Parser.make(P)
	P.compiler = Compiler.make(P)
	local R = Objects.make(P)
	for name in P.RegExp do
		if RegExp[name] == nil then
			error("regex.luau has no RegExp." .. name .. " to forward to the parts' method", 0)
		end
	end
	R.toByte, R.length = P.chars.toByte, P.chars.length
	inst = R
	exec, test, toString = P.RegExp.exec, P.RegExp.test, P.RegExp.__tostring
end

build()

------------------------------------------------------------------------------
-- The API
--
-- Each function first rebuilds when a reload has changed a part (the check is written out in
-- each: a call to a shared one would cost more than the check). A build that fails keeps the
-- instance it had and isn't tried again until a part changes once more.

--- Converts a code point index (from 0, as in match.index) to a byte position for
--- string.sub (from 1). Indices past the end give #s + 1.
function Regex.toByte(s: string, index: number): number
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.toByte(s, index)
end

--- The number of code points in s, the length the indices count in.
function Regex.length(s: string): number
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.length(s)
end

--- The number of compiled patterns in the cache.
function Regex.cacheSize(): number
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.cacheSize()
end

--- Empties the compile cache.
function Regex.clearCache()
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.clearCache()
end

--- Compiles a pattern, as new RegExp(source, flags). Raises a SyntaxError
--- RegexError for a bad pattern or flags.
function Regex.new(source: string, flags: string?)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.new(source, flags)
end

--- Whether v is a RegExp object.
function Regex.isRegExp(v): boolean
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.isRegExp(v)
end

--- Regex.budget([options,] fn, ...): runs fn(...) with every Regex call inside it
--- sharing one step budget, so a loop (such as one over Regex.matchAll) uses at most
--- Regex.limits.steps in all. options { steps, outputBytes } replace Regex.limits
--- for the calls inside.
function Regex.budget(options, ...)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.budget(options, ...)
end

--- s.match(re): with g, a list of the matched strings (nil when none); without, re:exec(s).
function Regex.match(s: string, re)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.match(s, re)
end

--- for m in Regex.matchAll(s, re) do ... end: every match (re must have g).
--- Runs on a copy of re, from re.lastIndex, as JS does.
function Regex.matchAll(s: string, re)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.matchAll(s, re)
end

--- s.search(re): the index of the first match, or -1.
function Regex.search(s: string, re): number
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.search(s, re)
end

--- s.replace(re, replacement): replacement is a template ($1, $<name>, $&, $`, $',
--- $$) or a function(match, p1, ..., index, input, groups) returning the text.
--- Returns the new string and the number of matches replaced. options
--- { steps, outputBytes } replace Regex.limits for this call.
function Regex.replace(s: string, re, replacement, options)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.replace(s, re, replacement, options)
end

--- s.replaceAll(re, replacement): as replace, but a RegExp needs the g flag.
function Regex.replaceAll(s: string, re, replacement, options)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.replaceAll(s, re, replacement, options)
end

--- s.split(re, limit): a list of the parts, with captures spliced in; unmatched
--- captures are nil holes (the list's n field counts them). limit defaults to all
--- and is read as JS does (ToUint32: -1 also means all).
function Regex.split(s: string, re, limit: number?)
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.split(s, re, limit)
end

--- RegExp.escape(s): s with every character that could mean something in a
--- pattern escaped. It takes steps from the budget as the other calls do.
function Regex.escape(s: string): string
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.escape(s)
end

--- Checks a pattern without matching: the number of capture groups, or raises the
--- SyntaxError new RegExp would.
function Regex.check(source: string, flags: string?): number
	if Stamp.loaded ~= madeStamp then
		build()
	end
	return inst.check(source, flags)
end

return Regex
