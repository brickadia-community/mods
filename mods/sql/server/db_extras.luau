--!nonstrict
-- uuid(), uuid7(), and ulid(), through lib_id (Database.setId), and compress() and
-- uncompress(), through lib_pack (Database.setPack). Without the mod a function needs, a
-- statement that calls it fails at compile time.

-- tells database.luau that this part has loaded again
require("./db_stamp").loaded = os.clock()

local M = {}

function M.make(P)
	local NULL, fail, failAt, MAX_TEXT = P.NULL, P.fail, P.failAt, P.MAX_TEXT
	local F = P.functions
	local checkSize, defFunc, textArg = F.checkSize, F.defFunc, F.textArg
	local St = P.storage

	local Id = nil -- lib_id's API

	local function setId(api)
		Id = api
	end

	local ID_FUNCS = { uuid = true, uuid7 = true, ulid = true }
	local PACK_FUNCS = { compress = true, uncompress = true }

	local function needId(name: string, at: number?)
		if not Id then
			failAt(at, "%s needs the lib_id mod", name)
		end
	end

	local function needPack(name: string, at: number?)
		if not St.packApi() then
			failAt(at, "%s needs the lib_pack mod", name)
		end
	end

	-- a random UUID (version 4)
	defFunc("uuid", 0, 0, function()
		return Id.uuid4()
	end)

	-- a UUID that sorts by the time it was made (version 7)
	defFunc("uuid7", 0, 0, function()
		return Id.uuid7()
	end)

	-- a ULID: within one millisecond each one sorts after the one before
	defFunc("ulid", 0, 0, function()
		local id, why = Id.ulid()
		if not id then
			fail("%s", tostring(why))
		end
		return id
	end)

	-- Text as zlib data in Z85, as compressed pages store it (level 1); NULL gives NULL.
	defFunc("compress", 1, 1, function(a)
		if a[1] == NULL then
			return NULL
		end
		local z = St.packCall(St.packApi().compressText, textArg(a[1]), 1, true)
		if type(z) ~= "string" then
			fail("compress() failed")
		end
		checkSize(#z)
		return z
	end)

	-- The text compress() wrote, at most MAX_TEXT bytes of it: longer fails, and text that
	-- isn't compressed data gives NULL.
	defFunc("uncompress", 1, 1, function(a)
		if a[1] == NULL then
			return NULL
		end
		local ok, plain, why =
			pcall(St.packCall, St.packApi().decompressText, textArg(a[1]), MAX_TEXT)
		if ok and type(plain) == "string" then
			return plain
		end
		if ok and type(why) == "string" and string.find(why, "output is over", 1, true) then
			fail("string or blob too big: the text is over %d bytes uncompressed", MAX_TEXT)
		end
		return NULL
	end)

	for name in ID_FUNCS do
		F.NEEDS[name] = needId
	end
	for name in PACK_FUNCS do
		F.NEEDS[name] = needPack
	end

	return {
		setId = setId,
	}
end

return M
