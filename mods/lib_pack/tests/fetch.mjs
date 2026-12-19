// Downloads the official test suites that tests/convert.mjs turns into Luau cases. Each file
// comes from a pinned commit (or a fixed RFC text) and must match its sha256; it lands in its
// own folder under .cache/tests/ at the repo root, which git ignores. The files are data:
// nothing here runs them.
//
//   node mods/lib_pack/tests/fetch.mjs
import { fileURLToPath } from 'node:url';
import { cached, fetchAll } from '../../../tools/fetch_pinned.mjs';

const MSGPACK = 'e04f6edeaae589c768d6b70fcce80aa786b7800e';
const CBOR = 'aba89b653e484bc8573c22f3ff35641d79dfd8c1';
const ZMQ = '8416923d8849b1cbbdff3f9344bfdb0b701321eb';

export const FILES = [
  {
    dir: 'msgpack-test-suite',
    name: 'msgpack-test-suite.json',
    url: `https://raw.githubusercontent.com/kawanet/msgpack-test-suite/${MSGPACK}/dist/msgpack-test-suite.json`,
    sha256: '8ea4d7aea19f7cf447ffe1031a4818bf5fd8b99dc28baf2b4a33fe9d8e5a5874',
  },
  {
    dir: 'cbor-test-vectors',
    name: 'appendix_a.json',
    url: `https://raw.githubusercontent.com/cbor/test-vectors/${CBOR}/appendix_a.json`,
    sha256: '80e78dc2f53cfdc9836094791d09e84c6818edf380f7cdd4be26a5c2dc4e9f3a',
  },
  {
    dir: 'rfc8949',
    name: 'rfc8949.txt',
    url: 'https://www.rfc-editor.org/rfc/rfc8949.txt',
    sha256: 'f1164a5b31a39350ad46abe29b83575eb933ca6c45366989c118b6b1058a214a',
  },
  {
    dir: 'zeromq-rfc32',
    name: 'README.md',
    url: `https://raw.githubusercontent.com/zeromq/rfc/${ZMQ}/content/docs/rfcs/32/README.md`,
    sha256: '3358b43a749ebf870805563a6651d084c5ee651aa706be8df224cadb89e32dd3',
  },
  {
    dir: 'zeromq-rfc32-src',
    name: 'spec_32.c',
    url: `https://raw.githubusercontent.com/zeromq/rfc/${ZMQ}/src/spec_32.c`,
    sha256: '7d9ee8ad6d6a24737395397e97741bd7fe7ff0128befcbd887c9074e343cf04a',
  },
];

export { cached };

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  await fetchAll(FILES);
}
