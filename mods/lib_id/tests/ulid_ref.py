"""Makes the ULID test values of server/tests/rfc9562.luau and server/tests/examples.luau,
and the ULID examples of docs/api.md, from chosen timestamps and chosen random bytes.

usage: python -I ulid_ref.py

A ULID is a 48-bit Unix time in milliseconds, then 80 random bits, as one 128-bit number
written in 26 characters of Crockford Base32, 5 bits each, most significant first (the
first character holds only 3 bits). This writes and reads that by hand, apart from lib_id,
and prints Luau table entries for the cases below.
"""

ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def encode(ms: int, rand: bytes) -> str:
    assert 0 <= ms < 1 << 48 and len(rand) == 10
    v = (ms << 80) | int.from_bytes(rand, "big")
    return "".join(ALPHABET[(v >> (5 * i)) & 31] for i in range(25, -1, -1))


def decode(s: str) -> int:
    assert len(s) == 26
    v = 0
    for ch in s.upper():
        v = v * 32 + ALPHABET.index(ch)
    assert v < 1 << 128
    return v


def uuid_text(v: int) -> str:
    h = f"{v:032x}"
    return f"{h[:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:]}"


def parse(label: str, s: str, ms: int, canonical: str):
    print(f"\t-- {label}")
    print("\t{")
    print('\t\top = "parse",')
    print(f'\t\tinput = "{s}",')
    print('\t\tkind = "ulid",')
    print(f"\t\ttime = {ms},")
    print(f'\t\tcanonical = "{canonical}",')
    print("\t},")


def main():
    # A: every time and random byte differs, so a misplaced field shows.
    ms_a = 1765432109876
    rand_a = bytes.fromhex("3d914ea72cf058b316cb")
    a = encode(ms_a, rand_a)
    assert decode(a) == (ms_a << 80) | int.from_bytes(rand_a, "big")
    # B: A's random part at another time, for ulidTime.
    ms_b = 1609459200000
    b = encode(ms_b, rand_a)
    # C and C + 1: the low 40 bits of C are all ones, so the increment carries through
    # characters 19 to 26 into character 18, as a monotonic ULID does.
    ms_c = 1735689600123
    rand_c = bytes.fromhex("e4076a9d51ffffffffff")
    c = encode(ms_c, rand_c)
    c1 = encode(ms_c, (int.from_bytes(rand_c, "big") + 1).to_bytes(10, "big"))
    assert c[:10] == c1[:10] and decode(c1) == decode(c) + 1

    parse("A, mixed time and random bytes", a, ms_a, a)
    parse("A in lowercase", a.lower(), ms_a, a)
    parse("B: A's random part at another time", b, ms_b, b)
    parse("C: random part ends in 40 one bits", c, ms_c, c)
    parse("C + 1, as a monotonic ULID follows C", c1, ms_c, c1)
    print(f'\t{{ op = "ulidtime", input = "{b}", time = {ms_b} }},')
    print(f'\t{{ op = "touuid", input = "{a}", want = "{uuid_text(decode(a))}" }},')
    print(f'\t{{ op = "touuid", input = "{c}", want = "{uuid_text(decode(c))}" }},')
    print(f'\t{{ op = "cmp", a = "{c}", b = "{c1}", want = -1 }},')
    print(f'\t{{ op = "cmp", a = "{a}", b = "{uuid_text(decode(a))}", want = 0 }},')
    # characters Crockford Base32 leaves out, and one character short
    for bad in "UILO":
        print(f'\t{{ op = "invalid", input = "{a[:-1] + bad}" }},')
    print(f'\t{{ op = "invalid", input = "{a[:-1]}" }},')


if __name__ == "__main__":
    main()
