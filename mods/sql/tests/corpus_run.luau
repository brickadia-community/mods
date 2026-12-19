-- Runs one corpus schema through the engine (MODE "memory", "mapvar" or "component") and
-- returns JSON. With PACK true every table stores its pages compressed.
local NULL = Database.NULL
local C = CORPUS(NULL)
-- the time zone of the localtime and utc modifiers that the corpus was made with
local OPTS = { timeZone = C.zone }
local db
if MODE == "mapvar" or MODE == "component" then
	local slots = {}
	for i, name in C.tables do
		local storage
		if MODE == "mapvar" then
			local b = place("B_1x1_Gate_Variable_Map", i * 20, 400 + SCHEMA * 20)
			local m = compOf(b, "MapVar")
			m.value = {}
			storage = Database.mapStorage(m)
		else
			local b = place("sql:table_storage_gate", i * 20, 400 + SCHEMA * 20)
			storage = Database.storageFor(compOf(b, "sql:table_storage"))
		end
		table.insert(slots, { storage = storage, name = name, compress = PACK })
	end
	db = Database.new({
		slots = function()
			return slots
		end,
	}, OPTS)
elseif PACK then
	local slots = {}
	db = Database.new({
		slots = function()
			return slots
		end,
		create = function(name)
			local slot = { storage = Database.memoryStorage(), name = name, compress = true }
			table.insert(slots, slot)
			return slot
		end,
	}, OPTS)
else
	db = Database.memory(OPTS)
end
local function jstr(s)
	return '"'
		.. string.gsub(s, '[%c"\\\128-\255]', function(c)
			local b = string.byte(c)
			if c == '"' then
				return '\\"'
			elseif c == "\\" then
				return "\\\\"
			end
			if b >= 128 then
				return c
			end
			return string.format("\\u%04x", b)
		end)
		.. '"'
end
local function tagv(v)
	if v == NULL then
		return "n"
	end
	local t = typeof(v)
	if t == "integer" then
		return "i" .. tostring(v)
	end
	if t == "number" then
		return "r" .. string.format("%.17g", v)
	end
	if t == "string" then
		return "s" .. v
	end
	if t == "boolean" then
		return if v then "b1" else "b0"
	end
	return "?" .. tostring(v)
end
-- A statement's result as JSON fields.
local function fields(res)
	local f = {
		'"ok":true',
		'"changes":' .. res.changes,
		'"lastInsertId":' .. tostring(res.lastInsertId),
	}
	if res.columns then
		local cs = {}
		for j, c in res.columns do
			cs[j] = jstr(c)
		end
		table.insert(f, '"columns":[' .. table.concat(cs, ",") .. "]")
		local rs = {}
		for j, row in res.data do
			local vs = {}
			for k = 1, #res.columns do
				vs[k] = jstr(tagv(row[k]))
			end
			rs[j] = "[" .. table.concat(vs, ",") .. "]"
		end
		table.insert(f, '"rows":[' .. table.concat(rs, ",") .. "]")
	end
	return f
end
local parts = {}
local t0 = os.clock()
for i, s in C.stmts do
	local ok, res = db:try(s[1], s[2])
	local r
	if not ok then
		r = '{"ok":false,"error":' .. jstr(tostring(res)) .. "}"
	else
		local f = fields(res)
		-- a call of several statements: each one's result
		if res.results then
			local each = {}
			for j, one in res.results do
				each[j] = "{" .. table.concat(fields(one), ",") .. "}"
			end
			table.insert(f, '"parts":[' .. table.concat(each, ",") .. "]")
		end
		r = "{" .. table.concat(f, ",") .. "}"
	end
	parts[i] = r
end
-- a schema that ends inside a transaction leaves no table locked
pcall(db.try, db, "ROLLBACK")
local ms = (os.clock() - t0) * 1000
if MODE == "mapvar" or MODE == "component" then
	for i in C.tables do
		local b = at(i * 20, 400 + SCHEMA * 20)
		if b then
			b:Delete()
		end
	end
end
return '{"ms":' .. string.format("%.2f", ms) .. ',"results":[' .. table.concat(parts, ",") .. "]}"
