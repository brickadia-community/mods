--!nonstrict
-- Time slicing for long Big work. The slow loops (multiply, divide, powmod, base
-- conversion, gcd) call Slice.check(). A plain call has no deadline, so the check costs
-- one comparison. Slice.resume runs a coroutine until a deadline: past it, the next check
-- yields back to Slice.resume's caller, which resumes the work on a later tick.

local Slice = {}

local HUGE = math.huge

Slice.deadline = HUGE

function Slice.check()
	-- inside a metamethod the coroutine can't yield, so the work runs on past the deadline
	if Slice.deadline ~= HUGE and os.clock() > Slice.deadline and coroutine.isyieldable() then
		coroutine.yield()
	end
end

local function restore(outer: number, ...)
	Slice.deadline = outer
	return ...
end

-- coroutine.resume(co, ...), with checks yielding once os.clock() passes deadline.
function Slice.resume(co: thread, deadline: number, ...)
	local outer = Slice.deadline
	Slice.deadline = deadline
	return restore(outer, coroutine.resume(co, ...))
end

return Slice
