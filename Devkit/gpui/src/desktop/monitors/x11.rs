use super::{Changes, LoomArea, LoomMonitor, Named};
use std::{env, sync::Arc, thread};
use x11rb::{
    connection::Connection,
    errors::ReplyError,
    protocol::{
        Event,
        randr::{ConnectionExt as _, ModeFlag, ModeInfo, MonitorInfo, NotifyMask},
        xproto::{Atom, AtomEnum, ChangeWindowAttributesAux, ConnectionExt as _, EventMask, Window},
    },
    resource_manager,
    rust_connection::RustConnection,
};

pub struct Screen {
    connection: Arc<RustConnection>,
    root: Window,
}

fn area(x: i16, y: i16, width: u16, height: u16) -> LoomArea {
    LoomArea { x: x.into(), y: y.into(), width: width.into(), height: height.into() }
}

fn logical(area: LoomArea, scale: f64) -> LoomArea {
    LoomArea { x: area.x / scale, y: area.y / scale, width: area.width / scale, height: area.height / scale }
}

fn overlap(a: LoomArea, b: LoomArea) -> f64 {
    let width = (a.x + a.width).min(b.x + b.width) - a.x.max(b.x);
    let height = (a.y + a.height).min(b.y + b.height) - a.y.max(b.y);
    width.max(0.) * height.max(0.)
}

fn largest(areas: impl Iterator<Item = LoomArea>, target: LoomArea) -> Option<usize> {
    areas
        .map(|a| overlap(a, target))
        .enumerate()
        .filter(|(_, shared)| *shared > 0.)
        .max_by(|a, b| a.1.total_cmp(&b.1).then(b.0.cmp(&a.0)))
        .map(|(index, _)| index)
}

fn rate(mode: &ModeInfo) -> f64 {
    let mut lines = f64::from(mode.vtotal);
    if mode.mode_flags.contains(ModeFlag::DOUBLE_SCAN) {
        lines *= 2.;
    }
    if mode.mode_flags.contains(ModeFlag::INTERLACE) {
        lines /= 2.;
    }
    let total = f64::from(mode.htotal) * lines;
    if total > 0. { f64::from(mode.dot_clock) / total } else { 0. }
}

fn density(monitor: &MonitorInfo) -> Option<f64> {
    let millimeters = f64::from(monitor.width_in_millimeters) * f64::from(monitor.height_in_millimeters);
    if millimeters <= 0. {
        return None;
    }
    let per_inch = (f64::from(monitor.width) * f64::from(monitor.height) / millimeters).sqrt() * 25.4;
    let scale = (per_inch / 96. * 12.).round() / 12.;
    Some(if (1. ..=20.).contains(&scale) { scale } else { 1. })
}

fn areas(cardinals: &[u32]) -> Vec<LoomArea> {
    let rects = cardinals.as_chunks::<4>().0;
    rects.iter().map(|[x, y, w, h]| LoomArea { x: (*x as i32).into(), y: (*y as i32).into(), width: (*w).into(), height: (*h).into() }).collect()
}

fn work(monitor: LoomArea, alone: bool, own: &[LoomArea], shared: Option<LoomArea>) -> LoomArea {
    largest(own.iter().copied(), monitor).map(|index| own[index]).or(shared.filter(|_| alone)).unwrap_or(monitor)
}

impl Screen {
    fn atom(&self, name: &str) -> Result<Atom, ReplyError> {
        Ok(self.connection.intern_atom(false, name.as_bytes())?.reply()?.atom)
    }

    fn cardinals(&self, name: &str) -> Result<Vec<u32>, ReplyError> {
        let reply = self.connection.get_property(false, self.root, self.atom(name)?, AtomEnum::CARDINAL, 0, 1024)?.reply()?;
        Ok(reply.value32().map(Iterator::collect).unwrap_or_default())
    }

    fn scale(&self, monitors: &[MonitorInfo]) -> f64 {
        let given = env::var("GPUI_X11_SCALE_FACTOR").ok().filter(|text| !text.is_empty());
        if let Some(scale) = given.as_ref().and_then(|text| text.parse::<f64>().ok()).filter(|s| s.is_finite() && *s > 0.) {
            return scale;
        }
        let dpi = given.is_none().then(|| resource_manager::new_from_default(&*self.connection).ok()?.get_value::<f64>("Xft.dpi", "Xft.dpi").ok()?);
        if let Some(dpi) = dpi.flatten().filter(|d| d.is_finite() && *d > 0.) {
            return dpi / 96.;
        }
        let measured = monitors.iter().find(|m| m.primary && density(m).is_some()).or(monitors.iter().find(|m| density(m).is_some()));
        measured.and_then(density).unwrap_or(1.)
    }

    fn refresh(&self, monitor: &MonitorInfo, modes: &[ModeInfo]) -> Result<f64, ReplyError> {
        let mut best = 0.;
        for output in &monitor.outputs {
            let crtc = self.connection.randr_get_output_info(*output, x11rb::CURRENT_TIME)?.reply()?.crtc;
            if crtc != 0 {
                let mode = self.connection.randr_get_crtc_info(crtc, x11rb::CURRENT_TIME)?.reply()?.mode;
                best = modes.iter().find(|m| m.id == mode).map_or(best, |m| rate(m).max(best));
            }
        }
        Ok(best)
    }

    pub fn monitors(&self) -> Result<Vec<Named>, ReplyError> {
        let found = self.connection.randr_get_monitors(self.root, true)?.reply()?.monitors;
        let modes = self.connection.randr_get_screen_resources_current(self.root)?.reply()?.modes;
        let scale = self.scale(&found);
        let desktop = self.cardinals("_NET_CURRENT_DESKTOP")?.first().copied().unwrap_or(0);
        let own = areas(&self.cardinals(&format!("_GTK_WORKAREAS_D{desktop}"))?);
        let shared = areas(&self.cardinals("_NET_WORKAREA")?).get(desktop as usize).copied();
        let bounds: Vec<_> = found.iter().map(|m| area(m.x, m.y, m.width, m.height)).collect();
        let mut monitors = Vec::new();
        for (index, info) in found.iter().enumerate() {
            let name = self.connection.get_atom_name(info.name)?.reply()?.name;
            let monitor = LoomMonitor {
                bounds: logical(bounds[index], scale),
                work: logical(work(bounds[index], found.len() == 1, &own, shared), scale),
                scale,
                refresh: self.refresh(info, &modes).unwrap_or(0.),
                primary: info.primary,
            };
            monitors.push((String::from_utf8_lossy(&name).into_owned(), monitor));
        }
        Ok(monitors)
    }

    fn follow(&self, changes: &Changes) -> Result<(), ReplyError> {
        let mask = NotifyMask::SCREEN_CHANGE | NotifyMask::CRTC_CHANGE | NotifyMask::OUTPUT_CHANGE;
        self.connection.randr_select_input(self.root, mask)?.check()?;
        let events = ChangeWindowAttributesAux::new().event_mask(EventMask::PROPERTY_CHANGE | EventMask::STRUCTURE_NOTIFY);
        self.connection.change_window_attributes(self.root, &events)?.check()?;
        let watched = [self.atom("_NET_WORKAREA")?, self.atom("_NET_CURRENT_DESKTOP")?, AtomEnum::RESOURCE_MANAGER.into()];
        let (connection, changes) = (Arc::clone(&self.connection), changes.clone());
        let follow = move || {
            while let Ok(event) = connection.wait_for_event() {
                let relevant = match event {
                    Event::RandrNotify(_) | Event::RandrScreenChangeNotify(_) | Event::ConfigureNotify(_) => true,
                    Event::PropertyNotify(e) => watched.contains(&e.atom),
                    _ => false,
                };
                if relevant && changes.unbounded_send(()).is_err() {
                    break;
                }
            }
        };
        let _ = thread::Builder::new().name("loom-monitors".into()).spawn(follow);
        Ok(())
    }
}

pub fn connect(changes: Changes) -> Option<Screen> {
    let (connection, index) = RustConnection::connect(None).ok()?;
    let root = connection.setup().roots.get(index)?.root;
    let version = connection.randr_query_version(1, 5).ok()?.reply().ok()?;
    if (version.major_version, version.minor_version) < (1, 5) {
        return None;
    }
    let screen = Screen { connection: Arc::new(connection), root };
    screen.monitors().ok()?;
    screen.follow(&changes).ok()?;
    Some(screen)
}

#[cfg(test)]
mod tests {
    use super::{LoomArea, ModeInfo, MonitorInfo, areas, density, largest, logical, rate, work};
    use x11rb::protocol::randr::ModeFlag;

    const LEFT: LoomArea = LoomArea { x: 0., y: 0., width: 1920., height: 1080. };
    const RIGHT: LoomArea = LoomArea { x: 1920., y: 0., width: 2560., height: 1440. };

    #[test]
    fn an_area_belongs_to_the_monitor_with_most_of_it() {
        let window = |x| LoomArea { x, y: 100., width: 1000., height: 600. };
        assert_eq!(largest([LEFT, RIGHT].into_iter(), window(1320.)), Some(0));
        assert_eq!(largest([LEFT, RIGHT].into_iter(), window(1520.)), Some(1));
        assert_eq!(largest([LEFT, RIGHT].into_iter(), window(1420.)), Some(0));
        assert_eq!(largest([LEFT, RIGHT].into_iter(), window(9000.)), None);
    }

    #[test]
    fn a_shared_work_area_is_used_only_for_a_single_monitor() {
        let own = areas(&[0, 32, 1920, 1048, 1920, 0, 2560, 1440, 7]);
        assert_eq!(own.len(), 2);
        assert_eq!(work(LEFT, false, &own, None), own[0]);
        assert_eq!(work(RIGHT, false, &own, None), RIGHT);
        let shared = LoomArea { y: 32., height: 1048., ..LEFT };
        assert_eq!(work(LEFT, true, &[], Some(shared)), shared);
        assert_eq!(work(LEFT, false, &[], Some(shared)), LEFT);
    }

    #[test]
    fn neighbors_still_touch_after_scaling() {
        let (left, right) = (logical(LEFT, 1.5), logical(RIGHT, 1.5));
        assert_eq!((left.width, left.height), (1280., 720.));
        assert_eq!(left.x + left.width, right.x);
    }

    #[test]
    fn negative_positions_survive_the_unsigned_property() {
        assert_eq!(areas(&[(-1920i32).cast_unsigned(), 0, 1920, 1080])[0].x, -1920.);
    }

    #[test]
    fn the_refresh_rate_follows_the_mode_flags() {
        let mut mode = ModeInfo { dot_clock: 148_500_000, htotal: 2200, vtotal: 1125, ..ModeInfo::default() };
        assert_eq!(rate(&mode), 60.);
        mode.mode_flags = ModeFlag::INTERLACE;
        assert_eq!(rate(&mode), 120.);
        mode.mode_flags = ModeFlag::DOUBLE_SCAN;
        assert_eq!(rate(&mode), 30.);
        assert_eq!(rate(&ModeInfo::default()), 0.);
    }

    #[test]
    fn the_density_is_rounded_to_twelfths() {
        let sized = |width, height, mm: (u32, u32)| {
            density(&MonitorInfo { width, height, width_in_millimeters: mm.0, height_in_millimeters: mm.1, ..MonitorInfo::default() })
        };
        assert_eq!(sized(3840, 2160, (597, 336)), Some(1.6666666666666667));
        assert_eq!(sized(1920, 1080, (600, 340)), Some(1.));
        assert_eq!(sized(1920, 1080, (0, 0)), None);
    }
}
