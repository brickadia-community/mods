# JSON

Share code: `v9e-c70-a0p`.
View [In-Game](steam://run/2199420//?galleryMod=v9e-c70-a0p) or in the [Gallery](https://brickadia.com/gallery/v9e-c70-a0p).

JSON adds seven gates in the **Text - JSON** category and a Lua API for server Luau:

- a codec that reads and writes JSON text as JavaScript's `JSON.parse` and
  `JSON.stringify` do, with the same error messages and positions;
- queries in the [jq](https://jqlang.org/manual/) language: paths, pipes, `select`, `map`,
  `reduce`, `def`, and 130 builtins, with jq 1.8's results and error messages;
- quote and unquote for single JSON strings.

With JSON installed, the [SQL Database](../../sql/docs/README.md) mod's SQL also gets
SQLite's JSON functions: `json_extract`, `->`, `->>`, and others.

The engine is written in Luau.

The [Lua API](api.md) page lists every function, for scripts and other mods.

## Quick start

To read a field out of JSON text:

1. Place a **JSON Query** gate.
2. Wire the text into **JSON**, for example
   `{"players": [{"name": "ExamplePlayer", "score": 12}]}`.
3. Set **Filter** to `.players[0].name`.
4. Pulse **Exec**. After **Exec Out**, **Result** is `"ExamplePlayer"`, with its quotes,
   since every result is JSON text. Wire it through **JSON Unquote** for the plain text
   `ExamplePlayer`, and **Count** is 1.

A filter can give several results: `.players[] | select(.score > 10) | .name` gives the
name of every player above 10. Wire an **Array Var Ref** into **Results** to get all of
them; **Result** is the first.

To turn an Array Var into JSON, wire it into **Array To JSON** and pulse **Exec**:
`[1, 2, 3]` in the array gives `[1,2,3]` in **JSON**. **JSON To Array** goes the other
way, and **Map To JSON** and **JSON To Map** do the same for Map Vars and JSON objects.

## Use it from your mod

Add json to your `bundle.json` dependencies, so the game loads it before your mod:

```json
{ "modId": "json", "version": ">=0.2.0", "type": "Required", "order": "After" }
```

Require its API once, at the top of your `server/server.luau` (see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)):

```luau
local Json = require("@json/server/api")
local data = Json.decode('{"players": [{"name": "ExamplePlayer", "score": 12}, {"name": "Other", "score": 3}]}')
print(data.players[1].name, #data.players) --> ExamplePlayer	2
print(Json.encode(Json.query(".players[] | select(.score > 10) | .name", data))) --> ["ExamplePlayer"]
print(Json.encode({ name = "ExamplePlayer", tags = { "a", "b" } })) --> {"name":"ExamplePlayer","tags":["a","b"]}
```

In the define stage, require the same API in your `define.luau` or `updates.luau`:

```luau
local Json = require("@json/server/api")
```

The regex builtins (`test`, `match`, `sub`, and the rest) use
[regex](../../regex/docs/README.md) when it is loaded. json lists it as an optional
dependency; without it they fail with `test needs the regex mod`.

## How the gates run

- **Pure gates** (JSON Quote and JSON Unquote) have no Exec. They work out their
  outputs again whenever an input changes, and also when a world loads.
- **Exec gates** (the other five) run when **Exec** is pulsed. A gate that writes an
  Array Var or a Map Var writes it, sets its other outputs, and pulses **Exec Out** on
  the next tick, since the game does not let a gate change a variable while it runs. A
  gate wired after **Exec Out** always sees the new values.
- When something goes wrong (bad JSON, a bad filter, a value that doesn't fit),
  every output goes back to its default, a variable the gate fills is emptied, and
  **Error** says why. **Error** is empty when everything worked. Array To JSON and Map
  To JSON only read their variable, and leave it as it was.
- Exec gates pulse **Exec Out** once after every run, whether it worked or not.
  **Failed** is true when the run failed and false when it worked; it is set before
  **Exec Out** fires.
- No output is ever cut short. A text field holds 32,768 bytes, so a result longer
  than that fails with `Result is more than the 32768 bytes a text field holds`.
  Text fields also can't hold a null character or a lone surrogate, so a JSON string
  with `\u0000` or a lone `\ud800` in it fails the same way when it would land in a
  field or a variable.

## Gates

| Gate | Kind | Inputs | Outputs |
|---|---|---|---|
| JSON Quote | pure | Input | Output, Error |
| JSON Unquote | pure | Input | Output, Failed, Error |
| JSON Query | exec | JSON, Filter, Results | Result, Count, Error |
| Array To JSON | exec | Array, Indent | JSON, Count, Error |
| JSON To Array | exec | JSON, Array | Count, Error |
| Map To JSON | exec | Map, Indent | JSON, Count, Error |
| JSON To Map | exec | JSON, Map, Integer Keys | Count, Error |

Exec gates also have **Exec** in, and **Exec Out** and **Failed** out, as described in
[How the gates run](#how-the-gates-run).

### JSON Quote

Turns text into a JSON string, as `JSON.stringify` does a string: `say "hi"` and a line
break give `"say \"hi\"\n"`.

| Port | Type | Meaning |
|---|---|---|
| Input | string in | The text to quote. |
| Output | string out | Input as a JSON string, in double quotes. |
| Error | string out | Why it failed (an Output over 32,768 bytes), or empty. |

### JSON Unquote

Reads a JSON string back into plain text: `"café"` gives `café`.

| Port | Type | Meaning |
|---|---|---|
| Input | string in | A JSON string with its double quotes. Spaces around it are allowed. |
| Output | string out | The text the string holds. |
| Failed | boolean out | True when Input is not a JSON string (also when it is empty). |
| Error | string out | Why it failed, such as `JSON text holds a number, not a string`, or empty. |

### JSON Query

Runs a jq filter on JSON text.

| Port | Type | Meaning |
|---|---|---|
| JSON | string in | The JSON text to query. |
| Filter | string in | A jq filter. Default `.`, which gives the input back. |
| Results | Array Var Ref in | Filled with every result as JSON text, in order. |
| Result | string out | The first result as JSON text; empty when there are none. A string result keeps its quotes. |
| Count | integer out | How many results the filter gave. `empty` and `select` can give 0. |
| Error | string out | The bad JSON, bad filter, or query error, or empty. |

Results are written as `jq -c` writes them: on one line, keys in the order the filter
made them, NaN as `null`. A filter that takes more than 50,000 steps of work (usually a few
milliseconds) fails with `query too complex: it took more than 50000 steps` (see
[Limits](#limits)). Owners that
[lib_helpers restricts](../../lib_helpers/docs/README.md#limits) get 20,000 steps.
A filter longer than 4,096 bytes fails before any work:
`filter is 5000 bytes, more than the 4096 a filter may be`. When a filter raises a string
with `error(...)`, Error shows that string.

### Array To JSON

Writes the elements of an Array Var as a JSON array.

| Port | Type | Meaning |
|---|---|---|
| Array | Array Var Ref in | The array to write. |
| Indent | integer in | Spaces to indent each level by, up to 10. 0 writes it all on one line. |
| JSON | string out | The JSON text. |
| Count | integer out | How many elements were written. |
| Error | string out | Why it failed, or empty. |

Text becomes JSON strings, numbers and integers JSON numbers (integers keep every digit),
and booleans `true` and `false`. Other element types (Vector, Color, and the rest) and
NaN or infinite numbers fail: `element 3 is a Vector3, which JSON can't hold`. An array
of more than 16,383 elements can't fit a text field as JSON, so it fails at once, before
any JSON is written:
`JSON for 20000 elements is more than the 32768 bytes a text field holds`.

### JSON To Array

Reads a JSON array into an Array Var.

| Port | Type | Meaning |
|---|---|---|
| JSON | string in | A JSON array, such as `[1, 2, 3]`. |
| Array | Array Var Ref in | The array to fill. Its old elements are replaced. |
| Count | integer out | How many elements were written. |
| Error | string out | Why it failed, or empty. |

An Array Var holds one type, so the elements must be all strings, all numbers, or all
booleans (see [Values in variables](#values-in-variables)).

### Map To JSON

Writes the entries of a Map Var as a JSON object.

| Port | Type | Meaning |
|---|---|---|
| Map | Map Var Ref in | The map to write, keyed by integers or text. |
| Indent | integer in | Spaces to indent each level by, up to 10. 0 writes it all on one line. |
| JSON | string out | The JSON text. |
| Count | integer out | How many entries were written. |
| Error | string out | Why it failed, or empty. |

JSON keys are always text, so integer keys are written as text: `3` becomes `"3"`. A map
has no order of its own, so the keys are written sorted: integer keys by value, text
keys by their bytes. Values follow the rules of Array To JSON. A map of more than 6,553
entries fails at once, as its JSON can't fit a text field:
`JSON for 10000 entries is more than the 32768 bytes a text field holds`.

### JSON To Map

Reads a JSON object into a Map Var.

| Port | Type | Meaning |
|---|---|---|
| JSON | string in | A JSON object, such as `{"red": 3, "blue": 5}`. |
| Map | Map Var Ref in | The map to fill. Its old entries are replaced. |
| Integer Keys | boolean in | Whether to store the keys as integers. Every key must then be a whole number such as `12` or `-3` (no leading zeros or decimal point, at most 2^53). |
| Count | integer out | How many entries were written. |
| Error | string out | Why it failed, or empty. |

The values must be all strings, all numbers, or all booleans. A key that appears twice
keeps its last value, as in `JSON.parse`.

## Values in variables

An Array Var or Map Var holds one type of value: the first element decides, and the game
turns any other into that type (text into 0 in an integer array, for example). So the
gates that read JSON into a variable check the values first instead of letting the game
change them:

| JSON values | Become |
|---|---|
| all strings | text |
| all booleans | booleans |
| all numbers, each written as a whole number that fits an integer (`3`, `-12`, `9007199254740993`) | integers, every digit kept |
| all numbers, otherwise (`1.5`, `1e3`, `20000000000000000000`) | numbers (doubles) |
| a mix of the above, `null`, an array, or an object | an error, such as `element 2 is text, but element 1 is a number; an Array Var holds one type` |

An empty JSON array or object empties the variable.

## Support

The codec reads and writes RFC 8259's grammar, as JavaScript's `JSON` does. Queries follow
jq 1.8 and have 130 of the 196 builtins it lists.

| Area | Support | Missing |
|---|---|---|
| JSON text (RFC 8259) | 90% | Checks for valid UTF-8, and lone surrogate escapes (`"\ud800"`) in gates and `fromjson` |
| Paths, operators, and literals | 100% | |
| Control flow, variables, and `def` | 83% | Destructuring alternatives `?//`, and `label` and `break` |
| Assignment | 100% | |
| Modules | 0% | All |
| Core, path, and type builtins | 100% | |
| Stream and array builtins | 100% | |
| String builtins | 100% | |
| Math builtins | 44% | `isfinite` and 38 C library functions, such as `cbrt`, `hypot`, and `fmod` (listed under [The jq language](#the-jq-language)) |
| Formats | 91% | `format(name)` |
| Regular expressions | 93% | The `l` flag |
| Dates | 0% | All |
| Input, output, and environment | 19% | `input`, `inputs`, `input_filename`, `input_line_number`, `halt`, `halt_error`, `builtins`, `have_literal_numbers`, and `have_decnum`; output from `debug` and `stderr`; the environment |
| Streaming | 0% | All |

Not in jq: [`Json.tree`](api.md#jsontreetext-options), which keeps each number's text and
every duplicate key.

## The jq language

Filters follow [jq's manual](https://jqlang.org/manual/); [Support](#support) lists what is
there. A filter that uses something missing fails to compile with `name/0 is not defined`
or a message that says so, such as `label and break are not supported`.

The math builtins missing are `isfinite`, `acosh`, `asinh`, `atanh`, `cbrt`, `copysign`,
`drem`, `erf`, `erfc`, `expm1`, `fdim`, `fma`, `fmax`, `fmin`, `fmod`, `frexp`, `gamma`,
`hypot`, `j0`, `j1`, `jn`, `ldexp`, `lgamma`, `lgamma_r`, `log1p`, `logb`, `modf`,
`nearbyint`, `nextafter`, `nexttoward`, `remainder`, `rint`, `scalb`, `scalbln`,
`significand`, `tgamma`, `y0`, `y1`, and `yn`. `@base32`, `@base32d`, `toarray`, and
`leaf_paths`, which jq 1.8 doesn't have, aren't here either.

### Differences from jq

- Numbers are doubles. jq keeps the text of a number literal (`100000000000000000001`
  in the input or the filter stays exact until it is changed); here it is the nearest
  double, as in JavaScript. A literal `-0` is 0 in jq and -0 here.
- Regular expressions are JavaScript's, not Oniguruma's, and need the
  [Regex](../../regex/docs/README.md) mod. Most patterns mean the same; `^` and `$` match
  at the start and end of the whole text, where Oniguruma also matches them at line
  breaks. Error messages for bad patterns differ. The flags `g`, `i`, `x`, `n`, `p`, and
  `s` work; `l` is refused.
- `env` and `$ENV` give `{}`: a server's environment stays private.
- `debug`, `debug(msg)`, and `stderr` pass their input on and print nothing.
  `input_line_number` raises `Unknown input line number`.
- `fromjson` reads JSON with json's reader, so its error messages are JavaScript's
  (`Unexpected token ...`), not jq's. It also accepts `nan`, as jq does.
- A lone surrogate escape in JSON text (`"\ud800"`), in a gate's input or for `fromjson`,
  reads as U+FFFD. jq does the same for a lone low surrogate (`\udc00`) but refuses the
  text for a lone high one.
- Compile errors are worded differently: `syntax error: unexpected end of filter at line 1`.

## Limits

| Limit | Gates | Lua default | What happens past it |
|---|---|---|---|
| Query steps, compiling a new filter included | 50,000 (usually 3 to 10 ms); 20,000 for restricted owners | 2,000,000 (`Json.limits.steps`) | Budget error: `query too complex: it took more than 50000 steps`. |
| Filter nesting | 256 levels | 256 (`Json.limits.filterDepth`) | RangeError: `filter is nested more than 256 levels deep`. |
| Filter length | 4,096 bytes | 65,536 bytes (`Json.limits.filterBytes`) | RangeError before any work: `filter is 5000 bytes, more than the 4096 a filter may be`. |
| Compiled filters kept | 256 filters and 262,144 bytes of filter text, shared with Lua calls | the same | The cache starts over; a filter compiles again on its next run. |
| Query results | 10,000 | 10,000 | RangeError. |
| Matches of one pattern in one call (`match`, `scan`, `splits`, `sub`, and the rest with `g`) | 10,000 | the query's results limit | RangeError: `a pattern matched more than 10000 times`. |
| Query results as JSON text, together | 1 MiB | none | RangeError: `the first 40 results are 1050000 bytes together, more than the 1048576 one run may give`. |
| Text a query makes (one string) | 1 MiB | 1 MiB (`Json.limits.outputBytes`) | RangeError. |
| JSON text read | 32,768 bytes (a field) | 1 MiB (`Json.limits.textBytes`) | RangeError. |
| JSON text written | 32,768 bytes (a field) | 1 MiB (`Json.limits.outputBytes`) | RangeError, never cut short; writing stops at the limit. |
| Nesting | 512 levels | 512 (`Json.limits.depth`) | RangeError. |
| Array To JSON elements | 16,383 (2 bytes each at least) | none | RangeError before any JSON is written: `JSON for 20000 elements is more than the 32768 bytes a text field holds`. |
| Map To JSON entries | 6,553 (5 bytes each at least) | none | RangeError before any JSON is written. |
| JSON time per tick, for all gates | 4 ms | none | Later gates wait for the next tick. |

### Step budget

Every query counts its work in steps: about one for each value a part of the filter makes
or looks at, plus one per element copied, per name in a pattern such as `. as [$x, $y]`,
per two bytes read or written as JSON text, and per 32 bytes of text a function such as
`ascii_downcase`, `length`, `test`, or a slice reads. A part that only hands a value on,
such as `select` or the parameter of a `def`, takes a quarter step. An error costs 30,
even when `try` or `?` catches it. Compiling a filter that hasn't been compiled before
counts too, four steps per token and per part of the filter, so a 4,096-byte filter costs
up to about 41,000 steps.

Most filters run 5,000 to 19,000 steps per millisecond, so the gates' 50,000 steps take
about 3 to 10 ms, and up to about 30 ms for unusual filters, such as one that does
thousands of regex searches. The Lua default of 2,000,000 steps usually takes 100 to 400
ms. Filters without an end, such as `[range(1e9)]` or `def f: [., .] | f; 0 | f`, stop
there. Ordinary filters use far fewer: in a JSON Query gate,
`.[] | select(.score > 50) | .name` over 260 objects (27 KB) takes about 2,300 steps.

Searches with `test`, `match`, and the other regex functions have a budget of their own,
shared by the whole query: two regex steps for each query step it may take, so 100,000 in a
gate. Past it, the query fails with `Pattern too complex for this input`. Each different
pattern also counts 100 query steps, plus 4 per byte. Each search counts 3 query steps, and
each match it finds counts one for each group in the pattern.

### Time per tick

All JSON gates share 4 ms of time per tick. Once it is spent, gates that need to run wait
for the next tick, in the order they asked. Pure gates keep their old outputs until then,
and exec gates pulse Exec Out once they have run. One run is never cut short to fit the
tick.

### Change the limits

Hosts change some of these limits for the whole server with the **JSON Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Query Steps | 50,000 | Steps one JSON Query run may take, compiling a new filter included, before it fails with `query too complex`. Restricted owners get at most 20,000. |
| Gate Time Per Tick | 4 ms | Time of each tick all JSON gates together may use. |

## Speed

With a 27 KB array of 260 objects:

| Work | Time | Speed or steps |
|---|---|---|
| `Json.decode` | 1.6 ms | 17 KB/ms |
| `Json.encode` | 1.6 ms | 16 KB/ms |
| `Json.encode`, indent 2 | 1.8 ms | 15 KB/ms |
| `Json.quote` of 27 KB of text | 0.65 ms | 40 KB/ms |
| query `map(.score) \| add` | 0.11 ms | 1,600 steps |
| query `.[] \| select(.score > 50) \| .name` | 0.20 ms | 2,100 steps |
| query `[.[] \| {name, s: (.score * 2)}]` | 0.46 ms | 3,100 steps |
| query `group_by(.team) \| map(length)` | 0.74 ms | 8,100 steps |
| query `[paths] \| length` | 2.2 ms | 18,200 steps |
| compiling a new filter | 0.014 ms | |

Compiled filters are cached (up to 256 of them, and 262,144 bytes of filter text), so a
gate that runs the same filter again skips compiling.

## Tests

Run the in-game tests from chat with `$ require("@lib_helpers/server/api").test("json")` (see
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests)).

## Credits

The mod is under the MIT License, like the rest of the repo.

- The query language is that of [jq](https://github.com/jqlang/jq), by Stephen Dolan (MIT).
  `server/query.luau` takes the definitions in its prelude from jq's `src/builtin.jq`,
  `server/jq_paths.luau` follows jq's C code for several builtins, and queries use jq's
  error messages. The license notice is in [`LICENSES/jq.txt`](../LICENSES/jq.txt) and at
  the top of `server/query.luau` and `server/jq_paths.luau`.
- The codec follows `JSON.parse`, `JSON.stringify`, and `Number::toString` (how numbers
  print) of [ECMA-262](https://tc39.es/ecma262/), the ECMAScript standard (Ecma
  International), and the JSON grammar of RFC 8259.
- The decoder's error messages are worded like those of V8, the JavaScript engine in
  Node.js.
- Test data:
  - [JSONTestSuite](https://github.com/nst/JSONTestSuite) by Nicolas Seriot (MIT), and
    jq's `tests/jq.test` and `tests/man.test` (MIT). `tests/fetch.mjs` downloads them;
    neither is stored in the repo.
  - Reference answers from `JSON.parse` and `JSON.stringify` of
    [Node.js](https://nodejs.org) (MIT).
  - Reference answers from jq 1.8 (MIT), through the
    [jq](https://github.com/mwilliamson/jq.py) Python package by Michael Williamson
    (BSD 2-Clause License).
