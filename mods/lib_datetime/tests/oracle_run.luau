--!nonstrict
-- Checks one batch of tests/oracle.py cases against the Time and Cron modules, through
-- server/tests/oracle.luau. The batch comes in DATA, a string put in front of this file; the
-- result is a summary line, the refusal categories and the first differences. To run it,
-- bundle it with the server modules (the game doesn't load tests/), as docs/api.md#tests
-- describes.

local Oracle = require("../server/tests/oracle")

local pass, fail, refusedAsExpected = 0, 0, 0
local notes = {}
local categories: { [string]: number } = {}

for line in string.gmatch(DATA, "[^\n]+") do
	local ok, got, _, why = Oracle.check(line)
	if why then
		categories[why] = (categories[why] or 0) + 1
	end
	if ok then
		pass += 1
		if got == "ERR" then
			refusedAsExpected += 1
		end
	else
		fail += 1
		if #notes < 12 then
			table.insert(notes, "DIFF " .. line .. "\n  got " .. got)
		end
	end
end

local cats = {}
for k, v in categories do
	table.insert(cats, k .. "=" .. v)
end
table.sort(cats)
return string.format("pass %d fail %d (refused as expected %d)\n", pass, fail, refusedAsExpected)
	.. (if #cats > 0 then "categories: " .. table.concat(cats, "; ") .. "\n" else "")
	.. table.concat(notes, "\n")
