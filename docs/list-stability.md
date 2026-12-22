# Stable lists

For building a list, read the `lists` topic (`loomc docs lists`): it opens with a searchable, sectioned list and these rules.

1. A lazy list is `ScrollView { List { for item in items key item.id { … } } }`.
2. Give the `ScrollView` a height: `.grow()` in a `VStack` to take the rest, or `.frame(height:)`.
3. Each loop iteration may produce several views. The row's top element is the outermost view an iteration produces for the row; `.sticky`, `.reveal`, `.section`, `.moveDisabled` and the row's `.id` go on it.
4. Section headers: either pre-flatten the data with header records and mark them `.sticky()`, or compare with the previous item (`i == 0 || key(item) != key(list[i - 1])`).
5. Keep every record of one list on one key set.

The rest of this page is how the engine keeps a list stable.

What the user is looking at in a Loom `List` never moves unless they move it. That holds while rows are inserted, removed, moved, measured or resized; while several animations overlap; while the user pans or flings; and while an animated scroll-to is in flight. This page describes how the engine keeps that promise and how it is tested.

Grids share the lazy list machinery. During reflow they keep the first surviving visible cell in the old reading order, including across column changes and moves. See [grid anchors](grids.md#keeping-a-cell-in-view) for deletion and edge behavior.

## The rule

Before an update is applied, the engine picks an anchor for every vertical scroll view. It applies the update and lays it out, then corrects the scroll offset so that the anchor is back where it was. The correction happens in the same pass and the same Core Animation transaction as the layout, so no frame ever shows the uncorrected state.

Which anchor is picked depends on where the scroll view is:

| State before the update | Anchor | Effect |
|---|---|---|
| `ScrollView(anchor: .bottom)` at the bottom | the bottom edge | the list stays pinned to the bottom and follows growing rows, typing indicators and widgets smoothly |
| any other scroll view at offset 0 | the top edge | new rows at the top push the content down, as at the top of a settings list |
| a held position (`setScrollPosition`) | that row, at that distance from the viewport top | until the user scrolls or the host navigates |
| anything else | the topmost visible row that kept its key and its order | nothing on screen moves; rows above it absorb the change |

- **Candidates.** A candidate is a realised row at least 0.5 pt tall that intersects the viewport and is not the pinned sticky header. Candidates are tracked as row elements, not indexes, because a keyed reconcile keeps the element of every row whose key survives.
- **Choosing the anchor.** After the update, each surviving candidate gets the rank of its new position. The anchor is the first candidate in a longest increasing subsequence of those ranks. A row that moved (for example the top row moved to the end) therefore never becomes the anchor, and its neighbours stay put.
- **During animations** the viewport used to pick candidates is the presented one: the model offset plus the content's running residual.
- **Clamping.** When content above the anchor shrinks and the offset clamps at 0 or at the bottom, the remaining difference animates. A held position whose target clamps is rebased to the row's actual place, so a later page load never yanks it.
- **Every settle.** The same anchoring runs after an update, a scroll event and an idle prefetch pass. Rows realised above the viewport with heights other than the estimate are compensated in the pass that measures them.
- **Horizontal lists** anchor on a row index and offset.

## Motion: every retarget is additive

Row-level geometry animations are additive residuals. Row level means layers placed directly in a scroll view's content, the rows of a `List` and the pinned sticky header. When a row's model frame changes in an animated update, the renderer sets the model to the target at once and adds

- `position`, from `(old + shift) − new` to 0, and
- `bounds.size` (height and width), from `old − new` to 0,

each on the structural curve (ease-out, 0.2 s) under its own key. `shift` is the offset correction of the update. So:

- The anchor gets a residual of exactly 0 and does not move.
- Rows that slide relative to it animate from where they are on screen.
- Rendered rows whose content position did not change still get the shift as a residual, so they stay where they are shown.
- Rows that are fading out move along with the content.
- **Settle passes** (idle prefetch, scroll events) can move the offset without an animation when they measure rows above. Every re-walked row then gets `(old + shift) − new` as a 0.2 s residual, so rows that only show through running residuals keep their place too.
- **Data-driven height changes animate.** An update that changes a measured row's height is structural and uses the host's structural animation. Rows measured for the first time don't count.
- **First motion is implicit.** A row that is not moving yet and has no anchor shift gets a plain `position`/`bounds` animation, which keeps the cost of one animated update low. As soon as such a row is retargeted (another update, an anchor shift, a settle correction or an instant model change), the remaining part of that animation is converted into an exact additive residual. Pinned sticky headers always use residuals.

Because the model is always the target and every residual is relative, superposition gives three guarantees without special cases:

- **Overlapping updates retarget.** A second update in the middle of an animation adds another residual. Positions stay continuous, and nothing restarts from a stale `presentation()`.
- **Growth keeps its top edge.** A row whose height animates while it also moves keeps its top edge exact: the position residual and half the height residual cancel.
- **Model jumps are invisible.** Instant model shifts (idle measurement, user scroll, width changes without animation) do not disturb running residuals.

The pinned header and rows realised for the first time get no residual. A layer that collects two or more residuals has them folded into one, starting from where it is shown, so bursts of updates don't pile up animations.

## Content residuals

The scroll view's content layer gets an additive `position` residual in three cases:

- **Bottom pin.** At the bottom pin the offset follows the new bottom, and the content gets a residual of the old offset minus the new one. Rows above a growing reply slide up while the reply's bottom edge stays on the viewport's bottom edge, and a new last row slides in from below. When the content was empty before, the first population appears at the bottom without motion.
- **Animated scroll-to.** `scroll(_:toOffset:animated:)` (also behind a document's `scroll.to` and `scroll.toOffset` on a vertical scroll) runs 0.35 s by default. A target further than one viewport away starts one viewport from the target. The model offset is the target at once, so a list that scrolls to the bottom is pinned immediately and rows that stream in during the scroll extend the target instead of making the animation stop short.
- **`reveal(id:)`.** Its near spring and far curve are additive too, so updates that land during a reveal do not snap it.

- **Updates during a scroll animation.** An update that lands while a scroll-to or a reveal runs suspends it: the content freezes where it is shown, the update anchors in that viewport, and the scroll resumes from there toward its target (shifted by the anchor correction; to the bottom, the target is the new bottom) for the remaining time on ease-out.
- **Reading the presented offset.** The offset on screen is computed from Loom's own record of the content residuals, not from `presentation()`, which does not yet include animations added in the current transaction. `LoomResidualCurve` evaluates `CABasicAnimation` timing curves and `CASpringAnimation` the way Core Animation does, to within 0.01 pt.
- **Trails.** Each content residual records the span of offsets it passes through until it ends. Realisation and the renderer's visible rect include the trail, so the rows being scrolled past exist.

The pinned sticky header gets negated copies of the navigation residuals, so it stays under the top inset while the content scrolls beneath it.

## Host-driven row motion (`LoomRowMotion`)

Some hosts own their list's diff and plan the motion of each update themselves, as TableView did. `LoomRowMotion` runs such a plan on a `LoomView`'s rows. One update is bracketed by `begin(view:removing:reshaping:targets:)` and `end(_:view:targets:)`; nested brackets merge into one motion.

- **Policy from a document.** `LoomRowMotion.Policy(document:)` reads `meta duration`, `meta curve` and `meta resizeTolerance`, and two state tables the document computes: `entryDirectives` (128 entries) and `clippingDirectives` (32). Without a document the motion is 0.2 s easeOut and does nothing.
- **Targets.** The host maps each row id to a `Target`: `LoomRowMotion.drawnTarget(of:view:root:presented:)` collects a row element's top-most render layers and the layers of the hosted `Media` views inside it, and `hostedTarget(_:root:presented:)` takes a hosted view that is the row.
- **Begin.** Captures every target's presented frame (in-flight motion and scroll glides included), the frames of its drawn and hosted layers, and the inner layers of rows in `reshaping`. Rows in `removing` are snapshotted. While a bracket is open the view keeps rows a viewport beyond its edges (`renderMargins.keep`), and restores the margin one duration after the end.
- **End.** The plan (`LoomRowMotionPlan`: `slides`, `resizes`, `fadeIn`, `fadeOut`, `enterOffset`, `anchor`, `clips`) and the row's facts index `entryDirectives`: bit 1 slides, 2 resizes, 4 the row was captured, 8 it has an enter offset, 16 it is hosted, 32 it fades in, 64 it also faded out. The directive says whether the row starts from its captured frame (1), enters from its offset (2) and fades in (4). Rows then get additive position animations (`tableRowResize.position`, or `historyRowEnter.position` when entering), hosted rows that resize get a bounds animation, inner layers of reshaped rows keep their place on screen, and a resized row whose `clippingDirectives` entry is true is revealed through a mask that follows its height. The anchor row's shift is applied to every target so it doesn't move.
- **Exits.** A row in `fadeOut` that has no target after the update fades out as its snapshot, above the rows, and the ghost goes when a row with the same id comes back.
- **Viewport slides.** `slideViewport(by:duration:timing:)` slides the view's layer additively (key prefix `loom.viewportSlide.`), and `followViewportSlides(_:)` makes another view (a floating header, an overlay of avatars) carry the same slides with the same start, including the ones running when it starts following.

- **Glide follows.** `LoomGlideFollower(key:)` keeps a layer outside a list's scroll content (a floating header) or inside it (a floating avatar) at a clamped function of the scroll offset while the list glides: `follow(_:path:origin:kinks:base:position:)` samples `position` at the glide path's offsets (`LoomView.glidePath(of:)`) and at the crossings of the clamp's `kinks`, and installs one additive keyframe track (`key`) that starts with the glide. A repeated follow along the same on-screen curve keeps the track and only compensates a moved model position (`key.shift`); `stop(_:)` removes both. `LoomGlideFollow.keyframes` is the pure part, for tests.
- **Hosted-node keyframes.** `LoomHostedKeyframes.run(_:on:key:timing:completion:)` runs a document's keyframe record on a layer the host mounted itself (an avatar node, a header view): the `.keyframes` vocabulary for `x`, `y` (additive position), `opacity` and `strokeEnd`, with `times`, `duration`, `delay`, `since`, `curve`/`curves`/`<track>Curve`, plus `timelineCurve` (one curve over the whole timeline, keys linear in between), `keep` (hold the last frame until removed; `completion` runs when it stops) and `strokeMask` (`path` SVG data in a `box`-unit square, `lineWidth`: a stroked mask whose `strokeEnd` the track draws, removed after the timeline, skipped on a layer that already has another mask; a run during the previous one replaces its stroke mask). The document computes the record in a handler, so the motion's shape, durations and curves stay in the document.
- **Presented geometry without a render server.** With `LoomLayerPresentation.evaluatesAnimations` on, motion reads presented frames and clip heights from the layers' own animations evaluated at the current time (basic, keyframe, spring and grouped position and bounds animations, uncommitted ones at their start, paused ones at their `timeOffset`) instead of CA's presentation layers. Tests turn it on and keep their work in one open transaction, so they assert the same frames with or without a render server; on a locked console CA drops animations at a commit and has no presentation layers. The app leaves it off.

Everything is added in the caller's transaction: no timers and no per-frame work.

## User input

- **Freezing.** A user scroll freezes navigation motion first: the presented offset becomes the model and residuals and reveals are dropped. The part of the presented offset outside the scrollable range stays as a short residual, so nothing jumps.
- **Finger tracking.** The event's delta then moves the content by exactly that amount. Rows keep their own residuals.
- **Bottom pin.** Whether the list sticks to the bottom is re-evaluated whenever the offset changes, by the user, a clamp or an anchor correction. A user scroll that leaves the bottom unpins the list, and reaching the bottom, or `scroll.to(id, "bottom")` from a document, pins it again.

## Elastic overscroll

A drag past an edge marks the scroll as overscrolled, so the stretched offset survives layout: above the top the offset stays negative, past the bottom it keeps its distance from the new bottom. Anchoring corrects an overscrolled offset without clamping it, and corrected offsets reach the host before they are read back from it.

## Lazy rows: reorder, reveal and offsets

- `.onMove` works on a lazy `for` (`List`, `List(.horizontal)`, `LazyGrid`). The dragged row is identified by its data index and the drop slot comes from a binary search on the row offsets. The move range stops at section headers and at rows with `.moveDisabled`; a drag realises the rows it crosses to find the ones that were off screen when it started. VoiceOver's Move Up and Move Down use the same data index.
- `LoomView.reveal(id:)` realises a row whose subtree carries that `.id` before scrolling to it. The first search evaluates the row template's `.id` expressions per item, following `if` branches. In app-trusted lists with 256–65,536 rows and one direct row-field ID on a static row template, a second search can build an index with O(items) work for subsequent lookups. Changes to the list values or display order invalidate the index. Other templates, duplicate IDs and resource-backed rows keep the per-item search. The row is laid out at its estimated or hinted offset, and anchoring keeps it in place as its neighbours are measured.
- `scroll.to(id, anchor)` from a document realises a lazy row carrying that `.id` the same way before it scrolls.
- `LoomView.contentOffset(of:in:)` gives the content y of the row carrying an `.id` inside one scroll, realising it the same way. Use it rather than `element(id:)` to scroll a section to the top, since `element(id:)` searches the whole tree and can return another element with the same id.
- `ScrollView(.horizontal, reveal: id)` over a lazy `List(.horizontal)` realises the column carrying `id` before layout, so a strip can reveal a selection far outside the realised range.

## Opening at an anchor

`LoomView.setScrollPosition(LoomScrollPosition(key:offset:))` opens a list with the row of key `key` at `offset` points below the viewport top, for an unread marker, a search result or a saved position. `scrollPosition()` returns the current position for navigation to save.

- The position is applied after the first layout of the update and again after every settle round. Rows around the target are realised and measured before the first render, so frame 0 already shows the row at its place.
- The position is held until the user scrolls or the host navigates. Measurements above the row, and pages loaded above or below it, are compensated in the same transaction.
- Finding an unrealised row by key evaluates the `for`'s key expression once per item, starting from the last index found.
- When the held row cannot reach its place because the content above or below is too short, the hold is rebased to where the row ended up, checked once the update has settled.

If a host list briefly contains duplicate keys, lookups fall back to a scan. Once the duplicates are gone, the next key lookup repairs the index and subsequent lookups reuse it.

## Morphing every row in one update

A host that changes the height of every row at once (a compact/expanded switch) keeps one row at a chosen place and animates the rest:

- `anchorNextUpdate(LoomScrollPosition(key:offset:), in: scroll)` holds that row at `offset` below the viewport top for the next update only. Unlike `setScrollPosition`, rows keep their motion: the offset correction becomes a row shift, so every row starts from where it is shown. The hold is released when the update ends.
- `updateNow(movingRows: duration)` runs that update with an ease-out structural animation of `duration`:
  - the anchor row (the held row, or the first row that was visible) morphs from its old frame to its new one;
  - every other row already has its final size and content and moves as part of one of two rigid blocks: rows above the anchor follow the anchor's top, rows below follow its bottom, so the list stays contiguous and no row stretches while it moves;
  - when the anchor row's height changes, the renderer keeps a snapshot of its old content (one image of the row, taken before the update) above the new row: both are clipped by the anchor's animated frame, the snapshot fades out and the new content fades in, so the anchor morphs instead of cutting while the rows below stay glued to its animated bottom;
  - rows that the shifted blocks put inside the viewport at the start of the motion are realised for the whole motion, so nothing slides in empty;
  - created views appear at their final frames with no appear transition; rows and views that leave fade out in 0.04 s beneath the live rows and hosted views leave at once; exits declared with `.transition` still run.
- The host only needs records for the rows that are visible at the start or the end of the motion: with the anchor's old and new frames it knows where each block starts.

A running glide keeps its velocity: the correction shifts its origin like any anchor shift.

## Row height estimates and hints

A lazy list estimates the height of a row it has not realised from the first row it measured, and corrects the offsets when the row is realised. Until some row is measured or hinted, a realisation round realises only the first row it needs, so a list of tall rows does not realise every row a default height would fit.

A host that already knows every row's height sets `LoomRuntime.rowHeightHint`, a closure from the list's `for` element and an item to a height (or nil). The runtime asks it for every row it has not measured: when the list is built, on a full keyed reconcile and for the rows an incremental edit adds. A hinted height counts as measured, so offsets, the content height and the scroll range are exact before any row is realised, and scrolling through unrealised rows never compensates. A realised row is still measured; if the hint was wrong, the measured height wins and the change animates like any data-driven resize.

## `ScrollView(anchor: .bottom)`

Chat-like scroll views open at the bottom, place short content at the bottom, and keep the bottom pin through layout. The prop is the existing `anchor`; on a `ScrollView` it does not change the layer's anchor point.

## Rules and pitfalls

- Key rows by a field that stays the same while the row's values change (`key item.id`). Anchoring, row state and move animations all follow keys; position keys (`key i`) make every insert look like a change of every row below it.
- Keep keys to the item's own fields. A key that reads the index or state makes every update fall back to a full keyed diff.
- Put long or paged content in a lazy `List` or `LazyGrid` inside a `ScrollView`; an eager `for` builds every row.
- A held `setScrollPosition` stays until the user scrolls or the host navigates; clear it (`setScrollPosition(nil)`) when the reason for holding is gone.
- A wrong `rowHeightHint` is corrected when the row is realised and animates like a resize; return nil rather than guessing.
- Use `contentOffset(of:in:)`, not `element(id:)`, to find a section inside one scroll.
- Horizontal lists anchor on a row index and offset, and sticky headers are vertical only.

## Testing

`Tests/LoomUITests/ListStabilityHarness.swift` (with `ListStabilityFuzzTests.swift`) is a seeded, headless fuzz harness. It runs `LoomView.content` on a fake clock (`speed = 0`, `timeOffset = t`, frames of 1/120 s, finished animations removed as Core Animation would).

| Stream | What it drives |
|---|---|
| top-anchored | spacing 0 or 4, with or without sticky headers |
| chat | bottom-anchored |
| streaming chat | a reply growing every few frames, typing rows, widgets that appear, resize and disappear, scroll-to-bottom overlapping updates, user pans, load-more at the top |
| open at anchor | measurements and page loads around a held row |
| elastic | drags past either edge with updates landing mid-gesture, also with hosted views that follow scrolling |
| trace replay | recorded `loom-list-trace/1` traces in `Tests/Fixtures/` |

Random operations: inserts, deletes, moves and resizes above, inside and below the viewport; same-key replaces and width changes; pans and flings with updates landing mid-fling; several updates within one frame; reveal and scroll-to-bottom.

Invariants, all at 0.5 pt:

- At the instant of an animated update, every visible row keeps its presented y.
- The anchor's model y does not change, the update adds no motion to it, and at rest its presented y equals the model.
- A pan or fling event moves every visible row by exactly the finger delta; during a fling the anchor's per-frame motion equals the momentum delta.
- Idle passes never move a visible row.
- Every realised layer's model frame equals its element's frame, and every element frame equals its row offset.
- At rest: presentation equals the model, there are no gaps or overlaps, no row in the viewport is missing, the pinned header is at its pin and no other layer has a sticky z order, and the bottom pin holds.
- Frame 0 of an open-at-anchor already shows the row at its target.

Trace replay groups events with the same `t_ms` into one update (animated if any event is), spreads `scroll` events over `duration_ms` at 120 Hz with fling deltas decaying by 0.9 per frame, and maps `scroll_to_bottom` to `scroll(_:toOffset:animated:)`. `pinned_bottom` windows are suspended while a user scroll has left the bottom; `reading_anchor` windows hold a position with `setScrollPosition` for their duration.

```sh
swift test --filter ListStabilityFuzzTests
LIST_FUZZ_SEEDS=2000 LIST_FUZZ_STEPS=200 swift test --filter ListStabilityFuzzTests
LIST_DEBUG=<top|chat|aichat|open|elastic>:<seed> swift test --filter ListStabilityDebugTests/testDebugStream
```

Nearby seeds share long stretches of operations, so when a run fails, count distinct failure classes rather than failing seeds.
