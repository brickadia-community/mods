--!strict
-- The limits the gates pass to every call (see Big.digitLimit). They are fixed here, so a
-- mod that changes Big.MAX_DIGITS or the other defaults changes only its own calls that
-- pass no limits, never what a gate accepts.
--
-- LIMITS is for every owner; RESTRICTED_LIMITS for owners lib_helpers calls restricted
-- (see its docs, Limits), picked for each run of a gate. The other modules compare a
-- gate's limits with these tables by identity, so a change to this file needs a world
-- load, not a content reload.

return table.freeze({
	LIMITS = table.freeze({
		maxDigits = 10000,
		maxPowmodDigits = 300,
	}),
	RESTRICTED_LIMITS = table.freeze({
		maxDigits = 2000,
		maxPowmodDigits = 100,
	}),
	-- pure gate runs that may wait for time at once, and Var changes; more fail
	MAX_WAITING = 10000,
})
