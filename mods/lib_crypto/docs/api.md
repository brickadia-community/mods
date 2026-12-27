# Lua API

Everything is on the table [`server/crypto.luau`](../server/crypto.luau) returns. Other mods
require it as `@lib_crypto/server/api` (see [Use it from your mod](README.md#use-it-from-your-mod)):

```luau
local Crypto = require("@lib_crypto/server/api")
```

**Bytes in, bytes out.** Every data, key, nonce, and salt argument takes a Luau string or a
`buffer`. Strings are byte strings: `"\0\255"` is two bytes. Every result is a string of raw
bytes, except `Crypto.crc32` (a number) and `Crypto.equal` (a boolean).

**Errors.** A wrong argument type, an unknown hash name, or a key or nonce of the wrong
size raises an error. Results that can legitimately fail (bad text to decode, a length out
of range, a message whose tag doesn't match) return `nil` instead.

**Limits.** So that one call never stalls the server for long, the hashes, MACs, key
derivation, ciphers, and AEADs take at most `Crypto.MAX_BYTES` (262,144) bytes of input per
call, all inputs together (keys, nonces, and tags aside). The `info` of HKDF and the salt of
PBKDF2 count once for each block of output, one hash long. Over that they return `nil` and a
message saying why; `encrypt` returns `nil, nil` and the message, so the message is never
mistaken for a tag. 256 KiB of SHA-256, the slowest of them, takes about 0.1 s. The text
encodings, `Crypto.equal` and `Crypto.crc32` have no limit: they run about ten times faster.

| Error message | When |
|---|---|
| `expected a string or a buffer, got <type>` | a data, key, nonce, or salt argument is neither (the text encodings put their name first, as in `hex: expected ...`) |
| `unknown hash '<name>' (expected sha256, sha512, sha1, or md5)` | the `name` argument of `hash`, `hmac`, `hkdf*`, `pbkdf2`, or `pbkdf2Job` |
| `key must be 32 bytes, got <n>` | ChaCha20, XChaCha20, HChaCha20, and the AEADs |
| `nonce must be <12, 16 or 24> bytes, got <n>` | 12 for ChaCha20, 24 for XChaCha20, 16 for HChaCha20 |
| `Poly1305 key must be 32 bytes` | `Crypto.poly1305` |
| `block counter out of range` | `counter` is negative, not whole, or the data runs past block 2^32 - 1 |
| `step: expected a number of iterations, got <type>` | `job:step` without a number |
| `hkdf: expected a number of bytes for length, got <type>` | `hkdf` or `hkdfExpand` without a number for `length` (named after the function) |
| `pbkdf2Job: resume is not the save() of a job with these arguments` | a `resume` table of the wrong shape |

## Text encodings

These are lib_helpers' [hex and base64](../../lib_helpers/docs/api.md#hex-and-base64)
codecs, so text another mod writes with them reads back here, and the other way around.

### `Crypto.hex(data): string`

Lowercase hex, two digits per byte.

### `Crypto.unhex(text): string?`

The bytes of hex text. Upper and lower case digits are accepted. Returns `nil` for an odd
length or any other character (spaces included).

```luau
Crypto.hex("hi")      -- "6869"
Crypto.unhex("6869")  -- "hi"
Crypto.unhex("686")   -- nil
```

### `Crypto.base64.encode(data): string` and `Crypto.base64.decode(text): string?`

Standard base64 (RFC 4648, `+` and `/`) with `=` padding.

### `Crypto.base64url.encode(data): string` and `Crypto.base64url.decode(text): string?`

URL-safe base64 (`-` and `_`) without padding. Use this one for ids and tokens that go into
text fields or chat.

Both decoders are strict, so each byte string has exactly one accepted text: `decode`
returns `nil` for a character outside the alphabet, a wrong length, padding that doesn't
match (`base64url` rejects any `=`), or unused low bits in the last character that aren't
zero.

```luau
Crypto.base64.encode("hi")      -- "aGk="
Crypto.base64url.encode("hi")   -- "aGk"
Crypto.base64url.decode("aGk=") -- nil: padding isn't accepted here
```

## Compare

### `Crypto.equal(a, b): boolean`

Whether two byte strings are the same, in time that doesn't depend on where they first
differ. Use it to check MACs and tags. The lengths are not secret: different lengths return
`false` at once.

```luau
if not Crypto.equal(Crypto.hmac("sha256", key, msg), tag) then
    return -- tampered with
end
```

## Checksums

### `Crypto.crc32(data, crc: number?): number`

The CRC-32 (IEEE, as in zip and PNG) of `data`, a number from 0 to 4294967295. Pass an
earlier result as `crc` to continue over more data. It catches accidents, not tampering.

```luau
Crypto.crc32("123456789")                    -- 3421780262 (0xCBF43926)
Crypto.crc32("6789", Crypto.crc32("12345"))  -- the same
```

## Hashes

### `Crypto.sha256(data): string?`

The 32-byte SHA-256 digest.

### `Crypto.sha512(data): string?`

The 64-byte SHA-512 digest.

### `Crypto.hash(name, data): string?`

`name` is `"sha256"` or `"sha512"`, or one of the [legacy hashes](#legacy-hashes), `"sha1"`
and `"md5"`.

```luau
Crypto.hex(Crypto.hash("sha512", "abc")) -- "ddaf35a1..."
```

## Legacy hashes

MD5 and SHA-1 are broken for security: anyone can make two different inputs with the same
digest (practical collisions). Never use them to protect anything: not for passwords, not
for signatures, and not to check that data hasn't been changed on purpose. Use SHA-256 for
all of that.

They are here for compatibility, where a format or another system names them: name-based
UUIDs (version 3 is MD5, version 5 is SHA-1, as [lib_id](../../lib_id/docs/README.md) makes
them), HMAC-SHA1 for TOTP codes in authenticator apps (RFC 6238), and old checksums. HMAC is
still sound with SHA-1, because its security doesn't rest on collisions, so
`Crypto.hmac("sha1", ...)` is fine for TOTP.

The names `"sha1"` and `"md5"` work everywhere a hash name goes: `Crypto.hash`,
`Crypto.hmac`, `Crypto.hkdf*`, `Crypto.pbkdf2`, and `Crypto.pbkdf2Job`.

### `Crypto.sha1(data): string?`

The 20-byte SHA-1 digest (FIPS 180-4).

### `Crypto.md5(data): string?`

The 16-byte MD5 digest (RFC 1321).

```luau
Crypto.hex(Crypto.md5("abc")) -- "900150983cd24fb0d6963f7d28e17f72"
Crypto.hex(Crypto.hmac("sha1", secret, counterBytes)) -- an HOTP/TOTP code's HMAC
```

## MACs and key derivation

### `Crypto.hmac(name, key, data): string?`

HMAC (RFC 2104) with SHA-256 (32 bytes) or SHA-512 (64 bytes), or a legacy hash: SHA-1
(20 bytes) or MD5 (16 bytes). Keys of any length work.

### `Crypto.hkdf(name, ikm, salt, info, length): string?`

HKDF (RFC 5869): extract, then expand to `length` bytes. `salt` and `info` may be `nil`; a
`nil` or empty salt means a block of zeros, as the RFC says. Returns `nil` when `length` is
negative, not whole, or more than 255 hash outputs (8160 bytes for SHA-256, 16320 for
SHA-512, 5100 for SHA-1, and 4080 for MD5).

```luau
local sessionKey = Crypto.hkdf("sha256", masterKey, nil, "session " .. id, 32)
```

### `Crypto.hkdfExtract(name, salt, ikm): string?`

The extract step alone: the pseudorandom key, one hash output long.

### `Crypto.hkdfExpand(name, prk, info, length): string?`

The expand step alone. `nil` for a bad `length`, as in `hkdf`.

### `Crypto.pbkdf2(name, password, salt, iterations, length): string?`

PBKDF2 with HMAC (RFC 8018). Slow by design, and it runs to the end before it returns:
every iteration costs two hash compressions on the calling tick, about 50 microseconds. So
it runs at most `Crypto.MAX_PBKDF2_WORK` (4096) iterations times output blocks (one block
per 32 bytes of key for SHA-256, 64 for SHA-512, 20 for SHA-1, and 16 for MD5), about
0.2 s. Returns `nil` and a message when `iterations` or `length` is below 1 or not whole, `length` is over
`Crypto.MAX_PBKDF2_LENGTH` (1024 bytes), or the work is over the limit: use
`Crypto.pbkdf2Job` for more iterations.

```luau
local stored = Crypto.pbkdf2("sha256", code, salt, 1000, 32)
```

### `Crypto.pbkdf2Job(name, password, salt, iterations, length, resume?)`

The same key, derived a few iterations at a time so that any iteration count works without
stalling the server. Returns a job, or `nil` and a message for the same bad arguments as
`pbkdf2` (there is no work limit). The job has:

- `job:step(n): boolean` runs at most `n` more iterations (a fraction is rounded down, so
  `step(2.5)` runs 2) and returns `true` once the key is ready. About 300 iterations take
  one 60 Hz tick's worth of time.
- `job.result`: the key as a byte string once `step` has returned `true`, `nil` before.
- `job:save()`: the progress so far as a table of strings and numbers (`nil` once the key
  is ready). Pass it as `resume` to a new job with the same arguments to carry on from
  there, for example after a server restart. A `resume` that isn't such a table raises an
  error; one saved from a job with other arguments gives a wrong key.

```luau
local job = assert(Crypto.pbkdf2Job("sha256", code, salt, 100000, 32))
task.spawn(function()
    while not job:step(250) do
        task.wait()
    end
    print(Crypto.hex(job.result))
end)
```

## Ciphers

These are raw stream ciphers: no tag, so anyone can flip bits in the result. Use an AEAD
below unless you are matching another system. Encrypting and decrypting are the same call.

### `Crypto.chacha20(key, nonce, data, counter: number?): string?`

ChaCha20 (RFC 8439): `data` XORed with the keystream for a 32-byte key and a 12-byte nonce,
starting at block `counter` (default 0).

### `Crypto.xchacha20(key, nonce, data, counter: number?): string?`

XChaCha20: the same with a 24-byte nonce.

### `Crypto.hchacha20(key, nonce): string`

HChaCha20: a 32-byte subkey from a 32-byte key and a 16-byte nonce. XChaCha20 is built on it.

### `Crypto.poly1305(key, data): string?`

The 16-byte Poly1305 tag of `data` under a 32-byte one-time key. Never use a key for two
messages.

## Authenticated encryption

Two AEADs, each a table with `encrypt` and `decrypt`:

- `Crypto.xchacha20poly1305`: 24-byte nonce, safe to pick at random. Use this one.
- `Crypto.chacha20poly1305`: RFC 8439, 12-byte nonce, for talking to other systems. A
  random 12-byte nonce is not safe.

Keys are 32 bytes. `aad` is extra data the tag covers but that isn't encrypted (a header,
an id); it may be `nil`, which is the same as `""`.

### `encrypt(key, nonce, plain, aad): (string?, string?)`

Returns the ciphertext (as long as `plain`) and the 16-byte tag. Store or send both, with
the nonce.

### `decrypt(key, nonce, ct, tag, aad): string?`

Returns the plaintext, or `nil` when the tag doesn't match: a wrong key, nonce, or `aad`, or
a changed ciphertext or tag. Nothing is decrypted before the tag checks out.

```luau
local A = Crypto.xchacha20poly1305
local ct, tag = A.encrypt(key, nonce, "the vault code is 4521", "vault 7")
local plain = A.decrypt(key, nonce, ct, tag, "vault 7") -- the text
local wrong = A.decrypt(key, nonce, ct, tag, "vault 8") -- nil
```

## Lower-level modules

The facade wraps modules that work on buffers only. They are there for code that needs
more control; arguments must be buffers and results are buffers.

- [`mac.luau`](../server/mac.luau): `Mac.hmac`, `Mac.hkdf*`, `Mac.pbkdf2`, and
  `Mac.pbkdf2Job(H, password, salt, iterations, length, resume)`, the job behind
  `Crypto.pbkdf2Job`, with `job.result` a buffer. `H` is the hash module
  (`require("./sha256")`, `require("./sha512")`, `require("./sha1")`, or `require("./md5")`).
  These have none of the facade's limits and don't check `resume`.
- [`sha256.luau`](../server/sha256.luau), [`sha512.luau`](../server/sha512.luau),
  [`sha1.luau`](../server/sha1.luau), [`md5.luau`](../server/md5.luau):
  `digest(buf)`, plus the `init`, `compress`, and `finish` state functions HMAC uses.
- [`chacha20.luau`](../server/chacha20.luau), [`poly1305.luau`](../server/poly1305.luau),
  [`aead.luau`](../server/aead.luau), [`bytes.luau`](../server/bytes.luau): the pieces
  above.

## Tests

Run the in-game tests from chat with a `$` line:

```luau
$ require("@lib_helpers/server/api").test("lib_crypto")
```

It gives the summary line with the time, and the first failures. It takes about a second,
during which the server doesn't tick. See
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests).
