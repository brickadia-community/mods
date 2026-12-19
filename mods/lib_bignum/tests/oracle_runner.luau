--!nonstrict
-- Runs oracle cases made by tests/oracle.py against the library, in a task that yields
-- every 50 ms so one batch never trips the hang detector. tests/oracle.py bundles this file
-- with the library's modules, prepends `CASES` (one case per line) and `RUN_NAME`, and
-- polls BN_RESULTS[RUN_NAME] until it is done.
--
-- A case is tab-separated: op, then its arguments, then the expected digest. Operand specs
-- expand to digit strings the same way as in oracle.py (see expand). A digest is
-- "<length>:<hash>" of the result text, or "!" and the expected error message.

local Big = require("./big")
-- the other modules load on first use, so a batch needs only the ones it calls
local LAZY = { Decimal = "decimal", Num = "num", Format = "format", Idle = "idle" }
local lazy = setmetatable({}, {
	__index = function(t, k)
		local m = require("./" .. LAZY[k])
		rawset(t, k, m)
		return m
	end,
})
local Decimal = setmetatable({}, {
	__index = function(_, k)
		return lazy.Decimal[k]
	end,
})
local Num = setmetatable({}, {
	__index = function(_, k)
		return lazy.Num[k]
	end,
})
local Format = setmetatable({}, {
	__index = function(_, k)
		return lazy.Format[k]
	end,
})
local Idle = setmetatable({}, {
	__index = function(_, k)
		return lazy.Idle[k]
	end,
})

BN_RESULTS = BN_RESULTS or {}

local function minstdDigits(seed: number, len: number): string
	local x = seed
	local parts = table.create(math.ceil(len / 4))
	local got = 0
	while got < len do
		x = (x * 48271) % 2147483647
		table.insert(parts, string.format("%04d", x % 10000))
		got += 4
	end
	return string.sub(table.concat(parts), 1, len)
end

-- "-r12.300+n5+z3" -> "-" .. 300 seeded digits .. "99999" .. "000"
local function expand(spec: string): string
	local neg = false
	if string.sub(spec, 1, 1) == "-" then
		neg = true
		spec = string.sub(spec, 2)
	end
	local out = {}
	for part in string.gmatch(spec, "[^+]+") do
		local kind = string.sub(part, 1, 1)
		if kind == "r" then
			local seed, len = string.match(part, "^r(%d+)%.(%d+)$")
			table.insert(out, minstdDigits(tonumber(seed) :: number, tonumber(len) :: number))
		elseif kind == "n" then
			table.insert(out, string.rep("9", tonumber(string.sub(part, 2)) :: number))
		elseif kind == "z" then
			table.insert(out, string.rep("0", tonumber(string.sub(part, 2)) :: number))
		else
			table.insert(out, part)
		end
	end
	return (if neg then "-" else "") .. table.concat(out)
end

local function digest(s: string): string
	local h = 0
	for i = 1, #s do
		h = (h * 31 + string.byte(s, i)) % 2147483647
	end
	return #s .. ":" .. h
end

local B = function(spec)
	return Big.new(expand(spec))
end

-- op -> function(args) returning the result text
local OPS = {}
OPS.add = function(a)
	return tostring(B(a[1]) + B(a[2]))
end
OPS.sub = function(a)
	return tostring(B(a[1]) - B(a[2]))
end
OPS.mul = function(a)
	return tostring(B(a[1]) * B(a[2]))
end
OPS.mulschool = function(a)
	return tostring(Big._mulSchool(B(a[1]), B(a[2])))
end
OPS.mulkara = function(a)
	return tostring(Big._mulKaratsuba(B(a[1]), B(a[2]), tonumber(a[3])))
end
OPS.div = function(a)
	return tostring(B(a[1]) // B(a[2]))
end
OPS.mod = function(a)
	return tostring(B(a[1]) % B(a[2]))
end
OPS.divmod = function(a)
	local q, r = Big.divmod(B(a[1]), B(a[2]))
	return tostring(q) .. "," .. tostring(r)
end
OPS.quot = function(a)
	return tostring(Big.quot(B(a[1]), B(a[2])))
end
OPS.rem = function(a)
	return tostring(Big.rem(B(a[1]), B(a[2])))
end
OPS.quotrem = function(a)
	local q, r = Big.quotrem(B(a[1]), B(a[2]))
	return tostring(q) .. "," .. tostring(r)
end
OPS.pow = function(a)
	return tostring(B(a[1]) ^ B(a[2]))
end
OPS.powmod = function(a)
	return tostring(Big.powmod(B(a[1]), B(a[2]), B(a[3])))
end
OPS.sqrt = function(a)
	return tostring(Big.sqrt(B(a[1])))
end
OPS.gcd = function(a)
	return tostring(Big.gcd(B(a[1]), B(a[2])))
end
OPS.cmp = function(a)
	local x, y = B(a[1]), B(a[2])
	return Big.compare(x, y)
		.. ","
		.. tostring(x == y)
		.. ","
		.. tostring(x < y)
		.. ","
		.. tostring(x <= y)
end
-- tostring in a base: the value from a spec
OPS.tostr = function(a)
	return Big.tostring(B(a[1]), tonumber(a[2]))
end
-- parse in a base: a literal text (spaces as \s), result in base 10
OPS.parse = function(a)
	local text = string.gsub(a[1], "\\s", " ")
	return Big.tostring(Big.parse(text, tonumber(a[2])))
end
OPS.parsedec = function(a)
	return Big.tostring(Big.parse(expand(a[1]), 10))
end

-- Decimal: values are "<spec>@<scale>" for coefficient and scale, or literal text
local function D(arg: string)
	local spec, scale = string.match(arg, "^(.-)@(%d+)$")
	if spec then
		return Decimal.fromParts(Big.new(expand(spec)), tonumber(scale))
	end
	return Decimal.new(arg)
end
local function opt(v)
	return if v == "" then nil else v
end
OPS.dnew = function(a)
	return tostring(Decimal.new(a[1], tonumber(a[2]), opt(a[3])))
end
OPS.dadd = function(a)
	return tostring(D(a[1]) + D(a[2]))
end
OPS.dsub = function(a)
	return tostring(D(a[1]) - D(a[2]))
end
OPS.dmul = function(a)
	return tostring(D(a[1]) * D(a[2]))
end
OPS.ddiv = function(a)
	return tostring(Decimal.div(D(a[1]), D(a[2]), tonumber(a[3]), opt(a[4])))
end
OPS.dround = function(a)
	return tostring(Decimal.round(D(a[1]), tonumber(a[2]), a[3]))
end
OPS.dcmp = function(a)
	return tostring(Decimal.compare(D(a[1]), D(a[2])))
end

-- Num: results go back as canonical text; oracle.py checks them within tolerance, so the
-- digest for Num ops is the text itself ("=" prefix)
local function N(arg: string)
	return Num.parse(arg)
end
local NUM_OPS = {}
NUM_OPS.nadd = function(a)
	return tostring(N(a[1]) + N(a[2]))
end
NUM_OPS.nsub = function(a)
	return tostring(N(a[1]) - N(a[2]))
end
NUM_OPS.nmul = function(a)
	return tostring(N(a[1]) * N(a[2]))
end
NUM_OPS.ndiv = function(a)
	return tostring(N(a[1]) / N(a[2]))
end
NUM_OPS.npow = function(a)
	return tostring(Num.pow(N(a[1]), tonumber(a[2])))
end
NUM_OPS.nsqrt = function(a)
	return tostring(Num.sqrt(N(a[1])))
end
NUM_OPS.nlog10 = function(a)
	return string.format("%.17g", Num.log10(N(a[1])))
end
NUM_OPS.nln = function(a)
	return string.format("%.17g", Num.ln(N(a[1])))
end
NUM_OPS.nexp = function(a)
	return tostring(Num.exp(tonumber(a[1])))
end
NUM_OPS.nfloor = function(a)
	return tostring(Num.floor(N(a[1])))
end
NUM_OPS.nceil = function(a)
	return tostring(Num.ceil(N(a[1])))
end
NUM_OPS.ncmp = function(a)
	return tostring(Num.compare(N(a[1]), N(a[2])))
end
NUM_OPS.nmin = function(a)
	return tostring(Num.min(N(a[1]), N(a[2])))
end
NUM_OPS.nmax = function(a)
	return tostring(Num.max(N(a[1]), N(a[2])))
end
NUM_OPS.nclamp = function(a)
	return tostring(Num.clamp(N(a[1]), N(a[2]), N(a[3])))
end
NUM_OPS.nfrombig = function(a)
	return tostring(Num.fromBig(B(a[1])))
end
NUM_OPS.ntobig = function(a)
	return tostring(Num.toBig(N(a[1])))
end
NUM_OPS.nfromnumber = function(a)
	return tostring(Num.new(tonumber(a[1])))
end
NUM_OPS.ntonumber = function(a)
	return string.format("%.17g", Num.tonumber(N(a[1])))
end
NUM_OPS.icost = function(a)
	return tostring(Idle.cost(N(a[1]), tonumber(a[2]), tonumber(a[3]), tonumber(a[4])))
end
NUM_OPS.ibuymax = function(a)
	local n, cost = Idle.buyMax(N(a[1]), tonumber(a[2]), tonumber(a[3]), N(a[4]))
	return string.format("%.17g", n) .. "," .. tostring(cost)
end
NUM_OPS.ioffline = function(a)
	return tostring(Idle.offline(N(a[1]), tonumber(a[2]), tonumber(a[3])))
end
NUM_OPS.ipercent = function(a)
	return string.format("%.17g", Idle.percent(N(a[1]), N(a[2])))
end
-- formatting: the exact text is compared
OPS.fbig = function(a)
	return Format.format(B(a[1]), a[2], tonumber(a[3]), a[4] == "1")
end
OPS.fnum = function(a)
	return Format.format(N(a[1]), a[2], tonumber(a[3]), a[4] == "1")
end
NUM_OPS.fparse = function(a)
	local text = string.gsub(a[1], "\\s", " ")
	local v = Format.parse(text)
	return (if Big.isBig(v) then "B" else "N") .. tostring(v)
end

local function run(line: string)
	local fields = string.split(line, "\t")
	local op = fields[1]
	local want = fields[#fields]
	local args = table.move(fields, 2, #fields - 1, 1, {})
	local numeric = NUM_OPS[op]
	local fn = numeric or OPS[op]
	if not fn then
		return false, "unknown op " .. op
	end
	local ok, res = pcall(fn, args)
	if not ok and numeric then
		-- oracle.py decides whether this error was the right answer
		return nil, "!" .. tostring(res)
	end
	if not ok then
		local msg = "!" .. tostring(res)
		if string.sub(want, 1, 1) == "!" then
			-- "!" alone accepts any error
			return want == "!" or msg == want, msg
		end
		return false, msg
	end
	if string.sub(want, 1, 1) == "!" then
		return false, if numeric then res else digest(res) .. " " .. string.sub(res, 1, 80)
	end
	if numeric then
		-- checked by oracle.py: report the value
		return nil, res
	end
	local got = if string.sub(want, 1, 1) == "=" then "=" .. res else digest(res)
	return got == want, if got == want then nil else got .. " " .. string.sub(res, 1, 120)
end

local name = RUN_NAME
local state = { done = false, total = 0, passed = 0, diffs = {}, values = {}, ms = 0 }
BN_RESULTS[name] = state
task.spawn(function()
	local t0 = os.clock()
	local slice = os.clock()
	local k = 0
	for line in string.gmatch(CASES, "[^\n]+") do
		k += 1
		local ok, res = run(line)
		state.total += 1
		if ok == true then
			state.passed += 1
		elseif ok == nil then
			state.values[k] = res
		else
			table.insert(state.diffs, { k, res })
		end
		if os.clock() - slice > 0.05 then
			task.wait()
			slice = os.clock()
		end
	end
	state.ms = (os.clock() - t0) * 1000
	state.done = true
end)
return "started " .. name
