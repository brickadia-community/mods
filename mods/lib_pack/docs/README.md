# Pack Library

Share code: `b3n-c5t-m5x`.
View [In-Game](steam://run/2199420//?galleryMod=b3n-c5t-m5x) or in the [Gallery](https://brickadia.com/gallery/b3n-c5t-m5x).

Compression and compact encodings for gates and server Luau. Six gates in the
**Data - Encoding** category compress text and pack whole Array Vars and Map Vars into one
text field, so a long log, a scoreboard, or a list of positions fits in a single string a
gate can store, send, or save. For Lua there is DEFLATE with zlib and gzip framing,
MessagePack, CBOR, and Z85. Called from a task, every function spreads a big input over as
many ticks as it needs, so the server keeps ticking.

Everything is pure Luau. The DEFLATE code reads and writes the same data as zlib at every
level, and the encoders follow MessagePack, CBOR (RFC 8949), and Z85 (ZeroMQ RFC 32). Base64 comes from
[lib_helpers](../../lib_helpers/docs/api.md#hex-and-base64) and the gzip CRC-32 from
[lib_crypto](../../lib_crypto/docs/README.md).

The [Lua API](api.md) page lists every function, for scripts and other mods.

## Quick start

To shrink a long text:

1. Place a **Compress Text** gate and wire a string output (for example the output of
   **Concatenate**) into **Input**.
2. Pulse **Exec**. After **Exec Out**, **Output** holds the text as zlib data written in
   base64, and **Ratio** says how big it is next to Input: 0.25 means a quarter of the size.
3. Wire **Output** into a **Decompress Text** gate's **Input** and pulse its **Exec** to
   get the original text back.

To save a whole Array Var in one string:

1. Wire the **Array Var Ref** into a **Pack Array** gate's **Array** and pulse **Exec**.
   **Text** holds every element, and **Count** says how many there were.
2. Later, wire that text into an **Unpack Array** gate's **Text**, wire an Array Var into
   its **Array**, and pulse **Exec**. The array gets the same elements back, of the same
   type.

**Pack Map** and **Unpack Map** do the same for a Map Var.

## Use it from your mod

Add lib_pack to your `bundle.json` dependencies, so the game loads it before your mod:

```json
{ "modId": "lib_pack", "version": ">=0.2.0", "type": "Required", "order": "After" }
```

Require its API once, at the top of your `server/server.luau` (see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)):

```luau
local Pack = require("@lib_pack/server/api")

local log = string.rep("ExamplePlayer joined the game. ", 20)
local text = Pack.compressText(log)
print(#log, #text, Pack.decompressText(text) == log) --> 620	60	true

local saved = Pack.packText({ name = "ExamplePlayer", spawn = Vector3(0, 0, 100), scores = { 3, 5 } })
local back = Pack.unpackText(saved)
print(back.name, back.spawn.z, back.scores[2]) --> ExamplePlayer	100	5
```

Every mod gets the same table, so nothing is copied and calls cost the same as local
calls. A reload of lib_pack (`br.Content.Reload`) runs your mod again too, so your scripts
require the new table.

For big inputs, call from a task. There a call works for a slice of each tick and waits
for the next one by itself, up to 1 MiB; outside a task (a hook handler, the top of
`server.luau`) it runs to the end, up to 128 KiB. See
[Calls in tasks](api.md#calls-in-tasks):

```luau
task.spawn(function()
    local log = string.rep("ExamplePlayer joined the game. ", 20000)
    local z = Pack.zlib.compress(log, 9)
    print(#log, #z, Pack.zlib.decompress(z) == log) --> 620000	1559	true
end)
```

## How the gates run

- All six are exec gates: they run when **Exec** is pulsed, then pulse **Exec Out** once,
  whether the run worked or not.
- A run never holds up the server's tick. It takes its time from the gates' share of each
  tick (see [Limits](#limits)): a run that fits in what is left of the tick finishes in
  the tick of its pulse, so a small input costs no extra tick, and a bigger one goes on in
  the ticks after it and pulses **Exec Out** when it ends. A pulse that comes once the
  tick's time is used up waits for a later tick before it reads its inputs, in turn with
  the other owners' gates. A level 9 Compress Text of
  30,000 random letters from a two-letter alphabet, input made to be slow, took 40 ticks,
  and 40 such runs at once kept the longest tick within 2 ms of an idle one. **Busy** is true while a run goes on past the tick
  of its pulse.
- A pulse while the gate's last run is still busy replaces that run: the older run stops
  and never pulses **Exec Out**; the new one starts from the inputs as they are now. Wire
  **Busy** into the circuit, or wait for **Exec Out**, to pulse only when the gate is free.
  A gate removed while it runs stops its run.
- A run still going when its script reloads (`br.Content.Reload`) fails with
  `The run was stopped by a script reload`, and **Exec Out** pulses.
- **Failed** is true when the run failed and false when it worked. **Error** says why it
  failed, and is empty after a run that worked. A failed run sets every other output to
  its default.
- **Unpack Array** and **Unpack Map** fill the variable on the next tick, because the game
  does not let a gate change an array while it runs. Their outputs and **Exec Out** come in
  that same tick, so a gate wired after **Exec Out** sees the new elements. A failed unpack
  empties the variable. **Pack Array** and **Pack Map** only read theirs: a failed pack
  leaves it as it was.

## The gates

| Gate | Inputs | Outputs |
|---|---|---|
| Compress Text | Input, Level, Z85 | Output, Ratio, Error |
| Decompress Text | Input | Output, Error |
| Pack Array | Array, Level, Z85 | Text, Count, Error |
| Unpack Array | Text, Array | Count, Error |
| Pack Map | Map, Level, Z85 | Text, Count, Error |
| Unpack Map | Text, Map | Count, Error |

Every gate also has **Exec** in, and **Exec Out**, **Busy**, and **Failed** out.

### Compress Text

Compresses Input with DEFLATE and writes it as text.

| Port | Type | Meaning |
|---|---|---|
| Input | string in | The text to compress. |
| Level | integer in | From 0 (no compression, fastest) to 9 (smallest, slowest). The default, 6, is what most tools use. |
| Z85 | boolean in | Whether to write Z85 text, about 6% shorter than base64, instead of base64. |
| Output | string out | Input as zlib data in base64 or Z85 text, at most 32,768 bytes. |
| Ratio | number out | Output length divided by Input length; below 1 means Output is shorter. 0 for empty Input. |
| Error | string out | Why the run failed, or empty. |

Short or random text can come out longer than it went in: zlib adds 6 bytes and base64
adds a third. The run fails when Output would be over 32,768 bytes.

### Decompress Text

Turns compressed text back into the original text.

| Port | Type | Meaning |
|---|---|---|
| Input | string in | Text written by Compress Text. |
| Output | string out | The original text, at most 32,768 bytes. |
| Error | string out | Why the run failed, or empty. |

Input may be base64 or Z85, of zlib or gzip data, with spaces or line breaks around it, so
`base64 < file.gz` from another tool works too. The run fails, and decompresses no further,
once the output passes 32,768 bytes, so a small text that unpacks to gigabytes (a zip
bomb) costs no more than a normal one. It also fails when the result has a zero byte or
bytes that aren't UTF-8, which a text field can't hold.

### Pack Array

Packs every element of an Array Var into one text.

| Port | Type | Meaning |
|---|---|---|
| Array | Array Var Ref in | The Array Var Ref to pack. |
| Level | integer in | Compression level, as for Compress Text. |
| Z85 | boolean in | Whether to write Z85 text instead of base64. |
| Text | string out | The elements as base64 or Z85 text, at most 32,768 bytes; Unpack Array reads it back. |
| Count | integer out | How many elements were packed. |
| Error | string out | Why the run failed, or empty. |

The elements keep their type: text, numbers, integers, booleans, Vector3, Rotator, Quat,
Color, and ByteColor all come back as they were. An integer array stays an integer array.

### Unpack Array

Reads text from Pack Array and fills an Array Var with its elements.

| Port | Type | Meaning |
|---|---|---|
| Text | string in | Text written by Pack Array. |
| Array | Array Var Ref in | The Array Var Ref to fill. Its old elements are replaced. |
| Count | integer out | How many elements were unpacked. |
| Error | string out | Why the run failed, or empty. |

The run fails when the text holds a map or one value instead of an array, elements of
different types (integers and numbers together become numbers), lists inside the list,
text with zero bytes, or more than 65,536 elements, the most an Array Var holds.

### Pack Map

Packs every key and value of a Map Var into one text.

| Port | Type | Meaning |
|---|---|---|
| Map | Map Var Ref in | The Map Var Ref to pack. |
| Level | integer in | Compression level, as for Compress Text. |
| Z85 | boolean in | Whether to write Z85 text instead of base64. |
| Text | string out | The entries as base64 or Z85 text, at most 32,768 bytes; Unpack Map reads it back. |
| Count | integer out | How many entries were packed. |
| Error | string out | Why the run failed, or empty. |

### Unpack Map

Reads text from Pack Map and fills a Map Var with its keys and values.

| Port | Type | Meaning |
|---|---|---|
| Text | string in | Text written by Pack Map. |
| Map | Map Var Ref in | The Map Var Ref to fill. Its old entries are replaced. |
| Count | integer out | How many entries were unpacked. |
| Error | string out | Why the run failed, or empty. |

Keys must be text or whole numbers, as a Map Var's are, and all of one type; so must the
values. The run fails on anything else, on two keys that a Map Var would store as the
same key, or on more than 65,535 entries.

### What the text holds

Compress Text writes a zlib stream (RFC 1950) as standard base64 with `=` padding, or as
Z85 after adding up to three zero bytes to make its length a multiple of 4 (zlib ignores
them). Pack Array and Pack Map write the same around MessagePack: an array, or a map, of
the values, with Vector3, Rotator, Quat, and Color as extension types 1 to 4 (three or four
big-endian doubles) and ByteColor as type 5 (four bytes). Any MessagePack and zlib library
reads it, so a web page or a bot can read what the gates saved, and Unpack Array reads
base64 MessagePack written by other tools, compressed or not.

## Limits

- A text field holds at most 32,768 bytes of UTF-8 with no zero bytes. Every gate checks
  its output against that and fails with a reason instead of letting the game cut it.
- Unpack Array and Unpack Map decompress at most 262,144 bytes, so a short text can't make
  the server build a huge array.
- The gates together use about 3 ms of each server tick; a run that needs more goes on in
  the next ticks. A level 9
  Compress Text of 32,768 bytes of text takes about 25 ms of work, so about 9 ticks, and
  up to about 150 ms on input made to be slow, such as random letters from a two-letter
  alphabet. On text, level 6 comes out as small as level 9 in half the time, and level 1
  is eight times faster than 9 and about 30% bigger.
- The 3 ms is part of the gate time all mods share per tick (see
  [lib_helpers' limits](../../lib_helpers/docs/README.md#limits)), so
  runs also wait while the other mods' gates use it. One owner may have 16 Pack runs working
  at once; past that, a pulse of that owner's fails with
  `This owner has too many Pack gates working at once` before it reads its inputs. One owner
  may have 512 pulses waiting for time (`This owner has too many Pack gates waiting for time`
  past it), and all owners together 10,000. A run's input and result count against its
  owner's memory quota while it works.
- Lua calls in a task take up to `Pack.MAX_JOB_BYTES` (1 MiB) in and out and share
  `Pack.STEP_SECONDS` (3 ms) of each tick, drawn from the time all mods share as the
  `lib_pack:lua` share, so they also wait while other mods use it. Calls that can't wait take at most
  `Pack.MAX_BYTES` (128 KiB), about 0.1 s of level 9 compression. Past the limit a call
  returns `nil` and a message.
- Integers from MessagePack or CBOR that don't fit a signed 64-bit integer (from 2^63 to
  2^64 - 1) come back as the nearest number (a double), which can be off by up to 2,048.

### Change the limits

Hosts change some of these limits for the whole server with the **Pack Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Gate Time Per Tick | 3 ms | Time of each tick all Pack gates together may use. A run that needs more goes on in the next ticks. |
| Most Unpacked Bytes | 262,144 | The most bytes Unpack Array and Unpack Map decompress. |

## Tests

Run the in-game tests from chat with `$ require("@lib_helpers/server/api").test("lib_pack")` (see
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests)).

## Credits

The mod is under the MIT License, like the rest of the repo.

- The Huffman code-length limit in `server/deflate.luau` follows miniz's
  `tdefl_huffman_enforce_max_code_size` ([miniz](https://github.com/richgel999/miniz),
  Rich Geldreich, RAD Game Tools, and Valve Software, MIT). The license notice is in
  [`LICENSES/miniz.txt`](../LICENSES/miniz.txt) and at the top of `server/deflate.luau`.
- Parts of the DEFLATE code are ported from [zlib](https://zlib.net) (Jean-loup Gailly and
  Mark Adler, zlib License): the decoder in `server/inflate.luau` from `inflate.c` and
  `inftrees.c` (its checks, decode tables, and error messages), the matcher in
  `server/deflate.luau` from `deflate.c` (`longest_match`, `deflate_fast`, and
  `deflate_slow`) and its code-length coding from `trees.c`, and the levels use the tuning
  values of `configuration_table`. The zlib and gzip errors in `server/flate.luau` are
  zlib's messages. These are altered versions, rewritten in Luau. The license notice is in
  [`LICENSES/zlib.txt`](../LICENSES/zlib.txt) and at the top of `server/inflate.luau` and
  `server/deflate.luau`.
- The formats follow RFC 1950, RFC 1951, RFC 1952, RFC 8949 (CBOR), and the
  [MessagePack specification](https://github.com/msgpack/msgpack/blob/master/spec.md). Z85
  follows the format that [ZeroMQ RFC 32](https://rfc.zeromq.org/spec/32/) describes; no
  text from the specification is copied here.
- The icon and screenshot use the "file-zipper" icon from
  [Font Awesome Free](https://fontawesome.com), whose icons are under
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); that license asks for this credit.
- Test data:
  - The examples of Appendix A of [RFC 8949](https://www.rfc-editor.org/rfc/rfc8949)
    (IETF Trust), in `server/tests/core.luau`.
  - Reference answers in `server/tests/core.luau` and from `tests/flate_oracle.py` from
    Python's `zlib`, `gzip`, and `hashlib` modules ([CPython](https://github.com/python/cpython),
    Python Software Foundation License Version 2) and the [zlib](https://zlib.net) library
    (zlib License).
  - Suites that `tests/fetch.mjs` downloads, which are not stored in the repo:
    [msgpack-test-suite](https://github.com/kawanet/msgpack-test-suite) (MIT),
    [cbor/test-vectors](https://github.com/cbor/test-vectors), the Appendix A table of
    [RFC 8949](https://www.rfc-editor.org/rfc/rfc8949.txt) (IETF Trust), and the test data
    of [ZeroMQ RFC 32](https://github.com/zeromq/rfc) and its reference code
    (GPL-3.0-or-later).
