--!strict
-- The Time gates' limits.

return {
	-- Gate time all the pulse-driven Time gates together may use in one tick, in seconds.
	-- Gates past it wait for the next tick. A Date Parts run takes about 0.002 ms of Lua time
	-- and a Cron Next about 0.003 to 0.013 ms, so 0.002 is hundreds of runs per tick.
	tickSeconds = 0.002,

	-- Time the Cron Trigger gates may spend per tick reading their inputs and working out
	-- their next fire times, in seconds; less when lib_helpers' shared time pool has less
	-- left. Triggers past it wait for the next tick.
	triggerSeconds = 0.002,

	-- Cron Triggers that may fire Exec Out in one tick. When more are due at once (thousands
	-- of triggers on the same minute), the rest fire on the ticks after, earliest first.
	firesPerTick = 1000,

	-- A trigger that falls this many seconds behind (a paused or stalled server) skips the
	-- fire times it missed instead of firing each of them, one per tick.
	catchUpSeconds = 3600,
}
