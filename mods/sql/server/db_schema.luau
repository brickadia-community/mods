--!nonstrict
-- CREATE TABLE, CREATE INDEX, DROP, and ALTER TABLE, and filling new indexes.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local NULL, fail, failAt, LIMITS, run = P.NULL, P.fail, P.failAt, P.LIMITS, P.run
	local PAGE_LIMIT = P.PAGE_LIMIT
	local V = P.values
	local charge, convert, INT = V.charge, V.convert, V.INT
	local KIND_TYPE, kindOf = V.KIND_TYPE, V.kindOf
	local store, tick = V.store, V.tick
	local St = P.storage
	local chargeKeys, indexKey, Tbl = St.chargeKeys, St.indexKey, St.Tbl
	local dropTable, evalConst, selectForTable =
		P.exec.dropTable, P.exec.evalConst, P.exec.selectForTable
	local brokenCheck, checkExpr, compileCheck, prepareChecks =
		P.exec.brokenCheck, P.exec.checkExpr, P.exec.compileCheck, P.exec.prepareChecks
	local changeSchemas = St.changeSchemas
	local childrenOf, parentsOf, settle = P.keys.childrenOf, P.keys.parentsOf, P.keys.settle
	local columnRefs, plainName = P.parser.columnRefs, P.parser.plainName

	local AUTOINCREMENT_ONLY = "AUTOINCREMENT is only allowed on an INTEGER PRIMARY KEY"
	local VOLATILE = P.functions.VOLATILE

	-- Whether expression n calls a function that can give another value each time, such as
	-- uuid7() or datetime('now'): a default like that is worked out for each row it fills.
	local function callsVolatile(n): boolean
		if type(n) ~= "table" then
			return false
		end
		if n.k == "call" then
			local vol = VOLATILE[n.name]
			if vol == true or (vol and vol(n)) then
				return true
			end
		end
		for key, v in n do
			if type(v) == "table" and key ~= "s" and key ~= "e" and callsVolatile(v) then
				return true
			end
		end
		return false
	end

	-- Whether a default is a value as written: a literal, with signs, parentheses, and CASTs
	-- around it.
	local function plainValue(n): boolean
		local k = n.k
		if k == "lit" then
			return true
		elseif k == "paren" or k == "cast" or (k == "un" and (n.op == "-" or n.op == "+")) then
			return plainValue(n.a)
		end
		return false
	end

	-- The default of column definition c of table tblName: its value in the column's type,
	-- and for one that can change, such as (uuid7()), its text, worked out again for each row.
	local function defaultFor(c, tblName: string)
		local v = if c.defaultExpr then evalConst(c.defaultExpr, nil) else c.default
		if v ~= NULL then
			local cv = convert(c.type, v)
			if cv == nil then
				fail(
					"cannot store %s value in %s column %s.%s",
					KIND_TYPE[kindOf(v)] or "?",
					c.type,
					tblName,
					c.name
				)
			end
			v = cv
		end
		local sql = if c.defaultExpr and callsVolatile(c.defaultExpr) then c.defaultText else nil
		return v, sql
	end

	-- CHECK constraints --------------------------------------------------------------------

	-- Fails when one of checks (a statement's, from the parser) can't be a constraint of a table
	-- of this name and these columns.
	local function validateChecks(name: string, cols, checks)
		if #checks == 0 then
			return
		end
		local colIdx = {}
		for i, c in cols do
			colIdx[string.lower(c.name)] = i
		end
		local tbl = { name = name, cols = cols, colIdx = colIdx }
		for _, c in checks do
			compileCheck(tbl, c.e, run.clock)
		end
	end

	-- Constraint c as a table keeps it, for column col (0 for the table's own), with none of
	-- what was worked out from it for the columns the table had.
	local function newCheck(c, col: number, sql: string?)
		return { name = c.name, col = col, sql = sql or c.sql }
	end

	local function quoted(name: string): string
		return '"' .. string.gsub(name, '"', '""') .. '"'
	end

	-- The table's CHECK constraints with new text for some of the names in them, as SQLite
	-- rewrites them: edit(node) gives where a column's node has the name to replace (its first
	-- and last byte) or nil, and bare is the new name for the ones written without quotes, nil
	-- to quote each.
	local function rewriteChecks(tbl, name: string, bare: string?, edit)
		local out = {}
		for i, c in tbl.checks do
			local sql = c.sql
			local parts, from = {}, 1
			for _, n in columnRefs(checkExpr(c, run.clock)) do
				local s, e = edit(n)
				if s then
					local new = bare
					if not new or not string.find(sql, "^[%w_\128-\255]", s) then
						new = quoted(name)
						if string.sub(sql, e + 1, e + 1) == '"' then
							new ..= " "
						end
					end
					table.insert(parts, string.sub(sql, from, s - 1))
					table.insert(parts, new)
					from = e + 1
				end
			end
			table.insert(parts, string.sub(sql, from))
			out[i] = newCheck(c, c.col, table.concat(parts))
		end
		return out
	end

	-- Foreign keys ---------------------------------------------------------------------------

	-- Foreign key fk (a statement's, from the parser) of columns cols as a table keeps it; own is
	-- whether it is a FOREIGN KEY of the table, not a column's REFERENCES.
	local function newKey(fk, cols, own: boolean)
		return {
			parent = fk.parent,
			cols = table.clone(cols),
			to = if fk.to then table.clone(fk.to) else nil,
			pk = fk.to == nil,
			own = own,
			del = fk.del,
			upd = fk.upd,
		}
	end

	local function countKeys(name: string, fkeys)
		if #fkeys > LIMITS.foreignKeys then
			fail("too many foreign keys on %s: the most is %d", name, LIMITS.foreignKeys)
		end
	end

	-- The list fkeys, with those that point at the table of lowercase name lparent changed by
	-- edit, each a copy.
	local function editKeys(fkeys, lparent: string, edit)
		local out = {}
		for i, fk in fkeys do
			if string.lower(fk.parent) == lparent then
				fk = table.clone(fk)
				edit(fk)
			end
			out[i] = fk
		end
		return out
	end

	-- Schema statements --------------------------------------------------------------------

	local findIndex

	-- The empty storage a new table of this name goes in.
	local function emptySlotFor(db, name: string)
		local tbl = db:emptySlot(name)
		if not tbl then
			fail(
				"no empty storage for table %s:\nwire a SQL Table gate named %s to an empty Map "
					.. "Var or SQL Table Storage brick",
				name,
				name
			)
		end
		return tbl
	end

	-- CREATE TABLE ... AS: a table of the SELECT's columns, with no constraints, and its rows,
	-- written in one go, so that a statement that fails leaves no table.
	local function createAs(db, st, ctx, maxWrite: number)
		local names, types, rows = selectForTable(db, st.as, ctx, maxWrite)
		if #names > LIMITS.columns then
			fail("too many columns on %s: the most is %d", st.name, LIMITS.columns)
		end
		for _, n in names do
			if n == "" then
				fail("a column name can't be empty")
			end
		end
		local tbl = emptySlotFor(db, st.name)
		local schema = { cols = {}, uniques = {}, indexes = {} }
		for i, n in names do
			schema.cols[i] = { name = n, type = types[i] }
		end
		local ck = run.clock
		tbl:change(function()
			tbl:reset()
			local ok, why = tbl:applySchema(st.name, schema)
			if not ok then
				fail("%s", why)
			end
			tbl.status = "ok"
			local texts = {}
			for i, r in rows do
				if ck then
					tick(ck)
				end
				local vals = table.create(#names)
				for j, col in tbl.cols do
					local v = r[j]
					vals[j] = if v == NULL then NULL else store(tbl, col, v)
				end
				tbl:addRow(i, vals)
				local text = tbl:encodeRow(i, vals)
				charge(#text)
				if #text > PAGE_LIMIT - 1 then
					fail("row too large: %d bytes, the most is %d", #text, PAGE_LIMIT - 1)
				end
				texts[i] = text
			end
			tbl.schemaText = tbl:schemaLines()
			tbl:writePages(texts)
		end)
		db:forgetNames()
	end

	local function runCreateTable(db, st, ctx, maxWrite: number)
		if st.name == "" then
			fail("a table name can't be empty")
		end
		if st.as then
			if db:findTable(st.name) then
				if st.ifNotExists then
					return
				end
				failAt(st.nameAt, "table %s already exists", st.name)
			end
			createAs(db, st, ctx, maxWrite)
			return
		end
		if #st.cols > LIMITS.columns then
			fail("too many columns on %s: the most is %d", st.name, LIMITS.columns)
		end
		for _, c in st.cols do
			if c.name == "" then
				failAt(c.at, "a column name can't be empty")
			end
		end
		if db:findTable(st.name) then
			if st.ifNotExists then
				return
			end
			failAt(st.nameAt, "table %s already exists", st.name)
		end
		local tbl = emptySlotFor(db, st.name)
		local schema = { cols = {}, uniques = {}, indexes = {}, checks = {}, fkeys = {} }
		local names = {}
		local pkSeen = false
		local checks = {}
		for _, c in st.cols do
			local lname = string.lower(c.name)
			if names[lname] then
				failAt(c.at, "duplicate column name: %s", c.name)
			end
			names[lname] = true
			local col = { name = c.name, type = c.type, notnull = c.notnull, unique = c.unique }
			if c.pk then
				if pkSeen then
					failAt(c.at, "table %s has more than one primary key", st.name)
				end
				pkSeen = true
				if c.type == INT then
					col.pk, col.autoinc = true, c.autoinc
				else
					col.unique, col.notnull = true, true
					schema.pkNames = { c.name }
				end
			end
			if c.hasDefault then
				local v, sql = defaultFor(c, st.name)
				if v ~= NULL then
					col.default = v
				end
				col.defaultSql = sql
			end
			table.insert(schema.cols, col)
			for _, check in c.checks do
				table.insert(checks, check)
				table.insert(schema.checks, newCheck(check, #schema.cols))
			end
			for _, fk in c.fkeys do
				table.insert(schema.fkeys, newKey(fk, { c.name }, false))
			end
		end
		for _, fk in st.fkeys do
			for i, n in fk.cols do
				if not names[string.lower(n)] then
					failAt(fk.colsAt[i], 'unknown column "%s" in foreign key definition', n)
				end
			end
			table.insert(schema.fkeys, newKey(fk, fk.cols, true))
		end
		countKeys(st.name, schema.fkeys)
		for _, check in st.checks do
			table.insert(checks, check)
			table.insert(schema.checks, newCheck(check, 0))
		end
		if st.pk then
			if pkSeen then
				failAt(st.pkAt[1], "table %s has more than one primary key", st.name)
			end
			for i, n in st.pk do
				if not names[string.lower(n)] then
					failAt(st.pkAt[i], "no such column: %s", n)
				end
			end
			local first
			for _, c in schema.cols do
				if string.lower(c.name) == string.lower(st.pk[1]) then
					first = c
				end
			end
			if st.pkAutoinc then
				local def
				for _, c in st.cols do
					if string.lower(c.name) == string.lower(st.pk[1]) then
						def = c
					end
				end
				if #st.pk ~= 1 or not def.integerWord then
					failAt(st.pkAt[1], AUTOINCREMENT_ONLY)
				end
			end
			if #st.pk == 1 and first.type == INT then
				first.pk, first.autoinc = true, st.pkAutoinc
			else
				for _, n in st.pk do
					for _, c in schema.cols do
						if string.lower(c.name) == string.lower(n) then
							c.notnull = true
						end
					end
				end
				schema.pkNames = st.pk
			end
		end
		for i, u in st.uniques do
			for j, n in u do
				if not names[string.lower(n)] then
					failAt(st.uniquesAt[i][j], "no such column: %s", n)
				end
			end
			table.insert(schema.uniques, u)
		end
		if schema.pkNames and schema.pkNames == st.pk then
			table.insert(schema.uniques, st.pkPlace, st.pk)
		end
		local indexes = #schema.uniques
		for _, c in schema.cols do
			if c.unique and not c.pk then
				indexes += 1
			end
		end
		if indexes > LIMITS.indexes then
			fail(Tbl.TOO_MANY_INDEXES, st.name, LIMITS.indexes)
		end
		validateChecks(st.name, schema.cols, checks)
		local parents = parentsOf(db, tbl, st.name, schema.fkeys)
		tbl:change(function()
			tbl:reset()
			local ok, why = tbl:applySchema(st.name, schema)
			if not ok then
				fail("%s", why)
			end
			tbl.status = "ok"
			settle(tbl, tbl.fkeys, parents)
		end)
		tbl:writeSchema()
		db:forgetNames()
	end

	function findIndex(db, name: string)
		local lname = string.lower(name)
		for _, tbl in db:allTables() do
			for i, ix in tbl.userIndexes do
				if string.lower(ix.name) == lname then
					return tbl, i
				end
			end
		end
		return nil
	end

	local function fillIndexes(tbl)
		tbl:buildIndexes()
		local ck = run.clock
		for _, id in tbl:ordered() do
			if ck then
				tick(ck)
			end
			local vals = tbl.rows[id]
			local msg = tbl:conflict(id, vals, id)
			if msg then
				return msg
			end
			tbl:indexAdd(id, vals)
		end
		return nil
	end

	-- Fills the index just added, the last of tbl.indexes but for those of foreign keys, and
	-- keeps the others as they are, so an index costs the same however many the table has.
	-- Returns a constraint error or nil.
	local function fillNewIndex(tbl)
		local old, count = tbl.indexes, tbl:countedIndexes()
		tbl:buildIndexes()
		if tbl:countedIndexes() ~= count + 1 then
			return fillIndexes(tbl)
		end
		for i, new in tbl.indexes do
			if i == count + 1 then
				continue
			end
			local from = if i <= count then old[i] else nil
			if i > count then
				for j = count + 1, #old do
					if table.concat(old[j].cols, ",") == table.concat(new.cols, ",") then
						from = old[j]
					end
				end
			end
			if not from or from.name ~= new.name then
				return fillIndexes(tbl)
			end
			new.map, new.ids, new.sizes = from.map, from.ids, from.sizes
		end
		local ix = tbl.indexes[count + 1]
		local ck = run.clock
		for _, id in tbl:ordered() do
			if ck then
				tick(ck)
			end
			chargeKeys()
			local vals = tbl.rows[id]
			local k = indexKey(ix, vals)
			if k ~= nil then
				if ix.unique then
					if ix.map[k] ~= nil then
						return tbl:conflict(id, vals, id, ix) or fillIndexes(tbl)
					end
					ix.map[k] = id
				else
					local set = ix.map[k]
					if set then
						ix.sizes[k] = (ix.sizes[k] or 1) + 1
					else
						set = {}
						ix.map[k] = set
					end
					set[id] = true
				end
			end
		end
		return nil
	end

	local function runCreateIndex(db, st)
		if st.name == "" then
			failAt(st.nameAt, "an index name can't be empty")
		end
		if findIndex(db, st.name) then
			if st.ifNotExists then
				return
			end
			failAt(st.nameAt, "index %s already exists", st.name)
		end
		local tbl = db:findTable(st.table) or failAt(st.tableAt, "no such table: %s", st.table)
		for i, n in st.cols do
			if not tbl.colIdx[string.lower(n)] then
				failAt(st.colsAt[i], "no such column: %s", n)
			end
		end
		if tbl:countedIndexes() >= LIMITS.indexes then
			fail(Tbl.TOO_MANY_INDEXES, tbl.name, LIMITS.indexes)
		end
		local msg = tbl:change(function()
			table.insert(tbl.userIndexes, { name = st.name, unique = st.unique, cols = st.cols })
			local msg = fillNewIndex(tbl)
			if msg then
				table.remove(tbl.userIndexes)
				fillIndexes(tbl)
			end
			return msg
		end)
		if msg then
			fail("%s", msg)
		end
		tbl:writeSchema()
	end

	local function runDropIndex(db, st)
		local tbl, i = findIndex(db, st.name)
		if not tbl then
			if st.ifExists then
				return
			end
			failAt(st.nameAt, "no such index: %s", st.name)
		end
		tbl:change(function()
			table.remove(tbl.userIndexes, i)
			fillIndexes(tbl)
		end)
		tbl:writeSchema()
	end

	local function runDropTable(db, st, ctx, tx)
		local tbl = db:findTable(st.name)
		if not tbl then
			if st.ifExists then
				return
			end
			failAt(st.nameAt, "no such table: %s", st.name)
		end
		dropTable(db, ctx, tx, tbl)
		db:forgetNames()
	end

	local function addColumn(db, tbl, st)
		local c = st.col
		if c.name == "" then
			failAt(c.at, "a column name can't be empty")
		end
		if tbl.colIdx[string.lower(c.name)] then
			failAt(c.at, "duplicate column name: %s", c.name)
		end
		if c.pk then
			failAt(c.at, "Cannot add a PRIMARY KEY column")
		end
		if c.unique then
			failAt(c.at, "Cannot add a UNIQUE column")
		end
		local default, defaultSql = NULL, nil
		if c.hasDefault then
			-- as in SQLite, a table with rows takes only a value as written
			if c.defaultExpr and tbl.count > 0 and not plainValue(c.defaultExpr) then
				failAt(c.at, "Cannot add a column with non-constant default")
			end
			default, defaultSql = defaultFor(c, tbl.name)
		end
		if c.notnull and default == NULL and tbl.count > 0 then
			failAt(c.at, "Cannot add a NOT NULL column with default value NULL")
		end
		if #tbl.cols >= LIMITS.columns then
			fail("too many columns on %s: the most is %d", tbl.name, LIMITS.columns)
		end
		if #c.fkeys > 0 and default ~= NULL and tbl.count > 0 then
			failAt(c.at, "Cannot add a REFERENCES column with non-NULL default value")
		end
		local fkeys, added = table.clone(tbl.fkeys), {}
		for i, fk in c.fkeys do
			added[i] = newKey(fk, { c.name }, false)
			table.insert(fkeys, added[i])
		end
		countKeys(tbl.name, fkeys)
		local parents = parentsOf(db, tbl, tbl.name, added)
		local col = {
			name = c.name,
			type = c.type,
			notnull = c.notnull,
			default = if default == NULL then nil else default,
			defaultSql = defaultSql,
		}
		local cols = table.clone(tbl.cols)
		table.insert(cols, col)
		local valid, err = pcall(validateChecks, tbl.name, cols, c.checks)
		if not valid then
			if type(err) == "table" and err.dbError then
				err.dbError =
					string.format("error in table %s after add column: %s", tbl.name, err.dbError)
			end
			error(err, 0)
		end
		tbl:change(function()
			table.insert(tbl.cols, col)
			tbl.colIdx[string.lower(c.name)] = #tbl.cols
			-- the columns' constraints come before the table's
			local checks = {}
			for _, x in tbl.checks do
				if x.col ~= 0 then
					table.insert(checks, newCheck(x, x.col))
				end
			end
			for _, x in c.checks do
				table.insert(checks, newCheck(x, #tbl.cols))
			end
			for _, x in tbl.checks do
				if x.col == 0 then
					table.insert(checks, newCheck(x, 0))
				end
			end
			tbl.checks = checks
			local ck = run.clock
			-- as in SQLite, every constraint is tested on the rows already there
			local tests = if tbl.count > 0 then prepareChecks(tbl, ck, nil) else nil
			for id, vals in tbl.rows do
				if ck then
					tick(ck)
				end
				local nv = table.clone(vals)
				nv[#tbl.cols] = default
				if tests and brokenCheck(tests, nv, ck) then
					fail("CHECK constraint failed")
				end
				tbl.rows[id] = nv
			end
			tbl.nullRow = nil
			tbl.fkeys = fkeys
			fillIndexes(tbl)
			settle(tbl, added, parents)
		end)
		tbl:writeSchema()
	end

	local function renameTable(db, tbl, st)
		local name = st.newName
		if name == "" then
			failAt(st.newNameAt, "a table name can't be empty")
		end
		local taken = db:findTable(name) or findIndex(db, name)
		-- a database of one table also looks at the ones its foreign keys can reach, as the keys
		-- that point at either would then mean both
		local lname = string.lower(name)
		for _, list in db:keyLists() do
			for _, other in list do
				if other ~= tbl then
					other:sync()
					taken = taken or other:lastName() == lname
				end
			end
		end
		if taken then
			failAt(st.newNameAt, "there is already another table or index with this name: %s", name)
		end
		-- the tables that point at it change with it, or nothing does
		local lold = string.lower(tbl.name)
		local tables = childrenOf(db, tbl)
		table.insert(tables, 1, tbl)
		changeSchemas(tables, function()
			tbl.checks = rewriteChecks(tbl, name, nil, function(n)
				if n.tbl then
					return n.s, n.te
				end
				return nil
			end)
			for _, t in tables do
				t:setKeys(editKeys(t.fkeys, lold, function(fk)
					fk.parent = name
				end))
			end
			tbl.name = name
		end)
		db:forgetNames()
	end

	-- A name in a list of column names (of a UNIQUE constraint or an index), case aside.
	local function listHas(list, lname: string): boolean
		for _, n in list do
			if string.lower(n) == lname then
				return true
			end
		end
		return false
	end

	local function renameColumn(db, tbl, st)
		local lold = string.lower(st.colName)
		local ci = tbl.colIdx[lold]
		if not ci then
			failAt(st.colAt, 'no such column: "%s"', st.colName)
		end
		local name = st.newName
		if name == "" then
			failAt(st.newNameAt, "a column name can't be empty")
		end
		local other = tbl.colIdx[string.lower(name)]
		if other and other ~= ci then
			failAt(
				st.newNameAt,
				"error in table %s after rename: duplicate column name: %s",
				tbl.name,
				name
			)
		end
		-- new lists, as the old ones can be a cached statement's
		local function renamed(list)
			local out = table.clone(list)
			for i, n in out do
				if string.lower(n) == lold then
					out[i] = name
				end
			end
			return out
		end
		local bare = if st.newNameQuoted or not plainName(name) then nil else name
		-- the foreign keys that point at the column, and the tables that have one
		local lname = string.lower(tbl.name)
		local tables, edited = { tbl }, {}
		local function pointed(fk)
			if fk.to then
				fk.to = renamed(fk.to)
			end
		end
		for _, t in childrenOf(db, tbl) do
			for _, fk in t.fkeys do
				if string.lower(fk.parent) == lname and fk.to and listHas(fk.to, lold) then
					table.insert(tables, t)
					edited[t] = editKeys(t.fkeys, lname, pointed)
					break
				end
			end
		end
		changeSchemas(tables, function()
			for t, fkeys in edited do
				t:setKeys(fkeys)
			end
			tbl.fkeys = editKeys(tbl.fkeys, lname, pointed)
			for i, fk in tbl.fkeys do
				tbl.fkeys[i] = table.clone(fk)
				tbl.fkeys[i].cols = renamed(fk.cols)
			end
			tbl.checks = rewriteChecks(tbl, name, bare, function(n)
				if string.lower(n.name) == lold then
					return n.cs or n.s, n.e
				end
				return nil
			end)
			if tbl.pkNames then
				tbl.pkNames = renamed(tbl.pkNames)
			end
			tbl.cols[ci] = table.clone(tbl.cols[ci])
			tbl.cols[ci].name = name
			tbl.colIdx[lold] = nil
			tbl.colIdx[string.lower(name)] = ci
			local uniques, indexes = {}, {}
			for i, u in tbl.uniques do
				uniques[i] = renamed(u)
			end
			for i, ix in tbl.userIndexes do
				local nix = table.clone(ix)
				nix.cols = renamed(ix.cols)
				indexes[i] = nix
			end
			tbl.uniques, tbl.userIndexes = uniques, indexes
			fillIndexes(tbl)
		end)
	end

	-- DROP COLUMN, refused as SQLite refuses it: for the row id, a UNIQUE column, a column of a
	-- table constraint or an index, and the last column. Every row is written again.
	local function dropColumn(db, tbl, st)
		local lname = string.lower(st.colName)
		local ci = tbl.colIdx[lname]
		if not ci then
			failAt(st.colAt, 'no such column: "%s"', st.colName)
		end
		local col = tbl.cols[ci]
		if ci == tbl.pkCol then
			failAt(st.colAt, 'cannot drop PRIMARY KEY column: "%s"', col.name)
		elseif col.unique then
			failAt(st.colAt, 'cannot drop UNIQUE column: "%s"', col.name)
		elseif #tbl.cols == 1 then
			failAt(st.colAt, 'cannot drop column "%s": no other columns exist', col.name)
		end
		for _, u in tbl.uniques do
			if listHas(u, lname) then
				failAt(
					st.colAt,
					"error in table %s after drop column: no such column: %s",
					tbl.name,
					col.name
				)
			end
		end
		-- the column's own REFERENCES and CHECK constraints go with it
		local fkeys = {}
		for _, fk in tbl.fkeys do
			if not listHas(fk.cols, lname) then
				table.insert(fkeys, fk)
			elseif fk.own then
				failAt(
					st.colAt,
					'error in table %s after drop column: unknown column "%s" in foreign key '
						.. "definition",
					tbl.name,
					col.name
				)
			end
		end
		local checks = {}
		for _, c in tbl.checks do
			if c.col ~= ci then
				for _, n in columnRefs(checkExpr(c, run.clock)) do
					if string.lower(n.name) == lname then
						failAt(
							st.colAt,
							"error in table %s after drop column: no such column: %s",
							tbl.name,
							if n.tbl then n.tbl .. "." .. n.name else n.name
						)
					end
				end
				table.insert(checks, newCheck(c, if c.col > ci then c.col - 1 else c.col))
			end
		end
		for _, ix in tbl.userIndexes do
			if listHas(ix.cols, lname) then
				failAt(
					st.colAt,
					"error in index %s after drop column: no such column: %s",
					ix.name,
					col.name
				)
			end
		end
		local ck = run.clock
		tbl:change(function()
			tbl.cols = table.clone(tbl.cols)
			table.remove(tbl.cols, ci)
			tbl.colIdx = {}
			for i, c in tbl.cols do
				tbl.colIdx[string.lower(c.name)] = i
			end
			if tbl.pkCol and tbl.pkCol > ci then
				tbl.pkCol -= 1
			end
			tbl.checks, tbl.fkeys = checks, fkeys
			local texts = {}
			for id, vals in tbl.rows do
				if ck then
					tick(ck)
				end
				local nv = table.clone(vals)
				table.remove(nv, ci)
				tbl.rows[id] = nv
				local text = tbl:encodeRow(id, nv)
				charge(#text)
				texts[id] = text
			end
			tbl.nullRow = nil
			fillIndexes(tbl)
			tbl.schemaText = tbl:schemaLines()
			tbl:writePages(texts)
		end)
	end

	local ALTER = {
		addColumn = addColumn,
		renameTable = renameTable,
		renameColumn = renameColumn,
		dropColumn = dropColumn,
	}

	local function runAlter(db, st, ctx)
		local tbl = ctx.target or failAt(st.tableAt, "no such table: %s", st.table)
		ALTER[st.action](db, tbl, st)
	end

	return {
		runAlter = runAlter,
		runCreateIndex = runCreateIndex,
		runCreateTable = runCreateTable,
		runDropIndex = runDropIndex,
		runDropTable = runDropTable,
	}
end

return M
