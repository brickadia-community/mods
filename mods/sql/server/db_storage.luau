--!nonstrict
-- Storages, and the table state read from each: rows, indexes, the header, and pages.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local Helpers = require("@lib_helpers/server/api")
local alive, isFieldText = Helpers.alive, Helpers.isFieldText

local M = {}

function M.make(P)
	local NULL, fail, LIMITS, defaults = P.NULL, P.fail, P.LIMITS, P.defaults
	local run, PAGE_LIMIT, MAX_ROWID, MAX_TABLE_ROWS =
		P.run, P.PAGE_LIMIT, P.MAX_ROWID, P.MAX_TABLE_ROWS
	local MAX_TABLE_BYTES, MAX_TABLE_PAGES = P.MAX_TABLE_BYTES, P.MAX_TABLE_PAGES
	local V = P.values
	local decodeValue, encodeValue, escWord, INT = V.decodeValue, V.encodeValue, V.escWord, V.INT
	local overTime, tickN, toInt = V.overTime, V.tickN, V.toInt
	local TYPE_NAMES, unesc = V.TYPE_NAMES, V.unesc

	local FORMAT = "db1"
	-- the header tag of a table whose pages are stored compressed, which engines that read
	-- only db1 refuse
	local PACKED_FORMAT = "db2"
	-- the tags of a table with an AUTOINCREMENT row id, plain and compressed: its header's
	-- second line is "seq <n>", the highest row id it has given out, which engines that read
	-- only db1 and db2 would drop, so they refuse these tags as newer
	local SEQ_FORMAT, PACKED_SEQ_FORMAT = "db3", "db4"
	-- the tag of a table with constraints that engines before it would drop, which they refuse
	-- as newer: the header's second line is "needs <words>", what an engine must know to
	-- read and write the table, and with "seq" among them the third is the seq line
	local NEEDS_FORMAT = "db5"
	-- the words of a needs line this engine knows
	local NEEDS = { packed = true, seq = true, check = true, fkey = true, actions = true }
	-- what a foreign key can do besides NO ACTION, as its line in the header says it
	local ACTIONS = { restrict = true, cascade = true, null = true, default = true }
	local PAGE_TARGET = 8192 -- new rows go to a page until it holds this many bytes
	-- integers past this many don't all have a REAL of their own, so a Map Var key past it is
	-- kept as it is, as a bad key
	local EXACT_KEYS = 2 ^ 53

	-- Text a string field takes, for the storages the game holds (Map Vars and SQL Table
	-- Storage bricks): no NUL character, valid UTF-8 and no encoded surrogate. Each row is
	-- checked as it is written, so the fast checks come first: only text with the byte that
	-- starts a surrogate (0xED) gets the whole check.
	local function fieldText(text: string): boolean
		return utf8.len(text) ~= nil
			and not string.find(text, "\0", 1, true)
			and (not string.find(text, "\237", 1, true) or isFieldText(text))
	end
	local NOT_FIELD_TEXT = "can't write %s: %s would hold text that isn't UTF-8, which its "
		.. "storage can't keep;\nstore such text as hex()"

	------------------------------------------------------------------------------
	-- Compressed pages
	--
	-- A compressed page is PACKED_PREFIX and then the page's text as zlib data in Z85, which
	-- lib_pack writes and reads (Database.setPack). No row line can start with it. A table
	-- set to compress stores a page compressed only when that is shorter.

	local PACKED_PREFIX = "~z"
	local PACK_LEVEL = 1
	local NEED_PACK = "compressed pages need the lib_pack mod, which isn't loaded"
	local packApi = nil

	local function setPack(api)
		packApi = api
	end

	local function isPacked(text: string): boolean
		return string.byte(text, 1) == 126 and string.byte(text, 2) == 122
	end

	-- lib_pack's calls wait for the next tick when they run in a task and their slice of the
	-- tick is used up. A statement can't wait, so each call runs in a coroutine of its own,
	-- where lib_pack runs it to the end.
	local function packCall(fn, ...)
		return coroutine.wrap(fn)(...)
	end

	-- A page's text as stored, compressed when that is shorter.
	local function packPage(plain: string): (string, boolean)
		if not packApi then
			fail(NEED_PACK)
		end
		local z = packCall(packApi.compressText, plain, PACK_LEVEL, true)
		if type(z) == "string" and #z + #PACKED_PREFIX < #plain then
			return PACKED_PREFIX .. z, true
		end
		return plain, false
	end

	-- A page's text compressed even when that isn't shorter, for a page that holds text its
	-- storage can't keep plain, or nil when it doesn't fit in a page compressed.
	local function keepPacked(plain: string): string?
		local z = packApi and packCall(packApi.compressText, plain, PACK_LEVEL, true)
		if type(z) ~= "string" or #z + #PACKED_PREFIX > PAGE_LIMIT then
			return nil
		end
		return PACKED_PREFIX .. z
	end

	-- The text of a compressed page, never more than PAGE_LIMIT bytes, or nil and why.
	local function unpackPage(text: string): (string?, string?)
		if not packApi then
			return nil, NEED_PACK
		end
		local ok, plain, why = pcall(
			packCall,
			packApi.decompressText,
			string.sub(text, #PACKED_PREFIX + 1),
			PAGE_LIMIT
		)
		if not ok then
			return nil, tostring(plain)
		end
		if type(plain) ~= "string" then
			return nil, "can't be decompressed: " .. tostring(why)
		end
		return plain
	end

	------------------------------------------------------------------------------
	-- Storages
	--
	-- A storage is { get(key) -> string?, set(key, string), delete(key), keys() -> { number } },
	-- plus an optional fast path readAll() -> { [number]: string } and writeAll(entries) for
	-- backends that read and write everything at once (the Map Var). key is a stable identity.
	-- An optional current() returns a token that stays the same object while what readAll
	-- returns stays the same, or nil when it can't tell without reading everything. A readAll
	-- that gives nothing returns nil, why, and the header when it can still read that. An
	-- optional header() reads the header alone.

	local function readEntries(s)
		if s.readAll then
			return s:readAll()
		end
		local out = {}
		for _, k in s:keys() do
			local v = s:get(k)
			if v ~= nil then
				out[k] = v
			end
		end
		return out
	end

	local function writeEntries(s, entries, dirty)
		if s.writeDirty then
			s:writeDirty(entries, dirty)
			return
		end
		if s.writeAll then
			s:writeAll(entries)
			return
		end
		for k in dirty do
			local v = entries[k]
			if v == nil then
				s:delete(k)
			else
				s:set(k, v)
			end
		end
	end

	-- A storage over a Lua table, for tests and scratch databases.
	local function memoryStorage()
		local data = {}
		local token = {}
		local s = {}
		s.key = s
		function s:get(k)
			return data[k]
		end
		function s:set(k, v)
			data[k] = v
			token = {}
		end
		function s:delete(k)
			data[k] = nil
			token = {}
		end
		function s:current()
			return token
		end
		function s:keys()
			local out = {}
			for k in data do
				table.insert(out, k)
			end
			return out
		end
		function s:readAll()
			return table.clone(data)
		end
		function s:writeAll(entries)
			data = table.clone(entries)
			token = {}
		end
		return s
	end

	-- A storage over anything with a read-write `value` map, such as the game's Map Var: integer
	-- keys and string values. Reading or writing value copies the whole map, so this backend
	-- uses readAll and writeAll only.
	local function mapStorage(mapVar)
		local s = { key = mapVar, mapVar = mapVar }
		-- whether the Map Var still exists
		function s:present(): boolean
			return type(mapVar) ~= "userdata" or alive(mapVar)
		end
		-- the header in the Map Var's value v, whose key can be a REAL or an integer
		local function headerIn(v): string?
			local x = v[0]
			if x == nil then
				x = v[integer.create(0)]
			end
			return if type(x) == "string" then x else nil
		end
		function s:header(): string?
			return headerIn(mapVar.value)
		end
		function s:readAll()
			local v = mapVar.value
			local out = {}
			local n, bytes = 0, 0
			for k, x in v do
				local kt = typeof(k)
				if kt == "integer" then
					local n = integer.tonumber(k)
					-- a key with no REAL of its own stays an integer: a bad key, kept as it is
					if math.abs(n) < EXACT_KEYS then
						k = n
					end
				elseif kt ~= "number" then
					return nil, "not a database table: its keys are not integers", headerIn(v)
				end
				if type(x) ~= "string" then
					return nil, "not a database table: its values are not text", headerIn(v)
				end
				-- stop early on a Map Var past the limits; syncNow says which
				n += 1
				bytes += #x
				if n > MAX_TABLE_PAGES + 1 or bytes > MAX_TABLE_BYTES then
					return nil,
						if n > MAX_TABLE_PAGES + 1
							then string.format(
								"table too large: its Map Var holds more than %d pages",
								MAX_TABLE_PAGES
							)
							else string.format(
								"table too large: its Map Var holds more than %d bytes",
								MAX_TABLE_BYTES
							),
						headerIn(v)
				end
				out[k] = x
			end
			return out
		end
		s.fieldText = true
		-- Checks that the write took effect (entry count and header), and fails if not.
		function s:writeAll(entries)
			local header = entries[0]
			if type(header) == "string" and not fieldText(header) then
				fail(NOT_FIELD_TEXT, "the table", "its header")
			end
			mapVar.value = entries
			local want = 0
			for _ in entries do
				want += 1
			end
			local got, header = 0, nil
			for k, x in mapVar.value do
				got += 1
				if (if typeof(k) == "integer" then integer.tonumber(k) else k) == 0 then
					header = x
				end
			end
			if got ~= want or header ~= entries[0] then
				fail("could not write the table: its Map Var kept %d of %d entries", got, want)
			end
		end
		function s:get(k)
			return (self:readAll() or {})[k]
		end
		function s:set(k, x)
			local all = self:readAll() or {}
			all[k] = x
			mapVar.value = all
		end
		function s:delete(k)
			local all = self:readAll() or {}
			all[k] = nil
			mapVar.value = all
		end
		function s:keys()
			local out = {}
			for k in self:readAll() or {} do
				table.insert(out, k)
			end
			return out
		end
		return s
	end

	local function indexField(o, name: string)
		return o[name]
	end

	-- The most bytes one string field of a page storage keeps.
	local FIELD_BYTES = 32768

	-- A storage over the string fields of objects, such as the SQL Table Storage brick's
	-- components: obj's Header holds the header and its Page1 to Page<pages> the first pages,
	-- and each of more, { object, pages }, holds the next pages, numbered on (Page<pages + 1>
	-- and up), "" when unused. A field can be read and written on its own, so a write sets
	-- only the pages it changed. The fields read last are kept, and read again only when
	-- Header changed: every write here changes Header, so pages written other than through a
	-- storage like this one go unseen.
	local function pageStorage(obj, pages: number, more)
		local names, holders = {}, {}
		local function add(o, n: number)
			for _ = 1, n do
				local i = #names + 1
				names[i], holders[i] = "Page" .. i, o
			end
		end
		add(obj, pages)
		for _, part in more or {} do
			add(part[1], part[2])
		end
		pages = #names
		local s = { key = obj, maxPages = pages, fieldText = true }
		-- what the fields held when last read or written, and Header then
		local cache, seen = nil, nil
		local function read(o, name: string)
			local ok, v = pcall(indexField, o, name)
			if not ok then
				return nil
			end
			return v
		end
		local function field(name: string)
			return read(obj, name)
		end
		function s:header(): string?
			local v = field("Header")
			return if type(v) == "string" and v ~= "" then v else nil
		end
		function s:readAll()
			local header = field("Header")
			if type(header) ~= "string" then
				cache, seen = nil, nil
				return nil, "not a table storage: it has no Header text field"
			end
			if cache and header == seen then
				return table.clone(cache)
			end
			local out = {}
			if header ~= "" then
				out[0] = header
			end
			for i, n in names do
				local v = read(holders[i], n)
				if type(v) ~= "string" then
					cache, seen = nil, nil
					return nil, "not a table storage: it has no " .. n .. " text field"
				end
				if v ~= "" then
					out[i] = v
				end
			end
			cache, seen = out, header
			return table.clone(out)
		end
		-- the fields read or written last, while Header still holds what it held then
		function s:current()
			if cache and field("Header") == seen then
				return cache
			end
			return nil
		end
		-- Checks every changed entry against the fields that hold them.
		function s:check(entries, dirty)
			for k in dirty do
				local v = entries[k]
				if k ~= 0 and not names[k] then
					fail(
						"table too large: page %s is past the %d pages its storage holds",
						tostring(k),
						pages
					)
				end
				if v and #v > FIELD_BYTES then
					fail(
						"table too large: its %s would take %d bytes, the most is %d",
						if k == 0 then "header" else "page " .. tostring(k),
						#v,
						FIELD_BYTES
					)
				end
				-- a page joins rows planWrite checked and lines read from the storage
				if k == 0 and v and not fieldText(v) then
					fail(NOT_FIELD_TEXT, "the table", "its header")
				end
			end
		end
		-- Whether obj still exists (the objects in more go with it, as parts of one brick).
		function s:present(): boolean
			return type(obj) ~= "userdata" or alive(obj)
		end
		-- Checks every changed entry before writing any, writes Header last, and checks that
		-- Header took the write.
		function s:writeDirty(entries, dirty)
			self:check(entries, dirty)
			-- what the fields held before: the dirty ones change
			local before = cache
			cache, seen = nil, nil
			for k in dirty do
				if k ~= 0 then
					holders[k][names[k]] = entries[k] or ""
				end
			end
			local header = entries[0] or ""
			if dirty[0] then
				obj.Header = header
			end
			local got = field("Header")
			if got ~= header then
				fail("could not write the table: its storage kept another header")
			end
			local kept
			if before then
				kept = table.clone(before)
				for k in dirty do
					if k == 0 or names[k] then
						kept[k] = entries[k]
					end
				end
			else
				kept = {}
				for k, v in entries do
					if k == 0 or names[k] then
						kept[k] = v
					end
				end
			end
			cache, seen = kept, header
		end
		function s:get(k)
			if k == 0 then
				local v = field("Header")
				return if v ~= "" then v else nil
			end
			local n = names[k]
			local v = n and read(holders[k], n)
			return if type(v) == "string" and v ~= "" then v else nil
		end
		function s:set(k, v)
			if k ~= 0 and not names[k] then
				fail(
					"table too large: page %s is past the %d pages its storage holds",
					tostring(k),
					pages
				)
			end
			cache, seen = nil, nil
			if k == 0 then
				obj.Header = v
			else
				holders[k][names[k]] = v
			end
		end
		function s:delete(k)
			if k == 0 or names[k] then
				self:set(k, "")
			end
		end
		function s:keys()
			local out = {}
			for k in self:readAll() or {} do
				table.insert(out, k)
			end
			return out
		end
		return s
	end

	------------------------------------------------------------------------------
	-- Table state: the rows of one storage, decoded, with their indexes

	local Tbl = {}
	Tbl.__index = Tbl

	-- The state of each storage whose key isn't a Lua table (a Map Var), by key. A Lua table
	-- key holds its own state under STATE_FIELD instead: the game's Luau has no ephemerons, so a
	-- weak-keyed entry whose state refers back to its key would never be collected. Entries
	-- here go with Database.forget or Database.sweep.
	local STATES = setmetatable({}, { __mode = "k" })
	local STATE_FIELD = {}

	local function newState(storage)
		-- lockedBy: the database whose open transaction has changed the table, or false; box:
		-- who listens to its changes (see db_triggers.luau)
		local t = setmetatable({
			storage = storage,
			status = "empty",
			epoch = 0,
			version = 0,
			lockedBy = false,
			box = P.triggers.boxFor(storage.key or storage),
		}, Tbl)
		t:reset()
		return t
	end

	function Tbl:reset()
		self.rows, self.count = {}, 0
		self.order, self.tail, self.holes = {}, nil, 0
		-- the highest row id, or nil while it isn't known; then no id is over wasMax, if it is set
		self.maxRowid, self.wasMax = 0, nil
		self.rowText, self.pageOf, self.pages = {}, {}, {}
		self.maxPage, self.openPage = 0, nil
		-- packed: the table may store pages compressed (its header says db2); mixed: some
		-- pages may not be in the form the table writes, and are rewritten as time allows
		self.packed, self.mixed = false, true
		self.entries = {}
		-- what sizeBytes counted, until entries is read again
		self.sizeTotal, self.entrySizes = nil, nil
		-- the storage's current() when entries last matched it (see syncNow)
		self.seenToken = nil
		self.indexes = {}
		self.corrupt, self.corruptNote, self.badKeys = 0, nil, 0
		self.cols, self.colIdx, self.pkCol, self.uniques, self.userIndexes = {}, {}, nil, {}, {}
		-- pkNames: the columns of a primary key that isn't the row id, nil when it is, or
		-- when there is none or the header doesn't say
		self.pkNames = nil
		-- the CHECK constraints in the order they are tested: { name (nil without one), sql,
		-- col (the column it is part of, 0 for the table's) }; db_exec.luau adds what it
		-- works out from sql
		self.checks = {}
		-- the foreign keys in the order they are written: { cols (names), parent, to (the
		-- parent's columns, nil when not known), pk (they are its primary key, as none were
		-- named), own (it is a FOREIGN KEY of the table, not a column's REFERENCES), del, upd
		-- (one of ACTIONS, or nil) }; buildIndexes adds cs, the columns' numbers, and index, one on
		-- them ("rowid" for the row id)
		self.fkeys = {}
		-- how many of the last of indexes are there only for foreign keys
		self.keyIndexes = 0
		-- the foreign keys by the lowercase name of the table they point at, false for none, and
		-- nil when the storage was never read (see references). They stay known for a table that
		-- can't be read, from its header, with vague set when a newer engine wrote it; headName
		-- is then the name its header gives
		self.refs = nil
		self.headName = nil
		-- autoinc: the row id is AUTOINCREMENT, and seq the highest row id it has given out
		self.autoinc, self.seq = false, 0
		self.writes = 0
		self.name = nil
		-- the name in the header of a table that can't be read for want of a mod, so that a
		-- statement on it can say why
		self.badName = nil
		self.schemaText = nil
		self.nullRow = nil
		self.loading = nil
		self.epoch += 1
		self.version += 1
	end

	-- Forgets what was read, so the next sync reads the whole storage again. known keeps its
	-- name and foreign keys for when that read fails (see headless).
	function Tbl:forget()
		local name = self.name or self.headName
		if name and self.refs ~= nil then
			self.known = { name = name, refs = self.refs }
		end
		self:reset()
		self.status, self.error = "stale", nil
	end

	local ROWID_NAMES = { rowid = true, oid = true, _rowid_ = true }

	function Tbl:noteCorrupt(msg: string)
		self.corrupt += 1
		self.corruptNote = msg
	end

	-- An index of tbl on just the columns cs, in any order, or nil. unique asks for one that
	-- lets no two rows have the same values.
	local function indexOn(tbl, cs, unique: boolean)
		for _, ix in tbl.indexes do
			if #ix.cols == #cs and (ix.unique or not unique) then
				local left = table.clone(ix.cols)
				for _, c in cs do
					local at = table.find(left, c)
					if not at then
						break
					end
					table.remove(left, at)
				end
				if #left == 0 then
					return ix
				end
			end
		end
		return nil
	end

	-- The foreign keys of a list by the lowercase name of the table each points at, or false.
	local function refsOf(fkeys)
		local refs = false
		for _, fk in fkeys do
			refs = refs or {}
			local lname = string.lower(fk.parent)
			refs[lname] = refs[lname] or {}
			table.insert(refs[lname], fk)
		end
		return refs
	end

	-- A new index. map has the row id of each key of a unique one, and the set of the row ids of
	-- each key of any other; ids their sorted list, made when first looked up; and sizes how many
	-- they are, for the keys with more than one.
	local function newIndex(name: string, cols, unique: boolean, auto: boolean?)
		return {
			name = name,
			cols = cols,
			unique = unique,
			auto = auto,
			map = {},
			ids = {},
			sizes = {},
		}
	end

	-- The indexes: those of the constraints, then those of CREATE INDEX, then one for each
	-- foreign key whose columns have none. As in SQLite, a constraint on the columns of one before
	-- it has no index of its own.
	function Tbl:buildIndexes()
		self.indexes = {}
		local made = {}
		for i, c in self.cols do
			if c.unique and i ~= self.pkCol then
				made[tostring(i)] = true
				table.insert(self.indexes, newIndex("autoindex_" .. c.name, { i }, true, true))
			end
		end
		for _, u in self.uniques do
			local cs = {}
			for _, n in u do
				table.insert(cs, self.colIdx[string.lower(n)])
			end
			local key = table.concat(cs, ",")
			if made[key] then
				continue
			end
			made[key] = true
			local name = "autoindex_" .. table.concat(u, "_")
			table.insert(self.indexes, newIndex(name, cs, true, true))
		end
		for _, ix in self.userIndexes do
			local cs = {}
			for _, n in ix.cols do
				table.insert(cs, self.colIdx[string.lower(n)])
			end
			table.insert(self.indexes, newIndex(ix.name, cs, ix.unique))
		end
		self.keyIndexes = 0
		self.refs = refsOf(self.fkeys)
		for _, fk in self.fkeys do
			local cs = {}
			for i, n in fk.cols do
				cs[i] = self.colIdx[string.lower(n)]
			end
			fk.cs = cs
			if #cs == 1 and cs[1] == self.pkCol then
				fk.index = "rowid"
				continue
			end
			local ix = indexOn(self, cs, false)
			if not ix then
				ix = newIndex("autoindex_fkey_" .. table.concat(fk.cols, "_"), cs, false, true)
				table.insert(self.indexes, ix)
				self.keyIndexes += 1
			end
			fk.index = ix
		end
	end

	-- Gives the table a new list of foreign keys on the same columns as before.
	function Tbl:setKeys(fkeys)
		self.fkeys, self.refs = fkeys, refsOf(fkeys)
	end

	-- How many indexes count toward LIMITS.indexes: all but those only foreign keys need.
	function Tbl:countedIndexes(): number
		return #self.indexes - self.keyIndexes
	end

	local function normKey(v)
		local t = typeof(v)
		if t == "integer" or t == "string" or t == "boolean" then
			return v
		elseif t == "number" then
			if v ~= v then
				return nil
			end
			return v
		end
		return encodeValue(v)
	end

	-- The part of a key that is value v, in a key of several columns.
	local function keyPart(v): string
		-- the length before a text says where it ends
		return if type(v) == "string" then "s" .. #v .. ":" .. v else encodeValue(v)
	end

	-- The key of row vals in index ix, or nil when a column is NULL.
	local function indexKey(ix, vals)
		local cs = ix.cols
		if #cs == 1 then
			local v = vals[cs[1]]
			if v == NULL then
				return nil
			end
			return normKey(v)
		end
		local parts = table.create(#cs)
		for i, c in cs do
			local v = vals[c]
			if v == NULL then
				return nil
			end
			parts[i] = keyPart(v)
		end
		local key = table.concat(parts, "\31")
		run.keyBytes += #key
		return key
	end

	-- Checks the running statement's time limit once it has made many or long keys. Only where
	-- a statement can stop, so not between the indexes of a row.
	local KEY_BYTES = 4096
	local function chargeKeys()
		if run.keyBytes < KEY_BYTES then
			return
		end
		run.keyBytes = 0
		local ck = run.clock
		if ck and os.clock() > ck.deadline then
			overTime(ck)
		end
	end

	function Tbl:indexAdd(rowid: number, vals)
		for _, ix in self.indexes do
			local k = indexKey(ix, vals)
			if k ~= nil then
				if ix.unique then
					ix.map[k] = rowid
				else
					local set = ix.map[k]
					if set then
						ix.sizes[k] = (ix.sizes[k] or 1) + 1
					else
						set = {}
						ix.map[k] = set
					end
					set[rowid] = true
					ix.ids[k] = nil
				end
			end
		end
	end

	function Tbl:indexRemove(rowid: number, vals)
		for _, ix in self.indexes do
			local k = indexKey(ix, vals)
			if k ~= nil then
				if ix.unique then
					if ix.map[k] == rowid then
						ix.map[k] = nil
					end
				else
					local set = ix.map[k]
					if set and set[rowid] then
						local n = ix.sizes[k]
						if n then
							set[rowid] = nil
							ix.sizes[k] = if n > 2 then n - 1 else nil
						else
							ix.map[k] = nil
						end
					end
					ix.ids[k] = nil
				end
			end
		end
	end

	-- The first UNIQUE constraint a row would break, in SQLite's order (the row id, then the
	-- newest index first): its message, the row it collides with, and the constraint ("rowid" or
	-- an index). selfId is the row being changed, which can't collide. only looks at one of them.
	function Tbl:conflict(rowid: number, vals, selfId: number?, only)
		if (only == nil or only == "rowid") and rowid ~= selfId and self.rows[rowid] then
			return self:constraintName(nil), rowid, "rowid"
		end
		local indexes = self.indexes
		for i = #indexes, 1, -1 do
			local ix = indexes[i]
			if ix.unique and (only == nil or only == ix) then
				local k = indexKey(ix, vals)
				if k ~= nil then
					local other = ix.map[k]
					if other ~= nil and other ~= selfId then
						return self:constraintName(ix), other, ix
					end
				end
			end
		end
		return nil
	end

	function Tbl:constraintName(ix): string
		if not ix then
			local pk = self.pkCol and self.cols[self.pkCol].name or "rowid"
			return string.format("UNIQUE constraint failed: %s.%s", self.name, pk)
		end
		local parts = {}
		for _, c in ix.cols do
			table.insert(parts, self.name .. "." .. self.cols[c].name)
		end
		return "UNIQUE constraint failed: " .. table.concat(parts, ", ")
	end

	function Tbl:addRow(rowid: number, vals)
		vals[0] = toInt(rowid)
		self.rows[rowid] = vals
		self.count += 1
		self:indexAdd(rowid, vals)
		local order = self.order
		local last = order[#order]
		table.insert(order, rowid)
		if last and rowid <= last then
			self.tail = self.tail or #order
		end
		-- the only row is the highest one, also when its id is negative
		local top = self.maxRowid or self.wasMax
		if self.count == 1 or (top and rowid > top) then
			self.maxRowid = rowid
		end
	end

	-- The ids of order, whose entries from index tail on were added below the highest, in
	-- ascending order and each once, as a new list. The tail alone is sorted, and each of its
	-- ids then finds its place between the others, which are in order.
	local function merged(order, tail: number)
		local late = table.move(order, tail, #order, 1, {})
		table.sort(late)
		local out, n = table.create(#order), 0
		local from, stop = 1, tail
		for _, id in late do
			-- the first index with an id not below this one: in steps that double, then halve
			local at, step = from, 1
			local lo = from
			while at < stop and order[at] < id do
				lo = at + 1
				at += step
				step *= 2
			end
			local hi = math.min(at, stop)
			while lo < hi do
				local mid = (lo + hi) // 2
				if order[mid] < id then
					lo = mid + 1
				else
					hi = mid
				end
			end
			if lo > from then
				table.move(order, from, lo - 1, n + 1, out)
				n += lo - from
				from = lo
			end
			if out[n] ~= id and not (lo < stop and order[lo] == id) then
				n += 1
				out[n] = id
			end
		end
		if from < stop then
			table.move(order, from, stop - 1, n + 1, out)
		end
		return out
	end

	-- Puts order in ascending order, each row id once, without those of rows that are gone. It
	-- makes a new list, so a loop over the one before can go on.
	local function settle(self)
		local o = if self.tail then merged(self.order, self.tail) else self.order
		if self.holes > 0 then
			local rows = self.rows
			local kept = table.create(self.count)
			for _, id in o do
				if rows[id] then
					table.insert(kept, id)
				end
			end
			o = kept
		end
		self.order, self.tail, self.holes = o, nil, 0
	end

	-- The most ids of rows that are gone order keeps, besides one for each row there is.
	local MOST_HOLES = 1024

	function Tbl:removeRow(rowid: number)
		local vals = self.rows[rowid]
		if not vals then
			return nil
		end
		self:indexRemove(rowid, vals)
		self.rows[rowid] = nil
		self.count -= 1
		self.holes += 1
		-- a table whose rows come and go by key may never be read in order
		if self.holes > self.count + MOST_HOLES then
			settle(self)
		end
		if self.count == 0 then
			self.maxRowid = 0
		elseif rowid == self.maxRowid then
			self.maxRowid, self.wasMax = nil, rowid
		end
		return vals
	end

	function Tbl:replaceRow(rowid: number, vals)
		local old = self.rows[rowid]
		self:indexRemove(rowid, old)
		vals[0] = toInt(rowid)
		self.rows[rowid] = vals
		self:indexAdd(rowid, vals)
	end

	-- The row id after the highest one, or for an AUTOINCREMENT table after the highest it has
	-- ever given out, so that a row id is never used twice.
	function Tbl:nextRowid(): number
		if self.maxRowid == nil then
			local m = nil
			for id in self.rows do
				if not m or id > m then
					m = id
				end
			end
			self.maxRowid = m or 0
		end
		local top = self.maxRowid
		if self.autoinc and self.seq > top then
			top = self.seq
		end
		if top >= MAX_ROWID then
			fail("database or disk is full: no free row id")
		end
		return top + 1
	end

	-- Row ids in ascending order, without holes. Putting them in order counts as work of the
	-- running statement, which stops here when it is out of time.
	function Tbl:ordered()
		if self.holes > 0 or self.tail then
			local ck = run.clock
			if ck then
				tickN(ck, math.max(#self.order, 256))
			end
			settle(self)
		end
		return self.order
	end

	function Tbl:nullValues()
		if not self.nullRow or #self.nullRow ~= #self.cols then
			local r = table.create(#self.cols, NULL)
			r[0] = NULL
			self.nullRow = r
		end
		return self.nullRow
	end

	-- Header --------------------------------------------------------------------------

	function Tbl:headerText(): string
		local tag = if self.autoinc
			then (if self.packed then PACKED_SEQ_FORMAT else SEQ_FORMAT)
			else (if self.packed then PACKED_FORMAT else FORMAT)
		local needs = nil
		if #self.checks > 0 or #self.fkeys > 0 then
			tag = NEEDS_FORMAT
			needs = "needs"
				.. (if self.packed then " packed" else "")
				.. (if self.autoinc then " seq" else "")
				.. (if #self.checks > 0 then " check" else "")
				.. (if #self.fkeys > 0 then " fkey" else "")
			-- versions that only know RESTRICT read a table with no other action
			for _, fk in self.fkeys do
				if (fk.del or "restrict") ~= "restrict" or (fk.upd or "restrict") ~= "restrict" then
					needs ..= " actions"
					break
				end
			end
		end
		local lines = { string.format("%s %s %d", tag, escWord(self.name), self.writes) }
		if needs then
			table.insert(lines, needs)
		end
		if self.autoinc then
			table.insert(lines, string.format("seq %d", self.seq))
		end
		table.insert(lines, self:schemaLines())
		return table.concat(lines, "\n")
	end

	local function commas(names): string
		local out = {}
		for i, n in names do
			out[i] = escWord(n)
		end
		return table.concat(out, ",")
	end

	local function fromCommas(word: string)
		local out = string.split(word, ",")
		for i, n in out do
			out[i] = unesc(n)
		end
		return out
	end

	-- What the header of a table that can't be read, or wasn't yet, still says: the table's
	-- name (nil when it isn't a header), and its foreign keys as Tbl.refs has them, each as far
	-- as its line can be read.
	local function headerRefs(text: string?, vague: boolean)
		local tag, name = string.match(text or "", "^(db%d+) (%S+) %d+")
		if not name then
			return nil, false
		elseif tag ~= NEEDS_FORMAT then
			return unesc(name), false
		end
		local fkeys = {}
		for line in string.gmatch(text :: string, "\nfkey ([^\n]+)") do
			local words = string.split(line, " ")
			local fk = { parent = unesc(words[1]), vague = vague }
			if words[3] == "to" and words[4] then
				fk.to = fromCommas(words[4])
			end
			fk.pk = table.find(words, "pk", 3) ~= nil
			table.insert(fkeys, fk)
		end
		return unesc(name), refsOf(fkeys)
	end

	-- Keeps what the header of a table that can't be read says of its foreign keys.
	function Tbl:noteHeader(text: string?, vague: boolean)
		self.headName, self.refs = headerRefs(text, vague)
	end

	-- The table's foreign keys as Tbl.refs has them, from its last read. A table never read, or
	-- forgotten, gets a read of its header alone.
	function Tbl:references()
		if self.refs == nil then
			local storage = self.storage
			local ok, text = pcall(function()
				return if storage.header then storage:header() else storage:get(0)
			end)
			self:noteHeader(if ok and type(text) == "string" then text else nil, false)
			if self.known and not self.headName then
				-- dropped, or no longer readable: only a whole read tells
				self:sync()
				self.refs = self.refs or false
			end
		end
		return self.refs
	end

	-- The table's lowercase name as of its last read, or its header's when it was never read;
	-- nil when it has none, or can't be read.
	function Tbl:lastName(): string?
		if self.refs == nil then
			self:references()
		end
		local name = if self:named() then self.name else self.headName
		return if name and self.status ~= "bad" then string.lower(name) else nil
	end

	function Tbl:schemaLines(): string
		local lines = {}
		for i, c in self.cols do
			local s = "col " .. escWord(c.name) .. " " .. c.type
			if i == self.pkCol then
				s ..= if self.autoinc then " pk autoinc" else " pk"
			end
			if c.notnull then
				s ..= " notnull"
			end
			if c.unique then
				s ..= " unique"
			end
			if c.default ~= nil and c.default ~= NULL then
				s ..= " default " .. escWord(encodeValue(c.default))
			end
			if c.defaultSql then
				s ..= " defsql " .. escWord(c.defaultSql)
			end
			table.insert(lines, s)
		end
		local function words(names): string
			local out = {}
			for i, n in names do
				out[i] = escWord(n)
			end
			return table.concat(out, " ")
		end
		if self.pkNames then
			table.insert(lines, "pk " .. words(self.pkNames))
		end
		for _, u in self.uniques do
			table.insert(lines, "unique " .. words(u))
		end
		for _, c in self.checks do
			local s = string.format("check %d %s", c.col, escWord(c.sql))
			table.insert(lines, if c.name then s .. " " .. escWord(c.name) else s)
		end
		-- fkey <parent> <columns> [to <parent's columns>] [pk] [table] [delete <action>]
		-- [update <action>], with ACTIONS; the lists have commas, which escWord escapes in a name
		for _, fk in self.fkeys do
			local s = "fkey " .. escWord(fk.parent) .. " " .. commas(fk.cols)
			if fk.to then
				s ..= " to " .. commas(fk.to)
			end
			s ..= (if fk.pk then " pk" else "") .. (if fk.own then " table" else "")
			s ..= if fk.del then " delete " .. fk.del else ""
			s ..= if fk.upd then " update " .. fk.upd else ""
			table.insert(lines, s)
		end
		for _, ix in self.userIndexes do
			table.insert(
				lines,
				string.format(
					"index %s %d %s",
					escWord(ix.name),
					if ix.unique then 1 else 0,
					words(ix.cols)
				)
			)
		end
		return table.concat(lines, "\n")
	end

	-- Parses a header; returns name, writes, schema text, the schema, whether its pages are
	-- compressed, and the AUTOINCREMENT high mark (nil without one), or nil, why, and the
	-- table's name when only a newer engine reads the rest.
	local function parseHeader(text: string)
		local first, rest = string.match(text, "^([^\n]*)\n?(.*)$")
		local tag, name, writes = string.match(first, "^(%S+) (%S+) (%d+)$")
		if
			tag ~= FORMAT
			and tag ~= PACKED_FORMAT
			and tag ~= SEQ_FORMAT
			and tag ~= PACKED_SEQ_FORMAT
			and tag ~= NEEDS_FORMAT
		then
			if tag and string.match(tag, "^db%d+$") then
				return nil, "table format " .. tag .. " is newer than this database engine reads"
			end
			return nil, "not a database table"
		end
		local hasSeq = tag == SEQ_FORMAT or tag == PACKED_SEQ_FORMAT
		local packed = tag == PACKED_FORMAT or tag == PACKED_SEQ_FORMAT
		-- a newer engine's words are refused, as a write here would drop what they mean
		local strict = tag == NEEDS_FORMAT
		local function newer(what: string)
			return nil,
				string.format(
					"table %s is newer than this database engine reads: its header has %q",
					unesc(name),
					string.sub(what, 1, 32)
				),
				unesc(name)
		end
		if strict then
			local words, after = string.match(rest, "^needs ([^\n]*)\n?(.*)$")
			if not words then
				return nil, "bad header: no needs line"
			end
			for _, w in string.split(words, " ") do
				if not NEEDS[w] then
					return newer(w)
				end
				hasSeq = hasSeq or w == "seq"
				packed = packed or w == "packed"
			end
			rest = after
		end
		local seq = nil
		if hasSeq then
			local n, after = string.match(rest, "^seq (%d+)\n?(.*)$")
			seq = tonumber(n)
			if not seq or seq > MAX_ROWID then
				return nil, "bad header: no AUTOINCREMENT high mark"
			end
			rest = after
		end
		local schema = { cols = {}, uniques = {}, indexes = {}, checks = {}, fkeys = {} }
		for line in string.gmatch(rest, "[^\n]+") do
			local words = string.split(line, " ")
			local kind = words[1]
			if kind == "col" then
				local c = { name = unesc(words[2] or ""), type = words[3] }
				if not TYPE_NAMES[c.type or ""] then
					return nil, "bad header: column type " .. tostring(c.type)
				end
				local i = 4
				while words[i] do
					local w = words[i]
					if w == "pk" then
						c.pk = true
					elseif w == "notnull" then
						c.notnull = true
					elseif w == "unique" then
						c.unique = true
					elseif w == "autoinc" then
						c.autoinc = true
					elseif w == "default" then
						i += 1
						local v = decodeValue(unesc(words[i] or ""))
						if v == nil then
							return nil, "bad header: default of " .. c.name
						end
						c.default = v
					elseif w == "defsql" then
						i += 1
						c.defaultSql = unesc(words[i] or "")
					elseif strict then
						return newer(w)
					end
					i += 1
				end
				table.insert(schema.cols, c)
			elseif kind == "unique" then
				local u = {}
				for j = 2, #words do
					table.insert(u, unesc(words[j]))
				end
				table.insert(schema.uniques, u)
			elseif kind == "pk" then
				schema.pkNames = {}
				for j = 2, #words do
					table.insert(schema.pkNames, unesc(words[j]))
				end
			elseif kind == "check" and strict then
				local col = tonumber(words[2])
				if not col or not words[3] then
					return nil, "bad header: check"
				elseif words[5] then
					return newer(words[5])
				end
				table.insert(schema.checks, {
					col = col,
					sql = unesc(words[3]),
					name = if words[4] then unesc(words[4]) else nil,
				})
			elseif kind == "fkey" and strict then
				if not words[3] then
					return nil, "bad header: fkey"
				end
				local fk = { parent = unesc(words[2]), cols = fromCommas(words[3]) }
				local i = 4
				while words[i] do
					local w, after = words[i], words[i + 1]
					if w == "to" and after then
						fk.to = fromCommas(after)
						if #fk.to ~= #fk.cols then
							return nil, "bad header: fkey"
						end
						i += 1
					elseif w == "pk" then
						fk.pk = true
					elseif w == "table" then
						fk.own = true
					elseif (w == "delete" or w == "update") and after then
						if not ACTIONS[after] then
							return newer(after)
						end
						fk[if w == "delete" then "del" else "upd"] = after
						i += 1
					else
						return newer(w)
					end
					i += 1
				end
				table.insert(schema.fkeys, fk)
			elseif kind == "index" then
				local cs = {}
				for j = 4, #words do
					table.insert(cs, unesc(words[j]))
				end
				table.insert(
					schema.indexes,
					{ name = unesc(words[2] or ""), unique = words[3] == "1", cols = cs }
				)
			elseif strict then
				return newer(kind)
			end
		end
		if #schema.cols == 0 then
			return nil, "bad header: no columns"
		end
		return unesc(name), tonumber(writes), rest, schema, packed, seq
	end

	function Tbl:applySchema(name: string, schema)
		if #schema.cols > LIMITS.columns then
			return false,
				string.format(
					"table too large: it has %d columns, the most is %d",
					#schema.cols,
					LIMITS.columns
				)
		end
		self.name = name
		self.cols, self.colIdx, self.pkCol = {}, {}, nil
		for i, c in schema.cols do
			local col = {
				name = c.name,
				type = c.type,
				notnull = c.notnull,
				unique = c.unique,
				default = c.default,
				defaultSql = c.defaultSql,
			}
			self.cols[i] = col
			self.colIdx[string.lower(c.name)] = i
			if c.pk and c.type == INT then
				self.pkCol = i
				self.autoinc = c.autoinc == true
			end
		end
		self.uniques = schema.uniques
		self.userIndexes = schema.indexes
		self.pkNames = schema.pkNames
		self.checks = schema.checks or {}
		self.fkeys = schema.fkeys or {}
		if #self.fkeys > LIMITS.foreignKeys then
			return false,
				string.format(
					"table too large: it has %d foreign keys, the most is %d",
					#self.fkeys,
					LIMITS.foreignKeys
				)
		end
		for _, list in { self.uniques, self.userIndexes, self.fkeys, { self.pkNames } } do
			for _, key in list do
				if #(key.cols or key) > LIMITS.columns then
					return false, "bad header: too many columns in a key"
				end
			end
		end
		for _, fk in self.fkeys do
			for _, n in fk.cols do
				if not self.colIdx[string.lower(n)] then
					return false, "bad header: foreign key on unknown column " .. n
				end
			end
		end
		for _, n in self.pkNames or {} do
			if not self.colIdx[string.lower(n)] then
				return false, "bad header: primary key on unknown column " .. n
			end
		end
		for _, c in self.checks do
			if c.col ~= 0 and not self.cols[c.col] then
				return false, "bad header: check of unknown column " .. tostring(c.col)
			end
		end
		for _, u in self.uniques do
			for _, n in u do
				if not self.colIdx[string.lower(n)] then
					return false, "bad header: unique on unknown column " .. n
				end
			end
		end
		for _, ix in self.userIndexes do
			for _, n in ix.cols do
				if not self.colIdx[string.lower(n)] then
					return false, "bad header: index on unknown column " .. n
				end
			end
		end
		self:buildIndexes()
		if self:countedIndexes() > LIMITS.indexes then
			return false,
				string.format(
					"table too large: it has %d indexes, the most is %d",
					self:countedIndexes(),
					LIMITS.indexes
				)
		end
		return true
	end

	-- Pages ---------------------------------------------------------------------------

	function Tbl:encodeRow(rowid: number, vals): string
		local n = #self.cols
		local parts = table.create(n + 1)
		parts[1] = string.format("%d", rowid)
		local pk = self.pkCol
		for i = 1, n do
			parts[i + 1] = if i == pk then "" else encodeValue(vals[i])
		end
		return table.concat(parts, ",")
	end

	function Tbl:decodeRow(line: string)
		local f = string.split(line, ",")
		local rowid = tonumber(f[1])
		if not rowid or rowid ~= math.floor(rowid) or math.abs(rowid) > MAX_ROWID then
			return nil, "bad row id"
		end
		local cols = self.cols
		local n = #cols
		local pk = self.pkCol
		local vals = table.create(n)
		for i = 1, n do
			local s = f[i + 1]
			if i == pk then
				vals[i] = toInt(rowid)
			elseif s == nil then
				local d = cols[i].default
				vals[i] = if d == nil then NULL else d
			else
				local v = decodeValue(s)
				if v == nil then
					return nil, "bad value in column " .. cols[i].name
				end
				vals[i] = v
			end
		end
		if #f > n + 1 then
			return nil, "more values than columns"
		end
		return rowid, vals
	end

	-- A page's rows, and the lines it holds that can't be read: those are skipped and counted,
	-- and kept as they are when the page is written again. A compressed page that can't be
	-- decompressed is kept as it is too, and never gets new rows. Returns the bytes of its
	-- text, or nil, reading nothing, when that is more than budget.
	function Tbl:loadPage(key: number, text: string, budget: number): number?
		local packed = false
		if isPacked(text) then
			local plain, why = unpackPage(text)
			if not plain then
				self.pages[key] = { ids = {}, bytes = #text + 1, bad = { text }, stuck = true }
				if key > self.maxPage then
					self.maxPage = key
				end
				self:noteCorrupt(string.format("page %d: %s", key, tostring(why)))
				return #text
			end
			text, packed = plain, true
		end
		if #text > budget then
			return nil
		end
		-- unchecked: a compressed page can hide text its storage can't keep (see storePage)
		local page = { ids = {}, bytes = 0, bad = {}, packed = packed, unchecked = packed or nil }
		self.pages[key] = page
		if key > self.maxPage then
			self.maxPage = key
		end
		for line in string.gmatch(text, "[^\n]+") do
			local why
			local rowid, vals = self:decodeRow(line)
			if not rowid then
				why = vals
			elseif self.rows[rowid] then
				why = string.format("row %d appears twice", rowid)
				self.twice = true
			else
				local clash = self:conflict(rowid, vals, nil)
				if clash then
					why = string.format("row %d: %s", rowid, clash)
				end
			end
			if why then
				table.insert(page.bad, line)
				self:noteCorrupt(string.format("page %d: %s", key, why))
			else
				self:addRow(rowid, vals)
				self.rowText[rowid] = line
				self.pageOf[rowid] = key
				page.ids[rowid] = true
			end
			page.bytes += #line + 1
		end
		return #text
	end

	-- The bytes a page's text takes once decompressed.
	local function pageRaw(page): number
		if page.stuck then
			return page.bytes - 1
		end
		return math.max(page.bytes - 1, 0)
	end

	-- The bytes entry k counts (see sizeBytes).
	local function entryBytes(self, k): number
		local v = self.entries[k]
		if v == nil then
			return 0
		end
		local p = self.pages[k]
		return if p and p.packed then math.max(pageRaw(p), #v) else #v
	end

	-- The bytes the table counts against MAX_TABLE_BYTES: every entry as stored, and each
	-- compressed page as its text once decompressed. Counted once after each read, then kept
	-- up to date as writes change entries (see noteEntry).
	function Tbl:sizeBytes(): number
		local total = self.sizeTotal
		if total then
			return total
		end
		return self:countBytes()
	end

	-- sizeBytes counted from every entry.
	function Tbl:countBytes(): number
		local bytes, sizes = 0, {}
		for k in self.entries do
			local n = entryBytes(self, k)
			sizes[k] = n
			bytes += n
		end
		self.sizeTotal, self.entrySizes = bytes, sizes
		return bytes
	end

	-- After a write changed entry k (or its page) in place: keeps sizeBytes up to date.
	function Tbl:noteEntry(k: number)
		local total = self.sizeTotal
		if not total then
			return
		end
		local sizes = self.entrySizes
		local n = entryBytes(self, k)
		self.sizeTotal = total + n - (sizes[k] or 0)
		sizes[k] = if self.entries[k] ~= nil then n else nil
	end

	local TOO_LARGE_RAW = "table too large: its pages hold more than %d bytes once decompressed"

	-- A table whose pages decompress to more than it may hold reads as bad, and stays so
	-- without being decoded again until its storage changes.
	function Tbl:tooLargeRaw(snap)
		self:reset()
		self:noteHeader(snap[0], false)
		self.status = "bad"
		self.error = string.format(TOO_LARGE_RAW, MAX_TABLE_BYTES)
		self.tooLarge = snap
	end

	function Tbl:dropPage(key: number)
		local page = self.pages[key]
		if not page then
			return
		end
		for rowid in page.ids do
			if self.pageOf[rowid] == key then
				self:removeRow(rowid)
				self.rowText[rowid] = nil
				self.pageOf[rowid] = nil
			end
		end
		self.corrupt -= #page.bad
		self.pages[key] = nil
	end

	local function isPageKey(k): boolean
		return type(k) == "number" and k >= 1 and k < EXACT_KEYS and k == math.floor(k)
	end

	-- Reads the storage again when it changed since we last saw it. Decoding stops at the
	-- running statement's time limit, or after maxMs (Database.defaults.maxReadTime) outside a
	-- statement, with the table "loading"; the next read goes on where this one stopped.
	function Tbl:sync(maxMs: number?)
		local ck = run.clock
		local deadline = if ck
			then ck.deadline
			else os.clock() + (maxMs or defaults.maxReadTime) / 1000
		self:syncNow(deadline)
		self.synced = true
	end

	-- A read that changed more pages than this decodes the whole table again.
	Tbl.INCREMENTAL_PAGES = 8

	local function sameEntries(a, b): boolean
		local n = 0
		for k, v in a do
			if b[k] ~= v then
				return false
			end
			n += 1
		end
		for _ in b do
			n -= 1
		end
		return n == 0
	end

	function Tbl:syncNow(deadline: number)
		local storage = self.storage
		local seen = self.seenToken
		if
			seen ~= nil
			and self.status == "ok"
			and storage.current
			and storage:current() == seen
		then
			return
		end
		self.seenToken = nil
		local snap, err, header = readEntries(storage)
		local token = if snap and storage.current then storage:current() else nil
		self:syncFrom(snap, err, deadline, header)
		if self.status == "ok" then
			self.seenToken = token
		end
	end

	-- Reads only the pages that changed: drops every page that changed or went, then reads the
	-- changed ones, so a row that moved between pages never meets its stale copy. Returns false
	-- when a row turned up twice, for a whole read instead.
	function Tbl:readChanged(snap, header, name, writes, packed, seq): boolean
		self.twice, self.mixed = false, true
		local entries = self.entries
		local changed = {}
		for k, v in snap do
			if k ~= 0 and entries[k] ~= v then
				changed[k] = v
				if isPageKey(k) then
					self:dropPage(k)
				elseif entries[k] == nil then
					self.badKeys += 1
					self:noteCorrupt("bad page key " .. tostring(k))
				end
			end
		end
		for k in entries do
			if snap[k] == nil and k ~= 0 then
				if isPageKey(k) then
					self:dropPage(k)
				else
					self.badKeys -= 1
					self.corrupt -= 1
				end
			end
		end
		local raw = #header
		for _, p in self.pages do
			raw += pageRaw(p)
		end
		for k, v in changed do
			if isPageKey(k) then
				local n = self:loadPage(k, v, MAX_TABLE_BYTES - raw)
				if not n then
					self:tooLargeRaw(snap)
					return true
				end
				raw += n
			end
		end
		if self.twice then
			return false
		end
		self.name, self.writes, self.packed, self.seq = name, writes, packed, seq or 0
		self:noteName(name)
		self.entries = snap
		self.sizeTotal, self.entrySizes = nil, nil
		self.openPage = nil
		self:checkRows(snap)
		return true
	end

	-- After a read gave the table this name: the databases look again for the first table of
	-- each name when it is another than before.
	function Tbl:noteName(name: string)
		if self.nameSeen ~= name then
			self.nameSeen = name
			P.nameRead()
		end
	end

	-- Forgets a table that can't be read, but for its name and foreign keys: as header, what
	-- could still be read of it, has them, or as they were when it is no header, so that a
	-- change of a table they point at fails and doesn't pass its rows by. vague is as in
	-- headerRefs.
	function Tbl:headless(header: string?, vague: boolean)
		local name, refs = self.name or self.headName, self.refs
		if not name and self.known then
			name, refs = self.known.name, self.known.refs
		end
		if self.status ~= "bad" then
			self:reset()
		end
		self:noteHeader(header, vague)
		if name and not self.headName then
			self.headName, self.refs = name, refs or false
		end
	end

	-- header is what could still be read of a storage that gives no snap.
	function Tbl:syncFrom(snap, err, deadline: number, header: string?)
		if not snap then
			self:headless(header, false)
			self.status, self.error = "bad", err
			return
		end
		if self.loading then
			if sameEntries(snap, self.loading.snap) then
				self:continueLoad(deadline)
				return
			end
			-- changed while it was being read: read it anew
			self:forget()
		end
		if self.tooLarge then
			if self.status == "bad" and sameEntries(snap, self.tooLarge) then
				return
			end
			self.tooLarge = nil
		end
		local pageCount, bytes = -1, 0
		for _, v in snap do
			pageCount += 1
			if type(v) == "string" then
				bytes += #v
			end
		end
		if pageCount > MAX_TABLE_PAGES or bytes > MAX_TABLE_BYTES then
			self:headless(snap[0], false)
			self.status = "bad"
			self.error = if pageCount > MAX_TABLE_PAGES
				then string.format(
					"table too large: its storage holds %d pages, the most is %d",
					pageCount,
					MAX_TABLE_PAGES
				)
				else string.format(
					"table too large: its storage holds %d bytes, the most is %d",
					bytes,
					MAX_TABLE_BYTES
				)
			return
		end
		header = snap[0]
		if header == nil then
			if next(snap) == nil then
				if self.status ~= "empty" then
					self:reset()
					self.status, self.error = "empty", nil
				end
				self.refs, self.headName, self.known, self.nameSeen = false, nil, nil, nil
				return
			end
			self:headless(nil, false)
			self.status, self.error = "bad", "not a database table: it has no header"
			return
		end
		local entries = self.entries
		if self.status == "ok" then
			local same, n = true, 0
			for k, v in snap do
				n += 1
				if entries[k] ~= v then
					same = false
					break
				end
			end
			if same then
				local m = 0
				for _ in entries do
					m += 1
				end
				if m == n then
					return
				end
			end
		end
		local name, writes, schemaText, schema, packed, seq = parseHeader(header)
		if not name then
			self:headless(header, true)
			self.status, self.error = "bad", writes
			-- the third result, when the header can't be read
			self.badName = schemaText
			return
		end
		if not packApi then
			local needs = packed
			if not needs then
				for k, v in snap do
					if k ~= 0 and type(v) == "string" and isPacked(v) then
						needs = true
						break
					end
				end
			end
			if needs then
				if self.status ~= "bad" then
					self:reset()
				end
				self.status = "bad"
				self.error = string.format(
					"table %s has compressed pages, which need the lib_pack mod",
					name
				)
				self.badName = name
				self:noteHeader(header, false)
				return
			end
		end
		self.version += 1
		local changedPages = 0
		if self.status == "ok" and schemaText == self.schemaText then
			for k, v in snap do
				if k ~= 0 and entries[k] ~= v then
					changedPages += 1
				end
			end
			for k in entries do
				if snap[k] == nil then
					changedPages += 1
				end
			end
		end
		-- a row id on two pages is read from the page with the lower key, as a whole read does
		-- it, so a table with unreadable rows, or one where a row turns up twice, is read whole
		if
			self.status == "ok"
			and schemaText == self.schemaText
			and changedPages <= Tbl.INCREMENTAL_PAGES
			and self.corrupt == 0
			and self:readChanged(snap, header, name, writes, packed, seq)
		then
			return
		end
		self:reset()
		local ok, why = self:applySchema(name, schema)
		if not ok then
			self.status, self.error = "bad", why
			self:noteHeader(header, true)
			return
		end
		self.schemaText, self.writes, self.packed, self.seq = schemaText, writes, packed, seq or 0
		self.known = nil
		self:noteName(name)
		local keys = {}
		for k in snap do
			if k ~= 0 then
				if not isPageKey(k) then
					self.badKeys += 1
					self:noteCorrupt("bad page key " .. tostring(k))
				else
					table.insert(keys, k)
				end
			end
		end
		-- in key order, so rows written in order stay in order
		table.sort(keys)
		self.loading = { snap = snap, keys = keys, pos = 1, raw = #header }
		self.status = "loading"
		self:continueLoad(deadline)
	end

	-- Decodes pages of a table being read until the deadline, at least one each time.
	function Tbl:continueLoad(deadline: number)
		local job = self.loading
		local keys, snap = job.keys, job.snap
		local i, raw = job.pos, job.raw
		while i <= #keys and self.count <= MAX_TABLE_ROWS do
			local k = keys[i]
			local n = self:loadPage(k, snap[k], MAX_TABLE_BYTES - raw)
			if not n then
				self:tooLargeRaw(snap)
				return
			end
			raw += n
			i += 1
			if i <= #keys and os.clock() > deadline then
				job.pos, job.raw = i, raw
				self.error =
					string.format("the table is being read: %d of %d pages so far", i - 1, #keys)
				return
			end
		end
		self.loading = nil
		self.entries = snap
		self.sizeTotal, self.entrySizes = nil, nil
		self.status, self.error = "ok", nil
		self:checkRows(snap)
	end

	-- After a read: a table with more rows than it may hold reads as bad, and stays so without
	-- being decoded again until its storage changes.
	function Tbl:checkRows(snap)
		if self.count > MAX_TABLE_ROWS then
			self:reset()
			self.status = "bad"
			self:noteHeader(snap[0], false)
			self.error =
				string.format("table too large: it holds more than %d rows", MAX_TABLE_ROWS)
			self.tooLarge = snap
		end
	end

	-- A page with room for bytes more: the open page or the last one while they hold less than
	-- PAGE_TARGET, else a new one; once the storage holds as many pages as it may, any page
	-- with room, up to PAGE_TARGET and then up to PAGE_LIMIT.
	function Tbl:pickPage(bytes: number): number
		local pages = self.pages
		local k = self.openPage
		local open = k and pages[k]
		if open and not open.stuck and not open.asIs and open.bytes + bytes <= PAGE_TARGET then
			return k
		end
		-- the last page if it has room, else a new one
		local last = pages[self.maxPage]
		if last and not last.stuck and not last.asIs and last.bytes + bytes <= PAGE_TARGET then
			self.openPage = self.maxPage
			return self.maxPage
		end
		local fixed = self.storage.maxPages
		local most = fixed or MAX_TABLE_PAGES
		local used = self.badKeys
		for _ in pages do
			used += 1
		end
		if used >= most then
			-- full: any page with room
			for _, limit in { PAGE_TARGET, PAGE_LIMIT } do
				for key, page in pages do
					if not page.stuck and not page.asIs and page.bytes + bytes <= limit then
						self.openPage = key
						return key
					end
				end
			end
			fail("table too large: table %s has %d pages, the most is %d", self.name, used, most)
		end
		local key = self.maxPage + 1
		if key > most then
			-- past the most pages a storage holds (a storage with a fixed set of pages, or a Map
			-- Var whose keys went up as pages emptied and new ones came): the first one free,
			-- so keys stay small and exact
			key = 0
			for i = 1, most do
				if pages[i] == nil and self.entries[i] == nil then
					key = i
					break
				end
			end
			if key == 0 then
				fail(
					"table too large: table %s has %d pages, the most is %d",
					self.name,
					used,
					most
				)
			end
		else
			self.maxPage = key
		end
		pages[key] = { ids = {}, bytes = 0, bad = {} }
		self.openPage = key
		return key
	end

	-- The form a write gives pages: compressed when the storage asks for it (wantPack true),
	-- plain when it asks not to (false), else as the table is.
	function Tbl:pageForm(): boolean
		local want = self.wantPack
		if want == nil then
			return self.packed
		end
		return want
	end

	-- Takes the form the storage asks for: a table that starts to compress says so in its
	-- header at once, and one that stops keeps saying so until no compressed page is left
	-- (see convertPages).
	function Tbl:switchPack()
		local form = self:pageForm()
		if form == self.packed then
			return
		end
		if form and not packApi then
			fail(NEED_PACK)
		end
		self.mixed = true
		if form then
			self.packed = true
		end
	end

	-- Puts the text of page k in entries, compressed when compress is set and it makes the
	-- page shorter, and drops a page left with no rows. Each page takes a millisecond or two
	-- to compress. A page that holds text its storage can't keep plain and doesn't fit in a
	-- page compressed fails the write, or with asIs stays as it is and gives false.
	function Tbl:storePage(k: number, page, compress: boolean, asIs: boolean?): boolean
		local ids = {}
		for id in page.ids do
			table.insert(ids, id)
		end
		if #ids == 0 and #page.bad == 0 then
			self.entries[k] = nil
			self.pages[k] = nil
			if self.openPage == k then
				self.openPage = nil
			end
			self:noteEntry(k)
			return true
		end
		table.sort(ids)
		local rowText = self.rowText
		local lines = table.create(#ids + #page.bad)
		for i, id in ids do
			lines[i] = rowText[id]
		end
		for _, line in page.bad do
			table.insert(lines, line)
		end
		local plain = table.concat(lines, "\n")
		local text, packed = plain, false
		if compress then
			text, packed = packPage(plain)
		end
		-- compression doesn't shorten it: kept plain, and not tried again
		page.tried = compress and not packed
		page.keep, page.asIs = nil, nil
		-- a page read compressed holds rows no write here checked, which can hold text the
		-- storage can't keep (compression hides it): such a page stays compressed until
		-- that text is gone, and the table with it
		if not packed and page.unchecked and self.storage.fieldText then
			if fieldText(plain) then
				page.unchecked = nil
			else
				local z = keepPacked(plain)
				page.keep, page.tried = true, false
				self.packed = true
				if not z then
					if asIs then
						-- kept byte for byte as it was, and the table compressed with it; new
						-- rows go to other pages
						page.asIs = true
						return false
					end
					fail(NOT_FIELD_TEXT, "table " .. tostring(self.name), "a page")
				end
				text, packed = z, true
			end
		end
		self.entries[k], page.packed = text, packed
		self:noteEntry(k)
		return true
	end

	-- Puts the text of each dirty page (key 0 aside) in entries, in the form the table
	-- writes, and drops the pages left with no rows. Past the statement's deadline the rest
	-- go plain, which a compressed table also holds, and are compressed by later writes.
	function Tbl:storeDirty(dirty)
		local pages = self.pages
		local form = self:pageForm()
		local ck = run.clock
		local deadline = if ck then ck.deadline else math.huge
		for k in dirty do
			local page = k ~= 0 and pages[k]
			if page and not page.stuck then
				local compress = form and os.clock() <= deadline
				if form and not compress then
					self.mixed = true
				end
				self:storePage(k, page, compress)
			end
		end
		self:convertPages(dirty, form, deadline)
	end

	-- Rewrites the pages a write left in the other form for up to CONVERT_SECONDS of the
	-- statement's time, so a table switches over as many writes as it takes and a write
	-- costs about the same however large the table. Once none is left, a table that stopped
	-- compressing has a plain header again.
	local CONVERT_SECONDS = 0.004

	function Tbl:convertPages(dirty, form: boolean, deadline: number)
		if not self.mixed then
			return
		end
		deadline = math.min(deadline, os.clock() + CONVERT_SECONDS)
		for k, page in self.pages do
			if
				not page.stuck
				and not dirty[k]
				and page.packed ~= form
				and not (form and page.tried)
				and not page.keep
			then
				if os.clock() > deadline then
					return
				end
				-- a page that can't take the other form stays as it is (see storePage)
				if self:storePage(k, page, form, true) then
					dirty[k] = true
				end
			end
		end
		self.mixed = false
		if not form then
			-- a page kept compressed keeps the table compressed
			local still = false
			for _, page in self.pages do
				if page.keep and page.packed then
					still = true
					break
				end
			end
			self.packed = still
		end
	end

	-- Writes what a statement changed: texts are the new row lines (false for deleted rows).
	function Tbl:writePages(texts)
		self:applyWrite(self:planWrite(texts))
	end

	-- The first half of writePages: puts texts in the pages and checks everything the write
	-- itself would check (the table's limits, the pages its storage holds, and that the
	-- storage still exists), writing nothing. Returns the dirty entries for applyWrite. What
	-- was read is changed, so a caller that writes nothing after it forgets the table.
	function Tbl:planWrite(texts)
		-- the game's storages hold only text a string field takes
		local checkText = self.storage.fieldText
		local dirty = {}
		local pages, pageOf, rowText = self.pages, self.pageOf, self.rowText
		for rowid, text in texts do
			local old = pageOf[rowid]
			if text == false then
				if old then
					pages[old].ids[rowid] = nil
					pages[old].bytes -= #rowText[rowid] + 1
					dirty[old] = true
				end
				pageOf[rowid], rowText[rowid] = nil, nil
			elseif old then
				if rowText[rowid] ~= text then
					if checkText and not fieldText(text) then
						fail(NOT_FIELD_TEXT, "table " .. tostring(self.name), "a row")
					end
					local p = pages[old]
					p.bytes += #text - #rowText[rowid]
					rowText[rowid] = text
					dirty[old] = true
					if p.bytes > PAGE_LIMIT then
						p.ids[rowid] = nil
						p.bytes -= #text + 1
						local k = self:pickPage(#text + 1)
						pages[k].ids[rowid] = true
						pages[k].bytes += #text + 1
						pageOf[rowid] = k
						dirty[k] = true
					end
				end
			else
				if checkText and not fieldText(text) then
					fail(NOT_FIELD_TEXT, "table " .. tostring(self.name), "a row")
				end
				local k = self:pickPage(#text + 1)
				pages[k].ids[rowid] = true
				pages[k].bytes += #text + 1
				pageOf[rowid], rowText[rowid] = k, text
				dirty[k] = true
			end
		end
		local entries = self.entries
		self:switchPack()
		self:storeDirty(dirty)
		self.writes += 1
		self.version += 1
		entries[0] = self:headerText()
		self:noteEntry(0)
		dirty[0] = true
		if self.count > MAX_TABLE_ROWS then
			fail(
				"table too large: table %s would hold %d rows, the most is %d",
				self.name,
				self.count,
				MAX_TABLE_ROWS
			)
		end
		local bytes = self:sizeBytes()
		if bytes > MAX_TABLE_BYTES then
			fail(
				"table too large: table %s would take %d bytes, the most is %d",
				self.name,
				bytes,
				MAX_TABLE_BYTES
			)
		end
		local storage = self.storage
		if storage.present and not storage:present() then
			fail("could not write the table: the storage of table %s is gone", self.name)
		end
		if storage.check then
			storage:check(entries, dirty)
		end
		return dirty
	end

	-- The second half of writePages: writes the entries planWrite made.
	function Tbl:applyWrite(dirty)
		writeEntries(self.storage, self.entries, dirty)
		self:noteWritten()
	end

	-- After a write of entries: the storage holds them.
	function Tbl:noteWritten()
		local storage = self.storage
		self.seenToken = if storage.current then storage:current() else nil
	end

	-- Writes tables whose entries are made: writes is a list of { table, its dirty entries, its
	-- entries as they were before }. When a storage refuses its write, the tables written so
	-- far and that one get their old entries back, and all of them are forgotten, so that the
	-- next statement reads the storages as they are. The last can be nil for one table alone,
	-- which is then left as its storage took it.
	local function writeTables(writes)
		for i, w in writes do
			local tbl = w[1]
			local ok, err = pcall(writeEntries, tbl.storage, tbl.entries, w[2])
			if not ok then
				local kept = nil
				for j = i, 1, -1 do
					local old = writes[j]
					if old[3] and not pcall(writeEntries, old[1].storage, old[3], old[2]) then
						kept = old[1].name or "?"
					end
				end
				for _, old in writes do
					old[1]:forget()
				end
				if kept then
					fail(
						"%s\nand table %s couldn't be put back as it was",
						if type(err) == "table" and err.dbError then err.dbError else tostring(err),
						kept
					)
				end
				error(err, 0)
			end
			tbl:noteWritten()
		end
	end

	-- After a schema change: puts the new header in entries, and returns the dirty ones.
	function Tbl:planSchema()
		self.schemaText = self:schemaLines()
		self.writes += 1
		self.version += 1
		local dirty = { [0] = true }
		self:switchPack()
		self:storeDirty(dirty)
		self.entries[0] = self:headerText()
		self:noteEntry(0)
		return dirty
	end

	-- Writes the header after a schema change. If the storage can't take it, what was read is
	-- forgotten, so the next statement reads the storage as it is.
	function Tbl:writeSchema()
		writeTables({ { self, self:change(function()
			return self:planSchema()
		end) } })
	end

	-- Runs f, a change to the schemas of tables, and writes the header of each: all of them, or
	-- none when f raises or one can't be written.
	local function changeSchemas(tables, f)
		local writes = {}
		for i, tbl in tables do
			writes[i] = { tbl, false, table.clone(tbl.entries) }
		end
		local ok, err = pcall(function()
			f()
			for i, tbl in tables do
				local dirty = tbl:planSchema()
				local storage = tbl.storage
				if storage.present and not storage:present() then
					fail("could not write the table: the storage of table %s is gone", tbl.name)
				end
				if storage.check then
					storage:check(tbl.entries, dirty)
				end
				writes[i][2] = dirty
			end
		end)
		if not ok then
			for _, tbl in tables do
				tbl:forget()
			end
			error(err, 0)
		end
		writeTables(writes)
	end

	-- What writeTables takes to empty the table's storage; cleared comes after it.
	function Tbl:planClear()
		local before, dirty = self.entries, {}
		for k in before do
			dirty[k] = true
		end
		self.entries = {}
		return { self, dirty, before }
	end

	function Tbl:cleared()
		self:reset()
		self.status, self.refs = "empty", false
	end

	-- Whether testing the table's CHECK constraints can call regex.
	function Tbl:checksUseRegex(): boolean
		for _, c in self.checks do
			local uses = c.regex
			if uses == nil then
				uses = string.find(c.sql, "[Rr][Ee][Gg][Ee][Xx][Pp]") ~= nil
				c.regex = uses
			end
			if uses then
				return true
			end
		end
		return false
	end

	Tbl.TOO_MANY_INDEXES =
		"too many indexes on %s: the most is %d,\nUNIQUE and PRIMARY KEY constraints included"

	-- Runs f, a change to what was read of the table; if it raises (at the time limit, say),
	-- what was read is forgotten, so the next statement reads the storage as it is.
	function Tbl:change(f)
		local ok, res = pcall(f)
		if not ok then
			self:forget()
			error(res, 0)
		end
		return res
	end

	-- A table read only in part (its decoding stopped at the running statement's time limit)
	-- stops the statement; outside a statement it is left out.
	function Tbl:usable(): boolean
		if self.status == "loading" then
			local ck = run.clock
			if ck then
				overTime(ck)
			end
			return false
		end
		return self.status == "ok"
	end

	function Tbl:named(): boolean
		return (self.status == "ok" or self.status == "loading") and self.name ~= nil
	end

	return {
		changeSchemas = changeSchemas,
		chargeKeys = chargeKeys,
		indexKey = indexKey,
		indexOn = indexOn,
		mapStorage = mapStorage,
		memoryStorage = memoryStorage,
		newState = newState,
		pageStorage = pageStorage,
		setPack = setPack,
		normKey = normKey,
		-- lib_pack's API, or nil, and the way to call it, for compress() and uncompress()
		packApi = function()
			return packApi
		end,
		packCall = packCall,
		ROWID_NAMES = ROWID_NAMES,
		STATE_FIELD = STATE_FIELD,
		STATES = STATES,
		Tbl = Tbl,
		writeTables = writeTables,
	}
end

return M
