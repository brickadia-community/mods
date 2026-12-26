--!nonstrict
-- Planning (which rows of a source to visit) and running INSERT, UPDATE, DELETE, and
-- SELECT, with each statement's changes undone when it fails.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local NULL, fail, failAt, run, PAGE_LIMIT, LIMITS =
		P.NULL, P.fail, P.failAt, P.run, P.PAGE_LIMIT, P.LIMITS
	local MAX_ROWID, MAX_TABLE_BYTES, MAX_TABLE_ROWS =
		P.MAX_ROWID, P.MAX_TABLE_BYTES, P.MAX_TABLE_ROWS
	local V = P.values
	local charge = V.charge
	local asReal, compare, convert, encodeValue = V.asReal, V.compare, V.convert, V.encodeValue
	local I0, I1, INT, isInt = V.I0, V.I1, V.INT, V.isInt
	local BOOL, REAL = V.BOOL, V.REAL
	local KIND_TYPE, kindOf, TEXT = V.KIND_TYPE, V.kindOf, V.TEXT
	local newClock, numeric, overTime, store = V.newClock, V.numeric, V.overTime, V.store
	local tick, tickN, toInt, truthy = V.tick, V.tickN, V.toInt, V.truthy
	local intFromReal, ownValue, wholeNumber = V.intFromReal, V.ownValue, V.wholeNumber
	local St = P.storage
	local chargeKeys, indexKey = St.chargeKeys, St.indexKey
	local normKey, ROWID_NAMES = St.normKey, St.ROWID_NAMES
	local C = P.compile
	local affinityOf, AGGS, colAffinity, compile = C.affinityOf, C.AGGS, C.colAffinity, C.compile
	local compileTerms, pairAffinity, sideConv = C.compileTerms, C.pairAffinity, C.sideConv
	local conjuncts, findColumn, hashKey, hasAgg = C.conjuncts, C.findColumn, C.hashKey, C.hasAgg
	local independent, numAff, termValue = C.independent, C.numAff, C.termValue
	local misusedCall, withAliases = C.misusedCall, C.withAliases
	local aliasAgg, FRESH = C.aliasAgg, C.FRESH
	local K = P.keys
	local changing, finishKeys, gone, keysSet = K.changing, K.finish, K.gone, K.keysSet
	local linksTo, sameKey = K.linksTo, K.sameKey
	local Tr = P.triggers
	local deliver, dropEvents, moveEvents, note = Tr.deliver, Tr.dropEvents, Tr.moveEvents, Tr.note

	------------------------------------------------------------------------------
	-- Planning: which rows of a source to visit

	local function colOf(n, scope, si: number): number?
		while n.k == "paren" do
			n = n.a
		end
		if n.k ~= "col" then
			return nil
		end
		local ok, s, ci, _, depth = pcall(findColumn, scope, n.tbl, n.name)
		if ok and depth == 0 and s == si then
			return ci
		end
		return nil
	end

	local function singleIndex(tbl, ci: number)
		local best
		for _, ix in tbl.indexes do
			if #ix.cols == 1 and ix.cols[1] == ci then
				if ix.unique then
					return ix
				end
				best = best or ix
			end
		end
		return best
	end

	-- The ids of a set in order; each one counts a unit against the clock.
	local function sortedIds(set, ck)
		local out = {}
		for id in set do
			if ck then
				tick(ck)
			end
			table.insert(out, id)
		end
		table.sort(out)
		return out
	end

	local NO_IDS = table.freeze({})

	-- The key v has in an index (the row id for "rowid"), or nil when no row can have it.
	local function lookupKey(tbl, ci: number, ix, v)
		if v == NULL then
			return nil
		end
		if ix == "rowid" then
			local iv = convert(INT, v)
			return if iv == nil then nil else integer.tonumber(iv)
		end
		local ty = tbl.cols[ci].type
		if ty == REAL or ty == BOOL then
			-- as a comparison reads v: number text as a number, and TRUE as 1
			v = numAff(v)
			if ty == REAL and type(v) == "boolean" then
				v = numeric(v)
			end
		end
		local c = convert(ty, v)
		if c == nil or c == NULL then
			return nil
		end
		return normKey(c)
	end

	-- The sorted ids of the rows whose indexed column is v. Don't change the list: a non-unique
	-- index keeps it for the next lookup of the same key.
	local function lookup(tbl, ci: number, ix, v, ck)
		local key = lookupKey(tbl, ci, ix, v)
		if key == nil then
			return NO_IDS
		end
		if ix == "rowid" then
			return if tbl.rows[key] then { key } else NO_IDS
		end
		local hit = ix.map[key]
		if hit == nil then
			return NO_IDS
		end
		if ix.unique then
			return { hit }
		end
		local ids = ix.ids[key]
		if not ids then
			ids = sortedIds(hit, ck)
			ix.ids[key] = ids
		end
		return ids
	end

	-- The sorted ids of the rows whose key in ix (as lookupKey makes them) is one of keys;
	-- count is about how many they are, or 0 when that isn't known.
	local function lookupAll(tbl, ix, keys, ck, count: number)
		if ix ~= "rowid" and not ix.unique and #keys == 1 then
			-- one key: its sorted ids, kept for the next lookup of it
			local hit = ix.map[keys[1]]
			if not hit then
				return NO_IDS
			end
			local ids = ix.ids[keys[1]]
			if not ids then
				ids = sortedIds(hit, ck)
				ix.ids[keys[1]] = ids
			end
			return ids
		end
		local set = {}
		for _, key in keys do
			if ix == "rowid" then
				if tbl.rows[key] then
					set[key] = true
				end
			else
				local hit = ix.map[key]
				if ix.unique then
					if hit ~= nil then
						set[hit] = true
					end
				elseif hit then
					for id in hit do
						tick(ck)
						set[id] = true
					end
				end
			end
		end
		if count * 8 < tbl.count then
			return sortedIds(set, ck)
		end
		-- many of the rows: picking them from all the ids, in order, is faster than sorting
		local out = table.create(count)
		tickN(ck, tbl.count)
		for _, id in tbl:ordered() do
			if set[id] then
				table.insert(out, id)
			end
		end
		return out
	end

	-- The ids of the rows whose column ci, with index ix, has one of the values of set (see
	-- subquery), or nil when they are more than a quarter of the rows: beyond that, finding
	-- them soon takes as long as reading every row.
	local function listIds(tbl, ci: number, ix, set, ck)
		local most = tbl.count // 4
		if set.nan or set.count > most then
			return nil
		end
		local keys, count = table.create(set.count), 0
		local map = if ix ~= "rowid" and not ix.unique then ix.map else nil
		for _, vals in set.buckets do
			for _, v in vals do
				tick(ck)
				local key = lookupKey(tbl, ci, ix, v)
				if key == nil then
					continue
				end
				table.insert(keys, key)
				if not map then
					count += 1
				elseif map[key] then
					local before = count
					for _ in map[key] do
						count += 1
					end
					tickN(ck, count - before)
					if count > most then
						return nil
					end
				end
			end
		end
		return lookupAll(tbl, ix, keys, ck, count)
	end

	-- A plan for a source whose column ci, with index ix, is IN a subquery's list (see
	-- scope.lists).
	local function planList(tbl, ci: number, ix, list, ck)
		-- the ids, or false for every row, kept while the statement only reads
		local kept
		return function(env)
			if kept ~= nil then
				return kept or nil
			elseif tbl.count == 0 then
				return NO_IDS
			end
			local set = list.get(env)
			local ids = set and listIds(tbl, ci, ix, set, ck)
			if run.ctx.readOnly then
				kept = ids or false
			end
			return ids
		end
	end

	-- First position in sorted ids whose id is >= x (or > x when strict).
	local function lowerBound(ids, x: number, strict: boolean): number
		local lo, hi = 1, #ids + 1
		while lo < hi do
			local mid = (lo + hi) // 2
			local v = ids[mid]
			if (strict and v <= x) or (not strict and v < x) then
				lo = mid + 1
			else
				hi = mid
			end
		end
		return lo
	end

	-- How to find the rows of source si that the AND terms conj (see compileTerms) can be true
	-- for: returns a function(env) -> sorted row ids (nil for a full scan), or nil for a full scan.
	local function planSource(tbl, si: number, conj, ctx)
		local scope = ctx.scope
		local ck = ctx.clock
		local best, bestRank = nil, math.huge
		-- an IN (SELECT ...), for when nothing else narrows the rows
		local inList, listRank = nil, math.huge
		local lo, hi -- row id range bounds: { term, side, node, strict }
		for _, term in conj do
			tick(ck)
			local c = term.n
			if c.k == "cmp" and c.op == "=" then
				for side = 1, 2 do
					local col, other = c.a, c.b
					if side == 2 then
						col, other = c.b, c.a
					end
					local ci = colOf(col, scope, si)
					if ci and independent(other, scope, si) then
						local ix = if ci == 0 or ci == tbl.pkCol
							then "rowid"
							else singleIndex(tbl, ci)
						if ix then
							local rank = if ix == "rowid" then 1 elseif ix.unique then 2 else 4
							if rank < bestRank then
								local f =
									termValue(term, if side == 1 then "b" else "a", other, ctx)
								-- a text column is compared with a number column as numbers, so
								-- '05' equals 5: the index, by text, can't find those rows
								local asNumbers = ix ~= "rowid"
									and tbl.cols[ci].type == TEXT
									and affinityOf(other, scope, ctx.aliases) == "num"
								if not asNumbers then
									local cc, ixx = ci, ix
									best = function(env)
										return lookup(tbl, cc, ixx, f(env), ck)
									end
									bestRank = rank
								end
							end
						end
					end
				end
			elseif c.k == "in" and not c.neg and #c.list > 0 then
				local ci = colOf(c.a, scope, si)
				if ci then
					local ok = true
					for _, x in c.list do
						if not independent(x, scope, si) then
							ok = false
						end
					end
					local ix = ok
						and (if ci == 0 or ci == tbl.pkCol then "rowid" else singleIndex(tbl, ci))
					if ix then
						local rank = if ix == "rowid" then 3 else 5
						if rank < bestRank then
							local fs = {}
							for i, x in c.list do
								fs[i] = termValue(term, i, x, ctx)
							end
							local cc = ci
							-- each key once, however often the list has it; every value and id
							-- counts
							best = function(env)
								local keys, seen = {}, {}
								for _, f in fs do
									tick(ck)
									local key = lookupKey(tbl, cc, ix, f(env))
									if key ~= nil and not seen[key] then
										seen[key] = true
										table.insert(keys, key)
									end
								end
								return lookupAll(tbl, ix, keys, ck, 0)
							end
							bestRank = rank
						end
					end
				end
			elseif c.k == "insel" and not c.neg then
				local list = scope.lists and scope.lists[c]
				local ci = list and colOf(c.a, scope, si)
				if ci and list.type == (if ci == 0 then INT else tbl.cols[ci].type) then
					local ix = if ci == 0 or ci == tbl.pkCol then "rowid" else singleIndex(tbl, ci)
					local rank = if ix == "rowid" then 1 elseif ix and ix.unique then 2 else 3
					if ix and rank < listRank then
						inList, listRank = planList(tbl, ci, ix, list, ck), rank
					end
				end
			elseif
				(c.k == "cmp" and c.op ~= "=" and c.op ~= "!=") or (c.k == "between" and not c.neg)
			then
				local parts = {}
				if c.k == "between" then
					table.insert(parts, { c.a, c.lo, ">=", "lo" })
					table.insert(parts, { c.a, c.hi, "<=", "hi" })
				else
					local flip = { ["<"] = ">", ["<="] = ">=", [">"] = "<", [">="] = "<=" }
					table.insert(parts, { c.a, c.b, c.op, "b" })
					table.insert(parts, { c.b, c.a, flip[c.op], "a" })
				end
				for _, p in parts do
					local ci = colOf(p[1], scope, si)
					if ci and (ci == 0 or ci == tbl.pkCol) and independent(p[2], scope, si) then
						local op = p[3]
						if op == ">" or op == ">=" then
							lo = lo or { term, p[4], p[2], op == ">" }
						else
							hi = hi or { term, p[4], p[2], op == "<" }
						end
					end
				end
			end
		end
		if not best and (lo or hi) then
			local loFn, loCell, hiFn, hiCell
			if lo then
				loFn, loCell = termValue(lo[1], lo[2], lo[3], ctx)
			end
			if hi then
				hiFn, hiCell = termValue(hi[1], hi[2], hi[3], ctx)
			end
			-- the bound f gives: nil for one that isn't a number
			local function limitOf(f, env)
				local v = numAff(f(env))
				if v == NULL then
					return NULL
				end
				return if isInt(v) or typeof(v) == "number" then asReal(v) else nil
			end
			return function(env)
				if loCell then
					loCell.on = false
				end
				if hiCell then
					hiCell.on = false
				end
				local ids = tbl:ordered()
				local a, b = 1, #ids
				if loFn then
					local x = limitOf(loFn, env)
					if x == NULL then
						return {}
					elseif x == nil then
						return nil
					end
					a = lowerBound(ids, x, lo[4])
				end
				if hiFn then
					local x = limitOf(hiFn, env)
					if x == NULL then
						return {}
					elseif x == nil then
						return nil
					end
					b = lowerBound(ids, x, not hi[4]) - 1
				end
				if b < a then
					return {}
				end
				return table.move(ids, a, b, 1, table.create(b - a + 1))
			end
		end
		return best or inList
	end

	-- Whether every check is true for env.
	local function allTrue(checks, env): boolean
		for _, f in checks do
			if not truthy(f(env)) then
				return false
			end
		end
		return true
	end

	-- The check of all of terms (see compileTerms): their compiled form, or nil for no terms.
	local function whereOf(terms)
		if #terms < 2 then
			return terms[1] and terms[1].f
		end
		local fns = table.create(#terms)
		for i, t in terms do
			fns[i] = t.f
		end
		return function(env)
			return if allTrue(fns, env) then I1 else I0
		end
	end

	------------------------------------------------------------------------------
	-- Statements

	local function budgetScan(ctx)
		local n = ctx.scanned + 1
		ctx.scanned = n
		if n > ctx.maxScan then
			fail("query too large: it reads more than %d rows", ctx.maxScan)
		end
		if n % 256 == 0 and os.clock() > ctx.clock.deadline then
			overTime(ctx.clock)
		end
	end

	-- Fails a statement or COMMIT of root's transaction whose table tbl was changed from outside,
	-- naming it as it was when the transaction first changed it if its storage was emptied.
	local function changedOutside(root, tbl)
		local name = tbl.name or root.names[tbl]
		fail("%s changed outside the transaction", if name then "table " .. name else "a table")
	end

	local function touch(tx, tbl, rowid: number)
		chargeKeys()
		local t = tx.t[tbl]
		if not t then
			t = {}
			tx.t[tbl] = t
		end
		if t[rowid] == nil then
			t[rowid] = tbl.rows[rowid] or false
			tx.n += 1
			if tx.n > tx.max then
				fail("query too large: it changes more than %d rows", tx.max)
			end
		end
	end

	-- An AUTOINCREMENT table's high mark goes up to each row id an INSERT picks, also for a row
	-- it then skips (OR IGNORE, an upsert), as in SQLite. The log keeps the mark it started
	-- from, in seqs, and has the table, so that the mark is written even when no row changed.
	local function noteSeq(tx, tbl, rowid: number)
		if not tbl.autoinc or rowid <= tbl.seq then
			return
		end
		local seqs = tx.seqs
		if not seqs then
			seqs = {}
			tx.seqs = seqs
		end
		if seqs[tbl] == nil then
			seqs[tbl] = tbl.seq
		end
		if not tx.t[tbl] then
			tx.t[tbl] = {}
		end
		tbl.seq = rowid
	end

	-- OR FAIL: the rows changed before the broken constraint stay, but, as in SQLite, the
	-- AUTOINCREMENT marks go back to where the statement found them.
	local function keepFailed(tx, res, err)
		if tx.seqs then
			for tbl, old in tx.seqs do
				tbl.seq = old
			end
		end
		res.failed = err
	end

	-- Puts the marks a log started from (from.seqs) into another log that holds its changes.
	local function moveSeqs(from, into)
		local seqs = from.seqs
		if not seqs then
			return
		end
		local dst = into.seqs
		if not dst then
			dst = {}
			into.seqs = dst
		end
		for tbl, old in seqs do
			if dst[tbl] == nil then
				dst[tbl] = old
			end
		end
		from.seqs = nil
	end

	-- Counts one row of a walk over a log; every 64, checks the time limit of ck, if any.
	local function logTick(ck, count: number)
		if ck and count % 64 == 0 and os.clock() > ck.deadline then
			overTime(ck)
		end
	end

	-- Undoes what a log changed. With a clock, it stops at the clock's time limit, with the
	-- tables in between: the caller then forgets them.
	local function rollback(tx, ck)
		local count = 0
		for tbl, t in tx.t do
			if tbl.status == "stale" then
				continue
			end
			for rowid in t do
				if tbl.rows[rowid] then
					tbl:removeRow(rowid)
				end
				count += 1
				logTick(ck, count)
			end
			for rowid, old in t do
				if old then
					tbl:addRow(rowid, old)
				end
				count += 1
				logTick(ck, count)
			end
			tbl.maxRowid, tbl.wasMax = nil, nil
		end
		if tx.seqs then
			for tbl, old in tx.seqs do
				if tbl.status ~= "stale" then
					tbl.seq = old
				end
			end
			tx.seqs = nil
		end
		tx.t = {}
		dropEvents(tx)
	end

	-- The pages of each table of plans ({ table, texts }), made and checked (see planWrite)
	-- into dirty.
	local function planAll(plans, dirty)
		for i, p in plans do
			dirty[i] = p[1]:planWrite(p[2])
		end
	end

	-- Writes what a statement or transaction changed. dropped is a table that goes away with
	-- it: its storage is emptied, whatever its log says.
	local function commit(tx, dropped)
		if next(tx.t) == nil and not dropped then
			-- rows can have come and gone again
			if tx.lists or tx.events then
				deliver(tx, nil)
			end
			return
		end
		local ck = run.clock
		-- every 64 rows, checks the running statement's time limit
		local function rowDeadline(count: number)
			if ck and count % 64 == 0 and os.clock() > ck.deadline then
				overTime(ck)
			end
		end
		local plans = {}
		for tbl, t in tx.t do
			if tbl == dropped then
				continue
			end
			-- the size the changed rows take at least, before any time goes into encoding them:
			-- each value takes a byte or more, text its bytes and its tag, and commas join them
			local n, raw, count = #tbl.cols, 0, 0
			for rowid in t do
				local v = tbl.rows[rowid]
				if v then
					raw += n
					for i = 1, n do
						local x = v[i]
						raw += if type(x) == "string" then #x + 1 else 1
					end
				end
				count += 1
				rowDeadline(count)
			end
			if raw > MAX_TABLE_BYTES then
				fail(
					"table too large:\ntable %s would take at least %d bytes, the most is %d",
					tbl.name,
					raw,
					MAX_TABLE_BYTES
				)
			end
			-- encoding takes time by the byte, so the time limit is checked every 64 rows and every
			-- 16 KB of rows
			local texts, any, bytes = {}, false, 0
			count = 0
			for rowid, old in t do
				local v = tbl.rows[rowid]
				if v then
					local text = tbl:encodeRow(rowid, v)
					if #text > PAGE_LIMIT - 1 then
						fail("row too large: %d bytes, the most is %d", #text, PAGE_LIMIT - 1)
					end
					texts[rowid] = text
					any = true
					bytes += #text
					if bytes > 16384 then
						bytes = 0
						if ck and os.clock() > ck.deadline then
							overTime(ck)
						end
					end
				elseif old then
					texts[rowid] = false
					any = true
				end
				count += 1
				rowDeadline(count)
			end
			if any or (tx.seqs and tx.seqs[tbl] ~= nil) then
				table.insert(plans, { tbl, texts })
			end
		end
		-- a transaction writes several tables: each is checked against its row and byte limits
		-- before time goes into making the pages of any
		if #plans > 1 then
			for _, p in plans do
				local tbl = p[1]
				if tbl.count > MAX_TABLE_ROWS then
					fail(
						"table too large: table %s would hold %d rows, the most is %d",
						tbl.name,
						tbl.count,
						MAX_TABLE_ROWS
					)
				end
				local bytes, rowText = tbl:sizeBytes(), tbl.rowText
				for rowid, text in p[2] do
					local old = rowText[rowid]
					if old then
						bytes -= #old + 1
					end
					if text then
						bytes += #text + 1
					end
				end
				if bytes > MAX_TABLE_BYTES then
					fail(
						"table too large: table %s would take %d bytes, the most is %d",
						tbl.name,
						bytes,
						MAX_TABLE_BYTES
					)
				end
			end
		end
		-- every table's pages are made and checked (its limits, the pages its storage holds,
		-- that the storage still exists) before any is written; on a failure, memory went ahead
		-- of the storages, so the tables are read again on the next statement
		local dirty, before = table.create(#plans), nil
		if #plans > 1 or dropped then
			before = table.create(#plans)
			for i, p in plans do
				before[i] = table.clone(p[1].entries)
			end
		end
		local ok, err = pcall(planAll, plans, dirty)
		if not ok then
			for _, p in plans do
				p[1]:forget()
			end
			if dropped then
				dropped:forget()
			end
			error(err, 0)
		end
		if before then
			-- when a storage refuses its write now, the tables written before it go back to
			-- what they were
			local writes = table.create(#plans)
			for i, p in plans do
				writes[i] = { p[1], dirty[i], before[i] }
			end
			if dropped then
				table.insert(writes, dropped:planClear())
			end
			St.writeTables(writes)
			if dropped then
				dropped:cleared()
			end
		elseif plans[1] then
			local tbl = plans[1][1]
			local wrote, why = pcall(tbl.applyWrite, tbl, dirty[1])
			if not wrote then
				tbl:forget()
				error(why, 0)
			end
		end
		tx.t, tx.seqs = {}, nil
		if tx.lists or tx.events then
			deliver(tx, dropped)
		end
	end

	-- Transactions: a log of the rows changed since a level began (t, as a statement's), with
	-- its parent level and the root, which holds what every level shares: the database that
	-- owns it, the table versions when the transaction first changed them, the size each
	-- changed row takes once stored, by table (sizes, of rows that exist) and in all (raw),
	-- and how many rows its levels log, all together, by table (counts).

	-- The most rows a transaction's levels may log for one table, all together. A level logs
	-- a row it found and changed, or one it made that is still there, not one it made that is
	-- gone again, so one level that rewrites a full table whole logs at most twice its rows.
	local MAX_TX_ROWS = 2 * MAX_TABLE_ROWS
	local TX_ROWS = "query too large: the transaction holds changes to more than %d rows "
		.. "of table %s"
	local NO_LOG = table.freeze({})

	local function rowSize(tbl, v): number
		if not v then
			return 0
		end
		local n = #tbl.cols
		local raw = n
		for i = 1, n do
			local x = v[i]
			raw += if type(x) == "string" then #x + 1 else 1
		end
		return raw
	end

	-- Adds what a statement changed (its log stx) to the transaction's open level. Every table
	-- it changed must stay within what commit allows, and the rows its levels log within
	-- MAX_TX_ROWS, so that a transaction holds at most about what two statements that each
	-- rewrite a full table could, and the walks over its logs (commit, undoLevel, and
	-- joinLevel) stay as short. A row the level made that is gone again leaves its log: there
	-- is nothing to undo or write for it. The checks come before any change, so that a failure
	-- leaves the level as it was.
	local function keep(stx, level)
		local root = level.root
		local ck = run.clock
		local newSizes, count = {}, 0
		for tbl, t in stx.t do
			local sizes = root.sizes[tbl] or NO_LOG
			local dst = level.t[tbl] or NO_LOG
			local rows = tbl.rows
			local raw, mine = root.raw[tbl] or 0, {}
			local logged = root.counts[tbl] or 0
			for rowid, old in t do
				local v = rows[rowid]
				local size = rowSize(tbl, v)
				raw += size - (sizes[rowid] or 0)
				mine[rowid] = size
				local had = dst[rowid]
				if had == nil then
					if old or v then
						logged += 1
					end
				elseif had == false and not v then
					logged -= 1
				end
				count += 1
				logTick(ck, count)
			end
			if raw > MAX_TABLE_BYTES then
				fail(
					"table too large:\ntable %s would take at least %d bytes, the most is %d",
					tbl.name,
					raw,
					MAX_TABLE_BYTES
				)
			end
			if tbl.count > MAX_TABLE_ROWS then
				fail(
					"table too large: table %s would hold %d rows, the most is %d",
					tbl.name,
					tbl.count,
					MAX_TABLE_ROWS
				)
			end
			if logged > MAX_TX_ROWS then
				fail(TX_ROWS, MAX_TX_ROWS, tbl.name)
			end
			newSizes[tbl] = { mine, raw, logged }
		end
		for tbl, t in stx.t do
			local dst = level.t[tbl]
			if not dst then
				dst = {}
				level.t[tbl] = dst
			end
			local rows = tbl.rows
			for rowid, old in t do
				local had = dst[rowid]
				if had == nil then
					if old or rows[rowid] then
						dst[rowid] = old
					end
				elseif had == false and not rows[rowid] then
					dst[rowid] = nil
				end
			end
			local sizes = root.sizes[tbl]
			if not sizes then
				sizes = {}
				root.sizes[tbl] = sizes
				root.versions[tbl], root.names[tbl] = tbl.version, tbl.name
				tbl.lockedBy = root.owner
			end
			local mine = newSizes[tbl]
			for rowid, size in mine[1] do
				sizes[rowid] = if size > 0 then size else nil
			end
			root.raw[tbl] = mine[2]
			root.counts[tbl] = mine[3]
		end
		moveSeqs(stx, level)
		if stx.events then
			moveEvents(stx, level)
		end
		stx.t = {}
	end

	-- A nested level that ended: its changes become its parent's. With a clock, it stops at
	-- the clock's time limit, with the logs in between: the caller then forgets every table of
	-- the transaction.
	local function joinLevel(level, ck)
		local into = level.parent
		local counts = level.root.counts
		local count = 0
		for tbl, t in level.t do
			local dst = into.t[tbl]
			if not dst then
				into.t[tbl] = t
			else
				local rows, logged = tbl.rows, counts[tbl] or 0
				for rowid, old in t do
					local had = dst[rowid]
					if had == nil then
						dst[rowid] = old
					else
						logged -= 1
						-- a row the parent made that is gone again
						if had == false and not rows[rowid] then
							dst[rowid] = nil
							logged -= 1
						end
					end
					count += 1
					logTick(ck, count)
				end
				counts[tbl] = logged
			end
		end
		moveSeqs(level, into)
		if level.lists then
			moveEvents(level, into)
		end
		level.t = {}
	end

	-- Undoes what a level changed. A table read again from its storage since the transaction
	-- changed it (something wrote the storage meanwhile) is forgotten instead, so that the next
	-- statement reads the storage as it is. With a clock, it stops at the clock's time limit,
	-- with the tables in between: the caller then forgets every table of the transaction.
	local function undoLevel(level, ck)
		local root = level.root
		local t = level.t
		for tbl in t do
			if tbl.version ~= root.versions[tbl] then
				tbl:forget()
			end
		end
		rollback(level, ck)
		local count = 0
		for tbl, rows in t do
			local sizes = root.sizes[tbl]
			local live = sizes and tbl.status ~= "stale"
			local raw, logged = root.raw[tbl], root.counts[tbl] or 0
			for rowid in rows do
				if live then
					local size = rowSize(tbl, tbl.rows[rowid])
					raw += size - (sizes[rowid] or 0)
					sizes[rowid] = if size > 0 then size else nil
				end
				logged -= 1
				count += 1
				logTick(ck, count)
			end
			if live then
				root.raw[tbl] = raw
			end
			root.counts[tbl] = logged
		end
	end

	-- Ends a transaction: writes what its outermost level changed (or, undo set, undoes it)
	-- and lets other databases use its tables again. A failed write forgets every table it
	-- changed, so that each is read from its storage as it is. An undo that runs past the
	-- time limit of ck forgets them as well, which undoes the rest: until the commit, the
	-- storages hold none of the transaction's changes.
	local function endTransaction(root, undo: boolean?, ck)
		local level = root.level
		local changed = {}
		for tbl in root.versions do
			table.insert(changed, tbl)
		end
		local ok, err = pcall(function()
			if undo then
				undoLevel(level, ck)
				return
			end
			-- the form each table's storage asks for its pages, as a statement takes it
			root.owner:refresh()
			-- the storage of each table must still hold what the transaction started from
			for tbl in level.t do
				tbl:sync()
				if tbl.version ~= root.versions[tbl] then
					changedOutside(root, tbl)
				end
			end
			commit(level)
		end)
		if not ok then
			for _, tbl in changed do
				tbl:forget()
			end
		end
		for _, tbl in changed do
			if tbl.lockedBy == root.owner then
				tbl.lockedBy = false
			end
		end
		if not ok and not undo then
			error(err, 0)
		end
	end

	local function evalConst(n, params)
		local ctx = { scope = { sources = {} }, params = params, clock = newClock() }
		return compile(n, ctx)({})
	end

	-- A column's default: its value, or for one such as uuid7() or CURRENT_TIMESTAMP, its
	-- expression worked out again, compiled once per statement (run.ctx.defaults).
	local function defaultOf(col)
		local sql = col.defaultSql
		if sql then
			local sctx = run.ctx
			local made = sctx and sctx.defaults
			local f = made and made[col]
			if not f then
				local ok, err = pcall(function()
					local st = P.parser.parse("SELECT " .. sql, run.clock)
					local e = st.k == "select" and st.cols and st.cols[1] and st.cols[1].e
					if not e or P.parser.notConstant(e) then
						fail("bad default of column %s", col.name)
					end
					f = compile(e, { scope = { sources = {} }, clock = newClock() })
				end)
				if not ok then
					-- a position in the default's text is none in the statement's
					if type(err) == "table" then
						err.position = nil
					end
					error(err, 0)
				end
				if sctx then
					made = made or {}
					sctx.defaults = made
					made[col] = f
				end
			end
			return f({})
		end
		local d = col.default
		if d == nil then
			return NULL
		end
		return d
	end

	-- What follows a changed row, and OR REPLACE where foreign keys have actions: see "Foreign
	-- key actions" below.
	local afterRow, replaceEach

	-- Deletes the rows a row would collide with, for OR REPLACE: msg and other are the first
	-- collision, as Tbl:conflict gives it.
	local function replaceConflicts(tx, tbl, rowid: number, vals, selfId: number?, msg, other)
		local db, ctx = run.db, run.ctx
		local guard = 0
		while msg do
			touch(tx, tbl, other)
			local links = changing(db, ctx, tbl, nil)
			if links and links.acts then
				replaceEach(db, ctx, tx, tbl, links, rowid, vals, selfId)
				return
			end
			local old = tbl:removeRow(other)
			if tbl.box.delete then
				note(tx, tbl, "delete", other, old, false, false, false)
			end
			if links then
				gone(links, old, nil)
			end
			msg, other = tbl:conflict(rowid, vals, selfId)
			guard += 1
			if guard > 64 then
				fail("too many conflicts")
			end
		end
	end

	-- Checks and applies a changed row. nv is a new values array. A row that would collide
	-- with another is an error, or with orAction "ignore" left as it is (returning false), or
	-- with "replace" takes the other's place. sets has the columns that change (compileSets).
	local function updateRow(tx, tbl, rowid: number, nv, sets, orAction: string?): boolean
		local newId = rowid
		if tbl.pkCol then
			newId = integer.tonumber(nv[tbl.pkCol])
		elseif nv[0] ~= nil and isInt(nv[0]) then
			newId = integer.tonumber(nv[0])
		end
		if math.abs(newId) > MAX_ROWID then
			fail("row id %d is out of range", newId)
		end
		local msg, other = tbl:conflict(newId, nv, rowid)
		if msg then
			if orAction == "ignore" then
				return false
			elseif orAction ~= "replace" then
				fail("%s", msg)
			end
			replaceConflicts(tx, tbl, newId, nv, rowid, msg, other)
			-- an action of a replaced row can have removed this one
			if not tbl.rows[rowid] then
				return false
			end
		end
		touch(tx, tbl, rowid)
		if tbl.box.update then
			local was = if newId ~= rowid then rowid else false
			note(tx, tbl, "update", newId, tbl.rows[rowid], nv, was, sets)
		end
		if newId ~= rowid then
			touch(tx, tbl, newId)
			tbl:removeRow(rowid)
			tbl:addRow(newId, nv)
		else
			tbl:replaceRow(rowid, nv)
		end
		return true
	end

	-- The value a NULL takes in a NOT NULL column under OR REPLACE, the column's default, as
	-- in SQLite; nil when it has none, and the statement fails.
	local function replaceNull(orAction: string?, col)
		if orAction == "replace" then
			local d = defaultOf(col)
			return if d == NULL then nil else d
		end
		return nil
	end

	-- For each list of SET terms, the terms that set a NOT NULL column other than the row id's,
	-- and in ids those that set the row id.
	local notNullSets = setmetatable({}, { __mode = "k" })

	-- Sets the new values of a changed row. With orAction "ignore", a NULL in a NOT NULL column
	-- leaves the row as it is: returns false.
	local function applySets(tbl, nv, sets, values, orAction: string?): boolean
		-- as in SQLite, the row id comes first, then the NOT NULL constraints in the order of
		-- the columns, then values of the wrong type
		local nn = notNullSets[sets]
		if not nn then
			nn = { ids = {} }
			for i, s in sets do
				local ci = s.ci
				if ci == 0 or ci == tbl.pkCol then
					table.insert(nn.ids, i)
				elseif tbl.cols[ci].notnull then
					table.insert(nn, i)
				end
			end
			table.sort(nn, function(a, b)
				return sets[a].ci < sets[b].ci
			end)
			notNullSets[sets] = nn
		end
		for _, i in nn.ids do
			local ci, v = sets[i].ci, values[i]
			if ci == 0 then
				if v == NULL then
					fail("datatype mismatch: the row id can't be NULL")
				end
				local iv = convert(INT, v)
				if iv == nil then
					fail("datatype mismatch: the row id must be an integer")
				end
				nv[0] = iv
				if tbl.pkCol then
					nv[tbl.pkCol] = iv
				end
			else
				local col = tbl.cols[ci]
				if v == NULL then
					fail("datatype mismatch: %s.%s can't be NULL", tbl.name, col.name)
				end
				nv[ci] = store(tbl, col, v)
				nv[0] = nv[ci]
			end
		end
		-- the defaults that take the place of NULL, by term
		local filled = nil
		for _, i in ipairs(nn) do
			if values[i] == NULL then
				if orAction == "ignore" then
					return false
				end
				local col = tbl.cols[sets[i].ci]
				local d = replaceNull(orAction, col)
				if d == nil then
					fail("NOT NULL constraint failed: %s.%s", tbl.name, col.name)
				end
				filled = filled or {}
				filled[i] = d
			end
		end
		for i, s in sets do
			local ci, v = s.ci, values[i]
			if ci ~= 0 and ci ~= tbl.pkCol then
				if filled and filled[i] ~= nil then
					v = filled[i]
				end
				nv[ci] = if v == NULL then NULL else store(tbl, tbl.cols[ci], v)
			end
		end
		return true
	end

	-- The columns a SET list changes, as { ci }; with ctx, each with its compiled value, fn.
	local function compileSets(tbl, list, ctx)
		local sets, seen = {}, {}
		for i, s in list do
			local lname = string.lower(s.col)
			local ci = tbl.colIdx[lname]
			if ci == nil and ROWID_NAMES[lname] then
				ci = 0
			end
			if ci == nil then
				failAt(s.at, "no such column: %s", s.col)
			end
			if seen[ci] then
				failAt(s.at, "column %s is set twice", s.col)
			end
			seen[ci] = true
			sets[i] = { ci = ci, fn = ctx and compile(s.e, ctx) }
		end
		return sets
	end

	-- Whether an error is a broken UNIQUE, NOT NULL, or CHECK constraint that the statement's OR
	-- clause answers: after one, OR FAIL keeps the rows changed before it, as SQLite does (a
	-- value of the wrong type undoes them all). One marked nested isn't the clause's, nor is
	-- one that comes while a foreign key action runs (ctx.acting).
	local function isConstraintError(e, ctx): boolean
		local msg = type(e) == "table" and not e.nested and not ctx.acting and e.dbError
		return type(msg) == "string"
			and (
				string.find(msg, "^UNIQUE constraint failed") ~= nil
				or string.find(msg, "^NOT NULL constraint failed") ~= nil
				or string.find(msg, "^CHECK constraint failed") ~= nil
			)
	end

	-- The WITH tables a query and the ones inside it see: a frame per WITH clause, its parent
	-- the frame around it. A table is compiled when a query first reads it and worked out
	-- once per run of the query the WITH belongs to (the owner), or once in all when it reads
	-- no query around the owner. outer is the env the owner's last run started with.
	local function withFrame(with, parent, ownerScope, ownerParent)
		return {
			defs = with.byName,
			parent = parent,
			states = {},
			ownerScope = ownerScope,
			ownerParent = ownerParent,
			outer = nil,
		}
	end

	local function sourceScope(tbl, alias: string?)
		return { sources = { { tbl = tbl, alias = string.lower(alias or tbl.name) } } }
	end

	-- CHECK constraints: tbl.checks holds them (see Tbl:reset in db_storage.luau).

	-- The expression e of a CHECK constraint of tbl, compiled over a row of it.
	local function compileCheck(tbl, e, clock)
		return compile(e, { scope = sourceScope(tbl, nil), clock = clock, check = true })
	end

	-- Runs fn; a position in an error it raises, one in a constraint's text, is taken out, as it
	-- is none in the statement's.
	local function inCheck(fn, ...)
		local ok, res = pcall(fn, ...)
		if not ok then
			if type(res) == "table" then
				res.position = nil
			end
			error(res, 0)
		end
		return res
	end

	-- The expression of constraint c, read from its text the first time.
	local function checkExpr(c, clock)
		local e = c.e
		if not e then
			e = inCheck(P.parser.parseExpr, c.sql, clock)
			c.e = e
		end
		return e
	end

	-- The columns constraint c reads, as a set of their numbers, 0 for the row id.
	local function checkReads(tbl, c)
		local reads = c.reads
		if not reads then
			reads = {}
			for _, n in P.parser.columnRefs(c.e) do
				local ci = tbl.colIdx[string.lower(n.name)] or 0
				reads[if ci == tbl.pkCol then 0 else ci] = true
			end
			c.reads = reads
		end
		return reads
	end

	-- What tests a new row of tbl: every CHECK constraint, or with sets (an UPDATE's), the
	-- ones that read a column it sets, as in SQLite. nil when there is none to test. Compiled
	-- for each statement, so that its limits hold for them.
	local function prepareChecks(tbl, clock, sets)
		local list = tbl.checks
		if #list == 0 then
			return nil
		end
		local out = nil
		for _, c in list do
			local e = checkExpr(c, clock)
			local due = sets == nil
			if sets then
				local reads = checkReads(tbl, c)
				for _, s in sets do
					if reads[if s.ci == tbl.pkCol then 0 else s.ci] then
						due = true
						break
					end
				end
			end
			if due then
				out = out or {}
				table.insert(out, {
					fn = inCheck(compileCheck, tbl, e, clock),
					work = 1 + #c.sql // 16,
					name = c.name or c.sql,
				})
			end
		end
		return out
	end

	-- The name of the first of checks (from prepareChecks) that row vals breaks, or nil. NULL
	-- passes.
	local function brokenCheck(checks, vals, ck): string?
		local env = { vals }
		for _, c in checks do
			tickN(ck, c.work)
			local v = c.fn(env)
			if v ~= NULL and not truthy(v) then
				return c.name
			end
		end
		return nil
	end
	local CHECK_FAILED = "CHECK constraint failed: %s"

	-- Foreign key actions ----------------------------------------------------------------------
	--
	-- CASCADE, SET NULL, and SET DEFAULT change the rows that pointed at a row that is gone or
	-- has another key, right after it changes, and those rows' own actions run before the next
	-- one changes, as in SQLite. A row changed so keeps its own constraints, or the statement
	-- fails, whatever its OR clause says. ctx.steps holds what each action needs, made once per
	-- statement: by table for the rows that CASCADE deletes, { tbl, links (the keys that point
	-- at it, false for none) }, and by foreign key for the ones an action updates, { tbl, sets
	-- (the columns it sets, as compileSets gives them), checks (from prepareChecks), links
	-- (the keys that point at one of those columns) }.

	-- How many actions run inside each other, as in SQLite.
	local MAX_ACTIONS = 1000
	local TOO_DEEP = "too many levels of trigger recursion\nthe statement changes a chain of more "
		.. "than %d rows that point at each other"

	-- What a statement raises, before it runs again with a regex budget, when an action comes to
	-- a CHECK constraint that uses REGEXP and none is open.
	local NEEDS_REGEX = { dbError = "a CHECK constraint needs regex" }

	local function stepsOf(ctx)
		local steps = ctx.steps
		if not steps then
			steps = {}
			ctx.steps = steps
		end
		return steps
	end

	local function deleteStep(db, ctx, tbl)
		local steps = stepsOf(ctx)
		local step = steps[tbl]
		if not step then
			step = {
				tbl = tbl,
				links = if tbl == ctx.target then changing(db, ctx, tbl, nil) else linksTo(db, tbl),
			}
			steps[tbl] = step
		end
		return step
	end

	local function updateStep(db, ctx, link)
		local steps = stepsOf(ctx)
		local fk, tbl = link.fk, link.child
		local step = steps[fk]
		if not step then
			if not ctx.regexOpen and tbl:checksUseRegex() then
				error(NEEDS_REGEX, 0)
			end
			local sets = {}
			for i, c in fk.cs do
				sets[i] = { ci = c }
			end
			step = {
				tbl = tbl,
				sets = sets,
				checks = prepareChecks(tbl, ctx.clock, sets),
				links = linksTo(db, tbl, sets),
			}
			steps[fk] = step
		end
		return step
	end

	-- The sorted ids of the rows that link's key makes point at a row with the values old, or nil
	-- when there are none. Don't change the list (see lookup).
	local function pointingIds(link, old, ck)
		local key = indexKey(link.parentKey, old)
		chargeKeys()
		if key == nil then
			return nil
		end
		local tbl, ix = link.child, link.childIx
		if ix == "rowid" then
			local id = integer.tonumber(key)
			return if tbl.rows[id] then { id } else nil
		end
		local hit = ix.map[key]
		if hit == nil then
			return nil
		elseif ix.unique then
			return { hit }
		end
		local ids = ix.ids[key]
		if not ids then
			ids = sortedIds(hit, ck)
			ix.ids[key] = ids
		end
		return ids
	end

	-- Deletes the rows of table tbl with these ids, those that are still there.
	local function cascadeDelete(db, ctx, tx, tbl, ids, depth: number)
		local links = deleteStep(db, ctx, tbl).links
		for _, id in ids do
			tick(ctx.clock)
			if tbl.rows[id] then
				touch(tx, tbl, id)
				local old = tbl:removeRow(id)
				if tbl.box.delete then
					note(tx, tbl, "delete", id, old, false, false, false)
				end
				if links then
					afterRow(db, ctx, tx, links, old, nil, depth)
				end
			end
		end
	end

	-- Updates the columns of link's key in the rows with these ids, those that are still there:
	-- to the ones row new of the parent has, or to NULL or their defaults for those actions.
	local function cascadeUpdate(db, ctx, tx, link, ids, action: string, new, depth: number)
		local tbl, to = link.child, link.to
		local step = updateStep(db, ctx, link)
		local sets, checks, links = step.sets, step.checks, step.links
		local ck = ctx.clock
		for _, id in ids do
			tick(ck)
			local old = tbl.rows[id]
			if not old then
				continue
			end
			local values = table.create(#sets)
			for i, s in sets do
				values[i] = if action == "cascade"
					then new[to[i]]
					elseif action == "default" then defaultOf(tbl.cols[s.ci])
					else NULL
			end
			local nv = table.clone(old)
			applySets(tbl, nv, sets, values)
			local broken = checks and brokenCheck(checks, nv, ck)
			if broken then
				fail(CHECK_FAILED, broken)
			end
			updateRow(tx, tbl, id, nv, sets)
			if links then
				afterRow(db, ctx, tx, links, old, nv, depth)
			end
		end
	end

	-- After a row of the table that links (from changing or a step) point at went away (new is
	-- nil) or changed: fails when a RESTRICT key still points at old, then runs the actions.
	-- depth is how many actions this one is inside, nil for a row the statement changed itself.
	function afterRow(db, ctx, tx, links, old, new, depth: number?)
		local level = depth or 0
		if level >= MAX_ACTIONS then
			for _, link in ipairs(links) do
				if if new then link.fk.upd else link.fk.del then
					fail(TOO_DEEP, MAX_ACTIONS)
				end
			end
		end
		gone(links, old, new)
		if not links.acts then
			return
		end
		ctx.acting = true
		for _, link in ipairs(links) do
			local action = if new then link.fk.upd else link.fk.del
			if action and action ~= "restrict" and not (new and sameKey(link.to, old, new)) then
				local ids = pointingIds(link, old, ctx.clock)
				if ids and action == "cascade" and not new then
					cascadeDelete(db, ctx, tx, link.child, ids, level + 1)
				elseif ids then
					cascadeUpdate(db, ctx, tx, link, ids, action, new, level + 1)
				end
			end
		end
		if not depth then
			ctx.acting = nil
		end
	end

	-- OR REPLACE on a table with foreign key actions: replaces the row that each constraint in
	-- turn collides with, in SQLite's order. An action can bring back a collision that was
	-- passed already, which then fails.
	function replaceEach(db, ctx, tx, tbl, links, rowid: number, vals, selfId: number?)
		local function replace(only)
			local msg, other = tbl:conflict(rowid, vals, selfId, only)
			if msg then
				touch(tx, tbl, other)
				local old = tbl:removeRow(other)
				if tbl.box.delete then
					note(tx, tbl, "delete", other, old, false, false, false)
				end
				afterRow(db, ctx, tx, links, old, nil)
			end
		end
		replace("rowid")
		for i = #tbl.indexes, 1, -1 do
			if tbl.indexes[i].unique then
				replace(tbl.indexes[i])
			end
		end
		local msg = tbl:conflict(rowid, vals, selfId)
		if msg then
			fail("%s", msg)
		end
	end

	-- DROP TABLE of tbl: when foreign keys point at it, its rows are deleted first, in the order
	-- of their ids, with the actions and checks of a DELETE. Those rows count as none of the
	-- statement's changes. As in SQLite, a key that tbl no longer has doesn't count.
	local function dropTable(db, ctx, tx, tbl)
		local links = linksTo(db, tbl, nil, true)
		if links and tbl.count > 0 then
			ctx.target, ctx.links, ctx.allLinks = tbl, links, true
			local rows, log = tbl.rows, {}
			local ids = table.clone(tbl:ordered())
			for _, id in ids do
				log[id] = rows[id]
			end
			tx.t[tbl] = log
			for _, id in ids do
				tick(ctx.clock)
				local old = rows[id]
				if old then
					tbl:removeRow(id)
					afterRow(db, ctx, tx, links, old, nil)
				end
			end
			finishKeys(db, ctx, tx, tbl, db.lastInsertId)
		end
		commit(tx, tbl)
	end

	-- Compiles a SELECT once (see prepareSelect below), and a compound select.
	local prepareSelect, prepareSub, prepareCompound

	-- RETURNING: compiles its columns over the changed table, which it names by the table's own
	-- name, as SQLite does. Returns add(row), which adds the result row of one changed row
	-- (its new values, or its old ones for DELETE), and finish(), which puts the rows in res.
	local function prepareReturning(tbl, st, ctx, res)
		local list = st.returning
		if not list then
			return nil, nil
		end
		local scope = sourceScope(tbl, nil)
		local rctx = { scope = scope, params = ctx.params, clock = ctx.clock }
		local names, fns = {}, {}
		for _, c in list do
			if c.star then
				for ci, col in tbl.cols do
					table.insert(names, col.name)
					table.insert(fns, function(e)
						return e[1][ci]
					end)
				end
			else
				local name = c.alias
				local e = c.e
				if not name and e.k == "col" then
					local _, ci, src = findColumn(scope, e.tbl, e.name, false, e.s)
					if ci ~= 0 then
						name = src.tbl.cols[ci].name
					elseif tbl.pkCol then
						name = tbl.cols[tbl.pkCol].name
					else
						name = "rowid"
					end
				end
				table.insert(names, name or c.text)
				table.insert(fns, compile(e, rctx))
			end
		end
		local data, bytes = {}, 0
		local maxResult, maxBytes = ctx.maxResult, ctx.maxResultBytes
		local env = {}
		local function add(row)
			env[1] = row
			local vals = table.create(#fns)
			for i, f in fns do
				local v = f(env)
				vals[i] = v
				if type(v) == "string" then
					bytes += #v
				elseif type(v) == "userdata" then
					vals[i] = ownValue(v)
				end
			end
			if bytes > maxBytes then
				fail("query too large: its result holds more than %d bytes of text", maxBytes)
			end
			table.insert(data, vals)
			if #data > maxResult then
				fail("query too large: more than %d result rows", maxResult)
			end
		end
		local function finish()
			res.columns, res.data = names, data
		end
		return add, finish
	end

	local function runInsert(db, st, ctx, res, tx)
		if st.with then
			ctx.ctes = withFrame(st.with, nil, nil, nil)
		end
		local tbl = ctx.target or failAt(st.tableAt, "no such table: %s", st.table)
		local cols = tbl.cols
		local targets = {}
		if st.cols then
			local seen = {}
			for i, name in st.cols do
				local lname = string.lower(name)
				local ci = tbl.colIdx[lname]
				if ci == nil and ROWID_NAMES[lname] then
					ci = 0
				end
				if ci == nil then
					failAt(st.colsAt[i], "table %s has no column named %s", tbl.name, name)
				end
				if seen[ci] then
					failAt(st.colsAt[i], "column %s is given twice", name)
				end
				seen[ci] = true
				targets[i] = ci
			end
		elseif not st.defaultValues then
			for i = 1, #cols do
				targets[i] = i
			end
		end
		local up = st.upsert
		local target, usets, uwhere, uchecks
		if up then
			if up.target then
				local want = {}
				local n = 0
				for i, name in up.target do
					local lname = string.lower(name)
					local ci = tbl.colIdx[lname] or (ROWID_NAMES[lname] and 0)
					if ci == nil then
						failAt(up.targetAt[i], "no such column: %s", name)
					end
					want[ci] = true
					n += 1
				end
				if n == 1 and (want[0] or (tbl.pkCol and want[tbl.pkCol])) then
					target = "rowid"
				else
					for _, ix in tbl.indexes do
						if ix.unique and #ix.cols == n then
							local all = true
							for _, c in ix.cols do
								if not want[c] then
									all = false
								end
							end
							if all then
								target = ix
								break
							end
						end
					end
				end
				if not target then
					fail("ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint")
				end
			end
			if not up.nothing then
				local alias = string.lower(st.alias or tbl.name)
				local uctx = {
					scope = {
						sources = { { tbl = tbl, alias = alias } },
						excluded = { tbl = tbl },
					},
					params = ctx.params,
					clock = ctx.clock,
				}
				usets = compileSets(tbl, up.sets, uctx)
				uwhere = up.where and compile(up.where, uctx)
				uchecks = prepareChecks(tbl, ctx.clock, usets)
			end
		end
		local vctx = { scope = { sources = {} }, params = ctx.params, clock = ctx.clock }
		local pk = tbl.pkCol
		local ck = ctx.clock
		local orAction = st.orAction
		-- the NOT NULL columns other than the row id's
		local notnull = {}
		for ci, col in cols do
			if ci ~= pk and col.notnull then
				table.insert(notnull, ci)
			end
		end
		local checks = prepareChecks(tbl, ck, nil)
		local returned, finish = prepareReturning(tbl, st, ctx, res)
		if #tbl.fkeys > 0 then
			ctx.keys = tbl.fkeys
			-- whether SQLite checks the keys of the one row before it adds it: not with
			-- RETURNING, nor when a conflict could delete a row or change a key
			ctx.oneRow = function(): boolean
				if st.select or #st.rows ~= 1 or st.returning then
					return false
				elseif orAction == "replace" then
					for _, ci in targets do
						if ci == 0 or ci == pk then
							return false
						end
					end
					for _, ix in tbl.indexes do
						if ix.unique then
							return false
						end
					end
				end
				if usets then
					local ok, links = pcall(changing, db, ctx, tbl, usets)
					return #keysSet(tbl, usets) == 0 and not (ok and links and #links > 0)
				end
				return true
			end
		end
		-- an upsert's change of the row other that vals collides with
		local function changeExisting(other: number, vals)
			local existing = tbl.rows[other]
			local env = { existing, excluded = vals }
			if uwhere and not truthy(uwhere(env)) then
				return
			end
			local values = {}
			for i, s in usets do
				values[i] = s.fn(env)
			end
			local nv = table.clone(existing)
			applySets(tbl, nv, usets, values)
			local broken = uchecks and brokenCheck(uchecks, nv, ck)
			if broken then
				fail(CHECK_FAILED, broken)
			end
			changing(db, ctx, tbl, usets)
			updateRow(tx, tbl, other, nv, usets)
			if ctx.links then
				afterRow(db, ctx, tx, ctx.links, existing, nv)
			end
			res.changes += 1
			if returned then
				returned(nv)
			end
		end
		-- the rows of INSERT ... SELECT, all worked out before the first one goes in, as are
		-- values with subqueries
		local early
		if st.select then
			local was = ctx.readOnly
			ctx.readOnly = true
			-- as many rows as the statement may add, with no more text than a table holds
			local caps = { rows = tx.max, bytes = MAX_TABLE_BYTES }
			local runIt, names = prepareSelect(db, st.select, ctx, nil, ctx.ctes, false, caps)
			local want = if st.cols then #targets else #cols
			if #names ~= want then
				if st.cols then
					fail("%d values for %d columns", #names, want)
				end
				fail("table %s has %d columns but %d values were supplied", tbl.name, want, #names)
			end
			early = runIt(nil)
			ctx.readOnly = was
		elseif st.valuesRead then
			early = {}
			for r, row in st.rows do
				tick(ck)
				local vs = {}
				for j, x in row do
					vs[j] = compile(x, vctx)({})
				end
				early[r] = vs
			end
		end
		local count = if st.select then #early else #st.rows
		-- adds row r, or raises
		local function insertRow(r: number)
			tick(ck)
			local row = if st.select then early[r] else st.rows[r]
			if not st.select and not st.defaultValues and #row ~= #targets then
				if st.cols then
					failAt(row[1].s, "%d values for %d columns", #row, #targets)
				end
				failAt(
					row[1].s,
					"table %s has %d columns but %d values were supplied",
					tbl.name,
					#cols,
					#row
				)
			end
			local vals = table.create(#cols)
			local given = {}
			local rowidV
			for j, ci in targets do
				local v = if early then early[r][j] else compile(row[j], vctx)({})
				if ci == 0 then
					rowidV = v
				else
					vals[ci] = v
					given[ci] = true
				end
			end
			for ci, col in cols do
				if not given[ci] then
					vals[ci] = defaultOf(col)
				end
			end
			if pk and vals[pk] ~= NULL then
				rowidV = vals[pk]
			end
			local rowid
			local chosen = rowidV ~= nil and rowidV ~= NULL
			if chosen then
				local iv = convert(INT, rowidV)
				if iv == nil then
					if pk then
						fail(
							"cannot store %s value in INTEGER column %s.%s",
							KIND_TYPE[kindOf(rowidV)] or "?",
							tbl.name,
							cols[pk].name
						)
					end
					fail("datatype mismatch: the row id must be an integer")
				end
				rowid = integer.tonumber(iv)
				if math.abs(rowid) > MAX_ROWID then
					fail("row id %s is out of range", tostring(iv))
				end
			else
				rowid = tbl:nextRowid()
			end
			noteSeq(tx, tbl, rowid)
			-- as in SQLite, the NOT NULL constraints come first, then the row id's (outside an
			-- upsert), then the values' types, then the UNIQUE constraints; with CHECK
			-- constraints, those come after the types and the row id's after them; a new row id
			-- is never taken
			for _, ci in notnull do
				if vals[ci] == NULL then
					local col = cols[ci]
					if orAction == "ignore" then
						return
					end
					local d = replaceNull(orAction, col)
					if d == nil then
						fail("NOT NULL constraint failed: %s.%s", tbl.name, col.name)
					end
					vals[ci] = d
				end
			end
			if chosen and not up and not checks and orAction ~= "replace" and tbl.rows[rowid] then
				if orAction == "ignore" then
					return
				end
				fail("%s", tbl:constraintName(nil))
			end
			for ci, col in cols do
				if ci == pk then
					vals[ci] = toInt(rowid)
				else
					local v = vals[ci]
					if v ~= NULL then
						vals[ci] = store(tbl, col, v)
					end
				end
			end
			vals[0] = toInt(rowid)
			local broken = checks and brokenCheck(checks, vals, ck)
			if broken then
				if orAction == "ignore" then
					return
				end
				fail(CHECK_FAILED, broken)
			end
			-- as in SQLite, the constraint that ON CONFLICT names comes before the others, which
			-- are left to the OR clause
			local msg, other = tbl:conflict(rowid, vals, nil, target)
			local upserts = up ~= nil
			if target and not msg then
				msg, other = tbl:conflict(rowid, vals, nil)
				upserts = false
			end
			if msg then
				if upserts then
					if up.nothing then
						return
					elseif orAction ~= "fail" and orAction ~= "rollback" then
						changeExisting(other, vals)
						return
					end
					local ok, err = pcall(changeExisting, other, vals)
					if not ok then
						-- as in SQLite, the OR clause is only for the new row
						if type(err) == "table" then
							err.nested = true
						end
						error(err, 0)
					end
					return
				elseif orAction == "ignore" then
					return
				elseif orAction ~= "replace" then
					fail("%s", msg)
				end
				replaceConflicts(tx, tbl, rowid, vals, nil, msg, other)
			end
			touch(tx, tbl, rowid)
			tbl:addRow(rowid, vals)
			if tbl.box.insert then
				note(tx, tbl, "insert", rowid, false, vals, false, false)
			end
			res.changes += 1
			db.lastInsertId = toInt(rowid)
			if returned then
				returned(vals)
			end
		end
		for r = 1, count do
			if orAction == "fail" then
				-- a broken constraint stops the statement and keeps the rows before it
				local ok, err = pcall(insertRow, r)
				if not ok then
					if not isConstraintError(err, ctx) then
						error(err, 0)
					end
					keepFailed(tx, res, err)
					return
				end
			else
				insertRow(r)
			end
		end
		if finish then
			finish()
		end
	end

	local function matchingIds(tbl, where, ctx)
		local conj = compileTerms(where, ctx)
		local wf = whereOf(conj)
		local plan = planSource(tbl, 1, conj, ctx)
		local ids = plan and plan({}) or nil
		if ids == nil then
			ids = tbl:ordered()
		end
		local out = {}
		local env = {}
		local rows = tbl.rows
		for _, id in ids do
			local v = rows[id]
			if v then
				budgetScan(ctx)
				env[1] = v
				if not wf or truthy(wf(env)) then
					table.insert(out, id)
				end
			end
		end
		return out
	end

	-- UPDATE ... FROM: the changed table and the FROM tables as one SELECT of the changed
	-- row's id and the new values, worked out in full before any row changes. Each changed row
	-- takes the first row it matches. Returns { { id, value, ... } }.
	local function updateFromRows(db, st, ctx, tbl, sets)
		local alias = st.alias or tbl.name
		local lalias = string.lower(alias)
		for _, f in st.from do
			local name = f.alias or f.table
			if name and string.lower(name) == lalias then
				failAt(f.at, "target object/alias may not appear in FROM clause: %s", name)
			end
		end
		-- the row id by a name that no column of the table has
		local rid
		for name in ROWID_NAMES do
			if not tbl.colIdx[name] then
				rid = name
				break
			end
		end
		if not rid then
			fail("no such column: rowid")
		end
		local cols = { { e = { k = "col", tbl = alias, name = rid, h = 1 } } }
		for i, s in st.sets do
			cols[i + 1] = { e = s.e }
		end
		local from = { { table = tbl.name, tblObj = tbl, alias = st.alias, join = "first" } }
		for i, f in st.from do
			local g = table.clone(f)
			if i == 1 then
				g.join = "cross"
			end
			from[i + 1] = g
		end
		local sel = { k = "select", cols = cols, from = from, order = {}, where = st.where }
		sel.noAgg = true
		local was = ctx.readOnly
		ctx.readOnly = true
		-- the rows visited bound the matches; their text is bound as a table's is
		local caps = { rows = ctx.maxScan, bytes = MAX_TABLE_BYTES }
		local runIt = prepareSelect(db, sel, ctx, nil, ctx.ctes, false, caps)
		local rows = runIt(nil)
		ctx.readOnly = was
		local out, seen = {}, {}
		for _, r in rows do
			local id = integer.tonumber(r[1])
			if not seen[id] then
				seen[id] = true
				table.insert(out, r)
			end
		end
		return out
	end

	local function runUpdate(db, st, ctx, res, tx)
		if st.with then
			ctx.ctes = withFrame(st.with, nil, nil, nil)
		end
		local tbl = ctx.target or failAt(st.tableAt, "no such table: %s", st.table)
		local orAction = st.orAction
		local sets
		local returned, finish
		-- each row to change as { id, values }
		local work
		if st.from then
			sets = compileSets(tbl, st.sets, nil)
			returned, finish = prepareReturning(tbl, st, ctx, res)
			work = updateFromRows(db, st, ctx, tbl, sets)
		else
			ctx.scope = sourceScope(tbl, st.alias)
			sets = compileSets(tbl, st.sets, ctx)
			returned, finish = prepareReturning(tbl, st, ctx, res)
			work = matchingIds(tbl, st.where, ctx)
		end
		local checks = prepareChecks(tbl, ctx.clock, sets)
		if #work > 0 then
			changing(db, ctx, tbl, sets)
			if #tbl.fkeys > 0 then
				ctx.keys = keysSet(tbl, sets)
			end
		end
		local env = {}
		local ck = ctx.clock
		local function updateOne(item)
			local id, values
			if st.from then
				id = integer.tonumber(item[1])
				values = table.move(item, 2, #item, 1, {})
			else
				id = item
			end
			local old = tbl.rows[id]
			if not old then
				return
			end
			tick(ck)
			if not values then
				env[1] = old
				values = {}
				for i, s in sets do
					values[i] = s.fn(env)
				end
			end
			local nv = table.clone(old)
			if not applySets(tbl, nv, sets, values, orAction) then
				return
			end
			local broken = checks and brokenCheck(checks, nv, ck)
			if broken then
				if orAction == "ignore" then
					return
				end
				fail(CHECK_FAILED, broken)
			end
			if not updateRow(tx, tbl, id, nv, sets, orAction) then
				return
			end
			if ctx.links then
				afterRow(db, ctx, tx, ctx.links, old, nv)
			end
			res.changes += 1
			if returned then
				returned(nv)
			end
		end
		for _, item in work do
			if orAction == "fail" then
				-- a broken constraint stops the statement and keeps the rows before it
				local ok, err = pcall(updateOne, item)
				if not ok then
					if not isConstraintError(err, ctx) then
						error(err, 0)
					end
					keepFailed(tx, res, err)
					return
				end
			else
				updateOne(item)
			end
		end
		if finish then
			finish()
		end
	end

	local function runDelete(db, st, ctx, res, tx)
		if st.with then
			ctx.ctes = withFrame(st.with, nil, nil, nil)
		end
		local tbl = db:findTable(st.table) or failAt(st.tableAt, "no such table: %s", st.table)
		ctx.target = tbl
		ctx.scope = sourceScope(tbl, st.alias)
		local returned, finish = prepareReturning(tbl, st, ctx, res)
		local ids = matchingIds(tbl, st.where, ctx)
		local ck = ctx.clock
		local links = #ids > 0 and changing(db, ctx, tbl, nil)
		for _, id in ids do
			local old = tbl.rows[id]
			if old then
				tick(ck)
				touch(tx, tbl, id)
				tbl:removeRow(id)
				if tbl.box.delete then
					note(tx, tbl, "delete", id, old, false, false, false)
				end
				if links then
					afterRow(db, ctx, tx, links, old, nil)
				end
				res.changes += 1
				-- the old values, read once the row is gone, as SQLite does
				if returned then
					returned(old)
				end
			end
		end
		if finish then
			finish()
		end
	end

	-- SELECT ------------------------------------------------------------------------------

	-- s, for a key, counted as work by its length when it is long, as a key copies it.
	local function chargeText(s: string): string
		if #s > 256 then
			charge(#s)
		end
		return s
	end

	-- A value as a part of a group key: values that SQLite groups together, and only those,
	-- have the same part.
	local function keyPart(v): string
		local t = typeof(v)
		if t == "string" then
			return "s" .. chargeText(v)
		end
		-- a whole REAL in the 64-bit range keys as the INTEGER it equals, so 2^53 and 2^53.0
		-- share a group
		if
			t == "number"
			and v == math.floor(v)
			and v >= -9.2233720368547758e18
			and v < 9.2233720368547758e18
		then
			return "i" .. string.format("%d", v)
		end
		return chargeText(encodeValue(v))
	end

	local function groupKey(vals): string
		if #vals == 1 then
			return keyPart(vals[1])
		end
		local parts = table.create(#vals)
		for i, v in vals do
			local p = keyPart(v)
			parts[i] = #p .. ":" .. p
		end
		return table.concat(parts)
	end

	-- The most terms, result columns, or aggregates a row may have that count only toward
	-- the checks every few hundred rows.
	local FEW_TERMS = 8

	-- Each comparison counts as one unit of work for each term (see tick).
	local function rowLess(terms, ck)
		local w = #terms
		return function(x, y)
			local u = ck.n + w
			ck.n = u
			if u % 256 < w and os.clock() > ck.deadline then
				overTime(ck)
			end
			local kx, ky = x.keys, y.keys
			for i, t in terms do
				local a, b = kx[i], ky[i]
				if t.nulls and (a == NULL) ~= (b == NULL) then
					return (a == NULL) == (t.nulls == "first")
				end
				local c = compare(a, b)
				if c ~= 0 then
					if t.desc then
						return c > 0
					end
					return c < 0
				end
			end
			return x.seq < y.seq
		end
	end

	local function ordinal(i: number): string
		return i .. (if i == 1 then "st" elseif i == 2 then "nd" elseif i == 3 then "rd" else "th")
	end

	-- What compile keeps of the alias expressions of a WHERE or ON: each expression's
	-- compiled form from fns (the result columns'), false to compile it once there, or true
	-- to compile it for each use (see FRESH).
	local function aliasMemo(aliases, fns)
		local memo = {}
		for lname, a in aliases do
			memo[a] = if FRESH[a] then true elseif fns then fns[lname] else false
		end
		return memo
	end

	-- An ORDER BY or GROUP BY holds at most LIMITS.terms terms, as in SQLite.
	local function checkTerms(list, kind: string)
		if #list > LIMITS.terms then
			fail("too many terms in %s BY clause", kind)
		end
	end

	-- An ORDER BY term that is a name alone, inside any parentheses and COLLATE (which SQLite
	-- looks through to find an alias), or nil.
	local function bareName(e)
		while e.k == "paren" or e.k == "collate" do
			e = e.a
		end
		return if e.k == "col" and not e.tbl then e else nil
	end

	-- Whether n calls no function and runs no subquery, so that leaving it out changes nothing.
	local PLAIN = { lit = true, param = true, col = true }
	local PLAIN_ONE = { paren = true, collate = true, un = true, isnull = true, cast = true }
	PLAIN_ONE["not"] = true
	local function isPlain(n): boolean
		local k = n.k
		if PLAIN[k] then
			return true
		elseif PLAIN_ONE[k] then
			return isPlain(n.a)
		elseif k == "bin" then
			return (n.op == "+" or n.op == "-" or n.op == "*" or n.op == "/" or n.op == "%")
				and isPlain(n.a)
				and isPlain(n.b)
		end
		return (k == "cmp" or k == "is" or k == "and" or k == "or")
			and isPlain(n.a)
			and isPlain(n.b)
	end

	-- Whether ORDER BY term e, compiled as t, is the row id of the first source of a SELECT, itself
	-- or through the result column it names.
	local function isRowid(e, t, outCols, scope): boolean
		local src = scope.sources[1]
		local ci
		if t.col then
			local oc = outCols[t.col]
			e, ci = oc.e, oc.ci
		end
		if e then
			while e.k == "paren" or e.k == "collate" do
				e = e.a
			end
			if e.k ~= "col" then
				return false
			end
			local _, c, _, depth = findColumn(scope, e.tbl, e.name, true, e.s)
			if depth ~= 0 then
				return false
			end
			ci = c
		end
		return ci == 0 or (ci ~= nil and ci == src.tbl.pkCol)
	end

	-- The result column an ORDER BY or GROUP BY term names by number, as SQLite reads one: an
	-- integer of at most 32 bits, inside any parentheses, COLLATE, and unary + and -. Nil for
	-- any other term, which is an expression (a constant one sorts nothing).
	local function termNumber(e): number?
		local neg = false
		while true do
			local k = e.k
			if k == "paren" or k == "collate" or (k == "un" and e.op == "+") then
				e = e.a
			elseif k == "un" and e.op == "-" then
				neg = not neg
				e = e.a
			else
				break
			end
		end
		-- TRUE and FALSE are constants, not numbers
		if e.k ~= "lit" or e.bool or not isInt(e.v) then
			return nil
		end
		local v = integer.tonumber(e.v)
		if v > 2147483647 or v < -2147483647 then
			return nil
		end
		return if neg then -v else v
	end

	-- The affinity of result column i of a prepared SELECT, which only subqueries ask for: for a
	-- compound select, that of its last SELECT, as SQLite gives IN and scalar subqueries.
	-- The other results are as affinityOf's, for one SELECT.
	local function resultAffinity(sel, i: number): (string?, boolean?, boolean?)
		local parts = sel.scope.parts
		if parts then
			return resultAffinity(parts[#parts], i)
		end
		local oc = sel.outCols[i]
		if oc.e then
			return affinityOf(oc.e, sel.scope)
		end
		return colAffinity(oc.src, oc.ci)
	end

	-- The affinity of a scalar subquery or of IN (SELECT ...), sel its prepared SELECT, as
	-- affinityOf gives it. A compound select's rows come from several SELECTs.
	local function subAffinity(sel): (string?, boolean?, boolean?)
		local aff, mixed, real = resultAffinity(sel, 1)
		return aff, mixed or sel.scope.parts ~= nil, real
	end

	-- Result column names made unique as SQLite makes the columns of a subquery in FROM, a
	-- view, or CREATE TABLE ... AS: a, a:1, a:2, and columnN for true and false. Returns the
	-- names and their index by lowercase name.
	local function uniqueNames(names)
		local out, colIdx = table.create(#names), {}
		for i, name in names do
			local lname = string.lower(name)
			if lname == "true" or lname == "false" then
				name = "column" .. i
			end
			local n = name
			local cnt = 0
			while colIdx[string.lower(n)] do
				cnt += 1
				n = (string.match(name, "^(.-):%d*$") or name) .. ":" .. cnt
			end
			colIdx[string.lower(n)] = i
			out[i] = n
		end
		return out, colIdx
	end

	-- The kinds of value expression n of a SELECT (scope its scope) can give, as SQLite's
	-- sqlite3ExprDataType sees them, as bits: 1 numbers, 2 text, 4 blobs.
	local function dataType(n, scope): number
		local k = n.k
		if k == "paren" or k == "collate" or (k == "un" and n.op == "+") then
			return dataType(n.a, scope)
		elseif k == "lit" then
			local v = n.v
			return if v == NULL then 0 elseif type(v) == "string" then 2 else 1
		elseif k == "bin" and n.op == "||" then
			return 6
		elseif k == "param" or k == "call" then
			return 7
		elseif k == "col" or k == "subq" or k == "cast" then
			local aff = affinityOf(n, scope)
			return if aff == "num" then 5 elseif aff == "text" then 6 else 7
		elseif k == "case" then
			local m = 0
			for _, w in n.whens do
				m = bit32.bor(m, dataType(w[2], scope))
			end
			if n.els then
				m = bit32.bor(m, dataType(n.els, scope))
			end
			return m
		end
		return 1
	end

	-- The affinity of column i of a subquery in FROM or a WITH table made by the SELECTs parts,
	-- and whether it is mixed and real, as affinityOf gives them. It is the first SELECT's, as in
	-- SQLite, but "blob" when a later SELECT's column can give text where the first's is
	-- numeric, or numbers where it is text. In a compound select, a first CAST as REAL makes no
	-- real column.
	local function derivedAffinity(parts, i: number): (string?, boolean?, boolean?)
		local aff, mixed, real = resultAffinity(parts[1], i)
		if aff == nil or #parts == 1 then
			return aff, mixed, real
		end
		local first = parts[1].outCols[i].e
		while first and first.k == "paren" do
			first = first.a
		end
		if first and first.k == "cast" then
			real = false
		end
		local m = 0
		for j = 2, #parts do
			local p = parts[j]
			local oc = p.outCols[i]
			local _, also = resultAffinity(p, i)
			mixed = mixed or also
			if oc.e then
				m = bit32.bor(m, dataType(oc.e, p.scope))
			else
				local a = colAffinity(oc.src, oc.ci)
				m = bit32.bor(m, if a == "num" then 5 elseif a == "text" then 6 else 7)
			end
		end
		if
			(aff == "text" and bit32.band(m, 1) ~= 0) or (aff == "num" and bit32.band(m, 2) ~= 0)
		then
			return "blob"
		end
		return aff, mixed, real
	end

	-- Gives a derived table's column an affinity, as colAffinity reads it.
	local function setAffinity(col, aff: string?, mixed: boolean?, real: boolean?)
		col.type = if aff == "num" then INT elseif aff == "text" then TEXT else nil
		col.blob = aff == "blob"
		col.mixed = mixed
		col.real = real
	end

	-- Rows (a list) of a derived table with the integers in its real columns turned into REALs,
	-- as SQLite reads them. A row that changes is copied.
	local function withReals(cols, rows, ck)
		local reals = nil
		for i, col in cols do
			if col.real then
				reals = reals or {}
				table.insert(reals, i)
			end
		end
		if not reals then
			return rows
		end
		local out = rows
		for j, r in rows do
			tickN(ck, #reals)
			local own = r
			for _, i in reals do
				local v = r[i]
				if isInt(v) then
					if own == r then
						own = table.clone(r)
					end
					own[i] = asReal(v)
				end
			end
			if own ~= r then
				if out == rows then
					out = table.clone(rows)
				end
				out[j] = own
			end
		end
		return out
	end

	-- A subquery in FROM as a table: its rows are the subquery's result, filled each time the
	-- query around it runs (once, when it reads no outer query). Its column names are made
	-- unique by uniqueNames, and ck is the statement's clock.
	local function derivedTable(sub, names, ck)
		local cols = {}
		local unique, colIdx = uniqueNames(names or sub.names)
		local parts = sub.scope.parts or { sub }
		for i, n in unique do
			local col = { name = n, type = nil, blob = false, mixed = nil, real = nil }
			setAffinity(col, derivedAffinity(parts, i))
			cols[i] = col
		end
		return {
			name = "",
			cols = cols,
			colIdx = colIdx,
			indexes = {},
			rows = {},
			ids = {},
			count = 0,
			nulls = table.create(#cols, NULL),
			noRowid = true,
			ordered = function(self)
				return self.ids
			end,
			nullValues = function(self)
				return self.nulls
			end,
			-- makes rows (a list) the table's rows, in that order
			fill = function(self, rows)
				rows = withReals(self.cols, rows, ck)
				local ids = table.create(#rows)
				for i in rows do
					ids[i] = i
				end
				self.rows, self.ids, self.count = rows, ids, #rows
			end,
		}
	end

	-- The WHERE of a SELECT of nsrc sources (its AND terms, compiled in scope): returns the
	-- check of the terms that read the last source (or can't be placed), and the other terms
	-- by the source after which they can be checked, { [level] = { check } }, or nil when
	-- there are none, so that a join drops a row as soon as the sources it reads are set.
	local function splitWhere(terms, scope, nsrc: number)
		if nsrc < 2 then
			return whereOf(terms), nil
		end
		local last, byLevel = {}, nil
		for _, t in terms do
			local level = nsrc
			for l = 1, nsrc - 1 do
				if independent(t.n, scope, l + 1) then
					level = l
					break
				end
			end
			if level < nsrc then
				byLevel = byLevel or {}
				local list = byLevel[level]
				if not list then
					list = {}
					byLevel[level] = list
				end
				table.insert(list, t.f)
			else
				table.insert(last, t)
			end
		end
		return whereOf(last), byLevel
	end

	-- Whether a SELECT groups its rows: by GROUP BY, or by an aggregate in its result, HAVING
	-- or ORDER BY.
	local function isGrouped(st): boolean
		if st.group ~= nil or (st.having and hasAgg(st.having)) then
			return true
		end
		for _, c in st.cols do
			if c.e and hasAgg(c.e) then
				return true
			end
		end
		for _, o in st.order do
			if hasAgg(o.e) then
				return true
			end
		end
		return false
	end

	-- Whether count(*) of a whole table answers a grouped SELECT, with no scan.
	local function countOnlyOf(agg: boolean, nsrc: number, where, on1, gfns, aggs): boolean
		if not agg or nsrc ~= 1 or where or on1 or #gfns > 0 or #aggs == 0 then
			return false
		end
		for _, a in aggs do
			if not a.star then
				return false
			end
		end
		return true
	end

	-- LIMIT and OFFSET take integers; text is read as a number first, as in SQLite
	local function bound(node, what: string, params): number
		local v = evalConst(node, params)
		v = if type(v) == "string" then wholeNumber(v) or NULL else numeric(v)
		if v ~= NULL and typeof(v) == "number" then
			v = intFromReal(v) or NULL
		end
		if v == NULL or not isInt(v) then
			fail("datatype mismatch: %s must be an integer", what)
		end
		return integer.tonumber(v)
	end

	-- Runs the subqueries in FROM that haven't run yet, or that read the queries around them
	-- (outer is the env those read) or call a volatile function, into their tables, and the
	-- WITH tables they read that haven't been worked out yet.
	local function fillDerived(derived, outer)
		for _, d in derived do
			local w = d.with
			if w then
				if not w.filled then
					w.fill()
					w.filled = true
				end
			elseif not d.filled or d.sub.scope.correlated or d.sub.scope.volatile then
				d.tbl:fill(d.sub.run(outer))
				d.filled = true
			end
		end
	end

	------------------------------------------------------------------------------
	-- WITH

	local function findWith(frame, name: string)
		if not frame then
			return nil, nil
		end
		local lname = string.lower(name)
		while frame do
			local def = frame.defs[lname]
			if def then
				return frame, def
			end
			frame = frame.parent
		end
		return nil, nil
	end

	local EXPR_POS = { s = true, e = true, h = true, written = true, te = true, cs = true }

	-- Whether two expression trees are the same, wherever they are in the statement.
	local function sameExpr(a, b): boolean
		if type(a) ~= "table" or type(b) ~= "table" then
			return a == b
		end
		for k, v in a do
			if not EXPR_POS[k] and not sameExpr(v, b[k]) then
				return false
			end
		end
		for k in b do
			if not EXPR_POS[k] and a[k] == nil then
				return false
			end
		end
		return true
	end

	-- The result column of a SELECT (its compiled form sub) an ORDER BY term of a recursive
	-- WITH table names: by alias, or as the same expression or column.
	local function orderColumn(e, sub): number?
		-- a name inside parentheses and COLLATE (BINARY, the only one) is the name
		local bare = e
		while bare.k == "paren" or bare.k == "collate" do
			bare = bare.a
		end
		if bare.k == "col" and not bare.tbl then
			local lname = string.lower(bare.name)
			for i, oc in sub.outCols do
				if oc.alias == lname then
					return i
				end
			end
		end
		local si, ci
		if bare.k == "col" then
			local ok, s, c, _, depth = pcall(findColumn, sub.scope, bare.tbl, bare.name)
			if ok and depth == 0 then
				si, ci = s, c
			end
		end
		for i, oc in sub.outCols do
			if oc.e then
				if sameExpr(oc.e, e) or (bare ~= e and sameExpr(oc.e, bare)) then
					return i
				end
				if si and oc.e.k == "col" then
					local ok, s, c, _, depth = pcall(findColumn, sub.scope, oc.e.tbl, oc.e.name)
					if ok and depth == 0 and s == si and c == ci then
						return i
					end
				end
			elseif si and oc.src == sub.scope.sources[si] and oc.ci == ci then
				return i
			end
		end
		return nil
	end

	-- The min() and max() aggregates of a grouped SELECT whose rows its bare columns read, by
	-- index in aggs, in SQLite's order: those of the result columns (the first nCols of aggs),
	-- then ORDER BY's (after the first nHaving), then HAVING's, each expression once. nil when
	-- there are none.
	local function extremeAggs(aggs, nCols: number, nHaving: number)
		local list = nil
		local function add(i: number)
			local a = aggs[i]
			if a.name ~= "min" and a.name ~= "max" then
				return
			end
			for _, j in list or NO_IDS do
				if sameExpr(aggs[j].node, a.node) then
					return
				end
			end
			list = list or {}
			table.insert(list, i)
		end
		for i = 1, nCols do
			add(i)
		end
		for i = nHaving + 1, #aggs do
			add(i)
		end
		for i = nCols + 1, nHaving do
			add(i)
		end
		return list
	end

	local function rowTextBytes(row): number
		local n = 0
		for _, v in row do
			if type(v) == "string" then
				n += #v
			end
		end
		return n
	end

	-- A recursive WITH table: the initial SELECTs' rows go in a queue (ordered by the table's
	-- ORDER BY, else first in, first out); each row taken from it is one of the table's rows,
	-- and the recursive SELECTs then run, in order, with that row as the table, adding their
	-- rows to the queue, until the queue is empty or the table has LIMIT rows. With UNION, a
	-- row that has been in the queue before doesn't go in again.
	local function compileRecursive(db, def, frame, ctx, state)
		local init = prepareSub(db, def.sel, ctx, frame.ownerParent, frame)
		local names = init.names
		if def.cols then
			if #def.cols ~= #names then
				fail("table %s has %d values for %d columns", def.name, #names, #def.cols)
			end
			names = def.cols
		end
		-- the SELECTs in their order, which ORDER BY terms are looked up in
		local subs = if init.scope.parts then table.clone(init.scope.parts) else { init }
		local nInit = #subs
		local ck = ctx.clock
		local tbl, working = derivedTable(init, names, ck), derivedTable(init, names, ck)
		for _, r in def.recs do
			if isGrouped(r) then
				fail("recursive aggregate queries not supported")
			end
		end
		local recs = table.create(#def.recs)
		local function prepareRecs()
			state.working = working
			for i, r in def.recs do
				local rec = prepareSub(db, r, ctx, frame.ownerParent, frame)
				if #rec.names ~= #names then
					fail(
						"SELECTs to the left and right of %s do not have the same number of "
							.. "result columns",
						if def.distinct then "UNION" else "UNION ALL"
					)
				end
				recs[i], subs[nInit + i] = rec, rec
			end
			state.working = nil
		end
		prepareRecs()
		-- a column's affinity comes from the recursive SELECTs too, which read the table: as in
		-- SQLite, each column's is worked out in order, while the later ones have none yet
		local cols = working.cols
		local before = table.create(#cols)
		for i, col in cols do
			before[i] = table.clone(col)
		end
		for _, col in cols do
			setAffinity(col, nil, nil)
		end
		local changed = false
		for i, col in cols do
			setAffinity(col, resultAffinity(subs[1], i))
			local aff, mixed, real = derivedAffinity(subs, i)
			setAffinity(col, aff, mixed, real)
			setAffinity(tbl.cols[i], aff, mixed, real)
			local was = before[i]
			if col.type ~= was.type or col.blob ~= was.blob or col.mixed ~= was.mixed then
				changed = true
			end
		end
		if changed then
			prepareRecs()
		end
		local correlated = init.scope.correlated
		for _, rec in recs do
			if rec.scope.correlated then
				correlated = true
			end
		end
		local terms = {}
		checkTerms(def.order, "ORDER")
		for i, o in def.order do
			local e, col = o.e, termNumber(o.e)
			if col then
				if col < 1 or col > #names then
					failAt(
						e.s,
						"%s ORDER BY term out of range - should be between 1 and %d",
						ordinal(i),
						#names
					)
				end
			else
				for _, sub in subs do
					col = orderColumn(e, sub)
					if col then
						break
					end
				end
				if not col then
					failAt(
						e.s,
						"%s ORDER BY term does not match any column in the result set",
						ordinal(i)
					)
				end
			end
			terms[i] = { col = col, desc = o.desc, nulls = o.nulls }
		end
		local limit = if def.limit then bound(def.limit, "LIMIT", ctx.params) else -1
		local offset = if def.limit and def.offset
			then math.max(0, bound(def.offset, "OFFSET", ctx.params))
			else 0
		local maxRows, maxBytes = ctx.maxResult, ctx.maxResultBytes
		local less = #terms > 0 and rowLess(terms, ck)
		local ONE = table.freeze({ 1 })
		local distinct = def.distinct
		state.tbl = tbl
		state.correlated = correlated
		state.fill = function()
			local outer = frame.outer
			local out, n, bytes = {}, 0, 0
			-- the queue: a list from head on, or a heap of { vals, keys, seq } for ORDER BY
			local q, head, size, seq = {}, 1, 0, 0
			-- with UNION, the rows that have been in the queue, by groupKey
			local seen = if distinct then {} else nil
			local function push(rows)
				for _, r in rows do
					if seen then
						tickN(ck, #r)
						local key = groupKey(r)
						if seen[key] then
							continue
						end
						seen[key] = true
					end
					bytes += rowTextBytes(r)
					if bytes > maxBytes then
						fail(
							"query too large: recursive table %s holds more than %d bytes of text",
							def.name,
							maxBytes
						)
					end
					if not less then
						q[head + size] = r
						size += 1
						continue
					end
					local keys = table.create(#terms)
					for i, t in terms do
						keys[i] = r[t.col]
					end
					seq += 1
					size += 1
					local item, i = { vals = r, keys = keys, seq = seq }, size
					while i > 1 do
						local parent = i // 2
						if not less(item, q[parent]) then
							break
						end
						q[i] = q[parent]
						i = parent
					end
					q[i] = item
				end
			end
			local function pop()
				if not less then
					local r = q[head]
					q[head] = nil
					head += 1
					size -= 1
					return r
				end
				local top, last = q[1], q[size]
				q[size] = nil
				size -= 1
				local i = 1
				while true do
					local c = i * 2
					if c > size then
						break
					end
					if c < size and less(q[c + 1], q[c]) then
						c += 1
					end
					if not less(q[c], last) then
						break
					end
					q[i] = q[c]
					i = c
				end
				if size > 0 then
					q[i] = last
				end
				return top.vals
			end
			if limit ~= 0 then
				push(init.run(outer))
			end
			local skip = offset
			while size > 0 do
				local r = pop()
				if skip > 0 then
					skip -= 1
				else
					n += 1
					if n > maxRows then
						fail(
							"query too large: recursive table %s has more than %d rows",
							def.name,
							maxRows
						)
					end
					out[n] = r
					if n == limit then
						break
					end
				end
				working.rows, working.ids, working.count = withReals(cols, { r }, ck), ONE, 1
				for _, rec in recs do
					push(rec.run(outer))
				end
			end
			tbl:fill(out)
			working:fill({})
		end
	end

	-- The table a FROM entry of the SELECT st (scope its scope) names when it is a WITH table
	-- (def, of frame), and its state, which a query that reads it fills first (nil for the
	-- working table of a recursive SELECT, which the table fills itself).
	local function withTable(db, frame, def, ctx, st, scope)
		local lname = string.lower(def.name)
		local state = frame.states[lname]
		if state and state.compiling then
			if state.working then
				for _, r in def.recs do
					if st == r then
						return state.working, nil
					end
				end
				fail("multiple recursive references: %s", def.name)
			end
			fail("circular reference: %s", def.name)
		end
		if not state then
			local depth = (ctx.withDepth or 0) + 1
			if depth > LIMITS.subqueries then
				fail(
					"WITH tables read each other too deeply: the most is %d levels",
					LIMITS.subqueries
				)
			end
			ctx.withDepth = depth
			state = { compiling = true, filled = false }
			frame.states[lname] = state
			if def.recs then
				compileRecursive(db, def, frame, ctx, state)
			else
				local sub = prepareSub(db, def.sel, ctx, frame.ownerParent, frame)
				local names = sub.names
				if def.cols then
					if #def.cols ~= #names then
						fail("table %s has %d values for %d columns", def.name, #names, #def.cols)
					end
					names = def.cols
				end
				local tbl = derivedTable(sub, names, ctx.clock)
				state.tbl = tbl
				state.correlated = sub.scope.correlated
				state.fill = function()
					tbl:fill(sub.run(frame.outer))
				end
			end
			state.compiling = nil
			ctx.withDepth = depth - 1
		end
		-- a table that reads a query around its owner changes with each run of the owner, so
		-- every query from this one up to the owner reads it anew each run
		if state.correlated then
			local s, stop = scope, frame.ownerParent
			while s and s ~= stop do
				s.correlated = true
				s.outerRefs = false
				if s == frame.ownerScope then
					break
				end
				s = s.parent
			end
		end
		return state.tbl, state
	end

	-- Compiles a SELECT once. Returns run, names, outCols, and scope, where run(outer, maxRows)
	-- runs it and returns its rows: outer is the env of the query around a subquery, which its
	-- columns read as env.up, and maxRows caps the rows (1 for a scalar subquery or EXISTS).
	-- ctx is the statement's: every run counts against its time and row limits. ctes is the
	-- frame of the WITH tables around it; top is set for the statement's own SELECT. caps,
	-- { rows, bytes }, replaces the result limits of ctx for this SELECT alone, for the rows
	-- an INSERT or UPDATE reads. A FROM entry with tblObj reads that table, whatever its name,
	-- and st.noAgg makes an aggregate an error, as in an UPDATE.
	prepareSelect = function(db, st, ctx, parentScope, ctes, top: boolean?, caps)
		if st.compound then
			return prepareCompound(db, st, ctx, parentScope, ctes, caps)
		end
		local scope = { sources = {}, parent = parentScope }
		-- the locals the closures below read are assigned once: a local assigned again is
		-- captured by reference, which allocates on every statement
		local frame = if st.with then withFrame(st.with, ctes, scope, parentScope) else nil
		if frame then
			ctes = frame
		end
		if ctes then
			scope.ctes = ctes
		end
		-- a statement's own SELECT compiles in the statement's context, as the others do
		local sctx = if top then ctx else { scope = scope, params = ctx.params, clock = ctx.clock }
		-- what a statement that failed while compiling WHERE left
		if sctx.aliasMemo ~= nil then
			sctx.aliasMemo = nil
		end
		-- the subqueries and WITH tables in FROM, each with its table; nil when there are none
		local derivedList = nil :: { any }?
		for i, f in st.from do
			local tbl, alias
			if f.sel then
				-- a subquery in FROM reads the queries around this one, not its other sources
				local sub = prepareSub(db, f.sel, ctx, parentScope, ctes)
				tbl = derivedTable(sub, nil, ctx.clock)
				alias = string.lower(f.alias or string.format("(subquery-%d)", i))
				derivedList = derivedList or {}
				table.insert(derivedList, { tbl = tbl, sub = sub })
				if sub.scope.correlated then
					scope.correlated = true
					scope.outerRefs = false
				end
				-- its scope's parent is the query around this one, so its volatile calls mark
				-- that one and not this
				if sub.scope.volatile then
					scope.volatile = true
				end
			else
				local wf, def = nil, nil
				if not f.tblObj then
					wf, def = findWith(ctes, f.table)
				end
				if f.tblObj then
					-- the table an UPDATE ... FROM changes, never a WITH table of its name
					tbl = f.tblObj
				elseif wf then
					local state
					tbl, state = withTable(db, wf, def, ctx, st, scope)
					if state then
						derivedList = derivedList or {}
						table.insert(derivedList, { with = state })
					end
				else
					tbl = db:findTable(f.table) or failAt(f.at, "no such table: %s", f.table)
				end
				alias = string.lower(f.alias or f.table)
			end
			for _, s in scope.sources do
				if s.alias == alias then
					failAt(f.at, "ambiguous table name: %s", alias)
				end
			end
			scope.sources[i] = { tbl = tbl, alias = alias, join = f.join, on = f.on }
		end
		local sources = scope.sources
		local derived = derivedList
		sctx.scope = scope
		local agg = not st.noAgg and isGrouped(st)
		if st.having and not agg then
			failAt(st.having.s, "a GROUP BY clause is required before HAVING")
		end
		local aggs = if agg then {} else NO_IDS
		local octx = if agg
			then { scope = scope, params = ctx.params, aggs = aggs, clock = ctx.clock }
			else sctx
		local outCols = {}
		-- result column aliases: their expressions for GROUP BY, and their compiled forms for
		-- HAVING and ORDER BY, which run on the same rows and groups as the result columns
		local aliases, aliasFns, aliasNames = NO_IDS, NO_IDS, NO_IDS
		for _, c in st.cols do
			if c.star then
				if #sources == 0 then
					failAt(c.at, "no tables specified")
				end
				local any = false
				for si, src in sources do
					if not c.tbl or string.lower(c.tbl) == src.alias then
						any = true
						for ci, col in src.tbl.cols do
							local s, i = si, ci
							table.insert(outCols, {
								name = col.name,
								fn = function(e)
									return e[s][i]
								end,
								src = src,
								ci = ci,
							})
						end
					end
				end
				if not any then
					failAt(c.at, "no such table: %s", c.tbl)
				end
			else
				local name = c.alias
				if not name then
					local e = c.e
					if e.k == "col" then
						local _, ci, src = findColumn(scope, e.tbl, e.name, true, e.s)
						-- an alias of an outer query keeps its name as written
						name = if not src or ci == 0 then e.name else src.tbl.cols[ci].name
					else
						name = c.text
					end
				end
				-- whether it calls a volatile function, as its scope then says
				local wasVolatile = scope.volatile
				scope.volatile = nil
				local fn = compile(c.e, octx)
				if scope.volatile and c.alias then
					FRESH[c.e] = true
				end
				scope.volatile = scope.volatile or wasVolatile
				-- of two result columns with one alias, the first is the one it names
				if c.alias and aliases[string.lower(c.alias)] == nil then
					if aliases == NO_IDS then
						aliases, aliasFns, aliasNames = {}, {}, {}
					end
					aliases[string.lower(c.alias)] = c.e
					aliasFns[string.lower(c.alias)] = fn
					aliasNames[string.lower(c.alias)] = c.alias
				end
				table.insert(outCols, {
					name = name,
					fn = fn,
					alias = c.alias and string.lower(c.alias),
					e = c.e,
				})
			end
		end
		local nColAggs = #aggs
		local hasAliases = aliases ~= NO_IDS
		-- WHERE and ON read result column aliases too, and in a grouped SELECT an aggregate
		-- there is an error once the rest has compiled (see withAliases)
		local whereNode, misuse, whereAliases = st.where, nil, nil
		if hasAliases or agg then
			local found = { bad = false }
			if whereNode then
				whereNode = withAliases(whereNode, scope, aliases, agg, found)
			end
			for _, src in sources do
				if src.on then
					src.on = withAliases(src.on, scope, aliases, agg, found)
				end
			end
			if found.bad then
				local terms = conjuncts(st.where, {})
				for _, f in st.from do
					conjuncts(f.on, terms)
				end
				misuse = misusedCall(terms, scope, aliases)
			end
			if hasAliases then
				whereAliases = { exprs = aliases, ctx = sctx, grouped = agg, names = aliasNames }
				scope.outerAliases = whereAliases
			end
		end
		-- an alias's expression put in WHERE or ON compiles once for all its uses there: in WHERE
		-- it is the result column's own when they compile alike (not grouped), and each ON
		-- compiles its own, as an ON can't read the tables to its right
		local whereMemo = nil
		if hasAliases then
			whereMemo = aliasMemo(aliases, if octx == sctx then aliasFns else nil)
			sctx.aliasMemo = whereMemo
		end
		local whereTerms = if whereNode then compileTerms(whereNode, sctx) else NO_IDS
		local where, levelWhere = splitWhere(whereTerms, scope, #sources)
		-- only a source after the first can have ON
		local onFns = if #sources > 1 then {} else NO_IDS
		local onTerms = if #sources > 1 then {} else NO_IDS
		for i, src in sources do
			if src.on then
				if hasAliases then
					sctx.aliasMemo = aliasMemo(aliases, nil)
				end
				scope.limit = i
				onTerms[i] = compileTerms(src.on, sctx)
				onFns[i] = whereOf(onTerms[i])
				scope.limit = nil
			end
		end
		-- planning the sources can compile parts of WHERE and ON again
		if hasAliases then
			sctx.aliasMemo = whereMemo
		end
		scope.outerAliases = nil
		local gfns = if st.group then {} else NO_IDS
		if st.group then
			checkTerms(st.group, "GROUP")
			-- an alias in GROUP BY stands for its expression, compiled once without the
			-- aliases, as are the result columns
			local gbase = { scope = scope, params = ctx.params, clock = ctx.clock }
			-- its aliases are worked out once for all their uses, as they group the rows
			local gctx = {
				scope = scope,
				params = ctx.params,
				aliases = aliases,
				clock = ctx.clock,
				aliasNames = aliasNames,
				sharedAliases = true,
			}
			local function byGroup(e)
				if hasAgg(e) then
					failAt(e.s, "aggregate functions are not allowed in the GROUP BY clause")
				end
				return compile(e, gbase)
			end
			gctx.aliasFns = setmetatable({}, {
				__index = function(fns, lname)
					local a = aliases[lname]
					if a == nil then
						return nil
					end
					local fn = byGroup(a)
					rawset(fns, lname, fn)
					return fn
				end,
			})
			if aliases ~= NO_IDS then
				scope.outerAliases =
					{ exprs = aliases, fns = gctx.aliasFns, ctx = gbase, shared = true }
			end
			for i, g in st.group do
				local k = termNumber(g)
				if k then
					-- the result column of that number, a table's column for each of a *
					local oc = outCols[k]
					if not oc then
						failAt(
							g.s,
							"%s GROUP BY term out of range - should be between 1 and %d",
							ordinal(i),
							#outCols
						)
					end
					gfns[i] = if oc.e then byGroup(oc.e) else oc.fn
				else
					if hasAgg(g) then
						failAt(g.s, "aggregate functions are not allowed in the GROUP BY clause")
					end
					gfns[i] = compile(g, gctx)
				end
			end
			scope.outerAliases = nil
		end
		-- only with aliases, as a new field in the statement's context makes it grow
		if hasAliases then
			octx.aliases, octx.aliasFns, octx.aliasNames = aliases, aliasFns, aliasNames
			scope.outerAliases = { exprs = aliases, fns = aliasFns, ctx = octx, names = aliasNames }
		end
		local having = st.having and compile(st.having, octx)
		local nHavingAggs = #aggs
		local terms = if #st.order > 0 then {} else NO_IDS
		checkTerms(st.order, "ORDER")
		for i, o in st.order do
			local t = { desc = o.desc, nulls = o.nulls }
			local e = o.e
			local k = termNumber(e)
			if k then
				if k < 1 or k > #outCols then
					failAt(
						e.s,
						"%s ORDER BY term out of range - should be between 1 and %d",
						ordinal(i),
						#outCols
					)
				end
				t.col = k
			elseif bareName(e) and aliases[string.lower(bareName(e).name)] then
				local lname = string.lower(bareName(e).name)
				for ci, oc in outCols do
					if oc.alias == lname then
						t.col = ci
						break
					end
				end
			end
			if not t.col then
				t.fn = compile(e, octx)
			end
			terms[i] = t
		end
		if hasAliases then
			octx.aliases, octx.aliasFns, octx.aliasNames = nil, nil, nil
			scope.outerAliases = nil
		end
		misuse = misuse or (whereAliases and whereAliases.bad)
		if misuse then
			failAt(misuse.s, "misuse of aggregate: %s()", misuse.written or misuse.name)
		end
		local limit0 = if st.limit then bound(st.limit, "LIMIT", ctx.params) else -1
		local offset = if st.limit and st.offset
			then math.max(0, bound(st.offset, "OFFSET", ctx.params))
			else 0
		local maxResult = if caps then caps.rows else ctx.maxResult
		local maxResultBytes = if caps then caps.bytes else ctx.maxResultBytes

		local plans = if #sources > 0 then {} else NO_IDS
		for i, src in sources do
			local conj = if i == 1 then whereTerms else onTerms[i] or {}
			if i > 1 and src.join ~= "left" then
				table.move(whereTerms, 1, #whereTerms, #conj + 1, conj)
			end
			plans[i] = planSource(src.tbl, i, conj, sctx)
		end
		if hasAliases then
			sctx.aliasMemo = nil
		end

		local names = {}
		for i, oc in outCols do
			names[i] = oc.name
		end
		-- rows are read in the order of their row ids, so a single table sorted by its row id is
		-- read forward or backward and needs no sorting: a LIMIT then stops early
		local byRowid = #terms > 0
			and #sources == 1
			and not agg
			and not st.distinct
			and isRowid(st.order[1].e, terms[1], outCols, scope)
		local wantSort = #terms > 0 and not byRowid
		-- with result columns that only read the row and do arithmetic, a row that a LIMIT leaves
		-- out needs only its ORDER BY terms worked out
		local plain = wantSort and #sources == 1 and not agg and not st.distinct
		if plain then
			for _, oc in outCols do
				plain = plain and (not oc.e or isPlain(oc.e))
			end
		end
		local backward = (byRowid or plain) and st.order[1].desc
		local less = if wantSort then rowLess(terms, ctx.clock) else nil
		-- Bare columns read one row of each group, as SQLite's do: with min() or max(), the last
		-- row where the last of them (extremes, in SQLite's order) took a new value, or had none
		-- yet; else the group's first row. A row where a DISTINCT one repeats a value leaves
		-- that as the row before left it.
		local extremes = if agg then extremeAggs(aggs, nColAggs, nHavingAggs) else nil
		local isExtreme = if extremes then {} else NO_IDS
		local rowHits = if extremes then {} else nil
		if extremes then
			for _, i in extremes do
				isExtreme[i] = true
			end
		end
		local nsrc = #sources
		local countOnly = countOnlyOf(agg, nsrc, where, onFns[1], gfns, aggs)
		local ck = ctx.clock

		-- a SELECT without FROM, grouping, DISTINCT or ORDER BY has at most one row, made here
		-- as the general path makes it, with the same checks
		local constant = nsrc == 0
			and not agg
			and not st.distinct
			and not wantSort
			and maxResult >= 1
		local constantRow = if constant
			then function(outer, limit: number, offset: number)
				local env = if outer then { up = outer } else {}
				if limit == 0 or (where and not truthy(where(env))) then
					return {}
				end
				local row = table.create(#outCols)
				local bytes = 0
				for i, oc in outCols do
					local v = oc.fn(env)
					row[i] = v
					if type(v) == "string" then
						bytes += #v
					end
				end
				if offset > 0 then
					return {}
				end
				if bytes > maxResultBytes then
					fail(
						"query too large: its result holds more than %d bytes of text",
						maxResultBytes
					)
				end
				return { row }
			end
			else nil

		local function runIt(outer, maxRows: number?)
			tick(ck)
			if frame then
				frame.outer = outer
				for _, w in frame.states do
					if w.correlated then
						w.filled = false
					end
				end
			end
			if derived then
				fillDerived(derived, outer)
			end
			local limit = if maxRows and (limit0 < 0 or limit0 > maxRows) then maxRows else limit0
			if constant then
				return constantRow(outer, limit, offset)
			end
			local out = {}
			local groups = if agg then {} else nil
			local groupList = if agg then {} else nil
			local seq = 0
			local cap = if limit >= 0 then limit + offset else math.huge
			local early = not agg and not st.distinct and not wantSort and limit >= 0
			local topK = not agg and not st.distinct and wantSort and limit >= 0 and cap <= 2000
			local stop = false
			-- each result column and ORDER BY term, GROUP BY term and aggregate counts a unit
			-- of work for each row read and each group; a row of a few counts only toward the
			-- rows' checks (budgetScan), as 0 here
			local rowWork = #outCols + (if wantSort then #terms else 0) + #gfns + #aggs
			rowWork = if rowWork > FEW_TERMS then rowWork else 0
			-- the sorting values of a row that may not get in, in a table used again for the next
			local try = if topK and plain then { keys = table.create(#terms), seq = 0 } else nil
			local function project(e, keys)
				local row = table.create(#outCols)
				for i, oc in outCols do
					row[i] = oc.fn(e)
				end
				if wantSort and not keys then
					keys = table.create(#terms)
					for i, t in terms do
						keys[i] = if t.col then row[t.col] else t.fn(e)
					end
				end
				seq += 1
				-- of rows that sort alike, the one with the lower row id comes first
				return { vals = row, keys = keys, seq = if backward then -seq else seq }
			end

			local function emit(env)
				if where and not truthy(where(env)) then
					return
				end
				if agg then
					local key = ""
					local gv
					if #gfns > 0 then
						gv = table.create(#gfns)
						for i, f in gfns do
							gv[i] = f(env)
						end
						key = groupKey(gv)
					end
					local g = groups[key]
					local first = false
					if not g then
						first = true
						g = { states = {}, seen = {}, gv = gv, hit = false }
						for i, a in aggs do
							g.states[i] = if a.star then { n = 0 } else AGGS[a.name].init()
							g.seen[i] = a.distinct and {} or nil
						end
						groups[key] = g
						table.insert(groupList, g)
						if #groupList > maxResult then
							fail("query too large: more than %d groups", maxResult)
						end
					end
					for i, a in aggs do
						local stt = g.states[i]
						if a.star then
							stt.n += 1
						else
							local v = a.args[1](env)
							local ok = true
							if a.distinct then
								-- NULL counts as a value here, as in SQLite: only its first goes on
								local dk = groupKey({ v })
								if g.seen[i][dk] then
									ok = false
								else
									g.seen[i][dk] = true
								end
							end
							if not ok then
								if isExtreme[i] then
									rowHits[i] = nil
								end
							elseif isExtreme[i] then
								local before = stt.best
								AGGS[a.name].step(stt, v)
								rowHits[i] = before == NULL or stt.best ~= before
							else
								AGGS[a.name].step(stt, v, a.args[2] and a.args[2](env), a)
							end
						end
					end
					-- the group's row for its bare columns, copied, as env changes with each row
					local take = first
					if extremes then
						local hit = g.hit
						for _, i in extremes do
							local h = rowHits[i]
							if h ~= nil then
								hit = h
							end
						end
						g.hit, take = hit, hit
					end
					if take then
						local copy = g.env
						if copy then
							for k, v in env do
								copy[k] = v
							end
						else
							g.env = table.clone(env)
						end
					end
					return
				end
				if topK and cap == 0 then
					return
				end
				local tried = nil
				if try and #out >= cap then
					local keys = try.keys
					for i, t in terms do
						keys[i] = if t.col then outCols[t.col].fn(env) else t.fn(env)
					end
					try.seq = if backward then -seq - 1 else seq + 1
					if not less(try, out[#out]) then
						seq += 1
						return
					end
					tried = table.clone(keys)
				end
				local r = project(env, tried)
				if topK then
					if #out >= cap then
						if not less(r, out[#out]) then
							return
						end
						out[#out] = nil
					end
					local lo, hi = 1, #out + 1
					while lo < hi do
						local mid = (lo + hi) // 2
						if less(out[mid], r) then
							lo = mid + 1
						else
							hi = mid
						end
					end
					table.insert(out, lo, r)
					return
				end
				table.insert(out, r)
				-- with a LIMIT of at most maxResult the result fits, however many rows get sorted
				if
					not st.distinct
					and (limit < 0 or limit > maxResult)
					and #out > maxResult + offset
				then
					fail("query too large: more than %d result rows", maxResult)
				end
				if early and #out >= cap then
					stop = true
				end
			end

			local env = if outer then { up = outer } else {}
			local function step(level: number)
				local src = sources[level]
				local tbl = src.tbl
				local ids = plans[level] and plans[level](env)
				if ids == nil then
					ids = tbl:ordered()
				end
				local rows = tbl.rows
				local on = onFns[level]
				local checks = levelWhere and levelWhere[level]
				local matched = false
				local n = #ids
				for i = 1, n do
					local vals = rows[ids[if backward then n + 1 - i else i]]
					if vals then
						budgetScan(ctx)
						if rowWork > 0 then
							tickN(ctx.clock, rowWork)
						end
						env[level] = vals
						if not on or truthy(on(env)) then
							matched = true
							if checks and not allTrue(checks, env) then
								continue
							end
							if level == nsrc then
								emit(env)
							else
								step(level + 1)
							end
							if stop then
								return
							end
						end
					end
				end
				if not matched and src.join == "left" then
					env[level] = tbl:nullValues()
					if checks and not allTrue(checks, env) then
						return
					end
					if level == nsrc then
						emit(env)
					else
						step(level + 1)
					end
				end
			end
			if countOnly then
				local tbl = sources[1].tbl
				if tbl.count > 0 then
					local ids = tbl:ordered()
					local g = { states = {}, seen = {}, env = { tbl.rows[ids[1]], up = outer } }
					for i in aggs do
						g.states[i] = { n = tbl.count }
					end
					groups[""] = g
					table.insert(groupList, g)
				end
			elseif not (early and cap == 0) then
				if nsrc == 0 then
					emit(env)
				else
					step(1)
				end
			end

			if agg then
				if #groupList == 0 and #gfns == 0 then
					local e = { up = outer }
					for i, src in sources do
						e[i] = src.tbl:nullValues()
					end
					local g = { states = {}, env = e }
					for i, a in aggs do
						g.states[i] = if a.star then { n = 0 } else AGGS[a.name].init()
					end
					table.insert(groupList, g)
				end
				if #gfns > 0 and not wantSort then
					local nTerms = #gfns
					table.sort(groupList, function(x, y)
						tickN(ck, nTerms)
						for i = 1, nTerms do
							local c = compare(x.gv[i], y.gv[i])
							if c ~= 0 then
								return c < 0
							end
						end
						return false
					end)
				end
				for _, g in groupList do
					if rowWork > 0 then
						tickN(ck, rowWork)
					end
					local aggv = table.create(#aggs)
					for i, a in aggs do
						local stt = g.states[i]
						aggv[i] = if a.star then toInt(stt.n) else AGGS[a.name].final(stt)
					end
					local e = table.clone(g.env)
					e.aggv = aggv
					if not having or truthy(having(e)) then
						table.insert(out, project(e))
					end
				end
			end

			local rowsOut = out
			if st.distinct then
				local seen, kept = {}, {}
				for _, r in out do
					tickN(ck, #r.vals)
					local k = groupKey(r.vals)
					if not seen[k] then
						seen[k] = true
						table.insert(kept, r)
					end
				end
				rowsOut = kept
			end
			if wantSort and not topK then
				table.sort(rowsOut, less)
			end
			local data = {}
			local last = if limit >= 0 then math.min(#rowsOut, offset + limit) else #rowsOut
			-- the text of every cell counts, also when cells share one string: the gates copy
			-- each cell
			local maxBytes, bytes = maxResultBytes, 0
			for i = offset + 1, last do
				local vals = rowsOut[i].vals
				for j, v in vals do
					if type(v) == "string" then
						bytes += #v
					elseif type(v) == "userdata" then
						vals[j] = ownValue(v)
					end
				end
				if bytes > maxBytes then
					fail("query too large: its result holds more than %d bytes of text", maxBytes)
				end
				table.insert(data, vals)
			end
			if #data > maxResult then
				fail("query too large: more than %d result rows", maxResult)
			end
			return data
		end

		return runIt, names, outCols, scope
	end

	-- prepareSelect's results as { run, names, outCols, scope }, for a subquery.
	function prepareSub(db, st, ctx, parentScope, ctes)
		local runIt, names, outCols, scope = prepareSelect(db, st, ctx, parentScope, ctes)
		return { run = runIt, names = names, outCols = outCols, scope = scope }
	end

	------------------------------------------------------------------------------
	-- Compound selects

	local MAX_MEMO_REFS = 8

	-- Rows in the order of their values, column by column, as SQLite's UNION, INTERSECT, and
	-- EXCEPT give them without ORDER BY.
	local function rowOrder(ck)
		return function(a, b): boolean
			tickN(ck, #a)
			for i, v in a do
				local c = compare(v, b[i])
				if c ~= 0 then
					return c < 0
				end
			end
			return false
		end
	end

	-- compare() for rows by ORDER BY terms { col, desc, nulls }; each comparison counts a
	-- unit of work for each term.
	local function termsCompare(terms, ck)
		local w = #terms
		return function(a, b): number
			tickN(ck, w)
			for _, t in terms do
				local x, y = a[t.col], b[t.col]
				if t.nulls and (x == NULL) ~= (y == NULL) then
					return if (x == NULL) == (t.nulls == "first") then -1 else 1
				end
				local c = compare(x, y)
				if c ~= 0 then
					return if t.desc then -c else c
				end
			end
			return 0
		end
	end

	-- terms, and after them each result column of n that they don't sort by, ascending.
	local function allColumns(terms, n: number)
		local out, has = table.clone(terms), {}
		for _, t in terms do
			has[t.col] = true
		end
		for i = 1, n do
			if not has[i] then
				table.insert(out, { col = i, desc = false })
			end
		end
		return out
	end

	-- rows sorted by cmp, rows that compare equal kept in their order.
	local function stableSort(rows, cmp)
		local idx = table.create(#rows)
		for i in rows do
			idx[i] = i
		end
		table.sort(idx, function(i, j)
			local c = cmp(rows[i], rows[j])
			if c ~= 0 then
				return c < 0
			end
			return i < j
		end)
		local out = table.create(#rows)
		for i, k in idx do
			out[i] = rows[k]
		end
		return out
	end

	-- Two sorted lists of rows joined by op, as SQLite's merge of a compound select with ORDER
	-- BY joins them: with UNION, of equal rows the first of b's wins, else the first of a's;
	-- UNION ALL keeps a's before b's. Besides UNION ALL, a row equal to the one before it is
	-- dropped; cmp then sorts by every column, so equal rows are next to each other.
	local function mergeRows(a, b, op: string, cmp)
		local out, n, last = {}, 0, nil
		local all = op == "UNION ALL"
		local function put(r)
			if not all and last and cmp(last, r) == 0 then
				return
			end
			n += 1
			out[n] = r
			last = r
		end
		local i, j, na, nb = 1, 1, #a, #b
		while i <= na and j <= nb do
			local c = cmp(a[i], b[j])
			if c < 0 then
				if op ~= "INTERSECT" then
					put(a[i])
				end
				i += 1
			elseif c > 0 then
				if op == "UNION" or all then
					put(b[j])
				end
				j += 1
			else
				if all or op == "INTERSECT" then
					put(a[i])
				end
				i += 1
			end
		end
		if op ~= "INTERSECT" then
			for k = i, na do
				put(a[k])
			end
		end
		if op == "UNION" or all then
			for k = j, nb do
				put(b[k])
			end
		end
		return out
	end

	-- Compiles a compound select (see prepareSelect): each SELECT is compiled as its own, in
	-- the scope of the query around the compound select. The scope returned is not one the
	-- SELECTs see: it gathers what they found (correlated, volatile, and outerRefs) and lists
	-- them as parts.
	prepareCompound = function(db, st, ctx, parentScope, ctes, caps)
		local scope = { sources = {}, parent = parentScope }
		local frame = if st.with then withFrame(st.with, ctes, scope, parentScope) else nil
		if frame then
			ctes = frame
		end
		local parts, ops = st.parts, st.ops
		local nparts = #parts
		local subs = table.create(nparts)
		for i, p in parts do
			local run1, pnames, outCols, pscope =
				prepareSelect(db, p, ctx, parentScope, ctes, false, caps)
			subs[i] = { run = run1, names = pnames, outCols = outCols, scope = pscope }
		end
		for i = nparts - 1, 1, -1 do
			if #subs[i].names ~= #subs[i + 1].names then
				fail(
					"SELECTs to the left and right of %s do not have the same number of "
						.. "result columns",
					ops[i + 1]
				)
			end
		end
		local names = subs[1].names
		local ncols = #names
		local refs = nil
		for _, sub in subs do
			local s = sub.scope
			if s.correlated then
				scope.correlated = true
			end
			if s.volatile then
				scope.volatile = true
			end
			local r = s.outerRefs
			if r == false then
				refs = false
			elseif r and refs ~= false then
				refs = refs or {}
				for _, x in r do
					local found = false
					for _, y in refs do
						if y[1] == x[1] and y[2] == x[2] and y[3] == x[3] then
							found = true
							break
						end
					end
					if not found then
						if #refs >= MAX_MEMO_REFS then
							refs = false
							break
						end
						table.insert(refs, x)
					end
				end
			end
		end
		if scope.correlated then
			scope.outerRefs = refs or false
		end
		scope.parts = subs

		-- ORDER BY terms name result columns by number, or as an alias or expression of one of
		-- the SELECTs, the first that has it
		local terms = nil
		if #st.order > 0 then
			checkTerms(st.order, "ORDER")
			terms = {}
			for i, o in st.order do
				local e, col = o.e, termNumber(o.e)
				if col then
					if col < 1 or col > ncols then
						failAt(
							e.s,
							"%s ORDER BY term out of range - should be between 1 and %d",
							ordinal(i),
							ncols
						)
					end
				else
					for _, sub in subs do
						col = orderColumn(e, sub)
						if col then
							break
						end
					end
					if not col then
						failAt(
							e.s,
							"%s ORDER BY term does not match any column in the result set",
							ordinal(i)
						)
					end
				end
				terms[i] = { col = col, desc = o.desc, nulls = o.nulls }
			end
		end
		local limit0 = if st.limit then bound(st.limit, "LIMIT", ctx.params) else -1
		local offset = if st.limit and st.offset
			then math.max(0, bound(st.offset, "OFFSET", ctx.params))
			else 0
		local maxResult = if caps then caps.rows else ctx.maxResult
		local maxResultBytes = if caps then caps.bytes else ctx.maxResultBytes
		local ck = ctx.clock
		local byValues = rowOrder(ck)

		-- With ORDER BY: the terms each level of the merge sorts by. Level i joins the SELECTs
		-- before it to SELECT i; SQLite's merge sorts by every column at a level whose operator
		-- drops repeats. levelCmp[i] sorts level i's two sides, firstCmp the first SELECT.
		local levelCmp, firstCmp = nil, nil
		if terms then
			levelCmp = {}
			local t = terms
			for i = nparts, 2, -1 do
				if ops[i] ~= "UNION ALL" then
					t = allColumns(t, ncols)
				end
				levelCmp[i] = termsCompare(t, ck)
			end
			firstCmp = levelCmp[2]
		end

		-- the rows of SELECT 1 to i, sorted by cmp, merged as SQLite merges them
		local function merged(rows, i: number)
			if i == 1 then
				return stableSort(rows[1], firstCmp)
			end
			local cmp = levelCmp[i]
			return mergeRows(merged(rows, i - 1), stableSort(rows[i], cmp), ops[i], cmp)
		end

		-- Without ORDER BY, as SQLite works it out: the rows of SELECT 1 to i go to dest, a
		-- list ("out"), or a set of rows by groupKey that they go in ("union", where a row
		-- replaces an equal one) or come out of ("except"). A set becomes rows in the order of
		-- their values.
		local function setRows(set)
			local list = {}
			for _, r in set do
				table.insert(list, r)
			end
			table.sort(list, byValues)
			return list
		end
		local function feed(kind: string, dest, rows)
			if kind == "out" then
				table.move(rows, 1, #rows, #dest + 1, dest)
			elseif kind == "union" then
				for _, r in rows do
					tickN(ck, #r)
					dest[groupKey(r)] = r
				end
			else
				for _, r in rows do
					tickN(ck, #r)
					dest[groupKey(r)] = nil
				end
			end
		end
		local function work(rows, i: number, kind: string, dest)
			if i == 1 then
				feed(kind, dest, rows[1])
				return
			end
			local op = ops[i]
			if op == "UNION ALL" then
				work(rows, i - 1, kind, dest)
				feed(kind, dest, rows[i])
			elseif op == "INTERSECT" then
				local left, right = {}, {}
				work(rows, i - 1, "union", left)
				feed("union", right, rows[i])
				local both = {}
				for _, r in setRows(left) do
					tickN(ck, #r)
					if right[groupKey(r)] then
						table.insert(both, r)
					end
				end
				feed(kind, dest, both)
			else
				local set = if kind == "union" then dest else {}
				work(rows, i - 1, "union", set)
				feed(if op == "EXCEPT" then "except" else "union", set, rows[i])
				if kind ~= "union" then
					feed(kind, dest, setRows(set))
				end
			end
		end

		local function runIt(outer, maxRows: number?)
			tick(ck)
			if frame then
				frame.outer = outer
				for _, w in frame.states do
					if w.correlated then
						w.filled = false
					end
				end
			end
			-- every SELECT's rows are held at once, so their rows and text count together
			local rows = table.create(nparts)
			local held, heldBytes = 0, 0
			for i, sub in subs do
				local part = sub.run(outer)
				rows[i] = part
				held += #part
				if held > maxResult then
					fail(
						"query too large: the SELECTs of a compound select hold more than %d rows",
						maxResult
					)
				end
				for _, vals in part do
					for _, v in vals do
						if type(v) == "string" then
							heldBytes += #v
						end
					end
				end
				if heldBytes > maxResultBytes then
					fail(
						"query too large:\nthe SELECTs of a compound select hold more than %d "
							.. "bytes of text",
						maxResultBytes
					)
				end
			end
			local all
			if terms then
				all = merged(rows, nparts)
			else
				all = {}
				work(rows, nparts, "out", all)
			end
			local limit = if maxRows and (limit0 < 0 or limit0 > maxRows) then maxRows else limit0
			local last = if limit >= 0 then math.min(#all, offset + limit) else #all
			if last - offset > maxResult then
				fail("query too large: more than %d result rows", maxResult)
			end
			local data = table.create(math.max(0, last - offset))
			local bytes = 0
			for i = offset + 1, last do
				local vals = all[i]
				for j, v in vals do
					if type(v) == "string" then
						bytes += #v
					elseif type(v) == "userdata" then
						vals[j] = ownValue(v)
					end
				end
				if bytes > maxResultBytes then
					fail(
						"query too large: its result holds more than %d bytes of text",
						maxResultBytes
					)
				end
				table.insert(data, vals)
			end
			return data
		end

		return runIt, names, subs[#subs].outCols, scope
	end

	local function runSelect(db, st, ctx, res)
		-- nothing changes the tables while a SELECT runs
		ctx.readOnly = true
		local runIt, names = prepareSelect(db, st, ctx, nil, nil, true)
		res.columns, res.data = names, runIt(nil)
	end

	-- The declared type of a table column a result column reads as it is, or nil.
	local function sourceType(sel, oc): string?
		local src, ci = oc.src, oc.ci
		if not src then
			local e = oc.e
			while e.k == "paren" do
				e = e.a
			end
			if e.k ~= "col" then
				return nil
			end
			local ok, _, c, s = pcall(findColumn, sel.scope, e.tbl, e.name)
			if not ok or not s then
				return nil
			end
			src, ci = s, c
		end
		if src.tbl.noRowid then
			return nil
		end
		return if ci == 0 then INT else src.tbl.cols[ci].type
	end

	-- CREATE TABLE ... AS: runs the SELECT st and returns the new table's column names (as
	-- uniqueNames makes them), their types, and the rows. A column that is a table's column
	-- takes its type; any other takes the type its values have (REAL for INTEGER and REAL
	-- values together, TEXT when all are NULL), and values of other types together are an
	-- error. maxRows caps the rows.
	local function selectForTable(db, st, ctx, maxRows: number)
		local was = ctx.readOnly
		ctx.readOnly = true
		local caps = { rows = math.min(maxRows, MAX_TABLE_ROWS), bytes = MAX_TABLE_BYTES }
		local runIt, names, outCols, scope = prepareSelect(db, st, ctx, nil, nil, false, caps)
		local rows = runIt(nil)
		ctx.readOnly = was
		local unique = uniqueNames(names)
		local parts = scope.parts
		local sel = if parts then parts[1] else { scope = scope }
		if parts then
			outCols = parts[1].outCols
		end
		local types = table.create(#unique)
		local ck = ctx.clock
		for i, oc in outCols do
			local ty = sourceType(sel, oc)
			-- a compound select's column takes a table column's type only when every SELECT
			-- reads a column of that type
			if ty and parts then
				for j = 2, #parts do
					if sourceType(parts[j], parts[j].outCols[i]) ~= ty then
						ty = nil
						break
					end
				end
			end
			if not ty then
				local kinds = {}
				for _, r in rows do
					tick(ck)
					local v = r[i]
					if v ~= NULL then
						kinds[kindOf(v)] = true
					end
				end
				if kinds.integer and kinds.real then
					kinds.integer = nil
				end
				local first = next(kinds)
				if first and next(kinds, first) then
					local list = {}
					for k in kinds do
						table.insert(list, string.upper(k))
					end
					table.sort(list)
					fail(
						"column %s would hold %s values: CAST it to one type",
						unique[i],
						table.concat(list, " and ")
					)
				end
				ty = if first then KIND_TYPE[first] else TEXT
			end
			types[i] = ty
		end
		return unique, types, rows
	end

	-- A value as a key for memoRuns: values that differ in type or value differ. Text goes in
	-- unescaped, and a NaN, which encodes as NULL does, keys apart.
	local function memoKey(v): string
		if type(v) == "string" then
			return "s" .. chargeText(v)
		elseif typeof(v) == "number" and v ~= v then
			return "x"
		end
		return chargeText(encodeValue(v))
	end

	-- The most results memoRuns keeps for one subquery, and the most bytes their keys and
	-- values take in all.
	local MEMO_RESULTS, MEMO_BYTES = 1024, 1024 * 1024

	-- The bytes a list of values takes, for memoRuns: a string its length, others 8.
	local function valuesBytes(list): number
		local n = 0
		for _, v in list do
			n += if type(v) == "string" then #v else 8
		end
		return n
	end

	-- fn(e, ...), a run of a correlated subquery on the outer env e, answered from an earlier
	-- run with the same values of the outer columns it reads (refs, from the compiler's
	-- outerRefs), as the tables don't change while a SELECT runs. bytesOf(result) is what a
	-- result takes. Keeps at most MEMO_RESULTS results of MEMO_BYTES in all; past that, it
	-- runs fn again.
	local function memoRuns(fn, refs, bytesOf)
		local memo, count, bytes = {}, 0, 0
		local single = #refs == 1
		local parts = table.create(#refs)
		return function(e, maxRows: number?)
			local key
			for i, r in refs do
				local x = e
				for _ = 2, r[1] do
					x = x and x.up
				end
				local row = x and x[r[2]]
				if not row then
					return fn(e, maxRows)
				end
				local p = memoKey(row[r[3]])
				if single then
					key = p
				else
					parts[i] = #p .. ":" .. p
				end
			end
			if not single then
				key = table.concat(parts)
			end
			local hit = memo[key]
			if hit then
				return hit
			end
			local res = fn(e, maxRows)
			if count < MEMO_RESULTS then
				local size = #key + bytesOf(res)
				if bytes + size <= MEMO_BYTES then
					memo[key] = res
					count += 1
					bytes += size
				end
			end
			return res
		end
	end

	-- The types whose values an index finds exactly where a comparison would.
	local LIST_TYPES = { [INT] = true, [REAL] = true, [TEXT] = true, [BOOL] = true }

	-- The type of a prepared SELECT's first result column when it is a plain column of one of
	-- LIST_TYPES, or nil. A compound select has none, as its rows come from several columns.
	local function listType(sub): string?
		if sub.scope.parts then
			return nil
		end
		local oc = sub.outCols[1]
		local src, ci = oc.src, oc.ci
		if oc.e then
			local e = oc.e
			while e.k == "paren" do
				e = e.a
			end
			if e.k ~= "col" then
				return nil
			end
			_, ci, src = findColumn(sub.scope, e.tbl, e.name, true, e.s)
			if not src then
				return nil
			end
		end
		local ty = if ci == 0 then INT else src.tbl.cols[ci].type
		return if LIST_TYPES[ty] then ty else nil
	end

	-- Compiles a subquery node (n.k "subq", "exists" or "insel") in the compile context cctx,
	-- whose scope is the query around it.
	local function subquery(n, cctx)
		local db, root = run.db, run.ctx
		if not db then
			fail("subqueries can't be used here")
		end
		local sub = prepareSub(db, n.sel, root, cctx.scope, cctx.scope.ctes or root.ctes)
		local correlated = sub.scope.correlated
		root.subs = root.subs or {}
		root.subs[n] = { sel = sub, correlated = correlated }
		local k = n.k
		local runSub = sub.run
		local refs = sub.scope.outerRefs
		local memoRefs = if correlated
				and root.readOnly
				and refs
				and not sub.scope.volatile
			then refs
			else nil
		if memoRefs and k ~= "insel" then
			runSub = memoRuns(runSub, memoRefs, function(rows)
				return if rows[1] then valuesBytes(rows[1]) else 0
			end)
		end
		if k == "exists" then
			local function exists(e)
				return if #runSub(e, 1) > 0 then I1 else I0
			end
			if correlated then
				return exists
			end
			local v
			return function(e)
				if v == nil then
					v = exists(e)
				end
				return v
			end
		end
		if #sub.names ~= 1 then
			failAt(n.s, "sub-select returns %d columns - expected 1", #sub.names)
		end
		if k == "subq" then
			-- the first row's value, or NULL when there is none
			local function value(e)
				local r = runSub(e, 1)[1]
				if r then
					return r[1]
				end
				return NULL
			end
			if correlated then
				return value
			end
			local done, v = false, nil
			return function(e)
				if not done then
					v = value(e)
					done = true
				end
				return v
			end
		end
		-- x IN (SELECT ...): the result as a hash set, with SQLite's affinity for the pair
		local fa = compile(n.a, cctx)
		local la, lmixed = affinityOf(n.a, cctx.scope, cctx.aliases)
		local ra, rmixed = subAffinity(sub)
		local aff = pairAffinity(la, ra)
		local lconv = sideConv(aff, la, lmixed)
		local rconv = sideConv(aff, ra, rmixed)
		local neg = n.neg
		local ck = cctx.clock or root.clock
		local function build(e)
			-- buckets has each value once, by hashKey, and count is how many buckets there are
			local set = { buckets = {}, count = 0, n = 0, null = false, nan = false, all = {} }
			for _, r in runSub(e) do
				tick(ck)
				local v = r[1]
				if rconv then
					v = rconv(v)
				end
				set.n += 1
				if v == NULL then
					set.null = true
				else
					table.insert(set.all, v)
					local key = hashKey(v)
					if key ~= key then
						set.nan = true
					else
						local b = set.buckets[key]
						if not b then
							set.buckets[key] = { v }
							set.count += 1
						elseif b[1] ~= v then
							table.insert(b, v)
						end
					end
				end
			end
			return set
		end
		local buildSet = if memoRefs
			then memoRuns(build, memoRefs, function(set)
				return valuesBytes(set.all) + 8 * set.n
			end)
			else build
		-- the set of a subquery that reads no outer query, made once, or the error it failed with
		local cached, broken = nil, nil
		local function once(e)
			if broken then
				error(broken, 0)
			end
			cached = build(e)
			return cached
		end
		-- the planner looks up the rows of such a list (see planList). When the subquery fails,
		-- it reads every row, as only a row whose other terms are true comes to the error.
		local ty = if correlated or neg or sub.scope.volatile then nil else listType(sub)
		if ty then
			local scope = cctx.scope
			scope.lists = scope.lists or {}
			scope.lists[n] = {
				type = ty,
				get = function(e)
					if not cached and not broken then
						local scanned = root.scanned
						local ok, err = pcall(once, e)
						if not ok then
							broken, root.scanned = err, scanned
						end
					end
					return cached
				end,
			}
		end
		return function(e)
			local set = cached
			if not set then
				set = if correlated then buildSet(e) else once(e)
			end
			if set.n == 0 then
				return if neg then I1 else I0
			end
			local a = fa(e)
			if a == NULL then
				return NULL
			end
			if lconv then
				a = lconv(a)
			end
			local found = false
			local key = hashKey(a)
			if set.nan or key ~= key then
				for _, v in set.all do
					tick(ck)
					if compare(a, v) == 0 then
						found = true
						break
					end
				end
			else
				local b = set.buckets[key]
				if b then
					for _, v in b do
						if compare(a, v) == 0 then
							found = true
							break
						end
					end
				end
			end
			if found then
				return if neg then I0 else I1
			end
			if set.null then
				return NULL
			end
			return if neg then I1 else I0
		end
	end

	return {
		brokenCheck = brokenCheck,
		changedOutside = changedOutside,
		checkExpr = checkExpr,
		commit = commit,
		dropTable = dropTable,
		compileCheck = compileCheck,
		endTransaction = endTransaction,
		evalConst = evalConst,
		isConstraintError = isConstraintError,
		joinLevel = joinLevel,
		keep = keep,
		NEEDS_REGEX = NEEDS_REGEX,
		prepareChecks = prepareChecks,
		rollback = rollback,
		selectForTable = selectForTable,
		undoLevel = undoLevel,
		runDelete = runDelete,
		runInsert = runInsert,
		runSelect = runSelect,
		runUpdate = runUpdate,
		subAffinity = subAffinity,
		subquery = subquery,
	}
end

return M
