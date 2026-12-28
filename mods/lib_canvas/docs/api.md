# Lua API

There are two ways to draw on a Canvas Display from Lua:

- From another mod, with the API that [mods depending on lib_canvas](#from-another-mod)
  require. This is the usual way.
- From a script inside lib_canvas, with the [display handle](#inside-lib_canvas) of
  [`server/display.luau`](../server/display.luau).

Both give a handle with the same drawing calls and properties, listed on the
[Drawing](drawing.md) page. Mods can also draw by writing text commands into a display; the
[command format](#command-format) is at the end of this page.

## From another mod

### Set up

1. Add lib_canvas to your `bundle.json` dependencies, so it loads before your mod:

   ```json
   { "modId": "lib_canvas", "version": ">=1.3.0", "type": "Required", "order": "After" }
   ```

2. Require the API once, at the top of your `server/server.luau` (see
   [Use other mods](https://mods.brickadia.dev/modding/dependencies.html)), attach to a
   display brick, and draw:

   ```luau
   local Canvas = require("@lib_canvas/server/api")

   local d, why = Canvas.attach(brick, "my_mod")
   if not d then
       print("can't draw: " .. why)
       return
   end
   d:clear()
   d.fillStyle = "#f5cd46"
   d:fillCircle(32, 18, 10)
   ```

### How it works

- Calls draw at once, on the calling tick, and return their results (`measureText`,
  `getPixel`). Bad arguments raise an error at the call.
- A tick is a frame. Everything drawn in one tick is one frame. With the display's Auto
  Present on, it shows at the end of the tick, so it is never half drawn. With Auto Present
  off, call `d:present()`.
- Your drawing state is your own. Styles, transform, clip, save stack, palette, and path
  belong to your sender name and carry over from frame to frame, like a Canvas 2D context.
  Other mods and the gates drawing on the same display have their own. Use a sender name
  unique to your mod: two mods with the same name share one state.
- There is one handle per display and sender. Attaching again returns the same handle.

### `Canvas.attach(target, sender?): (handle?, string?)`

The drawing handle for a display brick, or for its `lib_canvas:display` component.
`sender` names your mod as the owner of your drawing state (default `"mod"`, up to 32
characters). Returns `nil` and a reason when:

| Reason | |
|---|---|
| `that brick has no Canvas Display component` | `target` is a brick without one |
| `not a live display brick or display component` | `target` is deleted, or something else |

Any brick derived from the Canvas Display works too.

### `Canvas.create(opts, sender?): handle?`

Places a display brick, with the options of [`Display.Create`](#displaycreateopts-handle),
and returns its handle for `sender`, or `nil` when the spot is taken.

### The handle

The handle is the [display handle](#the-handle-1) below, drawing in your own state. Besides
the calls on the [Drawing](drawing.md) page it has:

#### `d:present()`

Shows everything drawn so far. Only needed when the display's Auto Present is off.

#### `d:setBackground(color)`

Sets the display's Background setting, from any [color](drawing.md#colors). Pixels that had
the old background take the new one.

#### `d:resize(width, height)`

Sets the display's Width and Height, rounded down and clamped to 1 to 256. The display
rebuilds, and every writer's drawing state starts over from the defaults.

#### `d:worldToScreen(origin, direction): (number, number, boolean)`

Where a ray in world space, from `origin` along `direction` (both `Vector3`), meets the
picture: `x` and `y` in canvas pixels from its top-left corner, not rounded, and whether it
hits. It works like the [Canvas World to Screen](README.md#canvas) gate: no hit when the
ray misses the picture, points away from it, comes from behind, or the display isn't built.
Off the picture, `x` and `y` still say where the ray meets the picture's plane; when it
never reaches the plane they are 0. Other arguments raise
`lib_canvas: worldToScreen takes an origin and a direction Vector3`.

```luau
local x, y, hit = d:worldToScreen(eye, aim)
if hit then
    d:fillRect(math.floor(x), math.floor(y), 1, 1)
end
```

#### `d:waitReady(timeout?): boolean`

Yields until the display is ready. Returns `false` if it is deleted, or if `timeout`
seconds (default 10) pass first. Call it from a task, since it waits.

#### `d:diagnose(): string`

Why nothing shows, in a sentence, or `"ok"`:

| Result | |
|---|---|
| `the display was deleted` | |
| `something is in front of the display: bricks there keep it from building` | |
| `the display brick is too small for its Width and Height` | |
| `the display is still building` | |
| `<n> commands failed; the last: <reason>` | |
| `ok (Auto Present is off: call d:present() to show frames)` | |
| `ok` | |

### API functions

#### `Canvas.loop(d, fps?, fn): { stop: () -> () }`

Calls `fn(d, time, dt, frame)` `fps` times a second (default 20, clamped to 1 to 60) while
the display exists, skipping ticks while it isn't ready. `time` is seconds since the loop
started, `dt` seconds since the last call (0 the first time) and `frame` counts calls from 1.
The first call is at once. An error in `fn` is logged and the loop goes on. It stops by
itself when the display is deleted; call `stop()` to end it sooner.

```luau
local loop = Canvas.loop(d, 30, function(d, t)
    d:clear()
    d.fillStyle = Canvas.hsv(t * 0.2, 0.8, 1)
    d:fillCircle(d.width / 2 + math.sin(t) * 20, d.height / 2, 6)
end)
```

#### `Canvas.rgb(r, g, b, a?): string`

`"#rrggbbaa"` from red, green, and blue 0 to 255 and alpha 0 to 1 (default 1).

#### `Canvas.hsv(h, s, v, a?): string`

`"#rrggbbaa"` from hue (0 to 1, wraps), saturation, and value (0 to 1), and alpha.

#### `Canvas.mix(a, b, t): string`

Blends two `"#rgb"`, `"#rgba"`, `"#rrggbb"`, or `"#rrggbbaa"` colors; `t` (0 to 1) is clamped.
Other text raises `lib_canvas: not a #rgb, #rgba, #rrggbb or #rrggbbaa color: <text>`.

```luau
d.fillStyle = Canvas.mix("#f00", "#00f", 0.25)
```

#### `Canvas.DisplayType`

The `lib_canvas:display` component type, for hooking its `Attached` and `Detached` events.

```luau
Canvas.DisplayType.Attached:Observe(function(ev)
    local d = ev.component and ev.component.alive and Canvas.attach(ev.component, "my_mod")
    if d then
        d.fillStyle = "#338ced"
        d:fillRect(0, 0, d.width, d.height)
    end
end)
```

## Inside lib_canvas

Scripts inside lib_canvas use [`server/display.luau`](../server/display.luau) directly:

```luau
local Display = require("./display")
```

Its handle draws at once, on the calling tick, in a drawing state named `"lua"` shared by
every script of the mod. Calls return their results (`measureText`, `getPixel`) and raise
errors for bad arguments.

### `Display.Get(target): handle?`

The handle for a display brick or its component, or `nil` when it isn't a live display.
There is one handle per display.

### `Display.Create(opts): handle?`

Places a display brick and returns its handle, or `nil` when the spot is taken.

| Option | Default | |
|---|---|---|
| `position` | (required) | `Vector3i`, in grid units. |
| `grid` | the global grid | |
| `size` | `Vector3i(128, 2, 72)` | Half size. |
| `orientation` | `Enum.Orientation.Z_Positive_0` | |
| `ownerId` | 0 | |
| `color` | `ByteColor(40, 44, 52, 255)` | The brick's color. |
| `mode` | Text Mode | `"text"` or `"bricks"`. |
| `width`, `height` | 64, 36 | Pixels. |
| `background` | `#101828` | Any [color](drawing.md#colors). |
| `merge` | on | Merge Bricks. |
| `transparentBackground` | off | |
| `flip` | off | Flip Side. |

```luau
local d = Display.Create({ position = Vector3i(0, 0, 200), mode = "bricks", width = 32, height = 18 })
if d then
    d.fillStyle = "red"
    d:fillRect(0, 0, 16, 18)
end
```

### The handle

- Every call on the [Drawing](drawing.md) page, `getPixel` included.
- Drawing properties read back as the canvas has them: colors as `"#rrggbb"` (or
  `"#rrggbbaa"` below full alpha, `"none"` for no color), the blend mode by its main name.
  Setting a name that isn't a property raises `lib_canvas: unknown display property <name>`.
- Read-only: `width` and `height` (the canvas, in pixels), `ready`, `blocked`, `alive`,
  `errors`, `lastError`, `brick`, `component`. Writing one raises `lib_canvas: display
  property <name> is read-only`.
- `viewer`: who sees a Text Mode display. Setting it overrides the Viewer wire; setting
  `nil` hands the choice back to the wire.
- `present()` shows what was drawn (for Auto Present off); `rebuild()` lays the display out
  again, at most once a second; `destroy()` forgets the display and deletes its brick;
  `setBackground`, `resize`, `worldToScreen`, `waitReady`, and `diagnose` work as
  [above](#the-handle).

## Command format

A display also takes drawing commands as text in its hidden `Commands` string field.
Anything that can write that field can draw; the parser is
[`server/ops.luau`](../server/ops.luau).

```text
canvas1 my_mod 1
set fillStyle #f5cd46
fillCircle 32 18 10
fillText 'Hello%20there 2 2
present
```

- A batch starts with a header line `canvas1 <sender> <seq>`, and `more` at the end when the
  rest of the frame follows in a later batch. Then one call per line: a method name and its
  arguments (up to 16) separated by single spaces, `set <property> <value>`, or `present`.
- The display takes the text and clears the field, so append your batch to any text still
  there. The field keeps 32,768 characters; one write may hold several batches.
- A frame is everything up to a batch without `more`. With Auto Present on, the display
  shows only whole frames. A sender that stops part way through a frame stops holding the
  display back after 2 seconds.
- Arguments: numbers (`12`, `-3.5`, `1e-3`, finite only), `true`, `false`, `nil`, text as
  `'` followed by the text with `%XX` escapes for `%`, spaces, control characters, and
  `, = [ ] { }`, colors as `#rrggbb` or `#rrggbbaa`, lists `[a,b,...]` (an empty or `-` item
  is `false`; up to 4096 items), and maps `{key=value,...}` (up to 256 entries). Lists and
  maps don't nest.
- Lines before the first header, unknown methods, unknown properties, and arguments that
  don't parse each count one error, with the reason in Last Error.
