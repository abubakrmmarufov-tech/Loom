# Windows, drawers and child documents

The last part of the host guide after `hosting` and `hosting-surfaces`: glyph masks and released views for native renderers, presentation hosts, drawers, window overlays and window transitions, documents placed inside other documents, and documents in a plain layer.

[Native renderers](#native-renderers) · [Windows](#windows) · [Child documents](#child-documents) · [Layer hosts](#layer-hosts)

## Native renderers

### Glyph masks for native renderers

A native renderer that needs a glyph shape the document chose (a refraction source, a mask) reads it from its element instead of drawing text itself.

The document puts the text and a font record into the value the control already reads (a property of its element or a record the host hands it), for example `["glyph": digit, "font": ["size": 34, "weight": "bold", "design": "rounded"]]`, and the control calls `LoomGlyphMask.make(text, font: record["font"], scale: backingScale)` when it changes.
It returns the glyph outlines filled white on black as an 8-bit grey bitmap (`bytes`, `width` × `height` pixels, rows top to bottom, no padding) and `rect`, the bitmap's frame in points around the text's horizontal centre and baseline (y down), padded 2 px and snapped to pixels. Upload `bytes` as an `r8Unorm` texture; masks are cached per text, font and scale.
The font record is the one `text.measure` takes (`size`, `weight`, `design`, `monospaced`, `digits`, `features`).

### Releasing a hosted view

`LoomView.releaseNative(id:)` (or `releaseNative(for: element)`) hands a live `Media` control's view to the host, for a flight into another window or surface: it returns the view and from then on Loom never sets its frame, opacity, transform, hidden state, mask or superview again, through updates, context refreshes, the element's removal and the `LoomView`'s teardown.
Loom strips what it put on the view (followed animations, its clip mask, followed opacity, the playback slot) at release, and the element stays empty while it lives; an element created later (the same `Media` shown again) gets a fresh control from the factory. The host owns the view: reparent it right away.

## Windows

### Presentation hosts

A host can render one subtree in a view of its own, to move, morph or fade it as a unit (a modal's container over its dim, a row flying to its destination): `LoomView.setPresentationHosts([(element, host)])` with a `LoomPresentationHost` the host creates and places (an empty list ends it).
- **Drawing.** The subtree draws in the host's layer with the element at its origin; the host gives the view its frame, usually `layoutFrame(of: element)` (the element's laid-out frame in the `LoomView`, before any projection) read after each update.
  With `host.followsElementFrame = true` the `LoomView` does it itself after every update while the host is its subview, sliding position and bounds with the update's curve when the update was explicitly animated (`animateNextFlush`) and setting them otherwise; a host lent elsewhere (a morph) is left alone.
  Hosted views of the subtree (`Media`, fields, glass) become subviews of the host in paint order, and its `aboveNatives()` views draw in the host's foreground plane above them, so a page `Media` can sit between a container's background and its header.
  The foreground plane exists only while the subtree has an `aboveNatives()` part, and a childless `Media` that paints nothing has no layer of its own, so a plain container costs one layer plus its hosted views.
- **Clicks.** Over a painted `aboveNatives()` part of the subtree the click goes to the `LoomView`, which hit-tests the element as usual (keep the host at the element's frame while it takes clicks); elsewhere it reaches the host's hosted views; over the subtree's other layers it falls through to the views below the host.
- **Accessibility.** Hosted views keep their place in the `LoomView`'s accessibility children; the host view itself is not an element.

### Navigation stack and swipe back

Use `LoomNavigationController(root:)` for a stack of screen objects. `push(_:)` promotes an existing instance without duplicating it, `pop()` keeps the last page, and `popToRoot()` returns the removed pages. The stage hosts the page and its backdrop. Build a `LoomTransitionPlan` with the stage geometry and page metrics, then run `stage.transition` for push or pop.

For a preloaded stack, use `navigation.push(contentsOf: [parent, detail]) { top in … }`. The stack applies normal push identity rules in order, then calls the closure once with the final page and implicit actions disabled. Attach only that page using the host’s immediate display path.
Skip explicit transitions. An empty batch does nothing. Omit the closure to prepare the stack before mounting the host.

Route a horizontal gesture through `LoomSwipeTracker.fingerDelta` with the device and interface directions. For back, begin a `LoomSwipeBack` with the active and previous pages. Feed the tracker's distance to `update` and the returned displacement to `settle(at:)`.
On release use `shouldCommit` with a positive stage width. Fling projection follows the chosen direction. On cancellation call `cancel` and keep the stack. On commit pop once, pass the previous page's current logical x as `interactiveX`, and remove the underlays when handing off to the transition.

### Sheets and anchored popovers

Present a sheet with `LoomModalView.present(body, size: desired, in: parent, style: .init(sheet: .bottom), appear: .alpha)`. Choose `.top`, `.bottom` or `.center`. A sheet shrinks to fit its parent and restores its requested size when there is room. Call `modal.resize(_:animated:)` when the content's preferred size changes.

`modal.setFooter(footer, height: 48)` keeps the body at full height and floats a separate Loom document above its bottom edge. The first scroll adds the footer height to the latest bottom inset, including changes made while the footer is visible. A document with explicit content insets owns its own clearance. Remove the footer with `modal.setFooter(nil)`.

`source.presentPopover(content, at: "button", size: size, edge: .below)` returns a `LoomModalView` for an attached source and a visible element. Supply an unattached content document. Use `.above`, `.below`, `.left` or `.right`.
The popover flips to the roomier side when needed, fits the window, and keeps its arrow on the visible anchor as the document changes or scrolls. Set `arrow: false` to omit the arrow.

Pointer exit is independent of transient dismissal. With the default `closeOnMouseExit: false`, leaving the popover background keeps it open. Set it to true for a hover panel that closes after the pointer leaves its body.

Moving the host repositions the popover. Hiding the host or removing the anchor closes it. A transient popover also closes on outside clicks and when its window loses key status. Pass `transient: false` to keep it open.
The top popover offers key codes to `onPopoverKey` first. Return true for consumed keys. Escape falls through to `onEscape` and dismissal, and unhandled keys pass through to the responder chain. While an input method is composing text, all keys go to it.

### Noninteractive previews

Use `LoomModalView.present(preview, size: size, for: window, style: .init(dim: nil), options: .preserveFocus)` to preview while someone keeps typing. It attaches directly to the requested window without activating it or consuming the next implicit morph. All hits, including on the preview, pass through.
While attached, the preview's body and footer return nil from `firstTextInputResponder()` and `textInputResponder(id:)`. Bound secret fields also decline focus. While attached, `KeyEntry`, `TimePicker` and `CodeField` decline accessibility focus and reject focus through previously obtained responders.
Removing the preview restores normal focus handling. It installs no key handlers and leaves `hasModals(in:)` and Escape routing to the interactive presentation below it.

Close the returned handle explicitly when the preview ends. Window closure still removes it. This option keeps content inside the preview and disables the separate visual effect view, `.contentBelowBackground` and `.redirectMouseAfterClosing`, which would intercept input.

For a `LoomDocumentModal` preview that can be cancelled with Escape, set `traits.focus = nil` and `traits.handlesAllEvents = false`. Keep the defaults for `handlesEvents`, `redirectsMouse` and `contentBelow`.
The preview reserves Escape alone. Pointer events, Return, typing and accessibility navigation remain available to the window underneath. A regular sheet with `focus = nil` and the default `handlesAllEvents = true` still blocks interaction behind it.

### Drawer

`LoomDrawer(content: view, motion: .named("desktop", milliseconds: 230))` shows a `LoomView` the host built (its own document, trust, images, layers and libraries, such as a `.user` page from a package)
as a full-height panel at the leading edge (trailing in right-to-left) above another view, with a black scrim behind it: `drawer.present(in: window.contentView)`.
- The panel is `min(maximumPanelWidth, width - minimumGap)` wide (304 and 36 by default) and follows resizes; the child keeps its view, state, focus and anchors (`popoverAnchor(id:)`) through resizes and the slide. `replaceContent(_:)` swaps the page in place.
- It slides in on `motion.enter` while the scrim goes from 0 to `scrimOpacity` (0.32), and `dismiss()` slides back on `motion.exit` from wherever the slide is, then removes the drawer and calls `onDismiss`.
  `LoomDrawerMotion.named` knows `desktop` (cubic 0.16,0.72,0.24,1 in, 0.4,0,0.8,0.4 out), `easeInOut`, `easeOut`, and otherwise easeOut in, easeIn out; Reduce Motion (`LoomDrawer.reducesMotion`) makes both instant.
- Escape and a click outside the panel dismiss it; while it is open other key presses without Command are swallowed. Presenting a drawer removes any other drawer in the same view.
- The drawer is not a view: `drawer.view` is a `LoomView` rendering `DrawerLayout.loom` with the panel as a host-framed `Media` slot and the scrim as its layer background. It keeps the drawer alive while presented, so the host may hold the drawer weakly; `LoomDrawer.hosting(view)` finds it.
- The slide runs on the child's layer, so a test that pauses the child with `LoomTestAnimationClock` samples it frame by frame.

### Window overlays

- **Above the window.** `view.presentWindowOverlay(document, initialState:, images:, layers:)` puts a second document above everything in the presenter's window (over sibling native views such as a hosted card), clipped to the window content and event-less, at the presenter's theme (`syncTheme()` after a change) and at most its trust.
  It is removed by `close()` or when the presenter leaves its window. `overlay.rect(ofElement: id, in: source)` gives an element's rect of any `LoomView` in the overlay's coordinates, to fly a sticker from a grid tile to a card.
- **Driving a view outside the document.** `view.mirrorKeyframes(of: "content", onto: nativeView, holdsLastFrame:, completion:)` plays the element's `keyframes` on any `NSView` (a borrowed call view, a button in another window), in the same commit as the document's own: `x`/`y` move it, `scale`/`scaleX`/`scaleY`/`rotation` turn and scale it about its centre, `opacity` multiplies its own opacity,
  and the `mask` tracks clip it to a centred rounded rect in its own points.
  It replays when the element's keyframes change, `completion` runs once when the first run ends (not when it is stopped; with `completesWhenCut: true` also when Core Animation cuts it short, for a host whose teardown must not hang on it, such as a modal that removes itself at the end of its close),
  and `stopMirroringKeyframes(onto:)` removes every animation and the mask, so the view shows its own transform and opacity again. With `holdsLastFrame: true` the view keeps the last frame after the run until it is stopped (a borrowed view that is handed back later).
  The view's model values are never changed.
  `view.mirrorKeyframes(of:, onto: layer, flipped:)` plays them on a bare `CALayer` the same way (a sticker layer carried into a grid slot); `flipped` (default `true`) says the layer's superlayer y axis points down, as in a Loom document or a flipped view, and `stopMirroringKeyframes(onto: layer)` stops it.
  Give the tracks of a mirrored `keyframes` the same count; tracks with other counts are resampled linearly. Nothing is checked while no view is mirrored.
  A native layer's motion that has no document of its own lives in a small motion document (zero-size carriers with ids and `keyframes`, set by events): `LoomKeyframePlayer(bundled: "rows.motion", bundle: .module).play("focusPulse", [from], [.hold("focus", on: layer)], completion:)`
  sends the event and mirrors each carrier once; `.hold` keeps the last frame, and `completion` runs once (at once when nothing played).
- **Across windows.** `LoomOverlayWindow(document:, screenFrame:, level:)` is a borderless, transparent, click-through window for a transition between two windows; `show(above: target)` orders it at the target's level without a flash.
  `LoomOverlayWindow.screenFrame(spanning: [sourceRect, windowFrame], margin: 100)` is the union grown by `margin` and cut to the one screen that holds every rect's centre, or nil when none does (fall back to `LoomWindowPop`); `spanning(_:)` is the plain union.
  `borrow(view, at: frame)` moves a live native view (a call's video or Metal surface) into it without re-creating it; `borrow(view, into: "content", completion:)` places it at that element's frame and mirrors the element's keyframes onto it, holding the last frame.
  `giveBack(view)` returns it to its superview, frame and place (or as its window's content view), `giveBack(view, to: window)` makes it `window`'s content view with screen updates held until the next flush (no frame without it), `release(view)` only takes it out,
  `finish()` gives every borrowed view back and orders the window out but lets the runs it started on other windows' views play out, and `close()` (cancel) also stops every mirror.
  `mirror("sourceControl", onto: button)` drives a view of another window from the overlay's document; `beforeNextWait { … }` runs once before the main run loop next waits (after the current event's updates have drawn).
- **Fallbacks.** `LoomOverlayWindow.reducesMotion` reads Reduce Motion. `LoomWindowPop.show(window, content:)` fades the window in over 0.2 s while its content shrinks from 1.04 over 0.3 s, `hide(window, content:, completion:)` grows it to 1.04 while fading out over 0.3 s, then orders it out and restores alpha; with Reduce Motion they only fade.
  `fadeInTitlebar(of: window)` fades the traffic-light buttons and title in over 0.2 s.
- **Snapshots of other views.** `LoomSnapshotImages.capture(view, maximumPointSize: 72)` renders a view of any window once into a `CGImage`; `LoomSnapshotImages` serves such images by name (`set(image, for: "source")`, with an optional `fallback` source) to `Image("source")`.
- **A window transition.** A document that samples analytic springs (`motion.springSamples`, `motion.springSettle`, the `stdlib` topic) into linear keyframes, with `width`/`height`/`cornerRadius`/`shadowOpacity` tracks on a bubble and its shadow (the shadow path follows them), and the `mask` tracks on the element whose keyframes the borrowed content mirrors,
  reproduces a sampled Core Animation window transition frame for frame; tracks take up to 512 keyframes (about 4 s at 120 Hz).

## Child documents

### Child document views

A screen can place another document as one of its views, with its own runtime, state, handlers, pointer state, clocks, image source, hosted layers and native views:
the host registers it once, `view.childDocuments["wallet.card"] = LoomChildDocument(document: card, trust: .user, context: cardContext, images: stickerFrames, layers: stickerLayers)`, and the document writes `Media("wallet.card", state: ["balance": balance, "title": title]).frame(width: 340, height: 200).id("card")`.
- The child is a `LoomView` the engine creates when the element appears, sizes to the element's frame and removes with it; it moves, clips and follows transitions like any hosted `Media`.
  Without a `.frame` height it is as tall as its document lays out at the given width; it keeps its view and state through theme changes and takes the parent's theme.
- `state:` (the `embedState` property) is a record whose fields are written into the child's state slots of the same names when the view is created and whenever a field changes (one update of the child per change); other child state is the child's own.
- The host reaches the child with `view.childView(id: "card")` (a `LoomView`): `runtime.handle(name, args)` calls its `on` handlers and `runtime.value(of:)` reads its state, synchronously.
- The child runs at the lower of `LoomChildDocument.trust` (default `.user`) and the parent's trust, and sees only the context, libraries, images, media and layers given to `LoomChildDocument`, never the parent's. `configure` runs on each new child view for anything else (a pointer-transform reference, a native-control factory).
- The child is a hosted view, so it follows its ancestors only when its `LoomChildDocument` opts in, with the same meaning as on a `LoomNativeControl`: `followsAncestorOpacity` (static `.opacity`, `withAnimation` and `.keyframes(opacity:)` on the `Media` or an ancestor fade the child), `followsAncestorMotion` (ancestor and own keyframes, springs and pager settles),
  `followsAncestorTransforms` (static and pointer 3D transforms of the ancestors, outside a natively hosted `ScrollView` as for any hosted view) and `hitPolicy`.
  The engine hosts the child `LoomView` in a plain container view that takes these transforms, masks and animations, so AppKit's layout of the child never resets them.
  With `drawsOutsideFrame = true` the child draws past its frame (a sticker's selection handle above the card) and its parts outside the frame take clicks: the parent routes a click outside the child's frame to the child's hosted views, or to the child where it has a tap or gesture there, before its own hit test.

## Hosted layers that move

A hosted layer takes its element's size at once, while the element's own layer may be springing to it. One whose own sublayers must move with the element adopts `LoomHostedMotionLayer`:
```swift
final class VideoMedia: LoomHostedMotionLayer {
    let layer = CALayer(), video = VideoLayer()
    func resize(to size: CGSize, curve: LoomCurve?) {
        LoomCurve.place(layer, in: CGRect(origin: .zero, size: size), curve: curve)
        LoomCurve.place(video, in: CGRect(origin: .zero, size: size), curve: curve)
    }
    func setShown(_ shown: Bool) { video.renders = shown }
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: CGColorSpace, theme: LoomTheme) {}
}
```
- `resize(to:curve:)` replaces the silent `layer.frame = bounds`: it runs when the layer is first hosted (`curve` nil) and whenever the element's size changes, with the curve the element's own layer takes (its `.animation`, or the structural one) or nil for an immediate change. The host sets the frame of `layer` and of every sublayer.
- `LoomCurve.place(_:in:curve:)` sets a layer's frame and animates its position and bounds from what is on screen on that curve; with nil it moves at once and drops a running move.
- `setShown(_:)` reports whether the layer is hosted in a `LoomView` whose window is on screen (not hidden, not fully covered). It does not depend on the key window, the viewport or `playsMedia`, so a live video can render in a background window. In a `LoomLayerHost` it follows `playsMedia`.
- A hosted layer whose content moves every frame without a re-render (orbiting stickers, a canvas the host steps) can shape its `Media` element's hit area by adopting `LoomHostedHitShape`: `takesPointer(at:)` gets the point in the element's own coordinates and answers whether the element takes it.
  It acts like `hitShape` for the cursor, hover, taps, presses, drags, menus and the click routing of raised views, so `Media("orbit").fillWidth().fillHeight().onPress { … }.aboveNatives()` takes only the points the host draws something under and every other click reaches the views below.

## A container around a library's view

A view that a library owns (a WebRTC renderer) must not have its own layer transformed or clipped. Return its control wrapped, and Loom places a container view around it:
```swift
view.media = { element, changed in LoomNativeContainer.wrapping(CallVideoControl(renderer)) }
```
`Media("video").scaleX(mirrored ? -1 : 1).cornerRadius(12, curve: "continuous")` then mirrors and clips the container; the library's view only gets its frame, always the container's bounds.
- A negative `.scaleX` or `.scaleY` mirrors about the centre, so the frame stays where it is, and turning it back restores the identity. `.cornerRadius` (with its `curve:` and per-corner flags, one radius for the rounded corners) follows the element's `.animation`, and a move or resize springs the container and the library's view together.
- `hitPolicy`, `frame(for:)`, playback, and the `followsAncestorOpacity`, `followsAncestorMotion` and `clipsToScrollViewport` choices are the wrapped control's; other control protocols are not forwarded. `followsAncestorTransforms` stays off. With `hitPolicy = .none` the container takes no clicks either.
- The wrapped control is `control` on the container. Don't use it in a view that sets `nativesFollowAncestorScale`, which would mirror a second time.

## Layer hosts

`LoomLayerHost` renders a document into a plain `CALayer` instead of an `NSView`, for components that callers embed as sublayers (a status badge, an inline emoji, a shimmer).
It drives the same pipeline as `LoomView` (runtime, layout engine, text system and renderer), so state, `on` handlers, `emit`, transitions and `.animation`, shimmer and other Core Animation effects, hosted layers and theme recolouring behave the same.
```swift
let host = LoomLayerHost(document: document, theme: theme, size: CGSize(width: 20, height: 20), layers: makeStatusLayer, trust: .app)
parent.addSublayer(host.layer)
host.set("emoji", .string(id))
host.onEmit = { name, args in … }
```
- **Lifetime.** `layer` holds its host weakly: keep the `LoomLayerHost` alive as long as its layer is shown. The host's root layer has `anchorPoint` zero; place it with `position` or `frame`.
- **Init.** `init(document:theme:environment:initialState:size:libraries:images:layers:trust:scale:startsSources:rendersInitially:hostTextRegistry:)`, or `init(document:context:…)` with a `LoomUIContext`. `scale` defaults to the main screen's;
  set `host.scale` when the layer moves to another backing scale. With `rendersInitially: false` nothing renders, not even after setting `size`, `theme` or state, until `updateNow()`.
- **State and actions.** `set(_:_:)`, `publish(_:_:)` (any thread), `value(of:)`, `handle(_:_:)` runs an `on` handler, `onEmit` receives events the document doesn't handle.
  Changes render on the next main-queue turn, or at once with `updateNow()`; `hasPendingUpdate` tells whether one is waiting. `onUpdate` runs after each pass.
- **Sizing.** The document fills `layer.bounds`: set `host.size`, or the layer's `bounds`/`frame` (the host re-lays out in the layer's `layoutSublayers`). `intrinsicSize` is the document's natural size (measured with an unbounded proposal, or `fittingWidth` wide) after each pass, and `onIntrinsicSizeChange` reports changes.
  With `sizesToFit` the host sets `layer.bounds` to that size itself. `fittingSize(for:)` measures any proposal.
- **Theme.** `theme` recolours in place when only colours change and re-renders otherwise. `backgroundToken` (default none) paints the root with a theme colour; the layer is transparent by default.
- **Hosted layers.** `Media` elements get `LoomHostedLayer`s from `layers:`/`hostedLayers`, as in a `LoomView`. Players stay paused until the owner sets `playsMedia = true` (for example while the owner's view is in a visible window) and pause again when it is set back.
  One hosted layer may move between two hosts that render the same `Media` name in turn (a back and a front plane): a host only removes a hosted layer that is still its own sublayer, so the order in which the two hosts update does not matter.
  A hosted layer or inline emoji media gets `hosted(in: nil)` because a layer host has no view; set `mediaVisibilityView` to the view that shows the host's layer (a row or cell view) and every hosted layer and inline media gets `hosted(in: thatView)`, now and when created later, so players that track window visibility through a view keep playing. Setting it back to nil hands them nil again.
- **Two planes.** One runtime can draw into two places, for content that passes behind and in front of something the owner draws in between (gifts orbiting an avatar).
  Reading `host.foreground` makes every `aboveNatives()` subtree of the document draw into that separate layer, in the same coordinate space as `layer`; until then such a subtree draws in place.
  A foreground subtree is clipped only by its own `clip()` ancestors, never by the host's bounds, as it would be in place. A keyed element (and its hosted layer) can move between the two planes in one flush.
- **Slots in another document.** `LoomLayerHostSlot(plane:name:)` presents a host in another screen's `Media`: return it from that screen's `layers:` factory and set `slot.host`.
  `.content` holds `host.layer` at `hostFrame` (the slot's bounds when nil) and sizes the host; `.foreground` holds `host.foreground` and keeps it aligned with `host.layer` after every pass of the host; `.pointer` draws nothing.
  Every slot sets the host's `scale` to its screen's (except `.pointer`), reports `isShown` and calls `onChange` when its size, scale or visibility changes.
  For input, `hostPoint(_:)` converts a point of the slot into the host's coordinates; with `probe` set, the outer screen's hit test runs the host's `on <probe>(name, x, y)` handler and the slot takes the point when the handler sets the state slot of the same name to true;
  `deliver(handler, at: point, arguments)` runs `on handler(name, x, y, …arguments, time)` with the point in the host's coordinates and the current event's time, so the outer document's `onPress`/`onDrag` on the slot's `Media` reach the host's document in its own coordinates.
- **Clicks.** The host takes no events. An owner that wants clicks forwards them in the layer's coordinates: `takesClick(at:)` tells whether an element with `.onTap` (or a bound `Toggle`) is under the point, `click(at:)` runs it (with `tapPoint` arguments),
  and `element(at:where:)`, `element(id:)` and `frame(of:)` find elements and their frames.
- **Not supported.** Pointer, keyboard, focus, hover, press states, scrolling input, text selection, accessibility, native controls and native `Media` views (`media:` factories),
  glass, shaders, charts' frame-driven animations, the fire timer, lazy lists (lists are built eagerly) and hosted players that wait for a visible ancestor (`playbackVisibleAncestorID`). Use a `LoomView` for those.

For a native layer whose frame must change, pass a Loom keyframe record to `LoomHostedKeyframes.run`. With `absolute: true`, paired x and y tracks set the anchor position in the parent, width and height set zero-origin bounds, and matrix (six affine or sixteen 3D entries per sample) or scale sets the transform. Each track gets a key under the supplied prefix, even a lone opacity track.
Use the same since and times for synchronised layers. Without absolute, x and y remain additive.

When a hosted run starts, its completion runs once when the last scheduled track ends or is interrupted. A held last frame releases the callback after that first stop. If the run returns false, the host handles cleanup directly. A timeline curve controls the whole run. Without one, a track’s own curve takes precedence over segment curves and the default curve.

For a hosted layer, `clip` reads corners and animation, `transition` reads transition ("fade"), duration and curve, and `sequence` takes decoded frames plus a record specifying frame, duration, repeat, since and offset in seconds. A zero duration holds the selected frame.
For gradients provide paired params.endX and params.endY and gradientStops (one list per sample, one value per color). For a host color interpolator supply params.color progress samples.

### Implicit motion in a hosted layer

Keep document transitions in `.animation`, `.transition` and `.keyframes`. When an existing platform binding owns a layer, use the element's Loom curve for related model changes.

```swift
LoomCurve.update(layer, properties: [.position, .opacity], curve: curve) {
    layer.position = target
    layer.opacity = visible ? 1 : 0
}
```

The changes commit together with automatic layer actions suppressed. Only changed properties in the list animate. A new target starts at the current presentation value. A nil or zero-duration curve snaps the listed properties and cancels only their keyed animations. Pass nil for reduced motion. For frame changes alone, `LoomCurve.place(_:in:curve:)` updates position and bounds.
