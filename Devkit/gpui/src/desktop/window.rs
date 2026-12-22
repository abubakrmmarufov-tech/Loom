use super::{access, drops, field, glide::Glide, media, stage, surface, text};
use gpui::{
    App, AppContext, Bounds, ClipboardItem, Context, FocusHandle, InteractiveElement, IntoElement,
    KeyDownEvent, Keystroke, Modifiers, MouseButton, MouseDownEvent, MouseExitEvent, MouseMoveEvent, MouseUpEvent,
    ParentElement, Render, ScrollDelta, ScrollEvent, Styled, Subscription, TaskExt, TitlebarOptions, Window, WindowBounds,
    WindowOptions, Pixels, canvas, div, px, size,
};
use futures::{StreamExt, channel::mpsc::UnboundedSender};
use safer_ffi::prelude::*;
use std::{
    cell::{Cell, RefCell},
    sync::Mutex,
    time::{Duration, Instant},
};

#[derive(Clone, Copy)]
struct Hooks {
    frame: extern "C" fn(f32, f32, f32, f64),
    input: Option<Input>,
}

#[derive(Clone, Copy)]
struct Input {
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
}

#[derive(Default)]
struct Pending {
    redraw: bool,
    quit: bool,
    paste: bool,
    wake: Option<f64>,
    copy: Option<String>,
    url: Option<String>,
}

#[derive(Default)]
struct Signals {
    waiting: bool,
    send: Option<UnboundedSender<()>>,
}

static SIGNALS: Mutex<Signals> = Mutex::new(Signals { waiting: false, send: None });

thread_local! {
    static ATTEND: Cell<Option<extern "C" fn()>> = const { Cell::new(None) };
    static PASTE: Cell<Option<extern "C" fn()>> = const { Cell::new(None) };
    static HOOKS: Cell<Option<Hooks>> = const { Cell::new(None) };
    static PENDING: RefCell<Pending> = RefCell::default();
    static GLIDE: RefCell<Glide> = RefCell::default();
    static START: Instant = Instant::now();
    static SHOWN: RefCell<Option<Shown>> = const { RefCell::new(None) };
    static NEXT: RefCell<Option<Shown>> = const { RefCell::new(None) };
    static STAGING: Cell<bool> = const { Cell::new(false) };
    static GENERATION: Cell<u64> = const { Cell::new(0) };
    #[cfg(feature = "capture")]
    static QUEUE: RefCell<Vec<Step>> = RefCell::default();
}

#[derive(Clone)]
struct Shown {
    window: gpui::AnyWindowHandle,
    bounds: Bounds<Pixels>,
    scale: f32,
    scene: stage::Scene,
}

fn stage_frame(bounds: Bounds<Pixels>, window: &mut Window, cx: &mut App) -> Option<stage::Scene> {
    media::sweep(cx, window);
    text::install(window.text_system().clone());
    stage::begin(bounds);
    let (w, h) = (f32::from(bounds.size.width), f32::from(bounds.size.height));
    surface::set_visible(window.is_visible());
    let drawn = surface::measure(w, h);
    if drawn {
        access::begin(window);
        hooks(|hooks| (hooks.frame)(w, h, window.scale_factor(), now()));
    }
    let scene = stage::end();
    drawn.then_some(scene)
}

fn request_frame(window: &mut Window) {
    if SHOWN.with_borrow(Option::is_none) {
        window.refresh();
    } else if !STAGING.replace(true) {
        window.on_next_frame(|window, cx| {
            STAGING.set(false);
            advance(window, cx);
        });
    }
}

fn advance(window: &mut Window, cx: &mut App) {
    let Some(shown) = SHOWN.with_borrow(Option::clone)
        .filter(|s| s.window == window.window_handle() && s.scale == window.scale_factor())
    else {
        return window.refresh();
    };
    let Some(scene) = stage_frame(shown.bounds, window, cx) else { return };
    if scene == shown.scene && !field::moved() && !access::changed() {
        surface::unchanged();
        settle(window, cx);
    } else {
        NEXT.set(Some(Shown { scene, ..shown }));
        window.refresh();
    }
}

pub fn forget() {
    PENDING.take();
    GENERATION.set(GENERATION.get() + 1);
    SHOWN.set(None);
    NEXT.set(None);
    STAGING.set(false);
}

#[cfg(feature = "capture")]
enum Step {
    Input(gpui::PlatformInput),
    Text(u32, String, Option<std::ops::Range<usize>>),
}

fn now() -> f64 {
    START.with(|s| s.elapsed().as_secs_f64())
}

fn hooks(f: impl FnOnce(Hooks)) {
    if let Some(hooks) = HOOKS.get() {
        f(hooks);
    }
}

fn input(f: impl FnOnce(Input)) {
    if let Some(input) = HOOKS.get().and_then(|h| h.input) {
        f(input);
    }
}

fn secondary(m: Modifiers) -> bool {
    if cfg!(target_os = "macos") { m.platform } else { m.control }
}

fn mask(m: Modifiers) -> u32 {
    u32::from(m.shift) | u32::from(m.control) << 1 | u32::from(m.alt) << 2 | u32::from(m.platform) << 3 | u32::from(secondary(m)) << 4
}

fn button(b: MouseButton) -> u32 {
    match b {
        MouseButton::Left => 0,
        MouseButton::Right => 1,
        MouseButton::Middle => 2,
        MouseButton::Navigate(_) => 3,
    }
}

fn paste(cx: &mut App) {
    if let Some(paste) = PASTE.get() {
        paste();
    } else if let Some(text) = cx.read_from_clipboard().and_then(|item| item.text()) {
        field::paste(&text);
    }
}

pub fn settle(window: &mut Window, cx: &mut App) {
    if PENDING.with_borrow_mut(|p| std::mem::take(&mut p.paste)) {
        paste(cx);
    }
    field::attend(window, cx);
    let pending = PENDING.take();
    if let Some(text) = pending.copy {
        cx.write_to_clipboard(ClipboardItem::new_string(text));
    }
    if let Some(url) = pending.url {
        cx.open_url(&url);
    }
    if pending.quit {
        cx.quit();
    }
    if pending.redraw && surface::request_redraw() {
        request_frame(window);
    }
    let Some(delay) = pending.wake else { return };
    let generation = GENERATION.get() + 1;
    GENERATION.set(generation);
    if delay <= 0.02 {
        window.on_next_frame(move |window, cx| {
            if GENERATION.get() == generation && surface::request_redraw() {
                advance(window, cx);
            }
        });
        return;
    }
    window
        .spawn(cx, async move |cx| {
            cx.background_executor().timer(Duration::from_secs_f64(delay.min(3600.))).await;
            if GENERATION.get() == generation && surface::request_redraw() {
                let _ = cx.update(|window, _| request_frame(window));
            }
        })
        .detach();
}

pub struct Screen {
    focus: FocusHandle,
    _visibility: Subscription,
}

impl Drop for Screen {
    fn drop(&mut self) {
        surface::closed();
    }
}

const NAMED: [&str; 18] = [
    "enter", "backspace", "delete", "left", "right", "up", "down", "home", "end", "tab", "escape", "pageup", "pagedown", "a",
    "c", "x", "z", "space",
];

fn code(key: &str, modifiers: Modifiers) -> Option<u32> {
    let at = NAMED.iter().position(|n| *n == key)?;
    let sent = if key == "space" { !modifiers.alt && !field::active() } else { at < 13 || secondary(modifiers) };
    sent.then_some(at as u32)
}

fn canonical(stroke: &Keystroke) -> (&str, Modifiers) {
    let (control, shift) = (Modifiers::control(), Modifiers::shift());
    match stroke.key.as_str() {
        _ if cfg!(target_os = "macos") => (&stroke.key, stroke.modifiers),
        "y" if stroke.modifiers == control => ("z", Modifiers::control_shift()),
        "insert" if stroke.modifiers == control => ("c", control),
        "insert" if stroke.modifiers == shift => ("v", control),
        "delete" if stroke.modifiers == shift => ("x", control),
        key => (key, stroke.modifiers),
    }
}

impl Render for Screen {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        drops::accept(div())
            .size_full()
            .track_focus(&self.focus)
            .on_key_down(cx.listener(|_, event: &KeyDownEvent, window, cx| {
                GLIDE.with_borrow_mut(Glide::stop);
                let (key, modifiers) = canonical(&event.keystroke);
                if event.prefer_character_input {
                    return;
                }
                if secondary(modifiers) && key == "v" {
                    paste(cx);
                } else if let Some(code) = code(key, modifiers) {
                    input(|h| (h.key)(0, code, mask(modifiers) | u32::from(event.is_held) << 5));
                } else {
                    return;
                }
                cx.stop_propagation();
                settle(window, cx);
            }))
            .child(
                access::Described(field::track(div().size_full()).child(
                canvas(
                    |bounds, window, cx| {
                        let handle = window.window_handle();
                        let scale = window.scale_factor();
                        let matches = |s: &Shown| s.window == handle && s.bounds == bounds && s.scale == scale;
                        let next = NEXT.take().filter(|n| window.is_visible() && matches(n));
                        let Some(scene) = next.map(|n| n.scene).or_else(|| stage_frame(bounds, window, cx)) else {
                            if !window.is_visible() {
                                return SHOWN.with_borrow(Option::clone).filter(matches).map(|s| s.scene).unwrap_or_default();
                            }
                            SHOWN.set(None);
                            return stage::Scene::default();
                        };
                        surface::painted(scene.len());
                        SHOWN.set(Some(Shown { window: handle, bounds, scale, scene: scene.clone() }));
                        scene
                    },
                    |_, scene, window, cx| {
                        scene.paint(window);
                        listen(window);
                        drops::listen(window);
                        field::install(window, cx);
                        window.defer(cx, settle);
                    },
                )
                .size_full(),
                )),
            )
    }
}

fn glide(position: gpui::Point<gpui::Pixels>, window: &mut Window) {
    window.on_next_frame(move |window, cx| {
        let Some((dx, dy)) = GLIDE.with_borrow_mut(|g| g.step(now())) else { return };
        input(|h| (h.scroll)(position.x.into(), position.y.into(), dx, dy, true));
        settle(window, cx);
        glide(position, window);
    });
}

fn listen(window: &mut Window) {
    super::pinch::listen(window);
    window.on_mouse_event(|e: &MouseMoveEvent, phase, window, cx| {
        if phase.bubble() && !cx.has_active_drag() {
            let held = e.pressed_button.map_or(0, |b| button(b) + 1);
            input(|h| (h.mouse)(0, e.position.x.into(), e.position.y.into(), held, 0, mask(e.modifiers)));
            settle(window, cx);
        }
    });
    window.on_mouse_event(|e: &MouseDownEvent, phase, window, cx| {
        if phase.bubble() {
            GLIDE.with_borrow_mut(Glide::stop);
            let clicks = e.click_count as u32;
            input(|h| (h.mouse)(1, e.position.x.into(), e.position.y.into(), button(e.button), clicks, mask(e.modifiers)));
            settle(window, cx);
            window.prevent_default();
        }
    });
    window.on_mouse_event(|e: &MouseUpEvent, phase, window, cx| {
        if phase.bubble() && !cx.has_active_drag() {
            let clicks = e.click_count as u32;
            input(|h| (h.mouse)(2, e.position.x.into(), e.position.y.into(), button(e.button), clicks, mask(e.modifiers)));
            settle(window, cx);
        }
    });
    window.on_mouse_event(|e: &MouseExitEvent, phase, window, cx| {
        if phase.bubble() {
            input(|h| (h.mouse)(3, e.position.x.into(), e.position.y.into(), 0, 0, 0));
            settle(window, cx);
        }
    });
    window.on_mouse_event(|e: &ScrollEvent, phase, window, cx| {
        if phase.bubble() {
            let unit = match e.delta {
                ScrollDelta::Pixels(d) => super::scroll::ScrollUnit::Pixels { dx: d.x.into(), dy: d.y.into() },
                ScrollDelta::Lines(d) => super::scroll::ScrollUnit::Lines { dx: d.x, dy: d.y },
            };
            let normalized = super::scroll::normalize(unit, super::scroll::DEFAULT_LINE_HEIGHT_PX);
            if !normalized.is_zero() {
                input(|h| (h.scroll)(e.position.x.into(), e.position.y.into(), normalized.dx, normalized.dy, normalized.precise));
                settle(window, cx);
            }
            if cfg!(target_os = "linux") {
                let starts = GLIDE.with_borrow_mut(|g| {
                    if !normalized.precise {
                        g.stop();
                    } else if !normalized.is_zero() {
                        g.track(normalized.dx, normalized.dy, now());
                    }
                    !g.is_moving() && e.touch_phase == gpui::TouchPhase::Ended && g.lift(now())
                });
                if starts {
                    glide(e.position, window);
                }
            }
        }
    });
}

#[cfg(target_os = "linux")]
pub fn load_fonts(cx: &mut App) {
    let fonts: [&'static [u8]; 4] = [
        include_bytes!("../../fonts/IBMPlexSans-Regular.ttf"),
        include_bytes!("../../fonts/IBMPlexSans-Italic.ttf"),
        include_bytes!("../../fonts/IBMPlexSans-SemiBold.ttf"),
        include_bytes!("../../fonts/IBMPlexSans-SemiBoldItalic.ttf"),
    ];
    if let Err(e) = cx.text_system().add_fonts(fonts.into_iter().map(Into::into).collect()) {
        eprintln!("Loom fonts: {e}");
    }
}

#[cfg(not(target_os = "linux"))]
pub fn load_fonts(_: &mut App) {}

pub fn screen_view(window: &mut Window, cx: &mut Context<Screen>) -> Screen {
    surface::opened();
    surface::set_visible(window.is_visible());
    let focus = cx.focus_handle();
    field::start(&focus);
    window.focus(&focus, cx);
    let visibility = window.observe_window_visibility(|visibility, window, _| {
        surface::set_visible(visibility.is_visible());
        if visibility.is_visible() {
            window.refresh();
        }
    });
    Screen { focus, _visibility: visibility }
}

fn signals() -> futures::channel::mpsc::UnboundedReceiver<()> {
    let (send, receive) = futures::channel::mpsc::unbounded();
    if let Ok(mut signals) = SIGNALS.lock() {
        if signals.waiting {
            let _ = send.unbounded_send(());
        }
        signals.send = Some(send);
    }
    receive
}

fn attend() {
    if let Ok(mut signals) = SIGNALS.lock() {
        signals.waiting = false;
    }
    if let Some(work) = ATTEND.get() {
        work();
    }
}

#[ffi_export]
pub fn loom_host_attend(work: extern "C" fn()) {
    ATTEND.set(Some(work));
}

#[ffi_export]
pub fn loom_host_signal() {
    let Ok(mut signals) = SIGNALS.lock() else { return };
    if !std::mem::replace(&mut signals.waiting, true) {
        if let Some(send) = &signals.send {
            let _ = send.unbounded_send(());
        }
    }
}

pub fn screen(window: &mut Window, cx: &mut App) -> gpui::Entity<Screen> {
    cx.new(|cx| screen_view(window, cx))
}

#[ffi_export]
pub fn loom_host_run(
    title: char_p::Ref<'_>,
    width: f32,
    height: f32,
    frame: extern "C" fn(f32, f32, f32, f64),
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
) -> bool {
    HOOKS.set(Some(Hooks { frame, input: Some(Input { mouse, scroll, key }) }));
    #[cfg(target_os = "windows")]
    super::trace::install();
    let title = title.to_str().to_owned();
    let extent = size(px(width.clamp(100., 8192.)), px(height.clamp(100., 8192.)));
    std::panic::catch_unwind(|| {
        let app = gpui_platform::application().with_quit_mode(gpui::QuitMode::LastWindowClosed);
        app.run(move |cx: &mut App| {
            load_fonts(cx);
            #[cfg(target_os = "windows")]
            super::displays::watch(cx);
            #[cfg(target_os = "linux")]
            super::monitors::watch(cx);
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds::centered(None, extent, cx))),
                titlebar: Some(TitlebarOptions { title: Some(title.into()), ..Default::default() }),
                ..Default::default()
            };
            let window = cx.open_window(options, screen);
            let mut ready = futures::stream::select(media::notify().map(|_| false), signals().map(|_| true));
            cx.spawn(async move |cx| {
                let window = window.await?;
                while let Some(signalled) = ready.next().await {
                    window.update(cx, |_, window, cx| {
                        if signalled {
                            attend();
                            settle(window, cx);
                        } else if surface::request_redraw() {
                            request_frame(window);
                        }
                    })?;
                }
                gpui::Result::<()>::Ok(())
            })
            .detach_and_log_err(cx);
            cx.activate(true);
        });
    })
    .is_ok()
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_capture(
    path: char_p::Ref<'_>,
    width: f32,
    height: f32,
    scale: f32,
    frame: extern "C" fn(f32, f32, f32, f64),
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
    step: extern "C" fn(u32) -> bool,
) -> bool {
    HOOKS.set(Some(Hooks { frame, input: Some(Input { mouse, scroll, key }) }));
    let result = (|| -> gpui::Result<()> {
        let mut cx = gpui::HeadlessAppContext::with_platform(
            gpui_platform::current_text_system(),
            std::sync::Arc::new(()),
            gpui_platform::current_headless_renderer,
        );
        cx.update(load_fonts);
        let extent = size(px(width.clamp(16., 8192.)), px(height.clamp(16., 8192.)));
        let window: gpui::AnyWindowHandle = cx.open_window(extent, screen)?.into();
        cx.simulate_window_scale_factor_change(window, scale.clamp(1., 4.));
        let draw = |cx: &mut gpui::HeadlessAppContext| -> gpui::Result<()> {
            for _ in 0..16 {
                cx.update_window(window, |_, window, cx| {
                    window.refresh();
                    window.draw(cx).clear(cx);
                })?;
                if !media::wait() {
                    break;
                }
            }
            Ok(())
        };
        draw(&mut cx)?;
        for index in 0.. {
            if !step(index) {
                break;
            }
            for step in QUEUE.take() {
                cx.update_window(window, |_, window, cx| match step {
                    Step::Input(gpui::PlatformInput::KeyDown(event)) => {
                        window.dispatch_keystroke(event.keystroke, cx);
                    }
                    Step::Input(event) => {
                        window.dispatch_event(event, cx);
                    }
                    Step::Text(kind, text, selected) => field::replay(kind, &text, selected, window, cx),
                })?;
                draw(&mut cx)?;
            }
            draw(&mut cx)?;
        }
        let image = cx.capture_screenshot(window)?;
        let extent = image.size();
        let mut pixels = image.into_bytes();
        for p in pixels.chunks_exact_mut(4) {
            p.swap(0, 2);
        }
        image::save_buffer(path.to_str(), &pixels, extent.width.0 as u32, extent.height.0 as u32, image::ColorType::Rgba8)?;
        Ok(())
    })();
    surface::recycle();
    if let Err(e) = &result {
        eprintln!("Loom capture: {e:#}");
    }
    result.is_ok()
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_mouse(kind: u32, x: f32, y: f32, secondary: bool, clicks: u32) {
    let position = gpui::point(px(x), px(y));
    let button = if secondary { MouseButton::Right } else { MouseButton::Left };
    let modifiers = Modifiers::default();
    let click_count = clicks as usize;
    let event = match kind {
        0 | 3 => gpui::PlatformInput::MouseMove(MouseMoveEvent { position, pressed_button: (kind == 3).then_some(button), modifiers }),
        1 => gpui::PlatformInput::MouseDown(MouseDownEvent { button, position, modifiers, click_count, first_mouse: false }),
        _ => gpui::PlatformInput::MouseUp(MouseUpEvent { button, position, modifiers, click_count }),
    };
    QUEUE.with_borrow_mut(|q| q.push(Step::Input(event)));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_files(x: f32, y: f32, paths: char_p::Ref<'_>, released: bool) {
    let position = gpui::point(px(x), px(y));
    let paths = gpui::ExternalPaths(paths.to_str().split('\n').map(Into::into).collect());
    let last = if released { gpui::FileDropEvent::Submit { position } } else { gpui::FileDropEvent::Exited };
    QUEUE.with_borrow_mut(|q| {
        for event in [gpui::FileDropEvent::Entered { position, paths }, gpui::FileDropEvent::Pending { position }, last] {
            q.push(Step::Input(gpui::PlatformInput::FileDrop(event)));
        }
    });
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_text(kind: u32, text: char_p::Ref<'_>, start: u32, end: u32) {
    let step = Step::Text(kind, text.to_str().to_owned(), field::range(start, end));
    QUEUE.with_borrow_mut(|q| q.push(step));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_scroll(x: f32, y: f32, dx: f32, dy: f32) {
    let event = ScrollEvent {
        position: gpui::point(px(x), px(y)),
        delta: ScrollDelta::Pixels(gpui::point(px(dx), px(dy))),
        ..Default::default()
    };
    QUEUE.with_borrow_mut(|q| q.push(Step::Input(gpui::PlatformInput::Scroll(event))));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_pinch(x: f32, y: f32, scale: f32) {
    let position = gpui::point(px(x), px(y));
    let steps = [(gpui::TouchPhase::Started, 0.), (gpui::TouchPhase::Moved, scale - 1.), (gpui::TouchPhase::Ended, 0.)];
    QUEUE.with_borrow_mut(|q| {
        for (phase, delta) in steps {
            q.push(Step::Input(gpui::PlatformInput::Pinch(gpui::PinchEvent { position, delta, phase, ..Default::default() })));
        }
    });
}

#[cfg(all(feature = "capture", target_os = "macos"))]
const HOST: gpui::OperatingSystem = gpui::OperatingSystem::Mac;
#[cfg(all(feature = "capture", target_os = "windows"))]
const HOST: gpui::OperatingSystem = gpui::OperatingSystem::Windows;
#[cfg(all(feature = "capture", not(any(target_os = "macos", target_os = "windows"))))]
const HOST: gpui::OperatingSystem = gpui::OperatingSystem::Linux;

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_key(text: char_p::Ref<'_>, typed: bool) -> bool {
    let text = text.to_str();
    let keystroke = if typed {
        Ok(gpui::Keystroke { modifiers: Modifiers::default(), key: text.to_lowercase(), key_char: Some(text.to_owned()) })
    } else {
        gpui::Keystroke::parse_with_os(text, HOST)
    };
    let Ok(keystroke) = keystroke else { return false };
    let event = KeyDownEvent { keystroke, is_held: false, prefer_character_input: false };
    QUEUE.with_borrow_mut(|q| q.push(Step::Input(gpui::PlatformInput::KeyDown(event))));
    true
}

#[cfg(feature = "capture")]
pub fn install_hooks(
    frame: extern "C" fn(f32, f32, f32, f64),
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
) {
    HOOKS.set(Some(Hooks { frame, input: Some(Input { mouse, scroll, key }) }));
}

#[cfg(feature = "capture")]
pub fn request_redraw() {
    let _ = surface::request_redraw();
}

#[cfg(feature = "capture")]
pub fn paint_probe(width: f32, height: f32) {
    let radius = width.min(height) * 0.28;
    super::stage::loom_quad(0., 0., width, height, 0., 0., 0., 0., 0x1b1f2a, 0., 0);
    super::stage::loom_quad(
        width * 0.5 - radius,
        height * 0.5 - radius,
        radius * 2.,
        radius * 2.,
        radius,
        radius,
        radius,
        radius,
        0xf4a12a,
        0.,
        0,
    );
}

#[cfg(feature = "capture")]
pub fn retain_probe_text() {
    text::loom_text_begin();
    text::loom_text_span(
        c"Loom".into(),
        c"IBM Plex Sans".into(),
        16.,
        400.,
        0,
        0xffffffff,
        0,
        0.,
    );
    let _ = text::loom_text_end(200., 1, 0, 0.);
}

#[ffi_export]
pub fn loom_host_redraw() {
    PENDING.with_borrow_mut(|p| p.redraw = true);
}

#[cfg(not(feature = "capture"))]
#[ffi_export]
pub fn loom_host_lifecycle() -> bool {
    false
}

#[ffi_export]
pub fn loom_host_wake(seconds: f64) {
    if seconds.is_finite() {
        PENDING.with_borrow_mut(|p| p.wake = Some(p.wake.map_or(seconds, |w| w.min(seconds)).max(0.)));
    }
}

#[ffi_export]
pub fn loom_host_on_paste(paste: extern "C" fn()) {
    PASTE.set(Some(paste));
}

#[ffi_export]
pub fn loom_host_paste() {
    PENDING.with_borrow_mut(|p| p.paste = true);
}

#[ffi_export]
pub fn loom_host_copy(text: char_p::Ref<'_>) {
    PENDING.with_borrow_mut(|p| p.copy = Some(text.to_str().to_owned()));
}

#[ffi_export]
pub fn loom_host_open_url(url: char_p::Ref<'_>) {
    let url = url.to_str();
    if url.starts_with("https://") || url.starts_with("http://") {
        PENDING.with_borrow_mut(|p| p.url = Some(url.to_owned()));
    }
}

#[ffi_export]
pub fn loom_host_quit() {
    PENDING.with_borrow_mut(|p| p.quit = true);
}

#[cfg(all(test, feature = "capture"))]
mod tests {
    use super::*;
    use gpui::{TestAppContext, TestDispatcher};

    #[derive(Clone, Copy, Debug, PartialEq)]
    enum Received {
        Key(&'static str, u32),
        Paste,
    }

    thread_local! {
        static RECEIVED: RefCell<Vec<Received>> = RefCell::default();
    }

    extern "C" fn frame(_: f32, _: f32, _: f32, _: f64) {}
    extern "C" fn mouse(_: u32, _: f32, _: f32, _: u32, _: u32, _: u32) {}
    extern "C" fn scroll(_: f32, _: f32, _: f32, _: f32, _: bool) {}
    extern "C" fn key(_: u32, key: u32, modifiers: u32) {
        RECEIVED.with_borrow_mut(|r| r.push(Received::Key(NAMED[key as usize], modifiers)));
    }
    extern "C" fn paste() {
        RECEIVED.with_borrow_mut(|r| r.push(Received::Paste));
    }

    fn received(strokes: &[&'static str]) -> Vec<Vec<Received>> {
        pressed(strokes, false)
    }

    fn pressed(strokes: &[&'static str], is_held: bool) -> Vec<Vec<Received>> {
        install_hooks(frame, mouse, scroll, key);
        PASTE.set(Some(paste));
        let mut cx = TestAppContext::build_with_text_system(TestDispatcher::new(0), None, gpui_platform::current_text_system());
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        strokes
            .iter()
            .map(|stroke| {
                let event = KeyDownEvent { keystroke: Keystroke::parse(stroke).unwrap(), is_held, prefer_character_input: false };
                cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(gpui::PlatformInput::KeyDown(event), cx)).unwrap();
                RECEIVED.take()
            })
            .collect()
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn alternate_editing_shortcuts_reach_the_screen_as_the_usual_ones() {
        let usual = received(&["ctrl-shift-z", "ctrl-c", "ctrl-v", "ctrl-x"]);
        assert_eq!(usual, [[Received::Key("z", 19)], [Received::Key("c", 18)], [Received::Paste], [Received::Key("x", 18)]]);
        assert_eq!(received(&["ctrl-y", "ctrl-insert", "shift-insert", "shift-delete"]), usual);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn alternate_editing_shortcuts_stay_off_on_macos() {
        assert_eq!(
            received(&["ctrl-y", "ctrl-insert", "shift-insert", "shift-delete"]),
            [vec![], vec![], vec![], vec![Received::Key("delete", 1)]]
        );
    }

    #[test]
    fn space_reaches_the_screen_unless_a_field_or_the_window_menu_needs_it() {
        assert_eq!(received(&["space", "shift-space", "alt-space"]), [vec![Received::Key("space", 0)], vec![Received::Key("space", 1)], vec![]]);
        field::loom_host_field(1, c"a".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
        assert_eq!(received(&["space", "left"]), [vec![], vec![Received::Key("left", 0)]]);
        field::reset();
    }

    #[test]
    fn a_held_key_is_marked_as_repeated() {
        assert_eq!(pressed(&["down", "shift-down"], true), [[Received::Key("down", 32)], [Received::Key("down", 33)]]);
    }

    #[test]
    fn shortcuts_with_other_modifiers_keep_their_meaning() {
        assert_eq!(
            received(&["delete", "insert", "ctrl-alt-y", "ctrl-shift-insert"]),
            [vec![Received::Key("delete", 0)], vec![], vec![], vec![]]
        );
    }
}
