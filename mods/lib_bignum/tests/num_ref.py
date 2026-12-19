"""mpmath references for the Num and Idle cases of oracle.py, and their tolerances.

A Num stands for the decimal its text shows ("1.5e300" is exactly 15 * 10^299), so every
input is read as an exact mpf. check(fields, got) takes a case line split at tabs and the
text the game returned, and says whether the result is within the stated error:

  add, sub          |got - x| <= 1e-14 * max(|a|, |b|)
  mul, div, sqrt    |got - x| <= 1e-14 * |x|
  pow               |got - x| <= 1e-14 * max(1, |y|, |log10 x|) * |x|
  exp               |got - x| <= 1e-14 * max(1, |t|) * |x|
  (rounding the base to a double alone moves x^y by up to |y| * 1.1e-16 of itself)
  log10, ln         |got - x| <= 1e-14 * max(1, |x|)
  floor, ceil       exact below 1e15, else within 1e-15 * |x|
  compare, min, max, clamp, toBig, tonumber, fromnumber: exact
  fromBig, offline  |got - x| <= 1e-14 * |x|
  cost              |got - x| <= 1e-13 * max(1, |log10 x|) * |x|
  buymax            cost(n) <= money * (1 + 1e-12) and cost(n + 1) > money * (1 - 1e-12)
  percent           |got - x| <= 1e-12
"""

from decimal import Decimal

import mpmath
from mpmath import mp, mpf

mp.dps = 60

LIMIT = 2**53
REL = mpf("1e-14")


def parse(text):
    return mpf(text) if text not in ("", None) else mpf(0)


def num_text(text):
    """A Num's canonical text -> mpf, or None for an error text."""
    if text.startswith("!"):
        return None
    return mpf(text)


def close(got, want, tol):
    return abs(got - want) <= tol


def log10abs(x):
    return mpmath.log10(abs(x)) if x != 0 else mpf(0)


def out_of_range(x):
    return x != 0 and log10abs(x) >= LIMIT + 1


def underflows(x):
    return x != 0 and log10abs(x) < -LIMIT


def ambiguous(x):
    """Within rounding of the range edges, where either answer is fair."""
    if x == 0:
        return False
    lg = log10abs(x)
    return abs(lg - (LIMIT + 1)) < mpf("1e-6") or abs(lg + LIMIT) < mpf("1e-6")


RANGE_ERR = "!Num out of range: past 1e9007199254740992"


def as_num(text):
    """Input text as the Num reads it: None past the range, 0 below it."""
    x = parse(text)
    if out_of_range(x):
        return None
    if underflows(x):
        return mpf(0)
    return x


def expected_value(op, a):
    """The exact result (mpf or exact object) or an error string, for one case."""
    A = lambda i: parse(a[i])
    if op == "nadd":
        return A(0) + A(1)
    if op == "nsub":
        return A(0) - A(1)
    if op == "nmul":
        return A(0) * A(1)
    if op == "ndiv":
        if A(1) == 0:
            return "!Division by zero"
        return A(0) / A(1)
    if op == "nsqrt":
        if A(0) < 0:
            return "!Square root of a negative number"
        return mpmath.sqrt(A(0))
    if op == "npow":
        x, y = A(0), mpf(a[1])
        if y == 0:
            return mpf(1)
        if x == 0:
            return "!Division by zero" if y < 0 else mpf(0)
        if x < 0:
            if y != mpmath.floor(y):
                return "!A negative base needs a whole exponent"
            r = mpmath.power(-x, y)
            return -r if int(abs(y)) % 2 == 1 else r
        return mpmath.power(x, y)
    if op == "nexp":
        return mpmath.exp(mpf(a[0]))
    if op in ("nlog10", "nln"):
        x = A(0)
        if x <= 0:
            return "!Logarithm of zero or a negative number"
        return mpmath.log10(x) if op == "nlog10" else mpmath.log(x)
    if op == "nfloor":
        return mpmath.floor(A(0))
    if op == "nceil":
        return mpmath.ceil(A(0))
    raise KeyError(op)


def canon(x):
    """The canonical Num text of a decimal x (mantissa from the shortest double)."""
    if x == 0:
        return "0"
    d = Decimal(x) if not isinstance(x, Decimal) else x
    sign, digits, exp = d.as_tuple()
    digits = "".join(map(str, digits)).rstrip("0") or "0"
    e = exp + len("".join(map(str, d.as_tuple()[1]))) - 1
    m = float(("-" if sign else "") + digits[0] + "." + (digits[1:25] or "0"))
    if abs(m) >= 10:
        m /= 10
        e += 1
    s = repr(m)
    if s.endswith(".0"):
        s = s[:-2]
    return "%se%d" % (s, e)


def cost_exact(base, rate, owned, n):
    rate = mpf(rate)
    if n == 0:
        return mpf(0)
    if rate == 1:
        return base * n
    return base * rate**owned * (rate**n - 1) / (rate - 1)


def check(fields, got):
    op = fields[0]
    a = fields[1:-1]
    try:
        return _check(op, a, got)
    except Exception as e:  # a reference failure is a difference, never a pass
        return False, "reference error: %r" % (e,)


def _check(op, a, got):
    if op in ("nadd", "nsub", "nmul", "ndiv", "nsqrt", "npow", "nexp", "nlog10", "nln", "nfloor", "nceil"):
        want = expected_value(op, a)
        if isinstance(want, str):
            return got == want, "want " + want
        if op in ("nlog10", "nln"):
            if got.startswith("!"):
                return False, "want %s" % mpmath.nstr(want, 20)
            g = mpf(got)
            return close(g, want, REL * max(1, abs(want))), "want %s" % mpmath.nstr(want, 20)
        if out_of_range(want):
            return got == RANGE_ERR or ambiguous(want), "want out of range"
        if underflows(want):
            return got == "0" or ambiguous(want), "want 0 (underflow)"
        if ambiguous(want) and (got == RANGE_ERR or got == "0"):
            return True, ""
        if got.startswith("!"):
            return False, "want %s" % mpmath.nstr(want, 20)
        g = mpf(got)
        if op in ("nadd", "nsub"):
            tol = REL * max(abs(parse(a[0])), abs(parse(a[1])))
        elif op == "npow":
            tol = REL * max(1, abs(mpf(a[1])), abs(log10abs(want))) * abs(want)
        elif op == "nexp":
            tol = REL * max(1, abs(mpf(a[0]))) * abs(want)
        elif op in ("nfloor", "nceil"):
            if abs(want) < mpf("1e15"):
                return g == want, "want %s" % mpmath.nstr(want, 25)
            tol = mpf("1e-15") * abs(want)
        else:
            tol = REL * abs(want)
        return close(g, want, tol), "want %s" % mpmath.nstr(want, 20)
    if op == "ncmp":
        x, y = parse(a[0]), parse(a[1])
        return got == str((x > y) - (x < y)), "want %d" % ((x > y) - (x < y))
    if op in ("nmin", "nmax"):
        x, y = parse(a[0]), parse(a[1])
        pick = (a[0] if x <= y else a[1]) if op == "nmin" else (a[0] if x >= y else a[1])
        return mpf(got) == parse(pick), "want " + pick
    if op == "nclamp":
        x, lo, hi = parse(a[0]), parse(a[1]), parse(a[2])
        if lo > hi:
            return got == "!Clamp needs low at most high", "want error"
        want = min(max(x, lo), hi)
        return got != "" and not got.startswith("!") and mpf(got) == want, "want %s" % mpmath.nstr(want, 20)
    if op == "nfrombig":
        from oracle import expand

        want = mpf(int(expand(a[0])))
        return close(mpf(got), want, REL * abs(want)), "want %s" % mpmath.nstr(want, 20)
    if op == "ntobig":
        x = Decimal(a[0])
        if x != 0 and x.adjusted() + 1 > 10000:
            return got == "!Result has more than 10,000 digits", "want cap error"
        want = int(x)  # toward zero
        return got == str(want), "want " + str(want)[:60]
    if op == "nfromnumber":
        x = float(a[0])
        want = canon(Decimal(repr(x))) if x != 0 else "0"
        return got == want, "want " + want
    if op == "ntonumber":
        want = float(Decimal(a[0]))
        return float(got) == want, "want %r" % want
    if op == "icost":
        base, rate, owned, n = parse(a[0]), mpf(a[1]), int(a[2]), int(a[3])
        want = cost_exact(base, rate, owned, n)
        if got.startswith("!"):
            return False, "want %s" % mpmath.nstr(want, 20)
        tol = mpf("1e-13") * max(1, abs(log10abs(want))) * abs(want)
        return close(mpf(got), want, tol), "want %s" % mpmath.nstr(want, 20)
    if op == "ibuymax":
        base, rate, owned, money = parse(a[0]), mpf(a[1]), int(a[2]), parse(a[3])
        n_text, cost_text = got.split(",")
        n = int(float(n_text))
        tol = mpf("1e-12")
        c_n = cost_exact(base, rate, owned, n)
        c_next = cost_exact(base, rate, owned, n + 1)
        ok = c_n <= money * (1 + tol) and c_next > money * (1 - tol)
        ok = ok and close(mpf(cost_text), c_n, mpf("1e-13") * max(1, abs(log10abs(c_n))) * abs(c_n))
        return ok, "n %d: cost %s, next %s, money %s" % (n, mpmath.nstr(c_n, 17), mpmath.nstr(c_next, 17), mpmath.nstr(money, 17))
    if op == "ioffline":
        per, sec = as_num(a[0]), mpf(a[1])
        if per is None:
            return got == RANGE_ERR, "want out of range"
        if a[2] != "":
            sec = min(sec, mpf(a[2]))
        want = per * sec
        if out_of_range(want):
            return got == RANGE_ERR or ambiguous(want), "want out of range"
        if got.startswith("!"):
            return False, "want %s" % mpmath.nstr(want, 20)
        return close(mpf(got), want, REL * abs(want)), "want %s" % mpmath.nstr(want, 20)
    if op == "ipercent":
        v, g = as_num(a[0]), as_num(a[1])
        if v is None or g is None:
            return got == RANGE_ERR, "want out of range"
        if g <= 0:
            return got == "!Goal must be above 0", "want goal error"
        want = mpf(0) if v <= 0 else min(mpf(100), v / g * 100)
        if got.startswith("!"):
            return False, "want %s" % mpmath.nstr(want, 20)
        return close(mpf(got), want, mpf("1e-12")), "want %s" % mpmath.nstr(want, 20)
    if op == "fparse":
        import format_ref

        want = format_ref.parse(a[0].replace("\\s", " "))
        if want is None:
            return got.startswith("!"), "want an error"
        kind, value = want
        if kind == "B":
            return got == "B" + str(value), "want B%s" % value
        v = mpf(str(value))
        if out_of_range(v):
            return got == RANGE_ERR, "want out of range"
        if underflows(v):
            return got == "N0", "want N0"
        if not got.startswith("N"):
            return False, "want N%s" % value
        g = mpf(got[1:])
        return close(g, v, mpf("1e-15") * abs(v)), "want N%s" % value
    return False, "no check for " + op


def canon_mpf(x):
    """An mpf as Num text with 17 significant digits."""
    s = mpmath.nstr(x, 17, min_fixed=1, max_fixed=0)
    m, e = s.split("e") if "e" in s else (s, "0")
    return "%se%d" % (m, int(e))
