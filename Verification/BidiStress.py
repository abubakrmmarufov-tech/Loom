import itertools
import math
import subprocess
import sys
import tempfile
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from typing import NamedTuple

sys.dont_write_bytecode = True

from BidiReplay import (
    ALL, BACKWARD, BEARING, COARSE, EDGE, FINE, HEBREW, HEBREW_POINTS, HEBREW_WORDS, LTR, NEAR, NOTE, RTL, SEARCH, UNDO, WORD, WORKERS,
    Case, Check, Fault, Host, Layout, Place, Row, Run,
    boundaries, click, clusters, commit, compose, composed_selection, cut, furniture, guarded, joined, journey, key, masked_shape,
    painted_caret, put, report, sections, seen, still, units,
)

JOINER = "\u200d"
OPPOSITE = {"left": "right", "right": "left"}
MIDDLE_GAP, LISTED, SPARE_PRESSES = 0.75, 6, 2
LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

POINTED_ENDS = "ל\u05b0ך\u05b8"
POINTED_BETWEEN = "ש\u05b6\u05c1" + POINTED_ENDS
POINTED_WORDS = "ש\u05b8\u05c1לו\u05b9ם עו\u05b9ל\u05b8ם"
VOWELLED = "ك\u064eت\u064eب\u064e"
DOUBLED = "م\u064fح\u064eم\u0651\u064eد"
ACCENTED = "aq\u0301bq\u0301"
LIGATURE = "سلام"
VOWELLED_LIGATURE = "س\u064eل\u064eام\u064c"
THREE_WORDS = HEBREW_WORDS + " טוב"
PUNCTUATED = "שלום, עולם (טוב)!"
ARABIC_WORDS = "مرحبا يا صديقي"
SPACED = "abc שלום def"
TWO_IN_LATIN = "abc שלום עולם def"
LATIN_IN_HEBREW = "שלום abc עולם"
DIGITS_IN_HEBREW = "שלום 123 עולם"


class Probe(NamedTuple):
    name: str
    runs: tuple
    base: str
    extras: tuple = ()
    shades: tuple = ()
    carets: tuple = ()
    collapses: tuple = ()
    stretches: tuple = ()
    ligature: bool = False


def steps(parts):
    return tuple(itertools.chain.from_iterable(parts))


def bare(text):
    return "".join(character for character in text if unicodedata.category(character) != "Mn")


def tally(parts):
    return tuple(itertools.accumulate(map(units, parts), initial=0))


def listed(found, fine):
    more = f"; and {len(found) - LISTED} more" if len(found) > LISTED else ""
    return "; ".join(found[:LISTED]) + more if found else fine


def paired(items):
    return zip(items, items[1:])


def sides(letters, index):
    glue = JOINER if joined(letters[index - 1], letters[index]) else ""
    before, after = "".join(letters[:index]), "".join(letters[index:])
    return before + glue if before == before.strip() else None, glue + after if after == after.strip() else None


def reach(host, texts):
    states = host.replay(steps(key(ALL) + commit(text) + key("home") + key("end") for text in texts)).states
    found = {}
    for index, text in enumerate(texts):
        home, end = states[index * 4 + 3:index * 4 + 5]
        found[text] = max(home.x, end.x) - states[0].x
        if (home.text, end.text, home.caret, end.caret) != (text, text, 0, units(text)) or found[text] <= 0:
            raise Fault(f"cannot measure {text!r}: home {home} end {end}")
    return found


def advances(run, reached):
    letters, whole = clusters(bare(run.text)), reached[bare(run.text)]
    known = [(0.0,)]
    for index in range(1, len(letters)):
        before, after = sides(letters, index)
        known.append((*((reached[before],) if before else ()), *((whole - reached[after],) if after else ())))
    known.append((whole,))
    tight = [max(values) - min(values) <= NEAR for values in known]
    for index, (offset, values) in enumerate(zip(boundaries(run.text), known)):
        if tight[index]:
            yield offset, Place(min(values), max(values), True)
        else:
            low = max(min(v) for v, good in zip(known[:index], tight[:index]) if good)
            high = min(max(v) for v, good in zip(known[index + 1:], tight[index + 1:]) if good)
            yield offset, Place(low, high, False)


def arranged(case, base, reached):
    order = tuple(range(len(case.runs)))[::1 if base == LTR else -1]
    lefts = dict(zip(order, itertools.accumulate((reached[bare(case.runs[index].text)] for index in order), initial=0.0)))
    total = sum(reached[bare(run.text)] for run in case.runs)
    tables, start = [], 0
    for index, run in enumerate(case.runs):
        left, right = lefts[index], lefts[index] + reached[bare(run.text)]
        tables.append(tuple(
            (start + offset, Place(left + p.low, left + p.high, p.exact) if run.flow == LTR else Place(right - p.high, right - p.low, p.exact))
            for offset, p in advances(run, reached)))
        start += units(run.text)
    first, last = (0.0, total) if base == LTR else (total, 0.0)
    offered = [*itertools.chain.from_iterable(tables), (0, Place(first, first, True)), (start, Place(last, last, True))]
    places = {offset: tuple(p for at, p in offered if at == offset) for offset in sorted({at for at, _ in offered})}
    inner = tuple(offset for index in order for offset, _ in tables[index][1:-1][::1 if case.runs[index].flow == LTR else -1])
    return Layout(case, tuple(tables), places, inner, total)


def outline(host, probe):
    case = Case(probe.name, tuple(Run(text, flow) for text, flow in probe.runs), ())
    text, letters = case.text, [clusters(bare(run.text)) for run in case.runs]
    halves = (half for parts in letters for index in range(1, len(parts)) for half in sides(parts, index) if half)
    wanted = tuple(dict.fromkeys((text, bare(text), *map("".join, letters), *halves)))
    reached = reach(host, wanted)
    layout = arranged(case, probe.base, reached)
    low, high = still(host, (text, FINE)).extent()
    loose = [str(offset) for table in layout.tables for offset, place in table if not place.exact]
    rows = [Row("painted ink", -EDGE <= low <= BEARING and layout.total - BEARING <= high <= layout.total + EDGE,
                f"about 0.0 to {layout.total:.1f}", f"{low:.1f} to {high:.1f}")]
    if text != bare(text):
        rows.append(Row("marks add no width", abs(reached[text] - reached[bare(text)]) <= NEAR, f"{reached[bare(text)]:.1f}", f"{reached[text]:.1f}"))
    if len(case.runs) > 1:
        rows.append(Row("runs fill the line", abs(reached[bare(text)] - layout.total) <= EDGE, f"{layout.total:.1f}", f"{reached[bare(text)]:.1f}"))
    if not probe.ligature:
        rows.append(Row("edges measured two ways", not loose, "agree at every letter", f"disagree at {' '.join(loose)}" if loose else "agree"))
    return layout, Check(f"{probe.name}: letters measured without marks", tuple(rows))


def walking(host, layout):
    return journey(host, layout, COARSE)


def middles(layout):
    return [(a.middle + b.middle) / 2 for table in layout.tables for (_, a), (_, b) in paired(table)]


def sweeping(host, layout):
    text, twin, avoided = layout.text, bare(layout.text), middles(layout)
    xs = [x for x in range(-3, math.ceil(layout.total) + 4) if all(abs(x - middle) > MIDDLE_GAP for middle in avoided)]
    clicks = steps(click(host.origin.x + x, host.line) for x in xs)
    mine, other = (host.replay(commit(word) + clicks).states for word in (text, twin))
    edges, wrong = dict(zip(boundaries(twin), boundaries(text))), []
    for x, state, control in zip(xs, mine[2:], other[2:]):
        wanted = edges.get(control.caret)
        if state.text != text or not state.anchor == state.caret == wanted or abs(state.x - control.x) > NEAR:
            wrong.append(f"click {x} gives {seen(state, mine[0], text)} not {wanted} @{control.x - other[0].x:.1f}")
    reached = sorted({control.caret for control in other[2:]})
    return (Check(f"{layout.case.name}: clicks ignore marks", (
        Row(f"{len(xs)} clicks", not wrong, "the letter edges of the same word without marks", listed(wrong, "the same edges")),
        Row("clicks without marks", tuple(reached) == boundaries(twin), f"reach {' '.join(map(str, boundaries(twin)))}", f"reach {' '.join(map(str, reached))}"),
    )),)


def onward(layout):
    return "right" if layout.places[0][-1].middle < layout.total / 2 else "left"


def columns(layout):
    found = []
    for x in sorted(place.middle for table in layout.tables for _, place in table):
        if not found or x - found[-1] > NEAR:
            found.append(x)
    return found if onward(layout) == "right" else found[::-1]


def crossing(host, layout):
    text, go, xs = layout.text, onward(layout), columns(layout)
    setup, turn = put(text, 0), OPPOSITE[go]
    states = host.replay(setup + (key(go) + key(turn) + key(go)) * (len(xs) - 1)).states
    origin, trail = states[0], states[len(setup):]
    groups = [trail[index:index + 3] for index in range(1, len(trail), 3)]
    visited, undone = [trail[0], *(group[2] for group in groups)], []
    for before, (there, back, again) in zip(visited, groups):
        if abs(back.x - before.x) > NEAR or abs(again.x - there.x) > NEAR:
            undone.append(" then ".join(seen(state, origin, text) for state in (before, there, back, again)))
    kept = all(state.text == text and state.anchor == state.caret for state in trail)
    every = kept and all(abs(state.x - origin.x - x) <= NEAR for state, x in zip(visited, xs))
    return (Check(f"{layout.case.name}: {go} arrow crosses one letter at a time", (
        Row("every edge in turn", every, " ".join(f"{x:.1f}" for x in xs), " ".join(seen(state, origin, text) for state in visited)),
        Row(f"{turn} undoes {go}", not undone, "returns to the same edge", listed(undone, "always")),
    )),)


def native(run):
    if run.flow == LTR:
        return "x"
    return "د" if "\u0600" <= run.text.strip()[0] <= "\u06ff" else "א"


def beside(host, layout):
    text, aims = layout.text, []
    for run, table in zip(layout.case.runs, layout.tables):
        letters = clusters(run.text)
        for (offset, outer), (_, inner), letter in ((table[0], table[1], letters[0]), (table[-1], table[-2], letters[-1])):
            if letter[0].isalnum():
                aims.append((outer.middle + (inner.middle - outer.middle) / 4, offset, native(run), letter))
    parts = [key(ALL) + commit(text) + click(host.origin.x + x, host.line) + commit(typed) for x, _, typed, _ in aims]
    states, rows = host.replay(steps(parts)).states, []
    for (x, offset, typed, letter), part in zip(aims, sections(states[1:], map(len, parts))):
        wanted, state = cut(text, 0, offset) + typed + cut(text, offset), part[-1]
        good = state.text == wanted and state.anchor == state.caret == offset + units(typed)
        rows.append(Row(f"{typed} after a click at {x:.1f} on the outer half of {letter}", good, f"{wanted!r} {offset + units(typed)}",
                        f"{state.text!r} {state.anchor}..{state.caret}"))
    return (Check(f"{layout.case.name}: typing lands beside the clicked letter", tuple(rows)),)


def collapsing(host, layout, ranges):
    text, rows = layout.text, []
    parts = [key(ALL) + compose(text, start, end) + key(side) for start, end in ranges for side in ("left", "right")]
    states = host.replay(steps(parts)).states
    ended = [part[-1] for part in sections(states[1:], map(len, parts))]
    for (start, end), left, right in zip(ranges, ended[::2], ended[1::2]):
        spans, logical = layout.spans(start, end), [place.middle for offset in (start, end) for place in layout.places[offset]]
        good = all(
            state.text == text and state.anchor == state.caret and any(abs(state.x - states[0].x - x) <= NEAR for x in edges)
            for state, edges in ((left, (spans[0][0], min(logical))), (right, (spans[-1][1], max(logical)))))
        shown = ", ".join(f"{low:.1f}..{high:.1f}" for low, high in spans)
        rows.append(Row(f"{start}..{end}", good and right.x - left.x > BACKWARD, f"left arrow on a left edge and right arrow on a right edge of {shown}",
                        f"left {seen(left, states[0], text)}, right {seen(right, states[0], text)}"))
    return (Check(f"{layout.case.name}: arrows collapse a selection to their own side", tuple(rows)),)


def stretching(host, layout, moves):
    text, rows = layout.text, []
    setups = [put(text, start) for start, _, _ in moves]
    parts = [setup + key(f"shift-{go}", count) + key(f"shift-{OPPOSITE[go]}", count) for setup, (_, go, count) in zip(setups, moves)]
    for setup, (start, go, count), part in zip(setups, moves, sections(host.replay(steps(parts)).states[1:], map(len, parts))):
        trail = part[len(setup):]
        good = all(state.text == text and state.anchor == start for state in trail) and trail[-1].caret == start and trail[count - 1].caret != start
        rows.append(Row(f"{count} times shift-{go} from {start} and back", good, f"anchor {start}, finally {start}..{start}",
                        " ".join(f"{state.anchor}..{state.caret}" for state in trail)))
    return (Check(f"{layout.case.name}: extending is undone by the opposite arrow", tuple(rows)),)


def ligated(host, layout):
    text, parts, edges = layout.text, clusters(layout.text), boundaries(layout.text)
    alef = next((index for index, part in enumerate(parts) if part[0] == "ا"), 0)
    hidden, without, go = edges[alef], "".join(parts[:alef] + parts[alef + 1:]), heading(host, text)
    legs = put(text, 0), key(go, len(parts) + 2), key(OPPOSITE[go], len(parts) + 2)
    cuts = put(text, edges[alef + 1]) + key("backspace"), put(text, hidden) + key("delete")
    states = host.replay(steps((*legs, *cuts))).states
    origin, (setup, there, back, erased, deleted) = states[0], sections(states[1:], map(len, (*legs, *cuts)))
    rows = []
    for name, trail, order in ((go, (setup[-1], *there), 1), (OPPOSITE[go], (there[-1], *back), -1)):
        visited = [caret for caret, _ in itertools.groupby(state.caret for state in trail) if caret != hidden]
        against = any((b.x - a.x) * (1 if name == "right" else -1) < -BACKWARD for a, b in paired(trail))
        placed = all(state.text == text and state.anchor == state.caret and layout.fits(state.caret, state.x - origin.x) for state in trail)
        wanted = [offset for offset in edges[::order] if offset != hidden]
        rows.append(Row(f"{name} arrow", visited == wanted and placed and not against, f"{layout.total:.1f} wide, {name}ward through " + " ".join(map(str, wanted)),
                        " ".join(seen(state, origin, text) for state in trail)))
    for name, state in (("backspace after alef", erased[-1]), ("delete before alef", deleted[-1])):
        rows.append(Row(name, (state.text, state.anchor, state.caret) == (without, hidden, hidden), f"{without!r} {hidden}", f"{state.text!r} {state.anchor}..{state.caret}"))
    return (Check(f"{layout.case.name}: lam alef stays two letters", tuple(rows)),)


PROBES = (
    Probe("pointed hebrew", ((HEBREW_POINTS, RTL),), RTL, (walking, sweeping), ((0, 3), (3, 6)), (3,)),
    Probe("hebrew pointed at both ends", ((POINTED_ENDS, RTL),), RTL, (walking, sweeping), ((0, 2), (2, 4)), (2, 4)),
    Probe("vowelled arabic", ((VOWELLED, RTL),), RTL, (walking, sweeping), ((2, 4),), (6,)),
    Probe("arabic with two marks on a letter", ((DOUBLED, RTL),), RTL, (walking, sweeping), ((2, 7),)),
    Probe("joined arabic", (("مرحبا", RTL),), RTL, (walking,), ((1, 4),)),
    Probe("latin uncomposed accents", ((ACCENTED, LTR),), LTR, (walking, sweeping), ((1, 3),)),
    Probe("hebrew in brackets", (("שלום (עולם)", RTL),), RTL, (walking,)),
    Probe("pointed hebrew in latin", (("abc", LTR), (POINTED_BETWEEN, RTL), ("def", LTR)), LTR, (walking, beside), ((1, 6),)),
    Probe("vowelled arabic in latin", (("ab ", LTR), (VOWELLED, RTL), (" cd", LTR)), LTR, (walking, beside), ((1, 5),)),
    Probe("joined arabic in latin", (("abc", LTR), ("مرحبا", RTL), ("def", LTR)), LTR, (crossing, beside), ((1, 6),), (), ((3, 8), (1, 6), (5, 9))),
    Probe("mixed run seams", (("abc", LTR), (HEBREW, RTL), ("def", LTR)), LTR, (crossing, beside), (), (),
          ((3, 7), (1, 5), (5, 8), (4, 6), (0, 10)), ((2, "right", 4), (8, "left", 4), (5, "right", 4), (5, "left", 4))),
    Probe("latin in hebrew", (("שלום ", RTL), ("abc", LTR), (" עולם", RTL)), RTL, (walking, crossing, beside), ((2, 6),), (),
          ((5, 8), (2, 6), (7, 11), (0, 13)), ((3, "left", 3), (10, "right", 3), (6, "right", 3))),
    Probe("lam alef", ((LIGATURE, RTL),), RTL, (ligated,), ligature=True),
    Probe("vowelled lam alef", ((VOWELLED_LIGATURE, RTL),), RTL, (ligated,), ligature=True),
)


def explore(host, probe):
    layout, measured = outline(host, probe)
    work = [(f"{probe.name}: {extra.__name__}", partial(extra, host, layout)) for extra in probe.extras]
    work += [(f"{probe.name}: highlight {span}", partial(composed_selection, host, layout, *span, FINE)) for span in probe.shades]
    work += [(f"{probe.name}: painted caret {offset}", partial(painted_caret, host, layout, offset, FINE, None)) for offset in probe.carets]
    if probe.collapses:
        work.append((f"{probe.name}: collapsing", partial(collapsing, host, layout, probe.collapses)))
    if probe.stretches:
        work.append((f"{probe.name}: stretching", partial(stretching, host, layout, probe.stretches)))
    return (measured, *itertools.chain.from_iterable(map(guarded, work)))


def heading(host, text):
    setup = put(text, 0)
    states = host.replay(setup + key("left") + setup + key("right")).states
    ahead = [name for name, state in (("left", states[len(setup) + 1]), ("right", states[-1])) if state.caret > 0]
    if len(ahead) != 1:
        raise Fault(f"plain arrows leave the start of {text!r} with {' and '.join(ahead) or 'neither key'}")
    return ahead[0]


def latin(text):
    letters = iter(LETTERS)
    return "".join(next(letters) if part[0].isalpha() else part for part in clusters(text))


def mapped(text, twin, state):
    parts, at, gone = clusters(text), state.caret, len(twin) - len(state.text)
    if state.text != (twin[:at] + twin[at + gone:] if gone else twin):
        raise Fault(f"the latin control holds {state.text!r} instead of a part of {twin!r}")
    kept = parts[:at] + parts[at + gone:] if gone else parts
    edges = tally(kept)
    return "".join(kept), edges[state.anchor], edges[at]


def level(state, origin):
    return round((state.y - origin.y) / origin.h) if state.anchor == state.caret else 0


def path(items, text):
    return " ".join(
        (str(caret) if anchor == caret else f"{anchor}..{caret}") + (f" on line {line + 1}" if line else "") + ("" if now == text else f" {now!r}")
        for now, anchor, caret, line in items)


def compare(host, title, text, trips, go="right", focus=SEARCH):
    twin = latin(text)
    mine, other = trips(text, boundaries(text), go, OPPOSITE[go]), trips(twin, boundaries(twin), "right", "left")
    results = [host.replay(steps(setup + keys for _, setup, keys in trip), focus=focus).states for trip in (mine, other)]
    parts = [sections(states[1:], [len(setup + keys) for _, setup, keys in trip]) for states, trip in zip(results, (mine, other))]
    rows = []
    for (label, setup, _), (_, base, _), ours, theirs in zip(mine, other, *parts):
        got = [(state.text, state.anchor, state.caret, level(state, results[0][0])) for state in ours[len(setup):]]
        wanted = [(*mapped(text, twin, state), level(state, results[1][0])) for state in theirs[len(base):]]
        rows.append(Row(label, got == wanted, path(wanted, text), path(got, text)))
    return (Check(title, tuple(rows)),)


def word_trips(subject, edges, go, turn):
    home, forth, back, wider = put(subject, 0), f"{WORD}-{go}", f"{WORD}-{turn}", f"{WORD}-shift-{go}"
    count = len(subject.split()) + 1
    return (
        (f"{forth} from the start, then {back}", home, key(forth, count) + key(back, count)),
        (f"{forth} from inside a word", home + key(go, 2), key(forth)),
        (f"{back} from inside a word", home + key(go, 2), key(back)),
        (f"{wider} twice and back once", home, key(wider, 2) + key(f"{WORD}-shift-{turn}")),
        (f"{wider}, then {turn}", home, key(wider) + key(turn)),
        (f"{wider}, then {go}", home, key(wider) + key(go)),
    )


def words_agree(host, name, text):
    go = heading(host, text)
    return compare(host, f"{name}: word arrows go the way plain arrows go and stop where latin words do", text, word_trips, go)


def cutting_trips(subject, edges, go, turn):
    return tuple(
        (f"{name} at letter {index}", put(subject, offset), key(name))
        for name in (f"{WORD}-backspace", f"{WORD}-delete") for index, offset in enumerate(edges))


def travelled(host, text, erase):
    twin, edges, go = latin(text), boundaries(text), heading(host, text)
    controls = [put(twin, offset) + key(erase) for offset in range(len(twin) + 1)]
    table = [part[-1] for part in sections(host.replay(steps(controls)).states[1:], map(len, controls))]
    parts, rows = [put(text, 0) + key(go, count) + key(erase) for count in range(len(edges) + SPARE_PRESSES)], []
    ends = [part[-2:] for part in sections(host.replay(steps(parts)).states[1:], map(len, parts))]
    for count, (before, after) in enumerate(ends):
        found = after.text, after.anchor, after.caret
        wanted = mapped(text, twin, table[edges.index(before.caret)]) if before.caret in edges else None
        rows.append(Row(f"{count} times {go} to {before.caret}", found == wanted, str(wanted), str(found)))
    last = ends[-1][0].caret
    rows.append(Row(f"{go} arrow", last == edges[-1], f"arrives at {edges[-1]}", f"arrives at {last}"))
    return (Check(f"{erase} after plain arrows in {text}: removes what precedes the offset", tuple(rows)),)


def word_edges(text):
    known, offsets = [part[0].isalnum() for part in clusters(text)], boundaries(text)
    return {0, offsets[-1], *(offset for offset, (a, b) in zip(offsets[1:], paired(known)) if a != b)}


def roamed(trail, goal, sign):
    carets = [state.caret for state in trail]
    if goal not in carets:
        return False
    at = carets.index(goal)
    moving = all((a.caret, round(a.x)) != (b.caret, round(b.x)) for a, b in paired(trail[:at + 1]))
    logical = all((b - a) * (1 if goal else -1) >= 0 for a, b in paired(carets))
    visual = all(sign * (b.x - a.x) >= -BACKWARD for a, b in paired(trail))
    return moving and set(carets[at:]) == {goal} and (logical or visual)


def roaming(host, text):
    whole, stops, go = units(text), word_edges(text), heading(host, text)
    turn, presses = OPPOSITE[go], len(stops)
    legs = (
        put(text, 0), key(f"{WORD}-{go}", presses), put(text, whole), key(f"{WORD}-{turn}", presses),
        put(text, 0), key(f"{WORD}-shift-{go}", presses), key(f"{WORD}-shift-{turn}", presses),
    )
    states = host.replay(steps(legs)).states
    origin, (home, there, end, back, _, wider, narrower) = states[0], sections(states[1:], map(len, legs))
    rows = []
    for name, trail, goal in ((go, (home[-1], *there), whole), (turn, (end[-1], *back), 0)):
        good = all(state.text == text and state.anchor == state.caret for state in trail) and roamed(trail, goal, 1 if name == "right" else -1)
        shown = " ".join(seen(state, origin, text) for state in trail)
        rows.append(Row(f"{WORD}-{name}", good, f"every press advances, by offset or on screen, until {goal}", shown))
        rows.append(Row(f"{WORD}-{name} stops", {state.caret for state in trail} <= stops, f"only at {' '.join(map(str, sorted(stops)))}", shown))
    fixed = all((state.text, state.anchor) == (text, 0) for state in (*wider, *narrower))
    rows.append(Row("extending and back", fixed and wider[-1].caret == whole and narrower[-1].caret == 0, f"0..{whole}, then 0..0",
                    " ".join(f"{state.anchor}..{state.caret}" for state in (*wider, *narrower))))
    return (Check(f"word arrows across {text}", tuple(rows)),)


def masked_words(host, secret):
    forth, back = f"{WORD}-right", f"{WORD}-left"
    script = (
        *key("home"), *key(forth, 4), *key(back, 4), *key(f"{WORD}-shift-right", 2), *key("left"), *key("end"), *key(f"{WORD}-shift-left"), *key("right"),
        *key("end"), *key(f"{WORD}-backspace"), *key(UNDO), *key("home"), *key(f"{WORD}-delete"), *key(UNDO),
        *key("home"), *key("right", 2), *key(f"{WORD}-backspace"), *key(UNDO),
    )
    enter, twin = key("tab", 2), latin(secret)
    mine, other = (host.replay(enter + commit(word) + script) for word in (secret, twin))
    skipped = len(enter) + 2
    pairs = list(zip(script, mine.states[skipped:], other.states[skipped:]))
    wrong = [f"{index} {name} {masked_shape(a)} not {masked_shape(b)}" for index, ((_, name), a, b) in enumerate(pairs, 1) if masked_shape(a) != masked_shape(b)]
    stops, exposed = [b.caret for _, _, b in pairs[:5]], [line for line in mine.log if any(word in line for word in secret.split())]
    return (Check(f"secure field with {len(secret.split())} words: word keys behave like latin", (
        Row(f"{len(pairs)} keys", not wrong, "the states of a latin secret", listed(wrong, "the same")),
        Row("latin control", len(set(stops)) > 1, f"{forth} moves", " ".join(map(str, stops))),
        Row("log", not exposed, "no secret text", f"{len(exposed)} lines with it" if exposed else "none"),
    )),)


def growing(host, name, text):
    states, rows = host.replay(steps(map(commit, text))).states, []
    for count, state in enumerate(states[1:], 1):
        now = text[:count]
        good = state.text == now and state.anchor == state.caret == units(now) and abs(state.x - states[0].x) <= NEAR
        rows.append(Row(f"U+{ord(now[-1]):04X}", good, f"{units(now)} @0.0", seen(state, states[0], now)))
    return (Check(f"{name}: typing letter and mark in turn keeps the caret on the left edge", tuple(rows)),)


def two_lines(subject):
    first, second = subject.split("\n")
    return key(ALL) + commit(first) + key("enter") + commit(second) + key("up", 2) + key("home")


def line_trips(subject, edges, go, turn):
    start, first = two_lines(subject), len(clusters(subject.split("\n")[0]))
    return (
        (f"{go} through both lines, then {turn}", start, key(go, len(edges)) + key(turn, len(edges))),
        (f"shift-{go} over the break, then shift-{turn}", start, key(f"shift-{go}", first + 3) + key(f"shift-{turn}", 4)),
        ("backspace at the start of the second line", start + key("down") + key("home"), key("backspace")),
        ("delete at the end of the first line", start + key("end"), key("delete")),
    )


def line_word_trips(subject, edges, go, turn):
    return ((f"{WORD}-{go} through both lines, then {WORD}-{turn}", two_lines(subject), key(f"{WORD}-{go}", 3) + key(f"{WORD}-{turn}", 3)),)


def lines_agree(host, title, text, trips):
    return compare(host, title, text, trips, heading(host, text.split("\n")[0]), NOTE)


def threading(host, name, words):
    text = " ".join([words] * 8)
    whole, go = units(text), heading(host, words)
    count, setup = whole + 3, commit(text) + key("up", 4) + key("home")
    states = host.replay(setup + key(go, count) + key(OPPOSITE[go], count), focus=NOTE).states
    start = len(setup)
    legs = (go, states[start:start + count + 1], range(whole + 1)), (OPPOSITE[go], states[start + count:], range(whole, -1, -1))
    rows = [Row("wraps", level(states[1], states[0]) > 0, "more than one line", f"end on line {level(states[1], states[0]) + 1}")]
    for key_name, trail, wanted in legs:
        visited = [caret for caret, _ in itertools.groupby(state.caret for state in trail)]
        off = next((index for index, (a, b) in enumerate(zip(visited, wanted)) if a != b), min(len(visited), len(wanted)))
        good = visited == list(wanted) and all(state.text == text and state.anchor == state.caret for state in trail)
        rows.append(Row(f"{key_name} arrow", good, f"every offset from {wanted[0]} to {wanted[-1]}",
                        "every offset" if good else f"{off} in turn, then {' '.join(map(str, visited[off:off + 4])) or 'no further'}"))
    return (Check(f"wrapped {name}: arrows pass every letter", tuple(rows)),)


def jobs(host):
    yield "fixture", partial(furniture, host)
    for probe in PROBES:
        yield f"{probe.name}: letters measured without marks, without which its other checks are skipped", partial(explore, host, probe)
    for name, text in (("hebrew marks", POINTED_ENDS), ("arabic marks", VOWELLED)):
        yield f"{name} typed", partial(growing, host, name, text)
    pure = ("hebrew words", THREE_WORDS), ("hebrew with punctuation", PUNCTUATED), ("pointed hebrew words", POINTED_WORDS), ("arabic words", ARABIC_WORDS)
    for name, text in pure:
        yield f"{name}: word arrows", partial(words_agree, host, name, text)
    for name, text in (*pure, ("hebrew between latin", SPACED), ("latin between hebrew", LATIN_IN_HEBREW), ("digits between hebrew", DIGITS_IN_HEBREW)):
        title = f"{name}: word deletion cuts what it cuts in latin"
        yield title, partial(compare, host, title, text, cutting_trips)
    for text in (SPACED, LATIN_IN_HEBREW):
        for erase in ("backspace", f"{WORD}-backspace"):
            yield f"{erase} after plain arrows in {text}", partial(travelled, host, text, erase)
    for text in ("abc defg hijk lmn", TWO_IN_LATIN, LATIN_IN_HEBREW, DIGITS_IN_HEBREW):
        yield f"word arrows across {text}", partial(roaming, host, text)
    for secret in (THREE_WORDS, "abc " + HEBREW):
        yield f"secure field with {len(secret.split())} words", partial(masked_words, host, secret)
    lines = HEBREW + "\nעולם"
    for title, trips in (("two hebrew lines: letters and deletion match latin", line_trips), ("two hebrew lines: word arrows match latin", line_word_trips)):
        yield title, partial(lines_agree, host, title, lines, trips)
    for name, words in (("latin", "abcd efgh"), ("hebrew", HEBREW_WORDS)):
        yield f"wrapped {name}: arrows pass every letter", partial(threading, host, name, words)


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
        sys.exit("usage: BidiStress.py LoomDesktop-folder")
    try:
        sys.exit(verify(sys.argv[1]))
    except (Fault, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"FAIL harness: {type(error).__name__}: {error}")
