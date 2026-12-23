use super::direction::{self, Stretch, joined, right_to_left};
use gpui::{
    Bounds, Font, FontFeatures, FontStyle, FontWeight, Hsla, LineLayout, SharedString, TextRun,
    UnderlineStyle, StrikethroughStyle, Window, WindowTextSystem, fill, font, point, px, rgba, size,
};
use icu_segmenter::{GraphemeClusterSegmenter, LineSegmenter};
use safer_ffi::prelude::*;
use std::{borrow::Cow, cell::{OnceCell, RefCell}, collections::HashMap, ops::Range, rc::Rc, sync::Arc};

const ELLIPSIS: &str = "\u{2026}";
const MAX_TEXT: usize = 1 << 20;

#[derive(Clone, PartialEq)]
struct Style {
    font: Font,
    size: f32,
    color: Hsla,
    background: Hsla,
    underline: bool,
    strike: bool,
    kern: f32,
    attachment: Option<f32>,
}

struct Span {
    range: Range<usize>,
    style: Style,
}

struct Segment {
    x: f32,
    width: f32,
    start: usize,
    len: usize,
    layout: Option<Arc<LineLayout>>,
    styles: Vec<(usize, Style)>,
    bidi: Option<Bidi>,
}

struct Bidi {
    text: SharedString,
    hangs: bool,
    cells: OnceCell<Vec<Stretch>>,
}

#[derive(Clone, PartialEq, Debug)]
struct Row {
    range: Range<usize>,
    cut: Option<Range<usize>>,
}

struct Line {
    row: Row,
    width: f32,
    segments: Vec<Segment>,
    runs: OnceCell<Vec<Stretch>>,
}

struct Source {
    text: String,
    spans: Vec<Span>,
    base: Style,
}

pub struct Block {
    lines: Vec<Rc<Line>>,
    source: Option<Source>,
    ascent: f32,
    descent: f32,
}

#[derive(Default)]
struct State {
    system: Option<Rc<WindowTextSystem>>,
    text: String,
    spans: Vec<Span>,
    base: Option<Style>,
    rows: Vec<Row>,
    clusters: Vec<LoomTextCluster>,
    breaks: Vec<u32>,
    blocks: HashMap<u32, Rc<Block>>,
    next: u32,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::default();
}

pub fn install(system: Rc<WindowTextSystem>) {
    STATE.with_borrow_mut(|s| s.system = Some(system));
}

pub fn system() -> Option<Rc<WindowTextSystem>> {
    STATE.with_borrow(|s| s.system.clone())
}

pub fn block(id: u32) -> Option<Rc<Block>> {
    STATE.with_borrow(|s| s.blocks.get(&id).cloned())
}

pub fn count() -> u32 {
    STATE.with_borrow(|s| s.blocks.len() as u32)
}

pub fn reset() {
    STATE.with_borrow_mut(|s| {
        s.blocks.clear();
        s.text.clear();
        s.spans.clear();
        s.rows.clear();
        s.base = None;
        s.clusters.clear();
        s.breaks.clear();
        s.next = 0;
    });
}

pub fn finite(v: f32) -> f32 {
    if v.is_finite() { v.clamp(-1e6, 1e6) } else { 0. }
}

struct Shaper<'a> {
    system: &'a WindowTextSystem,
    text: &'a str,
    spans: &'a [Span],
}

impl Shaper<'_> {
    fn unchanged(&self, known: &Source) -> usize {
        let text = self.text.bytes().zip(known.text.bytes()).take_while(|(a, b)| a == b).count();
        let mut end = 0;
        for (a, b) in self.spans.iter().zip(&known.spans) {
            if a.style != b.style {
                break;
            }
            end = a.range.end.min(b.range.end);
            if a.range != b.range {
                break;
            }
        }
        text.min(end)
    }

    fn shape(&self, range: Range<usize>) -> Line {
        let mut segments = Vec::<Segment>::new();
        let mut x = 0.;
        let mut i = self.spans.partition_point(|s| s.range.end <= range.start);
        while i < self.spans.len() && self.spans[i].range.start < range.end {
            let first = &self.spans[i].style;
            let start = self.spans[i].range.start.max(range.start);
            let mut end = self.spans[i].range.end.min(range.end);
            if let Some(width) = first.attachment {
                segments.push(Segment { x, width, start, len: end - start, layout: None, styles: vec![], bidi: None });
                x += width;
                i += 1;
                continue;
            }
            let mut styles = vec![(end - start, first.clone())];
            i += 1;
            while i < self.spans.len()
                && self.spans[i].range.start < range.end
                && self.spans[i].style.attachment.is_none()
                && self.spans[i].style.size == first.size
                && self.spans[i].style.kern == first.kern
            {
                end = self.spans[i].range.end.min(range.end);
                styles.push((end - start, self.spans[i].style.clone()));
                i += 1;
            }
            let segment = self.segment(x, &self.text[start..end], start, styles);
            x += segment.width;
            segments.push(segment);
        }
        Line { row: Row { range, cut: None }, width: x, segments, runs: OnceCell::new() }
    }

    fn segment(&self, x: f32, text: &str, start: usize, styles: Vec<(usize, Style)>) -> Segment {
        let clean = clean_line(text);
        let bidi = right_to_left(text).then(|| Bidi { text: SharedString::from(&*clean), hangs: false, cells: OnceCell::new() });
        let size = px(styles[0].1.size);
        let layout = if let [(len, style)] = styles.as_slice() {
            let run = [plain_run(*len, &style.font)];
            self.system.layout_line(clean, size, &run, None)
        } else if styles.len() <= 4 {
            let mut from = 0;
            let buf: [TextRun; 4] = std::array::from_fn(|i| {
                let (end, style) = styles.get(i).unwrap_or(&styles[0]);
                let len = if i < styles.len() { *end - std::mem::replace(&mut from, *end) } else { 0 };
                plain_run(len, &style.font)
            });
            let mut layout = self.system.layout_line(clean.as_ref(), size, &buf[..styles.len()], None);
            let splits = changes_inside_glyphs(&layout, &styles);
            if !splits.is_empty() {
                layout = self.system.layout_line(clean, size, &runs(&styles, &splits), None);
            }
            layout
        } else {
            let mut layout = self.system.layout_line(clean.as_ref(), size, &runs(&styles, &[]), None);
            let splits = changes_inside_glyphs(&layout, &styles);
            if !splits.is_empty() {
                layout = self.system.layout_line(clean, size, &runs(&styles, &splits), None);
            }
            layout
        };
        let glyphs: usize = layout.runs.iter().map(|r| r.glyphs.len()).sum();
        let width = f32::from(layout.width) + styles[0].1.kern * glyphs as f32;
        Segment { x, width, start, len: text.len(), layout: Some(layout), styles, bidi }
    }

    fn trimmed(&self, range: Range<usize>) -> Range<usize> {
        range.start..range.start + self.text[range].trim_end().len()
    }

    fn line(&self, row: &Row, base: &Style) -> Line {
        let Some(cut) = row.cut.clone() else {
            let mut line = self.shape(row.range.clone());
            let ink = self.trimmed(row.range.clone());
            if ink != row.range {
                let words = self.shape(ink);
                line.width = words.width;
                if let [Segment { bidi: Some(bidi), .. }] = line.segments.as_mut_slice() {
                    bidi.hangs = true;
                }
                if self.text[row.range.end..].starts_with(|c: char| c != '\n') {
                    line.hang(&words);
                }
            }
            return line;
        };
        let mut line = self.shape(row.range.start..cut.start);
        let mut dots = self.segment(line.width, ELLIPSIS, cut.start, vec![(ELLIPSIS.len(), base.clone())]);
        dots.len = 0;
        line.width += dots.width;
        line.segments.push(dots);
        let tail = self.shape(self.trimmed(cut.end..row.range.end));
        for mut segment in tail.segments {
            segment.x += line.width;
            line.segments.push(segment);
        }
        line.width += tail.width;
        line.row = row.clone();
        line
    }

    fn block(&self, rows: &[Row], base: &Style, known: Option<&Block>) -> Block {
        let id = self.system.resolve_font(&base.font);
        let ascent = f32::from(self.system.ascent(id, px(base.size)));
        let descent = f32::from(self.system.descent(id, px(base.size))).abs();
        let kept = known.map_or(0, |b| b.source.as_ref().filter(|s| s.base == *base).map_or(0, |s| self.unchanged(s)));
        let lines = rows.iter().enumerate().map(|(i, row)| {
            let same = known.and_then(|b| b.lines.get(i)).filter(|l| l.row == *row && row.range.end < kept);
            same.cloned().unwrap_or_else(|| Rc::new(self.line(row, base)))
        });
        Block { lines: lines.collect(), source: None, ascent, descent }
    }

    fn clusters(&self) -> Vec<LoomTextCluster> {
        let advances = self.shape(0..self.text.len()).glyphs();
        let mut graphemes = GraphemeClusterSegmenter::new().segment_str(self.text).peekable();
        let mut clusters = Vec::<LoomTextCluster>::new();
        let (mut at, mut units) = (0, 0);
        while let (Some(from), Some(&to)) = (graphemes.next(), graphemes.peek()) {
            let glyphs = advances[at..].iter().take_while(|(i, _)| *i < to).count();
            let advance: f32 = advances[at..at + glyphs].iter().map(|(_, x)| x).sum();
            at += glyphs;
            let piece = &self.text[from..to];
            let length = piece.encode_utf16().count() as u32;
            match clusters.last_mut().filter(|_| glyphs == 0) {
                Some(last) => last.length += length,
                None => clusters.push(LoomTextCluster { start: units, length, advance, rtl: right_to_left(piece) }),
            }
            units += length;
        }
        clusters
    }
}

fn clean_line(text: &str) -> Cow<'_, str> {
    if text.bytes().any(|b| matches!(b, b'\n' | b'\r')) {
        Cow::Owned(text.replace(['\n', '\r'], " "))
    } else {
        Cow::Borrowed(text)
    }
}

fn plain_run(len: usize, font: &Font) -> TextRun {
    TextRun {
        len,
        font: font.clone(),
        color: Hsla::default(),
        background_color: None,
        underline: None,
        strikethrough: None,
    }
}

fn runs(styles: &[(usize, Style)], splits: &[usize]) -> Vec<TextRun> {
    let mut start = 0;
    let mut color = Hsla::default();
    styles
        .iter()
        .map(|(end, style)| {
            if splits.binary_search(&start).is_ok() {
                color.a = 1. - color.a;
            }
            TextRun {
                len: end - std::mem::replace(&mut start, *end),
                font: style.font.clone(),
                color,
                background_color: None,
                underline: None,
                strikethrough: None,
            }
        })
        .collect()
}

fn changes_inside_glyphs(layout: &LineLayout, styles: &[(usize, Style)]) -> Vec<usize> {
    let changes = &styles[..styles.len() - 1];
    if changes.is_empty() {
        return vec![];
    }
    if changes.len() <= 4 {
        let at_glyph = |end| layout.runs.iter().flat_map(|r| r.glyphs.iter()).any(|g| g.index == end);
        if changes.iter().all(|(end, _)| at_glyph(*end)) {
            return vec![];
        }
    }
    let mut starts: Vec<_> = layout.runs.iter().flat_map(|r| r.glyphs.iter()).map(|g| g.index).collect();
    starts.sort_unstable();
    changes.iter().map(|(end, _)| *end).filter(|end| starts.binary_search(end).is_err()).collect()
}

impl Line {
    fn hang(&mut self, words: &Line) {
        let Some(shown) = words.segments.last() else { return };
        let at = words.segments.len() - 1;
        let Some(whole) = self.segments.get(at).filter(|s| s.bidi.is_some()) else { return };
        let (Some(from), Some(to)) = (whole.ink(shown.len), shown.ink(shown.len)) else { return };
        for segment in &mut self.segments[at..] {
            segment.x += to - from;
        }
    }

    fn glyphs(&self) -> Vec<(usize, f32)> {
        let mut advances = vec![];
        for s in &self.segments {
            let Some(layout) = &s.layout else {
                advances.push((s.start, s.width));
                continue;
            };
            let kern = s.styles[0].1.kern;
            let mut glyphs = layout.runs.iter().flat_map(|r| r.glyphs.iter()).peekable();
            while let Some(glyph) = glyphs.next() {
                let end = glyphs.peek().map_or(layout.width, |next| next.position.x);
                advances.push((s.start + glyph.index, f32::from(end - glyph.position.x) + kern));
            }
        }
        advances.sort_by_key(|(i, _)| *i);
        advances
    }

    fn x(&self, index: usize) -> f32 {
        for s in &self.segments {
            if index >= s.start + s.len {
                continue;
            }
            if index <= s.start && s.bidi.is_none() {
                return s.x;
            }
            return s.x + s.offset(index.saturating_sub(s.start));
        }
        self.segments.last().map_or(0., |s| s.x + s.cells().map_or(s.width, |cells| direction::offset(cells, s.len)))
    }

    fn index(&self, x: f32) -> usize {
        for s in &self.segments {
            if x < s.x + s.width {
                let local = x - s.x;
                let Some(layout) = &s.layout else {
                    return if local * 2. < s.width { s.start } else { s.start + s.len };
                };
                if let Some(cells) = s.cells() {
                    return s.start + direction::nearest(cells, local);
                }
                let scale = f32::from(layout.width) / s.width.max(0.001);
                return s.start + layout.closest_index_for_x(px(local * scale)).min(s.len);
            }
        }
        let last = self.segments.last().and_then(|s| Some((s, direction::nearest(s.cells()?, x - s.x))));
        last.filter(|(s, at)| *at < s.len).map_or(self.row.range.end, |(s, at)| s.start + at)
    }

    fn runs(&self) -> &[Stretch] {
        self.runs.get_or_init(|| {
            let row = &self.row.range;
            if self.row.cut.is_none() && self.segments.iter().all(|s| s.bidi.is_none()) {
                return vec![Stretch { range: row.clone(), left: self.x(row.start), right: self.x(row.end), rtl: false }];
            }
            let mut stretches = vec![];
            let mut start = row.start;
            for (i, s) in self.segments.iter().enumerate() {
                let end = if s.len > 0 { s.start + s.len } else { self.segments.get(i + 1).map_or(row.end, |next| next.start) };
                match s.cells() {
                    Some(cells) => stretches.extend(joined(cells).map(|run| run.shifted(s.start, s.x))),
                    None => stretches.push(Stretch { range: start..end.max(start), left: s.x, right: s.x + s.width, rtl: false }),
                }
                start = end;
            }
            let hidden = stretches.last().filter(|last| last.range.end < row.end).map(|last| {
                let edge = last.edge(true);
                Stretch { range: last.range.end..row.end, left: edge, right: edge, rtl: last.rtl }
            });
            stretches.extend(hidden);
            let is_cut = |at: usize| self.row.cut.as_ref().is_some_and(|cut| at == cut.start || at == cut.end);
            let mut runs: Vec<Stretch> = stretches.chunk_by(|_, next| !is_cut(next.range.start)).flat_map(joined).collect();
            runs.sort_by(|a, b| a.left.total_cmp(&b.left).then(a.right.total_cmp(&b.right)));
            runs
        })
    }
}

impl Segment {
    fn ink(&self, len: usize) -> Option<f32> {
        let kern = self.styles.first()?.1.kern;
        let glyphs = self.layout.as_ref()?.runs.iter().flat_map(|r| r.glyphs.iter()).enumerate();
        glyphs.filter(|(_, g)| g.index < len).map(|(i, g)| f32::from(g.position.x) + kern * i as f32).reduce(f32::min)
    }

    fn offset(&self, index: usize) -> f32 {
        let Some(layout) = &self.layout else { return 0. };
        if let Some(cells) = self.cells() {
            return direction::offset(cells, index);
        }
        let kern = self.styles[0].1.kern;
        let before = if kern == 0. {
            0
        } else {
            layout.runs.iter().flat_map(|r| r.glyphs.iter()).filter(|g| g.index < index).count()
        };
        f32::from(layout.x_for_index(index)) + kern * before as f32
    }

    fn cells(&self) -> Option<&[Stretch]> {
        let (bidi, layout) = (self.bidi.as_ref()?, self.layout.as_ref()?);
        let measured = || direction::cells(bidi.text.as_ref(), layout, self.styles[0].1.kern, self.width);
        Some(bidi.cells.get_or_init(|| if bidi.hangs { direction::hung(measured(), bidi.text.as_ref()) } else { measured() }))
    }

    fn each_span(&self, range: Range<usize>, mut visit: impl FnMut(f32, f32)) {
        if let Some(cells) = self.cells() {
            return direction::spans(cells, range).into_iter().for_each(|(a, b)| visit(a, b));
        }
        let end = if range.end >= self.len.max(1) { self.width } else { self.offset(range.end) };
        let start = self.offset(range.start);
        visit(start.min(end), start.max(end));
    }

    fn style(&self, index: usize) -> &Style {
        let i = self.styles.partition_point(|(end, _)| *end <= index).min(self.styles.len() - 1);
        &self.styles[i].1
    }
}

impl Block {
    pub fn paint(&self, line: usize, x: f32, baseline: f32, scale: f32, opacity: f32, ink: Option<Hsla>, window: &mut Window) {
        let Some(line) = self.lines.get(line) else { return };
        for s in &line.segments {
            let Some(layout) = &s.layout else { continue };
            let mut from = 0;
            for (end, style) in &s.styles {
                let range = std::mem::replace(&mut from, *end)..*end;
                if style.background.a <= 0. && !style.underline && !style.strike {
                    continue;
                }
                s.each_span(range, |a, b| {
                    let left = px(x + (s.x + a) * scale);
                    let width = px((b - a) * scale);
                    let color = ink.unwrap_or(style.color).opacity(opacity);
                    if style.background.a > 0. {
                        let top = baseline - self.ascent * scale;
                        let bounds = Bounds::new(point(left, px(top)), size(width, px((self.ascent + self.descent) * scale)));
                        window.paint_quad(fill(bounds, style.background.opacity(opacity)).corner_radii(px(4. * scale)));
                    }
                    let thickness = px((style.size * scale / 14.).max(1.));
                    if style.underline {
                        let line = UnderlineStyle { thickness, color: Some(color), wavy: false };
                        window.paint_underline(point(left, px(baseline + style.size * scale * 0.12)), width, &line);
                    }
                    if style.strike {
                        let line = StrikethroughStyle { thickness, color: Some(color) };
                        window.paint_strikethrough(point(left, px(baseline - style.size * scale * 0.28)), width, &line);
                    }
                });
            }
            let kern = s.styles[0].1.kern;
            let mut painted = 0;
            for run in &layout.runs {
                for glyph in run.glyphs.iter() {
                    let style = s.style(glyph.index);
                    let gx = s.x + f32::from(glyph.position.x) + kern * painted as f32;
                    let origin = point(px(x + gx * scale), px(baseline + f32::from(glyph.position.y) * scale));
                    let side = px(style.size * scale);
                    let color = ink.unwrap_or(style.color).opacity(opacity);
                    let result = if !glyph.is_emoji {
                        window.paint_glyph(origin, run.font_id, glyph.id, side, color)
                    } else if color.a > 0. {
                        window.paint_emoji(origin, run.font_id, glyph.id, side)
                    } else {
                        Ok(())
                    };
                    if let Err(e) = result {
                        eprintln!("Loom text: {e}");
                    }
                    painted += 1;
                }
            }
        }
    }
}

#[ffi_export]
pub fn loom_text_begin() {
    STATE.with_borrow_mut(|s| {
        s.text.clear();
        s.spans.clear();
        s.rows.clear();
        s.base = None;
    });
}

fn push(text: &str, style: Style) {
    STATE.with_borrow_mut(|s| {
        if text.is_empty() || s.text.len() + text.len() > MAX_TEXT {
            return;
        }
        let start = s.text.len();
        s.text.push_str(text);
        s.spans.push(Span { range: start..s.text.len(), style });
    });
}

fn text_style(family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32, color: u32, background: u32, kern: f32) -> Style {
    let mut face: Font = font(SharedString::from(family.to_str()));
    face.weight = FontWeight(finite(weight).clamp(100., 900.));
    if flags & 1 != 0 {
        face.style = FontStyle::Italic;
    }
    if flags & 8 != 0 {
        face.features = FontFeatures::new("tnum".parse().map(|tag| (tag, 1)));
    }
    Style {
        font: face,
        size: finite(size).clamp(1., 400.),
        color: rgba(color).into(),
        background: rgba(background).into(),
        underline: flags & 2 != 0,
        strike: flags & 4 != 0,
        kern: finite(kern),
        attachment: None,
    }
}

#[ffi_export]
pub fn loom_text_span(
    text: char_p::Ref<'_>,
    family: char_p::Ref<'_>,
    size: f32,
    weight: f32,
    flags: u32,
    color: u32,
    background: u32,
    kern: f32,
) {
    push(text.to_str(), text_style(family, size, weight, flags, color, background, kern));
}

#[ffi_export]
pub fn loom_text_base(family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32, color: u32) {
    let style = text_style(family, size, weight, flags, color, 0, 0.);
    STATE.with_borrow_mut(|s| s.base = Some(style));
}

#[ffi_export]
pub fn loom_text_line(start: u32, end: u32, truncated: bool, head: u32, tail: u32) {
    STATE.with_borrow_mut(|s| {
        let place = |index: u32, low: usize| {
            let mut index = (index as usize).clamp(low, s.text.len().max(low));
            while !s.text.is_char_boundary(index) {
                index += 1;
            }
            index
        };
        let start = place(start, 0);
        let end = place(end, start);
        let head = place(head, start).min(end);
        let cut = truncated.then(|| head..place(tail, head).min(end));
        s.rows.push(Row { range: start..end, cut });
    });
}

#[ffi_export]
pub fn loom_text_attachment(text: char_p::Ref<'_>, size: f32, width: f32) {
    push(
        text.to_str(),
        Style {
            font: font(".SystemUIFont"),
            size: finite(size).clamp(1., 400.),
            color: rgba(0).into(),
            background: rgba(0).into(),
            underline: false,
            strike: false,
            kern: 0.,
            attachment: Some(finite(width).max(0.)),
        },
    );
}

#[ffi_export]
pub fn loom_text_end() -> u32 {
    STATE.with_borrow_mut(|s| {
        let Some(system) = s.system.clone() else { return 0 };
        let Some(base) = s.base.take().or_else(|| s.spans.first().map(|span| span.style.clone())) else { return 0 };
        let shaper = Shaper { system: &system, text: &s.text, spans: &s.spans };
        let sources = s.blocks.values().filter(|b| b.source.is_some());
        let known = sources.max_by_key(|b| b.source.as_ref().map(|source| shaper.unchanged(source)));
        let mut block = shaper.block(&s.rows, &base, known.map(|b| &**b));
        if block.lines.len() > 2 {
            block.source = Some(Source { text: std::mem::take(&mut s.text), spans: std::mem::take(&mut s.spans), base });
        }
        s.next = s.next.wrapping_add(1).max(1);
        s.blocks.insert(s.next, Rc::new(block));
        s.next
    })
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct LoomTextCluster {
    pub start: u32,
    pub length: u32,
    pub advance: f32,
    pub rtl: bool,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct LoomTextFace {
    pub ascent: f32,
    pub descent: f32,
    pub cap_height: f32,
}

#[ffi_export]
pub fn loom_text_shape(text: char_p::Ref<'_>, family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32, kern: f32) -> u32 {
    let Some(system) = system() else { return 0 };
    let text = text.to_str();
    if text.is_empty() || text.len() > MAX_TEXT {
        return 0;
    }
    let spans = [Span { range: 0..text.len(), style: text_style(family, size, weight, flags, 0, 0, kern) }];
    let clusters = Shaper { system: &system, text, spans: &spans }.clusters();
    STATE.with_borrow_mut(|s| {
        s.clusters = clusters;
        s.clusters.len() as u32
    })
}

#[ffi_export]
pub fn loom_text_cluster(index: u32) -> LoomTextCluster {
    STATE.with_borrow(|s| s.clusters.get(index as usize).copied().unwrap_or_default())
}

#[ffi_export]
pub fn loom_text_breaks(text: char_p::Ref<'_>) -> u32 {
    let text = text.to_str();
    let (mut from, mut units) = (0, 0);
    let breaks = LineSegmenter::new_for_non_complex_scripts(Default::default()).segment_str(text).map(|index| {
        units += text[std::mem::replace(&mut from, index)..index].encode_utf16().count() as u32;
        units
    });
    let breaks: Vec<_> = breaks.filter(|&index| index > 0).collect();
    STATE.with_borrow_mut(|s| {
        s.breaks = breaks;
        s.breaks.len() as u32
    })
}

#[ffi_export]
pub fn loom_text_break(index: u32) -> u32 {
    STATE.with_borrow(|s| s.breaks.get(index as usize).copied().unwrap_or_default())
}

#[ffi_export]
pub fn loom_text_face(family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32) -> LoomTextFace {
    let Some(system) = system() else { return LoomTextFace::default() };
    let style = text_style(family, size, weight, flags, 0, 0, 0.);
    let id = system.resolve_font(&style.font);
    LoomTextFace {
        ascent: system.ascent(id, px(style.size)).into(),
        descent: f32::from(system.descent(id, px(style.size))).abs(),
        cap_height: system.cap_height(id, px(style.size)).into(),
    }
}

#[ffi_export]
pub fn loom_text_free(id: u32) {
    STATE.with_borrow_mut(|s| s.blocks.remove(&id));
}

fn read<T: Default>(id: u32, f: impl FnOnce(&Block) -> T) -> T {
    block(id).map_or_else(T::default, |b| f(&b))
}

fn read_line<T: Default>(id: u32, line: u32, f: impl FnOnce(&Line) -> T) -> T {
    read(id, |b| b.lines.get(line as usize).map_or_else(T::default, |l| f(l)))
}

#[ffi_export]
pub fn loom_text_ascent(id: u32) -> f32 {
    read(id, |b| b.ascent)
}

#[ffi_export]
pub fn loom_text_descent(id: u32) -> f32 {
    read(id, |b| b.descent)
}

#[ffi_export]
pub fn loom_text_line_width(id: u32, line: u32) -> f32 {
    read_line(id, line, |l| l.width)
}

#[ffi_export]
pub fn loom_text_x(id: u32, line: u32, byte: u32) -> f32 {
    read_line(id, line, |l| l.x(byte as usize))
}

#[ffi_export]
pub fn loom_text_byte(id: u32, line: u32, x: f32) -> u32 {
    read_line(id, line, |l| l.index(finite(x)) as u32)
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LoomTextRun {
    start: u32,
    end: u32,
    left: f32,
    right: f32,
    rtl: bool,
}

#[ffi_export]
pub fn loom_text_runs(id: u32, line: u32) -> u32 {
    read_line(id, line, |l| l.runs().len() as u32)
}

#[ffi_export]
pub fn loom_text_run(id: u32, line: u32, index: u32) -> LoomTextRun {
    read_line(id, line, |l| {
        l.runs().get(index as usize).map_or_else(LoomTextRun::default, |run| LoomTextRun {
            start: run.range.start as u32,
            end: run.range.end as u32,
            left: run.left,
            right: run.right,
            rtl: run.rtl,
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use gpui::{TestAppContext, TestDispatcher};

    fn system() -> Rc<WindowTextSystem> {
        let mut cx = TestAppContext::build_with_text_system(TestDispatcher::new(0), None, gpui_platform::current_text_system());
        cx.add_empty_window().update(|window, _| window.text_system().clone())
    }

    fn style(weight: f32, kern: f32) -> Style {
        let mut font = font(".SystemUIFont");
        font.weight = FontWeight(weight);
        Style { font, size: 13., color: rgba(255).into(), background: rgba(0).into(), underline: false, strike: false, kern, attachment: None }
    }

    fn rows(text: &str, width: usize) -> Vec<Row> {
        let mut rows = vec![];
        let mut from = 0;
        for end in text.char_indices().map(|(i, c)| i + c.len_utf8()).filter(|end| end % width < 2 || *end == text.len()) {
            rows.push(Row { range: from..end, cut: None });
            from = end;
        }
        rows
    }

    fn shown(block: &Block) -> Vec<(Row, f32, Vec<(usize, usize, f32, f32)>)> {
        let segments = |l: &Line| l.segments.iter().map(|s| (s.start, s.len, s.x, s.width)).collect();
        block.lines.iter().map(|l| (l.row.clone(), l.width, segments(l))).collect()
    }

    #[test]
    fn a_text_that_grows_keeps_its_first_lines() {
        let system = system();
        let base = style(400., 0.);
        let words = ["one", "שלום", "streaming", "مرحبا", "(12:45)", "layout,", "👩‍👩‍👧", "a-b", "end.\n"];
        let (mut text, mut known, mut kept) = (String::new(), None::<Block>, 0);
        for i in 0..160 {
            text = if i == 120 { text.replacen("streaming", "changed", 3) } else { format!("{text}{} ", words[(i * 5 + i / 7) % words.len()]) };
            let spans = [Span { range: 0..text.len(), style: base.clone() }];
            let shaper = Shaper { system: &system, text: &text, spans: &spans };
            let rows = rows(&text, 40);
            let mut block = shaper.block(&rows, &base, known.as_ref());
            assert_eq!(shown(&block), shown(&shaper.block(&rows, &base, None)), "{text}");
            kept += known.as_ref().map_or(0, |b| b.lines.iter().zip(&block.lines).filter(|(a, b)| Rc::ptr_eq(a, b)).count());
            block.source = Some(Source { text: text.clone(), spans: spans.into(), base: base.clone() });
            known = Some(block);
        }
        assert!(kept > 1000, "{kept}");
    }

    #[test]
    fn clusters_cover_the_text_and_add_up_to_its_width() {
        let system = system();
        for text in ["Résumé fi 👋🏽 e\u{301}", "שלום, one (12:45)", "مرحبا بالعالم لا", "日本語 a\nb"] {
            for kern in [0., 1.5] {
                let spans = [Span { range: 0..text.len(), style: style(400., kern) }];
                let shaper = Shaper { system: &system, text, spans: &spans };
                let clusters = shaper.clusters();
                let mut at = 0;
                for cluster in &clusters {
                    assert_eq!(cluster.start, at, "{text}");
                    at += cluster.length;
                }
                assert_eq!(at as usize, text.encode_utf16().count(), "{text}");
                let width: f32 = clusters.iter().map(|c| c.advance).sum();
                assert!((width - shaper.shape(0..text.len()).width).abs() < 0.01, "{text}");
            }
        }
    }

    #[test]
    fn a_cut_line_shows_its_head_the_ellipsis_and_its_tail() {
        let system = system();
        let text = "one two three";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper { system: &system, text, spans: &spans };
        let row = Row { range: 0..text.len(), cut: Some(3..8) };
        let line = shaper.line(&row, &style(700., 0.));
        let parts: Vec<_> = line.segments.iter().map(|s| (s.start, s.len)).collect();
        assert_eq!(parts, [(0, 3), (3, 0), (8, 5)]);
        assert_eq!(line.segments[1].styles[0].1.font.weight.0, 700.);
        assert_eq!(line.width, line.segments[2].x + line.segments[2].width);
        assert_eq!(line.row, row);
    }

    fn colored(text: &str, changes: &[usize]) -> Vec<Span> {
        let ends = changes.iter().copied().chain([text.len()]);
        let starts = [0].into_iter().chain(changes.iter().copied());
        let color = |i: usize| if i % 2 == 0 { rgba(0x000000ff) } else { rgba(0x3390ecff) };
        starts.zip(ends).enumerate().map(|(i, (start, end))| Span { range: start..end, style: Style { color: color(i).into(), ..style(400., 0.) } }).collect()
    }

    #[test]
    fn a_text_keeps_its_layout_when_a_highlight_moves() {
        let system = system();
        for text in ["Mara met Ty and the office staff at the station", "Привет, встреча на станции", "مرحبا بالعالم"] {
            let segment = |changes: &[usize]| {
                let spans = colored(text, changes);
                Shaper { system: &system, text, spans: &spans }.shape(0..text.len()).segments.remove(0)
            };
            let plain = segment(&[]);
            let layout = plain.layout.clone().unwrap();
            let places: Vec<_> = text.char_indices().map(|(i, _)| i).filter(|i| *i > 0 && layout.runs.iter().any(|r| r.glyphs.iter().any(|g| g.index == *i))).collect();
            assert!(places.len() > 8, "{text}");
            for pair in places.windows(3).map(|p| [p[0], p[2]]) {
                let highlighted = segment(&pair);
                assert!(Arc::ptr_eq(&layout, highlighted.layout.as_ref().unwrap()), "{text} {pair:?}");
                assert_eq!(highlighted.width, plain.width);
                for glyph in layout.runs.iter().flat_map(|r| r.glyphs.iter()) {
                    let accent = highlighted.style(glyph.index).color == rgba(0x3390ecff).into();
                    assert_eq!(accent, (pair[0]..pair[1]).contains(&glyph.index), "{text} {pair:?}");
                }
            }
        }
    }

    #[test]
    fn only_a_color_change_inside_a_glyph_splits_the_text() {
        let system = system();
        let text = "Ty met 👩\u{200d}👩\u{200d}👧 there";
        let inside = text.find('\u{200d}').unwrap() + 3;
        let spans = colored(text, &[1, inside]);
        let shaper = Shaper { system: &system, text, spans: &spans };
        let styles: Vec<_> = spans.iter().map(|s| (s.range.end, s.style.clone())).collect();
        let whole = system.layout_line(SharedString::from(text), px(13.), &runs(&styles, &[]), None);
        assert_eq!(changes_inside_glyphs(&whole, &styles), [inside]);
        let split = system.layout_line(SharedString::from(text), px(13.), &runs(&styles, &[inside]), None);
        assert!(Arc::ptr_eq(&split, shaper.shape(0..text.len()).segments[0].layout.as_ref().unwrap()));
        assert_eq!(split.x_for_index(1), whole.x_for_index(1));
        assert_eq!(split.x_for_index(2), whole.x_for_index(2));
    }

    #[test]
    fn thousands_of_colors_in_one_line_are_placed_quickly() {
        let system = system();
        let text = "ab ".repeat(20_000);
        let changes: Vec<_> = (1..text.len()).filter(|i| i % 3 == 1).collect();
        let styles: Vec<_> = colored(&text, &changes).into_iter().map(|s| (s.range.end, s.style)).collect();
        let layout = system.layout_line(SharedString::from(text.clone()), px(13.), &runs(&styles, &[]), None);
        let begun = std::time::Instant::now();
        assert!(changes_inside_glyphs(&layout, &styles).is_empty());
        assert!(begun.elapsed() < std::time::Duration::from_secs(1));
    }

    #[test]
    fn line_breaks_and_carriage_returns_inside_a_segment_match_spaces_across_run_counts() {
        let system = system();
        let raw = "Mara\rmet\nTy\r\nand the office staff";
        let expected = "Mara met Ty  and the office staff";
        for cuts in [
            &[][..],
            &[5][..],
            &[5, 9, 13][..],
            &[2, 5, 9, 13, 17, 21][..],
        ] {
            let raw_spans = colored(raw, cuts);
            let expected_spans = colored(expected, cuts);
            let raw_styles: Vec<_> = raw_spans.iter().map(|s| (s.range.end, s.style.clone())).collect();
            let expected_styles: Vec<_> = expected_spans.iter().map(|s| (s.range.end, s.style.clone())).collect();
            let raw_shaper = Shaper { system: &system, text: raw, spans: &raw_spans };
            let expected_shaper = Shaper { system: &system, text: expected, spans: &expected_spans };
            let raw_segment = raw_shaper.segment(0., raw, 0, raw_styles);
            let expected_segment = expected_shaper.segment(0., expected, 0, expected_styles.clone());
            assert_eq!(raw_segment.len, raw.len());
            assert_eq!(raw_segment.width, expected_segment.width);
            assert!(Arc::ptr_eq(
                raw_segment.layout.as_ref().unwrap(),
                expected_segment.layout.as_ref().unwrap(),
            ));
            let direct = system.layout_line(SharedString::from(expected), px(13.), &runs(&expected_styles, &[]), None);
            assert!(Arc::ptr_eq(expected_segment.layout.as_ref().unwrap(), &direct));
        }
    }

    fn shaped(system: &WindowTextSystem, text: &str, kern: f32) -> Line {
        let spans = [Span { range: 0..text.len(), style: style(400., kern) }];
        Shaper { system, text, spans: &spans }.shape(0..text.len())
    }

    fn extent(system: &WindowTextSystem, text: &str) -> f32 {
        shaped(system, text, 0.).width
    }

    fn graphemes(text: &str) -> Vec<usize> {
        GraphemeClusterSegmenter::new().segment_str(text).collect()
    }

    fn directions(line: &Line) -> Vec<(Range<usize>, bool)> {
        line.runs().iter().map(|run| (run.range.clone(), run.rtl)).collect()
    }

    fn assert_near(actual: f32, expected: f32, what: &str) {
        assert!((actual - expected).abs() <= 1., "{what}: {actual} is not near {expected}");
    }

    #[test]
    fn hebrew_carets_stand_before_the_text_that_follows_them() {
        let system = system();
        for text in ["שלום", "ש", "שָׁלוֹם", "שלום עולם"] {
            let line = shaped(&system, text, 0.);
            assert_eq!(directions(&line), [(0..text.len(), true)], "{text}");
            for index in graphemes(text) {
                let before = if index == 0 { 0. } else { extent(&system, &text[..index]) };
                assert_near(line.x(index), line.width - before, &format!("{text} byte {index}"));
                assert_eq!(line.index(line.x(index)), index, "{text}");
            }
            assert_eq!([-10., 0.1, line.width - 0.1, line.width + 10.].map(|x| line.index(x)), [text.len(), text.len(), 0, 0], "{text}");
        }
    }

    #[test]
    fn marks_leave_every_caret_where_the_bare_letters_have_it() {
        let system = system();
        for (marked, bare) in [("שָׁלוֹם", "שלום"), ("מִצְוָה", "מצוה"), ("בְּרֵאשִׁית", "בראשית")] {
            let (line, plain) = (shaped(&system, marked, 0.), shaped(&system, bare, 0.));
            let (letters, expected) = (graphemes(marked), graphemes(bare));
            assert_eq!(letters.len(), expected.len(), "{marked}");
            for (index, at) in letters.into_iter().zip(expected) {
                let (found, wanted) = (line.width - line.x(index), plain.width - plain.x(at));
                assert!((found - wanted).abs() < 0.5, "{marked} byte {index}: {found} is not {wanted}");
            }
        }
    }

    #[test]
    fn direction_signs_leave_every_caret_where_the_bare_text_has_it() {
        let system = system();
        for (signed, bare) in [("שלום\u{200f}", "שלום"), ("\u{200f}שלום", "שלום"), ("שלום\u{200f} עולם", "שלום עולם")] {
            let (line, plain) = (shaped(&system, signed, 0.), shaped(&system, bare, 0.));
            assert_near(line.width, plain.width, "width");
            for index in graphemes(signed) {
                let at = signed[..index].replace('\u{200f}', "").len();
                assert_near(line.x(index), plain.x(at), &format!("{signed:?} byte {index}"));
            }
        }
    }

    #[test]
    fn arabic_carets_never_move_right_as_the_offset_grows() {
        let system = system();
        for text in ["سلام", "مَرْحَبًا", "لا إله", "مرحبا بالعالم"] {
            let line = shaped(&system, text, 0.);
            let places: Vec<f32> = graphemes(text).into_iter().map(|index| line.x(index)).collect();
            assert_eq!(directions(&line), [(0..text.len(), true)], "{text}");
            assert_near(places[0], line.width, text);
            assert_near(places[places.len() - 1], 0., text);
            assert!(places.windows(2).all(|pair| pair[1] <= pair[0] + 0.01), "{text}: {places:?}");
            for &x in &places {
                assert_near(line.x(line.index(x)), x, text);
            }
            assert_eq!([line.index(-10.), line.index(line.width + 10.)], [text.len(), 0], "{text}");
        }
    }

    #[test]
    fn moving_a_highlight_preserves_mixed_carets_and_hit_testing() {
        let system = system();
        let text = "abcשלוםdef";
        let shape = |changes: &[usize]| {
            let spans = colored(text, changes);
            Shaper { system: &system, text, spans: &spans }.shape(0..text.len())
        };
        let plain = shape(&[]);
        assert_eq!(directions(&plain), [(0..3, false), (3..11, true), (11..14, false)]);
        for pair in [[1, 5], [5, 9], [7, 12], [3, 11]] {
            let highlighted = shape(&pair);
            assert_eq!(highlighted.runs(), plain.runs());
            for at in graphemes(text) {
                assert_near(highlighted.x(at), plain.x(at), "caret");
            }
            for x in 0..plain.width.ceil() as usize {
                assert_eq!(highlighted.index(x as f32), plain.index(x as f32), "{pair:?} at {x}");
            }
        }
    }

    #[test]
    fn mixed_lines_place_carets_and_clicks_by_direction() {
        let system = system();
        let hebrew = "שלום";
        let text = format!("abc{hebrew}def");
        let line = shaped(&system, &text, 0.);
        let left = extent(&system, "abc");
        let right = left + extent(&system, hebrew);
        assert_eq!(directions(&line), [(0..3, false), (3..11, true), (11..14, false)]);
        for (run, (from, to)) in line.runs().iter().zip([(0., left), (left, right), (right, line.width)]) {
            assert_near(run.left, from, "left edge");
            assert_near(run.right, to, "right edge");
        }
        for index in [1, 2] {
            assert_near(line.x(index), extent(&system, &text[..index]), "latin before");
        }
        for index in [5, 7, 9] {
            assert_near(line.x(index), right - extent(&system, &text[3..index]), "hebrew");
            assert_eq!(line.index(line.x(index)), index);
        }
        for index in [12, 13, 14] {
            assert_near(line.x(index), right + extent(&system, &text[11..index]), "latin after");
        }
        assert_eq!([left - 1., left + 1., right - 1., right + 1.].map(|x| line.index(x)), [3, 11, 3, 11]);
        assert_eq!([line.index(-10.), line.index(line.width + 10.)], [0, 14]);
    }

    #[test]
    fn numbers_keep_their_order_inside_right_to_left_text() {
        let system = system();
        let line = shaped(&system, "שלום 123", 0.);
        assert_eq!(directions(&line), [(9..12, false), (0..9, true)]);
        assert!(line.x(9) < line.x(10) && line.x(10) < line.x(11));
        assert_near(line.x(9), 0., "first digit");
        assert_near(line.x(12), extent(&system, "123"), "last digit");
        assert_near(line.x(0), line.width, "first letter");
    }

    #[test]
    fn letter_spacing_moves_right_to_left_carets_with_their_glyphs() {
        let system = system();
        let (plain, spaced) = (shaped(&system, "שלום", 0.), shaped(&system, "שלום", 3.));
        for (after, index) in [0, 2, 4, 6, 8].into_iter().rev().enumerate() {
            assert_near(spaced.x(index), plain.x(index) + 3. * after as f32, "spaced caret");
        }
    }

    #[test]
    fn wrapped_right_to_left_lines_start_at_their_own_right_edge() {
        let system = system();
        let text = "שלום עולם ירושלים שלום עולם ירושלים";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper { system: &system, text, spans: &spans };
        let rows = [0..18, 18..33, 33..51, 51..65].map(|range| Row { range, cut: None });
        let block = shaper.block(&rows, &spans[0].style, None);
        assert_eq!(block.lines.len(), rows.len());
        for (line, row) in block.lines.iter().zip(&rows) {
            assert_eq!(line.row, *row);
            let shown = shaper.trimmed(row.range.clone());
            let places: Vec<f32> = graphemes(&text[shown.clone()]).iter().map(|i| line.x(shown.start + i)).collect();
            assert!(places.windows(2).all(|pair| pair[1] < pair[0]), "{places:?}");
            assert_eq!(line.index(line.x(shown.start) - 0.1), shown.start);
            assert_eq!(line.runs().iter().map(|run| run.range.len()).sum::<usize>(), row.range.len());
        }
    }

    fn painted(line: &Line, shown: Range<usize>) -> Vec<(usize, f32)> {
        let mut glyphs: Vec<(usize, f32)> = vec![];
        for s in &line.segments {
            let (kern, layout) = (s.styles[0].1.kern, s.layout.as_ref().unwrap());
            let placed = layout.runs.iter().flat_map(|r| r.glyphs.iter()).enumerate();
            glyphs.extend(placed.map(|(i, g)| (s.start + g.index, s.x + f32::from(g.position.x) + kern * i as f32)));
        }
        glyphs.retain(|(at, _)| shown.contains(at));
        glyphs.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.total_cmp(&b.1)));
        glyphs.into_iter().map(|(at, x)| (at - shown.start, x)).collect()
    }

    fn assert_same_places(found: &[(usize, f32)], expected: &[(usize, f32)], what: &str) {
        assert!(!expected.is_empty(), "{what}");
        assert_eq!(found.len(), expected.len(), "{what}");
        for (a, b) in found.iter().zip(expected) {
            assert!(a.0 == b.0 && (a.1 - b.1).abs() < 0.5, "{what}: {a:?} is not {b:?}");
        }
    }

    #[test]
    fn wrapped_right_to_left_lines_stand_where_their_words_alone_would() {
        let system = system();
        for words in ["שלום עולם טוב מאוד", "مرحبا يا صديقي العزيز", "  שלום עולם", "שלום one עולם two", "abc שלום"] {
            for (space, kern) in [(" ", 0.), ("   ", 0.), (" ", 1.5)] {
                let what = format!("{words:?} {space:?} {kern}");
                let text = [words; 3].join(space);
                let spans = [Span { range: 0..text.len(), style: style(400., kern) }];
                let shaper = Shaper { system: &system, text: &text, spans: &spans };
                let alone = shaped(&system, words, kern);
                let is_reversed = matches!(alone.runs(), [run] if run.rtl);
                let shown = graphemes(words).into_iter().filter(|at| is_reversed || *at < words.len());
                let expected: Vec<_> = shown.map(|at| (at, alone.x(at))).collect();
                for start in [0, words.len() + space.len()] {
                    let end = start + words.len();
                    let line = shaper.line(&Row { range: start..end + space.len(), cut: None }, &spans[0].style);
                    assert!((line.width - alone.width).abs() < 0.5, "{what}: {} is not {}", line.width, alone.width);
                    assert_same_places(&painted(&line, start..end), &painted(&alone, 0..words.len()), &what);
                    let carets: Vec<_> = expected.iter().map(|&(at, _)| (at, line.x(start + at))).collect();
                    assert_same_places(&carets, &expected, &what);
                    for x in (0..alone.width as usize).map(|x| x as f32 + 0.3) {
                        assert_eq!(line.index(x), start + alone.index(x), "{what} at {x}");
                    }
                }
            }
        }
    }

    fn whole_line(system: &WindowTextSystem, text: &str, kern: f32) -> Line {
        let spans = [Span { range: 0..text.len(), style: style(400., kern) }];
        Shaper { system, text, spans: &spans }.line(&Row { range: 0..text.len(), cut: None }, &spans[0].style)
    }

    #[test]
    fn spaces_after_right_to_left_words_end_their_line_wherever_they_are_painted() {
        let system = system();
        for text in ["שלום ", "שלום   ", "שלום  עולם ", "مرحبا "] {
            for kern in [0., 1.5] {
                let line = whole_line(&system, text, kern);
                let glyphs = painted(&line, 0..text.len());
                let is_past_the_start = glyphs[glyphs.len() - 1].1 > glyphs[0].1;
                assert_eq!(is_past_the_start, cfg!(windows), "{text:?} {glyphs:?}");
                assert_eq!(directions(&line), [(0..text.len(), true)], "{text:?}");
                let places: Vec<f32> = graphemes(text).into_iter().map(|index| line.x(index)).collect();
                assert!(places.windows(2).all(|pair| pair[1] < pair[0]), "{text:?} {places:?}");
                for (index, x) in graphemes(text).into_iter().zip(places) {
                    assert_eq!(line.index(x), index, "{text:?} at {x}");
                }
                assert_eq!([line.index(-100.), line.index(line.width + 100.)], [text.len(), 0], "{text:?}");
            }
        }
        let numbered = whole_line(&system, "שלום 12 ", 0.);
        assert_eq!(directions(&numbered), [(11..12, true), (9..11, false), (0..9, true)]);
    }

    #[test]
    fn spaces_after_other_lines_keep_the_place_the_system_paints() {
        let system = system();
        let cases = [
            ("one ", false),
            ("abc שלום ", false),
            ("\u{200e}שלום ", false),
            ("  שלום ", true),
            ("שלום! ", true),
            ("(שלום) ", true),
            ("שלום one ", true),
            ("שלום one עולם ", true),
        ];
        for (text, opens_in_hebrew) in cases {
            let line = whole_line(&system, text, 0.);
            assert_eq!(line.runs(), shaped(&system, text, 0.).runs(), "{text:?}");
            let is_reversed = line.x(0) > line.x(text.len());
            assert_eq!(is_reversed, opens_in_hebrew && !cfg!(windows), "{text:?} {:?}", line.runs());
        }
    }

    #[test]
    fn a_wrapped_line_of_two_sizes_hangs_only_its_last_space() {
        let system = system();
        let text = "שלום עולם טוב";
        for at in [9, 17] {
            let large = Style { size: 20., ..style(400., 0.) };
            let spans = [Span { range: 0..at, style: style(400., 0.) }, Span { range: at..text.len(), style: large }];
            let shaper = Shaper { system: &system, text, spans: &spans };
            let (line, words) = (shaper.line(&Row { range: 0..18, cut: None }, &spans[0].style), shaper.shape(0..17));
            assert_eq!(line.width, words.width, "{at}");
            assert_eq!(line.segments[0].x, 0., "{at}");
            assert_same_places(&painted(&line, 0..17), &painted(&words, 0..17), &format!("{at}"));
        }
    }

    #[test]
    fn lines_that_do_not_wrap_keep_their_spaces_in_place() {
        let system = system();
        let cases = [
            ("שלום עולם  ", 0..19),
            ("שלום עולם \nטוב", 0..18),
            ("  שלום", 0..10),
            ("שלום\n", 9..9),
            ("   שלום", 0..3),
            ("one two three", 0..8),
        ];
        for (text, range) in cases {
            let spans = [Span { range: 0..text.len(), style: style(400., 1.5) }];
            let shaper = Shaper { system: &system, text, spans: &spans };
            let line = shaper.line(&Row { range: range.clone(), cut: None }, &spans[0].style);
            let places = |line: &Line| line.segments.iter().map(|s| (s.start, s.len, s.x, s.width)).collect::<Vec<_>>();
            assert_eq!(places(&line), places(&shaper.shape(range)), "{text:?}");
        }
    }

    #[test]
    fn left_to_right_lines_keep_the_geometry_of_their_layout() {
        let system = system();
        for text in ["Office fi, 12:45", "Résumé e\u{301} жук 日本", "👩‍👩‍👧 done"] {
            let line = shaped(&system, text, 0.);
            let segment = &line.segments[0];
            let layout = segment.layout.as_ref().unwrap();
            assert!(segment.bidi.is_none());
            assert_eq!(line.runs(), [Stretch { range: 0..text.len(), left: 0., right: line.width, rtl: false }]);
            for index in 1..text.len() {
                assert_eq!(line.x(index), f32::from(layout.x_for_index(index)), "{text} byte {index}");
            }
            for x in (0..line.width as usize).map(|x| x as f32) {
                assert_eq!(line.index(x), layout.closest_index_for_x(px(x)), "{text} at {x}");
            }
            assert_eq!([line.x(0), line.x(text.len())], [0., line.width]);
            assert_eq!([line.index(-10.), line.index(line.width + 10.)], [0, text.len()]);
        }
    }

    #[test]
    fn attachments_and_right_to_left_text_share_a_line() {
        let system = system();
        let text = "⭐שלום";
        let image = Style { attachment: Some(20.), ..style(400., 0.) };
        let spans = [Span { range: 0..3, style: image }, Span { range: 3..11, style: style(400., 0.) }];
        let line = Shaper { system: &system, text, spans: &spans }.shape(0..11);
        assert_eq!(directions(&line), [(0..3, false), (3..11, true)]);
        assert_near(line.x(0), 0., "image");
        assert_near(line.x(3), line.width, "first letter");
        assert_near(line.x(11), 20., "text end");
        assert_eq!([5., 15., 20.1, line.width + 5.].map(|x| line.index(x)), [0, 3, 11, 3]);
    }

    #[test]
    fn cut_lines_list_every_byte_once_and_the_ellipsis_apart() {
        let system = system();
        let ellipsis = extent(&system, ELLIPSIS);
        for text in ["שלום one עולם (12:45) ירושלים", "one שלום  ", "  مرحبا one  ", "one two  "] {
            let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
            let shaper = Shaper { system: &system, text, spans: &spans };
            let places = graphemes(text);
            for cut in places.iter().flat_map(|&from| places.iter().filter(move |&&to| to >= from).map(move |&to| from..to)) {
                let line = shaper.line(&Row { range: 0..text.len(), cut: Some(cut.clone()) }, &spans[0].style);
                let mut runs = line.runs().to_vec();
                runs.sort_by_key(|run| (run.range.start, run.range.end));
                let ends: Vec<usize> = [0].into_iter().chain(runs.iter().map(|run| run.range.end)).collect();
                assert!(runs.iter().zip(&ends).all(|(run, end)| run.range.start == *end), "{text} {cut:?} {runs:?}");
                assert_eq!(ends.last(), Some(&text.len()), "{text} {cut:?}");
                assert_near(runs[runs.len() - 1].edge(true), line.x(text.len()), &format!("{text} {cut:?}"));
                let dots = runs.iter().find(|run| run.range.start == cut.start).unwrap();
                let head = shaper.shape(0..cut.start).width;
                assert_near(dots.left, head, &format!("{text} {cut:?}"));
                assert_near(dots.right, head + ellipsis, &format!("{text} {cut:?}"));
            }
        }
    }

    #[test]
    fn runs_are_read_through_the_c_interface() {
        install(system());
        loom_text_begin();
        loom_text_span(c"abcשלום".into(), c".SystemUIFont".into(), 13., 400., 0, 0xff, 0, 0.);
        loom_text_line(0, u32::MAX, false, 0, 0);
        let id = loom_text_end();
        assert_eq!(loom_text_runs(id, 0), 2);
        let (latin, hebrew) = (loom_text_run(id, 0, 0), loom_text_run(id, 0, 1));
        assert_eq!((latin.start, latin.end, latin.rtl), (0, 3, false));
        assert_eq!((hebrew.start, hebrew.end, hebrew.rtl), (3, 11, true));
        assert_near(latin.right, hebrew.left, "seam");
        assert_near(hebrew.right, loom_text_line_width(id, 0), "line end");
        assert_near(loom_text_x(id, 0, 3), hebrew.right, "first letter");
        assert_near(loom_text_x(id, 0, 11), hebrew.left, "text end");
        assert_eq!(loom_text_byte(id, 0, hebrew.left + 1.), 11);
        assert_eq!(loom_text_run(id, 0, 2), LoomTextRun::default());
        assert_eq!(loom_text_runs(id, 1), 0);
        loom_text_free(id);
        assert_eq!(loom_text_runs(id, 0), 0);
    }
}

#[cfg(all(test, feature = "capture"))]
mod painted_emoji_tests {
    use super::*;
    use gpui::{AppContext, Context, HeadlessAppContext, IntoElement, Render, Styled, canvas};
    use std::ffi::CStr;

    struct Label {
        text: &'static CStr,
        color: u32,
        opacity: f32,
    }

    impl Render for Label {
        fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
            let Label { text, color, opacity } = *self;
            let paint = move |_, _, window: &mut Window, _: &mut gpui::App| {
                install(window.text_system().clone());
                loom_text_begin();
                loom_text_span(text.into(), c".SystemUIFont".into(), 20., 400., 0, color, 0, 0.);
                loom_text_line(0, u32::MAX, false, 0, 0);
                let id = loom_text_end();
                if let Some(block) = block(id) {
                    block.paint(0, 4., 28., 1., opacity, None, window);
                }
                loom_text_free(id);
            };
            canvas(|_, _, _| {}, paint).size_full()
        }
    }

    fn pixels(text: &'static CStr, color: u32, opacity: f32) -> Vec<u8> {
        let mut cx = HeadlessAppContext::with_platform(
            gpui_platform::current_text_system(),
            Arc::new(()),
            gpui_platform::current_headless_renderer,
        );
        let label = Label { text, color, opacity };
        let window = cx.open_window(size(px(80.), px(40.)), |_, cx| cx.new(|_| label)).unwrap();
        cx.update_window(window.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.capture_screenshot(window.into()).unwrap().into_bytes()
    }

    #[test]
    fn transparent_emoji_are_not_painted() {
        let blank = pixels(c" ", 0xff, 1.);
        assert_ne!(pixels(c"👋", 0xff, 1.), blank);
        let hidden = [pixels(c"👋", 0, 1.), pixels(c"👋", 0xff, 0.)];
        assert_eq!(hidden.map(|shown| shown != blank), [false, false]);
    }
}
