use super::window::settle;
use gpui::{PinchEvent, TouchPhase, Window};
use safer_ffi::prelude::*;
use std::cell::Cell;

type Hook = extern "C" fn(u32, f32, f32, f32);

const BEGAN: u32 = 0;
const CHANGED: u32 = 1;
const ENDED: u32 = 2;
const CANCELLED: u32 = 3;

const RELATIVE: bool = cfg!(target_os = "macos");

thread_local! {
    static HOOK: Cell<Option<Hook>> = const { Cell::new(None) };
    static SCALE: Cell<f32> = const { Cell::new(1.) };
}

fn magnification(delta: f32, scale: f32, relative: bool) -> (f32, f32) {
    let next = if relative { scale * (1. + delta) } else { scale + delta };
    if next.is_finite() && next > 0. { (next / scale - 1., next) } else { (0., scale) }
}

pub fn listen(window: &mut Window) {
    window.on_mouse_event(|e: &PinchEvent, phase, window, cx| {
        let Some(hook) = HOOK.get().filter(|_| phase.bubble()) else { return };
        let kind = match e.phase {
            TouchPhase::Started => BEGAN,
            TouchPhase::Moved => CHANGED,
            TouchPhase::Ended => ENDED,
            TouchPhase::Cancelled => CANCELLED,
        };
        let from = if kind == BEGAN { 1. } else { SCALE.get() };
        let (change, scale) = magnification(e.delta, from, RELATIVE);
        SCALE.set(if kind >= ENDED { 1. } else { scale });
        hook(kind, e.position.x.into(), e.position.y.into(), change);
        settle(window, cx);
    });
}

pub fn reset() {
    SCALE.set(1.);
}

#[ffi_export]
pub fn loom_host_on_pinch(change: extern "C" fn(u32, f32, f32, f32)) {
    HOOK.set(Some(change));
}

#[cfg(test)]
mod tests {
    use super::magnification;

    #[test]
    fn steps_multiply_to_the_scale_of_the_fingers() {
        for relative in [true, false] {
            let (mut scale, mut product) = (1., 1.);
            for delta in [0.25, 0.5, -0.75, 0.] {
                let (change, next) = magnification(delta, scale, relative);
                product *= 1. + change;
                scale = next;
            }
            assert!((product - scale).abs() < 1e-5);
        }
        assert_eq!(magnification(-1., 1., false), (0., 1.));
        assert_eq!(magnification(f32::NAN, 2., true), (0., 2.));
    }

    #[test]
    fn reset_clears_active_pinch_scale_on_surface_recycle() {
        super::SCALE.set(2.5);
        crate::desktop::surface::recycle();
        assert_eq!(super::SCALE.get(), 1.);
    }
}
