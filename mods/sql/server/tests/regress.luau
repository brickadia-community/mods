--!nonstrict
-- Hand-written regression checks for the engine that run on in-memory storages: names,
-- parameters, time limits, size caps, table limits and the metering of expression work.
-- Helpers.test("sql") runs them through tests/init.luau; tests/regress.luau runs them with the
-- checks that need Map Var bricks. check(name, ok, detail) counts each check, say(line) gets
-- a timing note, want(id) picks the sections to run (all by default), and describe(name, fn),
-- when given, runs each section as a block of its own.

local Database = require("../api")
local NULL = Database.NULL

return function(
	check: (string, any, any?) -> any,
	say: ((string) -> ())?,
	want: ((string) -> boolean)?,
	describe: ((string, () -> ()) -> ())?
)
	say = say or function() end
	want = want or function()
		return true
	end
	-- Runs fn as a describe block when one is given, so that a test runner can wait between
	-- blocks.
	local function part(name: string, fn: () -> ())
		if describe then
			describe(name, fn)
		else
			fn()
		end
	end
	-- Runs a numbered section when want picks it.
	local function section(id: string, fn: () -> ())
		if want(id) then
			part(id, fn)
		end
	end

	-- 2. A named parameter of false is false, not NULL
	section("2", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE b (id INTEGER PRIMARY KEY, flag BOOLEAN, n INTEGER)"))
		assert(db:try("INSERT INTO b (flag, n) VALUES (:f, $n)", { f = false, n = false }))
		local ok, r = db:try("SELECT flag, n, flag IS NULL FROM b")
		check(
			"2 false parameters stored",
			ok
				and r.data[1][1] == false
				and r.data[1][2] == integer.create(0)
				and r.data[1][3] == integer.create(0),
			ok and (tostring(r.data[1][1]) .. "," .. tostring(r.data[1][2]))
		)
	end)

	-- 3. quoteName doubles quotes; hostile names round-trip through CREATE TABLE and SELECT
	section("3", function()
		check(
			"3 quoteName",
			Database.quoteName('my "table"') == '"my ""table"""',
			Database.quoteName('my "table"')
		)
		local names = {
			'my "table"',
			'x" = 0 WHERE 1=1 --',
			"back`tick",
			"[brackets]",
			"a]b",
			"semi; DROP TABLE t",
			"café ünï",
			'""',
			"'single'",
			string.rep('"', 40),
		}
		local db = Database.memory()
		local bad = {}
		for i, n in names do
			local q = Database.quoteName(n)
			local col = Database.quoteName(n .. " col")
			local ok, e =
				db:try("CREATE TABLE " .. q .. " (id INTEGER PRIMARY KEY, " .. col .. " TEXT)")
			if not ok then
				table.insert(bad, n .. ": " .. e)
			else
				assert(db:try("INSERT INTO " .. q .. " (" .. col .. ") VALUES (?)", { n }))
				local ok2, r = db:try("SELECT " .. col .. " FROM " .. q)
				if not (ok2 and r.columns[1] == n .. " col" and r.data[1][1] == n) then
					table.insert(bad, n .. ": select " .. tostring(r))
				end
				local t = db:table(n)
				local id = t:set(nil, { [n .. " col"] = "via handle" })
				if t:get(id)[n .. " col"] ~= "via handle" then
					table.insert(bad, n .. ": handle")
				end
			end
		end
		local seen = {}
		for _, n in db:tableNames() do
			seen[n] = true
		end
		for _, n in names do
			if not seen[n] then
				table.insert(bad, n .. ": not in tableNames")
			end
		end
		check("3 " .. #names .. " hostile names round-trip", #bad == 0, table.concat(bad, " | "))
		-- the Set Row attack: a map key that tries to rewrite every row
		assert(db:try("CREATE TABLE s (id INTEGER PRIMARY KEY, v INTEGER)"))
		assert(db:try("INSERT INTO s (v) VALUES (1), (2), (3)"))
		local ok = pcall(function()
			db:table("s"):set(1, { ['v" = 0 WHERE 1=1 --'] = 5 })
		end)
		local _, r = db:try("SELECT sum(v) FROM s")
		check(
			"3 Set Row key can't inject",
			not ok and r.data[1][1] == integer.create(6),
			tostring(r.data[1][1])
		)
		-- what goes wrong in a handle's method reads as SQL's message: Set Row's Error has no
		-- script path, and a script's error has the line that called the method
		assert(db:try("CREATE TABLE u (id INTEGER PRIMARY KEY, v TEXT UNIQUE)"))
		local u = db:table("u")
		u:set(nil, { v = "a" })
		local saved, text = u:trySet(nil, { v = "a" })
		check(
			"3 Set Row's error has no script path",
			saved == false and text == "UNIQUE constraint failed: u.v",
			text
		)
		local calls = {
			set = function()
				u:set(nil, { v = "a" })
			end,
			get = function()
				db:table("none"):get(1)
			end,
			delete = function()
				db:table("none"):delete(1)
			end,
			count = function()
				u:count("nope = 1")
			end,
		}
		for name, call in calls do
			local raised, err = pcall(call)
			check(
				`3 {name}'s error names the line that called it`,
				not raised
					and string.find(tostring(err), "regress.luau:%d+: ") ~= nil
					and not string.find(tostring(err), "database.luau", 1, true),
				tostring(err)
			)
		end
	end)

	-- 4. Empty names are refused
	section("4", function()
		local db = Database.memory()
		local a = db:try('CREATE TABLE "" (a INTEGER)')
		local b = db:try('CREATE TABLE z ("" INTEGER)')
		assert(db:try("CREATE TABLE y (a INTEGER)"))
		local c = db:try('CREATE INDEX "" ON y (a)')
		local d = db:try('ALTER TABLE y ADD COLUMN "" INTEGER')
		check("4 empty names refused", not a and not b and not c and not d)
	end)

	-- 5. Time limits, IN hash sets and the LIKE step budget
	section("5", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE t (id INTEGER PRIMARY KEY, n INTEGER, note TEXT)"))
		local t0, ok, e, ms, _, r, r0, long
		for chunk = 0, 7 do
			part("5 rows " .. chunk + 1, function()
				for i = chunk * 5, chunk * 5 + 4 do
					local vals = {}
					for j = 1, 500 do
						local k = i * 500 + j
						table.insert(
							vals,
							string.format("(%d, 'note %d abcabc %d')", k % 977, k, k * 7)
						)
					end
					assert(db:try("INSERT INTO t (n, note) VALUES " .. table.concat(vals, ", ")))
				end
			end)
		end
		part("5 an UPDATE over time", function()
			t0 = os.clock()
			ok, e =
				db:try("UPDATE t SET n = n + 1 WHERE note LIKE '%a_c%c_b%'", nil, { maxTime = 1 })
			ms = (os.clock() - t0) * 1000
			check(
				"5 over-time UPDATE fails",
				not ok and string.find(tostring(e), "ran longer than 1 ms", 1, true) ~= nil,
				tostring(e)
			)
			check("5 it stops near its limit", ms < 20, string.format("%.1f ms", ms))
			_, r = db:try("SELECT sum(n) FROM t")
			_, r0 = db:try("SELECT sum(n % 977) FROM t")
			check("5 no rows changed", r.data[1][1] == r0.data[1][1])
		end)
		part("5 IN with 2,000 constants", function()
			local list = {}
			for i = 1, 2000 do
				list[i] = tostring(i * 3)
			end
			t0 = os.clock()
			ok, r = db:try("SELECT count(*) FROM t WHERE n IN (" .. table.concat(list, ", ") .. ")")
			ms = (os.clock() - t0) * 1000
			local _, r2 = db:try("SELECT count(*) FROM t WHERE n % 3 = 0 AND n >= 3")
			check(
				"5 2,000-constant IN over 20,000 rows",
				ok and r.data[1][1] == r2.data[1][1],
				tostring(ok and r.data[1][1])
			)
			say("    IN with 2,000 constants, 20,000 rows: " .. string.format("%.1f ms", ms))
		end)
		part("5 the LIKE step budget", function()
			ok, e = db:try(
				"SELECT count(*) FROM t WHERE note LIKE '%a_c%'",
				nil,
				{ maxLikeSteps = 1000 }
			)
			check(
				"5 LIKE step budget",
				not ok and string.find(tostring(e), "LIKE and GLOB", 1, true) ~= nil,
				tostring(e)
			)
		end)
		part("5 LIKE on 30,000 bytes", function()
			long = string.rep("a", 30000)
			t0 = os.clock()
		end)
		part("5 a sort over time", function()
			ok, e = db:try("SELECT ? LIKE '%a_a%a_a%a_a%b'", { long }, { maxTime = 50 })
			ms = (os.clock() - t0) * 1000
			check(
				"5 LIKE on 30,000 bytes stays fast",
				ms < 200,
				string.format("%s, %.1f ms", tostring(e), ms)
			)
			ok, e = db:try(
				"SELECT id FROM t ORDER BY note DESC",
				nil,
				{ maxTime = 0.5, maxResult = 50000 }
			)
			check(
				"5 over-time sort fails",
				not ok and string.find(tostring(e), "ran longer", 1, true) ~= nil,
				tostring(e)
			)
		end)
	end)

	-- 6. Size caps and the table limits
	section("6", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE g (id INTEGER PRIMARY KEY, s TEXT)"))
		local vals = {}
		for i = 1, 2000 do
			table.insert(vals, "('" .. string.rep("x", 20) .. "')")
		end
		assert(db:try("INSERT INTO g (s) VALUES " .. table.concat(vals, ", ")))
		local ok, e, rows, _, c, lim, s, all, t0, rc2, rw, info
		local s3, all3, line, full, rc3, s4, d5, all4, id
		part("6 text caps", function()
			ok, e = db:try("SELECT group_concat(s) FROM g")
			check(
				"6 group_concat capped",
				not ok and string.find(tostring(e), "too big", 1, true) ~= nil,
				tostring(e)
			)
			ok = db:try("SELECT group_concat(s) FROM g WHERE id <= 1000")
			check("6 group_concat under the cap works", ok)
			ok, e =
				db:try("SELECT replace(?, 'a', ?)", { string.rep("a", 1000), string.rep("b", 40) })
			check("6 replace capped", not ok, tostring(e))
			ok, e =
				db:try("SELECT length(? || ?)", { string.rep("a", 16384), string.rep("b", 16384) })
			check("6 || at exactly 32,768 works", ok, tostring(e))
			ok, e = db:try("SELECT ? || ?", { string.rep("a", 16384), string.rep("b", 16385) })
			check("6 || over 32,768 fails", not ok, tostring(e))
			ok, e = db:try("SELECT regexp_replace(?, 'a', 'bbbb', 'g')", { string.rep("a", 9000) })
			check("6 regexp_replace capped", not ok, tostring(e))
		end)
		part("6 row caps", function()
			rows = {}
			for i = 1, 101 do
				rows[i] = "('r')"
			end
			ok, e = db:try(
				"INSERT INTO g (s) VALUES " .. table.concat(rows, ", "),
				nil,
				{ maxWrite = 100 }
			)
			_, c = db:try("SELECT count(*) FROM g")
			check(
				"6 row cap on INSERT",
				not ok and c.data[1][1] == integer.create(2000),
				tostring(e)
			)
			ok, e = db:try("DELETE FROM g", nil, { maxWrite = 100 })
			_, c = db:try("SELECT count(*) FROM g")
			check(
				"6 row cap on DELETE",
				not ok and c.data[1][1] == integer.create(2000),
				tostring(e)
			)
		end)
		part("6 the page cap", function()
			-- a storage at the page cap: header, 4,095 tiny pages and a full last page
			lim = Database.tableLimits
			s = Database.memoryStorage()
			local d2 = Database.open({ storage = s })
			assert(d2:try("CREATE TABLE cap (id INTEGER PRIMARY KEY, s TEXT)"))
			all = s:readAll()
			for k = 1, lim.pages - 1 do
				all[k] = k .. ",,sx"
			end
			local fill = {}
			for j = 1, 160 do
				fill[j] = (lim.pages - 1 + j) .. ",,s" .. string.rep("y", 50)
			end
			all[lim.pages] = table.concat(fill, "\n")
			s:writeAll(all)
			t0 = os.clock()
			local okc, rc = d2:try("SELECT count(*) FROM cap")
			say(string.format("    read %d pages: %.0f ms", lim.pages, (os.clock() - t0) * 1000))
			check(
				"6 a storage at the page cap reads",
				okc and rc.data[1][1] == integer.create(lim.pages - 1 + 160),
				tostring(okc and rc.data[1][1] or rc)
			)
			ok, e = d2:try("INSERT INTO cap (s) VALUES (?)", { string.rep("z", 200) })
			_, rc2 = d2:try("SELECT count(*) FROM cap")
			check(
				"6 a new row at the page cap goes into a page with room",
				ok
					and rc2.data[1][1] == integer.create(lim.pages + 160)
					and #s:readAll() == lim.pages,
				tostring(e)
			)
			ok = d2:try("UPDATE cap SET s = 'w' WHERE id = 7")
			_, rw = d2:try("SELECT s FROM cap WHERE id = 7")
			check("6 writes that fit still work", ok and rw.data[1][1] == "w")
		end)
		part("6 past the page cap", function()
			-- one page more, too many bytes or too many rows: the table reads as too large
			all[lim.pages + 1] = (lim.pages + 200) .. ",,sx"
			s:writeAll(all)
			info = Database.inspect(s)
			check(
				"6 a storage past the page cap is too large",
				info.status == "bad"
					and string.find(tostring(info.error), "table too large", 1, true) ~= nil,
				tostring(info.error)
			)
		end)
		part("6 the byte cap", function()
			s3 = Database.memoryStorage()
			local d4 = Database.open({ storage = s3 })
			assert(d4:try("CREATE TABLE big (id INTEGER PRIMARY KEY, s TEXT)"))
			all3 = s3:readAll()
			line = string.rep("x", 30000)
			full = lim.bytes // 30010
			for k = 1, full do
				all3[k] = k .. ",,s" .. line
			end
			s3:writeAll(all3)
			ok, e = d4:try("INSERT INTO big (s) VALUES (?)", { line })
			_, rc3 = d4:try("SELECT count(*) FROM big")
			check(
				"6 a row past the byte cap fails",
				not ok
					and string.find(tostring(e), "table too large", 1, true) ~= nil
					and rc3.data[1][1] == integer.create(full),
				tostring(e)
			)
		end)
		part("6 past the byte cap", function()
			all3[full + 1] = (full + 1) .. ",,s" .. line
			all3[full + 2] = (full + 2) .. ",,s" .. line
			s3:writeAll(all3)
			t0 = os.clock()
			info = Database.inspect(s3)
			check(
				"6 a storage past the byte cap is too large",
				info.status == "bad"
					and string.find(tostring(info.error), "table too large", 1, true) ~= nil,
				tostring(info.error)
			)
			say(
				string.format(
					"    refuse %d pages of 30 KB: %.1f ms",
					full + 2,
					(os.clock() - t0) * 1000
				)
			)
		end)
		part("6 the row cap", function()
			s4 = Database.memoryStorage()
			d5 = Database.open({ storage = s4 })
			assert(d5:try("CREATE TABLE r (id INTEGER PRIMARY KEY)"))
			all4 = s4:readAll()
			id = 0
			for k = 1, lim.rows // 1000 + 1 do
				local lines = table.create(1000)
				for j = 1, 1000 do
					id += 1
					lines[j] = id .. ","
				end
				all4[k] = table.concat(lines, "\n")
			end
			s4:writeAll(all4)
			-- a read outside a statement stops after maxReadTime and goes on at the next one
			info = Database.inspect(s4)
			check(
				"6 a big storage is read in parts",
				info.status == "loading"
					and string.find(tostring(info.error), "being read", 1, true) ~= nil,
				tostring(info.error)
			)
			info = Database.inspect(s4, false, math.huge)
			check(
				"6 a storage past the row cap is too large",
				info.status == "bad"
					and string.find(tostring(info.error), "table too large", 1, true) ~= nil,
				tostring(info.error)
			)
		end)
		part("6 at the row cap", function()
			all4[lim.rows // 1000 + 1] = nil
			s4:writeAll(all4)
			local reads = 0
			repeat
				info = Database.inspect(s4)
				reads += 1
			until info.status ~= "loading" or reads > 1000
			say(string.format("    a storage at the row cap reads in %d parts of 4 ms", reads))
			check(
				"6 a storage at the row cap reads",
				info.status == "ok" and info.rows == lim.rows,
				tostring(info.error)
			)
			ok, e = d5:try("INSERT INTO r (id) VALUES (NULL)")
			check(
				"6 a row past the row cap fails",
				not ok and string.find(tostring(e), "table too large", 1, true) ~= nil,
				tostring(e)
			)
		end)
		part("6 a failed write", function()
			-- a storage whose write fails: memory follows the storage again
			local real = Database.memoryStorage()
			local broken = false
			local fake = { key = {} }
			function fake:readAll()
				return real:readAll()
			end
			function fake:writeAll(entries)
				if broken then
					error("the storage refused the write")
				end
				real:writeAll(entries)
			end
			local d3 = Database.open({ storage = fake })
			assert(d3:try("CREATE TABLE w (id INTEGER PRIMARY KEY, v INTEGER)"))
			assert(d3:try("INSERT INTO w (v) VALUES (1), (2)"))
			broken = true
			ok, e = d3:try("INSERT INTO w (v) VALUES (3)")
			broken = false
			local _, rw2 = d3:try("SELECT count(*), sum(v) FROM w")
			check(
				"6 failed storage write rolls back",
				not ok
					and rw2.data[1][1] == integer.create(2)
					and rw2.data[1][2] == integer.create(3),
				tostring(e)
			)
			assert(d3:try("INSERT INTO w (v) VALUES (4)"))
			_, rw2 = d3:try("SELECT count(*), sum(v) FROM w")
			check(
				"6 and works after",
				rw2.data[1][1] == integer.create(3) and rw2.data[1][2] == integer.create(7)
			)
		end)
		part("6 long parameters", function()
			-- a parameter longer than a text value may be is refused, as SQLite refuses to bind it,
			-- so instr, replace and LIKE never read more; one the statement doesn't read isn't
			local huge = string.rep("ab", 40000)
			local okP, eP = db:try("SELECT instr(?, 'c')", { huge })
			check(
				"6 a parameter past the text limit is refused",
				not okP
					and string.find(tostring(eP), "parameter ?1 holds 80000 bytes", 1, true)
						~= nil,
				tostring(eP)
			)
			okP, eP = db:try("SELECT length(:big) WHERE ? LIKE '%c%'", { "x", big = huge })
			check(
				"6 a named parameter past the text limit is refused",
				not okP and string.find(tostring(eP), "parameter big holds", 1, true) ~= nil,
				tostring(eP)
			)
			okP, eP = db:try("SELECT length(?), ? LIKE '%c'", { string.rep("x", 32768), huge })
			check(
				"6 the second parameter is checked too",
				not okP and string.find(tostring(eP), "parameter ?2", 1, true) ~= nil,
				tostring(eP)
			)
			okP, eP = db:try("SELECT length(?)", { string.rep("x", 32768) })
			check(
				"6 a parameter of the most text is read",
				okP and eP.data[1][1] == integer.create(32768),
				tostring(eP)
			)
			okP, eP = db:try("SELECT 1", { huge })
			check("6 a parameter the statement doesn't read isn't checked", okP, tostring(eP))
		end)
	end)

	-- 9. count(*) of a table over maxScan rows
	section("9", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE c (id INTEGER PRIMARY KEY, v INTEGER)"))
		for chunk = 0, 3 do
			part("9 rows " .. chunk + 1, function()
				for _ = 1, 25 do
					local rows = table.create(500, "(1)")
					assert(db:try("INSERT INTO c (v) VALUES " .. table.concat(rows, ", ")))
				end
			end)
		end
		part("9 count(*)", function()
			local t0 = os.clock()
			local ok, r = db:try("SELECT count(*) FROM c", nil, { maxScan = 40000 })
			local ms = (os.clock() - t0) * 1000
			check(
				"9 count(*) of 50,000 rows",
				ok and r.data[1][1] == integer.create(50000),
				tostring(ok and r.data[1][1] or r)
			)
			say(string.format("    count(*) of 50,000 rows: %.2f ms", ms))
			local ok2 = db:try("SELECT count(*) FROM c WHERE v = 1", nil, { maxScan = 40000 })
			check("9 count(*) with WHERE still scans (fails over maxScan)", not ok2)
		end)
	end)

	-- 12. integer text out of range
	section("12", function()
		local db = Database.memory()
		local ok, r = db:try(
			"SELECT -9223372036854775808, typeof(-(9223372036854775808)), "
				.. "0x123456789ABCDEF, 9223372036854775807 IN (9.2233720368547758e18)"
		)
		check(
			"12 numbers",
			ok
				and tostring(r.data[1][1]) == "-9223372036854775808"
				and r.data[1][2] == "integer"
				and tostring(r.data[1][3]) == "81985529216486895"
				and r.data[1][4] == integer.create(0)
		)
	end)

	-- 13. Expression work is metered: slow functions stop at the time limit, even on one row
	section("13", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE t (s TEXT)"))
		assert(db:try("INSERT INTO t VALUES (?)", { string.rep("a", 16384) }))
		local function nest(open, close, depth, inner)
			return string.rep(open, depth) .. inner .. string.rep(close, depth)
		end
		part("13 nested functions", function()
			for _, case in
				{
					{ "substr", "substr(", ", 1)" },
					{ "ltrim", "ltrim(", ", 'b')" },
					{ "trim", "trim(", ")" },
					{ "replace", "replace(", ", 'a', 'a')" },
					{ "||", "(", " || '')" },
				}
			do
				local t0 = os.clock()
				local ok, e = db:try(
					"SELECT length(" .. nest(case[2], case[3], 250, "s") .. ") FROM t",
					nil,
					{ maxTime = 4 }
				)
				local ms = (os.clock() - t0) * 1000
				check(
					"13 250 nested " .. case[1] .. " on 16 KB stops in time",
					(ok or string.find(tostring(e), "query too large", 1, true) ~= nil) and ms < 40,
					string.format("%.1f ms %s", ms, tostring(e))
				)
				say(string.format("    250 nested %s on 16 KB, 4 ms limit: %.1f ms", case[1], ms))
			end
		end)
		part("13 LIKE on long rows", function()
			local db2 = Database.memory()
			assert(db2:try("CREATE TABLE u (s TEXT)"))
			for chunk = 0, 1 do
				part("13 rows of 32 KB " .. chunk + 1, function()
					for _ = 1, 50 do
						assert(db2:try("INSERT INTO u VALUES (?)", { string.rep("a", 32000) }))
					end
				end)
			end
			part("13 LIKE without _", function()
				local t0 = os.clock()
				local ok, e = db2:try(
					"SELECT count(*) FROM u WHERE s LIKE ?",
					{ "%" .. string.rep("a", 1000) .. "b%" },
					{ maxTime = 4 }
				)
				local ms = (os.clock() - t0) * 1000
				check(
					"13 LIKE without _ on 100 rows of 32 KB stops in time",
					not ok and ms < 40,
					string.format("%.1f ms %s", ms, tostring(e))
				)
				say(
					string.format(
						"    LIKE '%%a...ab%%' on 100 rows of 32 KB, 4 ms limit: %.1f ms",
						ms
					)
				)
				ok, e = db2:try(
					"SELECT count(*) FROM u WHERE s LIKE '%a%'",
					nil,
					{ maxLikeSteps = 100000 }
				)
				check(
					"13 LIKE without _ counts its steps",
					not ok and string.find(tostring(e), "LIKE", 1, true) ~= nil,
					tostring(e)
				)
			end)
		end)
		part("13 substr and trim", function()
			-- substr, trim, ltrim and rtrim against the per-character forms they replaced, on
			-- ASCII, UTF-8 and bytes that aren't UTF-8
			local function nextChar(str, i)
				local c = string.byte(str, i)
				if not c then
					return i + 1
				end
				i += 1
				if c >= 0xC0 then
					local b = string.byte(str, i)
					while b and b >= 0x80 and b < 0xC0 do
						i += 1
						b = string.byte(str, i)
					end
				end
				return i
			end
			local function chars(str)
				local list, i = {}, 1
				while i <= #str do
					local j = nextChar(str, i)
					table.insert(list, string.sub(str, i, j - 1))
					i = j
				end
				return list
			end
			local function refSubstr(str, p1, p2)
				local list = chars(str)
				local len = #list
				local neg = false
				if p2 == nil then
					p2 = math.huge
				elseif p2 < 0 then
					p2, neg = -p2, true
				end
				if p1 < 0 then
					p1 += len
					if p1 < 0 then
						p2 += p1
						if p2 < 0 then
							p2 = 0
						end
						p1 = 0
					end
				elseif p1 > 0 then
					p1 -= 1
				elseif p2 > 0 then
					p2 -= 1
				end
				if neg then
					p1 -= p2
					if p1 < 0 then
						p2 += p1
						p1 = 0
					end
				end
				return table.concat(list, "", p1 + 1, math.min(len, p1 + p2))
			end
			local function refTrim(str, set, left, right)
				local inSet = {}
				for _, c in chars(set) do
					inSet[c] = true
				end
				local list = chars(str)
				local a, b = 1, #list
				if left then
					while a <= b and inSet[list[a]] do
						a += 1
					end
				end
				if right then
					while b >= a and inSet[list[b]] do
						b -= 1
					end
				end
				return table.concat(list, "", a, b)
			end
			-- ASCII, two-, three- and four-byte characters, lone continuation bytes and bad leads
			local PIECES = {
				"a",
				"b",
				" ",
				"\195\169",
				"\226\130\172",
				"\240\159\152\128",
				"\128",
				"\191",
				"\192",
				"\224\128",
				"\255",
			}
			local seed = 7
			local function rand(n)
				seed = (seed * 1103515245 + 12345) % 2147483648
				return seed % n + 1
			end
			local function randText(n)
				local t = {}
				for k = 1, n do
					t[k] = PIECES[rand(#PIECES)]
				end
				return table.concat(t)
			end
			local bad, total = {}, 0
			for _ = 1, 400 do
				local str = randText(rand(12) - 1)
				local p1, p2 = rand(15) - 8, rand(15) - 8
				local set = randText(rand(3))
				for _, c in
					{
						{ "SELECT substr(?, ?, ?)", { str, p1, p2 }, refSubstr(str, p1, p2) },
						{ "SELECT substr(?, ?)", { str, p1 }, refSubstr(str, p1, nil) },
						{ "SELECT trim(?, ?)", { str, set }, refTrim(str, set, true, true) },
						{ "SELECT ltrim(?, ?)", { str, set }, refTrim(str, set, true, false) },
						{ "SELECT rtrim(?, ?)", { str, set }, refTrim(str, set, false, true) },
						{ "SELECT trim(?)", { str }, refTrim(str, " ", true, true) },
					}
				do
					total += 1
					local okq, r = db:try(c[1], c[2])
					if not okq or r.data[1][1] ~= c[3] then
						table.insert(
							bad,
							string.format(
								"%s %q -> %q, want %q",
								c[1],
								str,
								if okq then tostring(r.data[1][1]) else tostring(r),
								c[3]
							)
						)
					end
				end
			end
			check(
				string.format("13 %d substr and trim cases match the per-character forms", total),
				#bad == 0,
				table.concat(bad, "; ", 1, math.min(#bad, 3))
			)
		end)
	end)

	-- 15. Turning text into a number takes time linear in its length
	section("15", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE n (a INTEGER, r REAL)"))
		for _, case in
			{
				{ "a run of spaces", "1" .. string.rep(" ", 32000) .. "x" },
				{ "a run of digits", string.rep("1", 32000) .. "x" },
				{
					"digits, a point and digits",
					string.rep("1", 16000) .. "." .. string.rep("1", 15000) .. "ex",
				},
			}
		do
			local t0 = os.clock()
			local ok, e = db:try("INSERT INTO n (a) VALUES (?)", { case[2] }, { maxTime = 4 })
			local ms = (os.clock() - t0) * 1000
			check(
				"15 " .. case[1] .. " into INTEGER is refused fast",
				not ok and ms < 40,
				string.format("%.1f ms %s", ms, tostring(e))
			)
			say(string.format("    %s, 32 KB into INTEGER: %.1f ms", case[1], ms))
			t0 = os.clock()
			ok = db:try("SELECT count(*) FROM n WHERE a = ?", { case[2] }, { maxTime = 4 })
			ms = (os.clock() - t0) * 1000
			check(
				"15 " .. case[1] .. " compared with INTEGER is fast",
				ok and ms < 40,
				string.format("%.1f ms", ms)
			)
		end
		local okv = db:try("INSERT INTO n (a, r) VALUES (' 12 ', '\t1.5e3\n')")
		local _, r = db:try("SELECT a, r FROM n")
		check(
			"15 text with spaces around still converts",
			okv and r.data[1][1] == integer.create(12) and r.data[1][2] == 1500
		)
		for _, bad in { "1 2", "1e5x", "", " ", "+", ".", "1..2", "1e+-2" } do
			local okb = db:try("INSERT INTO n (a) VALUES (?)", { bad })
			check("15 " .. string.format("%q", bad) .. " is not an integer", not okb)
		end
	end)

	-- 16. Parsing has a nesting limit and counts against the time limit
	section("16", function()
		local db = Database.memory()
		local rep = string.rep
		local function nest(open, mid, close, n)
			return "SELECT " .. rep(open, n) .. mid .. rep(close, n)
		end
		-- the statement is one level, so 255 levels inside it is the most
		for _, case in
			{
				{ "parentheses", "(", "7", ")" },
				{ "function calls", "abs(", "7", ")" },
				{ "CASE", "CASE WHEN 1 THEN ", "7", " END" },
				{ "CAST", "CAST(", "7", " AS INTEGER)" },
				{ "NOT", "NOT ", "0", "" },
				{ "unary minus", "- ", "7", "" },
			}
		do
			local ok, r = db:try(nest(case[2], case[3], case[4], 255))
			check("16 " .. case[1] .. " 255 deep runs", ok and r.data[1][1] ~= NULL, tostring(r))
			local ok2, e = db:try(nest(case[2], case[3], case[4], 256))
			check(
				"16 " .. case[1] .. " 256 deep fails",
				not ok2 and e == "expression nested too deeply: the most is 256 levels",
				tostring(e)
			)
		end
		-- long statements at the 32 KB field limit stop close to the time limit
		local MAX = 32768
		for _, case in
			{
				{ "parentheses", "SELECT " .. rep("(", 16380) .. "1" .. rep(")", 16380) },
				{ "OR chain", "SELECT 1" .. rep(" OR 1", (MAX - 16) // 5) },
				{ "| chain", "SELECT 1" .. rep("|1", (MAX - 16) // 2) },
				{ "IN list", "SELECT 1 IN (" .. rep("1,", (MAX - 16) // 2) .. "1)" },
				{ "CASE list", "SELECT CASE" .. rep(" WHEN 1 THEN 1", (MAX - 16) // 14) .. " END" },
			}
		do
			local t0 = os.clock()
			local ok, e = db:try(case[2], nil, { maxTime = 4 })
			local ms = (os.clock() - t0) * 1000
			check(
				"16 32 KB " .. case[1] .. " stops at 4 ms",
				not ok and string.find(tostring(e), "^query too large") ~= nil and ms < 8,
				string.format("%.2f ms %s", ms, tostring(e))
			)
			say(string.format("    32 KB %s with a 4 ms limit: %.2f ms", case[1], ms))
		end
		-- with no time limit, a chain as tall as SQLite allows still parses and runs
		local ok, r = db:try("SELECT 0" .. rep(" + 1", 999), nil, { maxTime = math.huge })
		check("16 a 1,000 term sum runs", ok and r.data[1][1] == integer.create(999), tostring(r))
		ok, r = db:try("SELECT 0" .. rep(" + 1", 1000), nil, { maxTime = math.huge })
		check(
			"16 a 1,001 term sum is too tall",
			not ok and tostring(r) == "Expression tree is too large (maximum depth 1000)",
			tostring(r)
		)
	end)

	-- 17. Statements whose work grows faster than their size stop early, at a limit or the time
	-- limit
	section("17", function()
		local rep = string.rep
		local function list(n, x, sep)
			return table.concat(table.create(n, x), sep or ",")
		end
		local lim = Database.limits
		-- runs sql with the gates' 4 ms limit, once more when it runs out of time as the gates do;
		-- want is nil for success, else a piece of the error
		local function fast(name, db, sql, params, want, ms)
			local t0 = os.clock()
			local ok, r = db:try(sql, params, { maxTime = 4 })
			if not ok and string.find(tostring(r), "ran longer than", 1, true) then
				t0 = os.clock()
				ok, r = db:try(sql, params, { maxTime = 4 })
			end
			local took = (os.clock() - t0) * 1000
			local good = if want == nil
				then ok
				else not ok and string.find(tostring(r), want, 1, true) ~= nil
			check(
				"17 " .. name,
				good and took < (ms or 12),
				string.format("%.2f ms %s", took, if ok then "ok" else tostring(r))
			)
			say(string.format("    %s: %.2f ms", name, took))
			return ok, r
		end
		local db, ok, r, d4
		part("17 text as a number", function()
			db = Database.memory()
			-- text read as a number: one pass however it is made
			ok, r = fast(
				"a 32 KB exponent with no digits reads in one pass",
				db,
				"SELECT ?1 + 0",
				{ ".e" .. rep("0", 32000) }
			)
			check(
				"17 it reads as 0",
				ok and r.data[1][1] == integer.create(0),
				tostring(ok and r.data[1][1])
			)
			fast("20 such terms", db, "SELECT " .. list(20, "?1", "+"), { ".e" .. rep("0", 32000) })
			fast("a 32 KB number in WHERE", db, "SELECT 1 WHERE ?1", { "1e" .. rep("0", 32000) })
		end)
		part("17 tables and AND terms", function()
			-- tables in one SELECT and AND terms
			assert(db:try("CREATE TABLE t (x INTEGER)"))
			assert(db:try("INSERT INTO t VALUES (1)"))
			local from, where = {}, {}
			for i = 1, 300 do
				table.insert(from, "t a" .. i)
				table.insert(where, "a" .. i .. ".x=1")
			end
			fast(
				"300 tables in one SELECT",
				db,
				"SELECT count(*) FROM "
					.. table.concat(from, ", ")
					.. " WHERE "
					.. table.concat(where, " AND "),
				nil,
				"too many tables in one SELECT"
			)
			ok, r = fast(
				"8 tables in one SELECT",
				db,
				"SELECT count(*) FROM "
					.. table.concat(from, ", ", 1, lim.sources)
					.. " WHERE "
					.. table.concat(where, " AND ", 1, lim.sources)
			)
			check(
				"17 8 tables give one row",
				ok and r.data[1][1] == integer.create(1),
				tostring(ok and r.data[1][1])
			)
			fast(
				"9 tables in one SELECT",
				db,
				"SELECT count(*) FROM " .. table.concat(from, ", ", 1, lim.sources + 1),
				nil,
				"too many tables in one SELECT"
			)
			fast(
				"65 AND terms",
				db,
				"SELECT 1 FROM t WHERE " .. list(lim.conjuncts + 1, "x=1", " AND "),
				nil,
				"too many AND terms"
			)
			fast(
				"64 AND terms",
				db,
				"SELECT 1 FROM t WHERE " .. list(lim.conjuncts, "x=1", " AND ")
			)
		end)
		part("17 IN on an index", function()
			-- an IN list on an index with many equal keys
			local d3 = Database.memory()
			assert(d3:try("CREATE TABLE t (x INTEGER)"))
			assert(d3:try("CREATE INDEX t_x ON t (x)"))
			assert(d3:try("INSERT INTO t (x) VALUES " .. list(2000, "(1)")))
			ok, r = fast(
				"400 equal IN values on an index of 2,000 equal keys",
				d3,
				"SELECT count(*) FROM t WHERE x IN (" .. list(400, "1") .. ")"
			)
			check(
				"17 they count 2,000 rows",
				ok and r.data[1][1] == integer.create(2000),
				tostring(ok and r.data[1][1])
			)
			ok, r = fast(
				"the same IN list in a DELETE",
				d3,
				"DELETE FROM t WHERE x IN (" .. list(400, "1") .. ") AND rowid < 0"
			)
			check("17 it deletes nothing", ok and r.changes == 0, tostring(ok and r.changes))
		end)
		part("17 writes past the byte cap", function()
			-- writes whose encoded rows would pass the table's byte cap
			d4 = Database.memory()
			assert(d4:try("CREATE TABLE t (s TEXT)"))
			fast(
				"an insert of 30 KB rows past the byte cap",
				d4,
				"INSERT INTO t (s) VALUES " .. list(150, "(?1)"),
				{ rep("a", 30000) },
				"table too large"
			)
			fast(
				"an insert that escapes to past the byte cap",
				d4,
				"INSERT INTO t (s) VALUES " .. list(300, "(?1)"),
				{ rep(",", 10000) },
				"too large"
			)
			ok, r = d4:try("SELECT count(*) FROM t")
			check(
				"17 and inserts nothing",
				ok and r.data[1][1] == integer.create(0),
				tostring(ok and r.data[1][1])
			)
		end)
		part("17 columns and indexes", function()
			-- columns and indexes
			local cols = {}
			for i = 1, lim.columns + 1 do
				cols[i] = "c" .. i .. " INTEGER"
			end
			fast(
				"65 columns",
				d4,
				"CREATE TABLE wide (" .. table.concat(cols, ", ") .. ")",
				nil,
				"too many columns"
			)
			fast(
				"64 columns",
				d4,
				"CREATE TABLE wide (" .. table.concat(cols, ", ", 1, lim.columns) .. ")"
			)
			fast(
				"a 65th column by ALTER TABLE",
				d4,
				"ALTER TABLE wide ADD COLUMN extra INTEGER",
				nil,
				"too many columns"
			)
			local d5
			part("17 indexes on 5,000 rows", function()
				d5 = Database.memory()
				assert(d5:try("CREATE TABLE t (a INTEGER, b INTEGER, c INTEGER, d INTEGER)"))
				for chunk = 1, 4 do
					part("17 5,000 rows " .. chunk, function()
						assert(
							d5:try(
								"INSERT INTO t (a, b, c, d) VALUES " .. list(1250, "(1, 2, 3, 4)")
							)
						)
					end)
				end
				part("17 an index on 5,000 rows", function()
					fast("an index on 5,000 rows", d5, "CREATE INDEX ix1 ON t (a)")
					fast(
						"a UNIQUE index on 5,000 equal values",
						d5,
						"CREATE UNIQUE INDEX ix3 ON t (a)",
						nil,
						"UNIQUE constraint failed"
					)
				end)
				part("17 8 indexes", function()
					for k, on in { "a", "c", "d", "a, b", "b, a", "c, d", "d, c" } do
						assert(d5:try("CREATE INDEX more" .. k .. " ON t (" .. on .. ")"))
					end
				end)
				part("17 a 9th index", function()
					fast("a 9th index", d5, "CREATE INDEX ix9 ON t (a, c)", nil, "too many indexes")
					fast("an update with 8 indexes", d5, "UPDATE t SET a = 3 WHERE rowid = 1")
				end)
			end)
			part("17 9 UNIQUE columns", function()
				local uniques = {}
				for i = 1, lim.indexes + 1 do
					uniques[i] = "u" .. i .. " INTEGER UNIQUE"
				end
				ok, r = d5:try("CREATE TABLE u (" .. table.concat(uniques, ", ") .. ")")
				check(
					"17 a table of 9 UNIQUE columns is refused",
					not ok and string.find(tostring(r), "too many indexes", 1, true) ~= nil,
					tostring(r)
				)
			end)
		end)
		part("17 repeated arguments", function()
			-- function calls whose arguments repeat a long value; the JSON ones need the json mod
			if db:try("SELECT json('1')") then
				fast(
					"json_extract of 100 paths of an 8 KB array",
					db,
					"SELECT json_extract(?1" .. rep(",'$'", 100) .. ")",
					{ "[" .. rep("12345,", 1350) .. "1]" },
					"too big"
				)
				fast(
					"json_array of 100 copies of 32 KB",
					db,
					"SELECT json_array(" .. list(100, "?1") .. ")",
					{ rep("a", 32000) },
					"query too large: the arguments of json_array()"
				)
			end
			fast(
				"max of 100 copies of 32 KB",
				db,
				"SELECT max(" .. list(100, "?1") .. ")",
				{ rep("a", 32000) },
				"query too large: the arguments of max()"
			)
			fast("127 arguments", db, "SELECT max(" .. list(lim.args, "1") .. ")")
			fast(
				"128 arguments",
				db,
				"SELECT max(" .. list(lim.args + 1, "1") .. ")",
				nil,
				"too many arguments on function max"
			)
		end)
		part("17 maxResultBytes", function()
			-- a result past maxResultBytes
			local d7 = Database.memory()
			assert(d7:try("CREATE TABLE t (x INTEGER)"))
			assert(d7:try("INSERT INTO t (x) VALUES " .. list(500, "(1)")))
			fast(
				"500 rows of 4 x 32 KB",
				d7,
				"SELECT ?1, ?1, ?1, ?1 FROM t",
				{ rep("a", 32000) },
				"query too large: its result holds more than"
			)
			ok, r = d7:try("SELECT ?1 FROM t LIMIT 30", { rep("a", 32000) })
			check("17 30 rows of 32 KB fit", ok and #r.data == 30, tostring(ok and #r.data))
			ok, r = d7:try(
				"SELECT ?1 FROM t LIMIT 30",
				{ rep("a", 32000) },
				{ maxResultBytes = 100000 }
			)
			check(
				"17 maxResultBytes lowers it",
				not ok and string.find(tostring(r), "more than 100000 bytes", 1, true) ~= nil,
				tostring(r)
			)
		end)
		part("17 replace patterns", function()
			-- replace with a pattern character in what it looks for
			ok, r = fast(
				"replace of 1 KB ending in a point",
				db,
				"SELECT length(replace(?1, ?2, 'x'))",
				{ rep("a", 32768), rep("a", 1024) .. "." }
			)
			check(
				"17 it finds nothing",
				ok and r.data[1][1] == integer.create(32768),
				tostring(ok and r.data[1][1])
			)
			ok, r = db:try(
				"SELECT replace('a.b.c', '.', '%'), replace('x%y', "
					.. "'%', '[^]'), replace('aaa', 'aa', 'b')"
			)
			check(
				"17 replace is plain",
				ok and r.data[1][1] == "a%b%c" and r.data[1][2] == "x[^]y" and r.data[1][3] == "ba",
				tostring(ok and r.data[1][1])
			)
		end)
		part("17 GLOB sets", function()
			-- a GLOB set of 32,000 characters
			local d8 = Database.memory()
			assert(d8:try("CREATE TABLE t (s TEXT)"))
			assert(d8:try("INSERT INTO t (s) VALUES " .. list(3, "('" .. rep("z", 1000) .. "')")))
			-- every range a set reads counts toward the LIKE and GLOB steps, so this is refused
			-- by counted steps, not by the clock: with no time limit, 3 rows of 1,000 characters
			-- against a set of 32,000 ranges pass 100,000 steps
			ok, r = d8:try(
				"SELECT count(*) FROM t WHERE s GLOB ?1",
				{ "*[" .. rep("a", 32000) .. "]" },
				{ maxTime = math.huge, maxLikeSteps = 100000 }
			)
			check(
				"17 a GLOB set of 32,000 characters",
				not ok
					and string.find(
							tostring(r),
							"LIKE and GLOB took more than 100000 steps",
							1,
							true
						)
						~= nil,
				tostring(r)
			)
			ok, r = d8:try(
				"SELECT count(*) FROM t WHERE s GLOB ?1",
				{ "*[z]" },
				{ maxTime = math.huge, maxLikeSteps = 100000 }
			)
			check(
				"17 a small GLOB set stays under the steps",
				ok and r.data[1][1] == integer.create(3),
				tostring(ok and r.data[1][1] or r)
			)
		end)
		part("17 many terms", function()
			-- statements of many terms
			ok, r = db:try("SELECT 1" .. rep(",1", 40000), nil, { maxTime = math.huge })
			check(
				"17 40,000 terms are too many",
				not ok and string.find(tostring(r), "statement too large", 1, true) ~= nil,
				tostring(r)
			)
		end)
		part("17 NaN", function()
			-- NaN is NULL, as in SQLite
			ok, r = db:try(
				"SELECT 1e999 - 1e999, typeof(1e999 - 1e999), 0.0 * 1e999, -1e999 + 1e999 IS NULL"
			)
			check(
				"17 inf - inf is NULL",
				ok
					and r.data[1][1] == NULL
					and r.data[1][2] == "null"
					and r.data[1][3] == NULL
					and r.data[1][4] == integer.create(1),
				tostring(ok and r.data[1][2])
			)
			ok, r = db:try("SELECT ?1 IS NULL, typeof(?1)", { 0 / 0 })
			check(
				"17 a NaN parameter is NULL",
				ok and r.data[1][1] == integer.create(1) and r.data[1][2] == "null",
				tostring(ok and r.data[1][2])
			)
			assert(db:try("CREATE TABLE f (r REAL)"))
			assert(db:try("INSERT INTO f VALUES (1e999), (-1e999), (1.0)"))
			ok, r = db:try("SELECT sum(r), total(r), avg(r) FROM f")
			check(
				"17 sum of inf and -inf is NULL",
				ok and r.data[1][1] == NULL and r.data[1][2] == NULL and r.data[1][3] == NULL,
				tostring(ok and r.data[1][1])
			)
		end)
		part("17 many tables", function()
			-- a database of more than 32 tables
			local slots = {}
			for i = 1, lim.tables + 1 do
				slots[i] = { storage = Database.memoryStorage(), any = true }
			end
			local many = Database.new({
				slots = function()
					return slots
				end,
			})
			ok, r = many:try("SELECT 1 FROM nope")
			check(
				"17 33 tables are too many",
				not ok and string.find(tostring(r), "too many tables", 1, true) ~= nil,
				tostring(r)
			)
			slots[lim.tables + 1] = nil
			for i = 1, 3 do
				ok, r = many:try("CREATE TABLE m" .. i .. " (x INTEGER)")
				check("17 table " .. i .. " of 32 is made", ok, tostring(r))
				ok, r = many:try("SELECT count(*) FROM m" .. i)
				check("17 and found at once", ok, tostring(r))
			end
			local t0 = os.clock()
			for _ = 1, 200 do
				many:try("SELECT 1 FROM nope")
			end
			local ms = (os.clock() - t0) * 1000
			check("17 a missing table is remembered", ms < 200, string.format("%.1f ms", ms))
			say(string.format("    200 statements on a missing table among 32: %.1f ms", ms))
		end)
		part("17 forget and sweep", function()
			-- forget and sweep drop what was read of a storage
			local s1 = Database.memoryStorage()
			local d9 = Database.open({ storage = s1 })
			assert(d9:try("CREATE TABLE k (x INTEGER)"))
			Database.forget(s1.key or s1)
			ok, r = d9:try("SELECT count(*) FROM k")
			check(
				"17 a table reads again after forget",
				ok and r.data[1][1] == integer.create(0),
				tostring(r)
			)
			Database.sweep(function()
				return false
			end)
			ok, r = d9:try("INSERT INTO k VALUES (1)")
			check("17 sweep keeps what it isn't told is gone", ok, tostring(r))
		end)
	end)

	-- 18. Joins that aren't supported fail instead of reading as others; ON reads only the tables
	-- before it; result column aliases work in HAVING and ORDER BY expressions
	section("18", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE t (id INTEGER PRIMARY KEY, a INTEGER)"))
		assert(db:try("CREATE TABLE u (id INTEGER PRIMARY KEY, a INTEGER)"))
		assert(db:try("INSERT INTO t (a) VALUES (1), (2), (2)"))
		assert(db:try("INSERT INTO u (a) VALUES (2)"))
		for _, sql in
			{
				"SELECT * FROM t NATURAL JOIN u",
				"SELECT * FROM t natural LEFT JOIN u",
				"SELECT * FROM t NATURAL CROSS JOIN u",
			}
		do
			local ok, r = db:try(sql)
			check(
				"18 " .. sql .. " fails",
				not ok and string.find(r, "NATURAL joins are not supported", 1, true) ~= nil,
				tostring(r)
			)
		end
		for _, sql in
			{ "SELECT * FROM t FULL JOIN u ON t.a = u.a", "SELECT * FROM t full OUTER JOIN u" }
		do
			local ok, r = db:try(sql)
			check(
				"18 " .. sql .. " fails",
				not ok and string.find(r, "FULL joins are not supported", 1, true) ~= nil,
				tostring(r)
			)
		end
		local ok, r = db:try("SELECT natural.id FROM t AS natural JOIN u ON natural.a = u.a")
		check("18 natural still names a table", ok and #r.data == 2, tostring(r))
		ok, r = db:try("SELECT t.id FROM t JOIN u ON t.a = w.a JOIN u AS w ON w.id = u.id")
		check(
			"18 ON with a later table fails",
			not ok and r == "ON clause references tables to its right",
			tostring(r)
		)
		ok, r = db:try("SELECT t.id FROM t JOIN u ON t.a = u.a JOIN u AS w ON w.id = u.id")
		check("18 ON with earlier tables runs", ok and #r.data == 2, tostring(r))
		ok, r = db:try(
			"SELECT a AS p, count(*) AS c FROM t GROUP BY p HAVING c > 1 AND p > 0 ORDER BY -p"
		)
		check(
			"18 aliases in HAVING and ORDER BY",
			ok and #r.data == 1 and r.data[1][1] == integer.create(2),
			tostring(r)
		)
		ok, r = db:try("SELECT a, max(id) AS m FROM t GROUP BY a HAVING m > 1 ORDER BY m * -1")
		check(
			"18 an aggregate's alias in HAVING",
			ok and #r.data == 1 and r.data[1][2] == integer.create(3),
			tostring(r)
		)
	end)

	-- 19. Subqueries and RETURNING: the nesting limit, the statement's row and time limits over
	-- correlated subqueries, an uncorrelated subquery read once, RETURNING through exec, and
	-- what a failing RETURNING leaves
	section("19", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE t (id INTEGER PRIMARY KEY, a INTEGER, b TEXT)"))
		assert(db:try("CREATE TABLE u (id INTEGER PRIMARY KEY, a INTEGER)"))
		local rows = {}
		for i = 1, 200 do
			table.insert(rows, string.format("(%d, 'r%d')", i % 7, i))
		end
		assert(db:try("INSERT INTO t (a, b) VALUES " .. table.concat(rows, ", ")))
		assert(db:try("INSERT INTO u (a) VALUES (1), (2), (3)"))
		local function nest(n)
			return string.rep("(SELECT ", n) .. "1" .. string.rep(")", n)
		end
		local ok, r = db:try("SELECT " .. nest(32))
		check("19 32 nested subqueries run", ok and r.data[1][1] == integer.create(1), tostring(r))
		ok, r = db:try("SELECT " .. nest(33))
		check(
			"19 33 nested subqueries fail",
			not ok and string.find(r, "nested too deeply", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = db:try(
			"SELECT * FROM " .. string.rep("(SELECT * FROM ", 33) .. "t" .. string.rep(")", 33)
		)
		check(
			"19 33 nested subqueries in FROM fail",
			not ok and string.find(r, "nested too deeply", 1, true) ~= nil,
			tostring(r)
		)
		-- 200 outer rows, each reading all 200 rows again
		local corr =
			"SELECT id, (SELECT count(*) FROM t AS v WHERE v.a = t.a AND v.id <> t.id) FROM t"
		ok, r = db:try(corr, nil, { maxScan = 20000 })
		check(
			"19 a correlated subquery counts toward maxScan",
			not ok and string.find(r, "reads more than 20000 rows", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = db:try(corr, nil, { maxScan = 50000 })
		check(
			"19 the same within maxScan",
			ok and #r.data == 200 and r.scanned == 200 * 201,
			tostring(r)
		)
		ok, r = db:try(
			"SELECT count(*) FROM t WHERE "
				.. "(SELECT count(*) FROM t AS v, t AS w WHERE v.a = t.a AND v.id <> t.id) > 0",
			nil,
			{ maxTime = 5, maxScan = 1e9 }
		)
		check(
			"19 correlated subqueries stop at the time limit",
			not ok and string.find(r, "ran longer than 5 ms", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = db:try("SELECT id, (SELECT count(*) FROM t WHERE a >= 0) FROM t")
		check(
			"19 an uncorrelated subquery reads its table once",
			ok and r.scanned == 400,
			tostring(r)
		)
		ok, r = db:try("SELECT count(*) FROM (SELECT * FROM t)", nil, { maxResult = 100 })
		check(
			"19 a subquery in FROM is capped by maxResult",
			not ok and string.find(r, "more than 100 result rows", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = db:try("SELECT (SELECT sum(t.a)) FROM t")
		check(
			"19 an aggregate of outer columns only fails",
			not ok and string.find(r, "not supported in a subquery", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = db:try("CREATE TABLE d (id INTEGER PRIMARY KEY, a INTEGER DEFAULT ((SELECT 1)))")
		check(
			"19 a subquery in DEFAULT fails",
			not ok and string.find(r, "is not constant", 1, true) ~= nil,
			tostring(r)
		)
		local res = db:exec("INSERT INTO u (a) VALUES (?), (NULL) RETURNING id, a AS v", { 9 })
		check(
			"19 RETURNING through exec",
			#res.rows == 2
				and res.rows[1].v == integer.create(9)
				and res.rows[2].v == nil
				and res.values[2][2] == NULL
				and res.columns[2] == "v"
				and res.changes == 2,
			tostring(res.columns[1])
		)
		res = db:exec("DELETE FROM u WHERE a > 100 RETURNING *")
		check(
			"19 RETURNING of no rows has its columns",
			#res.rows == 0 and #res.columns == 2 and res.changes == 0,
			tostring(#res.columns)
		)
		ok, r = db:try("UPDATE u SET a = a + 1 RETURNING a, abs(-9223372036854775807 - 1)")
		local after = db:exec("SELECT sum(a) FROM u").values[1][1]
		check(
			"19 a failing RETURNING undoes the change",
			not ok and after == integer.create(15),
			tostring(r) .. " " .. tostring(after)
		)
		ok, r = db:try("UPDATE t SET a = a RETURNING id", nil, { maxResult = 50 })
		local same = db:exec("SELECT count(*) FROM t WHERE a = id % 7").values[1][1]
		check(
			"19 RETURNING is capped by maxResult and undone",
			not ok
				and string.find(r, "more than 50 result rows", 1, true) ~= nil
				and same == integer.create(200),
			tostring(r)
		)
	end)

	-- 20. WITH: recursion stops at the row, byte, and time limits; a table read from a
	-- correlated subquery is worked out once; tables reading each other share their rows
	section("20", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE t (id INTEGER PRIMARY KEY, a INTEGER)"))
		assert(db:try("CREATE TABLE u (id INTEGER PRIMARY KEY, x INTEGER)"))
		local rows = {}
		for i = 1, 200 do
			table.insert(rows, string.format("(%d)", i % 7))
		end
		assert(db:try("INSERT INTO t (a) VALUES " .. table.concat(rows, ", ")))
		assert(db:try("INSERT INTO u (x) VALUES (1), (2), (3)"))
		local ok, r
		part("20 recursion limits", function()
			local forever =
				"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT count(*) FROM c"
			ok, r = db:try(forever)
			check(
				"20 endless recursion stops at maxResult",
				not ok
					and string.find(r, "recursive table c has more than 10000 rows", 1, true)
						~= nil,
				tostring(r)
			)
			ok, r = db:try(forever, nil, { maxResult = 50 })
			check(
				"20 the recursion cap follows maxResult",
				not ok and string.find(r, "more than 50 rows", 1, true) ~= nil,
				tostring(r)
			)
			part("20 recursion over time", function()
				ok, r = db:try(forever, nil, { maxResult = 1e9, maxScan = 1e9, maxTime = 20 })
				check(
					"20 endless recursion stops at the time limit",
					not ok and string.find(r, "ran longer than 20 ms", 1, true) ~= nil,
					tostring(r)
				)
			end)
			part("20 recursion past maxScan", function()
				ok, r = db:try(forever, nil, { maxResult = 1e9, maxScan = 5000 })
				check(
					"20 recursion counts toward maxScan",
					not ok and string.find(r, "reads more than 5000 rows", 1, true) ~= nil,
					tostring(r)
				)
			end)
			part("20 recursion past maxResultBytes", function()
				ok, r = db:try(
					"WITH c(s) AS (SELECT 'ab' UNION ALL SELECT substr(s, 1, 15000) || "
						.. "substr(s, 1, 15000) FROM c) SELECT count(*) FROM c"
				)
				check(
					"20 recursion stops at maxResultBytes",
					not ok
						and string.find(r, "holds more than 1048576 bytes of text", 1, true)
							~= nil,
					tostring(r)
				)
			end)
			part("20 LIMIT on a recursion", function()
				ok, r = db:try(
					"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 10000) "
						.. "SELECT sum(x) FROM c"
				)
				check(
					"20 LIMIT stops an endless recursion",
					ok and r.data[1][1] == integer.create(50005000),
					tostring(r)
				)
			end)
		end)
		part("20 shared reads", function()
			-- 200 outer rows of 7 values of a, each value reading the 3 rows of c once: u is read
			-- once
			ok, r = db:try(
				"WITH c AS (SELECT x FROM u) SELECT (SELECT count(*) FROM c WHERE c.x = t.a) FROM t"
			)
			check(
				"20 a WITH table read from a correlated subquery is worked out once",
				ok and #r.data == 200 and r.scanned == 200 + 3 + 7 * 3,
				tostring(r) .. " " .. tostring(ok and r.scanned)
			)
		end)
		part("20 chained tables", function()
			-- each table reads the one before twice: shared rows keep this at 2 rows per table
			local parts = { "c1(v) AS (SELECT 1 UNION ALL SELECT v + 1 FROM c1 WHERE v < 2)" }
			for i = 2, 30 do
				table.insert(
					parts,
					string.format(
						"c%d(v) AS (SELECT a.v FROM c%d AS a, c%d AS b WHERE a.v = b.v)",
						i,
						i - 1,
						i - 1
					)
				)
			end
			ok, r = db:try("WITH " .. table.concat(parts, ", ") .. " SELECT count(*) FROM c30")
			check(
				"20 tables that read the one before twice are worked out once each",
				ok and r.data[1][1] == integer.create(2) and r.scanned < 200,
				tostring(r) .. " " .. tostring(ok and r.scanned)
			)
			table.insert(parts, "c31(v) AS (SELECT v FROM c30)")
			table.insert(parts, "c32(v) AS (SELECT v FROM c31)")
			table.insert(parts, "c33(v) AS (SELECT v FROM c32)")
			ok, r = db:try("WITH " .. table.concat(parts, ", ") .. " SELECT count(*) FROM c33")
			check(
				"20 tables reading each other more than 32 deep fail",
				not ok and string.find(r, "read each other too deeply", 1, true) ~= nil,
				tostring(r)
			)
			ok, r = db:try(
				"WITH c(x) AS (SELECT 1 UNION SELECT x % 3 + 1 FROM c) "
					.. "SELECT group_concat(x) FROM c"
			)
			check(
				"20 recursive WITH tables take UNION",
				ok and r.data[1][1] == "1,2,3",
				tostring(r) .. " " .. tostring(ok and r.data[1][1])
			)
		end)
	end)

	-- 21. Transactions: commit, rollback on an error, a yield refused, schema statements
	-- refused, nesting and its depth limit, a failed statement inside, and what other
	-- databases see
	section("21", function()
		local s = Database.memoryStorage()
		local a = Database.open({ storage = s })
		local b = Database.open({ storage = s })
		assert(a:try("CREATE TABLE k (id INTEGER PRIMARY KEY, v INTEGER UNIQUE)"))
		assert(a:try("INSERT INTO k (v) VALUES (1)"))
		local function count(db)
			return db:exec("SELECT count(*) FROM k").values[1][1]
		end
		local function writes()
			return Database.inspect(s).writes
		end
		local w0 = writes()
		local seen = {}
		local x, y = a:transaction(function(d)
			check("21 fn gets the database", d == a, tostring(d))
			d:exec("INSERT INTO k (v) VALUES (2)")
			d:exec("UPDATE k SET v = v * 10 WHERE v = 1")
			seen.inside = count(d)
			seen.writes = writes()
			seen.other = { b:try("SELECT count(*) FROM k") }
			seen.otherWrite = { b:try("INSERT INTO k (v) VALUES (99)") }
			return "one", 2
		end)
		check("21 transaction returns what fn returns", x == "one" and y == 2, tostring(x))
		check(
			"21 reads inside see the changes",
			seen.inside == integer.create(2),
			tostring(seen.inside)
		)
		check("21 nothing is written before the commit", seen.writes == w0, tostring(seen.writes))
		check(
			"21 another database can't read a changed table until the commit",
			seen.other[1] == false
				and string.find(seen.other[2], "database is locked", 1, true) ~= nil,
			tostring(seen.other[2])
		)
		check(
			"21 nor write it",
			seen.otherWrite[1] == false
				and string.find(seen.otherWrite[2], "database is locked", 1, true) ~= nil,
			tostring(seen.otherWrite[2])
		)
		check("21 the commit writes once", writes() == w0 + 1, tostring(writes()))
		check(
			"21 other databases see the commit",
			b:exec("SELECT group_concat(v) FROM (SELECT v FROM k ORDER BY v)").values[1][1]
				== "2,10",
			tostring(count(b))
		)

		local w1 = writes()
		local ok, e = pcall(a.transaction, a, function(d)
			d:exec("INSERT INTO k (v) VALUES (3)")
			d:exec("DELETE FROM k WHERE v = 2")
			error("give up", 0)
		end)
		check("21 the error goes on", not ok and e == "give up", tostring(e))
		check(
			"21 an error rolls back every change",
			count(a) == integer.create(2) and count(b) == integer.create(2) and writes() == w1,
			tostring(count(a))
		)

		ok, e = pcall(a.transaction, a, function(d)
			d:exec("INSERT INTO k (v) VALUES (4)")
			coroutine.yield()
			d:exec("INSERT INTO k (v) VALUES (5)")
		end)
		check(
			"21 a yield raises an error",
			not ok and string.find(tostring(e), "can't wait or yield", 1, true) ~= nil,
			tostring(e)
		)
		check("21 and rolls back", count(b) == integer.create(2), tostring(count(b)))

		for _, sql in
			{
				"CREATE TABLE z (a INTEGER)",
				"DROP TABLE k",
				"CREATE INDEX kv ON k (v)",
				"ALTER TABLE k ADD COLUMN w INTEGER",
			}
		do
			local r
			ok, e = pcall(a.transaction, a, function(d)
				r = { d:try(sql) }
			end)
			check(
				"21 schema statements fail inside: " .. sql,
				ok and r[1] == false and string.find(r[2], "inside a transaction", 1, true) ~= nil,
				tostring(r and r[2])
			)
		end

		a:transaction(function(d)
			d:exec("INSERT INTO k (v) VALUES (6)")
			local okDup, err = d:try("INSERT INTO k (v) VALUES (7), (6)")
			seen.dup = { okDup, err }
			d:exec("INSERT INTO k (v) VALUES (8)")
		end)
		check(
			"21 a failed statement undoes only itself",
			seen.dup[1] == false
				and b:exec("SELECT group_concat(v) FROM (SELECT v FROM k ORDER BY v)").values[1][1]
					== "2,6,8,10",
			tostring(seen.dup[2])
		)

		ok, e = pcall(a.transaction, a, function(d)
			d:exec("INSERT INTO k (v) VALUES (20)")
			local innerOk, innerErr = pcall(d.transaction, d, function(d2)
				check("21 a nested transaction gets the database", d2 == a, tostring(d2))
				d2:exec("INSERT INTO k (v) VALUES (21)")
				error("inner", 0)
			end)
			seen.inner = { innerOk, innerErr }
			d:transaction(function(d2)
				d2:exec("INSERT INTO k (v) VALUES (22)")
				d2:transaction(function(d3)
					d3:exec("UPDATE k SET v = v + 1 WHERE v = 22")
				end)
			end)
			seen.nestedWrites = writes()
		end)
		check(
			"21 a nested transaction that raises undoes only its own changes",
			ok and seen.inner[1] == false and seen.inner[2] == "inner",
			tostring(e)
		)
		check(
			"21 nested transactions commit with the outer one",
			seen.nestedWrites == writes() - 1
				and b:exec("SELECT group_concat(v) FROM (SELECT v FROM k ORDER BY v)").values[1][1]
					== "2,6,8,10,20,23",
			b:exec("SELECT group_concat(v) FROM (SELECT v FROM k ORDER BY v)").values[1][1]
		)
		ok, e = pcall(a.transaction, a, function(d)
			d:transaction(function(d2)
				d2:exec("DELETE FROM k WHERE v >= 20")
			end)
			error("outer", 0)
		end)
		check(
			"21 the outer transaction's rollback undoes the nested ones",
			not ok and count(b) == integer.create(6),
			tostring(e) .. " " .. tostring(count(b))
		)

		-- a transaction on b while a's is open: they are separate, and conflict on k
		ok, e = pcall(a.transaction, a, function(d)
			d:exec("INSERT INTO k (v) VALUES (30)")
			b:transaction(function(d2)
				d2:exec("INSERT INTO k (v) VALUES (31)")
			end)
		end)
		check(
			"21 a transaction of another database on a changed table fails",
			not ok
				and string.find(tostring(e), "database is locked", 1, true) ~= nil
				and count(b) == integer.create(6),
			tostring(e)
		)
		check("21 the locks end with the transaction", b:try("INSERT INTO k (v) VALUES (40)"), "")

		local t = a:table("k")
		local id = a:transaction(function()
			return t:set(nil, { v = 50 })
		end)
		check(
			"21 table handles join the transaction",
			t:get(id).v == integer.create(50),
			tostring(id)
		)
		ok, e = pcall(a.transaction, a, "not a function")
		check(
			"21 transaction takes a function",
			not ok and string.find(tostring(e), "takes a function", 1, true) ~= nil,
			tostring(e)
		)
		-- the limits of one statement still apply to each statement inside
		ok, e = pcall(a.transaction, a, function(d)
			d:exec("UPDATE k SET v = v + 1000", nil, { maxWrite = 2 })
		end)
		check(
			"21 maxWrite applies per statement",
			not ok and string.find(tostring(e), "changes more than 2 rows", 1, true) ~= nil,
			tostring(e)
		)
		-- something writes the storage while the transaction is open: it doesn't commit
		ok, e = pcall(a.transaction, a, function(d)
			d:exec("INSERT INTO k (v) VALUES (60)")
			s:writeAll({})
		end)
		check(
			"21 a storage written during the transaction stops its commit",
			not ok and b:try("SELECT 1") and not b:try("SELECT * FROM k"),
			tostring(e)
		)
		-- transactions nest Database.limits.transactions levels deep, each through pcall and with
		-- subqueries at the deepest, and one more fails with its own error and changes nothing
		do
			local nd = Database.memory()
			assert(nd:try("CREATE TABLE nd (id INTEGER PRIMARY KEY, n INTEGER)"))
			local most = Database.limits.transactions
			local function nest(depth: number)
				if depth == 0 then
					nd:exec("INSERT INTO nd (n) VALUES (1)")
					nd:exec(
						"SELECT (SELECT count(*) FROM nd AS a WHERE a.n IN (SELECT n FROM nd)), "
							.. "group_concat(n) FROM nd GROUP BY n ORDER BY 1"
					)
					return
				end
				local okN, eN = pcall(nd.transaction, nd, function()
					nest(depth - 1)
				end)
				if not okN then
					error(eN, 0)
				end
			end
			local okA, eA = pcall(nest, most)
			check("21 transactions nest " .. most .. " levels deep", okA, tostring(eA))
			local okB, eB = pcall(nest, most + 1)
			local rows = nd:exec("SELECT count(*) FROM nd").values[1][1]
			check(
				"21 one level more fails as nested too deeply and changes nothing",
				not okB
					and string.find(tostring(eB), "transactions nested too deeply", 1, true) ~= nil
					and rows == integer.create(1)
					and nd.tx == false,
				tostring(eB) .. " " .. tostring(rows)
			)
		end
	end)

	-- 22. Page storages (the SQL Table Storage brick's fields) and compressed pages: a write
	-- sets only the pages it changed, the page limit, outside writes, compression on and off,
	-- switching, what happens without lib_pack, and crafted pages
	section("22", function()
		local okPack, Pack = pcall(require, "@lib_pack/server/api")
		Pack = if okPack then Pack else nil
		-- lib_pack's compressText, run to the end even in a task, where it would wait for ticks
		local function packText(text: string, level: number): string
			return coroutine.wrap(Pack.compressText)(text, level, true)
		end
		-- an object with the brick's fields that counts the writes to each
		local function fields(pages: number)
			local data, writes = { Header = "" }, {}
			for i = 1, pages do
				data["Page" .. i] = ""
			end
			local obj = setmetatable({}, {
				__index = data,
				__newindex = function(_, k, v)
					writes[k] = (writes[k] or 0) + 1
					data[k] = v
				end,
			})
			return obj, data, writes
		end
		local function used(data): number
			local n = 0
			for k, v in data do
				if k ~= "Header" and v ~= "" then
					n += 1
				end
			end
			return n
		end
		local function rows(db, sql)
			local ok, r =
				db:try(sql or "SELECT group_concat(id) FROM (SELECT id FROM p ORDER BY id)")
			return if ok then tostring(r.data[1][1]) else "error: " .. tostring(r)
		end
		local text, obj, data, writes, s, n, again, ok, e, sdb, big, cobj, cread
		part("22 pages", function()
			text = string.rep("x", 200)

			obj, data, writes = fields(124)
			s = Database.pageStorage(obj, 124)
			local db = Database.open({ storage = s })
			assert(db:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
			check(
				"22 the header goes in Header",
				string.sub(data.Header, 1, 6) == "db1 p ",
				string.sub(data.Header, 1, 20)
			)
			for i = 1, 10 do
				local vals = {}
				for j = 1, 40 do
					table.insert(vals, string.format("(%d, '%s')", (i - 1) * 40 + j, text))
				end
				assert(db:try("INSERT INTO p (id, v) VALUES " .. table.concat(vals, ",")))
			end
			local pagesUsed = used(data)
			check(
				"22 400 rows of 200 bytes take several pages",
				pagesUsed >= 9,
				tostring(pagesUsed)
			)
			table.clear(writes)
			assert(db:try("INSERT INTO p (id, v) VALUES (1000, 'one')"))
			n = 0
			for _ in writes do
				n += 1
			end
			check(
				"22 a one-row write sets one page and Header",
				n == 2 and writes.Header == 1,
				tostring(n)
			)
			table.clear(writes)
			assert(db:try("UPDATE p SET v = 'two' WHERE id = 5"))
			n = 0
			for _ in writes do
				n += 1
			end
			check("22 a one-row update sets one page and Header", n == 2, tostring(n))
		end)
		part("22 read anew", function()
			-- what the fields hold reads back the same when read anew
			Database.forget(obj)
			again = Database.open({ storage = Database.pageStorage(obj, 124) })
			check(
				"22 the fields read back",
				rows(again, "SELECT count(*), sum(length(v)) FROM p") == "401"
					and again:exec("SELECT v FROM p WHERE id = 5").values[1][1] == "two",
				rows(again, "SELECT count(*) FROM p")
			)
		end)
		part("22 outside writes", function()
			-- an outside write to Header is seen; a transaction's commit then fails
			local b = Database.open({ storage = Database.pageStorage(obj, 124) })
			ok, e = pcall(again.transaction, again, function(d)
				d:exec("INSERT INTO p (id, v) VALUES (2000, 'tx')")
				local okB, eB = b:try("SELECT count(*) FROM p")
				local locked = string.find(tostring(eB), "database is locked", 1, true) ~= nil
				check(
					"22 another database is locked out of the page storage",
					okB == false and locked,
					tostring(eB)
				)
				obj.Header = string.gsub(data.Header, "^db1 p (%d+)", function(w)
					return "db1 p " .. tostring(tonumber(w) + 7)
				end)
			end)
			check(
				"22 a page storage written during the transaction stops its commit",
				not ok
					and string.find(tostring(e), "changed outside the transaction", 1, true)
						~= nil,
				tostring(e)
			)
			check(
				"22 and nothing of it is written",
				rows(again, "SELECT count(*) FROM p WHERE id = 2000") == "0",
				rows(again, "SELECT count(*) FROM p WHERE id = 2000")
			)
		end)
		part("22 a full storage", function()
			-- a storage of 3 pages fills them past 8 KB each, then refuses more
			local small, sdata = fields(3)
			sdb = Database.open({ storage = Database.pageStorage(small, 3) })
			assert(sdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
			big = string.rep("y", 1000)
			local added, err = 0, nil
			for i = 1, 200 do
				local okI, eI = sdb:try("INSERT INTO p (v) VALUES (?)", { big })
				if not okI then
					err = eI
					break
				end
				added += 1
			end
			check(
				"22 3 pages hold about 96 rows of 1 KB",
				added >= 90 and added <= 100,
				tostring(added)
			)
			check(
				"22 then the table is full",
				err ~= nil and string.find(err, "the most is 3", 1, true) ~= nil,
				tostring(err)
			)
			check(
				"22 every page is under 32,768 bytes",
				#sdata.Page1 <= 32768 and #sdata.Page3 <= 32768,
				""
			)
		end)
		part("22 freed pages", function()
			-- pages freed by DELETE are used again, still within the 3
			assert(sdb:try("DELETE FROM p WHERE id <= 40"))
			local okR = sdb:try("INSERT INTO p (v) VALUES (?)", { big })
			check("22 freed room takes new rows", okR == true, "")
		end)
		part("22 compressed", function()
			-- a compressed table, read again without lib_pack below
			if Pack then
				local wobj, wdata, plainDb, packDb, header
				part("22 compressed pages", function()
					-- compressed pages
					local cdata
					cobj, cdata = fields(124)
					local cs = Database.pageStorage(cobj, 124)
					local cdb = Database.open({ storage = cs, compress = true })
					assert(cdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
					for chunk = 0, 2 do
						part("22 compressed rows " .. chunk + 1, function()
							for i = chunk * 100 + 1, chunk * 100 + 100 do
								assert(
									cdb:try(
										"INSERT INTO p (v) VALUES (?)",
										{ "row " .. i .. " " .. text }
									)
								)
							end
						end)
					end
					part("22 compressed pages read back", function()
						check(
							"22 a compressed table's header says db2",
							string.sub(cdata.Header, 1, 4) == "db2 ",
							string.sub(cdata.Header, 1, 10)
						)
						check(
							"22 its pages are compressed",
							string.sub(cdata.Page1, 1, 2) == "~z" and #cdata.Page1 < 8192 // 2,
							string.sub(cdata.Page1, 1, 10) .. " " .. #cdata.Page1
						)
						check("22 inspect says so", Database.inspect(cs).compressed == true, "")
						Database.forget(cobj)
						cread = Database.open({ storage = Database.pageStorage(cobj, 124) })
						check(
							"22 compressed pages read back",
							rows(cread, "SELECT count(*), min(v), max(id) FROM p") == "300",
							rows(cread, "SELECT count(*) FROM p")
						)
						check(
							"22 their rows are whole",
							cread:exec("SELECT v FROM p WHERE id = 7").values[1][1]
								== "row 7 " .. text,
							""
						)
					end)
				end)
				part("22 a Map Var", function()
					-- a Map Var stand-in compresses the same way
					local ms = Database.memoryStorage()
					local mdb = Database.open({ storage = ms, compress = true })
					assert(mdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
					assert(mdb:try("INSERT INTO p (v) VALUES (?), (?)", { text, text }))
					check(
						"22 a memory storage compresses too",
						string.sub(ms:get(0), 1, 4) == "db2 "
							and string.sub(ms:get(1), 1, 2) == "~z",
						tostring(ms:get(1))
					)
				end)
				part("22 short pages", function()
					-- a short page that doesn't get shorter stays plain
					local ts = Database.memoryStorage()
					local tdb = Database.open({ storage = ts, compress = true })
					assert(tdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
					assert(tdb:try("INSERT INTO p (v) VALUES ('a')"))
					check(
						"22 a page that compression doesn't shorten is stored plain",
						ts:get(1) == "1,,sa",
						tostring(ts:get(1))
					)
				end)
				part("22 switching", function()
					-- switching: plain, then compressed, then plain again
					wobj, wdata = fields(124)
					plainDb = Database.open({
						storage = Database.pageStorage(wobj, 124),
						compress = false,
					})
					assert(plainDb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
					for i = 1, 100 do
						assert(plainDb:try("INSERT INTO p (v) VALUES (?)", { "w" .. i .. text }))
					end
					local before = rows(plainDb)
					check(
						"22 a plain table's pages are plain",
						string.sub(wdata.Page1, 1, 2) == "1,",
						""
					)
					packDb = Database.open({
						storage = Database.pageStorage(wobj, 124),
						compress = true,
					})
					check(
						"22 asking for compression changes nothing before a write",
						string.sub(wdata.Header, 1, 4) == "db1 " and rows(packDb) == before,
						""
					)
					assert(packDb:try("INSERT INTO p (v) VALUES ('switch')"))
					local allPacked = true
					for i = 1, 124 do
						local v = wdata["Page" .. i]
						if v ~= "" and string.sub(v, 1, 2) ~= "~z" then
							allPacked = false
						end
					end
					check(
						"22 the next write compresses every page",
						string.sub(wdata.Header, 1, 4) == "db2 " and allPacked,
						string.sub(wdata.Header, 1, 4)
					)
					check(
						"22 the rows are the same",
						rows(packDb) == before .. ",101",
						rows(packDb)
					)
					assert(plainDb:try("DELETE FROM p WHERE v = 'switch'"))
					local nonePacked = true
					for i = 1, 124 do
						if string.sub(wdata["Page" .. i], 1, 2) == "~z" then
							nonePacked = false
						end
					end
					check(
						"22 and a write that asks for plain pages makes them plain again",
						string.sub(wdata.Header, 1, 4) == "db1 "
							and nonePacked
							and rows(plainDb) == before,
						string.sub(wdata.Header, 1, 4)
					)
				end)
				part("22 a schema change", function()
					-- a schema change switches too
					assert(packDb:try("ALTER TABLE p ADD COLUMN w INTEGER"))
					check(
						"22 ALTER TABLE switches the pages",
						string.sub(wdata.Header, 1, 4) == "db2 "
							and string.sub(wdata.Page1, 1, 2) == "~z",
						string.sub(wdata.Header, 1, 4)
					)
					check(
						"22 and keeps the rows",
						rows(plainDb, "SELECT count(*) FROM p") == "100",
						""
					)
				end)
				part("22 crafted pages", function()
					-- crafted pages
					local xs = Database.memoryStorage()
					local xdb = Database.open({ storage = xs, compress = true })
					assert(xdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
					assert(xdb:try("INSERT INTO p (id, v) VALUES (1, 'a')"))
					header = xs:get(0)
					xs:set(2, "~z@@@@not z85 or zlib@@@")
					xs:set(3, "~z" .. packText(string.rep("9,,sbomb\n", 14000), 9))
					ok, e = xdb:try("SELECT count(*) FROM p")
					check(
						"22 pages that can't be decompressed are skipped",
						ok and e.data[1][1] == integer.create(1),
						tostring(e)
					)
					local info = Database.inspect(xs)
					check("22 and counted", info.corrupt == 2, tostring(info.error))
					local bomb = xs:get(3)
					assert(xdb:try("INSERT INTO p (v) VALUES ('after')"))
					check(
						"22 a write keeps them as they are",
						xs:get(3) == bomb and xs:get(2) == "~z@@@@not z85 or zlib@@@",
						""
					)
				end)
				part("22 pages past 4 MiB", function()
					-- pages that each decompress to 32 KB, past 4 MiB together
					local ys = Database.memoryStorage()
					ys:set(0, header)
					local value = string.rep("q", 32000)
					local yinfo
					for chunk = 0, 6 do
						part("22 140 compressed pages " .. chunk + 1, function()
							for i = chunk * 20 + 1, chunk * 20 + 20 do
								ys:set(i, "~z" .. packText(string.format("%d,,s%s", i, value), 1))
							end
						end)
					end
					part("22 4 MiB once decompressed", function()
						yinfo = Database.inspect(ys, false, math.huge)
						check(
							"22 pages past 4 MiB once decompressed read as too large",
							yinfo.status == "bad"
								and string.find(
										tostring(yinfo.error),
										"once decompressed",
										1,
										true
									)
									~= nil,
							tostring(yinfo.status) .. " " .. tostring(yinfo.error)
						)
					end)
					part("22 under 4 MiB", function()
						ys:delete(140)
						ys:delete(139)
						ys:delete(138)
						ys:delete(137)
						ys:delete(136)
						ys:delete(135)
						ys:delete(134)
						ys:delete(133)
						ys:delete(132)
						ys:delete(131)
						yinfo = Database.inspect(ys, false, math.huge)
						check(
							"22 and read once under it",
							yinfo.status == "ok" and yinfo.rows == 130,
							tostring(yinfo.status) .. " " .. tostring(yinfo.error)
						)
					end)
				end)
			end
		end)
		part("22 without lib_pack", function()
			-- without lib_pack: asking for compression and reading compressed pages fail
			local hadPack = Database.hasPack()
			local okNo, eNo = pcall(function()
				Database.setPack(nil)
				local nobj = fields(4)
				local ndb =
					Database.open({ storage = Database.pageStorage(nobj, 4), compress = true })
				local o1, e1 = ndb:try("CREATE TABLE p (id INTEGER PRIMARY KEY)")
				check(
					"22 compress without lib_pack fails",
					o1 == false
						and string.find(tostring(e1), "need the lib_pack mod", 1, true) ~= nil,
					tostring(e1)
				)
				if Pack then
					Database.forget(cobj)
					local o2, e2 = cread:try("SELECT count(*) FROM p")
					check(
						"22 a compressed table without lib_pack fails",
						o2 == false
							and string.find(tostring(e2), "need the lib_pack mod", 1, true)
								~= nil,
						tostring(e2)
					)
					local cinfo = Database.inspect(Database.pageStorage(cobj, 124))
					check(
						"22 and says why",
						cinfo.status == "bad"
							and string.find(tostring(cinfo.error), "compressed pages", 1, true)
								~= nil,
						tostring(cinfo.error)
					)
				end
				local o3 = Database.open({ storage = Database.pageStorage(obj, 124) })
					:try("SELECT count(*) FROM p")
				check("22 a plain table reads without lib_pack", o3 == true, "")
			end)
			Database.setPack(if hadPack then Pack else nil)
			check("22 the checks without lib_pack ran", okNo, tostring(eNo))
		end)
	end)

	-- 23. A correlated subquery in a SELECT reuses the result for the same outer values, told
	-- apart by type, unless it calls a volatile function; UPDATE runs it for every row; a join
	-- checks WHERE terms early
	section("23", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE st (id INTEGER PRIMARY KEY, k TEXT)"))
		assert(db:try("CREATE TABLE su (id INTEGER PRIMARY KEY, k TEXT)"))
		assert(db:try("INSERT INTO st (k) VALUES ('i'), ('r'), ('s'), ('n'), ('i'), ('two')"))
		assert(db:try("INSERT INTO su (k) VALUES ('i'), ('s'), ('two'), ('two')"))
		local typed = "CASE k WHEN 'i' THEN 1 WHEN 'r' THEN 1.0 WHEN 's' THEN '1' "
			.. "WHEN 'two' THEN 2 END"
		local with = string.format(
			"WITH t AS (SELECT id, %s AS a FROM st), u AS (SELECT id, %s AS x FROM su) ",
			typed,
			typed
		)
		local ok, r = db:try(
			with
				.. "SELECT (SELECT typeof(t.a) || count(*) FROM u WHERE u.x = t.a) FROM t "
				.. "ORDER BY id"
		)
		local got = {}
		for i, row in (if ok then r.data else {}) do
			got[i] = row[1]
		end
		-- t and u are worked out once (6 and 4 rows), t is read (6), and u is read for each of
		-- the 5 values of t.a
		check(
			"23 equal values of other types are other keys",
			ok
				and table.concat(got, ",") == "integer1,real1,text1,null0,integer1,integer2"
				and r.scanned == 6 + 4 + 6 + 5 * 4,
			tostring(r) .. " " .. table.concat(got, ",") .. " " .. tostring(ok and r.scanned)
		)
		ok, r = db:try(
			with
				.. "SELECT count(*) FROM t WHERE t.a IN "
				.. "(SELECT x FROM u WHERE x = t.a OR t.a IS NULL)"
		)
		check(
			"23 IN reuses its set",
			ok and r.data[1][1] == integer.create(5),
			tostring(r) .. " " .. tostring(ok and r.data[1][1])
		)
		ok, r = db:try(
			with
				.. "SELECT t.id, (SELECT count(*) FROM u WHERE u.x = t.a AND u.id > (SELECT "
				.. "count(*) FROM u AS w WHERE w.x = t.a)) FROM t WHERE t.id IN (1, 5, 6) "
				.. "ORDER BY 1"
		)
		check(
			"23 nested subqueries key by every outer column they read",
			ok
				and #r.data == 3
				and r.data[1][2] == integer.create(0)
				and r.data[2][2] == integer.create(0)
				and r.data[3][2] == integer.create(2),
			tostring(r)
		)
		-- each UPDATE row sees the rows changed before it
		assert(db:try("CREATE TABLE c (id INTEGER PRIMARY KEY, g INTEGER, n INTEGER)"))
		assert(db:try("INSERT INTO c (g, n) VALUES (1, 0), (1, 0), (1, 0)"))
		ok, r = db:try("UPDATE c SET n = (SELECT max(n) FROM c AS d WHERE d.g = c.g) + 1")
		local ok2, r2 = db:try("SELECT group_concat(n) FROM c")
		check(
			"23 UPDATE runs a correlated subquery for each row",
			ok and ok2 and r2.data[1][1] == "1,2,3",
			tostring(r) .. " " .. tostring(ok2 and r2.data[1][1])
		)
		assert(db:try("CREATE TABLE tj (id INTEGER PRIMARY KEY, a INTEGER)"))
		assert(db:try("CREATE TABLE uj (id INTEGER PRIMARY KEY, x INTEGER)"))
		assert(db:try("INSERT INTO tj (a) VALUES (1), (1), (1), (NULL), (1), (2)"))
		assert(db:try("INSERT INTO uj (x) VALUES (1), (1), (2), (2)"))
		-- 2 of the 4 rows of uj pass, each reading the 6 rows of tj once
		ok, r = db:try("SELECT count(*) FROM uj JOIN tj ON tj.a = uj.x WHERE uj.x = 2")
		check(
			"23 a WHERE term of the first table is checked before the join",
			ok and r.data[1][1] == integer.create(2) and r.scanned == 4 + 2 * 6,
			tostring(r) .. " " .. tostring(ok and r.data[1][1]) .. " " .. tostring(ok and r.scanned)
		)
		ok, r = db:try(
			"SELECT count(*) FROM uj LEFT JOIN tj ON tj.a = uj.x AND tj.id > 9 "
				.. "WHERE tj.id IS NULL AND uj.x = 2"
		)
		check(
			"23 a LEFT JOIN keeps its NULL rows for the WHERE terms of later tables",
			ok and r.data[1][1] == integer.create(2),
			tostring(r) .. " " .. tostring(ok and r.data[1][1])
		)
		-- SQLite's functions whose result can change between calls with the same arguments are
		-- volatile before they are defined; a correlated subquery that calls a volatile one runs
		-- for every row, also through a subquery in its FROM, and one that reads no outer column
		-- runs once, as in SQLite
		local F = Database._instance()._functions
		for _, name in
			{ "random", "randomblob", "changes", "total_changes", "last_insert_rowid", "uuid" }
		do
			check("23 " .. name .. " is volatile", F.VOLATILE[name] == true)
		end
		local calls = 0
		F.defFunc("test_calls", 0, 0, function()
			calls += 1
			return integer.create(calls)
		end)
		local vdb = Database.memory()
		assert(vdb:try("CREATE TABLE vt (id INTEGER PRIMARY KEY, g INTEGER)"))
		assert(vdb:try("INSERT INTO vt (g) VALUES (1), (1), (1), (2)"))
		local function column(sql: string): string
			local okV, rV = vdb:try(sql)
			if not okV then
				return tostring(rV)
			end
			local vals = {}
			for _, row in rV.data do
				table.insert(vals, tostring(row[1]))
			end
			return table.concat(vals, ",")
		end
		local cases = {}
		local okRun, eRun = pcall(function()
			calls = 0
			cases.memo = column("SELECT (SELECT test_calls() WHERE vt.g = vt.g) FROM vt")
			F.VOLATILE.test_calls = true
			calls = 0
			cases.plain = column("SELECT (SELECT test_calls() WHERE vt.g = vt.g + 0) FROM vt")
			calls = 0
			cases.from = column(
				"SELECT (SELECT x FROM (SELECT test_calls() AS x) WHERE vt.g = vt.g) FROM vt"
			)
			calls = 0
			cases.exists = column(
				"SELECT EXISTS (SELECT 1 WHERE test_calls() % 2 = 0 AND vt.g = vt.g) FROM vt"
			)
			calls = 0
			cases.once = column("SELECT (SELECT test_calls()) FROM vt")
		end)
		F.VOLATILE.test_calls, F.FUNCS.test_calls, F.FUNC_ARITY.test_calls = nil, nil, nil
		check("23 the volatile cases run", okRun, tostring(eRun))
		check(
			"23 a function that isn't volatile runs once per outer value",
			cases.memo == "1,1,1,2",
			cases.memo
		)
		check("23 a volatile function runs for every row", cases.plain == "1,2,3,4", cases.plain)
		check(
			"23 a volatile function in a subquery's FROM runs for every row",
			cases.from == "1,2,3,4",
			cases.from
		)
		check(
			"23 a volatile function in EXISTS runs for every row",
			cases.exists == "0,1,0,1",
			cases.exists
		)
		check(
			"23 a volatile function in a subquery that reads no outer column runs once",
			cases.once == "1,1,1,1",
			cases.once
		)
	end)

	-- 24. Compound selects: the term limit, the result limits, the row limit of a recursive
	-- table with UNION (which counts each row once), CREATE TABLE ... AS of mixed types, and
	-- random(): its type and range, values that differ, and no reuse by a correlated subquery
	section("24", function()
		local db = Database.memory()
		local function try(sql: string, params: any?, opts: any?)
			local ok, r = db:try(sql, params, opts)
			return ok, if ok then r else tostring(r)
		end
		local terms = table.create(500, "SELECT 1")
		local ok, r = try(table.concat(terms, " UNION ALL "))
		check("24 a compound select of 500 SELECTs", ok and #r.data == 500, tostring(r))
		table.insert(terms, "SELECT 1")
		ok, r = try(table.concat(terms, " UNION "))
		check(
			"24 501 SELECTs are too many",
			not ok and string.find(r, "too many terms in compound SELECT", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = try(
			"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 40) "
				.. "SELECT x FROM c UNION ALL SELECT x FROM c",
			nil,
			{ maxResult = 60 }
		)
		check(
			"24 a compound select's rows count toward maxResult",
			not ok and string.find(r, "compound select hold more than 60 rows", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = try(
			"WITH c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 40) "
				.. "SELECT x FROM c UNION SELECT x FROM c",
			nil,
			{ maxResult = 80 }
		)
		check("24 rows UNION drops count until it drops them", ok and #r.data == 40, tostring(r))
		ok, r = try(
			"WITH c(x) AS (SELECT 1 UNION SELECT x % 40 + 1 FROM c) SELECT count(*) FROM c",
			nil,
			{ maxResult = 50 }
		)
		check(
			"24 a recursive table with UNION counts each row once and ends on a cycle",
			ok and r.data[1][1] == integer.create(40),
			tostring(r)
		)
		ok, r =
			try("WITH c(x) AS (SELECT 1 UNION SELECT x % 20000 + 1 FROM c) SELECT count(*) FROM c")
		check(
			"24 a recursive table with UNION stops at maxResult",
			not ok and string.find(r, "recursive table c has more than 10000 rows", 1, true) ~= nil,
			tostring(r)
		)
		ok, r = try("CREATE TABLE m1 AS SELECT 1 AS v UNION SELECT 'a'")
		check(
			"24 CREATE TABLE ... AS of INTEGER and TEXT values needs a CAST",
			not ok and string.find(r, "v would hold INTEGER and TEXT values", 1, true) ~= nil,
			tostring(r)
		)
		assert(db:try("CREATE TABLE ti (id INTEGER PRIMARY KEY, a INTEGER, r REAL)"))
		assert(db:try("INSERT INTO ti (a, r) VALUES (1, 2.5), (3, 4.0)"))
		ok, r = try("CREATE TABLE m2 AS SELECT a FROM ti UNION SELECT r FROM ti")
		local ok2, r2 = try("SELECT group_concat(typeof(a)) FROM m2")
		check(
			"24 columns of two types take the type of their values",
			ok and ok2 and r2.data[1][1] == "real,real,real,real",
			tostring(r) .. " " .. tostring(r2)
		)
		ok, r = try("CREATE TABLE m3 AS SELECT a FROM ti UNION SELECT a + 10 FROM ti")
		ok2, r2 = try("SELECT group_concat(typeof(a)) FROM m3")
		check(
			"24 a column of one type takes it",
			ok and ok2 and r2.data[1][1] == "integer,integer,integer,integer",
			tostring(r) .. " " .. tostring(r2)
		)

		-- random()
		ok, r = try(
			"WITH c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 2000) "
				.. "SELECT random(), typeof(random()) FROM c"
		)
		local integers, inRange, negative, seen, distinct = true, true, false, {}, 0
		local most = integer.create(2 ^ 53 - 1)
		for _, row in (if ok then r.data else {}) do
			local v = row[1]
			if typeof(v) ~= "integer" or row[2] ~= "integer" then
				integers = false
			elseif v > most or v < -most then
				inRange = false
			elseif v < integer.create(0) then
				negative = true
			end
			local k = tostring(v)
			if not seen[k] then
				seen[k] = true
				distinct += 1
			end
		end
		check("24 random() gives INTEGERs", ok and integers, tostring(r))
		check("24 random() stays within 2^53", ok and inRange)
		check("24 random() gives values that differ", distinct >= 1990, tostring(distinct))
		check("24 random() gives negative values too", negative)
		assert(db:try("CREATE TABLE vr (id INTEGER PRIMARY KEY, g INTEGER)"))
		assert(db:try("INSERT INTO vr (g) VALUES (1), (1), (1), (1)"))
		local function distinctOf(sql: string)
			local okD, rD = db:try(sql)
			if not okD then
				return tostring(rD)
			end
			local set, n = {}, 0
			for _, row in rD.data do
				local k = tostring(row[1])
				if not set[k] then
					set[k], n = true, n + 1
				end
			end
			return n
		end
		local reruns = {
			"SELECT (SELECT random() WHERE vr.g = vr.g) FROM vr",
			"SELECT (SELECT random() WHERE vr.g = vr.g UNION ALL SELECT 0 WHERE 0) FROM vr",
			"SELECT (SELECT x FROM (SELECT random() AS x) WHERE vr.g = vr.g) FROM vr",
			"SELECT (SELECT x FROM (SELECT random() AS x UNION SELECT 0 WHERE 0) "
				.. "WHERE vr.g = vr.g) FROM vr",
			"SELECT (SELECT max(x) FROM (SELECT random() AS x WHERE vr.g = vr.g "
				.. "UNION SELECT random())) FROM vr",
		}
		for _, sql in reruns do
			local n = distinctOf(sql)
			check("24 random() runs again for each row: " .. sql, n == 4, tostring(n))
		end
		local once = distinctOf("SELECT (SELECT random()) FROM vr")
		check("24 random() in a subquery that reads no outer column runs once", once == 1, once)
	end)

	-- 25. A compound select's SELECTs count toward the result limits together, as they are all
	-- held at once, also under LIMIT, UNION, and INSERT ... SELECT; char() gives U+FFFD for a
	-- UTF-16 surrogate
	section("25", function()
		local db = Database.memory()
		local function fails(sql: string, params, opts, text: string): (boolean, string)
			local ok, e = db:try(sql, params, opts)
			e = tostring(e)
			return not ok and string.find(e, text, 1, true) ~= nil, e
		end
		local n60 = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 60) "
		local rows = "the SELECTs of a compound select hold more than 100 rows"
		local cap = { maxResult = 100 }
		check(
			"25 a compound select's SELECTs count toward maxResult together, under LIMIT",
			fails(n60 .. "SELECT i FROM n UNION ALL SELECT i FROM n LIMIT 5", nil, cap, rows)
		)
		check(
			"25 and under UNION",
			fails(n60 .. "SELECT i FROM n UNION SELECT i FROM n", nil, cap, rows)
		)
		local ok, r =
			db:try(n60 .. "SELECT i FROM n UNION ALL SELECT i FROM n WHERE i <= 40", nil, cap)
		check("25 up to maxResult", ok and #r.data == 100, ok and #r.data or r)
		check(
			"25 and toward maxResultBytes together",
			fails(
				"SELECT :s UNION ALL SELECT :s LIMIT 1",
				{ s = string.rep("x", 600) },
				{ maxResultBytes = 1000 },
				"the SELECTs of a compound select hold more than 1000 bytes of text"
			)
		)
		assert(db:try("CREATE TABLE ins (id INTEGER PRIMARY KEY, v INTEGER)"))
		check(
			"25 INSERT ... SELECT counts a compound select's SELECTs against maxWrite",
			fails(
				"INSERT INTO ins (v) " .. n60 .. "SELECT i FROM n UNION SELECT i FROM n",
				nil,
				{ maxWrite = 100 },
				rows
			)
		)
		ok, r = db:try("SELECT count(*) FROM ins")
		check(
			"25 and inserts nothing",
			ok and r.data[1][1] == integer.create(0),
			ok and r.data[1][1]
		)
		ok, r = db:try("SELECT hex(char(55296, 56320, 57343, 55295, 57344))")
		check(
			"25 char() gives U+FFFD for a surrogate",
			ok and r.data[1][1] == "EFBFBDEFBFBDEFBFBDED9FBFEE8080",
			ok and r.data[1][1] or r
		)
	end)

	-- 26. A compressed page read from a brick can hold text the brick can't keep plain (a byte
	-- that isn't UTF-8 here, which compression hides): written plain, it would lose it, so it
	-- stays compressed until that text is gone, whether a write changes it or switches it to
	-- plain
	section("26", function()
		local okPack, Pack = pcall(require, "@lib_pack/server/api")
		if not okPack or not Database.hasPack or not Database.hasPack() then
			return
		end
		local _ = Pack
		local function fields(pages: number)
			local data = { Header = "" }
			for i = 1, pages do
				data["Page" .. i] = ""
			end
			return setmetatable({}, {
				__index = data,
				__newindex = function(_, k, v)
					data[k] = v
				end,
			}),
				data
		end
		-- every field holds text a string field takes
		local function keepable(data): (boolean, string?)
			for k, v in data do
				if string.find(v, "\0", 1, true) or utf8.len(v) == nil then
					return false, k
				end
			end
			return true
		end
		local filler = string.rep("filler text ", 250)
		-- a memory storage takes any text: a table with byte 255 in row 1, on page 1 with one
		-- more row, and two pages after them
		local ms = Database.memoryStorage()
		local mdb = Database.open({ storage = ms, compress = true })
		assert(mdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
		assert(mdb:try("INSERT INTO p (v) VALUES (?)", { "a\255b" .. filler }))
		for _ = 1, 5 do
			assert(mdb:try("INSERT INTO p (v) VALUES (?)", { filler }))
		end
		local copy = function()
			local obj, data = fields(124)
			for k, v in ms:readAll() do
				if k == 0 then
					obj.Header = v
				else
					obj["Page" .. k] = v
				end
			end
			return obj, data
		end
		local obj, data = copy()
		check(
			"26 the copy has compressed pages",
			string.sub(data.Page1, 1, 2) == "~z" and string.sub(data.Page2, 1, 2) == "~z",
			string.sub(data.Page1, 1, 4)
		)
		local db = Database.open({ storage = Database.pageStorage(obj, 124), compress = false })
		local ok, e = db:try("UPDATE p SET v = 'changed' WHERE id = 6")
		local fine, where = keepable(data)
		check("26 switching another page to plain keeps the page compressed", ok and fine, {
			e,
			where,
		})
		local ok2, r = db:try("SELECT v FROM p WHERE id = 1")
		check(
			"26 and its rows",
			ok2 and r.data[1] and r.data[1][1] == "a\255b" .. filler,
			ok2 and r.data[1] and #tostring(r.data[1][1]) or r
		)
		check("26 the header still says compressed", string.sub(data.Header, 1, 4) == "db2 ", "")
		ok, e = db:try("UPDATE p SET v = 'x' WHERE id = 2")
		fine, where = keepable(data)
		check("26 a write to that page keeps it compressed", ok and fine, { e, where })
		ok, e = db:try("UPDATE p SET v = 'clean' WHERE id = 1")
		fine, where = keepable(data)
		check(
			"26 once the text is gone the page and the table are plain",
			ok
				and fine
				and string.sub(data.Page1, 1, 2) ~= "~z"
				and string.sub(data.Header, 1, 4) == "db1 ",
			{ e, where, string.sub(data.Header, 1, 4) }
		)
		-- the same page with compression on: stored compressed, or plain once checked
		obj, data = copy()
		db = Database.open({ storage = Database.pageStorage(obj, 124), compress = true })
		ok, e = db:try("UPDATE p SET v = 'y' WHERE id = 2")
		fine, where = keepable(data)
		check("26 with compression on too", ok and fine, { e, where })
	end)

	-- 27. Each ORDER BY and GROUP BY term, result column and aggregate counts toward the time
	-- limit, so a statement with thousands of them stops at maxTime even over a few rows
	section("27", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE w (id INTEGER PRIMARY KEY, a INTEGER)"))
		assert(
			db:try(
				"WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100) "
					.. "INSERT INTO w (a) SELECT 1 FROM n"
			)
		)
		local function rep(part: string, n: number): string
			return string.rep(part .. ", ", n - 1) .. part
		end
		-- each with a time limit well under what it takes, and over what compiling it takes
		local cases = {
			{ "GROUP BY of 2,000 terms", "SELECT count(*) FROM w GROUP BY " .. rep("a", 2000), 2 },
			{
				"a compound select's ORDER BY of 2,000 terms",
				"SELECT a FROM w WHERE id <= 15 UNION ALL SELECT a FROM w WHERE id <= 15 ORDER BY "
					.. rep("1", 2000),
				2,
			},
			{
				"DISTINCT over 8,000 result columns",
				"SELECT DISTINCT " .. rep("a", 8000) .. " FROM w",
				25,
			},
		}
		for _, case in cases do
			-- read once first, so the time goes into running it
			local warm = db:try(case[2], nil, { maxTime = math.huge, maxResultBytes = 1e9 })
			local t0 = os.clock()
			local ok, e = db:try(case[2], nil, { maxTime = case[3], maxResultBytes = 1e9 })
			local ms = (os.clock() - t0) * 1000
			local said = string.format("ran longer than %d ms", case[3])
			check(
				"27 " .. case[1] .. " stops at maxTime",
				warm and not ok and string.find(tostring(e), said, 1, true) ~= nil,
				{ ok, ms, tostring(e) }
			)
		end
	end)

	-- 28. A table that stops compressing keeps a page as it is when its text can't be kept
	-- plain and doesn't fit in a page compressed again, and goes on with its other pages;
	-- what sizeBytes keeps up to date matches a count of every page
	section("28", function()
		local okPack, Pack = pcall(require, "@lib_pack/server/api")
		if okPack and Database.hasPack and Database.hasPack() then
			local filler = string.rep("filler text ", 250)
			local ms = Database.memoryStorage()
			local mdb = Database.open({ storage = ms, compress = true })
			assert(mdb:try("CREATE TABLE p (id INTEGER PRIMARY KEY, v TEXT)"))
			assert(mdb:try("INSERT INTO p (v) VALUES (?)", { "a\255b" .. filler }))
			for _ = 1, 5 do
				assert(mdb:try("INSERT INTO p (v) VALUES (?)", { filler }))
			end
			local data = { Header = "" }
			for i = 1, 124 do
				data["Page" .. i] = ""
			end
			for k, v in ms:readAll() do
				if k == 0 then
					data.Header = v
				else
					data["Page" .. k] = v
				end
			end
			local page1 = data.Page1
			-- compression that never fits in a page, as for text that doesn't compress
			local tooLong = setmetatable({
				compressText = function()
					return string.rep("x", 40000)
				end,
			}, { __index = Pack })
			local okRun, eRun = pcall(function()
				Database.setPack(tooLong)
				local db =
					Database.open({ storage = Database.pageStorage(data, 124), compress = false })
				local ok, e = db:try("UPDATE p SET v = 'changed' WHERE id = 6")
				check(
					"28 a page that can't be switched stays as it is",
					ok and data.Page1 == page1 and string.sub(data.Header, 1, 4) == "db2 ",
					{ e, string.sub(data.Header, 1, 4) }
				)
				ok, e = db:try("UPDATE p SET v = 'again' WHERE id = 4")
				local ok2, e2 = db:try("INSERT INTO p (v) VALUES ('new')")
				local ok3, r = db:try("SELECT v FROM p WHERE id = 1")
				check(
					"28 and later writes and reads go on",
					ok
						and ok2
						and ok3
						and r.data[1][1] == "a\255b" .. filler
						and data.Page1 == page1,
					{ e, e2, ok3 and #tostring(r.data[1][1]) or r }
				)
				ok, e = db:try("UPDATE p SET v = 'x' WHERE id = 2")
				check(
					"28 a write to that page says why it can't be written",
					not ok and string.find(tostring(e), "isn't UTF-8", 1, true) ~= nil,
					tostring(e)
				)
			end)
			Database.setPack(Pack)
			check("28 the checks with a page that can't be switched ran", okRun, tostring(eRun))
		end

		-- the running size against a count of every entry, over writes of each kind
		local function sizes(st): (number, number)
			local kept = st:sizeBytes()
			local counted = 0
			for k, v in st.entries do
				local p = st.pages[k]
				counted += if p and p.packed then math.max(p.bytes - 1, #v) else #v
			end
			return kept, counted
		end
		for _, compress in { false, true } do
			if compress and not (Database.hasPack and Database.hasPack()) then
				continue
			end
			local s = Database.memoryStorage()
			local db = Database.open({ storage = s, compress = compress })
			local st = Database.stateFor(s)
			local steps = {
				"CREATE TABLE z (id INTEGER PRIMARY KEY, v TEXT)",
				"WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000) "
					.. "INSERT INTO z (v) SELECT 'row ' || i || ' some text' FROM n",
				"UPDATE z SET v = v || ' longer' WHERE id % 7 = 0",
				"DELETE FROM z WHERE id % 5 = 0",
				"UPDATE z SET v = 'x' WHERE id = 3",
				"ALTER TABLE z ADD COLUMN w INTEGER",
				"DELETE FROM z WHERE id < 1500",
				"INSERT INTO z (v) VALUES ('after')",
			}
			local bad = {}
			for i, sql in steps do
				assert(db:try(sql, nil, { maxTime = math.huge }))
				st:sync()
				local kept, counted = sizes(st)
				if kept ~= counted then
					table.insert(bad, string.format("step %d: %d against %d", i, kept, counted))
				end
			end
			assert(db:try("BEGIN"))
			assert(db:try("UPDATE z SET v = 'rolled back' WHERE id > 1600"))
			assert(db:try("ROLLBACK"))
			st:sync()
			local kept, counted = sizes(st)
			if kept ~= counted then
				table.insert(bad, string.format("rollback: %d against %d", kept, counted))
			end
			check(
				"28 the size kept matches a count" .. (if compress then ", compressed" else ""),
				#bad == 0,
				table.concat(bad, "; ")
			)
		end
	end)

	-- 29. A comparison finds the same rows with an index as without
	section("29", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE a (t TEXT, r REAL, b BOOLEAN)"))
		assert(db:try("CREATE TABLE n (i INTEGER, r REAL)"))
		assert(
			db:try("INSERT INTO a VALUES ('05', 1.0, TRUE), ('5', 0.0, FALSE), ('5.0', 5.0, TRUE)")
		)
		assert(db:try("INSERT INTO n VALUES (5, 5.0)"))
		local queries = {
			{ "SELECT count(*) FROM n JOIN a ON a.t = n.i", 3 },
			{ "SELECT count(*) FROM n JOIN a ON n.r = a.t", 3 },
			{ "SELECT count(*) FROM a WHERE t = (SELECT i FROM n)", 3 },
			{ "SELECT count(*) FROM a WHERE t = CAST('5' AS INTEGER)", 3 },
			{ "SELECT count(*) FROM a WHERE t = 5", 1 },
			{ "SELECT count(*) FROM a WHERE t = '5'", 1 },
			{ "SELECT count(*) FROM a WHERE r = TRUE", 1 },
			{ "SELECT count(*) FROM a WHERE r = '1.0'", 1 },
			{ "SELECT count(*) FROM a WHERE b = '1.0'", 2 },
			{ "SELECT count(*) FROM a WHERE r IN (TRUE, FALSE)", 2 },
		}
		local function run(when: string)
			for _, q in queries do
				local ok, r = db:try(q[1])
				local got = if ok then r.data[1][1] else nil
				check(
					"29 " .. when .. ": " .. q[1],
					got ~= nil and integer.tonumber(got) == q[2],
					tostring(if ok then got else r)
				)
			end
		end
		run("without an index")
		for _, col in { "t", "r", "b" } do
			assert(db:try(`CREATE INDEX a_{col} ON a ({col})`))
		end
		run("with an index")
	end)

	-- 30. Ids of rows that are gone don't pile up in a table that is only used by key
	section("30", function()
		local storage = Database.memoryStorage()
		local db = Database.open({ storage = storage })
		assert(db:try("CREATE TABLE k (id INTEGER PRIMARY KEY, who TEXT UNIQUE, n INTEGER)"))
		assert(db:try("INSERT INTO k VALUES (5, 'a', 0), (9, 'b', 0)"))
		local st = Database.stateFor(storage)
		local most = 0
		for i = 1, 1500 do
			assert(db:try("INSERT OR REPLACE INTO k (who, n) VALUES ('ExamplePlayer', ?)", { i }))
			assert(db:try("INSERT INTO k (id, who) VALUES (7, 'c')"))
			assert(db:try("DELETE FROM k WHERE id = 7"))
			most = math.max(most, #st.order)
		end
		check("30 the list of row ids stays short", most < 1100, tostring(most))
		local ok, r = db:try("SELECT group_concat(id) FROM k")
		check(
			"30 and the rows come in order",
			ok and r.data[1][1] == "5,9,1509",
			tostring(ok and r.data[1][1] or r)
		)
		-- also after a rollback, which leaves the list to be made again
		assert(db:try("BEGIN; INSERT INTO k (id) VALUES (3); DELETE FROM k WHERE id = 9; ROLLBACK"))
		for _ = 1, 1200 do
			assert(db:try("INSERT INTO k (id) VALUES (7)"))
			assert(db:try("DELETE FROM k WHERE id = 7"))
		end
		assert(db:try("INSERT INTO k (id) VALUES (6)"))
		ok, r = db:try("SELECT group_concat(id) FROM k")
		check(
			"30 after a rollback too",
			ok and r.data[1][1] == "5,6,9,1509",
			tostring(ok and r.data[1][1] or r)
		)
	end)

	-- 31. The text in the keys of groups and of repeated rows counts as work
	section("31", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE b (a TEXT)"))
		assert(db:try("CREATE TABLE s (id INTEGER PRIMARY KEY)"))
		for i = 1, 4 do
			assert(db:try("INSERT INTO b VALUES (?)", { string.rep("a", 32000) .. i }))
		end
		assert(
			db:try(
				"WITH RECURSIVE k(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM k WHERE i < 400) "
					.. "INSERT INTO s SELECT i FROM k"
			)
		)
		for _, sql in
			{
				"SELECT count(*) FROM b, s GROUP BY a, a, a, a",
				"SELECT count(DISTINCT a) FROM b, s",
				"SELECT count(*) FROM (SELECT DISTINCT a, a, a FROM b, s)",
			}
		do
			local t0 = os.clock()
			local ok, e = db:try(sql, nil, { maxTime = 4 })
			local ms = (os.clock() - t0) * 1000
			say(string.format("%s: %.1f ms", sql, ms))
			-- a fast machine may finish in time
			check(
				"31 stops in time: " .. sql,
				ms < 12,
				string.format("%.1f ms, %s", ms, tostring(ok or e))
			)
			ok, e = db:try(sql, nil, { maxTime = 1000 })
			check("31 works with more time: " .. sql, ok, tostring(e))
		end
	end)

	-- Runs sql with 4 ms: it must stop in less than twice that, or end, and with more time work.
	local function stops(id: string, db, sql: string, params)
		local best, e = math.huge, nil
		-- the quickest of a few runs, as a run can be held up by something else
		for _ = 1, 3 do
			local t0 = os.clock()
			local ok, r = db:try(sql, params, { maxTime = 4 })
			best = math.min(best, (os.clock() - t0) * 1000)
			e = if ok then "it ended" else r
			if string.find(sql, "^CREATE") and ok then
				assert(db:try("DROP TABLE made"))
			elseif string.find(sql, "^INSERT") and ok then
				assert(db:try("DELETE FROM typed"))
			end
		end
		say(string.format("%s: %.1f ms", sql, best))
		check(id .. " stops in time: " .. sql, best < 10, string.format("%.1f ms, %s", best, e))
	end

	-- 32. Work on long text counts by its size: matching, conversions, keys, and aggregates
	section("32", function()
		local db = Database.memory()
		assert(db:try("CREATE TABLE b (id INTEGER PRIMARY KEY, a TEXT, d TEXT)"))
		assert(db:try("CREATE TABLE s (id INTEGER PRIMARY KEY, u INTEGER UNIQUE, k INTEGER)"))
		assert(db:try("CREATE INDEX s_k ON s (k)"))
		assert(db:try("CREATE TABLE typed (n INTEGER, r REAL)"))
		assert(db:try("INSERT INTO s VALUES (1, 1, 1), (2, 2, 2)"))
		for i = 1, 60 do
			local digits = string.rep("9", 31990) .. i
			assert(db:try("INSERT INTO b (a) VALUES (?)", { string.rep("a", 31990) .. i }))
			assert(db:try("INSERT INTO b (d) VALUES (?)", { digits }))
		end
		for _, sql in
			{
				-- a row id, a UNIQUE column, and an index: lookups read d as a number
				"SELECT count(*) FROM b JOIN s ON d = s.id",
				"SELECT count(*) FROM b JOIN s ON d = s.u",
				"SELECT count(*) FROM b JOIN s ON d = s.k",
				"INSERT INTO typed (r) SELECT d FROM b",
				"SELECT length(json_group_array(a)) FROM b GROUP BY id",
				"SELECT length(json_group_object(a, 1)) FROM b GROUP BY id",
				"CREATE TABLE made AS SELECT a, d FROM b",
			}
		do
			local ok, e = db:try("SELECT json(1)")
			if ok or not string.find(sql, "json", 1, true) then
				stops("32", db, sql)
			else
				check("32 without json: " .. sql, string.find(e, "json mod", 1, true) ~= nil, e)
			end
		end
		-- REGEXP needs the regex mod
		if db:try("SELECT 'a' REGEXP 'a'") then
			stops("32", db, "SELECT count(*) FROM b WHERE a REGEXP 'b'")
			stops("32", db, "SELECT count(*) FROM b WHERE CASE WHEN id THEN a REGEXP 'b' END")
		end
		-- the milliseconds sql takes, the quickest of a few runs
		local function timeOf(sql: string, params, options)
			local took = math.huge
			for _ = 1, 5 do
				local t0 = os.clock()
				db:try(sql, params, options)
				took = math.min(took, (os.clock() - t0) * 1000)
			end
			return took
		end
		-- a long pattern stops while it is read
		local glob, pattern = "SELECT 'a' GLOB ?", { string.rep("[a-z]", 6000) }
		local whole = timeOf(glob, pattern)
		local part4 = timeOf(glob, pattern, { maxTime = whole / 4 })
		check(
			"32 a long GLOB pattern stops with a quarter of its time",
			part4 < whole * 0.7,
			string.format("%.2f ms of %.2f ms", part4, whole)
		)
		-- one long JSON text stops with half the time it takes
		local function halfTime(sql: string, params)
			local took = timeOf(sql, params)
			local ok, e = db:try(sql, params, { maxTime = took / 2 })
			check(
				"32 stops with half its time: " .. string.sub(sql, 1, 60),
				not ok and string.find(tostring(e), "ran longer", 1, true) ~= nil,
				string.format("%.2f ms, %s", took, tostring(ok or e))
			)
		end
		if db:try("SELECT json(1)") then
			local list = "[" .. string.rep("1,", 7990) .. "1]"
			halfTime("SELECT json(?)", { list })
			halfTime("SELECT json_pretty(?, '')", { list })
			halfTime("SELECT json_error_position(?)", { list })
		end
	end)

	-- 33. A row id added below the highest finds its place without all of them being sorted
	section("33", function()
		local storage = Database.memoryStorage()
		local db = Database.open({ storage = storage })
		assert(db:try("CREATE TABLE o (id INTEGER PRIMARY KEY, n INTEGER)"))
		assert(
			db:try(
				"WITH RECURSIVE k(i) AS (SELECT 100 UNION ALL SELECT i + 1 FROM k WHERE i < 9999) "
					.. "INSERT INTO o SELECT i, 1 FROM k"
			)
		)
		for i = 1, 3 do
			assert(db:try("INSERT INTO o SELECT id + ?, 1 FROM o WHERE id < 10000", { i * 10000 }))
		end
		local st = Database.stateFor(storage)
		local sorting, reading = math.huge, math.huge
		for i = 1, 6 do
			assert(db:try("INSERT INTO o VALUES (?, 1)", { 100 - i }))
			local copy = table.clone(st.order)
			local t0 = os.clock()
			table.sort(copy)
			sorting = math.min(sorting, os.clock() - t0)
			t0 = os.clock()
			local ok, r = db:try("SELECT id FROM o ORDER BY id LIMIT 1")
			reading = math.min(reading, os.clock() - t0)
			check(
				"33 the new row comes first",
				ok and r.data[1][1] == integer.create(100 - i),
				tostring(ok and r.data[1][1] or r)
			)
		end
		say(string.format("33 reading %.2f ms, sorting %.2f ms", reading * 1000, sorting * 1000))
		check(
			"33 the read doesn't sort every row id",
			reading < sorting / 2,
			string.format("%.2f ms, a sort takes %.2f ms", reading * 1000, sorting * 1000)
		)

		-- rows added, removed, and rolled back in any order are read in the order of their ids
		local seed = 5
		local function pick(n: number): number
			seed = (seed * 48271) % 2147483647
			return seed % n + 1
		end
		db = Database.memory()
		assert(db:try("CREATE TABLE p (id INTEGER PRIMARY KEY)"))
		local have, wrong = {}, nil
		for step = 1, 400 do
			local undo = pick(4) == 1
			local before = table.clone(have)
			assert(db:try("BEGIN"))
			for _ = 1, pick(12) do
				local id = pick(60)
				if have[id] then
					assert(db:try("DELETE FROM p WHERE id = ?", { id }))
					have[id] = nil
				else
					assert(db:try("INSERT INTO p VALUES (?)", { id }))
					have[id] = true
				end
			end
			assert(db:try(if undo then "ROLLBACK" else "COMMIT"))
			have = if undo then before else have
			if pick(3) == 1 then
				local want = {}
				for id in have do
					table.insert(want, id)
				end
				table.sort(want)
				local ok, r = db:try("SELECT group_concat(id) FROM p")
				local got = if ok and r.data[1][1] ~= NULL then r.data[1][1] else ""
				if got ~= table.concat(want, ",") then
					wrong = wrong or `step {step}: {got}, not {table.concat(want, ",")}`
				end
			end
		end
		check("33 rows come in order after any changes", wrong == nil, wrong)
	end)
end
