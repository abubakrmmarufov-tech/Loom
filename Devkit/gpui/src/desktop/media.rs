use super::stage::{self, corners, rect};
use futures::channel::mpsc::{UnboundedReceiver, UnboundedSender, unbounded};
use gpui::{App, BgraImage, Bounds, Corners, ImageFrame, Pixels, RenderImage, Window};
use loom_media::{loom_media_close, loom_media_duration, loom_media_frame_at, loom_media_height, loom_media_open_path, loom_media_width};
use safer_ffi::prelude::*;
use std::{
    cell::RefCell,
    collections::{HashMap, HashSet},
    sync::{
        Arc, Condvar, LazyLock, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc::{Receiver, Sender, channel},
    },
    time::Duration,
};

const WORKERS: usize = 4;
const TICK: f64 = 1. / 60.;

struct Pixmap {
    width: u32,
    height: u32,
    data: PixmapData,
}

enum PixmapData {
    Rgba { bytes: Vec<u8>, has_alpha: bool },
    Opaque(Arc<RenderImage>),
}

impl Pixmap {
    fn from_rgba(width: u32, height: u32, bytes: Vec<u8>) -> Self {
        Self { width, height, data: PixmapData::Rgba { bytes, has_alpha: false } }
    }

    fn share_if_opaque(&mut self) -> Option<Arc<RenderImage>> {
        let (bytes, has_alpha) = match &mut self.data {
            PixmapData::Rgba { bytes, has_alpha } => (bytes, has_alpha),
            PixmapData::Opaque(image) => return Some(Arc::clone(image)),
        };
        if *has_alpha || bytes.chunks_exact(4).any(|pixel| pixel[3] != 255) {
            *has_alpha = true;
            return None;
        }
        let mut bgra = std::mem::take(bytes);
        for pixel in bgra.chunks_exact_mut(4) {
            pixel.swap(0, 2);
        }
        let frame = ImageFrame::from_bgra(self.width, self.height, bgra, Duration::ZERO).ok()?;
        let image = Arc::new(RenderImage::from_frames([frame]));
        self.data = PixmapData::Opaque(Arc::clone(&image));
        Some(image)
    }
}

enum Job {
    Open(u64, u32, String),
    Frame(u64, u32, u64, i64),
}

enum Done {
    Opened(u64, u32, u64),
    Frame(u64, u32, i64, Option<Pixmap>),
}

struct Pool {
    jobs: Mutex<Sender<Job>>,
    done: Mutex<(usize, Vec<Done>)>,
    changed: Condvar,
    notify: Mutex<Option<UnboundedSender<()>>>,
}

static POOL: LazyLock<Pool> = LazyLock::new(|| {
    let (send, receive) = channel();
    let receive = Arc::new(Mutex::new(receive));
    for _ in 0..WORKERS {
        let receive = receive.clone();
        std::thread::spawn(move || work(&receive));
    }
    Pool { jobs: Mutex::new(send), done: Mutex::default(), changed: Condvar::new(), notify: Mutex::new(None) }
});

static FAILED: AtomicBool = AtomicBool::new(false);
static GENERATION: AtomicU64 = AtomicU64::new(0);

fn work(jobs: &Mutex<Receiver<Job>>) {
    loop {
        let Ok(job) = jobs.lock().map_err(|_| ()).and_then(|j| j.recv().map_err(|_| ())) else { return };
        let mut done = match job {
            Job::Open(generation, id, path) => (generation == GENERATION.load(Ordering::Acquire))
                .then(|| Done::Opened(generation, id, loom_media_open_path(path.as_bytes().into()))),
            Job::Frame(generation, id, media, tick) => (generation == GENERATION.load(Ordering::Acquire))
                .then(|| Done::Frame(generation, id, tick, frame(media, tick as f64 * TICK))),
        };
        let mut stale_handle = 0;
        if let Ok(mut state) = POOL.done.lock() {
            state.0 -= 1;
            if let Some(result) = done.take() {
                let current = GENERATION.load(Ordering::Acquire);
                match result {
                    Done::Opened(generation, _, handle) if generation != current => stale_handle = handle,
                    Done::Frame(generation, _, _, _) if generation != current => {}
                    result => state.1.push(result),
                }
            }
        }
        if stale_handle != 0 {
            loom_media_close(stale_handle);
        }
        POOL.changed.notify_all();
        if let Ok(notify) = POOL.notify.lock()
            && let Some(notify) = notify.as_ref()
        {
            let _ = notify.unbounded_send(());
        }
    }
}

fn frame(media: u64, seconds: f64) -> Option<Pixmap> {
    let (width, height) = (loom_media_width(media), loom_media_height(media));
    let mut data = vec![0; width as usize * height as usize * 4];
    if !loom_media_frame_at(media, seconds, data.as_mut_slice().into()) {
        return None;
    }
    Some(Pixmap::from_rgba(width, height, data))
}

fn submit(job: Job) {
    if let Ok(mut state) = POOL.done.lock() {
        state.0 += 1;
    }
    if POOL.jobs.lock().is_ok_and(|jobs| jobs.send(job).is_err()) {
        FAILED.store(true, Ordering::Relaxed);
    }
}

pub fn notify() -> UnboundedReceiver<()> {
    let (send, receive) = unbounded();
    if let Ok(mut notify) = POOL.notify.lock() {
        *notify = Some(send);
    }
    receive
}

#[cfg(feature = "capture")]
pub fn wait() -> bool {
    let Ok(state) = POOL.done.lock() else { return false };
    let busy = state.0 > 0 || !state.1.is_empty();
    if FAILED.load(Ordering::Relaxed) || !busy {
        return false;
    }
    POOL.changed.wait_timeout_while(state, Duration::from_secs(20), |s| s.0 > 0).is_ok_and(|(_, late)| !late.timed_out())
}

#[derive(Default)]
struct Media {
    handle: u64,
    failed: bool,
    duration: f64,
    size: (u32, u32),
    wanted: Option<i64>,
    tick: i64,
    pixels: Option<Pixmap>,
    prepared: HashMap<(u32, u8), Arc<RenderImage>>,
    used: HashSet<(u32, u8)>,
    painted: bool,
    idle: u32,
}

#[derive(Default)]
struct Store {
    generation: u64,
    items: Vec<Media>,
    paths: HashMap<String, u32>,
    retired: Vec<Arc<RenderImage>>,
}

thread_local! {
    static STORE: RefCell<Store> = RefCell::default();
}

pub struct Draw {
    pub bounds: Bounds<Pixels>,
    image: Bounds<Pixels>,
    radii: Corners<Pixels>,
    data: Arc<RenderImage>,
}

impl PartialEq for Draw {
    fn eq(&self, other: &Self) -> bool {
        self.bounds == other.bounds && self.image == other.image && self.radii == other.radii && Arc::ptr_eq(&self.data, &other.data)
    }
}

impl Draw {
    pub fn paint(&self, window: &mut Window) {
        if let Err(e) = window.paint_image(self.bounds, self.image, self.radii, self.data.clone(), 0, false) {
            eprintln!("Loom image: {e}");
        }
    }
}

pub fn count() -> u32 {
    STORE.with_borrow(|s| s.items.len() as u32)
}

#[cfg(test)]
pub fn cpu_bytes() -> usize {
    STORE.with_borrow(|s| {
        s.items.iter().fold(0, |sum, media| {
            let Some(pixmap) = &media.pixels else { return sum };
            let copies = media.prepared.values().filter(|image| {
                !matches!(&pixmap.data, PixmapData::Opaque(original) if Arc::ptr_eq(original, image))
            }).count();
            sum + crate::budget::pixmap_bytes(pixmap.width, pixmap.height) * (1 + copies)
        })
    })
}

pub fn reset() {
    let next = GENERATION.fetch_add(1, Ordering::AcqRel) + 1;
    STORE.with_borrow_mut(|s| {
        s.generation = next;
        for media in s.items.drain(..) {
            if media.handle != 0 {
                loom_media_close(media.handle);
            }
        }
        s.paths.clear();
        s.retired.clear();
    });
    let stale = POOL.done.lock().map(|mut s| std::mem::take(&mut s.1)).unwrap_or_default();
    for result in stale {
        if let Done::Opened(_, _, handle) = result
            && handle != 0
        {
            loom_media_close(handle);
        }
    }
}

fn apply(done: Vec<Done>) -> Vec<Arc<RenderImage>> {
    STORE.with_borrow_mut(|s| {
        for result in done {
            match result {
                Done::Opened(generation, id, handle) => {
                    if generation != s.generation {
                        if handle != 0 {
                            loom_media_close(handle);
                        }
                        continue;
                    }
                    let Some(media) = s.items.get_mut(id as usize) else {
                        if handle != 0 {
                            loom_media_close(handle);
                        }
                        continue;
                    };
                    if media.handle != 0 && media.handle != handle {
                        loom_media_close(media.handle);
                    }
                    media.handle = handle;
                    media.failed = handle == 0;
                    media.duration = loom_media_duration(handle);
                    media.size = (loom_media_width(handle), loom_media_height(handle));
                }
                Done::Frame(generation, id, tick, pixels) => {
                    if generation != s.generation {
                        continue;
                    }
                    let Some(media) = s.items.get_mut(id as usize) else { continue };
                    media.wanted = None;
                    media.tick = tick;
                    if pixels.is_some() {
                        media.pixels = pixels;
                        s.retired.extend(media.prepared.drain().map(|(_, image)| image));
                        media.used.clear();
                    } else {
                        media.failed = media.pixels.is_none();
                    }
                }
            }
        }
        std::mem::take(&mut s.retired)
    })
}

fn retire_idle(store: &mut Store) {
    for media in &mut store.items {
        if media.painted {
            media.idle = 0;
            let stale: Vec<_> = media
                .prepared
                .keys()
                .copied()
                .filter(|key| !media.used.contains(key))
                .collect();
            for key in stale {
                if let Some(image) = media.prepared.remove(&key) {
                    store.retired.push(image);
                }
            }
        } else {
            media.idle = media.idle.saturating_add(1);
            if media.idle >= crate::budget::PREPARED_IDLE_SWEEPS {
                store
                    .retired
                    .extend(media.prepared.drain().map(|(_, image)| image));
            }
        }
        media.used.clear();
        media.painted = false;
    }
}

pub fn sweep(cx: &mut App, window: &mut Window) {
    let done = POOL.done.lock().map(|mut s| std::mem::take(&mut s.1)).unwrap_or_default();
    let mut retired = apply(done);
    STORE.with_borrow_mut(|s| {
        retire_idle(s);
        retired.extend(std::mem::take(&mut s.retired));
    });
    for image in retired {
        cx.drop_image(image, Some(window));
    }
}

fn prepare(pixels: &mut Pixmap, tint: u32, opacity: u8) -> Option<Arc<RenderImage>> {
    let [tr, tg, tb, ta] = tint.to_be_bytes();
    if ta == 0 && opacity == 255 && let Some(image) = pixels.share_if_opaque() {
        return Some(image);
    }
    let strength = u32::from(opacity) * if ta > 0 { u32::from(ta) } else { 255 } / 255;
    let (mut data, rgba) = match &pixels.data {
        PixmapData::Rgba { bytes, .. } => (bytes.clone(), true),
        PixmapData::Opaque(image) => (image.as_bytes(0)?.to_vec(), false),
    };
    if ta > 0 {
        let tinted: [[u8; 4]; 256] = std::array::from_fn(|alpha| {
            let alpha = alpha as u32;
            let channel = |color| (u32::from(color) * alpha / 255 * strength / 255) as u8;
            [channel(tb), channel(tg), channel(tr), (alpha * strength / 255) as u8]
        });
        for pixel in data.as_chunks_mut::<4>().0 {
            *pixel = tinted[usize::from(pixel[3])];
        }
    } else if rgba {
        for p in data.chunks_exact_mut(4) {
            if strength < 255 {
                for c in p.iter_mut() {
                    *c = (u32::from(*c) * strength / 255) as u8;
                }
            }
            p.swap(0, 2);
        }
    } else {
        for channel in &mut data {
            *channel = (u32::from(*channel) * strength / 255) as u8;
        }
    }
    let image = BgraImage::from_premultiplied_bgra(pixels.width, pixels.height, data).ok()?;
    Some(Arc::new(RenderImage::from_frames([ImageFrame { image, delay: Duration::ZERO }])))
}

fn open_path(path: &str) -> u32 {
    STORE.with_borrow_mut(|s| {
        if let Some(id) = s.paths.get(path) {
            return id + 1;
        }
        let id = s.items.len() as u32;
        s.items.push(Media::default());
        s.paths.insert(path.to_owned(), id);
        submit(Job::Open(s.generation, id, path.to_owned()));
        id + 1
    })
}

#[ffi_export]
pub fn loom_image_open(path: char_p::Ref<'_>) -> u32 {
    open_path(path.to_str())
}

fn read<T: Default>(id: u32, f: impl FnOnce(&Media) -> T) -> T {
    STORE.with_borrow(|s| s.items.get(id.wrapping_sub(1) as usize).map_or_else(T::default, f))
}

#[ffi_export]
pub fn loom_image_state(id: u32) -> u32 {
    read(id, |m| if m.failed { 2 } else { u32::from(m.handle != 0) })
}

#[ffi_export]
pub fn loom_image_width(id: u32) -> u32 {
    read(id, |m| m.size.0)
}

#[ffi_export]
pub fn loom_image_height(id: u32) -> u32 {
    read(id, |m| m.size.1)
}

#[ffi_export]
pub fn loom_image_duration(id: u32) -> f64 {
    read(id, |m| m.duration)
}

#[ffi_export]
pub fn loom_image_paint(
    id: u32,
    time: f64,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    ix: f32,
    iy: f32,
    iw: f32,
    ih: f32,
    a: f32,
    b: f32,
    c: f32,
    d: f32,
    tint: u32,
    opacity: f32,
) -> bool {
    let data = STORE.with_borrow_mut(|s| {
        let index = id.wrapping_sub(1);
        let media = s.items.get_mut(index as usize)?;
        if media.handle == 0 {
            return None;
        }
        let time = if media.duration > 0. && time.is_finite() { time.max(0.) % media.duration } else { 0. };
        let tick = (time / TICK).floor() as i64;
        if media.wanted.is_none() && !media.failed && (media.pixels.is_none() || media.tick != tick) {
            media.wanted = Some(tick);
            submit(Job::Frame(s.generation, index, media.handle, tick));
        }
        media.painted = true;
        media.idle = 0;
        let tint = if tint & 0xff == 0 { 0 } else { tint };
        let key = (tint, (opacity.clamp(0., 1.) * 255.).round() as u8);
        media.used.insert(key);
        if let Some(image) = media.prepared.get(&key) {
            return Some(image.clone());
        }
        let pixels = media.pixels.as_mut()?;
        let image = prepare(pixels, tint, key.1)?;
        if media.prepared.len() >= crate::budget::PREPARED_COPY_CAP {
            let neutral = if matches!(&pixels.data, PixmapData::Opaque(_)) {
                media.prepared.remove(&(0, 255))
            } else {
                None
            };
            s.retired.extend(media.prepared.drain().map(|(_, image)| image));
            if let Some(neutral) = neutral {
                media.prepared.insert((0, 255), neutral);
            }
        }
        media.prepared.insert(key, image.clone());
        Some(image)
    });
    let Some(data) = data else { return false };
    stage::image(Draw { bounds: rect(x, y, w, h), image: rect(ix, iy, iw, ih), radii: corners(a, b, c, d), data });
    true
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use gpui::RenderImage;
    use loom_media::loom_media_open_bytes;
    use std::{thread, time::Duration};

    const SAMPLE_PNG: &[u8] = include_bytes!("../../../media/fixtures/sample.png");
    static TEST_LOCK: Mutex<()> = Mutex::new(());

    pub fn exclusive() -> std::sync::MutexGuard<'static, ()> {
        TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn fixture() -> String {
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../media/fixtures/sample.png")
            .to_string_lossy()
            .into_owned()
    }

    fn drain() {
        let done = POOL
            .done
            .lock()
            .map(|mut s| std::mem::take(&mut s.1))
            .unwrap_or_default();
        let _ = apply(done);
    }

    fn wait_until(mut ready: impl FnMut() -> bool) {
        for _ in 0..200 {
            drain();
            if ready() {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
        panic!("media job timed out");
    }

    fn dummy_image(width: u32, height: u32) -> Arc<RenderImage> {
        let pixels = vec![0; crate::budget::pixmap_bytes(width, height)];
        let image = BgraImage::from_bgra(width, height, pixels).unwrap();
        Arc::new(RenderImage::from_frames([ImageFrame {
            image,
            delay: Duration::ZERO,
        }]))
    }

    fn open_sample() -> u64 {
        let handle = loom_media_open_bytes(SAMPLE_PNG.into());
        assert_ne!(handle, 0);
        assert!(loom_media_width(handle) > 0);
        handle
    }

    #[test]
    fn reset_closes_open_and_pending_handles() {
        let _guard = exclusive();
        reset();
        let generation = STORE.with_borrow(|s| s.generation);
        let active = open_sample();
        let queued = open_sample();
        STORE.with_borrow_mut(|s| {
            s.items.push(Media::default());
        });
        apply(vec![Done::Opened(generation, 0, active)]);
        assert_eq!(loom_image_width(1), loom_media_width(active));
        if let Ok(mut done) = POOL.done.lock() {
            done.1.push(Done::Opened(generation, 1, queued));
        }
        reset();
        assert_eq!(count(), 0);
        assert_eq!(loom_media_width(active), 0);
        assert_eq!(loom_media_width(queued), 0);
    }

    #[test]
    fn stale_completions_do_not_overwrite_new_session_and_close_handles() {
        let _guard = exclusive();
        reset();
        let old_generation = STORE.with_borrow(|s| s.generation);
        let stale_handle = open_sample();
        reset();
        let new_generation = STORE.with_borrow(|s| s.generation);
        assert_ne!(old_generation, new_generation);
        let current_handle = open_sample();
        STORE.with_borrow_mut(|s| {
            let mut media = Media::default();
            media.wanted = Some(3);
            s.items.push(media);
        });
        apply(vec![
            Done::Opened(new_generation, 0, current_handle),
            Done::Opened(old_generation, 0, stale_handle),
            Done::Frame(
                old_generation,
                0,
                99,
                Some(Pixmap::from_rgba(1, 1, vec![255; 4])),
            ),
        ]);
        assert_eq!(loom_media_width(stale_handle), 0);
        assert_eq!(loom_media_width(current_handle), 64);
        STORE.with_borrow(|s| {
            let media = &s.items[0];
            assert_eq!(media.handle, current_handle);
            assert_eq!(media.wanted, Some(3));
            assert_eq!(media.tick, 0);
            assert!(media.pixels.is_none());
        });
        reset();
        assert_eq!(loom_media_width(current_handle), 0);
    }

    #[test]
    fn reset_closes_decoded_media_and_releases_cpu_copies() {
        let _guard = exclusive();
        reset();
        let id = open_path(&fixture());
        assert_ne!(id, 0);
        wait_until(|| loom_image_state(id) == 1);
        STORE.with_borrow_mut(|s| {
            let media = &s.items[0];
            submit(Job::Frame(s.generation, 0, media.handle, 0));
        });
        wait_until(|| STORE.with_borrow(|s| s.items[0].pixels.is_some()));
        let decoded = cpu_bytes();
        assert!(decoded > 0);
        STORE.with_borrow_mut(|s| {
            let media = &mut s.items[0];
            let (w, h) = media.size;
            media.prepared.insert((0, 255), dummy_image(w, h));
            media.prepared.insert((1, 255), dummy_image(w, h));
        });
        assert_eq!(cpu_bytes(), decoded * 3);
        reset();
        assert_eq!(count(), 0);
        assert_eq!(cpu_bytes(), 0);
        assert_eq!(loom_image_state(id), 0);
    }

    #[test]
    fn opaque_paint_reuses_decoded_pixels_and_caches_one_neutral_key() {
        let _guard = exclusive();
        reset();
        let handle = open_sample();
        STORE.with_borrow_mut(|s| {
            s.items.push(Media {
                handle,
                pixels: Some(Pixmap::from_rgba(1, 1, vec![96, 48, 16, 255])),
                ..Media::default()
            });
        });
        for tint in [0, 0x12345600] {
            assert!(loom_image_paint(1, 0., 0., 0., 1., 1., 0., 0., 1., 1., 0., 0., 0., 0., tint, 1.));
        }
        STORE.with_borrow_mut(|s| {
            let media = &mut s.items[0];
            let pixels = media.pixels.as_mut().unwrap();
            let PixmapData::Opaque(original) = &pixels.data else { panic!("opaque image") };
            let painted = &media.prepared[&(0, 255)];
            assert!(Arc::ptr_eq(original, painted));
            assert_eq!(painted.as_bytes(0).unwrap(), [16, 48, 96, 255]);
            assert_eq!(media.prepared.len(), 1);
            assert_eq!(prepare(pixels, 0, 128).unwrap().as_bytes(0).unwrap(), [15, 47, 95, 128]);
            assert_eq!(prepare(pixels, 0x123456ff, 255).unwrap().as_bytes(0).unwrap(), [86, 52, 18, 255]);
        });
        assert_eq!(cpu_bytes(), 4);
        STORE.with_borrow_mut(|s| {
            let media = &mut s.items[0];
            for opacity in 0..crate::budget::PREPARED_COPY_CAP - 1 {
                media.prepared.insert((0, opacity as u8), dummy_image(1, 1));
            }
        });
        assert!(loom_image_paint(1, 0., 0., 0., 1., 1., 0., 0., 1., 1., 0., 0., 0., 0., 0, 0.53));
        STORE.with_borrow(|s| {
            let cache = &s.items[0].prepared;
            assert_eq!(cache.len(), 2);
            assert!(!s.retired.iter().any(|retired| Arc::ptr_eq(retired, &cache[&(0, 255)])));
        });
        reset();
    }

    #[test]
    fn translucent_preparations_preserve_premultiplied_rounding() {
        let mut pixels = Pixmap::from_rgba(1, 1, vec![50, 25, 11, 101]);
        let neutral = prepare(&mut pixels, 0, 255).unwrap();
        let faded = prepare(&mut pixels, 0, 17).unwrap();
        assert_eq!(neutral.as_bytes(0).unwrap(), [27, 63, 126, 101]);
        assert_eq!(faded.as_bytes(0).unwrap(), [0, 42, 127, 6]);
    }

    #[test]
    fn idle_media_drops_prepared_images_after_one_sweep() {
        let _guard = exclusive();
        reset();
        STORE.with_borrow_mut(|s| {
            s.items.push(Media {
                pixels: Some(Pixmap::from_rgba(8, 8, vec![0; 8 * 8 * 4])),
                prepared: HashMap::from([
                    ((0, 255), dummy_image(8, 8)),
                    ((0, 128), dummy_image(8, 8)),
                ]),
                used: HashSet::from([(0, 255), (0, 128)]),
                painted: true,
                ..Media::default()
            });
        });
        assert_eq!(cpu_bytes(), 3 * 8 * 8 * 4);
        STORE.with_borrow_mut(retire_idle);
        assert_eq!(cpu_bytes(), 3 * 8 * 8 * 4);
        STORE.with_borrow_mut(retire_idle);
        assert_eq!(cpu_bytes(), 8 * 8 * 4);
        STORE.with_borrow(|s| assert!(s.items[0].prepared.is_empty()));
        reset();
    }

    #[test]
    fn fading_image_keeps_prepared_copies_bounded_across_frames() {
        let _guard = exclusive();
        reset();
        let id = open_path(&fixture());
        assert_ne!(id, 0);
        wait_until(|| loom_image_state(id) == 1);
        let width = 512;
        let height = 512;
        let pixmap = crate::budget::pixmap_bytes(width, height);
        STORE.with_borrow_mut(|s| {
            let media = &mut s.items[0];
            media.size = (width, height);
            media.tick = 0;
            media.pixels = Some(Pixmap::from_rgba(width, height, vec![255; pixmap]));
        });
        let mut peak_copies = 0;
        let mut peak_bytes = 0;
        for step in 0..64 {
            let opacity = 1. - step as f32 / 63.;
            assert!(loom_image_paint(
                id,
                0.,
                0.,
                0.,
                width as f32,
                height as f32,
                0.,
                0.,
                width as f32,
                height as f32,
                0.,
                0.,
                0.,
                0.,
                0,
                opacity,
            ));
            let copies = STORE.with_borrow(|s| s.items[0].prepared.len());
            peak_copies = peak_copies.max(copies);
            peak_bytes = peak_bytes.max(cpu_bytes());
            assert!(copies <= crate::budget::PREPARED_COPY_CAP);
            STORE.with_borrow_mut(retire_idle);
            let retained = STORE.with_borrow(|s| s.items[0].prepared.len());
            assert!(retained <= 1);
            assert_eq!(cpu_bytes(), if step == 0 { pixmap } else { pixmap * 2 });
        }
        assert!(peak_copies <= crate::budget::PREPARED_COPY_CAP);
        assert!(peak_bytes <= pixmap * (1 + crate::budget::PREPARED_COPY_CAP));
        STORE.with_borrow_mut(|s| {
            s.items[0].prepared.clear();
            s.items[0].used.clear();
        });
        for step in 0..40 {
            let opacity = step as f32 / 255.;
            assert!(loom_image_paint(
                id,
                0.,
                0.,
                0.,
                width as f32,
                height as f32,
                0.,
                0.,
                width as f32,
                height as f32,
                0.,
                0.,
                0.,
                0.,
                0,
                opacity,
            ));
            assert!(STORE.with_borrow(|s| s.items[0].prepared.len()) <= crate::budget::PREPARED_COPY_CAP);
        }
        reset();
    }
}
