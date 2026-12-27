# Lua API

Other mods require the API as `@lib_bignum/server/api` (see
[Use it from your mod](README.md#use-it-from-your-mod)); scripts inside lib_bignum
require the modules in `server/`. Both get the same tables.

```luau
local BigNum = require("@lib_bignum/server/api")
local Big, Decimal, Num = BigNum.Big, BigNum.Decimal, BigNum.Num
local Format, Idle, Value, Var = BigNum.Format, BigNum.Idle, BigNum.Value, BigNum.Var
```

| Table | What it is |
|---|---|
| [`Big`](#big) | Exact whole numbers of up to 10,000 digits. |
| [`Decimal`](#decimal) | Exact decimals with a set scale and rounding mode. |
| [`Num`](#num) | Approximate numbers up to 1e9007199254740992. |
| [`Format`](#format) | Display text and the reader for it. |
| [`Idle`](#idle) | Upgrade costs, buy max, offline earnings, percent. |
| [`Value`](#value) | The gates' text rules: exact or approximate by how the text is written. |
| [`Var`](#var) | Reads and changes the numbers kept in Vars and Map Vars, as the gates do. |

Values of all three number types never change once made; every operation returns a new
one. Errors are strings raised with `error(message, 0)`, so `pcall` gives the message
as it is shown here.

Where a function takes a number, it takes a value of its own type, a Luau number, an
`integer`, or text: `Big.add(1, "2")` is `3`.

## Big

A Big is a table of base 10^7 limbs held in doubles, with a metatable. Luau's `integer`
type wraps on overflow and was no faster for limbs, so it is not used.

### `Big.new(x, limits)`

Makes a Big from a Big, a whole Luau number, an `integer`, or text in base 10.
`limits` is optional (see [Limits](#limits)).

- Raises `Not a whole number: 1.5` for a fraction and `Not a finite number` for inf or
  nan; text as [`Big.parse`](#bigparsetext-base-limits) does.

### `Big.parse(text, base, limits)`

Reads digits in `base` (2 to 36, default 10; letters for digits past 9, either case).
Spaces around the text and one sign are allowed; nothing else. `limits` is optional
(see [Limits](#limits)).

```luau
print(Big.parse("ff", 16), Big.parse("-1010", 2), Big.parse(" 1234 "))  --> 255  -10  1234
```

- Raises `Not a number in base 10: "12a"`, `Number has more than 10,000 digits`, and
  `Base must be a whole number from 2 to 36`.

### `Big.tostring(a, base)`

Writes `a` in `base` (2 to 36, default 10), lowercase. `tostring(a)` is the same in
base 10.

```luau
print(Big.tostring(255, 16), Big.tostring(-255, 2))  --> ff  -11111111
```

### Arithmetic

| Function | Operator | Result |
|---|---|---|
| `Big.add(a, b)` | `a + b` | sum |
| `Big.sub(a, b)` | `a - b` | difference |
| `Big.mul(a, b)` | `a * b` | product; Karatsuba once both factors have 448 digits |
| `Big.divmod(a, b)` | | quotient rounded down, and remainder with the sign of b |
| `Big.div(a, b)` | `a // b` | quotient rounded down |
| `Big.mod(a, b)` | `a % b` | remainder with the sign of b |
| `Big.quotrem(a, b)` | | quotient rounded toward zero, and remainder with the sign of a |
| `Big.quot(a, b)` | | quotient rounded toward zero |
| `Big.rem(a, b)` | | remainder with the sign of a |
| `Big.neg(a)` | `-a` | |
| `Big.abs(a)` | | |
| `Big.pow(a, n)` | `a ^ n` | n a whole number at least 0 |
| `Big.powmod(a, n, m)` | | a^n modulo m, with the sign of m |
| `Big.sqrt(a)` | | the integer square root, rounded down |
| `Big.gcd(a, b)` | | the greatest common divisor, at least 0 |

```luau
local a = Big.new(-17)
print(Big.divmod(a, 5))    --> -4  3
print(Big.quotrem(a, 5))   --> -3  -2
print(a // 5, a % 5)       --> -4  3
print(Big.pow(2, 100))     --> 1267650600228229401496703205376
print(Big.powmod(4, 13, 497), Big.sqrt(Big.pow(10, 21)), Big.gcd(48, 180))  --> 445  31622776601  12
```

- `/` raises `Big has no / operator: use // (rounds down) or Big.quot (rounds toward zero)`.
- Division and remainder by zero raise `Division by zero`.
- A result past 10,000 digits raises `Result has more than 10,000 digits`.
- `Big.pow` raises `Exponent must not be negative` and `Exponent must be a whole number`.
- `Big.powmod` raises `Modulus must not be zero`, `Exponent must not be negative`, and
  `powmod takes a modulus of at most 300 digits` (or an exponent).
- `Big.sqrt` raises `Square root of a negative number`.
- `Big.gcd` runs Euclid's algorithm over limbs, so huge adversarial inputs (about 10,000
  digits) can take seconds in one call. A mod that takes untrusted input should bound its
  size or run the call in a task.

### Compare and test

| Function | Result |
|---|---|
| `Big.compare(a, b)` | -1, 0, or 1. `==`, `<`, `<=` work between Bigs. |
| `Big.eq(a, b)` | whether equal, taking any number form |
| `Big.min(a, b)`, `Big.max(a, b)` | the smaller or larger, as a Big |
| `Big.sign(a)` | -1, 0, or 1 |
| `Big.isZero(a)`, `Big.isEven(a)` | |
| `Big.digits(a)` | how many decimal digits (1 for zero) |
| `Big.isBig(x)` | whether x is a Big |

```luau
print(Big.compare(3, 5), Big.compare("10", 10), Big.new(3) < Big.new(5))  --> -1  0  true
print(Big.digits(Big.pow(10, 50)), Big.min(3, -4), Big.eq(3, "3"))      --> 51  -4  true
```

### Converting

| Function | Result |
|---|---|
| `Big.tonumber(a)` | the nearest Luau number; `inf` past 1.8e308 |
| `Big.format(a, style, digits, trim)` | [`Format.format`](#formatformatx-style-digits-trim) |
| `Big.parseFormatted(text)` | [`Format.parseBig`](#formatparsebigtext): `"1.5K"` is 1500 |
| `Big.groupDigits(n)` | `1234567` as `"1,234,567"` |
| `..` | concatenates as text |

`Big.ZERO`, `Big.ONE`, `Big.MAX_DIGITS` (10,000), `Big.MAX_POWMOD_DIGITS` (300), and
`Big.KARATSUBA_LIMBS` (64) are there to read.

### Limits

The functions that can make a long value take an optional table of limits as their last
argument: `Big.new`, `Big.parse`, `Big.add`, `Big.sub`, `Big.mul`, `Big.pow`,
`Big.powmod`, `Big.divmod`, `Big.div`, `Big.mod`, `Big.quotrem`, `Big.quot`, `Big.rem`,
`Big.format`, `Big.parseFormatted`, `Num.toBig`, `Num.format`, the [Format](#format)
functions, and the [Value](#value) functions. A limit left out of the table, or no table,
uses the module's default: `Big.MAX_DIGITS` for `maxDigits` and `Big.MAX_POWMOD_DIGITS`
for `maxPowmodDigits`.

| Field | Default | Bounds |
|---|---|---|
| `maxDigits` | `Big.MAX_DIGITS`, 10,000 | the digits of a value read or made |
| `maxPowmodDigits` | `Big.MAX_POWMOD_DIGITS`, 300 | the digits of powmod's modulus and exponent |
| `maxScale` | `Decimal.MAX_SCALE`, 1,000 | digits after the point, for the [Decimal](#decimal) functions that take a scale, and `Decimal.mul` |

```luau
local LIMITS = { maxDigits = 50000 }
local x = Big.pow(7, 40000, LIMITS)
print(Big.digits(x), Big.digitLimit(LIMITS))  --> 33804  50000
print(pcall(Big.pow, 7, 40000))  --> false  Result has more than 10,000 digits
```

Pass limits to every call that needs them instead of changing `Big.MAX_DIGITS`: every
mod that loads lib_bignum shares the module, so a changed default changes the calls of
every mod that passes no limits. Every gate passes its own fixed limits and is never
changed by it. Operators (`a * b`) always use the defaults.
`Big.digitLimit(limits)` and `Big.powmodLimit(limits)` give the limit a call with
`limits` uses. Bigger limits make the slow operations slower (see
[Limits](README.md#limits)); keep each call well under the game's 30 s hang check.

## Decimal

A Decimal is an exact coefficient (a Big) and a scale, the count of digits after the
point: 12.34 is 1234 at scale 2. Operations keep the scale exact, so 0.1 + 0.2 is 0.3.

Rounding modes, by name (`Decimal.MODES`):

| Mode | 2.5 | 3.5 | -2.5 | 2.4 | 2.6 |
|---|---|---|---|---|---|
| `half_even` (default) | 2 | 4 | -2 | 2 | 3 |
| `half_up` | 3 | 4 | -3 | 2 | 3 |
| `half_down` | 2 | 3 | -2 | 2 | 3 |
| `up` (away from zero) | 3 | 4 | -3 | 3 | 3 |
| `down` (toward zero) | 2 | 3 | -2 | 2 | 2 |
| `ceiling` | 3 | 4 | -2 | 3 | 3 |
| `floor` | 2 | 3 | -3 | 2 | 2 |

### `Decimal.new(x, scale, mode)`

Makes a Decimal from a Decimal, a Big, a Luau number (through its shortest text, so 0.1
is exactly 0.1), an `integer`, or text such as `"-12.345"` or `"1.5e-3"`. With `scale`,
rounds to that many digits after the point by `mode`.

```luau
print(Decimal.new("12.345", 2), Decimal.new("12.345", 2, "half_up"))  --> 12.34  12.35
print(Decimal.new("2.5", 0), Decimal.new("3.5", 0))                   --> 2  4
```

- Raises `Not a decimal number: "abc"`, `Scale must be a whole number from 0 to 1,000`,
  `Unknown rounding mode: nearest`, and `Number has more than 1,000 digits after the
  point`.

### Arithmetic and rounding

| Function | Result |
|---|---|
| `Decimal.add(a, b)`, `+` | at the larger scale |
| `Decimal.sub(a, b)`, `-` | at the larger scale |
| `Decimal.mul(a, b)`, `*` | at the sum of the scales |
| `Decimal.div(a, b, scale, mode)`, `/` | at `scale` (default: the larger scale), rounded by `mode` (default `half_even`) |
| `Decimal.round(a, scale, mode)` | rounded to `scale` digits |
| `Decimal.neg(a)`, `-a`, `Decimal.abs(a)` | |

```luau
print(Decimal.new("1.5") * Decimal.new("2.25"), Decimal.div(10, 3, 4), Decimal.div(2, 3, 4, "down"))  --> 3.375  3.3333  0.6666
print(Decimal.new("0.1") + Decimal.new("0.2"), Decimal.round(Decimal.new("2.675"), 2))  --> 0.3  2.68
```

- `Decimal.div` raises `Division by zero`.
- `Decimal.mul` raises `Product has more than 1,000 digits after the point: round a
  factor first`.

### Compare and convert

| Function | Result |
|---|---|
| `Decimal.compare(a, b)` | -1, 0, or 1, by value: 1.50 equals 1.5. `==`, `<`, `<=` work too. |
| `Decimal.eq`, `Decimal.min`, `Decimal.max`, `Decimal.sign`, `Decimal.isZero` | |
| `Decimal.tostring(a)` | every digit of the scale: `Decimal.new(1, 3)` is `1.000` |
| `Decimal.tonumber(a)` | the nearest Luau number |
| `Decimal.toBig(a, mode)` | a whole Big, rounded by `mode` (default `down`): -7.9 gives -7, or -8 with `floor` |
| `Decimal.fromParts(coef, scale)` | the Decimal coef × 10^-scale |
| `Decimal.isDecimal(x)` | |

`Decimal.MAX_SCALE` is 1,000, the default for `maxScale`: `Decimal.new`,
`Decimal.fromParts`, `Decimal.round`, `Decimal.mul`, and `Decimal.div` take limits as their
last argument (see [Limits](#limits)).

## Num

A Num is a mantissa m (a double, 1 ≤ |m| < 10) and a whole exponent e, standing for
m × 10^e, with e from -2^53 to 2^53. It is about as fast as plain doubles and covers
idle game sizes; it has about 16 significant digits.

What a Num stands for is the decimal its text shows: `Num.new("0.1")` is exactly 0.1,
and `Num.tostring` writes the mantissa with the fewest digits that read back the same.

Each result is within:

| Operation | Error at most |
|---|---|
| add, sub | 1e-14 × the larger input |
| mul, div, sqrt, fromBig | 1e-14 × the result |
| pow (x^y) | 1e-14 × max(1, \|y\|, \|log10 result\|) × the result |
| exp(t) | 1e-14 × max(1, \|t\|) × the result |
| log10, ln | 1e-14 × max(1, \|result\|) |
| floor, ceil, trunc | exact below 1e15, else 1e-15 × the result |
| compare, min, max, clamp, toBig, tonumber, from numbers | exact |

Rounding the base of x^y to 16 digits alone moves the answer by up to \|y\| × 1.1e-16
of itself, so no double-based number can do better for large powers.

### `Num.new(x)`

Makes a Num from a Num, a Luau number, an `integer`, a Big, a Decimal, or text in any
notation [`Format.parse`](#formatparsetext) reads.

```luau
print(Num.new(1500), Num.new("2.5K"), Num.new("4aa"), Num.new(0.1))  --> 1.5e3  2.5e3  4e81  1e-1
```

- Raises `Not a number: "abc"`, `Unknown suffix "Xy"`, and `Num out of range: past
  1e9007199254740992`. Text below 1e-9007199254740992 reads as 0.

`Num.parse(text)`, `Num.fromBig(b)`, and `Num.fromParts(m, e)` (m × 10^e, normalized;
`Exponent must be a whole number`) are the same for one kind of input.

### Arithmetic

| Function | Operator | Notes |
|---|---|---|
| `Num.add(a, b)`, `Num.sub(a, b)` | `+`, `-` | when the exponents differ by more than 17, the larger wins |
| `Num.mul(a, b)`, `Num.div(a, b)` | `*`, `/` | `Division by zero` |
| `Num.pow(a, y)` | `^` | y a Luau number or anything `Num.new` takes. Whole powers in the double range are exact (2^10 is 1024). |
| `Num.exp(t)`, `Num.pow10(t)` | | e^t and 10^t for a Luau number t |
| `Num.sqrt(a)` | | `Square root of a negative number` |
| `Num.log10(a)`, `Num.ln(a)` | | Luau numbers; `Logarithm of zero or a negative number` |
| `Num.log(a, base)` | | `Logarithm base must not be 1` |
| `Num.floor(a)`, `Num.ceil(a)`, `Num.trunc(a)` | | on the decimal the Num stands for |
| `Num.neg(a)`, `-a`, `Num.abs(a)` | | |

```luau
print(Num.new("1e300") * Num.new("1e300"), Num.new(2) ^ 10, Num.new(10) ^ 0.5)  --> 1e600  1.024e3  3.1622776601683795e0
print(Num.log10(Num.new("1e1000")), Num.exp(10000))                          --> 1000  8.806818225662921e4342
print(Num.floor(Num.new("12.5")), Num.ceil(Num.new("-12.5")), Num.floor(Num.new("-0.5")))  --> 1.2e1  -1.2e1  -1e0
```

- `Num.pow` raises `A negative base needs a whole exponent` and, for 0 to a negative
  power, `Division by zero`.
- Any result past 10 to the 2^53 raises `Num out of range: past 1e9007199254740992`;
  results below 10 to the -2^53 are 0.

### Compare and convert

| Function | Result |
|---|---|
| `Num.compare(a, b)` | -1, 0, or 1; `==`, `<`, `<=` work too |
| `Num.eq`, `Num.min`, `Num.max` | |
| `Num.clamp(a, low, high)` | `Clamp needs low at most high` |
| `Num.sign(a)`, `Num.isZero(a)`, `Num.isNum(x)` | |
| `Num.tonumber(a)` | the nearest Luau number; `inf` past 1.8e308 |
| `Num.toBig(a)` | the whole part as a Big, rounded toward zero; `Result has more than 10,000 digits` |
| `Num.parts(a)` | m and e |
| `Num.tostring(a)`, `tostring(a)` | `"<m>e<e>"`, or `"0"` |
| `Num.format(a, style, digits, trim)` | [`Format.format`](#formatformatx-style-digits-trim) |

```luau
print(Num.min("1e5", "2K"), Num.clamp("5e10", 0, "1e9"), Num.toBig(Num.new("1.2345e30")))  --> 2e3  1e9  1234500000000000000000000000000
```

`Num.ZERO`, `Num.ONE`, and `Num.MAX_EXPONENT` (9007199254740992) are there to read.

### Next to break_infinity.js

Num covers the same ground as break_infinity.js 2.0.0, the library many idle games use.
They agree on zero (mantissa 0, exponent 0), on dropping the smaller term of a sum when
the exponents differ by more than 17, and on the range: its limit is 9e15, this one's
2^53 (about 9.007e15). They differ where break_infinity.js gives up quietly:

| Case | break_infinity.js | Num |
|---|---|---|
| Past the top of the range | prints `Infinity` and goes on | raises `Num out of range` |
| Below the bottom | prints `0` | is 0 |
| sqrt or log of a negative, 0^-1, 1/0 | NaN | raises an error |
| Negative base, fractional power | NaN | raises an error |
| Sum precision | mantissas rounded to 14 digits | a full double |
| pow precision | "not guaranteed beyond 9 to 11 decimal places" | the table above |
| floor, ceil | through a double below 1e17 | exact on the decimal |
| Text | `1e+300`, `12345` below 1e21 | `1e300`, `1.2345e4` |
| Reading `"1.5K"` or `"4aa"` | not supported | supported |

## Format

### `Format.format(x, style, digits, trim)`

Writes x (a Big, a Num, a Luau number, or text in any notation) for display.

- `style`: a name or number, default `"suffix"`:

  | Number | Name | 1.23456e45 |
  |---|---|---|
  | 0 | `full` | `1234560000000000000000000000000000000000000000` |
  | 1 | `grouped` | `1,234,560,000,000,000,000,000,000,000,000,000,000,000,000,000` |
  | 2 | `suffix` | `1.23Qad` |
  | 3 | `scientific` | `1.23e45` |
  | 4 | `engineering` | `1.23e45` |
  | 5 | `letter` | `1.23o` |

- `digits`: significant digits, 1 to 30 (`Format.MAX_DIGITS`), default 3. Digits
  before the point are never dropped: 123,456 at 2 digits is `123K`.
- `trim`: when true, zeros at the end of the fraction are dropped: `1.50K` is `1.5K`.

Rounding is half up (away from zero), on the exact value of a Big and on the decimal a
Num stands for. A value that rounds up into the next tier moves to it: 999,950 is
`1.00M` and 999.96 is `1.00K`. Zero is `0` in every style.

```luau
print(Format.format(Num.new("1.23456e45"), "suffix", 5))   --> 1.2346Qad
print(Format.format(Num.new("1.5e40"), "letter", 3, true)) --> 15m
print(Format.format(999950), Format.format(Num.new("12.345")), Format.format(Num.new("0.01234")))  --> 1.00M  12.3  1.23e-2
print(Format.format(Big.new(999)), Format.format(Num.new("1.5e310")), Format.format(Num.new("1.5e305")))  --> 999  1.50e310  150Ce
print(Format.format(Num.new("-1234567.5"), "grouped"))    --> -1,234,568
```

In suffix and letter styles a Big under 1,000 is written as it is, a Num under 1,000
with `digits` significant digits, and a Num under 1 in scientific style. Suffix style
writes values from 1e306 in scientific style. Full and grouped round a Num to a whole
number.

- Raises `Style must be 0 to 5 or one of: full, grouped, suffix, scientific,
  engineering, letter`, `Digits must be a whole number from 1 to 30`, `Full style takes
  at most 10,000 digits`, and `Cannot format a boolean` (or other type).

### Suffixes and letters

A tier t stands for 10^(3t).

| Tier | Suffix | Tier | Suffix | Tier | Suffix |
|---|---|---|---|---|---|
| 1 (10^3) | K | 11 (10^33) | Dc | 21 (10^63) | Vg |
| 2 | M | 12 | Ud | 31 (10^93) | Tg |
| 3 | B | 13 | Dd | 41 | Qag |
| 4 | T | 14 | Td | 51 | Qig |
| 5 | Qa | 15 | Qad | 61 | Sxg |
| 6 | Qi | 16 | Qid | 71 | Spg |
| 7 | Sx | 17 | Sxd | 81 | Ocg |
| 8 | Sp | 18 | Spd | 91 | Nog |
| 9 | Oc | 19 | Ocd | 100 (10^300) | Nonog |
| 10 | No | 20 | Nod | 101 (10^303) | Ce, the last |

From Dc on, a unit prefix (U, D, T, Qa, Qi, Sx, Sp, Oc, No) goes before the tens name
in lowercase: Uvg is tier 22, Qatg tier 35. Letters count tiers in base 26 with no
end: `a` is tier 1, `z` tier 26 (10^78), `aa` tier 27 (10^81), `ab` 28, ... up to 11
letters. Suffixes are case sensitive, so `1.5K` is 1,500 and `1.5k` is letter `k`,
1.5e33.

### `Format.parse(text)`

Reads any number text: optional spaces and sign, digits with commas or underscores
between them, a fraction, then at most one of an exponent (`e10`, `E-5`), a suffix
(`K`, `2.5 Qa`), or letters (`4aa`).

- A whole number written in digits only gives a Big; anything else gives a Num.

```luau
print(Format.parse("1.5K"), Format.parse("1,234"), Format.parse("2.3e10"), Format.parse("12.0"))  --> 1.5e3  1234  2.3e10  1.2e1
```

- Raises `Not a number: "1.5.5"`, `Unknown suffix "Xy"`,
  `Exponent out of range: "1e1234567890123456789"`,
  `Num out of range: past 1e9007199254740992`, and `Number has more than 10,000 digits`.

### `Format.parseBig(text)`

Reads any number text as an exact Big: `"1.5K"` is 1500 and `"2e3"` is 2000.

- Raises `Not a whole number: "1.5"` when a fraction is left, and the errors of
  `Format.parse`.

### `Format.isExactText(text)`

Whether the text is written as an exact whole number, the form the gates keep exact.
`"1,000"` is, `"1e3"` is not.

## Idle

The idle helpers take any number form and return Nums.

### `Idle.cost(base, rate, owned, n)`

The price of the next n upgrades when one costs base × rate^owned and each costs rate
times the one before: base × rate^owned × (rate^n - 1) / (rate - 1), or base × n when
rate is 1. Near rate 1 it uses expm1, so 1.0001 is as exact as 2.

```luau
print(Idle.cost(10, 1.07, 5, 10), Idle.cost(10, 1, 0, 5))  --> 1.9378283000219065e2  5e1
```

- Raises `Rate must be a number above 0`, `Owned must be a whole number, at least 0`,
  and `Count must be a whole number, at least 0`. The result is within
  1e-13 × max(1, \|log10 cost\|) of the true cost.

### `Idle.buyMax(base, rate, owned, money)`

How many upgrades money buys at once, and what they cost together. Returns a Luau
number n and a Num.

```luau
print(Idle.buyMax(10, 1.07, 0, 1000))  --> 30  9.446078632374338e2
```

- cost(n) is never more than money, and cost(n + 1) is more, within 1e-12 of money.
- Raises `Rate must be at least 1 for buy max` and `Base must be above 0`.

### `Idle.offline(perSecond, seconds, capSeconds)`

What perSecond earns over seconds, or over capSeconds when that is smaller.

```luau
print(Idle.offline("1.5e30", 36000, 28800))  --> 4.32e34
```

- Raises `Seconds must be a number, at least 0` and `Cap must be a number, at least 0`.

### `Idle.percent(value, goal)`

value / goal × 100 as a Luau number, kept from 0 to 100.

```luau
print(Idle.percent("2.5e300", "1e301"), Idle.percent(50, 10))  --> 25  100
```

- Raises `Goal must be above 0`.

## Value

The rules the gates use for text (see
[Exact and approximate text](README.md#exact-and-approximate-text)). Each function
takes text or values and returns a Big when every input is exact, else a Num.

| Function | Result |
|---|---|
| `Value.read(x, limits)` | text to a Big or a Num; a whole Luau number below 2^53 is a Big |
| `Value.text(x)` | a Big's digits or a Num's text |
| `Value.isExact(x)` | whether x is a Big |
| `Value.add`, `Value.sub`, `Value.mul` | |
| `Value.divide(a, b, truncate, limits)` | quotient and remainder; for Nums the real quotient and 0 |
| `Value.power(base, exponent, modulus, limits)` | as the Big Power gate; `A modulus takes exact whole numbers only` |
| `Value.compare(a, b)` | -1, 0, or 1 |
| `Value.tonumber(a)` | a Luau number |

Every Value function takes an optional table of limits as its last argument (see
[Limits](#limits)).

```luau
print(Value.add("1,000", "2.5K"), Value.add("1000", "2500"), Value.power("2", "0.5"))  --> 3.5e3  3500  1.4142135623730951e0
```

## Var

Reads and changes numbers kept as text, or as whole game numbers, in the game's Vars and
Map Vars, with the same rules as Change Big Var and Spend Big Var (see
[Where the value lives](README.md#where-the-value-lives)). `var` is a Var's component, or a
Map Var's with `key` the key text; for a Var, `key` is `nil`. Changes join the same
queue as the gates' pulses: each runs after the changes already waiting for that value,
and `done` runs once the new value is written.

| Function | Result |
|---|---|
| `Var.get(var, key)` | the value, a Big or a Num, counting changes not yet written; a missing key is 0 |
| `Var.change(var, key, op, amount, done, limits)` | queues a change; op is `"set"`, `"add"`, `"subtract"`, `"multiply"`, or 0 to 3; `done(true, value)` or `done(false, reason)` |
| `Var.spend(var, key, amount, done, limits)` | queues a spend; `done(true, spent, value)` or `done(false, reason)` |
| `Var.compute(x, op, amount, limits)` | what a change would give from x, without a Var |

- `Var.get`, `Var.change`, and `Var.spend` raise `Wire a Var's Var Ref into Var, or a Map
  Var's Map Var Ref into Map with a Key` for anything but a Var or a Map Var,
  `Key must not be empty when Map is wired` for a Map Var without a key,
  `Key is longer than 256 bytes`, and `Key must be UTF-8 text without null characters`.
- `Var.get` reads a whole game number as that number, in a Var or in a Map Var holding
  numbers, and raises the errors of a value it can't read, such as `The Var holds the
  number 1.5, not a whole number. Set its value to text instead`. `done` gets those, `The
  Map Var holds numbers, not text, so it can't be changed. Set its values to text first`,
  and the errors of the arithmetic,
  `Operation must be 0 set, 1 add, 2 subtract or 3 multiply`, and
  `Amount must not be negative` (spend).
- `limits` (see [Limits](#limits)) defaults to the gates' own. A value is at most
  32,000 digits, which a Var's text can hold.
- Changes from Lua count toward the 10,000 changes that may wait at once (see
  [Limits](README.md#limits)), not toward any owner's 512. A `done` callback may queue
  more changes.

```luau
local Var, Value = BigNum.Var, BigNum.Value
-- coins: a Map Var's component, keyed by player name, holding "10000" for ExamplePlayer
Var.spend(coins, "ExamplePlayer", "2500", function(ok, spent, value)
    print(ok, spent, Value.text(value))  --> true  true  7500
end)
for _, player in Game.Players() do
    Var.change(coins, player.displayName, "add", 100)
end
```
