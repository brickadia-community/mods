--!nonstrict
-- The JSON functions, -> and ->> (through json, Database.setJson).

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local NULL, fail, failAt = P.NULL, P.fail, P.failAt
	local V = P.values
	local charge, I0, I1, intFromText = V.charge, V.I0, V.I1, V.intFromText
	local kindOf, realText = V.kindOf, V.realText
	local F = P.functions
	local capText, chargeArgs, checkSize, defFunc = F.capText, F.chargeArgs, F.checkSize, F.defFunc
	local textArg, toIntValue = F.textArg, F.toIntValue

	------------------------------------------------------------------------------
	-- JSON functions, with SQLite's results, through json (Database.setJson). Without it
	-- they fail at compile time. Input is RFC 8259 JSON text: SQLite's JSON5 extensions are
	-- malformed JSON here. Each JSON value keeps its source text (Json.tree), so json() and
	-- -> give numbers, strings and duplicate keys back as written, as SQLite does.

	local Json = nil

	-- Arrays and objects inside each other: the reader refuses deeper JSON, so no function
	-- makes deeper JSON either (SQLite allows 1,000).
	local MAX_DEPTH = 512
	local READ = { maxDepth = MAX_DEPTH }

	-- Bytes that make charge check the clock, as a loop over the values of an array or object
	-- does every 256 of them.
	local CHECK = 16 * 1024

	local function tooDeep()
		fail("JSON is nested more than %d levels deep", MAX_DEPTH)
	end

	-- the last two texts parsed and their trees, as rows often read one JSON text more than
	-- once, or a column's JSON and a constant one, as in json_patch(doc, '{...}')
	local lastJson, lastJsonOk, lastJsonTree = nil, false, nil
	local prevJson, prevJsonOk, prevJsonTree = nil, false, nil

	local function setJson(api)
		Json = api
		lastJson, lastJsonOk, lastJsonTree = nil, false, nil
		prevJson, prevJsonOk, prevJsonTree = nil, false, nil
	end

	-- the functions that need json, with their least and most arguments (nil: no most);
	-- "->" and "->>" are their operators, and json_group_array and json_group_object, in
	-- db_compile.luau, their aggregates
	local JSON_FUNCS = {
		json = { 1, 1 },
		json_valid = { 1, 2 },
		json_extract = { 1 },
		json_type = { 1, 2 },
		json_array = { 0 },
		json_object = { 0 },
		json_array_length = { 1, 2 },
		json_quote = { 1, 1 },
		json_set = { 0 },
		json_insert = { 0 },
		json_replace = { 0 },
		json_remove = { 0 },
		json_patch = { 2, 2 },
		json_pretty = { 1, 2 },
		json_error_position = { 1, 1 },
	}

	local function needJson(name: string, at: number?)
		if not Json then
			failAt(at, "%s needs the json mod", name)
		end
	end

	-- Reads JSON text: whether it is JSON, and its tree. json reads one text to its end, so the
	-- clock is checked after each, and many rows of long JSON stop in time.
	local function readTree(text: string): (boolean, any)
		local ok, tree = pcall(Json.tree, text, READ)
		charge(CHECK)
		return ok, tree
	end

	local function parseJson(v)
		local text = textArg(v)
		if text == lastJson then
			return lastJsonOk, lastJsonTree
		elseif text == prevJson then
			local ok, tree = prevJsonOk, prevJsonTree
			prevJson, prevJsonOk, prevJsonTree = lastJson, lastJsonOk, lastJsonTree
			lastJson, lastJsonOk, lastJsonTree = text, ok, tree
			return ok, tree
		end
		local ok, tree = readTree(text)
		prevJson, prevJsonOk, prevJsonTree = lastJson, lastJsonOk, lastJsonTree
		lastJson, lastJsonOk, lastJsonTree = text, ok, tree
		return ok, tree
	end

	local function jsonTree(v)
		local ok, tree = parseJson(v)
		if not ok then
			fail("malformed JSON")
		end
		return tree
	end

	-- the deepest level arrayText and objectText have written since minify started
	local deepest = 0

	-- Write an array or object node as minified JSON text after out[k], every number,
	-- string and key as written, and return the index of its last piece. level is how many
	-- arrays and objects the node is in, itself included. Children that are neither are
	-- written in place.
	local arrayText, objectText

	function arrayText(node, out, level: number, k: number): number
		if level > deepest then
			deepest = level
			if level > MAX_DEPTH then
				tooDeep()
			end
		end
		charge(0)
		k += 1
		out[k] = "["
		for i = 1, node.n do
			if i % 256 == 0 then
				charge(CHECK)
			end
			if i > 1 then
				k += 1
				out[k] = ","
			end
			local c = node[i]
			local ct = c.t
			if ct == "number" or ct == "string" then
				k += 1
				out[k] = c.raw
			elseif ct == "array" then
				k = arrayText(c, out, level + 1, k)
			elseif ct == "object" then
				k = objectText(c, out, level + 1, k)
			else
				k += 1
				out[k] = ct
			end
		end
		k += 1
		out[k] = "]"
		return k
	end

	function objectText(node, out, level: number, k: number): number
		if level > deepest then
			deepest = level
			if level > MAX_DEPTH then
				tooDeep()
			end
		end
		charge(0)
		local keys, vals = node.keys, node.vals
		k += 1
		out[k] = "{"
		for i = 1, node.n do
			if i % 256 == 0 then
				charge(CHECK)
			end
			if i > 1 then
				k += 1
				out[k] = ","
			end
			out[k + 1] = keys[i]
			out[k + 2] = ":"
			k += 2
			local c = vals[i]
			local ct = c.t
			if ct == "number" or ct == "string" then
				k += 1
				out[k] = c.raw
			elseif ct == "array" then
				k = arrayText(c, out, level + 1, k)
			elseif ct == "object" then
				k = objectText(c, out, level + 1, k)
			else
				k += 1
				out[k] = ct
			end
		end
		k += 1
		out[k] = "}"
		return k
	end

	-- A node as minified JSON text, and how deep it nests. level: as in arrayText, 1 unless
	-- the text goes inside an array.
	local function minify(node, level: number?): (string, number)
		local out = {}
		local from = level or 1
		deepest = from - 1
		local t = node.t
		if t == "array" then
			arrayText(node, out, from, 0)
		elseif t == "object" then
			objectText(node, out, from, 0)
		else
			out[1] = if t == "number" or t == "string" then node.raw else t
		end
		return capText(table.concat(out)), deepest
	end

	-- a node as an SQL value, as json_extract and ->> give it; the second result tells whether
	-- it is JSON text (an array or object), which json_array and the like embed as JSON, by
	-- how deep it nests (see toJsonIn)
	local function sqlValue(node)
		local t = node.t
		if t == "null" then
			return NULL, false
		elseif t == "true" then
			return I1, false
		elseif t == "false" then
			return I0, false
		elseif t == "number" then
			if string.find(node.raw, "^%-?%d+$") then
				local v = intFromText(node.raw)
				if v ~= nil then
					return v, false
				end
			end
			return tonumber(node.raw) :: number, false
		elseif t == "string" then
			return capText(node.v), false
		end
		return minify(node)
	end

	local JSON_TYPES = {
		null = "null",
		["true"] = "true",
		["false"] = "false",
		string = "text",
		array = "array",
		object = "object",
	}

	local function jsonType(node): string
		if node.t == "number" then
			return if string.find(node.raw, "[.eE]") then "real" else "integer"
		end
		return JSON_TYPES[node.t]
	end

	local NOT_FOUND = {}

	-- path text as SQLite quotes it in an error
	local function quoteText(p: string): string
		return "'" .. string.gsub(p, "'", "''") .. "'"
	end

	-- The key of the step ".key" or '."key"' at position i of path text p: the key, the
	-- position after the step, and, for a quoted key, its text as written; nil for a bad step.
	local function keyStep(p: string, i: number): (string?, number, string?)
		if string.sub(p, i + 1, i + 1) == '"' then
			local close = string.find(p, '"', i + 2, true)
			if not close then
				return nil, 0, nil
			end
			local written = string.sub(p, i + 2, close - 1)
			local key = written
			if string.find(key, "\\", 1, true) then
				local ok, v = pcall(Json.unquote, '"' .. key .. '"')
				if ok then
					key = v
				end
			end
			return key, close + 1, written
		end
		local stop = string.find(p, "[.%[]", i + 1) or #p + 1
		local key = string.sub(p, i + 1, stop - 1)
		if key == "" then
			return nil, 0, nil
		end
		return key, stop, nil
	end

	-- The index of the step "[N]", "[#]" or "[#-N]" at position i of p, in an array of n
	-- values (n for "[#]", past the end): the index from 0 and the position of its "]", or nil
	-- for a bad step.
	local function indexStep(p: string, i: number, n: number): (number?, number)
		if string.sub(p, i + 1, i + 1) == "#" then
			local digits, e = string.match(p, "^%-(%d+)()%]", i + 2)
			if digits then
				return n - (tonumber(digits) :: number), e :: number
			elseif string.sub(p, i + 2, i + 2) == "]" then
				return n, i + 2
			end
			return nil, 0
		end
		local digits, e = string.match(p, "^(%d+)()%]", i + 1)
		if not digits then
			return nil, 0
		end
		return tonumber(digits) :: number, e :: number
	end

	-- the index of the first member of object node named key, or nil
	local function memberOf(node, key: string): number?
		local names = node.names
		for k = 1, node.n do
			if names[k] == key then
				return k
			end
		end
		return nil
	end

	-- Follows path from position i of path text p, as SQLite does: a step is parsed only when
	-- the value it applies to can have it, so a missing key ends the lookup before a bad rest.
	-- Returns the node, NOT_FOUND, or nil and false for a bad path.
	local function lookupFrom(node, p: string, i: number)
		while i <= #p do
			local c = string.sub(p, i, i)
			if c == "." then
				local key, nexti = keyStep(p, i)
				if not key then
					return nil, false
				end
				if node.t ~= "object" then
					return NOT_FOUND
				end
				local k = memberOf(node, key)
				if not k then
					return NOT_FOUND
				end
				node, i = node.vals[k], nexti
			elseif c == "[" then
				if node.t ~= "array" then
					return NOT_FOUND
				end
				local idx, close = indexStep(p, i, node.n)
				if not idx then
					return nil, false
				end
				if idx < 0 or idx >= node.n then
					return NOT_FOUND
				end
				node, i = node[idx + 1], close + 1
			else
				return nil, false
			end
		end
		return node
	end

	-- the node at an SQL path value, or NOT_FOUND; a bad path is an error
	local function lookup(root, pathValue)
		local p = textArg(pathValue)
		if string.sub(p, 1, 1) ~= "$" then
			fail("bad JSON path: %s", quoteText(p))
		end
		local node, okPath = lookupFrom(root, p, 2)
		if node == nil and okPath == false then
			fail("bad JSON path: %s", quoteText(p))
		end
		return node
	end

	-- The right side of -> and ->>: a path, or a short form, read as SQLite does: digits
	-- (none too) are an index, text in [ ] a step, any other text a key.
	local function arrowLookup(root, rhs)
		local p = textArg(rhs)
		if string.sub(p, 1, 1) == "$" then
			return lookup(root, rhs)
		end
		local path
		if string.find(p, "^%d*$") then
			path = "[" .. p .. "]"
		elseif string.sub(p, 1, 1) == "[" and #p >= 3 and string.sub(p, -1) == "]" then
			path = p
		else
			path = '."' .. p .. '"'
		end
		local node, okPath = lookupFrom(root, path, 1)
		if node == nil and okPath == false then
			fail("bad JSON path: %s", quoteText(p))
		end
		return node
	end

	-- SQLite writes a REAL in JSON with "%!.15g", infinities as 9.0e+999, NaN as null
	local function jsonReal(r: number): string
		if r ~= r then
			return "null"
		elseif r == math.huge then
			return "9.0e+999"
		elseif r == -math.huge then
			return "-9.0e+999"
		elseif r == 0 then
			return "0.0"
		end
		return realText(r)
	end

	-- an SQL value as JSON text; isJson: the value came from a JSON function as JSON text
	local function toJson(v, isJson): string
		if v == NULL then
			return "null"
		end
		local t = typeof(v)
		if t == "string" then
			return if isJson then v else Json.quoteString(v)
		elseif t == "integer" then
			return tostring(v)
		elseif t == "number" then
			return jsonReal(v)
		elseif t == "boolean" then
			return if v then "true" else "false"
		end
		fail("JSON can't hold a %s value", string.upper(kindOf(v)))
		return ""
	end

	-- Whether JSON text s is MAX_DEPTH levels deep, so that it can't go inside an array or
	-- object. Text shorter than 2 * MAX_DEPTH bytes can't be that deep, so most is never read.
	local function atMaxDepth(s: string): boolean
		if #s < 2 * MAX_DEPTH then
			return false
		end
		local find, byte = string.find, string.byte
		local depth, i = 0, 1
		while true do
			local j = find(s, '[%[%]{}"]', i)
			if not j then
				return false
			end
			local c = byte(s, j)
			if c == 34 then
				i = j + 1
				while true do
					local q = find(s, '["\\]', i)
					if not q then
						return false
					end
					if byte(s, q) == 92 then
						i = q + 2
					else
						i = q + 1
						break
					end
				end
			elseif c == 91 or c == 123 then
				depth += 1
				if depth >= MAX_DEPTH then
					return true
				end
				i = j + 1
			else
				depth -= 1
				i = j + 1
			end
		end
	end

	-- toJson for a value that goes inside an array or object, and how deep the value nests:
	-- isJson, from a JSON function, is how deep its JSON text nests, or true when that isn't
	-- known (an aggregate's result), which the text is read for only when it is long enough
	-- to be too deep; true stays unknown.
	local function toJsonIn(v, isJson): (string, number | boolean)
		local s = toJson(v, isJson)
		if not isJson or v == NULL then
			return s, 0
		elseif isJson == true then
			if atMaxDepth(s) then
				tooDeep()
			end
			return s, true
		elseif isJson >= MAX_DEPTH then
			tooDeep()
		end
		return s, isJson
	end

	-- the depth of an array or object around values of depths a and b (see toJsonIn)
	local function around(a: number | boolean, b: number | boolean): number | boolean
		if a == true or b == true then
			return true
		end
		return math.max(a :: number, b :: number)
	end

	-- JSON function bodies: f(args, count, isJson) returns the value and whether it is JSON
	-- text, as how deep it nests (see toJsonIn); isJson[i] tells that of argument i.
	local JSON_IMPL = {}

	JSON_IMPL.json = function(a)
		if a[1] == NULL then
			return NULL, false
		end
		return minify(jsonTree(a[1]))
	end

	JSON_IMPL.json_valid = function(a, n)
		if n >= 2 then
			local flags = if a[2] == NULL then I0 else toIntValue(a[2])
			local fl = if typeof(flags) == "integer" then integer.tonumber(flags) else 0
			if fl < 1 or fl > 15 then
				fail("FLAGS parameter to json_valid() must be between 1 and 15")
			end
			if a[1] == NULL then
				return NULL, false
			end
			-- 4 and 8 ask about JSONB, which text never is
			if fl % 4 == 0 then
				return I0, false
			end
		end
		if a[1] == NULL then
			return NULL, false
		end
		local ok = parseJson(a[1])
		return if ok then I1 else I0, false
	end

	JSON_IMPL.json_extract = function(a, n)
		if a[1] == NULL then
			return NULL, false
		end
		local root = jsonTree(a[1])
		if n < 2 then
			return NULL, false
		end
		if n == 2 then
			if a[2] == NULL then
				return NULL, false
			end
			local node = lookup(root, a[2])
			if node == NOT_FOUND then
				return NULL, false
			end
			return sqlValue(node)
		end
		-- each path is charged as it goes, and the result stops at the size a text value keeps
		local parts, size, deepest = {}, 1, 1
		for i = 2, n do
			if a[i] == NULL then
				return NULL, false
			end
			local node = lookup(root, a[i])
			local part, d = "null", 1
			if node ~= NOT_FOUND then
				part, d = minify(node, 2)
			end
			size += #part + 1
			checkSize(size)
			charge(#part)
			parts[#parts + 1] = part
			deepest = math.max(deepest, d)
		end
		return capText("[" .. table.concat(parts, ",") .. "]"), deepest
	end

	JSON_IMPL.json_type = function(a, n)
		if a[1] == NULL or (n >= 2 and a[2] == NULL) then
			return NULL, false
		end
		local node = jsonTree(a[1])
		if n >= 2 then
			node = lookup(node, a[2])
			if node == NOT_FOUND then
				return NULL, false
			end
		end
		return jsonType(node), false
	end

	JSON_IMPL.json_array_length = function(a, n)
		if a[1] == NULL or (n >= 2 and a[2] == NULL) then
			return NULL, false
		end
		local node = jsonTree(a[1])
		if n >= 2 then
			node = lookup(node, a[2])
			if node == NOT_FOUND then
				return NULL, false
			end
		end
		return integer.create(if node.t == "array" then node.n else 0), false
	end

	JSON_IMPL.json_array = function(a, n, isJson)
		local parts, size, deepest = table.create(n), 1, 0
		for i = 1, n do
			local part, d = toJsonIn(a[i], isJson[i])
			size += #part + 1
			checkSize(size)
			charge(#part)
			parts[i] = part
			deepest = around(deepest, d)
		end
		return capText("[" .. table.concat(parts, ",") .. "]"),
			if deepest == true then true else (deepest :: number) + 1
	end

	JSON_IMPL.json_object = function(a, n, isJson)
		if n % 2 == 1 then
			fail("json_object() requires an even number of arguments")
		end
		local parts, size, deepest = {}, 1, 0
		for i = 1, n, 2 do
			if typeof(a[i]) ~= "string" then
				fail("json_object() labels must be TEXT")
			end
			local value, d = toJsonIn(a[i + 1], isJson[i + 1])
			local part = Json.quoteString(a[i]) .. ":" .. value
			size += #part + 1
			checkSize(size)
			charge(#part)
			parts[#parts + 1] = part
			deepest = around(deepest, d)
		end
		return capText("{" .. table.concat(parts, ",") .. "}"),
			if deepest == true then true else (deepest :: number) + 1
	end

	JSON_IMPL.json_quote = function(a, _, isJson)
		return capText(toJson(a[1], isJson[1])), isJson[1] or 0
	end

	------------------------------------------------------------------------------
	-- Changing documents: json_set, json_insert, json_replace, json_remove, and json_patch,
	-- with SQLite's results. Trees are never changed in place (parseJson keeps the last one):
	-- an edit copies the nodes on its path and shares the rest.

	local NULL_NODE = { t = "null" }
	local TRUE_NODE = { t = "true" }
	local FALSE_NODE = { t = "false" }
	-- what an edit returns for a value to take out
	local REMOVE = {}

	local function newObject()
		return { t = "object", n = 0, keys = {}, names = {}, vals = {} }
	end

	-- a copy costs as much against the time limit as reading 16 bytes for each member
	local function copyObject(node)
		charge(node.n * 16)
		return {
			t = "object",
			n = node.n,
			keys = table.clone(node.keys),
			names = table.clone(node.names),
			vals = table.clone(node.vals),
		}
	end

	local function copyArray(node)
		charge(node.n * 16)
		local c = table.move(node, 1, node.n, 1, table.create(node.n))
		c.t, c.n = "array", node.n
		return c
	end

	-- An SQL value as the node an edit puts in, as SQLite writes it there: JSON text from a
	-- JSON function as that JSON, a REAL with "%!.15g", and an infinity as 9e999.
	local function valueNode(v, isJson)
		if v == NULL then
			return NULL_NODE
		end
		local t = typeof(v)
		if t == "string" then
			if isJson then
				local ok, tree = readTree(v)
				if ok then
					return tree
				end
			end
			return { t = "string", raw = Json.quoteString(v), v = v }
		elseif t == "integer" then
			return { t = "number", raw = tostring(v) }
		elseif t == "number" then
			if v ~= v then
				return NULL_NODE
			elseif v == math.huge or v == -math.huge then
				return { t = "number", raw = if v > 0 then "9e999" else "-9e999" }
			end
			return { t = "number", raw = jsonReal(v) }
		elseif t == "boolean" then
			return if v then TRUE_NODE else FALSE_NODE
		end
		fail("JSON can't hold a %s value", string.upper(kindOf(v)))
		return NULL_NODE
	end

	local BAD_PATH = {}

	-- The value the rest of path p from position i makes where nothing is, holding val at its
	-- end: objects for keys and arrays for the index 0 (or "[#]"); nil when the rest can't be
	-- made, such as an index past 0. Raises BAD_PATH for a bad step.
	local function create(p: string, i: number, val)
		if i > #p then
			return val
		end
		local c = string.sub(p, i, i)
		if c == "." then
			local key, nexti, written = keyStep(p, i)
			if not key then
				error(BAD_PATH, 0)
			end
			local child = create(p, nexti, val)
			if child == nil then
				return nil
			end
			local o = newObject()
			o.n, o.names[1], o.vals[1] = 1, key, child
			o.keys[1] = if written then '"' .. written .. '"' else Json.quoteString(key)
			return o
		elseif c == "[" then
			local idx, close = indexStep(p, i, 0)
			if not idx then
				error(BAD_PATH, 0)
			end
			if idx ~= 0 then
				return nil
			end
			local child = create(p, close + 1, val)
			if child == nil then
				return nil
			end
			return { t = "array", n = 1, child }
		end
		error(BAD_PATH, 0)
		return nil
	end

	-- Edits the value at the rest of path p from position i inside node: mode "set",
	-- "insert" (only where nothing is), "replace" (only where a value is), or "remove".
	-- Returns the new node, REMOVE when node itself goes, or nil for no change. A step is read
	-- only when node can have it, as in lookupFrom; a bad one raises BAD_PATH.
	local function edit(node, p: string, i: number, mode: string, val)
		if i > #p then
			if mode == "insert" then
				return nil
			elseif mode == "remove" then
				return REMOVE
			end
			return val
		end
		local c = string.sub(p, i, i)
		if c == "." then
			local key, nexti, written = keyStep(p, i)
			if not key then
				error(BAD_PATH, 0)
			end
			if node.t ~= "object" then
				return nil
			end
			local k = memberOf(node, key)
			if k then
				local child = edit(node.vals[k], p, nexti, mode, val)
				if child == nil then
					return nil
				end
				local o = copyObject(node)
				if child == REMOVE then
					table.remove(o.keys, k)
					table.remove(o.names, k)
					table.remove(o.vals, k)
					o.n -= 1
				else
					o.vals[k] = child
				end
				return o
			end
			if mode ~= "set" and mode ~= "insert" then
				return nil
			end
			local child = create(p, nexti, val)
			if child == nil then
				return nil
			end
			local o = copyObject(node)
			local n = o.n + 1
			o.n, o.names[n], o.vals[n] = n, key, child
			o.keys[n] = if written then '"' .. written .. '"' else Json.quoteString(key)
			return o
		elseif c == "[" then
			if node.t ~= "array" then
				return nil
			end
			local idx, close = indexStep(p, i, node.n)
			if not idx then
				error(BAD_PATH, 0)
			end
			if idx < 0 or idx > node.n then
				return nil
			end
			if idx < node.n then
				local child = edit(node[idx + 1], p, close + 1, mode, val)
				if child == nil then
					return nil
				end
				local a = copyArray(node)
				if child == REMOVE then
					table.remove(a, idx + 1)
					a.n -= 1
				else
					a[idx + 1] = child
				end
				return a
			end
			if mode ~= "set" and mode ~= "insert" then
				return nil
			end
			local child = create(p, close + 1, val)
			if child == nil then
				return nil
			end
			local a = copyArray(node)
			a.n += 1
			a[a.n] = child
			return a
		end
		error(BAD_PATH, 0)
		return nil
	end

	-- root edited at the path value pathValue; REMOVE when the root itself goes
	local function editAt(root, pathValue, mode: string, val)
		local p = textArg(pathValue)
		if string.sub(p, 1, 1) ~= "$" then
			fail("bad JSON path: %s", quoteText(p))
		end
		local ok, r = pcall(edit, root, p, 2, mode, val)
		if not ok then
			if r == BAD_PATH then
				fail("bad JSON path: %s", quoteText(p))
			end
			error(r, 0)
		end
		return if r == nil then root else r
	end

	for name, mode in { json_set = "set", json_insert = "insert", json_replace = "replace" } do
		JSON_IMPL[name] = function(a, n, isJson)
			if n == 0 then
				return NULL, false
			end
			if n % 2 == 0 then
				fail("%s() needs an odd number of arguments", name)
			end
			if a[1] == NULL then
				return NULL, false
			end
			local root = jsonTree(a[1])
			for i = 2, n, 2 do
				if a[i] ~= NULL then
					charge(0)
					root = editAt(root, a[i], mode, valueNode(a[i + 1], isJson[i + 1]))
				end
			end
			return minify(root)
		end
	end

	JSON_IMPL.json_remove = function(a, n)
		if n == 0 or a[1] == NULL then
			return NULL, false
		end
		local root = jsonTree(a[1])
		for i = 2, n do
			if a[i] == NULL then
				return NULL, false
			end
			charge(0)
			root = editAt(root, a[i], "remove", nil)
			if root == REMOVE then
				return NULL, false
			end
		end
		return minify(root)
	end

	-- RFC 7396 MergePatch of target (nil where there is none) with patch, as SQLite applies
	-- it: each member of patch, in order, goes to the first member of its name, those an
	-- earlier one added included. Members that go are marked and dropped at the end, and
	-- nextSame links the members of one name, so a patch costs no more than its size and the
	-- target's together.
	local function mergePatch(target, patch)
		if patch.t ~= "object" then
			return patch
		end
		charge(patch.n * 16)
		local keys, names, vals, n
		if target and target.t == "object" then
			charge(target.n * 16)
			keys, names, vals, n =
				table.clone(target.keys),
				table.clone(target.names),
				table.clone(target.vals),
				target.n
		else
			keys, names, vals, n = {}, {}, {}, 0
		end
		local first, nextSame = {}, {}
		for i = n, 1, -1 do
			local name = names[i]
			nextSame[i] = first[name]
			first[name] = i
		end
		local gone = nil
		for i = 1, patch.n do
			local name, pv = patch.names[i], patch.vals[i]
			local k = first[name]
			if pv.t == "null" then
				if k then
					gone = gone or {}
					gone[k] = true
					first[name] = nextSame[k]
				end
			elseif k then
				vals[k] = mergePatch(vals[k], pv)
			else
				n += 1
				keys[n], names[n], vals[n] = patch.keys[i], name, mergePatch(nil, pv)
				first[name] = n
			end
		end
		local o = { t = "object", n = n, keys = keys, names = names, vals = vals }
		if gone then
			local m = 0
			local k2, n2, v2 = {}, {}, {}
			for i = 1, n do
				if not gone[i] then
					m += 1
					k2[m], n2[m], v2[m] = keys[i], names[i], vals[i]
				end
			end
			o.n, o.keys, o.names, o.vals = m, k2, n2, v2
		end
		return o
	end

	JSON_IMPL.json_patch = function(a)
		if a[1] == NULL or a[2] == NULL then
			return NULL, false
		end
		local target = jsonTree(a[1])
		local patch = jsonTree(a[2])
		return minify(mergePatch(target, patch))
	end

	-- json_pretty: each value of an array or object on a line of its own, indented with
	-- indent (four spaces by default) once per level, and a space after each colon. The
	-- size is checked as it grows, as a deep tree with a long indent writes far more text
	-- than it reads.
	local function prettyText(node, indent: string, level: number, out, size)
		local t = node.t
		local function put(s: string)
			size[1] += #s
			checkSize(size[1])
			out[#out + 1] = s
		end
		if (t == "array" or t == "object") and node.n > 0 then
			charge(0)
			put(if t == "array" then "[\n" else "{\n")
			local inner = string.rep(indent, level + 1)
			for i = 1, node.n do
				if i % 256 == 0 then
					charge(CHECK)
				end
				if i > 1 then
					put(",\n")
				end
				put(inner)
				if t == "array" then
					prettyText(node[i], indent, level + 1, out, size)
				else
					put(node.keys[i])
					put(": ")
					prettyText(node.vals[i], indent, level + 1, out, size)
				end
			end
			put("\n")
			put(string.rep(indent, level))
			put(if t == "array" then "]" else "}")
		elseif t == "array" then
			put("[]")
		elseif t == "object" then
			put("{}")
		elseif t == "number" or t == "string" then
			put(node.raw)
		else
			put(t)
		end
	end

	JSON_IMPL.json_pretty = function(a, n)
		if a[1] == NULL then
			return NULL, false
		end
		local root = jsonTree(a[1])
		local indent = if n >= 2 and a[2] ~= NULL then textArg(a[2]) else "    "
		-- an indent longer than a text value could never fit a line
		checkSize(#indent)
		local out = {}
		prettyText(root, indent, 0, out, { 0 })
		return table.concat(out), true
	end

	------------------------------------------------------------------------------
	-- json_error_position, ported from SQLite's JSON parser (jsonTranslateTextToBlob and
	-- json5Whitespace in json.c; public domain, see docs/README.md, Credits), as its result
	-- is where that parser stops: 0 for text it reads, JSON5 included, else the character,
	-- counted from 1, where it found the error. Text past a whole value gives 1. Positions
	-- below count bytes from 0, as the C code does; past the end reads 0.

	local function errorPosition(z: string): number
		local len = #z
		local function at(k: number): number
			if k >= len then
				return 0
			end
			return string.byte(z, k + 1)
		end
		local function isDigit(c: number): boolean
			return c >= 48 and c <= 57
		end
		local function isXDigit(c: number): boolean
			return isDigit(c) or (c >= 97 and c <= 102) or (c >= 65 and c <= 70)
		end
		local function isAlnum(c: number): boolean
			return isDigit(c) or (c >= 97 and c <= 122) or (c >= 65 and c <= 90)
		end
		local function isSpace(c: number): boolean
			return c == 32 or c == 9 or c == 10 or c == 13
		end
		-- the identifier bytes of an unquoted JSON5 key: letters, _, $, and every byte of
		-- a multibyte character; digits after the first
		local function isId1(c: number): boolean
			return (c >= 97 and c <= 122)
				or (c >= 65 and c <= 90)
				or c == 95
				or c == 36
				or c >= 0x80
		end
		local function is4Hex(k: number): boolean
			return isXDigit(at(k))
				and isXDigit(at(k + 1))
				and isXDigit(at(k + 2))
				and isXDigit(at(k + 3))
		end
		local function matchNoCase(k: number, word: string): boolean
			return string.lower(string.sub(z, k + 1, k + #word)) == word
		end

		-- the bytes of JSON5 white space and comments at k
		local function ws5(k: number): number
			local n = k
			while true do
				local c = at(n)
				if c == 9 or c == 10 or c == 11 or c == 12 or c == 13 or c == 32 then
					n += 1
				elseif c == 47 then -- /
					local c1 = at(n + 1)
					if c1 == 42 and at(n + 2) ~= 0 then -- /*
						local j = n + 3
						while at(j) ~= 47 or at(j - 1) ~= 42 do
							if at(j) == 0 then
								return n - k
							end
							j += 1
						end
						n = j + 1
					elseif c1 == 47 then -- //
						local j = n + 2
						while at(j) ~= 0 do
							local cj = at(j)
							if cj == 10 or cj == 13 then
								break
							end
							if
								cj == 0xe2
								and at(j + 1) == 0x80
								and (at(j + 2) == 0xa8 or at(j + 2) == 0xa9)
							then
								j += 2
								break
							end
							j += 1
						end
						n = j
						if at(n) ~= 0 then
							n += 1
						end
					else
						return n - k
					end
				elseif c == 0xc2 and at(n + 1) == 0xa0 then
					n += 2
				elseif c == 0xe1 and at(n + 1) == 0x9a and at(n + 2) == 0x80 then
					n += 3
				elseif c == 0xe2 then
					local c1, c2 = at(n + 1), at(n + 2)
					if
						c1 == 0x80
						and c2 >= 0x80
						and (c2 <= 0x8a or c2 == 0xa8 or c2 == 0xa9 or c2 == 0xaf)
					then
						n += 3
					elseif c1 == 0x81 and c2 == 0x9f then
						n += 3
					else
						return n - k
					end
				elseif c == 0xe3 and at(n + 1) == 0x80 and at(n + 2) == 0x80 then
					n += 3
				elseif c == 0xef and at(n + 1) == 0xbb and at(n + 2) == 0xbf then
					n += 3
				else
					return n - k
				end
			end
		end

		local iErr, depth = 0, 0
		local isText = false -- whether the last value read was a string

		-- The value at i: the position after it, or 0 at the end of the text, -1 for an error,
		-- and -2, -3, -4, and -5 for }, ], ",", and ":" (iErr then where they are).
		local function value(i: number): number
			charge(0)
			isText = false
			while true do
				local c = at(i)
				if c == 123 or c == 91 then -- { [
					depth += 1
					if depth > 1000 then
						iErr = i
						return -1
					end
					local obj = c == 123
					local close = if obj then -2 else -3
					local closeByte = if obj then 125 else 93
					local j = i + 1
					while true do
						local x = value(j)
						if obj then
							if x <= 0 then
								if x == -2 then
									j = iErr
									break
								end
								j += ws5(j)
								local cj = at(j)
								if
									isId1(cj) or (cj == 92 and at(j + 1) == 117 and is4Hex(j + 2))
								then
									local k = j + 1
									while true do
										local ck = at(k)
										if (isId1(ck) or isDigit(ck)) and ws5(k) == 0 then
											k += 1
										elseif ck == 92 and at(k + 1) == 117 and is4Hex(k + 2) then
											k += 1
										else
											break
										end
									end
									x = k
									isText = true
								else
									if x ~= -1 then
										iErr = j
									end
									return -1
								end
							end
							if not isText then
								iErr = j
								return -1
							end
							j = x
							local skip = false
							if at(j) == 58 then -- :
								j += 1
								skip = true
							elseif isSpace(at(j)) then
								repeat
									j += 1
								until not isSpace(at(j))
								if at(j) == 58 then
									j += 1
									skip = true
								end
							end
							if not skip then
								x = value(j)
								if x ~= -5 then
									if x ~= -1 then
										iErr = j
									end
									return -1
								end
								j = iErr + 1
							end
							x = value(j)
							if x <= 0 then
								if x ~= -1 then
									iErr = j
								end
								return -1
							end
						else
							if x <= 0 then
								if x == -3 then
									j = iErr
									break
								end
								if x ~= -1 then
									iErr = j
								end
								return -1
							end
						end
						j = x
						local cj = at(j)
						if cj == 44 then
							j += 1
							continue
						elseif cj == closeByte then
							break
						end
						if isSpace(cj) then
							repeat
								j += 1
							until not isSpace(at(j))
							cj = at(j)
							if cj == 44 then
								j += 1
								continue
							elseif cj == closeByte then
								break
							end
						end
						x = value(j)
						if x == -4 then
							j = iErr + 1
							continue
						elseif x == close then
							j = iErr
							break
						end
						iErr = j
						return -1
					end
					depth -= 1
					isText = false
					return j + 1
				elseif c == 34 or c == 39 then -- " '
					local j = i + 1
					while true do
						local cj = at(j)
						if cj == c then
							break
						elseif cj == 92 then -- backslash
							j += 1
							local e = at(j)
							if
								e == 34
								or e == 92
								or e == 47
								or e == 98
								or e == 102
								or e == 110
								or e == 114
								or e == 116
								or (e == 117 and is4Hex(j + 1))
								or e == 39
								or e == 48
								or e == 118
								or e == 10
								or (e == 0xe2 and at(j + 1) == 0x80 and (at(j + 2) == 0xa8 or at(
									j + 2
								) == 0xa9))
								or (e == 120 and isXDigit(at(j + 1)) and isXDigit(at(j + 2)))
							then
								-- an escape
							elseif e == 13 then
								if at(j + 1) == 10 then
									j += 1
								end
							else
								iErr = j
								return -1
							end
						elseif cj <= 0x1f then
							iErr = j
							return -1
						end
						j += 1
					end
					isText = true
					return j + 1
				elseif c == 116 then -- t
					if string.sub(z, i + 1, i + 4) == "true" and not isAlnum(at(i + 4)) then
						return i + 4
					end
					iErr = i
					return -1
				elseif c == 102 then -- f
					if string.sub(z, i + 1, i + 5) == "false" and not isAlnum(at(i + 5)) then
						return i + 5
					end
					iErr = i
					return -1
				elseif c == 43 or c == 45 or c == 46 or isDigit(c) then -- + - . digits
					local float = false
					local j
					local finish = false
					if c == 46 then -- .
						if not isDigit(at(i + 1)) then
							iErr = i
							return -1
						end
						float = true
					elseif c == 48 then -- 0
						if (at(i + 1) == 120 or at(i + 1) == 88) and isXDigit(at(i + 2)) then
							j = i + 3
							while isXDigit(at(j)) do
								j += 1
							end
							finish = true
						elseif isDigit(at(i + 1)) then
							iErr = i + 1
							return -1
						end
					elseif c == 43 or c == 45 then
						local c1 = at(i + 1)
						if not isDigit(c1) then
							if (c1 == 73 or c1 == 105) and matchNoCase(i + 1, "inf") then
								return i + (if matchNoCase(i + 4, "inity") then 9 else 4)
							end
							if c1 ~= 46 then
								iErr = i
								return -1
							end
						elseif c1 == 48 then
							if isDigit(at(i + 2)) then
								iErr = i + 1
								return -1
							elseif
								(at(i + 2) == 120 or at(i + 2) == 88) and isXDigit(at(i + 3))
							then
								j = i + 4
								while isXDigit(at(j)) do
									j += 1
								end
								finish = true
							end
						end
					end
					if finish then
						return j
					end
					local seenE = false
					j = i + 1
					while true do
						local cj = at(j)
						if isDigit(cj) then
							j += 1
						elseif cj == 46 then
							if float then
								iErr = j
								return -1
							end
							float = true
							j += 1
						elseif cj == 101 or cj == 69 then -- e E
							if
								at(j - 1) < 48
								and not (at(j - 1) == 46 and j - 2 >= i and isDigit(at(j - 2)))
							then
								iErr = j
								return -1
							end
							if seenE then
								iErr = j
								return -1
							end
							float, seenE = true, true
							local c1 = at(j + 1)
							if c1 == 43 or c1 == 45 then
								j += 1
								c1 = at(j + 1)
							end
							if not isDigit(c1) then
								iErr = j
								return -1
							end
							j += 1
						else
							break
						end
					end
					if
						at(j - 1) < 48
						and not (at(j - 1) == 46 and j - 2 >= i and isDigit(at(j - 2)))
					then
						iErr = j
						return -1
					end
					return j
				elseif c == 125 then -- }
					iErr = i
					return -2
				elseif c == 93 then -- ]
					iErr = i
					return -3
				elseif c == 44 then -- ,
					iErr = i
					return -4
				elseif c == 58 then -- :
					iErr = i
					return -5
				elseif c == 0 then
					return 0
				elseif isSpace(c) then
					i += 1
					while isSpace(at(i)) do
						i += 1
					end
				elseif
					c == 11
					or c == 12
					or c == 47
					or c == 0xc2
					or c == 0xe1
					or c == 0xe2
					or c == 0xe3
					or c == 0xef
				then
					local n = ws5(i)
					if n == 0 then
						iErr = i
						return -1
					end
					i += n
				else
					if
						c == 110
						and string.sub(z, i + 1, i + 4) == "null"
						and not isAlnum(at(i + 4))
					then
						return i + 4
					end
					-- JSON5's NaN and Infinity, and SQLite's inf, QNaN and SNaN, in any case
					for _, w in { "inf", "infinity", "nan", "qnan", "snan" } do
						if matchNoCase(i, w) and not isAlnum(at(i + #w)) then
							return i + #w
						end
					end
					iErr = i
					return -1
				end
			end
		end

		local i = value(0)
		if i > 0 then
			while isSpace(at(i)) do
				i += 1
			end
			if at(i) ~= 0 then
				i += ws5(i)
				if at(i) ~= 0 then
					i = -1
				end
			end
		end
		if i > 0 then
			return 0
		end
		-- the characters before byte iErr, counted as SQLite counts them (each byte that
		-- isn't a UTF-8 continuation byte), and an embedded NUL ends the text
		local chars = 0
		for k = 0, iErr - 1 do
			local c = at(k)
			if c == 0 then
				break
			end
			if bit32.band(c, 0xc0) ~= 0x80 then
				chars += 1
			end
		end
		return chars + 1
	end

	-- json_error_position(x): where SQLite's parser finds the first error in x, or 0; NULL
	-- gives NULL.
	JSON_IMPL.json_error_position = function(a)
		if a[1] == NULL then
			return NULL, false
		end
		local text = textArg(a[1])
		charge(#text)
		return integer.create(errorPosition(text)), false
	end

	-- x -> p gives JSON text, x ->> p an SQL value
	local function arrow(x, p, sql: boolean)
		if x == NULL then
			return NULL, false
		end
		local tree = jsonTree(x)
		if p == NULL then
			return NULL, false
		end
		local node = arrowLookup(tree, p)
		if node == NOT_FOUND then
			return NULL, false
		end
		if sql then
			return (sqlValue(node)), false
		end
		return minify(node)
	end

	local ARROWS = {
		["->"] = function(a)
			return arrow(a[1], a[2], false)
		end,
		["->>"] = function(a)
			return arrow(a[1], a[2], true)
		end,
	}

	-- The compiled forms of JSON calls and arrows that also tell whether their value is JSON
	-- text, by node; a JSON function reads them for its arguments, as SQLite's JSON subtype
	-- passes only straight from one JSON function into another.
	local jsonForms = setmetatable({}, { __mode = "k" })

	-- compiles a JSON call (impl over the compiled arguments) or arrow; returns the plain form
	local function jsonForm(n, impl, argNodes, argFns)
		local count = #argFns
		local name = if n.k == "call" then n.name else n.op
		local forms = table.create(count)
		for i = 1, count do
			forms[i] = jsonForms[argNodes[i]] or false
		end
		local function both(e)
			local args, flags = table.create(count), table.create(count, false)
			local bytes = 0
			for i = 1, count do
				local form = forms[i]
				if form then
					args[i], flags[i] = form(e)
				else
					args[i] = argFns[i](e)
				end
				if type(args[i]) == "string" then
					bytes += #args[i]
				end
			end
			chargeArgs(name, bytes)
			return impl(args, count, flags)
		end
		jsonForms[n] = both
		return function(e)
			return (both(e))
		end
	end

	-- Makes node's compiled form f(e), which returns JSON text or NULL, pass to a JSON
	-- function around it as JSON, as an aggregate's result does.
	local function markJson(node, f)
		jsonForms[node] = function(e)
			local v = f(e)
			return v, v ~= NULL
		end
	end

	for name, span in JSON_FUNCS do
		defFunc(name, span[1], span[2], JSON_IMPL[name])
		F.NEEDS[name] = needJson
	end

	return {
		ARROWS = ARROWS,
		JSON_FUNCS = JSON_FUNCS,
		jsonForm = jsonForm,
		jsonFormOf = function(node)
			return jsonForms[node]
		end,
		markJson = markJson,
		needJson = needJson,
		quoteKey = function(s: string): string
			return Json.quoteString(s)
		end,
		setJson = setJson,
		toJsonIn = toJsonIn,
	}
end

return M
