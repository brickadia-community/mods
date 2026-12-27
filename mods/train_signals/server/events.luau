--!nonstrict
-- Arrival and departure events for the Lua API. Stations.update fires them once a tick,
-- after it pulses the Station gates' Arrived and Departed outputs.

local Helpers = require("@lib_helpers/server/api")

local Events = {}

local report = Helpers.logger()

export type Event = {
	-- the train's id, as in Trains.trains(), and its Train Controller's Name or nil
	train: number,
	name: string?,
	-- the Station's name, and the rail mount of the Station the train stopped at
	station: string?,
	mount: any,
	-- os.clock() when the train stopped or left
	time: number,
}

-- the functions by kind, in the order they subscribed
local subs: { [string]: { (Event) -> () } } = { arrived = {}, departed = {} }

-- Calls fn(event) for each event of kind ("arrived" or "departed") until the function it
-- returns is called.
function Events.subscribe(kind: string, fn: (Event) -> ()): () -> ()
	local list = subs[kind]
	assert(list, "no event " .. tostring(kind))
	if type(fn) ~= "function" then
		error("give a function to call with each event", 3)
	end
	-- a wrapper of its own, so one function subscribed twice is two subscriptions
	local entry = function(e)
		fn(e)
	end
	table.insert(list, entry)
	return function()
		local i = table.find(list, entry)
		if i then
			table.remove(list, i)
		end
	end
end

-- How many functions are subscribed to kind.
function Events.count(kind: string): number
	return #(subs[kind] or {})
end

-- Calls every function subscribed to kind with event. A function that raises is reported
-- in the log and the others still run; one subscribed or removed meanwhile counts only from
-- the next event. Each runs in a thread of its own, so one that waits holds up nothing.
function Events.fire(kind: string, event: Event)
	local list = subs[kind]
	if not list or #list == 0 then
		return
	end
	for _, fn in table.clone(list) do
		task.spawn(function()
			local ok, err = pcall(fn, event)
			if not ok then
				report(`a function subscribed to {kind} raised: {tostring(err)}`)
			end
		end)
	end
end

return Events
