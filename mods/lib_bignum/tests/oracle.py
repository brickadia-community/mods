"""Seeded oracle corpora for lib_bignum, and a driver that runs them in the game.

usage:
  python -I oracle.py gen <suite> <seed> <count> <out dir>
  python -I oracle.py run <corpus dir> <harness dir> <lib_bignum dir>

Suites: big, bases, divzero, decimal, num, idle, format (see the gen_* functions).
gen writes chunk files of tab-separated cases (op, arguments, expected digest).
run bundles tests/oracle_runner.luau with the mod's server modules, sends each chunk to
the harness (a folder whose in/ takes <name>.luau files and whose out/ gets <name>.json),
waits for the result, and checks Num results against mpmath. It prints one summary line
per chunk and exits 1 when any case differs.

Python's own int, decimal and fractions modules and mpmath are the references. Operand
specs expand to digit strings as in oracle_runner.luau (expand), so a case stays small
even when its values have 10,000 digits.
"""

import json
import math
import os
import random
import sys
import time
from decimal import Decimal, Context, ROUND_HALF_EVEN, ROUND_HALF_UP, ROUND_HALF_DOWN, ROUND_UP, ROUND_DOWN, ROUND_CEILING, ROUND_FLOOR

sys.set_int_max_str_digits(0)

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

MAX_DIGITS = 10000
MAX_POWMOD_DIGITS = 300
CHUNK_BYTES = 700_000
CHUNK_CASES = 4000

CAP = "!Result has more than 10,000 digits"
DIV0 = "!Division by zero"


def minstd_digits(seed, length):
    x = seed
    parts = []
    got = 0
    while got < length:
        x = (x * 48271) % 2147483647
        parts.append("%04d" % (x % 10000))
        got += 4
    return "".join(parts)[:length]


def expand(spec):
    neg = spec.startswith("-")
    if neg:
        spec = spec[1:]
    out = []
    for part in spec.split("+"):
        kind = part[0]
        if kind == "r":
            seed, length = part[1:].split(".")
            out.append(minstd_digits(int(seed), int(length)))
        elif kind == "n":
            out.append("9" * int(part[1:]))
        elif kind == "z":
            out.append("0" * int(part[1:]))
        else:
            out.append(part)
    return ("-" if neg else "") + "".join(out)


def val(spec):
    return int(expand(spec))


def digest(s):
    h = 0
    for ch in s.encode("utf-8"):
        h = (h * 31 + ch) % 2147483647
    return "%d:%d" % (len(s.encode("utf-8")), h)


def ndigits(v):
    return len(str(abs(v)))


def capped(v):
    if ndigits(v) > MAX_DIGITS:
        raise Fail(CAP)
    return v


class Fail(Exception):
    pass


def to_base(v, b):
    if v == 0:
        return "0"
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    neg = v < 0
    v = abs(v)
    out = []
    while v:
        v, d = divmod(v, b)
        out.append(digits[d])
    if neg:
        out.append("-")
    return "".join(reversed(out))


def to_base_fast(v, b):
    if b == 10:
        return str(v)
    if b in (2, 8, 16):
        s = format(abs(v), {2: "b", 8: "o", 16: "x"}[b])
        return ("-" if v < 0 else "") + s
    # divide and conquer for big values in other bases
    if abs(v) < 10**300:
        return to_base(v, b)
    neg = v < 0
    v = abs(v)
    pows = [b]
    while pows[-1] ** 2 <= v:
        pows.append(pows[-1] ** 2)

    def rec(x, i, pad):
        if i < 0:
            s = to_base(x, b)
            return s.rjust(pad, "0") if pad else s
        hi, lo = divmod(x, pows[i])
        width = 2**i
        if hi == 0:
            return rec(lo, i - 1, pad)
        left = rec(hi, i - 1, pad - width if pad else 0)
        return left + rec(lo, i - 1, width)

    s = rec(v, len(pows) - 1, 0).lstrip("0") or "0"
    return ("-" if neg else "") + s


# ------------------------------------------------------------------------------------------
# operand specs


def log_digits(rng, hi=MAX_DIGITS):
    return max(1, min(hi, int(10 ** rng.uniform(0, math.log10(hi)))))


def spec_of(rng, digits):
    """A spec with at most `digits` digits, mostly random, sometimes a limb edge case."""
    r = rng.random()
    seed = rng.randrange(1, 2147483646)
    if digits <= 1:
        return str(rng.randrange(0, 10))
    if r < 0.70:
        return "%s+r%d.%d" % (rng.randrange(1, 10), seed, digits - 1)
    if r < 0.76:
        return "n%d" % digits
    if r < 0.82:
        return "1+z%d" % (digits - 1)
    if r < 0.86:
        return "1+z%d+1" % max(0, digits - 2) if digits >= 2 else "1"
    if r < 0.91:
        # zero limbs in the middle
        a = rng.randrange(1, digits)
        z = rng.randrange(0, digits - a + 1)
        rest = digits - a - z
        tail = "+r%d.%d" % (seed + 1, rest) if rest > 0 else ""
        return "%s+r%d.%d+z%d%s" % (rng.randrange(1, 10), seed, a - 1, z, tail) if a > 1 else "7+z%d%s" % (z, tail)
    if r < 0.95:
        # a run of nines under a random head
        a = rng.randrange(1, digits)
        return "%s+r%d.%d+n%d" % (rng.randrange(1, 10), seed, a - 1, digits - a) if a > 1 else "5+n%d" % (digits - 1)
    # multiple of 7 digits, top limb small or large
    k = max(1, digits // 7) * 7
    head = rng.choice(["1", "9999999", "5000000", "4999999"])
    return "%s+r%d.%d" % (head, seed, max(0, min(digits, k) - len(head)))


def signed(rng, spec, p_neg=0.4):
    if spec != "0" and rng.random() < p_neg and not spec.startswith("-"):
        return "-" + spec
    return spec


def special(rng):
    return rng.choice(["0", "1", "-1", "2", "-2", "9999999", "10000000", "-10000000", "n14", "1+z14", "-n7", "n21", "1+z20"])


def operand(rng, digits=None, p_special=0.06):
    if rng.random() < p_special:
        return special(rng)
    d = digits if digits is not None else log_digits(rng)
    return signed(rng, spec_of(rng, d))


# ------------------------------------------------------------------------------------------
# Big


def floordivmod(a, b):
    if b == 0:
        raise Fail(DIV0)
    return a // b, a % b


def truncdivmod(a, b):
    if b == 0:
        raise Fail(DIV0)
    q = abs(a) // abs(b)
    if (a < 0) != (b < 0):
        q = -q
    return q, a - q * b


def big_pow(a, e):
    if e < 0:
        raise Fail("!Exponent must not be negative")
    if e == 0:
        return 1
    if a in (0, 1):
        return a
    if a == -1:
        return -1 if e % 2 else 1
    if e * math.log10(abs(a)) > MAX_DIGITS + 2:
        raise Fail(CAP)
    return capped(a**e)


def big_powmod(a, e, m):
    if m == 0:
        raise Fail("!Modulus must not be zero")
    if e < 0:
        raise Fail("!Exponent must not be negative")
    if ndigits(m) > MAX_POWMOD_DIGITS:
        raise Fail("!powmod takes a modulus of at most %s digits" % MAX_POWMOD_DIGITS)
    if ndigits(e) > MAX_POWMOD_DIGITS:
        raise Fail("!powmod takes an exponent of at most %s digits" % MAX_POWMOD_DIGITS)
    return pow(a, e, m)


def big_sqrt(a):
    if a < 0:
        raise Fail("!Square root of a negative number")
    return math.isqrt(a)


def cmp_text(a, b):
    c = (a > b) - (a < b)
    t = lambda x: "true" if x else "false"
    return "%d,%s,%s,%s" % (c, t(a == b), t(a < b), t(a <= b))


def expect(fn):
    try:
        res = fn()
    except Fail as f:
        return str(f)
    return digest(res)


def gen_big(rng, count):
    cases = []
    weights = [
        ("add", 14), ("sub", 14), ("mul", 18), ("div", 7), ("mod", 7), ("divmod", 4), ("quot", 5), ("rem", 5),
        ("quotrem", 3), ("pow", 5), ("powmod", 2), ("sqrt", 5), ("gcd", 3), ("cmp", 6), ("mulkara", 2),
    ]
    ops = [w[0] for w in weights]
    ws = [w[1] for w in weights]
    for _ in range(count):
        op = rng.choices(ops, ws)[0]
        if op in ("add", "sub", "cmp"):
            a = operand(rng)
            if rng.random() < 0.15:
                b = a if rng.random() < 0.5 else ("-" + a if not a.startswith("-") else a[1:])
            else:
                b = operand(rng)
            x, y = val(a), val(b)
            if op == "add":
                e = expect(lambda: str(capped(x + y)))
            elif op == "sub":
                e = expect(lambda: str(capped(x - y)))
            else:
                e = expect(lambda: cmp_text(x, y))
            cases.append((op, a, b, e))
        elif op in ("mul", "mulkara"):
            da = log_digits(rng)
            db = log_digits(rng, max(1, MAX_DIGITS + 1 - da) if rng.random() < 0.9 else MAX_DIGITS)
            a, b = operand(rng, da), operand(rng, db)
            x, y = val(a), val(b)
            if op == "mul":
                e = expect(lambda: str(capped(x * y)))
                cases.append((op, a, b, e))
            else:
                # the Karatsuba path forced, with a small limit, must match the product
                if ndigits(x) + ndigits(y) - 1 > MAX_DIGITS:
                    continue
                limit = rng.choice([2, 3, 4, 8, 16])
                cases.append((op, a, b, str(limit), digest(str(x * y))))
        elif op in ("div", "mod", "divmod", "quot", "rem", "quotrem"):
            da = log_digits(rng)
            r = rng.random()
            if r < 0.6:
                db = log_digits(rng, da)
            elif r < 0.7:
                db = da
            else:
                db = log_digits(rng)
            a, b = operand(rng, da), operand(rng, db)
            if rng.random() < 0.08:
                # dividend just below or above a multiple of the divisor
                y = val(b) or 7
                q = val(operand(rng, max(1, min(MAX_DIGITS - ndigits(y), log_digits(rng)))))
                xv = q * y + rng.choice([-1, 0, 1])
                if ndigits(xv) > MAX_DIGITS:
                    xv = q
                a = str(xv)
            x, y = val(a), val(b)
            if op == "div":
                e = expect(lambda: str(floordivmod(x, y)[0]))
            elif op == "mod":
                e = expect(lambda: str(floordivmod(x, y)[1]))
            elif op == "divmod":
                e = expect(lambda: "%d,%d" % floordivmod(x, y))
            elif op == "quot":
                e = expect(lambda: str(truncdivmod(x, y)[0]))
            elif op == "rem":
                e = expect(lambda: str(truncdivmod(x, y)[1]))
            else:
                e = expect(lambda: "%d,%d" % truncdivmod(x, y))
            cases.append((op, a, b, e))
        elif op == "pow":
            a = operand(rng, log_digits(rng, 200))
            r = rng.random()
            if r < 0.7:
                xa = abs(val(a)) or 2
                top = max(1, int(MAX_DIGITS / max(math.log10(xa), 0.3)))
                ev = rng.randrange(0, top + 2)
            elif r < 0.85:
                ev = rng.randrange(0, 40)
            elif r < 0.95:
                ev = val(operand(rng, log_digits(rng, 30)))
            else:
                ev = -rng.randrange(1, 100)
            x = val(a)
            e = expect(lambda: str(big_pow(x, ev)))
            cases.append((op, a, str(ev), e))
        elif op == "powmod":
            dm = log_digits(rng, MAX_POWMOD_DIGITS + 30)
            de = log_digits(rng, MAX_POWMOD_DIGITS + 30)
            a = operand(rng, log_digits(rng, 1200))
            ex = operand(rng, de) if rng.random() < 0.95 else "-5"
            ex = ex.lstrip("-") if rng.random() < 0.97 else ex
            m = operand(rng, dm) if rng.random() < 0.97 else "0"
            x, y, z = val(a), val(ex), val(m)
            e = expect(lambda: str(big_powmod(x, y, z)))
            cases.append((op, a, ex, m, e))
        elif op == "sqrt":
            a = operand(rng)
            if rng.random() < 0.85:
                a = a.lstrip("-")
            if rng.random() < 0.1:
                # perfect squares and their neighbors
                r0 = val(operand(rng, max(1, log_digits(rng) // 2)))
                a = str(r0 * r0 + rng.choice([-1, 0, 1]))
            x = val(a)
            e = expect(lambda: str(big_sqrt(x)))
            cases.append((op, a, e))
        elif op == "gcd":
            da = log_digits(rng, 3000)
            a = operand(rng, da)
            b = operand(rng, log_digits(rng, 3000))
            if rng.random() < 0.3:
                g = val(operand(rng, log_digits(rng, 500))) or 3
                xa = val(operand(rng, log_digits(rng, 1000))) * g
                xb = val(operand(rng, log_digits(rng, 1000))) * g
                a, b = str(xa), str(xb)
            x, y = val(a), val(b)
            e = expect(lambda: str(math.gcd(x, y)))
            cases.append((op, a, b, e))
    # -1, 0 and 1 to exponents a double can't hold exactly, where only the lowest limb has
    # the parity
    for ev in (10**21 + 1, 10**21, 10**20 + 1, 10**20, 2**53 + 1, 2**53, 2**53 - 1, 10**299 + 7, 10**299 + 8):
        for a in ("-1", "0", "1"):
            cases.append(("pow", a, str(ev), expect(lambda: str(big_pow(int(a), ev)))))
    return cases


def gen_bases(rng, count):
    """tostring and parse in every base; parse also gets mixed case, signs, leading zeros,
    surrounding spaces, and invalid texts that must fail."""
    alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
    cases = []
    for base in range(2, 37):
        for i in range(count):
            v = val(signed(rng, spec_of(rng, log_digits(rng))))
            if i % 2 == 0:
                cases.append(("tostr", str(v), str(base), digest(to_base_fast(v, base))))
                continue
            core = to_base_fast(abs(v), base)
            if rng.random() < 0.3:
                core = "".join(c.upper() if rng.random() < 0.5 else c for c in core)
            if rng.random() < 0.1:
                core = "0" * rng.randrange(1, 5) + core
            sign = "-" if v < 0 else rng.choice(["", "", "", "+"])
            text = sign + core
            if rng.random() < 0.1:
                text = " " * rng.randrange(1, 3) + text + " " * rng.randrange(0, 3)
            expected = digest(str(v))
            if rng.random() < 0.12:
                bad = rng.choice([alphabet[base] if base < 36 else "!", "_", ".", "-", " ", "+"])
                if rng.random() < 0.15:
                    text = rng.choice(["", "-", "+", "   ", "+-5", "--1"])
                elif len(core) >= 2:
                    k = rng.randrange(1, len(core))
                    text = sign + core[:k] + bad + core[k:]
                else:
                    text = sign + core + (bad if bad not in (" ",) else "x" if base < 34 else "!")
                expected = "!"
            cases.append(("parse", text.replace(" ", "\\s"), str(base), expected))
    # at and past the digit cap
    for base in (2, 10, 16, 36):
        v = 10**MAX_DIGITS + rng.randrange(10**50)
        cases.append(("parse", to_base_fast(v, base), str(base), "!Number has more than 10,000 digits"))
        v = 10**MAX_DIGITS - 1
        cases.append(("parse", to_base_fast(v, base), str(base), digest(str(v))))
    # long runs of spaces, which a backtracking trim takes quadratic time over
    for base in (10, 16):
        cases.append(("parse", "\\s" * 16000 + "123" + "\\s" * 16000, str(base), digest(str(int("123", base)))))
        cases.append(("parse", "1" + "\\s" * 32000 + "x", str(base), "!"))
    return cases


def gen_divzero(rng, count):
    cases = []
    ops = ["div", "mod", "divmod", "quot", "rem", "quotrem"]
    for i in range(count):
        a = operand(rng)
        z = rng.choice(["0", "-0", "z5", "0+z20"])
        cases.append((ops[i % len(ops)], a, z, DIV0))
    return cases


# ------------------------------------------------------------------------------------------
# Decimal

from fractions import Fraction

BIGCTX = Context(prec=60000, Emax=10**9, Emin=-(10**9))
MODES = {
    "half_even": ROUND_HALF_EVEN, "half_up": ROUND_HALF_UP, "half_down": ROUND_HALF_DOWN,
    "up": ROUND_UP, "down": ROUND_DOWN, "ceiling": ROUND_CEILING, "floor": ROUND_FLOOR,
}
MAX_SCALE = 1000


def dval(arg):
    """'<spec>@<scale>' -> (coefficient, scale)"""
    spec, scale = arg.rsplit("@", 1)
    return val(spec), int(scale)


def dstr(coef, scale):
    sign = "-" if coef < 0 else ""
    digits = str(abs(coef))
    if scale == 0:
        return sign + digits
    digits = digits.rjust(scale + 1, "0")
    return sign + digits[:-scale] + "." + digits[-scale:]


def quantize_frac(frac, scale, mode):
    """frac (a Fraction) rounded to scale digits by mode, as a coefficient, through Python's
    decimal module: truncate to scale+1 digits and add a sticky digit when inexact."""
    t = frac * 10 ** (scale + 1)
    trunc = int(t)
    v = trunc * 10
    if t != trunc:
        v += 1 if frac > 0 else -1
    d = Decimal(v).scaleb(-(scale + 2), context=BIGCTX)
    q = d.quantize(Decimal(1).scaleb(-scale), rounding=MODES[mode], context=BIGCTX)
    sign, digits, exp = q.as_tuple()
    c = int("".join(map(str, digits)) or "0")
    return -c if sign else c


def dec_operand(rng, max_digits=60, max_scale=12):
    r = rng.random()
    if r < 0.05:
        return rng.choice(["0@0", "0@2", "1@0", "-1@2", "5@1", "-5@1", "25@2", "15@1"])
    digits = log_digits(rng, max_digits)
    scale = rng.randrange(0, max_scale + 1) if rng.random() < 0.9 else rng.randrange(0, MAX_SCALE + 1)
    spec = signed(rng, spec_of(rng, digits))
    if rng.random() < 0.2:
        # ends in 5 then zeros: rounding ties
        spec = signed(rng, "%s+r%d.%d+5+z%d" % (rng.randrange(1, 10), rng.randrange(1, 2**31 - 2), rng.randrange(0, 8), rng.randrange(0, 4)))
    return "%s@%d" % (spec, scale)


def dec_text(rng):
    sign = rng.choice(["", "", "-", "+"])
    ip = str(rng.randrange(0, 10 ** rng.randrange(0, 12)))
    fp = "".join(rng.choice("0123456789") for _ in range(rng.randrange(0, 12)))
    if rng.random() < 0.25:
        fp = fp + "5" + "0" * rng.randrange(0, 3)
    r = rng.random()
    if r < 0.1:
        text = sign + "." + (fp or "5")
    elif r < 0.15:
        text = sign + ip + "."
    else:
        text = sign + ip + ("." + fp if fp else "")
    if rng.random() < 0.1:
        text += "e%d" % rng.randrange(-8, 9)
    if rng.random() < 0.03:
        text = rng.choice(["", "abc", "1.2.3", "--1", "1e", ".", "+", "1,5", "e5"])
    return text


def dnew_expect(text, scale, m):
    try:
        d = Decimal(text.strip())
        if not d.is_finite() or text.strip() == "" or "_" in text:
            raise ValueError
        sign, digits, exp = d.as_tuple()
        c = int("".join(map(str, digits)) or "0")
        c = -c if sign else c
        frac = Fraction(c) * Fraction(10) ** exp
        target = int(scale) if scale != "" else max(0, -exp)
        return digest(dstr(quantize_frac(frac, target, m or "half_even"), target))
    except Exception:
        return "!"


# Decimal.new texts past the usual corpus: long runs of spaces, and powers of ten on both
# sides of the ones it keeps
DNEW_EXTRAS = [
    (" " * 16000 + "12.50" + " " * 16000, ""),
    ("1" + " " * 32000 + "x", ""),
    ("1e64", ""), ("1e65", ""), ("-3e700", ""), ("1e9000", ""), ("2.5e-3", "1000"), ("7", "1000"),
]


def gen_decimal(rng, count):
    cases = []
    ops = ["dnew", "dadd", "dsub", "dmul", "ddiv", "dround", "dcmp"]
    ws = [16, 12, 12, 12, 22, 20, 6]
    for _ in range(count):
        op = rng.choices(ops, ws)[0]
        mode = rng.choice(list(MODES))
        if op == "dnew":
            text = dec_text(rng)
            scale = rng.choice(["", str(rng.randrange(0, 10))])
            m = rng.choice(["", mode])
            cases.append((op, text, scale, m, dnew_expect(text, scale, m)))
            continue
        if op == "dround":
            a = dec_operand(rng)
            c, sc = dval(a)
            scale = rng.randrange(0, sc + 3)
            e = digest(dstr(quantize_frac(Fraction(c, 10**sc), scale, mode), scale))
            cases.append((op, a, str(scale), mode, e))
            continue
        a = dec_operand(rng)
        b = dec_operand(rng)
        if op == "ddiv" and rng.random() < 0.4:
            b = rng.choice(["2@0", "4@0", "8@0", "16@0", "20@1", "40@0", "25@2", "125@0", "3@0", "7@1", "-2@0", "6@0"])
        if op == "ddiv" and rng.random() < 0.03:
            b = rng.choice(["0@0", "0@3"])
        ca, sa = dval(a)
        cb, sb = dval(b)
        fa, fb = Fraction(ca, 10**sa), Fraction(cb, 10**sb)
        if op == "dadd":
            sc = max(sa, sb)
            e = digest(dstr(int((fa + fb) * 10**sc), sc))
        elif op == "dsub":
            sc = max(sa, sb)
            e = digest(dstr(int((fa - fb) * 10**sc), sc))
        elif op == "dmul":
            sc = sa + sb
            if sc > MAX_SCALE:
                e = "!Product has more than 1,000 digits after the point: round a factor first"
            else:
                e = digest(dstr(int(fa * fb * 10**sc), sc))
        elif op == "dcmp":
            e = digest(str((fa > fb) - (fa < fb)))
        else:
            scale = rng.choice(["", str(rng.randrange(0, 12))])
            m = rng.choice(["", mode])
            sc = int(scale) if scale != "" else max(sa, sb)
            if cb == 0:
                e = DIV0
            else:
                e = digest(dstr(quantize_frac(fa / fb, sc, m or "half_even"), sc))
            cases.append((op, a, b, scale, m, e))
            continue
        cases.append((op, a, b, e))
    for text, scale in DNEW_EXTRAS:
        cases.append(("dnew", text, scale, "", dnew_expect(text, scale, "")))
    return cases



# ------------------------------------------------------------------------------------------
# Num and Idle (checked against mpmath by num_ref.py when the results come back)

NUM_LIMIT = 2**53


def mant_text(rng):
    m = rng.uniform(1, 10)
    if m >= 10:
        m = 9.5
    r = rng.random()
    if r < 0.25:
        m = round(m, rng.randrange(0, 4))
        if m >= 10:
            m = 9.0
    s = repr(m)
    if s.endswith(".0"):
        s = s[:-2]
    return s


def exponent(rng):
    r = rng.random()
    if r < 0.4:
        return rng.randrange(-30, 31)
    if r < 0.65:
        return rng.randrange(-400, 401)
    if r < 0.8:
        return rng.randrange(-10**6, 10**6)
    if r < 0.9:
        return rng.randrange(-10**15, 10**15)
    return rng.choice([1, -1]) * (NUM_LIMIT - rng.randrange(0, 1000))


def num_operand(rng, e=None, p_neg=0.35):
    if rng.random() < 0.04:
        return rng.choice(["0", "1e0", "-1e0", "1e9007199254740992", "-9.999999999999998e9007199254740992", "1e-9007199254740992", "5e-1", "1e1"])
    sign = "-" if rng.random() < p_neg else ""
    return "%s%se%d" % (sign, mant_text(rng), exponent(rng) if e is None else e)


def neg_text(t):
    return t[1:] if t.startswith("-") else ("-" + t if t != "0" else t)


def gen_num(rng, count):
    cases = []
    ops = ["nadd", "nsub", "nmul", "ndiv", "npow", "nsqrt", "nlog10", "nln", "nexp", "nfloor", "nceil",
           "ncmp", "nmin", "nmax", "nclamp", "nfrombig", "ntobig", "nfromnumber", "ntonumber"]
    ws = [12, 10, 10, 8, 10, 4, 4, 3, 4, 4, 4, 5, 2, 2, 2, 4, 4, 4, 4]
    for _ in range(count):
        op = rng.choices(ops, ws)[0]
        if op in ("nadd", "nsub", "ncmp", "nmin", "nmax"):
            a = num_operand(rng)
            r = rng.random()
            if r < 0.3 and "e" in a:
                e = int(a.split("e")[1]) + rng.randrange(-20, 21)
                e = max(-NUM_LIMIT, min(NUM_LIMIT, e))
                b = num_operand(rng, e)
            elif r < 0.38:
                b = neg_text(a) if rng.random() < 0.5 else a
            else:
                b = num_operand(rng)
            cases.append((op, a, b, "~"))
        elif op in ("nmul", "ndiv"):
            a, b = num_operand(rng), num_operand(rng)
            if op == "ndiv" and rng.random() < 0.03:
                b = "0"
            cases.append((op, a, b, "~"))
        elif op == "npow":
            e = rng.choice([rng.randrange(-30, 31), rng.randrange(-400, 401), rng.randrange(-5000, 5000)])
            a = num_operand(rng, e)
            r = rng.random()
            if r < 0.3:
                y = float(rng.randrange(-20, 21))
            elif r < 0.55:
                y = rng.uniform(-10, 10)
            elif r < 0.75:
                y = float(rng.randrange(-2000, 2000))
            elif r < 0.9:
                y = rng.uniform(-1e6, 1e6)
            else:
                # bases near 1 to huge powers
                a = "%s%se0" % ("" if rng.random() < 0.9 else "-", repr(1 + rng.uniform(1e-9, 1e-2)))
                y = float(rng.randrange(1, 10**15))
            cases.append((op, a, repr(y), "~"))
        elif op in ("nsqrt", "nlog10", "nln"):
            cases.append((op, num_operand(rng, p_neg=0.08), "~"))
        elif op == "nexp":
            x = rng.choice([rng.uniform(-50, 50), rng.uniform(-1e4, 1e4), rng.uniform(-1e10, 1e10), rng.uniform(-2.2e16, 2.2e16), rng.uniform(-1e-8, 1e-8)])
            cases.append((op, repr(x), "~"))
        elif op in ("nfloor", "nceil"):
            e = rng.choice([rng.randrange(-3, 3), rng.randrange(0, 20), rng.randrange(-30, 40)])
            a = num_operand(rng, e)
            if rng.random() < 0.15:
                a = "%s%se%d" % (rng.choice(["", "-"]), rng.choice(["1", "2.5", "9.99", "1.0000000000000002", "5"]), rng.randrange(-2, 18))
            cases.append((op, a, "~"))
        elif op == "nclamp":
            a, lo, hi = num_operand(rng), num_operand(rng), num_operand(rng)
            if rng.random() < 0.9:
                from mpmath import mpf
                if mpf(lo) > mpf(hi):
                    lo, hi = hi, lo
            cases.append((op, a, lo, hi, "~"))
        elif op == "nfrombig":
            cases.append((op, operand(rng), "~"))
        elif op == "ntobig":
            e = rng.choice([rng.randrange(-5, 30), rng.randrange(0, 10050)])
            cases.append((op, num_operand(rng, e), "~"))
        elif op == "nfromnumber":
            r = rng.random()
            if r < 0.3:
                x = float(rng.randrange(-10**6, 10**6))
            elif r < 0.5:
                x = round(rng.uniform(-1000, 1000), rng.randrange(0, 6))
            else:
                x = float("%se%d" % (mant_text(rng), rng.randrange(-320, 308)))
                if rng.random() < 0.3:
                    x = -x
            cases.append((op, repr(x), "~"))
        elif op == "ntonumber":
            cases.append((op, num_operand(rng, rng.randrange(-340, 320)), "~"))
    # long runs of zeros, which a backtracking pattern takes quadratic time over
    for spec in ("1+z9998+1", "1+z9999", "-5+z5000+3+z4000"):
        cases.append(("nfrombig", spec, "~"))
    return cases


IDLE_RATES = [1.0, 1.0001, 1.01, 1.07, 1.15, 1.5, 2.0, 10.0, 0.9, 0.5]


def gen_idle(rng, count):
    from mpmath import mpf
    import num_ref

    cases = []
    for _ in range(count):
        op = rng.choices(["icost", "ibuymax", "ioffline", "ipercent"], [35, 40, 10, 15])[0]
        if op in ("icost", "ibuymax"):
            base = "%se%d" % (mant_text(rng), rng.randrange(-5, 50))
            rate = rng.choice(IDLE_RATES) if rng.random() < 0.7 else round(rng.uniform(1, 3), rng.randrange(1, 6))
            if op == "ibuymax" and rate < 1:
                rate = 1.0 + rng.random()
            owned = rng.choice([0, 0, rng.randrange(0, 50), rng.randrange(0, 2000)])
            if rate >= 2 and owned > 300:
                owned = rng.randrange(0, 300)
            if op == "icost":
                n = rng.choice([0, 1, rng.randrange(1, 100), rng.randrange(1, 3000)])
                if rate >= 2 and n > 300:
                    n = rng.randrange(1, 300)
                if rate < 1:
                    n = rng.randrange(0, 200)
                cases.append((op, base, repr(rate), str(owned), str(n), "~"))
            else:
                n0 = rng.choice([0, 1, rng.randrange(1, 60), rng.randrange(1, 3000)])
                if rate >= 2 and n0 > 300:
                    n0 = rng.randrange(1, 300)
                c = num_ref.cost_exact(mpf(base), mpf(rate), owned, n0)
                f = rng.choice([1, 1, mpf(1) + mpf("1e-10"), mpf(1) - mpf("1e-10"), mpf(rng.uniform(1, 2)), mpf(rng.uniform(0.5, 1))])
                money = c * f if c > 0 else mpf(base) * mpf(rng.uniform(0, 3))
                if money <= 0:
                    money = mpf(base) * 2
                cases.append((op, base, repr(rate), str(owned), num_ref.canon_mpf(money), "~"))
        elif op == "ioffline":
            per = num_operand(rng, rng.randrange(-10, 300), p_neg=0)
            sec = repr(rng.choice([0.0, rng.uniform(0, 100), rng.uniform(0, 1e7)]))
            cap = rng.choice(["", repr(rng.uniform(0, 1e6))])
            cases.append((op, per, sec, cap, "~"))
        else:
            goal = num_operand(rng, rng.randrange(-10, 300), p_neg=0)
            ge = int(goal.split("e")[1]) if "e" in goal else 0
            value = num_operand(rng, ge + rng.randrange(-3, 2), p_neg=0.1)
            if goal == "0":
                goal = "1e3"
            cases.append((op, value, goal, "~"))
    return cases


# ------------------------------------------------------------------------------------------
# Format: each value in all six styles, with random digits and trim, and every output
# parsed back

PARSE_EXTRAS = [
    "1,234,567", "1_000", " 1.5 K ", "2.3E10", "4aa", "1.5e", "-.5", "1e+5", "1,,000", "1.5.5", "K",
    "1.5Xyz", "1.5k", "0.000", "-0", "007", "1,000.5", "12,34", "1e18", "1e9007199254740992",
    "9e9007199254740992", "1e-9007199254740993", "5Ce", "5Nonog", "3Uvg", "+7Qad", "1.23Qa", "", " ", ".",
    "1e", "e5", "1 000", "1_", "_1", ",5", "2.5 M", "2.5  M", "2.5M ", "1.5e3K", "0.5aaaaaaaaaaa", "1aaaaaaaaaaaa",
    " " * 16000 + "1.5K" + " " * 16000, "1" + " " * 32000 + "x", " " * 16000 + "-12,345" + " " * 16000,
]


def format_value(rng):
    """(exact?, value) across the range, with tier edges."""
    r = rng.random()
    if r < 0.35:
        return True, val(operand(rng, log_digits(rng, 400) if rng.random() < 0.95 else log_digits(rng)))
    if r < 0.5:
        # tier edges: 999.5..., 9995..., 10^k - 1, 10^k
        k = rng.randrange(1, 320)
        j = rng.randrange(0, 8)
        head = "9" * j + rng.choice(["5", "4", "9", "49", "50", "95"])
        v = int(head + "0" * max(0, k - len(head))) if len(head) <= k else int(head)
        v = rng.choice([v, 10**k - 1, 10**k, 10**k + 1, 999 * 10 ** (k // 3 * 3) + 950 * 10 ** max(0, k // 3 * 3 - 3)])
        return True, -v if rng.random() < 0.2 else v
    if r < 0.65:
        e = rng.randrange(-5, 330)
        m = rng.choice(["9.9995", "9.995", "9.95", "9.9949", "9.99949", "1", "9.99999", "5", "9.5", "4.9995", "1.0005"])
        return False, "%s%se%d" % ("-" if rng.random() < 0.2 else "", m, e)
    e = rng.choice([rng.randrange(-10, 40), rng.randrange(-400, 12000), exponent(rng)])
    return False, num_operand(rng, e)


def gen_format(rng, count):
    import format_ref

    cases = []
    for _ in range(count):
        exact, v = format_value(rng)
        for style in format_ref.STYLES:
            if exact and style in ("full", "grouped") and len(str(abs(v))) > 400 and rng.random() < 0.8:
                continue
            digits = rng.choice([1, 2, 3, 3, 3, 4, 5, 6]) if rng.random() < 0.95 else rng.randrange(7, 31)
            trim = rng.choice(["0", "1"])
            arg = str(v) if exact else v
            try:
                text = format_ref.fmt(v, exact, style, digits, trim == "1")
                want = digest(text)
            except format_ref.Fail as f:
                text = None
                want = "!" + str(f)
            cases.append(("fbig" if exact else "fnum", arg, style, str(digits), trim, want))
            if text is not None and len(text) < 2000:
                cases.append(("fparse", text, "~"))
    for text in PARSE_EXTRAS:
        cases.append(("fparse", text.replace(" ", "\\s"), "~"))
    return cases


# ------------------------------------------------------------------------------------------
# corpus files and the driver


def write_chunks(cases, out_dir, prefix):
    os.makedirs(out_dir, exist_ok=True)
    chunk, size, n = [], 0, 0
    files = []

    def flush():
        nonlocal chunk, size, n
        if not chunk:
            return
        path = os.path.join(out_dir, "%s_%03d.tsv" % (prefix, n))
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(chunk) + "\n")
        files.append(path)
        chunk, size, n = [], 0, n + 1

    for c in cases:
        line = "\t".join(c)
        if size + len(line) > CHUNK_BYTES or len(chunk) >= CHUNK_CASES:
            flush()
        chunk.append(line)
        size += len(line) + 1
    flush()
    return files


SUITES = {}


def suite(name):
    def deco(fn):
        SUITES[name] = fn
        return fn

    return deco


suite("big")(gen_big)
suite("bases")(gen_bases)
suite("divzero")(gen_divzero)
suite("decimal")(gen_decimal)
suite("num")(gen_num)
suite("idle")(gen_idle)
suite("format")(gen_format)


def bundle(mod_dir, entry):
    server = os.path.join(mod_dir, "server")
    out = ["local __src, __cache = {}, {}", "local __gameRequire = require", "local require"]
    for name in sorted(os.listdir(server)):
        if not name.endswith(".luau") or name in ("server.luau",):
            continue
        with open(os.path.join(server, name), encoding="utf-8") as f:
            body = f.read()
        out.append('__src["%s"] = function()\n%s\nend' % (name[:-5], body))
    out.append(
        "require = function(p)\n"
        '\tif string.sub(p, 1, 1) == "@" then return __gameRequire(p) end\n'
        '\tlocal n = string.match(p, "([%w_]+)$")\n'
        "\tif __cache[n] == nil then __cache[n] = assert(__src[n], p)() end\n"
        "\treturn __cache[n]\n"
        "end"
    )
    out.append(entry)
    return "\n".join(out) + "\n"


def harness_eval(harness, name, code, timeout=600):
    inp = os.path.join(harness, "in")
    outp = os.path.join(harness, "out", name + ".json")
    if os.path.exists(outp):
        os.remove(outp)
    tmp = os.path.join(inp, name + ".luau.tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(code)
    os.replace(tmp, os.path.join(inp, name + ".luau"))
    t0 = time.time()
    while not os.path.exists(outp):
        if time.time() - t0 > timeout:
            raise RuntimeError("timeout waiting for " + name)
        time.sleep(0.2)
    for _ in range(50):
        try:
            with open(outp, encoding="utf-8") as f:
                r = json.load(f)
            break
        except (json.JSONDecodeError, PermissionError):
            time.sleep(0.1)
    if r.get("status") not in (None, "ok") or not r.get("ok", True):
        raise RuntimeError("%s: %s" % (name, r.get("error") or r))
    return r.get("value") or r.get("result") or ""


POLL = """
local s = BN_RESULTS and BN_RESULTS[@NAME@]
if not s then return "missing" end
if not s.done then return "running " .. s.total end
local out = { string.format("DONE\\t%d\\t%d\\t%.0f", s.total, s.passed, s.ms) }
for _, d in s.diffs do table.insert(out, "D\\t" .. d[1] .. "\\t" .. tostring(d[2])) end
for k, v in s.values do table.insert(out, "V\\t" .. k .. "\\t" .. v) end
BN_RESULTS[@NAME@] = nil
return table.concat(out, "\\n")
"""


def run_chunk(harness, mod_dir, path, tag):
    with open(os.path.join(HERE, "oracle_runner.luau"), encoding="utf-8") as f:
        runner = f.read()
    with open(path, encoding="utf-8") as f:
        cases = f.read()
    assert "]==]" not in cases
    name = "orc_" + tag
    entry = "CASES = [==[\n%s]==]\nRUN_NAME = %s\n%s" % (cases, json.dumps(name), runner)
    harness_eval(harness, name, bundle(mod_dir, entry))
    while True:
        time.sleep(1.0)
        res = harness_eval(harness, name + "_poll", POLL.replace("@NAME@", json.dumps(name)))
        if res.startswith("DONE"):
            return cases.split("\n"), res
        if res == "missing":
            raise RuntimeError("run %s vanished (server restarted?)" % name)


def check_values(lines, values):
    """Checks Num results (ok=nil in the runner) against mpmath; returns diffs."""
    import num_ref

    diffs = []
    for k, got in values.items():
        fields = lines[k - 1].split("\t")
        ok, why = num_ref.check(fields, got)
        if not ok:
            diffs.append((k, "got %s, %s" % (got[:80], why)))
    return diffs


def cmd_run(corpus, harness, mod_dir):
    files = sorted(f for f in os.listdir(corpus) if f.endswith(".tsv"))
    total = differ = 0
    report = []
    for f in files:
        tag = os.path.splitext(f)[0]
        lines, res = run_chunk(harness, mod_dir, os.path.join(corpus, f), tag)
        rows = res.split("\n")
        head = rows[0].split("\t")
        n, passed, ms = int(head[1]), int(head[2]), head[3]
        diffs = []
        values = {}
        for r in rows[1:]:
            kind, k, rest = r.split("\t", 2)
            if kind == "D":
                diffs.append((int(k), rest))
            else:
                values[int(k)] = rest
        if values:
            diffs += check_values(lines, values)
        total += n
        differ += len(diffs)
        line = "%s: %d cases, %d differ, %s ms" % (f, n, len(diffs), ms)
        print(line, flush=True)
        report.append(line)
        for k, why in diffs[:15]:
            msg = "  #%d %s -> %s" % (k, lines[k - 1][:200], why[:300])
            print(msg, flush=True)
            report.append(msg)
    summary = "TOTAL %d cases, %d differ" % (total, differ)
    print(summary)
    report.append(summary)
    with open(os.path.join(corpus, "result.txt"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(report) + "\n")
    return 1 if differ else 0


def main():
    if len(sys.argv) >= 6 and sys.argv[1] == "gen":
        name, seed, count, out = sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
        rng = random.Random(seed)
        cases = SUITES[name](rng, count)
        files = write_chunks(cases, out, name)
        print("%s seed %d: %d cases in %d files" % (name, seed, len(cases), len(files)))
        return 0
    if len(sys.argv) >= 5 and sys.argv[1] == "run":
        return cmd_run(sys.argv[2], sys.argv[3], sys.argv[4])
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
