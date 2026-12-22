import os
import pathlib
import subprocess
import sys
import tempfile
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, Gio, GLib  # noqa: E402

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "ime"))
from linux import Wayland  # noqa: E402


def wait(find, what):
    for _ in range(100):
        try:
            found = find()
        except GLib.Error:
            found = None
        if found:
            return found
        time.sleep(0.1)
    raise SystemExit(f"timed out: {what}")


def walk(node):
    yield node
    for index in range(node.get_child_count()):
        child = node.get_child_at_index(index)
        if child:
            yield from walk(child)


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: linux.py LoomDesktop-folder")
    if "LOOM_ACCESS_BUS" not in os.environ:
        os.execvpe("dbus-run-session", ["dbus-run-session", "--", sys.executable, *sys.argv], os.environ | {"LOOM_ACCESS_BUS": "1"})
    app = pathlib.Path(sys.argv[1]).resolve()
    runtime = pathlib.Path(tempfile.mkdtemp())
    (runtime / "sway").write_text("output HEADLESS-1 resolution 800x600\n")
    env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY", "SWAYSOCK")}
    env |= {"XDG_RUNTIME_DIR": str(runtime), "WLR_BACKENDS": "headless", "WLR_RENDERER": "pixman", "WLR_LIBINPUT_NO_DEVICES": "1"}
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    for name in ("IsEnabled", "ScreenReaderEnabled"):
        bus.call_sync("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                      GLib.Variant("(ssv)", ("org.a11y.Status", name, GLib.Variant("b", True))), None, 0, -1, None)
    Atspi.init()
    with tempfile.TemporaryFile() as log:
        sway = subprocess.Popen(["sway", "-c", str(runtime / "sway")], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wait(lambda: (runtime / "wayland-1").exists(), "sway")
        seat = Wayland(str(runtime / "wayland-1"))
        loom = subprocess.Popen([app / "LoomDesktop", pathlib.Path(__file__).with_name("access.loom")], env=env | {"WAYLAND_DISPLAY": "wayland-1"},
                                stdout=log, stderr=log)
        try:
            check(loom)
            seat.roundtrip()
        except BaseException:
            log.seek(0)
            sys.stderr.write(log.read().decode(errors="replace")[-2000:])
            raise
        finally:
            for process in (loom, sway):
                process.kill()
                process.wait()


def check(loom):
    def nodes():
        desktop = Atspi.get_desktop(0)
        for index in range(desktop.get_child_count()):
            child = desktop.get_child_at_index(index)
            if child and child.get_process_id() == loom.pid:
                child.clear_cache()
                return list(walk(child))
        return []

    def find(role, name):
        return next((n for n in nodes() if n.get_role_name() == role and n.get_name() == name), None)

    def state():
        return next((n.get_name() for n in nodes() if n.get_name().startswith("state ")), "")

    def expect(text):
        wait(lambda: state() == text, f"{text!r}, last {state()!r}")

    def press(role, name):
        node = wait(lambda: find(role, name), f"{role} {name}")
        if not node.get_action_iface().do_action(0):
            raise SystemExit(f"{name} refused the press")

    wait(state, "the screen")
    for node in nodes():
        extents = node.get_component_iface().get_extents(Atspi.CoordType.WINDOW) if node.get_component_iface() else None
        print(node.get_role_name(), repr(node.get_name()), extents and (extents.x, extents.y, extents.width, extents.height))
    if any("Nothing here" in n.get_name() for n in nodes()):
        raise SystemExit("a view with the role none is exposed")
    expect("state false 40 0 0 none")
    press("push button", "Save")
    expect("state false 40 1 0 none")
    press("radio button", "Night")
    expect("state false 40 1 1 none")
    press("link", "rules")
    expect("state false 40 1 1 https://example.com/rules")
    toggle = find("toggle button", "Alerts") or find("switch", "Alerts")
    if not toggle:
        raise SystemExit("no switch")
    toggle.get_action_iface().do_action(0)
    expect("state true 40 1 1 https://example.com/rules")
    find("slider", "Volume").get_value_iface().set_current_value(70)
    expect("state true 70 1 1 https://example.com/rules")
    find("entry", "Name").get_component_iface().grab_focus()
    wait(lambda: find("entry", "Name").get_state_set().contains(Atspi.StateType.FOCUSED), "the focused field")
    print("passed")


if __name__ == "__main__":
    main()
