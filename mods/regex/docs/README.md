# Regex

Share code: `d36-h98-m63`.
View [In-Game](steam://run/2199420//?galleryMod=d36-h98-m63) or in the [Gallery](https://brickadia.com/gallery/d36-h98-m63).

Regex adds JavaScript regular expressions to gates and server Luau. It has nine
gates in the **Text - Regex** category and a Lua module, `regex.luau`, with the same API
as JavaScript's `RegExp`: `test`, `exec`, `lastIndex`, the flags `d g i m s u y`, and the
string methods that take a regular expression (`match`, `matchAll`, `search`,
`replace`, `replaceAll`, `split`), plus `RegExp.escape`.

The engine is written in Luau, with no native code.

The [Lua API](api.md) page lists every function and property, for scripts and other mods.

## Quick start

To check whether a text matches a pattern:

1. Place a **Regex Test** gate.
2. Set its **Pattern** to `^\d{3}-\d{4}$`. Write it without the slashes around it.
   Leave **Flags** empty.
3. Wire a string output (for example a text input or the output of **Concatenate**)
   into **Input**.
4. Wire **Matched** to whatever should react. It is on when the text is three digits, a
   dash, then four digits.

If the pattern has a mistake, **Matched** stays off and **Error** says what is wrong,
for example `Invalid regular expression: /(/: Unterminated group`.

To pull pieces out of a text, use **Regex Match**. Wire an **Array Var Ref** into
**Groups**, pulse **Exec**, and read the groups from the array after **Exec Out**.
For a pattern like `(?<year>\d{4})-(?<month>\d\d)` on `due 2027-01`, **Match** is
`2027-01`, **Index** is 4, and the array holds `2027` and `01`. If you wire a
**Map Var Ref** into **Named Groups**, the map gets `year` and `month`.

## Use it from your mod

Add regex to your `bundle.json` dependencies, so the game loads it before your mod:

```json
{ "modId": "regex", "version": ">=0.2.0", "type": "Required", "order": "After" }
```

Require its API once, at the top of your `server/server.luau` (see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)):

```luau
local Regex = require("@regex/server/api")
print(Regex.replace("1-2 and 3-4", Regex.new("(\\d+)-(\\d+)", "g"), "$2-$1")) --> 2-1 and 4-3	2
print(Regex.new("^a+$", ""):test("aaa")) --> true
print(Regex.escape("1+1=2?")) --> \x31\+1\x3d2\?
```

Every mod gets the same table, and the game freezes it, so `Regex.limits` can't be
changed. To use other limits for some calls, pass them as options (see the
[Lua API](api.md#limits-and-the-budget)).

## How the gates run

- **Pure gates** (Test, Search, Replace, Replace All, Escape and Check) have no Exec.
  They work out their outputs again whenever an input changes, and also when a world
  loads.
- **Exec gates** (Match, Match All and Split) run when **Exec** is pulsed. They write
  their results into the Array Var or Map Var wired to them, then pulse **Exec Out**.
  The game does not let a gate change an array while it is running, so these gates
  write the array, set their other outputs and pulse **Exec Out** on the next tick. A
  gate wired after **Exec Out** always sees the new values. With no array or map
  wired, they finish in the same tick.
- When something goes wrong (a bad pattern, bad flags, a pattern too complex for the
  input), every output goes back to its default and **Error** says why. **Error** is
  empty when everything worked.
- Exec gates pulse **Exec Out** after every run, whether it worked or not. **Failed**
  is true when the run failed and false when it worked; it and the other outputs are
  set before **Exec Out** fires, in the same tick as the array writes.
- Indices count characters (Unicode code points) from 0, as the game's string gates
  (Length, Substring, Find) do. JavaScript counts UTF-16 units instead, which only
  differs after a character outside the Basic Multilingual Plane, such as most emoji.

## Gates

Every gate except Escape takes **Pattern** (the expression, without slashes) and
**Flags** (letters from `dgimsuy`, such as `gi`; empty uses none).

| Gate | Like JavaScript | Kind | Inputs | Outputs |
|---|---|---|---|---|
| Regex Test | `re.test(s)` | pure | Pattern, Flags, Input | Matched, Error |
| Regex Search | `s.search(re)` | pure | Pattern, Flags, Input | Index, Error |
| Regex Match | `re.exec(s)` | exec | Pattern, Flags, Input, Start Index, Groups, Named Groups | Matched, Match, Index, End Index, Next Index, Error |
| Regex Match All | `s.matchAll(re)` | exec | Pattern, Flags, Input, Matches, Indices, Group | Count, Error |
| Regex Replace | `s.replace(re, r)` | pure | Pattern, Flags, Input, Replacement | Output, Count, Error |
| Regex Replace All | `s.replaceAll(re, r)` | pure | Pattern, Flags, Input, Replacement | Output, Count, Error |
| Regex Split | `s.split(re, limit)` | exec | Pattern, Flags, Input, Limit, Parts | Count, Error |
| Regex Escape | `RegExp.escape(s)` | pure | Input | Output |
| Regex Check | `new RegExp(p, f)` | pure | Pattern, Flags | Valid, Group Count, Error |

Exec gates also have **Exec** in, and **Exec Out** and **Failed** out, as described in
[How the gates run](#how-the-gates-run).

### Regex Test

Checks whether Input contains a match of Pattern.

| Port | Type | Meaning |
|---|---|---|
| Matched | boolean out | Whether Input has a match. |
| Error | string out | Why the pattern or flags failed, or empty. |

With `g` or `y`, the search starts at 0 every time: the gate keeps no `lastIndex`.
With `y` the match must start at 0.

### Regex Search

Finds where the first match starts.

| Port | Type | Meaning |
|---|---|---|
| Index | integer out | Start of the first match in characters from 0; -1 when there is none. |
| Error | string out | Why the pattern or flags failed, or empty. |

### Regex Match

Finds the first match and outputs it with its position and groups.

| Port | Type | Meaning |
|---|---|---|
| Start Index | integer in | Where the search starts, in characters, when Flags has `g` or `y`. Ignored otherwise. |
| Groups | Array Var Ref in | Filled with each capture group's text. A group that did not take part is an empty string. |
| Named Groups | Map Var Ref in | Filled with the text of each named group that matched. Groups that did not take part are left out, so Map Has tells them apart. |
| Matched | boolean out | Whether a match was found. |
| Match | string out | The matched text. |
| Index | integer out | Start of the match in characters from 0; -1 when there is none. |
| End Index | integer out | End of the match, one past its last character; -1 when there is none. |
| Next Index | integer out | Where the next match starts looking: End Index, or End Index + 1 after an empty match, so a loop always moves on. 0 when there is no match. |
| Error | string out | Why the pattern or flags failed, or empty. |

To walk through every match, use `g`, wire **Next Index** back into **Start Index**, and
pulse **Exec** again after **Exec Out** until **Matched** turns off. With no match the
gate writes an empty list into Groups and an empty map into Named Groups.

### Regex Match All

Finds every match and writes them into arrays. `g` is added to Flags when it is missing.

| Port | Type | Meaning |
|---|---|---|
| Matches | Array Var Ref in | Filled with the text of each match. |
| Indices | Array Var Ref in | Filled with where each match starts, in characters from 0. |
| Group | integer in | Which capture group to collect from each match. 0 collects the whole match. A group that did not take part gives an empty string. |
| Count | integer out | How many matches were found. |
| Error | string out | Why the pattern or flags failed, or empty. |

Wires cannot carry nested arrays, so the gate collects one group at a time. To get
several groups, use one Match All per group, or Regex Match in a loop.

### Regex Replace and Regex Replace All

Replace puts **Replacement** in place of the first match, or of every match when Flags
has `g`. Replace All replaces every match and, as in JavaScript, fails with a TypeError
when Flags has no `g`.

| Port | Type | Meaning |
|---|---|---|
| Replacement | string in | The new text. `$1` to `$99` insert a group, `$<name>` a named group, `$&` the match, `` $` `` the text before it, `$'` the text after it and `$$` a dollar sign. |
| Output | string out | Input with the matches replaced. Output over 32,768 bytes (the most a string field keeps) is an error instead. |
| Count | integer out | How many matches were replaced. |
| Error | string out | Why the pattern or flags failed, or empty. |

### Regex Split

Splits Input at each match and writes the parts into an array.

| Port | Type | Meaning |
|---|---|---|
| Limit | integer in | The most parts to write. 0 (or less) writes them all. |
| Parts | Array Var Ref in | Filled with the parts, with the text of any capture groups between them, as in JavaScript. A group that did not take part is an empty string. The parts may hold 32,768 bytes in all; only groups that overlap can go past that. |
| Count | integer out | How many parts were written. |
| Error | string out | Why the pattern or flags failed, or empty. |

### Regex Escape

Escapes every character of Input that means something in a pattern, so the result
matches Input exactly, as JavaScript's `RegExp.escape` does. For example `a.b*` gives
`\x61\.b\*`; the first letter or digit is written as `\x..` so it cannot join a
preceding escape.

| Port | Type | Meaning |
|---|---|---|
| Input | string in | The text to escape. |
| Output | string out | Input as a pattern that matches exactly Input. |

Escaping takes steps from the budget like the other gates (see [Limits](#limits)), at
most about 49,000 for a full field. Output is empty when the escaped text would be longer
than the 32,768 bytes a text field holds, instead of being cut short.

### Regex Check

Checks a pattern without matching anything.

| Port | Type | Meaning |
|---|---|---|
| Valid | boolean out | Whether the pattern and flags are valid. |
| Group Count | integer out | How many capture groups the pattern has. |
| Error | string out | The SyntaxError message, or empty. |

## Support

The mod follows ECMAScript 2025's `RegExp`: its pattern syntax, its flags, and the `RegExp`
and `String` methods that take a pattern. A pattern with `\p{...}`, a modifier, or the `v`
flag gives a SyntaxError that says so. Lookbehind may be any length, and case-insensitive
matching uses simple case folding with `u` and uppercase mapping without it, as in
JavaScript.

| Area | Support | Missing |
|---|---|---|
| Groups and backreferences | 88% | Modifiers such as `(?i: )` and `(?-i: )` |
| Quantifiers | 100% | |
| Anchors and lookaround | 100% | |
| Character classes and escapes | 86% | `\p{...}` and `\P{...}` |
| The older web syntax (Annex B), without `u` | 100% | |
| Flags | 88% | `v`: set operations and strings in classes |
| `RegExp` objects | 91% | Subclasses (`Symbol.species`), and `compile` |
| `String` methods | 100% | |

Not in ECMAScript: [`Regex.toByte`](api.md#regextobytes-index) and
[`Regex.length`](api.md#regexlengths), for the code point indices, and the step budget
(see [Limits](#limits)).

### Differences from JavaScript

- Indices and lengths count code points, not UTF-16 units: see
  [How the gates run](#how-the-gates-run) and the [Lua API](api.md).
- Wire strings are UTF-8, so they cannot hold half of a surrogate pair. Without `u`,
  JavaScript can match one half of an emoji (with `.` or `[^a]`); here an emoji is always
  one character.
- With `u`, JavaScript tries zero-width matches between the two halves of a surrogate
  pair (a V8 quirk). The standard and this engine do not.
- There are no `Symbol` methods (`Symbol.match` and the rest; the `String` functions do
  their work), no subclasses, no `compile`, and no `RegExp.$1`: they have no Luau
  counterpart.

## Limits

| Limit | Default | What happens past it |
|---|---|---|
| Steps per call | 90,000 (about 6 ms) | Budget error: "Pattern too complex for this input". |
| Pattern length | 4,096 characters | SyntaxError. |
| Input length | 32,768 bytes | RangeError. This is also the most a string field holds. |
| Results | 10,000 matches or parts per call (Match All, Split, and Replace with `g`; in Lua also `match` with `g`) | RangeError. |
| Replace and Split output | 1 MiB from Lua; 32,768 bytes for the gates | RangeError. A string field keeps only its first 32,768 bytes. |
| Escape output | 32,768 bytes for the gate | Output is empty. |
| Loop repeats | about 2,800 to 5,000 for some loop bodies (see below) | Budget error. |
| Regex time per tick, for all gates | 4 ms | Later gates wait for the next tick. |

### Step budget

Some patterns take exponential time on some inputs. `(a+)+$` on thirty `a`s and a `!`
would try about a billion ways to split the `a`s. So the engine counts its work in steps
and gives up after 90,000. A step is one entry into one part of the pattern, plus one
for each character a loop takes and each group a loop saves. The engine runs about
14,000 to 16,000 steps per millisecond, so the budget is about 6 ms. A gate that hits
it shows `Pattern too complex for this input` in **Error**. Replace templates count too:
each match replaced takes one step, plus 8 for each `$` in the template and one for each 64
bytes of it. Split takes a step for each 64 characters it copies into the parts. In Match
All, Replace All and Split, each empty match takes 3 more steps. Escape takes a step for
every 2 bytes of input plus one for each character it escapes, or 2 steps per byte when
the input isn't UTF-8: 32 KB of punctuation costs about 49,000 steps (2.4 ms). A lookaround
takes one more step for every two groups inside it, and a search takes one for each 16
characters it passes over.

Ordinary patterns use far fewer steps: `(\w+)@(\w+)\.com` over a full 32 KB input takes
about 43,000 steps (3 ms) and stays inside the budget. Patterns that start with a
literal or a character class skip quickly to the places that can match.

A loop such as `(?:[^"\\]|\\.)*` or `(ab|cd)*`, whose body is a choice of fixed runs
of single characters (perhaps inside one group), repeats as often as the input and the
budget allow. Any other loop of a group, one that holds another loop, a lookaround, a
backreference or an inner group, goes one call deeper on each repeat and runs out of
call depth after about 2,800 to 5,000 repeats: `(\w+\s?)*` stops at about 3,300 words,
`(?:(a)b)*` at about 2,850. Past that it fails with the same Budget error.

To fix a Budget error, remove nested quantifiers (`(a+)+` matches the same as `a+`), and
make alternatives start differently (`(a|ab)*` becomes `(ab?)*`).

### Time per tick

All Regex gates share 4 ms of regex time per tick. Once it is spent, gates that need
to run wait for the next tick, in the order they asked. Pure gates keep their old outputs
until then, and exec gates pulse Exec Out once they have run. One call is never cut
short to fit the tick, so a single budget-breaking pattern can take about 6 ms of a tick,
plus up to 3 ms to compile a new 4,096-character pattern.

### Change the limits

Hosts change some of these limits for the whole server with the **Regex Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Pattern Steps | 90,000 | Steps one regex call may take before it fails with "Pattern too complex for this input". |
| Gate Time Per Tick | 4 ms | Time of each tick all Regex gates together may use. |

## Tests

Run the in-game tests from chat with `$ require("@lib_helpers/server/api").test("regex")` (see
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests)).

## Credits

The mod is under the MIT License, like the rest of the repo.

- The case-insensitive classes and the ID_Start and ID_Continue ranges in
  `server/re_tables.luau` (written by `tests/gen_tables.mjs`) are derived from the
  [Unicode Character Database](https://www.unicode.org/ucd/) (Unicode, Inc., Unicode
  License v3). The notice is in [`LICENSES/Unicode.txt`](../LICENSES/Unicode.txt).
- The parser in `server/re_parser.luau` is ported from `src/regexp/regexp-parser.cc` of
  [V8](https://v8.dev), the JavaScript engine in Node.js (the V8 project authors,
  BSD 3-Clause License): its scan for captures, its escapes, quantifiers, and group names,
  and its syntax errors, with V8's messages in the order V8 reports them. The license
  notice is in [`LICENSES/V8.txt`](../LICENSES/V8.txt) and at the top of
  `server/re_parser.luau`.
- Matching, `exec`, the string methods, and replacement templates follow the RegExp
  algorithms of [ECMA-262](https://tc39.es/ecma262/), the ECMAScript standard (Ecma
  International), such as RegExpBuiltinExec and GetSubstitution.
- Test data:
  - The expected results in `server/tests/hand.luau` and `server/tests/gen.luau` are those
    of [Node.js](https://nodejs.org) (MIT).
