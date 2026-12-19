"""DEFLATE oracle for lib_pack against Python's zlib and gzip.

  python -I flate_oracle.py gen <dir>            corpus and case chunks (seeded)
  python -I flate_oracle.py check <dir>          checks <dir>/ours/*.txt, the streams ours made

gen writes three kinds of Luau chunk, each `return { ... }`:
  ours_NN.luau    inputs (base64); the game compresses each at levels 0 to 9, raw, zlib and gzip,
                  and writes the streams to ours/NN_L.txt for `check`
  theirs_NN.luau  streams Python made (levels 0 to 9, every strategy, window bits 9 to 15,
                  memLevel 1 and 9, gzip headers with every optional field), each with the
                  sha256 of what it holds
  fuzz_NN.luau    mutated streams, each with Python's verdict: the sha256 of the output when
                  Python accepts the whole stream, false when it refuses it
"""
import base64
import gzip
import hashlib
import json
import os
import random
import struct
import sys
import zlib

SEED = 20261215

WORDS = (
    "the of and to in is was for on that with as by at from this be are or an it which "
    "brick build gate wire array map player score team round spawn reset timer clock value "
    "server world save load text pack data block window level stream signal output input "
    "ExamplePlayer joined left the game red blue green zone checkpoint winner"
).split()


def text(rng, n):
    out = []
    size = 0
    while size < n:
        w = rng.choice(WORDS)
        if rng.random() < 0.08:
            w = w.capitalize() + rng.choice([".", ",", "!", "?", ":"])
        if rng.random() < 0.03:
            w += "\n"
        out.append(w)
        size += len(w) + 1
    return " ".join(out).encode()[:n]


def map_dump(rng, n):
    lines = []
    size = 0
    i = 0
    while size < n:
        line = '"player_%d": {"score": %d, "team": "%s", "x": %.2f}\n' % (
            i, rng.randrange(100000), rng.choice(["red", "blue", "green"]), rng.uniform(-5000, 5000))
        lines.append(line)
        size += len(line)
        i += 1
    return "".join(lines).encode()[:n]


def corpus():
    rng = random.Random(SEED)
    rb = lambda n: bytes(rng.randrange(256) for _ in range(n))
    items = [
        ("empty", b""), ("one", b"a"), ("two", b"ab"), ("three", b"abc"), ("zero", b"\0"),
        ("a258", b"a" * 258), ("a259", b"a" * 259), ("a3", b"aaa"),
    ]
    for n in (100, 1000, 10000, 50000, 120000):
        items.append(("text%d" % n, text(rng, n)))
    for n in (1, 7, 100, 1000, 10000, 40000, 65535, 65536):
        items.append(("random%d" % n, rb(n)))
    for n in (1000, 70000, 140000):
        items.append(("zeros%d" % n, b"\0" * n))
    for p in (2, 3, 7, 64, 257, 1000, 32767, 32768, 32769):
        unit = rb(p)
        items.append(("period%d" % p, (unit * (100000 // p + 2))[: max(2 * p + 50, min(100000, 3 * p))]))
    r = rb(300)
    items.append(("dist32768", r + rb(32768 - 300) + r))
    items.append(("dist32769", r + rb(32769 - 300) + r))
    items.append(("counters", b"".join(struct.pack("<I", i * 7) for i in range(8000))))
    items.append(("floats", b"".join(struct.pack(">d", rng.uniform(-1, 1)) for _ in range(3000))))
    mixed = bytearray(text(rng, 30000))
    for _ in range(600):
        mixed[rng.randrange(len(mixed))] = rng.randrange(256)
    items.append(("mixed", bytes(mixed)))
    items.append(("mapdump", map_dump(rng, 40000)))
    for k in range(20):
        items.append(("smalltext%d" % k, text(rng, rng.randrange(1, 600))))
        items.append(("smallrand%d" % k, rb(rng.randrange(1, 300))))
    return items


def b64(b):
    return base64.b64encode(b).decode()


def lua_cases(entries):
    return "return {\n" + "".join("\t{ " + ", ".join(
        "%s = %s" % (k, json.dumps(v) if not isinstance(v, bool) else ("true" if v else "false"))
        for k, v in e.items()) + " },\n" for e in entries) + "}\n"


def chunks(entries, budget, size):
    out, cur, used = [], [], 0
    for e in entries:
        s = size(e)
        if cur and used + s > budget:
            out.append(cur)
            cur, used = [], 0
        cur.append(e)
        used += s
    if cur:
        out.append(cur)
    return out


def gzip_with_header(raw, data, rng, flags):
    """A gzip member Python builds by hand: FEXTRA, FNAME, FCOMMENT and FHCRC as asked."""
    flg = 0
    extra = b""
    if "extra" in flags:
        flg |= 4
        payload = b"AB" + struct.pack("<H", 3) + b"xyz"
        extra += struct.pack("<H", len(payload)) + payload
    if "name" in flags:
        flg |= 8
        extra += b"example_save.txt\0"
    if "comment" in flags:
        flg |= 16
        extra += b"made by the oracle\0"
    head = b"\x1f\x8b\x08" + bytes([flg | (2 if "hcrc" in flags else 0)]) + struct.pack("<I", rng.randrange(2**32)) + b"\x00\x03" + extra
    if "hcrc" in flags:
        head += struct.pack("<H", zlib.crc32(head) & 0xFFFF)
    return head + raw + struct.pack("<II", zlib.crc32(data), len(data) & 0xFFFFFFFF)


def theirs(items):
    rng = random.Random(SEED + 1)
    out = []
    for name, data in items:
        def add(tag, fmt, stream):
            out.append({"name": "%s %s" % (name, tag), "fmt": fmt, "data": b64(stream),
                        "sha": hashlib.sha256(data).hexdigest(), "size": len(data)})

        def comp(level, wbits, mem=8, strategy=zlib.Z_DEFAULT_STRATEGY):
            c = zlib.compressobj(level, zlib.DEFLATED, wbits, mem, strategy)
            return c.compress(data) + c.flush()

        for level in range(10):
            add("zlib L%d" % level, "zlib", comp(level, 15))
        for sname, s in (("filtered", zlib.Z_FILTERED), ("huffman", zlib.Z_HUFFMAN_ONLY),
                         ("rle", zlib.Z_RLE), ("fixed", zlib.Z_FIXED)):
            for level in (1, 6, 9):
                add("zlib %s L%d" % (sname, level), "zlib", comp(level, 15, 8, s))
        for wb in range(9, 15):
            add("zlib wbits%d" % wb, "zlib", comp(6, wb))
        for mem in (1, 9):
            add("zlib mem%d" % mem, "zlib", comp(6, 15, mem))
        for level in (0, 1, 6, 9):
            add("raw L%d" % level, "raw", comp(level, -15))
        for wb in range(9, 15):
            add("raw wbits%d" % wb, "raw", comp(6, -wb))
        add("raw fixed", "raw", comp(6, -15, 8, zlib.Z_FIXED))
        for level in (1, 6, 9):
            add("gzip L%d" % level, "gzip", gzip.compress(data, level, mtime=0))
        raw = comp(6, -15)
        add("gzip header all", "gzip", gzip_with_header(raw, data, rng, ("extra", "name", "comment", "hcrc")))
        add("gzip header name", "gzip", gzip_with_header(raw, data, rng, ("name",)))
        add("gzip header hcrc", "gzip", gzip_with_header(raw, data, rng, ("hcrc",)))
    return out


def python_verdict(fmt, stream):
    """sha256 of what Python reads from the whole stream, or False when it refuses it. An
    empty input is refused, as zlib does (gzip.decompress reads it as no members)."""
    if not stream:
        return False
    try:
        if fmt == "gzip":
            out = gzip.decompress(stream)
        else:
            d = zlib.decompressobj(15 if fmt == "zlib" else -15)
            out = d.decompress(stream, 1 << 21)
            if d.unconsumed_tail:
                return None
            if not d.eof or d.unused_data:
                return False
        if len(out) > 200000:
            return None
        return hashlib.sha256(out).hexdigest()
    except (zlib.error, gzip.BadGzipFile, EOFError, OSError):
        return False


def fuzz(items, count):
    rng = random.Random(SEED + 2)
    small = [(n, d) for n, d in items if 0 < len(d) <= 12000]
    out = []
    while len(out) < count:
        name, data = rng.choice(small)
        fmt = rng.choice(["raw", "zlib", "gzip"])
        level = rng.randrange(10)
        if fmt == "gzip":
            stream = gzip.compress(data, level, mtime=0)
        else:
            c = zlib.compressobj(level, zlib.DEFLATED, 15 if fmt == "zlib" else -15, 8,
                                 rng.choice([zlib.Z_DEFAULT_STRATEGY, zlib.Z_FIXED, zlib.Z_HUFFMAN_ONLY]))
            stream = c.compress(data) + c.flush()
        s = bytearray(stream)
        kind = rng.choice(["flip", "byte", "truncate", "delete", "insert", "flip2"])
        if kind in ("flip", "flip2"):
            for _ in range(1 if kind == "flip" else 2):
                i = rng.randrange(len(s))
                s[i] ^= 1 << rng.randrange(8)
        elif kind == "byte":
            s[rng.randrange(len(s))] = rng.randrange(256)
        elif kind == "truncate":
            del s[rng.randrange(len(s)):]
        elif kind == "delete":
            del s[rng.randrange(len(s))]
        else:
            s.insert(rng.randrange(len(s) + 1), rng.randrange(256))
        verdict = python_verdict(fmt, bytes(s))
        if verdict is None:
            continue
        out.append({"name": "fuzz%d %s %s %s" % (len(out), name, fmt, kind), "fmt": fmt,
                    "data": b64(bytes(s)), "sha": verdict})
    return out


def gen(d):
    os.makedirs(d, exist_ok=True)
    items = corpus()
    with open(os.path.join(d, "corpus.json"), "w", encoding="utf-8") as f:
        json.dump({n: hashlib.sha256(b).hexdigest() for n, b in items}, f)
    ours = [{"name": n, "data": b64(b)} for n, b in items]
    for i, c in enumerate(chunks(ours, 150000, lambda e: len(e["data"]) * 3 // 4 + 1)):
        with open(os.path.join(d, "ours_%02d.luau" % i), "w", encoding="utf-8", newline="\n") as f:
            f.write(lua_cases(c))
    th = theirs(items)
    for i, c in enumerate(chunks(th, 400000, lambda e: len(e["data"]))):
        with open(os.path.join(d, "theirs_%02d.luau" % i), "w", encoding="utf-8", newline="\n") as f:
            f.write(lua_cases(c))
    fz = fuzz(items, 2000)
    for i, c in enumerate(chunks(fz, 400000, lambda e: len(e["data"]))):
        with open(os.path.join(d, "fuzz_%02d.luau" % i), "w", encoding="utf-8", newline="\n") as f:
            f.write(lua_cases(c))
    accepted = sum(1 for e in fz if e["sha"])
    print("corpus %d inputs (%d bytes); theirs %d streams; fuzz %d streams (%d accepted by Python)" % (
        len(items), sum(len(b) for _, b in items), len(th), len(fz), accepted))


def check(d):
    items = dict(corpus())
    ok = bad = 0
    levels = set()
    notes = []
    folder = os.path.join(d, "ours")
    for fname in sorted(os.listdir(folder)):
        with open(os.path.join(folder, fname), encoding="utf-8") as f:
            for line in f:
                if not line.strip():
                    continue
                name, fmt, level, data = line.rstrip("\n").split("\t")
                stream = base64.b64decode(data)
                try:
                    if fmt == "raw":
                        out = zlib.decompress(stream, -15)
                    elif fmt == "zlib":
                        out = zlib.decompress(stream)
                    else:
                        out = gzip.decompress(stream)
                        if zlib.decompress(stream, 31) != out:
                            raise ValueError("zlib and gzip disagree")
                    good = out == items[name]
                except Exception as e:
                    good = False
                    out = str(e).encode()
                if good:
                    ok += 1
                    levels.add((fmt, int(level)))
                else:
                    bad += 1
                    if len(notes) < 10:
                        notes.append("FAIL %s %s L%s: %r" % (name, fmt, level, out[:80]))
    print("python decoded ours: %d passed, %d failed, %d format and level pairs" % (ok, bad, len(levels)))
    for n in notes:
        print(" ", n)
    return 1 if bad or len(levels) != 30 else 0


if __name__ == "__main__":
    if sys.argv[1] == "gen":
        gen(sys.argv[2])
    else:
        sys.exit(check(sys.argv[2]))
