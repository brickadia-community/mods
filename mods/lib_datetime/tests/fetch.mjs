// Downloads the pinned oracle packages: the tzdata wheel (IANA tzdata compiled by zic, read
// by tests/gen_zones.py and by Python's zoneinfo) and croniter with its one dependency, for
// the cron oracle. Each file must match its sha256 and lands in its own folder under
// .cache/tests/ at the repo root, which git ignores. Nothing here runs or unpacks them.
//
//   node mods/lib_datetime/tests/fetch.mjs
import { fileURLToPath } from 'node:url';
import { fetchAll } from '../../../tools/fetch_pinned.mjs';

// tzdata 2026.6 on PyPI is IANA release 2026f
export const TZDATA_VERSION = '2026.6';

const PYPI = 'https://files.pythonhosted.org/packages';

export const FILES = [
  {
    dir: 'lib_datetime-tzdata',
    name: `tzdata-${TZDATA_VERSION}-py2.py3-none-any.whl`,
    url: `${PYPI}/0a/66/9a06c2227fedfd4919f0eaaa8b94377d9730882a7e4f95823c9a331ab5e1/tzdata-${TZDATA_VERSION}-py2.py3-none-any.whl`,
    sha256: '0a10eec6e13ef16b627fabed9a5f2ba61a62b1c67f327305f4e7e412a70b4aec',
  },
  {
    dir: 'lib_datetime-croniter',
    name: 'croniter-8.0.0-py3-none-any.whl',
    url: `${PYPI}/49/27/426679d0bdd258206ad084c5edef29c317a8f645494d7e356f0c96a92ebc/croniter-8.0.0-py3-none-any.whl`,
    sha256: 'db08329d111d4f2d1e9265427430f3f885336d97fdf82635c9913e8fabc651bf',
  },
  {
    dir: 'lib_datetime-dateutil',
    name: 'python_dateutil-4.0.0-py3-none-any.whl',
    url: `${PYPI}/2f/a9/52b89563d154433d79b51ed1eb4842bf7334cb2696891a7fe135618853d7/python_dateutil-4.0.0-py3-none-any.whl`,
    sha256: 'a5e246f79eb80475e691bf93862cead98decd8a498cf53ba0516fcdc0f50dc1c',
  },
];

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  await fetchAll(FILES);
}
