# State, bindings and actions

What a document can store, bind, assign and run: state slots, `$` bindings, the bound and plain-value form of every control, assignment targets, functions, handlers, events and timers. Read it before you write the first action.

[Rules](#rules) · [Slots](#slots) · [Bindings](#bindings) · [Controls: bound and plain-value forms](#controls-bound-and-plain-value-forms) · [Editing an item of a list](#editing-an-item-of-a-list) · [Actions](#actions) ·
[Assignment targets](#assignment-targets) · [Functions and handlers](#functions-and-handlers) · [What re-evaluates](#what-re-evaluates) · [Events](#events) · [Timers](#timers) · [Sources](#sources)

## Rules

1. A `state` slot is the screen's contract with its host. The host sets slots and receives events; actions change slots.
2. A top-level `let` or `var` is a slot too. Inside a view block, a component or an action, `let` is a local.
3. A slot's initial value is a constant computed when compiling. Data from the host or the mock file replaces it.
4. `$name` is a two-way binding. It can name a whole slot, or a component parameter that was given a binding. A field, a list item, a local or a loop variable cannot be bound.
5. Every control has a bound form and a plain-value form. To change a field of a list item, show the value and change it in an action that receives the item's id.
6. Views are a function of state: a change re-evaluates only what reads the changed slot.
7. Actions run in `{ … }` of `Button`, `.onTap` and the other action modifiers, `on` handlers and action `func`s. Only actions assign, call action functions, `emit` and `await`.
8. A pure `func` returns a value and can be called anywhere; a `func` whose body assigns, branches with `if` or calls an action is an action function and runs only in actions.
9. `emit("name", …)` runs the document's `on name(…)` handler when there is one; otherwise the event goes to the host.
10. Timers (`after`, `every`, `debounce`, `throttle`) start from actions and belong to the screen; keep a handle in a slot to cancel one.
11. Nothing animates unless the update is animated (`withAnimation`) or the view declares an `animation` or `transition` (the `animation` topic).
12. Do not add slots for tests or screenshots; tests set slots with `set(…)` and the mock file.

## Slots

`state name = constant`, `state name: Type = constant`, top-level `let name = constant`

    type Item { id: int, title: string }
    state query = ""
    state items: [Item] = []
    state selected = nil
    Text(query)

- The initial value is computed when compiling, within 100,000 evaluation steps; over that it does not compile. Generate a few hundred records at most; larger data comes from the host (`runtime.set("name", value)`) or from `"state"` in the mock file.
- A slot the host or the mock sets starts with that value; the initialiser is not used.
- A top-level `let` is a slot. A `for` over one outside a `List` is bounded when the `let` holds a list literal and no action assigns it; otherwise it gets the unbounded-loop warning (write the literal inline or return it from a `func`).
- Keep the records of one list on one key set: a missing field reads as `nil`.

## Bindings

`$slot`

    state on = true
    state name = ""
    component Field(text) { TextField("Name", text: text) }
    VStack { Toggle(isOn: $on); Field(text: $name) }

A binding lets a control read and write one slot. It is `$` and the name of a whole state slot, or a component parameter that received a binding. `$item.done`, `$items[0].done`, `$p` for a loop variable and a binding to a local do not compile;
the error, at the argument, names what the label takes and the control's plain-value form. Use that form and an action instead ([Editing an item of a list](#editing-an-item-of-a-list)).
Writes through a binding go into the slot at once and re-render what reads it. `ScrollView(offset: $y)` and `.geometry($g)` write into a slot and never read it.

## Controls: bound and plain-value forms

| Control | Bound form | Plain-value form | The action gets |
|---|---|---|---|
| `Toggle` | `Toggle(isOn: $on)` | `Toggle(value: v).onChange { … }` or `.onTap { … }` | `onChange` with `newValue`, the flipped value; `onTap` (nothing) when there is no `onChange`. The same in a host's native switch |
| `Slider` | `Slider(value: $v, min:, max:)` | `Slider(v).onChange { … }` | `onChange` with `newValue` |
| `Segments` | `Segments(titles: […], binding: $i)` | `Segments(titles: […], selected: i).onChange { … }` | `onChange` with `newValue`, the index; `.onTap` on every pick |
| `StepSlider` | none | `StepSlider(value: i, steps: […]).onChange { … }` | `onChange` with `newValue`, the index |
| `Pager` | `Pager(selection: $page)` | `Pager(selection: p).onChange { … }` | `onChange` with `newValue`; `.onPage` with `position` |
| `TextField`, `SearchField`, `TokenField` | `text: $s` | none | `onChange` with `newValue` after each edit; `onTap` on Return (`TextField`) |
| `CodeField` | `code: $s` | none | `onChange` with `["code", "kind"]`; `onTap` on submit |
| `KeyEntry` | none | `KeyEntry(text: s, selection: [a, b])` | `onChange` with one edit record per key, paste, click or VoiceOver edit; `onTap` on Return |
| `TimePicker`, `ColorPicker` | none | `TimePicker(time: t)`, `ColorPicker(color: c)` | `onChange` with `newValue` |
| `ScrollView` | `offset: $y` (written only) | none | `.onChange` with `newValue` as it scrolls |

A bound control writes the slot and then runs `onChange`. A plain-value control writes nothing: its action decides what changes, so the host or a validation can refuse a value.

## Editing an item of a list

Show the item's value with the plain-value form, and change the list in an action that finds the item by id. The same pattern edits nested lists.

```loom
state sections = [["id": "private", "on": true, "exceptions": [["id": 1, "name": "Mom"]]]]
func at(id) = findIndex(sections, s => s.id == id)
func setOn(id, v) { withAnimation(0.25) { sections[at(id)].on = v } }
func addException(id, rec) {
    let i = at(id)
    sections[i].exceptions = sections[i].exceptions + [rec]
}
VStack(spacing: 12) {
    for s in slice(sections, 0, 3) key s.id {
        HStack { Text(s.id); Spacer(); Toggle(value: s.on).onTap { setOn(s.id, !s.on) }.accessibilityLabel(s.id).id("on-\(s.id)") }
        Button("Add") { addException(s.id, ["id": 2, "name": "Dana"]) }.id("add-\(s.id)")
    }
    Spacer()
}.padding(16)
```

A test taps `on-private` and checks `state("sections")[0].on`. Use ids, not loop indexes, when the loop shows a filtered or sorted list.

## Actions

Inside `{ … }` of an action modifier, a handler or an action `func`:

- `x = e`, `x += e`, `x -= e`, `x *= e`, `x.toggle()`, `list.append(e)`, `list.remove(at: i)` and the other [assignment targets](#assignment-targets);
- `let x = e` for the rest of the block, `var x = e` that later statements can change; a local shadows a slot of the same name;
- `if c { … } else { … }`, `for item, i in list { … }` (iterates a snapshot);
- calls of action functions, library actions (`scroll.to(…)`) and `emit(…)`;
- `withAnimation(0.3) { … }` (`animate`) to animate the changes made inside;
- `await lib.fn(…)`, `await(timeout: 2) lib.fn(…)`, `try { … } catch err { … }` (the `language` topic, Await);
- `after`, `every`, `debounce`, `throttle` ([Timers](#timers)).

`exclusive on name() { … }`, `.onTap(exclusive: true) { … }` and `Button("…", exclusive: true) { … }` ignore new runs while an earlier run is awaiting.

## Assignment targets

A target is a state slot `x`, `x[i]`, `x.f` or `x[i].f`, where `i` is a list index or a record key (an index outside the list does nothing). Every target takes every change; a local `var` takes `=`, `+=`, `-=` and `*=`.

| Change | Example |
|---|---|
| `= e` | `items[i].title = t`, `settings.sound = "chime"` |
| `+= e`, `-= e`, `*= e` | `count += 1`, `items[i].n += 1` |
| `.toggle()` | `flag.toggle()`, `items[i].done.toggle()` |
| `.append(e)` | `list.append(x)`, `sections[i].exceptions.append(rec)` (a missing field starts a list) |
| `.remove(at: i)` | `list.remove(at: 0)`, `packs[i].stickers.remove(at: j)` |

Nothing deeper is a target: `x[i].f[j].g = e` and `x.a.b = e` name the grammar in the error. Rebuild the inner value instead: `rows[i].meta = [...rows[i].meta, "seen": true]`, or filter a nested list: `sections[i].exceptions = filter(sections[i].exceptions, e => e.id != id)`.

## Functions and handlers

| Declaration | Body | Where it runs |
|---|---|---|
| `func name(a, b) = expr` or `{ let …; return expr }`, with `if c { return x } else { return y }` after the lets | an expression | anywhere: views, conditions, actions, other functions, an importing document |
| `func name(a) { statements }` (`async func`) | actions | only in actions; may `return expr` |
| `on name(a, b) { statements }` | actions | when the host calls it, a library replies, or the document emits `name` |

    state name = ""
    func valid(n) = count(trim(n)) >= 3
    func save() { if valid(name) { emit("save", trim(name)) } }
    on reset() { name = "" }
    Button("Save") { save() }.disabled(!valid(name))

A pure function re-evaluates when the state it reads changes, so `.disabled(!valid(name))` follows every keystroke.
An `if` whose every path ends in `return` keeps a function pure, so views and importing documents can call it; the lets come before the first `if`, and a branch holds only `return` or another `if`:

    func size(n) {
        let k = n / 1024
        if k < 1 {
            return str(n) + " B"
        } else if k < 1024 {
            return str(round(k)) + " KB"
        }
        return str(round(k / 1024)) + " MB"
    }

An assignment, or an `if` with a path that doesn't return, makes it an action function: calling it from a view is `x is an action function; call it inside an action`.

`on change(name)` runs after a source writes a new value into a slot, with the slot's name, before the screen redraws; host and handler writes do not run it. To react to any change of a value, whoever wrote it, use `onChange(of:)`.

### onChange(of:)

`.onChange(of: value) { actions }` on any view runs once after the update in which `value` changed, with `newValue` and `oldValue`.
`value` is any expression, compared with `==`: an unrelated update, a change that gives the same value and the view's first value (also of a view created later) do not run it.
It runs in the app, in `loom test` (also from timers under `advance`) and in headless runtimes, and what it writes shows in the same frame. A view can carry several; each runs its own block. A block that keeps changing its own value stops after 8 rounds in one update.

    VStack { tooltip }.onChange(of: warningsKey(data)) { statusTick = 0; job.cancel(); job = every(4) { statusTick += 1 } }

The bare `.onChange { … }` of a control is different: it runs when the user changes the control (the `controls` topic).

## What re-evaluates

A change re-evaluates only the expressions that read what changed, down to the top-level fields of a record. A big record such as a game state can go to components and functions whole; a change of one field updates only its readers, with no hand-made copies that drop fields.

    state farm = ["me": ["coins": 0], "sel": 0, "weather": "sun"]
    func coins(f) = "$" + str(f.me.coins)
    component Hud(f) {
        let h = f
        HStack { Text(coins(h)); Text(h.weather) }
    }
    Hud(f: farm)

Changing `farm.sel` re-evaluates only `let h = f` (it reads the whole record, and a copy of a reference is cheap); `farm.me` also the coins text, `farm.weather` also the weather text.

- `f.me.coins` reads the field `me`: it updates when anything in `f.me` changes, not when `f.sel` does.
- A call to a function reads the fields its parameters read, through the functions it calls and the lambdas inside it.
- A `let` stops an update when its value is unchanged. A `let` holding a record passes on only the fields that changed, so `let h = f` costs nothing for readers of other fields.
- A component parameter is the expression you pass, so `Hud(f: farm)` reads `farm` field by field.
- These read the whole record, and any change to it re-evaluates them: a builtin taking it (`keys(f)`, `count(f)`), a comparison (`f == g`), a computed index (`f[k]`), a ternary or `??` that returns it (`c ? f : g`), a spread (`[...f, "x": 1]`) and a `let` alias inside a function body. Read the fields first (`let me = f.me`), or pass the field a function needs rather than the record.

## Events

`emit("event", args…)` (also `send`). The name is a string literal.

- With an `on event(…)` handler in the document, the handler runs and the host does not get the event. Never emit a handler's own name from inside it.
- Without one, the host gets the event (`LoomView.onEmit`). Tests count it with `expectEvent`.
- An action that a test cannot drive (a drag, a menu the host draws) emits an event the document handles itself: `.onMove { emit("move", from, to) }` with `on move(from, to) { … }`, and a test calls `handle("move", args: [0, 2])`.

## Timers

`after(seconds) { … }` · `every(seconds) { … }` · `debounce(key, seconds) { … }` · `throttle(key, seconds) { … }`

```loom
state toast = ""
state job = nil
state items = [["id": 1, "name": "Mom"]]
state removed = nil
func remove(id) {
    removed = first(items, x => x.id == id)
    withAnimation(0.25) { items = filter(items, x => x.id != id) }
    job.cancel()
    toast = "Removed \(removed.name)"
    job = after(5) { toast = "" }
}
func undo() { job.cancel(); withAnimation(0.25) { items = items + [removed]; toast = "" } }
ZStack(alignment: .bottom) {
    VStack { for it in slice(items, 0, 20) key it.id { Button(it.name) { remove(it.id) }.id("item-\(it.id)") }; Spacer() }
    if toast != "" { HStack { Text(toast); Button("Undo") { undo() }.id("undo") }.padding(12).background(.card).cornerRadius(10).margin(12).transition(.fade).id("toast") }
}
```

- `after` runs once; `every` repeats; `debounce` runs after a quiet period and replaces a pending call with the same key; `throttle` runs the first call and drops calls with the same key until the window ends.
- Each returns a handle; `job.cancel()` cancels it, and `.cancel()` on `nil` does nothing. A delayed block reads current state when it runs.
- Timers belong to the screen and stop when it closes, reloads or stays out of a window past the current run loop turn; a view moved to another place in the same turn keeps them, and a later return does not bring stopped ones back.
- `meta keepsTimers = true` (app documents) keeps them while the view is out of its window or its window closes, on the wall clock, until the view is released or its document replaced: a call's reconnect sound every 3 s while its window is closed.
- In tests, `advance(ms)` runs the ones that fall due: the toast above exists after `advance(4999)` and is gone after `advance(1)`.
- Limits: 32 active timers in a `user` document, delays of 10 ms to 300 s (100 ms for `every` and `throttle`), keys of 128 bytes. Over a limit the call returns `nil`; in `user` and `untrusted` documents it also stops the action.

## Sources

`state x = initial from library.source(args)`

If a host suspends sources during a start or cancel callback, that ends the current activation or refresh pass. A later activation starts subscriptions using the current arguments.

    import time
    state now = 0 from time.now(1000)
    Text(formatDate(now, "time"))

A source keeps a slot in sync with live data while the screen is open. When an argument's value changes, the source restarts with the new value. Values and queued events from a stopped subscription are discarded. `motion.reduced()`, `time.now(ms)`, `time.tick(…)` and `time.frame()` are engine sources; `loomc docs libraries` lists them all.
