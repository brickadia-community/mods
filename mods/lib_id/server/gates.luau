--!nonstrict
-- Runs the ID gates through lib_helpers' gate runner. Each call reads its inputs, calls
-- the Lua API and returns its outputs; a failed run leaves the reason in Error. Exec gates
-- set Failed and fire Exec Out after every run.
--
-- ID time is shared: once the ID Limits rule's time per tick (see rule.luau) is spent,
-- later gates wait for the next tick (pure gates keep their old outputs until then). A
-- Name UUID of a 4,096-byte name takes about 0.3 ms, a Generate UUID a few microseconds.

local Id = require("./id")
local Specs = require("../define/gate_specs")

local Gates = {}

local Rule = require("./rule")

-- from start: lib_helpers' coercions and the gate runner
local int, str, kit

-- each returns its outputs by field name, or false and a message
local RUN = {}

function RUN.generate_uuid(c)
	local s = if int(c.Version) == 4 then Id.uuid4() else Id.uuid7()
	if c.Uppercase == true then
		s = string.upper(s)
	end
	return { UUID = s }
end

function RUN.name_uuid(c)
	local v = int(c.Version)
	local s, err
	if v == 5 then
		s, err = Id.uuid5(str(c.Namespace), str(c.NameText))
	elseif v == 3 then
		s, err = Id.uuid3(str(c.Namespace), str(c.NameText))
	else
		return false, "Version must be 5 or 3"
	end
	if not s then
		return false, err
	end
	return { UUID = s }
end

function RUN.generate_ulid(c)
	local s, err = Id.ulid({ monotonic = c.Monotonic ~= false })
	if not s then
		return false, err
	end
	return { ULID = s }
end

function RUN.parse_id(c)
	local r, err = Id.parse(str(c.Input))
	if not r then
		return false, err
	end
	return {
		Valid = true,
		Kind = r.kind,
		Version = r.version or 0,
		Timestamp = r.time or 0,
		Canonical = r.canonical,
	}
end

function RUN.convert_id(c)
	local input = str(c.Input)
	local u, err = Id.toUuid(input)
	if not u then
		return false, err
	end
	return { UUID = u, ULID = Id.toUlid(input) }
end

function RUN.compare_ids(c)
	local order, err = Id.compare(str(c.A), str(c.B))
	if not order then
		return false, err
	end
	return { Order = order, Equal = order == 0 }
end

function Gates.start(helpers)
	int, str = helpers.int, helpers.str
	kit = helpers.gates({
		mod = "lib_id",
		specs = Specs,
		run = RUN,
		tickSeconds = function()
			return Rule().tickSeconds
		end,
		name = "ID",
	})
	kit:start()
end

-- Runs gate id on component c now (for tests).
function Gates.run(c, id: string)
	kit:runGate(c, id)
end

return Gates
