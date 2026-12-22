# Effect metrics

Exact timings, curves and formulas for matching transitions, content transitions, keyframe tracks and surface effects to another renderer. See the `animation` and `surface` topics for the modifiers.

[Animation](#animation) · [Surfaces](#surfaces)

## Animation

### Transition details

- **Named transitions.** `.bounce` fades in over 0.2 s easeOut while the scale springs from 0.1 (mass 5, stiffness 900, damping 88, played in 0.3 s); `"bounce@0.5"` starts the spring at 0.5. `.slideLeading` slides in from beyond the leading edge of its parent with a fade, 0.2 s easeOut.
  A `.fade` view with its own `animation(duration:curve:)` fades in and out with that duration and curve, also in an update without `withAnimation`: `.transition(.fade).animation(duration: 0.25, curve: "easeOut")` fades 0.25 s easeOut both ways.
- **`"in|out"`** names an appear and an exit separately for keyed (`for … key`) and `if` children, even without structural animation. Appear: `grow` (scale 0.2 → 1 with a fade) or `springGrow` (the `.bounce` spring stretched to the duration). Exit: `shrink` / `springShrink` (scale 1 → 0.2 about the centre while fading, then removed) or `fade`.
  `softGrow` / `softShrink` scale on an overdamped spring (mass 3, stiffness 1000, damping 500; its 0.5 s played in the side's duration, 0.3 s by default) from 0.1 (appear) or to 0.1 (exit) unless `@scale` says otherwise, with the opacity over 0.2 s easeOut.
  `/seconds/curve` selects `linear`, `easeIn`, `easeOut`, `easeOutCirc`, `easeInOut`, or `spring` (the overdamped spring above, on a `fade`'s opacity). An appear side with a curve uses it instead of the view's `animation` curve; unknown names are ignored. Hosted native views fade with the side's duration and timing but never spring.
  `slideRight` / `slideLeft` / `slideBottom` / `slideTop` slide the layer or hosted `Media` additively from that edge on appear and to it on exit by `@distance` points (its own width or height by default); the exit stays opaque.
  The `Fade` forms (`slideBottomFade`) fade too. `/seconds/spring` plays the soft spring on the position; without a curve the side uses easeInOut.
  `softGrowHold` keeps the spring's end value on the layer afterwards (an overdamped spring cut at 0.5 s ends a hair under its target). Either side may be empty (`"|shrink"`: exit only).
- **Suffixes.** `+blurN` on a side also blurs from N to the view's own radius on appear and to N on exit, with the side's duration and curve, or `+blurN/seconds` for its own easeOut duration: `"grow@0.1+blur6/0.15|shrink@0.1+blur6/0.15"`.
  A `+lift` suffix beside `+blurN` on an exit lets a view inside a removed block that has its own exit play that blurred exit on its own layer (lifted out of the fading block, in place) instead of fading with the block: `"fade/0.5+blur8+lift|fade/0.5+blur8+lift"`.
  An exit's `+xN` also moves the view N points along x with the side's duration and curve, held until it is removed (`"fade|shrink@0.01+x20"`);
  hosted `Media` views ignore it. `@scale` sets the start or end scale: `springGrow@0.5|shrink@0`. `/seconds` gives that side its own duration with easeInOut, so `"|shrink/0.2"` leaves in 0.2 s easeInOut while the view's `animation` still times its moves.

### Curve details

`appear: "pixelSteps"` moves a view becoming visible from opacity 0 in whole backing-pixel steps on the update's curve (a discrete keyframe track), like AppKit animating off the layer path. Opacity stays continuous.

`animation(mass: 3, stiffness: 1000, damping: 500, springDuration: 0.5, duration: 0.2)` plays 0.5 seconds of the physical spring in 0.2 seconds. Set both durations to control playback. Zero playback duration disables animation for that update.

### Content transition details

`contentTransition("push")` pushes changed `Text` in from the top for 0.22 s ease-out via Core Animation on the text layer. `"pushUp"` comes from the bottom and `"fade"` cross-fades. New text renders synchronously. Initial and unchanged text don't animate.
A push travels the `Text` height including padding (a 12 pt medium label is 15 pt). Empty replacement text has no height, so the old text holds, then fades out.
- On a container, `contentTransition(name)` animates a swap of its children (an `if`/`else` branch, a child whose `.id` changes) with a Core Animation `CATransition` on the container's layer: the removed children go at once instead of fading.
  Names: `"fade"`, `"pushFromLeft"`, `"pushFromRight"`, `"moveInFromTop"`, and `"flip"`, a card flip: the old children are snapshotted and turn away about y while the new ones turn in, perspective 650, both faces culled at their back and clipped to the container's corner radius, the container scaling to 0.9 and a #003a80 shade rising to 0.55 at the half,
  0.4 s easeOut (add `hardEdges()` to the container for aliased card edges). The default timing is 0.18 s easeOut, or the container's `animation(duration:)`. The push draws outside the container, so clip a parent, not the container itself: `ZStack { ZStack { … }.contentTransition(dir) }.clip()`.

`contentTransition("textMorph")` compares old and new `Text` by words, then by letters within changed words (a corrected typo, added word or reflowed paragraph).
Kept letters travel to their new positions across lines, removed letters fade out shrinking with a slight blur, and new letters fade in rising, staggered in reading order.
With few letters in common, a translation dissolves. Letters are drawn once into an atlas and moved by Core Animation (0.32 s, or the `Text`'s own `animation(...)` curve to follow a growing container). Afterward `Text` draws normally and releases the atlas.
Above 600 letters, and for quotes and other decorations, it works line by line: both texts are drawn once and old line i fades out sinking while new line i fades in rising at its own y, 30 ms apart, so the two texts are never readable at once. With spoilers, inline emoji, selection or a gradient, and while Reduce motion is on, it cross-fades instead.
Host laid-out text (`Text(spans:)` with a `host`) morphs too. Use a condition to morph only some updates: `.contentTransition(m ? "textMorph" : "")`.

### Keyframe track details

- `keyframes(opacity: [...], scale: [...], rotation: [...], x: [...], y: [...], times: [...], duration: s, repeat: true|n, autoreverse: true, delay: d, curve: "easeInOut")` plays a timeline: all tracks given in one call share it (`times` are 0…1 key times, `rotation` is in degrees, `x`/`y` translate). A changed value restarts it and removing it stops it.
  When it ends the view shows its own values again, so end on them.
- More tracks: `width` and `height` (points; the view grows from its leading/top edge, or about its `anchor` when one is set, and its corners stay round), `scaleX` and `scaleY` (non-uniform scale about the anchor), `blur` (the Gaussian radius in points;
  the filter is added for the run and removed after it unless the view has its own `blur`), `shadowOpacity` (a glow: `keyframes(shadowOpacity: [0, 0.7, 0], times: [0, 0.35, 1], duration: 0.7, delay: 0.12, restart: level)`), `background` (the fill) and `foreground` (alias `color`: the fill of a `Rect`, `Circle`, `Divider` or `Path`;
  text colour is not keyframed) with colour values (`[.accent, "#ff3b30"]`). All run in Core Animation (`bounds`, `transform`, `backgroundColor`, `fillColor`), with no main-thread work while they play; size tracks don't move the views around them.
- Stroke tracks: `strokeStart` and `strokeEnd` (0…1) and `lineDashPhase` (alias `dashPhase`, points) animate the stroke of a `Path`, of a dashed or shaped `border`, and of a layer-mode `Svg` (give it `stroke(start: 0, end: 1)` so it stays layers) as Core Animation `CAShapeLayer` `strokeStart`/`strokeEnd`/`lineDashPhase` keyframes.
  An indeterminate arc: `Path(d).border(.accent, width: 2).lineCap("round").keyframes(strokeStart: [0, 1], strokeStartCurve: "easeIn", strokeEnd: [0, 1], strokeEndCurve: "easeOut", duration: 1.25, repeat: true)`. On views without a stroke they do nothing. The static values stay those of `stroke(start:, end:)`.
  A rebuilt `Svg` (new size or colours) drops them until the keyframes change. `lineWidth` (points) animates the stroke width of the same shapes. All four tracks also drive a stroked path mask (`mask(path:, stroke:)`).
- Path and gradient tracks: `path: [d1, d2, …]` morphs the element's path mask (`mask(path:)`), or else a `Path`'s own shape (each keyframe fitted with the box of the `Path`'s static data at the size the timeline starts with), as Core Animation `path` keyframes: interpolated when every path has the same number of commands, otherwise stepped evenly (discrete).
  On a `gradient(...)`, `gradientColors: [[c, …], [c, …]]` (each keyframe a colour list as long as the gradient's, else the track is ignored), `gradientStops: [[…], […]]` and, on a conic one, `startAngle: [a, …]` (radians;
  the end point is sampled along the circle, at most 15° per step up to two turns per segment and at least 8 steps per eased segment, played linearly, so it turns instead of cutting across). A flowing gradient (each colour list shifted by one per keyframe, 9 s, forever) is `keyframes(gradientColors: [c0, c1, …, c5], duration: 9, repeat: true)`.
  Colours resolve when the timeline starts. Every track takes up to 512 keyframes, so a precomputed 30 fps path runs about 17 s without the main thread; values driven by live input (an audio level) still need a publish when the input changes.
  Tracks of one `keyframes` call share one timeline: give the colour flow and the mask their own timelines by putting the gradient on a child of the masked view (`ZStack { Rect().gradient(…).keyframes(gradientColors: …) }.mask(path: …).keyframes(path: …, lineWidth: …)`). A recreated gradient or path mask replays the element's keyframes.
- `reveal: [from, to]` reveals a `Text` glyph by glyph: characters (UTF-16 offsets) before the current index are shown, the rest is clipped, stepping from `from` to `to` over `duration` (at most 257 steps; longer runs advance several characters per step).
  The clip is a mask of whole-width bands for finished lines and a band up to the glyph's leading edge on the current line, played as discrete Core Animation path keyframes, so nothing runs on the main thread and the text is not laid out or republished per step. It ends showing `to`;
  streamed text appends a chunk and replays from the old count: `keyframes(reveal: [shown, count], duration: 0.3, restart: count)`. The mask uses the text's current layout and measures each line's band once per timeline. It is installed only when the view has no other mask, and removing the keyframes removes it.
- `<track>Curve:` gives one track its own curve for all its segments, overriding `curve` and `curves` for that track (`strokeStartCurve:`, `opacityCurve:`, `xCurve:`, `backgroundCurve:`, `colorCurve:` for `foreground`, `dashPhaseCurve:` for `lineDashPhase`).
- `curves: ["easeOut", "linear", cubicBezier(…)]` eases each segment separately (one per gap between keyframes; the last repeats), like a CSS per-keyframe `animation-timing-function`. `curve` sets one curve for all segments.
- `restart: value` replays the timeline whenever `value` changes, without rebuilding the view (`keyframes(width: [0, 300], duration: 2, restart: run)` with `run += 1` in a Replay button).
- `since: t` anchors the timeline at a moment of the host's media clock (`CACurrentMediaTime()` seconds, for example a transfer's start that a library puts in state) instead of the commit: a view created later, such as a list row realised again after scrolling, joins the timeline where it is (a repeating track keeps its phase, an ended one shows the view's own values),
  and `delay` counts from `t`. A changed `since` restarts the timeline from the new moment.

### Cube metrics

`cube(progress: p, direction: "right"/"left", settle: true)` rotates interactively between two children, outgoing then incoming, each on its own layer via `backface(false)`. The container's sublayer transform uses perspective 3500 with `rotation.y` ±π/2·p, `translation.x` ±w/2·p and `translation.z` −w/2·p.
The incoming face turns in from the side about its trailing edge. Opacities cross at (1 − p, p). `box: [x, y, w, h]` supplies the width, trailing edge and perspective centre.
A hosted `Media` face gets the same projection on its native layer. During a settle it holds exact midpoint poses for 1/240 s each because Core Animation can't interpolate near edge-on projections.
Faces can come from a keyed `for` loop, which is looked through along with its single-child rows. `progress` follows a drag immediately. With `settle: true`, a change from an intermediate value to 0 or 1 animates the transform (0.25 s easeInEaseOut) and opacities (0.25 s easeOut).

## Surfaces

### Corner details

`cornerRadius(n)` (`radius`, `corner`) and `clip()` to clip children to the rounded bounds.
- `cornerRadius(topLeading: 6, topTrailing: 6)` rounds only some corners (labels `topLeading`, `topTrailing`, `bottomLeading`, `bottomTrailing`; a corner not named takes the plain `cornerRadius`, else 0), so `.cornerRadius(18).cornerRadius(bottomLeading: 4)` is a bubble with a tail corner.
  In a right-to-left interface leading and trailing swap sides. The labelled form is the `corners` property, a record.
- Equal radii use Core Animation's masked corners (no extra layer). Unequal ones draw the fill and border as one shape sublayer and clip with a shape mask when `clip()` is set.
- `cornerRadius(10, curve: "continuous")` uses the continuous (squircle) corner curve of `CALayer.cornerCurve`; it applies when all rounded corners share one radius.
- App-trusted documents can pass `clamp: false` on uniform layer corners to keep the Core Animation radius when the frame is smaller than twice that radius.

`cornerRadius(n, curve: "drawn")` uses Core Graphics tangent arcs in place of a Core Animation corner, drawing the solid-colour box into its own layer at its laid-out size.
During size animations, the bitmap keeps its size, pinned to the leading edge and cropped to bounds. Surrounding transparent texels blend edges at fractional positions like a view backing store.
A background set or changed after the first render (state, theme) repaints the bitmap without reverting to square corners.
- Such a view is not flattened, except when it holds only text (through `if`/`for` groups), has one radius for all corners, opacity 1, no border and no effect but its shape. Then the fill and the glyphs are drawn into one bitmap in the window's colour space, and boxes with the same colour, radius, size, scale and texts share that bitmap (a 2 MB cache).
- Otherwise boxes with the same colour, radii, size and scale share one fill bitmap (a 2 MB cache) and the text is a layer over it, so a list of count badges costs one image per distinct badge.
- Use it for count badges (`cornerRadius(height / 2, curve: "drawn")`) and other boxes whose edges must match a filled Core Graphics path: a Core Animation corner differs from it by up to 26/255 on the edge.

`cornerRadius(n, curve: "path")` (also with per-corner radii) rounds the box with a path instead of a Core Animation layer corner, even when all radii are equal: a solid background is a filled shape layer, a gradient is masked by the path, and with `clip()` the content is clipped by a `CAShapeLayer` mask.
Its radii are not capped at half the shorter side: when two corners on one side need more than that side, they are scaled down together, so four equal corners stop at half the height (as `CGPath(roundedRect:)` does) and a top-only or bottom-only radius stays whole up to the full height.

### Gradient details

`gradient(colors: ["accent", "purple"], angle: 90, stops: [0, 1], type: "radial")` fills the background with a linear gradient (angle in degrees, 0 = left to right, 90 = top to bottom) or a radial one, following `cornerRadius` (also `curve: "continuous"`). `locations:` is an alias of `stops`.
- `start: [x, y], end: [x, y]` instead of `angle` gives the axis in unit coordinates of the element (0 to 1, y down), exactly as a `CAGradientLayer`'s `startPoint`/`endPoint`: `start: [0, 1], end: [1, 0]` runs bottom-left to top-right whatever the aspect ratio. An angle can't express such a corner-to-corner axis.

`gradient(type: "conic", colors: [...], locations: [...], center: [x, y], startAngle: a)` is an angular gradient (`CAGradientLayer` type `.conic`) around `center` (unit coordinates, y down, default `[0.5, 0.5]`), starting at `startAngle` (radians, default 0, from +x towards +y in the element's unit square).
The layer's `endPoint` is `center + (cos a, sin a) / 2`, so the on-screen angle is exact on a square and for multiples of 90°. `gradient(type: "conic", colors: c, center: [0.5, 0.5], startAngle: 0)` is a conic layer with `startPoint` (0.5, 0.5) and `endPoint` (1, 0.5); `start:`/`end:` (without `startAngle`) give both points raw.
Its colours, stops and start angle animate with the `gradientColors`, `gradientStops` and `startAngle` keyframe tracks; `rotation` keyframes turn the whole element instead.

`gradient(colors: ["#7FA381", "#FFF5C5", "#336F55", "#FBE37D"], type: "wallpaper", phase: p)` is the animated wallpaper gradient: four colours swirled on a 16 px image scaled to the frame.
- Changing `phase` (any integer; step it by one per event) morphs over 0.5 s with a spring curve: 30 fps frames computed once at the change and played by Core Animation, with no main-thread work while it plays. `duration:` overrides 0.5. Colour or size changes redraw without animation.
- With one colour it is that colour (opaque). With two it is a linear gradient (`rotation:` in degrees, 0 = the first colour at the top; nine stops interpolated in device RGB, the angle corrected for the aspect ratio).
- `pattern: "name"` adds a pattern image over it: `softLightBlendMode` at `intensity` % (sign ignored), or opaque and unblended when `invert` (default: the dark theme) or with one colour. It is tiled across the width at `max(500, height)` when there are several colours, aspect-filled otherwise;
  `patternSize: [w, h]` overrides the image size in points (default: pixels / backing scale). `colors: []` with a pattern draws only the pattern.
- `canvas: "screen"` lays the wallpaper out for the screen (the LoomView's size) instead of the element, anchored at the element's top-left and clipped to the element and its corners; `canvas: [w, h]` gives the size (at most 16384). A screen resize re-lays it out; the tiles stay capped at 256.
- Without `colors` it draws the background the host theme supplies.

`gradient(type: "shimmer", colors: [base, shine], band: 320, duration: 1.5, vertical: false, static: false, within: [w, h], at: [x, y], outside: color)` is a loading shimmer: `base` fills the view and a band, transparent → `shine` → transparent, sweeps across it (`position` additive from 0 to the area's size + band, easeOut, repeating forever, phase-locked to absolute time,
so every shimmer moves in step). Nothing runs on the main thread while it plays.
- The band is a bitmap (band x 16 px at scale 1, stretched). A third colour is the bitmap's own fill (default `base`; `"clear"` gives a band over nothing).
- `vertical: true` sweeps top to bottom, with a 250 pt band by default. `static: true` runs a 0.7 s sweep every 2 s as one repeating group, with no timer.
- `within: [w, h], at: [x, y]` make the band cross a `w x h` area of which this view is the part at `[x, y]`, so separate skeleton blocks share one sweep.
- `cornerRadius` rounds it with a Core Graphics drawn corner mask. `outside: color` instead keeps the shimmer square and paints `color` outside the rounded rect (the shape cut out of a `color` foreground); `"clear"` leaves it square.

### Mask details

`mask("circle")`, `mask("capsule")` or `mask(image: "name")` keeps only the inside of the shape or the image's alpha. `mask("")` removes the mask.
- `mask("shimmer")` is a text shimmer (for "thinking" text): a band of full alpha over 35 % alpha sweeps left to right every 1.6 s (easeInEaseOut, forever, Core Animation only). On a `Text` it also covers the glyphs' 2 x 3 pt overflow.
- `mask(["value": "thinking", "period": 1.0])` (or `mask("thinking")`) sweeps a soft band over the view whose alpha goes full → 0.6 → full each `period` seconds (easeInEaseOut, forever, Core Animation only; the band is as wide as the view, at least 80 pt). `"alpha"` and `"band"` change the dip and the band width; the same record keys tune `"pending"`.
- `mask("pending")` is a pending-value shimmer: the view at full alpha with an 80 pt band dipping to 30 % that sweeps left to right every 1 s (easeOut, forever, Core Animation only), over the view's bounds.
- `mask(path: d, stroke: w, cap: "round", join: "round")` (or the same record, `mask(["path": d, "stroke": w])`) keeps only an SVG path in the element's own points (y down, not fitted to the frame, unlike `Path`), stroked `w` points wide (`cap`/`join` as `lineCap`/`lineJoin`; default butt and miter) or, without `stroke`, filled.
  `fillRule: "evenOdd"` with a rect plus a rounded rect keeps only the outside (a cutout). It is one `CAShapeLayer` mask, kept while the record changes (the path is parsed again only when `path` changes).
  Its path and width animate with the `path` and `lineWidth` keyframe tracks (and its stroke with the stroke tracks), so a stroke that changes every frame can play on the render server. Path data that doesn't parse leaves the mask empty, hiding the view. Under `preventsCapture` it sits inside the capture mask and is static.

### Backdrop materials

`backdrop(blur: 20, saturation: 1.8, brightness: 0)` blurs and tints what is behind the view, inside its bounds (glass, vibrancy). Without `material`, `blur` and `saturation` are Core Image filters that differ from the system materials below.

`backdrop(material: "window", tint: "#00000040")` is the within-window `NSVisualEffectView` material reduced to its blur and saturation: a `CABackdropLayer` with only `gaussianBlur` and `colorSaturate`, taken from a real view for the theme's appearance (radius 30 at 1/8 scale, saturation 2.2 light and 2.4 dark), under a `tint` layer (black at 0.2 by default).
`cornerRadius` clips both, a frame `animation(…)` resizes them together, and a theme switch swaps the material. Each element clones the template into its own layer (no NSView), pooled by appearance. Other materials:
- `backdrop(material: "hudWindow")`, `backdrop(material: "titlebar")` and `backdrop(material: "popover")`: those `NSVisualEffectView` materials, reduced and tinted like `window`; with `blending: "behindWindow"` the whole view is cloned.
- `backdrop(material: "light")`: a real `NSVisualEffectView` with `.light` material and `.withinWindow` blending, not reduced: the backdrop with its own filters and the view's two tone layers (white at 0.3, then #f0f0f0 in `darkenBlendMode`), cloned per appearance like `window`. Its `tint` defaults to clear.
- `backdrop(material: "dark")`: a real `.dark` `withinWindow` `NSVisualEffectView` cloned likewise; `tint` defaults to clear.
- `backdrop(material: "ultraDark")`: a real `.ultraDark` `NSVisualEffectView` cloned likewise; `tint` defaults to clear. With `cornerRadius` it clips itself, so a pill needs no `.clip()` (a second clip thins the antialiased edge).
- `backdrop(material: "menu")`: a real `.menu` `withinWindow` `NSVisualEffectView` cloned like `light`, tone layers included; `tint` defaults to clear. `appearance: "dark"` or `"light"` takes the material for that look instead of the theme's (any material; `blending: "behindWindow"`: `surface`).
- `backdrop(material: "selection")`: a real `.selection` `withinWindow` `NSVisualEffectView` cloned like `menu`, tone layers included; `tint` defaults to clear. The frosted circle behind a selected or hovered item (the reaction picker's selected emoji and show-more button).
- `followsWindow: true` shows the flat template of an inactive `NSVisualEffectView` while the window is not key, and the live one again when it becomes key (captured per material and appearance on first need, the live one if capture fails; window-style materials' default tint is clear while inactive; only work on key changes).

`backdrop(material: "variableBlur", blur: 1, fade: "bottom", edgeSize: 80)` is a variable blur: a `CABackdropLayer` under the view's content with the private `variableBlur` filter at radius `blur` (normalized edges, captured at 1.5 px per point), masked by an edge curve: full blur, then a fade to none over the last `edgeSize` points toward `fade` (`"bottom"` for a top bar,
`"top"` for a bottom bar). The mask is capped at 2048 pt. macOS 26 feeds the mask through a `mask_source` sublayer, earlier systems through `inputMaskImage`. A frame `animation(…)` resizes it. Without the private classes nothing is drawn. Put the edge's colour fade (the 32-step smootherstep `gradient(colors:stops:)`) on a sibling above it.

### Glass details

- **Arguments.** The default tint is the palette background at `tintAlpha` (0.3); `tint` replaces it (`tintAlpha` then sets its alpha). `tint` may also be a list of sRGB components `[r, g, b]` or `[r, g, b, a]` (0...1), which keeps a host-sampled colour exact instead of rounding it through an 8-bit `#rrggbb` string. `appearance` (`"light"`/`"dark"`) forces one look;
  `"chrome"` forces dark when the `background` colour token has a lightness below 0.5 and light otherwise (chrome drawn over the screen background); otherwise the theme's. `shadow` and `border` are the fallback's shadow and 0.5 pt border (on by default). The radius is clamped to half the shorter side (`radius: 999` is a capsule); a size change follows the view's `animation(…)`.
- **`interactive: true`.** Mouse down springs the view (glass and children together) to 1 + 4 / its longer side (mass 1.36, stiffness 568, damping 39.7), a drag stretches it toward the pointer (up to 24 pt, scaled by the view's aspect ratio), and mouse up springs back (mass 2, stiffness 460, damping 21.8). The view's own press scale and press dimming are off.
  A blending group sends that press to the container's native glass element.
- **Clipping.** A glass view never clips its children or its own layer; `clip()` on it is ignored. `clip: true` clips the hosted glass itself to the view's bounds with the glass radius, so its outer rim and refraction stay inside the rounded rect.
- **Shape.** On a `Path` the glass (hosted, software or baked) is masked to the fitted path, so the app tooltip's bubble and arrow are one glass shape. The software fallback fills the tint along the path instead of a rounded rect, which `loom shot` draws.
- **`look: "baked"`** hosts no glass view: the glass is one bitmap drawn once per appearance, fill, radius and scale (a rounded rect in the tint over white, or over dark grey when dark, with a dark `appearance` and no `tint` giving translucent black; a top-lit 1 pt rim and a hairline when `border`; a soft drop shadow when `shadow`).
  It is shared by every view with the same key and stretched as a nine-slice, so it costs no per-frame work and no memory per view. Use it for many small static glass shapes (cards, price pills, badges, ribbons).

`glass(…, interactive: true, ancestorPress: true)` lets the nearest tappable ancestor's press drive this glass when no interactive glass encloses the pressed view: a 64 pt `onTap` hit area around a 40 pt glass capsule springs and stretches the capsule (with everything inside it) from anywhere in the hit area. The ancestor gets no press dimming.
Only direct children (through `if`/`for`) are considered; the first flagged one wins.

### Particle details

- `particles(birthRate:, lifetime:, lifetimeRange:, velocity:, velocityRange:, direction: -90, emissionRange:, spin:, spinRange:, scale:, scaleRange:, scaleSpeed:, alphaSpeed:, alphaRange:, xAcceleration:, yAcceleration:, color:, colorRange:, image:, size: 8, x: 0.5, y: 0.5, width: 1, height: 1, shape: "point"/"line"/"rectangle"/"circle", mode:
  "volume"/"outline"/"surface"/"points", renderMode: "unordered"/"additive"/"oldestFirst"/"oldestLast", cells: [[…], …], duration:)` emits particles from the view (angles in degrees, `x`/`y`/`width`/`height` as fractions of the frame, no `image` = a soft dot). `cells` gives several particle kinds, each a record of the same keys.
  `duration: seconds` makes the emitter one-shot: it emits that long when it appears or its options change.
  In a view with an effect budget (plugins) every Core Animation emitter is one-shot: at most 0.5 s of emission, 300 particles per burst, lifetime plus lifetimeRange at most 2 s,
  and up to 4 bursts per user action (the first 4 of a newly shown view are free), so a timer can't keep one going.
  `colors: […]`/`times: […]` keyframe colour over life on both engines (see hosting). `engine: "spritekit"` adds `scales: […]`, `alphas: […]` with `times: […]` (keyframed over a particle's life), `count` (particles to emit, 0 = endless), `rangeX`/`rangeY` and `field: "vortex"/"noise"/"turbulence"/"radialGravity"/"drag"/"gravity"` with `strength`.

`particles(style: "spoiler", revealed: r)` is hidden-media dust: an emitter with its behaviours and wandering attractors over the view's bounds plus 20 pt on every side (clip the media to keep it inside), birth rate 0.02 per square point. Its non-transparent children (pills over the media) cut holes in the dust with their own corner radius, recomputed after every layout.
`revealed` fades it out over 0.3 s linear and freezes it; hiding fades it back over 0.4 s linear; created revealed, it is invisible and frozen. It plays while the window is key or can never become key, like text spoilers. Untrusted documents keep at most `particles` live specks.
