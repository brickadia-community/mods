# lib_pack tests

[`server/tests/core.luau`](../server/tests/core.luau) holds 131 hand-written checks of
limits, zip bombs, malformed data, and argument errors, run in game with
`$ require("@lib_helpers/server/api").test("lib_pack")`.

This folder has the other checks. The game never loads it.

- `roundtrip.luau`: seeded random round trips through every codec; 12,000 cases pass.
- `fetch.mjs` and `convert.mjs` download the official MessagePack, CBOR, and Z85 test suites
  at pinned commits (checked by SHA-256) into `.cache/tests/` and turn them into Luau cases;
  `suites.luau` runs them (833 checks).
- `flate_oracle.py` writes DEFLATE cases from Python's zlib and gzip, including 2,000
  damaged streams, and checks the streams lib_pack writes; `flate_run.luau` runs them in
  game.
- `tasks.luau`: 2,400 seeded random cases through every function, each called once where it
  can't wait and once in a task (four tasks at once, with a small `Pack.STEP_SECONDS` so many
  calls wait), with the same results; plus a call canceled while it waits and the limits in
  and out of tasks.

Each test file returns a function that takes the API and returns a summary line. To run one,
copy it into `server/`, add `print(require("./roundtrip")(require("./pack"), 1, 4000))` to
the end of `server/server.luau`, run `br.Content.Reload`, and find the `[lib_pack]` line in
the log. The top of `server.luau` isn't a task, so these calls run to the end. `tasks.luau`
starts its own tasks and prints when they finish:
`require("./tasks")(require("./pack"), 1, 2400, print)`. Take both out again before you pack
or commit. See [Test mods](../../../docs/modding/testing.md).
