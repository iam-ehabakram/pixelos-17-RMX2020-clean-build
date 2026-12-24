#!/usr/bin/env bash
# RMX2020 product variables, equivalent to the lines appended to custom_RMX2020.mk
# by the working Buildkite build.sh:
#   - signing certificate inside the device tree (Soong globs the cert directory)
#   - smaller Java debug info in out/ (needed to fit the hosted runner disk)
set -euo pipefail
cd "${SRC:?SRC must be set}"
LIST="${TOUCH_LIST:-${ROM_ROOT:-$SRC/..}/touch-after-normalize.txt}"
mkdir -p "$(dirname "$LIST")"

F="device/realme/RMX2020/custom_RMX2020.mk"
[[ -f "$F" ]] || { echo "::error::[fixup] missing $F"; exit 1; }

add_line() { # key full-line
  if grep -q "^$1" "$F"; then
    echo "[fixup] $F: $1 already present"
  else
    printf '\n%s\n' "$2" >> "$F"
    echo "[fixup] $F: added $2"
  fi
}

add_line PRODUCT_DEFAULT_DEV_CERTIFICATE "PRODUCT_DEFAULT_DEV_CERTIFICATE := ${ROM_KEYS_DIR}/releasekey"
add_line PRODUCT_MINIMIZE_JAVA_DEBUG_INFO "PRODUCT_MINIMIZE_JAVA_DEBUG_INFO := true"
add_line PRODUCT_SYSTEM_SERVER_DEBUG_INFO "PRODUCT_SYSTEM_SERVER_DEBUG_INFO := false"

echo "$F" >> "$LIST"
