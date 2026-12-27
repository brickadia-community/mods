--!nonstrict
-- The Lua API's arrival and departure events: what an event holds, unsubscribing, a
-- function that raises, and the Train Controller's pulses that come with them.

local Trains = require("../api")
local Control = require("../control")
local Stations = require("../stations")
local Events = require("../events")

return function(T)
	local describe, it, expect = T.describe, T.it, T.expect

	-- a train stopping at, then leaving, a stop of station "Testville" the router doesn't
	-- know, handled as Stations.update would
	local function stopAndLeave(train)
		local p = { station = "Testville", since = os.clock() }
		Control.onStop(train, "arrive", p)
		Stations.handleQueue()
		Control.onStop(train, "leave", p)
		Stations.handleQueue()
	end

	describe("events", function()
		it("give the train, its name, the Station, and the time", function()
			local got = {}
			local before = os.clock()
			local offA = Trains.onArrived(function(e)
				table.insert(got, { "arrived", e })
			end)
			local offL = Trains.onDeparted(function(e)
				table.insert(got, { "departed", e })
			end)
			stopAndLeave({ id = -7, name = "ExampleTrain" })
			offA()
			offL()
			expect(#got).toBe(2)
			expect(got[1][1]).toBe("arrived")
			expect(got[2][1]).toBe("departed")
			for _, g in got do
				local e = g[2]
				expect(e.train).toBe(-7)
				expect(e.name).toBe("ExampleTrain")
				expect(e.station).toBe("Testville")
				expect(e.time >= before and e.time <= os.clock()).toBe(true)
			end
		end)

		it("stop once unsubscribed, and unsubscribing twice is harmless", function()
			local arrived, left = Events.count("arrived"), Events.count("departed")
			local n = 0
			local off = Trains.onArrived(function()
				n += 1
			end)
			expect(Events.count("arrived")).toBe(arrived + 1)
			stopAndLeave({ id = -8 })
			off()
			off()
			stopAndLeave({ id = -8 })
			expect(n).toBe(1)
			expect(Events.count("arrived")).toBe(arrived)
			expect(Events.count("departed")).toBe(left)
		end)

		it("count one function subscribed twice as two", function()
			local n = 0
			local function count()
				n += 1
			end
			local off1 = Trains.onArrived(count)
			local off2 = Trains.onArrived(count)
			stopAndLeave({ id = -9 })
			off1()
			stopAndLeave({ id = -9 })
			off2()
			expect(n).toBe(3)
		end)

		it("still reach the others when one function raises", function()
			local reached = false
			local offBad = Trains.onArrived(function()
				error("ExamplePlayer's handler broke")
			end)
			local offGood = Trains.onArrived(function()
				reached = true
			end)
			stopAndLeave({ id = -10 })
			offBad()
			offGood()
			expect(reached).toBe(true)
		end)

		it("don't wait for a function that waits", function()
			local reached, finished = false, false
			local offSlow = Trains.onArrived(function()
				task.wait()
				finished = true
			end)
			local offNext = Trains.onArrived(function()
				reached = true
			end)
			stopAndLeave({ id = -12 })
			offSlow()
			offNext()
			expect(reached).toBe(true)
			expect(finished).toBe(false)
		end)

		it("let a function unsubscribe while it runs", function()
			local n = 0
			local off
			off = Trains.onDeparted(function()
				n += 1
				off()
			end)
			stopAndLeave({ id = -11 })
			stopAndLeave({ id = -11 })
			expect(n).toBe(1)
		end)

		it("come in the update the Train Controller pulses Arrived and Departed", function()
			-- a stand-in controller component that notes each pulse in one list with the events
			local seen = {}
			local c = setmetatable({}, {
				__newindex = function(_, k, v)
					if v == true then
						table.insert(seen, "pulse " .. k)
					end
				end,
			})
			local train = { id = -12, headController = { c = c, shown = {} } }
			local offA = Trains.onArrived(function()
				table.insert(seen, "event arrived")
			end)
			local offL = Trains.onDeparted(function()
				table.insert(seen, "event departed")
			end)
			local p = { station = "Testville", since = os.clock() }
			Control.onStop(train, "arrive", p)
			expect(#seen).toBe(0)
			Stations.handleQueue()
			expect(table.concat(seen, ", ")).toBe("pulse Arrived, event arrived")
			Control.onStop(train, "leave", p)
			Stations.handleQueue()
			offA()
			offL()
			expect(table.concat(seen, ", ")).toBe(
				"pulse Arrived, event arrived, pulse Departed, event departed"
			)
		end)

		it("refuse something that isn't a function", function()
			expect(function()
				Trains.onArrived(5 :: any)
			end).toThrow("give a function")
		end)
	end)
end
