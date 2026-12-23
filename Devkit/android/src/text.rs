use crate::stage::{rgba, stage};
use cosmic_text::*;
use safer_ffi::prelude::*;
use std::{cell::RefCell, collections::HashMap};

struct Line {
    glyphs: Vec<LayoutGlyph>,
    width: f32,
    offset: usize,
}
struct Block {
    lines: Vec<Line>,
    size: f32,
    truncated: bool,
}
struct Text {
    fonts: FontSystem,
    cache: SwashCache,
    spans: Vec<(String, Attrs<'static>)>,
    size: f32,
    blocks: HashMap<u32, Block>,
    next: u32,
    cjk_loaded: bool,
}
impl Text {
    fn new() -> Self {
        let mut db = fontdb::Database::new();
        for file in [
            "Roboto-Regular.ttf",
            "NotoSansSymbols-Regular-Subsetted.ttf",
            "NotoSansSymbols-Regular-Subsetted2.ttf",
        ] {
            if let Err(e) = db.load_font_file(format!("/system/fonts/{file}")) {
                log::warn!("{file}: {e}")
            }
        }
        db.set_sans_serif_family("Roboto");
        Self {
            fonts: FontSystem::new_with_locale_and_db("en-US".into(), db),
            cache: SwashCache::new(),
            spans: vec![],
            size: 1.,
            blocks: HashMap::new(),
            next: 0,
            cjk_loaded: false,
        }
    }
    fn ensure_cjk(&mut self, text: &str) {
        if self.cjk_loaded || !text.chars().any(|c| c >= '\u{2E80}') {
            return;
        }
        self.cjk_loaded = true;
        if let Err(e) = self
            .fonts
            .db_mut()
            .load_font_file("/system/fonts/NotoSansCJK-Regular.ttc")
        {
            log::warn!("NotoSansCJK-Regular.ttc: {e}");
        }
    }
    fn layout(&mut self, width: f32, limit: u32, truncation: u32) -> u32 {
        let mut buffer = Buffer::new_empty(Metrics::new(self.size, self.size * 1.2));
        buffer.set_size(width.is_finite().then_some(width.max(1.)), None);
        let mut offsets = vec![0];
        let mut length = 0;
        for (s, _) in &self.spans {
            offsets.extend(s.match_indices('\n').map(|(i, _)| length + i + 1));
            length += s.len();
        }
        buffer.set_rich_text(
            self.spans.iter().map(|(s, a)| (s.as_str(), a.clone())),
            &Attrs::new(),
            Shaping::Advanced,
            None,
        );
        buffer.shape_until_scroll(&mut self.fonts, false);
        let truncated = limit > 0 && buffer.layout_runs().count() > limit as usize;
        if truncated {
            let max = EllipsizeHeightLimit::Lines(limit as usize);
            buffer.set_ellipsize(match truncation {
                1 => Ellipsize::Start(max),
                2 => Ellipsize::Middle(max),
                _ => Ellipsize::End(max),
            });
            buffer.shape_until_scroll(&mut self.fonts, false);
        }
        let lines = buffer
            .layout_runs()
            .take(if limit == 0 {
                usize::MAX
            } else {
                limit as usize
            })
            .map(|run| Line {
                glyphs: run.glyphs.to_vec(),
                width: run.line_w,
                offset: offsets.get(run.line_i).copied().unwrap_or(0),
            })
            .collect();
        self.next += 1;
        self.blocks.insert(
            self.next,
            Block {
                lines,
                size: self.size,
                truncated,
            },
        );
        self.next
    }
}
thread_local! {static TEXT:RefCell<Text>=RefCell::new(Text::new());}

#[unsafe(no_mangle)]
pub extern "C" fn loom_text_begin() {
    TEXT.with_borrow_mut(|t| {
        t.spans.clear();
        t.size = 1.
    });
}
#[ffi_export]
pub fn loom_text_span(
    text: char_p::Ref<'_>,
    _family: char_p::Ref<'_>,
    size: f32,
    weight: f32,
    flags: u32,
    color: u32,
    _background: u32,
    kern: f32,
) {
    TEXT.with_borrow_mut(|t| {
        let raw = text.to_str();
        t.ensure_cjk(raw);
        t.size = t.size.max(size);
        let attrs = Attrs::new()
            .family(Family::SansSerif)
            .weight(Weight(weight as u16))
            .metadata(color as usize)
            .metrics(Metrics::new(size, size * 1.2))
            .letter_spacing(kern / size)
            .style(if flags & 1 != 0 {
                Style::Italic
            } else {
                Style::Normal
            });
        t.spans.push((raw.to_owned(), attrs));
    });
}
#[ffi_export]
pub fn loom_text_attachment(text: char_p::Ref<'_>, size: f32, width: f32) {
    loom_text_span(text, text, size, 400., 0, 0, 0, width - size);
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_end(width: f32, limit: u32, truncation: u32, _: f32) -> u32 {
    TEXT.with_borrow_mut(|t| t.layout(width, limit, truncation))
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_free(id: u32) {
    TEXT.with_borrow_mut(|t| {
        t.blocks.remove(&id);
    });
}
fn block<R>(id: u32, f: impl FnOnce(&Block) -> R) -> R {
    TEXT.with_borrow(|t| f(&t.blocks[&id]))
}
fn line<R>(id: u32, n: u32, f: impl FnOnce(&Line) -> R) -> R {
    block(id, |b| f(&b.lines[n as usize]))
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_text_lines(id: u32) -> u32 {
    block(id, |b| b.lines.len() as u32)
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_truncated(id: u32) -> bool {
    block(id, |b| b.truncated)
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_ascent(id: u32) -> f32 {
    block(id, |b| b.size * 0.95)
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_descent(id: u32) -> f32 {
    block(id, |b| b.size * 0.25)
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_line_width(id: u32, n: u32) -> f32 {
    line(id, n, |l| l.width)
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_line_start(id: u32, n: u32) -> u32 {
    line(id, n, |l| {
        (l.offset + l.glyphs.iter().map(|g| g.start).min().unwrap_or(0)) as u32
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_line_end(id: u32, n: u32) -> u32 {
    line(id, n, |l| {
        (l.offset + l.glyphs.iter().map(|g| g.end).max().unwrap_or(0)) as u32
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_x(id: u32, n: u32, byte: u32) -> f32 {
    line(id, n, |l| {
        l.glyphs
            .iter()
            .find(|g| l.offset + g.end > byte as usize)
            .map_or(l.width, |g| g.x)
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn loom_text_byte(id: u32, n: u32, x: f32) -> u32 {
    line(id, n, |l| {
        let index = l
            .glyphs
            .iter()
            .find(|g| x < g.x + g.w * 0.5)
            .map_or_else(|| l.glyphs.last().map_or(0, |g| g.end), |g| g.start);
        (l.offset + index) as u32
    })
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
pub fn loom_text_runs(id: u32, n: u32) -> u32 {
    TEXT.with_borrow(|t| u32::from(t.blocks.get(&id).is_some_and(|b| (n as usize) < b.lines.len())))
}

#[ffi_export]
pub fn loom_text_run(id: u32, n: u32, index: u32) -> LoomTextRun {
    if index >= loom_text_runs(id, n) {
        return LoomTextRun::default();
    }
    LoomTextRun {
        start: loom_text_line_start(id, n),
        end: loom_text_line_end(id, n),
        left: line(id, n, |l| l.glyphs.first().map_or(0., |g| g.x)),
        right: line(id, n, |l| l.width),
        rtl: false,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_text_paint(
    id: u32,
    n: u32,
    x: f32,
    baseline: f32,
    scale: f32,
    opacity: f32,
    tinted: bool,
    color: u32,
) {
    TEXT.with_borrow_mut(|t| {
        stage(|s| {
            for g in &t.blocks[&id].lines[n as usize].glyphs {
                let p = g.physical((x * s.scale, baseline * s.scale), s.scale * scale);
                let Some(img) = t.cache.get_image(&mut t.fonts, p.cache_key) else {
                    continue;
                };
                let b = img.placement;
                let mut ink = rgba(if tinted { color } else { g.metadata as u32 });
                ink[3] *= opacity;
                s.mask(
                    [
                        (p.x + b.left) as f32,
                        (p.y - b.top) as f32,
                        b.width as f32,
                        b.height as f32,
                    ],
                    ink,
                    &img.data,
                );
            }
        })
    });
}

#[test]
fn runs_are_available_only_for_a_live_line() {
    let id = u32::MAX;
    let line = Line { glyphs: vec![], width: 0., offset: 4 };
    let block = Block { lines: vec![line], size: 12., truncated: false };
    TEXT.with_borrow_mut(|t| t.blocks.insert(id, block));
    assert_eq!(loom_text_runs(id, 0), 1);
    assert_eq!(loom_text_run(id, 0, 0), LoomTextRun { start: 4, end: 4, ..Default::default() });
    assert_eq!(loom_text_run(id, 0, 1), LoomTextRun::default());
    assert_eq!(loom_text_runs(id, 1), 0);
    assert_eq!(loom_text_run(id, 1, 0), LoomTextRun::default());
    loom_text_free(id);
    assert_eq!(loom_text_runs(id, 0), 0);
    assert_eq!(loom_text_run(id, 0, 0), LoomTextRun::default());
}
