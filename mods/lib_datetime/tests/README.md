# lib_datetime tests

The checks that run in game are in `server/tests/`; run them with
`$ require("@lib_helpers/server/api").test("lib_datetime")`. The rest live in this folder and
run against the game and pinned releases of Python packages. Nothing they download is
committed.

- `node tests/fetch.mjs` downloads the pinned wheels (tzdata 2026.6, which is IANA 2026f;
  croniter 8.0.0; python-dateutil 4.0.0), checks their SHA-256, and puts them in the
  git-ignored `.cache/tests/`.
- `python -I tests/gen_zones.py <tzdata wheel> server/zones.luau` rebuilds the zone table
  from the wheel's compiled zone files.
- `python -I tests/oracle.py <zones|add|iso|cron|cron6> <out dir>` writes seeded test cases
  with the answers of Python's `zoneinfo`, `datetime.fromisoformat`, and `croniter` (`cron6`
  writes expressions with seconds, which croniter reads with its `second_at_beginning`
  option); `tests/oracle_run.luau` checks them in game through `server/tests/oracle.luau`.
- `tests/gates_qa.luau` places every gate in a world and checks its runs against the API, one
  Exec Out per run, and random schedules through both cron flavors side by side.
