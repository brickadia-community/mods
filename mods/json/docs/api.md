# Lua API

Other mods require the API as `@json/server/api`, in either stage (see
[Use it from your mod](README.md#use-it-from-your-mod)); scripts inside json require
`server/api.luau`. All get the same table.

```luau
local Json = require("@json/server/api")

local v = Json.decode('{"name": "ExamplePlayer", "scores": [3, 5]}')
print(v.name, v.scores[2])       --> ExamplePlayer	5
print(Json.encode(v, { indent = 2 }))
--> {
-->   "name": "ExamplePlayer",
-->   "scores": [
-->     3,
-->     5
-->   ]
--> }
```

The codec follows JavaScript's `JSON.parse` and `JSON.stringify`; the queries follow jq
1.8 (see [The jq language](README.md#the-jq-language)).

## Values

| JSON | Lua |
|---|---|
| `null` | `Json.null`, a frozen sentinel table. `nil` also encodes as `null`. |
| `true`, `false` | booleans |
| numbers | numbers (doubles). Integers (`5i`) encode with every digit. |
| strings | strings (UTF-8) |
| arrays | lists tagged with `Json.array`, so an empty one stays an array |
| objects | tables tagged with `Json.object`, which also remember their key order |

Decoded tables are tagged; tables you make need not be. A plain table encodes as an
array when it is empty or has `[1]`, and as an object otherwise, with its string keys
sorted. So `{}` is `[]`: use `Json.object()` for an empty object.

```luau
local t = Json.decode('{"a": null, "b": [], "c": {}}')
print(t.a == Json.null, Json.isNull(t.a), Json.typeOf(t.b), Json.typeOf(t.c)) --> true	true	array	object
print(Json.encode(t))                                                       --> {"a":null,"b":[],"c":{}}
print(Json.encode({}), Json.encode(Json.array()), Json.encode(Json.object())) --> []	[]	{}
print(pcall(Json.encode, { 1, nil, 3 }))                                     --> false	a list can't have holes (nil values)
```

Numbers are doubles, as in JavaScript: integers past 2^53 lose their last digits, and
`-0` reads as -0 and writes as `0`. NaN and infinities can't be written:

```luau
print(Json.decode("9007199254740993"), Json.decode("-0") == 0, 1 / Json.decode("-0"), Json.encode(-0))
--> 9007199254740992	true	-inf	0
print(Json.encode(0.1 + 0.2), Json.encode(1e21), Json.encode(123456789012), Json.encode(5i))
--> 0.30000000000000004	1e+21	123456789012	5
local ok, err = pcall(Json.encode, 0 / 0)
print(ok, err.kind, err.message) --> false	TypeError	JSON can't hold nan: only finite numbers
```

After a content reload of json, `Json.null` is a new table, so compare with
`Json.isNull(v)` rather than `v == Json.null` in code that keeps values across reloads.
The tags themselves survive a reload.

### `Json.array(list?)`, `Json.object(t?, keys?)`, `Json.newObject()`

`Json.array` tags a list (or a new empty one) as an array and returns it.
`Json.object` tags a table as an object; `keys`, if given, is the order to write its keys
in (keys missing from it come after, sorted). `Json.newObject()` returns an empty object
and its key list, which you append to as you add keys.

```luau
local obj, keys = Json.newObject()
obj.z = 1; table.insert(keys, "z"); obj.y = 2; table.insert(keys, "y")
print(Json.encode(obj), table.concat(Json.keys(obj), ",")) --> {"z":1,"y":2}	z,y
```

### `Json.typeOf(v)`, `Json.isNull(v)`, `Json.isArray(v)`, `Json.isObject(v)`

`typeOf` returns `"null"`, `"boolean"`, `"number"`, `"string"`, `"array"`, or `"object"`, or
`nil` for a value JSON can't hold.

### `Json.keys(obj)`, `Json.arrayLength(list)`

`keys` lists an object's keys in the order they are written. `arrayLength` returns a
list's length, and raises a TypeError when the list has holes or other keys.

## Read and write

### `Json.decode(text, options?)`

Reads JSON text, as `JSON.parse` does. Returns the value.

- Accepts exactly what `JSON.parse` accepts: no comments, no trailing commas, no single
  quotes, no `NaN`. Spaces, tabs, and line breaks around values are allowed; any other
  character there, a byte order mark included, is a SyntaxError.
- Bytes that aren't valid UTF-8 are kept as they are, not refused.
- A key that appears twice keeps its last value, in its first position.
- `\u` escapes are read, surrogate pairs included. A lone surrogate (`"\ud800"`) is kept,
  and written back the same way. With `{ replaceSurrogates = true }` it reads as U+FFFD
  instead, as jq reads it.
- `maxBytes` and `maxDepth` set the longest text and the deepest nesting it reads (default
  `Json.limits.textBytes` and `Json.limits.depth`).
- Raises a SyntaxError with JavaScript's message and `position`, the offset Node names
  (in UTF-16 units, from 0). Raises a RangeError for text past `maxBytes` or nesting past
  `maxDepth`.

```luau
local ok, e = pcall(Json.decode, '{"a": 1,}')
print(e.kind, e.message, e.position)
--> SyntaxError	Expected double-quoted property name in JSON at position 8 (line 1 column 9)	8
print(Json.decode('{"a": 1, "a": 2}').a) --> 2
```

### `Json.valid(text, options?)`

Returns whether `text` is valid JSON, and the error when it isn't. Takes `decode`'s
options.

```luau
print(Json.valid("[1, 2]"), (Json.valid("[1, 2"))) --> true	false
```

### `Json.encode(value, options?)`

Writes a value as JSON text, as `JSON.stringify` does.

| Option | | |
|---|---|---|
| `indent` | number or string | Spaces (up to 10) or a string (up to 10 characters) to indent each level with. Default: all on one line. |
| `order` | string | `"insertion"` (default): an object's recorded order. `"sorted"`: keys sorted by bytes. `"js"`: JavaScript's order, keys that look like array indices first, in number order. |
| `style` | string | `"js"` (default): JavaScript's numbers, and NaN or an infinity is an error. `"jq"`: as `jq -c` writes them: NaN as `null`, infinities as the largest double, DEL as `\u007f`. |
| `maxBytes` | number | The longest text to write (default `Json.limits.outputBytes`). Writing stops as soon as the text passes it, with a RangeError instead of cut text. |
| `maxDepth` | number | The deepest nesting to write (default `Json.limits.depth`). |

Raises a TypeError for a value JSON can't hold (a function, a Vector3, NaN), and a
RangeError past `maxBytes` or `maxDepth` (a table that holds itself hits this).

```luau
local o = Json.object({ b = 1, a = 2, ["10"] = 3, ["2"] = 4 }, { "b", "a", "10", "2" })
print(Json.encode(o))                       --> {"b":1,"a":2,"10":3,"2":4}
print(Json.encode(o, { order = "sorted" })) --> {"10":3,"2":4,"a":2,"b":1}
print(Json.encode(o, { order = "js" }))     --> {"2":4,"10":3,"b":1,"a":2}
print(Json.encode(0 / 0, { style = "jq" }), Json.encode(math.huge, { style = "jq" }))
--> null	1.7976931348623157e+308
local ok, e = pcall(Json.encode, string.rep("x", 100), { maxBytes = 50 })
print(e.kind, e.message) --> RangeError	JSON text would be more than 50 bytes
```

### `Json.quote(s)`, `Json.unquote(text, options?)`

`quote` writes one string as JSON. `unquote` reads JSON text that holds one string and
returns it; other JSON raises a TypeError, bad JSON a SyntaxError. `unquote` takes
`decode`'s `maxBytes` and `maxDepth`.

```luau
print(Json.quote('say "hi"\n'), Json.unquote('"caf\\u00e9"')) --> "say \"hi\"\n"	café
local ok, e = pcall(Json.unquote, "[1]")
print(e.kind, e.message) --> TypeError	JSON text holds an array, not a string
```

### `Json.tree(text, options?)`

Reads JSON text into a lossless tree, for code that needs a number's exact text or every
duplicate key (sql's JSON functions use it). Takes `decode`'s `maxBytes` and
`maxDepth`. Nodes:

- `{ t = "null" }`, `{ t = "true" }`, `{ t = "false" }`
- `{ t = "number", raw = <its text>, v = <its value> }`
- `{ t = "string", raw = <its text, quotes and escapes kept>, v = <its value> }`
- `{ t = "array", n = <count>, [1..n] = <node> }`
- `{ t = "object", n = <count>, keys = { <raw key text> }, names = { <key> }, vals = { <node> } }`

```luau
local tr = Json.tree('{"n": 1.50, "n": 2}')
print(tr.t, tr.n, tr.keys[1], tr.vals[1].raw, tr.vals[1].v, tr.vals[2].raw) --> object	2	"n"	1.50	1.5	2
```

## Queries

### `Json.compile(filter, options?)`

Compiles a jq filter. Returns a query object and the steps compiling took, 0 for a filter
that was compiled before: compiled filters are cached (up to 256 of them, and up to
262,144 bytes of filter text in all). Raises a SyntaxError for a bad filter or a name that
isn't defined.

| Option | | |
|---|---|---|
| `maxSteps` | number | Step budget for compiling, four steps per token and per part of the filter (default `Json.limits.steps`). Past it, a Budget error. |
| `maxFilterDepth` | number | How deep brackets, pipes, and operators may nest (default `Json.limits.filterDepth`). Past it, a RangeError. |
| `maxFilterBytes` | number | The longest filter text (default `Json.limits.filterBytes`). Past it, a RangeError, before any work. |

Pass the steps to `q:run` as `spentSteps` to count them in the run's budget.

```luau
local ok, e = pcall(Json.compile, ".a | ")
print(e.kind, e.message) --> SyntaxError	syntax error: unexpected end of filter at line 1
local ok, e = pcall(Json.compile, string.rep("[", 300) .. string.rep("]", 300))
print(e.kind, e.message) --> RangeError	filter is nested more than 256 levels deep
```

### `q:run(input, options?)`

Runs the filter on a Lua value (decoded JSON, or plain tables). Returns the list of
results and the steps it took.

| Option | | |
|---|---|---|
| `maxSteps` | number | Step budget (default `Json.limits.steps`). |
| `maxResults` | number | Most results (default `Json.limits.results`). |
| `maxBytes` | number | Longest string the query may make (default `Json.limits.outputBytes`). |
| `maxDepth` | number | Deepest input value, and deepest text `fromjson` reads (default `Json.limits.depth`). |
| `spentSteps` | number | Steps already taken toward `maxSteps`, such as the steps `Json.compile` returned. |
| `trusted` | boolean | Skip checking and tagging the input. Only for values straight from `Json.decode`, never changed. Lone surrogates then stay as they are; decode with `replaceSurrogates` to read them as jq does. |

```luau
local q = Json.compile(".items[] | select(.count > 1) | .name")
local res = q:run(Json.decode('{"items": [{"name": "brick", "count": 3}, {"name": "plate", "count": 1}]}'))
print(#res, res[1]) --> 1	brick
local r2, steps = q:run({ items = { { name = "x", count = 2 } } })
print(r2[1], steps) --> x	21
```

Errors:

- a QueryError when the filter raises one (a jq error, or `error(...)`): `message` is the
  text jq would print, `value` the raised value;
- a Budget error past `maxSteps`, or when the query's regex searches together take more than
  twice `maxSteps` regex steps; a RangeError past `maxResults`, `maxBytes`, or the
  nesting limit;
- each carries `results`, the results made before the error.

```luau
local ok, e = pcall(Json.query, ".a.b", { a = 5 })
print(e.kind, e.message) --> QueryError	Cannot index number with string ("b")
local ok, e = pcall(Json.query, '.[] | if . > 1 then error({code: .}) else . end', { 1, 2 })
print(e.kind, e.message, Json.encode(e.value), Json.encode(e.results))
--> QueryError	{"code":2} (not a string)	{"code":2}	[1]
local ok, e = pcall(Json.query, "[range(1e9)]", Json.null)
print(e.kind, e.message) --> Budget	query too complex: it took more than 2000000 steps
local ok, e = pcall(Json.query, "range(20000)", Json.null)
print(e.kind, e.message, #e.results) --> RangeError	query gave more than 10000 results	10000
```

A query can't run inside another (from a callback): that raises a TypeError.

### `Json.query(filter, input, options?)`

Compiles (from the cache) and runs in one call. Takes the options of `Json.compile` and
`q:run`; compiling counts toward `maxSteps`. Returns only the results, so it can go
straight into `Json.encode`.

```luau
print(Json.encode(Json.query("[.[] | . * 2]", { 1, 2, 3 }))) --> [[2,4,6]]
print(Json.encode(Json.query('.name | test("^Ex")', { name = "ExamplePlayer" }))) --> [true]
print(Json.encode(Json.query("[limit(3; range(10))]", Json.null, { maxSteps = 1000 }))) --> [[0,1,2]]
```

### `Json.compare(a, b)`

Compares two values in jq's order (null, false, true, numbers, strings, arrays, objects)
and returns -1, 0, or 1.

```luau
print(Json.compare(1, "a"), Json.compare({ 1, 2 }, { 1 }), Json.compare(Json.null, false)) --> -1	1	-1
```

### `Json.setRegex(api)`

Sets the regex engine the regex builtins use: regex's API, which json requires
itself when regex is loaded. Without one, `test`, `match`, `capture`, `scan`,
`splits`, `split/2`, `sub`, and `gsub` raise `test needs the regex mod`.

## Limits

`Json.limits` holds the defaults for calls that don't pass their own limits. It is shared
by every mod that uses json, so set limits for your calls with the options above
(`maxDepth`, `maxBytes`, `maxSteps`, `maxResults`, `maxFilterDepth`, `maxFilterBytes`)
rather than change the table.

| Key | Default | |
|---|---|---|
| `depth` | 512 | Arrays and objects inside each other. |
| `textBytes` | 1,048,576 | The longest JSON text `decode` reads. |
| `outputBytes` | 1,048,576 | The longest JSON text `encode` writes, and the longest string a query makes. |
| `steps` | 2,000,000 | Query steps per call, compiling included, usually 100 to 400 ms. |
| `results` | 10,000 | Query results per call. |
| `filterDepth` | 256 | Brackets, pipes, and operators inside each other in a filter. |
| `filterBytes` | 65,536 | The longest filter text `compile` takes. |

```luau
print(Json.limits.depth, Json.limits.textBytes, Json.limits.outputBytes, Json.limits.steps, Json.limits.results, Json.limits.filterDepth, Json.limits.filterBytes)
--> 512	1048576	1048576	2000000	10000	256	65536
```

## Errors

Errors are tables raised with `error`, with `kind` and `message`; `tostring(e)` gives the
message. `Json.isError(e)` tells them from other errors.

| Kind | When |
|---|---|
| `SyntaxError` | Bad JSON text (with `position`) or a bad filter. |
| `TypeError` | A value of the wrong kind: one JSON can't hold, a filter that isn't a string. |
| `RangeError` | Past a limit. |
| `Budget` | A query past its step budget. |
| `QueryError` | An error raised by a query, with the raised value in `value`. |
