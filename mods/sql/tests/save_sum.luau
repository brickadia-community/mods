-- A fingerprint of the tables save_fill.luau made: rows, bytes, a hash and Map Var entries.
local slots = {}
local names = { "players", "items", "events" }
for i, name in names do
	local b = at(i * 20)
	if not b then
		return "missing map var " .. name
	end
	table.insert(slots, { storage = Database.mapStorage(compOf(b, "MapVar")), name = name })
end
local db = Database.new({
	slots = function()
		return slots
	end,
})
local out = {}
for _, name in names do
	local res = db:exec("SELECT rowid, * FROM " .. name .. " ORDER BY rowid")
	local parts = {}
	for _, row in res.values do
		local f = {}
		for k, v in row do
			f[k] = Database.encodeValue(v)
		end
		table.insert(parts, table.concat(f, ","))
	end
	local s = table.concat(parts, "\n")
	-- a simple 32-bit FNV-1a over the rows
	local h = 2166136261
	for k = 1, #s do
		h = bit32.bxor(h, string.byte(s, k))
		h = (h * 16777619) % 4294967296
	end
	local pages = 0
	for _ in compOf(at(table.find(names, name) * 20), "MapVar").value do
		pages += 1
	end
	table.insert(
		out,
		string.format("%s rows %d bytes %d hash %08x entries %d", name, #res.values, #s, h, pages)
	)
end
return table.concat(out, "; ")
