--!strict
-- Every Regex gate, as plain data in lib_helpers' gate spec format. define.luau turns each
-- entry into a component and a gate brick; server/gates.luau runs each id. Exec gates also
-- get an Exec input, an Exec Out output and a boolean Failed output, which the ports lists
-- leave out.
--
-- Each port is an In.* or Out.* call from lib_helpers' define/spec module.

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

local PATTERN: Port =
	In.str("Pattern", "", "A JavaScript regular expression, without the slashes around it.")
local FLAGS: Port = In.str("Flags", "", "Letters from dgimsuy, such as gi. Empty uses none.")
local INPUT: Port = In.str("Input", "", "The text to search.")
local ERROR: Port = Out.str("Error", "", "Why the pattern or flags failed, or empty.")
local REPLACEMENT: Port = In.str(
	"Replacement",
	"",
	"Text put in place of each match. $1 and $<name> insert "
		.. "groups, $& the match and $$ a dollar sign."
)
local OUTPUT: Port = Out.str("Output", "", "Input with the matches replaced.")
local REPLACED: Port = Out.int("Count", 0, "How many matches were replaced.")

local gates: { Gate } = {
	{
		id = "regex_test",
		name = "Regex Test",
		icon = "check",
		exec = false,
		summary = "Checks whether Input contains a match of Pattern.",
		tags = "regex regexp regular expression test match pattern check",
		ports = {
			PATTERN,
			FLAGS,
			INPUT,
			Out.bool("Matched", false, "Whether Input has a match."),
			ERROR,
		},
	},
	{
		id = "regex_search",
		name = "Regex Search",
		icon = "magnifying-glass",
		exec = false,
		summary = "Finds where the first match of Pattern starts in Input, in characters from 0.",
		tags = "regex regexp regular expression search find index position",
		ports = {
			PATTERN,
			FLAGS,
			INPUT,
			Out.int(
				"Index",
				-1,
				"Start of the first match in characters from 0; -1 when there is none."
			),
			ERROR,
		},
	},
	{
		id = "regex_match",
		name = "Regex Match",
		icon = "crosshairs",
		exec = true,
		summary = "Finds the first match of Pattern in Input "
			.. "and outputs it with its position and groups.",
		tags = "regex regexp regular expression match exec capture group",
		ports = {
			PATTERN,
			FLAGS,
			INPUT,
			In.int(
				"StartIndex",
				0,
				"Where the search starts, in characters, when Flags has g or y. Ignored otherwise."
			),
			In.array(
				"Groups",
				"An Array Var Ref filled with each capture group's text. "
					.. "Groups that did not match are empty."
			),
			In.map(
				"NamedGroups",
				"A Map Var Ref filled with the text of each named group that matched."
			),
			Out.bool("Matched", false, "Whether a match was found."),
			Out.str("Match", "", "The matched text."),
			Out.int("Index", -1, "Start of the match in characters from 0; -1 when there is none."),
			Out.int(
				"EndIndex",
				-1,
				"End of the match in characters, just past its last character."
			),
			Out.int(
				"NextIndex",
				0,
				"Where the next match starts looking; "
					.. "wire it back into Start Index. 0 when there is no match."
			),
			ERROR,
		},
	},
	{
		id = "regex_match_all",
		name = "Regex Match All",
		icon = "list-check",
		exec = true,
		summary = "Finds every match of Pattern in Input and writes them into the Matches array.",
		tags = "regex regexp regular expression match all every list global",
		ports = {
			PATTERN,
			FLAGS,
			INPUT,
			In.array("Matches", "An Array Var Ref filled with the text of each match."),
			In.array(
				"Indices",
				"An Array Var Ref filled with where each match starts, in characters from 0."
			),
			In.int(
				"Group",
				0,
				"Which capture group to collect from each match. 0 collects the whole match."
			),
			Out.int("Count", 0, "How many matches were found."),
			ERROR,
		},
	},
	{
		id = "regex_replace",
		name = "Regex Replace",
		icon = "right-left",
		exec = false,
		summary = "Replaces the first match of Pattern in Input, or every match when Flags has g.",
		tags = "regex regexp regular expression replace substitute swap",
		ports = { PATTERN, FLAGS, INPUT, REPLACEMENT, OUTPUT, REPLACED, ERROR },
	},
	{
		id = "regex_replace_all",
		name = "Regex Replace All",
		icon = "retweet",
		exec = false,
		summary = "Replaces every match of Pattern in Input. "
			.. "Flags must include g, as in JavaScript.",
		tags = "regex regexp regular expression replace all every global substitute",
		ports = { PATTERN, FLAGS, INPUT, REPLACEMENT, OUTPUT, REPLACED, ERROR },
	},
	{
		id = "regex_split",
		name = "Regex Split",
		icon = "scissors",
		exec = true,
		summary = "Splits Input at each match of Pattern "
			.. "and writes the parts into the Parts array.",
		tags = "regex regexp regular expression split separate parts tokens",
		ports = {
			PATTERN,
			FLAGS,
			INPUT,
			In.int("Limit", 0, "Most parts to write. 0 writes them all."),
			In.array(
				"Parts",
				"An Array Var Ref filled with the parts, "
					.. "and the text of any capture groups between them."
			),
			Out.int("Count", 0, "How many parts were written."),
			ERROR,
		},
	},
	{
		id = "regex_escape",
		name = "Regex Escape",
		icon = "quote-right",
		exec = false,
		summary = "Escapes every character of Input that means "
			.. "something in a pattern, so it matches as plain text.",
		tags = "regex regexp regular expression escape quote literal",
		ports = {
			INPUT,
			Out.str("Output", "", "Input as a pattern that matches exactly Input."),
		},
	},
	{
		id = "regex_check",
		name = "Regex Check",
		icon = "spell-check",
		exec = false,
		summary = "Checks whether Pattern and Flags form a valid "
			.. "regular expression and counts its capture groups.",
		tags = "regex regexp regular expression check validate syntax groups",
		ports = {
			PATTERN,
			FLAGS,
			Out.bool("Valid", false, "Whether the pattern and flags are valid."),
			Out.int("GroupCount", 0, "How many capture groups the pattern has."),
			ERROR,
		},
	},
}

return gates
