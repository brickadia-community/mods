--!strict

local function text(key: string, source: string)
	return NSLOCTEXT("lib_canvas", key, source)
end

local MICRO = "base:bricks/procedural/default_micro_brick"
local CATEGORY = text("category_canvas", "Canvas")
local SEARCH_TAGS = text("display_tags", "canvas screen display monitor draw pixels picture")

Content.Component.Define("lib_canvas:display", {
	displayName = text("display", "Canvas Display"),
	summary = text(
		"display_summary",
		"Shows a picture drawn by Canvas gates or Lua. Resize the brick to set its size; "
			.. "the picture fills the face it points at. Text Mode draws with text and can "
			.. "be shown to one player or team; Brick Mode builds the picture from bricks."
	),
	category = CATEGORY,
	searchTags = SEARCH_TAGS,
	icon = "Component_TextDisplay",
	fields = {
		{
			name = "TextMode",
			type = "boolean",
			default = true,
			displayName = text("text_mode", "Text Mode"),
			tooltip = text(
				"text_mode_tip",
				"Whether pixels are drawn as text, which needs few bricks and "
					.. "works with Viewer. Off: the picture is built from bricks."
			),
		},
		{
			name = "Width",
			type = "integer",
			default = 64,
			min = 1,
			max = 256,
			restrictedMax = 128,
			displayName = text("width", "Width"),
			tooltip = text("width_tip", "Pixels across."),
		},
		{
			name = "Height",
			type = "integer",
			default = 36,
			min = 1,
			max = 256,
			restrictedMax = 128,
			displayName = text("height", "Height"),
			tooltip = text("height_tip", "Pixels down."),
		},
		{
			name = "Background",
			type = "ByteColor",
			default = "#101828",
			displayName = text("background", "Background"),
			tooltip = text("background_tip", "The color Clear fills the display with."),
		},
		{
			name = "Flip",
			type = "boolean",
			default = false,
			displayName = text("flip", "Flip Side"),
			tooltip = text(
				"flip_tip",
				"Whether the picture goes on the other side of the brick. "
					.. "It always goes on the brick's thinnest side."
			),
		},
		{
			name = "Viewer",
			type = "Object",
			wire = "input",
			saved = false,
			displayName = text("viewer", "Viewer"),
			tooltip = text(
				"viewer_tip",
				"Text Mode only: a player, team or character that "
					.. "sees the picture. Empty shows it to everyone."
			),
		},
		{
			name = "GlyphFont",
			type = "Font",
			displayName = text("glyph_font", "Glyph Font"),
			tooltip = text(
				"glyph_font_tip",
				"Text Mode only: the monospace font the pixels "
					.. "are drawn with. Empty uses MonaspaceArgon."
			),
			visibleCondition = "TextMode",
		},
		{
			name = "MergeBricks",
			type = "boolean",
			default = true,
			displayName = text("merge_bricks", "Merge Bricks"),
			tooltip = text(
				"merge_bricks_tip",
				"Brick Mode only: whether areas of one color become one larger brick. "
					.. "Turn off for video and noise, which then only recolor."
			),
			visibleCondition = "!TextMode",
		},
		{
			name = "TransparentBackground",
			type = "boolean",
			default = false,
			displayName = text("transparent_background", "Transparent Background"),
			tooltip = text(
				"transparent_background_tip",
				"Brick Mode only: whether background pixels "
					.. "get no brick, so only the drawing shows."
			),
			visibleCondition = "!TextMode",
		},
		{
			name = "TextMaterial",
			type = "TextMaterial",
			default = "Unlit",
			displayName = text("text_material", "Text Material"),
			visibleCondition = "TextMode",
		},
		{
			name = "AutoPresent",
			type = "boolean",
			default = true,
			displayName = text("auto_present", "Auto Present"),
			tooltip = text(
				"auto_present_tip",
				"Whether each finished frame shows as soon as it is drawn. "
					.. "Off: the display changes only when Present runs."
			),
		},
		{
			name = "Present",
			type = "exec",
			wire = "input",
			displayName = text("present", "Present"),
			tooltip = text("present_tip", "Shows everything drawn since the last present."),
		},
		{
			name = "Rebuild",
			type = "exec",
			wire = "input",
			displayName = text("rebuild", "Rebuild"),
			tooltip = text("rebuild_tip", "Places the display's pixel or text bricks again."),
		},
		{
			name = "Ready",
			type = "boolean",
			default = false,
			wire = "output",
			saved = false,
			displayName = text("ready", "Ready"),
		},
		{
			name = "Blocked",
			type = "boolean",
			default = false,
			wire = "output",
			saved = false,
			displayName = text("blocked", "Blocked"),
		},
		{
			name = "PixelWidth",
			type = "integer",
			default = 0,
			wire = "output",
			saved = false,
			displayName = text("pixel_width", "Pixel Width"),
			tooltip = text(
				"pixel_width_tip",
				"How many pixels wide the picture is, the same as Width, once the display is "
					.. "laid out. 0 while the brick is too small or the display is blocked."
			),
		},
		{
			name = "PixelHeight",
			type = "integer",
			default = 0,
			wire = "output",
			saved = false,
			displayName = text("pixel_height", "Pixel Height"),
			tooltip = text(
				"pixel_height_tip",
				"How many pixels tall the picture is, the same as Height, once the display "
					.. "is laid out. 0 while the brick is too small or the display is blocked."
			),
		},
		{
			name = "BrickCount",
			type = "integer",
			default = 0,
			wire = "output",
			saved = false,
			displayName = text("brick_count", "Brick Count"),
		},
		{
			name = "Errors",
			type = "integer",
			default = 0,
			wire = "output",
			saved = false,
			displayName = text("errors", "Errors"),
			tooltip = text(
				"errors_tip",
				"Drawing commands that failed since the display was built."
			),
		},
		{
			name = "LastError",
			type = "string",
			default = "",
			saved = false,
			editable = false,
			displayName = text("last_error", "Last Error"),
			tooltip = text("last_error_tip", "The most recent failed command, and why it failed."),
		},
		{
			name = "Canvas",
			type = "Component",
			wire = "output",
			saved = false,
			displayName = text("canvas", "Canvas"),
			tooltip = text(
				"canvas_tip",
				"Plugs into the Canvas input of Canvas gates, which draw on this display."
			),
		},
		{
			name = "Commands",
			type = "string",
			default = "",
			saved = false,
			visible = false,
			editable = false,
		},
		{
			name = "Epoch",
			type = "integer",
			default = 0,
			saved = false,
			visible = false,
			editable = false,
		},
	},
})

Content.Component.Define("lib_canvas:pixel_tag", {
	displayName = text("pixel_tag", "Canvas Pixel"),
	-- placed by the mod, not by players
	playerSpawnable = false,
	fields = {},
})

Content.Component.Define("lib_canvas:carrier_tag", {
	displayName = text("carrier_tag", "Canvas Text Tile"),
	-- placed by the mod, not by players
	playerSpawnable = false,
	fields = {},
})

-- The brick that Canvas.Create places. The catalog lists a brick derived from the micro brick as
-- the micro brick's sizes, so players get the Canvas Display prefab instead.
Content.BrickAsset.Derive(MICRO, "lib_canvas:display_brick", {
	hideFromCatalog = true,
	displayName = text("display_brick", "Canvas Display"),
	category = CATEGORY,
	summary = text(
		"display_brick_summary",
		"A screen for Canvas gates and Lua. Resize it to set the screen's size."
	),
	searchTags = SEARCH_TAGS,
	defaultEditorSize = { x = 128, y = 2, z = 72 },
	components = { "lib_canvas:display" },
})

Content.Prefab.Define("lib_canvas:prefabs/display", {
	file = "assets/prefabs/display.brz",
	displayName = text("prefab_display", "Canvas Display"),
	section = CATEGORY,
})

-- A brick derived from the micro brick adds two more micro bricks to the catalog, one for each
-- of its sizes, under the micro brick's own names. hideFromCatalog doesn't hide those, only
-- unplaceable does, so every brick the mod no longer places is unplaceable.

-- Keepers and carriers are only in older saves. A world load leaves them out, and each
-- display builds its picture again.
Content.BrickAsset.Derive(MICRO, "lib_canvas:keeper", {
	hideFromCatalog = true,
	unplaceable = true,
	components = { "TextDisplay" },
})

Content.BrickAsset.Derive(MICRO, "lib_canvas:carrier", {
	hideFromCatalog = true,
	unplaceable = true,
	components = { "TextDisplay", "lib_canvas:carrier_tag" },
})

-- The bricks a display builds its picture from; one with a Text Display shows a tile of
-- text. They load with the world, and server/display.luau deletes the loaded ones. The tag
-- has to be the brick's own: a load drops it from any other brick.
Content.BrickAsset.Derive(MICRO, "lib_canvas:pixel", {
	hideFromCatalog = true,
	components = { "lib_canvas:pixel_tag" },
})

------------------------------------------------------------------------------
-- Canvas gates, from gate_specs.luau, defined by lib_helpers' gate definer. Every gate is
-- an exec gate with a Canvas input after Exec.

local Gates = require("@lib_helpers/define/gates")

Gates.define("lib_canvas", require("./gate_specs"), {
	exec = true,
	leading = {
		{
			name = "Canvas",
			type = "Component",
			wire = "input",
			displayName = text("gate_canvas", "Canvas"),
			tooltip = text(
				"gate_canvas_tip",
				"The Canvas output of the Canvas Display to draw on."
			),
		},
	},
})

-- the Canvas Limits rule, which hosts add in Edit Game
require("@lib_helpers/define/rules").define("lib_canvas", "limits", require("./limits_rule"))
