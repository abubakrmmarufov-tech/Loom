use super::direction::{self, Stretch, joined, right_to_left};
use gpui::{
    Bounds, Font, FontFeatures, FontStyle, FontWeight, Hsla, LineLayout, SharedString, TextRun,
    UnderlineStyle, StrikethroughStyle, Window, WindowTextSystem, fill, font, point, px, rgba, size,
};
use icu_segmenter::{GraphemeClusterSegmenter, LineSegmenter};
use safer_ffi::prelude::*;
use std::{cell::{OnceCell, RefCell}, collections::HashMap, ops::Range, rc::Rc, sync::Arc};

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
    cells: OnceCell<Vec<Stretch>>,
}

struct Line {
    range: Range<usize>,
    width: f32,
    segments: Vec<Segment>,
    runs: OnceCell<Vec<Stretch>>,
}

struct Source {
    text: String,
    spans: Vec<Span>,
    max: f32,
    indent: f32,
}

pub struct Block {
    lines: Vec<Rc<Line>>,
    source: Option<Source>,
    truncated: bool,
    ascent: f32,
    descent: f32,
}

#[derive(Default)]
struct State {
    system: Option<Rc<WindowTextSystem>>,
    text: String,
    spans: Vec<Span>,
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

    fn settled(&self, block: &Block, max: f32, indent: f32) -> usize {
        let Some(known) = block.source.as_ref().filter(|s| s.max == max && s.indent == indent) else { return 0 };
        let unchanged = self.unchanged(known);
        block.lines.partition_point(|l| l.range.end <= unchanged).saturating_sub(2)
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
        Line { range, width: x, segments, runs: OnceCell::new() }
    }

    fn segment(&self, x: f32, text: &str, start: usize, styles: Vec<(usize, Style)>) -> Segment {
        let clean = SharedString::from(text.replace(['\n', '\r'], " "));
        let bidi = right_to_left(text).then(|| Bidi { text: clean.clone(), cells: OnceCell::new() });
        let size = px(styles[0].1.size);
        let mut layout = self.system.layout_line(clean.clone(), size, &runs(&styles, &[]), None);
        let splits = changes_inside_glyphs(&layout, &styles);
        if !splits.is_empty() {
            layout = self.system.layout_line(clean, size, &runs(&styles, &splits), None);
        }
        let glyphs: usize = layout.runs.iter().map(|r| r.glyphs.len()).sum();
        let width = f32::from(layout.width) + styles[0].1.kern * glyphs as f32;
        Segment { x, width, start, len: text.len(), layout: Some(layout), styles, bidi }
    }

    fn ellipsis(&self, x: f32, index: usize) -> Segment {
        let i = self.spans.partition_point(|s| s.range.end <= index).min(self.spans.len() - 1);
        let mut nearest = self.spans[..=i].iter().rev().chain(&self.spans[i..]);
        let span = nearest.find(|s| s.style.attachment.is_none()).unwrap_or(&self.spans[i]);
        self.ellipsis_for_span(x, index, span)
    }

    fn ellipsis_for_span(&self, x: f32, index: usize, span: &Span) -> Segment {
        let style = Style { attachment: None, ..span.style.clone() };
        let mut segment = self.segment(x, ELLIPSIS, index, vec![(ELLIPSIS.len(), style)]);
        segment.len = 0;
        segment
    }

    fn trimmed(&self, range: Range<usize>) -> Range<usize> {
        range.start..range.start + self.text[range].trim_end().len()
    }

    fn truncate(&self, range: Range<usize>, max: f32, mode: u32) -> Line {
        let whole = self.shape(range.clone());
        let straight = !right_to_left(&self.text[range.clone()]);
        let measure = |r: Range<usize>| {
            if straight { whole.x(r.end) - whole.x(r.start) } else { self.shape(r).width }
        };
        let dots_at = |cut: usize| cut.min(range.end.saturating_sub(1));
        let room = |width: f32| {
            let available = (max - width).max(0.);
            if mode == 1 { available / 2. } else { available }
        };
        let cuts: Vec<usize> = GraphemeClusterSegmenter::new()
            .segment_str(&self.text[range.clone()])
            .map(|i| i + range.start)
            .collect();
        let advances = if straight && self.spans.len() == 1 { vec![] } else { whole.advances() };
        let cut = |places: &[usize], near: &dyn Fn(usize) -> bool, holds: &dyn Fn(usize) -> bool| {
            if straight { places.partition_point(|&c| holds(c)) } else { settle(places, near, holds) }
        };
        let head = |places: &[usize], width| {
            cut(places, &|c| reach(&advances, c) <= width, &|c| c == range.start || measure(range.start..c) <= width)
        };
        let mut left = range.start;
        if mode != 2 {
            let mut candidates = if self.spans.len() == 1 { &cuts[..] } else { &cuts[..head(&cuts, room(0.))] };
            let first_text = self.spans.iter().position(|s| s.style.attachment.is_none());
            for (i, span) in self.spans.iter().enumerate().rev() {
                let Some(&last) = candidates.last() else { break };
                if first_text.is_some() && span.style.attachment.is_some() {
                    continue;
                }
                let from = if Some(i) == first_text { 0 } else { span.range.start };
                if from > dots_at(last) {
                    continue;
                }
                let start = candidates.partition_point(|&c| c < from);
                let width = room(self.ellipsis_for_span(0., dots_at(last), span).width);
                if start == 0 || reach(&advances, candidates[start]) <= width {
                    let count = head(&candidates[start..], width);
                    if count > 0 {
                        left = candidates[start + count - 1];
                        break;
                    }
                }
                candidates = &candidates[..start];
            }
        }
        let mut line = self.shape(self.trimmed(range.start..left));
        let dots = self.ellipsis(line.width, dots_at(left));
        let right = if matches!(mode, 1 | 2) {
            let width = room(dots.width);
            let near = reach(&advances, range.end) - width;
            let count = cut(&cuts, &|c| reach(&advances, c) < near, &|c| c < range.end && measure(c..range.end) > width);
            cuts[count.min(cuts.len() - 1)]
        } else {
            range.end
        };
        line.width += dots.width;
        line.segments.push(dots);
        if right < range.end {
            for mut segment in self.shape(right..range.end).segments {
                segment.x += line.width;
                line.segments.push(segment);
            }
            line.width = line.segments.last().map_or(0., |s| s.x + s.width);
        }
        line.range = range;
        line
    }

    fn block(&self, max: f32, limit: usize, mode: u32, indent: f32, known: Option<&Block>) -> Block {
        let base = &self.spans[0].style;
        let id = self.system.resolve_font(&base.font);
        let ascent = f32::from(self.system.ascent(id, px(base.size)));
        let descent = f32::from(self.system.descent(id, px(base.size))).abs();
        let settled = known.map_or(0, |b| self.settled(b, max, indent)).min(limit - 1);
        let mut lines = known.map_or(vec![], |b| b.lines[..settled].to_vec());
        let mut truncated = false;
        let mut start = known.filter(|_| settled > 0).map_or(0, |b| b.lines[settled].range.start);
        'paragraphs: loop {
            let stop = self.text[start..].find('\n').map_or(self.text.len(), |i| start + i);
            let whole = self.shape(start..stop);
            if start == 0 && stop == self.text.len() && !self.text.ends_with(char::is_whitespace)
                && whole.width <= (max - indent).max(0.) + 0.01
            {
                lines.push(Rc::new(whole));
                break;
            }
            let opening = self.text[..start].rfind('\n').map_or(0, |i| i + 1);
            let straight = !right_to_left(&self.text[opening..stop]);
            let breaks: Vec<usize> = LineSegmenter::new_for_non_complex_scripts(Default::default())
                .segment_str(&self.text[opening..stop])
                .map(|i| i + opening)
                .collect();
            let advances = if straight { vec![] } else { whole.advances() };
            let mut from = start;
            let mut graphemes = Vec::new();
            loop {
                let room = (max - if lines.is_empty() { indent } else { 0. }).max(0.);
                let measure = |end: usize| {
                    let r = self.trimmed(from..end);
                    if straight { whole.x(r.end) - whole.x(r.start) } else { self.shape(r).width }
                };
                let fits = |end: usize| measure(end) <= room + 0.01;
                let ends = &breaks[breaks.partition_point(|&b| b <= from)..];
                let fitting = || {
                    if straight {
                        return ends.partition_point(|&end| fits(end));
                    }
                    let near = reach(&advances, from) + room;
                    settle(ends, |end| reach(&advances, self.trimmed(from..end).end) <= near, fits)
                };
                let last = lines.len() + 1 == limit;
                let count = if straight || last { None } else { Some(fitting()) };
                if count.map_or_else(|| fits(stop), |count| count == ends.len()) {
                    if last && stop < self.text.len() && mode != 3 {
                        lines.push(Rc::new(self.truncate(from..self.text.len().min(stop + 1), room, 0)));
                        truncated = true;
                    } else {
                        let mut line = self.shape(from..stop);
                        line.width = self.shape(self.trimmed(from..stop)).width;
                        lines.push(Rc::new(line));
                    }
                    break;
                }
                if last && mode != 3 {
                    lines.push(Rc::new(self.truncate(from..stop, room, mode)));
                    truncated = true;
                    break 'paragraphs;
                }
                let count = count.unwrap_or_else(fitting);
                let end = if count > 0 {
                    ends[count - 1]
                } else {
                    let first = match graphemes.binary_search(&from) {
                        Ok(index) => index,
                        Err(_) => {
                            graphemes.clear();
                            graphemes.extend(
                                GraphemeClusterSegmenter::new()
                                    .segment_str(&self.text[from..stop])
                                    .map(|i| i + from),
                            );
                            0
                        }
                    };
                    let cuts = &graphemes[first..];
                    let fit = cuts.partition_point(|&c| fits(c)).saturating_sub(1);
                    cuts[fit.max(1).min(cuts.len() - 1)]
                };
                let mut line = self.shape(from..end);
                line.width = self.shape(self.trimmed(from..end)).width;
                lines.push(Rc::new(line));
                from = end;
                if last || from >= stop {
                    truncated |= last;
                    break;
                }
            }
            if stop >= self.text.len() || lines.len() >= limit {
                truncated |= stop < self.text.len();
                break;
            }
            start = stop + 1;
        }
        Block { lines, source: None, truncated, ascent, descent }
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
    let mut starts: Vec<_> = layout.runs.iter().flat_map(|r| r.glyphs.iter()).map(|g| g.index).collect();
    starts.sort_unstable();
    changes.iter().map(|(end, _)| *end).filter(|end| starts.binary_search(end).is_err()).collect()
}

fn settle(places: &[usize], near: impl Fn(usize) -> bool, holds: impl Fn(usize) -> bool) -> usize {
    let mut count = places.partition_point(|&place| near(place));
    while count < places.len() && holds(places[count]) {
        count += 1;
    }
    while count > 0 && !holds(places[count - 1]) {
        count -= 1;
    }
    count
}

fn reach(advances: &[(usize, f32)], index: usize) -> f32 {
    let at = advances.partition_point(|(i, _)| *i < index);
    advances.get(at).or(advances.last()).map_or(0., |(_, x)| *x)
}

impl Line {
    fn advances(&self) -> Vec<(usize, f32)> {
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
        let mut x = 0.;
        for (_, advance) in &mut advances {
            x += std::mem::replace(advance, x);
        }
        advances.push((self.range.end, x));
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
        let last = self.segments.last().and_then(|s| Some((s, s.cells()?)));
        last.map_or(self.range.end, |(s, cells)| s.start + direction::nearest(cells, x - s.x))
    }

    fn runs(&self) -> &[Stretch] {
        self.runs.get_or_init(|| {
            if self.segments.iter().all(|s| s.bidi.is_none()) {
                let (left, right) = (self.x(self.range.start), self.x(self.range.end));
                return vec![Stretch { range: self.range.clone(), left, right, rtl: false }];
            }
            let mut stretches = vec![];
            let mut start = self.range.start;
            for (i, s) in self.segments.iter().enumerate() {
                let end = if s.len > 0 { s.start + s.len } else { self.segments.get(i + 1).map_or(self.range.end, |next| next.start) };
                match s.cells() {
                    Some(cells) => stretches.extend(joined(cells).map(|run| run.shifted(s.start, s.x))),
                    None => stretches.push(Stretch { range: start..end.max(start), left: s.x, right: s.x + s.width, rtl: false }),
                }
                start = end;
            }
            let mut runs: Vec<Stretch> = joined(&stretches).collect();
            runs.sort_by(|a, b| a.left.total_cmp(&b.left).then(a.right.total_cmp(&b.right)));
            runs
        })
    }
}

impl Segment {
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
        Some(bidi.cells.get_or_init(measured))
    }

    fn spans(&self, range: Range<usize>) -> Vec<(f32, f32)> {
        if let Some(cells) = self.cells() {
            return direction::spans(cells, range);
        }
        let end = if range.end >= self.len.max(1) { self.width } else { self.offset(range.end) };
        let start = self.offset(range.start);
        vec![(start.min(end), start.max(end))]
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
                let decorated = style.background.a > 0. || style.underline || style.strike;
                let spans = if decorated { s.spans(from..*end) } else { vec![] };
                from = *end;
                for (a, b) in spans {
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
                }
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

#[cfg(test)]
mod fitting_paragraph_tests {
    use super::*;
    use std::ffi::CStr;

    fn measure(text: &CStr, width: f32, limit: u32, mode: u32, indent: f32) -> Rc<Block> {
        let system = gpui::TextSystem::new(Arc::new(gpui::NoopTextSystem));
        install(Rc::new(WindowTextSystem::new(Arc::new(system))));
        loom_text_begin();
        loom_text_span(text.into(), c"test".into(), 16., 400., 0, 0xff, 0, 0.);
        let id = loom_text_end(width, limit, mode, indent);
        let result = block(id).unwrap();
        loom_text_free(id);
        result
    }

    #[test]
    fn fitting_paragraph_keeps_geometry_at_the_width_limit() {
        let text = c"Résumé 👋";
        let plain = measure(text, 200., 0, 0, 0.);
        let expected = &plain.lines[0];
        for mode in 0..4 {
            let fitted = measure(text, expected.width + 10., 1, mode, 10.);
            assert!(!fitted.truncated);
            assert_eq!(fitted.lines.len(), 1);
            let line = &fitted.lines[0];
            assert_eq!(line.range, expected.range);
            assert_eq!(line.width, expected.width);
            for byte in 0..=text.to_bytes().len() {
                assert_eq!(line.x(byte), expected.x(byte));
            }
        }
    }

    #[test]
    fn fitting_paragraph_keeps_trailing_bytes_out_of_its_width() {
        let plain = measure(c"د👋", 200., 0, 0, 0.);
        let width = plain.lines[0].width;
        let block = measure(c"د👋  \nA", width + 5., 0, 0, 5.);
        assert_eq!(block.lines.len(), 2);
        assert!(!block.truncated);
        assert_eq!(block.lines[0].range, 0..8);
        assert_eq!(block.lines[0].width, width);
        assert_eq!(block.lines[1].range, 9..10);
    }

    #[test]
    fn zero_width_wraps_at_graphemes_and_limit_preserves_hard_breaks() {
        let wrapped = measure(c"e\u{301}🦀ж", 0., 0, 3, 0.);
        assert_eq!(wrapped.lines.iter().map(|l| l.range.clone()).collect::<Vec<_>>(), [0..3, 3..7, 7..9]);
        let clipped = measure(c"a\nb", 200., 1, 3, 0.);
        let elided = measure(c"a\nb", 200., 1, 0, 0.);
        assert!(clipped.truncated && elided.truncated);
        assert_eq!(clipped.lines[0].range, 0..1);
        assert_eq!(elided.lines[0].range, 0..2);
        assert!(elided.lines[0].width > clipped.lines[0].width);
    }

    #[test]
    fn forced_wraps_follow_graphemes_across_words_and_paragraphs() {
        let width = measure(c"ab", 200., 0, 3, 0.).lines[0].width;
        let text = c"abcdef e\u{301}e\u{301}e\u{301}\nabcd";
        let block = measure(text, width, 0, 3, 0.);
        let ranges: Vec<_> = block.lines.iter().map(|line| line.range.clone()).collect();
        assert_eq!(
            ranges,
            [0..2, 2..4, 4..7, 7..10, 10..13, 13..16, 17..19, 19..21]
        );
        assert!(!block.truncated);
    }

    fn ellipsis_ink(before: &CStr, after: &CStr, mode: u32) -> Hsla {
        let system = gpui::TextSystem::new(Arc::new(gpui::NoopTextSystem));
        install(Rc::new(WindowTextSystem::new(Arc::new(system))));
        loom_text_begin();
        loom_text_span(before.into(), c"test".into(), 10., 400., 0, 0xff0000ff, 0, 0.);
        loom_text_attachment(c"⭐".into(), 10., 20.);
        loom_text_span(after.into(), c"test".into(), 10., 400., 0, 0x00ff00ff, 0, 0.);
        let id = loom_text_end(40., 1, mode, 0.);
        let block = block(id).unwrap();
        loom_text_free(id);
        let mut segments = block.lines[0].segments.iter();
        let ellipsis = segments.find(|s| s.len == 0 && s.layout.is_some()).unwrap();
        ellipsis.styles[0].1.color
    }

    #[test]
    fn truncation_fits_the_ellipsis_at_the_cut() {
        let system = gpui::TextSystem::new(Arc::new(gpui::NoopTextSystem));
        install(Rc::new(WindowTextSystem::new(Arc::new(system))));
        for (before, middle, after) in [(c"aa", c"BBBBB", c"cc"), (c"אב", c"גדהוז", c"חט")] {
            for (mode, max, expected) in [(0, 20., 12.), (0, 38., 30.), (1, 30., 24.), (2, 30., 18.)] {
                loom_text_begin();
                for (text, size) in [(before, 10.), (middle, 30.), (after, 10.)] {
                    loom_text_span(text.into(), c"test".into(), size, 400., 0, 0xff, 0, 0.);
                }
                let id = loom_text_end(max, 1, mode, 0.);
                let result = block(id).unwrap();
                loom_text_free(id);
                let line = &result.lines[0];
                assert!(result.truncated);
                assert_eq!(line.width, expected, "mode {mode}, max {max}");
                assert!(line.segments.iter().any(|s| s.len == 0 && s.layout.is_some()));
            }
        }
    }

    #[test]
    fn a_smaller_ellipsis_can_fit_after_an_attachment() {
        let system = gpui::TextSystem::new(Arc::new(gpui::NoopTextSystem));
        install(Rc::new(WindowTextSystem::new(Arc::new(system))));
        for before in [c"A", c"א"] {
            loom_text_begin();
            loom_text_span(before.into(), c"test".into(), 30., 400., 0, 0xff, 0, 0.);
            loom_text_attachment(c"⭐".into(), 30., 1.);
            loom_text_span(c"abc".into(), c"test".into(), 10., 400., 0, 0xff, 0, 0.);
            let id = loom_text_end(25., 1, 0, 0.);
            let result = block(id).unwrap();
            loom_text_free(id);
            let line = &result.lines[0];
            assert_eq!(line.width, 25.);
            assert_eq!(line.segments.last().unwrap().start, before.to_bytes().len() + "⭐".len());
        }
    }

    #[test]
    fn an_ellipsis_cut_at_an_attachment_takes_the_ink_of_the_nearest_text() {
        let inks = (ellipsis_ink(c"aaaa", c"bbbb", 0), ellipsis_ink(c"", c"bbbbbbbb", 2));
        assert_eq!(inks, (rgba(0xff0000ff).into(), rgba(0x00ff00ff).into()));
    }
}

#[ffi_export]
pub fn loom_text_begin() {
    STATE.with_borrow_mut(|s| {
        s.text.clear();
        s.spans.clear();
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
    let mut face: Font = font(SharedString::from(family.to_str().to_owned()));
    face.weight = FontWeight(finite(weight).clamp(100., 900.));
    if flags & 1 != 0 {
        face.style = FontStyle::Italic;
    }
    if flags & 8 != 0 {
        face.features = FontFeatures::new("tnum".parse().map(|tag| (tag, 1)));
    }
    push(
        text.to_str(),
        Style {
            font: face,
            size: finite(size).clamp(1., 400.),
            color: rgba(color).into(),
            background: rgba(background).into(),
            underline: flags & 2 != 0,
            strike: flags & 4 != 0,
            kern: finite(kern),
            attachment: None,
        },
    );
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
pub fn loom_text_end(max: f32, limit: u32, truncation: u32, indent: f32) -> u32 {
    STATE.with_borrow_mut(|s| {
        let Some(system) = s.system.clone() else { return 0 };
        if s.spans.is_empty() {
            return 0;
        }
        let max = if max.is_finite() { max.max(0.) } else { f32::MAX };
        let limit = if limit == 0 { usize::MAX } else { limit as usize };
        let indent = finite(indent);
        let shaper = Shaper { system: &system, text: &s.text, spans: &s.spans };
        let known = s.blocks.values().max_by_key(|b| shaper.settled(b, max, indent));
        let mut block = shaper.block(max, limit, truncation, indent, known.map(|b| &**b));
        if block.lines.len() > 2 {
            block.source = Some(Source { text: std::mem::take(&mut s.text), spans: std::mem::take(&mut s.spans), max, indent });
        }
        s.next = s.next.wrapping_add(1).max(1);
        s.blocks.insert(s.next, Rc::new(block));
        s.next
    })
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
pub fn loom_text_lines(id: u32) -> u32 {
    read(id, |b| b.lines.len() as u32)
}

#[ffi_export]
pub fn loom_text_truncated(id: u32) -> bool {
    read(id, |b| b.truncated)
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
pub fn loom_text_line_start(id: u32, line: u32) -> u32 {
    read_line(id, line, |l| l.range.start as u32)
}

#[ffi_export]
pub fn loom_text_line_end(id: u32, line: u32) -> u32 {
    read_line(id, line, |l| l.range.end as u32)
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

    fn shown(block: &Block) -> Vec<(Range<usize>, f32, Vec<(usize, usize, f32, f32, Vec<(usize, f32)>)>)> {
        let styles = |s: &Segment| s.styles.iter().map(|(end, style)| (*end, style.font.weight.0)).collect();
        let segments = |l: &Line| l.segments.iter().map(|s| (s.start, s.len, s.x, s.width, styles(s))).collect();
        block.lines.iter().map(|l| (l.range.clone(), l.width, segments(l))).collect()
    }

    #[test]
    fn a_text_that_changes_is_laid_out_like_a_new_one() {
        let system = system();
        let latin = ["one", "streaming", "(12:45)", "layout,", "a-b", "\u{ab}quoted\u{bb}", "👩‍👩‍👧", "supercalifragilisticexpialidocious", "end.\n", "\n"];
        let mixed = ["one", "שלום", "streaming", "مرحبا", "(12:45)", "layout,", "ירושלים", "a-b", "end.\n"];
        for (words, step) in [(&latin[..], 7), (&mixed[..], 5), (&latin[..], 1)] {
            let mut texts = vec![String::new()];
            for i in 0..160 {
                let word = words[(i * step + i / 7) % words.len()];
                texts.push(format!("{}{word}{}", texts[i], if i % 9 == 4 { "" } else { " " }));
            }
            texts.push(format!("{} שלום", texts[160]));
            texts.push(texts[160].replacen("streaming", "changed", 9));
            texts.push(texts[90].clone());
            let mut changes: Vec<_> = texts[1..].iter().map(|text| (text, 0, 0., 0.)).collect();
            changes.extend([(&texts[90], 1, 0., 0.), (&texts[91], 1, 40., 0.), (&texts[92], 1, 40., 60.)]);
            for (max, limit, indent) in [(140., usize::MAX, 0.), (320., usize::MAX, 24.), (200., 6, 0.)] {
                let (mut known, mut settled) = (None::<Block>, 0);
                for &(text, bold, deeper, wider) in &changes {
                    let (max, indent) = (max + wider, indent + deeper);
                    let mut spans = vec![];
                    let mut from = 0;
                    for (i, end) in text.match_indices(' ').map(|(i, _)| i + 1).chain([text.len()]).enumerate() {
                        if end > from && (i % 11 == 10 || end == text.len()) {
                            spans.push(Span { range: from..end, style: style(if spans.len() % 2 == bold { 400. } else { 700. }, 0.) });
                            from = end;
                        }
                    }
                    let shaper = Shaper { system: &system, text, spans: &spans };
                    let mut block = shaper.block(max, limit, 0, indent, known.as_ref());
                    let fresh = shaper.block(max, limit, 0, indent, None);
                    assert_eq!(shown(&block), shown(&fresh), "width {max} text {text:?}");
                    assert_eq!(block.truncated, fresh.truncated);
                    settled += known.as_ref().map_or(0, |b| shaper.settled(b, max, indent));
                    block.source = Some(Source { text: text.clone(), spans, max, indent });
                    known = Some(block);
                }
                assert!(settled > 160, "{settled}");
            }
        }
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
    fn mixed_direction_lines_break_at_the_last_word_that_fits() {
        let system = system();
        let words = ["one", "שלום", "streaming", "مرحبا", "(12:45)", "layout,", "ירושלים", "a-b"];
        let text: Vec<_> = (0..60).map(|i| words[(i * 5 + i / 7) % words.len()]).collect();
        let text = text.join(" ");
        let half = text.find("layout").unwrap_or_default();
        let spans = [Span { range: 0..half, style: style(400., 0.) }, Span { range: half..text.len(), style: style(700., 0.5) }];
        let shaper = Shaper { system: &system, text: &text, spans: &spans };
        let breaks: Vec<usize> = LineSegmenter::new_for_non_complex_scripts(Default::default()).segment_str(&text).collect();
        for max in [90., 140., 260., 700., 1e5] {
            let mut from = 0;
            for line in &shaper.block(max, usize::MAX, 0, 0., None).lines {
                let fits = |end: usize| shaper.shape(shaper.trimmed(from..end)).width <= max + 0.01;
                let end = breaks.iter().copied().filter(|&b| b > from).take_while(|&b| fits(b)).last();
                assert_eq!(Some(line.range.clone()), end.map(|end| from..end), "width {max}");
                from = line.range.end;
            }
            assert_eq!(from, text.len());
        }
    }

    #[test]
    fn truncating_an_empty_suffix_uses_the_final_style() {
        let system = system();
        let spans = [Span { range: 0..1, style: style(400., 0.) }];
        let shaper = Shaper { system: &system, text: "a", spans: &spans };
        let line = shaper.truncate(1..1, 100., 1);
        assert_eq!(line.width, shaper.ellipsis(0., 0).width);
    }

    #[test]
    fn mixed_direction_lines_are_cut_at_the_last_grapheme_that_fits() {
        let system = system();
        let texts = ["שלום, one ירושלים (12:45) מרחבא 👩‍👩‍👧 streaming", "one مرحبا بالعالم a-b שָׁלוֹם 24 لا إله layout", "  مرحبا  "];
        for text in texts {
            let half = text.char_indices().nth(6).map_or(0, |(i, _)| i);
            let spans = [Span { range: 0..half, style: style(400., 0.) }, Span { range: half..text.len(), style: style(700., 0.5) }];
            let shaper = Shaper { system: &system, text, spans: &spans };
            let cuts: Vec<usize> = GraphemeClusterSegmenter::new().segment_str(text).collect();
            let width = |range: Range<usize>| if range.is_empty() { 0. } else { shaper.shape(range).width };
            for (max, mode) in (0..80).flat_map(|i| [0, 1, 2].map(|mode| (i as f32 * 4.3, mode))) {
                let block = shaper.block(max, 1, mode, 0., None);
                if !block.truncated {
                    continue;
                }
                let segments = &block.lines[0].segments;
                let dots = segments.iter().position(|s| s.len == 0).unwrap();
                assert_eq!(segments[dots].width, shaper.ellipsis(0., segments[dots].start).width);
                let available = |dots: f32| {
                    let room = (max - dots).max(0.);
                    if mode == 1 { room / 2. } else { room }
                };
                let room = available(segments[dots].width);
                let left: usize = segments[..dots].iter().map(|s| s.len).sum();
                if mode != 2 {
                    let at = cuts.iter().rposition(|&c| shaper.trimmed(0..c).len() == left).unwrap();
                    let first = cuts.iter().position(|&c| shaper.trimmed(0..c).len() == left).unwrap();
                    assert!(cuts[first] == 0 || width(0..cuts[first]) <= room, "head {max} {mode} {text}");
                    let next = cuts[at + 1];
                    assert!(width(0..next) > available(shaper.ellipsis(0., next).width), "head {max} {mode} {text}");
                }
                if mode != 0 {
                    let right = segments.get(dots + 1).map_or(text.len(), |s| s.start);
                    let at = cuts.iter().position(|&c| c == right).unwrap();
                    assert!(width(right..text.len()) <= room, "tail {max} {mode} {text}");
                    assert!(width(cuts[at - 1]..text.len()) > room, "tail {max} {mode} {text}");
                }
            }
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
        let block = shaper.block(extent(&system, "ירושלים") + 4., usize::MAX, 0, 0., None);
        assert!(block.lines.len() > 3);
        for line in &block.lines {
            let shown = shaper.trimmed(line.range.clone());
            let places: Vec<f32> = graphemes(&text[shown.clone()]).iter().map(|i| line.x(shown.start + i)).collect();
            let letters = &places[..places.len() - 1];
            assert!(letters.windows(2).all(|pair| pair[1] < pair[0]), "{letters:?}");
            assert_eq!(line.index(line.x(shown.start) - 0.1), shown.start);
            assert_eq!(line.runs().iter().map(|run| run.range.len()).sum::<usize>(), line.range.len());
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
    fn cut_right_to_left_lines_list_every_byte_once() {
        let system = system();
        let text = "שלום one עולם (12:45) ירושלים";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper { system: &system, text, spans: &spans };
        for (max, mode) in (1..12).flat_map(|i| [0, 1, 2].map(|mode| (i as f32 * 14., mode))) {
            let block = shaper.block(max, 1, mode, 0., None);
            let mut ranges: Vec<_> = block.lines[0].runs().iter().map(|run| run.range.clone()).collect();
            ranges.sort_by_key(|range| (range.start, range.end));
            let ends: Vec<usize> = [0].into_iter().chain(ranges.iter().map(|range| range.end)).collect();
            assert!(ranges.iter().zip(&ends).all(|(range, end)| range.start == *end), "{max} {mode} {ranges:?}");
            assert_eq!(ends.last(), Some(&text.len()), "{max} {mode}");
        }
    }

    #[test]
    fn runs_are_read_through_the_c_interface() {
        install(system());
        loom_text_begin();
        loom_text_span(c"abcשלום".into(), c".SystemUIFont".into(), 13., 400., 0, 0xff, 0, 0.);
        let id = loom_text_end(f32::MAX, 1, 3, 0.);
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
                let id = loom_text_end(80., 1, 0, 0.);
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
