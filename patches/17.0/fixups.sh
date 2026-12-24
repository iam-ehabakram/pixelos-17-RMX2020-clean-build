#!/usr/bin/env bash
# Runs every fix in fixes/ (in name order) from the source root.
# Skip fixes by number with SKIP_FIXES="20 30" (env var or the workflow environment).
set -euo pipefail
cd "${SRC:?SRC must be set to the source tree}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

for f in "$HERE"/fixes/*.sh; do
  [[ -f "$f" ]] || continue
  name="$(basename "$f")"
  if [[ " ${SKIP_FIXES:-} " == *" ${name%%-*} "* ]]; then
    echo "[fixups] skip $name (SKIP_FIXES)"; continue
  fi
  echo "[fixups] run  $name"
  bash "$f"
done
