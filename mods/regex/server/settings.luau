--!strict
-- The Regex gates' limits.

return {
	-- Steps one regex call may take before it fails with "Pattern too complex for
	-- this input". The engine runs about 14,000 to 16,000 steps per millisecond, so
	-- 90,000 is about 6 ms. One call is never cut short, so a hostile pattern can cost
	-- this much of every tick.
	steps = 90000,

	-- Regex time all the gates together may use in one tick, in seconds. Gates past
	-- it wait for the next tick.
	tickSeconds = 0.004,
}
