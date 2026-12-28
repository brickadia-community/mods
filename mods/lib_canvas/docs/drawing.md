# Drawing

The drawing calls and properties of a canvas, for Lua. They are the same through
the [API for other mods](api.md#from-another-mod) and the
[display handle](api.md#inside-lib_canvas) (scripts in this mod); the gates call them too.
The rasterizer is [`server/raster.luau`](../server/raster.luau), which builds its parts:
[`raster_fill.luau`](../server/raster_fill.luau) (colors, spans, and blending),
[`raster_shapes.luau`](../server/raster_shapes.luau) (rectangles, points, lines, and triangles),
[`raster_paths.luau`](../server/raster_paths.luau) (paths and strokes), and
[`raster_text.luau`](../server/raster_text.luau) (text).

They follow the web's Canvas 2D context where they can, with some additions from SDL
(`clear`, `point`, `line`, `fillCircle`) and a few differences, listed at the end.

## Pixels and coordinates

- The canvas is Width by Height pixels. (0, 0) is the top-left corner and y goes down.
- Coordinates are in pixels and may be fractional. Whole numbers are pixel edges: pixel
  (3, 2) spans x 3 to 4 and y 2 to 3, and `fillRect(3, 2, 1, 1)` fills exactly it.
- No anti-aliasing: a shape covers a pixel when the pixel's center is inside it.
- Pixels are opaque colors. Alpha only says how much of a new color goes over the old one.
- Angles are in radians, measured clockwise from the right (because y goes down). The gates
  take degrees.

## Colors

Anywhere a color goes (`fillStyle`, `strokeStyle`, `shadowColor`, `clear`, `putPixels`):

| Value | Example |
|---|---|
| Hex text | `"#f80"`, `"#f80c"`, `"#ff8800"`, `"#ff8800cc"` (the last pair is alpha) |
| A name | `"red"`, `"gray"`, `"orange"` ... (black, white, red, lime, green, blue, yellow, cyan, aqua, magenta, fuchsia, gray, grey, silver, maroon, olive, purple, teal, navy, orange, pink, brown, gold, violet, indigo) |
| CSS functions | `"rgb(255, 136, 0)"`, `"rgba(255, 136, 0, 0.5)"` (alpha 0 to 1) |
| A packed number | `0xff8800` |
| A `Color` | the game's linear color, converted to sRGB; its alpha is used |
| A `ByteColor`, or a table | `{ r = 255, g = 136, b = 0, a = 128 }`, channels 0 to 255 |
| Nothing | `"none"`, `"transparent"`, or `""`: the fill or outline draws nothing |

A value that isn't a color also draws nothing: it doesn't raise an error.

## Properties

Set them like fields (`d.fillStyle = "#fff"`). They belong to your drawing state, are kept
from frame to frame, and are saved and restored by `save` and `restore`. Values that aren't
valid are ignored and the old value stays, except colors (see above).

| Property | Default | Values |
|---|---|---|
| `fillStyle` | `"#ffffff"` | The color shapes, paths, points, and text fill with. |
| `strokeStyle` | `"#ffffff"` | The color outlines and lines draw with. |
| `lineWidth` | 1 | Above 0, up to 1024 pixels. 0 or less leaves it as it was. |
| `lineCap` | `"butt"` | `"butt"`, `"round"`, or `"square"`. |
| `lineJoin` | `"miter"` | `"miter"`, `"round"`, or `"bevel"`. |
| `miterLimit` | 10 | Above 0, in line widths. |
| `globalAlpha` | 1 | 0 to 1, multiplies every color's alpha. |
| `globalCompositeOperation` | `"normal"` | `"normal"` (also `"source-over"`), `"replace"` (`"copy"`), `"add"` (`"lighter"`), `"multiply"`. `blendMode` is the same property. |
| `font` | `"Normal"` | `"Tiny"` or `"Normal"`, optionally with a size: `"2x Tiny"` (twice as big), `"14px Normal"` (glyph height in pixels, rounded down to a whole multiple of the font, at least 1x), or a size alone, `"14px"`. Up to 16x. |
| `textAlign` | `"left"` | `"left"`, `"center"`, `"right"` (`"start"` and `"end"` too). |
| `textBaseline` | `"top"` | `"top"`, `"middle"`, `"bottom"` (`"hanging"` is top; `"alphabetic"` and `"ideographic"` are bottom). |
| `shadowColor` | `"#000000"` at alpha 0 | Shadows show when its alpha is above 0 and an offset or blur is set. |
| `shadowOffsetX`, `shadowOffsetY` | 0 | -256 to 256 pixels, rounded to whole pixels. |
| `shadowBlur` | 0 | 0 to 8 pixels. |

Blend modes:

- `normal` mixes the color over what is there by its alpha.
- `replace` writes the color as it is, ignoring alpha.
- `add` adds the color (times alpha) to what is there, up to white.
- `multiply` darkens what is there by the color, scaled by alpha.

## State

| Call | What it does |
|---|---|
| `clear(color?)` | Fills the whole canvas with `color`, or the display's Background. Ignores the clip, alpha, and blend mode. |
| `save()` | Pushes the drawing state: properties, transform, and clip (not the path). Up to 64; more count an error. |
| `restore()` | Pops the last saved state. Does nothing when none is saved. |
| `resetState()` | Default properties, no transform or clip, and an empty path and save stack. The pixels stay. |
| `reset()` | `resetState()`, then `clear()`. |

## Transforms

The transform maps the coordinates you draw with to canvas pixels. Each call combines with
the current transform.

| Call | What it does |
|---|---|
| `translate(x, y)` | Moves the origin. |
| `rotate(angle)` | Turns around the origin, clockwise, in radians. |
| `scale(x, y?)` | Stretches from the origin; `y` defaults to `x`. Negative mirrors. |
| `transform(a, b, c, d, e, f)` | Multiplies by the matrix: a point (x, y) goes to (a x + c y + e, b x + d y + f). |
| `setTransform(a, b, c, d, e, f)` | Replaces the transform with that matrix. |
| `resetTransform()` | Back to no transform. |

Text follows the whole transform too. `putPixels` and `putIndexed` don't rotate or scale:
see [Images](#images).

## Clipping

| Call | What it does |
|---|---|
| `clipRect(x, y, w, h)` | Limits later drawing to a rectangle, intersected with the clip already there. Under a rotation the clip is the rectangle's bounding box. |
| `resetClip()` | Removes the clip. |

Clips are rectangles only. `save` and `restore` keep them.

## Rectangles

| Call | What it does |
|---|---|
| `fillRect(x, y, w, h)` | Fills a rectangle. Negative `w` or `h` extend left or up. |
| `strokeRect(x, y, w, h)` | Outlines a rectangle `lineWidth` thick, inside its edges. |
| `clearRect(x, y, w, h)` | Fills with the Background color, ignoring alpha, blend mode, and shadow. |

## Circles, ellipses, rounded rectangles

| Call | What it does |
|---|---|
| `fillCircle(x, y, r)` | Fills a circle centered on (x, y). |
| `strokeCircle(x, y, r)` | Outlines it, `lineWidth` thick, inside the radius. |
| `fillEllipse(x, y, rx, ry)` | Fills an ellipse with half width `rx` and half height `ry`. |
| `strokeEllipse(x, y, rx, ry)` | Outlines it, inside. |
| `fillRoundRect(x, y, w, h, r, r2?, r3?, r4?)` | Fills a rectangle with rounded corners. |
| `strokeRoundRect(x, y, w, h, r, r2?, r3?, r4?)` | Outlines it, inside. |

Corner radii go top-left, top-right, bottom-right, bottom-left, like CSS: one radius for all
corners; two for top-left and bottom-right, then top-right and bottom-left; three for
top-left, then top-right and bottom-left, then bottom-right. The radii can also be one table:
`{ 4, 4, 0, 0 }`. Radii that don't fit a side all shrink by the same factor.

Without rotation or skew these are drawn as exact curves, and under a rotation or skew as
paths of their own. Either way the path you are building stays as it was, as `fillRect` and
`strokeRect` leave it in Canvas 2D.

## Points, lines, triangles

| Call | What it does |
|---|---|
| `point(x, y)` | Fills the pixel that (x, y) is in with `fillStyle`. |
| `line(x1, y1, x2, y2)` | A straight line in `strokeStyle`. |
| `fillTriangle(x1, y1, x2, y2, x3, y3, radius?)` | Fills a triangle; `radius` rounds its corners. |

`line` and `fillTriangle` draw through a path of their own: the path you are building, and
its current point, stay as they were.

Lines and outlines 1 pixel thick or thinner (after scaling) are drawn pixel by pixel from
the pixel the start point is in to the pixel the end point is in, both included. Thicker
ones are centered on the line between the points, with `lineCap` and `lineJoin`.

## Paths

A path is one or more shapes built point by point, then filled or outlined. Path points are
transformed as you add them, so changing the transform part way changes only later points.

| Call | What it does |
|---|---|
| `beginPath()` | Empties the path. |
| `moveTo(x, y)` | Starts a new shape at (x, y). |
| `lineTo(x, y)` | Adds a straight line to (x, y). With no shape yet, starts one there. |
| `closePath()` | Joins the shape back to its first point. A later point starts a new shape from there. |
| `quadraticCurveTo(cpx, cpy, x, y)` | A curve to (x, y) that bends toward the control point. |
| `bezierCurveTo(c1x, c1y, c2x, c2y, x, y)` | A cubic Bezier curve to (x, y). |
| `arc(x, y, r, a0, a1, ccw?)` | Part of a circle from angle `a0` to `a1`, counterclockwise when `ccw` is true, joined to the last point by a line. A negative `r` counts an error. |
| `ellipse(x, y, rx, ry, rotation, a0, a1, ccw?)` | The same for an ellipse turned by `rotation`. |
| `arcTo(x1, y1, x2, y2, r)` | Rounds the corner at (x1, y1) between the last point and (x2, y2) with radius `r`. |
| `rect(x, y, w, h)` | Adds a closed rectangle. |
| `roundRect(x, y, w, h, r, ...)` | Adds a closed rounded rectangle, radii as above. |
| `fill(rule?, options?)` | Fills the path with `fillStyle`. `rule` is `"nonzero"` (default) or `"evenodd"`, which leaves holes where shapes overlap. `options` may be given without `rule`. The path stays. |
| `stroke(options?)` | Outlines the path with `strokeStyle`. The path stays. |

Curves are flattened to straight pieces within a quarter pixel. Shapes with fewer than three
points don't fill.

Limits: 4096 shapes and 16,384 points per path, and 8192 points per shape. Past those,
later points are dropped (until `beginPath`, for shapes and points per path) and count an
error. A fill or outline takes up to 8192 edges, up to 1024 edges crossing one row, and
up to 32,768 **edge rows**: each edge counts once for every pixel row of the canvas it
crosses, so a bar 256 pixels tall is 512 and 64 of them are the limit. Past those it draws
nothing and counts an error, such as `fill: the path is too complex to draw: its edges
cross more than 32768 pixel rows in all (maxEdgeRows)`. Hundreds of thin stripes in one
path reach it; draw them in parts, or as rectangles.

An outline is made of pieces: one for each side, one for each join, and one for each cap.
A Round join or cap is a circle of 4 to 512 points, more for wider lines. All the pieces
of one `stroke` hold up to 65,536 points, counting the pieces off the canvas, which are
never drawn; past that it draws nothing and counts the error `stroke: the path is too
complex to draw: its outline has more than 65536 points`. A long path with Round joins and
a wide line far off the canvas reaches it; Miter and Bevel joins take 3 or 4 points each.

`options.maxEdgeRows` sets the edge row limit for one call, for a Lua mod that knows its
path is big: `d:fill("evenodd", { maxEdgeRows = 65536 })`, or in a command line
`fill 'nonzero {maxEdgeRows=65536}`. A fill takes about 0.1 ms per 1,000 edge rows,
plus the pixels it paints.

## Text

| Call | What it does |
|---|---|
| `fillText(text, x, y)` | Draws one line of text in `fillStyle`, placed by `textAlign` and `textBaseline`, and returns its width in pixels. Text past 1024 bytes isn't drawn or counted. |
| `measureText(text)` | Returns `{ width = ..., height = ... }` in pixels for the current font. |

- Two built-in pixel fonts: **Tiny**, 5 pixels tall, where lowercase draws as capitals, and
  **Normal**, 7 pixels tall. Both are proportional, with 1 pixel between characters.
- Characters other than printable ASCII (space to `~`) draw as `?`.
- Text follows the whole transform, like a shape: each lit font pixel is a 1 by 1 square in
  your coordinates (times the font size), so `scale` makes it bigger and `rotate` turns it.
  Under a translation only, the start is rounded to a whole pixel so the text stays crisp.
- `measureText` sizes are in your coordinates, before the transform.
- Up to 1024 bytes per call. Longer text is cut there and counts an error; text that isn't
  valid UTF-8 counts an error and draws nothing.
- Shadows apply to text.

```luau
d.font = "2x Normal"
d.textAlign = "center"
d.textBaseline = "middle"
d.fillStyle = "white"
d:fillText("GAME OVER", d.width / 2, d.height / 2)
```

## Images

| Call | What it does |
|---|---|
| `putPixels(x, y, w, data, palette?)` | Draws an image `w` pixels wide with its top-left at (x, y). |
| `setPalette(text)` | Sets the palette `putIndexed` uses. |
| `putIndexed(x, y, w, h, text)` | Writes `w` by `h` palette indices at (x, y). |

`putPixels` takes `data` as either:

- a list of colors, row by row; `false` (or any value that isn't a color) leaves a pixel as
  it is; or
- a string, one character per pixel, with `palette` a table from characters to colors.
  Characters the palette doesn't name leave the pixel as it is.

The transform places only the corner: (x, y) goes through the whole transform (so a
`scale` or `rotate` moves where the image starts) and is rounded to a whole pixel. The image
itself is never scaled or rotated: each image pixel is one canvas pixel, in rows going right
and down the canvas. Each pixel is drawn with alpha, blend mode, and shadow like a shape. Up
to 65,536 pixels.

```luau
d:putPixels(10, 4, 5, ".###." .. "#...#" .. "#.#.#" .. "#...#" .. ".###.", { ["#"] = "#ffcc00" })
```

`setPalette` and `putIndexed` are for video and emulators. Both take base64url text
(`A-Z a-z 0-9 - _`, no padding). `setPalette` takes up to 256 colors as red, green, blue
bytes; the palette belongs to your drawing state, like `fillStyle`. `putIndexed` takes
`w * h` index bytes (at most 65,536), row by row, and writes them at (x, y) in canvas
pixels: no transform, alpha, blend mode, or shadow, cut to the clip and the canvas. Only rows
that changed are marked for the next present. Bad text, no palette, or a size out of range
counts an error and draws nothing.

## Read pixels

`getPixel(x, y)` returns the packed `0xRRGGBB` color of a pixel as drawn so far, or `nil`
off the canvas.

## Differences from Canvas 2D

- No anti-aliasing, and pixels are opaque.
- Two pixel fonts only.
- Clips are rectangles (`clipRect`), not paths.
- No gradients, patterns, images from files, `strokeText`, `getImageData`, or `isPointInPath`.
- `putPixels` (the `putImageData` here) moves its corner by the transform, where
  `putImageData` ignores the transform.
- Added: `clear`, `point`, `line`, `fillTriangle`, `fillCircle`, `strokeCircle`,
  `fillEllipse`, `strokeEllipse`, `fillRoundRect`, `strokeRoundRect`, `clipRect`,
  `putPixels`, `setPalette`, `putIndexed`, the `replace`, `add`, and `multiply` blend modes.
- `fill` and `stroke` take no `Path2D`; they take an `options` table instead (`maxEdgeRows`).
