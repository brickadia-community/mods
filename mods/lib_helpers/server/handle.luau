--!nonstrict
-- Handles for objects that change after they are made (shares, pools, gate runners, tick
-- tasks, counters, component maps, quotas). The game freezes a table another mod requires,
-- and every table inside it, in place, so an object a mod exports, or one inside a module
-- another mod requires, would be frozen and its next write would raise. A handle is a
-- frozen table with a protected metatable, which the game leaves alone. It shows only the
-- object's public names: a method is called with the object, a field reads as it is, any
-- other name reads as nil, and every write raises.

local Handle = {}

local HANDLE = {} -- the key, in each object, of its handle
local OBJECT = {} -- the key a handle answers with its object, for lib_helpers' own code

local function readOnly(_, k)
	error(`{tostring(k)} is read-only`, 2)
end

-- The handle of obj, made once, showing the names in names. getmetatable(obj) holds its
-- methods; fields set on obj itself (functions included) read as they are. An object
-- whose class has __iter can be iterated through its handle.
function Handle.of(obj, names: { string })
	local h = rawget(obj, HANDLE)
	if h then
		return h
	end
	local class = getmetatable(obj)
	local public = {}
	for _, k in names do
		public[k] = true
	end
	-- method name -> the method bound to obj
	local bound = {}
	local mt = {
		__index = function(_, k)
			if k == OBJECT then
				return obj
			end
			if not public[k] then
				return nil
			end
			local v = rawget(obj, k)
			if v ~= nil then
				return v
			end
			v = obj[k]
			if type(v) == "function" then
				local b = bound[k]
				if not b then
					b = function(_, ...)
						return v(obj, ...)
					end
					bound[k] = b
				end
				return b
			end
			return v
		end,
		__newindex = readOnly,
	}
	-- without __iter, a for loop over the handle sees its own empty table
	local iter = class and rawget(class, "__iter")
	if iter then
		mt.__iter = function()
			return iter(obj)
		end
	end
	h = setmetatable({}, mt)
	-- table.freeze refuses a protected metatable, so the protection comes after it
	table.freeze(h)
	mt.__metatable = "handle"
	rawset(obj, HANDLE, h)
	return h
end

-- The object behind handle h, or h itself when it isn't a handle. Only for lib_helpers'
-- own code and its tests, which reach past the public names.
function Handle.unwrap(h)
	if type(h) == "table" and getmetatable(h) == "handle" then
		return h[OBJECT] or h
	end
	return h
end

return Handle
