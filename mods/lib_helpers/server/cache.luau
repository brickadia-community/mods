--!nonstrict
-- A cache capped by its count of entries and by the sizes of its entries added up. When an
-- entry wouldn't fit, a plain cache starts over empty, which costs nothing per hit; an LRU
-- cache drops its least recently used entries until it fits, each in constant time. An
-- entry bigger than the whole cap isn't kept.

local Cache = {}

export type Options = {
	count: number,
	bytes: number?,
	lru: boolean?,
}

function Cache.new(options: Options)
	if type(options) ~= "table" then
		error("cache: expected an options table, such as { count = 256 }", 3)
	end
	local count = options.count
	if typeof(count) == "integer" then
		count = integer.tonumber(count)
	end
	if type(count) ~= "number" or count < 1 or count % 1 ~= 0 then
		error("cache: count must be a whole number of at least 1", 3)
	end
	local bytes = options.bytes
	if typeof(bytes) == "integer" then
		bytes = integer.tonumber(bytes)
	end
	if bytes ~= nil and (type(bytes) ~= "number" or bytes ~= bytes or bytes < 0) then
		error("cache: bytes must be a number of at least 0", 3)
	end
	local maxCount, maxBytes, lru = count, bytes or math.huge, options.lru == true
	-- key -> entry { key, value, size, older, newer }; the LRU list runs newest first
	local map = {}
	local n, size = 0, 0
	local newest, oldest = nil, nil

	local function unlink(e)
		local older, newer = e.older, e.newer
		if newer then
			newer.older = older
		else
			newest = older
		end
		if older then
			older.newer = newer
		else
			oldest = newer
		end
		e.older, e.newer = nil, nil
	end

	local function pushNewest(e)
		e.older = newest
		e.newer = nil
		if newest then
			newest.newer = e
		else
			oldest = e
		end
		newest = e
	end

	local function remove(key, e)
		map[key] = nil
		n -= 1
		size -= e.size
		if lru then
			unlink(e)
		end
	end

	local function clear()
		table.clear(map)
		n, size = 0, 0
		newest, oldest = nil, nil
	end

	local cache = {}

	-- The value kept for key, or nil. In an LRU cache it becomes the most recently used.
	if lru then
		function cache.get(_, key)
			local e = map[key]
			if e == nil then
				return nil
			end
			if e ~= newest then
				unlink(e)
				pushNewest(e)
			end
			return e.value
		end
	else
		function cache.get(_, key)
			local e = map[key]
			return if e then e.value else nil
		end
	end

	-- Keeps value for key. size is what the entry counts toward bytes (default the length
	-- of a string key, else 0). Returns false when the entry is bigger than bytes and isn't
	-- kept.
	function cache.set(_, key, value, entrySize: number?): boolean
		if key == nil then
			error("cache: a key can't be nil", 2)
		end
		local s = entrySize or (if type(key) == "string" then #key else 0)
		if typeof(s) == "integer" then
			s = integer.tonumber(s)
		end
		-- a negative or NaN size would undo the bytes cap for every later entry
		if type(s) ~= "number" or not (s >= 0) then
			error("cache: size must be a number of at least 0", 2)
		end
		local old = map[key]
		if old then
			remove(key, old)
		end
		if value == nil then
			return true
		end
		if s > maxBytes then
			return false
		end
		if n >= maxCount or size + s > maxBytes then
			if lru then
				while n > 0 and (n >= maxCount or size + s > maxBytes) do
					remove(oldest.key, oldest)
				end
			else
				clear()
			end
		end
		local e = { key = key, value = value, size = s }
		map[key] = e
		n += 1
		size += s
		if lru then
			pushNewest(e)
		end
		return true
	end

	-- Drops the entry for key.
	function cache.delete(_, key)
		local e = map[key]
		if e then
			remove(key, e)
		end
	end

	function cache.clear(_)
		clear()
	end

	-- How many entries it holds.
	function cache.count(_): number
		return n
	end

	-- The sizes of its entries added up.
	function cache.bytes(_): number
		return size
	end

	return cache
end

return Cache
