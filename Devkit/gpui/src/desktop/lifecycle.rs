use super::{surface, window};
use gpui::{
    AppContext, HeadlessAppContext, TestAppContext, TestDispatcher, WindowVisibility, px, size,
};
use safer_ffi::prelude::*;
use std::{
    cell::Cell,
    panic::{AssertUnwindSafe, catch_unwind},
};

const INITIAL_WIDTH: f32 = 480.;
const INITIAL_HEIGHT: f32 = 320.;
const RESIZED_WIDTH: f32 = 640.;
const RESIZED_HEIGHT: f32 = 480.;

thread_local! {
    static LAST_WIDTH: Cell<f32> = const { Cell::new(0.) };
    static LAST_HEIGHT: Cell<f32> = const { Cell::new(0.) };
    static LAST_SCALE: Cell<f32> = const { Cell::new(0.) };
    static FRAMES: Cell<u32> = const { Cell::new(0) };
    static NUDGE: Cell<f32> = const { Cell::new(0.) };
}

extern "C" fn frame(width: f32, height: f32, scale: f32, _: f64) {
    LAST_WIDTH.set(width);
    LAST_HEIGHT.set(height);
    LAST_SCALE.set(scale);
    FRAMES.set(FRAMES.get() + 1);
    window::paint_probe(width - NUDGE.get(), height);
}

extern "C" fn mouse(_: u32, _: f32, _: f32, _: u32, _: u32, _: u32) {
    window::loom_host_redraw();
}
extern "C" fn scroll(_: f32, _: f32, _: f32, _: f32, _: bool) {}
extern "C" fn key(_: u32, _: u32, _: u32) {}

fn near(a: f32, b: f32) -> bool {
    (a - b).abs() <= 1.
}

fn coverage(width: f32, height: f32) -> f32 {
    let radius = width.min(height) * 0.28;
    if radius <= 0. || width <= 0. || height <= 0. {
        0.
    } else {
        (radius * 2.) / width.min(height)
    }
}

fn draw_test(cx: &mut TestAppContext, handle: gpui::WindowHandle<window::Screen>) {
    cx.update_window(handle.into(), |_, window, cx| {
        window.refresh();
        window.draw(cx).clear(cx);
    })
    .expect("draw window");
    cx.run_until_parked();
}

fn draw_headless(cx: &mut HeadlessAppContext, handle: gpui::AnyWindowHandle) {
    cx.update_window(handle, |_, window, cx| {
        window.refresh();
        window.draw(cx).clear(cx);
    })
    .expect("draw headless window");
}

fn reset_probe() {
    LAST_WIDTH.set(0.);
    LAST_HEIGHT.set(0.);
    LAST_SCALE.set(0.);
    FRAMES.set(0);
    NUDGE.set(0.);
    surface::recycle();
}

fn install_hooks() {
    window::install_hooks(frame, mouse, scroll, key);
}

pub fn run() {
    reset_probe();
    install_hooks();
    resize_keeps_layout();
    reset_probe();
    install_hooks();
    minimize_skips_redraws();
    reset_probe();
    install_hooks();
    unchanged_frames_are_not_drawn();
    reset_probe();
    install_hooks();
    restore_renders_at_size();
    reset_probe();
    install_hooks();
    lost_surface_recycles();
    reset_probe();
}

fn resize_keeps_layout() {
    let mut cx = TestAppContext::build_with_text_system(
        TestDispatcher::new(0),
        None,
        gpui_platform::current_text_system(),
    );
    let handle = cx.open_window(size(px(INITIAL_WIDTH), px(INITIAL_HEIGHT)), window::screen_view);
    draw_test(&mut cx, handle);
    let opened = surface::snapshot();
    assert_eq!(opened.live, 1);
    assert!(near(opened.width, INITIAL_WIDTH) && near(opened.height, INITIAL_HEIGHT));
    assert!(near(LAST_WIDTH.get(), INITIAL_WIDTH) && near(LAST_HEIGHT.get(), INITIAL_HEIGHT));
    assert!(opened.frames >= 1 && opened.items >= 2);
    let before = coverage(LAST_WIDTH.get(), LAST_HEIGHT.get());
    assert!((before - 0.56).abs() < 0.02);

    cx.simulate_window_resize(handle.into(), size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)));
    cx.run_until_parked();
    draw_test(&mut cx, handle);
    let resized = surface::snapshot();
    assert!(near(resized.width, RESIZED_WIDTH) && near(resized.height, RESIZED_HEIGHT));
    assert!(near(LAST_WIDTH.get(), RESIZED_WIDTH) && near(LAST_HEIGHT.get(), RESIZED_HEIGHT));
    assert!(resized.frames > opened.frames);
    assert!(resized.items >= 2);
    let after = coverage(LAST_WIDTH.get(), LAST_HEIGHT.get());
    assert!((after - before).abs() < 0.02);
    assert!((after - 0.56).abs() < 0.02);
    drop(cx);
    assert_eq!(surface::live(), 0);

    let mut headless = HeadlessAppContext::with_platform(
        gpui_platform::current_text_system(),
        std::sync::Arc::new(()),
        gpui_platform::current_headless_renderer,
    );
    headless.update(window::load_fonts);
    let capture: gpui::AnyWindowHandle = headless
        .open_window(size(px(INITIAL_WIDTH), px(INITIAL_HEIGHT)), window::screen)
        .expect("open capture window")
        .into();
    draw_headless(&mut headless, capture);
    headless
        .update_window(capture, |_, window, cx| {
            window.resize(size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)));
            window.bounds_changed(cx);
        })
        .expect("resize capture window");
    draw_headless(&mut headless, capture);
    let image = headless.capture_screenshot(capture).expect("capture resized surface");
    let extent = image.size();
    let scale = headless
        .update_window(capture, |_, window, _| window.scale_factor())
        .expect("scale");
    assert!(near(extent.width.0 as f32 / scale, RESIZED_WIDTH) || extent.width.0 as f32 >= RESIZED_WIDTH);
    assert!(near(extent.height.0 as f32 / scale, RESIZED_HEIGHT) || extent.height.0 as f32 >= RESIZED_HEIGHT);
    assert!(near(LAST_WIDTH.get(), RESIZED_WIDTH) && near(LAST_HEIGHT.get(), RESIZED_HEIGHT));
    drop(headless);
    assert_eq!(surface::live(), 0);
}

fn minimize_skips_redraws() {
    let mut cx = TestAppContext::build_with_text_system(
        TestDispatcher::new(0),
        None,
        gpui_platform::current_text_system(),
    );
    let handle = cx.open_window(size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)), window::screen_view);
    draw_test(&mut cx, handle);
    let visible = surface::snapshot();
    assert!(visible.frames >= 1);
    let frames = visible.frames;
    let probe = FRAMES.get();
    let quads = |_: gpui::AnyView, window: &mut gpui::Window, _: &mut gpui::App| {
        window.painted_quads().into_iter().map(|q| q.bounds).collect::<Vec<_>>()
    };
    let before = cx.update_window(handle.into(), quads).expect("read visible frame");
    assert!(!before.is_empty());

    cx.simulate_window_visibility_change(handle.into(), WindowVisibility::Hidden);
    cx.run_until_parked();
    assert!(!surface::visible());
    window::request_redraw();
    cx.update_window(handle.into(), |_, window, cx| {
        window.refresh();
        window.draw(cx).clear(cx);
    })
    .expect("draw minimized");
    cx.run_until_parked();
    window::request_redraw();
    cx.update_window(handle.into(), |_, window, cx| {
        window.draw(cx).clear(cx);
    })
    .expect("idle minimized");
    assert_eq!(cx.update_window(handle.into(), quads).expect("read hidden frame"), before);
    let hidden = surface::snapshot();
    assert_eq!(hidden.frames, frames);
    assert_eq!(FRAMES.get(), probe);
    assert!(hidden.skipped >= 1);
    assert!(!hidden.visible);

    cx.simulate_window_resize(handle.into(), size(px(0.), px(0.)));
    draw_test(&mut cx, handle);
    assert!(surface::snapshot().lost);
    assert!(cx.update_window(handle.into(), quads).expect("read zero-size frame").is_empty());
    cx.simulate_window_resize(handle.into(), size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)));
    NUDGE.set(40.);
    cx.simulate_window_visibility_change(handle.into(), WindowVisibility::Visible);
    cx.run_until_parked();
    draw_test(&mut cx, handle);
    let restored = cx.update_window(handle.into(), quads).expect("read restored frame");
    assert_eq!(restored.len(), before.len());
    assert_ne!(restored, before);

    drop(cx);
    assert_eq!(surface::live(), 0);
}

fn unchanged_frames_are_not_drawn() {
    let mut cx = TestAppContext::build_with_text_system(
        TestDispatcher::new(0),
        None,
        gpui_platform::current_text_system(),
    );
    let handle = cx.open_window(size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)), window::screen_view);
    draw_test(&mut cx, handle);
    let opened = surface::snapshot();
    let probe = FRAMES.get();
    let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
    visual.simulate_mouse_move(gpui::point(px(9.), px(9.)), None, gpui::Modifiers::default());
    visual.run_until_parked();
    visual.platform_window().simulate_frame_request(Default::default());
    visual.run_until_parked();
    let still = surface::snapshot();
    assert_eq!(FRAMES.get(), probe + 1);
    assert_eq!(still.frames, opened.frames);
    assert_eq!(still.unchanged, opened.unchanged + 1);

    NUDGE.set(40.);
    visual.simulate_mouse_move(gpui::point(px(12.), px(9.)), None, gpui::Modifiers::default());
    visual.run_until_parked();
    std::thread::sleep(std::time::Duration::from_millis(100));
    visual.platform_window().simulate_frame_request(Default::default());
    visual.run_until_parked();
    let changed = surface::snapshot();
    assert_eq!(FRAMES.get(), probe + 2);
    assert_eq!(changed.frames, opened.frames + 1);
    assert_eq!(changed.unchanged, still.unchanged);

    drop(visual);
    drop(cx);
    assert_eq!(surface::live(), 0);
}

fn restore_renders_at_size() {
    let mut cx = TestAppContext::build_with_text_system(
        TestDispatcher::new(0),
        None,
        gpui_platform::current_text_system(),
    );
    let handle = cx.open_window(size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)), window::screen_view);
    draw_test(&mut cx, handle);
    cx.simulate_window_visibility_change(handle.into(), WindowVisibility::Hidden);
    cx.run_until_parked();
    window::request_redraw();
    cx.update_window(handle.into(), |_, window, cx| {
        window.refresh();
        window.draw(cx).clear(cx);
    })
    .ok();
    let hidden_frames = surface::snapshot().frames;

    cx.simulate_window_visibility_change(handle.into(), WindowVisibility::Visible);
    cx.run_until_parked();
    draw_test(&mut cx, handle);
    let restored = surface::snapshot();
    assert!(restored.visible);
    assert!(!restored.lost);
    assert!(restored.frames > hidden_frames);
    assert!(near(restored.width, RESIZED_WIDTH) && near(restored.height, RESIZED_HEIGHT));
    assert!(near(LAST_WIDTH.get(), RESIZED_WIDTH) && near(LAST_HEIGHT.get(), RESIZED_HEIGHT));
    assert!(restored.items >= 2);
    let cover = coverage(LAST_WIDTH.get(), LAST_HEIGHT.get());
    assert!((cover - 0.56).abs() < 0.02);

    drop(cx);
    assert_eq!(surface::live(), 0);
}

fn lost_surface_recycles() {
    let mut cx = TestAppContext::build_with_text_system(
        TestDispatcher::new(0),
        None,
        gpui_platform::current_text_system(),
    );
    cx.update(|app| app.set_quit_mode(gpui::QuitMode::Explicit));
    let handle = cx.open_window(size(px(INITIAL_WIDTH), px(INITIAL_HEIGHT)), window::screen_view);
    draw_test(&mut cx, handle);
    window::retain_probe_text();
    let opened = surface::snapshot();
    assert_eq!(opened.live, 1);
    assert!(opened.texts >= 1);

    cx.simulate_window_resize(handle.into(), size(px(0.), px(0.)));
    cx.run_until_parked();
    cx.update_window(handle.into(), |_, window, cx| {
        window.refresh();
        window.draw(cx).clear(cx);
    })
    .ok();
    let lost = surface::snapshot();
    assert!(lost.lost);
    let lost_frames = lost.frames;

    cx.simulate_window_resize(handle.into(), size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)));
    cx.run_until_parked();
    draw_test(&mut cx, handle);
    let recovered = surface::snapshot();
    assert!(!recovered.lost);
    assert!(recovered.frames > lost_frames);
    assert!(near(recovered.width, RESIZED_WIDTH) && near(recovered.height, RESIZED_HEIGHT));
    assert_eq!(recovered.live, 1);

    cx.simulate_window_scale_factor_change(handle.into(), 1.25);
    draw_test(&mut cx, handle);
    assert_eq!(LAST_SCALE.get(), 1.25);
    assert!(near(LAST_WIDTH.get(), RESIZED_WIDTH) && near(LAST_HEIGHT.get(), RESIZED_HEIGHT));
    window::loom_host_wake(0.5);
    cx.update_window(handle.into(), |_, window, cx| window::settle(window, cx))
        .expect("schedule wake");
    cx.run_until_parked();
    window::loom_host_redraw();

    handle
        .update(&mut cx, |_, window, _| window.remove_window())
        .expect("close window");
    cx.run_until_parked();
    assert_eq!(surface::live(), 0);
    let closed = surface::snapshot();
    assert_eq!(closed.live, 0);
    assert_eq!(closed.texts, 0);
    assert_eq!(closed.images, 0);
    assert_eq!(closed.frames, 0);

    let reopened = cx.open_window(size(px(RESIZED_WIDTH), px(RESIZED_HEIGHT)), window::screen_view);
    draw_test(&mut cx, reopened);
    let again = surface::snapshot();
    assert_eq!(again.live, 1);
    assert!(near(again.width, RESIZED_WIDTH) && near(again.height, RESIZED_HEIGHT));
    assert!(again.items >= 2);
    assert_eq!(again.redraws, 0, "inherited a pending redraw");
    cx.dispatcher.advance_clock(std::time::Duration::from_secs(1));
    cx.run_until_parked();
    assert_eq!(surface::snapshot(), again, "a closed surface woke while idle");
    window::loom_host_redraw();
    cx.update_window(reopened.into(), |_, window, cx| window::settle(window, cx))
        .expect("request redraw after reopen");
    assert_eq!(surface::snapshot().redraws, 1);
    reopened
        .update(&mut cx, |_, window, _| window.remove_window())
        .expect("final close");
    cx.run_until_parked();
    drop(cx);
    assert_eq!(surface::live(), 0);
    let done = surface::snapshot();
    assert_eq!(done.live, 0);
    assert_eq!(done.texts, 0);
    assert_eq!(done.images, 0);
}

pub fn check() -> bool {
    catch_unwind(AssertUnwindSafe(run)).is_ok()
}

#[ffi_export]
pub fn loom_host_lifecycle() -> bool {
    check()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resize_updates_dimensions_and_keeps_coverage() {
        reset_probe();
        install_hooks();
        resize_keeps_layout();
        reset_probe();
    }

    #[test]
    fn minimize_does_not_redraw_while_hidden() {
        reset_probe();
        install_hooks();
        minimize_skips_redraws();
        reset_probe();
    }

    #[test]
    fn a_redraw_that_changes_nothing_is_not_drawn() {
        reset_probe();
        install_hooks();
        unchanged_frames_are_not_drawn();
        reset_probe();
    }

    #[test]
    fn restore_recovers_surface_at_restored_size() {
        reset_probe();
        install_hooks();
        restore_renders_at_size();
        reset_probe();
    }

    #[test]
    fn lost_surface_resets_resources_and_live_count() {
        reset_probe();
        install_hooks();
        lost_surface_recycles();
        reset_probe();
        assert_eq!(surface::live(), 0);
    }
}
