--!strict
-- The Big Numbers gates run by lib_helpers' gate runner, as plain data in its gate spec
-- format. define.luau turns each entry into a component and a gate brick; server/gates.luau
-- runs each id (Change Big Var and Spend Big Var through server/var.luau). Exec gates also
-- get an Exec input, an Exec Out output and a boolean Failed output, which the ports lists
-- leave out.
--
-- Each port is an In.* or Out.* call from lib_helpers' define/spec module.
--
-- Every value travels as text. Text that is a whole number in digits (commas allowed) is
-- exact; any other number text ("1.5e300", "2.5K", "4aa", "12.5") is approximate, and a
-- gate with an approximate input gives an approximate result.

local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

export type Port = Spec.Port

export type Gate = {
	id: string,
	name: string,
	icon: string,
	exec: boolean,
	summary: string,
	tags: string,
	ports: { Port },
}

local NUMBER_TIP = "A whole number in digits is exact; 1.5e300, 2.5K or 4aa is approximate."

local A: Port = In.str("A", "0", NUMBER_TIP)
local B: Port = In.str("B", "0", NUMBER_TIP)
local RESULT: Port =
	Out.str("Result", "0", "The result as text: digits when exact, else like 1.5e300.")
local ERROR: Port = Out.str("Error", "", "Why the last run failed, or empty.")
-- the value a Change or Spend gate works on: a Var, or one key of a Map Var
local VAR: Port = In.component(
	"Var",
	"Wire from a Var's Var Ref output. The Var holds the number as "
		.. "text or as a whole number. Leave it empty when Map is wired."
)
local MAP: Port = In.component(
	"Map",
	"Wire from a Map Var's Map Var Ref output, with Key. Leave it empty when Var is wired."
)
local KEY: Port =
	In.str("Key", "", "The key in Map whose value changes. A key Map doesn't hold yet starts at 0.")

local gates: { Gate } = {
	{
		id = "big_add",
		name = "Big Add",
		icon = "plus",
		exec = false,
		summary = "Adds two numbers of any size given as text.",
		tags = "big number add plus sum bignum idle",
		ports = { A, B, RESULT, ERROR },
	},
	{
		id = "big_subtract",
		name = "Big Subtract",
		icon = "minus",
		exec = false,
		summary = "Subtracts B from A for numbers of any size given as text.",
		tags = "big number subtract minus difference bignum idle",
		ports = { A, B, RESULT, ERROR },
	},
	{
		id = "big_multiply",
		name = "Big Multiply",
		icon = "xmark",
		exec = false,
		summary = "Multiplies two numbers of any size given as text.",
		tags = "big number multiply times product bignum idle",
		ports = { A, B, RESULT, ERROR },
	},
	{
		id = "big_divide",
		name = "Big Divide",
		icon = "divide",
		exec = false,
		summary = "Divides A by B, giving the whole quotient and remainder of exact numbers.",
		tags = "big number divide quotient remainder modulo bignum",
		ports = {
			A,
			B,
			In.bool(
				"Truncate",
				false,
				"Whether the quotient rounds toward zero instead of down. "
					.. "Remainder takes the sign of A instead of B."
			),
			Out.str(
				"Quotient",
				"0",
				"A divided by B: whole when both are exact, else approximate."
			),
			Out.str("Remainder", "0", "What is left over; 0 when either number is approximate."),
			ERROR,
		},
	},
	{
		id = "big_power",
		name = "Big Power",
		icon = "superscript",
		exec = false,
		summary = "Raises Base to Exponent, and takes the remainder by Modulus when one is given.",
		tags = "big number power exponent pow modulus bignum idle",
		ports = {
			In.str("Base", "0", NUMBER_TIP),
			In.str(
				"Exponent",
				"1",
				"A whole number at least 0 keeps an exact Base exact; "
					.. "any other number gives an approximate result."
			),
			In.str(
				"Modulus",
				"",
				"When set, an exact whole number of at most 300 digits, "
					.. "and the result is Base to Exponent modulo it."
			),
			RESULT,
			ERROR,
		},
	},
	{
		id = "big_compare",
		name = "Big Compare",
		icon = "scale-balanced",
		exec = false,
		summary = "Compares two numbers of any size given as text.",
		tags = "big number compare less greater equal order bignum",
		ports = {
			A,
			B,
			Out.int(
				"Order",
				0,
				"-1 when A is less than B, 0 when they are equal, 1 when A is greater."
			),
			Out.bool("Less", false, "Whether A is less than B."),
			Out.bool("Equal", true, "Whether A equals B."),
			Out.bool("Greater", false, "Whether A is greater than B."),
			ERROR,
		},
	},
	{
		id = "big_min_max",
		name = "Big Min Max",
		icon = "arrows-up-down",
		exec = false,
		summary = "Outputs the smaller and the larger of two numbers given as text.",
		tags = "big number min max minimum maximum smaller larger bignum",
		ports = {
			A,
			B,
			Out.str("Min", "0", "The smaller of A and B, as it was written."),
			Out.str("Max", "0", "The larger of A and B, as it was written."),
			ERROR,
		},
	},
	{
		id = "big_format",
		name = "Big Format",
		icon = "spell-check",
		exec = false,
		summary = "Writes a number of any size for display, such as 1.23M, 1.23e6 or 1,234,567.",
		tags = "big number format display suffix scientific letter text idle",
		ports = {
			In.str("Value", "0", NUMBER_TIP),
			In.int(
				"Style",
				2,
				"0 full digits, 1 grouped with commas, 2 suffix (1.23M), "
					.. "3 scientific (1.23e6), 4 engineering (12.3e6), 5 letters (1.23b)."
			),
			In.int(
				"Digits",
				3,
				"Significant digits, 1 to 30. Digits before the point are always kept."
			),
			In.bool(
				"Trim",
				false,
				"Whether zeros at the end of the fraction are dropped, so 1.50K reads 1.5K."
			),
			Out.str("Text", "0", "The value written in Style."),
			ERROR,
		},
	},
	{
		id = "big_parse",
		name = "Big Parse",
		icon = "file-import",
		exec = false,
		summary = "Reads number text such as 1.5K, 2.3e10 or "
			.. "4aa into the form the other Big gates use.",
		tags = "big number parse read suffix scientific letter text",
		ports = {
			In.str(
				"Text",
				"0",
				"A number in digits, with commas, an exponent such as e10, "
					.. "a suffix such as K or Qa, or letters such as aa."
			),
			In.bool(
				"Whole",
				false,
				"Whether the result is an exact whole number, so 1.5K gives 1500; "
					.. "text with a fraction then fails."
			),
			Out.str("Value", "0", "The number: digits when exact, else like 1.5e3."),
			Out.bool("Exact", true, "Whether Value is exact."),
			ERROR,
		},
	},
	{
		id = "big_to_number",
		name = "Big to Number",
		icon = "hashtag",
		exec = false,
		summary = "Converts number text to a regular number "
			.. "for other gates, rounding to about 16 digits.",
		tags = "big number convert number float double regular",
		ports = {
			In.str("Value", "0", NUMBER_TIP),
			Out.num(
				"Number",
				0,
				"The nearest regular number. Values past 1.8e308 fail, "
					.. "and those below 4.9e-324 give 0."
			),
			ERROR,
		},
	},
	{
		id = "big_percent",
		name = "Big Percent",
		icon = "percent",
		exec = false,
		summary = "Outputs how far Value is toward Goal, from 0 to 100, for progress bars.",
		tags = "big number percent progress goal bar idle",
		ports = {
			In.str("Value", "0", NUMBER_TIP),
			In.str("Goal", "100", "The value that counts as 100 percent; must be above 0."),
			Out.num("Percent", 0, "Value divided by Goal times 100, kept from 0 to 100."),
			ERROR,
		},
	},
	{
		id = "upgrade_cost",
		name = "Upgrade Cost",
		icon = "tag",
		exec = false,
		summary = "Outputs the total cost of the next Count "
			.. "upgrades whose price grows by Rate each.",
		tags = "idle upgrade cost price geometric incremental shop",
		ports = {
			In.str("Base", "10", "The price of the first upgrade."),
			In.num(
				"Rate",
				1.15,
				"How much the price is multiplied by after each upgrade; above 0."
			),
			In.int("Owned", 0, "How many upgrades are already owned."),
			In.int("Count", 1, "How many more upgrades to price."),
			Out.str(
				"Cost",
				"0",
				"Base times Rate to Owned, times (Rate to Count minus 1) over (Rate minus 1)."
			),
			ERROR,
		},
	},
	{
		id = "buy_max",
		name = "Buy Max",
		icon = "cart-shopping",
		exec = false,
		summary = "Outputs how many upgrades Money buys at once and what they cost together.",
		tags = "idle upgrade buy max afford money incremental shop",
		ports = {
			In.str("Base", "10", "The price of the first upgrade."),
			In.num(
				"Rate",
				1.15,
				"How much the price is multiplied by after each upgrade; at least 1."
			),
			In.int("Owned", 0, "How many upgrades are already owned."),
			In.str("Money", "0", "How much there is to spend."),
			Out.int("Count", 0, "The most upgrades Money pays for, kept at most 2^53."),
			Out.str("Cost", "0", "What Count upgrades cost together."),
			ERROR,
		},
	},
	{
		id = "change_big_var",
		name = "Change Big Var",
		icon = "pen-to-square",
		exec = true,
		summary = "Changes a big number kept as text in a Var or Map "
			.. "Var by setting, adding, subtracting or multiplying.",
		tags = "big number var variable map change add set balance idle",
		ports = {
			VAR,
			MAP,
			KEY,
			In.int(
				"Operation",
				1,
				"0 sets the value to Amount, 1 adds Amount, "
					.. "2 subtracts Amount, 3 multiplies by Amount."
			),
			In.str("Amount", "0", NUMBER_TIP),
			Out.str("Value", "0", "The value after the change."),
			ERROR,
		},
	},
	{
		id = "spend_big_var",
		name = "Spend Big Var",
		icon = "coins",
		exec = true,
		summary = "Subtracts Amount from a big number kept as "
			.. "text in a Var or Map Var when the value covers it.",
		tags = "big number var variable map spend pay buy afford balance idle",
		ports = {
			VAR,
			MAP,
			KEY,
			In.str("Amount", "0", NUMBER_TIP),
			Out.bool("Spent", false, "Whether the value covered Amount and was lowered by it."),
			Out.str("Value", "0", "The value after the run."),
			ERROR,
		},
	},
}

return gates
