--!nonstrict
-- Runs the Pack gates with lib_helpers' gate runner. A pulse to Exec runs the gate when the
-- tick has Pack time left (the Pack Limits rule's, shared with the other mods' pool), else
-- it waits in the runner's queue for a later tick without reading anything. A run reads
-- the inputs and does the work in a coroutine, in slices from that time: work that fits in
-- what is left of the tick finishes inside the run, and a task runs the rest a slice per
-- tick as a deferred run (kit:later), so a big input spreads over ticks instead of holding
-- one up. The runner writes the outputs and fires Exec Out when the
-- work ends; Array Var and Map Var writes, and the outputs with them, come on the next tick.
-- A failure writes the outputs' defaults and the reason to Error; Failed is set and Exec Out
-- fires either way.
--
-- A pulse while the gate's last run is still working replaces that run: its task is
-- canceled and only the new run fires Exec Out. Busy is true while a run goes on past the
-- tick of its pulse. Pack Array and Pack Map only read their variables (read_ ports), so a
-- failed pack leaves them as they were.
--
-- The work draws on lib_helpers' shared time pool as well as on its own, so it also waits
-- when the other mods have used the tick's time. A run that goes on past its pulse is
-- charged to its owner's memory quota for its input and output until it ends.
--
-- The game's string fields hold at most 32,768 bytes of UTF-8 without zero bytes, and its
-- Array Vars and Map Vars hold one type of element each, so the gates check for all three
-- and fail with a reason instead of letting the game cut or convert the data.

local Specs = require("../define/gate_specs")
local Budget = require("./budget")
local Values = require("./values")

local function pack()
	return require("./pack")
end

local function settings()
	return require("./rule")()
end

local Gates = {}

-- most runs working at once, and most pulses waiting for time; more fail at once
local MAX_RUNNING = 10000
local MAX_WAITING = 10000
-- elements an Array Var holds, and entries a Map Var holds
local MAX_ELEMENTS = 65536
local MAX_ENTRIES = 65535

local Helpers, int, str, kit, FIELD
-- from start: the shared time pool's share and the memory quota
local share, quota

local pool = Budget.pool(function()
	return settings().tickSeconds
end)
local check = Budget.check

local function fieldText(s: string, what: string): string?
	if #s > FIELD then
		return string.format(
			"%s would be %d bytes, over the %d-byte limit of a text field",
			what,
			#s,
			FIELD
		)
	end
	return nil
end

-- text a string field takes: no zero byte, valid UTF-8 and no encoded surrogate
local function isText(s: string): boolean
	return Helpers.isFieldText(s)
end

local function levelOf(c): number?
	local lv = int(c.Level)
	if lv < 0 or lv > 9 then
		return nil
	end
	return lv
end

local STORABLE = {
	boolean = true,
	integer = true,
	number = true,
	string = true,
	Vector3 = true,
	Rotator = true,
	Quat = true,
	Color = true,
	ByteColor = true,
}

-- READ[id](c) reads a gate's inputs when it is pulsed and returns them, or false and a
-- reason; WORK[id](input) runs in slices and returns what a kit call returns.
local READ, WORK = {}, {}

function READ.compress_text(c)
	local lv = levelOf(c)
	if not lv then
		return false, "Level must be from 0 to 9"
	end
	return { input = str(c.Input), level = lv, z85 = c.Z85 == true }
end

function WORK.compress_text(r)
	local input = r.input
	local out, err = pack().compressText(input, r.level, r.z85)
	if not out then
		return false, err
	end
	local over = fieldText(out, "Output")
	if over then
		return false, over
	end
	return { Output = out, Ratio = if #input > 0 then #out / #input else 0 }
end

function READ.decompress_text(c)
	return { input = str(c.Input) }
end

function WORK.decompress_text(r)
	local out, err = pack().decompressText(r.input, FIELD)
	if not out then
		if string.find(err, "^output is over") then
			return false, "Output would be over " .. FIELD .. " bytes, the limit of a text field"
		end
		return false, "Input isn't compressed text: " .. err
	end
	if not isText(out) then
		return false, "The data isn't text: it has a zero byte or bytes that aren't UTF-8"
	end
	return { Output = out }
end

-- Checks the elements of a list read from a variable and copies them into an array value.
local function packList(list, what: string)
	local copy = table.create(#list)
	for i, v in list do
		local t = typeof(v)
		if not STORABLE[t] then
			return nil, string.format("%s %d is a %s, which can't be packed", what, i, t)
		end
		copy[i] = v
		if i % 4096 == 0 then
			check()
		end
	end
	return Values.array(copy)
end

function READ.pack_array(c)
	local var = kit:var(c, "Array")
	if not var then
		return false, "Array isn't wired to an Array Var"
	end
	local lv = levelOf(c)
	if not lv then
		return false, "Level must be from 0 to 9"
	end
	return { list = var.value, level = lv, z85 = c.Z85 == true }
end

function WORK.pack_array(r)
	local list = r.list
	local value, err = packList(list, "Element")
	if not value then
		return false, err
	end
	local text
	text, err = pack().packText(value, r.level, r.z85)
	if not text then
		return false, err
	end
	local over = fieldText(text, "Text")
	if over then
		return false, over
	end
	return { Text = text, Count = #list }
end

-- v as a variable holds it (bytes as their string), or nil and why not; what names v in
-- the reason (a number n names element n)
local function storable(v, what: string | number)
	local kind = Values.kindOf(v)
	if kind == "bytes" then
		v = v.value
	elseif kind ~= nil then
		what = if type(what) == "number" then "Element " .. what else what
		return nil,
			what
				.. " is a "
				.. (if kind == "array" or kind == "map" then "list or map" else kind)
				.. ", which a variable can't hold"
	end
	local t = typeof(v)
	if not STORABLE[t] then
		what = if type(what) == "number" then "Element " .. what else what
		return nil, what .. " is a " .. t .. ", which a variable can't hold"
	end
	if t == "string" and not isText(v) then
		what = if type(what) == "number" then "Element " .. what else what
		return nil, what .. " isn't text: it has a zero byte or bytes that aren't UTF-8"
	end
	return v
end

-- One type for a list of values: integers and numbers together become numbers.
local function oneType(list, n: number, what: string)
	local first = nil
	local mixedNumbers = false
	for i = 1, n do
		if i % 4096 == 0 then
			check()
		end
		local t = typeof(list[i])
		if first == nil then
			first = t
		elseif t ~= first then
			if (t == "integer" or t == "number") and (first == "integer" or first == "number") then
				mixedNumbers = true
			else
				return string.format(
					"%s must all be one type: the first is a %s and %s is a %s",
					what,
					first,
					tostring(i),
					t
				)
			end
		end
	end
	if mixedNumbers then
		for i = 1, n do
			local v = list[i]
			if typeof(v) == "integer" then
				list[i] = integer.tonumber(v)
			end
		end
	end
	return nil
end

local function unpackText(text: string)
	local most = settings().unpackBytes
	local value, err = pack().unpackText(text, most)
	if value == nil then
		if string.find(err, "^output is over") or string.find(err, "^the packed data is") then
			return nil, "Text unpacks to over " .. most .. " bytes, the most a gate unpacks"
		end
		return nil, "Text isn't packed data: " .. err
	end
	return value
end

function READ.unpack_array(c)
	local var = kit:var(c, "Array")
	if not var then
		return false, "Array isn't wired to an Array Var"
	end
	return { var = var, text = str(c.Text) }
end

function WORK.unpack_array(r)
	local var = r.var
	local value, err = unpackText(r.text)
	if value == nil then
		return false, err
	end
	if Values.kindOf(value) ~= "array" then
		return false,
			"Text holds "
				.. (if Values.kindOf(value) == "map" then "a map" else "one value")
				.. ", not an array"
	end
	local n = #value
	if n > MAX_ELEMENTS then
		return false,
			string.format("Text holds %d elements; an Array Var holds at most %d", n, MAX_ELEMENTS)
	end
	local list = table.create(n)
	for i = 1, n do
		if i % 4096 == 0 then
			check()
		end
		local v, why = storable(value[i], i)
		if v == nil then
			return false, why
		end
		list[i] = v
	end
	err = oneType(list, n, "Elements")
	if err then
		return false, err
	end
	return { Count = n }, { { var, list } }
end

function READ.pack_map(c)
	local var = kit:var(c, "Map")
	if not var then
		return false, "Map isn't wired to a Map Var"
	end
	local lv = levelOf(c)
	if not lv then
		return false, "Level must be from 0 to 9"
	end
	return { map = var.value, level = lv, z85 = c.Z85 == true }
end

function WORK.pack_map(r)
	local copy = {}
	local n = 0
	for k, v in r.map do
		local tk, tv = typeof(k), typeof(v)
		if not STORABLE[tk] then
			return false, "A key is a " .. tk .. ", which can't be packed"
		end
		if not STORABLE[tv] then
			return false, "A value is a " .. tv .. ", which can't be packed"
		end
		copy[k] = v
		n += 1
		if n % 4096 == 0 then
			check()
		end
	end
	local text, err = pack().packText(Values.map(copy), r.level, r.z85)
	if not text then
		return false, err
	end
	local over = fieldText(text, "Text")
	if over then
		return false, over
	end
	return { Text = text, Count = n }
end

function READ.unpack_map(c)
	local var = kit:var(c, "Map")
	if not var then
		return false, "Map isn't wired to a Map Var"
	end
	return { var = var, text = str(c.Text) }
end

function WORK.unpack_map(r)
	local var = r.var
	local value, err = unpackText(r.text)
	if value == nil then
		return false, err
	end
	if Values.kindOf(value) ~= "map" then
		return false,
			"Text holds "
				.. (if Values.kindOf(value) == "array" then "an array" else "one value")
				.. ", not a map"
	end
	local keys, vals, n = {}, {}, 0
	for k, v in value do
		n += 1
		if n % 4096 == 0 then
			check()
		end
		if n > MAX_ENTRIES then
			return false,
				"Text holds more than " .. MAX_ENTRIES .. " entries, the most a Map Var holds"
		end
		local key, why = storable(k, "A key")
		if key == nil then
			return false, why
		end
		local kt = typeof(key)
		if kt ~= "string" and kt ~= "number" and kt ~= "integer" then
			return false, "A key is a " .. kt .. "; Map Var keys are text or numbers"
		end
		if kt == "number" and key % 1 ~= 0 then
			return false, "A key is the number " .. tostring(key) .. "; number keys must be whole"
		end
		local val
		val, why = storable(v, "A value")
		if val == nil then
			return false, why
		end
		keys[n], vals[n] = key, val
	end
	err = oneType(keys, n, "Keys") or oneType(vals, n, "Values")
	if err then
		return false, err
	end
	local map = {}
	for i = 1, n do
		if i % 4096 == 0 then
			check()
		end
		local k = keys[i]
		if typeof(k) == "integer" then
			k = integer.tonumber(k)
		end
		if map[k] ~= nil then
			return false, "Two keys are both " .. tostring(k)
		end
		map[k] = vals[i]
	end
	return { Count = n }, { { var, map } }
end

-- Runs ---------------------------------------------------------------------------------

-- Runs a slice of run's coroutine; returns what it returned ({ ok, values or error })
-- once it has finished.
local function slice(run, seconds: number)
	local r
	if run.started then
		r = table.pack(Budget.step(pool, run.co, seconds))
	else
		run.started = true
		local input = run.input
		run.input = nil
		r = table.pack(Budget.step(pool, run.co, seconds, input))
	end
	if coroutine.status(run.co) == "dead" then
		return r
	end
	return nil
end

-- The seconds of a slice run may take now from both pools, or nil.
local function tryTake(run): number?
	local seconds = Budget.tryTake(pool, run.co)
	if not seconds then
		return nil
	end
	local shared = share:left()
	if shared <= 0 then
		return nil
	end
	return math.min(seconds, shared)
end

-- In a task: waits until run may take a slice, then returns its seconds.
local function take(run, stop: () -> boolean): number
	while true do
		local seconds = tryTake(run)
		if seconds then
			return seconds
		end
		task.wait()
		if stop() then
			error(Budget.STOPPED, 0)
		end
	end
end

-- Bytes a run holds while it waits: its input, and at most its output.
local function holds(id: string, input): number
	local n = 0
	if type(input.input) == "string" then
		n += #input.input
	end
	if type(input.text) == "string" then
		n += #input.text
	end
	if type(input.list) == "table" then
		n += 32 * #input.list
	end
	if type(input.map) == "table" then
		local count = 0
		for _ in input.map do
			count += 1
		end
		n += 64 * count
	end
	return n + (if string.find(id, "^unpack") then settings().unpackBytes else FIELD)
end

-- In a task: runs the rest of run a slice per tick, then finishes the deferred run job.
local function drive(job, run, c)
	local function stop(): boolean
		return not job:active()
	end
	while true do
		local ok, seconds = pcall(take, run, stop)
		if not ok then
			return
		end
		local t = os.clock()
		local r = slice(run, seconds)
		share:spend(os.clock() - t, run.owner)
		if r then
			quota:release(c)
			if r[1] then
				job:finish(r[2], r[3])
			else
				job:fail(r[2])
			end
			return
		end
	end
end

local OWNER_RUNNING = "This owner has too many Pack gates working at once"

-- The kit's call for every gate: reads the inputs, runs the work now if the tick has time
-- left, and hands the rest to a task.
local RUN = {}
for _, g in Specs do
	local id = g.id
	RUN[id] = function(c)
		if kit:running() >= MAX_RUNNING then
			return false, "Too many Pack gates are running at once"
		end
		-- a run that doesn't finish in this tick needs a deferred run, so the owner's cap on
		-- those is checked before the inputs (a whole Array Var or Map Var) are read
		if not kit:canLater(c) then
			return false, OWNER_RUNNING
		end
		local input, why = READ[id](c)
		if input == false then
			return false, why
		end
		local run = {
			co = Budget.sliced(WORK[id]),
			input = input,
			started = false,
			thread = nil,
			owner = Helpers.ownerOf(c),
		}
		local seconds = tryTake(run)
		if seconds then
			local r = slice(run, seconds)
			if r then
				if not r[1] then
					error(r[2], 0)
				end
				return r[2], r[3]
			end
		end
		local fits, over = quota:set(c, holds(id, input))
		if not fits then
			return false, over
		end
		local job = kit:later(c, function()
			quota:release(c)
			if run.thread then
				pcall(task.cancel, run.thread)
			end
		end)
		-- deferred, so the next slice runs after this call and counts once, in drive
		run.thread = task.defer(drive, job, run, c)
		return job
	end
end

function Gates.start(helpers)
	Helpers = helpers
	int, str, FIELD = Helpers.int, Helpers.str, Helpers.FIELD_BYTES
	share = Helpers.share("lib_pack", {
		seconds = function()
			return settings().tickSeconds
		end,
	})
	quota = Helpers.quota("lib_pack")
	kit = Helpers.gates({
		mod = "lib_pack",
		specs = Specs,
		run = RUN,
		tickSeconds = function()
			return settings().tickSeconds
		end,
		maxWaiting = MAX_WAITING,
		name = "Pack",
	})
	Budget.start()
	kit:start()
end

return Gates
