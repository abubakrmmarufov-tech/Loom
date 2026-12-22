use super::{media, text};
use gpui::{
    Background, BorderStyle, Bounds, BoxShadow, ContentMask, Corners, CursorStyle, Edges, FillOptions,
    FillRule, Hsla, LineCap, LineJoin, Path, PathBuilder, PathStyle, Pixels, StrokeOptions, Window,
    linear_color_stop, linear_gradient, point, px, quad, rgba, size,
};
use safer_ffi::prelude::*;
use std::{
    cell::RefCell,
    hash::{DefaultHasher, Hash, Hasher},
    mem::take,
    rc::Rc,
};
use text::finite;

const MAX_ITEMS: usize = 200_000;

#[derive(Clone, PartialEq)]
enum Fill {
    Solid(Hsla),
    Gradient(f32, Vec<(f32, Hsla)>),
}

#[derive(Clone, Copy)]
enum Step {
    Move(f32, f32),
    Line(f32, f32),
    Cubic([f32; 6]),
    Close,
}

#[derive(PartialEq)]
enum Shape {
    Quad(Bounds<Pixels>, Corners<Pixels>, Fill, Edges<Pixels>, Hsla),
    Shadow(Bounds<Pixels>, Corners<Pixels>, BoxShadow),
    Path(Outline, Fill),
    Text(u32, u32, f32, f32, f32, f32, Option<Hsla>),
    Image(media::Draw),
}

struct Outline {
    path: Path,
    key: u64,
}

impl PartialEq for Outline {
    fn eq(&self, other: &Self) -> bool {
        self.key == other.key
    }
}

#[derive(PartialEq)]
struct Item {
    clip: Bounds<Pixels>,
    shape: Shape,
}

#[derive(Default)]
struct Stage {
    items: Vec<Item>,
    clips: Vec<Bounds<Pixels>>,
    stops: Vec<(f32, Hsla)>,
    angle: f32,
    steps: Vec<Step>,
    dash: Vec<Pixels>,
    cursor: u32,
}

#[derive(Clone, Default, PartialEq)]
pub struct Scene {
    items: Rc<Vec<Item>>,
    cursor: u32,
}

thread_local! {
    static STAGE: RefCell<Stage> = RefCell::default();
}

pub fn begin(viewport: Bounds<Pixels>) {
    STAGE.with_borrow_mut(|s| *s = Stage { clips: vec![viewport], ..Default::default() });
}

pub fn end() -> Scene {
    STAGE.with_borrow_mut(|s| Scene { items: Rc::new(take(&mut s.items)), cursor: s.cursor })
}

pub fn reset() {
    STAGE.with_borrow_mut(|s| *s = Stage::default());
}

impl Scene {
    pub fn len(&self) -> u32 {
        self.items.len() as u32
    }
}

pub fn rect(x: f32, y: f32, w: f32, h: f32) -> Bounds<Pixels> {
    Bounds::new(point(px(finite(x)), px(finite(y))), size(px(finite(w).max(0.)), px(finite(h).max(0.))))
}

pub fn corners(a: f32, b: f32, c: f32, d: f32) -> Corners<Pixels> {
    let r = |v| px(finite(v).max(0.));
    Corners { top_left: r(a), top_right: r(b), bottom_right: r(c), bottom_left: r(d) }
}

impl Stage {
    fn push(&mut self, bounds: Option<Bounds<Pixels>>, shape: Shape) {
        let Some(&clip) = self.clips.last() else { return };
        if self.items.len() >= MAX_ITEMS || clip.is_empty() || bounds.is_some_and(|b| !b.intersects(&clip)) {
            return;
        }
        self.items.push(Item { clip, shape });
    }

    fn fill(&mut self, color: u32) -> Fill {
        let stops = take(&mut self.stops);
        match stops.len() {
            0 => Fill::Solid(rgba(color).into()),
            1 => Fill::Solid(stops[0].1),
            _ => Fill::Gradient(self.angle, stops),
        }
    }
}

fn two(angle: f32, a: (f32, Hsla), b: (f32, Hsla)) -> Background {
    linear_gradient(angle, linear_color_stop(a.1, a.0), linear_color_stop(b.1, b.0))
}

impl Fill {
    fn first(&self) -> Background {
        match self {
            Fill::Solid(color) => (*color).into(),
            Fill::Gradient(angle, stops) => two(*angle, stops[0], stops[stops.len() - 1]),
        }
    }
}

fn strip(bounds: Bounds<Pixels>, angle: f32, from: f32, to: f32) -> Option<Bounds<Pixels>> {
    let (from, to) = (from.clamp(0., 1.), to.clamp(0., 1.));
    let (o, s) = (bounds.origin, bounds.size);
    let vertical = |a: f32, b: f32| Bounds::new(point(o.x, o.y + s.height * a), size(s.width, s.height * (b - a)));
    let across = |a: f32, b: f32| Bounds::new(point(o.x + s.width * a, o.y), size(s.width * (b - a), s.height));
    match angle.rem_euclid(360.).round() as i32 % 360 {
        0 => Some(vertical(1. - to, 1. - from)),
        90 => Some(across(from, to)),
        180 => Some(vertical(from, to)),
        270 => Some(across(1. - to, 1. - from)),
        _ => None,
    }
}

impl Item {
    fn covers(&self, background: &Item) -> bool {
        let Shape::Quad(base, _, Fill::Solid(_), _, _) = &background.shape else { return false };
        let Shape::Quad(bounds, radii, Fill::Solid(color), edges, _) = &self.shape else { return false };
        color.a == 1. && self.clip == background.clip && bounds == base
            && *radii == Corners::default() && *edges == Edges::default()
    }
}

impl Scene {
    pub fn paint(&self, window: &mut Window) {
        window.set_window_cursor_style(match self.cursor {
            1 => CursorStyle::PointingHand,
            2 => CursorStyle::IBeam,
            3 => CursorStyle::ResizeLeftRight,
            4 => CursorStyle::ResizeUpDown,
            _ => CursorStyle::Arrow,
        });
        let items = match self.items.as_slice() {
            [background, next, ..] if next.covers(background) => &self.items[1..],
            items => items,
        };
        for item in items {
            window.with_content_mask(Some(ContentMask { bounds: item.clip }), |window| item.shape.paint(window));
        }
    }
}

impl Shape {
    fn paint(&self, window: &mut Window) {
        match self {
            Shape::Quad(bounds, radii, fill, edges, border) => {
                let bounds = &keep_thin(*bounds, window.scale_factor());
                let radii = radii.clamp_radii_for_quad_size(bounds.size);
                let paint = |window: &mut Window, background: Background| {
                    window.paint_quad(quad(*bounds, radii, background, *edges, *border, BorderStyle::Solid));
                };
                if let Fill::Gradient(angle, stops) = fill
                    && stops.len() > 2
                    && strip(*bounds, *angle, 0., 1.).is_some()
                {
                    let last = stops.len() - 2;
                    for (i, pair) in stops.windows(2).enumerate() {
                        let from = if i == 0 { 0. } else { pair[0].0 };
                        let to = if i == last { 1. } else { pair[1].0 };
                        let Some(mask) = strip(*bounds, *angle, from, to) else { continue };
                        window.with_content_mask(Some(ContentMask { bounds: mask }), |window| {
                            paint(window, two(*angle, pair[0], pair[1]));
                        });
                    }
                } else {
                    paint(window, fill.first());
                }
            }
            Shape::Shadow(bounds, radii, shadow) => {
                let radii = radii.clamp_radii_for_quad_size(bounds.size);
                if shadow.inset {
                    window.paint_inset_shadows(*bounds, radii, std::slice::from_ref(shadow));
                } else {
                    window.paint_drop_shadows(*bounds, radii, std::slice::from_ref(shadow));
                }
            }
            Shape::Path(outline, fill) => window.paint_path(outline.path.clone(), fill.first()),
            Shape::Text(id, line, x, baseline, scale, opacity, ink) => {
                if let Some(block) = text::block(*id) {
                    block.paint(*line as usize, *x, *baseline, *scale, *opacity, *ink, window);
                }
            }
            Shape::Image(draw) => draw.paint(window),
        }
    }
}

fn snapped(edge: Pixels, scale: f32) -> f32 {
    let edge = f32::from(edge) * scale;
    (edge.abs() - 0.5).ceil().copysign(edge)
}

fn keep_thin(bounds: Bounds<Pixels>, scale: f32) -> Bounds<Pixels> {
    let axis = |start: Pixels, length: Pixels| {
        let thin = (0.49..1.).contains(&(f32::from(length) * scale));
        if !thin || snapped(start, scale) != snapped(start + length, scale) {
            return (start, length);
        }
        (px((f32::from(start) * scale).floor() / scale), px(1. / scale))
    };
    let (x, width) = axis(bounds.origin.x, bounds.size.width);
    let (y, height) = axis(bounds.origin.y, bounds.size.height);
    Bounds::new(point(x, y), size(width, height))
}

fn stage<T>(f: impl FnOnce(&mut Stage) -> T) -> T {
    STAGE.with_borrow_mut(f)
}

pub fn image(draw: media::Draw) {
    stage(|s| s.push(Some(draw.bounds), Shape::Image(draw)));
}

#[ffi_export]
pub fn loom_clip_push(x: f32, y: f32, w: f32, h: f32) {
    stage(|s| {
        let clip = rect(x, y, w, h);
        let clip = s.clips.last().map_or(clip, |c| c.intersect(&clip));
        s.clips.push(clip);
    });
}

#[ffi_export]
pub fn loom_clip_pop() {
    stage(|s| {
        if s.clips.len() > 1 {
            s.clips.pop();
        }
    });
}

#[ffi_export]
pub fn loom_gradient(angle: f32) {
    stage(|s| {
        s.angle = finite(angle);
        s.stops.clear();
    });
}

#[ffi_export]
pub fn loom_gradient_stop(at: f32, color: u32) {
    stage(|s| {
        if s.stops.len() < 256 {
            s.stops.push((finite(at), rgba(color).into()));
        }
    });
}

#[ffi_export]
pub fn loom_quad(x: f32, y: f32, w: f32, h: f32, a: f32, b: f32, c: f32, d: f32, color: u32, border: f32, border_color: u32) {
    stage(|s| {
        let bounds = rect(x, y, w, h);
        let fill = s.fill(color);
        let edges = Edges::all(px(finite(border).max(0.)));
        s.push(Some(bounds), Shape::Quad(bounds, corners(a, b, c, d), fill, edges, rgba(border_color).into()));
    });
}

#[ffi_export]
pub fn loom_shadow(x: f32, y: f32, w: f32, h: f32, radius: f32, dx: f32, dy: f32, blur: f32, spread: f32, inset: bool, color: u32) {
    let shadow = BoxShadow {
        color: rgba(color).into(),
        offset: point(px(finite(dx)), px(finite(dy))),
        blur_radius: px(finite(blur).max(0.)),
        spread_radius: px(finite(spread)),
        inset,
    };
    stage(|s| s.push(None, Shape::Shadow(rect(x, y, w, h), corners(radius, radius, radius, radius), shadow)));
}

#[ffi_export]
pub fn loom_path_begin() {
    stage(|s| {
        s.steps.clear();
        s.dash.clear();
    });
}

fn step(step: Step) {
    stage(|s| {
        if s.steps.len() < 1 << 20 {
            s.steps.push(step);
        }
    });
}

#[ffi_export]
pub fn loom_path_move(x: f32, y: f32) {
    step(Step::Move(finite(x), finite(y)));
}

#[ffi_export]
pub fn loom_path_line(x: f32, y: f32) {
    step(Step::Line(finite(x), finite(y)));
}

#[ffi_export]
pub fn loom_path_cubic(ax: f32, ay: f32, bx: f32, by: f32, x: f32, y: f32) {
    step(Step::Cubic([ax, ay, bx, by, x, y].map(finite)));
}

#[ffi_export]
pub fn loom_path_close() {
    step(Step::Close);
}

#[ffi_export]
pub fn loom_path_dash(length: f32) {
    stage(|s| {
        if s.dash.len() < 32 {
            s.dash.push(px(finite(length).max(0.01)));
        }
    });
}

fn build(s: &Stage, mut path: PathBuilder, style: impl Hash) -> Option<Outline> {
    let mut key = DefaultHasher::new();
    style.hash(&mut key);
    for step in &s.steps {
        let (kind, values) = match *step {
            Step::Move(x, y) => (0u8, [x, y, 0., 0., 0., 0.]),
            Step::Line(x, y) => (1, [x, y, 0., 0., 0., 0.]),
            Step::Cubic(values) => (2, values),
            Step::Close => (3, [0.; 6]),
        };
        (kind, values.map(f32::to_bits)).hash(&mut key);
    }
    let at = |x: f32, y: f32| point(px(x), px(y));
    let mut open = false;
    for step in &s.steps {
        match *step {
            Step::Move(x, y) => {
                path.move_to(at(x, y));
                open = true;
            }
            _ if !open => return None,
            Step::Line(x, y) => path.line_to(at(x, y)),
            Step::Cubic([ax, ay, bx, by, x, y]) => path.cubic_bezier_to(at(x, y), at(ax, ay), at(bx, by)),
            Step::Close => path.close(),
        }
    }
    let path = open.then(|| path.build().ok()).flatten()?;
    Some(Outline { path, key: key.finish() })
}

#[ffi_export]
pub fn loom_path_fill(color: u32, even_odd: bool) {
    stage(|s| {
        let fill_rule = if even_odd { FillRule::EvenOdd } else { FillRule::NonZero };
        let path = build(s, PathBuilder::fill().with_style(PathStyle::Fill(FillOptions { fill_rule })), even_odd);
        let fill = s.fill(color);
        if let Some(path) = path {
            s.push(None, Shape::Path(path, fill));
        }
    });
}

#[ffi_export]
pub fn loom_path_stroke(color: u32, width: f32, cap: u32, join: u32) {
    stage(|s| {
        let options = StrokeOptions {
            line_width: finite(width).max(0.),
            line_cap: [LineCap::Butt, LineCap::Round, LineCap::Square][cap.min(2) as usize],
            line_join: [LineJoin::Miter, LineJoin::Round, LineJoin::Bevel][join.min(2) as usize],
            ..Default::default()
        };
        let mut builder = PathBuilder::stroke(px(options.line_width)).with_style(PathStyle::Stroke(options));
        if !s.dash.is_empty() {
            builder = builder.dash_array(&s.dash);
        }
        let dash: Vec<u32> = s.dash.iter().map(|d| f32::from(*d).to_bits()).collect();
        let style = (options.line_width.to_bits(), cap, join, dash);
        let path = if options.line_width > 0. { build(s, builder, style) } else { None };
        let fill = s.fill(color);
        if let Some(path) = path {
            s.push(None, Shape::Path(path, fill));
        }
    });
}

#[ffi_export]
pub fn loom_text_paint(id: u32, line: u32, x: f32, baseline: f32, scale: f32, opacity: f32, tinted: bool, color: u32) {
    let ink = tinted.then(|| rgba(color).into());
    stage(|s| s.push(None, Shape::Text(id, line, finite(x), finite(baseline), finite(scale), finite(opacity), ink)));
}

#[ffi_export]
pub fn loom_cursor(kind: u32) {
    stage(|s| s.cursor = kind);
}

#[cfg(test)]
mod tests {
    use super::*;

    const SCALES: [f32; 8] = [1., 1.1, 1.25, 4. / 3., 1.5, 1.75, 1.8, 2.];

    #[test]
    fn half_point_lines_cover_one_pixel() {
        for scale in SCALES {
            for step in 0..16_000 {
                let at = step as f32 * 0.25;
                let line = keep_thin(rect(at, at, 100., 0.5), scale);
                assert_eq!(snapped(line.bottom(), scale) - snapped(line.top(), scale), 1., "at {at}, scale {scale}");
                assert_eq!((line.left(), line.right()), (px(at), px(at + 100.)));
                assert!((f32::from(line.top()) - at).abs() * scale < 1.01, "moved from {at} at scale {scale}");
            }
        }
    }

    #[test]
    fn a_divider_stays_above_the_background_of_the_next_row() {
        for scale in SCALES {
            for row in 1..4_000 {
                let next = px(row as f32);
                let line = keep_thin(rect(0., row as f32 - 0.5, 100., 0.5), scale);
                assert!(snapped(line.top(), scale) < snapped(next, scale), "covered at {row}, scale {scale}");
            }
        }
    }

    #[test]
    fn an_angle_just_below_zero_splits_colors_like_zero() {
        let bounds = rect(10., 20., 100., 40.);
        for (from, to) in [(0., 0.5), (0.5, 1.)] {
            assert_eq!(
                strip(bounds, -4.2632564e-14, from, to),
                strip(bounds, 0., from, to)
            );
        }
    }

    #[test]
    fn other_rectangles_stay_where_they_are() {
        for (width, height) in [(100., 40.), (100., 0.), (100., 0.1), (0., 0.), (1., 1.)] {
            let bounds = rect(10.3, 20.7, width, height);
            assert_eq!(keep_thin(bounds, 1.25), bounds);
        }
    }
}
