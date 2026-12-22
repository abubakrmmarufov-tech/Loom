use futures::{StreamExt, channel::mpsc};
use gpui::App;
use safer_ffi::prelude::*;
use std::{
    cell::Cell,
    sync::{LazyLock, Mutex, PoisonError},
    time::Duration,
};

mod wayland;
mod x11;

const SETTLE: Duration = Duration::from_millis(100);

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LoomArea {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LoomMonitor {
    bounds: LoomArea,
    work: LoomArea,
    scale: f64,
    refresh: f64,
    primary: bool,
}

type Named = (String, LoomMonitor);

enum Session {
    Wayland(wayland::Outputs),
    X11(x11::Screen),
}

type Changes = mpsc::UnboundedSender<()>;

struct Watched {
    session: Session,
    changes: Option<mpsc::UnboundedReceiver<()>>,
}

static WATCHED: LazyLock<Mutex<Option<Watched>>> = LazyLock::new(|| Mutex::new(connect()));

thread_local! {
    static CHANGED: Cell<Option<extern "C" fn()>> = const { Cell::new(None) };
}

fn connect() -> Option<Watched> {
    let (sender, changes) = mpsc::unbounded();
    let session = match wayland::connect(sender.clone()) {
        Some(outputs) => Session::Wayland(outputs),
        None => Session::X11(x11::connect(sender)?),
    };
    Some(Watched { session, changes: Some(changes) })
}

fn watched<T>(f: impl FnOnce(&mut Watched) -> T) -> Option<T> {
    WATCHED.lock().unwrap_or_else(PoisonError::into_inner).as_mut().map(f)
}

fn monitors() -> Vec<Named> {
    watched(|w| match &w.session {
        Session::Wayland(outputs) => outputs.monitors(),
        Session::X11(screen) => screen.monitors().unwrap_or_default(),
    })
    .unwrap_or_default()
}

pub fn watch(cx: &mut App) {
    let Some(changed) = CHANGED.get() else { return };
    let Some(mut changes) = watched(|w| w.changes.take()).flatten() else { return };
    cx.spawn(async move |cx| {
        while changes.next().await.is_some() {
            cx.background_executor().timer(SETTLE).await;
            while changes.try_recv().is_ok() {}
            changed();
        }
    })
    .detach();
}

#[ffi_export]
pub fn loom_monitors_observe(changed: extern "C" fn()) -> bool {
    CHANGED.set(Some(changed));
    watched(|_| ()).is_some()
}

#[ffi_export]
pub fn loom_monitors_list(monitor: extern "C" fn(char_p::Raw, LoomMonitor)) {
    for (name, value) in monitors() {
        if let Ok(name) = char_p::Box::try_from(name) {
            monitor(name.as_ref().into(), value);
        }
    }
}
