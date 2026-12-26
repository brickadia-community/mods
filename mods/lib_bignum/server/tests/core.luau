--!nonstrict
-- Hand-written checks of lib_bignum's Lua API, with answers worked out by hand.
-- Helpers.test("lib_bignum") runs them. The seeded corpora of tests/oracle.py cover the
-- same functions at random sizes.

local BigNum = require("../api")
local Gates = require("../gates")
local Big, Decimal, Num, Format, Idle, Value =
	BigNum.Big, BigNum.Decimal, BigNum.Num, BigNum.Format, BigNum.Idle, BigNum.Value

return function(T)
	local it, expect = T.it, T.expect
	local function eq(label: string, got: any, want: string)
		it(label, function()
			expect(tostring(got)).toBe(want)
		end)
	end

	local function fails(label: string, want: string, f, ...)
		local ok, err = pcall(f, ...)
		it(label, function()
			expect(ok).toBe(false)
			expect(tostring(err)).toBe(want)
		end)
	end

	-- Big: signs and both divisions
	eq("add carry", Big.new("9999999") + 1, "10000000")
	eq("sub to negative", Big.new(5) - 12, "-7")
	eq("mul signs", Big.new(-3) * -4, "12")
	eq("floor div", Big.div(-17, 5), "-4")
	eq("floor mod", Big.mod(-17, 5), "3")
	eq("floor mod negative divisor", Big.mod(17, -5), "-3")
	eq("truncating quot", Big.quot(-17, 5), "-3")
	eq("truncating rem", Big.rem(-17, 5), "-2")
	eq("2^64", Big.pow(2, 64), "18446744073709551616")
	eq("10^0", Big.pow(10, 0), "1")
	eq("0^0", Big.pow(0, 0), "1")
	eq("(-1)^(10^21+1)", Big.pow(-1, Big.pow(10, 21) + 1), "-1")
	eq("(-1)^(10^21)", Big.pow(-1, Big.pow(10, 21)), "1")
	eq("(-1)^(2^53+1)", Big.pow(-1, Big.pow(2, 53) + 1), "-1")
	eq("(-1)^odd number", Big.pow(-1, 7), "-1")
	eq("(-1)^odd integer", Big.pow(-1, integer.fromstring("9007199254740993")), "-1")
	eq("(-1)^even integer", Big.pow(-1, integer.fromstring("9007199254740994")), "1")
	eq("spaces around", Big.parse("  42\t\n"), "42")
	eq(
		"long spaces around",
		Big.parse(string.rep(" ", 20000) .. "-42" .. string.rep(" ", 20000)),
		"-42"
	)
	eq("powmod", Big.powmod(4, 13, 497), "445")
	eq("powmod negative modulus", Big.powmod(2, 3, -5), "-2")
	eq("sqrt 99", Big.sqrt(99), "9")
	eq("sqrt 10^20", Big.sqrt(Big.pow(10, 20)), "10000000000")
	eq("gcd", Big.gcd(-48, 180), "12")
	eq("gcd zero", Big.gcd(0, 0), "0")
	eq("compare equal negatives", Big.compare(-5, "-5"), "0")
	eq("base 16", Big.tostring(Big.parse("FF", 16), 16), "ff")
	eq("base 36", Big.tostring(35, 36), "z")
	eq("base 2 negative", Big.tostring(-5, 2), "-101")
	eq("product of 100 digits", Big.digits(Big.pow(10, 99) * Big.pow(10, 99)), "199")
	fails("divide by zero", "Division by zero", Big.div, 1, 0)
	fails("bad digit", 'Not a number in base 2: "102"', Big.parse, "102", 2)
	fails("(-1)^inf", "Exponent must be a whole number", Big.pow, -1, math.huge)
	fails("2^inf", "Exponent must be a whole number", Big.pow, 2, math.huge)
	fails("Num.fromParts inf", "Exponent must be a whole number", Num.fromParts, 1, math.huge)
	fails("Num.fromParts -inf", "Exponent must be a whole number", Num.fromParts, 1, -math.huge)
	it("parseBig keeps a long fraction out of its message", function()
		local ok, err = pcall(Format.parseBig, string.rep("1", 20000) .. ".5")
		expect(ok).toBe(false)
		expect(#tostring(err) < 100).toBe(true)
		expect(tostring(err)).toContain("Not a whole number: ")
	end)
	fails("cap", "Result has more than 10,000 digits", Big.pow, 10, 10000)
	fails(
		"slash",
		"Big has no / operator: use // (rounds down) or Big.quot (rounds toward zero)",
		function()
			return Big.new(1) / 2
		end
	)

	-- Decimal: rounding modes on ties
	eq("half even down", Decimal.new("2.5", 0), "2")
	eq("half even up", Decimal.new("3.5", 0), "4")
	eq("half up", Decimal.new("2.5", 0, "half_up"), "3")
	eq("half down", Decimal.new("2.5", 0, "half_down"), "2")
	eq("ceiling negative", Decimal.new("-2.5", 0, "ceiling"), "-2")
	eq("floor negative", Decimal.new("-2.5", 0, "floor"), "-3")
	eq("up", Decimal.new("2.1", 0, "up"), "3")
	eq("down", Decimal.new("-2.9", 0, "down"), "-2")
	eq("exact tenths", Decimal.new("0.1") + Decimal.new("0.2"), "0.3")
	eq("scale kept", Decimal.new("1.50") + Decimal.new("1"), "2.50")
	eq("product scale", Decimal.new("1.5") * Decimal.new("2.25"), "3.375")
	eq("divide", Decimal.div(1, 3, 5), "0.33333")
	eq("divide half even", Decimal.div(1, 8, 2), "0.12")
	eq("exponent text", Decimal.new("1.5e-3"), "0.0015")
	eq("integer scale", Decimal.new("1.2345", integer.create(2)), "1.23")
	eq("round to an integer scale", Decimal.round("1.2345", integer.create(2)), "1.23")
	eq("fromParts integer scale", Decimal.fromParts(125, integer.create(2)), "1.25")
	eq("far below the scale", Decimal.new("1e-15000", 2), "0.00")
	eq("far below the scale, up", Decimal.new("9e-15000", 2, "up"), "0.01")
	eq("far below the scale, floor", Decimal.new("-9e-15000", 2, "floor"), "-0.01")
	eq("far below the scale, ceiling", Decimal.new("-9e-15000", 2, "ceiling"), "0.00")
	eq("a tenth below the scale", Decimal.new("0.09", 0, "half_up"), "0")
	eq("just past half", Decimal.new("0.51", 0), "1")
	fails("decimal divide by zero", "Division by zero", Decimal.div, 1, 0)

	-- Num: exact cases and the range edges
	eq("num from number", Num.new(1500), "1.5e3")
	eq("num suffix", Num.new("2.5K"), "2.5e3")
	eq("num letters", Num.new("4aa"), "4e81")
	eq("num product", Num.new("2e300") * Num.new("3e300"), "6e600")
	eq("num whole power", Num.new(2) ^ 10, "1.024e3")
	eq("num sqrt", Num.sqrt(Num.new("4e600")), "2e300")
	eq("num log10", Num.log10(Num.new("1e1000")), "1000")
	eq("num floor", Num.floor(Num.new("-2.5")), "-3e0")
	eq("num ceil", Num.ceil(Num.new("2.000001")), "3e0")
	eq("num tiny sum", Num.new("1e100") + Num.new("1e50"), "1e100")
	eq("num to big", Num.toBig(Num.new("1.5e3")), "1500")
	eq("num top", Num.new("9e9007199254740992"), "9e9007199254740992")
	eq("num underflow", Num.new("1e-9007199254740992") / 10, "0")
	fails("num overflow", "Num out of range: past 1e9007199254740992", function()
		return Num.new("9e9007199254740992") * 2
	end)
	eq("num tiny number", Num.fromParts(1e-307, 0), "1e-307")
	eq("num smallest number", Num.floor(Num.mul(Num.fromParts(5e-324, 324), 100)), "4.94e2")
	eq("num negative tiny number", Num.fromParts(-1e-307, 5), "-1e-302")
	eq("num largest number", Num.fromParts(1.7976931348623157e308, -308), "1.7976931348623157e0")
	eq("num parts -0", Num.fromParts(-0, 5), "0")
	eq("num integer parts", Num.fromParts(integer.create(15), integer.create(2)), "1.5e3")
	eq("num integer pow10", Num.pow10(integer.create(3)), "1e3")
	for _, m in { math.huge, -math.huge, 0 / 0 } do
		fails(`num parts {m}`, "Num result is not a finite number", Num.fromParts, m, 0)
	end
	eq("num huge negative power", Num.pow(2, -1e301), "0")
	eq("num fraction to a huge power", Num.pow(0.5, 1e301), "0")
	eq("num fraction to infinity", Num.pow(0.5, math.huge), "0")
	eq("num -1 to a huge power", Num.pow(-1, 1e301), "1e0")
	eq("num e^-huge", Num.exp(-1e301), "0")
	fails("num huge power", "Num out of range: past 1e9007199254740992", Num.pow, 2, 1e301)
	fails("num e^huge", "Num out of range: past 1e9007199254740992", Num.exp, 1e301)
	fails(
		"num fraction to a huge negative power",
		"Num out of range: past 1e9007199254740992",
		Num.pow,
		0.5,
		-1e301
	)
	fails("num negative sqrt", "Square root of a negative number", Num.sqrt, -1)

	-- Format: every style and the edge of a tier
	local x = Big.new(1234567)
	eq("full", Format.format(x, "full"), "1234567")
	eq("grouped", Format.format(x, "grouped"), "1,234,567")
	eq("suffix", Format.format(x, "suffix"), "1.23M")
	eq("scientific", Format.format(x, "scientific"), "1.23e6")
	eq("engineering", Format.format(Big.new(12345678), "engineering"), "12.3e6")
	eq("letter", Format.format(x, "letter"), "1.23b")
	eq("tier edge", Format.format(999950), "1.00M")
	eq("below tier edge", Format.format(999499), "999K")
	eq("trim", Format.format(1500, "suffix", 3, true), "1.5K")
	eq("digits", Format.format(1500, "suffix", 5), "1.5000K")
	eq("letters past z", Format.format(Num.new("1e81"), "letter"), "1.00aa")
	eq("last suffix", Format.format(Num.new("1e303")), "1.00Ce")
	eq("past the last suffix", Format.format(Num.new("1e306")), "1.00e306")
	eq("small num", Format.format(Num.new("0.5")), "5.00e-1")
	eq("parse suffix", Format.parse("1.5K"), "1.5e3")
	eq("parse grouped", Format.parse("1,234"), "1234")
	eq("parse big", Format.parseBig("2.5M"), "2500000")
	fails("parse unknown", 'Unknown suffix "Xy"', Format.parse, "1Xy")

	-- Idle
	eq("cost rate 1", Idle.cost(10, 1, 3, 4), "4e1")
	eq("cost rate 2", Idle.cost(1, 2, 0, 10), "1.023e3")
	eq("buy max", (Idle.buyMax(1, 2, 0, 1023)), "10")
	eq("buy max one short", (Idle.buyMax(1, 2, 0, 1022)), "9")
	it("buy max never costs more than money", function()
		for _, money in { "1.2345678901234567e17", "3.3333333333333333e20", "9.87654321e25" } do
			for _, rate in { 1, 1 + 1e-15, 1.0000001, 1.07 } do
				local _, cost = Idle.buyMax(3, rate, 0, money)
				expect(Num.compare(cost, money) <= 0).toBe(true)
			end
		end
	end)
	it("Buy Max prices the count it gives", function()
		local out = Gates.RUN.buy_max({ Base = "1", Rate = 1, Owned = 0, Money = "1e30" })
		expect(out.Count).toBe(2 ^ 53)
		expect(Num.tonumber(out.Cost)).toBe(2 ^ 53)
	end)
	eq("offline cap", Idle.offline(10, 100, 50), "5e2")
	eq("percent", Idle.percent(25, 200), "12.5")

	-- Value: exact or approximate by how the text is written
	eq("exact stays exact", Value.add("1,000", "2"), "1002")
	eq("approximate wins", Value.add("1000", "1e0"), "1.001e3")
	eq("power exact", Value.power("3", "4"), "81")
	eq("power approximate", Value.power("4", "0.5"), "2e0")

	-- Limits per call: a table as the last argument, the defaults otherwise
	local SMALL = { maxDigits = 8 }
	eq("digit limit default", Big.digitLimit(), "10000")
	eq("digit limit given", Big.digitLimit(SMALL), "8")
	eq("digit limit field left out", Big.digitLimit({ maxPowmodDigits = 5 }), "10000")
	eq("within a small limit", Big.mul("1234", "9999", SMALL), "12338766")
	fails("past a small limit", "Result has more than 8 digits", Big.mul, "123456", "1000", SMALL)
	fails(
		"parse past a small limit",
		"Number has more than 8 digits",
		Big.parse,
		"123456789",
		10,
		SMALL
	)
	fails(
		"add past a small limit",
		"Result has more than 8 digits",
		Big.add,
		"99999999",
		"1",
		SMALL
	)
	fails("pow past a small limit", "Result has more than 8 digits", Big.pow, 10, 8, SMALL)
	fails(
		"floor division past a small limit",
		"Result has more than 8 digits",
		Big.div,
		Big.new("-199999999"),
		2,
		SMALL
	)
	eq(
		"past the default with a larger limit",
		Big.digits(Big.pow(10, 10000, { maxDigits = 10001 })),
		"10001"
	)
	fails(
		"powmod limit",
		"powmod takes a modulus of at most 2 digits",
		Big.powmod,
		3,
		4,
		101,
		{ maxPowmodDigits = 2 }
	)
	fails(
		"format full past a small limit",
		"Full style takes at most 8 digits",
		Format.format,
		"1e9",
		"full",
		3,
		false,
		SMALL
	)
	fails(
		"value past a small limit",
		"Number has more than 8 digits",
		Value.read,
		"123456789",
		SMALL
	)
	eq("value short text under a larger limit", Value.add("5", "6", { maxDigits = 20000 }), "11")
	fails(
		"bad limit",
		"maxDigits must be a whole number of at least 1",
		Big.new,
		"5",
		{ maxDigits = 0.5 }
	)
	fails("bad limits", "Limits must be a table, such as { maxDigits = 20000 }", Big.new, "5", 5)
	eq(
		"decimal scale past the default",
		#Decimal.tostring(Decimal.new("1.5", 1200, nil, { maxScale = 1200 })),
		"1202"
	)
	fails(
		"decimal scale default",
		"Scale must be a whole number from 0 to 1,000",
		Decimal.new,
		"1.5",
		1200
	)
	fails(
		"decimal product past a small scale",
		"Product has more than 2 digits after the point: round a factor first",
		Decimal.mul,
		"1.25",
		"1.5",
		{ maxScale = 2 }
	)
end
