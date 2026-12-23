# Text

Fonts, line height, truncation, alignment, selection, markdown, spans from code and from data, a search highlight, inline images and emoji, spoilers and animated counters. Read it when a `Text` needs more than a string and a font style; the font styles themselves are in the `theme` topic.

[Rules](#rules) · [Font and lines](#font-and-lines) · [Markdown](#markdown) · [Spans](#spans) · [Measuring text](#measuring-text) · [Text along a path](#text-along-a-path) · [Counters and rolling digits](#counters-and-rolling-digits) · [Secret text](#secret-text) · [Text field properties](#text-field-properties)


Use `text.containerSize(title, 13)` for the unconstrained [width, height] of a native text container including line padding. `text.drawingSize(title, 13)` includes trailing spaces without container padding. Both measurements use bounded caches that reset when host fonts change.

## Rules

1. Font, colour and line height inherit from containers: set them once on a parent.
2. A `Text` is as wide as its text and wraps when offered less; `lineLimit(n)` truncates after n lines.
3. A `Text` box includes the line spacing below its last line; don't pad it to compensate.
4. Rich text is either `markdown()` on a string or spans: `Text { Span(…) }` in code, `Text(spans: list)` from data.
5. Spans cannot hold `if` or `for`; build the list in an expression and pass `Text(spans: …)`.
6. `contentTransition` animates a change of text (the `animation` topic); `counter()` animates digits.
7. Strings count characters: `count`, `substring` and `lineLimit` work on what the user sees (the `stdlib` topic).

## Font and lines

### font

`font(.style)` with the theme styles (`.title`, `.body`, `.caption`, …), or `font(size: 13, weight: .medium)`. The single properties are `fontSize` and `fontWeight`.

### fontDesign

`fontDesign(.rounded)` (also `font(size: 20, weight: .bold, design: .rounded)`; `.serif`, `.monospaced`, `.default`) sets the system font's design. `.app` draws and measures with the font family the host installed for the app's text (`LoomTextMetrics.setHostFonts`), at the size and weight given, and with the system font when the host installed none.
At a backing scale of 1 it is drawn with font smoothing, as host-shaped text is, so a `Text` with `.app` and the same size and weight is pixel-equal to the host's own text at every scale.

### fontFeatures

`fontFeatures(["cv09"])` (also `font(size: 24, weight: .bold, design: .rounded, features: ["cv09"])`) turns on OpenType features by their four-letter tags: a character variant (`cv01`…`cv99`), such as `cv09`, the system font's alternate dollar sign, or a stylistic set (`ss01`…`ss20`). It inherits like `font`.

Tags that aren't four ASCII letters or digits are ignored, and a list with no valid tag inherits the parent's features. A process keeps up to 1,024 distinct feature lists; later new lists are ignored.

### kerning

`kerning(points)` adds that many points after every character, as `.kern` in an attributed string: `Text(address).font(size: 11.5).kerning(0.92)` lays out, wraps, truncates and draws with the kerned advances, so it matches host text built with the same `.kern`. `text.measure` and `text.clusters` take the same value as `kern` in the font record.

### lineHeight

`lineHeight(1.4)` makes every line box 1.4 × the font size tall, and `lineHeight(points: 20)` (`lineHeightPoints`) 20 pt, with the extra space split above and below the glyphs as in CSS. It inherits like `font`.

### bold, monospaced, lineLimit

`bold()`, `italic()`, `monospaced()` (SF Mono; `monospaced("digits")` keeps the system font with equal-width digits), `lineLimit(n)` (`lines`), `textAlign(.leading/.center/.trailing)`, `strikethrough()`, `underline()`.

### selectable

`selectable()` lets the user select the text (drag, double click for a word, triple click for a paragraph) and copy it with Cmd+C; `selectable("all")` selects the whole text on a double click.

### lineBreak

`lineBreak(.middle)` (`truncation`) puts the ellipsis in the middle of the last line (a file name keeps its ending); `.head` puts it first, `.tail` is the default. `lineBreak(.balance)` never truncates and wraps lines to even widths.
`lineBreak(.clip)` with `lineLimit(n)` keeps the first n lines where they wrap and adds no ellipsis, as a collapsed paragraph with a "More" link over its last line draws it; `text.measure` takes it as `"truncation": "clip"` with `"rendered": true`.

### firstLineIndent

`firstLineIndent(points)` reserves space before the first line.

### Text box height

A `Text` box is `lines × (lineHeight + spacing)` tall, the interline spacing added after the last line too (13 pt: 16 per line, 15 pt: 19, 18 pt: 23). With `lineHeight(…)` it is exactly its lines.

## Markdown

### markdown

`markdown()` on a `Text` reads `**bold**` and `[label](target)`. Links are drawn in the `link` colour and run the nearest `onLink` with `url` (the `input` topic).

    Text("Read the **terms** and [privacy policy](https://example.com/privacy)").markdown().onLink { emit("open", url) }

A link label can contain balanced brackets: `[Read [part 2]](guide)` displays `Read [part 2]` as one link. Inside a label, `\[` and `\]` give literal brackets without changing the nesting depth. Links do not nest: in `[see [part 2](guide)]` only `part 2` is clickable.

- `markdown("medium")` sets the weight of bold runs; `markdown(["weight": "medium", "color": "text"])` also their colour; `markdown("links")` reads only links.
- `markdown(["links": true, "linkColor": .accent])` reads only links and draws them in another colour (a theme token or hex) instead of the `link` token, in every theme; `linkColor` also works with `weight` and on `Text(spans:)`.
- `markdown(.rich)` adds `` `code` ``, `~~strike~~`, `*italic*` and `||spoiler||`; `\` escapes a marker.
- On `Text(spans:)` it reads the markers inside each span, keeping the span's style.

## Spans

### Spans

`Text { Span("Run "); Span("npm i").code(); Span(" now").bold().color(.red) }` · `Text(spans: list)`

- A span takes `bold()`, `italic()`, `fontWeight`/`weight`, `font(size:weight:)`, `fontSize`, `monospaced()`, `rounded()`, `code()`, `kerning(points)`, `color(…)`, `background(…)`, `pill(…)`, `strikethrough()`, `underline()`, `spoiler()`, `emoji(id)`, `image(name)` and `link(target)`.
- `Text(spans: item.parts)` reads a list of records with fields `text`, `weight`, `italic`, `mono`, `rounded`, `code`, `size`, `name` (a PostScript font name, as in `measureText`), `kern` (letter spacing in points, -100…100, as NSAttributedString `.kern`), `color`, `background`, `backgroundPadding`, `block`, `pill`, `strike`, `underline`, `spoiler`, `emoji`, `image`, `link`, `quote` and `style`.
- A host that still needs an attributed string or shaped lines builds them from span records with `TextSystem.attributedSpans(spans, font:, color:, theme:)` or `TextSystem.shapeSpans`, instead of setting fonts, colours and kerning itself.
A span's `style` names a host font style (`"appText.italic"`): the run takes the theme's native font for that style, its `style.weight` variant when the span has a `weight`, in place of the element's font with `weight`, `mono`, `italic` or `rounded` applied, so a host can carry the exact face of each run of rich text it hands over; a style the theme does not know is ignored.
- The paragraph is one text layout: spans add no layers or elements, and tests read only the plain `text`. At most 512 spans.
- Text with ranged styles from the host (message entities with UTF-16 `offset` and `length`) becomes spans with `textRuns(text, marks, base)`: map each entity to a mark record with its style fields, and the library hands raw text and entities instead of an attributed string (`stdlib` topic).

### Display text for ranged marks

A mark with a string `replacement` displays that string once in place of the marked source. Use this for a localized date, a custom label or an inline object. All offsets still refer to the original UTF-16 text. Keep the original offset or another stable identifier in the link target.

```loom
state starts = 1700000000
Text(spans: textRuns("When: D • Details", [
    ["offset": 6, "length": 1, "replacement": formatDate(starts, "long"), "weight": "medium"],
    ["offset": 10, "length": 7, "link": "details"]
]))
```

- A zero-length replacement mark inserts text between its neighbours. An empty replacement deletes its range. A style that intersects replaced text covers the whole replacement. Links and selections use the displayed text.
- Edits apply in source order, breaking ties in list order. An insertion comes before a replacement that starts at the same offset. An edit starting inside an earlier edit is skipped. A boundary inside a surrogate pair moves to its start.
- If the text needs more than 512 runs, the last run keeps all remaining text. Only marks covering that entire run apply to it, so a short link cannot extend into unrelated text. A spoiler covering any part of the combined run hides it all.
- Swift hosts can pass the same marks to `LoomTextEdits(text, marks: [(range: NSRange, replacement: String?)])`. Pass nil for a style. The result has `text` and one optional output range per input mark in `ranges`. Skip nil entries for invalid, conflicting or empty results. The initializer returns nil if the text or mark count exceeds the VM limits.

### Search highlight

Split the text around the query and style the match:

```loom
state name = "Sakura Foxes"
state query = "fox"
func at(text, q) = q == "" ? -1 : indexOf(lower(text), q)
func parts(text, q) = at(text, q) < 0 ? [["text": text]] : [
    ["text": substring(text, 0, at(text, q))],
    ["text": substring(text, at(text, q), at(text, q) + count(q)), "color": "accent", "background": "accent@0.15", "backgroundPadding": 0],
    ["text": substring(text, at(text, q) + count(q))]
]
Text(spans: parts(name, lower(query))).id("title")
```

`indexOf` gives the index of the first match, in characters. A span `background` is a rounded fill that adds 4 pt on each side; inside a word that opens a gap, so a highlight sets `backgroundPadding: 0` (`.background(c, padding: 0)` on a `Span`, 0…16 pt), which keeps the word's width.

### Block backgrounds and quotes

A span record with `background` and `block: true` joins neighbouring block runs of that colour into one rounded shape around their lines; give the `Text` 5 pt of padding. A record with `quote: ["id": "q1", "color": .accent]` makes its run a block quote with a bar on its leading edge. Geometry: the `metrics` topic.

For a preformatted block, set `mono: true` on each run and give each the same `quote` record. For example, `["id": "sample", "code": true, "header": "Swift", "link": "copy:sample"]` puts a tappable title above the code. The body keeps its own links. Omit the header link for an inert block.
Separate consecutive blocks with a newline and give each a distinct id to keep their headers and actions independent.

### Pill backgrounds

A span record with `background` and `pill: true` (`Span(title).pill(c)`, `.pill(c, padding: 6)`) draws a capsule behind each line of the run, as the native caption pills (a forum topic's title under a profile name): `backgroundPadding` (default 10 pt, 0…16) on each side of the run's rounded-up width, centred on it, from 2 pt above the line's box to the line height + 5 below that.
The capsule may leave the text box, so give the `Text` that much padding: `Text(spans: [["text": title, "background": "accent@0.2", "pill": true]]).padding(h: 10, top: 2, bottom: 3)`.

### Inline images, emoji and spoilers

`Span("#").image("icon.x")` draws a theme image inside the sentence. `Span("👍").emoji(fileId)` keeps the emoji's place for a custom emoji the host's image source draws (the `hosting` topic).
An emoji id with a colon that no inline media takes and the theme resolves as an image (`"theme:Icon_EmojiLock:white:0.8"`) is that image stretched into the emoji's box, so an icon keeps the placeholder's advance where `image` would take the icon's own width.
`||hidden||` with `markdown(.rich)`, or `Span("…").spoiler()`, hides the glyphs under animated dust until a click reveals them. The click runs the nearest `.onTextAction` with `phase == "reveal"` (the `input` topic).

## Measuring text

### text.frames and text.containerSize

Use `text.frames(spans, 13, width, 2)` for line decorations. Each record contains the rounded `width`, the baseline `y` from the top of the paragraph, line `height` and the `rtl` flag used for natural alignment. The final width includes truncation.

Use `text.containerSize(title, 13, maxWidth)` for the native text container's used size, including its line padding. Omit the width or pass a nonpositive value for unconstrained measurement. Both functions return nil above 16,384 UTF-16 units. The engine caches measurements of short strings and span lists and invalidates them on host font changes.

### text.measure

`import text`, then `text.measure(string, font, maxWidth, lineLimit)` returns `[width, height, lineCount]` of the string shaped by CoreText exactly as hosts shape an attributed string (`TextSystem.shapeAttributedText`).

Lines wrap at `maxWidth` (default unlimited) and the last of `lineLimit` lines ends in an ellipsis; a line break in the last of them takes no width and adds no ellipsis, so the width leaves room for the whole text, while a `Text` ends that line at the break with an ellipsis; `width` is the widest line rounded up and `height` is `lines × (floor(ascent + descent) + floor(12 %))`.

    let size = text.measure(name, ["size": 26, "weight": "medium"], 300)
    Text(name).frame(width: size[0], height: size[1])

- `font` is a size (`13`) or a record with `size`, `weight`, `design` (`"rounded"`, `"serif"`, `"monospaced"`), `monospaced`, `digits`, `features` (OpenType tags such as `["cv09"]`), `name` (a PostScript font name, for a host whose text font is not the system font; `weight` is then ignored) and `kern`; it is the system font, 13 regular by default.
- `kern` adds that many points after every character, as `.kern` in an attributed string and `kerning` on a `Text`: `["name": "Menlo-Regular", "size": 11.5, "kern": 0.55]`.
- Mixed fonts: pass a list of spans instead of a string, and they are shaped as one attributed string (line height from the first span's font, kerning across span boundaries), as `TextSystem.shapeAttributedText` does: `text.measure([["text": whole, "size": 15], ["text": fraction, "size": 12]], ["weight": "semibold"])`.
  A span's `size`, `weight`, `design`, `monospaced` (`mono`), `rounded`, `digits`, `features`, `name`, `kern` or `font` record override the `font` argument; `text.size` and `text.clusters` take spans too (at most 512).
- Rich spans in a view: a list of spans measured with a font record that has `"rendered": true` (and no `name`) is laid out by the view's renderer exactly as `Text(spans:)` with the matching `.font`, `.fontWeight`, `.kerning`, `.truncation` and `.markdown` modifiers draws it, so inline custom emoji, italic,
quotes and spoilers take the size the rendered box has and the line height comes from the base font: `text.measure(body, ["style": "body", "rendered": true], width - 40)` is the size of `Text(spans: body).font(.body).frame(maxWidth: width - 40)`. Without `rendered`, or without a view (a bare runtime), spans use the attributed-string shaping above.
- Empty text measures `[0, 0, 0]`. Results are cached, and the function is pure, so it is the same in the app, `loom shot` and `test` blocks (call it in the document; a test expression reads the elements that use it).
- It measures a host-shaped string, not a `Text` box: a `Text` adds the theme's line height rules (the `Text box height` above).

### text.glyphCount

`text.glyphCount(string)` is the number of glyphs CoreText draws for the plain string (default font, system fallback), as `CTLineGetGlyphCount`. An emoji sequence the emoji font joins into one picture is `1`: `text.glyphCount(emojiWithSkinTone(e, "🏻")) == 1` tells whether `e` takes a skin tone. It is `nil` past 4096 UTF-16 units. On Linux and Windows it is counted from the characters.

### text.rightToLeft

`text.rightToLeft(string)` is whether CoreText lays the string out right to left (its first glyph run, default font, natural direction), so a document mirrors an inset or an alignment for a localized label itself: `.margin(leading: x + (text.rightToLeft(l10n("PeerInfo.ShowMoreText")) ? 0 : 10))`.

It is false for empty text and past 4096 UTF-16 units. On Linux and Windows the first letter decides, so digits and punctuation before it are skipped.

### text.size

`text.size(string, font, maxWidth, lineLimit)` is `text.measure` without rounding: `width` is the widest line's fractional typographic width, the width `NSAttributedString.size()` gives for the same string, font and kern (trailing spaces are not counted, as in `text.measure`).

Use it where legacy code computed from the unrounded size: `floor((text.size("End-to-end Encrypted", 13)[0] + 104) * 1.2)` is 287 where `text.measure` gives 288.

### text.clusters

`text.clusters(string, font, maxWidth, lineLimit)` shapes the string like `text.measure` and returns one record per grapheme cluster, in visual order per line.

Each record has `text`, `index` and `length` (UTF-16, as in spans), `line`, `x` and `width` (pen position and advance), `caret` (the line's caret offset before the cluster, `CTLineGetOffsetForStringIndex`: it leaves out the kerning between the cluster and the one before it, so it is where legacy code that placed each character at its caret offset drew it;
`x` is where the whole line draws it), `caretEnd` (the caret offset after the cluster, `CTLineGetOffsetForStringIndex` at its end: on a truncated line, the offset where the hidden text starts, which leaves out the kerning before the ellipsis;
`x + width` for the ellipsis itself), `top` and `baseline` (from the top of the text), `font` and `size` (the run's font, a fallback or emoji font where CoreText chose one) and `truncation` (true for the ellipsis of a truncated last line).
`glyphs` is how many glyphs the cluster draws (2 for a letter whose combining mark stays a glyph of its own, 1 for a ligature or an emoji sequence) and `glyphIndex` is the visual index of its first glyph on its line.
`lineAscent` and `lineDescent` are its line's typographic ascent and descent (`CTLineGetTypographicBounds`), taller than the base font's when a fallback or emoji font joins the line: an icon drawn over a placeholder character goes where legacy text views put an embedded item, `floor(baseline - lineAscent)` down to `ceil(lineAscent + lineDescent)` tall.
A ligature is one cluster holding all its characters. Use it to give each character its own track while it lands where the whole text draws:

    ZStack(alignment: .topLeading) {
        for c in text.clusters(name, ["size": 15, "weight": "semibold"], 260, 1) key c.index {
            Text(c.text).font(size: 15, weight: .semibold).offset(x: c.x).keyframes(y: [-24, 0], opacity: [0, 1], duration: 0.5, delay: c.x / 600, restart: run)
        }
    }

A `Text(c.text)` drawn alone takes its isolated form in joined scripts (Arabic); draw pieces with `glyphRange` instead, which keeps the joined forms.

### text.lines

`text.lines(string, font, maxWidth)` returns the lines the string wraps into, each as a record: `text`, `index` and `length` (UTF-16), `width` (typographic, without trailing spaces), `baseline` (from the top of a one-line `Text` in that font) and `ink`.
`ink` is `[x, y, width, height]` of what the line draws, `x` from the pen origin and `y` down from the baseline (negative above it), emoji included; a blank line has none (`nil`).

Use it to centre and stack lines by what they draw. This puts each line's ink in the middle of a 320 pt box, 24 pt apart:

    let lines = filter(text.lines(caption, ["size": 15, "weight": "medium"], 300), l => l.ink != nil)
    for i in range(count(lines)) key i {
        let l = lines[i]
        Text(trim(l.text)).font(size: 15, weight: .medium).lineLimit(1).pixelSnap(false)
            .offset(x: (320 - l.ink[2]) / 2 - l.ink[0], y: 20 + i * 24 - l.baseline)
    }

`text` may be a list of spans, as for `text.measure`. Text over 16,384 UTF-16 units gives `nil`.

### text.font

`text.font(font)` returns the metrics `NSFont` reports for the font `text.measure` would use, unrounded: `ascender`, `descender` (negative), `leading`, `capHeight` and `xHeight`.

    let f = text.font(["size": 34, "weight": "bold", "design": "rounded"])
    Rect().frame(width: 2, height: ceil(f.ascender - f.descender))

### text.ink

`text.ink(string, font)` returns `[x, y, width, height]` of the glyph outlines of one line, `x` from the pen origin and `y` down from the baseline (negative above it), as `CTLineGetBoundsWithOptions` with glyph path bounds.
Use it to place a glyph by what it draws, not by its advance: `offset(x: -text.ink("$", symbolFont)[0])` removes the side bearing. It is `nil` for text without ink (a space) and for more than 1024 UTF-16 units.

`text.ink(string, font, scale)` returns the box of the text's glyph mask at that backing scale instead: `x` from the middle of the advance, a margin of two device pixels on every side, snapped outwards to pixels; it ignores `kern`.

### glyphRange

`Text(name).glyphRange(from, to)` lays out the whole text as usual (same frame, wrapping and truncation) but draws only the glyphs of the UTF-16 range `from..<to`, shaped in context. Stack one piece per cluster and give each its own track; at rest the pieces are pixel-equal to the whole `Text`:

    ZStack(alignment: .topLeading) {
        for c in text.clusters(name, ["size": 15, "weight": "semibold"], 260, 1) key c.index {
            Text(name).font(size: 15, weight: .semibold).lineLimit(1).frame(width: 260, alignment: .leading)
                .glyphRange(c.index, c.index + max(1, c.length)).keyframes(y: [-24, 0], duration: 0.5, delay: c.x / 600)
        }
    }

- The ellipsis of a truncated line has index -1, so the cluster record's `index ..< index + max(1, length)` selects it.
- In a right-to-left run (Arabic, Hebrew) a piece is the run as the whole text draws it, cut at the pixel-aligned pen positions of its glyphs, so joins and overlapping strokes match exactly; elsewhere a piece draws its own glyphs, overhangs included.
- Spoilers, inline images, custom emoji, span backgrounds, quotes, underlines and host text are not split: such a `Text` draws whole. Each piece rasterizes once, like any `Text`.

## Text along a path

### alongPath

`Text(address).alongPath(rect: [0, 0, 284, 316], radius: 34, offset: 0, speed: 18, inset: 4)` sets each grapheme cluster of the shaped text on the perimeter of a rounded rectangle, at the distance of its centre on the line, turned to the tangent. Ligatures, fallback fonts, emoji and right-to-left runs keep their shaped advances.

- `rect` is in the Text's own coordinates (default its bounds); `radius` rounds the corners (half the shorter side makes a capsule or circle). The path starts at the left end of the top edge and runs clockwise.
- `offset` moves the text along the path in points (`offset: (w - 2 * radius) / 2` starts it at the middle of the top edge); `inset` moves the baselines towards the inside.
- `anchor: "center"` puts the middle of each line box on the path instead of the baseline; `tracking: t` adds `t` points after every cluster; `repeat: n` (up to 8) sets `n` copies of the text, a path length / `n` apart.
- `speed` (points per second) runs the text around the path forever as Core Animation keyframes on the view's own clock, with no main-thread work per frame; Reduce Motion keeps it still.
- When the view pauses its repeating animations (an inactive app, a hidden window) the text pauses with them and resumes at the same distance; a new colour or size keeps the distance travelled, and changing an `alongPath` argument restarts it from `offset`.
- A wrapped text continues along the path line after line. The clusters are drawn once into a glyph atlas when the text, colour or size changes; `loom shot` draws them at `offset`.

## Counters and rolling digits

### counter

`Text("\(count)").counter()` animates only the characters that change: the old digit rises and fades while the new one comes up, digits go up when the number grows and down when it shrinks (`counter(reversed: true)` flips that). `counter(count: "12")` animates only that part of a longer text. The first value does not animate.

### roll

`Text(…).roll(pending:, at:, duration: 0.42, delay: 0, turns: 2)` rolls a one-line text's digits up from zero once, starting at the media-clock time `at` (`pending: true` shows the zero state and waits). Several texts started from one clock stay in step.

## Secret text

### secretText

`Text("").secretText("name")` draws text the host holds instead of text in the document: a recovery phrase word or any other secret that must not enter a state slot, a binding, an action argument or a dump. The host sets it with `LoomView.setSecretText(_:for:)` (`nil` removes it) before or after the view shows; the `Text` lays out and redraws with it, and its own string is ignored.
- The text never enters the document, its values or its state; `loomc`, the agent tree, the automation tools and the demo replay see a secure view with no text.
- VoiceOver reads the visible text; with VoiceOver off the accessibility tree has none.
- `.secretText("word.0", format: l10n("Wallet.ImportController.Suggestion", 1, "%@"))` draws visible document text around the secret: the first `%@` of `format` (the `secretFormat` property) is replaced by the host's text at draw time, so a number or label can sit next to the word; the composed text is as secret as the word, and with no host text the `Text` is empty.
- The text is not shared with other views' text caches and goes away with the view.
- Only a plain `Text` takes it; every other view, and a `Text` with `selectable()`, `markdown()` or spans, is a compile error.

## Text field properties

### text, secure, placeholderLines, contentType

`text("…")` is the text of a `Text`; `image("name")` the name of an `Image`; `placeholder("…")` belongs to a `TextField`. `secure()` makes a `TextField` a password field; `limit(n)` is its hard character limit (0: none). `placeholderLines(n)` lets an empty field's placeholder wrap onto up to n lines (0: as many as it needs) and keeps that height with text.

`contentType("username" | "password" | "oneTimeCode")` names what the field holds so the system can offer autofill; any other name offers nothing.

### value, minValue, maxValue

`value`, `minValue` (`min`) and `maxValue` (`max`) belong to sliders and progress; `step` is a slider's keyboard and VoiceOver step.
