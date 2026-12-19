--!nonstrict
-- Third-party code and data (see docs/README.md, Credits):
-- Poly1305 follows poly1305-donna (public domain or MIT, Andrew Moon):
--   https://github.com/floodyberry/poly1305-donna
-- tests/vectors.luau: NIST SHAVS vectors (public domain): https://csrc.nist.gov/projects/cavp
-- tests/vectors.luau: vectors from RFC 1321, 2202, 4231, 4648, 5869, 6070, 7914, and 8439 and
--   draft-irtf-cfrg-xchacha (IETF Trust):
--   https://trustee.ietf.org/documents/trust-legal-provisions/

local Helpers = require("@lib_helpers/server/api")

-- Loading the facade builds the lookup tables once at startup.
require("./crypto")

Helpers.addTests("lib_crypto", function()
	return require("./tests")
end)
