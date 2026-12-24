#!/usr/bin/env bash
# The bootstrap rule that builds soong_build runs it under `env -i`, which strips
# the exported GOGC/GOMEMLIMIT before they reach soong_build. Inject them into
# the rule text (the same workaround used by the working Buildkite build.sh).
# Runs after repo sync and before build-stage.sh normalizes source mtimes.
set -euo pipefail
cd "${SRC:?SRC must be set to the source tree}"

GOGC="${GOGC:-20}"
GOMEMLIMIT="${GOMEMLIMIT:-9GiB}"
LIST="${TOUCH_LIST:-${ROM_ROOT:-$SRC/..}/touch-after-normalize.txt}"
mkdir -p "$(dirname "$LIST")"

mapfile -t files < <(grep -rl --binary-files=without-match 'env -i ' build 2>/dev/null || true)
if (( ${#files[@]} == 0 )); then
  echo "[fixup] no env -i bootstrap rule found under build/; leaving GOGC/GOMEMLIMIT to the environment"
  exit 0
fi

for f in "${files[@]}"; do
  if grep -q "env -i GOGC=${GOGC} GOMEMLIMIT=${GOMEMLIMIT} " "$f"; then
    echo "[fixup] $f already injects GOGC/GOMEMLIMIT"
  else
    perl -pi -e "s/env -i (?!GOGC=)/env -i GOGC=${GOGC} GOMEMLIMIT=${GOMEMLIMIT} /g" "$f"
    grep -q "env -i GOGC=${GOGC} GOMEMLIMIT=${GOMEMLIMIT} " "$f" \
      || { echo "::error::[fixup] failed to inject GOGC/GOMEMLIMIT into $f"; exit 1; }
    echo "[fixup] $f: injected GOGC=${GOGC} GOMEMLIMIT=${GOMEMLIMIT}"
  fi
  rel="${f#./}"
  grep -qxF "$rel" "$LIST" 2>/dev/null || echo "$rel" >> "$LIST"
done
