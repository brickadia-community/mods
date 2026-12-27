# Lua API

Other mods require the API as `@regex/server/api` (see
[Use it from your mod](README.md#use-it-from-your-mod)); scripts inside regex
require `server/regex.luau`. Both get the same table.

```luau
local Regex = require("@regex/server/api")

local re = Regex.new("(?<y>\\d{4})-(?<m>\\d\\d)", "g")
local m = re:exec("due 2027-02, paid 2027-01")
print(m[0], m.index, m.groups.y)   --> 2027-02  4  2027
print(re.lastIndex)                --> 11
```

The API follows JavaScript's `RegExp` and its string methods. The functions that are
string methods in JavaScript take the string first: `s.replace(re, r)` is
`Regex.replace(s, re, r)`. [The overview](README.md) covers the syntax and the limits.

## Differences from JavaScript

- Indices count code points from 0, not UTF-16 units. In `"😀a"` the `a` is at 1
  here and at 2 in JavaScript. Use [`Regex.toByte`](#regextobytes-index) to turn an
  index into a byte position for `string.sub`, and [`Regex.length`](#regexlengths) for a
  length in the same units.
- Match lists start at 0. A match table holds the whole match at `[0]` and the
  groups at `1..n`. A group that did not take part is `nil` (JavaScript's `undefined`),
  so use `m.n` and not `#m` to count the groups.
- Strings are UTF-8. Without the `u` flag, JavaScript can match half of an emoji;
  here an emoji is always one character. Bytes that are not valid UTF-8 read as U+FFFD.
- Errors are tables, raised with `error`. See [Errors](#errors).
- Every call has a step budget, so a pattern like `(a+)+$` raises a Budget error
  instead of freezing the server.
- `\p{...}`, the `v` flag and modifiers like `(?i: )` are not supported. They raise a
  SyntaxError that says so.

## Compile a pattern

### `Regex.new(source, flags)`

Compiles a pattern, as `new RegExp(source, flags)` does.

- `source` (string): the pattern, without slashes.
- `flags` (string, optional): letters from `dgimsuy`, each at most once. Default `""`.
- Returns a RegExp object with `lastIndex` 0.
- Raises a SyntaxError for a bad pattern or flags, or a pattern longer than
  `Regex.limits.patternLength`, and a TypeError when an argument is not a string.

Compiled programs are cached (256 entries and 65,536 bytes of pattern text, least
recently used first out), so calling
`Regex.new` again with the same pattern and flags is cheap: a new RegExp object around
the cached program.

```luau
local ok, err = pcall(Regex.new, "(", "")
print(err.kind, err.message)  --> SyntaxError  Invalid regular expression: /(/: Unterminated group
```

### `Regex.check(source, flags)`

Checks a pattern without matching anything.

- Returns the number of capture groups.
- Raises the SyntaxError or TypeError that `Regex.new` would.

```luau
print(Regex.check("(a)(?<b>b)"))  --> 2
```

### `Regex.isRegExp(value)`

Returns whether `value` is a RegExp object made by `Regex.new`.

## RegExp objects

### Properties

| Property | Type | Meaning |
|---|---|---|
| `source` | string | The pattern as JavaScript shows it: `/` and line ends escaped, `(?:)` for an empty pattern. |
| `pattern` | string | The pattern exactly as given to `Regex.new`. |
| `flags` | string | The flags in JavaScript's order (`dgimsuy`). |
| `global` | boolean | `g` |
| `ignoreCase` | boolean | `i` |
| `multiline` | boolean | `m` |
| `dotAll` | boolean | `s` |
| `unicode` | boolean | `u` |
| `unicodeSets` | boolean | `v`; always false, since the `v` flag isn't supported. |
| `sticky` | boolean | `y` |
| `hasIndices` | boolean | `d` |
| `lastIndex` | number | Where `exec` and `test` start with `g` or `y`, in code points. Writable. |
| `groupCount` | number | How many capture groups the pattern has. |

`tostring(re)` gives `/source/flags`.

### `re:exec(s)`

Finds the next match, as `re.exec(s)` does.

- Without `g` or `y`, it searches from the start and leaves `lastIndex` alone.
- With `g`, it searches from `lastIndex`. With `y`, the match must start exactly at
  `lastIndex`. After a match `lastIndex` is the end of the match; after a miss it
  goes back to 0.
- Returns a [match table](#match-tables), or `nil` when there is no match.
- Raises a Budget error when the pattern is too complex for the input, and a
  RangeError when `s` is longer than `Regex.limits.inputBytes`.

```luau
local re = Regex.new("\\d+", "g")
while true do
  local m = re:exec("1, 22, 333")
  if not m then break end
  print(m[0], m.index)  --> 1 0, then 22 3, then 333 7
end
```

An empty match does not move `lastIndex` past itself. A loop over `exec` should add 1
to `lastIndex` after an empty match, as [`Regex.matchAll`](#regexmatchalls-re) does.

### `re:test(s)`

Returns whether `s` has a match. It moves `lastIndex` with `g` or `y`, as `exec` does.

```luau
print(Regex.new("^\\d{3}-\\d{4}$"):test("555-0199"))  --> true
```

## Match tables

`exec`, `matchAll` and `match` (without `g`) return tables like this:

| Field | Meaning |
|---|---|
| `[0]` | The matched text. |
| `[1]` .. `[n]` | Each capture group's text, or `nil` when the group did not take part. |
| `n` | The number of capture groups. |
| `index` | Where the match starts, in code points from 0. |
| `input` | The string searched. |
| `groups` | Only when the pattern has named groups: name to text (`nil` for a group that did not take part). |
| `indices` | Only with the `d` flag: `indices[k] = { start, end }` for the match (`k = 0`) and each group (`nil` when it did not take part), with `indices.groups` by name. |

When one name is used in different alternatives, `groups[name]` holds the one that
matched.

```luau
local m = Regex.new("(?<w>\\w+)(x)?", "d"):exec("hi there")
print(m[0], m[1], m[2], m.n)     --> hi  hi  nil  2
print(m.indices[0][1], m.indices[0][2], m.groups.w)  --> 0  2  hi
```

## String methods

In each function, `re` can also be a string. `match`, `matchAll` and `search` compile it
as a pattern (`matchAll` adds `g`), as JavaScript does. `replace`, `replaceAll` and
`split` match it as plain text.

### `Regex.match(s, re)`

As `s.match(re)`.

- Without `g`: the same as `re:exec(s)`.
- With `g`: a list of every matched string, or `nil` when there are none. `lastIndex`
  ends at 0. Raises a RangeError after `Regex.limits.results` matches.

```luau
print(table.concat(Regex.match("a1b22c333", Regex.new("\\d+", "g")), ","))  --> 1,22,333
```

### `Regex.matchAll(s, re)`

As `s.matchAll(re)`: an iterator over every match, each a [match table](#match-tables).

- `re` must have `g`, or it raises a TypeError, as JavaScript does.
- It runs on a copy of `re` that starts at `re.lastIndex`, and leaves `re` alone.
- After an empty match it moves on by one character. An empty match takes 3 steps more
  than the engine counts, as it does in `Regex.match` with `g`, `Regex.replace` with `g`
  and `Regex.split`.
- Each step has its own step budget. Wrap the loop in
  [`Regex.budget`](#regexbudgetoptions-fn-) to give the whole loop one budget.
- Raises a RangeError after `Regex.limits.results` matches.

```luau
for m in Regex.matchAll("x=1 y=2", Regex.new("(\\w)=(\\d)", "g")) do
  print(m[1], m[2])  --> x 1, then y 2
end
```

### `Regex.search(s, re)`

As `s.search(re)`: where the first match starts, in code points from 0, or -1. It
always searches from the start and leaves `lastIndex` as it was.

### `Regex.replace(s, re, replacement, options)`

As `s.replace(re, replacement)`. It replaces the first match, or every match when `re`
has `g`.

- `replacement` is either a template string or a function.
  - In a template, `$1` to `$99` insert a group, `$<name>` a named group, `$&` the
    match, `` $` `` the text before the match, `$'` the text after it and `$$` a dollar
    sign. A group that did not take part inserts nothing.
  - A function is called as `fn(match, p1, ..., pn, index, input, groups)` for each
    match, where `groups` is passed only when the pattern has named groups, as in
    JavaScript. Its return value goes through `tostring`.
- `options` (table, optional): `steps` and `outputBytes` for this call, in place of
  [`Regex.limits`](#regexlimits). Either can be left out. Inside
  [`Regex.budget`](#regexbudgetoptions-fn-), the call uses the budget's steps.
- Returns the new string and the number of matches replaced.
- With `g`, raises a RangeError after `Regex.limits.results` matches. It also raises a
  RangeError when the new string would be longer than `outputBytes`.
- Templates count against the step budget: each match replaced takes one step, plus 8
  for each `$` in the template and one for each 64 bytes of it.

```luau
local re = Regex.new("(?<y>\\d{4})-(?<m>\\d\\d)", "g")
print(Regex.replace("2027-02 and 2027-01", re, "$<m>/$<y>"))  --> 02/2027 and 01/2027  2
print(Regex.replace("a-b", "-", function(m) return "+" end))   --> a+b  1
local ok, err = pcall(Regex.replace, "aaa", "a", "bb", { outputBytes = 3 })
print(ok, err.message)  --> false  Output longer than 3 bytes
```

### `Regex.replaceAll(s, re, replacement, options)`

As `s.replaceAll(re, replacement)`: like `replace`, but it always replaces every match,
with the same limits. A RegExp without `g` raises a TypeError, as JavaScript does. A string `re` replaces every
time it appears.

### `Regex.split(s, re, limit)`

As `s.split(re, limit)`.

- Returns a list of the parts. The text of each capture group goes in between the
  parts, as JavaScript does; a group that did not take part leaves a `nil` hole, and the
  list's `n` field counts every entry.
- `limit` (number, optional): the most entries to return. Default: all. It is read as
  JavaScript reads it (ToUint32), so -1 also means all, and NaN or an infinity gives an
  empty list.
- Raises a RangeError after `Regex.limits.results` parts, or when the parts would hold
  more than `Regex.limits.outputBytes` bytes in all (or the budget's `outputBytes`, inside
  [`Regex.budget`](#regexbudgetoptions-fn-)). Only capture groups that overlap can go past
  the input's length.
- Each part copied takes a step for each 64 characters of it.

```luau
local parts = Regex.split("a, b,c", Regex.new(",\\s*"))
print(parts.n, parts[1], parts[3])  --> 3  a  c
```

### `Regex.escape(s)`

As `RegExp.escape(s)`: `s` with every character that means something in a pattern
escaped, so the result matches exactly `s`. A leading letter or digit is written as
`\x..`. It takes steps from the budget as the other calls do: one for every 2 bytes of
`s` and one for each character escaped, or 2 per byte when `s` isn't UTF-8.

```luau
print(Regex.escape("1.5*"))  --> \x31\.5\*
```

## Indices and lengths

### `Regex.toByte(s, index)`

Turns a code point index (from 0, as in `m.index`) into a byte position for
`string.sub` (from 1). An index past the end gives `#s + 1`.

```luau
local s = "😀ab"
local m = Regex.new("b"):exec(s)
print(m.index, Regex.toByte(s, m.index))  --> 2  6
```

### `Regex.length(s)`

The number of code points in `s`, the unit indices count in.

## Errors

Failures are raised with `error` as RegexError tables:

| Field | Meaning |
|---|---|
| `kind` | `"SyntaxError"`, `"TypeError"`, `"RangeError"` or `"Budget"`. |
| `message` | JavaScript's message where JavaScript has one, such as `Invalid regular expression: /a{2,1}/: numbers out of order in {} quantifier`. |

`tostring(err)` gives `"kind: message"`.

| Kind | When |
|---|---|
| SyntaxError | A bad pattern or flags, an unsupported feature, or a pattern over the length limit. |
| TypeError | A wrong argument type, `matchAll` or `replaceAll` with a RegExp that has no `g`. |
| RangeError | An input over `Regex.limits.inputBytes`, more results than `Regex.limits.results`, or replace or split output over `Regex.limits.outputBytes`. |
| Budget | The call ran out of steps or call depth ("Pattern too complex for this input"), or compiling ran out of work ("Pattern too complex to compile"). |

### `Regex.isError(value)`

Returns whether `value` is a RegexError.

### `Regex.newError(kind, message)`

Makes a RegexError, for code that wants to raise errors in the same form.

```luau
local ok, err = pcall(function()
  return Regex.new("(a+)+$"):test(string.rep("a", 30) .. "!")
end)
if not ok and Regex.isError(err) and err.kind == "Budget" then
  print(err.message)  --> Pattern too complex for this input
end
```

## Limits and the budget

### `Regex.limits`

The limits every call uses. The game freezes the table, so it can't be changed:

| Field | Default | Meaning |
|---|---|---|
| `steps` | 90,000 | Steps per call before a Budget error. About 6 ms of work (about 14,000 to 16,000 steps per millisecond). |
| `compileSteps` | 100,000 | Work compiling one pattern may take before a Budget error ("Pattern too complex to compile"). A 4,096-character pattern takes 2 to 3 ms. |
| `patternLength` | 4,096 | Most characters in a pattern. |
| `inputBytes` | 32,768 | Most bytes in an input string. |
| `results` | 10,000 | Most matches or parts from one call: `matchAll`, `split`, and `match`, `replace` or `replaceAll` with `g`. |
| `outputBytes` | 1,048,576 | Most bytes `replace` or `replaceAll` may return, and most bytes in all the parts `split` returns. |

`Regex.limits` is one table, shared by every mod that uses regex. To use other
limits for some calls, pass them as options to [`Regex.budget`](#regexbudgetoptions-fn-),
`Regex.replace` or `Regex.replaceAll`. The Regex gates do that: each gate call runs in a budget with `steps` 90,000 (see
[the overview](README.md#limits)) and `outputBytes` 32,768, and leaves `Regex.limits` alone.

### `Regex.budget(options, fn, ...)`

Runs `fn(...)` so that every Regex call inside it shares one step budget, and returns
the first two values `fn` returns. Use it to cap a loop, such as one over `Regex.matchAll`.

- `options` (table, optional): `steps` and `outputBytes` for the calls inside, in place
  of [`Regex.limits`](#regexlimits). Leave it out to call `Regex.budget(fn, ...)`.
- A budget inside another budget shares the outer one's steps.
- `fn` can wait. Calls other scripts make meanwhile have their own budget, but if one of them is
  still waiting when `fn` goes on, the rest of `fn`'s calls may each get a new one.
- Calls in a coroutine or task that `fn` starts don't share the budget. Each gets its own.

```luau
local words = {}
Regex.budget({ steps = 200000 }, function()
  for m in Regex.matchAll(text, Regex.new("\\w+", "g")) do
    table.insert(words, m[0])
  end
end)
```

## Compile cache

### `Regex.cacheSize()`

The number of compiled programs in the cache (at most 256).

### `Regex.clearCache()`

Empties the cache. RegExp objects made before keep working.
