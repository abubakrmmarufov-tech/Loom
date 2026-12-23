# Animation

How changes animate: the model, curves and timing, enter and exit transitions, lists, size and content changes, shared elements, colour, transforms, keyframe timelines, motion driven by a gesture or the scroll position, Reduce motion and limits, and what tests see. Read it before you animate anything.

[Model](#model) · [Curves and timing](#curves-and-timing) · [Enter and exit](#enter-and-exit) · [Lists and structure](#lists-and-structure) · [Size changes](#size-changes) · [Content changes](#content-changes) · [Shared elements](#shared-elements) ·
[Colour](#colour) · [Transforms](#transforms) · [Timelines](#timelines) · [Gesture- and scroll-driven motion](#gesture--and-scroll-driven-motion) · [Reduce motion, limits and cost](#reduce-motion-limits-and-cost) · [Testing](#testing)

## Model

1. Nothing animates implicitly. A change outside the three sources below lands at once: a resize, a value from a source, a row reused for another item.
2. **An animated update:** `withAnimation(0.3) { … }` in an action animates every change the block makes, on every view that shows it.
3. **A view's animation:** `.animation(…)` on a view animates every change of that view, also changes the host makes. It wins over the update's curve for that view. While the window is live-resizing it doesn't run: the view lands at once, so it tracks the window edge together with its siblings and its hosted `Media`.
4. **Enter and exit:** `.transition(…)` on a view inside an `if` or a keyed `for` animates its appearance and removal. It plays when the update is animated or the view has its own `.animation`; otherwise the view appears at once.
5. Frame, position, size, opacity, transforms, colours, corner radius, border, shadow and blur animate. A change of text needs `contentTransition`; a change of structure needs a `transition`; a timeline needs `keyframes`.
6. Animations start from what is on screen, so an interrupted change stays continuous.
7. Everything runs in Core Animation on the render server; a running animation costs no main-thread work.
8. Tests see end states only.
9. Exact timings of the named transitions, content transitions and keyframe tracks are in the `effect-metrics` topic.

| To animate | Write |
|---|---|
| One state change, everywhere it shows | `withAnimation(0.3) { x = … }` |
| Every change of one view | `.animation(duration: 0.3, curve: "easeOut")` on the view |
| A view appearing or leaving | `.transition(.fade)` and an animated update |
| Rows inserted, removed or moved | the change in `withAnimation`, `.transition` on the row |
| A section that opens and closes | `.clip()` and `.animation` on the container, `.transition` on the children |
| A `Text` changing its string | `.contentTransition("textMorph")` or `"push"` on the `Text` |
| Children swapped in a container | `.contentTransition("fade")` on the container |
| A view moving between two places | `matchedGeometry("id")` on both |
| A view flying from one document into another | `flightSource` and `flightTarget` with `onFlight` |
| Colour only | `.colorAnimation(duration: 0.25)` |
| A pulse, a shake, a sequence | `.keyframes(…)` |

## Curves and timing

### animation

`animation(seconds)` · `animation(.spring)` · `animation(duration: s, curve: "easeOut", delay: d)` · `animation(spring: response, bounce: b)` · `animation(stiffness: k, damping: c, mass: m)`

    Circle().fill(.accent).frame(width: 24, height: 24).offset(x: on ? 120 : 0).animation(duration: 0.3, curve: "easeOut")

- `animation()` is 0.25 s. Named curves: `.spring`, `.bouncy`, `.smooth`, `.snappy`, `.interactive`, `.easeIn`, `.easeOut`, `.easeInOut`, `.linear`. A named spring keeps its own length; with `duration: s` it plays in `s` seconds.
- Springs take either `spring: response, bounce:` or the physical `stiffness:, damping:, mass:`. `springDuration: s, duration: d` plays `s` seconds of the spring in `d`; a playback duration of 0 disables the animation for that update.
- `cubicBezier(x1, y1, x2, y2)` is a custom curve wherever a curve name goes (`curve: cubicBezier(0.3, 1.4, 0.6, 1)` overshoots); `"cubic-bezier(…)"` works too.
- A curve can take its arguments itself, also before a `delay`: `.animation(.easeOut(duration: 0.3), delay: 0.1)`, `.animation(.spring(response: 0.4, bounce: 0.2))`.
- `delay` counts from the update, so staggered views keep exact spacing. Every argument can be an expression: `.animation(duration: 0.3, delay: i * 0.05)` staggers rows by index.
- A shared component takes the curve as a parameter (`component Box(x, m = nil) { … .animation(m) }`) instead of a fixed duration.

### withAnimation

`withAnimation(duration) { actions }` (`animate`): the changes inside animate with that duration (0.25 s by default), on every view without its own `.animation`. Using both on one view is not needed.

## Enter and exit

### transition

`transition(.fade / .pop / .slide / .bounce / .slideLeading)` · `transition("in|out")`

    if open { Text("Details").padding(12).background(.card).cornerRadius(8).transition(.fade) }

- How a view appears and disappears in `if` and keyed `for` changes. The timing comes from the view's `animation(duration:curve:)`, else the update's; without either the view appears at once.
- `"in|out"` names the two sides: appear `grow`, `springGrow`, `softGrow`, `fade`; exit `shrink`, `springShrink`, `softShrink`, `fade`. Either side may be empty (`"|shrink"`: exit only).
- Suffixes on a side: `/0.2` its own duration, `@0.5` its start or end scale, `+blur6` a blur, `+x20` a slide along x on exit: `"grow@0.9|shrink@0.9"`, `"fade|shrink@0.01+x20"`.
- `+x-120` and `+y8` on the appear side start the view that far from its slot and move it in with the side's curve, or the view's own `animation` (a spring stays a spring), while later moves of the kept view use that same animation; on the exit side they drift it away.
  The view's own scale and fade still play: `"springGrow@0.01+x\(centre - slot)|fade/0.2/easeOut"` springs a new button out of the centre and fades a removed one 0.2 s easeOut. Offsets are in screen points, not mirrored.
- `+below` on the exit side keeps the removed view under the views that replace it: after the update it is moved below the lowest live sibling whose `.id` shares its prefix (the id up to its last `_` or `-`), so a retiring `tooltip_3` fades under the new `tooltip_4`.
- `/0.25/easeOut` after a side's duration gives that side its own curve (`linear`, `easeIn`, `easeOut`, `easeInOut`, `spring`), so the two sides can differ while the view's `animation(duration:curve:)` covers both: `"fade/0.25/easeOut|fade/0.25/spring"` fades in easeOut and out on the soft spring. A side without a curve keeps today's timing.
- `slideRight`, `slideLeft`, `slideBottom` and `slideTop` (also `slideRightFade` and so on) on either side slide the view from or to that edge without a fade; `@distance` sets the travel in points (the view's own width or height by default) and `/0.4/spring` plays the soft spring: `"slideRight/0.4/spring|slideRight/0.4/spring"`. Hosted `Media` slides with its owner the same way.
- A `.fade` view with its own `animation(duration:curve:)` fades with that timing also in an update without `withAnimation`.
- The same `animation` moves the kept siblings to their new places.

## Lists and structure

Inserted, removed and moved rows of a keyed `for` (in a `List`, `LazyGrid` or stack) animate when the change is made inside `withAnimation` and the row has a `.transition`; the other rows slide to their new places. `"grow@0.9|shrink@0.9"` grows a new row from 0.9 scale and shrinks a removed one to 0.9 while it fades ([Enter and exit](#enter-and-exit)).

```loom
state items = [["id": 1, "t": "One"], ["id": 2, "t": "Two"]]
state next = 3
VStack(spacing: 8) {
    Button("Add") { withAnimation(0.25) { items = [["id": next, "t": "Row \(next)"]] + items; next += 1 } }.id("add")
    ScrollView {
        List(spacing: 0) {
            for it in items key it.id {
                Text(it.t).padding(12).fillWidth().background(.card).transition("grow@0.9|shrink@0.9")
                    .onTap { withAnimation(0.25) { items = filter(items, x => x.id != it.id) } }.id("row-\(it.id)")
            }
        }
    }.grow()
}
```

- Rows that appear because the user scrolls never animate.
- `meta structuralAnimation = 0.2` is read by the app's screen host, which then animates structural changes of every update. The engine itself does not read it (the default is no structural animation), so write `withAnimation` and `.transition` for motion that must work everywhere.
- A row without a stable key is re-created instead of moved (the `lists` topic, for).

## Size changes

**Expand and collapse.** Animate the change, clip the container and give it `.animation`, so its height animates and the new rows fade in:

```loom
state open = false
state lines = [["id": 1, "title": "Keyboard"], ["id": 2, "title": "Cable"]]
VStack(spacing: 0, alignment: .leading) {
    HStack { Text("Items").font(.headline); Spacer(); Image("chevron.right").rotation(open ? 90 : 0).animation(0.25) }
        .padding(12).fillWidth().onTap { withAnimation(0.25) { open.toggle() } }.id("toggle")
    if open {
        VStack(spacing: 0, alignment: .leading) {
            for line in slice(lines, 0, 50) key line.id { Text(line.title).padding(h: 12, v: 8) }
        }.transition(.fade).id("rows")
    }
}.fillWidth().background(.card).cornerRadius(10).clip().animation(0.25)
```

**A progress fill.** Two `Rect`s; the fill's width is a percentage and its own `.animation` animates every change, also one the host makes:

```loom
state step = 1
VStack(spacing: 12) {
    ZStack(alignment: .leading) {
        Rect().fill(.track).fillWidth().frame(height: 8).cornerRadius(4).id("track")
        Rect().fill(.accent).frame(width: "\((step + 1) * 25)%", height: 8).cornerRadius(4).animation(duration: 0.35, curve: "easeInOut").id("fill")
    }.fillWidth().accessibilityLabel("Progress").accessibilityValue("Step \(step + 1) of 4")
    Button("Next step") { step = min(step + 1, 3) }.id("next")
}.padding(16)
```

A frame change animates like any property: `.frame(height: open ? 200 : 80).animation(.smooth)`.

## Content changes

### contentTransition

`contentTransition("push" | "pushUp" | "pushNumeric" | "fade" | "textMorph" | "stream")` on a `Text` · `contentTransition("fade" | "pushFromLeft" | "pushFromRight" | "moveInFromTop" | "flip")` on a container

    Button { Text(following ? "Following" : "Follow").contentTransition("textMorph").id("label") }.onTap { following.toggle() }

- On a `Text` it animates a change of the text. `"push"` slides the new text in from the top (`"pushUp"` from the bottom), `"fade"` cross-fades, `"textMorph"` moves every letter the new text keeps to its new place while the others fade. The first text does not animate. `.contentTransition(m ? "textMorph" : "")` animates only some changes.
- `"stream"` reveals updated status text after the previous suffix fades. Common leading words on a single line stay visible, and updates to numbers briefly cross-fade. Reduce Motion disables this effect.
- `"pushNumeric"` pushes the full integer label in from the top when the value increases and from the bottom when it decreases. It uses a 0.2 s ease-out curve and respects Reduce Motion.
- Put it on the `Text`: on a title-form `Button("…")` it lands on the button, nothing morphs, and the compiler warns; use `Button { Text(…) }.onTap { … }`.
- On a container it animates a swap of its children (an `if`/`else` branch, a child whose `.id` changes); `"flip"` turns the old children away like a card. The push draws outside the container, so clip a parent: `ZStack { ZStack { page }.contentTransition("pushFromRight") }.clip()`.

## Shared elements

### matchedGeometry

`matchedGeometry("id")` (`matched`): when a view with this id disappears and another with the same id appears in one animated update, the new view moves and resizes from the old one's frame, and the old one goes at once.

```loom
state viewing = 0
state items = [["id": 1, "hue": 20], ["id": 2, "hue": 200]]
func open(id) { withAnimation(0.3) { viewing = id } }
ZStack {
    HStack(spacing: 8) {
        for it in slice(items, 0, 6) key it.id {
            if viewing != it.id { Rect().fill(hsl(it.hue, 45, 62)).frame(width: 80, height: 80).matchedGeometry("media-\(it.id)").onTap { open(it.id) }.id("tile-\(it.id)") }
            else { Rect().fill(.surface).frame(width: 80, height: 80) }
        }
    }
    if viewing != 0 { Rect().fill(hsl(first(items, x => x.id == viewing).hue, 45, 62)).fillWidth().aspect(1).matchedGeometry("media-\(viewing)").onTap { open(0) }.id("viewer") }
}
```

The tile and the full-screen viewer share `"media-\(id)"`, so the photo grows out of its tile and shrinks back when `viewing` changes in `withAnimation`; the tile draws a placeholder while it is open. The `recipes` topic (Media grid) has the whole screen with a grid, keys and tests.

### flightSource, flightTarget, onFlight

A flight carries a view from one document to another in the same window, such as a composer's text into the new message row of a history list.
- `flightSource("id")` marks where it starts. The host calls `LoomView.launchFlight("id")` (or `LoomFlights.launch` with a native view's frame and bitmap): the engine takes the view's window frame, corner radius and a snapshot, and waits up to `timeout` (1 s) for a target, optionally showing the snapshot in place (`parks: true`).
- `flightTarget("id", hold: s)` catches it. The first update that shows targets with this id which didn't exist at the launch hands every one of them the flight: the view is lifted above all documents of the window for `hold` seconds (0.5 by default) and follows its own frame, then goes back.
- `onFlight { … }` runs once per target, on the target or its nearest ancestor that has one (a list row can keep the state for a target inside a component), with `landing`: `x`, `y`, `w`, `h` (the source frame in the target's own points, y down), `r` (its corner radius), `tw`, `th` and `snapshot` (the snapshot's frame).
  It also has `anchors` (host points such as a text baseline, in the target's points), `content` (the target's `content:` rect), `union` (the content frames of all targets together), `count`, `index`, `since` (a media time for `keyframes(since:)`) and `ghost`, an image name that draws the snapshot.
- `flightTarget("id", content: [x, y, w, h])` names the part of the view the source turns into, such as the bubble or the photo inside a row that flies as a whole; it is the whole view by default. `standIn: true` puts the snapshot, cropped to each image, into the view's host-loaded images (a photo still decoding) and fades it out when the image shows pixels or `timeout` after the hold.
- The host picks how a parked snapshot goes away when nothing catches it: `drop: .fade` (0.15 s) or `.shrink(to:duration:fadeDuration:)` on the overdamped spring of the old send animations. `conceals: true` hides the source until the flight lands.
- For a host-driven flight, such as a reaction sticker following its own path, hide the replaced views with `LoomLayerConceal.hide(layers, key:, safety:)` and restore them with `LoomLayerConceal.show(layers, key:)`.
  The layers keep their layout and model opacity across document updates. The optional `safety` timeout restores them after that many seconds. Otherwise they stay hidden until `show`.
- The document writes the motion: keyframes from the landing geometry to zero on the target and on an `Image(landing.ghost)` placed in it. Everything is set up in the update that shows the target, so it is one Core Animation commit, and the flight costs no main-thread work while it plays.

```loom
state arrival = nil
state rows = []
for m in slice(rows, 0, 20) key m.id {
    ZStack(alignment: .topLeading) {
        Rect().fill(.accent).cornerRadius(14).frame(width: m.w, height: 32)
        if arrival && arrival.k == m.id && arrival.ghost {
            Image(arrival.ghost).contentMode("stretch").frame(width: arrival.w, height: arrival.h)
                .keyframes(opacity: [1, 0], duration: 0.1, since: arrival.since)
        }
    }
    .keyframes(x: arrival && arrival.k == m.id ? [arrival.x, 0] : [], y: arrival && arrival.k == m.id ? [arrival.y, 0] : [], duration: 0.3, curve: "easeOut", since: arrival ? arrival.since : 0)
    .flightTarget(m.unsent ? "send" : "", hold: 0.3)
    .onFlight { arrival = mergeRecord(landing, ["k": m.id]) }
}
```

## Colour

### colorAnimation

`colorAnimation(duration: s, curve: "easeOut", delay: d)` gives the fill and border colour and the shadow's opacity a curve of their own, with the same arguments as `animation`: `Rect().animation(.spring).colorAnimation(duration: 0.25)` springs the geometry while the colour cross-fades. Without `animation`, only these animate.

A text whose shadow shows a state, such as being covered, fades the shadow with `.colorAnimation(duration: 0.45)` while its frame and position snap.

## Transforms

### scale, rotation

`scale(s)`, `scale(x: sx, y: sy)` and `rotation(degrees)` transform the view about its `anchor` without changing layout: `Rect().anchor(.leading).scale(x: on ? 1 : 0)` grows from the leading edge. With `.animation` they animate; `offset(x:y:)` moves the view the same way (the `layout` topic). `rotation3D` and `transform` are in the `surface` topic.

## Timelines

### keyframes

`keyframes(opacity: [...], scale: [...], rotation: [...], x: [...], y: [...], times: [...], duration: s, repeat: true | n, autoreverse: true, delay: d, curve: "easeInOut", restart: value, since: t, phase: "global", offset: s, settle: s)`

    Image("bell").keyframes(rotation: [0, -15, 15, -10, 0], times: [0, 0.2, 0.5, 0.8, 1], duration: 0.5, restart: shakes).id("bell")

- All tracks of one call share one timeline; `times` are 0…1 key times (evenly spaced without them), `rotation` is in degrees, `x`/`y` translate. When it ends the view shows its own values again, so end on them.
- Tracks: `opacity`, `scale`, `scaleX`, `scaleY`, `rotation`, `x`, `y`, `matrix`, `maskRect`, `params` (numbers for a hosted control), `width`, `height`, `cornerRadius`, `blur`, `shadowOpacity`, `background`, `foreground` (`color`); stroke tracks `strokeStart`, `strokeEnd`, `lineDashPhase`, `lineWidth`; `path` for a path mask or a `Path`;
  `gradientColors`, `gradientStops`, `startAngle` on a gradient; `reveal: [from, to]` shows a `Text` glyph by glyph.
  `text` steps a `Text` through strings (below).
- `curve` sets one curve for every segment, `curves: [...]` one per segment, `<track>Curve:` one per track (`opacityCurve:`, `strokeEndCurve:`).
- `repeat: true` repeats forever, `repeat: n` n times; `autoreverse` plays back and forth.
- `restart: value` replays the timeline whenever `value` changes: `shakes += 1` in an action shakes the bell again. A changed argument also restarts it, and removing `keyframes` stops it.
- `since: t` anchors the timeline at a media-clock time (from a library), so a row created later joins it in phase.
- `phase: "global"` locks the timeline's phase to the absolute media clock: it starts now, `timeOffset` set to the current media time modulo the period (`duration`, doubled with `autoreverse`), so every instance pulses in sync wherever and whenever it appears (a list of live badges, rows scrolled in later), without a library supplying `since`.
  Add `offset` to stagger them by a fixed amount; `since` wins when both are given. Meant for `repeat: true` (or a repeat count, which then counts from when the view appears).
- `offset: s` starts the timeline `s` seconds in (the animation's `timeOffset`), so views that start together can run out of phase: `.keyframes(scale: [0.9, 1.1], duration: 2, repeat: true, autoreverse: true, offset: i * 0.7)`.
- `settle: s` eases what is on screen back to the view's own values over `s` seconds (linear) when the timeline stops, for `opacity`, `scale`, `scaleX`, `scaleY`, `rotation`, `x` and `y`; without it a stopped timeline snaps back. Playing bars stop with `.keyframes(scaleY: playing ? [1, 4] : [], duration: 0.4, repeat: true, autoreverse: true, settle: 0.25)`.
- `cornerRadius` animates the view's own corner radius; a view with a `shadow` keeps its shadow on the rounded rect that `width`, `height` and `cornerRadius` draw.
- A mask track clips the view and its native mirror to a centred rounded rect. `maskWidth`, `maskHeight` and `maskRadius` use the view’s own points. `maskX` and `maskY` move the centre.
  `maskCurve: "continuous"` (macOS 10.15 and later) and `maskCurve: "circular"` set the corner shape independently of the view. `maskInvert: true` keeps the area outside the rect so two views can swap places through a growing circle.
  The mask stays at the last values until the keyframes are removed: `.keyframes(maskWidth: [40, 300], maskHeight: [40, 200], maskRadius: [20, 10], duration: 0.4)` opens an iris.
- Every track takes up to 512 keyframes, so a spring sampled at 120 Hz (`motion.springSamples`) runs about 4 s.
- `text: [...]` on a `Text` steps its content through the strings on Core Animation (no document evaluation per step): `Text(c.text).keyframes(text: glyphs, duration: count(glyphs) * 0.045, since: start)` shows each string for an equal share of the timeline, or from `times[i]` to `times[i + 1]`.
  Every string is drawn once (shared between views with the same font, colour and size) in the `Text`'s own box with its own font, alignment and padding, so the view's string sets the size; the text shows again when the timeline ends. A new size, colour or theme redraws the strings and restarts the timeline unless it is anchored with `since`. Reduce Motion shows the plain text.
  The frames are whole strings: `glyphRange` doesn't apply to them, so a scramble runs on its own `Text` and the glyph piece fades in after it.
- `matrix: [[16 numbers], …]` (a 4×4 matrix row by row, as `transform(matrix:)`, or 6 affine numbers) runs a 3D pose on the view about its `anchor`, composed before its own transform like `transform(matrix:)`; perspective (`m34`) and pitch, yaw and roll all play on Core Animation.
  With `x:`/`y:` of the same length the offsets are folded into each frame after the projection (a screen-space move of the posed view), so a flight is one `matrix` track plus its centre path. Sample a pose function in an action once (121 frames for 0…1 in steps of 1/120) and hand the lists to `keyframes` with `times:` and `since:`; nothing is evaluated per frame.
- `maskRect: [[x, y, w, h], …]` clips what the view shows to a rectangle in its own layout space (its frame's top-left is 0, 0), after its `matrix` frames: the rectangle stays put while the view tilts and flies through it, as a card rising out of a slot below `y`.
  Use a large rectangle (`[-10000, -10000, 20000, 20000]`) for unclipped frames, and repeat a frame with the same key time to switch at once (`times: [0, 0.5, 0.5, 1]`); end on an unclipped frame, since the last frame's clip stays until the keyframes are removed.
- A hosted `Media` (a native control or a child document) whose control has `followsAncestorMotion` runs the `matrix` frames of its own and its ancestors' keyframes on its view (additively, about the element's anchor, flipped into the view's coordinates) and its own `maskRect` frames on a mask of its view's layer, with the same `since:` start.
  Like the other followed tracks they need a timeline that ends: `repeat` and `scrub` timelines are not followed.
- `params: ["width": [...], "speed": [...]]` drives numbers of a hosted control instead of a layer. On a `Media` whose control conforms to `LoomNativeAnimatedControl` the engine samples them on the display frame clock with the call's `times`, `curve`/`curves`, `duration`, `delay`, `since`, `offset`, `repeat` and `autoreverse`.
  It calls `apply(["width": w, "speed": s])` once per frame while they change: nothing runs per frame in the document, the frame clock stops when they end, and the last values stay.
  `events: [["at": 0.6, "name": "spin", "args": [7, 0.7]]]` calls `handle(event:arguments:)` once per run when the timeline passes `at` (0…1 of the first pass), so a diamond spins as it lands:
  `Media("transfer").keyframes(params: ["width": [34, 50, 18], "speed": [0.24, 6.5, 6.5]], events: [["at": 0.62, "name": "spin", "args": [7, 0.7]]], times: [0, 0.62, 1], duration: 1.1, since: start)`.
  Under Reduce motion the control gets the last values at once and no events. A changed argument or `restart:` runs it again; removing it stops it. A host test reads a sample with `view.controlParameters(id:elapsed:)`.
- `sampled: true` runs the `opacity`, `x`, `y` tracks and the `text` track of an empty `Text` on the frame clock as model writes, with Core Animation's interpolation; other tracks stay on Core Animation.
  Use it for hundreds of short tracks that are replaced together (a glyph rain cut short): replacing them commits no animations.
  It costs main-thread work per frame while tracks run and stops when they end; untrusted views and software snapshots keep Core Animation.
- `keyframes(sampled: true, timeline: ["since": t, "from": a, "to": b, "duration": d, "curve": c])` on a container retimes its sampled descendants without touching their keyframes.
  A key at `k` (second `k × duration` of its own track) plays at `t + d × curve⁻¹((k × duration − a) / (b − a))`, linear between keys, and the tracks end at `t + d`.
  Change the record (a new `since`, `from`, `duration`) to cut every descendant short at once; without a timeline above them the descendants keep their own `since`.
- `copies: [...]` (smear copies) and `fall: [...]` (an engine-sampled fall) are on the specialised page under Sampled glyph smears.

### speed, timeOffset, beginTime

`speed(s)`, `timeOffset(t)` and `beginTime(t)` set the view's animation clock: `speed(0)` freezes it, `timeOffset` moves it, `beginTime` holds its animations for `t` seconds.

### scrub

`scrub(by: progress)` (or `scrub(progress)`) drives the view's `keyframes` from a 0…1 value instead of time: `ScrollView(offset: $y)`, then `.keyframes(…).scrub(by: clamp(y / 200, 0, 1))`.

## Gesture- and scroll-driven motion

State that follows the pointer or the scroll position changes on every event, so it must not animate: write it directly, and settle with `withAnimation` when the gesture ends.

    state pos = 0
    Circle().fill(.accent).frame(width: 44, height: 44).offset(x: pos)
        .onDrag { if ended { withAnimation(0.3) { pos = abs(pos) > 80 ? (pos > 0 ? 160 : -160) : 0 } } else { pos = dx } }

- Updates during an `onDrag` render without animation, even on a view with `.animation`; the release update uses the view's curve.
- A header that collapses as the list scrolls is a function of `ScrollView(offset: $y)` (the `lists` topic); it follows the scroll with no animation.
- A timeline scrubbed by a value: `scrub(by:)` above.

## Reduce motion, limits and cost

### motion.reduced

`motion.reduced()` is a source that is true while the system's Reduce motion setting is on:

    import motion
    state reduce = false from motion.reduced()
    Text(title).contentTransition(reduce ? "fade" : "push")

`textMorph` already cross-fades while Reduce motion is on; other motion follows the document's choice.

### Spring samples

Pure functions of `motion` for keyframes sampled from analytic springs on a fixed clock (a window transition that must match a Core Animation original frame for frame): `motion.springRemaining(t, omega, damping)` is the part of the way left after `t` seconds (1 at 0), `motion.springImpulse(t, omega, damping)` a struck underdamped spring scaled to peak 1 (a bounce),
`motion.springSettle(distance, tolerance, omega, damping, rate, limit)` the seconds until it stays within `tolerance` (scanned back from `limit` in `1 / rate` steps), and `motion.springSamples(from, to, omega, damping, count, duration)` `count` values at even times ending exactly on `to`:

    import motion
    state open = false
    ZStack {
        let d = motion.springSettle(300, 0.2, 21, 0.84)
        Rect().frame(width: 40, height: 40).keyframes(x: open ? motion.springSamples(0, 300, 21, 0.84, ceil(d * 120) + 1, d) : [], duration: d)
    }

### Limits

Untrusted documents: animation and keyframe durations up to 10 s and 100 repeats, at most 300 live particles, 64 replicas, blur and backdrop radius 30. App and user documents have far higher caps.

### Cost

Curves, springs, transitions, keyframes, text morphs and counters run in Core Animation: nothing runs on the main thread while they play and nothing stays allocated after them. A change of state still re-evaluates what reads it, so avoid driving a timeline from a slot that changes every frame; use `keyframes` or `scrub` instead.

## Testing

Tests see end states only. `advance(ms)` moves the test clock for timers and mock replies, not Core Animation, and `element(id).frame` reads the target value at once, so assert where a view ends up (a fill at 75 % of its track), not the motion. `loomc shot` draws the end state too.

## Fixed frame tests

A host test can sample a document's keyframes and springs with `LoomTestAnimationClock`. Create a `LoomView` with `rendersInitially: false`, install the clock, change state at the chosen frame, then call `advance()` before taking each sample. A delayed shader starts its time at its own first frame. The hook is available in Debug and in Release builds compiled with `-DLOOM_TEST_CLOCK`.

```loom
state moved = false
Circle().frame(width: 12, height: 12).fill("red")
    .offset(x: moved ? 12 : -12).animation(.spring(response: 0.4, bounce: 0.2))
```
