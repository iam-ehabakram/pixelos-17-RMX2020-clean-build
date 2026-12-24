#!/usr/bin/env bash
# Create a small host-filesystem swap file after repo sync has finished.
# The ROM workspace image is preallocated, so this uses only the reserved host space.
# Usage: enable-swap.sh [size_gb]
set -Eeuo pipefail

SWAP_GB="${1:-2}"
SWAP_FILE="${SWAP_FILE:-/mnt/pixelos-build.swap}"
KEEP_FREE_MB="${KEEP_FREE_MB:-5120}" # leave 5 GiB for runner/artifact staging

[[ "$SWAP_GB" =~ ^[0-9]+$ ]] || { echo "SWAP_GB must be an integer" >&2; exit 2; }
[[ "$KEEP_FREE_MB" =~ ^[0-9]+$ ]] || { echo "KEEP_FREE_MB must be an integer" >&2; exit 2; }

sudo swapoff "$SWAP_FILE" 2>/dev/null || true
sudo rm -f "$SWAP_FILE"
if (( SWAP_GB == 0 )); then
  echo "[swap] disk swap disabled (0 GB); zram only."
  free -h; sudo swapon --show || true
  exit 0
fi
FREE_MB="$(df --output=avail -B1M "$(dirname "$SWAP_FILE")" | tail -1 | xargs)"
BUDGET_MB=$((FREE_MB - KEEP_FREE_MB))
TARGET_MB=$((SWAP_GB * 1024))
(( BUDGET_MB < TARGET_MB )) && TARGET_MB="$BUDGET_MB"

if (( TARGET_MB < 1024 )); then
  echo "::warning::Skipping disk swap: only ${FREE_MB} MiB host space is free; keeping ${KEEP_FREE_MB} MiB for runner/artifact staging."
  sudo swapon --show
  exit 0
fi

if ! sudo fallocate -l "${TARGET_MB}M" "$SWAP_FILE"; then
  sudo rm -f "$SWAP_FILE"
  echo "::warning::Could not allocate ${TARGET_MB} MiB for disk swap; continuing without disk swap."
  exit 0
fi
if ! sudo chmod 600 "$SWAP_FILE" \
  || ! sudo mkswap -q "$SWAP_FILE" \
  || ! sudo swapon -p 0 "$SWAP_FILE"; then
  sudo swapoff "$SWAP_FILE" 2>/dev/null || true
  sudo rm -f "$SWAP_FILE"
  echo "::warning::Could not enable disk swap; continuing without disk swap."
  exit 0
fi
echo "Enabled ${TARGET_MB} MiB disk swap at $SWAP_FILE"
free -h
sudo swapon --show
df -hT "$(dirname "$SWAP_FILE")"
