-- Hand-written REGEXP cases with JavaScript-semantics expected results, from
-- server/tests/regex.luau, and the step budget's timings.
local R = require("@sql/server/tests/regex")()
if R.noRegex > 0 then
	return string.format(
		"skipped: %d of %d regex cases need the regex mod, which this world doesn't load",
		R.noRegex,
		R.total
	)
end
local db = R.db
local budget = R.budgetText
-- the budget fits the statement's time limit: time the failing statement with the API's
-- defaults and with a gate's 4 ms
budget ..= "\ndefault limits: " .. R.timed(nil) .. "\nmaxTime 4: " .. R.timed({ maxTime = 4 })
local t0 = os.clock()
local okw = db:try("SELECT count(*) FROM b WHERE s REGEXP 'a+!'")
budget ..= string.format(
	"\n400 rows of a cheap REGEXP: %s in %.2f ms",
	tostring(okw),
	(os.clock() - t0) * 1000
)
return string.format(
	"%d of %d regex cases pass\n%s\n%s",
	R.pass,
	R.total,
	table.concat(R.failed, "\n"),
	budget
)
