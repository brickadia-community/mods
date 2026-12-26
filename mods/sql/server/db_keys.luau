--!nonstrict
-- Foreign keys: finding the tables they point at and the ones that point at a table, and
-- checking them.
--
-- A key is checked at the end of its statement, against the rows as they are then (finish),
-- and a RESTRICT one also as soon as the row it points at is gone or has another key (gone).
-- CASCADE, SET NULL, and SET DEFAULT change rows, which db_exec.luau does (afterRow there),
-- with the links that this part finds.
-- Tables are found by name in the database of the statement (DB:keyLists), and only the first
-- of a name counts. A table that nothing points at costs a look at what the last read of each
-- other table said.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local NULL, fail, run = P.NULL, P.fail, P.run
	local V = P.values
	local tick = V.tick
	local St = P.storage
	local chargeKeys, indexKey, indexOn = St.chargeKeys, St.indexKey, St.indexOn

	local FAILED = "FOREIGN KEY constraint failed"

	-- members (team_id)
	local function sideText(name: string, names): string
		return string.format("%s (%s)", name, table.concat(names, ", "))
	end

	local function namesOf(tbl, cs)
		local out = {}
		for i, c in cs do
			out[i] = tbl.cols[c].name
		end
		return out
	end

	-- How a foreign key finds rows ------------------------------------------------------------

	-- The names of the parent's columns foreign key fk points at, or nil when they aren't known.
	local function keyNames(parent, fk)
		if fk.pk then
			if parent.pkCol then
				return { parent.cols[parent.pkCol].name }
			end
			return parent.pkNames or fk.to
		end
		return fk.to
	end

	-- For each of the columns of an index, the place of its column in cs.
	local function placesIn(ix, cs)
		local out, used = {}, {}
		for i, c in ix.cols do
			for j, x in cs do
				if x == c and not used[j] then
					out[i], used[j] = j, true
					break
				end
			end
		end
		return out
	end

	local function pick(list, places)
		local out = {}
		for i, j in places do
			out[i] = list[j]
		end
		return out
	end

	-- How foreign key fk of table child finds the row of parent it points at, and the rows of
	-- child that point at one of parent: nil and why when parent has no such key.
	local function linkOf(child, fk, parent)
		local names = keyNames(parent, fk)
		if not names then
			local only = nil
			for _, c in parent.cols do
				if c.unique then
					only = only or c.name
				end
			end
			return nil,
				string.format(
					"the primary key of %s isn't known: name the column, as in REFERENCES %s(%s)",
					parent.name,
					parent.name,
					only or "name"
				)
		end
		local cs, to = fk.cs, {}
		for i, n in names do
			to[i] = parent.colIdx[string.lower(n)]
			if not to[i] then
				return nil, string.format("table %s has no column %s", parent.name, n)
			end
		end
		if #to ~= #cs then
			return nil,
				string.format(
					"%s has %d columns, and the primary key of %s has %d",
					sideText(child.name, fk.cols),
					#cs,
					parent.name,
					#to
				)
		end
		local parentIx = if #to == 1 and to[1] == parent.pkCol
			then "rowid"
			else indexOn(parent, to, true)
		if not parentIx then
			return nil,
				string.format(
					"%s is not a PRIMARY KEY or UNIQUE",
					sideText(parent.name, namesOf(parent, to))
				)
		end
		for i, c in cs do
			local a, b = child.cols[c], parent.cols[to[i]]
			if a.type ~= b.type then
				return nil,
					string.format(
						"%s.%s is %s and %s.%s is %s",
						child.name,
						a.name,
						a.type,
						parent.name,
						b.name,
						b.type
					)
			end
		end
		local childIx = fk.index
		return {
			child = child,
			parent = parent,
			fk = fk,
			to = to,
			parentIx = parentIx,
			-- the child's columns in the order of the parent's index, and the other way around
			childKey = {
				cols = if parentIx == "rowid" then cs else pick(cs, placesIn(parentIx, to)),
			},
			childIx = childIx,
			parentKey = {
				cols = if childIx == "rowid" then to else pick(to, placesIn(childIx, cs)),
			},
		}
	end

	local function mismatch(child, fk, parent, why: string)
		fail('foreign key mismatch - "%s" referencing "%s"\n%s', child.name, fk.parent, why)
	end

	-- Whether a key by columns cs of a row is NULL in part, so that it points at nothing.
	local function hasNull(cs, vals): boolean
		for _, c in cs do
			if vals[c] == NULL then
				return true
			end
		end
		return false
	end

	-- Whether index ix of tbl ("rowid" for the row id) has the key that vals gives it by its
	-- columns key: nil when a column is NULL, as such a key points at nothing.
	local function has(tbl, ix, key, vals): boolean?
		local k = indexKey(key, vals)
		-- short keys take time too, in a table that hundreds of keys point at
		run.keyBytes += 64
		chargeKeys()
		if k == nil then
			return nil
		elseif ix == "rowid" then
			return tbl.rows[integer.tonumber(k)] ~= nil
		end
		return ix.map[k] ~= nil
	end

	-- Finding tables --------------------------------------------------------------------------

	-- Whether tbl is the first table of its name in list.
	local function isFirst(list, tbl, lname: string): boolean
		for _, st in list do
			if st == tbl then
				return true
			elseif st:lastName() == lname then
				return false
			end
		end
		return false
	end

	-- The table of this name in one of the database's lists, read, or nil.
	local function findIn(db, list, lname: string, why: string)
		-- by the names of the last reads, then, as those can be old, by reading every table
		for pass = 1, 2 do
			for _, st in list do
				if pass == 2 then
					st:sync()
				end
				if st:lastName() == lname then
					db:readFor(st, why)
					if st:lastName() == lname then
						return st
					end
				end
			end
			if pass == 1 and list == db.list then
				-- keeps for a while which names no table has
				if not db:findTable(lname) then
					break
				end
			end
		end
		for _, st in list do
			if st.status == "bad" and st.headName and string.lower(st.headName) == lname then
				db:readFor(st, why)
			end
		end
		return nil
	end

	-- The table foreign key fk of tbl, whose name is name, points at: nil when it isn't wired to
	-- the database, and false when tbl is only the second table of its name there, whose keys
	-- aren't checked. Its own name always means tbl itself.
	local function parentOf(db, tbl, name: string, fk)
		local lname, own = string.lower(fk.parent), string.lower(name)
		if lname == own then
			return tbl
		end
		local why = string.format("which %s points at", sideText(name, fk.cols))
		local parent, first, second = nil, false, false
		for _, list in db:keyLists() do
			if not isFirst(list, tbl, own) then
				second = true
				continue
			end
			first = true
			local st = findIn(db, list, lname, why)
			if st and parent and st ~= parent then
				fail(
					"can't tell which table %s points at:\ntable %s is wired to SQL Database gates "
						.. "that have different tables named %s",
					sideText(name, fk.cols),
					name,
					fk.parent
				)
			end
			parent = parent or st
		end
		if second and not first then
			return false
		end
		return parent
	end

	-- Whether a statement that sets these columns (compileSets in db_exec.luau) sets one that
	-- foreign key fk points at.
	local function setsKey(tbl, sets, fk): boolean
		local names = not fk.vague and keyNames(tbl, fk)
		for _, s in sets do
			local ci = s.ci
			if ci == 0 then
				ci = tbl.pkCol or 0
			end
			if names then
				for _, n in names do
					if tbl.colIdx[string.lower(n)] == ci then
						return true
					end
				end
			elseif fk.vague then
				if ci == 0 or ci == tbl.pkCol then
					return true
				end
				for _, ix in tbl.indexes do
					if ix.unique and table.find(ix.cols, ci) then
						return true
					end
				end
			end
		end
		return false
	end

	-- Adds the foreign keys of st that point at tbl to out, which can be false for none, and
	-- returns it.
	local function addKeys(out, st, tbl, lname: string, sets)
		local refs = st.refs
		for _, fk in refs and refs[lname] or {} do
			if not sets or setsKey(tbl, sets, fk) then
				out = out or {}
				table.insert(out, { st, fk })
			end
		end
		return out
	end

	-- Whether no table of list has a foreign key, as far as was read: the usual case, which
	-- each statement that changes rows asks about.
	local function noKeys(list): boolean
		for _, st in list do
			if st.refs ~= false then
				return false
			end
		end
		return true
	end

	-- The foreign keys that point at tbl, from other tables and its own, as { child, fk }, or
	-- false when there are none; with sets, only the ones that point at a column it sets. Each
	-- table that has one is read, and one that can't be fails.
	local function pointingAt(db, tbl, sets)
		if tbl.refs == false then
			local provider = db.provider
			local keyless = provider.keyless
			if keyless then
				if keyless(St.STATES) then
					return false
				end
			elseif not provider.around and noKeys(db.list) then
				return false
			end
		end
		local lname = nil
		local out = false
		local seen, own = nil, tbl.refs
		if own then
			lname = string.lower(tbl.name)
		end
		for _, list in db:keyLists() do
			for _, st in list do
				if own and st == tbl then
					out = addKeys(out, tbl, tbl, lname, sets)
					own = false
				end
				local refs = st.refs
				if refs == nil then
					refs = st:references()
				end
				if not refs or st == tbl or (seen and seen[st]) then
					continue
				end
				lname = lname or string.lower(tbl.name)
				local keys = refs[lname]
				local due = false
				for _, fk in keys or {} do
					due = due or not sets or setsKey(tbl, sets, fk)
				end
				local name = due and (st.name or st.headName)
				if name and isFirst(list, tbl, lname) and isFirst(list, st, string.lower(name)) then
					seen = seen or {}
					seen[st] = true
					db:readFor(st, "which points at table " .. tbl.name)
					out = addKeys(out, st, tbl, lname, sets)
				end
			end
		end
		if own then
			out = addKeys(out, tbl, tbl, lname, sets)
		end
		return out
	end

	-- Whether an action of a foreign key (its del or upd) changes the rows that point at a row.
	local function changesRows(action: string?): boolean
		return action ~= nil and action ~= "restrict"
	end

	-- pointingAt as links (see linkOf), the last table and the last key of a table first, the
	-- order in which SQLite runs the actions of tables made in the order of the list. acts is
	-- set in the result when one has an action that changes rows. One whose key tbl doesn't
	-- have fails, or with skip is left out.
	local function linksTo(db, tbl, sets, skip: boolean?)
		local list = pointingAt(db, tbl, sets)
		if not list then
			return false
		end
		local out = {}
		for i = #list, 1, -1 do
			local p = list[i]
			local link, why = linkOf(p[1], p[2], tbl)
			if link then
				table.insert(out, link)
				if changesRows(p[2].del) or changesRows(p[2].upd) then
					out.acts = true
				end
			elseif not skip then
				mismatch(p[1], p[2], tbl, why)
			end
		end
		return out
	end

	-- Checks ------------------------------------------------------------------------------------

	-- The links of the keys that point at the changed table tbl, kept in ctx for the statement:
	-- all of them once it deletes a row, else those to the columns it sets.
	local function changing(db, ctx, tbl, sets)
		if ctx.links == nil or not (sets or ctx.allLinks) then
			ctx.links = linksTo(db, tbl, sets)
			ctx.allLinks = sets == nil
		end
		return ctx.links
	end

	local function stillPointed(link)
		fail(
			"%s\n%s still points at %s",
			FAILED,
			sideText(link.child.name, link.fk.cols),
			sideText(link.parent.name, namesOf(link.parent, link.to))
		)
	end

	-- Whether two rows of a table have the same key by these columns; NULL is like NULL.
	local function sameKey(cs, a, b): boolean
		for _, c in cs do
			if a[c] ~= b[c] then
				return false
			end
		end
		return true
	end

	-- After a row of the table links point at went away (new is nil) or changed: fails when a
	-- RESTRICT key still points at old.
	local function gone(links, old, new)
		for _, link in ipairs(links) do
			local fk = link.fk
			if
				(if new then fk.upd else fk.del) == "restrict"
				and not (new and sameKey(link.to, old, new))
				and has(link.child, link.childIx, link.parentKey, old)
			then
				stillPointed(link)
			end
		end
	end

	-- The foreign keys of tbl that an UPDATE of these columns can break.
	local function keysSet(tbl, sets)
		local out = {}
		for _, fk in tbl.fkeys do
			for _, s in sets do
				if table.find(fk.cs, if s.ci == 0 then tbl.pkCol or 0 else s.ci) then
					table.insert(out, fk)
					break
				end
			end
		end
		return out
	end

	-- The rows of log (rowid -> the row before the statement, or false) against the keys of tbl
	-- itself: whether one points at a row that isn't there, as an error's text.
	local function brokenOwn(db, tbl, keys, log, ck): string?
		local rows = tbl.rows
		for _, fk in keys do
			local cs, link = fk.cs, nil
			for rowid, old in log do
				tick(ck)
				local new = rows[rowid]
				if not new or (old and sameKey(cs, old, new)) or hasNull(cs, new) then
					continue
				end
				if not link then
					local parent = parentOf(db, tbl, tbl.name, fk)
					if parent == false then
						break
					elseif not parent then
						fail(
							"no such table: %s\n%s points at it: wire its SQL Table gate to the "
								.. "same SQL Database gate",
							fk.parent,
							sideText(tbl.name, fk.cols)
						)
					end
					local why
					link, why = linkOf(tbl, fk, parent)
					if not link then
						mismatch(tbl, fk, parent, why)
					end
				end
				if has(link.parent, link.parentIx, link.childKey, new) == false then
					return string.format(
						"%s\n%s points at a row that isn't in %s",
						FAILED,
						sideText(tbl.name, fk.cols),
						sideText(link.parent.name, namesOf(link.parent, link.to))
					)
				end
			end
		end
		return nil
	end

	-- The rows of log against the keys that point at tbl: fails when one that pointed at a
	-- changed row points at nothing.
	local function checkLinks(tbl, links, log, ck)
		local rows = tbl.rows
		for _, link in ipairs(links) do
			local to = link.to
			-- the changed table's own key, in the order of its index
			local own = if link.parentIx == "rowid" then { cols = to } else link.parentIx
			for rowid, old in log do
				tick(ck)
				if not old then
					continue
				end
				local new = rows[rowid]
				if
					not (new and sameKey(to, old, new))
					and has(link.child, link.childIx, link.parentKey, old)
					and not has(tbl, link.parentIx, own, old)
				then
					stillPointed(link)
				end
			end
		end
	end

	-- After a statement changed table tbl, before its changes are kept: fails when a key of a
	-- changed row, or one that pointed at a changed row, points at nothing. ctx.keys has the
	-- table's own keys to check, and ctx.steps what foreign key actions changed (see db_exec's
	-- afterRow). first is the database's last row id before the statement: as in SQLite, it
	-- stays when a key can't be checked at all, and when the one row of an INSERT of one row
	-- (ctx.oneRow) breaks its own key.
	local function finish(db, ctx, tx, tbl, first)
		local log = tx.t[tbl]
		if not log then
			return
		end
		local ck = ctx.clock
		local last = db.lastInsertId
		db.lastInsertId = first
		local keys = ctx.keys
		local broken = keys and brokenOwn(db, tbl, keys, log, ck)
		if broken then
			if not (ctx.oneRow and ctx.oneRow()) then
				db.lastInsertId = last
			end
			fail("%s", broken)
		end
		for _, step in ctx.steps or {} do
			local changed = step.sets and tx.t[step.tbl]
			broken = broken
				or changed
					and brokenOwn(db, step.tbl, keysSet(step.tbl, step.sets), changed, ck)
		end
		db.lastInsertId = last
		if broken then
			fail("%s", broken)
		end
		if ctx.links then
			checkLinks(tbl, ctx.links, log, ck)
		end
		for _, step in ctx.steps or {} do
			local changed = tx.t[step.tbl]
			if changed and step.links and step.links ~= ctx.links then
				checkLinks(step.tbl, step.links, changed, ck)
			end
		end
	end

	-- Schemas -----------------------------------------------------------------------------------

	-- The tables that the foreign keys keys, which tbl is about to get, point at, by key. It
	-- reads tables, so it comes before any change to tbl, whose name is or will be name.
	local function parentsOf(db, tbl, name: string, keys)
		local out = {}
		for _, fk in keys do
			out[fk] = parentOf(db, tbl, name, fk) or nil
		end
		return out
	end

	-- Fails when one of the new foreign keys of tbl points at a table that is there (parents,
	-- from parentsOf) and has no such key. A key without the parent's columns gets the ones it
	-- means now.
	local function settle(tbl, keys, parents)
		for _, fk in keys do
			local parent = parents[fk]
			if parent then
				local link, why = linkOf(tbl, fk, parent)
				if not link then
					mismatch(tbl, fk, parent, why)
				end
				fk.to = namesOf(parent, link.to)
			end
		end
	end

	-- The other tables with a foreign key to tbl, each once, read.
	local function childrenOf(db, tbl)
		local out = {}
		for _, p in pointingAt(db, tbl, nil) or {} do
			if p[1] ~= tbl and not table.find(out, p[1]) then
				table.insert(out, p[1])
			end
		end
		return out
	end

	return {
		changing = changing,
		childrenOf = childrenOf,
		finish = finish,
		gone = gone,
		keysSet = keysSet,
		linksTo = linksTo,
		parentsOf = parentsOf,
		sameKey = sameKey,
		settle = settle,
	}
end

return M
