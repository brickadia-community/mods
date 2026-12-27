# Date Time Library

Share code: `430-u8z-31z`.
View [In-Game](steam://run/2199420//?galleryMod=430-u8z-31z) or in the [Gallery](https://brickadia.com/gallery/430-u8z-31z).

Date Time Library adds dates, time zones, and cron schedules to gates and server Luau. It
has ten gates in the **Time - Dates** and **Time - Cron** categories, and a Lua API for
other mods. They cover calendar parts of a Unix time in any zone, building a time from a
date, ISO 8601 parsing and output, calendar math that clamps the day to the month's end,
every IANA time zone with its daylight saving rules, and cron schedules, with a trigger
gate that fires on each match.

The zone table is compiled from IANA tzdata 2026f and ships with the mod (141 KB, all 598
zone names). Zone, date, and cron results agree with Python's `zoneinfo` and `datetime` and
with `croniter`.

The [Lua API](api.md) page lists every function and its errors, for scripts and other mods.

## Quick start

To run something at 09:00 every Monday, New York time:

1. Place a **Cron Trigger** gate.
2. Leave its **Expression** at `0 9 * * MON`, and set **Zone** to `America/New_York`.
3. Wire **Exec Out** to whatever should run. It pulses once at 09:00 every Monday, and
   **Next** shows the Unix time of the next pulse.

The same schedule with one input per field is **Cron Trigger From Fields**: set
**Minute** to `0`, **Hour** to `9`, and **Day Of Week** to `MON`, and leave **Second** at
`0` and the rest at `*`.

To run something every 10 seconds instead, set **Expression** to `*/10 * * * * *`: a sixth
field in front is the second.

To show the date and time in a zone:

1. Place a **Get Current Date Time** gate and set **Zone** to `Europe/Berlin`.
2. Pulse **Exec** (from a Clock, for example). After **Exec Out**, **Year**, **Month**,
   **Day**, **Hour**, **Minute**, **Second**, and **Weekday** hold Berlin's wall clock.
3. To show it as text, wire **Unix Time** into **Format Date in Zone**, set its **Zone**
   to `Europe/Berlin` and its **Format** to `%A %e %B, %H:%M`, and pulse it. **Text** is
   then, for example, `Friday 15 January, 09:00`.

If a zone name or schedule is wrong, **Failed** turns on and **Error** says why, for
example `Unknown time zone "Mars/Base"; use a name such as America/New_York, UTC or +05:30`.

## Use it from your mod

Add lib_datetime to your `bundle.json` dependencies, so the game loads it before your mod:

```json
{ "modId": "lib_datetime", "version": ">=0.2.0", "type": "Required", "order": "After" }
```

Require its API once, at the top of your `server/server.luau` (see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)):

```luau
local Lib = require("@lib_datetime/server/api")
local Time, Cron = Lib.Time, Lib.Cron

local p = Time.parts(1800000000, "America/New_York")
print(p.year, p.month, p.day, p.hour, p.minute, p.weekday, p.abbreviation)
--> 2027  1  15  3  0  5  EST
print(Time.iso(1800000000, "Europe/Berlin"))                       --> 2027-01-15T09:00:00+01:00
print(Time.format(1800000000, "%A %e %B %Y, %l:%M %p", "Asia/Tokyo"))
--> Friday 15 January 2027, 5:00 PM
print(Time.parse("2027-01-15T09:30:00+05:30"))                     --> 1799985600  19800
local jan31 = Time.make({ year = 2027, month = 1, day = 31, hour = 9 }, "Europe/London")
print(Time.iso(Time.add(jan31, { months = 1 }, "Europe/London"), "Europe/London"))
--> 2027-02-28T09:00:00+00:00
print(Time.iso(Cron.next("0 9 * * MON", 1800000000, "Asia/Tokyo"), "Asia/Tokyo"))
--> 2027-01-18T09:00:00+09:00
print(Cron.check("0 25 * * *"))  --> false  Bad cron expression "0 25 * * *": Hour 25 is outside 0 to 23

local job = Cron.every("*/5 * * * *", function(t)
    print("five minutes", Time.iso(t))
end)
-- job.cancel() stops it
```

Functions raise error tables with a `code` and a `message`; see
[Errors](api.md#errors).

## Unix time

Every gate and function counts time in **Unix time**: whole seconds since
1970-01-01 00:00:00 UTC, without leap seconds. The base **Get Unix Epoch** gate and
server Luau's `os.time()` both give the current time this way: both are UTC and whole
seconds, and they agree. There is no local time in Unix time; a zone only matters when a
time is turned into a date and back.

Dates run from year 1 to year 9999 in the proleptic Gregorian calendar (the one in use
today, extended backward). Times outside that range fail with an error.

## How the gates run

- Every gate except the two Cron Trigger gates runs when **Exec** is pulsed. It sets its
  outputs and then pulses **Exec Out**, in the same tick.
- **Exec Out** pulses after every run, whether it worked or not. **Failed** is true when
  the run failed and false when it worked. When a run fails, every output goes back to its
  default and **Error** says why; **Error** is empty when the run worked.
- The two **Cron Trigger** gates have no **Exec**. They pulse **Exec Out** once each time
  their schedule fires while **Enabled** is on, set **Next** to the time of the next pulse,
  and set **Failed** and **Error** when the schedule or zone is wrong. They read their
  inputs again within a second of a change; a new schedule counts from the time of the
  change.
- All Time gates share 2 ms of work per tick. A gate past it waits for the next tick, then
  runs and pulses **Exec Out**. A Date Parts run takes about 0.002 ms of Lua time and a
  Cron Next about 0.003 to 0.013 ms, so this only matters for hundreds of runs in one tick.

## Gates

| Gate | Category | Inputs | Outputs |
|---|---|---|---|
| Get Current Date Time | Time - Dates | Zone | Unix Time, Year, Month, Day, Hour, Minute, Second, Weekday, Error |
| Date Parts | Time - Dates | Unix Time, Zone | Year, Month, Day, Hour, Minute, Second, Weekday, Day Of Year, Offset, Daylight Saving, Abbreviation, Error |
| Make Time | Time - Dates | Year, Month, Day, Hour, Minute, Second, Zone, Later | Unix Time, Error |
| Parse Date | Time - Dates | Text, Zone | Unix Time, Offset, Error |
| Format Date in Zone | Time - Dates | Unix Time, Format, Zone | Text, Error |
| Add To Date | Time - Dates | Unix Time, Months, Days, Zone | Result, Error |
| Cron Next | Time - Cron | Expression, After, Zone | Next, Error |
| Cron Next From Fields | Time - Cron | Second, Minute, Hour, Day Of Month, Month, Day Of Week, After, Zone | Next, Error |
| Cron Trigger | Time - Cron | Expression, Zone, Enabled | Next, Error |
| Cron Trigger From Fields | Time - Cron | Second, Minute, Hour, Day Of Month, Month, Day Of Week, Zone, Enabled | Next, Error |

Every gate also has **Exec Out** and **Failed** out, and every gate but the two triggers
has **Exec** in, as described in [How the gates run](#how-the-gates-run).

Every **Zone** input takes an IANA zone name such as `America/New_York`,
`Europe/Berlin` or `Asia/Kolkata`, `UTC`, or a fixed offset such as `+05:30`, `-0800`, or
`+09`. Names are matched exactly first, then ignoring case. **Zone** defaults to `UTC`,
and empty means UTC.

### Get Current Date Time

Outputs the current time as a **Unix Time** and as calendar parts in **Zone**. **Weekday**
is 0 for Sunday to 6 for Saturday. **Unix Time** is the same as the base Get Unix Epoch
gate's output.

### Date Parts

Splits **Unix Time** into calendar parts in **Zone**: the same parts as Get Current Date
Time, plus:

- **Day Of Year**: 1 to 366.
- **Offset**: the seconds **Zone** is ahead of UTC at that time (-18000 for New York in
  winter). Adding it to Unix Time and using the base **Format Date** with **Use UTC** on
  shows the local time.
- **Daylight Saving**: true when daylight saving time is in effect.
- **Abbreviation**: the zone's abbreviation then, such as `EST`, `CEST`, or `IST`, or the
  offset itself, such as `+05:30`, for a fixed offset.

### Make Time

Builds a Unix time from **Year** (1 to 9999), **Month** (1 to 12), **Day** (1 to the
month's last day), **Hour** (0 to 23), **Minute**, and **Second** (0 to 59), read as a wall
clock time in **Zone**. A value out of range fails: 2027-02-29 gives
`Day must be from 1 to 28`.

When clocks go back, a wall time happens twice (01:30 on 2027-11-07 in New York is first
EDT, then EST an hour later). **Later** picks the second one; off picks the first. When
clocks go forward, a wall time is skipped (02:30 on 2027-03-14 in New York); Make Time
reads it with the offset from before the change, which gives 03:30 EDT.

### Parse Date

Reads an ISO 8601 date and time from **Text** and outputs its **Unix Time**, rounded down
to a whole second, and the **Offset** that applied. The forms it takes:

| Part | Forms | Examples |
|---|---|---|
| Date | year-month-day, year-week-weekday, year-week, without dashes too | `2027-01-15`, `20270115`, `2027-W02-5`, `2027W025` |
| Time (after `T`, `t`, or a space) | hours, minutes, seconds, a fraction of up to 9 digits after `.` or `,` | `09`, `09:30`, `09:30:15`, `093015.25` |
| Offset | `Z`, or hours and minutes ahead of UTC | `Z`, `+05:30`, `-0800`, `+09` |

The time uses dashes and colons if the date does, and neither if it doesn't. Text without
an offset is read in **Zone**, as Make Time reads a wall time. Anything else fails with
`Not an ISO 8601 date`, including a space before the offset. A part out of range fails with
a message that names it: an hour of 24 gives `Hour must be from 0 to 23` and a second of 60
`Second must be from 0 to 59`.

### Format Date in Zone

Writes **Unix Time** as text in **Zone**. The base game's **Format Date** gate writes UTC
or the server's own local time; this gate takes any zone and the same placeholders:

| Placeholder | Gives | Placeholder | Gives |
|---|---|---|---|
| `%Y` | year, 4 digits | `%H` | hour, 00 to 23 |
| `%y` | year, last 2 digits | `%I` | hour, 01 to 12 |
| `%m` | month, 01 to 12 | `%l` | hour, 1 to 12 |
| `%d` | day, 01 to 31 | `%M` | minute, 00 to 59 |
| `%e` | day, 1 to 31 | `%S` | second, 00 to 59 |
| `%j` | day of the year, 001 to 366 | `%p` | `AM` or `PM` |
| `%B` | month name, `January` | `%P` | `am` or `pm` |
| `%b` | short month name, `Jan` | `%A` | weekday name, `Friday` |
| `%w` | weekday, 0 (Sunday) to 6 | `%a` | short weekday name, `Fri` |
| `%%` | a percent sign | | |

Any other letter after `%` gives the letter itself, as in the base gate. A `%` at the very
end gives nothing (the base gate writes a NUL character there). An empty **Format** uses
`%Y-%m-%d %H:%M:%S`. Format gives the same text as the base gate.

### Add To Date

Adds **Months** and then **Days** to **Unix Time**'s date in **Zone**, keeping its wall
clock time, and outputs the **Result**. Either may be negative. When the new month is
shorter, the day becomes its last day: January 31 plus one month is February 28 (29 in a
leap year). Adding a day across a clock change keeps the wall time, so noon plus one day is
noon the next day even when that day is 23 hours long. Adding 0 months and 0 days outputs
Unix Time unchanged.

### Cron Next and Cron Next From Fields

Find the first time later than **After** at which a cron schedule fires in **Zone**, and
output it as **Next**. **After** 0 means the current time. A schedule that never fires
(such as `0 0 30 2 *`, February 30) fails with
`The schedule never fires within 50 years`.

Cron Next takes the whole schedule in **Expression**; Cron Next From Fields takes one
input per field (see [Cron schedules](#cron-schedules)), with **Second** at `0` by
default. Both give the same result for the same schedule.

### Cron Trigger and Cron Trigger From Fields

Pulse **Exec Out** each time a cron schedule fires in **Zone**: once per matching minute,
at the start of the minute, or once per matching second for a schedule with seconds.
**Next** shows the time of the next pulse. Cron Trigger takes the whole schedule in
**Expression**; Cron Trigger From Fields takes one input per field, with **Second** at `0`
by default, so it fires at the start of each matching minute.

**Enabled**, on by default, turns the trigger on and off. While it is off, **Exec Out**
never pulses and **Next** is 0; **Error** and **Failed** still say whether the schedule and
zone are valid. When it turns on again, the trigger counts from that moment: the next pulse
is the first fire time after it, and the times missed while it was off are skipped. For
example, a trigger on `0 * * * *` turned off at 09:59 and on again at 10:30 next pulses at
11:00.

If the server falls behind (a long hitch), a trigger fires each time it missed, one per
tick, until it has caught up. After a stall of more than an hour it skips the missed times
and waits for the next one. At most 1,000 triggers fire in one tick: when more are due on
the same minute, the rest fire on the ticks after, earliest first. Triggers are kept by
the server, not saved: after a world loads, each trigger counts from the time it loaded.

## Cron schedules

A schedule has five fields, in this order, separated by spaces:

```
minute  hour  day-of-month  month  day-of-week
```

`0 9 * * MON` is 09:00 every Monday, `*/15 * * * *` is every 15 minutes, and
`30 2 1 * *` is 02:30 on the first of every month. Schedules fire on whole minutes of
**Zone**'s wall clock.

A sixth field in front of the others is the second, in the order Quartz, node-cron, and
Spring use:

```
second  minute  hour  day-of-month  month  day-of-week
```

`*/10 * * * * *` is every 10 seconds, and `30 0 9 * * MON` is 09:00:30 every Monday. A
schedule with seconds fires on whole seconds; one with five fields fires at second 0, the
same as a second of `0`. There is no year field: an expression with seven fields fails
with `a year field is not supported`.

| Field | Values | Names | Special forms | Example |
|---|---|---|---|---|
| Second (with six fields) | 0 to 59 | | | `*/10` every 10 seconds |
| Minute | 0 to 59 | | | `*/15` every 15 minutes |
| Hour | 0 to 23 | | | `9-17` every hour from 09:00 to 17:00 |
| Day Of Month | 1 to 31 | | `L` last day, `15W` the weekday nearest the 15th, `?` same as `*` | `1,15` the 1st and the 15th |
| Month | 1 to 12 | `JAN` to `DEC` | | `JUN-AUG` June to August |
| Day Of Week | 0 to 6, and 7 is Sunday too | `SUN` to `SAT` | `FRI#2` the second Friday, `L5` the last Friday, `?` same as `*` | `MON-FRI` weekdays |

Every field takes:

- `*`, every value;
- a number, such as `30`;
- a range, such as `1-5`. A range that goes backward wraps: `22-2` in Hour is 22, 23, 0,
  1, and 2;
- a step, such as `*/15` (0, 15, 30, 45), `0-30/10` (0, 10, 20, 30) or `5/20` (5, 25, 45);
- a list of any of these, separated by commas, such as `0,30` or `1-5,10`.

Names and `L` are not case sensitive. The Fields gates treat an empty field as `*`, except
**Second**, where empty means `0`, and a field holding a space fails.

When both Day Of Month and Day Of Week are set (neither is `*`), the schedule fires on
days that match **either** one, as in classic cron: `0 0 1 * MON` fires on the 1st and
on every Monday. When Day Of Month uses `W` or Day Of Week uses `#` or `L`, a day must
match **both**: `0 0 1-7 * MON#1` fires on the first Monday, and `0 0 15W * MON` only when
the weekday nearest the 15th is a Monday.

Instead of the fields, an expression can be one of these, which fire at second 0:

| Macro | Same as |
|---|---|
| `@hourly` | `0 * * * *` |
| `@daily`, `@midnight` | `0 0 * * *` |
| `@weekly` | `0 0 * * 0` |
| `@monthly` | `0 0 1 * *` |
| `@yearly`, `@annually` | `0 0 1 1 *` |

### Clock changes

Where a zone has daylight saving time, some wall times happen twice and some never happen:

- A time skipped when clocks go forward fires at the end of the gap: `30 2 * * *` in New
  York fires at 03:00 EDT on 2027-03-14, and `15 30 2 * * *` at 03:00:15 EDT. A schedule
  with `*` in Hour, such as `*/15 * * * *`, skips the missing times instead.
- A time that happens twice when clocks go back fires both times: `30 1 * * *` in New York
  fires at 01:30 EDT and again at 01:30 EST on 2027-11-07.

This dialect, including these rules, matches Python's `croniter` 8.0.0.

## Support

Dates, zones, and clock changes follow Python's `datetime` and `zoneinfo`, with every IANA
zone. Format Date in Zone writes `strftime` codes as the base Format Date gate does, Parse
Date reads ISO 8601 as `fromisoformat` does, and cron schedules follow croniter, with the
seconds field first.

| Area | Support | Missing |
|---|---|---|
| Calendar parts | 89% | Fractions of a second (parts are whole seconds), and ISO week numbers (`isocalendar`) |
| Building times, leap years, and month lengths | 100% | |
| Date arithmetic (`timedelta`) | 75% | Hours, minutes, and seconds added to the wall clock |
| Time zones (`zoneinfo`) | 80% | The server's own local zone, and tzdata updates at run time |
| `strftime` codes | 57% | `%f`, `%z`, `%:z`, `%Z`, `%c`, `%x`, `%X`, `%U`, `%W`, `%G`, `%u`, and `%V` |
| ISO 8601 text (`fromisoformat` and `isoformat`) | 84% | Seconds in an offset (`+05:30:15`), a time without a date, and separators other than `T`, `t`, and a space |
| Cron syntax | 81% | The year field, and hashed `H` and random `R` values |
| Cron searches | 57% | Earlier times (`get_prev`, `all_prev`), ranges (`croniter_range`), and `day_or=False` |

Not in these references: months and years in Add To Date and `Time.add`, which clamp the
day to the month's end; the C library codes `%e`, `%l`, and `%P`; and the Cron Trigger
gates and `Cron.every`.

### Differences from Python

- Weekday 0 is Sunday; Python's `weekday()` makes 0 Monday.
- Calendar parts are whole seconds. `Time.make` and `Time.parse` keep a fraction, to the
  microsecond, but `Time.parts` drops it.
- Days move the wall clock, as `timedelta(days=...)` does on an aware `datetime`; hours,
  minutes, and seconds are elapsed time, where Python adds them to the wall clock.
- A zone name that doesn't match exactly is matched ignoring case.
- There is no local zone: times are UTC unless a zone is given. The zone table ships with
  the mod and doesn't change at run time (see [Time zone data](#time-zone-data)).
- Month and weekday names are English.
- `%e` and `%l` aren't padded with a space, and there are no padding flags such as `%-d`.
  An unknown code gives its letter alone, as the base gate does.
- `Time.iso` writes `Z` in UTC, where `isoformat` writes `+00:00`.
- Parse Date reads up to 9 digits of a fraction of a second; Python reads any number. It
  takes `T`, `t`, or a space between the date and the time; Python takes any one
  character.
- A sixth cron field is the second, in front, as croniter reads it with
  `second_at_beginning`; croniter's default reads it at the end.

## Limits

| Limit | Value | What happens past it |
|---|---|---|
| Dates | years 1 to 9999 | A range error, such as `Time is outside years 1 to 9999`. |
| Zone names | 64 characters | `Unknown time zone`. |
| Parse Date text | 256 bytes | `Text is longer than 256 bytes`. |
| Format | 4,096 bytes, and the text written must fit a string field's 32,768 bytes | An error. |
| Cron expressions | 256 bytes | `Expression is longer than 256 bytes`. |
| Cron fields, in the From Fields gates | 256 bytes each, and 256 bytes for the fields joined with spaces | `Minute is longer than 256 bytes`, and so on; `The five fields together are longer than 256 bytes` (six, when Second is not `0`). |
| Cron gate inputs, for owners [lib_helpers restricts](../../lib_helpers/docs/README.md#limits) | 256 bytes each | `Each input is at most 256 bytes for owners without the Bypass Applicator Limits permission`. |
| Cron search | 50 years from After | `The schedule never fires within 50 years`. |
| Gate work per tick, all Time gates | 2 ms | Later gates wait for the next tick. |
| Trigger work per tick, all triggers | 2 ms | Next times are worked out first, with three quarters of it while inputs wait to be read; triggers past it wait for the next tick. |
| Trigger fires per tick | 1,000 | The rest fire on the ticks after. |
| Trigger catch-up | 1 hour behind | Missed fire times are skipped. |

### Change the limits

Hosts change some of these limits for the whole server with the **Date Time Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Gate Time Per Tick | 2 ms | Time of each tick all pulsed Time gates together may use. |
| Trigger Time Per Tick | 2 ms | Time of each tick all Cron Triggers together may spend reading their inputs and working out their next times. |
| Trigger Fires Per Tick | 1,000 | Cron Triggers that may fire in one tick; the rest fire on the ticks after. |
| Skip Missed Fires After | 3,600 seconds | How far behind a trigger may fall, as on a paused or stalled server, before it skips the fire times it missed. |

## Time zone data

The zone table, `server/zones.luau`, is compiled from IANA tzdata 2026f: 598 zone names
(345 distinct zones, the rest are links), with every recorded clock change and each zone's
rule for the years after its last one. A new tzdata release needs a new build of the table:
`python -I tests/gen_zones.py <tzdata wheel> server/zones.luau` rebuilds it from the wheel's
compiled zone files.

## Tests

Run the in-game tests from chat with `$ require("@lib_helpers/server/api").test("lib_datetime")` (see
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests)).

## Credits

The mod is under the MIT License, like the rest of the repo.

- `server/zones.luau` is compiled from the [IANA tz database](https://www.iana.org/time-zones)
  (public domain), read from the files that the Python
  [tzdata](https://github.com/python/tzdata) package ships (Apache License 2.0, in
  [`LICENSES/tzdata.txt`](../LICENSES/tzdata.txt)).
- The zone lookups in `server/time.luau` are ported from the `zoneinfo` module of
  [CPython](https://github.com/python/cpython) (Python Software Foundation License
  Version 2). The license and a summary of the changes are in
  [`LICENSES/CPython.txt`](../LICENSES/CPython.txt).
- `server/cron.luau` follows [croniter](https://github.com/pallets-eco/croniter) (Matsumoto
  Taichi and contributors, MIT): its cron dialect, how it expands each field, and its search
  for the next time. The license notice is in
  [`LICENSES/croniter.txt`](../LICENSES/croniter.txt).
- The conversions between dates and day numbers in `server/time.luau` are Howard Hinnant's
  [`days_from_civil` and `civil_from_days`](https://howardhinnant.github.io/date_algorithms.html),
  which he donated to the public domain.
- Dates use the proleptic Gregorian calendar and ISO 8601 (text forms and week dates), and
  the format codes (`%Y`, `%a`, `%j`, and the rest) follow C's `strftime`, with GNU's `%l`
  and `%P`.
- Test data:
  - Reference answers, some stored in `server/tests/oracle_data.luau`, from Python's
    `zoneinfo` and `datetime` modules ([CPython](https://github.com/python/cpython), Python
    Software Foundation License Version 2), reading the IANA tz database from the
    [tzdata](https://github.com/python/tzdata) package (Apache License 2.0).
  - Reference answers, some stored in `server/tests/oracle_data.luau`, from
    [croniter](https://github.com/pallets-eco/croniter) (Matsumoto Taichi and contributors,
    MIT), with the [python-dateutil](https://github.com/dateutil/dateutil) package it needs
    (Paul Ganssle and dateutil contributors, Apache License 2.0 and BSD 3-Clause License).
