--!strict
-- Time each part of the tick loop took: the last tick, an average, and the most.

local Stats = {}

local parts: { [string]: { last: number, avg: number, max: number, n: number } } = {}

function Stats.add(name: string, seconds: number)
	local p = parts[name]
	if not p then
		p = { last = 0, avg = 0, max = 0, n = 0 }
		parts[name] = p
	end
	p.last = seconds
	p.n += 1
	p.avg += (seconds - p.avg) / math.min(p.n, 300)
	if seconds > p.max then
		p.max = seconds
	end
end

-- Milliseconds per part: { [name] = { last, avg, max, ticks } }.
function Stats.read(): { [string]: { [string]: number } }
	local out = {}
	for name, p in parts do
		out[name] = { last = p.last * 1000, avg = p.avg * 1000, max = p.max * 1000, ticks = p.n }
	end
	return out
end

function Stats.reset()
	table.clear(parts)
end

return Stats
