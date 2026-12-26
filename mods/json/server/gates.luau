--!nonstrict
-- Runs the JSON gates through lib_helpers' gate runner. Each call reads its inputs, calls
-- the Lua API and returns its outputs, plus the Array Var and Map Var writes, which the
-- runner makes on the next tick with the other outputs and Exec Out. A failure writes the
-- outputs' defaults and the reason to Error; exec gates set Failed and fire Exec Out
-- either way.
--
-- JSON time is shared: once the JSON Limits rule's time per tick is spent, later gates
-- wait for the next tick (pure gates keep their old outputs until then).
--
-- The Json and rule modules are looked up on each call, so a content reload that changes
-- only them takes effect at once.

local Specs = require("../define/gate_specs")
local Json = require("./api")

local function settings()
	return require("./rule")()
end

local Gates = {}

local MAX_WAITING = 10000
local MAX_SAFE = 9007199254740992 -- 2^53: past it, not every whole number is a double
-- the most results one JSON Query run keeps, and their most bytes together
local MAX_RESULTS = 10000
local MAX_RESULT_BYTES = 1048576
-- the gates' own limits, so a mod that changes Json.limits doesn't change what they accept
local MAX_DEPTH = 512
local MAX_FILTER_DEPTH = 256
local MAX_STRING_BYTES = 1048576
-- the longest filter JSON Query compiles: compiling takes about 1 ms per 1,000 bytes
local MAX_FILTER_BYTES = 4096
-- a field holds at most 32,768 bytes, so no input text is longer
local MAX_TEXT_BYTES = 32768
local READ = { maxDepth = MAX_DEPTH, maxBytes = MAX_TEXT_BYTES }

-- from start: lib_helpers' API, its coercions and the gate runner
local Helpers, int, str, kit

local function fail(message: string)
	error(Json.newError("RangeError", message), 0)
end

-- text for a text field or a variable, or a failure: a string field keeps only its first
-- 32,768 bytes, and refuses null characters and text that isn't UTF-8 (such as a lone
-- surrogate from a \ud800 escape)
local function fits(text: string, what: string): string
	if #text > Helpers.FIELD_BYTES then
		fail(
			string.format(
				"%s is %d bytes, more than the %d a text field holds",
				what,
				#text,
				Helpers.FIELD_BYTES
			)
		)
	elseif string.find(text, "\0", 1, true) then
		fail(what .. " holds a null character (\\u0000), which a text field can't hold")
	elseif not Helpers.isUtf8(text) then
		fail(what .. " holds a lone surrogate (such as \\ud800), which a text field can't hold")
	end
	return text
end

-- value as JSON text for a text field: writing stops once the text is longer than a field
-- holds. style is nil or "jq".
local function encodeFits(value, indent: number?, what: string, style: string?): string
	local ok, text = pcall(
		Json.encode,
		value,
		{ indent = indent, style = style, maxBytes = Helpers.FIELD_BYTES, maxDepth = MAX_DEPTH }
	)
	if not ok then
		if
			Json.isError(text)
			and text.kind == "RangeError"
			and string.find(text.message, "would be more than", 1, true)
		then
			fail(
				string.format(
					"%s is more than the %d bytes a text field holds",
					what,
					Helpers.FIELD_BYTES
				)
			)
		end
		error(text, 0)
	end
	return fits(text, what)
end

local function needVar(c, port: string, display: string, ref: string)
	local v = kit:var(c, port)
	if not v then
		fail(display .. " must be wired to " .. ref)
	end
	return v
end

local function indentOf(c): number
	return math.clamp(int(c.Indent), 0, 10)
end

-- A value read from an Array Var or Map Var, for JSON: integers stay exact; text, numbers
-- and booleans are themselves. In an error, an index names element index and a key the
-- value of that key; the text is made only then.
local function wireValue(v, index: number?, key: string?)
	local t = typeof(v)
	if t == "string" or t == "boolean" or t == "integer" then
		return v
	end
	local where = if key
		then "the value of key " .. Json.quote(key)
		else "element " .. tostring(index)
	if t == "number" then
		if not Helpers.isFinite(v) then
			fail(
				string.format(
					"%s is %s, which JSON can't hold",
					where,
					if v ~= v then "NaN" else "infinite"
				)
			)
		end
		return v
	end
	fail(
		string.format(
			"%s is a %s, which JSON can't hold; use text, a number, an integer or a boolean",
			where,
			t
		)
	)
	return nil
end

-- whether JSON number text is a whole number an integer holds (JSON has no leading zeros)
local function isInt64(raw: string): boolean
	if not string.find(raw, "^%-?%d+$") then
		return false
	end
	local negative = string.sub(raw, 1, 1) == "-"
	local digits = if negative then string.sub(raw, 2) else raw
	if #digits ~= 19 then
		return #digits < 19
	end
	return digits <= (if negative then "9223372036854775808" else "9223372036854775807")
end

local KIND_NAME =
	{ string = "text", number = "a number", ["true"] = "a boolean", ["false"] = "a boolean" }

local function kindOf(node): string
	if node.t == "true" or node.t == "false" then
		return "boolean"
	end
	return node.t
end

-- Turns lossless tree nodes into the values one Array Var or Map Var can hold: all text,
-- all booleans, or all numbers. Numbers are integers when every one is written as a whole
-- number that fits one (so 9007199254740993 stays exact), otherwise numbers.
local function wireValues(nodes, holder: string, names: (number) -> string)
	local first
	local whole = true
	for i, node in nodes do
		local k = kindOf(node)
		if k ~= "string" and k ~= "number" and k ~= "boolean" then
			fail(
				string.format(
					"%s is %s; %s holds text, numbers or booleans",
					names(i),
					if k == "null" then "null" elseif k == "array" then "an array" else "an object",
					holder
				)
			)
		end
		if first == nil then
			first = i
		elseif kindOf(nodes[first]) ~= k then
			fail(
				string.format(
					"%s is %s, but %s is %s; %s holds one type",
					names(i),
					KIND_NAME[node.t],
					names(first),
					KIND_NAME[nodes[first].t],
					holder
				)
			)
		end
		if k == "number" and whole then
			whole = isInt64(node.raw)
		end
	end
	local out = table.create(#nodes)
	for i, node in nodes do
		local t = node.t
		if t == "string" then
			out[i] = fits(node.v, names(i))
		elseif t == "true" then
			out[i] = true
		elseif t == "false" then
			out[i] = false
		elseif whole then
			out[i] = integer.fromstring(node.raw)
		else
			out[i] = node.v
		end
	end
	return out
end

local function parseTree(text: string, want: string)
	local tree = Json.tree(text, READ)
	if tree.t ~= want then
		local k = kindOf(tree)
		fail(
			string.format(
				"JSON holds %s, not %s",
				if k == "array"
					then "an array"
					elseif k == "object" then "an object"
					elseif k == "string" then "a string"
					elseif k == "number" then "a number"
					elseif k == "boolean" then "a boolean"
					else "null",
				if want == "array" then "an array" else "an object"
			)
		)
	end
	return tree
end

-- input is read as jq reads it: a lone surrogate escape is U+FFFD
local JQ_DECODE = { replaceSurrogates = true, maxDepth = MAX_DEPTH, maxBytes = MAX_TEXT_BYTES }

-- each returns its outputs by field name, plus a list of { variable, value } writes
local RUN = {}

function RUN.json_quote(c)
	return { Output = fits(Json.quote(str(c.Input)), "Output") }
end

function RUN.json_unquote(c)
	return { Output = fits(Json.unquote(str(c.Input), READ), "Output"), Failed = false }
end

-- query steps at most, for owners lib_helpers calls restricted
local RESTRICTED_STEPS = 20000

function RUN.json_query(c)
	local resultsVar = kit:var(c, "Results")
	local all = settings().steps
	local steps = Helpers.limitFor(c, all, math.min(all, RESTRICTED_STEPS))
	-- compiling a new filter counts toward the run's steps
	local q, spent = Json.compile(
		str(c.Filter),
		{ maxSteps = steps, maxFilterDepth = MAX_FILTER_DEPTH, maxFilterBytes = MAX_FILTER_BYTES }
	)
	local input = Json.decode(str(c.JSON), JQ_DECODE)
	local results = q:run(input, {
		trusted = true,
		maxSteps = steps,
		spentSteps = spent,
		maxBytes = MAX_STRING_BYTES,
		maxResults = MAX_RESULTS,
		maxDepth = MAX_DEPTH,
	})
	local texts = table.create(#results)
	local total = 0
	for i, v in results do
		if i > 1 and not resultsVar then
			break
		end
		-- as jq -c writes them: NaN as null, infinities as the largest double
		local text = encodeFits(v, nil, if i == 1 then "Result" else "Result " .. i, "jq")
		total += #text
		if total > MAX_RESULT_BYTES then
			fail(
				string.format(
					"the first %d results are %d bytes together, more than the %d one run may give",
					i,
					total,
					MAX_RESULT_BYTES
				)
			)
		end
		texts[i] = text
	end
	local writes = {}
	if resultsVar then
		table.insert(writes, { resultsVar, texts })
	end
	return { Result = texts[1] or "", Count = #results }, writes
end

-- JSON for more elements or entries than these can't fit a text field: each element takes
-- at least 2 bytes ("0,") and each entry 5 ("\"\":0,"), so they are refused before any work
-- (set by start)
local MAX_ARRAY_ELEMENTS, MAX_MAP_ENTRIES = 0, 0

local function tooMany(n: number, what: string)
	fail(
		string.format(
			"JSON for %d %s is more than the %d bytes a text field holds",
			n,
			what,
			Helpers.FIELD_BYTES
		)
	)
end

function RUN.json_from_array(c)
	local var = needVar(c, "Array", "Array", "an Array Var Ref")
	local list = var.value
	local n = #list
	if n > MAX_ARRAY_ELEMENTS then
		tooMany(n, "elements")
	end
	local arr = Json.array(table.create(n))
	for i, v in list do
		arr[i] = wireValue(v, i)
	end
	return { JSON = encodeFits(arr, indentOf(c), "JSON"), Count = #arr }
end

function RUN.json_to_array(c)
	local var = needVar(c, "Array", "Array", "an Array Var Ref")
	local tree = parseTree(str(c.JSON), "array")
	local nodes = table.move(tree, 1, tree.n, 1, table.create(tree.n))
	local values = wireValues(nodes, "an Array Var", function(i)
		return "element " .. i
	end)
	return { Count = #values }, { { var, values } }
end

local function keyLess(a, b): boolean
	if typeof(a) == "integer" and typeof(b) == "integer" then
		return a < b
	end
	return tostring(a) < tostring(b)
end

function RUN.json_from_map(c)
	local var = needVar(c, "Map", "Map", "a Map Var Ref")
	local map = var.value
	local n = Helpers.count(map)
	if n > MAX_MAP_ENTRIES then
		tooMany(n, "entries")
	end
	local keys = table.create(n)
	local kinds = {}
	for k in map do
		table.insert(keys, k)
		local tk = typeof(k)
		if tk ~= "string" and tk ~= "integer" then
			fail(string.format("a key is a %s; JSON keys come from text or integer keys", tk))
		end
		kinds[tk] = true
	end
	-- one kind of key sorts with <; text and integers together sort as keyLess does
	if kinds.string and kinds.integer then
		table.sort(keys, keyLess)
	else
		table.sort(keys)
	end
	local obj, order = Json.newObject()
	for _, k in keys do
		local name = tostring(k)
		obj[name] = wireValue(map[k], nil, name)
		table.insert(order, name)
	end
	return { JSON = encodeFits(obj, indentOf(c), "JSON"), Count = n }
end

function RUN.json_to_map(c)
	local var = needVar(c, "Map", "Map", "a Map Var Ref")
	local tree = parseTree(str(c.JSON), "object")
	local intKeys = c.IntegerKeys == true
	-- duplicate keys: the last value wins, as in JSON.parse
	local last, names = {}, {}
	for i = 1, tree.n do
		local name = tree.names[i]
		if last[name] == nil then
			table.insert(names, name)
		end
		last[name] = tree.vals[i]
	end
	local nodes = table.create(#names)
	for i, name in names do
		nodes[i] = last[name]
	end
	local values = wireValues(nodes, "a Map Var", function(i)
		return "the value of key " .. Json.quote(names[i])
	end)
	local map = {}
	for i, name in names do
		fits(name, "key " .. Json.quote(name))
		local key: any = name
		if intKeys then
			if not string.find(name, "^%-?[1-9]%d*$") and name ~= "0" then
				fail(
					string.format(
						"key %s is not a whole number such as 12, which Integer Keys needs",
						Json.quote(name)
					)
				)
			end
			key = tonumber(name)
			if math.abs(key) > MAX_SAFE then
				fail(
					string.format(
						"key %s is too big for an integer key; the most is 2^53",
						Json.quote(name)
					)
				)
			end
		end
		map[key] = values[i]
	end
	return { Count = #names }, { { var, map } }
end

function Gates.start(helpers)
	Helpers = helpers
	int, str = Helpers.int, Helpers.str
	MAX_ARRAY_ELEMENTS = (Helpers.FIELD_BYTES - 1) // 2
	MAX_MAP_ENTRIES = (Helpers.FIELD_BYTES - 1) // 5
	kit = Helpers.gates({
		mod = "json",
		specs = Specs,
		run = RUN,
		before = function()
			Json = require("./api")
		end,
		tickSeconds = function()
			return settings().tickSeconds
		end,
		maxWaiting = MAX_WAITING,
		name = "JSON",
	})
	kit:start()
	return kit
end

return Gates
