# Crypto Library

Share code: `y4g-a7r-55e`.
View [In-Game](steam://run/2199420//?galleryMod=y4g-a7r-55e) or in the [Gallery](https://brickadia.com/gallery/y4g-a7r-55e).

Hashes, MACs, key derivation, and authenticated encryption, written in pure Luau for server
scripts: SHA-256, SHA-512, HMAC, HKDF, PBKDF2, ChaCha20, XChaCha20, Poly1305, the two
ChaCha20-Poly1305 AEADs, CRC-32, and hex and base64 text, plus MD5 and SHA-1 as
[legacy hashes](api.md#legacy-hashes) for formats that need them. Inputs are strings or
buffers and results are raw byte strings, so turn them into text with `Crypto.hex` or
`Crypto.base64url.encode` before you show or store them.

## Quick start

From your own mod (see [Use it from your mod](#use-it-from-your-mod) for the setup):

```luau
local Crypto = require("@lib_crypto/server/api")

print(Crypto.hex(Crypto.sha256("abc")))
-- ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad

local key = Crypto.sha256("a secret only the server knows") -- 32 bytes
-- 24 bytes, never used before with this key: here a message counter you keep
-- and store, so no number is used twice
local messageNumber = 1
local nonce = string.pack(">I8", messageNumber) .. string.rep("\0", 16)
local ct, tag = Crypto.xchacha20poly1305.encrypt(key, nonce, "hello", "header")
print(Crypto.xchacha20poly1305.decrypt(key, nonce, ct, tag, "header")) -- hello
```

The [API page](api.md) lists every function.

## Use it from your mod

1. Add lib_crypto to your `bundle.json` dependencies:

   ```json
   { "modId": "lib_crypto", "version": ">=0.3.0" }
   ```

2. Require its API once, at the top of your `server/server.luau` (see
   [Use other mods](../../../docs/modding/dependencies.md#4-call-its-lua-functions)):

   ```luau
   local Crypto = require("@lib_crypto/server/api")
   print(Crypto.hex(Crypto.sha256("abc"))) --> ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
   print(Crypto.base64url.encode(Crypto.hmac("sha256", "key", "message"))) --> bp7ym3X__Ft6uuUn1Y_a2y_kLnIZARl2kXNDBl9Y7Uo
   ```

You get the library's own table, so nothing is copied and calls cost the same as local calls.

## Gates

None. The mod defines no components or bricks: everything is Lua.

## Limits

- Everything runs in the game's Luau interpreter, on the server tick that calls it. Hash
  and encrypt kilobytes per call, not megabytes: one call takes at most `Crypto.MAX_BYTES`
  (256 KiB, about 0.1 s) and returns `nil` and a message past that. `Crypto.pbkdf2` runs
  every iteration before it returns, so it refuses more than 4096 iterations times output
  blocks (about 0.2 s); `Crypto.pbkdf2Job` derives a key over as many ticks as it needs.
- The library has no random number generator. Keys and nonces have to come from somewhere
  else, and `math.random` is not a safe source (another mod can reseed it).
- ChaCha20-Poly1305 takes a 12-byte nonce, too short to pick at random safely; it is there
  to talk to other systems. Use XChaCha20-Poly1305, whose 24-byte nonce is safe to
  pick at random, and never encrypt two messages with the same key and nonce.
- Poly1305 on its own is a one-time authenticator: a key must never sign two messages.
  The AEADs derive a fresh Poly1305 key for each nonce.
- CRC-32 catches accidents only. Anyone can make data with a matching CRC.
- MD5 and SHA-1 are broken: anyone can make two inputs with the same digest. They are
  there for compatibility (UUID versions 3 and 5, HMAC-SHA1 for TOTP, old checksums); never
  use them to protect anything.
- Public-key crypto (signatures, key exchange) and memory-hard password hashes are not
  included.

## Credits

The mod is under the MIT License, like the rest of the repo.

- Poly1305 (`server/poly1305.luau`) uses the 26-bit limb layout of
  [poly1305-donna](https://github.com/floodyberry/poly1305-donna) by Andrew Moon (public
  domain or MIT). The other algorithms are written from their standards: FIPS 180-4,
  RFC 1321, RFC 2104, RFC 5869, RFC 8018, RFC 8439, and draft-irtf-cfrg-xchacha.
- CRC-32 (`server/crc32.luau`) is the checksum of ISO 3309 and ITU-T V.42, as zlib and
  PNG use it. It reads four bytes at a time with the slicing-by-N tables of Michael Kounavis
  and Frank Berry (Intel).
- The icon and screenshot use the "lock" icon from [Font Awesome Free](https://fontawesome.com),
  whose icons are under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); that
  license asks for this credit.
- Test data:
  - Test vectors in `server/tests/vectors.luau` from NIST's SHAVS
    ([CAVP](https://csrc.nist.gov/projects/cryptographic-algorithm-validation-program)) and
    the FIPS 180 examples (works of the US government, in the public domain).
  - Test vectors in `server/tests/vectors.luau` from RFC 1321, RFC 2202, RFC 4231, RFC 4648,
    RFC 5869, RFC 6070, RFC 7914, RFC 8439, and draft-irtf-cfrg-xchacha
    ([RFC Editor](https://www.rfc-editor.org), IETF Trust).
  - Reference digests and keys from Python's `hashlib` module
    ([CPython](https://github.com/python/cpython), Python Software Foundation License
    Version 2).
  - The CRC-32 check value (`cbf43926` for `"123456789"`) from Greg Cook's
    [Catalogue of parametrised CRC algorithms](https://reveng.sourceforge.io/crc-catalogue/).
