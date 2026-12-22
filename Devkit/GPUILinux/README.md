# GPUILinux

This standalone example opens one GPUI window on Linux, drives its event loop, and draws a two-stop linear gradient with a trimmed ring at the fixed phases `0.25` and `0.75`. It handles a resize to `640x480`, closes the window, opens it again, and closes it for the last time.

The example uses the public GPUI API from the same GPUI revision as `Devkit/gpui`. It does not depend on the shared bridge, the encoder, the shape code or the LoomDesktop app host.

## Linux window system

The Linux build uses X11. It calls `gpui_platform::linux` with `WindowingModes::X11`, so a Wayland session still opens the window through X11 or XWayland.

Display prerequisites:

- An X server, or XWayland, with `DISPLAY` set to it, for example `DISPLAY=:0`.
- X11 client libraries and the XCB libraries used by GPUI: `libx11-xcb-dev`, `libxcb-randr0-dev`, `libxcb-xfixes0-dev`.
- `libxkbcommon-dev`, `libxkbcommon-x11-dev`, `libfontconfig-dev` and `pkg-config` to build.
- A Vulkan driver, such as `mesa-vulkan-drivers`, for GPUI's renderer.
- `xvfb` to run the window without a physical display.

On Debian or Ubuntu:

```sh
sudo apt-get install -y libfontconfig-dev libx11-xcb-dev libxcb-randr0-dev libxcb-xfixes0-dev libxkbcommon-dev libxkbcommon-x11-dev mesa-vulkan-drivers pkg-config xvfb
```

If `DISPLAY` is unset or empty, the example exits because GPUI would otherwise start in headless mode and would not open an X11 window. If `DISPLAY` is set to a display that cannot be reached, the X11 connection fails. Run the smoke command under `xvfb` when there is no physical X display.

## Run

Open the window and leave it open until it is closed:

```sh
cargo run --manifest-path Devkit/GPUILinux/Cargo.toml
```

Target OS smoke command on Linux. It opens the window, submits both ring phases, resizes to `640x480`, closes, reopens, closes again and exits:

```sh
xvfb-run -a -s '-screen 0 1280x1024x24' cargo run --manifest-path Devkit/GPUILinux/Cargo.toml -- --smoke
```

The smoke run prints `open`, `resize`, `close` and `reopen`, the gradient direction, the ring coverage, the resize dimensions, the resource counts after reopen, the redraw count while idle and the number of live surfaces after the final close.

## Headless tests

The tests drive a fake surface, so they need no display server and run on a headless runner:

```sh
cargo test --manifest-path Devkit/GPUILinux/Cargo.toml -- --nocapture
```

They print `open`, `resize`, `close` and `reopen`. The lifecycle lint starts at 4 missing traces and ends at 0. The tests compare the gradient direction, the ring coverage, the resize dimensions and the resource counts after reopen with the values from the first window. They assert that no surface stays live after the final close and that an idle surface does not redraw.

Run the same lifecycle without a window:

```sh
cargo run --manifest-path Devkit/GPUILinux/Cargo.toml -- --headless
```
