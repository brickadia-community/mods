--!nonstrict
-- The deadline of the work running now, and the values every module must agree on. They
-- live in their own file because br.Content.Reload runs only the files that changed: a
-- module that didn't change keeps the tables and functions it required before, so if
-- these lived in budget.luau, a codec that didn't change would go on reading an old
-- deadline after budget.luau did. Keep this file as it is.

local Slice = {}

-- past it, check() calls pause(); math.huge for work that runs to the end
Slice.deadline = math.huge
Slice.pause = nil

function Slice.check()
	if os.clock() > Slice.deadline then
		Slice.pause()
	end
end

-- Pauses first when less than seconds are left of the slice, before one long step such
-- as making a big table.
function Slice.room(seconds: number)
	if os.clock() + seconds > Slice.deadline then
		Slice.pause()
	end
end

-- about how long table.create takes per slot
Slice.SLOT_SECONDS = 2.5e-9

-- Errors the codecs raise for bad data or limits; the facade turns them into nil, message.
local FAIL_MT = {}
FAIL_MT.__tostring = function(e)
	return e.message
end

function Slice.fail(message: string)
	error(setmetatable({ message = message }, FAIL_MT), 0)
end

function Slice.isFail(e): boolean
	return type(e) == "table" and getmetatable(e) == FAIL_MT
end

-- raised in a task whose stop function says to give up
Slice.STOPPED = table.freeze({ message = "stopped" })

-- threads running work in slices now: our coroutines, and tasks inside a sliced call
Slice.sliced = setmetatable({}, { __mode = "k" })

return Slice
