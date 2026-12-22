import json
import sys
from pathlib import PurePosixPath, PureWindowsPath

name = sys.argv[1]
path = PureWindowsPath if name.endswith(".dll") else PurePosixPath
libraries = set()
for line in sys.stdin.buffer:
    try:
        event = json.loads(line)
    except ValueError:
        sys.stderr.buffer.write(line)
        continue
    if isinstance(event, dict) and event.get("reason") == "compiler-artifact" and event["target"]["name"] == "loom_gpui":
        libraries.update(p.parent for p in map(path, event["filenames"]) if p.name == name)
if len(libraries) != 1:
    sys.exit(f"expected Cargo to report one {name}; found {len(libraries)}")
sys.stdout.buffer.write(libraries.pop().as_posix().encode("utf-8"))
