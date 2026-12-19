"""Makes the Z85 checks of server/tests/core.luau and the Z85 example of docs/api.md from
chosen bytes.

usage: python -I z85_ref.py

Z85 reads every 4 bytes as one big-endian 32-bit number and writes it as 5 base-85 digits,
most significant first, each digit a character of the 85-character set below. This writes
and reads that by hand, apart from lib_pack, and prints Luau for the cases below: { name, bytes, text }
entries, then the calls that must refuse.
"""

CHARS = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?&<>()[]{}@%$#"
assert len(CHARS) == 85 and len(set(CHARS)) == 85


def encode(data: bytes):
    if len(data) % 4 != 0:
        return None
    out = []
    for i in range(0, len(data), 4):
        v = 0
        for b in data[i : i + 4]:
            v = v * 256 + b
        digits = []
        for _ in range(5):
            digits.append(CHARS[v % 85])
            v //= 85
        assert v == 0
        out.extend(reversed(digits))
    return "".join(out)


def decode(text: str):
    """The bytes, or the reason the text isn't Z85: "length", "char" or "over"."""
    if len(text) % 5 != 0:
        return "length"
    if any(ch not in CHARS for ch in text):
        return "char"
    out = bytearray()
    for i in range(0, len(text), 5):
        v = 0
        for ch in text[i : i + 5]:
            v = v * 85 + CHARS.index(ch)
        if v > 0xFFFFFFFF:
            return "over"
        group = []
        for _ in range(4):
            group.append(v % 256)
            v //= 256
        out.extend(reversed(group))
    return bytes(out)


def lua(data) -> str:
    s = '"'
    for b in data.encode() if isinstance(data, str) else data:
        s += chr(b) if 0x20 <= b < 0x7F and b not in (0x22, 0x5C) else "\\x%02x" % b
    return s + '"'


# a value whose last four digits are all 84, the largest digit: 85^4 - 1
LARGEST_DIGIT = (85**4 - 1).to_bytes(4, "big")

CASES = [
    ("zeros", bytes(4)),
    ("ones", b"\xff" * 4),
    ("largest digit", LARGEST_DIGIT),
    ("groups", bytes(range(16))),
    ("text", b"lib_pack"),
]

# the smallest group over 2^32 - 1
OVER = encode(b"\xff" * 4)
OVER = OVER[:-1] + CHARS[CHARS.index(OVER[-1]) + 1]

REFUSED_ENCODE = [("z85 length", "multiple of 4", b"abc")]
REFUSED_DECODE = [
    ("z85 text length", "multiple of 5", "0000", "length"),
    ("z85 bad char", "", "00000 0000", "char"),
    ("z85 overflow", "", "%%%%%", "over"),
    ("z85 smallest overflow", "", OVER, "over"),
]

print("\tlocal z85Cases = {")
for name, data in CASES:
    text = encode(data)
    assert decode(text) == data
    print(f'\t\t{{ "{name}", {lua(data)}, {lua(text)} }},')
print("\t}")
for name, want, data in REFUSED_ENCODE:
    assert encode(data) is None
    print(f'\trefuses("{name}", "{want}", P.z85.encode, {lua(data)})')
for name, want, text, why in REFUSED_DECODE:
    assert decode(text) == why, (text, decode(text))
    print(f'\trefuses("{name}", "{want}", P.z85.decode, {lua(text)})')
print()
print(f"print(Pack.z85.encode({lua(b'lib_pack')})) --> {encode(b'lib_pack')}")
