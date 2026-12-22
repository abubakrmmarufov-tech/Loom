import pathlib
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

COPY = ["--key", "cmd-c" if sys.platform == "darwin" else "ctrl-c"]
CASES = {
    "drag to the end": (["--select", "10,32,410,32,1", *COPY], []),
    "drag a line": (["--select", "21,32,410,32,1", *COPY], ['copied "Héllo brave new_world, again"']),
    "drag back by word": (["--select", "100,32,30,32,2", *COPY], ['copied "Héllo brave"']),
    "drag over lines": (["--select", "21,75,410,104,1", *COPY], ['copied "First paragraph\\nSecond paragraph"']),
    "double click": (["--select", "30,32,30,32,2", *COPY], ['copied "Héllo"']),
    "double click a name": (["--select", "180,32,180,32,2", *COPY], ['copied "new_world"']),
    "double click and drag": (["--select", "30,32,100,32,2", *COPY], ['copied "Héllo brave"']),
    "triple click": (["--select", "60,104,60,104,3", *COPY], ['copied "Second paragraph"']),
    "whole": (["--select", "180,150,180,150,2", *COPY], ['copied "Centered words"']),
    "beside centered": (["--select", "40,150,40,150,2", *COPY], []),
    "plain": (["--select", "21,194,200,194,1", *COPY], []),
    "click clears": (["--select", "30,32,30,32,2", "--click", "300,300", *COPY], []),
    "tap": (["--click", "40,238", *COPY], ["event tap()"]),
    "covered link": (["--click", "40,333"], ["event cover()"]),
    "drag over a tap": (["--select", "21,238,300,238,1", *COPY], ['copied "Tap me"']),
    "double click a link": (["--click", "40,287", "--select", "40,287,40,287,2"], ["event link()"]),
}


def main(app):
    folder = pathlib.Path(app)
    program = next(p for p in (folder / "LoomDesktop.exe", folder / "LoomDesktop") if p.exists())
    screen = pathlib.Path(__file__).with_name("selection.loom")
    with tempfile.TemporaryDirectory() as work:

        def run(case):
            index, (steps, _) = case
            command = [program, screen, "--verbose", "--size", "420x400", *steps, "--shot", pathlib.Path(work, f"{index}.png")]
            trace = subprocess.run(command, stderr=subprocess.PIPE, timeout=120, check=True).stderr.decode("utf-8")
            return [line.split("LoomDesktop: ", 1)[1] for line in trace.splitlines() if "copied " in line or "event " in line]

        with ThreadPoolExecutor(4) as pool:
            results = list(pool.map(run, enumerate(CASES.values())))
    failed = False
    for (name, (_, expected)), found in zip(CASES.items(), results):
        failed |= found != expected
        print("same" if found == expected else "DIFFERENT", name, *found)
    return failed


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main(sys.argv[1]))
