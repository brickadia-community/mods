--!nonstrict
-- Loggers: each line is the message, after "[prefix] " when there is a prefix. The game
-- already starts every line a mod prints with "[<modId>]", so a prefix names a part of
-- the mod. A message logged again within `window` seconds is only counted, and the count
-- goes on the line the next time it is printed.

local Log = {}

local KEEP = 64 -- messages remembered per logger

export type Options = {
	-- seconds a repeated message stays quiet (default 10)
	window: number?,
	-- the print function to use (default print)
	print: ((string) -> ())?,
}

function Log.logger(prefix: string?, options: Options?): (message: any) -> ()
	local opts = options or {}
	local window = opts.window or 10
	local out = opts.print or print
	local recent = {} -- message -> { at = os.clock(), quiet = repeats not printed }
	local count = 0
	return function(message: any)
		local text = tostring(message)
		local now = os.clock()
		local r = recent[text]
		if r and now - r.at < window then
			r.quiet += 1
			return
		end
		local line = if prefix then "[" .. prefix .. "] " .. text else text
		if r and r.quiet > 0 then
			line ..= " (and " .. r.quiet .. " more times)"
		end
		out(line)
		if not r then
			count += 1
			if count > KEEP then
				for k, v in recent do
					if now - v.at >= window then
						recent[k] = nil
						count -= 1
					end
				end
				if count > KEEP then
					table.clear(recent)
					count = 1
				end
			end
		end
		recent[text] = { at = now, quiet = 0 }
	end
end

return Log
