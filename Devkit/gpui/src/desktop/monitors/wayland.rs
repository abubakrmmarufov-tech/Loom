use super::{Changes, LoomArea, LoomMonitor, Named};
use std::{
    sync::{Arc, Mutex, PoisonError},
    thread,
};
use wayland_client::{
    Connection, Dispatch, Proxy, QueueHandle, WEnum,
    protocol::{
        wl_output::{self, Transform, WlOutput},
        wl_registry::{self, WlRegistry},
    },
};
use wayland_protocols::xdg::xdg_output::zv1::client::{
    zxdg_output_manager_v1::{self, ZxdgOutputManagerV1},
    zxdg_output_v1::{self, ZxdgOutputV1},
};

pub struct Outputs(Arc<Mutex<Vec<Named>>>);

impl Outputs {
    pub fn monitors(&self) -> Vec<Named> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner).clone()
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
struct Description {
    name: String,
    model: String,
    position: (i32, i32),
    mode: (i32, i32),
    refresh: i32,
    sideways: bool,
    scale: i32,
    logical_position: Option<(i32, i32)>,
    logical_size: Option<(i32, i32)>,
}

impl Description {
    fn monitor(&self) -> Option<Named> {
        let (width, height) = if self.sideways { (self.mode.1, self.mode.0) } else { self.mode };
        if width <= 0 || height <= 0 {
            return None;
        }
        let whole = f64::from(self.scale.max(1));
        let (size, scale) = match self.logical_size {
            Some((w, h)) if w > 0 && h > 0 => {
                let exact = f64::from(width) / f64::from(w);
                ((f64::from(w), f64::from(h)), nearest(exact, f64::from(w)))
            }
            _ => ((f64::from(width) / whole, f64::from(height) / whole), whole),
        };
        let (x, y) = self.logical_position.unwrap_or(self.position);
        let bounds = LoomArea { x: x.into(), y: y.into(), width: size.0, height: size.1 };
        let monitor = LoomMonitor {
            bounds,
            work: bounds,
            scale,
            refresh: f64::from(self.refresh) / 1000.,
            primary: false,
        };
        let name = if self.name.is_empty() { &self.model } else { &self.name };
        Some((name.clone(), monitor))
    }
}

fn nearest(scale: f64, width: f64) -> f64 {
    let slack = scale / width;
    [4., 120.]
        .into_iter()
        .map(|steps| (scale * steps).round() / steps)
        .find(|rounded| (rounded - scale).abs() <= slack)
        .unwrap_or(scale)
}

struct Entry {
    global: u32,
    output: WlOutput,
    extra: Option<ZxdgOutputV1>,
    description: Description,
}

struct State {
    manager: Option<ZxdgOutputManagerV1>,
    entries: Vec<Entry>,
    published: Arc<Mutex<Vec<Named>>>,
    changes: Changes,
}

impl State {
    fn publish(&self) {
        let next: Vec<Named> = self.entries.iter().filter_map(|e| e.description.monitor()).collect();
        let mut published = self.published.lock().unwrap_or_else(PoisonError::into_inner);
        if *published != next {
            *published = next;
            let _ = self.changes.unbounded_send(());
        }
    }

    fn describe(&mut self, queue: &QueueHandle<Self>) {
        let Some(manager) = &self.manager else { return };
        for entry in self.entries.iter_mut().filter(|e| e.extra.is_none()) {
            entry.extra = Some(manager.get_xdg_output(&entry.output, queue, entry.global));
        }
    }

    fn edit(&mut self, global: u32, change: impl FnOnce(&mut Description)) {
        if let Some(entry) = self.entries.iter_mut().find(|e| e.global == global) {
            change(&mut entry.description);
        }
    }
}

impl Dispatch<WlRegistry, ()> for State {
    fn event(state: &mut Self, registry: &WlRegistry, event: wl_registry::Event, _: &(), _: &Connection, queue: &QueueHandle<Self>) {
        match event {
            wl_registry::Event::Global { name, interface, version } => {
                if interface == WlOutput::interface().name {
                    let output = registry.bind(name, version.min(4), queue, name);
                    state.entries.push(Entry { global: name, output, extra: None, description: Description::default() });
                } else if interface == ZxdgOutputManagerV1::interface().name {
                    state.manager = Some(registry.bind(name, version.min(3), queue, ()));
                }
                state.describe(queue);
            }
            wl_registry::Event::GlobalRemove { name } => {
                let Some(index) = state.entries.iter().position(|e| e.global == name) else { return };
                let entry = state.entries.remove(index);
                if let Some(extra) = entry.extra {
                    extra.destroy();
                }
                if entry.output.version() >= wl_output::REQ_RELEASE_SINCE {
                    entry.output.release();
                }
                state.publish();
            }
            _ => {}
        }
    }
}

impl Dispatch<WlOutput, u32> for State {
    fn event(state: &mut Self, _: &WlOutput, event: wl_output::Event, global: &u32, _: &Connection, _: &QueueHandle<Self>) {
        match event {
            wl_output::Event::Name { name } => state.edit(*global, |d| d.name = name),
            wl_output::Event::Scale { factor } => state.edit(*global, |d| d.scale = factor),
            wl_output::Event::Geometry { x, y, make, model, transform, .. } => state.edit(*global, |d| {
                d.position = (x, y);
                d.model = format!("{make} {model}");
                d.sideways = matches!(
                    transform,
                    WEnum::Value(Transform::_90 | Transform::_270 | Transform::Flipped90 | Transform::Flipped270)
                );
            }),
            wl_output::Event::Mode { flags: WEnum::Value(flags), width, height, refresh } if flags.contains(wl_output::Mode::Current) => {
                state.edit(*global, |d| {
                    d.mode = (width, height);
                    d.refresh = refresh;
                });
            }
            wl_output::Event::Done => state.publish(),
            _ => {}
        }
    }
}

impl Dispatch<ZxdgOutputManagerV1, ()> for State {
    fn event(_: &mut Self, _: &ZxdgOutputManagerV1, _: zxdg_output_manager_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
}

impl Dispatch<ZxdgOutputV1, u32> for State {
    fn event(state: &mut Self, extra: &ZxdgOutputV1, event: zxdg_output_v1::Event, global: &u32, _: &Connection, _: &QueueHandle<Self>) {
        match event {
            zxdg_output_v1::Event::LogicalPosition { x, y } => state.edit(*global, |d| d.logical_position = Some((x, y))),
            zxdg_output_v1::Event::LogicalSize { width, height } => state.edit(*global, |d| d.logical_size = Some((width, height))),
            zxdg_output_v1::Event::Name { name } => state.edit(*global, |d| {
                if d.name.is_empty() {
                    d.name = name;
                }
            }),
            zxdg_output_v1::Event::Done if extra.version() < 3 => state.publish(),
            _ => {}
        }
    }
}

pub fn connect(changes: Changes) -> Option<Outputs> {
    let connection = Connection::connect_to_env().ok()?;
    let mut queue = connection.new_event_queue();
    connection.display().get_registry(&queue.handle(), ());
    let published = Arc::default();
    let mut state = State { manager: None, entries: Vec::new(), published: Arc::clone(&published), changes };
    for _ in 0..3 {
        queue.roundtrip(&mut state).ok()?;
    }
    thread::Builder::new()
        .name("loom-monitors".into())
        .spawn(move || while queue.blocking_dispatch(&mut state).is_ok() {})
        .ok()?;
    Some(Outputs(published))
}

#[cfg(test)]
mod tests {
    use super::Description;

    fn described(mode: (i32, i32), logical: Option<(i32, i32)>, scale: i32, sideways: bool) -> (f64, f64, f64) {
        let output = Description { name: "DP-1".into(), mode, logical_size: logical, scale, sideways, ..Description::default() };
        let monitor = output.monitor().unwrap().1;
        (monitor.bounds.width, monitor.bounds.height, monitor.scale)
    }

    #[test]
    fn a_fractional_scale_comes_from_the_logical_size() {
        assert_eq!(described((3840, 2160), Some((2560, 1440)), 2, false), (2560., 1440., 1.5));
        assert_eq!(described((3840, 2160), Some((2194, 1234)), 2, false), (2194., 1234., 1.75));
        assert_eq!(described((2560, 1600), Some((1920, 1200)), 2, false), (1920., 1200., 4. / 3.));
        assert_eq!(described((1920, 1080), Some((1920, 1080)), 1, false), (1920., 1080., 1.));
    }

    #[test]
    fn a_turned_monitor_swaps_its_sides() {
        assert_eq!(described((3840, 2160), Some((1080, 1920)), 2, true), (1080., 1920., 2.));
        assert_eq!(described((3840, 2160), None, 2, true), (1080., 1920., 2.));
    }

    #[test]
    fn missing_values_fall_back() {
        assert_eq!(described((1920, 1080), None, 0, false), (1920., 1080., 1.));
        assert_eq!(described((1920, 1080), Some((0, 0)), 1, false), (1920., 1080., 1.));
        assert!(Description::default().monitor().is_none());
        let unnamed = Description { model: "Dell U2720Q".into(), mode: (1, 1), ..Description::default() };
        assert_eq!(unnamed.monitor().unwrap().0, "Dell U2720Q");
    }
}
