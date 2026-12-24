#!/usr/bin/env bash
# Android 17 PixelOS source requires `unsafe_ignore_missing_latest_api: true` on
# three Java SDK libraries whose latest-API stubs are absent in this tree.
# Kept from the working Buildkite build.sh. Runs on every stage after repo sync;
# the files are re-synced fresh each stage, so idempotency only helps reruns.
set -euo pipefail
cd "${SRC:?SRC must be set}"
LIST="${TOUCH_LIST:-${ROM_ROOT:-$SRC/..}/touch-after-normalize.txt}"
mkdir -p "$(dirname "$LIST")"

for f in \
  frameworks/base/media/lib/remotedisplay/Android.bp \
  frameworks/base/libs/usb/Android.bp \
  frameworks/base/location/lib/Android.bp; do
  [[ -f "$f" ]] || { echo "::error::[fixup] missing $f"; exit 1; }
  if grep -q 'unsafe_ignore_missing_latest_api: true' "$f"; then
    echo "[fixup] already patched $f"
  else
    perl -0pi -e 's/(java_sdk_library \{\s*\n\s*name: "[^"]+",)/$1\n    unsafe_ignore_missing_latest_api: true,/' "$f"
    grep -q 'unsafe_ignore_missing_latest_api: true' "$f" \
      || { echo "::error::[fixup] failed to patch $f"; exit 1; }
    echo "[fixup] patched $f"
  fi
  echo "$f" >> "$LIST"
done
