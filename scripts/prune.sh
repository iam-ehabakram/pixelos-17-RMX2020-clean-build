#!/usr/bin/env bash
# Remove CI-unneeded clang revisions, repo object packs, and unreferenced source
# directories. The working trees and .repo/projects metadata (HEAD, refs, config)
# are kept, like the working Buildkite script: repo manifest -r still works.
# Set KEEP_GIT=1 to keep .repo/project-objects too.
set -euo pipefail
source "$(dirname "$0")/env.sh"
cd "$SRC"

CLANG_DIR=prebuilts/clang/host/linux-x86
if [[ -d "$CLANG_DIR" ]]; then
  # shellcheck disable=SC2086
  keep="$(grep -rhoE 'clang-r[0-9]+[a-z]?' \
      build/soong \
      build/make/core \
      build/make/target \
      "$CLANG_DIR/Android.bp" \
      $ROM_VENDOR_DIR \
      device/realme/RMX2020 2>/dev/null \
      | sort -u | tr '\n' ' ')"
  echo "[prune] clang revisions to keep: ${keep} clang-stable"
  for dir in "$CLANG_DIR"/clang-r*; do
    [[ -d "$dir" ]] || continue
    name="$(basename "$dir")"
    [[ " $keep " == *" $name "* ]] && continue
    echo "[prune] removing $dir ($(du -sh "$dir" | cut -f1))"
    rm -rf "$dir"
  done
fi

if [[ "${KEEP_GIT:-0}" != 1 ]]; then
  echo "[prune] removing .repo project-objects packs (keeping .repo/projects metadata)"
  du -sh .repo/project-objects 2>/dev/null || true
  rm -rf .repo/project-objects
fi

df -h "$ROM_ROOT"
sudo btrfs filesystem usage -T "$ROM_ROOT" 2>/dev/null | head -8 || true

# Drop source directories the RMX2020 build does not need, but only the ones that
# nothing else in the tree references (see scripts/trim.py). Set TRIM=0 to skip.
if [[ "${TRIM:-1}" == 1 ]]; then
  mkdir -p "$ROM_ROOT/diagnostics"
  python3 "$REPO_DIR/scripts/trim.py" "$SRC" "$REPO_DIR/manifests/$ROM_VERSION/trim.list" \
    --apply --report "$ROM_ROOT/diagnostics/trim-report.txt"
  df -h "$ROM_ROOT"
fi
