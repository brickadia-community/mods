--!nonstrict
-- The examples in docs/README.md and docs/api.md, each printed value checked as the docs
-- show it, so the docs and the library can't drift apart.

local Lib = require("../api")
local Sim = require("./sim")
local Time, Cron = Lib.Time, Lib.Cron

local NY = "America/New_York"

-- the error message of f(...), which must raise
local function raised(f, ...): string
	local ok, err = pcall(f, ...)
	if ok then
		return "(no error)"
	end
	return tostring(err)
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("README", function()
		-- README examples that api.md shows too (Time.parts, Time.format, Time.parse, Cron.check,
		-- Cron.every, and the errors) are checked once, in the api.md blocks below.
		it("Time.iso in Berlin", function()
			expect(Time.iso(1800000000, "Europe/Berlin")).toBe("2027-01-15T09:00:00+01:00")
		end)
		it("January 31 plus a month", function()
			local jan31 = Time.make({ year = 2027, month = 1, day = 31, hour = 9 }, "Europe/London")
			local later = Time.add(jan31, { months = 1 }, "Europe/London")
			expect(Time.iso(later, "Europe/London")).toBe("2027-02-28T09:00:00+00:00")
		end)
		it("Cron.next in Tokyo", function()
			expect(Time.iso(Cron.next("0 9 * * MON", 1800000000, "Asia/Tokyo"), "Asia/Tokyo")).toBe(
				"2027-01-18T09:00:00+09:00"
			)
		end)
		it("the Format Date in Zone example", function()
			expect(Time.format(1800000000, "%A %e %B, %H:%M", "Europe/Berlin")).toBe(
				"Friday 15 January, 09:00"
			)
		end)
		it("Make Time when clocks go back and forward", function()
			local first = Time.make({ year = 2027, month = 11, day = 7, hour = 1, minute = 30 }, NY)
			local later =
				Time.make({ year = 2027, month = 11, day = 7, hour = 1, minute = 30, fold = 1 }, NY)
			expect(later - first).toBe(3600)
			expect(
				Time.iso(
					Time.make({ year = 2027, month = 3, day = 14, hour = 2, minute = 30 }, NY),
					NY
				)
			).toBe("2027-03-14T03:30:00-04:00")
		end)
		it("the Parse Date forms", function()
			local t = Time.parse("2027-01-15")
			for _, text in { "20270115", "2027-W02-5", "2027W025" } do
				expect(Time.parse(text)).toBe(t)
			end
			expect(Time.parse("2027-01-15T09")).toBe(t + 9 * 3600)
			expect(Time.parse("2027-01-15T09:30")).toBe(t + 9 * 3600 + 1800)
			expect(Time.parse("2027-01-15T09:30:15")).toBe(t + 9 * 3600 + 1815)
			expect(Time.parse("20270115T093015.25")).toBe(t + 9 * 3600 + 1815.25)
			expect({ Time.parse("2027-01-15T09:30Z") }).toEqual({ t + 9 * 3600 + 1800, 0 })
			expect({ Time.parse("20270115T0930-0800") }).toEqual({ t + 17 * 3600 + 1800, -28800 })
			expect({ Time.parse("2027-01-15T09+09") }).toEqual({ t, 32400 })
		end)
		it("Format placeholders", function()
			expect(
				Time.format(1800000000, "%Y %y %m %d %e %j %B %b %w %H %I %l %M %S %p %P %A %a %%")
			).toBe("2027 27 01 15 15 015 January Jan 5 08 08 8 00 00 AM am Friday Fri %")
			expect(Time.format(1800000000, "%Q")).toBe("Q")
			expect(Time.format(1800000000, "x%")).toBe("x")
		end)
		it("Add To Date", function()
			local leap = Time.make({ year = 2028, month = 1, day = 31 })
			expect(Time.iso(Time.add(leap, { months = 1 }))).toBe("2028-02-29T00:00:00Z")
			expect(Time.add(1800000000, { months = 0, days = 0 })).toBe(1800000000)
		end)
		it("the schedule examples", function()
			expect(Time.iso(Cron.next("*/15 * * * *", 1800000000))).toBe("2027-01-15T08:15:00Z")
			expect(Time.iso(Cron.next("30 2 1 * *", 1800000000))).toBe("2027-02-01T02:30:00Z")
			expect(Time.iso(Cron.next("*/10 * * * * *", 1800000000))).toBe("2027-01-15T08:00:10Z")
			expect(Time.iso(Cron.next("30 0 9 * * MON", 1800000000))).toBe("2027-01-18T09:00:30Z")
			expect(Cron.next("0 * * * * *", 1800000000)).toBe(Cron.next("* * * * *", 1800000000))
			expect(raised(Cron.parse, "0 0 9 * * MON 2027")).toBe(
				'Bad cron expression "0 0 9 * * MON 2027": a year field is '
					.. "not supported; use 5 fields, or 6 with second first"
			)
		end)
		it("Enabled skips the times missed while off", function()
			expect(Sim.enabledExample()).toEqual({ "2027-01-15T11:00:00Z" })
		end)
		it("the macros", function()
			local same = {
				{ "@hourly", "0 * * * *" },
				{ "@daily", "0 0 * * *" },
				{ "@midnight", "0 0 * * *" },
				{ "@weekly", "0 0 * * 0" },
				{ "@monthly", "0 0 1 * *" },
				{ "@yearly", "0 0 1 1 *" },
				{ "@annually", "0 0 1 1 *" },
			}
			for _, s in same do
				local a, b = 1800000000, 1800000000
				for _ = 1, 3 do
					a, b = Cron.next(s[1], a), Cron.next(s[2], b)
					expect(a).toBe(b)
				end
			end
		end)
		it("a skipped time fires at the end of the gap", function()
			local sat = Time.make({ year = 2027, month = 3, day = 13, hour = 12 }, NY)
			expect(Time.iso(Cron.next("30 2 * * *", sat, NY), NY)).toBe("2027-03-14T03:00:00-04:00")
			expect(Time.iso(Cron.next("15 30 2 * * *", sat, NY), NY)).toBe(
				"2027-03-14T03:00:15-04:00"
			)
		end)
		it("a time that happens twice fires twice", function()
			local f1 = Cron.next(
				"30 1 * * *",
				Time.make({ year = 2027, month = 11, day = 6, hour = 12 }, NY),
				NY
			)
			local f2 = Cron.next("30 1 * * *", f1, NY)
			expect(Time.iso(f1, NY)).toBe("2027-11-07T01:30:00-04:00")
			expect(Time.iso(f2, NY)).toBe("2027-11-07T01:30:00-05:00")
		end)
	end)

	describe("api.md", function()
		it("Time.TZDATA", function()
			expect(Time.TZDATA).toBe("2026f")
		end)
		it("Time.zone errors", function()
			local ok, err = pcall(Time.zone, "Mars/Base")
			expect({ ok, Time.isError(err), err.code, err.message }).toEqual({
				false,
				true,
				"zone",
				'Unknown time zone "Mars/Base"; use a name such as America/New_York, UTC or +05:30',
			})
		end)
		it("Time.isZone", function()
			expect({
				Time.isZone("america/new_york"),
				Time.isZone("+05:30"),
				Time.isZone("Mars/Base"),
			}).toEqual({ true, true, false })
		end)
		it("Time.zones", function()
			local names = Time.zones()
			expect(names).toHaveLength(598)
			expect(table.find(names, "America/New_York")).never.toBeNil()
		end)
		it("Time.offset", function()
			expect({ Time.offset(1815000000, "Europe/Berlin") }).toEqual({ 7200, true, "CEST" })
			expect({ Time.offset(1800000000, "Europe/Berlin") }).toEqual({ 3600, false, "CET" })
		end)
		it("Time.MIN and Time.MAX", function()
			expect(Time.MIN).toBe(-62135596800)
			expect(Time.MAX).toBe(253402300799)
		end)
		it("Time.parts", function()
			local p = Time.parts(1800000000, NY)
			local got = { p.year, p.month, p.day, p.hour, p.minute, p.weekday, p.abbreviation }
			expect(got).toEqual({
				2027,
				1,
				15,
				3,
				0,
				5,
				"EST",
			})
			local a = Time.parts(1825565400, NY)
			local b = Time.parts(1825569000, NY)
			expect({ a.hour, a.minute, a.fold, a.abbreviation }).toEqual({ 1, 30, 0, "EDT" })
			expect({ b.hour, b.minute, b.fold, b.abbreviation }).toEqual({ 1, 30, 1, "EST" })
		end)
		it("Time.make", function()
			expect(Time.make({ year = 2027, month = 11, day = 7, hour = 1, minute = 30 }, NY)).toBe(
				1825565400
			)
			expect(
				Time.make({ year = 2027, month = 11, day = 7, hour = 1, minute = 30, fold = 1 }, NY)
			).toBe(1825569000)
			expect(Time.make({ year = 2027, month = 3, day = 14, hour = 2, minute = 30 }, NY)).toBe(
				1805009400
			)
			local ok, err = pcall(Time.make, { year = 2027, month = 2, day = 29 })
			expect(ok).toBe(false)
			expect(tostring(err)).toBe("Day must be from 1 to 28")
		end)
		it("Time.add", function()
			local noon = Time.make({ year = 2027, month = 3, day = 13, hour = 12 }, NY)
			expect(Time.iso(Time.add(noon, { days = 1 }, NY), NY)).toBe("2027-03-14T12:00:00-04:00")
			expect(Time.iso(Time.add(noon, { hours = 24 }, NY), NY)).toBe(
				"2027-03-14T13:00:00-04:00"
			)
			expect(
				Time.iso(Time.add(Time.make({ year = 2028, month = 2, day = 29 }), { years = 1 }))
			).toBe("2029-02-28T00:00:00Z")
		end)
		it("Time.format", function()
			expect(Time.format(0)).toBe("1970-01-01 00:00:00")
			expect(Time.format(1800000000, "%j %w %y %P %%")).toBe("015 5 27 am %")
			expect(Time.format(1800000000, "%A %e %B %Y, %l:%M %p", "Asia/Tokyo")).toBe(
				"Friday 15 January 2027, 5:00 PM"
			)
		end)
		it("Time.iso", function()
			expect(Time.iso(1800000000.25, "UTC", 3)).toBe("2027-01-15T08:00:00.250Z")
			expect(Time.iso(1800000000, "Asia/Kolkata")).toBe("2027-01-15T13:30:00+05:30")
		end)
		it("Time.parse", function()
			expect({ Time.parse("2027-01-15T09:30:00+05:30") }).toEqual({ 1799985600, 19800 })
			local kolkata = { Time.parse("2027-01-15 09:30", "Asia/Kolkata") }
			expect(kolkata).toEqual({ 1799985600, 19800 })
			expect({ Time.parse("2027-W02-5") }).toEqual({ 1799971200, 0 })
			expect({ Time.parse("20270115T093015.25") }).toEqual({ 1800005415.25, 0 })
			local ok, err = pcall(Time.parse, "2027-01-15T09:30:00 +05:30")
			expect(ok).toBe(false)
			expect(tostring(err)).toBe('Not an ISO 8601 date: "2027-01-15T09:30:00 +05:30"')
		end)
		it("Cron.parse", function()
			expect(Cron.parse("*/15 9-17 * * MON-FRI").expression).toBe("*/15 9-17 * * MON-FRI")
			local ok, err = pcall(Cron.parse, "0 9 * *")
			expect(ok).toBe(false)
			expect(tostring(err)).toBe(
				'Bad cron expression "0 9 * *": use 5 fields: minute, hour, '
					.. "day of month, month and day of week, or 6 with second first"
			)
			expect(Cron.parse("*/10 * * * * *").seconds).toBe(true)
		end)
		it("Cron.check", function()
			expect({ Cron.check("0 25 * * *") }).toEqual({
				false,
				'Bad cron expression "0 25 * * *": Hour 25 is outside 0 to 23',
			})
		end)
		it("Cron.fromFields", function()
			expect(Cron.fromFields("0", "9", "", "", "MON")).toBe("0 9 * * MON")
			expect(Cron.fromFields("0", "9", "", "", "MON", "30")).toBe("30 0 9 * * MON")
			local ok, err = pcall(Cron.fromFields, "0", "9 10", "*", "*", "*")
			expect(ok).toBe(false)
			expect(tostring(err)).toBe('Hour holds a space: "9 10"')
		end)
		it("Cron.next", function()
			local sat = Time.make({ year = 2027, month = 3, day = 13, hour = 12 }, NY)
			expect(Time.iso(Cron.next("30 2 * * *", sat, NY), NY)).toBe("2027-03-14T03:00:00-04:00")
			expect(Time.iso(Cron.next("0 12 * * FRI#2", 1800000000))).toBe("2027-02-12T12:00:00Z")
			local ok, err = pcall(Cron.next, "0 0 30 2 *")
			expect(ok).toBe(false)
			expect(tostring(err)).toBe("The schedule never fires within 50 years")
			expect(raised(Cron.next, "0 0 29-31 * MON#1")).toBe(
				"The schedule never fires within 50 years"
			)
			expect(Time.iso(Cron.next("*/10 * * * * *", 1800000000))).toBe("2027-01-15T08:00:10Z")
		end)
		it("Cron.matches", function()
			expect({
				Cron.matches("0 9 * * MON", 1800000000),
				Cron.matches("* * * * *", 1800000000),
			}).toEqual({ false, true })
			expect(Cron.matches("*/10 * * * * *", 1800000005)).toBe(false)
		end)
		it("Cron.every", function()
			local job = Cron.every("*/5 * * * *", function() end, "Europe/London")
			expect(job.active).toBe(true)
			job.cancel()
			expect(job.active).toBe(false)
		end)
	end)
end
