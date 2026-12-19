--!strict

local ArrayAverage = assert(Content.Component.Get("example_gate:array_average"))

ArrayAverage.Execute:Intercept(function(ev)
	local gate: any = ev.component
	-- The game also runs Execute with Exec low, as when a script outside this handler
	-- writes one of the outputs. Only a pulse to Exec should average.
	if not gate.Exec then
		return
	end
	-- Array is nil when nothing is wired to it.
	local array = gate.Array
	local values = if typeof(array) == "ArrayVar" then array.value else {}

	-- The numbers to average. An Array Var can hold NaN and infinities, which a number
	-- field refuses, so they are skipped too.
	local numbers = {}
	for _, value in values do
		if typeof(value) == "integer" then
			value = integer.tonumber(value)
		end
		if typeof(value) == "number" and value == value and math.abs(value) ~= math.huge then
			table.insert(numbers, value)
		end
	end

	local count = #numbers
	local sum = 0
	for _, n in numbers do
		sum += n
	end
	local average = if count > 0 then sum / count else 0
	-- Numbers near the largest one (about 1.8e308) can add up past it, so then divide
	-- each one first.
	if math.abs(average) == math.huge then
		average = 0
		for _, n in numbers do
			average += n / count
		end
	end

	gate.Average = average
	gate.Count = count
	gate.Failed = count == 0
	gate.ExecOut = true
end)
