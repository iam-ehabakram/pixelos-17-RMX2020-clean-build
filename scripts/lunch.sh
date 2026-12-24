#!/usr/bin/env bash
# Source this file from the build-stage process.
# PixelOS names its lunch combo custom_RMX2020-<release>-userdebug, where <release>
# is the newest build/release/aconfig entry (fallback cp2a, same as build.sh).
if [[ "${LUNCH_TARGET:-}" == "auto" || -z "${LUNCH_TARGET:-}" ]]; then
  REL="$(ls build/release/aconfig/ 2>/dev/null | grep -E '^(bp|cp|ap)[0-9][a-z]' | sort | tail -n 1 || true)"
  REL="${REL:-cp2a}"
  LUNCH_TARGET="custom_RMX2020-${REL}-userdebug"
fi
echo "[lunch] lunch $LUNCH_TARGET"
source build/envsetup.sh
lunch "$LUNCH_TARGET"
