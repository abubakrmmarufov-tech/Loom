use super::{access, drops, field, media, pinch, stage, text, window};
use std::cell::Cell;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Snapshot {
    pub live: u32,
    pub frames: u32,
    pub redraws: u32,
    pub skipped: u32,
    pub unchanged: u32,
    pub width: f32,
    pub height: f32,
    pub items: u32,
    pub texts: u32,
    pub images: u32,
    pub visible: bool,
    pub lost: bool,
}

thread_local! {
    static LIVE: Cell<u32> = const { Cell::new(0) };
    static FRAMES: Cell<u32> = const { Cell::new(0) };
    static REDRAWS: Cell<u32> = const { Cell::new(0) };
    static SKIPPED: Cell<u32> = const { Cell::new(0) };
    static UNCHANGED: Cell<u32> = const { Cell::new(0) };
    static WIDTH: Cell<f32> = const { Cell::new(0.) };
    static HEIGHT: Cell<f32> = const { Cell::new(0.) };
    static ITEMS: Cell<u32> = const { Cell::new(0) };
    static VISIBLE: Cell<bool> = const { Cell::new(true) };
    static LOST: Cell<bool> = const { Cell::new(false) };
    static HOLD: Cell<bool> = const { Cell::new(false) };
}

pub fn opened() {
    LIVE.set(LIVE.get() + 1);
    LOST.set(false);
    VISIBLE.set(true);
    HOLD.set(false);
}

pub fn closed() {
    LIVE.set(LIVE.get().saturating_sub(1));
    if LIVE.get() == 0 {
        recycle();
    }
}

pub fn recycle() {
    FRAMES.set(0);
    REDRAWS.set(0);
    SKIPPED.set(0);
    UNCHANGED.set(0);
    WIDTH.set(0.);
    HEIGHT.set(0.);
    ITEMS.set(0);
    VISIBLE.set(true);
    LOST.set(false);
    HOLD.set(false);
    text::reset();
    media::reset();
    field::reset();
    drops::reset();
    access::reset();
    pinch::reset();
    stage::reset();
    window::forget();
}

pub fn set_visible(visible: bool) {
    VISIBLE.set(visible);
    if visible {
        HOLD.set(false);
    }
}

pub fn visible() -> bool {
    VISIBLE.get()
}

pub fn live() -> u32 {
    LIVE.get()
}

pub fn request_redraw() -> bool {
    REDRAWS.set(REDRAWS.get() + 1);
    if !VISIBLE.get() || LOST.get() {
        HOLD.set(true);
        SKIPPED.set(SKIPPED.get() + 1);
        return false;
    }
    true
}

pub fn measure(width: f32, height: f32) -> bool {
    WIDTH.set(width);
    HEIGHT.set(height);
    if width < 1. || height < 1. {
        LOST.set(true);
        HOLD.set(true);
        SKIPPED.set(SKIPPED.get() + 1);
        ITEMS.set(0);
        return false;
    }
    if LOST.get() {
        LOST.set(false);
    }
    VISIBLE.get()
}

pub fn unchanged() {
    UNCHANGED.set(UNCHANGED.get() + 1);
}

pub fn painted(items: u32) {
    FRAMES.set(FRAMES.get() + 1);
    ITEMS.set(items);
}

pub fn snapshot() -> Snapshot {
    Snapshot {
        live: LIVE.get(),
        frames: FRAMES.get(),
        redraws: REDRAWS.get(),
        skipped: SKIPPED.get(),
        unchanged: UNCHANGED.get(),
        width: WIDTH.get(),
        height: HEIGHT.get(),
        items: ITEMS.get(),
        texts: text::count(),
        images: media::count(),
        visible: VISIBLE.get(),
        lost: LOST.get(),
    }
}
