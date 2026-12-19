--!nonstrict
-- Values kept across reloads of the mods that use lib_helpers. A reload of a mod runs its
-- modules again, but lib_helpers keeps this table, so the next build of the mod finds the
-- value the last one made. A reload of lib_helpers itself runs every one of its modules
-- again, this one included, so the table starts over then.

local Keep = {}

-- key -> the value made for it. A local table: the game freezes a required module's table.
local kept: { [string]: any } = {}

-- The value kept under key, made with make() the first time. Errors when key isn't a
-- string or is empty, when make isn't a function, and when make gives nil.
function Keep.get(key: string, make: () -> any): any
	if type(key) ~= "string" or key == "" then
		error('Helpers.keep: give a key named after your mod, such as "my_mod:null"', 2)
	end
	if type(make) ~= "function" then
		error("Helpers.keep: give a function that makes the value", 2)
	end
	local v = kept[key]
	if v ~= nil then
		return v
	end
	v = make()
	if v == nil then
		error(`Helpers.keep: the value made for {key} is nil`, 2)
	end
	kept[key] = v
	return v
end

return Keep
