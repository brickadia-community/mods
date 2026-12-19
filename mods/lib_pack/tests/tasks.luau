--!nonstrict
-- Calls in tasks against plain calls. Every case runs once where it can't wait (inside a
-- coroutine.wrap, which isn't a task) and once in a task, where it may wait for later
-- ticks; the results must be the same: the same bytes, the same values, the same
-- messages. Four tasks run the cases at once, with a small Pack.STEP_SECONDS so many calls
-- wait, and plain calls run while the others are waiting.
--
--   require("./tasks")(Pack, 1, 2000, print)   -- starts the tasks, prints a summary line
--
-- Also checks that a task canceled while it waits leaves later calls working, and that
-- inputs between Pack.MAX_BYTES and Pack.MAX_JOB_BYTES work in a task only.

local Test = require("@lib_helpers/server/test")

local SEED = 20261216

local WORDS = {
	"a",
	"red",
	"blue",
	"team",
	"ExamplePlayer",
	"score",
	"brick",
	"wire",
	"zone",
	"é",
	"日本",
	"🙂",
}

-- sizes from empty to past a few slices of work, all within Pack.MAX_BYTES
local function size(r): number
	local roll = r.int(1, 10)
	if roll <= 4 then
		return r.int(0, 200)
	elseif roll <= 8 then
		return r.int(200, 8000)
	elseif roll == 9 then
		return r.int(8000, 40000)
	end
	return r.int(40000, 120000)
end

local function data(r): string
	local n = size(r)
	local kind = r.int(1, 4)
	if kind == 1 then
		return r.text(n, WORDS)
	elseif kind == 2 then
		return r.bytes(n)
	elseif kind == 3 then
		return string.rep(r.bytes(r.int(1, 200)), n // 100 + 1)
	end
	return r.text(n // 2, WORDS) .. r.bytes(n // 2)
end

local function value(P, r, depth: number, game: boolean)
	local roll = r.int(1, if depth < 3 then 14 else 9)
	if roll == 1 then
		return P.null
	elseif roll == 2 then
		return r.chance(0.5)
	elseif roll == 3 then
		return r.int(-2 ^ 40, 2 ^ 40)
	elseif roll == 4 then
		return (r.u32() - 2147483648) / r.pick({ 1, 3, 1024, 1e-6 })
	elseif roll == 5 then
		return r.text(r.int(0, 60), WORDS)
	elseif roll == 6 then
		return P.bytes(r.bytes(r.int(0, 40)))
	elseif roll == 7 then
		return integer.create(r.int(-1000000, 1000000))
	elseif roll == 8 then
		return if game then Vector3(r.int(-100, 100), r.int(0, 9) / 4, 3) else P.float(r.int(-9, 9))
	elseif roll == 9 then
		return r.text(r.pick({ 0, 300, 2000 }), WORDS)
	elseif roll <= 11 then
		local n = r.pick({ 0, 1, 5, 16, r.int(0, if depth == 0 then 1000 else 40) })
		local t = table.create(n)
		for k = 1, n do
			t[k] = value(P, r, depth + 1, game)
		end
		return P.array(t)
	end
	local n = r.pick({ 0, 1, 4, r.int(0, if depth == 0 then 600 else 30) })
	local t = {}
	for k = 1, n do
		t[if r.chance(0.5) then k else "k" .. k] = value(P, r, depth + 1, game)
	end
	return P.map(t)
end

-- a function that changes one byte of a string, the same one each time it is called
local function damager(r)
	local u, d = r.u32(), r.int(1, 255)
	return function(s: string): string
		if #s == 0 then
			return "\1"
		end
		local i = u % #s + 1
		return string.sub(s, 1, i - 1)
			.. string.char((string.byte(s, i) + d) % 256)
			.. string.sub(s, i + 1)
	end
end

-- One case: a function of no arguments that calls Pack and returns what it returned.
local function makeCase(P, i: number)
	local r = Test.seeded(SEED, i)
	local op = r.int(1, 12)
	if op <= 3 then
		local f = r.pick({
			{ P.deflate, P.inflate },
			{ P.zlib.compress, P.zlib.decompress },
			{ P.gzip.compress, P.gzip.decompress },
		})
		local s, lv = data(r), r.int(0, 9)
		if op == 3 then
			local z = assert(f[1](s, lv))
			local bad = if r.chance(0.5) then damager(r)(z) else string.sub(z, 1, r.int(0, #z))
			return "flate damaged", function()
				return f[2](bad)
			end
		end
		local cap = r.int(0, #s + 1)
		return "flate",
			function()
				local z, e = f[1](s, lv)
				if not z then
					return z, e
				end
				return z, f[2](z), f[2](z, cap)
			end
	elseif op == 4 then
		local s = data(r)
		local z = if r.chance(0.5) then assert(P.gzip.compress(s)) else assert(P.zlib.compress(s))
		return "decompress", function()
			return P.decompress(z)
		end
	elseif op <= 6 then
		local codec = if op == 5 then P.msgpack else P.cbor
		local opts = if r.chance(0.5) then { typed = true, game = op == 5 } else nil
		local v = value(P, r, 0, op == 5 and opts ~= nil)
		local mangle = r.chance(0.2)
		local damage = damager(r)
		return if op == 5 then "msgpack" else "cbor",
			function()
				local enc, e = codec.encode(v, opts)
				if not enc then
					return enc, e
				end
				if mangle then
					enc = damage(enc)
				end
				local back, e2 = codec.decode(enc, opts)
				return enc, back, e2
			end
	elseif op == 7 then
		local s = r.bytes(4 * (size(r) // 4))
		local t = assert(P.z85.encode(s))
		local bad = if r.chance(0.3) then damager(r)(t) else t
		return "z85", function()
			return P.z85.encode(s), P.z85.decode(bad)
		end
	elseif op <= 9 then
		local s = r.text(size(r), WORDS)
		local lv, z85 = r.int(0, 9), r.chance(0.5)
		local mangle = r.chance(0.2)
		local damage = damager(r)
		return "text",
			function()
				local t, e = P.compressText(s, lv, z85)
				if not t then
					return t, e
				end
				if mangle then
					t = damage(t)
				end
				return t, P.decompressText(t)
			end
	elseif op == 10 then
		local v = value(P, r, 0, true)
		local lv, z85 = r.int(0, 9), r.chance(0.5)
		return "packed",
			function()
				local t, e = P.packText(v, lv, z85)
				if not t then
					return t, e
				end
				return t, P.unpackText(t)
			end
	end
	local codec = if op == 11 then P.base64 else P.base64url
	local s = r.bytes(r.pick({ r.int(0, 100), r.int(10000, 90000) }))
	local mangle = r.int(1, 4)
	local damage = damager(r)
	return "base64",
		function()
			local t = codec.encode(s)
			if mangle == 1 then
				t = damage(t)
			elseif mangle == 2 then
				t = string.sub(t, 1, 20) .. "=" .. string.sub(t, 21)
			end
			return t, codec.decode(t)
		end
end

-- results as one string: strings as they are, values by their MessagePack or CBOR bytes
local function fingerprint(P, ...): string
	local parts = {}
	for k = 1, select("#", ...) do
		local v = select(k, ...)
		local s
		if type(v) == "string" then
			s = "s" .. v
		elseif v == nil then
			s = "nil"
		else
			s = P.msgpack.encode(v, { typed = true, game = true })
			if s then
				s = "m" .. s
			else
				s = "c" .. tostring(P.cbor.encode(v, { typed = true }))
			end
		end
		parts[k] = s
	end
	return table.concat(parts, "\0|")
end

-- Whether a result is a plain call refusing input or output over the plain limit. The
-- input check names Pack.MAX_BYTES and the output check gives the number.
local function overPlain(s: string, limit: number): boolean
	return string.find(s, "over Pack.MAX_BYTES", 1, true) ~= nil
		or string.find(s, "output is over " .. limit .. " bytes", 1, true) ~= nil
end

-- the start of a fingerprint, printable
local function show(s: string): string
	return (
		string.gsub(string.sub(s, 1, 48), "[^%w%p ]", function(c)
			return string.format("\\x%02x", string.byte(c))
		end)
	)
end

return function(P, from: number, to: number, report: (string) -> ())
	local tally = Test.checks(15)
	local counts = {}
	local waited = 0
	local function check(name: string, ok: boolean, why: string?)
		counts[name] = (counts[name] or 0) + 1
		tally.check(name, ok, why)
	end
	local function plain(fn)
		local out
		coroutine.wrap(function()
			out = table.pack(pcall(fn))
		end)()
		return out
	end
	local frame = 0
	local ticker = task.every(0, function()
		frame += 1
	end)
	local savedStep = P.STEP_SECONDS
	P.STEP_SECONDS = 0.0005
	local workers, done = 4, 0
	local function finish()
		task.cancel(ticker)
		P.STEP_SECONDS = savedStep
		local list = {}
		for k, n in counts do
			table.insert(list, k .. " " .. n)
		end
		table.sort(list)
		report(
			string.format(
				"[lib_pack] tasks %d-%d: %d passed, %d failed; "
					.. "%d task calls waited for a later tick (%s)\n",
				from,
				to,
				tally.passed,
				tally.failed,
				waited,
				table.concat(list, ", ")
			) .. table.concat(tally.notes, "\n")
		)
	end
	local function worker(w: number)
		local ok, err = pcall(function()
			for i = from + w - 1, to, workers do
				local name, fn = makeCase(P, i)
				local want = plain(fn)
				local f0 = frame
				local got = table.pack(pcall(fn))
				if frame > f0 then
					waited += 1
				end
				local a = if want[1]
					then fingerprint(P, table.unpack(want, 2, want.n))
					else "error " .. tostring(want[2])
				local b = if got[1]
					then fingerprint(P, table.unpack(got, 2, got.n))
					else "error " .. tostring(got[2])
				if overPlain(a, P.MAX_BYTES) then
					-- past the plain limit: the task call must not stop at it
					check("over the plain limit", not overPlain(b, P.MAX_BYTES), show(b))
				elseif a == b then
					check(name, true)
				else
					local at = 1
					while string.byte(a, at) == string.byte(b, at) do
						at += 1
					end
					check(
						name,
						false,
						string.format(
							"case %d: first difference at byte %d of %d / %d: plain %s / task %s",
							i,
							at,
							#a,
							#b,
							show(string.sub(a, math.max(1, at - 8))),
							show(string.sub(b, math.max(1, at - 8)))
						)
					)
				end
			end
		end)
		if not ok then
			check("worker", false, tostring(err))
		end
		done += 1
		if done < workers then
			return
		end
		-- a call canceled while it waits, then calls in a task and plain calls
		P.STEP_SECONDS = savedStep
		local big = string.rep("ExamplePlayer joined the game. ", 30000)
		local th = task.spawn(function()
			P.zlib.compress(big, 9)
		end)
		task.wait()
		task.wait()
		check("cancel: still waiting", coroutine.status(th) ~= "dead")
		task.cancel(th)
		local z = P.zlib.compress(string.sub(big, 1, 100000), 9)
		check("cancel: task call after", z ~= nil and plain(function()
			return P.zlib.decompress(z)
		end)[2] == string.sub(big, 1, 100000))
		local wrapped = plain(function()
			return P.zlib.compress("abc")
		end)
		check("cancel: plain call after", wrapped[1] and P.zlib.decompress(wrapped[2]) == "abc")
		-- limits: past MAX_BYTES only in a task
		local over = string.rep("a", P.MAX_BYTES + 1)
		local pz = plain(function()
			return P.zlib.compress(over)
		end)
		check(
			"limit: plain refuses",
			pz[1] and pz[2] == nil and string.find(pz[3], "Pack.MAX_BYTES", 1, true) ~= nil
		)
		local tz = P.zlib.compress(over)
		check("limit: task takes it", tz ~= nil and P.zlib.decompress(tz) == over)
		local huge = P.zlib.compress(string.rep("a", P.MAX_JOB_BYTES + 1))
		check("limit: task refuses past MAX_JOB_BYTES", huge == nil)
		finish()
	end
	for w = 1, workers do
		task.spawn(worker, w)
	end
end
