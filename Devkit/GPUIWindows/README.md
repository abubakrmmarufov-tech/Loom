# GPUIWindows

One GPUI window on Windows, without the Telegram app, LoomDesktop or the shared bridge. It draws a two-stop gradient and a trimmed ring at the phases `0.25` and `0.75`, and uses only the public GPUI API at the revision of `Devkit/gpui`.

Building needs Rust 1.100, the version in `rust-toolchain.toml`, and the Visual Studio C++ build tools. Rustup reads that file from the current folder, so run the commands here.

## Smoke run

```sh
cargo run -- --smoke
```

It opens a real window, resizes it, minimizes and restores it, closes it, opens it again and closes it. It fails if

- a step doesn't finish within ten seconds,
- the surface redraws during an idle second, whether visible or minimized,
- the numbers of windows and surfaces differ after reopening,
- a surface is still alive after a close.

Without `--smoke` the window stays open. Every change of size or display scale is printed, so you can move it to another monitor or change the scale in the Windows settings.

## Tests

```sh
cargo test -- --nocapture
```

The tests need no display. They render into an offscreen Direct3D surface and read the gradient direction, the ring coverage and the size from the pixels, at 100%, 125%, 150% and 200%. The picture has to be the same, byte for byte, after a zero-sized surface and after closing and reopening. One test feeds the reader a mirrored and a darkened picture to show that it notices.
