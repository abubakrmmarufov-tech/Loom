use crate::{
    OPENED, RESIZED,
    surface::{GRADIENT_DEGREES, RING_PHASES, RING_RADIUS, RING_TRIM, Surface, live},
    traces::Traces,
};
use gpui::{
    AnyWindowHandle, AppContext, BgraImage, HeadlessAppContext, Pixels, Size, TestAppContext,
    VisualTestContext, WindowVisibility, px, size,
};
use std::{f32::consts::TAU, sync::Arc};

struct Reading {
    size: (i32, i32),
    direction: f32,
    coverage: [f32; 2],
}

fn read(image: &BgraImage) -> Reading {
    let (width, height) = (image.size().width.0, image.size().height.0);
    let pixel = |x: f32, y: f32| image.pixels()[(y as i32 * width + x as i32) as usize];
    let warmth = |x: f32, y: f32| {
        let [blue, _, red, _] = pixel(x, y);
        f32::from(red) - f32::from(blue)
    };
    let (w, h) = (width as f32, height as f32);
    let across = warmth(w - 1., h / 2.) - warmth(0., h / 2.);
    let down = warmth(w / 2., h - 1.) - warmth(w / 2., 0.);
    let coverage = RING_PHASES.map(|phase| {
        let samples = 1_800;
        let white = (0..samples).filter(|&step| {
            let (y, x) = ((phase + step as f32 / samples as f32 / 2.) * TAU).sin_cos();
            let radius = w.min(h) * RING_RADIUS;
            pixel(w / 2. + radius * x, h / 2. + radius * y)[..3]
                .iter()
                .all(|&channel| channel > 250)
        });
        white.count() as f32 / samples as f32 / 2.
    });
    Reading {
        size: (width, height),
        direction: across.atan2(-down).to_degrees().rem_euclid(360.),
        coverage,
    }
}

fn check(image: &BgraImage, expected: Size<Pixels>, scale: f32) {
    let reading = read(image);
    println!(
        "{}x{} pixels, direction {:.1}, coverage {:.3?}",
        reading.size.0, reading.size.1, reading.direction, reading.coverage
    );
    let pixels = |length: Pixels| (f32::from(length) * scale).round() as i32;
    assert_eq!(
        reading.size,
        (pixels(expected.width), pixels(expected.height))
    );
    assert!((reading.direction - GRADIENT_DEGREES).abs() < 1.);
    assert!(
        reading
            .coverage
            .iter()
            .all(|coverage| (coverage - RING_TRIM).abs() < 0.01)
    );
}

fn offscreen() -> HeadlessAppContext {
    let mut cx = HeadlessAppContext::with_platform(
        gpui_platform::current_text_system(),
        Arc::new(()),
        gpui_platform::current_headless_renderer,
    );
    cx.update(|cx| cx.set_quit_mode(gpui::QuitMode::Explicit));
    cx
}

fn open(cx: &mut HeadlessAppContext, size: Size<Pixels>) -> AnyWindowHandle {
    let window = cx
        .open_window(size, |_, cx| cx.new(|_| Surface::new()))
        .expect("open")
        .into();
    cx.simulate_window_scale_factor_change(window, 1.);
    window
}

fn draw(cx: &mut HeadlessAppContext, window: AnyWindowHandle) -> usize {
    cx.update_window(window, |_, window, cx| {
        window.refresh();
        window.draw(cx).clear(cx);
        window.painted_quads().len()
    })
    .expect("draw")
}

fn capture(cx: &mut HeadlessAppContext, window: AnyWindowHandle) -> BgraImage {
    draw(cx, window);
    cx.capture_screenshot(window).expect("capture")
}

fn resize(cx: &mut HeadlessAppContext, window: AnyWindowHandle, size: Size<Pixels>) {
    cx.update_window(window, |_, window, cx| {
        window.resize(size);
        window.bounds_changed(cx);
    })
    .expect("resize");
}

fn close(cx: &mut HeadlessAppContext, window: AnyWindowHandle) {
    cx.update_window(window, |_, window, _| window.remove_window())
        .expect("close");
    cx.run_until_parked();
    assert_eq!((cx.update(|cx| cx.windows().len()), live()), (0, 0));
    println!("live surfaces after close: {}", live());
}

#[test]
fn pixels_and_counts_survive_the_lifecycle() {
    let mut traces = Traces::default();
    assert_eq!(traces.missing(), 4);
    let mut cx = offscreen();

    let window = open(&mut cx, OPENED);
    traces.record("open");
    check(&capture(&mut cx, window), OPENED, 1.);

    resize(&mut cx, window, RESIZED);
    traces.record("resize");
    let first = capture(&mut cx, window);
    check(&first, RESIZED, 1.);
    let painted = draw(&mut cx, window);
    assert_eq!((painted, live()), (1, 1));

    for scale in [1.25, 1.5, 2., 1.] {
        cx.simulate_window_scale_factor_change(window, scale);
        println!("scale {scale}");
        check(&capture(&mut cx, window), RESIZED, scale);
    }

    resize(&mut cx, window, size(px(0.), px(0.)));
    println!("zero size");
    draw(&mut cx, window);
    resize(&mut cx, window, RESIZED);
    println!("restore");
    assert!(capture(&mut cx, window).as_bytes() == first.as_bytes());

    close(&mut cx, window);
    traces.record("close");

    let window = open(&mut cx, RESIZED);
    traces.record("reopen");
    assert!(capture(&mut cx, window).as_bytes() == first.as_bytes());
    assert_eq!((draw(&mut cx, window), live()), (painted, 1));
    close(&mut cx, window);
    traces.record("close");
    assert_eq!(traces.missing(), 0);
}

#[test]
fn idle_and_minimized_surfaces_do_not_redraw() {
    let mut cx = TestAppContext::single();
    let handle = cx.open_window(OPENED, |_, _| Surface::new());
    let mut cx = VisualTestContext::from_window(handle.into(), &cx);
    cx.run_until_parked();
    let draws = |cx: &mut VisualTestContext| {
        handle
            .update(cx, |surface, _, _| surface.draws())
            .expect("read")
    };
    let frame = |cx: &mut VisualTestContext| {
        cx.platform_window()
            .simulate_frame_request(Default::default());
        cx.run_until_parked();
    };
    let opened = draws(&mut cx);
    assert!(opened > 0);
    frame(&mut cx);
    assert_eq!(draws(&mut cx), opened);

    cx.simulate_visibility_change(WindowVisibility::Hidden);
    let hidden = draws(&mut cx);
    frame(&mut cx);
    assert_eq!(draws(&mut cx), hidden);

    cx.simulate_visibility_change(WindowVisibility::Visible);
    handle
        .update(&mut cx, |_, _, cx| cx.notify())
        .expect("notify");
    cx.run_until_parked();
    frame(&mut cx);
    assert!(draws(&mut cx) > hidden);
}

#[test]
fn the_reader_sees_a_wrong_picture() {
    let mut cx = offscreen();
    let window = open(&mut cx, OPENED);
    let image = capture(&mut cx, window);
    let (width, height) = (image.size().width.0 as u32, image.size().height.0 as u32);
    let mirrored = image
        .pixels()
        .chunks(width as usize)
        .flat_map(|row| row.iter().rev())
        .flatten()
        .copied()
        .collect();
    let mirrored = read(&BgraImage::from_bgra(width, height, mirrored).expect("mirror"));
    assert!((mirrored.direction - 270.).abs() < 1.);
    let dark = image
        .pixels()
        .iter()
        .flat_map(|&[blue, green, red, alpha]| {
            [blue.min(200), green.min(200), red.min(200), alpha]
        });
    assert_eq!(
        read(&BgraImage::from_bgra(width, height, dark.collect()).expect("darken")).coverage,
        [0., 0.]
    );
    close(&mut cx, window);
}
