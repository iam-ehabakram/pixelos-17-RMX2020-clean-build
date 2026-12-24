#!/usr/bin/env bash
# build-manifest.xml runs `repo manifest -r`, which reads the git state under
# .repo. prune.sh drops the object packs to save disk, and the pinned manifest
# generated during sync already contains the exact same resolved revisions.
set -euo pipefail
python3 -I - "$SRC" "${ROM_ROOT:-$(dirname "$SRC")}" <<'PY'
import sys, shutil
from pathlib import Path

src, rom_root = Path(sys.argv[1]), Path(sys.argv[2])
pinned = rom_root / "pinned.xml"
if not pinned.is_file():
    raise SystemExit(f"::error::missing {pinned}")
shutil.copyfile(pinned, src / ".repo" / "build-manifest-pinned.xml")

old = "python3 .repo/repo/repo manifest -o - -r"
new = "cat .repo/build-manifest-pinned.xml"
files = list(src.glob("vendor/*/build/tasks/build-manifest_xml.mk"))
if not files:
    raise SystemExit("::error::build-manifest_xml.mk not found under vendor/*/build/tasks")

touch_list = Path(sys.argv[3]) if len(sys.argv) > 3 else rom_root / "touch-after-normalize.txt"
for f in files:
    t = f.read_text(encoding="utf-8")
    if new in t:
        print(f"[fixup] {f} already uses the pinned manifest")
    elif old in t:
        f.write_text(t.replace(old, new), encoding="utf-8")
        print(f"[fixup] {f}: build-manifest now uses the pinned manifest")
    else:
        raise SystemExit(f"::error::unexpected build-manifest recipe in {f}")
    rel = f.relative_to(src).as_posix()
    existing = set(touch_list.read_text().splitlines()) if touch_list.is_file() else set()
    if rel not in existing:
        with touch_list.open("a") as fh:
            fh.write(rel + "\n")
PY
