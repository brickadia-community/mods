# Lua API

Other mods require the API as `@lib_datetime/server/api` (see
[Use it from your mod](README.md#use-it-from-your-mod)); scripts inside lib_datetime
require `server/time.luau` and `server/cron.luau`. Both get the same tables.

```luau
local Lib = require("@lib_datetime/server/api")
local Time, Cron = Lib.Time, Lib.Cron
print(Time.TZDATA)   --> 2026f
```

Times are Unix times: seconds since 1970-01-01 00:00:00 UTC, as `os.time()` gives them
(see [Unix time](README.md#unix-time)). Functions that take a time also take the game's
`integer` type, and a time may have a fraction. Every `zone` argument takes what the gates'
**Zone** input takes (see [Gates](README.md#gates)) and defaults to UTC when it is
`nil` or `""`.

## Zones

### `Time.zone(name)`

Finds a zone: an IANA name, matched exactly and then ignoring case; `"UTC"` or `""` for
UTC; or a fixed offset such as `"+05:30"`, `"-0800"`, or `"+09"`. Returns an internal zone
object that the other functions cache, so most code passes the name instead. Raises a
`zone` error for an unknown name and a `type` error for a value that is not a string.

```luau
local ok, err = pcall(Time.zone, "Mars/Base")
print(ok, Time.isError(err), err.code, err.message)
--> false  true  zone  Unknown time zone "Mars/Base"; use a name such as America/New_York, UTC or +05:30
```

### `Time.isZone(name)`

Whether `Time.zone(name)` would work.

```luau
print(Time.isZone("america/new_york"), Time.isZone("+05:30"), Time.isZone("Mars/Base"))
--> true  true  false
```

### `Time.zones()`

A sorted list of every IANA zone name in the table (598 for tzdata 2026f, links
included).

### `Time.offset(t, zone)`

The UTC offset in seconds at time `t` in `zone`, whether daylight saving time is in
effect, and the zone's abbreviation.

```luau
print(Time.offset(1815000000, "Europe/Berlin"))   --> 7200  true  CEST
print(Time.offset(1800000000, "Europe/Berlin"))   --> 3600  false  CET
```

### `Time.clearCache()`

Drops the decoded zones and their lookups; they are decoded again when next used.
Decoding every zone takes about 19 ms in all, so this is rarely needed.

### `Time.TZDATA`, `Time.MIN`, `Time.MAX`

The tzdata release the zone table was built from (`"2026f"`), and the first and last
times the API takes: `-62135596800` (0001-01-01 00:00:00 UTC) and `253402300799`
(9999-12-31 23:59:59 UTC).

## Dates

### `Time.parts(t, zone)`

Splits time `t` (rounded down to a whole second) into a table of calendar parts in
`zone`:

| Field | Value |
|---|---|
| `year`, `month`, `day` | the date; month 1 to 12, day 1 to 31 |
| `hour`, `minute`, `second` | the wall clock; 0 to 23, 0 to 59, 0 to 59 |
| `weekday` | 0 (Sunday) to 6 (Saturday) |
| `yearDay` | 1 to 366 |
| `offset` | seconds ahead of UTC |
| `dst` | whether daylight saving time is in effect |
| `abbreviation` | such as `EST`, or the offset for a fixed offset zone, such as `+05:30` |
| `fold` | 1 for the second of two times with the same wall clock (clocks went back), else 0 |
| `zone` | the zone's name |

Raises a `range` error outside years 1 to 9999 and a `type` error for a `t` that is not a
number.

```luau
local p = Time.parts(1800000000, "America/New_York")
print(p.year, p.month, p.day, p.hour, p.minute, p.weekday, p.abbreviation)
--> 2027  1  15  3  0  5  EST
local a = Time.parts(1825565400, "America/New_York")
local b = Time.parts(1825569000, "America/New_York")
print(a.hour, a.minute, a.fold, a.abbreviation)   --> 1  30  0  EDT
print(b.hour, b.minute, b.fold, b.abbreviation)   --> 1  30  1  EST
```

### `Time.make(parts, zone)`

Builds a time from a table of calendar parts read as a wall clock in `zone`. `year` is
required; `month` and `day` default to 1 and `hour`, `minute`, and `second` to 0. `second`
may have a fraction. `fold = 1` picks the second of two times with the same wall clock; a
wall time that clocks skip over is read with the offset from before the change. Raises a
`range` error for a part out of range and a `type` error for a part that is not a whole
number.

```luau
print(Time.make({ year = 2027, month = 11, day = 7, hour = 1, minute = 30 }, "America/New_York"))
--> 1825565400
print(Time.make({ year = 2027, month = 11, day = 7, hour = 1, minute = 30, fold = 1 }, "America/New_York"))
--> 1825569000
print(Time.make({ year = 2027, month = 3, day = 14, hour = 2, minute = 30 }, "America/New_York"))
--> 1805009400  (03:30 EDT: 02:30 never happened that day)
print(pcall(Time.make, { year = 2027, month = 2, day = 29 }))
--> false  Day must be from 1 to 28
```

### `Time.add(t, delta, zone)`

Adds a table of `years`, `months`, `days`, `hours`, `minutes`, and `seconds` (each
optional, each may be negative) to time `t`. Years, months, and days move `t`'s wall clock
date in `zone`, in that order; the day becomes the month's last day when the new month is
shorter, and the wall time is kept. Hours, minutes, and seconds are then added as elapsed
time, so they cross a clock change by the clock's real length. Adding nothing returns `t`.
Raises a `range` error when the result is outside years 1 to 9999.

```luau
local ny = "America/New_York"
local noon = Time.make({ year = 2027, month = 3, day = 13, hour = 12 }, ny)
print(Time.iso(Time.add(noon, { days = 1 }, ny), ny))    --> 2027-03-14T12:00:00-04:00
print(Time.iso(Time.add(noon, { hours = 24 }, ny), ny))  --> 2027-03-14T13:00:00-04:00
print(Time.iso(Time.add(Time.make({ year = 2028, month = 2, day = 29 }), { years = 1 })))
--> 2029-02-28T00:00:00Z
```

### `Time.isLeapYear(year)`, `Time.daysInMonth(year, month)`

Whether `year` is a leap year, and the number of days in a month (28 to 31). Both raise a
`type` error for a year that is not a number.

## Text

### `Time.format(t, format, zone)`

Writes time `t` as text in `zone`, with the placeholders of the base Format Date gate (see
[Format Date in Zone](README.md#format-date-in-zone)). `format` defaults to
`"%Y-%m-%d %H:%M:%S"` and is at most 4,096 bytes (a `limit` error past that).

```luau
print(Time.format(0))                                       --> 1970-01-01 00:00:00
print(Time.format(1800000000, "%j %w %y %P %%"))            --> 015 5 27 am %
print(Time.format(1800000000, "%A %e %B %Y, %l:%M %p", "Asia/Tokyo"))
--> Friday 15 January 2027, 5:00 PM
```

### `Time.iso(t, zone, digits)`

Writes time `t` as ISO 8601 in `zone`: with `Z` in UTC, else with the zone's offset.
`digits` (0 to 6, default 0) adds that many digits of the fraction of a second, cut and
not rounded. A fraction `Time.parse` read is written back as it was, to as many digits as
a number holds there: all 6 from year 1698 to 2242, and 4 in any year.

```luau
print(Time.iso(1800000000.25, "UTC", 3))      --> 2027-01-15T08:00:00.250Z
print(Time.iso(1800000000, "Asia/Kolkata"))   --> 2027-01-15T13:30:00+05:30
```

### `Time.parse(text, zone)`

Reads ISO 8601 text (the forms are listed under
[Parse Date](README.md#parse-date)) and returns the time, with any fraction kept to the
microsecond, and the offset that applied. Text without an offset is read in `zone`, as
`Time.make` reads a wall time. Ordinal dates (`2027-015`) and reduced dates (`2027-01`)
are not read; Python's `fromisoformat` reads neither. Raises a `syntax` error for text
that is not one of the forms, a `range` error for a part out of range, and a `limit` error
for text longer than 256 bytes.

```luau
print(Time.parse("2027-01-15T09:30:00+05:30"))      --> 1799985600  19800
print(Time.parse("2027-01-15 09:30", "Asia/Kolkata"))  --> 1799985600  19800
print(Time.parse("2027-W02-5"))                     --> 1799971200  0
print(Time.parse("20270115T093015.25"))             --> 1800005415.25  0
print(pcall(Time.parse, "2027-01-15T09:30:00 +05:30"))
--> false  Not an ISO 8601 date: "2027-01-15T09:30:00 +05:30"
```

## Cron

The dialect is described under [Cron schedules](README.md#cron-schedules). Functions
that take a schedule take either an expression or a schedule from `Cron.parse`.

### `Cron.parse(expression)`

Parses a cron expression of five fields, or six with the second first, into a schedule,
or raises a `syntax` error that says what is wrong (a `limit` error past 256 bytes). Up to
512 parsed expressions are cached. `schedule.expression` holds the text, and
`schedule.seconds` is `true` for six fields.

```luau
print(Cron.parse("*/15 9-17 * * MON-FRI").expression)   --> */15 9-17 * * MON-FRI
print(Cron.parse("*/10 * * * * *").seconds)              --> true
print(pcall(Cron.parse, "0 9 * *"))
--> false  Bad cron expression "0 9 * *": use 5 fields: minute, hour, day of month, month and day of week, or 6 with second first
```

### `Cron.check(expression)`

`true` for a valid expression, else `false` and the reason.

```luau
print(Cron.check("0 25 * * *"))   --> false  Bad cron expression "0 25 * * *": Hour 25 is outside 0 to 23
```

### `Cron.fromFields(minute, hour, dayOfMonth, month, dayOfWeek, second)`

Joins the field texts into one expression, as the Fields gates do. An empty or `nil` field
is `*`, except `second`: when it is `nil`, empty, or `0`, the expression keeps five fields
(which fire at second 0), and any other second goes in front. A field holding a space
raises a `syntax` error, and one longer than 256 bytes a `limit` error, as does a joined
expression longer than 256 bytes.

```luau
print(Cron.fromFields("0", "9", "", "", "MON"))           --> 0 9 * * MON
print(Cron.fromFields("0", "9", "", "", "MON", "30"))     --> 30 0 9 * * MON
print(pcall(Cron.fromFields, "0", "9 10", "*", "*", "*"))   --> false  Hour holds a space: "9 10"
```

### `Cron.next(schedule, after, zone)`

The first time later than `after` (default `os.time()`) at which the schedule fires in
`zone`, as a whole-second Unix time. Raises a `nomatch` error when nothing fires within
50 years (at once for a schedule whose days can never match, such as `0 0 30 2 *` or
`0 0 29-31 * MON#1`), and a `limit` error for the rare schedule that takes too long to
search.

```luau
local ny = "America/New_York"
local sat = Time.make({ year = 2027, month = 3, day = 13, hour = 12 }, ny)
print(Time.iso(Cron.next("30 2 * * *", sat, ny), ny))   --> 2027-03-14T03:00:00-04:00
print(Time.iso(Cron.next("0 12 * * FRI#2", 1800000000))) --> 2027-02-12T12:00:00Z
print(Time.iso(Cron.next("*/10 * * * * *", 1800000000))) --> 2027-01-15T08:00:10Z
print(pcall(Cron.next, "0 0 30 2 *"))   --> false  The schedule never fires within 50 years
```

### `Cron.matches(schedule, t, zone)`

Whether the schedule fires in the minute that holds time `t`, in `zone`, or in the
second that holds it for a schedule with seconds. `false` for a bad expression; a `type`
error for a `t` that is not a number.

```luau
print(Cron.matches("0 9 * * MON", 1800000000), Cron.matches("* * * * *", 1800000000))
--> false  true
print(Cron.matches("*/10 * * * * *", 1800000005))   --> false
```

### `Cron.every(schedule, fn, zone)`

Calls `fn(t)` at each time `t` the schedule fires, from now on, and returns a handle whose
`cancel()` stops it. The calls run in a task of their own; an error in `fn` is printed and
the schedule goes on. The task belongs to your script, so a content reload that changes
only lib_datetime leaves it running.

`job.active` is `true` while the schedule runs. It turns `false` after `cancel()`, and
when the schedule has no next time (such as `"0 0 30 2 *"`, or a time past year 9999):
then the error is printed once and `fn` is never called again. A bad expression, zone, or
callback still raises at once.

```luau
local job = Cron.every("*/5 * * * *", function(t)
    print("five minutes", Time.iso(t))
end, "Europe/London")
print(job.active)   --> true
job.cancel()
print(job.active)   --> false
```

## Errors

Functions raise error tables with `error`, so `pcall` returns them as the second value.
Each has a `code` and a `message`, and `tostring` gives the message.

| Code | Raised for |
|---|---|
| `zone` | an unknown zone name |
| `range` | a time, part, or result outside its range, such as a day past the month's end |
| `syntax` | text that is not ISO 8601, or a bad cron expression |
| `limit` | text past its length limit, or a cron search that takes too long |
| `nomatch` | a schedule that never fires within 50 years |
| `type` | an argument of the wrong type |

### `Time.isError(value)`

Whether `value` is one of these error tables.
