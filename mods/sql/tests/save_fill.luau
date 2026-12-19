-- Fills three tables of 1,000 rows in Map Vars; save_sum.luau fingerprints them, before a
-- save and after the reload.
for _, b in grid:InBox(Vector3i(-100, -100, Z - 100), Vector3i(1000, 1000, Z + 100), 0) do
	b:Delete()
end
local slots = {}
local names = { "players", "items", "events" }
for i, name in names do
	local m = compOf(place("B_1x1_Gate_Variable_Map", i * 20), "MapVar")
	m.value = {}
	table.insert(slots, { storage = Database.mapStorage(m), name = name })
end
local db = Database.new({
	slots = function()
		return slots
	end,
})
db:exec(
	"CREATE TABLE players (id INTEGER PRIMARY KEY, name TEXT NOT NULL "
		.. "UNIQUE, points INTEGER DEFAULT 0, best REAL, joined TEXT)"
)
db:exec(
	"CREATE TABLE items (id INTEGER PRIMARY KEY, owner INTEGER, kind TEXT, weight REAL, note TEXT)"
)
db:exec("CREATE INDEX items_owner ON items (owner)")
db:exec("CREATE TABLE events (seq INTEGER, msg TEXT, at REAL, flag BOOLEAN)")
math.randomseed(7)
local words =
	{ "alpha", "it's", "a,b", "50%", "line\nbreak", "tab\there", "café", "", "ExamplePlayer" }
for i = 1, 1000 do
	db:exec("INSERT INTO players (name, points, best, joined) VALUES (?, ?, ?, ?)", {
		"ExamplePlayer" .. i,
		integer.create(math.random(-1000, 100000)),
		math.random() * 1000,
		words[math.random(#words)],
	})
	db:exec("INSERT INTO items (owner, kind, weight, note) VALUES (?, ?, ?, ?)", {
		integer.create(math.random(1, 1000)),
		words[math.random(#words)],
		if math.random() < 0.1 then nil else math.random(-500, 500) / 8,
		string.rep("x", math.random(0, 200)),
	})
	db:exec("INSERT INTO events (seq, msg, at, flag) VALUES (?, ?, ?, ?)", {
		integer.create(i),
		"event " .. i .. " " .. words[math.random(#words)],
		i * 0.001,
		math.random() < 0.5,
	})
end
