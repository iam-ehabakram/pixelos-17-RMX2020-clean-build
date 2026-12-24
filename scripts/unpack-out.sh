#!/usr/bin/env bash
# Restore the previous stage's out/ directory. Each tarball part is deleted as soon
# as it has been read, so the parts and the extracted tree never fill the disk together.
set -euo pipefail
source "$(dirname "$0")/env.sh"
mkdir -p "$SRC"
ls -lh "$ROM_ROOT/parts"
for part in "$ROM_ROOT"/parts/out.tar.zst.*; do
  cat "$part"
  rm -f "$part"
done | zstd -d -T0 -q | tar -C "$SRC" -xf -
rm -rf "$ROM_ROOT/parts"
du -sh "$SRC/out"
# Diagnostics: did the restore keep sub-second mtimes (siso compares them to the nanosecond)?
echo "[diag] siso state files after restore:"
ls -la --time-style=full-iso "$SRC"/out/.siso_fs_state "$SRC"/out/.siso_fs_state.journal "$SRC"/out/.siso_deps 2>&1 | cut -c1-170 || true
_total=$( (find "$SRC/out" -maxdepth 5 -type f -printf '%T@\n' 2>/dev/null | head -n 20000 | wc -l) || true )
_frac=$( (find "$SRC/out" -maxdepth 5 -type f -printf '%T@\n' 2>/dev/null | head -n 20000 | awk -F. '$2 !~ /^0*$/ {n++} END{print n+0}') || true )
echo "[diag] restored files with sub-second mtimes: ${_frac:-?} of ${_total:-?} sampled (0 means tar dropped them)"
df -h "$ROM_ROOT"
