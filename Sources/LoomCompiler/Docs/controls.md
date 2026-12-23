# Controls

Buttons, switches, sliders, segments, progress, text fields and pickers: each with its forms, its action, its default size and an example. Read the entry of each control you use; exact metrics and the special slider styles are in the `metrics` topic.

[Rules](#rules) · [A settings group](#a-settings-group) · [Buttons and switches](#buttons-and-switches) · [Values and progress](#values-and-progress) · [Text input](#text-input) · [Pickers](#pickers)

## Rules

1. Every value control has a bound form (`$slot`) and a plain-value form (a value plus an action); the table in the `state` topic lists both for each control.
2. A bound control writes its slot and then runs `.onChange` with `newValue`. A plain-value control writes nothing; its action decides.
3. Give every control an `.id` for tests and an `.accessibilityLabel` when its meaning is not its visible text.
4. Controls have a default size; `.frame` and `.fillWidth()` change it, `.padding` insets the drawn part.
5. Text fields, search fields and token fields are native views: they paint above Loom's layers, so an overlay over them takes `.aboveNatives()` (the `overlays` topic).
6. `.disabled(cond)` dims a control and turns it off; tests see `element(id).disabled`.
7. A host can back a control with a native one; the document is the same.

## A settings group

```loom
state name = "Alex"
state alerts = true
state volume = 40

func valid(n) = count(trim(n)) >= 3 && count(trim(n)) <= 32

component Section(header, footer = "") {
    VStack(spacing: 6, alignment: .leading) {
        Text(upper(header)).font(.caption).color(.secondary).padding(h: 16)
        VStack(spacing: 0) { content }.fillWidth().background(.card).cornerRadius(10)
        if footer != "" { Text(footer).font(.caption).color(.secondary).padding(h: 16) }
    }.fillWidth()
}

VStack(spacing: 24, alignment: .leading) {
    Section(header: "Profile", footer: "Shown to your contacts.") {
        VStack(spacing: 6, alignment: .leading) {
            TextField("Name", text: $name).accessibilityLabel("Name").id("name")
            if !valid(name) { Text("Name must be 3–32 characters").font(.caption).color(.red).id("error") }
        }.padding(h: 16, v: 10)
    }
    Section(header: "Alerts") {
        HStack { Text("Notifications"); Spacer(); Toggle(isOn: $alerts).accessibilityLabel("Notifications").id("alerts") }.padding(h: 16, v: 10)
        Divider()
        HStack { Slider(value: $volume, min: 0, max: 100).accessibilityLabel("Volume").id("volume"); Text("\(round(volume))%") }.padding(h: 16, v: 10)
    }
    Button("Save") { emit("save", trim(name), alerts) }.disabled(!valid(name)).id("save")
    Spacer()
}.padding(16).background(.groupedBackground)
```

`valid(name)` is a pure function of state, so the error line and `.disabled` follow every keystroke. Tests: `set(name: "Al")`, `expect(element("save").disabled)`, `type("name", "ex")`, `tap("save")`, `expectEvent("save", args: ["Alex", true])`.

## Buttons and switches

### Button

`Button("title") { actions }` · `Button { label views }.onTap { actions }`

    Button("Save") { emit("save") }.disabled(!valid).id("save")
    Button { Text(on ? "Following" : "Follow").contentTransition("textMorph") }.onTap { on.toggle() }

The title form is a filled button: medium 13 pt `accentText` on `accent`, padded 12 × 6, 8 pt corners, half opacity while disabled; its own modifiers (`.background(.clear).color(.accent)` for a plain one) override these. The label form draws only its label. Space or Return activates a focused button.
`.color(.accent)` alone keeps the accent fill and hides the title; the compiler warns when a title's colour is the same token as its fill.
Modifiers on a title-form button apply to the button, not to its title, so a `contentTransition` there does nothing and the compiler warns; use the label form. The SwiftUI form `Button { action } { label }` does not compile.

### Toggle

`Toggle(isOn: $slot)` · `Toggle("title", isOn: $slot)` · `Toggle(value: expr).onChange { actions }` · `Toggle(value: expr).onTap { actions }`

    HStack { Text("Notifications"); Spacer(); Toggle(isOn: $notifications).accessibilityLabel("Notifications") }
    Toggle(value: p.archived).onTap { setArchived(p.id, !p.archived) }.accessibilityLabel(p.title).id("archive-\(p.id)")

A switch, 44x24. The bound form writes the slot. The plain-value form shows `value` and, when the user flips it, runs `onChange` with `newValue` (the flipped value) or, without one, `onTap`, writing nothing, so a row of a list flips its item in an action (the `state` topic). A positional argument is the title, not the value.
The engine draws it: a press lifts the thumb to 40x24 (with a liquid glass lens over it where the host turns `LoomControlLens.enabled` on), a drag moves it and snaps at the middle, and a change springs the thumb and the track colour. Escape, or the window losing key, cancels a press.
`.offTint(token)` and `.disabledTint(token)` replace the off and the disabled track colour. Tests `tap` it.
A click, a drag, Space or a VoiceOver press moves the switch at once, even when the action updates `value` later (a host round trip); the next `value` it renders decides where it stays. `.controlled()` (or `.controlled(cond)`) makes it change only when `value` changes:
the action runs and the switch stays where it is until the source republishes, so the action can ask for a passcode or a confirmation first.

## Values and progress

### Slider

`Slider(value: $slot, min: 0, max: 100, step:)` · `Slider(v).onChange { … }`

    HStack { Slider(value: $volume, min: 0, max: 100).accessibilityLabel("Volume"); Text("\(round(volume))%") }

A continuous value. The arrow keys move a focused slider by `step` (default a twentieth of the range). The plain-value form shows `v`, writes nothing and runs `onChange` with `newValue` on every change, so the action can quantise or refuse it. Seek bars, scrubbers and vertical volume sliders are styles of the same view (`lineWidth:`, `knob:`, `vertical:`, `.linear([…])`; the `metrics` topic).

When a slider becomes disabled, arrow keys and any drag in progress stop changing its value.

### StepSlider

`StepSlider(value: index, steps: ["Off", "On"], markers: [11, 15])`

Discrete steps with optional titles; a step is a title or `["title": t, "image": "icon.x", "label": voiceOverValue]`. A change runs `onChange` with the index as `newValue`. Its padding is the inset of the track; with a 12 pt vertical padding it is 70 pt tall with titles (above the line) and 40 pt without. `markers: [small, large]` draws a small and a large "A" at the ends.
The engine draws it: a click moves the thumb there with a short overshoot (0.35 s) and reports the step 0.42 s later, so the thumb settles before the screen changes; a press lifts a liquid glass lens over the thumb where the host turns `LoomControlLens.enabled` on; a drag follows the pointer and snaps on release.
The arrow keys step a focused slider, and VoiceOver sees a slider whose increment and decrement report at once. If either changes the step before a pending click or drag is reported, only the new step is reported.

### Segments

`Segments(titles: ["Allow", "Ask", "Never"], binding: $tab)` · `Segments(titles: […], selected: i).onChange { … }`

    Segments(titles: ["All", "Missed", "Outgoing"], binding: $filter).fillWidth().padding(h: 16).id("filter")

A segmented control with a sliding selection pill. `onChange` (or the binding) gets the index as `newValue`; `.onTap` runs on every pick, also of the selected segment. Without a width it is 68 pt per title plus 6, or as wide as its titles (each + 32, plus 6) when they are longer, up to the space it gets; `.fillWidth()` or a frame sets it.
A title is a string or a record `["id": key, "title": label, "icon": "image.name"]`. The `icon` is loaded through the host's image source at 18 x 18 pt (frames may animate) and drawn 2 pt after the title, widening its slot by 20 pt.

`"icons": [names]` draws several, 1 pt apart (each further icon widens the slot by 19 pt). An icon that joins or leaves a shown control pops in over 0.2 s and out over 0.25 s, and keeps its layer while its name stays in the list. In right-to-left layout the icons sit before the title.

`glassSize: "xl"` (or `"large"`, `"regular"`) draws the macOS 27 toolbar glass segmented control: 36, 28 or 24 pt high, as wide as the native layout (13 pt titles + 2·7/6/5 pt, 5 pt gaps).
It draws the platter glass, the white pill, the lifted lens that follows a drag and the press glow, and the binding changes on mouse-up. It needs Loom's own glass (`LoomGlassSetup.use(.metal)` or `.use(.gpui)`, see `glass` in the `surface` topic); without it the standard control is drawn at that size.

`fit: true` sizes the control as an icon does: as wide as its titles (each + 32, plus 6) up to the space it gets, then it scrolls, without the 68 pt minimum. On a tinted glass (`.glass(tint: …)`) the titles are white and the pill is white at 0.15.

`.onMenu` on a `Segments` gets `segment`, the index of the segment under the pointer (-1 outside them), and VoiceOver "show menu" on a segment's radio button opens it for that segment. A `Segments` whose titles don't fit claims horizontal swipes over it (`LoomView.ownsHorizontalSwipe`), so a host's swipe-back doesn't start there.

A trackpad gesture over such a `Segments` waits for 4 pt of travel, then keeps the axis it chose: horizontal moves the titles and is consumed even at their ends, vertical goes to the scroll view behind with its first events replayed. A mouse wheel decides per event.

`position:` may be fractional (a page swipe); the titles scroll only far enough to keep the pill inside, and a `position:` given with a new `selected:` places the pill there.
A `Segments` with an icon is as wide as its content, up to the space it gets, then it scrolls, without the 68 pt per title minimum.
An `HStack` offers unbounded width, so a `Segments` with icons or long titles inside one takes the sum of its tabs: put it in a `VStack(alignment: .center)` or give it a width.
`compact: true` is 30 pt high instead of 40; `selected: -1` shows no selection; `position: p` follows a `Pager`'s fractional position. Tests pick a segment with `select("filter", 1)`; `tap` does not say which segment.

### Progress

`Progress(value)`

    Progress(0.65).tint(.accent).accessibilityLabel("Upload")

Also written `ProgressBar`.

A 0…1 bar, as wide as offered and 6 pt tall unless framed. `.tint` colours the fill, `.background` the track. For a fill whose motion matters, draw two `Rect`s and animate the fill's width (the `animation` topic, Size changes).

### Spinner

`Spinner()`

A 12-fin activity indicator, 20 pt unless framed, in `.color` (default `text`). It costs no main-thread time while it spins.

## Text input

### TextField

`TextField("placeholder", text: $slot)`

    TextField("Name", text: $name).accessibilityLabel("Name").id("name")
    TextField("Message", text: $draft).lineLimit(5).fillWidth().onTap { sendDraft() }.id("composer")

A native text field. `onChange` runs after every edit with `newValue`, `onTap` on Return. If an action replaces the bound text, the built-in AppKit field shows the new text while it stays focused. Active marked text is left alone.
- `onChange` may format what was typed by setting the bound slot. When the old and new text have the same letters and digits, in either case, the caret stays after the same one; otherwise it moves to the end.
- `.onRemove { … }` runs on Backspace in an empty field, for example to move back to the field before it.
- `.disabled(cond)` disables the built-in AppKit field and ends any active editing session when it becomes disabled.
- `.lineLimit(n)` (or `.lines(n)`) with n ≥ 2 is a growing field: it wraps, grows a line at a time up to n lines, then scrolls; Shift-Return and Option-Return add a line. Without it the field is one line in `loomc`.
- `.secure()` is a password field; `.limit(n)` a hard character limit; `.placeholderLines(n)` lets the placeholder wrap.
- `.contentType("username" | "password" | "oneTimeCode")` tells the system what the field holds, so it can offer saved accounts, passwords and codes from Messages or Mail. Any other name, or none, offers nothing.
- `.caretColor(.text)` colours the text cursor while the field is edited; without it the host's `fieldCaret` token or the system colour applies.
- `.secretField("name")` makes a `TextField` or `CodeField` a secret input for a login code or password. Leave out `text:` / `code:`: the text never enters a state slot, a binding or an action argument.
  The host binds a `LoomSecretField` to that name (`LoomView.bindSecretField`); it receives the text on Return, a full code or its own submit, and can read, set, clear and focus the field.
  `onChange` runs with `["kind": "type" | "delete" | "paste", "length": n]` and `onTap` with no arguments.
  A host action reads or clears the text through `(call.origin as? LoomView)?.secretField(name)`, which exists once the field does.
  `on paste(id, text)` gets an empty `text` while a secret field has the keyboard; the host reads the clipboard itself.
- `.allow("[0-9.,]")` rejects any typed or pasted text that doesn't match the pattern, keeping the text and the selection.
- `.prefix("example.com/")` is a fixed, non-editable prefix and `.suffix("bot")` a grey hint after the text, both outside the value (host text fields only). `.rich([…])` makes a formatted field whose `newValue` is `["text": s, "entities": list]`.
- In `loomc shot` the field shows its text or placeholder.

### SearchField

`SearchField("placeholder", text: $slot)`

    SearchField("Search", text: $query).id("search").padding(12)

The native search field, 30 pt tall and as wide as offered, with a magnifier, a placeholder and a clear button; Escape clears it. Clicking the magnifier returns keyboard focus to an existing query.
Each edit writes the trimmed text and runs `onChange`. `onFocus { … }` runs with `focused` and `responder` as it gains and loses focus; `onTap { … }` runs on Return, which the field then keeps; `.loading(true)` shows a spinner. In `loomc shot` the typed text is not drawn; tests read the slot.
`chrome: false` draws only text, caret and selection. A surrounding view can supply the styling. The field omits the fill, border, corners, magnifier, placeholder, clear button and spinner. Leading and trailing padding inset the text. The whole frame accepts clicks to focus. Clicking the trailing padding acts like the clear button, clearing the query or ending an empty search.

### TokenField

`TokenField("placeholder", text: $slot, tokens: list, failed: ids).onRemove { … }`

A text input with removable tokens before the typed text, growing with its rows. `tokens` is a list of `["id": Int, "title": String]`; a click on a token's clear glyph, or Backspace on a selected token, runs `onRemove` with `id`, and the screen drops it from `tokens`. `failed` paints those tokens red.

With unique IDs, changing a title or reordering the list updates the existing buttons. VoiceOver lists the token buttons in order, followed by the text input. Each button tracks its token as the field wraps or scrolls. Only the visible part inside the field responds to a hit. A token stops receiving hits as soon as removal starts, even during its fade.

During a width change, the control reuses title images that fit in full at the current backing scale. It rasterizes truncated titles for the new width.
`chrome: false` leaves out the field's fill and corners; the tokens with their clear glyphs, the placeholder, the caret and the typed text stay. The field keeps its own height.
A document that draws its own chips passes `tokens: []` and places the field after them (in a `Wrap`, `.frame(minWidth: 80).fillWidth()` takes the rest of the last row); Backspace at the start of a field that holds no tokens then runs `onRemove` with `id` nil, so the document removes or selects its last chip.

### CodeField

`CodeField(count: 5, code: $slot)`

A one-time code entry of `count` cells (`count * 48 + 12` by 40 pt unless framed). Digits fill the focused cell and move right; Delete moves left; paste fills every cell when it holds exactly `count` digits. `onChange` gets `["code": s, "kind": "type" | "delete" | "paste"]`; `onTap` runs on submit (a full code typed, Return or a paste). In a host, `ui.shake(id)` shakes it for a wrong code.
With `.secretField("name")` the code stays in the field and goes to the host as for a `TextField`; `onChange` gets `["kind": …, "length": n]` without the code.

### KeyEntry

`KeyEntry(text: string, selection: [start, end])`

    state amount = ""
    state sel = [0, 0]
    ZStack {
        Text(amount == "" ? "0" : amount)
        KeyEntry(text: amount, selection: sel).fillWidth().fillHeight().id("amount")
            .accessibility(label: "Amount", value: amount + " TON")
            .onChange { edit(newValue) }.onTap { submit() }
    }

An invisible, focusable entry over a field the document draws itself, for input that needs no IME, rich text or spelling (an amount, a PIN). It edits nothing: every key arrives in `onChange` as a record and the document decides the new `text` and `selection` (character offsets; equal ends are a caret) and draws them.

- `["kind": "insert", "text": s]`: typed characters, as the keyboard layout produces them.
- `["kind": "command", "name": n, "shift": b]`: `deleteBackward`, `deleteForward`, `deleteToStart`, `deleteToEnd`, `left`, `right`, `home`, `end` (Home, End, Up, Down and the Command and Option arrows), `selectAll` and `cut`; `shift` extends the selection.
- `["kind": "paste", "text": s]`: the pasteboard's text. Copy and Cut copy the selected characters of `text` themselves.
- `["kind": "click" | "drag", "x", "y", "clicks", "shift", "wasFocused"]`: a press or drag in points inside the entry; a press first focuses it.
- `["kind": "set", "text": s]` and `["kind": "select", "start", "end"]`: VoiceOver sets the value or the selection.
- `["kind": "focus", "focused": b]` when it gains or loses the keyboard.

Return runs `onTap`, Tab and Shift-Tab move focus in document order, and the entry is a first text input a host focuses on open. VoiceOver sees a text field labelled by `.accessibility(label:)`, valued with `text` and described by `.accessibility(value:)`. `.disabled(true)` ignores edits.

## Pickers

There is no `Picker` or `Menu` view: a short choice is `Segments`, a longer one a drop-down overlay (the `overlays` topic).

### TimePicker

`TimePicker(time: record)`

    TimePicker(time: ["hours": 9, "minutes": 30]).onChange { alarm = newValue }.accessibilityLabel("Alarm").id("time")

Hours, minutes and, when `time.seconds` is set, seconds fields, 120x30 unless framed. Typing digits replaces a field; Tab, Left and Right move between fields. Every edit runs `onChange` with the new `["hours", "minutes", "seconds"]` record. A disabled picker ends editing and blocks pointer, keyboard, and accessibility adjustments.

### ColorPicker

`ColorPicker(color: "#2481cc")`

A hue and saturation plane with a brightness bar, as wide as offered and 122 pt tall unless framed. Changes to `color` update the picker. A press, a drag that changes the colour and a release each run `onChange` with `newValue` as `#rrggbb`.

A disabled picker ignores presses. Disabling it or marking it or its parent busy ends a drag without a release callback. Start a new drag once the picker is available again.
