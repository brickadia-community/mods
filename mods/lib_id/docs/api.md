# Lua API

Other mods require the API as `@lib_id/server/api` (see
[Use it from your mod](README.md#use-it-from-your-mod)); scripts inside lib_id require
`server/id.luau`. Both get the same table.

```luau
local Id = require("@lib_id/server/api")
```

Functions that can fail return `nil` and a message; they don't raise errors. Every ID
argument takes a UUID in the standard form, in uppercase, in braces, or as a `urn:uuid:`
URN, or a ULID in either case. Results are always in the standard form: lowercase UUIDs,
uppercase ULIDs.

IDs are unique, not secret: never use one as a password, invite code, or bearer token. See
[Unique, not secret](README.md#unique-not-secret).

## Generate IDs

### `Id.uuid4(): string`

A random UUID (version 4: 122 random bits).

```luau
local id = Id.uuid4() -- "3f0c8a52-91d4-4b6e-a7c3-5e2f9d1b0a64"
```

### `Id.uuid7(): string`

A UUID that sorts by creation time (version 7): a 48-bit Unix time in milliseconds, a
12-bit counter, and 62 random bits. Within one millisecond the counter starts at a random
value below 2,048 and goes up by one per UUID (RFC 9562 section 6.2, method 1), so UUIDs
from one server always increase, also across a world load or script reload (see `Id.now`). If the counter runs out, the timestamp moves one millisecond ahead of the
clock. At about 2.6 µs per UUID one copy makes at most about 400 in a millisecond, so that
happens only in the first second after loading, while `Id.now` holds at the end of that
second.

```luau
local a, b = Id.uuid7(), Id.uuid7()
assert(a < b) -- standard-form v7 UUIDs sort as strings
```

### `Id.uuid5(namespace, name: string, limit: number?): (string?, string?)`

The UUID of `name` in `namespace` (version 5, SHA-1): the same on every server, every
time. `namespace` is a UUID or one of `"dns"`, `"url"`, `"oid"`, and `"x500"` (any case);
`Id.NS` holds the four standard namespace UUIDs. Fails when the namespace isn't a valid
ID, `name` isn't a string, or `name` is longer than `limit` bytes. `limit` defaults to
`Id.NAME_LIMIT`, 4,096 bytes, the same limit as the Name UUID gate; pass a larger one (a
number or an `integer`) to hash longer names (a 4,096-byte name takes about 0.3 ms), up to
262,128 bytes: the name and the 16-byte namespace go to lib_crypto, which takes at most
`Crypto.MAX_BYTES` (262,144) bytes a call, and a longer name fails with its message.

```luau
Id.uuid5(Id.NS.dns, "www.example.com") -- "2ed6657d-e927-568b-95e1-2665a8aea6a2"
local id, err = Id.uuid5("not a uuid", "x") -- nil, "Namespace: not a UUID ..."
local big = Id.uuid5(Id.NS.url, longText, 65536) -- names up to 64 KiB
```

### `Id.uuid3(namespace, name: string, limit: number?): (string?, string?)`

The same as `Id.uuid5`, with MD5 (version 3). Use it only to match a system that already
uses version 3. Both hash with lib_crypto's
[legacy hashes](../../lib_crypto/docs/api.md#legacy-hashes).

```luau
Id.uuid3("dns", "www.example.com") -- "5df41881-3aed-3515-88a7-2f4a814cf09e"
```

### `Id.ulid(options: { monotonic: boolean? }?): (string?, string?)`

A ULID: a 48-bit Unix time in milliseconds, then 80 random bits, as 26 characters of
Crockford Base32. By default it is monotonic: within one millisecond each ULID is the
previous one plus 1, so ULIDs from one server always increase. That fails (returns `nil`
and a message) only if the 80 random bits would overflow, which on average needs about 2^79
ULIDs in one millisecond. `{ monotonic = false }` draws fresh random bits
every time. Anyone who sees one monotonic ULID can work out the next, so a ULID is never
a secret.

```luau
local u = Id.ulid() -- "01MCC5RM00Q4X6M3T9K7R5W2ZC"
local r = Id.ulid({ monotonic = false })
```

### `Id.NIL`, `Id.MAX`

The Nil UUID `00000000-0000-0000-0000-000000000000` and the Max UUID
`ffffffff-ffff-ffff-ffff-ffffffffffff`.

## Read IDs

### `Id.parse(s): ({ kind, version, variant, time, canonical }?, string?)`

Reads a UUID or a ULID. The result has:

- `kind`: `"uuid"` or `"ulid"`;
- `version` (UUIDs only): 0 to 15, from the version bits;
- `variant` (UUIDs only): `"rfc"` for RFC 9562 UUIDs, or `"ncs"`, `"microsoft"`, or
  `"future"`;
- `time`: Unix time in milliseconds, for version 7 UUIDs and ULIDs; `nil` for others;
- `canonical`: the ID in standard form.

Fails for anything else, with the reason.

```luau
local p = Id.parse("{017F22E2-79B0-7CC3-98C4-DC0C0C07398F}")
-- p.kind == "uuid", p.version == 7, p.variant == "rfc", p.time == 1645557742000,
-- p.canonical == "017f22e2-79b0-7cc3-98c4-dc0c0c07398f"
local bad, why = Id.parse("01KC5Z8ASM7P8MX9SCY1CB65PU") -- nil, "ULID has a character outside Crockford Base32"
```

### `Id.isValid(s): boolean`

Whether `s` is an ID that `Id.parse` reads.

### `Id.ulidTime(s): (number?, string?)`

A ULID's time in Unix milliseconds. Fails when `s` isn't a ULID.

```luau
Id.ulidTime("01ETXKWW007P8MX9SCY1CB65PB") -- 1609459200000
```

### `Id.toUuid(s): (string?, string?)` and `Id.toUlid(s): (string?, string?)`

The same 128 bits written as a UUID or as a ULID. Each takes either kind. Fails when `s`
isn't a valid ID.

```luau
local uuid = Id.toUuid("01KC5Z8ASM7P8MX9SCY1CB65PB") -- "019b0bf4-2b34-3d91-4ea7-2cf058b316cb"
assert(Id.toUlid(uuid) == "01KC5Z8ASM7P8MX9SCY1CB65PB")
```

### `Id.compare(a, b): (number?, string?)`

`-1` when `a` sorts before `b`, `1` when after, `0` when they hold the same 128 bits. The
order is by value, which is creation order for version 7 UUIDs and ULIDs; a ULID and the
UUID with the same bits compare equal. Fails when either isn't a valid ID.

```luau
Id.compare(Id.NIL, Id.MAX) -- -1
Id.compare("01KC5Z8ASM7P8MX9SCY1CB65PB", "019b0bf4-2b34-3d91-4ea7-2cf058b316cb") -- 0
```

## Time and randomness

### `Id.now(): number`

Unix time in milliseconds, with a fraction. It never goes backward. The game's `os.time()`
has whole seconds, so the library records when `os.time()` ticks over against
`os.clock()`. Until that anchor is good to 0.2 ms, `Id.now` reports the latest time the
readings allow, so it is never earlier than the true time:

- in the first second after loading, until `os.time()` first ticks over, it reports the
  end of that second, up to 1 s ahead;
- then it is at most about a frame ahead. On a 60 Hz server it is good to 20 ms within
  about a second of loading, and to 0.2 ms within about 6 s (at worst about 15 s);
- once good to 0.2 ms it reports the middle of the anchor's range, within 0.1 ms.

A world load or a script reload starts a fresh copy, with its clock and its v7 and ULID
state reset. Because a fresh copy never reads earlier than the true time, and loading
one takes about 7 ms, its first v7 UUIDs and ULIDs sort after the last ones the previous
copy made. The exceptions are a previous copy whose v7 timestamp had run ahead (more than
about 2,048 v7 UUIDs in its first second, see `Id.uuid7`) and a system clock set back.

### `Id.clockError(): number`

How far the clock anchor can be off, in milliseconds.

### `Id.random(n: number): buffer`

`n` bytes from the library's generator (ChaCha20 with fast key erasure), as a `buffer`,
unlike lib_crypto, whose results are byte strings. Use `buffer.tostring` for a string.
