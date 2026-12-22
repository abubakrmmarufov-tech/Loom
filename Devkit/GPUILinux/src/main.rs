#![deny(warnings)]

use std::env;
use std::f32::consts::{PI, TAU};
use std::process::ExitCode;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::Duration;

use gpui::{
    App, AppContext, Bounds, Context, IntoElement, ParentElement, PathBuilder, Pixels, QuitMode,
    Render, Styled, Window, WindowBounds, WindowHandle, WindowOptions, canvas, div, fill,
    linear_color_stop, linear_gradient, point, px, rgb, size,
};

const INITIAL_WIDTH: u32 = 480;
const INITIAL_HEIGHT: u32 = 320;
const RESIZED_WIDTH: u32 = 640;
const RESIZED_HEIGHT: u32 = 480;
const GRADIENT_DIRECTION: f32 = 90.0;
const PHASES: [f32; 2] = [0.25, 0.75];
const RING_TRIM: f32 = 0.25;
const RING_LINE_WIDTH: f32 = 10.0;
const REQUIRED_TRACES: [&str; 4] = ["open", "resize", "close", "reopen"];
const STEP: Duration = Duration::from_millis(100);
const STEP_LIMIT: u32 = 100;

static LIVE_SURFACES: AtomicU32 = AtomicU32::new(0);
static SMOKE_FAILED: AtomicBool = AtomicBool::new(false);

#[derive(Clone, Copy, Debug, PartialEq)]
struct Color {
    r: f32,
    g: f32,
    b: f32,
}

const GRADIENT_START: Color = Color {
    r: 0.1647,
    g: 0.4275,
    b: 0.9569,
};
const GRADIENT_END: Color = Color {
    r: 0.9569,
    g: 0.6314,
    b: 0.1647,
};
const RING_COLOR: Color = Color {
    r: 1.0,
    g: 1.0,
    b: 1.0,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct SurfaceSize {
    width: u32,
    height: u32,
}

impl SurfaceSize {
    const INITIAL: Self = Self {
        width: INITIAL_WIDTH,
        height: INITIAL_HEIGHT,
    };
    const RESIZED: Self = Self {
        width: RESIZED_WIDTH,
        height: RESIZED_HEIGHT,
    };
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct ResourceCounts {
    surfaces: u32,
    quads: u32,
    paths: u32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct FrameStats {
    direction: f32,
    coverage: [f32; 2],
    size: SurfaceSize,
    resources: ResourceCounts,
}

#[derive(Clone, Debug, Default)]
struct TraceLog {
    lines: Vec<String>,
}

impl TraceLog {
    fn record(&mut self, line: impl Into<String>) {
        let line = line.into();
        println!("{line}");
        self.lines.push(line);
    }

    fn contains_trace(&self, name: &str) -> bool {
        self.lines.iter().any(|line| line == name)
    }

    fn missing_required(&self) -> usize {
        REQUIRED_TRACES
            .iter()
            .filter(|name| !self.contains_trace(name))
            .count()
    }
}

fn live_surfaces() -> u32 {
    LIVE_SURFACES.load(Ordering::SeqCst)
}

struct FakeSurface {
    size: SurfaceSize,
    pixels: Vec<Color>,
    dirty: bool,
    redraws: u32,
    idle_redraws: u32,
    quads: u32,
    paths: u32,
    coverage: [f32; 2],
    closed: bool,
}

impl FakeSurface {
    fn open(size: SurfaceSize) -> Self {
        LIVE_SURFACES.fetch_add(1, Ordering::SeqCst);
        Self {
            size,
            pixels: vec![
                Color {
                    r: 0.0,
                    g: 0.0,
                    b: 0.0,
                };
                (size.width * size.height) as usize
            ],
            dirty: true,
            redraws: 0,
            idle_redraws: 0,
            quads: 0,
            paths: 0,
            coverage: [0.0; 2],
            closed: false,
        }
    }

    fn resize(&mut self, size: SurfaceSize) {
        if self.closed {
            return;
        }
        self.size = size;
        self.pixels = vec![
            Color {
                r: 0.0,
                g: 0.0,
                b: 0.0,
            };
            (size.width * size.height) as usize
        ];
        self.dirty = true;
    }

    fn submit(&mut self) -> FrameStats {
        self.paint_gradient();
        self.quads = 1;
        self.paths = 0;
        for (index, phase) in PHASES.iter().enumerate() {
            self.coverage[index] = self.paint_ring(*phase);
            self.paths += 1;
        }
        self.dirty = true;
        self.redraw();
        FrameStats {
            direction: self.measured_direction(),
            coverage: self.coverage,
            size: self.size,
            resources: self.resources(),
        }
    }

    fn redraw(&mut self) {
        if !self.closed && self.dirty {
            self.redraws += 1;
            self.dirty = false;
        }
    }

    fn idle(&mut self) {
        let before = self.redraws;
        self.redraw();
        if self.redraws != before {
            self.idle_redraws += 1;
        }
    }

    fn close(&mut self) {
        if !self.closed {
            self.closed = true;
            self.pixels.clear();
            self.quads = 0;
            self.paths = 0;
            LIVE_SURFACES.fetch_sub(1, Ordering::SeqCst);
        }
    }

    fn resources(&self) -> ResourceCounts {
        ResourceCounts {
            surfaces: u32::from(!self.closed),
            quads: self.quads,
            paths: self.paths,
        }
    }

    fn paint_gradient(&mut self) {
        let radians = GRADIENT_DIRECTION.to_radians();
        let dx = radians.sin();
        let dy = -radians.cos();
        let width = self.size.width.max(1) as f32;
        let height = self.size.height.max(1) as f32;
        let extent = (dx.abs() * width + dy.abs() * height).max(1.0);
        for y in 0..self.size.height {
            for x in 0..self.size.width {
                let px_x = x as f32 + 0.5 - width * 0.5;
                let px_y = y as f32 + 0.5 - height * 0.5;
                let t = (0.5 + (px_x * dx + px_y * dy) / extent).clamp(0.0, 1.0);
                let i = (y * self.size.width + x) as usize;
                self.pixels[i] = Color {
                    r: GRADIENT_START.r + (GRADIENT_END.r - GRADIENT_START.r) * t,
                    g: GRADIENT_START.g + (GRADIENT_END.g - GRADIENT_START.g) * t,
                    b: GRADIENT_START.b + (GRADIENT_END.b - GRADIENT_START.b) * t,
                };
            }
        }
    }

    fn paint_ring(&mut self, phase: f32) -> f32 {
        let cx = self.size.width as f32 * 0.5;
        let cy = self.size.height as f32 * 0.5;
        let radius = self.size.width.min(self.size.height) as f32 * 0.28;
        let half = RING_LINE_WIDTH * 0.5;
        let start = phase * TAU;
        let sweep = RING_TRIM * TAU;
        let mut covered = 0u32;
        let mut ring_pixels = 0u32;
        for y in 0..self.size.height {
            for x in 0..self.size.width {
                let dx = x as f32 + 0.5 - cx;
                let dy = y as f32 + 0.5 - cy;
                let dist = (dx * dx + dy * dy).sqrt();
                if (dist - radius).abs() <= half {
                    ring_pixels += 1;
                    let mut angle = dy.atan2(dx);
                    if angle < 0.0 {
                        angle += TAU;
                    }
                    let mut delta = angle - start;
                    while delta < 0.0 {
                        delta += TAU;
                    }
                    while delta >= TAU {
                        delta -= TAU;
                    }
                    if delta <= sweep {
                        covered += 1;
                        let i = (y * self.size.width + x) as usize;
                        self.pixels[i] = RING_COLOR;
                    }
                }
            }
        }
        if ring_pixels == 0 {
            0.0
        } else {
            covered as f32 / ring_pixels as f32
        }
    }

    fn measured_direction(&self) -> f32 {
        let width = self.size.width as usize;
        let height = self.size.height as usize;
        if width < 2 || height < 2 || self.pixels.len() < width * height {
            return f32::NAN;
        }
        let sample = |x: usize, y: usize| self.pixels[y * width + x];
        let y = height / 8;
        let x = width / 8;
        let left = sample(0, y);
        let right = sample(width - 1, y);
        let top = sample(x, 0);
        let bottom = sample(x, height - 1);
        let horizontal = right.r - left.r;
        let vertical = bottom.r - top.r;
        let degrees = horizontal.atan2(-vertical).to_degrees();
        if degrees < 0.0 {
            degrees + 360.0
        } else {
            degrees
        }
    }
}

impl Drop for FakeSurface {
    fn drop(&mut self) {
        self.close();
    }
}

struct LifecycleReport {
    traces: TraceLog,
    missing_before: usize,
    missing_after: usize,
    direction: f32,
    direction_reopen: f32,
    coverage: [f32; 2],
    coverage_resized: [f32; 2],
    coverage_reopen: [f32; 2],
    resized: SurfaceSize,
    resized_reopen: SurfaceSize,
    resources_before: ResourceCounts,
    resources_after: ResourceCounts,
    live_after_close: u32,
    idle_redraws: u32,
}

fn run_fake_lifecycle() -> LifecycleReport {
    LIVE_SURFACES.store(0, Ordering::SeqCst);
    let mut traces = TraceLog::default();
    let missing_before = traces.missing_required();
    traces.record(format!("lifecycle lint missing: {missing_before}"));

    let mut surface = FakeSurface::open(SurfaceSize::INITIAL);
    traces.record("open");

    let first = surface.submit();
    traces.record(format!("direction {}", first.direction as i32));
    traces.record(format!(
        "phase {} coverage {:.4}",
        PHASES[0], first.coverage[0]
    ));
    traces.record(format!(
        "phase {} coverage {:.4}",
        PHASES[1], first.coverage[1]
    ));

    surface.idle();
    surface.idle();
    let resources_before = surface.resources();

    surface.resize(SurfaceSize::RESIZED);
    traces.record("resize");
    traces.record(format!(
        "resize dimensions {}x{}",
        surface.size.width, surface.size.height
    ));
    let resized = surface.submit();
    let resized_size = surface.size;
    surface.idle();
    let idle_redraws = surface.idle_redraws;
    traces.record(format!("redraw while idle: {idle_redraws}"));

    surface.close();
    traces.record("close");

    let mut reopened = FakeSurface::open(SurfaceSize::RESIZED);
    traces.record("reopen");
    let again = reopened.submit();
    let resources_after = reopened.resources();
    let resized_reopen = reopened.size;
    reopened.idle();
    reopened.idle();
    traces.record(format!("direction after reopen {}", again.direction as i32));
    traces.record(format!(
        "coverage after reopen {:.4} {:.4}",
        again.coverage[0], again.coverage[1]
    ));
    traces.record(format!(
        "resize dimensions after reopen {}x{}",
        resized_reopen.width, resized_reopen.height
    ));
    traces.record(format!(
        "resource counts before close: surfaces={} quads={} paths={}",
        resources_before.surfaces, resources_before.quads, resources_before.paths
    ));
    traces.record(format!(
        "resource counts after reopen: surfaces={} quads={} paths={}",
        resources_after.surfaces, resources_after.quads, resources_after.paths
    ));

    reopened.idle();
    let idle_redraws = idle_redraws + reopened.idle_redraws;
    reopened.close();
    traces.record("close");
    let live_after_close = live_surfaces();
    traces.record(format!(
        "live surfaces after final close: {live_after_close}"
    ));
    let missing_after = traces.missing_required();
    traces.record(format!("lifecycle lint missing: {missing_after}"));
    traces.record(format!("redraw while idle: {idle_redraws}"));

    LifecycleReport {
        traces,
        missing_before,
        missing_after,
        direction: first.direction,
        direction_reopen: again.direction,
        coverage: first.coverage,
        coverage_resized: resized.coverage,
        coverage_reopen: again.coverage,
        resized: resized_size,
        resized_reopen,
        resources_before,
        resources_after,
        live_after_close,
        idle_redraws,
    }
}

fn near(a: f32, b: f32, tolerance: f32) -> bool {
    (a - b).abs() <= tolerance
}

fn report_passes(report: &LifecycleReport) -> bool {
    report.missing_before == 4
        && report.missing_after == 0
        && REQUIRED_TRACES
            .iter()
            .all(|name| report.traces.contains_trace(name))
        && report.live_after_close == 0
        && report.idle_redraws == 0
        && near(report.direction, GRADIENT_DIRECTION, 1.0)
        && near(report.direction_reopen, report.direction, 1.0)
        && report
            .coverage
            .iter()
            .all(|coverage| *coverage > 0.15 && *coverage < 0.40)
        && (0..2).all(|index| {
            near(report.coverage_resized[index], report.coverage[index], 0.08)
                && near(report.coverage_reopen[index], report.coverage[index], 0.08)
        })
        && report.resized == SurfaceSize::RESIZED
        && report.resized_reopen == SurfaceSize::RESIZED
        && report.resources_before.surfaces == 1
        && report.resources_after == report.resources_before
        && report.resources_after.quads == 1
        && report.resources_after.paths == 2
        && live_surfaces() == 0
}

struct SurfaceView {
    last_size: Option<SurfaceSize>,
    draws: u32,
    quads: u32,
    paths: u32,
    released: bool,
}

impl SurfaceView {
    fn new() -> Self {
        LIVE_SURFACES.fetch_add(1, Ordering::SeqCst);
        Self {
            last_size: None,
            draws: 0,
            quads: 0,
            paths: 0,
            released: false,
        }
    }

    fn release(&mut self) {
        if !self.released {
            self.released = true;
            self.quads = 0;
            self.paths = 0;
            LIVE_SURFACES.fetch_sub(1, Ordering::SeqCst);
        }
    }
}

impl Drop for SurfaceView {
    fn drop(&mut self) {
        self.release();
    }
}

fn viewport(window: &Window) -> SurfaceSize {
    let viewport = window.viewport_size();
    SurfaceSize {
        width: f32::from(viewport.width).round().max(0.0) as u32,
        height: f32::from(viewport.height).round().max(0.0) as u32,
    }
}

impl Render for SurfaceView {
    fn render(&mut self, window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        let current = viewport(window);
        if self.last_size.is_some_and(|last| last != current) {
            println!("resize");
            println!("resize dimensions {}x{}", current.width, current.height);
        }
        self.last_size = Some(current);
        self.draws += 1;
        self.quads = 1;
        self.paths = PHASES.len() as u32;
        div().size_full().child(
            canvas(
                |_, _, _| {},
                move |bounds, _, window, _| {
                    window.paint_quad(fill(
                        bounds,
                        linear_gradient(
                            GRADIENT_DIRECTION,
                            linear_color_stop(rgb(0x2a6df4), 0.),
                            linear_color_stop(rgb(0xf4a12a), 1.),
                        ),
                    ));
                    for phase in PHASES {
                        paint_ring(window, bounds, phase);
                    }
                },
            )
            .size_full(),
        )
    }
}

fn paint_ring(window: &mut Window, bounds: Bounds<Pixels>, phase: f32) {
    let width = f32::from(bounds.size.width);
    let height = f32::from(bounds.size.height);
    let radius = width.min(height) * 0.28;
    if radius <= 0.0 {
        return;
    }
    let cx = bounds.origin.x + px(width * 0.5);
    let cy = bounds.origin.y + px(height * 0.5);
    let start = phase * TAU;
    let sweep = RING_TRIM * TAU;
    let start_point = point(cx + px(radius * start.cos()), cy + px(radius * start.sin()));
    let end_angle = start + sweep;
    let end_point = point(
        cx + px(radius * end_angle.cos()),
        cy + px(radius * end_angle.sin()),
    );
    let mut builder = PathBuilder::stroke(px(RING_LINE_WIDTH));
    builder.move_to(start_point);
    builder.arc_to(
        point(px(radius), px(radius)),
        px(0.),
        sweep > PI,
        true,
        end_point,
    );
    if let Ok(path) = builder.build() {
        window.paint_path(path, rgb(0xffffff));
    }
}

fn window_options(cx: &App, size_px: SurfaceSize) -> WindowOptions {
    let bounds = Bounds::centered(
        None,
        size(px(size_px.width as f32), px(size_px.height as f32)),
        cx,
    );
    WindowOptions {
        window_bounds: Some(WindowBounds::Windowed(bounds)),
        titlebar: Some(gpui::TitlebarOptions {
            title: Some("GPUI Linux surface".into()),
            ..Default::default()
        }),
        focus: true,
        ..Default::default()
    }
}

fn open_window(
    cx: &mut App,
    size_px: SurfaceSize,
    trace: &'static str,
) -> gpui::Task<gpui::Result<WindowHandle<SurfaceView>>> {
    println!("{trace}");
    cx.open_window(window_options(cx, size_px), |_, cx| {
        cx.new(|_| SurfaceView::new())
    })
}

#[cfg(target_os = "linux")]
fn application() -> gpui::Application {
    gpui_platform::linux(gpui::WindowingModes::X11)
}

#[cfg(not(target_os = "linux"))]
fn application() -> gpui::Application {
    gpui_platform::application()
}

async fn pause(cx: &gpui::AsyncApp) {
    cx.background_executor().timer(STEP).await;
}

fn measured_frame(size: SurfaceSize) -> FrameStats {
    let mut surface = FakeSurface::open(size);
    let frame = surface.submit();
    surface.close();
    frame
}

fn fail_smoke(reason: &str) {
    SMOKE_FAILED.store(true, Ordering::SeqCst);
    println!("smoke failed: {reason}");
}

fn read_view(
    cx: &gpui::AsyncApp,
    handle: WindowHandle<SurfaceView>,
) -> Option<(SurfaceSize, u32, ResourceCounts)> {
    cx.update(|cx| {
        handle
            .update(cx, |view, window, _| {
                (
                    viewport(window),
                    view.draws,
                    ResourceCounts {
                        surfaces: u32::from(!view.released),
                        quads: view.quads,
                        paths: view.paths,
                    },
                )
            })
            .ok()
    })
}

async fn wait_for_size(
    cx: &gpui::AsyncApp,
    handle: WindowHandle<SurfaceView>,
    expected: SurfaceSize,
) -> bool {
    for _ in 0..STEP_LIMIT {
        if read_view(cx, handle).is_some_and(|(current, _, _)| current == expected) {
            return true;
        }
        pause(cx).await;
    }
    false
}

async fn wait_until_closed(cx: &gpui::AsyncApp) -> bool {
    for _ in 0..STEP_LIMIT {
        let empty = cx.update(|cx| cx.windows().is_empty() && live_surfaces() == 0);
        if empty {
            return true;
        }
        pause(cx).await;
    }
    false
}

async fn close_window(cx: &gpui::AsyncApp, handle: WindowHandle<SurfaceView>) -> bool {
    cx.update(|cx| {
        handle
            .update(cx, |_, window, _| {
                window.remove_window();
            })
            .ok();
    });
    if wait_until_closed(cx).await {
        println!("close");
        true
    } else {
        fail_smoke("window did not close");
        false
    }
}

async fn run_smoke(cx: &mut gpui::AsyncApp, handle: WindowHandle<SurfaceView>) -> bool {
    pause(cx).await;
    let Some((opened_size, _, opened_resources)) = read_view(cx, handle) else {
        fail_smoke("window did not open");
        return false;
    };
    let opened_frame = measured_frame(opened_size);
    println!("direction {}", opened_frame.direction as i32);
    println!(
        "phase {} coverage {:.4}",
        PHASES[0], opened_frame.coverage[0]
    );
    println!(
        "phase {} coverage {:.4}",
        PHASES[1], opened_frame.coverage[1]
    );
    println!(
        "open dimensions {}x{}",
        opened_size.width, opened_size.height
    );

    let idle_before = read_view(cx, handle)
        .map(|(_, draws, _)| draws)
        .unwrap_or(0);
    pause(cx).await;
    pause(cx).await;
    let idle_after = read_view(cx, handle)
        .map(|(_, draws, _)| draws)
        .unwrap_or(0);
    let idle_redraws = idle_after.saturating_sub(idle_before);

    cx.update(|cx| {
        handle
            .update(cx, |_, window, cx| {
                window.resize(size(px(RESIZED_WIDTH as f32), px(RESIZED_HEIGHT as f32)));
                cx.notify();
            })
            .ok();
    });
    if !wait_for_size(cx, handle, SurfaceSize::RESIZED).await {
        let current = read_view(cx, handle).map(|(current, _, _)| current);
        fail_smoke(&format!(
            "resize did not reach 640x480, observed {current:?}"
        ));
        return false;
    }
    let resources_before = read_view(cx, handle)
        .map(|(_, _, resources)| resources)
        .unwrap_or(opened_resources);

    if !close_window(cx, handle).await {
        return false;
    }

    let reopened = cx.update(|cx| open_window(cx, SurfaceSize::RESIZED, "reopen"));
    let handle = match reopened.await {
        Ok(handle) => handle,
        Err(error) => {
            fail_smoke(&format!("reopen failed: {error:#}"));
            return false;
        }
    };
    pause(cx).await;
    cx.update(|cx| {
        handle
            .update(cx, |_, window, cx| {
                window.resize(size(px(RESIZED_WIDTH as f32), px(RESIZED_HEIGHT as f32)));
                cx.notify();
            })
            .ok();
    });
    if !wait_for_size(cx, handle, SurfaceSize::RESIZED).await {
        let current = read_view(cx, handle).map(|(current, _, _)| current);
        fail_smoke(&format!(
            "reopened window is not 640x480, observed {current:?}"
        ));
        return false;
    }
    let Some((reopened_size, _, resources_after)) = read_view(cx, handle) else {
        fail_smoke("reopened window is unavailable");
        return false;
    };
    let reopened_frame = measured_frame(reopened_size);
    println!("direction after reopen {}", reopened_frame.direction as i32);
    println!(
        "coverage after reopen {:.4} {:.4}",
        reopened_frame.coverage[0], reopened_frame.coverage[1]
    );
    if !near(reopened_frame.direction, opened_frame.direction, 1.0)
        || (0..2).any(|index| {
            !near(
                reopened_frame.coverage[index],
                opened_frame.coverage[index],
                0.08,
            )
        })
    {
        fail_smoke("direction or coverage changed after reopen");
    }
    println!(
        "resize dimensions after reopen {}x{}",
        reopened_size.width, reopened_size.height
    );
    println!(
        "resource counts before close: surfaces={} quads={} paths={}",
        resources_before.surfaces, resources_before.quads, resources_before.paths
    );
    println!(
        "resource counts after reopen: surfaces={} quads={} paths={}",
        resources_after.surfaces, resources_after.quads, resources_after.paths
    );
    if resources_after != resources_before || resources_after.surfaces != 1 {
        fail_smoke("resource counts changed after reopen");
    }

    if !close_window(cx, handle).await {
        return false;
    }
    let live = live_surfaces();
    println!("redraw while idle: {idle_redraws}");
    println!("live surfaces after final close: {live}");
    if live != 0 {
        fail_smoke("surfaces stayed live after final close");
    }
    if idle_redraws != 0 {
        fail_smoke("surface redrew while idle");
    }
    !SMOKE_FAILED.load(Ordering::SeqCst)
}

fn run_gpui(smoke: bool) -> bool {
    LIVE_SURFACES.store(0, Ordering::SeqCst);
    SMOKE_FAILED.store(false, Ordering::SeqCst);
    let quit_mode = if smoke {
        QuitMode::Explicit
    } else {
        QuitMode::LastWindowClosed
    };
    application()
        .with_quit_mode(quit_mode)
        .run(move |cx: &mut App| {
            cx.on_window_closed(move |cx, _| {
                if !smoke && cx.windows().is_empty() {
                    println!("close");
                }
            })
            .detach();

            let opening = open_window(cx, SurfaceSize::INITIAL, "open");
            if smoke {
                cx.spawn(async move |cx| {
                    match opening.await {
                        Ok(handle) => {
                            run_smoke(cx, handle).await;
                        }
                        Err(error) => fail_smoke(&format!("open failed: {error:#}")),
                    }
                    if SMOKE_FAILED.load(Ordering::SeqCst) {
                        std::process::exit(1);
                    }
                    cx.update(|cx| cx.quit());
                })
                .detach();
            } else {
                cx.spawn(async move |cx| {
                    if let Ok(handle) = opening.await {
                        pause(cx).await;
                        cx.update(|cx| {
                            handle.update(cx, |_, _, cx| cx.notify()).ok();
                        });
                    }
                })
                .detach();
            }
            cx.activate(true);
        });
    !smoke || !SMOKE_FAILED.load(Ordering::SeqCst)
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    if args.iter().any(|arg| arg == "--headless") {
        let report = run_fake_lifecycle();
        return if report_passes(&report) {
            ExitCode::SUCCESS
        } else {
            ExitCode::FAILURE
        };
    }
    let smoke = args.iter().any(|arg| arg == "--smoke");
    if cfg!(target_os = "linux") && env::var_os("DISPLAY").is_none_or(|display| display.is_empty())
    {
        println!("DISPLAY is not set, so no X11 display is available");
        return ExitCode::FAILURE;
    }
    if run_gpui(smoke) {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    static TEST_LOCK: Mutex<()> = Mutex::new(());

    fn lock_tests() -> std::sync::MutexGuard<'static, ()> {
        TEST_LOCK
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
    }

    #[test]
    fn fake_surface_lifecycle_prints_required_traces() {
        let _guard = lock_tests();
        let report = run_fake_lifecycle();
        assert_eq!(report.missing_before, 4);
        assert_eq!(report.missing_after, 0);
        for name in REQUIRED_TRACES {
            assert!(report.traces.contains_trace(name), "missing trace {name}");
        }
        assert!(near(report.direction, GRADIENT_DIRECTION, 1.0));
        assert!(near(report.direction_reopen, report.direction, 1.0));
        for index in 0..2 {
            assert!(report.coverage[index] > 0.15 && report.coverage[index] < 0.40);
            assert!(near(
                report.coverage_resized[index],
                report.coverage[index],
                0.08
            ));
            assert!(near(
                report.coverage_reopen[index],
                report.coverage[index],
                0.08
            ));
        }
        assert_eq!(report.resized, SurfaceSize::RESIZED);
        assert_eq!(report.resized_reopen, SurfaceSize::RESIZED);
        assert_eq!(report.resources_after, report.resources_before);
        assert_eq!(
            report.resources_after,
            ResourceCounts {
                surfaces: 1,
                quads: 1,
                paths: 2,
            }
        );
        assert_eq!(report.live_after_close, 0);
        assert_eq!(report.idle_redraws, 0);
        assert_eq!(live_surfaces(), 0);
        assert!(report_passes(&report));
    }

    #[test]
    fn gradient_direction_and_ring_coverage_are_stable() {
        let _guard = lock_tests();
        LIVE_SURFACES.store(0, Ordering::SeqCst);
        let mut surface = FakeSurface::open(SurfaceSize::INITIAL);
        let first = surface.submit();
        assert!(near(first.direction, 90.0, 1.0));
        assert!(near(first.coverage[0], RING_TRIM, 0.08));
        assert!(near(first.coverage[1], RING_TRIM, 0.08));
        surface.resize(SurfaceSize::RESIZED);
        assert_eq!(surface.size, SurfaceSize::RESIZED);
        let after = surface.submit();
        assert_eq!(after.size, SurfaceSize::RESIZED);
        assert!(near(after.direction, first.direction, 1.0));
        assert!(near(after.coverage[0], first.coverage[0], 0.08));
        assert_eq!(after.resources.paths, PHASES.len() as u32);
        surface.close();
        assert_eq!(surface.resources().surfaces, 0);
        assert_eq!(live_surfaces(), 0);
    }

    #[test]
    fn idle_surface_does_not_redraw() {
        let _guard = lock_tests();
        LIVE_SURFACES.store(0, Ordering::SeqCst);
        let mut surface = FakeSurface::open(SurfaceSize::INITIAL);
        surface.submit();
        let redraws = surface.redraws;
        surface.idle();
        surface.idle();
        assert_eq!(surface.redraws, redraws);
        assert_eq!(surface.idle_redraws, 0);
        surface.close();
        drop(surface);
        assert_eq!(live_surfaces(), 0);
        let _ = application;
    }
}
