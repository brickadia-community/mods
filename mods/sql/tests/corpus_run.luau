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
-- A corpus that lists tables to watch ({ table, column ... }) also gets each statement's
-- events: the changes of those tables, in order, that a listener is told of. mirror has a copy
-- of each table that only those changes are made to, in the order callbacks get them.
local T = Database._triggers()
local watched, mirror = {}, {}
local function rowText(vals, n)
	local vs = {}
	for i = 1, n do
		vs[i] = jstr(tagv(vals[i]))
	end
	return "[" .. table.concat(vs, ",") .. "]"
end
-- The rows of a watched table as { row id -> its values as text }, or nil without the table.
local function rowsOf(w)
	local ok, res = db:try(`SELECT rowid, * FROM {w.name}`)
	if not ok then
		return nil
	end
	local rows = {}
	for _, row in res.data do
		rows[tostring(row[1])] = rowText(table.move(row, 2, #res.columns, 1, {}), #res.columns - 1)
	end
	return rows
end
for _, w in C.watch or {} do
	local entry = { name = w[1], items = {} }
	entry.watcher = T.watcher({
		push = function(item)
			table.insert(entry.items, item)
		end,
	})
	T.aim(entry.watcher, db, w[1], { insert = true, update = true, delete = true }, nil)
	table.insert(watched, entry)
end
-- The events of a statement as JSON fields, and the first table whose mirror isn't the same.
local function events(sql, open)
	local list, wrong = {}, ""
	for _, w in watched do
		for _, item in w.items do
			local n = #item.names
			for _, e in item.changes do
				local id, was = tostring(e[3]), tostring(e[6] or e[3])
				table.insert(
					list,
					string.format(
						'["%s","%s",%s,%s,%s,%s]',
						w.name,
						e[2],
						if e[4] then was else "null",
						if e[5] then id else "null",
						if e[4] then rowText(e[4], n) else "null",
						if e[5] then rowText(e[5], n) else "null"
					)
				)
			end
			for _, group in T.groups(item.changes) do
				for _, e in group do
					local rows = mirror[w.name]
					if rows and e[4] then
						rows[tostring(e[6] or e[3])] = nil
					end
					if rows and e[5] then
						rows[tostring(e[3])] = rowText(e[5], n)
					end
				end
			end
			T.release(w.watcher, item)
		end
		w.items = {}
		-- CREATE, DROP, and ALTER change the columns of the table itself
		if string.find(sql, "^CREATE") or string.find(sql, "^ALTER") then
			mirror[w.name] = rowsOf(w)
		elseif not open then
			local rows = rowsOf(w)
			if not Test.eq(rows, mirror[w.name]) then
				wrong = if wrong == "" then w.name else wrong
				mirror[w.name] = rows
			end
		end
	end
	return { '"events":[' .. table.concat(list, ",") .. "]", '"mirror":"' .. wrong .. '"' }
end
local parts = {}
local t0 = os.clock()
for i, s in C.stmts do
	local ok, res = db:try(s[1], s[2])
	local r
	if not ok then
		local f = { '"ok":false', '"error":' .. jstr(tostring(res)) }
		if C.watch then
			table.move(events(s[1], db.tx), 1, 2, #f + 1, f)
		end
		r = "{" .. table.concat(f, ",") .. "}"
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
		if C.watch then
			table.move(events(s[1], db.tx), 1, 2, #f + 1, f)
		end
		r = "{" .. table.concat(f, ",") .. "}"
	end
	parts[i] = r
end
-- a schema that ends inside a transaction leaves no table locked
pcall(db.try, db, "ROLLBACK")
for _, w in watched do
	T.stop(w.watcher)
end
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
