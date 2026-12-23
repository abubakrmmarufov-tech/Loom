import itertools
import math
import pathlib
import re
import struct
import subprocess
import sys
import tempfile
import time
import unicodedata
import zlib
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from typing import NamedTuple

WIDTH, HEIGHT = 420, 560
SEARCH, NOTE, BLANK = ("--click", "200,133"), ("--click", "200,175"), ("--click", "350,500")
FIELD_MARGIN, BUTTON_ROOM, CONTROL, SETTLE = 24, 30, "a", ("--wait", "1")
BUTTON = WIDTH - FIELD_MARGIN - BUTTON_ROOM
COARSE, FINE = 1, 2
WORKERS, TIMEOUT, BLINK_RETRIES = 4, 180, 3
NEAR, EDGE, BACKWARD, BEARING = 1.0, 1.5, 0.5, 3.5
TINT, TINT_SPREAD, TINTED_ROWS, CARET_ROWS, INKED = 24, 6, 0.1, 0.9, 0.5
WORST_MATCH, CLEAR_MATCH = 0.5, 0.1
LTR, RTL = "ltr", "rtl"

PRIMARY = "cmd" if sys.platform == "darwin" else "ctrl"
WORD = "alt" if sys.platform == "darwin" else "ctrl"
ALL, COPY, UNDO, REDO = f"{PRIMARY}-a", f"{PRIMARY}-c", f"{PRIMARY}-z", f"{PRIMARY}-shift-z"

FIELD = re.compile(r'LoomDesktop: field (\d+) (secure|".*") selection (\d+)\.\.(\d+) marked (none|\d+\.\.\d+) undo (\d+) caret (\S+) (\S+) (\S+) (\S+)$')
MARK = re.compile(r"LoomDesktop: unknown key mark-\d+$")
COPIED = re.compile(r'LoomDesktop: copied (".*")$')
TROUBLE = re.compile(r"LoomDesktop: unknown |Loom (capture|text|fonts): |panicked at")
ESCAPE = re.compile(r"\\(?:u\{([0-9A-Fa-f]+)\}|(.))")

HEBREW = "שלום"
HEBREW_WORDS = "שלום עולם"
HEBREW_POINTS = "ש\u05b8\u05c1לו\u05b9ם"
HEBREW_EMOJI = "אב😀גד"
FAMILY = "👨\u200d👩\u200d👧"
ARABIC_UNJOINED = "وزارة"
ARABIC_JOINED = "مرحبا"
ENDS_JOINING = "اأإآدذرزوةىء"
MIXED = "abc" + HEBREW + "def"


class Fault(Exception):
    pass


class State(NamedTuple):
    session: int
    text: object
    anchor: int
    caret: int
    marked: str
    undo: int
    x: float
    y: float
    w: float
    h: float


class Replay(NamedTuple):
    states: tuple
    log: tuple
    image: pathlib.Path
    scale: int


class Row(NamedTuple):
    label: str
    passed: bool
    expected: str
    observed: str


class Check(NamedTuple):
    name: str
    rows: tuple


class Move(NamedTuple):
    label: str
    steps: tuple
    text: str
    spots: tuple
    undo: object = None


class Run(NamedTuple):
    text: str
    flow: str


class Case(NamedTuple):
    name: str
    runs: tuple
    orders: tuple

    @property
    def text(self):
        return "".join(run.text for run in self.runs)


class Place(NamedTuple):
    low: float
    high: float
    exact: bool

    @property
    def middle(self):
        return (self.low + self.high) / 2

    def holds(self, x, slack=NEAR):
        return self.low - slack <= x <= self.high + slack


class Layout(NamedTuple):
    case: Case
    tables: tuple
    places: dict
    inner: tuple
    total: float

    @property
    def text(self):
        return self.case.text

    def fits(self, offset, x):
        return any(place.holds(x) for place in self.places.get(offset, ()))

    def wanted(self, offset):
        spots = dict.fromkeys(f"{p.low:.1f}" if p.high - p.low < 0.1 else f"{p.low:.1f}..{p.high:.1f}" for p in self.places[offset])
        return f"{offset} @" + " or ".join(spots)

    def owners(self, x):
        return tuple(offset for offset, places in self.places.items() if any(p.exact and abs(p.middle - x) <= NEAR for p in places))

    def inside(self, offset):
        return next(place.middle for place in self.places[offset] if place.exact)

    def aims(self):
        found = []
        for run, table in zip(self.case.runs, self.tables):
            for index, (_, place) in enumerate(table):
                if not place.exact:
                    continue
                for step in (-1, 1):
                    if not 0 <= index + step < len(table):
                        continue
                    other = table[index + step][1]
                    distance = abs(other.middle - place.middle) / 4 if other.exact else 0.8
                    toward = step if run.flow == LTR else -step
                    found.append((place.middle + toward * distance, place.middle))
        return (*found, (-4.0, 0.0), (self.total + 4, self.total), (self.total + 60, self.total))

    def spans(self, start, end):
        found = []
        for table in self.tables:
            places = dict(table)
            low, high = max(start, table[0][0]), min(end, table[-1][0])
            if low < high:
                found.append(tuple(sorted((places[low].middle, places[high].middle))))
        merged = []
        for low, high in sorted(found):
            if merged and low - merged[-1][1] < 0.6:
                merged[-1] = (merged[-1][0], high)
            else:
                merged.append((low, high))
        return tuple(merged)


class Strip(NamedTuple):
    first: int
    scale: int
    origin: float
    columns: tuple

    @property
    def shape(self):
        return self.first, self.scale, self.origin, len(self.columns), len(self.columns[0])

    def at(self, index):
        return (self.first + index) / self.scale - self.origin


class Control(NamedTuple):
    strip: Strip
    width: float


class Ink(NamedTuple):
    strip: Strip
    dark: tuple

    def extent(self):
        inked = [index for index, value in enumerate(self.dark) if value > INKED]
        return (self.strip.at(inked[0]), self.strip.at(inked[-1] + 1)) if inked else (math.inf, -math.inf)


def alone(text, flow):
    return ((Run(text, flow),), (((0,), flow),))


def among(*pieces):
    return tuple(Run(text, flow) for text, flow in pieces), ((tuple(range(len(pieces))), LTR),)


CASES = (
    Case("latin", *alone("abcdef", LTR)),
    Case("latin accents", *alone("ae\u0301bc", LTR)),
    Case("hebrew", *alone(HEBREW, RTL)),
    Case("hebrew words", *alone(HEBREW_WORDS, RTL)),
    Case("hebrew points", *alone(HEBREW_POINTS, RTL)),
    Case("hebrew emoji", *alone(HEBREW_EMOJI, RTL)),
    Case("hebrew family emoji", *alone("א" + FAMILY + "ב", RTL)),
    Case("arabic unjoined", *alone(ARABIC_UNJOINED, RTL)),
    Case("arabic joined", *alone(ARABIC_JOINED, RTL)),
    Case("hebrew in latin", *among(("abc", LTR), (HEBREW, RTL), ("def", LTR))),
    Case("hebrew word in latin", *among(("abc ", LTR), (HEBREW, RTL), (" def", LTR))),
    Case("arabic in latin", *among(("abc", LTR), (ARABIC_JOINED, RTL), ("def", LTR))),
    Case("hebrew after latin", *among(("abc", LTR), (HEBREW, RTL))),
    Case("hebrew after emoji", *among(("a😀", LTR), (HEBREW, RTL), ("z", LTR))),
    Case("latin after hebrew", (Run(HEBREW, RTL), Run("abc", LTR)), (((1, 0), RTL), ((0, 1), LTR))),
    Case("digits after hebrew", (Run(HEBREW, RTL), Run("123", LTR)), (((1, 0), RTL),)),
    Case("digits between scripts", (Run("abc", LTR), Run(HEBREW, RTL), Run("123", LTR), Run("def", LTR)), (((0, 2, 1, 3), LTR),)),
)

RESCALED = ("latin", "hebrew", "arabic joined", "hebrew in latin")
COMPOSED = {
    "latin": ((1, 4),),
    "hebrew": ((1, 3), (0, 2), (0, 4)),
    "arabic unjoined": ((1, 3),),
    "hebrew in latin": ((1, 5), (5, 8), (4, 6), (0, 10)),
    "hebrew word in latin": ((2, 6),),
    "latin after hebrew": ((2, 5),),
    "digits between scripts": ((5, 9),),
}
DRAGGED = {
    "latin": ((1, 4),),
    "hebrew": ((1, 3), (3, 1)),
    "arabic unjoined": ((1, 3),),
    "hebrew in latin": ((1, 5), (5, 1)),
    "hebrew word in latin": ((2, 6),),
}
PAINTED = {"latin": (0, 6), "hebrew": (0, 2, 4), "arabic joined": (0, 5), "hebrew in latin": (0, 5, 10)}
WORDS = {
    "hebrew words": (((1, 2), (0, 4)), ((6, 7), (5, 9))),
    "hebrew word in latin": (((1, 2), (0, 3)), ((5, 6), (4, 8)), ((10, 11), (9, 12))),
}
SECRETS = ((HEBREW, "abcd"), ("א😀ב", "a😀b"), ("ש\u05b8\u05c1לו", "e\u0301\u0302bc"))


def key(name, count=1):
    return (("--key", name),) * count


def commit(text):
    return (("--commit", text),)


def compose(text, start, end):
    return (("--preedit", f"{text}@{start},{end}"),)


def click(x, y):
    return (("--click", f"{x:.3f},{y:.3f}"),)


def press(start, end, y, clicks):
    return (("--select", f"{start:.3f},{y:.3f},{end:.3f},{y:.3f},{clicks}"),)


def units(text):
    return len(text.encode("utf-16-le")) // 2


def cut(text, start, end=None):
    return text.encode("utf-16-le")[start * 2:None if end is None else end * 2].decode("utf-16-le")


def put(text, offset):
    before, after = cut(text, 0, offset), cut(text, offset)
    if before and after:
        return key(ALL) + commit(after) + key("home") + commit(before)
    return key(ALL) + commit(text) + (() if before else key("home"))


def clusters(text):
    parts = []
    for character in text:
        extends = unicodedata.category(character) in ("Mn", "Me") or character == "\u200d"
        if parts and (extends or parts[-1].endswith("\u200d")):
            parts[-1] += character
        else:
            parts.append(character)
    return tuple(parts)


def boundaries(text):
    return tuple(itertools.accumulate(map(units, clusters(text)), initial=0))


def plain(quoted):
    named = {"n": "\n", "r": "\r", "t": "\t", "0": "\0"}
    return ESCAPE.sub(lambda m: chr(int(m[1], 16)) if m[1] else named.get(m[2], m[2]), quoted[1:-1])


def fields(log):
    return tuple(map(read, filter(None, map(FIELD.search, log))))


def read(match):
    text = None if match[2] == "secure" else plain(match[2])
    return State(int(match[1]), text, int(match[3]), int(match[4]), match[5], int(match[6]), *(float(match[i]) for i in range(7, 11)))


def copies(log):
    return tuple(plain(match[1]) for match in map(COPIED.search, log) if match)


class Host:
    def __init__(self, folder, work):
        base = pathlib.Path(folder).resolve()
        self.program, self.screen, self.work = base / "LoomDesktop", base / "demo/input.loom", pathlib.Path(work)
        for path in (self.program, self.screen):
            if not path.is_file():
                raise Fault(f"{path} is missing")
        self.numbers = itertools.count(1)
        log, _ = self.launch(key("mark-0"), COARSE, SEARCH)
        states = fields(log)
        if not states or states[0].text != "":
            raise Fault(f"no empty field after the first click: {log}")
        self.origin = states[0]
        self.marks = any(map(MARK.search, log))
        self.controls = {view: self.control(*view) for view in ((COARSE, True), (COARSE, False), (FINE, False))}

    def control(self, scale, focused):
        replay = self.replay(commit(CONTROL) + (() if focused else (BLANK,)), scale)
        return Control(strip(replay), replay.states[1].x - replay.states[0].x)

    @property
    def line(self):
        return self.origin.y + self.origin.h / 2

    def launch(self, steps, scale, focus):
        image = self.work / f"{next(self.numbers)}.png"
        options = itertools.chain.from_iterable((focus, *steps, SETTLE))
        command = [self.program, self.screen, "--verbose", "--size", f"{WIDTH}x{HEIGHT}", "--scale", str(scale), *options, "--shot", image]
        done = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=TIMEOUT)
        log = tuple(line.rstrip("\r") for line in done.stderr.decode("utf-8", "replace").split("\n"))
        trouble = [line for line in log if TROUBLE.search(line) and not MARK.search(line)]
        if done.returncode or trouble or not image.is_file():
            raise Fault(f"exit {done.returncode}: {' / '.join(trouble or log[-6:])}")
        return log, image

    def replay(self, steps, scale=COARSE, focus=SEARCH):
        if not self.marks:
            runs = [self.launch(steps[:count], scale, focus) for count in range(len(steps) + 1)]
            return Replay(tuple(fields(log)[-1] for log, _ in runs), *runs[-1], scale)
        marked = [step for index, own in enumerate(steps, 1) for step in (own, *key(f"mark-{index}"))]
        log, image = self.launch((*key("mark-0"), *marked), scale, focus)
        states, state = [], None
        for line in log:
            if MARK.search(line):
                states.append(state)
            elif match := FIELD.search(line):
                state = read(match)
        if len(states) != len(steps) + 1 or None in states:
            raise Fault(f"{len(states)} step markers for {len(steps)} steps")
        return Replay(tuple(states), log, image, scale)


def unfilter(kind, row, above, step):
    if kind == 2:
        return bytearray((value + up) & 255 for value, up in zip(row, above))
    if kind not in (0, 1, 3, 4):
        raise Fault(f"PNG filter {kind}")
    for i in range(len(row) if kind else 0):
        left, up = row[i - step] if i >= step else 0, above[i]
        if kind == 1:
            guess = left
        elif kind == 3:
            guess = (left + up) // 2
        else:
            corner = above[i - step] if i >= step else 0
            toward = left + up - corner
            guess = min((abs(toward - left), 0, left), (abs(toward - up), 1, up), (abs(toward - corner), 2, corner))[2]
        row[i] = (row[i] + guess) & 255
    return row


def pixels(path, bottom):
    data, at, packed, header = path.read_bytes(), 8, b"", None
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + size]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            packed += body
        at += size + 12
    if header is None or header[2] != 8 or header[3] not in (2, 6) or header[6]:
        raise Fault(f"unsupported PNG {header}")
    step = 4 if header[3] == 6 else 3
    stride, count = header[0] * step, min(bottom, header[1])
    raw = zlib.decompressobj().decompress(packed, count * (stride + 1))
    if len(raw) != count * (stride + 1):
        raise Fault("short PNG")
    rows, above = [], bytearray(stride)
    for y in range(count):
        start = y * (stride + 1)
        above = unfilter(raw[start], bytearray(raw[start + 1:start + 1 + stride]), above, step)
        rows.append(above)
    return rows, step


def strip(replay, state=None, margin=4):
    state, scale = state or replay.states[0], replay.scale
    top, bottom = math.ceil(state.y * scale), math.floor((state.y + state.h - 1.5) * scale)
    first, last = int((state.x - margin) * scale), (WIDTH - 30) * scale
    rows, step = pixels(replay.image, bottom)
    columns = tuple(tuple(tuple(rows[y][x * step:x * step + 3]) for y in range(top, bottom)) for x in range(first, last))
    return Strip(first, scale, state.x, columns)


def tinted(color):
    return color[2] - color[0] > TINT


def ink(found):
    paper = sum(Counter(itertools.chain.from_iterable(found.columns)).most_common(1)[0][0])
    dark = tuple(sum(max(0, paper - sum(color)) / max(1, paper) for color in column if not tinted(color)) for column in found.columns)
    return Ink(found, dark)


def lettering(found, control):
    if found.shape != control.strip.shape:
        raise Fault(f"the control picture covers {control.strip.shape}, not {found.shape}")
    paper = max(1, sum(Counter(itertools.chain.from_iterable(found.columns)).most_common(1)[0][0]))
    dark, start = ink(found).dark, BUTTON * found.scale - found.first
    changed = tuple(
        sum(abs(a - b) for color, other in zip(column, usual) for a, b in zip(color, other)) / paper
        for column, usual in zip(found.columns[start:], control.strip.columns[start:]))
    return Ink(found, dark[:start] + changed)


def furniture(host):
    def shown(part):
        return f"{part[0][0]:.1f} to {part[-1][1]:.1f}" if part else "absent"

    rows = []
    for (scale, focused), control in host.controls.items():
        found, button = ink(control.strip), BUTTON - control.strip.origin
        edges = [(found.strip.at(index), found.strip.at(index + 1)) for index, value in enumerate(found.dark) if value > INKED]
        letter, beyond = [edge for edge in edges if edge[0] < button], [edge for edge in edges if edge[0] >= button]
        good = bool(letter) and -EDGE <= letter[0][0] and letter[-1][1] <= control.width + BEARING
        rows.append(Row(f"{scale}x {'focused' if focused else 'left'}", good, f"{CONTROL!r} within 0.0 to {control.width:.1f}, then nothing before {button:.1f}",
                        f"{CONTROL!r} {shown(letter)}, clear button {shown(beyond)}"))
    return (Check("fixture: a control letter and the clear button share the field", tuple(rows)),)


def highlighted(found):
    tints = Counter(color for column in found.columns for color in column if tinted(color)).most_common(1)
    if not tints:
        return ()
    tint = tints[0][0]
    stretches = []
    for index, column in enumerate(found.columns):
        matching = sum(all(abs(a - b) <= TINT_SPREAD for a, b in zip(color, tint)) for color in column)
        if matching < TINTED_ROWS * len(column):
            continue
        if stretches and index - stretches[-1][1] <= 3:
            stretches[-1] = (stretches[-1][0], index)
        else:
            stretches.append((index, index))
    return tuple((found.at(start), found.at(end + 1)) for start, end in stretches)


def caret_column(found):
    return next((index for index, column in enumerate(found.columns) if sum(map(tinted, column)) >= CARET_ROWS * len(column)), None)


def still(host, wanted):
    text, scale = wanted
    return lettering(strip(host.replay(commit(text) + (BLANK,), scale)), host.controls[scale, False])


def joined(left, right):
    return all("\u0600" <= c <= "\u06ff" for c in (left[-1], right[0])) and left[-1] not in ENDS_JOINING


def cuts(run):
    parts = clusters(run.text)
    for index in range(1, len(parts)):
        sides = "".join(parts[:index]), "".join(parts[index:])
        usable = not joined(parts[index - 1], parts[index])
        yield units(sides[0]), *(side if usable and side == side.strip() else None for side in sides)


def pieces(case):
    for run in case.runs:
        yield run.text
        for _, before, after in cuts(run):
            yield from filter(None, (before, after))


def measure(host, texts, focus=SEARCH):
    steps = tuple(itertools.chain.from_iterable(put(text, 0) + key("end") for text in texts))
    states, found = host.replay(steps, focus=focus).states, {}
    for index, text in enumerate(texts):
        home, end = states[index * 4 + 3:index * 4 + 5]
        width = max(home.x, end.x) - states[0].x
        if (home.text, end.text, home.caret, end.caret) != (text, text, 0, units(text)) or width <= 0:
            raise Fault(f"cannot measure {text!r}: home {home} end {end}")
        found[text] = width
    return found


def advances(run, widths):
    whole = widths[run.text]
    known = [(0, (0.0,))]
    for offset, before, after in cuts(run):
        known.append((offset, (*((widths[before],) if before else ()), *((whole - widths[after],) if after else ()))))
    known.append((units(run.text), (whole,)))
    for index, (offset, values) in enumerate(known):
        if values:
            yield offset, Place(min(values), max(values), True)
        else:
            low = max(itertools.chain.from_iterable(v for _, v in known[:index]))
            high = min(itertools.chain.from_iterable(v for _, v in known[index + 1:]))
            yield offset, Place(low, high, False)


def arrange(case, order, base, widths):
    lefts, total = {}, 0.0
    for index in order:
        lefts[index] = total
        total += widths[case.runs[index].text]
    tables, start = [], 0
    for index, run in enumerate(case.runs):
        left, right = lefts[index], lefts[index] + widths[run.text]
        tables.append(tuple(
            (start + offset, Place(left + p.low, left + p.high, p.exact) if run.flow == LTR else Place(right - p.high, right - p.low, p.exact))
            for offset, p in advances(run, widths)))
        start += units(run.text)
    first, last = (0.0, total) if base == LTR else (total, 0.0)
    offered = [*itertools.chain.from_iterable(tables), (0, Place(first, first, True)), (start, Place(last, last, True))]
    places = {offset: tuple(p for at, p in offered if at == offset) for offset in sorted({at for at, _ in offered})}
    inner = tuple(offset for index in order for offset, _ in tables[index][1:-1][::1 if case.runs[index].flow == LTR else -1])
    return Layout(case, tuple(tables), places, inner, total)


def shifted(dark, distance):
    whole = math.floor(distance)
    part = distance - whole

    def at(index):
        return dark[index] if 0 <= index < len(dark) else 0.0

    return [at(i - whole) * (1 - part) + at(i - whole - 1) * part for i in range(len(dark))]


def smooth(dark):
    padded = [0.0, *dark, 0.0]
    return [sum(padded[i:i + 3]) / 3 for i in range(len(dark))]


def difference(case, order, widths, stills):
    actual, left = stills[case.text, FINE].dark, 0.0
    guess = [0.0] * len(actual)
    for index in order:
        text = case.runs[index].text
        guess = [a + b for a, b in zip(guess, shifted(stills[text, FINE].dark, left * FINE))]
        left += widths[text]
    return sum(abs(a - b) for a, b in zip(smooth(guess), smooth(actual))) / max(1.0, sum(actual))


def rendering(case, widths, stills):
    def shown(order):
        return " | ".join(case.runs[index].text for index in order)

    for part in (widths, *(stills[text, FINE] for text in (case.text, *(run.text for run in case.runs)))):
        if isinstance(part, Exception):
            raise part
    total = sum(widths[run.text] for run in case.runs)
    low, high = stills[case.text, FINE].extent()
    fits = -EDGE <= low <= BEARING and total - BEARING <= high <= total + EDGE
    rows = [Row("painted ink", fits, f"about 0.0 to {total:.1f}", f"{low:.1f} to {high:.1f}")]
    order, base = case.orders[0]
    if len(case.runs) > 1:
        ranked = sorted((difference(case, order, widths, stills), order) for order in itertools.permutations(range(len(case.runs))))
        (score, best), (second, _) = ranked[:2]
        allowed = dict(case.orders)
        clear = best in allowed and score < WORST_MATCH and second - score > CLEAR_MATCH
        rows.append(Row("left to right order", clear, " or ".join(map(shown, allowed)), f"{shown(best)} (mismatch {score:.2f}, next {second:.2f})"))
        order, base = (best, allowed[best]) if best in allowed else (order, base)
    layout = arrange(case, order, base, widths)
    loose = [f"{offset} by {place.high - place.low:.1f}" for table in layout.tables for offset, place in table if place.exact and place.high - place.low > NEAR]
    rows.append(Row("edges measured two ways", not loose, "agree at every letter", f"disagree at {', '.join(loose)}" if loose else "agree"))
    return layout, Check(f"{case.name}: rendered text", tuple(rows))


def seen(state, origin, text):
    changed = "" if state.text == text else f"{state.text!r} "
    spot = str(state.caret) if state.anchor == state.caret else f"{state.anchor}..{state.caret}"
    return f"{changed}{spot} @{state.x - origin.x:.1f}"


def placed(layout, origin, states):
    return tuple(
        Row(f"offset {offset}", state.text == layout.text and state.anchor == state.caret == offset and layout.fits(offset, state.x - origin.x),
            layout.wanted(offset), seen(state, origin, layout.text))
        for offset, state in zip(layout.places, states))


def steady(layout, states):
    carets, rows = dict(zip(layout.places, states)), []
    for run, table in zip(layout.case.runs, layout.tables):
        offsets = [offset for offset, _ in (table if len(layout.tables) == 1 else table[1:-1])]
        sign = 1 if run.flow == LTR else -1
        for a, b in zip(offsets, offsets[1:]):
            moved = carets[b].x - carets[a].x
            rows.append(Row(f"offset {a} to {b}", sign * moved >= BACKWARD, "moves right" if sign > 0 else "moves left", f"{moved:+.1f}"))
    return tuple(rows)


def leg(layout, origin, states, sign):
    trail = [(state.caret, round(state.x - origin.x, 1)) for state in states]
    path = " ".join(f"{offset}@{x}" for (offset, x), _ in itertools.groupby(trail))
    inner = list(layout.inner[::sign])
    visited = [offset for offset, _ in itertools.groupby(offset for offset, _ in trail) if offset in inner]
    against = any(sign * (b[1] - a[1]) < -BACKWARD for a, b in zip(trail, trail[1:]))
    stray = [seen(s, origin, layout.text) for s in states
             if s.text != layout.text or s.anchor != s.caret or not layout.fits(s.caret, s.x - origin.x)]
    goal = layout.total if sign > 0 else 0.0
    return (
        Row("direction", not against, f"never moves {'left' if sign > 0 else 'right'}", path),
        Row("last position", abs(trail[-1][1] - goal) <= NEAR, f"{goal:.1f}", f"{trail[-1][1]}"),
        Row("inner stops", visited == inner, " ".join(map(str, inner)), " ".join(map(str, visited)) or "none"),
        Row("caret places", not stray, "every caret on an edge of its letter", ", ".join(dict.fromkeys(stray)) or "all"),
    )


def sections(states, sizes):
    ends = tuple(itertools.accumulate(sizes, initial=0))
    return tuple(states[start:end] for start, end in zip(ends, ends[1:]))


def pointing(host, layout, scale, composed):
    origin, text = host.origin, layout.text
    aims, carets = layout.aims(), [state.x - composed[0].x for state in composed[1:]]
    clicks = tuple(itertools.chain.from_iterable(click(origin.x + x, host.line) for x in (*(x for x, _ in aims), *carets)))
    replay = host.replay(commit(text) + clicks, scale)
    base, states = replay.states[0], replay.states[2:]
    hits, returns = [], []
    for (x, target), state in zip(aims, states):
        allowed, landed = layout.owners(target), state.x - base.x
        good = state.text == text and state.anchor == state.caret and state.caret in allowed and abs(landed - target) <= NEAR
        hits.append(Row(f"click {x:.1f}", good, f"{' or '.join(map(str, allowed))} @{target:.1f}", seen(state, base, text)))
    for offset, x, state in zip(layout.places, carets, states[len(aims):]):
        good = state.text == text and state.anchor == state.caret and abs(state.x - base.x - x) <= NEAR
        returns.append(Row(f"caret of {offset}", good, f"stays @{x:.1f}", seen(state, base, text)))
    return tuple(hits), tuple(returns)


def journey(host, layout, scale):
    text, stops = layout.text, tuple(layout.places)
    presses = len(stops) + len(layout.tables) + 1
    composing = tuple(itertools.chain.from_iterable(compose(text, offset, offset) for offset in stops))
    inserting = [put(text, offset) for offset in stops]
    walks = [put(text, 0), key("left", presses), key("right", presses), key("left", presses)]
    script = [composing, *inserting, *walks]
    states = host.replay(tuple(itertools.chain.from_iterable(script)), scale).states
    origin, found = states[0], sections(states[1:], map(len, script))
    composed, inserted = found[0], [part[-1] for part in found[1:1 + len(stops)]]
    home, away, right, left = found[1 + len(stops):]
    hits, returns = pointing(host, layout, scale, (origin, *composed))
    title, first = f"{layout.case.name} {scale}x", home[-1]
    begun = first.text == text and first.anchor == first.caret == 0 and layout.fits(0, first.x - origin.x)
    return (
        Check(f"{title}: caret of composed text at every offset", placed(layout, origin, composed)),
        Check(f"{title}: caret after inserting at every offset", placed(layout, origin, inserted)),
        Check(f"{title}: caret follows the script", steady(layout, composed)),
        Check(f"{title}: left arrow from home", (
            Row("home", begun, layout.wanted(0), seen(first, origin, text)), *leg(layout, origin, (first, *away), -1)[:2])),
        Check(f"{title}: right arrow across the line", leg(layout, origin, (away[-1], *right), 1)),
        Check(f"{title}: left arrow across the line", leg(layout, origin, (right[-1], *left), -1)),
        Check(f"{title}: click near painted edges", hits),
        Check(f"{title}: click on the caret keeps it there", returns),
    )


def painted_spans(layout, replay, start, end):
    wanted, found = layout.spans(start, end), highlighted(strip(replay))

    def shown(spans):
        return ", ".join(f"{low:.1f}..{high:.1f}" for low, high in spans) or "nothing"

    close = len(wanted) == len(found) and all(abs(a - b) <= EDGE for w, f in zip(wanted, found) for a, b in zip(w, f))
    return Row("highlight", close, shown(wanted), shown(found))


def range_row(state, text, start, end):
    good = (state.text, state.anchor, state.caret) == (text, start, end)
    return Row("selection", good, f"{start}..{end}", f"{'' if state.text == text else repr(state.text) + ' '}{state.anchor}..{state.caret}")


def composed_selection(host, layout, start, end, scale):
    replay = host.replay(compose(layout.text, start, end), scale)
    rows = range_row(replay.states[-1], layout.text, start, end), painted_spans(layout, replay, start, end)
    return (Check(f"{layout.case.name} {scale}x: highlight of {start}..{end} in composed text", rows),)


def dragged_selection(host, layout, start, end, scale):
    xs = [host.origin.x + layout.inside(offset) for offset in (start, end)]
    replay = host.replay(commit(layout.text) + press(*xs, host.line, 1) + key(COPY), scale)
    low, high = sorted((start, end))
    expected, copied = (cut(layout.text, low, high),), copies(replay.log)
    rows = (
        range_row(replay.states[-1], layout.text, start, end),
        Row("copied text", copied == expected, repr(expected), repr(copied)),
        painted_spans(layout, replay, low, high),
    )
    return (Check(f"{layout.case.name} {scale}x: drag from {start} to {end}", rows),)


def painted_caret(host, layout, offset, scale, still_ink):
    title = f"{layout.case.name} {scale}x: painted caret at {offset}"
    for _ in range(BLINK_RETRIES):
        replay = host.replay(put(layout.text, offset), scale)
        found = strip(replay)
        column = caret_column(found)
        if column is not None:
            break
    else:
        return (Check(title, (Row("caret", False, "painted", f"absent in {BLINK_RETRIES} replays"),)),)
    x, traced = found.at(column), replay.states[-1].x - replay.states[0].x
    rows = [
        Row("against the trace", abs(x - traced) <= NEAR, f"{traced:.1f}", f"{x:.1f}"),
        Row("against the letters", any(p.holds(x, EDGE) for p in layout.places[offset]), layout.wanted(offset), f"{offset} @{x:.1f}"),
    ]
    if isinstance(still_ink, Exception):
        raise still_ink
    if still_ink:
        low, high = still_ink.extent()
        left = layout.places[offset][0].middle < layout.total / 2
        beside = low - BEARING <= x <= low + NEAR if left else high - NEAR <= x <= high + BEARING
        rows.append(Row("against the ink", beside, f"{'left' if left else 'right'} of ink {low:.1f}..{high:.1f}", f"{x:.1f}"))
    return (Check(title, tuple(rows)),)


def perform(host, name, moves):
    states = host.replay(tuple(itertools.chain.from_iterable(move.steps for move in moves))).states
    rows = []
    for move, part in zip(moves, sections(states[1:], [len(move.steps) for move in moves])):
        state = part[-1]
        good = state.text == move.text and (state.anchor, state.caret) in move.spots and move.undo in (None, state.undo)
        depth = "" if move.undo is None else f" undo {move.undo}"
        wanted = " or ".join(f"{anchor}..{caret}" for anchor, caret in move.spots)
        rows.append(Row(move.label, good, f"{move.text!r} {wanted}{depth}",
                        f"{state.text!r} {state.anchor}..{state.caret}{f' undo {state.undo}' if depth else ''}"))
    return (Check(f"editing: {name}", tuple(rows)),)


def replacement(text, extend):
    changed = "X" + text[2:]
    return (
        Move("start", put(text, 0), text, ((0, 0),), 1),
        Move(f"{extend} twice", key(extend, 2), text, ((0, 2),), 1),
        Move("replace", commit("X"), changed, ((1, 1),), 2),
        Move("undo", key(UNDO), text, ((0, 2),), 1),
        Move("redo", key(REDO), changed, ((1, 1),), 2),
    )


def collapse(text, left, right):
    whole = units(text)
    return (
        Move("shift-end", put(text, 1) + key("shift-end"), text, ((1, whole),)),
        Move("left arrow", key("left"), text, ((left, left),)),
        Move("shift-end again", put(text, 1) + key("shift-end"), text, ((1, whole),)),
        Move("right arrow", key("right"), text, ((right, right),)),
        Move("shift-home", put(text, 2) + key("shift-home"), text, ((2, 0),)),
    )


def erase(text, offset, name, result, caret):
    return Move(f"{name} at {offset}", put(text, offset) + key(name), result, ((caret, caret),))


def word_steps(text, onward, back):
    middle = (4, 4), (5, 5)
    return (
        Move(f"{onward} from home", put(text, 0) + key(f"{WORD}-{onward}"), text, middle),
        Move(f"{back} from end", put(text, units(text)) + key(f"{WORD}-{back}"), text, middle),
        Move(f"extend {onward} from home", put(text, 0) + key(f"{WORD}-shift-{onward}"), text, ((0, 4), (0, 5))),
    )


def scenarios():
    family = "א" + FAMILY + "ב"
    return (
        ("latin replacement, undo and redo", replacement("abcd", "shift-right")),
        ("hebrew replacement, undo and redo", replacement(HEBREW, "shift-left")),
        ("arabic replacement, undo and redo", replacement(ARABIC_JOINED, "shift-left")),
        ("latin selection collapses", collapse("abcd", 1, 4)),
        ("hebrew selection collapses", collapse(HEBREW, 4, 1)),
        ("extension inside mixed text", (
            Move("start", put(MIXED, 5), MIXED, ((5, 5),)),
            Move("shift-left", key("shift-left"), MIXED, ((5, 6),)),
            Move("shift-right", key("shift-right"), MIXED, ((5, 5),)),
            Move("shift-right again", key("shift-right"), MIXED, ((5, 4),)),
            Move("replace", commit("X"), "abc" + HEBREW[0] + "X" + HEBREW[2:] + "def", ((5, 5),)),
        )),
        ("erasing is logical in hebrew", (
            erase(HEBREW, 2, "backspace", HEBREW[0] + HEBREW[2:], 1),
            erase(HEBREW, 2, "delete", HEBREW[:2] + HEBREW[3:], 2),
        )),
        ("erasing is logical in mixed text", (
            erase(MIXED, 5, "backspace", MIXED[:4] + MIXED[5:], 4),
            erase(MIXED, 5, "delete", MIXED[:5] + MIXED[6:], 5),
            erase(MIXED, 3, "backspace", MIXED[:2] + MIXED[3:], 2),
            erase(MIXED, 3, "delete", MIXED[:3] + MIXED[4:], 3),
            erase(MIXED, 7, "backspace", MIXED[:6] + MIXED[7:], 6),
            erase(MIXED, 7, "delete", MIXED[:7] + MIXED[8:], 7),
        )),
        ("erasing keeps clusters whole", (
            erase(HEBREW_EMOJI, 4, "backspace", "אבגד", 2),
            erase(HEBREW_EMOJI, 2, "delete", "אבגד", 2),
            erase(family, 9, "backspace", "אב", 1),
            erase(HEBREW_POINTS, 3, "backspace", HEBREW_POINTS[3:], 0),
            erase(HEBREW_POINTS, 4, "delete", HEBREW_POINTS[:4] + HEBREW_POINTS[6:], 4),
        )),
        ("word backspace is logical in hebrew", (
            erase(HEBREW_WORDS, 9, f"{WORD}-backspace", HEBREW_WORDS[:5], 5),
            Move("undo", key(UNDO), HEBREW_WORDS, ((9, 9),)),
        )),
        ("latin word arrows", word_steps("abcd efgh", "right", "left")),
        ("hebrew word arrows", word_steps(HEBREW_WORDS, "left", "right")),
    )


def typing(host):
    states = host.replay(tuple(("--type", letter) for letter in HEBREW)).states
    rows = []
    for count, state in enumerate(states[1:], 1):
        x = state.x - states[0].x
        good = state.text == HEBREW[:count] and state.anchor == state.caret == count and abs(x) <= NEAR
        rows.append(Row(f"letter {count}", good, f"{count} @0.0", seen(state, states[0], HEBREW[:count])))
    return (Check("editing: typed hebrew keeps the caret on its left edge", tuple(rows)),)


def double_clicks(host, layout, wanted):
    text, steps = layout.text, commit(layout.text)
    for (a, b), _ in wanted:
        x = host.origin.x + (layout.inside(a) + layout.inside(b)) / 2
        steps += press(x, x, host.line, 2)
    rows = []
    for ((a, b), (start, end)), state in zip(wanted, host.replay(steps).states[2:]):
        found = tuple(sorted((state.anchor, state.caret)))
        rows.append(Row(f"letter {a}..{b}", state.text == text and found == (start, end), f"{start}..{end}", f"{found[0]}..{found[1]}"))
    return (Check(f"{layout.case.name}: double click selects the word under the pointer", tuple(rows)),)


def masked_shape(state):
    return "hidden" if state.text is None else "exposed", state.anchor, state.caret, state.undo, *(round(v, 2) for v in state[6:])


def masked_clicks(host, secret, stops):
    enter = key("tab", 2) + commit(secret)
    gap = (stops[1].x - stops[0].x) / 4
    aims = [(stop.x + side * gap, stop) for stop in stops for side in (-1, 1)]
    steps = tuple(itertools.chain.from_iterable(click(x, stop.y + stop.h / 2) for x, stop in aims))
    states = host.replay(enter + steps).states[1 + len(enter):]
    return tuple(
        Row(f"click {x - stops[0].x:.1f}", state.text is None and state.anchor == state.caret == stop.caret and abs(state.x - stop.x) <= NEAR,
            f"{stop.caret} @{stop.x - stops[0].x:.1f}", f"{state.anchor}..{state.caret} @{state.x - stops[0].x:.1f}")
        for (x, stop), state in zip(aims, states))


def masking(host, secret, twin):
    offsets = boundaries(secret)
    presses = len(offsets)
    walk = key("home") + key("right", presses) + key("left", presses) + key("shift-end") + key(COPY)
    enter = key("tab", 2)
    mine, other = (host.replay(enter + commit(word) + walk) for word in (secret, twin))
    rows = [Row(f"step {index}", masked_shape(a) == masked_shape(b), str(masked_shape(b)), str(masked_shape(a)))
            for index, (a, b) in enumerate(zip(mine.states[3:], other.states[3:]))]
    stops = mine.states[4:4 + len(offsets)]
    gaps = [b.x - a.x for a, b in zip(stops, stops[1:])]
    even = tuple(stop.caret for stop in stops) == offsets and all(gap > 1 and abs(gap - gaps[0]) <= BACKWARD for gap in gaps)
    exposed = [line for line in mine.log if secret in line]
    pictures = [strip(host.replay(enter + commit(word) + (BLANK,), FINE), stops[0], 1) for word in (secret, twin)]
    dots = ink(pictures[0]).extent()
    rows += [
        Row("right arrow", even, f"{offsets} evenly to the right", " ".join(f"{s.caret}@{s.x - stops[0].x:.1f}" for s in stops)),
        Row("log", not exposed, "no secret text", " / ".join(exposed) or "none"),
        Row("copy", not copies(mine.log), "nothing copied", repr(copies(mine.log))),
        Row("painted mask", pictures[0].columns == pictures[1].columns and dots[0] < dots[1], "dots identical to a latin secret",
            f"{'identical' if pictures[0].columns == pictures[1].columns else 'different'}, ink {dots[0]:.1f}..{dots[1]:.1f}"),
    ]
    name = f"secure field with {len(offsets) - 1} characters in {offsets[-1]} units"
    hits = masked_clicks(host, secret, stops) if gaps and gaps[0] > 1 else (Row("clicks", False, "separate dots", str(gaps)),)
    return Check(f"{name}: behaves like latin", tuple(rows)), Check(f"{name}: clicks", hits)


def paragraphs(host, name, text, flow):
    width = measure(host, (text,), NOTE)[text]
    typed = commit(text) + key("enter") + commit(text[2:]) + key("home") + commit(text[:2])
    states = host.replay(typed + key("up") + key("down") + key("home") + key("end") + key("shift-up"), focus=NOTE).states
    origin, (start, up, down, home, end, extended) = states[0], states[len(typed):]
    both, sign = f"{text}\n{text}", 1 if flow == RTL else -1

    def at(state, anchor, caret):
        return (state.text, state.anchor, state.caret) == (both, anchor, caret)

    span = sign * (home.x - end.x)
    rows = (
        Row("start", at(start, 7, 7), "7", seen(start, origin, both)),
        Row("up keeps the column", at(up, 2, 2) and abs(up.x - start.x) <= NEAR and up.y < start.y, f"2 @{start.x - origin.x:.1f}", seen(up, origin, both)),
        Row("down returns", at(down, 7, 7) and abs(down.x - start.x) <= NEAR, f"7 @{start.x - origin.x:.1f}", seen(down, origin, both)),
        Row("home and end", at(home, 5, 5) and at(end, 9, 9) and abs(span - width) <= NEAR,
            f"5 is {width:.1f} {'right' if sign > 0 else 'left'} of 9", f"{seen(home, origin, both)}, {seen(end, origin, both)}"),
        Row("shift-up", at(extended, 9, 4), "9..4", f"{extended.anchor}..{extended.caret}"),
    )
    return (Check(f"lines of {name}: vertical keys", rows),)


def wrapping(host, name, text, flow):
    states = host.replay(commit(text) + key("up") + key("home") + key("end"), focus=NOTE).states
    origin, (last, up, home, end), sign = states[0], states[1:], 1 if flow == RTL else -1
    good = up.y < last.y and home.y == end.y == up.y and home.caret < end.caret and sign * (home.x - end.x) > WIDTH / 3
    row = Row("home and end", good, f"home far {'right' if sign > 0 else 'left'} of end on one line",
              f"{seen(home, origin, text)} and {seen(end, origin, text)}, line {home.y - origin.y:.1f} and {end.y - origin.y:.1f}")
    return (Check(f"wrapped {name}: ends of a line", (row,)),)


def scrolled(host, name, text, flow, target):
    title = f"long {name}: {target} shows the text beside the caret"
    for _ in range(BLINK_RETRIES):
        found = strip(host.replay(commit(text) + key(target)))
        column = caret_column(found)
        if column is not None:
            break
    else:
        return (Check(title, (Row("caret", False, "painted", f"absent in {BLINK_RETRIES} replays"),)),)
    dark = lettering(found, host.controls[COARSE, True]).dark
    left, right = sum(dark[:max(0, column - 2)]), sum(dark[column + 3:])
    near = sum(dark[max(0, column - 14):max(0, column - 2)]), sum(dark[column + 3:column + 15])
    leftmost = (target == "home") == (flow == LTR)
    good = left < 1 and near[1] > 1 if leftmost else right < 1 and near[0] > 1
    return (Check(title, (Row("ink", good, f"only to the {'right' if leftmost else 'left'}, starting beside the caret",
                              f"left {left:.1f} ({near[0]:.1f} beside) right {right:.1f} ({near[1]:.1f} beside), caret @{found.at(column):.1f}"),)),)


def broken(name, error):
    return Check(name, (Row("replay", False, "completes", f"{type(error).__name__}: {error}"),))


def guarded(job):
    name, work = job
    try:
        return work()
    except Exception as error:
        return (broken(name, error),)


def attempt(work, item):
    try:
        return work(item)
    except Exception as error:
        return error


def layout_jobs(host, name, layout, stills):
    for scale in (COARSE, FINE) if name in RESCALED else (COARSE,):
        yield f"{name} {scale}x", partial(journey, host, layout, scale)
    for scale in (COARSE, FINE):
        for span in COMPOSED.get(name, ()):
            yield f"{name} {scale}x composed {span}", partial(composed_selection, host, layout, *span, scale)
        for span in DRAGGED.get(name, ()):
            yield f"{name} {scale}x drag {span}", partial(dragged_selection, host, layout, *span, scale)
        for offset in PAINTED.get(name, ()):
            edge = len(layout.tables) == 1 and offset in (0, units(layout.text))
            yield f"{name} {scale}x painted {offset}", partial(painted_caret, host, layout, offset, scale, stills[layout.text, scale] if edge else None)
    if name in WORDS:
        yield f"{name} double click", partial(double_clicks, host, layout, WORDS[name])


def field_jobs(host):
    for name, moves in scenarios():
        yield f"editing {name}", partial(perform, host, name, moves)
    yield "typing", partial(typing, host)
    for secret, twin in SECRETS:
        yield f"secure field like {twin!r}", partial(masking, host, secret, twin)
    for name, text, flow in (("latin", "abcd", LTR), ("hebrew", HEBREW, RTL)):
        words = "abcd efgh" if flow == LTR else HEBREW_WORDS
        yield f"lines of {name}", partial(paragraphs, host, name, text, flow)
        yield f"wrapped {name}", partial(wrapping, host, name, " ".join([words] * 12), flow)
        for target in ("home", "end"):
            yield f"long {name} {target}", partial(scrolled, host, name, " ".join([words] * 9), flow, target)


def report(checks):
    failed = 0
    for check in checks:
        wrong = [row for row in check.rows if not row.passed]
        good = bool(check.rows) and not wrong
        failed += not good
        print("PASS" if good else "FAIL", check.name, f"({len(check.rows) - len(wrong)} of {len(check.rows)})", flush=True)
        if not check.rows:
            print("     rows: expected at least one comparison; observed none, so the fixture is too small for this check", flush=True)
        for row in wrong:
            print(f"     {row.label}: expected {row.expected}; observed {row.observed}", flush=True)
        if good:
            print("     observed", "; ".join(f"{row.label}: {row.observed}" for row in check.rows), flush=True)
    return failed


def prepare(host, pool):
    texts = [tuple(dict.fromkeys(pieces(case))) for case in CASES]
    wanted = {(text, FINE) for case in CASES for text in (case.text, *(run.text for run in case.runs))}
    wanted |= {(case.text, COARSE) for case in CASES if case.name in PAINTED and len(case.runs) == 1}
    wanted = sorted(wanted)
    widths = pool.map(partial(attempt, partial(measure, host)), texts)
    stills = dict(zip(wanted, pool.map(partial(attempt, partial(still, host)), wanted)))
    layouts, checks = {}, [*furniture(host)]
    for case, found in zip(CASES, widths):
        try:
            layouts[case.name], check = rendering(case, found, stills)
        except Exception as error:
            check = broken(f"{case.name}: rendered text, without which its other checks are skipped", error)
        checks.append(check)
    return layouts, stills, checks


def verify(folder):
    began = time.monotonic()
    with tempfile.TemporaryDirectory() as work, ThreadPoolExecutor(WORKERS) as pool:
        host = Host(folder, work)
        print(f"empty caret {host.origin.x:.1f},{host.origin.y:.1f}, step markers {'on' if host.marks else 'off, replaying every prefix'}", flush=True)
        layouts, stills, checks = prepare(host, pool)
        total, failed = len(checks), report(checks)
        jobs = itertools.chain(*(layout_jobs(host, name, layout, stills) for name, layout in layouts.items()), field_jobs(host))
        for checks in pool.map(guarded, jobs):
            total, failed = total + len(checks), failed + report(checks)
        print(f"{total - failed} of {total} checks passed, {next(host.numbers) - 1} replays, {time.monotonic() - began:.0f} s")
    return failed > 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    if len(sys.argv) != 2:
        sys.exit("usage: BidiReplay.py LoomDesktop-folder")
    try:
        sys.exit(verify(sys.argv[1]))
    except (Fault, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"FAIL harness: {type(error).__name__}: {error}")
