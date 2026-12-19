--!strict
-- Every JSON gate, as plain data in lib_helpers' gate spec format. define.luau turns each
-- entry into a component and a gate brick; server/gates.luau runs each id. Exec gates also
-- get an Exec input, an Exec Out output and a boolean Failed output, which the ports lists
-- leave out.
--
-- Each port is an In.* or Out.* call from lib_helpers' define/spec module. An array or map
-- port takes an Array Var Ref or Map Var Ref wire, and readOnly = true marks a variable the
-- gate only reads, which a failed run leaves as it was.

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

local JSON_IN: Port = In.str("JSON", "", 'JSON text, such as {"name": "ExamplePlayer"}.')
local JSON_OUT: Port = Out.str("JSON", "", "The JSON text.")
local INDENT: Port =
	In.int("Indent", 0, "Spaces to indent each level by, up to 10. 0 writes it all on one line.")
local COUNT: Port = Out.int("Count", 0, "How many values were written.")
local ERROR: Port = Out.str("Error", "", "Why the last run failed, or empty.")

local gates: { Gate } = {
	{
		id = "json_quote",
		name = "JSON Quote",
		icon = "quote-left",
		exec = false,
		summary = "Turns text into a JSON string: in double quotes, "
			.. "with quotes, backslashes and control characters escaped.",
		tags = "json quote string escape encode stringify text",
		ports = {
			In.str("Input", "", "The text to quote."),
			Out.str("Output", "", "Input as a JSON string."),
			ERROR,
		},
	},
	{
		id = "json_unquote",
		name = "JSON Unquote",
		icon = "quote-right",
		exec = false,
		summary = "Reads a JSON string back into plain text, undoing its escapes.",
		tags = "json unquote string unescape decode parse text",
		ports = {
			In.str("Input", "", 'A JSON string, with its double quotes, such as "a\\nb".'),
			Out.str("Output", "", "The text the JSON string holds."),
			Out.bool("Failed", true, "True when Input is not a JSON string."),
			ERROR,
		},
	},
	{
		id = "json_query",
		name = "JSON Query",
		icon = "filter",
		exec = true,
		summary = "Runs a jq filter on JSON text and outputs the first result, "
			.. "the number of results and, if wired, every result.",
		tags = "json jq query filter path select get extract field",
		ports = {
			JSON_IN,
			In.str(
				"Filter",
				".",
				"A jq filter, such as .players[0].name or .items[] | select(.count > 2)."
			),
			In.array("Results", "An Array Var Ref filled with each result as JSON text."),
			Out.str(
				"Result",
				"",
				"The first result as JSON text (a string result "
					.. "keeps its quotes). Empty when there are none."
			),
			Out.int("Count", 0, "How many results the filter gave."),
			ERROR,
		},
	},
	{
		id = "json_from_array",
		name = "Array To JSON",
		icon = "file-export",
		exec = true,
		summary = "Writes the elements of an Array Var as a JSON array.",
		tags = "json array list encode stringify export write",
		ports = {
			In.array(
				"Array",
				"An Array Var Ref holding text, numbers, integers or booleans.",
				{ readOnly = true }
			),
			INDENT,
			JSON_OUT,
			COUNT,
			ERROR,
		},
	},
	{
		id = "json_to_array",
		name = "JSON To Array",
		icon = "file-import",
		exec = true,
		summary = "Reads a JSON array into an Array Var. "
			.. "All its elements must be text, all numbers, or all booleans.",
		tags = "json array list decode parse import read",
		ports = {
			JSON_IN,
			In.array("Array", "An Array Var Ref to fill with the elements."),
			COUNT,
			ERROR,
		},
	},
	{
		id = "json_from_map",
		name = "Map To JSON",
		icon = "box-open",
		exec = true,
		summary = "Writes the entries of a Map Var as a JSON object. "
			.. "Integer keys become text keys.",
		tags = "json map object dictionary encode stringify export write",
		ports = {
			In.map(
				"Map",
				"A Map Var Ref, keyed by integers or text, "
					.. "holding text, numbers, integers or booleans.",
				{ readOnly = true }
			),
			INDENT,
			JSON_OUT,
			COUNT,
			ERROR,
		},
	},
	{
		id = "json_to_map",
		name = "JSON To Map",
		icon = "box",
		exec = true,
		summary = "Reads a JSON object into a Map Var. "
			.. "All its values must be text, all numbers, or all booleans.",
		tags = "json map object dictionary decode parse import read",
		ports = {
			JSON_IN,
			In.map("Map", "A Map Var Ref to fill with the entries."),
			In.bool(
				"IntegerKeys",
				false,
				"Whether to store the keys as integers. "
					.. "Every key must then be a whole number, such as 12."
			),
			COUNT,
			ERROR,
		},
	},
}

return gates
