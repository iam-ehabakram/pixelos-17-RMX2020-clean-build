#!/usr/bin/env bash
# Execute one build window.
# Usage: build-stage.sh <deadline_epoch> [resumed=0|1] [target]
# Writes: $ROM_ROOT/status = done | timeout | failed
set -uo pipefail
source "$(dirname "$0")/env.sh"
# ulimit is process-local, so set it in this shell before starting Soong.
ulimit -n 65535 || true
DEADLINE="$1"
# Argument 2 is retained for workflow call-site compatibility. Source mtime
# normalization is unconditional so every stage presents Siso with the same
# source timestamps, including the first stage that creates its filesystem state.
TARGET="${3:-$BUILD_TARGET}"
cd "$SRC"

set +u
if ! source "$REPO_DIR/scripts/lunch.sh"; then
  echo failed > "$ROM_ROOT/status"
  exit 1
fi
set -u

# Every stage runs on a fresh checkout. Normalize source timestamps on stage 1
# as well as resumed stages so Siso sees identical source mtimes when it restores
# its filesystem state from out/. The source content is pinned by the manifest.
echo "[stage] normalizing source mtimes to the baseline timestamp"
find . -path ./out -prune -o -path ./.repo -prune -o -print0 \
  | xargs -0 -P"$(nproc)" -n 5000 touch -h -d @946684800 -- 2>/dev/null || true

# Files our fixes changed on top of the pinned source (stock kernel overlay, BPF-less patches, ...)
# got the baseline mtime too, which can hide the change from a restored siso state. Give just those
# files a current mtime so their dependents rebuild. The list is written by the fixes this stage.
TOUCH_LIST="$ROM_ROOT/touch-after-normalize.txt"
if [[ -s "$TOUCH_LIST" ]]; then
  n=0
  while IFS= read -r f; do
    [[ -n "$f" && -e "$SRC/$f" ]] && { touch -h -- "$SRC/$f" && n=$((n + 1)); }
  done < <(sort -u "$TOUCH_LIST")
  echo "[stage] bumped mtime of $n source file(s) changed by CI fixes"
fi

NOW="$(date +%s)"
SECS=$((DEADLINE - NOW))
echo "[stage] build time remaining: $((SECS / 60)) minutes"
if (( SECS < 600 )); then
  echo timeout > "$ROM_ROOT/status"
  exit 0
fi

JOBS="$(nproc)"

# Keep Go (soong_build and friends) from growing past what the runner can hold,
# and keep the VM responsive by killing the biggest process if memory runs out.
export GOMEMLIMIT="${GOMEMLIMIT:-9GiB}"
export GOGC="${GOGC:-20}"
"$REPO_DIR/scripts/mem-guard.sh" start || true

# Put the build in its own cgroup with a soft memory ceiling (memory.high). When
# soong_build wants more than the ceiling the kernel throttles and swaps out only
# that cgroup, instead of reclaiming pages from the runner agent and sshd. That
# is what turns "VM starved -> hosted runner lost communication" into a slow but
# alive build. Best effort: silently skipped if cgroup v2 is not writable.
if [[ -z "${BUILD_MEM_HIGH:-}" ]]; then
  _total_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
  BUILD_MEM_HIGH="$(( _total_mb - 3500 ))M"
fi
CG=/sys/fs/cgroup/pixelosbuild
if [[ -f /sys/fs/cgroup/cgroup.controllers ]] && grep -qw memory /sys/fs/cgroup/cgroup.controllers; then
  sudo sh -c "echo +memory > /sys/fs/cgroup/cgroup.subtree_control" 2>/dev/null || true
  if sudo mkdir -p "$CG" 2>/dev/null \
     && sudo sh -c "echo $BUILD_MEM_HIGH > $CG/memory.high && echo $$ > $CG/cgroup.procs" 2>/dev/null; then
    echo "[stage] build cgroup $CG memory.high=$BUILD_MEM_HIGH"
  else
    echo "[stage] build cgroup not available; continuing without memory.high"
  fi
fi

set +e
# Keep a copy of the build output so progress can be published and tailed.
mkdir -p "$ROM_ROOT/diagnostics"
BUILD_LOG="$ROM_ROOT/diagnostics/build.log"
: > "$BUILD_LOG"
"$REPO_DIR/scripts/progress.sh" start || true

# Prevent temporary GitHub Actions tokens from entering Soong's environment/log.
_PROGRESS_GH_TOKEN="${GH_TOKEN:-}"
unset GH_TOKEN

# A big swap (stage 1 of a fresh build) is only needed while Soong analyses Android.bp; shrink it afterwards.
SHRINK_PID=""
big_swap_mb="$(swapon --show=NAME,SIZE --bytes --noheadings 2>/dev/null | awk '$1 ~ /pixelos-build.swap/ {print int($2/1048576)}' | head -1)"
if [[ "${big_swap_mb:-0}" -gt 30000 ]]; then
  BUILD_LOG="$BUILD_LOG" "$REPO_DIR/scripts/shrink-swap.sh" "$PWD" 4 >> "$BUILD_LOG" 2>&1 &
  SHRINK_PID=$!
  echo "[stage] big swap (${big_swap_mb} MiB) will be replaced by 12 GB after the analysis (pid $SHRINK_PID)"
fi

# soong_ui force-kills everything 3 s after it receives a signal, which is far too short for siso to save its
# filesystem state (.siso_fs_state). So shortly before the deadline we interrupt siso itself and give it
# time to save and exit; soong_ui then ends on its own. The timeout below stays as the backstop.
GRACE_MIN="${SISO_STOP_GRACE_MIN:-12}"
STOP_FLAG="$ROM_ROOT/graceful_stop"
rm -f "$STOP_FLAG"
graceful_stop() {
  local why="$1" max="${2:-600}" waited=0
  echo "[stage] graceful stop ($why): interrupting siso only, up to ${max}s to save" | tee -a "$BUILD_LOG"
  : > "$STOP_FLAG"
  pkill -INT -u "$(id -u)" -x siso || echo "[stage] no siso process found to interrupt" | tee -a "$BUILD_LOG"
  while pgrep -u "$(id -u)" -x siso >/dev/null 2>&1 && (( waited < max )); do sleep 5; waited=$((waited + 5)); done
  if pgrep -u "$(id -u)" -x siso >/dev/null 2>&1; then
    echo "[stage] siso still running after ${waited}s; the timeout below will end it" | tee -a "$BUILD_LOG"
  else
    echo "[stage] siso exited after ${waited}s" | tee -a "$BUILD_LOG"
  fi
}
WATCH_PID=""
if (( SECS > (GRACE_MIN + 20) * 60 )); then
  ( sleep $(( SECS - GRACE_MIN * 60 )); graceful_stop "deadline in ${GRACE_MIN} min" $(( (GRACE_MIN - 2) * 60 )) ) &
  WATCH_PID=$!
fi
# Test mode (TEST_COMPILE_MIN > 0): also stop siso that many minutes after the compile starts, so a
# stop-and-resume test does not need a whole 6-hour stage.
TEST_WATCH_PID=""
if (( ${TEST_COMPILE_MIN:-0} > 0 )); then
  (
    until grep -q '^Starting ninja' "$BUILD_LOG" 2>/dev/null; do sleep 20; done
    echo "[test] compile started; will stop siso after ${TEST_COMPILE_MIN} min" | tee -a "$BUILD_LOG"
    sleep $(( TEST_COMPILE_MIN * 60 ))
    graceful_stop "test mode" 600
  ) &
  TEST_WATCH_PID=$!
fi

timeout -s INT -k 600 "$SECS" build/soong/soong_ui.bash --make-mode "$TARGET" -j"$JOBS" -k 2>&1 | tee -a "$BUILD_LOG"

rc=${PIPESTATUS[0]}
[[ -n "${SHRINK_PID:-}" ]] && kill "$SHRINK_PID" 2>/dev/null || true
for _p in "$WATCH_PID" "$TEST_WATCH_PID"; do [[ -n "$_p" ]] && { pkill -P "$_p" 2>/dev/null; kill "$_p" 2>/dev/null; } || true; done
# A build that we stopped on purpose ends like one that hit its deadline: the next stage resumes it.
if [[ -f "$STOP_FLAG" && "$rc" != 0 ]]; then
  echo "[stage] ended by our graceful stop (soong rc=$rc); treating as a deadline stop"
  rc=124
fi

if [[ -n "$_PROGRESS_GH_TOKEN" ]]; then
  export GH_TOKEN="$_PROGRESS_GH_TOKEN"
else
  unset GH_TOKEN
fi
unset _PROGRESS_GH_TOKEN

set -e
"$REPO_DIR/scripts/progress.sh" stop || true
"$REPO_DIR/scripts/mem-guard.sh" stop || true
# Show the memory trace in the job log (the artifact is not readable if the job dies).
if [[ -f "$ROM_ROOT/diagnostics/mem.log" ]]; then
  echo "[mem] peak/guard summary:"
  grep -E '^!!!|^===' "$ROM_ROOT/diagnostics/mem.log" | tail -n 20 || true
  echo "[mem] last samples:"
  tail -n 25 "$ROM_ROOT/diagnostics/mem.log" || true
  echo "[mem] lowest MemAvailable (MB):"
  grep -oE 'avail=[0-9]+' "$ROM_ROOT/diagnostics/mem.log" | cut -d= -f2 | sort -n | head -1 || true
fi
# --- diagnostics: did siso keep its state, and where did this stage's compile start and end? ---
echo "[diag] siso state files at the end of this stage:"
ls -la --time-style=full-iso out/.siso_fs_state out/.siso_fs_state.journal out/.siso_deps 2>&1 | cut -c1-170 || true
echo "[diag] siso log lines about its state:"
grep -h -i -E 'entryState|ninvalidate|nnotexist|fs state|journal|Failed to' out/siso.INFO 2>/dev/null | tail -n 20 | cut -c1-230 || true
awk '/^Starting ninja/{s=1;next} s && /^\[ *[0-9]+% [0-9]+\/[0-9]+\]/{ if(!f){f=$0} l=$0 } END{print "[diag] first compile line: " f; print "[diag] last compile line:  " l}' "$BUILD_LOG" 2>/dev/null || true
echo "[diag] Soong analysis runs in this stage: $(grep -c 'analyzing Android.bp' "$BUILD_LOG" 2>/dev/null || true)"
case "$rc" in
  0)   echo done > "$ROM_ROOT/status" ;;
  124) echo timeout > "$ROM_ROOT/status" ;;
  *)   echo failed > "$ROM_ROOT/status" ;;
esac

echo "[stage] soong rc=$rc status=$(cat "$ROM_ROOT/status")"
case "$(cat "$ROM_ROOT/status")" in
  done)    "$REPO_DIR/scripts/progress.sh" final "stage ${STAGE:-?} finished: ROM built" success || true ;;
  timeout) "$REPO_DIR/scripts/progress.sh" final "stage ${STAGE:-?} hit its deadline, next stage resumes" success || true ;;
  *)       "$REPO_DIR/scripts/progress.sh" final "stage ${STAGE:-?} FAILED, see the job log" failure || true ;;
esac
df -h "$ROM_ROOT"
du -sh out 2>/dev/null || true
exit 0
