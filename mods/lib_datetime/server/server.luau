--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- zones.luau: IANA tz database (public domain): https://www.iana.org/time-zones, read from
--   Python's tzdata package (Apache-2.0): https://github.com/python/tzdata; LICENSES/tzdata.txt
-- time.luau: CPython's zoneinfo (PSF-2.0): https://github.com/python/cpython;
--   LICENSES/CPython.txt
-- time.luau's daysFromCivil and civilFromDays: Howard Hinnant's date algorithms (public
--   domain): https://howardhinnant.github.io/date_algorithms.html
-- cron.luau: croniter (MIT): https://github.com/pallets-eco/croniter; LICENSES/croniter.txt

local Helpers = require("@lib_helpers/server/api")
local Gates = require("./gates")
local Triggers = require("./triggers")

Gates.start(Helpers)
Triggers.start(Helpers)

Helpers.addTests("lib_datetime", function()
	return require("./tests")
end)
