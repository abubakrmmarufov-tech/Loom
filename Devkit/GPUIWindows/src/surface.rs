use gpui::{
    Bounds, Context, IntoElement, ParentElement, PathBuilder, Pixels, Render, Size, Styled, Window,
    canvas, div, fill, linear_color_stop, linear_gradient, point, px, rgb,
};
use std::{cell::Cell, f32::consts::TAU};

pub const GRADIENT_DEGREES: f32 = 90.;
pub const RING_PHASES: [f32; 2] = [0.25, 0.75];
pub const RING_TRIM: f32 = 0.25;
pub const RING_RADIUS: f32 = 0.28;
const RING_WIDTH: f32 = 10.;

thread_local! {
    static LIVE: Cell<usize> = const { Cell::new(0) };
}

pub fn live() -> usize {
    LIVE.get()
}

pub struct Surface {
    draws: usize,
    drawn: Option<(Size<Pixels>, f32)>,
}

impl Surface {
    pub fn new() -> Self {
        LIVE.set(LIVE.get() + 1);
        Self {
            draws: 0,
            drawn: None,
        }
    }

    pub fn draws(&self) -> usize {
        self.draws
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        LIVE.set(LIVE.get() - 1);
    }
}

impl Render for Surface {
    fn render(&mut self, window: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        self.draws += 1;
        let (size, scale) = (window.viewport_size(), window.scale_factor());
        if self.drawn.replace((size, scale)) != Some((size, scale)) {
            println!(
                "surface {}x{} at scale {scale}",
                f32::from(size.width),
                f32::from(size.height)
            );
        }
        div()
            .size_full()
            .child(canvas(|_, _, _| {}, |bounds, _, window, _| paint(bounds, window)).size_full())
    }
}

fn paint(bounds: Bounds<Pixels>, window: &mut Window) {
    let stops = (
        linear_color_stop(rgb(0x2a6df4), 0.),
        linear_color_stop(rgb(0xf4a12a), 1.),
    );
    window.paint_quad(fill(
        bounds,
        linear_gradient(GRADIENT_DEGREES, stops.0, stops.1),
    ));
    let radius = bounds.size.width.min(bounds.size.height) * RING_RADIUS;
    if radius <= px(0.) {
        return;
    }
    let at = |turn: f32| {
        let (y, x) = (turn * TAU).sin_cos();
        bounds.center() + point(radius * x, radius * y)
    };
    for phase in RING_PHASES {
        let mut arc = PathBuilder::stroke(px(RING_WIDTH));
        arc.move_to(at(phase));
        arc.arc_to(
            point(radius, radius),
            px(0.),
            RING_TRIM > 0.5,
            true,
            at(phase + RING_TRIM),
        );
        if let Ok(path) = arc.build() {
            window.paint_path(path, rgb(0xffffff));
        }
    }
}
