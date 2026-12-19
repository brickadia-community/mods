--!strict
-- Every ID gate, as plain data in lib_helpers' gate spec format. define.luau turns each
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

local NOT_SECRET = " Unique but not secret, so never use it as a password or token."

local gates: { Gate } = {
	{
		id = "generate_uuid",
		name = "Generate UUID",
		icon = "fingerprint",
		exec = true,
		summary = "Makes a new UUID on every pulse. "
			.. "Version 4 is random; version 7 sorts by creation time.",
		tags = "uuid guid id identifier random unique v4 v7 generate",
		ports = {
			In.int(
				"Version",
				7,
				"4 for a random UUID, 7 for one that sorts by time. Other values make version 7."
			),
			In.bool(
				"Uppercase",
				false,
				"Whether the letters are uppercase. Off gives lowercase, the standard form."
			),
			Out.str(
				"UUID",
				"",
				"The new UUID, such as 01a3185c-5000-7d3a-9f12-3a4b5c6d7e8f." .. NOT_SECRET
			),
		},
	},
	{
		id = "name_uuid",
		name = "Name UUID",
		icon = "signature",
		exec = true,
		summary = "Makes the UUID of a name in a namespace, "
			.. "the same on every server and every pulse.",
		tags = "uuid id name namespace hash v5 v3 sha1 md5 deterministic",
		ports = {
			In.str(
				"Namespace",
				"dns",
				"A UUID, or dns, url, oid or x500 for the standard namespaces."
			),
			In.str(
				"NameText",
				"",
				"Any text up to 4,096 bytes; a longer name sets Failed. "
					.. "The same name in the same namespace always gives the same UUID.",
				{ label = "Name" }
			),
			In.int("Version", 5, "5 hashes with SHA-1, 3 with MD5. Other values set Failed."),
			Out.str("UUID", "", "The name's UUID, or empty when the run failed."),
			Out.str("Error", "", "Why the run failed, or empty."),
		},
	},
	{
		id = "generate_ulid",
		name = "Generate ULID",
		icon = "clock",
		exec = true,
		summary = "Makes a new ULID on every pulse: 26 characters that sort by creation time.",
		tags = "ulid id identifier sortable unique time base32 generate",
		ports = {
			In.bool(
				"Monotonic",
				true,
				"Whether ULIDs made in the same millisecond still sort in order. "
					.. "Off draws fresh random bits every time."
			),
			Out.str("ULID", "", "The new ULID, such as 01MCC5RM00Q4X6M3T9K7R5W2ZC." .. NOT_SECRET),
		},
	},
	{
		id = "parse_id",
		name = "Parse ID",
		icon = "magnifying-glass",
		exec = false,
		summary = "Checks a UUID or ULID and outputs its kind, "
			.. "version, timestamp and standard form.",
		tags = "uuid ulid id parse validate check version timestamp",
		ports = {
			In.str("Input", "", "A UUID (plain, uppercase, in braces or urn:uuid:) or a ULID."),
			Out.bool("Valid", false, "Whether Input is a UUID or ULID."),
			Out.str("Kind", "", "uuid or ulid; empty when Input is not valid."),
			Out.int("Version", 0, "The UUID version, from 0 to 15; 0 for a ULID."),
			Out.int(
				"Timestamp",
				0,
				"Unix time in milliseconds for version 7 UUIDs and ULIDs; 0 for others."
			),
			Out.str(
				"Canonical",
				"",
				"Input in standard form: lowercase for a UUID, uppercase for a ULID."
			),
			Out.str("Error", "", "Why Input is not valid, or empty."),
		},
	},
	{
		id = "convert_id",
		name = "Convert ID",
		icon = "right-left",
		exec = false,
		summary = "Turns a ULID into a UUID with the same 128 bits, and a UUID into a ULID.",
		tags = "uuid ulid id convert base32 hex format",
		ports = {
			In.str("Input", "", "A UUID or a ULID."),
			Out.str("UUID", "", "Input as a lowercase UUID; empty when Input is not valid."),
			Out.str("ULID", "", "Input as a ULID; empty when Input is not valid."),
			Out.str("Error", "", "Why Input is not valid, or empty."),
		},
	},
	{
		id = "compare_ids",
		name = "Compare IDs",
		icon = "code-compare",
		exec = false,
		summary = "Compares two UUIDs or ULIDs by their 128 bits, "
			.. "which is time order for version 7 and ULIDs.",
		tags = "uuid ulid id compare order sort equal",
		ports = {
			In.str("A", "", "A UUID or a ULID."),
			In.str("B", "", "A UUID or a ULID."),
			Out.int(
				"Order",
				0,
				"-1 when A sorts first, 1 when B does, 0 when they are equal or not valid."
			),
			Out.bool("Equal", false, "Whether A and B hold the same 128 bits."),
			Out.str("Error", "", "Why A or B is not valid, or empty."),
		},
	},
}

return gates
