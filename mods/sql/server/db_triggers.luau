--!nonstrict
-- Triggers: who listens to which table, and what changed.
--
-- A watcher follows the table of one name in one database, also when that table is made
-- later, renamed, dropped, or made again. While it has one, it is in that table's box, which
-- belongs to the table's storage: every database on that storage finds the same box, also
-- after a reload. db_exec.luau notes each row it changes in a table whose box wants the
-- event (note), in the log of the statement, so a table that nobody listens to costs a look
-- at its box. A statement's list of changes goes the way of its rows: a transaction keeps it
-- until its commit, and an undo drops it. Once the storages are written, deliver gives each
-- watcher the changes it asked for, as one item for each statement and table.
--
-- A watcher with a push function (sql's gates) gets its items there. The items of the ones
-- with a callback (table:onChange) wait in one queue, which fire goes through from sql's tick,
-- so no callback runs inside a statement. Both hand an item back with release once they are
-- done with it: only so many changes wait for one watcher, and in all, and the newest are
-- dropped past that.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

-- What outlives a build: the boxes of the storages whose key isn't a Lua table (a Lua table
-- key holds its own, under field), the watchers, and the queue. A watcher on tables in a
-- game's components stays until it is stopped; any other lives as long as its database.
function M.state()
	return {
		boxes = setmetatable({}, { __mode = "k" }),
		field = {},
		watchers = {},
		others = setmetatable({}, { __mode = "k" }),
		queue = {},
		head = 1,
		tail = 0,
		-- what waits, all watchers together: the changes and the items; and the number of the
		-- newest item
		rows = 0,
		items = 0,
		seq = 0,
	}
end

-- The most items that wait for one watcher, and the most changes in them, then both for all
-- watchers together, where the ones that share a list of changes count it once. A single item
-- is taken whatever its size, when nothing else waits, and so are the items of a watcher with
-- no more than FEW_ITEMS items or FEW_ROWS changes, so that nobody else's changes take its
-- place.
M.MAX_ITEMS = 1000
M.MAX_ROWS = 100000
M.MAX_ALL_ITEMS = 50000
M.MAX_ALL_ROWS = 500000
M.FEW_ITEMS = 100
M.FEW_ROWS = 1000
-- The most changes one level of an open transaction keeps, past what one statement made.
M.MAX_HELD = 100000
-- How often the callbacks' tables are looked for again by name.
M.CHECK_SECONDS = 0.2

function M.make(P)
	local NULL, fail, failAt, state = P.NULL, P.fail, P.failAt, P.triggerState
	local errText = P.errText
	local newClock, ownValue, toInt = P.values.newClock, P.values.ownValue, P.values.toInt
	local ROWID_NAMES = { rowid = true, oid = true, _rowid_ = true }

	-- Boxes ---------------------------------------------------------------------------------

	-- The box of the storage with this key: its watchers, and for each event whether one of
	-- them wants it.
	local function boxFor(key)
		local own = type(key) == "table"
		local box = if own then rawget(key, state.field) or state.boxes[key] else state.boxes[key]
		if not box then
			box = { list = {}, insert = false, update = false, delete = false }
			if not (own and pcall(rawset, key, state.field, box)) then
				state.boxes[key] = box
			end
		end
		return box
	end

	-- Drops the box of a storage that is gone, or that nobody listens to.
	local function dropBox(key, gone: boolean?)
		local box = state.boxes[key]
		if box and (gone or #box.list == 0) then
			state.boxes[key] = nil
		end
	end

	local function refreshBox(box)
		box.insert, box.update, box.delete = false, false, false
		for _, w in box.list do
			for event in w.events do
				box[event] = true
			end
		end
	end

	local function moveTo(w, box)
		local was = w.box
		if was == box then
			return
		end
		w.box = box
		if was then
			local at = table.find(was.list, w)
			if at then
				table.remove(was.list, at)
			end
			refreshBox(was)
		end
		if box then
			table.insert(box.list, w)
			refreshBox(box)
		end
	end

	-- What changed ----------------------------------------------------------------------------

	-- Notes a row that a statement changed, in its log tx, as { table, event, row id, old
	-- values, new values, the id before an UPDATE that changed it, the columns the UPDATE sets
	-- (see compileSets in db_exec.luau) }, with false for what there is none of. The values are
	-- the table's own arrays, which nothing changes once they are in it.
	local function note(tx, tbl, event: string, id: number, old, new, was, sets)
		local list = tx.events
		if not list then
			list = {}
			tx.events = list
		end
		list[#list + 1] = { tbl, event, id, old, new, was, sets }
	end

	-- Moves what a log noted into the log of the transaction level around it: from.events is
	-- one statement's list, and from.lists has one for each statement.
	local function moveEvents(from, into)
		local lists = from.lists
		if from.events then
			lists = { from.events }
		end
		from.events, from.lists = nil, nil
		if not lists then
			return
		end
		local out, held = into.lists, into.held or 0
		if not out then
			out = {}
			into.lists = out
		end
		for _, list in lists do
			if held > 0 and held + #list > M.MAX_HELD then
				-- too many: only one change of each kind
				local lost, kinds = {}, {}
				for _, e in list do
					local byKind = kinds[e[1]]
					if not byKind then
						byKind = {}
						kinds[e[1]] = byKind
					end
					local kind = e[7] or e[2]
					if not byKind[kind] then
						byKind[kind] = true
						table.insert(lost, e)
					end
				end
				list = { lost = lost }
			end
			held += #list
			table.insert(out, list)
		end
		into.held = held
	end

	local function dropEvents(tx)
		tx.events, tx.lists, tx.held = nil, nil, nil
	end

	-- Whether watcher w reacts to change e: its event, and for an UPDATE, one of its columns
	-- among those it sets. All changes with the same event and list of columns are alike.
	local function wants(w, e): boolean
		local event = e[2]
		if not w.events[event] then
			return false
		end
		local columns, sets = w.columns, e[7]
		if event ~= "update" or not columns or not sets then
			return true
		end
		local tbl = e[1]
		for _, s in sets do
			local ci = if s.ci == 0 then tbl.pkCol else s.ci
			local col = ci and tbl.cols[ci]
			if col and columns[string.lower(col.name)] then
				return true
			end
		end
		return false
	end

	-- The changes one statement made to one table, for its watchers: kinds has the first change
	-- of each kind (see wants), and lists the ones that some watcher got, by which kinds they
	-- have, so that watchers of the same kinds share one.
	local function newOffer(name: string, names, all)
		local kinds, at = {}, {}
		for _, e in all do
			local kind = e[7] or e[2]
			if not at[kind] then
				table.insert(kinds, e)
				at[kind] = #kinds
			end
		end
		return { name = name, names = names, all = all, kinds = kinds, at = at, lists = {} }
	end

	-- The list of changes watcher w gets of offer o, as { changes, n = how many, users = how many
	-- items have it }, or nil for none.
	local function listFor(w, o)
		local take, has, any = table.create(#o.kinds), {}, false
		for i, e in o.kinds do
			local yes = wants(w, e)
			take[i], any = if yes then "1" else "0", any or yes
			has[i] = yes
		end
		if not any then
			return nil
		end
		local key = table.concat(take)
		local list = o.lists[key]
		if not list then
			local changes = o.all
			if string.find(key, "0", 1, true) then
				changes = {}
				for _, e in o.all do
					if has[o.at[e[7] or e[2]]] then
						table.insert(changes, e)
					end
				end
			end
			list = { changes = changes, n = #changes, users = 0 }
			o.lists[key] = list
		end
		return list
	end

	-- Counts changes that a watcher doesn't get, as too many wait already.
	local function lose(w)
		w.lost += 1
		if w.onLost then
			pcall(w.onLost, w)
		end
	end

	local function offer(w, o)
		local list = listFor(w, o)
		if not list then
			return
		end
		local n = list.n
		if
			w.items >= M.MAX_ITEMS
			or (w.items > 0 and w.rows + n > M.MAX_ROWS)
			or (state.items >= M.MAX_ALL_ITEMS and w.items >= M.FEW_ITEMS)
			or (
				list.users == 0
				and state.rows > 0
				and state.rows + n > M.MAX_ALL_ROWS
				and w.rows + n > M.FEW_ROWS
			)
		then
			lose(w)
			return
		end
		if w.items == 0 then
			w.lost = 0
		end
		w.items += 1
		state.items += 1
		w.rows += n
		if list.users == 0 then
			state.rows += n
		end
		list.users += 1
		state.seq += 1
		local item = {
			table = o.name,
			names = o.names,
			changes = list.changes,
			list = list,
			seq = state.seq,
		}
		w.waiting[item] = true
		if w.push then
			w.push(item)
		else
			state.tail += 1
			state.queue[state.tail] = { w = w, item = item }
		end
	end

	-- Gives the watchers what a log noted, now that it is saved. gone is a table that was
	-- dropped with it, whose own rows count as no change.
	local function deliver(tx, gone)
		local lists = tx.lists or { tx.events }
		dropEvents(tx)
		for _, list in lists do
			if list.lost then
				local told = {}
				for _, e in list.lost do
					for _, w in table.clone(e[1].box.list) do
						if not told[w] and not w.dead and wants(w, e) then
							told[w] = true
							lose(w)
						end
					end
				end
				continue
			end
			-- the changes of each table, in the order the tables first changed
			local order, by = {}, {}
			for _, e in list do
				local tbl = e[1]
				local mine = by[tbl]
				if not mine then
					mine = {}
					by[tbl] = mine
					table.insert(order, tbl)
				end
				table.insert(mine, e)
			end
			for _, tbl in order do
				if tbl == gone then
					continue
				end
				local names = table.create(#tbl.cols)
				for i, col in tbl.cols do
					names[i] = col.name
				end
				local o = newOffer(tbl.name, names, by[tbl])
				-- a copy, as a push function may stop a watcher
				for _, w in table.clone(tbl.box.list) do
					if not w.dead then
						offer(w, o)
					end
				end
			end
		end
	end

	-- Marks an item as done with, so that it no longer counts as waiting.
	local function release(w, item)
		if item.done then
			return
		end
		item.done = true
		w.waiting[item] = nil
		local list = item.list
		w.items -= 1
		state.items -= 1
		w.rows -= list.n
		list.users -= 1
		if list.users == 0 then
			state.rows -= list.n
		end
	end

	-- Drops everything that waits for watcher w.
	local function clear(w)
		for item in table.clone(w.waiting) do
			release(w, item)
		end
	end

	-- The changes of an item as lists of one event each, in an order that leaves each row's
	-- own changes as they happened: a change joins the last list of its event, unless a later
	-- list has its row. So an INSERT OR REPLACE of many rows gives one list of deletes and one
	-- of inserts.
	local function groups(changes)
		local out = {}
		local last, seen = {}, {}
		for _, e in changes do
			local event, id, was = e[2], e[3], e[6]
			local at = last[event]
			local after = seen[id] or 0
			if was then
				after = math.max(after, seen[was] or 0)
			end
			if not at or after > at then
				at = #out + 1
				out[at] = {}
				last[event] = at
			end
			table.insert(out[at], e)
			seen[id] = at
			if was then
				seen[was] = at
			end
		end
		return out
	end

	-- Watchers ----------------------------------------------------------------------------------

	-- The table watcher w is after, or nil and why there is none.
	local function find(w)
		local db = w.db
		db:refresh()
		local tbl = w.tbl
		if tbl and w.list == db.list then
			tbl:sync()
			if tbl:named() and string.lower(tbl.name) == w.lname then
				return tbl
			end
		end
		for _, st in db.list do
			st:sync()
			if st:named() and string.lower(st.name) == w.lname then
				return st
			end
		end
		for _, st in db.list do
			local name = st.badName or st.headName
			if st.status == "bad" and name and string.lower(name) == w.lname then
				return nil, st.error
			end
		end
		return nil, "no such table: " .. w.name
	end

	-- Finds the table of a watcher again; w.problem says why it has none, or that a column it
	-- limits updates to isn't there.
	local function check(w)
		if not w.db then
			moveTo(w, nil)
			w.tbl, w.problem = nil, nil
			return
		end
		local ok, tbl, why = pcall(find, w)
		if not ok then
			tbl, why = nil, errText(tbl)
		end
		moveTo(w, tbl and tbl.box)
		w.tbl, w.list = tbl, w.db.list
		if tbl and w.columns then
			for lname, name in w.columns do
				if not tbl.colIdx[lname] then
					why = string.format("table %s has no column named %s", tbl.name, name)
				end
			end
		end
		w.problem = why
	end

	-- Points watcher w at the table called name in db, or at none without db. events is a set of
	-- "insert", "update", and "delete", and columns, when given, has the names an UPDATE must set
	-- one of, by their lowercase names.
	local function aim(w, db, name: string, events, columns)
		local was = w.db
		if was ~= db then
			state.watchers[w], state.others[w] = nil, nil
			if was and was.watching then
				was.watching[w] = nil
			end
			if db and db.provider.alive then
				state.watchers[w] = true
			elseif db then
				state.others[w] = true
				db.watching = db.watching or {}
				db.watching[w] = true
			end
		end
		w.db, w.name, w.lname = db, name, string.lower(name)
		w.events, w.columns = events, columns
		w.list = nil
		if w.box then
			refreshBox(w.box)
		end
		check(w)
	end

	-- A new watcher, which aim points at a table. opts has push, which gets each item, or
	-- callback, with owner (see onChange), and onLost, which is called when changes were dropped.
	local function watcher(opts)
		return {
			push = opts.push,
			onLost = opts.onLost,
			callback = opts.callback,
			owner = opts.owner,
			-- the items it has yet to hand back, how many they are, and the changes in them
			waiting = {},
			items = 0,
			rows = 0,
			-- the statements whose changes it didn't get, since it last had nothing waiting
			lost = 0,
			dead = false,
		}
	end

	local function stop(w)
		if w.dead then
			return
		end
		aim(w, nil, "", {}, nil)
		clear(w)
		w.dead = true
		if w.owner then
			pcall(w.owner.stop)
		end
	end

	-- After CREATE TABLE, DROP TABLE, or ALTER TABLE: the watchers of these names, and of
	-- tables that have another name now, look for their table again.
	local function renamed(name: string?, newName: string?)
		local a, b = string.lower(name or ""), string.lower(newName or "")
		for _, set in { state.watchers, state.others } do
			local list = {}
			for w in set do
				local tbl = w.tbl
				if
					w.lname == a
					or w.lname == b
					or (tbl and (tbl.name == nil or string.lower(tbl.name) ~= w.lname))
				then
					table.insert(list, w)
				end
			end
			for _, w in list do
				check(w)
			end
		end
	end

	-- Stops every watcher with a push function: those of a run of the gates that ended.
	local function dropPushers()
		for _, set in { state.watchers, state.others } do
			local list = {}
			for w in set do
				if w.push then
					table.insert(list, w)
				end
			end
			for _, w in list do
				stop(w)
			end
		end
	end

	-- Callbacks ---------------------------------------------------------------------------------

	-- Runs fn at once, in a coroutine of its own.
	local function spawn(fn)
		local tasks = P.tasks
		if tasks and tasks.spawn then
			tasks.spawn(fn)
		else
			coroutine.resume(coroutine.create(fn))
		end
	end

	local function report(msg: string)
		local tasks = P.tasks
		if tasks and tasks.log then
			tasks.log(msg)
		else
			print("[sql] " .. msg)
		end
	end

	local function onChange(db, name: string, callback)
		local tasks = P.tasks
		local w = watcher({
			callback = callback,
			owner = if tasks and tasks.owner then tasks.owner() else nil,
			onLost = function(w)
				-- once, until they have all gone to the callback
				if w.lost == 1 then
					report(
						string.format(
							"too many changes of table %s wait for an onChange callback: "
								.. "the newest are dropped",
							w.name
						)
					)
				end
			end,
		})
		aim(w, db, name, { insert = true, update = true, delete = true }, nil)
		return w
	end

	-- A row's values by the names of their columns, with NULL left out.
	local function valuesOf(names, vals)
		if not vals then
			return nil
		end
		local out = {}
		for i, name in names do
			local v = vals[i]
			if v ~= NULL then
				out[name] = if type(v) == "userdata" then ownValue(v) else v
			end
		end
		return out
	end

	-- Calls the callback of w with one list of groups, whose rows are made for this call.
	local function call(w, list, names)
		local rows = table.create(#list)
		for i, e in list do
			rows[i] = {
				id = toInt(e[3]),
				oldId = if e[6] then toInt(e[6]) else nil,
				old = valuesOf(names, e[4]),
				new = valuesOf(names, e[5]),
			}
		end
		local event, callback = list[1][2], w.callback
		spawn(function()
			local ok, err = pcall(callback, event, rows)
			if not ok then
				report(
					string.format(
						"an onChange callback of table %s failed: %s",
						w.name,
						errText(err)
					)
				)
			end
		end)
	end

	-- Whether the watcher's mod and database are still there.
	local function lives(w): boolean
		if w.owner and not w.owner.alive() then
			return false
		end
		local alive = w.db.provider.alive
		return not alive or alive()
	end

	-- Calls the callbacks for the items up to number upTo (all without it), oldest first, for
	-- about ms milliseconds, and at least one. The changes that a callback makes come after
	-- upTo, so they wait for the next tick.
	local function fire(ms: number?, upTo: number?)
		local deadline = os.clock() + (ms or math.huge) / 1000
		local queue = state.queue
		local most = upTo or state.seq
		while state.head <= state.tail do
			local job = queue[state.head]
			local w, item = job.w, job.item
			if item.seq > most then
				break
			end
			if not w.dead and not lives(w) then
				stop(w)
			end
			local list, over = nil, true
			if not w.dead then
				job.groups = job.groups or groups(item.changes)
				job.at = (job.at or 0) + 1
				list = job.groups[job.at]
				over = job.at >= #job.groups
			end
			if over then
				queue[state.head] = nil
				state.head += 1
				release(w, item)
			end
			if list then
				call(w, list, item.names)
				if os.clock() >= deadline then
					break
				end
			end
		end
		if state.head > state.tail then
			state.head, state.tail = 1, 0
		end
	end

	-- Looks for the tables of the callbacks again, for about ms milliseconds a call, and stops
	-- the ones whose mod or database is gone.
	local round, roundAt, checkedAt = {}, 1, 0
	local function checkAll(ms: number)
		if roundAt > #round then
			local now = os.clock()
			if
				now - checkedAt < M.CHECK_SECONDS
				or (next(state.watchers) == nil and next(state.others) == nil)
			then
				return
			end
			checkedAt = now
			round, roundAt = {}, 1
			for _, set in { state.watchers, state.others } do
				for w in set do
					if w.callback then
						table.insert(round, w)
					end
				end
			end
		end
		local deadline = os.clock() + ms / 1000
		while roundAt <= #round do
			local w = round[roundAt]
			round[roundAt] = false
			roundAt += 1
			if not w.dead then
				if lives(w) then
					check(w)
				else
					stop(w)
				end
			end
			if os.clock() >= deadline then
				break
			end
		end
	end

	-- Statements of a trigger -------------------------------------------------------------------

	-- A column's name as a parameter has it: lowercase, with _ for each character that a
	-- parameter's name can't have.
	local function paramName(name: string): string
		return (string.gsub(string.lower(name), "[^%w_%$\128-\255]", "_"))
	end

	-- The parameters of one statement, for bindings.
	local function readBindings(sql: string, names, ck)
		local out = {}
		for _, p in P.parser.parse(sql, ck).params or {} do
			local name = p.v
			if type(name) ~= "string" then
				failAt(p.s, "use :event, :old_<column>, and :new_<column> in place of ?")
			end
			local lname = string.lower(name)
			if lname == "event" then
				table.insert(out, { name, "event", 0 })
				continue
			end
			local side, rest = string.match(lname, "^(%a+)_(.+)$")
			if side ~= "old" and side ~= "new" then
				failAt(
					p.s,
					"no such value: %s\n(use :event, :old_<column>, or :new_<column>)",
					name
				)
			end
			local found = nil
			for i, col in names do
				if paramName(col) == rest then
					if found then
						failAt(
							p.s,
							":%s can mean the column %s or %s:\nrename one of them",
							name,
							names[found],
							col
						)
					end
					found = i
				end
			end
			if not found and ROWID_NAMES[rest] then
				found = 0
			end
			if not found then
				failAt(p.s, "no such column: %s (in :%s)", rest, name)
			end
			table.insert(out, { name, side, found })
		end
		return out
	end

	-- What each parameter of a trigger's statement stands for, with names, the columns of the
	-- changed table: a list of { its name, "event", "old", or "new", the column's number (0 for
	-- the row id) }. Any other parameter fails, as it would be NULL in every run, and so does a
	-- statement that takes more than ms milliseconds to read.
	local function bindings(sql: string, names, ms: number)
		local ck = newClock(ms)
		local pieces, starts = P.parser.split(sql, ck)
		if #pieces == 0 then
			fail("empty statement")
		elseif #pieces > 1 then
			failAt(starts[2], "%s", P.gateMany)
		end
		local ok, out = pcall(readBindings, pieces[1], names, ck)
		if not ok then
			if type(out) == "table" and out.position then
				out.position += starts[1] - 1
			end
			error(out, 0)
		end
		return out
	end

	-- The parameters for change e.
	local function paramsFor(binds, e)
		local out = {}
		for _, b in binds do
			local kind = b[2]
			if kind == "event" then
				out[b[1]] = e[2]
			else
				local vals = if kind == "old" then e[4] else e[5]
				if vals then
					out[b[1]] = vals[b[3]]
				end
			end
		end
		return out
	end

	return {
		aim = aim,
		-- the number of the newest item
		last = function(): number
			return state.seq
		end,
		-- whether an item waits for a callback
		waiting = function(): boolean
			return state.head <= state.tail
		end,
		bindings = bindings,
		boxFor = boxFor,
		check = check,
		checkAll = checkAll,
		clear = clear,
		deliver = deliver,
		dropBox = dropBox,
		dropEvents = dropEvents,
		dropPushers = dropPushers,
		fire = fire,
		groups = groups,
		limits = M,
		moveEvents = moveEvents,
		note = note,
		onChange = onChange,
		paramsFor = paramsFor,
		release = release,
		renamed = renamed,
		stop = stop,
		watcher = watcher,
	}
end

return M
