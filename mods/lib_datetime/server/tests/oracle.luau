--!nonstrict
-- Checks cases from tests/oracle.py, with the answers of Python's zoneinfo, datetime and
-- croniter. A case is a line of tab-separated fields, text fields %XX-escaped:
--   i  zone  unix time          year,month,day,hour,minute,second,fold,weekday,yearDay,
--                               offset,dst,abbreviation,iso
--   w  zone  y,m,d,h,mi,s,fold  unix time
--   a  zone  t,months,days      unix time
--   p  zone  text               seconds,microseconds,offset  [why Python refuses it]
--   c  zone  expression  after  next  [why lib_datetime refuses what croniter takes]
-- with ERR as the answer when the call fails. oracle_data.luau holds a sample that ships
-- with the mod; tests/oracle_run.luau runs whole corpora.

local Time = require("../time")
local Cron = require("../cron")

local Oracle = {}

local function dec(s: string): string
	return (
		string.gsub(s, "%%(%x%x)", function(h)
			return string.char(tonumber(h, 16) :: number)
		end)
	)
end

local function nums(s: string): { number }
	local out = {}
	for v in string.gmatch(s, "[^,]+") do
		table.insert(out, tonumber(v) :: number)
	end
	return out
end

-- Runs one case. Returns whether it agrees, what lib_datetime gave, what the oracle gave,
-- and, for ISO text both refuse, why Python refuses it.
function Oracle.check(line: string): (boolean, string, string, string?)
	local f = string.split(line, "\t")
	local kind, zone, expected = f[1], dec(f[2]), f[4]
	local got, why
	if kind == "i" then
		local ok, p = pcall(Time.parts, tonumber(f[3]), zone)
		if ok then
			local iso = Time.iso(tonumber(f[3]) :: number, zone)
			got = table.concat({
				p.year,
				p.month,
				p.day,
				p.hour,
				p.minute,
				p.second,
				p.fold,
				p.weekday,
				p.yearDay,
				p.offset,
				if p.dst then 1 else 0,
			}, ",") .. "," .. p.abbreviation .. "," .. iso
			if expected ~= "ERR" then
				local e = string.split(expected, ",")
				e[12], e[13] = dec(e[12]), dec(e[13])
				expected = table.concat(e, ",")
			end
		else
			got = "ERR"
		end
	elseif kind == "w" then
		local v = nums(f[3])
		local ok, t = pcall(Time.make, {
			year = v[1],
			month = v[2],
			day = v[3],
			hour = v[4],
			minute = v[5],
			second = v[6],
			fold = v[7],
		}, zone)
		got = if ok then tostring(t) else "ERR"
	elseif kind == "a" then
		local v = nums(f[3])
		local ok, t = pcall(Time.add, v[1], { months = v[2], days = v[3] }, zone)
		got = if ok then tostring(t) else "ERR"
	elseif kind == "p" then
		local ok, t, micro, off = pcall(Time._parse, dec(f[3]), zone)
		got = if ok then string.format("%d,%d,%d", t, micro, off) else "ERR"
		if f[5] and got == "ERR" then
			why = dec(f[5])
		end
	elseif kind == "c" then
		expected = f[5]
		local ok, t = pcall(Cron.next, dec(f[3]), tonumber(f[4]), zone)
		got = if ok then tostring(t) else "ERR"
		if f[6] and got == "ERR" then
			why = dec(f[6])
		end
	else
		got = "unknown case kind " .. tostring(kind)
	end
	return got == expected, got, expected, why
end

local NAMES = { i = "zones", w = "wall times", a = "additions", p = "ISO 8601", c = "cron" }

-- The sample in oracle_data.luau: one check per case, under the kind's name.
function Oracle.suite(T)
	local data = require("./oracle_data")
	T.describe("oracle sample", function()
		for line in string.gmatch(data, "[^\n]+") do
			local ok, got, expected = Oracle.check(line)
			local name = NAMES[string.sub(line, 1, 1)] or "?"
			T.check(
				name .. ": " .. string.gsub(line, "\t", " "),
				ok,
				"got " .. got .. ", want " .. tostring(expected)
			)
		end
	end)
end

return Oracle
