mod access;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod audio;
#[cfg(target_os = "windows")]
mod appearance;
#[cfg(target_os = "windows")]
mod capabilities;
#[cfg(target_os = "windows")]
mod clipboard;
mod direction;
#[cfg(target_os = "windows")]
mod dialogs;
#[cfg(target_os = "windows")]
mod displays;
mod blend;
mod drops;
mod blur;
mod field;
mod glass;
mod glide;
mod idle;
#[cfg(feature = "capture")]
mod lifecycle;
mod media;
#[cfg(target_os = "linux")]
mod monitors;
#[cfg(target_os = "windows")]
mod network;
mod pinch;
#[cfg(target_os = "linux")]
mod notifications;
#[cfg(target_os = "windows")]
mod notify_icon;
#[cfg(target_os = "linux")]
mod player;
#[cfg(target_os = "linux")]
mod portal;
mod scroll;
mod shader;
mod shield;
#[cfg(target_os = "windows")]
mod sounds;
mod stage;
mod surface;
mod text;
#[cfg(target_os = "windows")]
mod trace;
#[cfg(target_os = "linux")]
mod tray;
#[cfg(target_os = "windows")]
mod transport;
mod window;
#[cfg(target_os = "windows")]
mod workspace;

#[cfg(feature = "capture")]
pub fn surface_lifecycle() -> bool {
    lifecycle::check()
}
