--!nonstrict
-- A SQL Table Storage brick's table across a save and load. A run that finds no such brick
-- at its spot high above the world places one, fills a table that reaches the brick's last
-- page part, and skips the save check. Once the world is saved and loaded again, the next
-- run finds the brick, checks every row and page, and removes the brick, so the run after
-- that starts over. Each run also checks how many text fields each part of the brick holds.

local Database = require("../api")
local Specs = require("../../define/gate_specs")
local Helpers = require("@lib_helpers/server/api")
local Test = require("@lib_helpers/server/test")

local STORE = "sql:table_storage"
local SPOT = Vector3i(-3000, -3000, 63000)
-- rows of 8,000 bytes: one a page, so 470 of them reach the last part
local ROWS = 470
local SIZE = 8000
local BATCH = 10
-- the most saved fields a component may have with room to spare: a world whose save has a
-- component of more than 100 doesn't load
local MOST_FIELDS = 64

local function pagesOf(): { number }
	for _, g in Specs do
		if g.id == "table_storage" then
			return g.pages
		end
	end
	return {}
end

local function rowText(i: number): string
	return string.format("%04d", i) .. string.rep(string.char(97 + i % 26), SIZE - 4)
end

-- the brick's components, its own first, then each hidden part's
local function partsOf(brick)
	local parts = {}
	for part = 1, #pagesOf() do
		local id = if part == 1 then STORE else STORE .. "_" .. part
		local t = Content.Component.Get(id)
		table.insert(parts, t and t:Get(brick) or false)
	end
	return parts
end

local function has(c, name: string): boolean
	local ok, v = pcall(function()
		return c[name]
	end)
	return ok and type(v) == "string"
end

return function(T)
	local describe, it, check = T.describe, T.it, T.check
	-- set when this run of the server placed the brick, so a brick found without it came
	-- from a world load
	local state = Helpers.keep("sql:testsSavedTable", function()
		return { placed = false }
	end)

	describe("SQL Table Storage across a save and load", function()
		local grid = Game.globalGrid
		local found = grid:FindInBox(SPOT, SPOT)
		if found and not state.placed then
			local sc = Test.component(found, STORE)
			local parts = partsOf(found)
			it("loads with every part of the brick", function()
				for part, c in parts do
					check("part " .. part .. " is on the brick", c ~= false)
				end
			end)
			it("keeps the pages in every part", function()
				local first = 1
				for part, count in pagesOf() do
					local c = parts[part]
					local name = "Page" .. first
					check(
						"part " .. part .. " holds " .. name,
						c and has(c, name) and #c[name] > 0,
						tostring(c and has(c, name) and #c[name])
					)
					first += count
				end
			end)
			it("keeps every row", function()
				Database.forget(sc)
				local db = Database.attach(sc)
				local ok, r = db:try(
					"SELECT id, substr(v, 1, 4), length(v), substr(v, -1) FROM kept ORDER BY id"
				)
				check("the table reads", ok, tostring(r))
				if not ok then
					return
				end
				check("every row is there", #r.data == ROWS, tostring(#r.data))
				local bad = 0
				for i, row in r.data do
					local want = rowText(i)
					if
						row[1] ~= integer.create(i)
						or row[2] ~= string.sub(want, 1, 4)
						or row[3] ~= integer.create(SIZE)
						or row[4] ~= string.sub(want, -1)
					then
						bad += 1
					end
				end
				check("every row holds what was written", bad == 0, bad .. " rows differ")
			end)
			it("takes writes after the load", function()
				local db = Database.attach(sc)
				local ok, err = db:try("UPDATE kept SET v = 'changed' WHERE id = 1")
				check("an update works", ok, tostring(err))
				local ok2, r = db:try("SELECT v FROM kept WHERE id = 1")
				check("and reads back", ok2 and r.data[1][1] == "changed", tostring(r))
			end)
			found:Delete()
			Database.forget(sc)
			return
		end

		if not found then
			local bl = Builder()
			bl.grid = grid
			bl.asset = Test.asset("sql:table_storage_gate")
			found = bl:Place(SPOT, Enum.Orientation.Z_Positive_0)
			check("the brick is placed", found ~= nil)
			if not found then
				return
			end
			state.placed = true
			local sc = Test.component(found, STORE)
			local db = Database.attach(sc)
			it("creates the table", function()
				local ok, err = db:try("CREATE TABLE kept (id INTEGER PRIMARY KEY, v TEXT)")
				check("CREATE TABLE works", ok, tostring(err))
			end)
			for from = 1, ROWS, 50 do
				it("writes rows " .. from .. " on", function()
					for i = from, math.min(from + 49, ROWS), BATCH do
						local marks, values = {}, {}
						for j = i, math.min(i + BATCH - 1, ROWS) do
							table.insert(marks, "(?, ?)")
							table.insert(values, integer.create(j))
							table.insert(values, rowText(j))
						end
						local ok, err = db:try(
							"INSERT INTO kept (id, v) VALUES " .. table.concat(marks, ", "),
							values
						)
						if not check("rows " .. i .. " on are written", ok, tostring(err)) then
							return
						end
					end
				end)
			end
			it("fills a page of the last part", function()
				local pages = pagesOf()
				local last = 1
				for part = 1, #pages - 1 do
					last += pages[part]
				end
				local c = partsOf(found)[#pages]
				check(
					"the last part holds Page" .. last,
					c and has(c, "Page" .. last) and #c["Page" .. last] > 0,
					tostring(c and has(c, "Page" .. last) and #c["Page" .. last])
				)
			end)
		end

		it("has at most " .. MOST_FIELDS .. " text fields in each part", function()
			local parts = partsOf(found)
			local total = 0
			for part, count in pagesOf() do
				total += count
				local c = parts[part]
				local fields = if part == 1 then count + 1 else count
				check(
					"part " .. part .. " has " .. fields .. " text fields",
					c and fields <= MOST_FIELDS,
					tostring(fields)
				)
			end
			-- every page is on one part, and no part has a page past its own
			local where = {}
			for n = 1, total + 1 do
				for part, c in parts do
					if c and has(c, "Page" .. n) then
						where[n] = (where[n] or 0) + 1
					end
				end
			end
			local bad = 0
			for n = 1, total do
				if where[n] ~= 1 then
					bad += 1
				end
			end
			check("each page is in one part", bad == 0, bad .. " pages are not")
			check("there are no more pages", where[total + 1] == nil)
		end)
		T.skip(
			"the table is kept by a save and load",
			"save the world, load it (br.World.SaveAs and br.World.Load), and run them again"
		)
	end)
end
