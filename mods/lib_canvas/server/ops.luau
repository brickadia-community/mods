--!nonstrict
-- The command format other mods write into a display's hidden Commands
-- field. One batch:
--
--   canvas1 <sender> <seq> [more]
--   <op> <arg> <arg> ...
--   ...
--
-- The field holds up to 32,768 characters. The library takes the text and
-- clears the field, so a writer appends its batch to text that is still
-- there; several batches may follow each other in one text. A frame that
-- doesn't fit in one write is sent as several batches, all but the last
-- marked "more"; the display shows a frame only once its last batch is in.
--
-- Each sender draws with its own state (styles, transform, clip, save stack
-- and path), kept from frame to frame, so one mod's translate or clip never
-- moves another mod's drawing.
--
-- An op is a canvas method, "set <property> <value>" or "present". Arguments:
--   12  -3.5  1e-3     numbers (finite only)
--   true false nil
--   'text              a string; %XX escapes (see Ops.escape)
--   #rrggbb #rrggbbaa  a color
--   [a,b,...]          a list of arguments (empty or - items are false)
--   {k=v,...}          a map from escaped keys to arguments

local Helpers = require("@lib_helpers/server/api")

local Ops = {}

Ops.VERSION = "canvas1"
Ops.MAX_LIST = 4096
Ops.MAX_MAP = 256
Ops.MAX_ARGS = 16

-- Methods other mods may call, so nothing else on the canvas is reachable.
Ops.METHODS = {
	clear = true,
	reset = true,
	resetState = true,
	save = true,
	restore = true,
	translate = true,
	rotate = true,
	scale = true,
	transform = true,
	setTransform = true,
	resetTransform = true,
	clipRect = true,
	resetClip = true,
	fillRect = true,
	strokeRect = true,
	clearRect = true,
	fillCircle = true,
	strokeCircle = true,
	fillEllipse = true,
	strokeEllipse = true,
	fillRoundRect = true,
	strokeRoundRect = true,
	point = true,
	line = true,
	fillTriangle = true,
	beginPath = true,
	moveTo = true,
	lineTo = true,
	closePath = true,
	rect = true,
	roundRect = true,
	arc = true,
	arcTo = true,
	ellipse = true,
	quadraticCurveTo = true,
	bezierCurveTo = true,
	fill = true,
	stroke = true,
	fillText = true,
	putPixels = true,
	setPalette = true,
	putIndexed = true,
}

-- Characters a token can't hold as they are: separators of lines, words,
-- list items and map entries, and the escape character itself.
function Ops.escape(s: string): string
	return Helpers.percentEncode(s, "[%%%s%c,=%[%]{}]")
end

function Ops.unescape(s: string): string
	return Helpers.percentDecode(s) :: string
end

local BAD = {} -- marks an argument that didn't parse

local finite = Helpers.isFinite

local function parseArg(a: string, depth: number): any
	local c = string.sub(a, 1, 1)
	if c == "'" then
		return Ops.unescape(string.sub(a, 2))
	elseif c == "#" then
		return if string.match(a, "^#%x+$") then a else BAD
	elseif a == "true" then
		return true
	elseif a == "false" or a == "-" or a == "" then
		return false
	elseif a == "nil" then
		return nil
	elseif c == "[" and depth == 0 then
		if string.sub(a, -1) ~= "]" then
			return BAD
		end
		local list = {}
		local body = string.sub(a, 2, -2)
		if body == "" then
			return list
		end
		for item in string.gmatch(body .. ",", "([^,]*),") do
			if #list >= Ops.MAX_LIST then
				return BAD
			end
			local v = parseArg(item, 1)
			if v == BAD then
				return BAD
			end
			list[#list + 1] = if v == nil then false else v
		end
		return list
	elseif c == "{" and depth == 0 then
		if string.sub(a, -1) ~= "}" then
			return BAD
		end
		local map, count = {}, 0
		for entry in string.gmatch(string.sub(a, 2, -2), "[^,]+") do
			local k, v = string.match(entry, "^([^=]+)=(.*)$")
			if not k then
				return BAD
			end
			count += 1
			if count > Ops.MAX_MAP then
				return BAD
			end
			local value = parseArg(v, 1)
			if value == BAD then
				return BAD
			end
			map[Ops.unescape(k)] = value
		end
		return map
	end
	local n = tonumber(a)
	if n ~= nil and finite(n) then
		return n
	end
	return BAD
end

function Ops.parseArg(a: string): any
	local v = parseArg(a, 0)
	if v == BAD then
		return nil, false
	end
	return v, true
end

-- Split text into batches: { sender, more, lines = { ... } }. Lines before
-- the first header belong to no batch and are counted as errors.
function Ops.batches(text: string)
	local out, cur, stray = {}, nil, 0
	for _, line in string.split(text, "\n") do
		if line ~= "" then
			local words = string.split(line, " ")
			if words[1] == Ops.VERSION then
				cur = { sender = words[2] or "?", more = words[4] == "more", lines = {} }
				table.insert(out, cur)
			elseif cur then
				table.insert(cur.lines, line)
			else
				stray += 1
			end
		end
	end
	return out, stray
end

-- Run one op line on canvas. Returns "present" for a present op, true for
-- any other op that ran, or false and a message.
function Ops.runLine(canvas, line: string): (any, string?)
	local words = string.split(line, " ")
	local op = words[1]
	if op == "present" then
		return "present"
	end
	if #words - 1 > Ops.MAX_ARGS then
		return false, op .. ": too many arguments"
	end
	if op == "set" then
		local name = words[2] or ""
		local v, ok = Ops.parseArg(words[3] or "nil")
		if not ok then
			return false, "set " .. name .. ": bad value"
		end
		local good, known = pcall(canvas.set, canvas, name, v)
		if not good then
			return false, "set " .. name .. ": " .. tostring(known)
		elseif not known then
			return false, "set: unknown property " .. name
		end
		return true
	end
	if not Ops.METHODS[op] then
		return false, "unknown method " .. tostring(op)
	end
	local args, n = {}, #words - 1
	for k = 1, n do
		local v, ok = Ops.parseArg(words[k + 1])
		if not ok then
			return false, op .. ": bad argument " .. k
		end
		args[k] = v
	end
	local ok, err = pcall(canvas[op], canvas, table.unpack(args, 1, n))
	if not ok then
		return false, op .. ": " .. tostring(err)
	end
	return true
end

return Ops
