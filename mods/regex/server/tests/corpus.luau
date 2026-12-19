--!nonstrict
-- Runs regex corpus cases and compares each result with Node's, serialized the same way.
-- A corpus is a list of { pattern, flags, { { id, op, subject, argument, want } } }; a
-- "redos" case must stop at the step budget within 50 ms.

local Regex = require("../regex")

local Corpus = {}

local function esc(s: string): string
	local out = { '"' }
	local ok = pcall(function()
		for _, c in utf8.codes(s) do
			if c >= 32 and c < 127 and c ~= 34 and c ~= 92 then
				table.insert(out, string.char(c))
			else
				table.insert(out, string.format("\\u{%x}", c))
			end
		end
	end)
	if not ok then
		return '"<invalid utf-8>"'
	end
	table.insert(out, '"')
	return table.concat(out)
end

local function val(v)
	if v == nil then
		return "u"
	end
	return esc(v)
end

local function serMatch(re, m)
	if m == nil then
		return "N"
	end
	local caps = {}
	for g = 1, m.n do
		caps[g] = val(m[g])
	end
	local out = { "M(", tostring(m.index), ",", val(m[0]), ",[", table.concat(caps, ","), "]" }
	local order = re._entry.nameOrder
	if m.groups then
		local parts = {}
		for _, name in order do
			table.insert(parts, esc(name) .. "=" .. val(m.groups[name]))
		end
		table.insert(out, ",{" .. table.concat(parts, ";") .. "}")
	else
		table.insert(out, ",-")
	end
	if m.indices then
		local function pair(p)
			if p == nil then
				return "u"
			end
			return "[" .. p[1] .. "," .. p[2] .. "]"
		end
		local list = {}
		for g = 0, m.n do
			table.insert(list, pair(m.indices[g]))
		end
		table.insert(out, ",[" .. table.concat(list, ",") .. "]")
		if m.indices.groups then
			local parts = {}
			for _, name in order do
				table.insert(parts, esc(name) .. "=" .. pair(m.indices.groups[name]))
			end
			table.insert(out, ",{" .. table.concat(parts, ";") .. "}")
		else
			table.insert(out, ",-")
		end
	end
	table.insert(out, ")")
	return table.concat(out)
end

local function list(items, n)
	local parts = {}
	for k = 1, n or #items do
		parts[k] = val(items[k])
	end
	return "L[" .. table.concat(parts, ",") .. "]"
end

local function runCase(p, f, op, s, a): string
	if op == "escape" then
		return esc(Regex.escape(s))
	end
	local re = Regex.new(p, f)
	if op == "compile" then
		return "C(" .. esc(re.source) .. "," .. esc(re.flags) .. ")"
	elseif op == "exec" or op == "test" then
		re.lastIndex = a
		local r
		if op == "exec" then
			r = serMatch(re, re:exec(s))
		else
			r = if re:test(s) then "t" else "f"
		end
		return r .. ";li=" .. tostring(re.lastIndex)
	elseif op == "match" then
		local r = Regex.match(s, re)
		if r == nil then
			return "N"
		end
		if re.global then
			return list(r)
		end
		return serMatch(re, r)
	elseif op == "matchAll" then
		local parts = {}
		for m in Regex.matchAll(s, re) do
			table.insert(parts, serMatch(re, m))
		end
		return "L[" .. table.concat(parts, ",") .. "]"
	elseif op == "search" then
		return tostring(Regex.search(s, re))
	elseif op == "replace" then
		return esc((Regex.replace(s, re, a)))
	elseif op == "replaceAll" then
		return esc((Regex.replaceAll(s, re, a)))
	elseif op == "replaceFn" then
		local ng = re.groupCount
		return esc((Regex.replace(s, re, function(m, ...)
			local args = { ... }
			local caps = {}
			for g = 1, ng do
				caps[g] = val(args[g])
			end
			return "<"
				.. m
				.. "@"
				.. tostring(args[ng + 1])
				.. ":"
				.. table.concat(caps, "|")
				.. ">"
		end)))
	elseif op == "split" then
		local r = Regex.split(s, re, a)
		return list(r, r.n)
	end
	error("unknown op " .. op)
end

-- Runs one case. Returns whether it passed and a note: the result and Node's when they
-- differ, or the time and error of a "redos" case.
function Corpus.case(p: string, f: string, item): (boolean, string)
	local op, s, a, want = item[2], item[3], item[4], item[5]
	if op == "redos" then
		local c0 = os.clock()
		local ok, e = pcall(function()
			return Regex.new(p, f):exec(s)
		end)
		local ms = (os.clock() - c0) * 1000
		local good = not ok and Regex.isError(e) and e.kind == "Budget" and ms < 50
		return good, string.format("%.1f ms, %s", ms, if ok then "matched" else tostring(e))
	end
	local ok, got = pcall(runCase, p, f, op, s, a)
	if not ok then
		if Regex.isError(got) then
			got = "E(" .. got.kind .. "," .. esc(got.message) .. ")"
		else
			got = "LUA " .. tostring(got)
		end
	end
	if got == want then
		return true, ""
	end
	return false,
		"/"
			.. p
			.. "/"
			.. f
			.. " "
			.. op
			.. ": got "
			.. string.sub(got, 1, 300)
			.. ", want "
			.. string.sub(want, 1, 300)
end

-- Every case in groups, one check each, named by its id. Each group's cases run in a
-- describe of their own, so a run spread over ticks can wait between groups; a raise there
-- counts as one failure and skips the group's checks.
function Corpus.check(T, groups)
	for _, group in groups do
		local p, f = group[1], group[2]
		local results = nil
		T.describe(p, function()
			local r = {}
			for i, item in group[3] do
				r[i] = table.pack(Corpus.case(p, f, item))
			end
			results = r
		end)
		if results then
			for i, item in group[3] do
				T.check(item[1], results[i][1], results[i][2])
			end
		end
	end
end

return Corpus
