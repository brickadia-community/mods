--!strict
-- Every Canvas gate, as plain data in lib_helpers' gate spec format. define.luau turns each
-- entry into a component and a gate brick; server/gates.luau runs the call for each id.
-- Each gate also gets Exec and Canvas input, and the Exec Out and Failed outputs, which
-- the ports lists leave out.
--
-- Each port is an In.* or Out.* call from lib_helpers' define/spec module. Vector ports use
-- X and Y, color ports take a linear Color, and justification ports take the game's Left,
-- Center, or Right.

local Spec = require("@lib_helpers/define/spec")
local In, Out = Spec.In, Spec.Out

export type Port = Spec.Port

export type Gate = {
	id: string,
	name: string,
	category: string,
	icon: string,
	summary: string,
	tags: string,
	ports: { Port },
}

local POSITION_TIP = "Top-left corner in pixels from the canvas's top-left. Z is ignored."
local CENTER_TIP = "Center in pixels from the canvas's top-left. Z is ignored."
local SIZE_TIP = "Width and height in pixels. 0 or less draws nothing. Z is ignored."
local CORNER_TIP = "In pixels. 0 makes square corners."

local function pos(name: string?, tip: string?): Port
	return In.vector(name or "Position", { x = 0, y = 0, z = 0 }, tip or POSITION_TIP)
end
local function size(): Port
	return In.vector("Size", { x = 8, y = 8, z = 0 }, SIZE_TIP)
end
local function center(): Port
	return In.vector("Center", { x = 8, y = 8, z = 0 }, CENTER_TIP)
end

local CANVAS = "Canvas"
local STYLES = "Canvas - Styles"
local SHAPES = "Canvas - Shapes"
local TRANSFORMS = "Canvas - Transforms"
local PATHS = "Canvas - Paths"
local TEXT = "Canvas - Text"

local gates: { Gate } = {
	-- Canvas
	{
		id = "clear_canvas",
		name = "Clear Canvas",
		category = CANVAS,
		icon = "eraser",
		summary = "Fills the whole canvas with the display's Background color. "
			.. "Does not change the fill color or transform.",
		tags = "clear erase wipe reset blank background",
		ports = {},
	},
	{
		id = "present_canvas",
		name = "Present Canvas",
		category = CANVAS,
		icon = "display",
		summary = "Shows everything drawn since the last present. "
			.. "Only needed when the display's Auto Present setting is off.",
		tags = "present show update refresh flush swap frame render",
		ports = {},
	},
	{
		id = "get_canvas_size",
		name = "Get Canvas Size",
		category = CANVAS,
		icon = "ruler-combined",
		summary = "Outputs the canvas size in pixels. "
			.. "Ready is false until the display has been built.",
		tags = "size width height dimensions resolution info",
		ports = {
			Out.int("Width", 0, "Canvas width in pixels."),
			Out.int("Height", 0, "Canvas height in pixels."),
			Out.bool("Ready", false, "Whether the display has been built and shows the picture."),
		},
	},
	{
		id = "get_pixel_color",
		name = "Get Pixel Color",
		category = CANVAS,
		icon = "eye-dropper",
		summary = "Outputs the color of one pixel of the "
			.. "canvas as drawn so far, as a linear color.",
		tags = "pixel read sample color pick eyedropper",
		ports = {
			pos(nil, "Pixel in pixels from the canvas's top-left. Z is ignored."),
			Out.color(
				"Color",
				{ r = 0, g = 0, b = 0, a = 1 },
				"Linear color of the pixel. Failed is true when Position is off the canvas."
			),
		},
	},
	{
		id = "canvas_world_to_screen",
		name = "Canvas World to Screen",
		category = CANVAS,
		icon = "crosshairs",
		summary = "Outputs where a ray in the world meets the display's picture, "
			.. "in pixels from the canvas's top-left corner.",
		tags = "world screen ray aim cursor point look click hit",
		ports = {
			In.vector("Origin", { x = 0, y = 0, z = 0 }, "Where the ray starts, in world space."),
			In.vector(
				"Direction",
				{ x = 1, y = 0, z = 0 },
				"Which way the ray points, in world space. Only what lies ahead of Origin counts."
			),
			Out.num(
				"X",
				0,
				"Where the ray meets the picture, in pixels from the left edge. Not rounded."
			),
			Out.num(
				"Y",
				0,
				"Where the ray meets the picture, in pixels from the top edge. Not rounded."
			),
			Out.bool(
				"Hit",
				false,
				"Whether the ray meets the picture from the front. False when it misses, "
					.. "points away, or the display isn't built."
			),
		},
	},
	{
		id = "save_drawing_state",
		name = "Save Drawing State",
		category = CANVAS,
		icon = "layer-group",
		summary = "Stores the current colors, line settings, font, "
			.. "transform and clip. Restore Drawing State brings them back.",
		tags = "save push state style stack",
		ports = {},
	},
	{
		id = "restore_drawing_state",
		name = "Restore Drawing State",
		category = CANVAS,
		icon = "undo",
		summary = "Brings back the drawing state stored by the last "
			.. "Save Drawing State. Does nothing when none is stored.",
		tags = "restore pop state style stack undo",
		ports = {},
	},
	{
		id = "reset_drawing_state",
		name = "Reset Drawing State",
		category = CANVAS,
		icon = "arrows-rotate",
		summary = "Sets every color, line setting, the font, "
			.. "transform and clip back to their defaults.",
		tags = "reset defaults state style clear",
		ports = {},
	},
	{
		id = "set_clip_rectangle",
		name = "Set Clip Rectangle",
		category = CANVAS,
		icon = "crop",
		summary = "Limits later drawing to a rectangle, "
			.. "inside any earlier clip. Reset Clip removes it.",
		tags = "clip mask crop limit scissor region",
		ports = { pos(), size() },
	},
	{
		id = "reset_clip",
		name = "Reset Clip",
		category = CANVAS,
		icon = "crop-simple",
		summary = "Removes the clip rectangle, so drawing reaches the whole canvas again.",
		tags = "clip unclip mask crop reset",
		ports = {},
	},

	-- Styles
	{
		id = "set_fill_color",
		name = "Set Fill Color",
		category = STYLES,
		icon = "fill-drip",
		summary = "Sets the color later shapes, paths and text fill with. "
			.. "Alpha 0 makes fills invisible.",
		tags = "fill color paint brush style rgb",
		ports = { In.color("Color", { r = 1, g = 1, b = 1, a = 1 }, "Linear fill color.") },
	},
	{
		id = "set_outline_color",
		name = "Set Outline Color",
		category = STYLES,
		icon = "pen",
		summary = "Sets the color later outlines and lines draw with.",
		tags = "stroke outline line color border style",
		ports = { In.color("Color", { r = 1, g = 1, b = 1, a = 1 }, "Linear outline color.") },
	},
	{
		id = "set_line_width",
		name = "Set Line Width",
		category = STYLES,
		icon = "grip-lines",
		summary = "Sets how thick later outlines and lines are, in pixels.",
		tags = "stroke width thickness weight line size",
		ports = {
			In.num(
				"Width",
				1,
				"Line thickness in pixels, up to 1024. 0 or less keeps the current width.",
				{ uiMin = 0, uiMax = 16 }
			),
		},
	},
	{
		id = "set_line_ends",
		name = "Set Line Ends",
		category = STYLES,
		icon = "bezier-curve",
		summary = "Sets how later lines end and how outline corners join.",
		tags = "cap join miter round square bevel butt stroke",
		ports = {
			In.int(
				"Cap",
				0,
				"0 Butt ends at the point; 1 Round and 2 Square reach past it by half the width.",
				{ min = 0, max = 2 }
			),
			In.int("Join", 0, "0 Miter, 1 Round or 2 Bevel.", { min = 0, max = 2 }),
			In.num(
				"MiterLimit",
				10,
				"How far a sharp Miter corner may reach, in line "
					.. "widths, before it is cut off like Bevel.",
				{ min = 1, uiMax = 20 }
			),
		},
	},
	{
		id = "set_opacity",
		name = "Set Opacity",
		category = STYLES,
		icon = "circle-half-stroke",
		summary = "Sets how opaque later drawing is, from 0 (invisible) to 1.",
		tags = "alpha opacity transparency fade global",
		ports = {
			In.num(
				"Opacity",
				1,
				"0 to 1. Multiplies the alpha of every color.",
				{ min = 0, max = 1 }
			),
		},
	},
	{
		id = "set_blend_mode",
		name = "Set Blend Mode",
		category = STYLES,
		icon = "layer-group",
		summary = "Sets how later drawing mixes with what is already on the canvas.",
		tags = "blend composite mode add multiply replace normal",
		ports = {
			In.int(
				"Mode",
				0,
				"0 Normal draws over, 1 Replace overwrites, 2 Add brightens, 3 Multiply darkens.",
				{ min = 0, max = 3 }
			),
		},
	},
	{
		id = "set_shadow",
		name = "Set Shadow",
		category = STYLES,
		icon = "clone",
		summary = "Draws a shadow under later shapes, lines and text. "
			.. "A Shadow Color with alpha 0 turns shadows off.",
		tags = "shadow drop glow blur offset",
		ports = {
			In.color(
				"ShadowColor",
				{ r = 0, g = 0, b = 0, a = 0.5 },
				"Linear shadow color. Alpha 0 turns shadows off."
			),
			In.vector(
				"ShadowOffset",
				{ x = 1, y = 1, z = 0 },
				"How far the shadow sits from the shape, in pixels. Z is ignored."
			),
			In.num(
				"Blur",
				0,
				"Shadow softness in pixels, 0 to 8. 0 is a hard shadow.",
				{ min = 0, max = 8 }
			),
		},
	},

	-- Shapes
	{
		id = "fill_rectangle",
		name = "Fill Rectangle",
		category = SHAPES,
		icon = "square",
		summary = "Fills a rectangle with the fill color. Position is its "
			.. "top-left corner and Size its width and height, in pixels.",
		tags = "rect rectangle box square fill solid shape",
		ports = { pos(), size() },
	},
	{
		id = "outline_rectangle",
		name = "Outline Rectangle",
		category = SHAPES,
		icon = "square-full",
		summary = "Draws a rectangle's outline in the outline color, inside its edges.",
		tags = "rect rectangle box border stroke outline frame",
		ports = { pos(), size() },
	},
	{
		id = "clear_rectangle",
		name = "Clear Rectangle",
		category = SHAPES,
		icon = "eraser",
		summary = "Fills a rectangle with the display's Background color.",
		tags = "clear erase rect rectangle wipe hole",
		ports = { pos(), size() },
	},
	{
		id = "fill_circle",
		name = "Fill Circle",
		category = SHAPES,
		icon = "circle",
		summary = "Fills a circle with the fill color. Radius is in pixels.",
		tags = "circle disc dot round fill ball",
		ports = {
			center(),
			In.num("Radius", 4, "In pixels. 0 or less draws nothing.", { uiMin = 0, uiMax = 64 }),
		},
	},
	{
		id = "outline_circle",
		name = "Outline Circle",
		category = SHAPES,
		icon = "circle-dot",
		summary = "Draws a circle's outline in the outline color.",
		tags = "circle ring round stroke outline",
		ports = {
			center(),
			In.num("Radius", 4, "In pixels. 0 or less draws nothing.", { uiMin = 0, uiMax = 64 }),
		},
	},
	{
		id = "fill_ellipse",
		name = "Fill Ellipse",
		category = SHAPES,
		icon = "circle",
		summary = "Fills an ellipse with the fill color. "
			.. "Radius sets its half width and half height.",
		tags = "ellipse oval fill round shape",
		ports = {
			center(),
			In.vector(
				"Radius",
				{ x = 6, y = 4, z = 0 },
				"Half width and half height in pixels. Z is ignored."
			),
		},
	},
	{
		id = "outline_ellipse",
		name = "Outline Ellipse",
		category = SHAPES,
		icon = "circle-dot",
		summary = "Draws an ellipse's outline in the outline color.",
		tags = "ellipse oval ring stroke outline",
		ports = {
			center(),
			In.vector(
				"Radius",
				{ x = 6, y = 4, z = 0 },
				"Half width and half height in pixels. Z is ignored."
			),
		},
	},
	{
		id = "fill_rounded_rectangle",
		name = "Fill Rounded Rectangle",
		category = SHAPES,
		icon = "square",
		summary = "Fills a rectangle with rounded corners. "
			.. "Corner Radius larger than half a side shrinks to fit.",
		tags = "round rounded rect rectangle pill button fill",
		ports = { pos(), size(), In.num("CornerRadius", 2, CORNER_TIP, { min = 0, uiMax = 32 }) },
	},
	{
		id = "outline_rounded_rectangle",
		name = "Outline Rounded Rectangle",
		category = SHAPES,
		icon = "square-full",
		summary = "Draws the outline of a rectangle with rounded corners.",
		tags = "round rounded rect rectangle pill border stroke",
		ports = { pos(), size(), In.num("CornerRadius", 2, CORNER_TIP, { min = 0, uiMax = 32 }) },
	},
	{
		id = "fill_triangle",
		name = "Fill Triangle",
		category = SHAPES,
		icon = "draw-polygon",
		summary = "Fills the triangle between three points with the fill color.",
		tags = "triangle polygon fill shape arrow",
		ports = {
			In.vector("PointA", { x = 0, y = 8, z = 0 }, "First corner in pixels. Z is ignored."),
			In.vector("PointB", { x = 4, y = 0, z = 0 }, "Second corner in pixels. Z is ignored."),
			In.vector("PointC", { x = 8, y = 8, z = 0 }, "Third corner in pixels. Z is ignored."),
		},
	},
	{
		id = "draw_line",
		name = "Draw Line",
		category = SHAPES,
		icon = "slash",
		summary = "Draws a straight line in the outline color, Line Width pixels thick.",
		tags = "line segment stroke draw straight connect",
		ports = {
			pos("Start", "Where the line starts, in pixels. Z is ignored."),
			In.vector(
				"End",
				{ x = 8, y = 8, z = 0 },
				"Where the line ends, in pixels. Z is ignored."
			),
		},
	},
	{
		id = "set_pixel",
		name = "Set Pixel",
		category = SHAPES,
		icon = "square-full",
		summary = "Fills one pixel with the fill color.",
		tags = "pixel point dot plot set",
		ports = { pos(nil, "Pixel in pixels from the canvas's top-left. Z is ignored.") },
	},

	-- Transforms
	{
		id = "move_origin",
		name = "Move Origin",
		category = TRANSFORMS,
		icon = "up-down-left-right",
		summary = "Shifts where later drawing lands by Offset pixels. "
			.. "Combines with earlier moves, rotations and scales until Reset Transform.",
		tags = "translate offset shift move transform origin",
		ports = {
			In.vector(
				"Offset",
				{ x = 0, y = 0, z = 0 },
				"How far to shift, in pixels. Z is ignored."
			),
		},
	},
	{
		id = "rotate_drawing",
		name = "Rotate Drawing",
		category = TRANSFORMS,
		icon = "rotate-right",
		summary = "Turns later drawing around the origin by Angle degrees, clockwise.",
		tags = "rotate turn spin angle transform",
		ports = {
			In.num(
				"Angle",
				0,
				"Clockwise turn in degrees.",
				{ unit = "Degrees", uiMin = -180, uiMax = 180 }
			),
		},
	},
	{
		id = "scale_drawing",
		name = "Scale Drawing",
		category = TRANSFORMS,
		icon = "expand",
		summary = "Stretches later drawing from the origin. "
			.. "A Scale of 2 doubles sizes, -1 mirrors.",
		tags = "scale zoom stretch mirror flip size transform",
		ports = {
			In.vector(
				"Scale",
				{ x = 1, y = 1, z = 1 },
				"Horizontal and vertical stretch. Z is ignored."
			),
		},
	},
	{
		id = "set_transform",
		name = "Set Transform",
		category = TRANSFORMS,
		icon = "arrows-up-down-left-right",
		summary = "Replaces the transform with a 2D matrix, as in a canvas setTransform call.",
		tags = "transform matrix affine skew shear set",
		ports = {
			In.num("A", 1, "Horizontal scale."),
			In.num("B", 0, "Vertical skew."),
			In.num("C", 0, "Horizontal skew."),
			In.num("D", 1, "Vertical scale."),
			In.num("E", 0, "Horizontal move in pixels."),
			In.num("F", 0, "Vertical move in pixels."),
		},
	},
	{
		id = "reset_transform",
		name = "Reset Transform",
		category = TRANSFORMS,
		icon = "crosshairs",
		summary = "Removes every move, rotation and scale, "
			.. "so later drawing lands where its coordinates say.",
		tags = "reset identity transform origin clear",
		ports = {},
	},

	-- Paths
	{
		id = "start_path",
		name = "Start Path",
		category = PATHS,
		icon = "bezier-curve",
		summary = "Discards the current path and starts a new one at Position. "
			.. "Add points with Line To, then Fill Path or Outline Path.",
		tags = "begin path new move polygon shape",
		ports = { pos(nil, "First point in pixels. Z is ignored.") },
	},
	{
		id = "line_to",
		name = "Line To",
		category = PATHS,
		icon = "route",
		summary = "Adds a straight line from the path's last point to Position.",
		tags = "line path segment polygon point add",
		ports = { pos(nil, "Next point in pixels. Z is ignored.") },
	},
	{
		id = "curve_to",
		name = "Curve To",
		category = PATHS,
		icon = "bezier-curve",
		summary = "Adds a curve to Position that bends toward Control.",
		tags = "quadratic curve path bend smooth",
		ports = {
			In.vector(
				"Control",
				{ x = 4, y = 0, z = 0 },
				"The point the curve bends toward, in pixels. Z is ignored."
			),
			pos(nil, "Where the curve ends, in pixels. Z is ignored."),
		},
	},
	{
		id = "bezier_curve_to",
		name = "Bezier Curve To",
		category = PATHS,
		icon = "bezier-curve",
		summary = "Adds a curve to Position shaped by two control points.",
		tags = "bezier cubic curve path smooth spline",
		ports = {
			In.vector(
				"ControlA",
				{ x = 2, y = 0, z = 0 },
				"Shapes the start of the curve, in pixels. Z is ignored."
			),
			In.vector(
				"ControlB",
				{ x = 6, y = 0, z = 0 },
				"Shapes the end of the curve, in pixels. Z is ignored."
			),
			pos(nil, "Where the curve ends, in pixels. Z is ignored."),
		},
	},
	{
		id = "add_arc",
		name = "Add Arc",
		category = PATHS,
		icon = "circle-half-stroke",
		summary = "Adds part of a circle to the path, from Start Angle to End Angle in degrees.",
		tags = "arc circle pie slice path angle",
		ports = {
			center(),
			In.num("Radius", 4, "In pixels.", { min = 0, uiMax = 64 }),
			In.num("StartAngle", 0, "In degrees, clockwise from the right.", { unit = "Degrees" }),
			In.num("EndAngle", 360, "In degrees, clockwise from the right.", { unit = "Degrees" }),
			In.bool(
				"Counterclockwise",
				false,
				"Whether the arc runs counterclockwise from Start Angle to End Angle."
			),
		},
	},
	{
		id = "arc_to",
		name = "Arc To",
		category = PATHS,
		icon = "bezier-curve",
		summary = "Rounds the corner at Corner on the way to Position with a Radius-pixel arc.",
		tags = "arc corner round fillet path",
		ports = {
			In.vector(
				"Corner",
				{ x = 8, y = 0, z = 0 },
				"The corner to round, in pixels. Z is ignored."
			),
			pos(nil, "The point past the corner the line heads for, in pixels. Z is ignored."),
			In.num("Radius", 2, "In pixels.", { min = 0, uiMax = 32 }),
		},
	},
	{
		id = "add_rectangle",
		name = "Add Rectangle",
		category = PATHS,
		icon = "square",
		summary = "Adds a closed rectangle to the path, "
			.. "with rounded corners when Corner Radius is above 0.",
		tags = "rect rectangle path round shape",
		ports = { pos(), size(), In.num("CornerRadius", 0, CORNER_TIP, { min = 0, uiMax = 32 }) },
	},
	{
		id = "close_path",
		name = "Close Path",
		category = PATHS,
		icon = "draw-polygon",
		summary = "Joins the path's last point back to where it started.",
		tags = "close path end join polygon",
		ports = {},
	},
	{
		id = "fill_path",
		name = "Fill Path",
		category = PATHS,
		icon = "fill",
		summary = "Fills the path with the fill color. "
			.. "The path stays, so Outline Path can draw it too.",
		tags = "fill path polygon shape solid",
		ports = { In.bool("EvenOdd", false, "Whether overlapping parts of the path leave holes.") },
	},
	{
		id = "outline_path",
		name = "Outline Path",
		category = PATHS,
		icon = "pen-nib",
		summary = "Draws the path's lines in the outline color, Line Width pixels thick.",
		tags = "stroke outline path line border",
		ports = {},
	},

	-- Text
	{
		id = "set_font",
		name = "Set Font",
		category = TEXT,
		icon = "font",
		summary = "Sets the pixel font later text uses. Font Size is the glyph "
			.. "height in pixels, rounded to a whole multiple of the font.",
		tags = "font size text type face pixel",
		ports = {
			In.int(
				"Font",
				1,
				"0 Tiny (5 pixels tall) or 1 Normal (7 pixels tall).",
				{ min = 0, max = 1 }
			),
			In.num(
				"FontSize",
				0,
				"Glyph height in pixels. 0 uses the font's own height.",
				{ min = 0, uiMax = 64 }
			),
		},
	},
	{
		id = "draw_text",
		name = "Draw Text",
		category = TEXT,
		icon = "font",
		summary = "Draws a line of text in the fill color. "
			.. "Width outputs how many pixels wide it was.",
		tags = "text label write print string type",
		ports = {
			In.str(
				"Text",
				"Text",
				"One line of text. Characters the font lacks draw as a question mark."
			),
			pos(nil, "Where the text starts, in pixels from the canvas's top-left. Z is ignored."),
			In.justification(
				"Justification",
				"Left",
				"Left puts Position at the text's left edge, "
					.. "Center at its middle and Right at its right edge."
			),
			Out.int("Width", 0, "How many pixels wide the text was, before the transform."),
		},
	},
	{
		id = "measure_text",
		name = "Measure Text",
		category = TEXT,
		icon = "text-width",
		summary = "Outputs how many pixels wide and tall text "
			.. "would be in the current font, without drawing it.",
		tags = "measure text width height size fit",
		ports = {
			In.str("Text", "Text", "One line of text."),
			Out.int("Width", 0, "Width in pixels."),
			Out.int("Height", 0, "Height in pixels."),
		},
	},
}

return gates
