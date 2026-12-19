"""Reference formatter and parser for lib_bignum's Format module, written from the rules in
docs/api.md (Format), for oracle.py.

A value is (neg, digits, e): digits without leading zeros, e the power of ten of the first
digit. A Big gives its exact digits; a Num text "<m>e<E>" gives the shortest decimal of the
double m (Python's repr, the same digits as Luau's tostring).
"""

import re
from decimal import Context, Decimal

CTX = Context(prec=100000, Emax=999999999999999999, Emin=-999999999999999999)

STYLES = ["full", "grouped", "suffix", "scientific", "engineering", "letter"]
MAX_DIGITS = 10000

SMALL = ["K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No"]
UNITS = ["U", "D", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No"]
TENS = ["Dc", "Vg", "Tg", "Qag", "Qig", "Sxg", "Spg", "Ocg", "Nog"]
TENS_AFTER = ["d", "vg", "tg", "qag", "qig", "sxg", "spg", "ocg", "nog"]

SUFFIX = {}
for t in range(1, 11):
    SUFFIX[t] = SMALL[t - 1]
for illion in range(10, 100):
    u, tens = illion % 10, illion // 10
    SUFFIX[illion + 1] = TENS[tens - 1] if u == 0 else UNITS[u - 1] + TENS_AFTER[tens - 1]
SUFFIX[101] = "Ce"
TIER = {v: k for k, v in SUFFIX.items()}
LAST_TIER = 101


def letters(t):
    out = ""
    while t > 0:
        t -= 1
        out = chr(97 + t % 26) + out
        t //= 26
    return out


def letter_tier(name):
    if not re.fullmatch(r"[a-z]{1,11}", name):
        return None
    t = 0
    for ch in name:
        t = t * 26 + (ord(ch) - 96)
    return t


def of_big(v):
    if v == 0:
        return None
    d = str(abs(v))
    return v < 0, d, len(d) - 1


def of_num(text):
    if text in ("0", "-0"):
        return None
    mant, e = text.split("e")
    neg = mant.startswith("-")
    r = repr(abs(float(mant)))
    if "e" in r:
        raise ValueError("mantissa out of [1, 10): " + text)
    ip, _, fp = r.partition(".")
    assert len(ip) == 1 and ip != "0", text
    d = (ip + fp).rstrip("0")
    return neg, d, int(e)


def round_sig(d, e, s):
    """Half up (away from zero) to s significant digits."""
    if len(d) <= s:
        return d + "0" * (s - len(d)), e
    keep = int(d[:s])
    if d[s] >= "5":
        keep += 1
    k = str(keep)
    if len(k) > s:
        return "1" + "0" * (s - 1), e + 1
    return k.rjust(s, "0"), e


def point_after(d, n):
    if len(d) < n:
        d += "0" * (n - len(d))
    return d if len(d) == n else d[:n] + "." + d[n:]


def trim(m, on):
    if on and "." in m:
        m = m.rstrip("0").rstrip(".")
    return m


def scientific(d, e, s, t):
    k, e2 = round_sig(d, e, s)
    return trim(point_after(k, 1), t) + "e" + str(e2)


def engineering(d, e, s, t):
    k, e2 = round_sig(d, e, max(s, e % 3 + 1))
    return trim(point_after(k, e2 % 3 + 1), t) + "e" + str(e2 - e2 % 3)


def tiered(d, e, s, t, use_letters):
    k, e2 = round_sig(d, e, max(s, e % 3 + 1))
    tier = e2 // 3
    if not use_letters and tier > LAST_TIER:
        return scientific(d, e, s, t)
    name = letters(tier) if use_letters else SUFFIX[tier]
    return trim(point_after(k, e2 - 3 * tier + 1), t) + name


def whole(d, e):
    n = e + 1
    if n <= 0:
        return "1" if n == 0 and d[0] >= "5" else "0"
    if n > MAX_DIGITS:
        raise Fail("Full style takes at most 10,000 digits")
    if len(d) <= n:
        return d + "0" * (n - len(d))
    k, e2 = round_sig(d, e, n)
    return k + "0" * (e2 + 1 - len(k))


class Fail(Exception):
    pass


def group(int_text):
    head = len(int_text) % 3 or 3
    parts = [int_text[:head]] + [int_text[i:i + 3] for i in range(head, len(int_text), 3)]
    return ",".join(parts)


def fmt(value, exact, style, s, t):
    """value: an int (exact) or Num text; returns the text or raises Fail."""
    v = of_big(value) if exact else of_num(value)
    if v is None:
        return "0"
    neg, d, e = v
    sign = "-" if neg else ""
    if style in ("full", "grouped"):
        it = d + "0" * (e + 1 - len(d)) if exact else whole(d, e)
        if it == "0":
            return "0"
        return sign + (group(it) if style == "grouped" else it)
    if style == "scientific":
        return sign + scientific(d, e, s, t)
    if style == "engineering":
        return sign + engineering(d, e, s, t)
    if exact and e < 3:
        return sign + d + "0" * (e + 1 - len(d))
    if e < 0:
        return sign + scientific(d, e, s, t)
    if e < 3:
        k, e2 = round_sig(d, e, max(s, e + 1))
        if e2 < 3:
            return sign + trim(point_after(k, e2 + 1), t)
        d, e = k, e2
    return sign + tiered(d, e, s, t, style == "letter")


NUMBER = re.compile(r"([+-]?)([0-9,_]*)(?:\.([0-9]*))?(.*)", re.S)


def parse(text):
    """('B', int), ('N', Decimal) or None for text the parser must refuse."""
    s = text.strip(" \t\n\r\f\v")
    m = NUMBER.fullmatch(s)
    sign, ip, fp, tail = m.group(1), m.group(2), m.group(3), m.group(4)
    point = fp is not None
    fp = fp or ""
    if ip:
        if not ip[0].isdigit() or ip[-1] in ",_" or re.search(r"[,_]{2}", ip):
            return None
        ip = re.sub(r"[,_]", "", ip)
    if ip == "" and fp == "":
        return None
    exact = not point
    scale = 0
    if tail:
        exact = False
        em = re.fullmatch(r"[eE]([+-]?[0-9]+)", tail)
        if em:
            if len(em.group(1)) > 18:
                return None
            scale = int(em.group(1))
        else:
            nm = re.fullmatch(r"\s*([A-Za-z]+)", tail)
            if not nm:
                return None
            name = nm.group(1)
            t = TIER.get(name) or letter_tier(name)
            if not t:
                return None
            scale = 3 * t
    digits = ip + fp
    v = int(digits) if digits else 0
    if exact:
        if len(str(v)) > MAX_DIGITS:
            return None
        return "B", -v if sign == "-" else v
    d = Decimal(v).scaleb(scale - len(fp), context=CTX)
    return "N", d.copy_negate() if sign == "-" else d
