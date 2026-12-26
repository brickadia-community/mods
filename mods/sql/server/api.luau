--!nonstrict
-- sql's Lua API, which other mods require as "@sql/server/api": the database engine
-- (database.luau) plus attach, which opens the tables behind a SQL Database gate, a SQL Table
-- gate, a Map Var or a SQL Table Storage brick.
--
--   local Sql = require("@sql/server/api")
--   local db = Sql.attach(component)     -- a component wired into one of your gates
--   local rows = db:query("SELECT name, points FROM scores WHERE points > ?", { 10 })
--   db:exec("UPDATE scores SET points = points + 1 WHERE name = ?", { "ExamplePlayer" })
--
-- The rows live in the Map Vars and SQL Table Storage bricks wired to the SQL Table gates:
-- every statement first checks them for changes made by anyone else (sql's gates, other
-- mods, base Map Var gates, the details panel). A SQL Table Storage brick's pages are read
-- again only when its Header changed, which every write by sql does.
--
-- Every function of this table and of database.luau is a real key of this table, so other
-- mods can Wrap it. A content reload of sql alone (no loaded mod depends on it) updates
-- a changed module's table in place but doesn't run the modules that require it, so each
-- function from database.luau calls the function of the same name there when it runs, and
-- the gates holding this table see the reloaded engine. Other names (Database.NULL,
-- Database.defaults, a function a reload added) are looked up in database.luau on each
-- access. After a reload of database.luau or of one of the db_* parts it builds, it gets
-- back the NULL value and the APIs of the other mods it had, and databases are made anew
-- with its code. A reload of sql while a loaded mod depends on it runs all of its modules again,
-- and the mods that depend on it require the new table; NULL stays the same value (see
-- database.luau). The game freezes this table and its metatable for other mods; its
-- values are functions, not tables, so database.luau's own table stays unfrozen.

local Helpers = require("@lib_helpers/server/api")
local Database = require("./database")
local Specs = require("../define/gate_specs")

local HUB = "sql:database"
local TABLE = "sql:table"
local STORE = "sql:table_storage"

-- the pages each component of a SQL Table Storage brick holds: its own first, then each
-- hidden part's, sql:table_storage_2 and up
local PAGES = {}
for _, g in Specs do
	if g.id == "table_storage" then
		PAGES = assert(g.pages, "the SQL Table Storage brick has no page count")
	end
end
local partTypes = nil

local Api = {}
local regex, json, pack, datetime, id = nil, nil, nil, nil, nil
local tasks = nil
-- The storage of each Map Var and SQL Table Storage brick, and the database of each
-- component. The game's Luau has no
-- ephemerons, so an entry whose value refers to its key never goes by itself: sweep drops
-- the entries of components that are gone, and Api.forget drops one at once.
local storages = setmetatable({}, { __mode = "k" })
local dbs = setmetatable({}, { __mode = "k" })

-- The engine instance database.luau had built when this table last looked; a reload of
-- database.luau or of a part of it makes a new one.
local engine = Database._instance()
local null = Database.NULL

-- database.luau, set up again when a reload has replaced its engine.
local function current()
	if Database._instance() ~= engine then
		Database.keepNull(null)
		Database.NULL = null
		Database.setRegex(regex)
		Database.setJson(json)
		Database.setPack(pack)
		Database.setDatetime(datetime)
		Database.setId(id)
		Database._setTasks(tasks)
		table.clear(storages)
		table.clear(dbs)
		engine = Database._instance()
	end
	return Database
end

function Api.setRegex(api)
	regex = api
	current().setRegex(api)
end

function Api.setJson(api)
	json = api
	current().setJson(api)
end

function Api.setPack(api)
	pack = api
	current().setPack(api)
end

function Api.setDatetime(api)
	datetime = api
	current().setDatetime(api)
end

function Api.setId(api)
	id = api
	current().setId(api)
end

-- How the callbacks of table:onChange run: each in a task of its own, so that it can wait.
-- The game disconnects a mod's hooks when it reloads or unloads the mod, so a hook that does
-- nothing, made while the mod adds its callback, tells whether the mod's code still runs. An
-- event handler can't make hooks: there, the hook is made right after it.
tasks = {
	spawn = function(fn)
		task.spawn(fn)
	end,
	log = Helpers.logger(),
	owner = function()
		local Type = Content.Component.Get(TABLE)
		local sub, stopped = nil, false
		local function hook()
			if not stopped then
				sub = Type.Detached:Observe(function() end)
			end
		end
		if Type and not pcall(hook) then
			pcall(task.defer, function()
				pcall(hook)
			end)
		end
		return {
			alive = function(): boolean
				return sub == nil or sub.alive ~= false
			end,
			stop = function()
				stopped = true
				if sub then
					local s = sub
					sub = nil
					-- an event handler can't disconnect one either
					if not pcall(s.Disconnect, s) then
						pcall(task.defer, function()
							pcall(s.Disconnect, s)
						end)
					end
				end
			end,
		}
	end,
}
Database._setTasks(tasks)

-- Whether lib_pack is loaded, which compressed pages need.
function Api.hasPack(): boolean
	return pack ~= nil
end

-- Set by the gates: how many gates and Map Vars they keep entries for.
local gateCounts = nil
function Api.setGateCounts(fn)
	gateCounts = fn
end

local typeName, alive = Helpers.typeName, Helpers.alive
Api.typeName = typeName

-- typeName of a component that is there, which never changes, kept as long as the component.
local kinds = setmetatable({}, { __mode = "k" })
local function kindOf(component): string?
	local kind = kinds[component]
	if kind == nil then
		kind = typeName(component)
		kinds[component] = kind
	end
	return kind
end

-- Entries made since the last sweep, and how many make the next one: about as many as were
-- left, so a sweep costs a constant amount per entry made.
local made, sweepAt = 0, 64

-- A component that was deleted; other keys (the Lua tables of custom storages) stay.
local function gone(key): boolean
	return type(key) == "userdata" and not alive(key)
end

local function sweep()
	local left = 0
	for k in storages do
		if gone(k) then
			storages[k] = nil
		else
			left += 1
		end
	end
	for k in dbs do
		if gone(k) then
			dbs[k] = nil
		else
			left += 1
		end
	end
	current().sweep(gone)
	made, sweepAt = 0, math.max(64, left)
end

local function added()
	made += 1
	if made >= sweepAt then
		sweep()
	end
end

-- Whether a component holds a table: a Map Var or a SQL Table Storage brick.
local function isStorage(component): boolean
	local kind = typeName(component)
	return kind == "MapVar" or kind == STORE
end
Api.isStorage = isStorage

-- The storage over a Map Var or a SQL Table Storage brick, made once per component.
local function storageFor(component)
	local Db = current()
	local s = storages[component]
	if not s then
		if typeName(component) == STORE then
			if not partTypes then
				partTypes = {}
				for part = 2, #PAGES do
					partTypes[part] = Content.Component.Get(STORE .. "_" .. part)
				end
			end
			local brick = component.brick
			local more = {}
			for part = 2, #PAGES do
				local t = partTypes[part]
				local c = t and brick and t:Get(brick)
				if not c then
					error(
						string.format(
							"the SQL Table Storage brick is missing part %d of its %d page parts",
							part,
							#PAGES
						),
						2
					)
				end
				table.insert(more, { c, PAGES[part] })
			end
			s = Db.pageStorage(component, PAGES[1], more)
		else
			s = Db.mapStorage(component)
		end
		storages[component] = s
		added()
	end
	return s
end
Api.storageFor = storageFor

local function outputWires(component)
	return component.outputWires
end

-- Reads of a SQL Table gate's fields, for pcall: one of a gate that is gone raises.
local function wiredStorage(tableGate)
	return tableGate.Storage
end
local function wiredDatabase(tableGate)
	return tableGate.Database
end
local function tableNameOf(tableGate)
	return tableGate.TableName
end
local function compressOn(tableGate)
	return tableGate.Compress
end

-- The Map Var or SQL Table Storage brick wired into a SQL Table gate's Storage input, or nil.
local function storageOf(tableGate)
	local ok, s = pcall(wiredStorage, tableGate)
	if ok and s ~= nil and alive(s) then
		local kind = kindOf(s)
		if kind == "MapVar" or kind == STORE then
			return s
		end
	end
	return nil
end
Api.storageOf = storageOf

-- The SQL Table gates whose Storage input is wired from storage component s, a Map Var or a
-- SQL Table Storage brick.
local function tableGatesOf(s)
	local out = {}
	local ok, wires = pcall(outputWires, s)
	if not ok or type(wires) ~= "table" then
		return out
	end
	for _, w in wires do
		local t = w.target
		if t and kindOf(t) == TABLE then
			local read, wired = pcall(wiredStorage, t)
			if read and wired == s then
				table.insert(out, t)
			end
		end
	end
	return out
end
Api.tableGatesOf = tableGatesOf

-- Whether variable v holds a table: a Map Var wired to a SQL Table gate's Storage, or one
-- sql has read a table from. Gates never write to it or empty it.
local function isTableStorage(v): boolean
	if v == nil or not isStorage(v) then
		return false
	end
	if typeName(v) == STORE or #tableGatesOf(v) > 0 then
		return true
	end
	local s = storages[v]
	if not s then
		return false
	end
	local status = current().stateFor(s).status
	return status == "ok" or status == "loading" or status == "stale"
end
Api.isTableStorage = isTableStorage

-- Whether a SQL Table gate's table is compressed: when the gate's Compress is on, or the
-- Compress of any other SQL Table gate on the same storage, so that gates that disagree
-- don't switch the table's form back and forth. gates can give tableGatesOf(mv).
local function compressOf(tableGate, mv, gates: { any }?): boolean
	local ok, on = pcall(compressOn, tableGate)
	if ok and on == true then
		return true
	end
	for _, t in gates or tableGatesOf(mv) do
		if t ~= tableGate then
			ok, on = pcall(compressOn, t)
			if ok and on == true then
				return true
			end
		end
	end
	return false
end
Api.compressOf = compressOf

-- The slot of a SQL Table gate. packOf, when given, keeps each storage's compressOf, which
-- is the same for every gate on that storage, so a database with many gates on one storage
-- reads that storage's wires once. mv and gates can give storageOf the gate and tableGatesOf
-- that storage.
local function slotOf(tableGate, packOf: { [any]: boolean }?, mv: any, gates: { any }?)
	mv = mv or storageOf(tableGate)
	if not mv then
		return nil
	end
	local ok, name = pcall(tableNameOf, tableGate)
	local compress = packOf and packOf[mv]
	if compress == nil then
		compress = compressOf(tableGate, mv, gates)
		if packOf then
			packOf[mv] = compress
		end
	end
	return {
		storage = storageFor(mv),
		name = if ok and name ~= "" then name else nil,
		compress = compress,
		gate = tableGate,
	}
end

-- The SQL Table gates wired to a SQL Database gate's Database output.
local function tablesOf(hub)
	local out, seen = {}, {}
	for _, w in hub.outputWires do
		local t = w.target
		if t and not seen[t] and alive(t) and typeName(t) == TABLE then
			local ok, d = pcall(wiredDatabase, t)
			if ok and d == hub then
				seen[t] = true
				table.insert(out, t)
			end
		end
	end
	return out
end
Api.tablesOf = tablesOf

-- The slots of the tables behind a SQL Database gate.
local function hubSlots(hub)
	local slots, packOf = {}, {}
	for _, t in tablesOf(hub) do
		local s = slotOf(t, packOf)
		if s then
			table.insert(slots, s)
		end
	end
	return slots
end

-- The storages behind a SQL Database gate, in the order of hubSlots, up to the most tables a
-- database holds. The wires and the Storage of a gate that is gone read as empty, and its
-- Database raises.
local function readStorages(hub)
	local out, n, most = {}, 0, Database.limits.tables
	for _, w in hub.outputWires do
		local t = w.target
		if t and (kinds[t] or kindOf(t)) == TABLE and t.Database == hub then
			local s = t.Storage
			if s then
				local storage = storages[s]
				if not storage then
					local kind = kindOf(s)
					if kind ~= "MapVar" and kind ~= STORE then
						continue
					end
					storage = storageFor(s)
				end
				n += 1
				out[n] = storage
				if n >= most then
					break
				end
			end
		end
	end
	return out
end

-- readStorages, also while one of the gates is being deleted.
local function hubStorages(hub)
	local ok, out = pcall(readStorages, hub)
	if not ok then
		out = {}
		for i, slot in hubSlots(hub) do
			if i <= Database.limits.tables then
				out[i] = slot.storage
			end
		end
	end
	return out
end

-- The storages behind each SQL Database gate that gates, the SQL Table gates of a table, are
-- wired to: there the foreign keys of a database of that table alone find other tables.
local function storagesAround(gates)
	local out, seen = {}, nil
	for _, t in gates do
		local ok, hub = pcall(wiredDatabase, t)
		if ok and hub ~= nil and alive(hub) and kindOf(hub) == HUB then
			if not seen then
				seen = {}
			elseif seen[hub] then
				continue
			end
			seen[hub] = true
			table.insert(out, hubStorages(hub))
		end
	end
	return out
end

local function readKeyless(gates, states): boolean
	for _, tableGate in gates do
		local hub = tableGate.Database
		if hub then
			for _, w in hub.outputWires do
				local t = w.target
				local kind = t and kinds[t]
				if kind == TABLE then
					local s = t.Storage
					if s then
						local st = states[s]
						if not st or st.refs ~= false then
							return false
						end
					end
				elseif t and not kind then
					return false
				end
			end
		end
	end
	return true
end

-- Whether no table of storagesAround(gates) has a foreign key, as far as was read. It is
-- false when it can't tell. Each DELETE through a SQL Table gate asks this, so it reads as
-- little of each gate as it can. states has what was read of each storage component.
local function keyless(gates, states): boolean
	local ok, none = pcall(readKeyless, gates, states)
	return ok and none
end

-- A database over the tables behind a SQL Database gate, a SQL Table gate, a Map Var or a SQL
-- Table Storage brick. The same component always gives the same database. Returns nil and a
-- reason for anything else.
function Api.attach(component, options)
	if component == nil then
		return nil, "nothing is wired"
	end
	local Db = current()
	local db = dbs[component]
	if db then
		return db
	end
	local kind = typeName(component)
	-- a listener on one of its tables ends when the component is gone
	local function there(): boolean
		return alive(component)
	end
	if kind == HUB then
		db = Db.new({
			alive = there,
			slots = function()
				return hubSlots(component)
			end,
		}, options)
	elseif kind == TABLE then
		-- the SQL Table gates on the same storage, as slots last read them
		local gates = {}
		db = Db.new({
			alive = there,
			slots = function()
				local mv = storageOf(component)
				if not mv then
					gates = {}
					return {}
				end
				gates = tableGatesOf(mv)
				local s = slotOf(component, nil, mv, gates)
				s.any = s.name == nil
				return { s }
			end,
			around = function()
				return storagesAround(gates)
			end,
			keyless = function(states)
				return keyless(gates, states)
			end,
		}, options)
	elseif kind == "MapVar" or kind == STORE then
		local storage = storageFor(component)
		db = Db.new({
			alive = there,
			slots = function()
				return { { storage = storage, any = true } }
			end,
			around = function()
				return storagesAround(tableGatesOf(component))
			end,
			keyless = function(states)
				return keyless(tableGatesOf(component), states)
			end,
		}, options)
	else
		return nil, "not a SQL Database gate, SQL Table gate, Map Var or SQL Table Storage brick"
	end
	dbs[component] = db
	added()
	return db
end

-- Drops what this API keeps for a component: its database, the storage over it (a Map Var or
-- a SQL Table Storage brick) and what was read from that storage. For a component that is
-- gone.
function Api.forget(component)
	dbs[component] = nil
	storages[component] = nil
	current().forget(component)
end

-- How many entries sql keeps: databases, storages over components, what was read from
-- them, and the gates' own entries.
function Api.cached(): { [string]: number }
	local out = {
		databases = Helpers.count(dbs),
		storages = Helpers.count(storages),
		states = current().stateCount(),
	}
	if gateCounts then
		local ok, more = pcall(gateCounts)
		if ok and type(more) == "table" then
			for k, v in more do
				out[k] = v
			end
		end
	end
	return out
end

-- The name of the table behind a SQL Table gate, a Map Var or a SQL Table Storage brick, or nil
-- when it holds none. With cached set, it answers from the last read of its storage when there
-- was one.
function Api.tableName(component, cached: boolean?): string?
	local mv = if isStorage(component) then component else storageOf(component)
	if not mv then
		return nil
	end
	local info = current().inspect(storageFor(mv), cached)
	return if info.status == "ok" then info.name else nil
end

-- A storage object as it is, and the storage over a component.
local function asStorage(storage)
	if storage ~= nil and type(storage) ~= "table" then
		return storageFor(storage)
	end
	return storage
end

-- database.luau's open and inspect, taking a SQL Table Storage brick as well as a Map Var.
function Api.open(spec, options)
	local s = spec and spec.storage
	-- the component of the storage, whose wires say where its foreign keys find other tables
	local component = if type(s) == "table" then s.key else s
	if component ~= nil and isStorage(component) then
		spec = table.clone(spec)
		spec.storage = asStorage(s)
		spec.around = function()
			return storagesAround(tableGatesOf(component))
		end
		spec.keyless = function(states)
			return keyless(tableGatesOf(component), states)
		end
	elseif s ~= nil and type(s) ~= "table" then
		spec = table.clone(spec)
		spec.storage = asStorage(s)
	end
	return current().open(spec, options)
end

function Api.inspect(storage, cached: boolean?, maxTime: number?)
	return current().inspect(asStorage(storage), cached, maxTime)
end

for name, v in Database do
	if type(v) == "function" and Api[name] == nil and string.sub(name, 1, 1) ~= "_" then
		Api[name] = function(...)
			return current()[name](...)
		end
	end
end

setmetatable(Api, {
	__index = function(_, key)
		return current()[key]
	end,
})

return Api
