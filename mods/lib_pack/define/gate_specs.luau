--!strict
-- Every Pack gate, as plain data in lib_helpers' gate spec format. define.luau turns each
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

local LEVEL: Port = In.int(
	"Level",
	6,
	"From 0 (no compression, fastest) to 9 (smallest, slowest). Other values fail the run.",
	{ min = 0, max = 9 }
)
local Z85: Port = In.bool(
	"Z85",
	false,
	"Whether to write Z85 text, about 6% shorter than base64, instead of base64.",
	{ label = "Z85" }
)
local ERROR: Port = Out.str("Error", "", "Why the run failed, or empty.")
local BUSY: Port = Out.bool(
	"Busy",
	false,
	"Whether the last pulse's run is still working; Exec Out fires when it ends."
)

local gates: { Gate } = {
	{
		id = "compress_text",
		name = "Compress Text",
		icon = "compress",
		exec = true,
		summary = "Compresses Input with DEFLATE and writes it as "
			.. "base64 or Z85 text that Decompress Text reads back.",
		tags = "compress deflate zlib zip shrink base64 z85 text",
		ports = {
			In.str("Input", "", "The text to compress."),
			LEVEL,
			Z85,
			Out.str(
				"Output",
				"",
				"Input as zlib data in base64 or Z85 text, at most 32,768 bytes."
			),
			Out.num(
				"Ratio",
				0,
				"Output length divided by Input length; "
					.. "below 1 means Output is shorter. 0 for empty Input."
			),
			ERROR,
			BUSY,
		},
	},
	{
		id = "decompress_text",
		name = "Decompress Text",
		icon = "expand",
		exec = true,
		summary = "Turns text from Compress Text, or base64 or Z85 "
			.. "of zlib or gzip data, back into the original text.",
		tags = "decompress inflate unzip zlib gzip expand base64 z85 text",
		ports = {
			In.str("Input", "", "Text written by Compress Text."),
			Out.str("Output", "", "The original text, at most 32,768 bytes."),
			ERROR,
			BUSY,
		},
	},
	{
		id = "pack_array",
		name = "Pack Array",
		icon = "box-archive",
		exec = true,
		summary = "Packs every element of an Array Var into one text with MessagePack and DEFLATE.",
		tags = "pack array save serialize msgpack compress base64 list",
		ports = {
			In.array("Array", "The Array Var Ref to pack.", { readOnly = true }),
			LEVEL,
			Z85,
			Out.str(
				"Text",
				"",
				"The elements as base64 or Z85 text, at most 32,768 bytes; "
					.. "Unpack Array reads it back."
			),
			Out.int("Count", 0, "How many elements were packed."),
			ERROR,
			BUSY,
		},
	},
	{
		id = "unpack_array",
		name = "Unpack Array",
		icon = "box-open",
		exec = true,
		summary = "Reads text from Pack Array and fills an Array Var with the elements it holds.",
		tags = "unpack array load deserialize msgpack decompress list",
		ports = {
			In.str("Text", "", "Text written by Pack Array."),
			In.array("Array", "The Array Var Ref to fill. Its old elements are replaced."),
			Out.int("Count", 0, "How many elements were unpacked."),
			ERROR,
			BUSY,
		},
	},
	{
		id = "pack_map",
		name = "Pack Map",
		icon = "boxes-packing",
		exec = true,
		summary = "Packs every key and value of a Map Var "
			.. "into one text with MessagePack and DEFLATE.",
		tags = "pack map save serialize msgpack compress base64 dictionary",
		ports = {
			In.map("Map", "The Map Var Ref to pack.", { readOnly = true }),
			LEVEL,
			Z85,
			Out.str(
				"Text",
				"",
				"The entries as base64 or Z85 text, at most 32,768 bytes; Unpack Map reads it back."
			),
			Out.int("Count", 0, "How many entries were packed."),
			ERROR,
			BUSY,
		},
	},
	{
		id = "unpack_map",
		name = "Unpack Map",
		icon = "boxes-stacked",
		exec = true,
		summary = "Reads text from Pack Map and fills a Map Var with the keys and values it holds.",
		tags = "unpack map load deserialize msgpack decompress dictionary",
		ports = {
			In.str("Text", "", "Text written by Pack Map."),
			In.map("Map", "The Map Var Ref to fill. Its old entries are replaced."),
			Out.int("Count", 0, "How many entries were unpacked."),
			ERROR,
			BUSY,
		},
	},
}

return gates
