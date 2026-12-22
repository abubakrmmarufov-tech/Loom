import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

LIBRARY = "libloom_gpui.dylib" if sys.platform == "darwin" else "libloom_gpui.so"


def check(root: Path, env: dict[str, str], release: Path) -> None:
    desktop = root / "desktop"
    env = env.copy()
    env["PATH"] = f"{root}{os.pathsep}{env['PATH']}"
    env["EXPECTED_LIBRARY"] = str(release)
    subprocess.run(["bash", desktop / "package.sh"], env=env, check=True)
    packaged = desktop / "dist" / "LoomDesktop" / LIBRARY
    if packaged.read_bytes() != (release / LIBRARY).read_bytes():
        raise AssertionError(packaged)


def main() -> None:
    if sys.platform not in ("darwin", "linux"):
        sys.exit("This check supports macOS and Linux.")

    with tempfile.TemporaryDirectory() as work:
        root = Path(work).resolve()
        env = os.environ.copy()
        for key in (
            "CARGO_BUILD_TARGET",
            "CARGO_BUILD_TARGET_DIR",
            "CARGO_TARGET_DIR",
            "LOOM_HOST_LIBRARY",
        ):
            env.pop(key, None)
        env["CARGO_HOME"] = str(root / "cargo-home")
        env["CDPATH"] = "."
        for folder in ("desktop/demo", "desktop/fixtures", "gpui/src", "gpui/fonts"):
            (root / folder).mkdir(parents=True)
        for name in ("package.sh", "package-library.py"):
            shutil.copy(Path(__file__).resolve().parents[2] / name, root / "desktop")
        (root / "desktop/README.md").touch()
        (root / "gpui/fonts/license.txt").touch()
        (root / "gpui/src/lib.rs").touch()
        (root / "gpui/Cargo.toml").write_text(
            '[package]\nname = "loom-gpui"\nversion = "0.1.0"\nedition = "2024"\n'
            "[features]\ncapture = []\ndesktop = []\n"
        )
        subprocess.run(
            ["cargo", "generate-lockfile", "--offline"],
            cwd=root / "gpui",
            env=env,
            check=True,
        )
        swift = root / "swift"
        swift.write_text(
            "#!/bin/sh\nset -eu\n"
            'test "${LOOM_HOST_LIBRARY:-$PWD/../gpui/target/release}" -ef "$EXPECTED_LIBRARY"\n'
            "touch LoomDesktop\npwd\n"
        )
        swift.chmod(0o755)
        gpui = root / "gpui"
        default = gpui / "target/release"
        check(root, env, default)
        (default / LIBRARY).write_bytes(b"stale")
        for target in (str(root / "external target"), "relative target"):
            check(root, env | {"CARGO_TARGET_DIR": target}, gpui / target / "release")

        config = gpui / ".cargo/config.toml"
        config.parent.mkdir()
        config.write_text('[build]\ntarget-dir = "configured target"\n')
        output = gpui / "configured target"
        check(root, env, output / "release")
        (output / "release" / LIBRARY).write_bytes(b"stale")
        version = subprocess.check_output(["rustc", "-vV"], env=env, text=True)
        host = next(line.split()[1] for line in version.splitlines() if line.startswith("host: "))
        target_env = env | {"CARGO_BUILD_TARGET": host}
        check(root, target_env, output / host / "release")
        check(root, target_env, output / host / "release")


if __name__ == "__main__":
    main()
