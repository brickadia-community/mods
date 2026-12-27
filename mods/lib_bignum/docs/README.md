# Big Numbers

Share code: `g0g-z7z-m5x`.
View [In-Game](steam://run/2199420//?galleryMod=g0g-z7z-m5x) or in the [Gallery](https://brickadia.com/gallery/g0g-z7z-m5x).

Big Numbers adds numbers of any size to gates and to server Luau, for idle games,
scores, and anything else that grows past what a regular number holds. It adds 15 gates
in the **Math - Big Numbers** category and a Lua API with four kinds of number:

- **Big**: exact whole numbers of up to 10,000 digits, with `+ - * // % ^`, integer
  square root, gcd, powers modulo a number, and text in bases 2 to 36.
- **Decimal**: exact decimals with a set number of digits after the point and a
  rounding mode you pick (half even, half up, half down, up, down, ceiling, floor).
- **Num**: a fast approximate number, a double mantissa and a whole exponent, reaching
  1e9007199254740992 (10 to the 2^53). About 16 significant digits.
- **Format**: display text such as `1.23M`, `1.23e45`, `12.3e45`, `4.5aa`, and
  `1,234,567`, and the reader that turns such text back into numbers.

There are also idle game helpers (upgrade costs, buy max, offline earnings, progress
percent). Big results are exact, and the gates give the same results as the Lua API.

The [Lua API](api.md) page lists every function, its errors, and examples.

## Quick start

Big numbers are kept as text in the game's own **Var** and **Map Var** gates, so they
save with the world like any other variable. The gates also read a Var holding a whole
number, such as the 0 a new Var starts with, and write it back as text.

To keep a score that grows without limit:

1. Place a **Var**. It starts at 0, which is the starting balance: set its value to
   `1000` to start with a thousand, or to text such as `1e30` for more than a game number
   holds exactly.
2. Place a **Change Big Var** gate and wire the Var's **Var Ref** output into its **Var**
   input. Set **Operation** to `1` (add) and **Amount** to `1.5K`.
3. Wire a pulse (a button, or a **Clock**) into its **Exec**. Each pulse adds 1,500.
4. To show the balance, wire the Var's **Value** output into the **Value** input of a
   **Big Format** gate and its **Text** into a text display. After three pulses it reads
   `4.50K`.
5. To spend from it, place a **Spend Big Var** gate, wire the same Var Ref into its
   **Var**, set **Amount**, and pulse **Exec**. **Spent** says whether there was enough.

To keep a balance for every player in one **Map Var**, wire its **Map Var Ref** output into
the **Map** input of Change Big Var and Spend Big Var instead, and wire the player's name
(or any text that tells players apart) into **Key**. A key the Map Var doesn't hold yet
starts at 0, so new players need no setup. To show one player's balance, read their key
with the game's **Map Var Get** gate and wire its **Value** into Big Format.

To work out a price, place an **Upgrade Cost** gate: **Base** `10`, **Rate** `1.15`,
**Owned** `25`, **Count** `1` gives **Cost** `3.2918952619789614e2` (329.19), and
**Big Format** writes that as `329`.

## Exact and approximate text

Every gate takes and gives numbers as text, so they wire into any string port.

- Text that is a whole number in digits is **exact**: `12345`, `-7`, `1,234,567`
  (commas or underscores may group the digits). Gates work on it exactly, up to 10,000
  digits.
- Any other number text is **approximate**: `1.5e300`, `2.5K`, `4aa`, `12.5`, `1e3`.
  Gates work on it as a Num, with about 16 significant digits.
- When either input of a gate is approximate, the result is approximate. Exact results
  are written as their digits, approximate ones as `<mantissa>e<exponent>`, such as
  `1.5e300` or `3.375e0`. Feed either back into any gate.
- An exact result of more than 10,000 digits fails. Write the input approximately
  (`1e5000` instead of a 1 and 5,000 zeros) to go further.
- Text the reader cannot read, or an empty string, fails with an Error such as
  `Not a number: "abc"`.

Suffixes are case sensitive: `K M B T Qa Qi Sx Sp Oc No Dc` and on (the table is in
the [Lua API](api.md#suffixes-and-letters)), while lowercase letters are letter
notation, where `a` is a thousand and `k` is 10^33. So `1.5K` is 1,500 but `1.5k` is
1.5e33.

## How the gates run

- **Pure gates** (all but the two below) have no Exec. They work out their outputs
  again when an input changes, and when a world loads.
- **Exec gates** (Change Big Var and Spend Big Var) run when **Exec** is pulsed. They
  pulse **Exec Out** after every run, whether it worked or not, and set **Failed** to
  true when the run failed.
- When something goes wrong, every output goes back to its default and **Error** says
  why. **Error** is empty when everything worked.
- The pure gates share 8 ms of time per tick. Gates past it wait for the next tick,
  oldest first; a pure gate keeps its old outputs until it runs.
- Long work, such as a 300-digit modular power (about 0.2 s) or a 10,000-digit divide,
  is spread over ticks: the pure gates' long work and the Var gates' changes share 4 ms
  per tick, and the outputs change when the work ends. An input that changes while a pure
  gate's work goes on starts it again with the new value. At most 1,000 pure gates can be
  working at once; more fail with an Error.

## Gates

| Gate | Kind | Inputs | Outputs |
|---|---|---|---|
| Big Add | pure | A, B | Result, Error |
| Big Subtract | pure | A, B | Result, Error |
| Big Multiply | pure | A, B | Result, Error |
| Big Divide | pure | A, B, Truncate | Quotient, Remainder, Error |
| Big Power | pure | Base, Exponent, Modulus | Result, Error |
| Big Compare | pure | A, B | Order, Less, Equal, Greater, Error |
| Big Min Max | pure | A, B | Min, Max, Error |
| Big Format | pure | Value, Style, Digits, Trim | Text, Error |
| Big Parse | pure | Text, Whole | Value, Exact, Error |
| Big to Number | pure | Value | Number, Error |
| Big Percent | pure | Value, Goal | Percent, Error |
| Upgrade Cost | pure | Base, Rate, Owned, Count | Cost, Error |
| Buy Max | pure | Base, Rate, Owned, Money | Count, Cost, Error |
| Change Big Var | exec | Exec, Var, Map, Key, Operation, Amount | Value, Exec Out, Failed, Error |
| Spend Big Var | exec | Exec, Var, Map, Key, Amount | Spent, Value, Exec Out, Failed, Error |

Big to Number, Big Percent, Upgrade Cost, and Buy Max are there because regular gates
need regular numbers, progress bars need a percent, and nearly every idle game prices
upgrades that way. Change Big Var and Spend Big Var change a value kept in a Var or a Map
Var, and any number of them can share one.

### Big Add, Big Subtract, Big Multiply

| Port | Type | Meaning |
|---|---|---|
| A, B | string in | The numbers. Default `0`. |
| Result | string out | A + B, A - B, or A × B. |
| Error | string out | Why the last run failed, or empty. |

### Big Divide

| Port | Type | Meaning |
|---|---|---|
| A, B | string in | A is divided by B. |
| Truncate | boolean in | Off: the quotient rounds down and the remainder has the sign of B (as Luau's `//` and `%`): -7 by 2 gives -4 and 1. On: the quotient rounds toward zero and the remainder has the sign of A: -3 and -1. |
| Quotient | string out | Whole when both are exact. When either is approximate, the real quotient (17 by `2e0` is `8.5e0`). |
| Remainder | string out | What is left over; `0` when either is approximate. |
| Error | string out | `Division by zero` when B is 0. |

### Big Power

| Port | Type | Meaning |
|---|---|---|
| Base | string in | The number to raise. |
| Exponent | string in | A whole number at least 0 keeps an exact Base exact. A fraction, a negative, or an approximate exponent gives an approximate result (`2` to `0.5` is `1.4142135623730951e0`). |
| Modulus | string in | Empty for a plain power. When set, Base, Exponent, and Modulus must be exact, Modulus and Exponent at most 300 digits, and the result is Base to Exponent modulo Modulus (4 to 13 modulo 497 is 445). |
| Result | string out | The power. |
| Error | string out | Why the last run failed, or empty. |

### Big Compare

| Port | Type | Meaning |
|---|---|---|
| A, B | string in | The numbers. An exact and an approximate number compare as two approximate ones. |
| Order | integer out | -1 when A < B, 0 when equal, 1 when A > B. |
| Less, Equal, Greater | boolean out | The same as three wires. |
| Error | string out | Why the last run failed, or empty. |

### Big Min Max

| Port | Type | Meaning |
|---|---|---|
| A, B | string in | The numbers. |
| Min, Max | string out | The smaller and the larger input, as written (`2K` stays `2K`). |
| Error | string out | Why the last run failed, or empty. |

### Big Format

| Port | Type | Meaning |
|---|---|---|
| Value | string in | The number to write. |
| Style | integer in | 0 full, 1 grouped, 2 suffix (default), 3 scientific, 4 engineering, 5 letters. |
| Digits | integer in | Significant digits, 1 to 30, default 3. Digits before the point are never dropped. |
| Trim | boolean in | Whether zeros at the end of the fraction are dropped (`1.50K` becomes `1.5K`). |
| Text | string out | The value written in Style. |
| Error | string out | Why the last run failed, or empty. |

For 1,234,567,890 with 3 digits:

| Style | Text |
|---|---|
| 0 full | `1234567890` |
| 1 grouped | `1,234,567,890` |
| 2 suffix | `1.23B` |
| 3 scientific | `1.23e9` |
| 4 engineering | `1.23e9` (12,345,678,901 is `12.3e9`) |
| 5 letters | `1.23c` |

Rounding is half up, on the exact value: 999,950 in suffix style is `1.00M`, not
`1000K`. Exact values under 1,000 are written as they are (`999`); approximate values
under 1,000 get Digits significant digits (`12.3`), and those under 1 are written in
scientific style (`1.23e-2`). Suffix style runs out at `Ce` (10^303) and writes larger
values in scientific style; letters have no end. Full and grouped round an approximate
value to a whole number and take at most 10,000 digits.

### Big Parse

| Port | Type | Meaning |
|---|---|---|
| Text | string in | Any number text: digits, commas, an exponent (`2.3e10`), a suffix (`1.5K`, `2 Qa`), or letters (`4aa`). |
| Whole | boolean in | Whether the result is an exact whole number: `1.5K` gives `1500`. Text with a fraction left over (`1.5`) then fails. |
| Value | string out | The number in the form the other gates use. |
| Exact | boolean out | Whether Value is exact. |
| Error | string out | Why the last run failed, such as `Unknown suffix "Xy"`. |

### Big to Number

| Port | Type | Meaning |
|---|---|---|
| Value | string in | The number. |
| Number | number out | The nearest regular number. Values past 1.8e308 fail; values below 4.9e-324 give 0. |
| Error | string out | Why the last run failed, or empty. |

### Big Percent

| Port | Type | Meaning |
|---|---|---|
| Value | string in | How far along. |
| Goal | string in | What counts as 100 percent; above 0. |
| Percent | number out | Value / Goal × 100, kept from 0 to 100. |
| Error | string out | Why the last run failed, or empty. |

### Upgrade Cost

The total price of Count more upgrades when the first costs Base and each one costs
Rate times the one before: Base × Rate^Owned × (Rate^Count - 1) / (Rate - 1), or
Base × Count when Rate is 1.

| Port | Type | Meaning |
|---|---|---|
| Base | string in | The price of the first upgrade. |
| Rate | number in | The growth per upgrade, above 0, such as 1.15. |
| Owned | integer in | How many are owned already. |
| Count | integer in | How many more to price. |
| Cost | string out | The total, approximate. |
| Error | string out | Why the last run failed, or empty. |

### Buy Max

| Port | Type | Meaning |
|---|---|---|
| Base, Rate, Owned | in | As for Upgrade Cost, but Rate must be at least 1. |
| Money | string in | What there is to spend. |
| Count | integer out | The most upgrades Money pays for, at most 2^53. |
| Cost | string out | What Count upgrades cost together, never more than Money. |
| Error | string out | Why the last run failed, or empty. |

### Change Big Var

| Port | Type | Meaning |
|---|---|---|
| Var | Component in | Wired from a Var's **Var Ref**. Leave it empty when Map is wired. |
| Map | Component in | Wired from a Map Var's **Map Var Ref**. Leave it empty when Var is wired. |
| Key | string in | With Map, the key whose value changes. |
| Operation | integer in | 0 set, 1 add (default), 2 subtract, 3 multiply. |
| Amount | string in | The number. |
| Value | string out | The value after the change. |
| Error | string out | Why the last run failed, such as `Wire Var or Map, not both`. |

### Spend Big Var

| Port | Type | Meaning |
|---|---|---|
| Var, Map, Key | in | The value to spend from, as for Change Big Var. |
| Amount | string in | What to take; not negative. |
| Spent | boolean out | Whether the value covered Amount and was lowered by it. Not having enough is not a failure. |
| Value | string out | The value after the run. |
| Error | string out | Why the last run failed, or empty. |

### Where the value lives

Wire exactly one of **Var** and **Map**; with Map, **Key** must not be empty. The value
is text in the form the other gates take (see
[Exact and approximate text](#exact-and-approximate-text)), and each change writes it
back the same way: `1500` for an exact number, `1.5e3` for an approximate one. A Var or
key may also hold a game number that is a whole number from -9,223,372,036,854,775,808 to
9,223,372,036,854,775,807 (what a 64-bit integer holds), such as the 0 a new Var starts
with: the gates read it as that number, and a change writes the new value back as text. A
key that Map doesn't hold yet counts as 0 and is added by the first change. A Key is at
most 256 bytes. In a Map Var keyed by numbers, Key must be a whole number such as `7`; other text,
and forms such as `007`, fail the run.

A run fails, and leaves the value as it was, when the Var holds a number that isn't a
whole number (a fraction, NaN, or an infinity), a whole number past that range, or
anything that is neither a number nor text, and when its text isn't a number (an empty
text included). The Error says which, such as `The Var holds the number 1.5, not a whole
number. Set its value to text instead`; the text `1.5` works. A Map Var holds values of
one type, and the game would turn a change's text among numbers into numbers and lose
digits, so a run on a Map Var holding numbers fails with `The Map Var holds numbers, not
text, so it can't be changed. Set its values to text first`.

Every pulse counts. Changes to one Var, or to one key of a Map Var, run one at a time in
the order of their pulses, and each one starts from the value the one before it left:
ten gates that each add 1 to the same Var in the same tick raise it by 10. Long math,
such as multiplying two 5,000-digit numbers, is spread over ticks, and the changes to the
same value wait for it. For a set order between gates, wire one gate's Exec Out into the
next one's Exec.

The game doesn't let gates write a Var while it runs them, so the new value is written
right after, in the same tick when there is time. **Value**, **Spent**, **Failed**, and
**Error** change and **Exec Out** fires once the value is written, so a gate wired to
Exec Out reads the new value. A gate pulsed again before then fires Exec Out once for
those pulses, and each pulse still changes the value.

Exec Out takes the place of the Value Changed output of earlier versions' Big Number
Var gate: wire the Exec Out of the gates that change a value into whatever should follow
the change.

## Limits

| Limit | Value | Why |
|---|---|---|
| Digits of an exact number | 10,000 | The slowest operations at this size (gcd 0.6 s, integer square root 0.3 s, divide 27 ms) stay far under the game's 30 s hang check. Lua callers can choose other limits per call (see [Limits](api.md#limits)). |
| Digits of a powmod modulus and exponent | 300 | The slowest powmod takes 0.2 s (0.9 s at 500 digits). |
| Digits after the point of a Decimal | 1,000 | |
| Num range | 1e-9007199254740992 to 9.99e9007199254740992 | Past the top fails with `Num out of range`; below the bottom gives 0. |
| Format Digits | 1 to 30 | |
| Time for the pure gates in one tick | 8 ms | Later gates wait for the next tick. |
| Time for long work and Var changes in one tick | 4 ms | The rest goes on in later ticks. |
| Var changes waiting at once | 10,000 | More fail with an Error. |
| Var changes of one owner waiting at once | 512 | More fail with an Error, so one owner can't hold up everyone else. PUBLIC's gates don't count toward it. |
| Vars and Map Var keys changing at once | 10,000 | Counts each Var and key with changes waiting or not yet written; more fail with an Error. |
| Key of a Map Var | 256 bytes | Longer keys fail with an Error. |
| Amount of a Var gate | 20,064 characters (4,064 for restricted owners) | Twice the digits a number may have, plus 64. Longer Amounts fail as soon as the gate is pulsed. |
| Time to read and write one Map Var | 2 ms per tick, on average | A Map Var is read and written whole. One that takes longer, such as one with tens of thousands of keys, is written every few ticks. The changes in between build on its last values, so another writer's change to the same key in that time can be lost, and Exec Out fires once a change is written. |
| Digits for restricted owners | 2,000 (100 for a powmod modulus and exponent) | Owners lib_helpers calls restricted (see [its limits](../../lib_helpers/docs/README.md#limits)). |

### Change the limits

Hosts change some of these limits for the whole server with the **Big Number Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Gate Time Per Tick | 8 ms | Time of each tick all pure Big Numbers gates together may use. |
| Long Work Time Per Tick | 4 ms | Time of each tick for the pure gates' long work and the Var gates' changes together. |

## Use it from your mod

Add lib_bignum to your `bundle.json` dependencies, so the game loads it before your mod:

```json
{ "modId": "lib_bignum", "version": ">=0.2.0", "type": "Required", "order": "After" }
```

Require its API once, at the top of your `server/server.luau` (see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)):

```luau
local BigNum = require("@lib_bignum/server/api")
local Big, Num, Format, Idle = BigNum.Big, BigNum.Num, BigNum.Format, BigNum.Idle

local gold = Big.new("123456789012345678901234567890")
print(gold * 1000 + 7)                  --> 123456789012345678901234567890007
print(Big.format(gold, "suffix"))       --> 123Oc
local perHour = Num.new("1.5e300") * 3600
print(perHour, Format.format(perHour, "letter"))  --> 5.4e303  5.40cw
print(Idle.cost(10, 1.15, 25, 10))      --> 6.683771386840159e3
print(Idle.buyMax(10, 1.15, 25, "1e6")) --> 43  8.918555626459186e5
```

Every mod gets the same table. `BigNum.Var` reads and changes the values in Vars and Map
Vars the way the gates do (see the [Lua API](api.md#var)).

## Tests

Run the in-game tests from chat with a `$` line:

```luau
$ require("@lib_helpers/server/api").test("lib_bignum")
```

It gives the summary line with the time, and the first failures (see
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests)).

## Credits

The mod is under the MIT License, like the rest of the repo.

- `Num` follows the design of [break_infinity.js](https://github.com/Patashu/break_infinity.js)
  by Patashu (MIT): a double mantissa and a separate exponent. `Idle.cost` and
  `Idle.buyMax` answer what its `sumGeometricSeries` and `affordGeometricSeries` answer.
- `Big` divides with Donald Knuth's Algorithm D (*The Art of Computer Programming*,
  volume 2, section 4.3.1) and multiplies long numbers with Anatoly Karatsuba's method.
  `server/idle.luau` keeps small values exact with William Kahan's forms of `expm1` and
  `log1p`.
- The suffixes (K, M, B, T, Qa, Qi, ... Dc, Ud, Vg, Ce) shorten the short-scale names of
  the powers of 1,000 (thousand, million, ... centillion), as idle games commonly do; the
  letter notation (a, b, ... z, aa) is another idle-game convention.
- Test data:
  - Reference answers from Python's integers and its `decimal` and `fractions` modules
    ([CPython](https://github.com/python/cpython), Python Software Foundation License
    Version 2).
  - Reference answers from [mpmath](https://mpmath.org) (Fredrik Johansson and mpmath
    contributors, BSD 3-Clause License).
