import itertools
import math
import subprocess
import sys
import tempfile
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from typing import NamedTuple

sys.dont_write_bytecode = True

from BidiReplay import (
    ALL, BEARING, BUTTON, COARSE, EDGE, FIELD_MARGIN, HEBREW, INKED, LTR, MIXED, NEAR, NOTE, REDO, RTL, SEARCH, UNDO, WIDTH, WORKERS,
    Check, Fault, Host, Row, Strip,
    boundaries, commit, compose, cut, guarded, highlighted, ink, key, measure, pixels, put, report, units,
)

SAME, SPARE = 0.1, 2 * BEARING
NOTE_END = WIDTH - FIELD_MARGIN
FILLED_LINES, FEWEST_LINES, MOST_LINES = 3.3, 3, 7
BLANK_LETTER, DOT, BLANKS = "\u00a0", ".", (40, 80)
ROUNDING, TRACED = 3, 4
SEAMS = 3, 7
DROP, SETTLE = (("--preedit", ""),), (("--wait", "1"),)
CANCELS = (("an empty preedit", DROP), ("escape", key("escape")), ("backspace", key("backspace")), ("undo", key(UNDO)))
DRAFTS = "אב", "xy", "سل"
EDITS = (("latin typed over", commit("X")), ("hebrew typed over", commit("גד")), ("erased", key("backspace")))
SPANS = (("into the hebrew run", 1), ("out of the hebrew run", 5))
WIDE = "א😀ב"
BEYOND = (1, 9999), (4, 9999), (9999, 9999), (0, 1048576), (9999, 1048576)
ODD = (3, 1), (2, 2), (9999, 2)
EXTRA = "שלום abc "
MIXED_WORDS = "abc שלום 12 עולם def مرحبا ghi"
HEBREW_UNIT = "שלום עולם טוב מאוד"
UNITS = (
    ("latin", "abcd efgh ijk lmno", LTR),
    ("hebrew", HEBREW_UNIT, RTL),
    ("arabic", "مرحبا يا صديقي العزيز", RTL),
    ("mixed", MIXED_WORDS, None),
)


class Line(NamedTuple):
    home: object
    stop: object


class Seen(NamedTuple):
    found: object
    tails: object
    alone: object


def chain(parts):
    return tuple(itertools.chain.from_iterable(parts))


def posed(host, steps, focus=SEARCH):
    replay = host.replay(steps + SETTLE, focus=focus)
    return replay._replace(states=replay.states[:-1])


def grid(replay, top, bottom, right):
    rows, step = pixels(replay.image, bottom)
    columns = range(math.floor(replay.states[0].x), right)
    return tuple(tuple(tuple(row[x * step:x * step + 3]) for x in columns) for row in rows[top:])


def picture(replay, last=None, right=BUTTON):
    origin = replay.states[0]
    last = last or origin
    return grid(replay, math.floor(origin.y), math.ceil(last.y + last.h), right)


def band(replay, state):
    origin = replay.states[0]
    rows = grid(replay, math.ceil(state.y), math.floor(state.y + state.h - 1), NOTE_END)
    return Strip(math.floor(origin.x), COARSE, origin.x, tuple(zip(*rows)))


def paper(found):
    return Counter(itertools.chain.from_iterable(found.columns)).most_common(1)[0][0]


def on_line(states, carets, line):
    return tuple(state.caret for state in states) == carets and all(abs(state.y - line.home.y) <= SAME for state in states)


def lines_above(host, text, line):
    start, replays, dots = line.home.caret, [], []
    for count in BLANKS if start else ():
        replay = posed(host, commit(cut(text, 0, start) + BLANK_LETTER * count + DOT) + key("left") + key("home") + key("tab"), NOTE)
        states, wanted = replay.states[1:4], (start + count + 1, start + count, start)
        if not on_line(states, wanted, line):
            raise Fault(f"{count} blanks and a dot after unit {start} do not wrap like the text: end, left and home reach "
                        f"{', '.join(f'{state.caret} @{state.y:.1f}' for state in states)}, not {wanted} @{line.home.y:.1f}")
        replays.append(replay)
        dots.append((states[1].x, states[0].x))
    if dots and not dots[0][1] + EDGE < dots[1][0] - EDGE:
        raise Fault(f"the dots after unit {start} share columns: {spelled(dots)}")
    return tuple(replays)


def tails(above, line):
    if not above:
        return None
    first, second = (band(replay, line.home) for replay in above)
    lighter = tuple(tuple(max(pair, key=sum) for pair in zip(*columns)) for columns in zip(first.columns, second.columns))
    return first._replace(columns=lighter)


def by_itself(host, text, number, line):
    words, breaks = cut(text, line.home.caret, line.stop.caret).strip(), number - 1
    replay = posed(host, commit("\n" * breaks + words) + key("home") + key("tab"), NOTE)
    states, wanted = replay.states[1:3], (breaks + units(words), breaks)
    if not on_line(states, wanted, line):
        raise Fault(f"the words of line {number} do not fill one line below {breaks} empty ones: end and home reach "
                    f"{', '.join(f'{state.caret} @{state.y:.1f}' for state in states)}, not {wanted} @{line.home.y:.1f}")
    return band(replay, line.home)


def letters(label, found, tails=None):
    own = ink(found)
    above = ink(tails).dark if tails else (0.0,) * len(own.dark)
    places = [found.at(index) + 0.5 for index, (value, tail) in enumerate(zip(own.dark, above)) if value - tail > INKED]
    if not places:
        raise Fault(f"no letters painted on {label}")
    return places


def traced(x, seen):
    found = seen.found
    index = round((x - 0.5 + found.origin) * found.scale) - found.first
    column, blank = found.columns[index], paper(found)
    rows = [y for y, color in enumerate(column) if color != blank]
    dark = [f"{ink(strip).dark[index]:.2f}" if strip else "not drawn" for strip in seen]
    return (f"{x:.1f} has ink {dark[0]} on rows {rows[0]}..{rows[-1]} of {len(column)}, "
            f"the lines above give {dark[1]}, its words alone {dark[2]}")


def told(state):
    return (f"{state.text!r} {state.anchor}..{state.caret} marked {state.marked} undo {state.undo} "
            f"caret {state.x:.1f},{state.y:.1f} {state.w:.1f}x{state.h:.1f}")


def same(label, state, wanted):
    good = state[1:6] == wanted[1:6] and all(abs(a - b) <= SAME for a, b in zip(state[6:], wanted[6:]))
    return Row(label, good, told(wanted), f"{state.anchor}..{state.caret} @{state.x:.1f}" if good else told(state))


def differing(found, wanted):
    return [(x, y) for y, (a, b) in enumerate(itertools.zip_longest(found, wanted, fillvalue=()))
            for x, (c, d) in enumerate(itertools.zip_longest(a, b)) if c != d]


def extent(spots):
    if not spots:
        return "identical"
    columns, rows = zip(*spots)
    return f"{len(spots)} pixels differ, {min(columns)}..{max(columns)} across and {min(rows)}..{max(rows)} down the text"


def identical(label, found, wanted):
    spots = differing(found, wanted)
    return Row(label, not spots, "identical", extent(spots))


def distinct(label, found, wanted):
    spots = differing(found, wanted)
    return Row(label, bool(spots), "some pixels differ", extent(spots))


def spelled(spans):
    return " and ".join(f"{low:.1f}..{high:.1f}" for low, high in spans) or "none"


def composing(host, offset):
    place, trips = put(MIXED, offset), tuple(itertools.product(DRAFTS, CANCELS))
    typed = [put(MIXED[:offset] + draft + MIXED[offset:], offset + 1) for draft in DRAFTS]
    ends = dict(zip(DRAFTS, itertools.accumulate(map(len, typed))))
    plain, twins = posed(host, place + key(ALL)), posed(host, chain(typed) + key(ALL))
    drafted = posed(host, place + chain(compose(draft, 1, 1) + cancel for draft, (_, cancel) in trips) + key(ALL))
    start = len(place)
    before = drafted.states[start]
    rows = [Row("start", (before.text, before.anchor, before.caret) == (MIXED, offset, offset), f"{MIXED!r} {offset}", told(before))]
    for index, (draft, (name, _)) in enumerate(trips):
        shown, after = drafted.states[start + 1 + index * 2:start + 3 + index * 2]
        twin = twins.states[ends[draft]]._replace(marked=f"{offset}..{offset + units(draft)}", undo=before.undo)
        rows += [same(f"{draft!r} shown like typed text", shown, twin), same(f"{draft!r} dropped by {name}", after, before)]
    rows += [
        same("all selected afterwards", drafted.states[-1], plain.states[-1]),
        identical("picture afterwards", picture(drafted), picture(plain)),
        distinct("control: a typed draft shows", picture(twins), picture(plain)),
    ]
    return (Check(f"composition shown and dropped at offset {offset} of mixed text leaves no trace", tuple(rows)),)


def sided(host):
    place = put(MIXED, 5)
    far, chosen = place + key("right", 2), place + key("shift-right", 2)
    straight = host.replay(far + key("right")).states
    walk, reached, onward = straight[len(place):len(far) + 1], straight[len(far)], straight[-1]
    moved = [state.x - straight[0].x for state in walk]
    rows = [Row("right arrow reaches the right edge of the run", [state.caret for state in walk] == [5, 4, 3] and moved[0] < moved[1] < moved[2],
                "5, 4, 3 moving right", ", ".join(f"{state.caret} @{x:.1f}" for state, x in zip(walk, moved)))]
    for name, edit in (("a dropped composition", compose(HEBREW[:2], 1, 1) + DROP), ("an undone insertion", commit("X") + key(UNDO))):
        *_, after, further = host.replay(far + edit + key("right")).states
        rows += [same(f"caret after {name}", after, reached), same(f"right arrow after {name}", further, onward)]
    wanted = host.replay(chosen + key("shift-right")).states
    *_, after, further = host.replay(chosen + commit("X") + key(UNDO) + key("shift-right")).states
    rows += [same("selection after an undone replacement", after, wanted[-2]), same("shift-right after an undone replacement", further, wanted[-1])]
    return (Check("caret keeps its side of a seam through edits that are taken back", tuple(rows)),)


def undone(host, name, start):
    chosen = put(MIXED, start) + key("shift-right", 4)
    edited = chosen + chain(edit + key(UNDO) + key(REDO) + key(UNDO) for _, edit in EDITS)
    plain, onward = posed(host, chosen), posed(host, chosen + key("shift-right"))
    back, further = posed(host, edited), posed(host, edited + key("shift-right"))
    before = back.states[len(chosen)]
    low, high = sorted((before.anchor, before.caret))
    rows = [Row("selection crosses a seam", before.text == MIXED and any(low < seam < high for seam in SEAMS),
                f"{MIXED!r} selected across {' or '.join(map(str, SEAMS))}", told(before))]
    for index, (label, _) in enumerate(EDITS):
        at = len(chosen) + 1 + index * 4
        changed, first, again, last = back.states[at:at + 4]
        rows += [
            Row(label, changed.text != MIXED and changed.undo == before.undo + 1, f"other text, undo {before.undo + 1}", told(changed)),
            same(f"{label}, undo", first, before),
            same(f"{label}, redo", again, changed),
            same(f"{label}, second undo", last, before),
        ]
    rows += [
        identical("highlight after undo", picture(back), picture(plain)),
        same("shift-right after undo", further.states[-1], onward.states[-1]),
        identical("highlight after undo and shift-right", picture(further), picture(onward)),
        distinct("control: one more letter shows", picture(onward), picture(plain)),
    ]
    return (Check(f"selection {name} survives undo and redo", tuple(rows)),)


def reaching(host):
    whole, place = units(WIDE), put(MIXED, 5)
    clamped = [tuple(min(offset, whole) for offset in reach) for reach in BEYOND]
    trips = (*BEYOND, *clamped, *ODD)
    states = host.replay(place + chain(compose(WIDE, *trip) + key("escape") for trip in trips)).states[len(place):]
    before, shown, after = states[0], states[1::2], states[2::2]
    text, marked = MIXED[:5] + WIDE + MIXED[5:], f"5..{5 + whole}"
    stops = [5 + offset for offset in boundaries(WIDE)]
    rows = []
    for reach, limit, far, near in zip(BEYOND, clamped, shown, shown[len(BEYOND):]):
        wanted = text, 5 + limit[0], 5 + limit[1], marked
        rows += [Row(f"offsets {limit}", near[1:5] == wanted, f"{wanted[0]!r} {wanted[1]}..{wanted[2]} marked {marked}", told(near)),
                 same(f"offsets {reach} like {limit}", far, near)]
    for reach, state in zip(ODD, shown[2 * len(BEYOND):]):
        rows.append(Row(f"offsets {reach}", (state.text, state.marked) == (text, marked) and state.anchor in stops and state.caret in stops,
                        f"{text!r} marked {marked}, caret at one of {stops}", told(state)))
    rows += [same(f"escape after offsets {trip}", state, before) for trip, state in zip(trips, after)]
    return (Check("composition offsets past the draft stay inside it", tuple(rows)),)


def filled(host, unit):
    return " ".join([unit] * math.ceil(FILLED_LINES * (NOTE_END - FIELD_MARGIN) / measure(host, (unit,), NOTE)[unit]))


def lined(host, text):
    states, found = host.replay(commit(text) + (key("home") + key("end") + key("up")) * MOST_LINES, focus=NOTE).states, {}
    for index in range(MOST_LINES):
        line = Line(*states[2 + index * 3:4 + index * 3])
        found[round(line.home.y, 1)] = line
    lines = tuple(found[y] for y in sorted(found))
    edges = [(line.home.caret, line.stop.caret) for line in lines]
    whole = edges[0][0] == 0 and edges[-1][1] == units(text) and all(a[1] == b[0] for a, b in zip(edges, edges[1:]))
    if not (FEWEST_LINES <= len(lines) < MOST_LINES and whole and all(line.home.y == line.stop.y for line in lines)):
        raise Fault(f"home and end cut {units(text)} units into {edges}, not into {FEWEST_LINES} to {MOST_LINES - 1} whole lines")
    return lines


def covered(label, places, spans, seen):
    missed = [x for x in places if not any(low - EDGE <= x <= high + EDGE for low, high in spans)]
    tight = bool(spans) and places[0] - SPARE <= spans[0][0] and spans[-1][1] <= places[-1] + SPARE
    details = "".join(f"; {traced(x, seen)}" for x in missed[:TRACED])
    return Row(label, tight and not missed, f"every letter from {places[0]:.1f} to {places[-1]:.1f} and nothing far beyond",
               f"{spelled(spans)}, {len(missed)} of {len(places)} inked columns outside{details}")


def bounded(label, line, origin, places, flow):
    home, stop = line.home.x - origin.x, line.stop.x - origin.x
    gaps = (places[0] - home, stop - places[-1]) if flow == LTR else (home - places[-1], places[0] - stop)
    good = all(-EDGE <= gap <= limit for gap, limit in zip(gaps, (BEARING, SPARE)))
    return Row(label, good, f"home {'left' if flow == LTR else 'right'} of the letters {places[0]:.1f} to {places[-1]:.1f}, end on the other side",
               f"home {home:.1f}, end {stop:.1f}")


def beside(host, text, number, line, places):
    words = cut(text, line.home.caret, line.stop.caret).strip()
    alone = posed(host, commit(words) + key("tab"), NOTE)
    if abs(alone.states[1].y - alone.states[0].y) > SAME:
        raise Fault(f"line {number} needs more than one line when its words are typed alone: {words!r}")
    wanted = letters(f"line {number} typed alone", band(alone, alone.states[1]))
    good = abs(places[0] - wanted[0]) <= NEAR and abs(places[-1] - wanted[-1]) <= NEAR
    return Row(f"line {number}", good, f"{wanted[0]:.1f} to {wanted[-1]:.1f}", f"{places[0]:.1f} to {places[-1]:.1f}")


def repeated(number, previous, plain, above):
    def shot(replay):
        return grid(replay, math.floor(replay.states[0].y), math.floor(previous.home.y + previous.home.h - 1), NOTE_END)

    wanted = shot(plain)
    spots = [spot for replay in above for spot in differing(shot(replay), wanted)]
    return Row(f"line {number}, lines above drawn again without it", not spots, "identical", extent(spots))


def blends(blank, color, own, tail):
    if tail == blank:
        return color == own
    if own == blank:
        return color == tail
    return sum(color) <= min(sum(own), sum(tail)) + ROUNDING


def explained(number, seen):
    found, above, alone = seen
    if not found.shape == above.shape == alone.shape:
        raise Fault(f"line {number} covers {found.shape}, the lines above {above.shape} and its words alone {alone.shape}")
    blank = paper(found)

    def strays(words):
        return [(x, y) for x, columns in enumerate(zip(found.columns, words, above.columns))
                for y, colors in enumerate(zip(*columns)) if not blends(blank, *colors)]

    spots, aside = strays(alone.columns), strays(alone.columns[1:] + alone.columns[:1])
    hanging = sum(own == blank != tail for columns in zip(alone.columns, above.columns) for own, tail in zip(*columns))
    return (
        Row(f"line {number}", not spots, "every pixel from its own words or the lines above", f"{extent(spots)}, {hanging} pixels only from the lines above"),
        Row("control: its words one column aside", bool(aside), "some pixels differ", extent(aside)),
    )


def wrapped(host, name, unit, flow):
    text = filled(host, unit)
    lines, typed = lined(host, text), commit(text)
    plain, whole = posed(host, typed + key("tab"), NOTE), posed(host, typed + key(ALL), NOTE)
    single = posed(host, typed + key("up", len(lines) - 2) + key("home") + key("shift-end"), NOTE)
    picked, second = single.states[-1], lines[1]
    rows = [Row("line 2 selected", (picked.anchor, picked.caret) == (second.home.caret, second.stop.caret),
                f"{second.home.caret}..{second.stop.caret}", f"{picked.anchor}..{picked.caret}")]
    above = [lines_above(host, text, line) for line in lines]
    seen = [Seen(band(plain, line.home), tails(replays, line), by_itself(host, text, number, line) if flow else None)
            for number, (line, replays) in enumerate(zip(lines, above), 1)]
    painted = [letters(f"line {number}", part.found, part.tails) for number, part in enumerate(seen, 1)]
    rows += [repeated(number, previous, plain, replays) for number, (previous, replays) in enumerate(zip(lines, above[1:]), 2)]
    for number, (line, places, part) in enumerate(zip(lines, painted, seen), 1):
        rows.append(covered(f"line {number}, all selected", places, highlighted(band(whole, line.home)), part))
        spans = highlighted(band(single, line.home))
        rows.append(covered("line 2, alone selected", places, spans, part) if line is second
                    else Row(f"line {number}, line 2 selected", not spans, "no highlight", spelled(spans)))
        if flow:
            rows.append(bounded(f"line {number}, home and end", line, plain.states[0], places, flow))
    checks = [Check(f"wrapped {name}: highlight and line ends follow the painted letters", tuple(rows))]
    if flow:
        moved = tuple(beside(host, text, *item) for item in zip(itertools.count(1), lines, painted))
        checks.append(Check(f"wrapped {name}: a line sits where its words sit when typed alone", moved))
        checks.append(Check(f"wrapped {name}: the last line holds only its words and the tails above it", explained(len(lines), seen[-1])))
    return tuple(checks)


def retold(host, name, unit):
    text = filled(host, unit)
    lines = lined(host, text)
    shot = partial(picture, last=lines[-1].home, right=NOTE_END)
    inner = commit(text) + key("up", len(lines) - 2) + key("home")
    *words, final = text.split(" ")
    stories = (
        ("typed word by word", chain(commit(f"{word} ") for word in words) + commit(final)),
        ("words inserted then undone", inner + commit(EXTRA) + key(UNDO)),
        ("composition shown then dropped", inner + compose(EXTRA, 3, 3) + DROP),
        ("line erased then undone", inner + key("shift-end") + key("backspace") + key(UNDO)),
        ("space erased then typed", inner + key("backspace") + commit(" ")),
    )
    fresh = posed(host, commit(text) + key(ALL), NOTE)
    wanted, rows = shot(fresh), []
    for label, story in stories:
        replay = posed(host, story + key(ALL), NOTE)
        between, _, state = replay.states[-3:]
        rows += [
            Row(f"{label}: other text before the last step", between.text != text, "other text", f"{units(between.text)} of {units(text)} units"),
            same(f"{label}: state", state, fresh.states[-1]._replace(undo=state.undo)),
            identical(f"{label}: picture", shot(replay), wanted),
        ]
    changed = posed(host, inner + commit(EXTRA) + key(ALL), NOTE)
    rows.append(distinct("control: inserted words show", shot(changed), wanted))
    return (Check(f"wrapped {name}: the same text looks the same however it was reached", tuple(rows)),)


def jobs(host):
    for offset in SEAMS:
        yield f"composition at offset {offset}", partial(composing, host, offset)
    yield "caret side", partial(sided, host)
    for name, start in SPANS:
        yield f"selection {name}", partial(undone, host, name, start)
    yield "composition offsets", partial(reaching, host)
    for name, unit, flow in UNITS:
        yield f"wrapped {name}", partial(wrapped, host, name, unit, flow)
    for name, unit in (("hebrew", HEBREW_UNIT), ("mixed", MIXED_WORDS)):
        yield f"history of wrapped {name}", partial(retold, host, name, unit)


def verify(folder):
    began, total, failed = time.monotonic(), 0, 0
    with tempfile.TemporaryDirectory() as work, ThreadPoolExecutor(WORKERS) as pool:
        host = Host(folder, work)
        print(f"empty caret {host.origin.x:.1f},{host.origin.y:.1f}, step markers {'on' if host.marks else 'off, replaying every prefix'}", flush=True)
        for checks in pool.map(guarded, jobs(host)):
            total, failed = total + len(checks), failed + report(checks)
        print(f"{total - failed} of {total} checks passed, {next(host.numbers) - 1} replays, {time.monotonic() - began:.0f} s")
    return failed > 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    if len(sys.argv) != 2:
        sys.exit("usage: BidiAdversarial.py LoomDesktop-folder")
    try:
        sys.exit(verify(sys.argv[1]))
    except (Fault, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"FAIL harness: {type(error).__name__}: {error}")
