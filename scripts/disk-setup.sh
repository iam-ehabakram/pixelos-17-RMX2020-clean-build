#!/usr/bin/env bash
# Create the largest practical compressed Btrfs workspace before installing
# the remaining Android host packages. Do NOT allocate disk swap before sync:
# that reduced the old ROM workspace by 12 GiB.
# Usage: disk-setup.sh [mountpoint]
set -Eeuo pipefail

MP="${1:-/home/runner/rom}"
ROOT_RESERVE_MB="${ROOT_RESERVE_MB:-5120}"       # retain 5 GiB on the host filesystem
MNT_RESERVE_MB="${MNT_RESERVE_MB:-5120}"
MIN_WORKSPACE_MB="${MIN_WORKSPACE_MB:-117760}" # 115 GiB minimum
ZRAM_GB="${ZRAM_GB:-16}"

for value in "$ROOT_RESERVE_MB" "$MNT_RESERVE_MB" "$MIN_WORKSPACE_MB" "$ZRAM_GB"; do
  [[ "$value" =~ ^[0-9]+$ ]] || { echo "Invalid numeric disk setting: $value" >&2; exit 2; }
done

if mountpoint -q "$MP"; then
  echo "Refusing to replace an already-mounted workspace: $MP" >&2
  exit 1
fi

# Install only the tool needed to format the workspace before measuring free
# space. The larger Android dependency set is installed after the image exists.
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends btrfs-progs >/dev/null
sudo apt-get clean

# Start source sync without a disk swapfile. zram uses compressed RAM and does
# not reserve any of the host disk capacity needed by Repo.
sudo swapoff -a 2>/dev/null || true
sudo rm -f /mnt/swapfile /swapfile /mnt/pixelos-build.swap

ROOT_DEV="$(df --output=source / | tail -1 | xargs)"
MNT_DEV="$(df --output=source /mnt | tail -1 | xargs)"
ROOT_FREE_MB="$(df --output=avail -B1M / | tail -1 | xargs)"
MNT_FREE_MB="$(df --output=avail -B1M /mnt | tail -1 | xargs)"

IMGS=()
if [[ "$ROOT_DEV" == "$MNT_DEV" ]]; then
  ROOT_IMG_MB=$((ROOT_FREE_MB - ROOT_RESERVE_MB))
  if (( ROOT_IMG_MB < MIN_WORKSPACE_MB )); then
    echo "Not enough room for the ROM workspace: ${ROOT_IMG_MB} MiB available; need at least ${MIN_WORKSPACE_MB} MiB after the ${ROOT_RESERVE_MB} MiB host reserve." >&2
    exit 1
  fi
  sudo fallocate -l "${ROOT_IMG_MB}M" /pv-root.img
  IMGS+=(/pv-root.img)
else
  ROOT_IMG_MB=$((ROOT_FREE_MB - ROOT_RESERVE_MB))
  MNT_IMG_MB=$((MNT_FREE_MB - MNT_RESERVE_MB))

  if (( ROOT_IMG_MB < 4096 )); then
    echo "Not enough free space on / for the ROM workspace (${ROOT_IMG_MB} MiB after reserve)." >&2
    exit 1
  fi
  if (( MNT_IMG_MB > 4096 )); then
    sudo fallocate -l "${MNT_IMG_MB}M" /mnt/pv-mnt.img
    IMGS+=(/mnt/pv-mnt.img)
  fi
  sudo fallocate -l "${ROOT_IMG_MB}M" /pv-root.img
  IMGS+=(/pv-root.img)

  TOTAL_IMG_MB=$((ROOT_IMG_MB + (MNT_IMG_MB > 4096 ? MNT_IMG_MB : 0)))
  if (( TOTAL_IMG_MB < MIN_WORKSPACE_MB )); then
    echo "Combined ROM workspace is too small: ${TOTAL_IMG_MB} MiB; need at least ${MIN_WORKSPACE_MB} MiB." >&2
    exit 1
  fi
fi

# Optional compressed RAM swap. This has no fixed host-disk allocation.
if sudo modprobe zram 2>/dev/null; then
  Z="$(sudo zramctl --find --size "${ZRAM_GB}G" --algorithm zstd 2>/dev/null || true)"
  if [[ -n "$Z" ]] && sudo mkswap -q "$Z" && sudo swapon -p 100 "$Z"; then
    echo "Enabled ${ZRAM_GB} GiB zram swap on $Z"
  else
    echo "::warning::Could not configure zram; continuing without zram swap."
  fi
else
  echo "::warning::zram module unavailable; continuing without zram swap."
fi

sudo sysctl -qw vm.swappiness=100 vm.overcommit_memory=1 || true

# Keep the hosted runner agent alive under memory pressure.
for p in $(pgrep -f 'Runner.Listener|Runner.Worker|actions-runner' || true); do
  echo -1000 | sudo tee "/proc/$p/oom_score_adj" >/dev/null 2>&1 || true
done

LOOPS=()
for img in "${IMGS[@]}"; do
  LOOPS+=("$(sudo losetup --find --show "$img")")
done
sudo mkfs.btrfs -q -f -d single -m single -L rom "${LOOPS[@]}"
# Register every backing loop device when / and /mnt are separate filesystems.
sudo btrfs device scan "${LOOPS[@]}"
sudo mkdir -p "$MP"
sudo mount -o compress-force=zstd:1,noatime,space_cache=v2,commit=120 "${LOOPS[0]}" "$MP"
sudo chown runner:runner "$MP"

printf '\n== Memory and swap ==\n'
free -h
sudo swapon --show
printf '\n== Host filesystems ==\n'
df -hT / /mnt
printf '\n== ROM workspace ==\n'
df -hT "$MP"
sudo btrfs filesystem usage -b "$MP"
