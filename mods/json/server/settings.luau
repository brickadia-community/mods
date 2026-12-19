--!strict
-- The JSON gates' limits.

return {
	-- Steps one JSON Query run may take before it fails with "query too complex". The
	-- engine runs about 5,000 to 19,000 steps per millisecond, so 50,000 is about 3 to
	-- 10 ms. One run is never cut short, so a hostile filter can cost this much of every
	-- tick.
	steps = 50000,

	-- JSON time all the gates together may use in one tick, in seconds. Gates past it
	-- wait for the next tick.
	tickSeconds = 0.004,
}
