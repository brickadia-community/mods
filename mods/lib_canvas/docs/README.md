# Pixel Canvas Library

Share code: `k91-f19-71r`.
View [In-Game](steam://run/2199420//?galleryMod=k91-f19-71r) or in the [Gallery](https://brickadia.com/gallery/k91-f19-71r).

A resizable display component, the **Canvas Display**, that shows a picture drawn by logic gates
or by Lua. Drawing works like a web page's Canvas 2D context: set a fill color, fill rectangles,
circles, paths, and text, move and rotate the origin, and clip. The display shows the picture
either as text (a few Text Display tiles of colored blocks, which can be shown to one player
or team) or as bricks. Other mods draw on it through the Lua API lib_canvas hands to the
mods that depend on it.

## Quick start

With logic gates:

1. Search the catalog for "canvas", place the **Canvas Display** prefab, and resize its brick.
   The picture fills one of the brick's two largest faces.
2. Place a **Clear Canvas**, a **Set Fill Color**, and a **Fill Circle** gate. Wire the
   display's **Canvas** output into the **Canvas** input of all three.
3. Chain them: Clear Canvas **Exec Out** into Set Fill Color **Exec**, and Set Fill Color
   **Exec Out** into Fill Circle **Exec**.
4. Pulse Clear Canvas's **Exec** (a button works). A white circle of radius 4 appears near
   the top-left corner. Change the gates' inputs and pulse again.

From another mod's Lua, with `lib_canvas` in your `bundle.json` dependencies
(`"type": "Required", "order": "After"`; see
[Use other mods](https://mods.brickadia.dev/modding/dependencies.html)):

```luau
local Canvas = require("@lib_canvas/server/api")

local d = assert(Canvas.attach(displayBrick, "my_mod"))
d:clear()
d.fillStyle = "#f5cd46"
d:fillCircle(32, 18, 10)
d.font = "Normal"
d:fillText("Hello", 2, 2)
```

- [Lua API](api.md): the API for other mods, the handle inside this mod, and the
  command format.
- [Drawing](drawing.md): every drawing call and property, and how coordinates, colors,
  paths, and text behave.

## The Canvas Display

The display brick is resizable. Its picture goes on one of the brick's two largest faces,
centered, with square pixels as big as fit. The picture turns with the brick: rotate the
brick, or stand it on a wall, the floor, or the ceiling, and the picture stays on its front
face with its top toward the brick's top. **Flip Side** puts it on the back face instead,
the same way up. The display builds itself when placed and again when its size, place, or
settings change.

Settings:

| Setting | Type | Default | What it does |
|---|---|---|---|
| Text Mode | boolean | on | Whether pixels are drawn as text, which needs few bricks and works with Viewer. Off: the picture is built from bricks (Brick Mode). |
| Width | integer | 64 | Pixels across, 1 to 256 (players without unrestricted editing: up to 128). |
| Height | integer | 36 | Pixels down, 1 to 256 (128). |
| Background | ByteColor | `#101828` | The color Clear fills with. Changing it recolors pixels that had the old background. |
| Flip Side | boolean | off | Whether the picture goes on the other side of the brick. |
| Glyph Font | Font | empty | Text Mode only: the monospace font the pixels are drawn with. Empty uses MonaspaceArgon. |
| Text Material | TextMaterial | Unlit | Text Mode only. |
| Merge Bricks | boolean | on | Brick Mode only: whether areas of one color become one larger brick. Turn off for video and noise, which then only recolor. |
| Transparent Background | boolean | off | Brick Mode only: whether background pixels get no brick, so only the drawing shows. |
| Auto Present | boolean | on | Whether each finished frame shows as soon as it is drawn. Off: the display changes only when Present runs. |
| Last Error | string | | Read-only: the most recent failed command, and why it failed. |

Ports:

| Port | Type | | What it does |
|---|---|---|---|
| Viewer | Object | in | Text Mode only: a player, team, or character that sees the picture. Empty shows it to everyone. |
| Present | exec | in | Shows everything drawn since the last present. |
| Rebuild | exec | in | Places the display's pixel or text bricks again, at most once a second. |
| Ready | boolean | out | Whether the display is built and shows the picture. |
| Blocked | boolean | out | Whether bricks in front of the face keep it from building. It tries again every 2 seconds. |
| Pixel Width | integer | out | How many pixels wide the picture is (the same as Width) once the display is laid out; 0 while the brick is too small for it or the display is blocked. Not the size of a pixel in brick units. |
| Pixel Height | integer | out | The same for the height. |
| Brick Count | integer | out | How many pixel bricks (Brick Mode) or text tiles (Text Mode) the display uses. |
| Errors | integer | out | Drawing commands that failed since the display was built. |
| Canvas | Component | out | Plugs into the Canvas input of Canvas gates, which draw on this display. |

The pixel and text bricks it places look like the display brick: same material, opacity, and
collision. Players can't keep them changed: recolored or deleted ones are put back.

## Gates

Every Canvas gate has these four ports, left out of the tables below:

| Port | Type | | What it does |
|---|---|---|---|
| Exec | exec | in | Runs the gate's call. |
| Canvas | Component | in | The Canvas output of the Canvas Display to draw on. |
| Exec Out | exec | out | Fires after every run, whether the call worked or not. |
| Failed | boolean | out | True when the last run failed, false when it worked: it fails when Canvas isn't wired to a display, the display is blocked, too many gates are waiting for time, the call raised an error, or the gate reports a failure (named below). |

All gates on one display share one drawing state: a Set Fill Color on one gate colors what
the next Fill Rectangle draws, until something changes it. Lua and other mods each keep a
state of their own. Positions are in pixels from the canvas's top-left corner, with y going
down; vector inputs use X and Y and ignore Z. Colors are the game's linear colors.

### Canvas

| Gate | Port | Type | What it does |
|---|---|---|---|
| Clear Canvas | | | Fills the whole canvas with the display's Background color. Ignores the clip, and doesn't change the fill color or transform. |
| Present Canvas | | | Shows everything drawn since the last present. Only needed when the display's Auto Present is off. |
| Get Canvas Size | Width | integer out | Canvas width in pixels. |
| | Height | integer out | Canvas height in pixels. |
| | Ready | boolean out | Whether the display has been built and shows the picture. |
| Get Pixel Color | Position | Vector3 in | The pixel to read. Default 0, 0. |
| | Color | Color out | Linear color of the pixel as drawn so far (alpha 1). Failed is true when Position is off the canvas. |
| Canvas World to Screen | Origin | Vector3 in | Where a ray starts, in world space. |
| | Direction | Vector3 in | Which way the ray points, in world space. Only what lies ahead of Origin counts. Default 1, 0, 0. |
| | X | number out | Pixels from the canvas's left edge to where the ray meets the picture, not rounded. |
| | Y | number out | Pixels from the canvas's top edge to where the ray meets the picture, not rounded. |
| | Hit | boolean out | Whether the ray meets the picture from the front. False when it misses the picture (X and Y then say where it meets the picture's plane), points away from it, comes from behind, or the display isn't built (X and Y are then 0). |
| | | | Works on displays on moving and turned vehicles, and in both Text Mode and Brick Mode. |
| Save Drawing State | | | Stores the current colors, line settings, font, transform, and clip. Up to 64 can be stored. |
| Restore Drawing State | | | Brings back the state stored by the last Save Drawing State. Does nothing when none is stored. |
| Reset Drawing State | | | Sets every color, line setting, the font, transform, and clip back to their defaults, and empties the path. |
| Set Clip Rectangle | Position | Vector3 in | Top-left corner. Default 0, 0. |
| | Size | Vector3 in | Width and height. Default 8, 8. |
| | | | Limits later drawing to the rectangle, inside any earlier clip. |
| Reset Clip | | | Removes the clip, so drawing reaches the whole canvas again. |

### Canvas - Styles

| Gate | Port | Type | What it does |
|---|---|---|---|
| Set Fill Color | Color | Color in | The color later shapes, paths, and text fill with. Default white. Alpha 0 makes fills invisible. |
| Set Outline Color | Color | Color in | The color later outlines and lines draw with. Default white. |
| Set Line Width | Width | number in | Thickness of later outlines and lines, in pixels, up to 1024. Default 1. 0 or less leaves the width as it was. |
| Set Line Ends | Cap | integer in | 0 Butt ends at the point; 1 Round and 2 Square reach past it by half the width. Default 0. |
| | Join | integer in | How outline corners join: 0 Miter, 1 Round, 2 Bevel. Default 0. |
| | Miter Limit | number in | How far a sharp Miter corner may reach, in line widths, before it is cut off like Bevel. Default 10, at least 1. |
| Set Opacity | Opacity | number in | 0 (invisible) to 1. Multiplies the alpha of every later color. Default 1. |
| Set Blend Mode | Mode | integer in | How later drawing mixes with the canvas: 0 Normal draws over, 1 Replace overwrites, 2 Add brightens, 3 Multiply darkens. Default 0. |
| Set Shadow | Shadow Color | Color in | Linear shadow color. Default black at alpha 0.5. Alpha 0 turns shadows off. |
| | Shadow Offset | Vector3 in | How far the shadow sits from the shape, in pixels. Default 1, 1. |
| | Blur | number in | Shadow softness in pixels, 0 to 8. 0 is a hard shadow. Default 0. |
| | | | Draws a shadow under later shapes, lines, and text. |

### Canvas - Shapes

Rectangles take **Position** (top-left corner, default 0, 0) and **Size** (width and height,
default 8, 8; 0 or less draws nothing). Circles and ellipses take **Center** (default 8, 8).

| Gate | Port | Type | What it does |
|---|---|---|---|
| Fill Rectangle | Position, Size | Vector3 in | Fills a rectangle with the fill color. |
| Outline Rectangle | Position, Size | Vector3 in | Draws a rectangle's outline in the outline color, inside its edges. |
| Clear Rectangle | Position, Size | Vector3 in | Fills a rectangle with the display's Background color, ignoring opacity, blend mode, and shadow. |
| Fill Circle | Center | Vector3 in | |
| | Radius | number in | In pixels. Default 4. 0 or less draws nothing. |
| | | | Fills a circle with the fill color. |
| Outline Circle | Center | Vector3 in | |
| | Radius | number in | In pixels. Default 4. 0 or less draws nothing. |
| | | | Draws a circle's outline in the outline color, inside its edge. |
| Fill Ellipse | Center | Vector3 in | |
| | Radius | Vector3 in | Half width and half height in pixels. Default 6, 4. |
| | | | Fills an ellipse with the fill color. |
| Outline Ellipse | Center | Vector3 in | |
| | Radius | Vector3 in | Half width and half height. Default 6, 4. |
| | | | Draws an ellipse's outline in the outline color. |
| Fill Rounded Rectangle | Position, Size | Vector3 in | |
| | Corner Radius | number in | In pixels. Default 2. 0 makes square corners; more than half a side shrinks to fit. |
| | | | Fills a rectangle with rounded corners. |
| Outline Rounded Rectangle | Position, Size | Vector3 in | |
| | Corner Radius | number in | As above. |
| | | | Draws the outline of a rectangle with rounded corners. |
| Fill Triangle | Point A | Vector3 in | First corner. Default 0, 8. |
| | Point B | Vector3 in | Second corner. Default 4, 0. |
| | Point C | Vector3 in | Third corner. Default 8, 8. |
| | | | Fills the triangle with the fill color. |
| Draw Line | Start | Vector3 in | Where the line starts. Default 0, 0. |
| | End | Vector3 in | Where it ends. Default 8, 8. |
| | | | Draws a straight line in the outline color, Line Width pixels thick. |
| Set Pixel | Position | Vector3 in | The pixel. Default 0, 0. |
| | | | Fills one pixel with the fill color. |

The shapes leave alone a path that a Start Path chain is building, so a shape gate can run in
the middle of the chain.

### Canvas - Transforms

The transform moves, turns, and stretches everything drawn after it. Each gate combines with
the transform already there, until Reset Transform.

| Gate | Port | Type | What it does |
|---|---|---|---|
| Move Origin | Offset | Vector3 in | How far to shift later drawing, in pixels. Default 0, 0. |
| Rotate Drawing | Angle | number in | Turns later drawing around the origin, clockwise, in degrees. Default 0. |
| Scale Drawing | Scale | Vector3 in | Stretches later drawing from the origin, across and down. Default 1, 1. 2 doubles sizes, -1 mirrors. |
| Set Transform | A, B, C, D, E, F | number in | Replaces the transform with the matrix of a canvas `setTransform(a, b, c, d, e, f)` call: A horizontal scale (default 1), B vertical skew, C horizontal skew, D vertical scale (default 1), and E and F horizontal and vertical move in pixels. |
| Reset Transform | | | Removes every move, rotation, and scale. |

### Canvas - Paths

A path is a shape built point by point: Start Path, then Line To, curves, and arcs, then Fill
Path or Outline Path. The path stays after Fill Path, so Outline Path can draw it too. A
path of hundreds of thin stripes is too complex to fill (see [Drawing](drawing.md#paths)):
the display's Last Error says so, and it draws nothing.

| Gate | Port | Type | What it does |
|---|---|---|---|
| Start Path | Position | Vector3 in | Discards the current path and starts a new one at this point. Default 0, 0. |
| Line To | Position | Vector3 in | Adds a straight line from the path's last point to this one. |
| Curve To | Control | Vector3 in | The point the curve bends toward. Default 4, 0. |
| | Position | Vector3 in | Where the curve ends. Default 0, 0. |
| | | | Adds a quadratic curve. |
| Bezier Curve To | Control A | Vector3 in | Shapes the start of the curve. Default 2, 0. |
| | Control B | Vector3 in | Shapes the end of the curve. Default 6, 0. |
| | Position | Vector3 in | Where the curve ends. Default 0, 0. |
| | | | Adds a cubic Bezier curve. |
| Add Arc | Center | Vector3 in | Default 8, 8. |
| | Radius | number in | In pixels. Default 4. A value below 0 counts as 0. |
| | Start Angle | number in | In degrees, clockwise from the right. Default 0. |
| | End Angle | number in | In degrees. Default 360. |
| | Counterclockwise | boolean in | Whether the arc runs counterclockwise from Start Angle to End Angle. |
| | | | Adds part of a circle, joined to the path's last point by a line. |
| Arc To | Corner | Vector3 in | The corner to round. Default 8, 0. |
| | Position | Vector3 in | The point past the corner the line heads for. Default 0, 0. |
| | Radius | number in | In pixels. Default 2. |
| | | | Rounds the corner at Corner on the way to Position. |
| Add Rectangle | Position, Size | Vector3 in | Top-left corner (default 0, 0) and size (default 8, 8). |
| | Corner Radius | number in | Default 0. Above 0 rounds the corners. |
| | | | Adds a closed rectangle to the path. |
| Close Path | | | Joins the path's last point back to where it started. |
| Fill Path | Even Odd | boolean in | Whether overlapping parts of the path leave holes. Default off. |
| | | | Fills the path with the fill color. |
| Outline Path | | | Draws the path's lines in the outline color, Line Width pixels thick. |

### Canvas - Text

Text uses built-in pixel fonts. Characters outside printable ASCII draw as `?`.

| Gate | Port | Type | What it does |
|---|---|---|---|
| Set Font | Font | integer in | 0 Tiny (5 pixels tall; lowercase draws as capitals) or 1 Normal (7 pixels tall). Default 1. |
| | Font Size | number in | Glyph height in pixels, rounded down to a whole multiple of the font's height. 0 uses the font's own height. Default 0. |
| | | | Sets the font later text uses. |
| Draw Text | Text | string in | One line of text. Characters the font lacks draw as `?`. Default `Text`. |
| | Position | Vector3 in | The top of the text, at its left edge, middle, or right edge (see Justification). Default 0, 0. |
| | Justification | DisplayTextJustification in | Left, Center, or Right. Default Left. |
| | Width | integer out | How many pixels wide the text was, before the transform. |
| | | | Draws the text in the fill color. The transform moves, scales, and rotates it. |
| Measure Text | Text | string in | One line of text. |
| | Width | integer out | Width in pixels in the current font. |
| | Height | integer out | Height in pixels. |
| | | | Measures text without drawing it. |

## Limits

- Width and Height go up to 256 pixels each. In Brick Mode every pixel is a whole,
  even number of brick units, at least 2; in Text Mode a pixel can be any size from 0.25
  units. A brick too small for its Width and Height doesn't build (Pixel Width stays 0).
  The default brick, 256 by 144 units on its face, fits 64 by 36 pixels at 4 units each.
- In Brick Mode, displays of owners that
  [lib_helpers restricts](../../lib_helpers/docs/README.md#limits) are at most 64
  by 64 pixels. A larger one doesn't build and says why in Last Error; Text Mode has no
  such limit.
- The space in front of the picture must be empty. Any other brick there blocks the
  display until it is moved.
- Viewer works in Text Mode only. Brick Mode pixels are real bricks everyone sees.
- All displays share these budgets each server tick: 1000 brick places, deletes, and
  recolors; 65,536 bytes of text tile updates; 4 ms of running other mods' drawing
  commands, drawn from lib_helpers' time pool for all mods. Busy displays take turns by
  owner: the owner whose displays had a turn longest ago goes first, and within each owner
  the display that had one longest ago, one display of each owner at a time. The first may
  use a whole budget, the others a share (split between the busy owners, and each owner's
  part between its busy displays), and what is left goes round again. So one owner's many
  displays hold another owner's display back by a tick at most. A frame that doesn't fit
  finishes over the next ticks, and only finished frames are shown. In Brick Mode, a frame
  that takes several ticks replaces the old picture from the top down.
- Merge Bricks displays share 2 ms of meshing a tick, drawn from lib_helpers' time pool,
  and each one meshes for up to 1 ms in its turn, so many busy merged displays show new
  frames less often instead of slowing the server. The same 2 ms pays for putting back
  what players changed on the displays' bricks: 200 bricks a tick for all displays
  together (a text tile counts as 50), going round them in turn.
- A display lays itself out again (Rebuild, or a change to its settings or its brick) at
  most once a second; a request sooner waits for the second to pass, and the display keeps
  showing frames meanwhile (a resized one shows nothing new until then). A Text Mode
  display places its text bricks over the next ticks from the text budget, so a big one
  takes a few ticks to be Ready.
- All Canvas gates share 4 ms of drawing time per tick. Once it is spent, later gates wait
  for the next tick, in the order they were pulsed, and pulse Exec Out once they have run.
  A frame drawn by gates that doesn't fit in one tick can show part drawn while Auto
  Present is on; turn it off and end the frame with Present Canvas to show only whole
  frames. Past 10,000 waiting gates, more set Failed.
- Drawing has no anti-aliasing, a save stack of 64, paths of up to 4096 shapes and 16,384
  points, fills and outlines of up to 32,768 edge rows (64 full-height bars), outlines of
  up to 65,536 points in their sides, joins, and caps (off the canvas too), text of up to
  1024 bytes per call, and image calls of up to 65,536 pixels. See [Drawing](drawing.md).
- A display keeps the drawing state of up to 32 writers (each Lua mod and the gates); the
  one unused longest loses its state. It holds up to 200,000 queued command
  lines; past that the oldest batches are dropped and counted as errors.
- Displays and gates save with the world and load back with their settings and
  wires. The picture itself isn't saved: after a load it is blank until something draws
  again. Worlds saved by older versions of this mod also hold hidden keeper bricks, which
  described each display and gate; they are left out when the world loads, so the next save
  has none.

### Change the limits

Hosts change some of these limits for the whole server with the **Canvas Limits** game
rule. In Edit Game, add it to the game mode and set its fields. Without the rule, the
defaults apply. A change takes effect within half a second.

| Field | Default | What it does |
|---|---|---|
| Gate Time Per Tick | 4 ms | Drawing time of each tick all Canvas gates together may use. |
| Command Time Per Tick | 4 ms | Time of each tick all displays together may spend running other mods' drawing commands. |
| Merge Time Per Tick | 2 ms | Time of each tick for meshing Merge Bricks displays and putting back what players changed on displays' bricks. |
| Brick Changes Per Tick | 1,000 | Brick places, deletes, and recolors all displays together may send each tick. |
| Text Per Tick | 65,536 bytes | Bytes of text tile updates all displays together may send each tick. |

## Tests

Run the in-game tests from chat with `$ require("@lib_helpers/server/api").test("lib_canvas")` (see
[Test mods](https://mods.brickadia.dev/modding/testing.html#3-in-game-tests)).

## Credits

The mod is under the MIT License, like the rest of the repo.

- Most glyphs of the Normal pixel font (`server/font.luau`) match the 5×7 characters of
  the Hitachi HD44780 LCD controller's character ROM (A00).
- Text mode's per-font geometry (`FONT_GEOMETRY` in `server/display.luau`) comes from the
  calibration of [heightmap2brz](https://github.com/brickadia-community/heightmap2brz)
  (MIT).
- The line rasterizer (`lineSpans`) follows `plotLine` from Alois Zingl's
  [A Rasterizing Algorithm for Drawing Curves](https://github.com/zingl/Bresenham) (MIT),
  Bresenham's algorithm with one error term. The license notice is in
  [`LICENSES/Bresenham.txt`](../LICENSES/Bresenham.txt). Lines are clipped to the canvas
  with the Liang-Barsky algorithm.
- The drawing API follows the Canvas 2D context of the
  [HTML Living Standard](https://html.spec.whatwg.org/multipage/canvas.html) (WHATWG), and
  `clear`, `point`, `line`, `fillCircle`, and `fillTriangle` are modeled on the render
  helpers of [SDL](https://www.libsdl.org) (zlib License). Named colors and the
  `rgb()` and `rgba()` forms are those of CSS (W3C), the game's linear `Color` values are
  converted with the sRGB transfer function of IEC 61966-2-1, and `hsv()` uses Alvy Ray
  Smith's HSV conversion.
