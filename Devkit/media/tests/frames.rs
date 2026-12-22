use loom_media::*;
use std::{
    fs,
    time::{Duration, Instant},
};

fn frame(id: u64, at: f64) -> Vec<u8> {
    let mut buf = vec![0; (loom_media_width(id) * loom_media_height(id) * 4) as usize];
    assert!(loom_media_frame_at(id, at, buf.as_mut_slice().into()));
    buf
}

fn save(name: &str, idx: usize, width: u32, height: u32, mut pixels: Vec<u8>) {
    for p in pixels.chunks_exact_mut(4) {
        let alpha = u16::from(p[3]);
        for c in &mut p[..3] {
            *c = (u16::from(*c) * 255 + alpha / 2)
                .checked_div(alpha)
                .unwrap_or(0) as u8;
        }
    }
    image::save_buffer(
        format!("target/frames/{name}-{idx:03}.png"),
        &pixels,
        width,
        height,
        image::ColorType::Rgba8,
    )
    .unwrap();
}

#[test]
fn decode_fixtures() {
    fs::create_dir_all("target/frames").unwrap();
    for (name, count, duration) in [
        ("sample.png", 1, 0.0),
        ("sample.jpg", 1, 0.0),
        ("sample.webp", 1, 0.0),
        ("sample.gif", 4, 1.0),
        ("plane.tgs", 54, 0.9),
        ("sample.webm", 5, 1.0),
        ("sample.mp4", 5, 1.0),
    ] {
        let path = format!("fixtures/{name}");
        let bytes = fs::read(&path).unwrap();
        let mut opens = [Duration::ZERO; 7];
        for elapsed in &mut opens {
            let started = Instant::now();
            let id = loom_media_open_bytes(bytes.as_slice().into());
            *elapsed = started.elapsed();
            assert_ne!(id, 0, "{name}");
            loom_media_close(id);
        }
        opens.sort_unstable();
        let opened = opens[opens.len() / 2];
        let id = loom_media_open_bytes(bytes.as_slice().into());
        assert_ne!(id, 0, "{name}");
        let (w, h) = (loom_media_width(id), loom_media_height(id));
        assert_eq!(
            (w, h),
            if name.ends_with(".tgs") {
                (512, 512)
            } else {
                (64, 48)
            }
        );
        assert_eq!(loom_media_frame_count(id), count, "{name}");
        assert_eq!(loom_media_duration(id), duration, "{name}");
        let mut buf = vec![0; (w * h * 4) as usize];
        let mut total = Duration::ZERO;
        let repeats = if name.ends_with(".tgs") { 5 } else { 1000 };
        let first = frame(id, 0.0);
        let mut changed = false;
        for i in 0..count as usize {
            let t = if name.ends_with(".gif") {
                [0.0, 0.1, 0.3, 0.6][i]
            } else {
                duration * i as f64 / f64::from(count)
            };
            let start = Instant::now();
            for _ in 0..repeats {
                assert!(
                    loom_media_frame_at(id, t, buf.as_mut_slice().into()),
                    "{name} {i}"
                );
            }
            total += start.elapsed();
            assert!(
                buf.chunks_exact(4)
                    .all(|p| p[..3].iter().all(|&c| c <= p[3])),
                "{name} {i}"
            );
            changed |= buf != first;
            save(name, i, w, h, buf.clone());
        }
        println!(
            "{name} {w}x{h} {count} frames: median open {opened:.3?}, mean frame_at {:.3?}",
            total / (count * repeats)
        );
        assert_eq!(changed, count > 1, "{name}");
        assert_eq!(loom_media_clock(id, duration * 5.0, true), 0.0);
        assert_eq!(buf, frame(id, f64::MAX));
        assert_eq!(first, frame(id, -1.0));
        match name {
            "sample.png" | "sample.webp" => assert_eq!(&first[..4], &[126, 64, 32, 127]),
            "sample.webm" => {
                assert_eq!(&first[..4], &[0; 4]);
                assert!((125..=131).contains(&first[16 * 4 + 3]));
                assert_eq!(first[40 * 4 + 3], 255);
            }
            "sample.mp4" | "sample.jpg" => assert!(first.chunks_exact(4).all(|p| p[3] == 255)),
            _ => {}
        }
        loom_media_close(id);
        let from_path = loom_media_open_path(path.as_bytes().into());
        assert_ne!(from_path, 0);
        assert_eq!(first, frame(from_path, 0.0));
        loom_media_close(from_path);
    }
}

#[test]
fn gif_clock_and_caller_buffer() {
    let id = loom_media_open_bytes(include_bytes!("../fixtures/sample.gif").as_slice().into());
    assert_ne!(id, 0);
    for (start, end) in [(0.0, 0.1), (0.1, 0.3), (0.3, 0.6), (0.6, 1.0)] {
        assert_eq!(frame(id, start), frame(id, end - 0.000001));
        let next = loom_media_clock(id, end, true);
        assert_ne!(frame(id, start), frame(id, next));
    }
    assert_eq!(loom_media_clock(id, 5.25, true), 0.25);
    assert_eq!(loom_media_clock(id, 2.5, false), 1.0);
    let size = 64 * 48 * 4;
    let mut buf = vec![77; size + 8];
    assert!(!loom_media_frame_at(id, 0.0, (&mut buf[..size - 1]).into()));
    for t in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        assert!(!loom_media_frame_at(id, t, buf.as_mut_slice().into()));
        assert_eq!(loom_media_clock(id, t, true), 0.0);
    }
    assert!(buf.iter().all(|&b| b == 77));
    assert!(loom_media_frame_at(id, 0.0, buf.as_mut_slice().into()));
    assert_eq!(&buf[size..], &[77; 8]);
    loom_media_close(id);
    loom_media_close(id);
    assert!(!loom_media_frame_at(id, 0.0, buf.as_mut_slice().into()));
    assert_eq!(loom_media_frame_count(id), 0);
    assert_eq!(loom_media_width(id), 0);
    assert_eq!(loom_media_height(id), 0);
    assert_eq!(loom_media_duration(id), 0.0);
}

fn jpeg_frame(orientation: Option<u8>) -> image::RgbaImage {
    let jpeg = include_bytes!("../fixtures/sample.jpg");
    let mut bytes = jpeg[..2].to_vec();
    if let Some(orientation) = orientation {
        bytes.extend_from_slice(b"\xff\xe1\x00\x22Exif\0\0MM\0*\0\0\0\x08\0\x01");
        bytes.extend_from_slice(b"\x01\x12\0\x03\0\0\0\x01");
        bytes.extend_from_slice(&[0, orientation, 0, 0, 0, 0, 0, 0]);
    }
    bytes.extend_from_slice(&jpeg[2..]);
    let id = loom_media_open_bytes(bytes.as_slice().into());
    assert_ne!(id, 0);
    let image =
        image::RgbaImage::from_raw(loom_media_width(id), loom_media_height(id), frame(id, 0.0))
            .unwrap();
    loom_media_close(id);
    image
}

#[test]
fn rotates_jpeg_frame_and_display_size() {
    let image = jpeg_frame(Some(6));
    assert_eq!(image.dimensions(), (48, 64));
    assert!(image == image::imageops::rotate90(&jpeg_frame(None)));
}

#[test]
fn mirrors_jpeg_frame_without_swapping_display_size() {
    let image = jpeg_frame(Some(2));
    assert_eq!(image.dimensions(), (64, 48));
    assert!(image == image::imageops::flip_horizontal(&jpeg_frame(None)));
}
