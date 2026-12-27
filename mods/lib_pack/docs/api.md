# Lua API

Require the API as [Use it from your mod](README.md#use-it-from-your-mod) shows:

```luau
local Pack = require("@lib_pack/server/api")
```

Data arguments are strings or buffers, and results are strings of bytes. The examples
below show what the game printed. `hex` stands for any function that writes bytes as hex,
such as lib_crypto's `Crypto.hex`.

## How errors come back

- **Bad data and sizes over the limits** return `nil` and a message: a damaged stream, a
  truncated MessagePack value, a value that can't be encoded, an output over the limit.
  Messages say what was wrong, such as `incorrect header check` or
  `output is over 10 bytes`.
- **Wrong arguments** raise an error that names the function: a level that isn't a whole
  number from 0 to 9, data that isn't a string or a buffer, an unknown option, or a negative
  `maxBytes`.

```luau
print(Pack.zlib.decompress("not zlib")) --> nil	incorrect header check
print(pcall(Pack.zlib.compress, "x", 12)) --> false	Pack.zlib.compress: level must be a whole number from 0 to 9
```

## Limits

| Constant | Value | Meaning |
|---|---|---|
| `Pack.MAX_BYTES` | 131072 | Bytes a call that can't wait reads or writes (see [Calls in tasks](#calls-in-tasks)), about 0.1 s of level 9 compression on text. |
| `Pack.MAX_JOB_BYTES` | 1048576 | Bytes a call in a task, or a [job](#jobs), reads or writes. |
| `Pack.MAX_DEPTH` | 256 | Arrays and maps inside each other. A table that holds itself fails here. |
| `Pack.STEP_SECONDS` | 0.003 | Seconds of each tick that all calls in tasks share, and that `job:step()` runs when given no time. |

Past the limit a call returns `nil` and a message, such as
`the input is 300000 bytes, over Pack.MAX_BYTES (131072); in a task the limit is Pack.MAX_JOB_BYTES`.

## DEFLATE, zlib, and gzip

`level` is a whole number from 0 (stored, no compression) to 9 (smallest); it defaults to 6.
`maxBytes` caps the output: decompression stops and fails as soon as the output would pass
it, so a zip bomb costs no more than its limit. It defaults to, and can't be over,
`Pack.MAX_BYTES` (`Pack.MAX_JOB_BYTES` in a task or a job).

| Function | Returns |
|---|---|
| `Pack.zlib.compress(data, level?)` | A zlib stream (RFC 1950): a 2-byte header, DEFLATE data, an Adler-32. |
| `Pack.zlib.decompress(data, maxBytes?)` | The data a zlib stream holds. |
| `Pack.gzip.compress(data, level?)` | A gzip member (RFC 1952) with no name and time 0, so the same input always gives the same bytes. |
| `Pack.gzip.decompress(data, maxBytes?)` | The data of every gzip member in `data`, joined. |
| `Pack.deflate(data, level?)` | Raw DEFLATE data (RFC 1951), no header. |
| `Pack.inflate(data, maxBytes?)` | The data raw DEFLATE holds. |
| `Pack.decompress(data, maxBytes?)` | gzip or zlib, told apart by the first two bytes. |

```luau
local z = Pack.zlib.compress("hello hello hello hello", 9)
print(#z, hex(z)) --> 15	78dacb48cdc9c957c02001680308b1
print(Pack.zlib.decompress(z)) --> hello hello hello hello
print(Pack.zlib.decompress(z, 10)) --> nil	output is over 10 bytes
print(hex(Pack.gzip.compress("hi"))) --> 1f8b08000000000000ffcbc80400ac2a93d802000000
print(Pack.decompress(Pack.gzip.compress("either"))) --> either
print(Pack.gzip.decompress(Pack.gzip.compress("ab") .. Pack.gzip.compress("cd"))) --> abcd
```

The decoders read stored, fixed, and dynamic blocks, every window size, and gzip headers
with any of the optional name, comment, extra, and header CRC fields. They follow zlib's
rules for what is valid, and check the Adler-32 or CRC-32 and the length. They fail on
data after the end of the stream (`1 bytes after the end of the zlib stream`), except that
gzip allows trailing zero bytes, as `gzip -d` does, and on empty input:
`Pack.gzip.decompress("")` returns `nil` and `unexpected end of data`. Preset dictionaries
are not supported.
Messages include `incorrect header check`, `incorrect data check`,
`invalid distance too far back`, `invalid block type`, `unexpected end of data`, and
`output is over N bytes`.

The encoder makes the same choices as zlib at each level (hash chains, lazy matching from
level 4) and picks stored, fixed, or dynamic Huffman for each block, whichever is smallest.
Its output is not byte for byte the same as zlib's, but on text it is the same size to
within a fraction of a percent.

## MessagePack

`Pack.msgpack.encode(value, options?)` returns the bytes, and
`Pack.msgpack.decode(data, options?)` the value. Options are a table of booleans:

- `typed`: numbers are always written as floats and the game's integers as integers, so
  a round trip keeps the difference. Decoding gives integer values for MessagePack
  integers. Pack Array and Pack Map use this.
- `game`: Vector3, Rotator, Quat, and Color are written as extension types 1 to 4 (three or
  four big-endian doubles) and ByteColor as type 5 (four bytes), and read back as game
  values.

How values are written:

| Lua value | MessagePack |
|---|---|
| `nil`, `Pack.null` | nil |
| boolean | bool |
| whole number from -2^63 up to (not including) 2^64, integer value | the shortest int that holds it |
| other number, `-0`, NaN, infinities, `Pack.float(n)` | float 32 when it holds the value exactly, else float 64 |
| string | str when it is valid UTF-8, else bin |
| `Pack.bytes(s)`, buffer | bin |
| `Pack.ext(type, data)` | ext, fixext when the length allows |
| `Pack.array(t)`, or a table with `[1]` | array; it must be a list with no holes (use `Pack.null`) |
| `Pack.map(t, keys?)`, or a table without `[1]` | map: keys in `keys` order, then the rest sorted, numbers before strings before booleans |
| an empty table | an empty array (`Pack.map({})` for an empty map) |

Decoding gives strings for str and bin, `Pack.null` for nil, `Pack.array` and `Pack.map`
tables (the map keeps the key order it was read in), and `Pack.ext` values for extensions.
A map that has the same key twice, or a NaN key, fails.

```luau
print(hex(Pack.msgpack.encode({ name = "ExamplePlayer", score = 12 })))
--> 82a46e616d65ad4578616d706c65506c61796572a573636f72650c
print(hex(Pack.msgpack.encode({ 1, 2.5, "x", true, Pack.null }))) --> 9501ca40200000a178c3c0
print(hex(Pack.msgpack.encode(3, { typed = true })), hex(Pack.msgpack.encode(Pack.float(3)))) --> ca40400000	ca40400000
print(hex(Pack.msgpack.encode(Pack.map({ b = 1, a = 2 }, { "b", "a" })))) --> 82a16201a16102
print(hex(Pack.msgpack.encode(Vector3(1, 2, 3), { game = true })))
--> c718013ff000000000000040000000000000004008000000000000

local d = Pack.msgpack.decode("\x82\xa4name\xadExamplePlayer\xa5score\x0c")
print(d.name, d.score, Pack.kindOf(d)) --> ExamplePlayer	12	map
local t = Pack.msgpack.decode("\x93\x01\xcb\x40\x04\x00\x00\x00\x00\x00\x00\xc0", { typed = true })
print(typeof(t[1]), t[2], t[3] == Pack.null, #t) --> integer	2.5	true	3

print(Pack.msgpack.decode("\x93\x01")) --> nil	unexpected end of data
print(Pack.msgpack.decode("\x01\x02")) --> nil	1 bytes after the end of the value
print(Pack.msgpack.encode({ [1] = "a", [3] = "c" })) --> nil	a list can't have holes or other keys (use Pack.null for nil)
print(Pack.msgpack.encode(print)) --> nil	can't encode a value of type function
```

Integers from 2^53 to 2^63 - 1, and from -2^63 to -2^53, decode as the game's integer type,
so they stay exact. Unsigned integers above 2^63 - 1 (up to 2^64 - 1) don't fit the game's
signed 64-bit integer, so they decode as the nearest number (a double), which can be off by
up to 2,048: `Pack.msgpack.decode("\xcf\xff\xff\xff\xff\xff\xff\xff\xff")` gives
`18446744073709552000`, not 18446744073709551615. CBOR does the same.

### Timestamps

`Pack.msgpack.timestamp(seconds, nanoseconds?)` makes the timestamp extension (type -1) in
its shortest form, and `Pack.msgpack.readTimestamp(ext)` returns its seconds and
nanoseconds, or `nil` and a message.

```luau
local ts = Pack.msgpack.timestamp(1800000000, 500)
print(hex(Pack.msgpack.encode(ts))) --> d7ff000007d06b49d200
print(Pack.msgpack.readTimestamp(Pack.msgpack.decode(Pack.msgpack.encode(ts)))) --> 1800000000	500
```

## CBOR

`Pack.cbor.encode(value, options?)` and `Pack.cbor.decode(data, options?)` work like
MessagePack's, for CBOR (RFC 8949). The encoder uses preferred serialization: the shortest
head for every integer and length, and the shortest float (half, single, or double) that
holds the value. The decoder reads definite and indefinite lengths and checks that text is
UTF-8. Options:

- `typed`: as for MessagePack.
- `bytes` (decode): byte strings come back as `Pack.bytes` values, so they can be told
  apart from text and written back as byte strings. Without it they are strings.

| Function | Makes |
|---|---|
| `Pack.cbor.tag(n, value)` | A tagged value; decoding gives these back for every tag. |
| `Pack.cbor.simple(n)` | A simple value, 0 to 19 or 32 to 255. |
| `Pack.cbor.undefined` | The undefined value. |

```luau
print(hex(Pack.cbor.encode({ a = 1, b = { 2, 3 } }))) --> a26161016162820203
print(hex(Pack.cbor.encode(1.5))) --> f93e00
print(hex(Pack.cbor.encode(Pack.cbor.tag(1, 1363896240)))) --> c11a514b67b0
local c = Pack.cbor.decode("\xc1\x1a\x51\x4b\x67\xb0")
print(Pack.kindOf(c), c.tag, c.value) --> tag	1	1363896240
print(Pack.cbor.decode("\x42hi"), Pack.kindOf(Pack.cbor.decode("\x42hi", { bytes = true }))) --> hi	bytes
print(Pack.cbor.decode("\x7f\x65strea\x64ming\xff"), Pack.cbor.decode("\xf7"), Pack.cbor.decode("\xf0"))
--> streaming	undefined	simple(16)
print(Pack.cbor.encode(Pack.ext(1, ""))) --> nil	a MessagePack ext has no CBOR form
```

Bignums (tags 2 and 3) come back as tags around their bytes.

## Z85

`Pack.z85.encode(data)` writes data whose length is a multiple of 4 as Z85 (ZeroMQ RFC 32),
5 characters for every 4 bytes. `Pack.z85.decode(text)` reads it back; the text's length
must be a multiple of 5.

```luau
print(Pack.z85.encode("lib_pack")) --> y?Wu=Aa9l(
print(Pack.z85.encode("abc")) --> nil	Z85 needs a multiple of 4 bytes, got 3
```

## Base64

`Pack.base64.encode`, `Pack.base64.decode`, `Pack.base64url.encode`, and
`Pack.base64url.decode` are lib_crypto's (see its [Lua API](../../lib_crypto/docs/api.md)),
here so one library covers every encoding.

```luau
print(Pack.base64.encode("hi"), Pack.base64url.encode("\xfb\xff"), Pack.base64.decode("aGk=")) --> aGk=	-_8	hi
```

## Text: what the gates read and write

| Function | Returns |
|---|---|
| `Pack.compressText(data, level?, z85?)` | What Compress Text writes: zlib data as base64, or as Z85 when `z85` is true. |
| `Pack.decompressText(text, maxBytes?)` | What Decompress Text reads: base64 or Z85, of zlib or gzip data, with spaces around it allowed. |
| `Pack.packText(value, level?, z85?)` | `value` as typed MessagePack with game values, compressed as `compressText` does. |
| `Pack.unpackText(text, maxBytes?)` | The value packed text holds. Also reads base64 MessagePack that isn't compressed. |

```luau
print(Pack.compressText("hello hello hello hello", 9)) --> eNrLSM3JyVfAIAFoAwix
print(Pack.compressText("hello hello hello hello", 9, true)) --> C?Qti=b[7eZ-SU>0%(di
print(Pack.decompressText("C?Qti=b[7eZ-SU>0%(di")) --> hello hello hello hello
print(Pack.packText(Pack.array({ 1, 2, 3 }))) --> eJybfMq+gYHhlAMDiACSAC7eBHE=
local bomb = Pack.compressText(string.rep("a", 200000), 9)
print(#bomb, Pack.decompressText(bomb, 32768)) --> 292	nil	output is over 32768 bytes
```

## Values

| Name | Meaning |
|---|---|
| `Pack.null` | Stands for nil inside arrays and maps; the decoders return it for nil. |
| `Pack.array(t)` | Marks `t` as an array, so an empty one stays an array. Returns `t`. |
| `Pack.map(t, keys?)` | Marks `t` as a map; `keys`, a list, fixes the order keys are written in. Returns `t`. |
| `Pack.float(n)` | `n` written as a float even when it is whole. |
| `Pack.bytes(s)` | `s` (a string or buffer) written as binary: MessagePack bin, CBOR byte string. |
| `Pack.ext(type, data)` | A MessagePack extension, `type` from -128 to 127. |
| `Pack.kindOf(v)` | `"null"`, `"array"`, `"map"`, `"float"`, `"bytes"`, `"ext"`, `"tag"`, `"simple"`, or `"undefined"` for the values above, else `nil`. |
| `Pack.equal(a, b)` | Deep equality of values: kinds must match, NaN equals NaN, and integers (as keys too) and `Pack.float` values equal the numbers they hold. Raises past 256 levels. |

Fields: `Pack.float(n).value`, `Pack.bytes(s).value`, `Pack.ext(t, d).type` and `.data`,
a tag's `.tag` and `.value`, a simple value's `.value`. These are frozen. The constructors
raise for wrong arguments, such as `Pack.cbor.simple: expected 0 to 19 or 32 to 255`.

```luau
print(Pack.equal(Pack.msgpack.decode(Pack.msgpack.encode({ 1, 2 })), { 1, 2 })) --> true
```

## Calls in tasks

In a task, every function on this page spreads its own work over ticks: it works for a
slice of the tick, and when the slice is used up it waits for the next tick with
`task.wait()` and goes on. The call returns when the work is done, so the code reads as if
it ran at once, and the server keeps ticking:

```luau
task.spawn(function()
    local log = string.rep("ExamplePlayer joined the game. ", 20000)
    local z = Pack.zlib.compress(log, 9)
    print(#log, #z, Pack.zlib.decompress(z) == log) --> 620000	1559	true
end)
```

Where a call runs decides how it runs:

| Called from | Waits between slices | Limit |
|---|---|---|
| The body of `task.spawn`, `task.defer`, `task.delay`, or `task.every`, and the functions it calls | Yes | `Pack.MAX_JOB_BYTES` |
| A hook handler (`Guard`, `Intercept`, `Observe`, a gate's `Execute`) | No: handlers can't wait | `Pack.MAX_BYTES` |
| The top of `server.luau` and of the modules it requires | No | `Pack.MAX_BYTES` |
| A coroutine made with `coroutine.create` or `coroutine.wrap`, even inside a task | No: `task.wait` works only in tasks, so a call never yields to your `coroutine.resume` | `Pack.MAX_BYTES` |
| A console eval | Yes: it runs as a task, so a call that waits ends the eval at once and its result is lost; wrap the code in `coroutine.wrap` to run it to the end | `Pack.MAX_JOB_BYTES` |

A call that can't wait runs to the end, as it would in any other library: keep those under
`Pack.MAX_BYTES`, or start a task.

- **Time.** `Pack.STEP_SECONDS` (0.003) is the time of each tick that all calls in tasks
  share, from every mod that uses lib_pack; the gates have their own share
  (3 ms). Both come out of the time all mods share per tick
  ([lib_helpers](../../lib_helpers/docs/README.md#limits)): calls in tasks
  draw on it as the `lib_pack:lua` share, which `Helpers.stats()` lists, and wait while the
  other mods have used it. A call that fits in what is left of the tick
  returns in the same tick, without waiting. When several tasks have work, a task that ran
  in the last tick lets the ones that had to wait go first.
- **Cost.** Compressing 1 MiB of text at level 6 in a task took 127 ticks (2.1 s) for
  about 0.4 s of work, and the longest tick while it ran was 18.1 ms against 17.6 ms with
  nothing running. Level 9 took 73 ticks, and decompressing took 11. No slice of work went
  past 4.7 ms. Where a call can't wait, 128 KiB at level 9 holds up one tick for about
  75 ms.
- **Canceling.** `task.cancel`, `task.cancelAll`, or a reload of the mod that owns the task
  stops a call while it waits: it never returns, it leaves nothing half-written (the codecs
  write only to their own new strings and tables), and its memory is freed with the task.
- **Values.** Encoding reads the tables you pass while it works, so leave them as they are
  until the call returns.

## Jobs

`Pack.job(fn, ...)` runs one of the functions above (any `compress`, `decompress`,
`deflate`, `inflate`, `encode`, `decode`, `compressText`, `decompressText`, `packText`, or
`unpackText`) over as many ticks as it needs, with `Pack.MAX_JOB_BYTES` as the limit. It
checks the arguments at once, raising as the plain call would, and returns a job:

| Member | Meaning |
|---|---|
| `job:step(seconds?)` | Runs for up to `seconds` (default `Pack.STEP_SECONDS`) and returns whether the job has finished. |
| `job:wait(seconds?)` | Steps once a tick until the job finishes, then returns `job.result, job.error`. Call it from a task (`task.spawn`), not from a handler. |
| `job:cancel()` | Stops the job; `job.error` becomes `"canceled"`. |
| `job.done` | Whether the job has finished. |
| `job.result` | The result, once it finished and worked. |
| `job.error` | The message, once it finished and failed. |

```luau
local job = Pack.job(Pack.zlib.compress, string.rep("abcdefgh", 100000), 9)
local steps = 1
while not job:step() do
    steps += 1
end
print(steps, #job.result, job.error) --> 13	1194	nil

local bad = Pack.job(Pack.msgpack.decode, "\xc1")
bad:step()
print(bad.done, bad.result, bad.error) --> true	nil	byte 0xc1 is never used in MessagePack
print(pcall(Pack.job, print)) --> false	Pack.job: expected one of Pack's encode, decode, compress or decompress functions
```

The step count depends on the server. A job is for stepping by hand, for example a few
milliseconds at a time from your own tick loop; in a task, a plain call does the same with
less code (see [Calls in tasks](#calls-in-tasks)). `job:wait()` steps the job once per
tick from a task. Jobs don't share the tasks' time per tick: each step runs for the time it
is given.

## Tests

The [README](README.md#tests) says how to run the tests.
