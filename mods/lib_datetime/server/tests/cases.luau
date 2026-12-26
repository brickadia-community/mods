--!nonstrict
-- Hand-written edge cases: New York's clock changes in 2027, invalid dates, ISO weeks,
-- ISO 8601 parse errors and the cron dialect's rules, with answers worked out by hand.

local Lib = require("../api")
local Time, Cron = Lib.Time, Lib.Cron

local NY = "America/New_York"
-- 2027-03-14 07:00 UTC: 02:00 EST becomes 03:00 EDT
local SPRING = 1805007600
-- 2027-11-07 06:00 UTC: 02:00 EDT becomes 01:00 EST
local FALL = 1825567200
-- 2027-01-15 08:00:00 UTC, a Friday
local FRI = 1800000000

-- the code of the error f(...) raises
local function code(f, ...): string
	local ok, err = pcall(f, ...)
	if ok then
		return "(no error)"
	end
	return if Time.isError(err) then err.code else tostring(err)
end

local function message(f, ...): string
	local ok, err = pcall(f, ...)
	if ok then
		return "(no error)"
	end
	return tostring(err)
end

-- the next n fire times after t, as ISO text in zone
local function fires(expr: string, t: number, n: number, zone: string?): { string }
	local out = {}
	for i = 1, n do
		t = Cron.next(expr, t, zone)
		out[i] = Time.iso(t, zone)
	end
	return out
end

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	describe("New York clock changes", function()
		it("the spring gap", function()
			local before, after = Time.parts(SPRING - 1, NY), Time.parts(SPRING, NY)
			local gotBefore =
				{ before.hour, before.minute, before.second, before.dst, before.abbreviation }
			expect(gotBefore).toEqual({
				1,
				59,
				59,
				false,
				"EST",
			})
			local gotAfter =
				{ after.hour, after.minute, after.second, after.dst, after.abbreviation }
			expect(gotAfter).toEqual({
				3,
				0,
				0,
				true,
				"EDT",
			})
			expect({ Time.offset(SPRING - 1, NY) }).toEqual({ -18000, false, "EST" })
			expect({ Time.offset(SPRING, NY) }).toEqual({ -14400, true, "EDT" })
		end)
		it("a skipped wall time reads with the offset from before", function()
			expect(Time.make({ year = 2027, month = 3, day = 14, hour = 2 }, NY)).toBe(SPRING)
			expect(Time.make({ year = 2027, month = 3, day = 14, hour = 3 }, NY)).toBe(SPRING)
			expect(Time.make({ year = 2027, month = 3, day = 14, hour = 1, minute = 59 }, NY)).toBe(
				SPRING - 60
			)
			expect(Time.parse("2027-03-14T02:30", NY)).toBe(SPRING + 1800)
		end)
		it("the fall fold", function()
			local before, first, second =
				Time.parts(FALL - 1, NY), Time.parts(FALL - 3600, NY), Time.parts(FALL, NY)
			local gotBefore =
				{ before.hour, before.minute, before.second, before.fold, before.abbreviation }
			expect(gotBefore).toEqual({
				1,
				59,
				59,
				0,
				"EDT",
			})
			expect({ first.hour, first.fold, first.abbreviation }).toEqual({ 1, 0, "EDT" })
			expect({ second.hour, second.fold, second.abbreviation, second.dst }).toEqual({
				1,
				1,
				"EST",
				false,
			})
			expect(Time.make({ year = 2027, month = 11, day = 7, hour = 1 }, NY)).toBe(FALL - 3600)
			expect(Time.make({ year = 2027, month = 11, day = 7, hour = 1, fold = 1 }, NY)).toBe(
				FALL
			)
			expect(Time.make({ year = 2027, month = 11, day = 7, hour = 2 }, NY)).toBe(FALL + 3600)
		end)
		it("days keep the wall time and hours don't", function()
			local noon = Time.make({ year = 2027, month = 11, day = 6, hour = 12 }, NY)
			expect(Time.iso(Time.add(noon, { days = 1 }, NY), NY)).toBe("2027-11-07T12:00:00-05:00")
			expect(Time.iso(Time.add(noon, { hours = 24 }, NY), NY)).toBe(
				"2027-11-07T11:00:00-05:00"
			)
			expect(Time.add(noon, { days = 1 }, NY) - noon).toBe(25 * 3600)
			local sat = Time.make({ year = 2027, month = 3, day = 13, hour = 12 }, NY)
			expect(Time.add(sat, { days = 1 }, NY) - sat).toBe(23 * 3600)
		end)
		it("cron across the gap", function()
			expect(Time.iso(Cron.next("*/15 * * * *", SPRING - 900, NY), NY)).toBe(
				"2027-03-14T03:00:00-04:00"
			)
			expect(fires("0 * * * *", SPRING - 3601, 3, NY)).toEqual({
				"2027-03-14T01:00:00-05:00",
				"2027-03-14T03:00:00-04:00",
				"2027-03-14T04:00:00-04:00",
			})
		end)
		it("cron across the fold", function()
			expect(fires("0 * * * *", FALL - 3601, 3, NY)).toEqual({
				"2027-11-07T01:00:00-04:00",
				"2027-11-07T01:00:00-05:00",
				"2027-11-07T02:00:00-05:00",
			})
			expect(fires("30 1 * * *", FALL - 7200, 3, NY)).toEqual({
				"2027-11-07T01:30:00-04:00",
				"2027-11-07T01:30:00-05:00",
				"2027-11-08T01:30:00-05:00",
			})
		end)
		it("cron across a skipped day", function()
			local began = os.clock()
			-- 2011-12-29T23:59:00 in Apia, which skipped the 30th
			expect(fires("* * * * *", 1325239140, 2, "Pacific/Apia")).toEqual({
				"2011-12-31T00:00:00+14:00",
				"2011-12-31T00:01:00+14:00",
			})
			expect(os.clock() - began < 0.05).toBe(true)
		end)
		it("cron with seconds across the gap", function()
			expect(fires("*/20 * * * * *", SPRING - 30, 4, NY)).toEqual({
				"2027-03-14T01:59:40-05:00",
				"2027-03-14T03:00:00-04:00",
				"2027-03-14T03:00:20-04:00",
				"2027-03-14T03:00:40-04:00",
			})
			-- a skipped time fires at the end of the gap, keeping its second
			expect(fires("15 30 2 * * *", SPRING - 3600, 2, NY)).toEqual({
				"2027-03-14T03:00:15-04:00",
				"2027-03-15T02:30:15-04:00",
			})
		end)
		it("cron with seconds across the fold", function()
			expect(fires("30 59 1 * * *", FALL - 7200, 3, NY)).toEqual({
				"2027-11-07T01:59:30-04:00",
				"2027-11-07T01:59:30-05:00",
				"2027-11-08T01:59:30-05:00",
			})
			expect(fires("* * * * * *", FALL - 2, 3, NY)).toEqual({
				"2027-11-07T01:59:59-04:00",
				"2027-11-07T01:00:00-05:00",
				"2027-11-07T01:00:01-05:00",
			})
		end)
	end)

	describe("invalid dates", function()
		it("a day past the month's end", function()
			expect(message(Time.make, { year = 2027, month = 4, day = 31 })).toBe(
				"Day must be from 1 to 30"
			)
			expect(code(Time.make, { year = 2027, month = 2, day = 29 })).toBe("range")
			expect(Time.make({ year = 2028, month = 2, day = 29 })).toBe(1835395200)
			expect(message(Time.parse, "2027-02-29")).toBe("Day must be from 1 to 28")
		end)
		it("parts out of range", function()
			expect(code(Time.make, { year = 2027, month = 13 })).toBe("range")
			expect(code(Time.make, { year = 2027, month = 0 })).toBe("range")
			expect(code(Time.make, { year = 10000 })).toBe("range")
			expect(code(Time.make, { year = 2027, hour = 24 })).toBe("range")
			expect(message(Time.make, { year = 2027, second = 60 })).toBe(
				"Second must be from 0 to 59"
			)
			expect(code(Time.make, { year = 2027, month = 1.5 })).toBe("type")
			expect(message(Time.make, { month = 3 })).toBe("Year is required")
			expect(code(Time.make, { year = 2027, second = "5" })).toBe("type")
		end)
		it("leap years and month lengths", function()
			expect({
				Time.isLeapYear(2028),
				Time.isLeapYear(2027),
				Time.isLeapYear(2100),
				Time.isLeapYear(2000),
			}).toEqual({ true, false, false, true })
			expect({
				Time.daysInMonth(2027, 2),
				Time.daysInMonth(2028, 2),
				Time.daysInMonth(2027, 4),
				Time.daysInMonth(2027, 12),
			}).toEqual({ 28, 29, 30, 31 })
			expect(code(Time.isLeapYear, nil)).toBe("type")
			expect(code(Time.daysInMonth, "2027", 2)).toBe("type")
		end)
		it("the ends of the range", function()
			expect(Time.iso(Time.MIN)).toBe("0001-01-01T00:00:00Z")
			expect(Time.iso(Time.MAX)).toBe("9999-12-31T23:59:59Z")
			expect(code(Time.parts, Time.MAX + 1)).toBe("range")
			expect(code(Time.parts, Time.MIN - 1)).toBe("range")
			expect(code(Time.add, Time.MAX, { days = 1 })).toBe("range")
			expect(code(Time.parts, "soon")).toBe("type")
		end)
	end)

	describe("ISO weeks", function()
		it("week 1 starts on the Monday on or before January 4", function()
			expect(Time.iso((Time.parse("2027-W01-1")))).toBe("2027-01-04T00:00:00Z")
			expect(Time.iso((Time.parse("2027-W01")))).toBe("2027-01-04T00:00:00Z")
			expect(Time.iso((Time.parse("2027-W02")))).toBe("2027-01-11T00:00:00Z")
			expect(Time.iso((Time.parse("2026-W01-1")))).toBe("2025-12-29T00:00:00Z")
		end)
		it("a year with 53 weeks", function()
			expect(Time.iso((Time.parse("2026-W53-5")))).toBe("2027-01-01T00:00:00Z")
			expect(Time.iso((Time.parse("2026W537")))).toBe("2027-01-03T00:00:00Z")
			expect(message(Time.parse, "2027-W53-1")).toBe("2027 has no week 53")
		end)
		it("weeks and weekdays out of range", function()
			expect(code(Time.parse, "2027-W00-1")).toBe("range")
			expect(code(Time.parse, "2027-W54")).toBe("range")
			expect(code(Time.parse, "2027-W02-8")).toBe("range")
			expect(code(Time.parse, "2027-W02-0")).toBe("range")
		end)
	end)

	describe("parse errors", function()
		it("text outside the forms", function()
			for _, text in
				{
					"",
					"2027",
					"2027-1-15",
					"2027-01-15T0930",
					"20270115T09:30",
					"2027-01-15X09:30",
					"2027-01-15T9:30",
					"2027-01-15T09:30:00 +05:30",
					"2027-01-15T09:30:00+5",
					" 2027-01-15",
					"2027-01-15T09:30:00Z ",
					"2027-01",
				}
			do
				expect(code(Time.parse, text)).toBe("syntax")
			end
		end)
		it("an hour of 24 and a second of 60", function()
			expect(message(Time.parse, "2027-01-15T24:00")).toBe("Hour must be from 0 to 23")
			expect(message(Time.parse, "2027-01-15T23:59:60")).toBe("Second must be from 0 to 59")
			expect(message(Time.parse, "2027-01-15T23:60")).toBe("Minute must be from 0 to 59")
		end)
		it("offsets, fractions and length", function()
			expect(code(Time.parse, "2027-01-15T09:30+24:00")).toBe("range")
			expect(code(Time.parse, "2027-01-15T09:30+05:60")).toBe("range")
			expect(message(Time.parse, "2027-01-15T09:30:00.1234567890")).toBe(
				"Fractions of a second have at most 9 digits"
			)
			expect(Time.parse("2027-01-15T09:30:00,5Z")).toBe(1800005400.5)
			expect(Time.parse("2027-01-15T09:30:00.123456789Z")).toBeCloseTo(1800005400.123456, 5)
			expect(message(Time.parse, "2027-01-15" .. string.rep(" ", 247))).toBe(
				"Text is longer than 256 bytes"
			)
			expect(code(Time.parse, 20270115)).toBe("type")
			expect(code(Time.parse, "0000-01-01")).toBe("range")
		end)
		it("fractions written back as they were read", function()
			for _, s in
				{
					"2027-01-15T09:30:00.123Z",
					"2027-01-15T09:30:00.000037Z",
					"2027-01-15T09:30:00.999999Z",
					"0001-01-01T00:00:00.001Z",
					"9999-12-31T23:59:59.999Z",
				}
			do
				local digits = #string.match(s, "%.(%d+)")
				expect(Time.iso(Time.parse(s), "UTC", digits)).toBe(s)
			end
			expect(Time.iso(1 - 2 ^ -53, "UTC", 3)).toBe("1970-01-01T00:00:00.999Z")
			expect(Time.iso(1800000000.0004, "UTC", 3)).toBe("2027-01-15T08:00:00.000Z")
			expect(Time.iso(-0.25, "UTC", 2)).toBe("1969-12-31T23:59:59.75Z")
		end)
		it("zones", function()
			expect(code(Time.parse, "2027-01-15", "Mars/Base")).toBe("zone")
			expect(code(Time.parts, 0, 5)).toBe("type")
			expect(message(Time.zone, string.rep("a", 65))).toBe(
				"Unknown time zone (names are at most 64 characters)"
			)
			expect({ Time.offset(FRI, "-0800") }).toEqual({ -28800, false, "-08:00" })
			expect({ Time.offset(FRI, "+09") }).toEqual({ 32400, false, "+09:00" })
			expect(Time.iso(FRI, "europe/berlin")).toBe("2027-01-15T09:00:00+01:00")
			expect(Time.iso(FRI, "")).toBe("2027-01-15T08:00:00Z")
		end)
	end)

	describe("cron dialect", function()
		it("a backward range wraps", function()
			expect(fires("0 22-2 * * *", FRI, 6)).toEqual({
				"2027-01-15T22:00:00Z",
				"2027-01-15T23:00:00Z",
				"2027-01-16T00:00:00Z",
				"2027-01-16T01:00:00Z",
				"2027-01-16T02:00:00Z",
				"2027-01-16T22:00:00Z",
			})
		end)
		it("steps", function()
			expect(fires("5/20 8 * * *", FRI, 4)).toEqual({
				"2027-01-15T08:05:00Z",
				"2027-01-15T08:25:00Z",
				"2027-01-15T08:45:00Z",
				"2027-01-16T08:05:00Z",
			})
			expect(fires("0-30/10 8 * * *", FRI, 4)).toEqual({
				"2027-01-15T08:10:00Z",
				"2027-01-15T08:20:00Z",
				"2027-01-15T08:30:00Z",
				"2027-01-16T08:00:00Z",
			})
		end)
		it("lists", function()
			expect(fires("0,30 8 * * *", FRI - 1, 3)).toEqual({
				"2027-01-15T08:00:00Z",
				"2027-01-15T08:30:00Z",
				"2027-01-16T08:00:00Z",
			})
			expect(fires("0 0 1-2,10 * *", FRI, 3)).toEqual({
				"2027-02-01T00:00:00Z",
				"2027-02-02T00:00:00Z",
				"2027-02-10T00:00:00Z",
			})
		end)
		it("7 is Sunday, and names ignore case", function()
			expect(Time.iso(Cron.next("0 0 * * 7", FRI))).toBe("2027-01-17T00:00:00Z")
			expect(Cron.next("0 0 * * 7", FRI)).toBe(Cron.next("0 0 * * SUN", FRI))
			expect(Cron.next("0 9 * * mon", FRI)).toBe(Cron.next("0 9 * * MON", FRI))
			expect(Cron.next("0 0 1 jun-aug *", FRI)).toBe(Cron.next("0 0 1 6-8 *", FRI))
			expect(Time.iso(Cron.next("0 0 * * MON-FRI", FRI))).toBe("2027-01-18T00:00:00Z")
		end)
		it("day of month or day of week", function()
			expect(fires("0 0 1 * MON", FRI, 4)).toEqual({
				"2027-01-18T00:00:00Z",
				"2027-01-25T00:00:00Z",
				"2027-02-01T00:00:00Z",
				"2027-02-08T00:00:00Z",
			})
			expect(fires("0 0 2 * FRI", FRI, 3)).toEqual({
				"2027-01-22T00:00:00Z",
				"2027-01-29T00:00:00Z",
				"2027-02-02T00:00:00Z",
			})
		end)
		it("L, W, # and ?", function()
			expect(Time.iso(Cron.next("0 0 L 2 *", FRI))).toBe("2027-02-28T00:00:00Z")
			local jan1 = Time.make({ year = 2028, month = 1, day = 1 })
			expect(Time.iso(Cron.next("0 0 l 2 *", jan1))).toBe("2028-02-29T00:00:00Z")
			-- 2027-05-15 is a Saturday: the nearest weekday is Friday the 14th
			expect(Time.iso(Cron.next("0 0 15W 5 *", FRI))).toBe("2027-05-14T00:00:00Z")
			-- 2027-08-15 is a Sunday: Monday the 16th
			expect(Time.iso(Cron.next("0 0 15W 8 *", FRI))).toBe("2027-08-16T00:00:00Z")
			expect(Time.iso(Cron.next("0 0 * * L5", FRI))).toBe("2027-01-29T00:00:00Z")
			expect(Time.iso(Cron.next("0 0 * * MON#1", FRI))).toBe("2027-02-01T00:00:00Z")
			expect(Cron.next("0 0 ? * MON", FRI)).toBe(Cron.next("0 0 * * MON", FRI))
		end)
		it("seconds", function()
			expect(fires("*/10 * * * * *", FRI, 3)).toEqual({
				"2027-01-15T08:00:10Z",
				"2027-01-15T08:00:20Z",
				"2027-01-15T08:00:30Z",
			})
			expect(fires("50-5/5 0 8 * * *", FRI, 4)).toEqual({
				"2027-01-15T08:00:05Z",
				"2027-01-15T08:00:50Z",
				"2027-01-15T08:00:55Z",
				"2027-01-16T08:00:00Z",
			})
			expect(fires("30 0 9 * * MON", FRI, 2)).toEqual({
				"2027-01-18T09:00:30Z",
				"2027-01-25T09:00:30Z",
			})
			expect(fires("0 * * * * *", FRI, 3)).toEqual(fires("* * * * *", FRI, 3))
			expect(Cron.parse("*/10 * * * * *").seconds).toBe(true)
			expect(Cron.parse("@hourly").seconds).toBe(false)
			expect(Cron.next("0,30 * * * * *", FRI)).toBe(FRI + 30)
		end)
		it("matches", function()
			expect(Cron.matches("0 8 15 1 FRI", FRI)).toBe(true)
			expect(Cron.matches("0 8 15 1 FRI", FRI + 59)).toBe(true)
			expect(Cron.matches("0 8 15 1 FRI", FRI + 60)).toBe(false)
			expect(Cron.matches("0 3 * * *", FRI, NY)).toBe(true)
			expect(Cron.matches("0 3 * * *", FRI)).toBe(false)
			expect(Cron.matches("*/10 * * * * *", FRI + 10)).toBe(true)
			expect(Cron.matches("*/10 * * * * *", FRI + 11)).toBe(false)
			expect(Cron.matches("0 0 8 * * *", FRI + 1)).toBe(false)
			expect(Cron.matches("bad", FRI)).toBe(false)
			expect(code(Cron.matches, "* * * * *", nil)).toBe("type")
			expect(code(Cron.matches, "* * * * *", tostring(FRI))).toBe("type")
		end)
		it("a day of month with W, or a day of week with # or L, must match both", function()
			expect(fires("0 0 1-7 * MON#1", FRI, 2)).toEqual({
				"2027-02-01T00:00:00Z",
				"2027-03-01T00:00:00Z",
			})
			expect(fires("0 0 15W * MON", FRI, 2)).toEqual({
				"2027-02-15T00:00:00Z",
				"2027-03-15T00:00:00Z",
			})
			expect(fires("0 0 1 * MON", FRI, 2)).toEqual({
				"2027-01-18T00:00:00Z",
				"2027-01-25T00:00:00Z",
			})
		end)
		it("the next fire is later than After", function()
			expect(Cron.next("0 8 * * *", FRI)).toBe(FRI + 86400)
			expect(Cron.next("0 8 * * *", FRI - 1)).toBe(FRI)
			expect(Cron.next("* * * * *", FRI + 0.5)).toBe(FRI + 60)
			expect(Cron.next("* * * * * *", FRI + 0.5)).toBe(FRI + 1)
			expect(Cron.next("* * * * * *", FRI)).toBe(FRI + 1)
		end)
		it("bad expressions", function()
			for _, e in
				{
					"0 9 * *",
					"0 0 9 * * * 2027",
					"* * * * * * * *",
					"60 * * * * *",
					"L * * * * *",
					"? * * * * *",
					"60 * * * *",
					"* 24 * * *",
					"* * 0 * *",
					"* * 32 * *",
					"* * * 13 *",
					"* * * * 8",
					"* * * * FOO",
					"*/0 * * * *",
					"1-x * * * *",
					"@reboot",
					"",
				}
			do
				expect(code(Cron.parse, e)).toBe("syntax")
				expect((Cron.check(e))).toBe(false)
			end
			expect(code(Cron.parse, string.rep("1,", 128) .. "1 * * * *")).toBe("limit")
			expect(code(Cron.parse, 5)).toBe("type")
			expect(message(Cron.parse, "0 0 9 * * MON 2027")).toBe(
				'Bad cron expression "0 0 9 * * MON 2027": a year field is '
					.. "not supported; use 5 fields, or 6 with second first"
			)
			expect(message(Cron.parse, "61 * * * * *")).toBe(
				'Bad cron expression "61 * * * * *": Second 61 is outside 0 to 59'
			)
		end)
		it("the fields", function()
			expect(Cron.fromFields(nil, nil, nil, nil, nil)).toBe("* * * * *")
			expect(Cron.fromFields("*/5", "9-17", "L", "JAN", "MON-FRI")).toBe(
				"*/5 9-17 L JAN MON-FRI"
			)
			expect(code(Cron.fromFields, string.rep("1", 257))).toBe("limit")
			expect(message(Cron.fromFields, string.rep("1,", 64), string.rep("2,", 64), "1")).toBe(
				"The five fields together are longer than 256 bytes"
			)
			expect(Cron.fromFields("0", "9", "", "", "MON", "30")).toBe("30 0 9 * * MON")
			expect(Cron.fromFields("0", "9", "", "", "MON", "*/10")).toBe("*/10 0 9 * * MON")
			for _, sec in { "0", "", " 0 " } do
				expect(Cron.fromFields("0", "9", "", "", "MON", sec)).toBe("0 9 * * MON")
			end
			expect(message(Cron.fromFields, "*", "*", "*", "*", "*", "1 2")).toBe(
				'Second holds a space: "1 2"'
			)
			expect(code(Cron.fromFields, "*", "*", "*", "*", "*", 5)).toBe("type")
			expect(
				message(
					Cron.fromFields,
					string.rep("1,", 64),
					string.rep("2,", 60),
					"1",
					"*",
					"*",
					"5"
				)
			).toBe("The six fields together are longer than 256 bytes")
		end)
		it("schedules that never fire", function()
			expect(code(Cron.next, "0 0 31 4 *", FRI)).toBe("nomatch")
			expect(code(Cron.next, "0 0 30 2 *", FRI)).toBe("nomatch")
			expect(Time.iso(Cron.next("0 0 29 2 *", FRI))).toBe("2028-02-29T00:00:00Z")
			expect(code(Cron.next, "* * * * *", Time.MAX)).toBe("nomatch")
		end)
	end)
end
