# ID Library

Share code: `24u-c6z-s8h`.
View [In-Game](steam://run/2199420//?galleryMod=24u-c6z-s8h) or in the [Gallery](https://brickadia.com/gallery/24u-c6z-s8h).

ID Library (`lib_id`) makes and reads unique IDs, for logic gates and for server Luau. It is
written in Luau. Its gates are built with [lib_helpers](../../lib_helpers/docs/README.md), and
its hashes (SHA-256, and SHA-1 and MD5 for name-based UUIDs) and ChaCha20 come from
[lib_crypto](../../lib_crypto/docs/README.md); the game loads both with it.

- **UUIDs** (RFC 9562): random version 4, time-ordered version 7, name-based versions 5
  (SHA-1) and 3 (MD5), and the Nil and Max UUIDs.
- **ULIDs**: 26 characters that sort by creation time, with a monotonic mode.
- Parsing and validating, reading the version and timestamp, converting a ULID to a UUID
  and back (the same 128 bits), and comparing IDs.

The [Lua API](api.md) page lists every function.

## Quick start

Give each new entry an ID when a button is pressed:

1. Place a **Generate UUID** gate (category `Data - IDs`).
2. Wire the button's exec output to the gate's **Exec** input.
3. Wire the gate's **UUID** output to where the ID goes, for example the **Value** input of
   a **Push To Array** gate, and wire **Exec Out** to that gate's **Exec**.

Each pulse makes a new ID, such as `01a3185c-5000-7d3a-9f12-3a4b5c6d7e8f`. Leave
**Version** at 7 to get IDs that sort by the time they were made; set it to 4 for fully
random ones.

## Gates

Exec gates make a new result on every pulse of **Exec**, then pulse **Exec Out**, whether
the run worked or not. They also have **Failed** (boolean): true when the last run failed,
false when it worked, set before **Exec Out** fires. The other gates are pure: they update
whenever an input changes.

| Gate | Inputs | Outputs |
|---|---|---|
| Generate UUID | Exec; Version (integer, default 7: 4 random, 7 time-ordered; any other value makes 7); Uppercase (boolean, default off) | Exec Out; Failed (boolean); UUID (string) |
| Name UUID | Exec; Namespace (string, default `dns`: a UUID, or `dns`, `url`, `oid`, `x500`); Name (string, up to 4,096 bytes: a longer name fails); Version (integer, default 5: 5 is SHA-1, 3 is MD5, others fail) | Exec Out; Failed (boolean); UUID (string, empty on failure); Error (string) |
| Generate ULID | Exec; Monotonic (boolean, default on) | Exec Out; Failed (boolean: true on monotonic overflow); ULID (string) |
| Parse ID | Input (string) | Valid (boolean); Kind (`uuid` or `ulid`); Version (integer, 0 to 15, 0 for a ULID); Timestamp (integer, Unix ms for v7 and ULIDs, else 0); Canonical (string); Error (string) |
| Convert ID | Input (string: a UUID or a ULID) | UUID (string); ULID (string); Error (string) |
| Compare IDs | A, B (strings: UUIDs or ULIDs) | Order (integer: -1 when A sorts first, 1 when B does, else 0); Equal (boolean); Error (string) |

Input forms: UUIDs are read in the standard form (`01a3185c-5000-...`), in uppercase, in
braces (`{01A3185C-...}`), and as URNs (`urn:uuid:01a3185c-...`). ULIDs are read in either
case; I, L, O, and U are not in the ULID alphabet and are refused. Outputs are always in
the standard form: lowercase UUIDs, uppercase ULIDs. A failed parse, convert, or compare
writes empty strings, 0, and false, with the reason in **Error**.

Compare IDs orders by the 128-bit value, which is creation order for version 7 UUIDs and
ULIDs. A ULID and the UUID with the same bits are equal.

All ID gates share 2 ms of time per tick. Once it is spent, gates that need to run wait
for the next tick, in the order they asked. Pure gates keep their old outputs until then,
and exec gates pulse Exec Out once they have run. A Name UUID of a 4,096-byte name takes
about 0.3 ms and a Generate UUID a few microseconds, so hundreds of gates fit in a tick.

## Pick an ID

| Need | Pick |
|---|---|
| A unique ID with no other meaning | UUID version 4 |
| IDs that sort by when they were made: database keys, log entries, save slots | UUID version 7 |
| The same ID for the same name, on every server and every run | Name UUID, version 5 (use 3 only to match an older system) |
| A short, sortable ID that is easy to read aloud or type | ULID |
| A placeholder for "no ID" or "every ID" | Nil (`00000000-0000-0000-0000-000000000000`) or Max (`ffffffff-ffff-ffff-ffff-ffffffffffff`) |

Version 7 UUIDs and monotonic ULIDs made on one server always come out in increasing
order, even when many are made in the same millisecond: the gates and every mod that
uses the library share one generator. They also sort after the ones made before a world
load or a script reload: the library never stamps a time earlier than the true one (see
[`Id.now`](api.md#idnow-number)). IDs made on different servers sort by time only as well
as their clocks agree.

## Unique, not secret

The game has no operating-system random source, and `math.random` is shared by every mod,
so the library uses its own generator: ChaCha20, keyed with SHA-256 (both from
lib_crypto) over timing jitter, the time and memory addresses, and rekeyed from fresh
jitter at most every 10 seconds, when it is next used. That is plenty for IDs to be unique,
but not for them to be secret. Someone who can watch the server may be able to guess the
seed, version 7 UUIDs and ULIDs show when they were made, and each monotonic ULID is the
previous one plus 1. **Never use an ID from this library as a password, invite code, or
bearer token.**

## Change the limits

Hosts change the ID gates' time per tick for the whole server with the **ID Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Gate Time Per Tick | 2 ms | Time of each tick all ID gates together may use. |

## Use it from your mod

Add lib_id to your `bundle.json` dependencies, so the game loads it before your mod:

```json
{ "modId": "lib_id", "version": ">=0.2.0", "type": "Required", "order": "After" }
```

Require its API once, at the top of your `server/server.luau` (see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)):

```luau
local Id = require("@lib_id/server/api")
print(Id.uuid5("dns", "example.com")) --> cfbff0d1-9375-5685-968c-48ce8b15ae17
print(Id.toUlid("01a3185c-5000-7d3a-9f12-3a4b5c6d7e8f")) --> 01MCC5RM00FMX9Y4HT9DE6TZMF
print(Id.parse(Id.uuid7()).version) --> 7
```

Every mod gets the same table, so the gates and all mods share one clock and generator,
and their version 7 UUIDs and ULIDs sort together. The [Lua API](api.md) lists every
function.

## Tests

Run the in-game tests with `$ require("@lib_helpers/server/api").test("lib_id")` in chat.

## Credits

The mod is under the MIT License, like the rest of the repo.

- UUIDs follow [RFC 9562](https://www.rfc-editor.org/rfc/rfc9562). ULIDs follow the format
  that the [ULID specification](https://github.com/ulid/spec) describes; no text from the
  specification is copied here.
- ULID text uses Douglas Crockford's [Base32](https://www.crockford.com/base32.html)
  alphabet, as the ULID specification says.
- The random generator is a fast-key-erasure generator over ChaCha20, after Daniel J.
  Bernstein's [design](https://blog.cr.yp.to/20170723-random.html).
- The icon and screenshot use the "id-card" icon from
  [Font Awesome Free](https://fontawesome.com), whose icons are under
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); that license asks for this credit.
- Test data:
  - The examples of Appendices A and B of [RFC 9562](https://www.rfc-editor.org/rfc/rfc9562)
    (IETF Trust), in `server/tests/rfc9562.luau`.
  - Reference answers in `server/tests/names.luau` from Python's `uuid` module
    ([CPython](https://github.com/python/cpython), Python Software Foundation License
    Version 2).
