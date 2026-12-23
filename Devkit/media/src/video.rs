use super::{MAX_FRAMES, MAX_OUTPUT, MAX_PIXELS, Media, SECOND, Size, read_bounded};
use ffmpeg_sidecar::command::FfmpegCommand;
use std::{
    io::Write,
    thread,
    time::{Duration, Instant},
};

pub(super) fn decode(data: &[u8], demuxer: &str, decoder: &str) -> Option<Media> {
    let mut input = tempfile::NamedTempFile::new().ok()?;
    input.write_all(data).ok()?;
    let mut command = FfmpegCommand::new();
    command
        .hide_banner()
        .args(["-loglevel", "quiet", "-nostdin", "-nostats", "-xerror"])
        .args(["-max_alloc", "134217728", "-protocol_whitelist", "file"])
        .args(["-max_streams", "8", "-max_pixels", &MAX_PIXELS.to_string()])
        .args(["-codec_whitelist", decoder, "-threads", "1"])
        .args(["-f", demuxer, "-c:v", decoder])
        .arg("-i")
        .arg(input.path())
        .args(["-map", "0:v:0", "-map_metadata", "-1", "-threads", "1"])
        .args(["-frames:v", &(MAX_FRAMES + 1).to_string()])
        .args(["-vf", "scale=round(iw*sar):ih"])
        .args(["-fps_mode", "passthrough", "-enc_time_base", "1:1000000"])
        .args(["-pix_fmt", "rgba", "-c:v", "rawvideo"])
        .args(["-f", "tee", "[f=rawvideo]pipe:1|[f=framecrc]pipe:2"]);
    let mut child = command.spawn().ok()?;
    let stdout = child.take_stdout()?;
    let stderr = child.take_stderr()?;
    let deadline = Instant::now() + Duration::from_secs(10);
    let output = thread::Builder::new().spawn(move || read_bounded(stdout, MAX_OUTPUT));
    let metadata = thread::Builder::new().spawn(move || read_bounded(stderr, 128 << 10));
    let success = loop {
        match child.as_inner_mut().try_wait() {
            Ok(Some(status)) => break status.success(),
            Ok(None) if output.is_ok() && metadata.is_ok() && Instant::now() < deadline => {
                thread::sleep(Duration::from_millis(2));
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                break false;
            }
        }
    };
    let pixels = output.ok()?.join().ok()?;
    let info = metadata.ok()?.join().ok()?;
    if !success {
        return None;
    }
    from_streams(std::str::from_utf8(&info?).ok()?, pixels?)
}

fn from_streams(info: &str, pixels: Vec<u8>) -> Option<Media> {
    let dimensions = info
        .lines()
        .find_map(|line| line.strip_prefix("#dimensions 0: "))?;
    let (w, h) = dimensions.split_once('x')?;
    let size = Size::new(w.parse().ok()?, h.parse().ok()?)?;
    if !info.lines().any(|line| line == "#tb 0: 1/1000000") {
        return None;
    }
    let mut first = None;
    let mut starts = Vec::new();
    let mut delay = 0;
    for line in info.lines().filter(|s| !s.starts_with('#')) {
        let mut fields = line.split(',').map(str::trim);
        if fields.next()? != "0" || starts.len() >= MAX_FRAMES {
            return None;
        }
        let pts: i64 = fields.nth(1)?.parse().ok()?;
        let start = u64::try_from(pts.checked_sub(*first.get_or_insert(pts))?).ok()?;
        delay = fields.next()?.parse::<u64>().ok()?;
        if fields.next()?.parse::<usize>().ok()? != size.bytes
            || starts.last().is_some_and(|&previous| start <= previous)
        {
            return None;
        }
        starts.push(start);
    }
    let last = *starts.last()?;
    if delay <= 1 {
        delay = starts
            .iter()
            .rev()
            .nth(1)
            .map_or(SECOND / 30, |&prev| last - prev);
    }
    Media::raster(size, starts, last.checked_add(delay)?, pixels)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn variable_pts_and_malformed_output() {
        let header = "#dimensions 0: 1x1\n#tb 0: 1/1000000\n";
        let valid = format!("{header}0,0,90,10,4,0\n0,0,100,35,4,0\n0,0,135,25,4,0");
        let media = from_streams(&valid, vec![0; 12]).unwrap();
        assert_eq!(media.starts, [0, 10, 45]);
        assert_eq!(media.duration, 70);
        assert!(from_streams(&valid, vec![0; 11]).is_none());
        for bad in [
            "",
            "0,0,0,10,4,0\n0,0,-1,10,4,0",
            "0,0,0,10,7,0",
            "0,0,-1,10,4,0\n0,0,9223372036854775807,10,4,0",
            "0,0,0,10,4,0\n0,0,5,18446744073709551615,4,0",
        ] {
            assert!(from_streams(&format!("{header}{bad}"), vec![0; 8]).is_none());
        }
    }
}
