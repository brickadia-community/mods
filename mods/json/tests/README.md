# json tests

[`server/tests/smoke.luau`](../server/tests/smoke.luau) holds a small hand-written set with
answers from Node and jq: checks of the codec, queries, and API, run in game with
`$ require("@lib_helpers/server/api").test("json")`.

The large corpora, in this folder, are generated: `fetch.mjs` downloads JSONTestSuite and
jq's test files (pinned commits, checked by SHA-256) into `.cache/`, `codec_gen.mjs` and
`jq_cases.mjs` turn them and a seeded generator into cases, `jq_expect.py` records jq's
answers, and `codec_run.luau` and `jq_run.luau` run them in the game.
