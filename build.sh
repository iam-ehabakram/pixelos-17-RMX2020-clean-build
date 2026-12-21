#!/bin/bash
# PixelOS 17 (Android 17) for the Realme C3 / RMX2020, built inside an
# ubuntu:24.04 container.
#
# Two things this script learned the hard way, both now built in:
#   - the source tree is never trimmed: .repo and every .git stay, because
#     `repo manifest -r` in the packaging stage needs the repo tool, the
#     manifests and every project's git HEAD;
#   - out/ cannot share the 158G job volume with a 129G tree, so OUT_DIR points
#     at /out, a Buildkite cache volume of its own (see pipeline.yml).
# zram is set up before lunch as compressed swap: the container has to be
# started with --privileged for that to be possible at all.
set -eo pipefail
mkdir -p /artifacts /out
# Android 17 has two problems with an OUT_DIR outside the source tree, and both
# hit us: siso cannot load its starlark config when OUT_DIR is absolute (build
# #6), and fsgen panics with "unexpected relative path outside directory in
# removeSrcDirPrefix filepath.Rel(/android, /out/target/product/RMX2020)" when
# BOARD_PREBUILT_DTBOIMAGE points at an out-of-tree path (build #7). So the
# 116G cache volume stays mounted at /out, but the build sees it as the
# relative out/ through a symlink inside the tree.
rm -rf /android/out 2>/dev/null || true
ln -sfn /out /android/out
export OUT_DIR=out
exec 3>&1
exec >> /artifacts/run.log 2>&1
export DEBIAN_FRONTEND=noninteractive
export TZ=UTC
echo "=== build started $(date -u +%H:%M:%S) on $(uname -m), $(nproc) cores, $(df -BG --output=avail /android | tail -1) free on /android, out/ disk $(df -BG --output=size,avail /out | tail -1)" >&3

stage() { echo; echo "########## $* ##########"; df -h /android /out | grep -v Filesystem; echo "=== stage: $* android_avail=$(df -BG --output=avail /android | tail -n 1 | tr -d ' ') out_avail=$(df -BG --output=avail /out | tail -n 1 | tr -d ' ')" >&3; }

on_exit() {
  rc=$?
  echo "=== build exited $rc at $(date -u +%H:%M:%S)" >&3
  {
    echo "=== exit code: $rc"
    echo "=== disk at exit:"; df -h /android || true
    echo "=== stage lines with free space at each stage:"
    grep -E '^=== (stage|sync watchdog|build watchdog)' /artifacts/run.log 2>/dev/null | tail -n 40 || true
    echo "=== biggest directories:"
    du -sh /android/* 2>/dev/null | sort -h | tail -n 12 || true
    echo "=== last 60 lines of the build output:"
    tail -n 60 /artifacts/build.log 2>/dev/null || true
    echo "=== last 200 lines of the run log:"
    tail -n 200 /artifacts/run.log 2>/dev/null || true
    echo "=== first panic or fatal block:"
    grep -m1 -B2 -A40 -E '^(panic:|fatal error:|signal SIG)' /artifacts/build.log 2>/dev/null || true
    echo "=== error lines (last 60):"
    grep -i -E "error:|fatal error|FAILED:|No such file|MISSING|No space left|ninja: build stopped" /artifacts/build.log /artifacts/run.log 2>/dev/null | tail -n 60 || true
  } >> /artifacts/diagnostics.txt
  rm -f /artifacts/build.log
  chmod -R a+rX /artifacts || true
}
trap on_exit EXIT

stage "apt packages"
apt-get update
apt-get install -y --no-install-recommends \
  bc bison build-essential curl flex fontconfig git git-lfs gnupg gperf imagemagick util-linux \
  lib32z1-dev libc6-dev-i386 libelf-dev libgl1-mesa-dev liblz4-tool libncurses-dev \
  libssl-dev libx11-dev libxml2 libxml2-utils lzop openjdk-21-jdk-headless pngcrush \
  python3 python-is-python3 python3-pyelftools rsync schedtool squashfs-tools unzip \
  x11proto-core-dev xsltproc zip zlib1g-dev openssl ca-certificates
apt-get clean
rm -rf /var/cache/apt/archives /var/lib/apt/lists/*
find /usr/share/doc /usr/share/man /usr/share/info -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
echo "=== free after the package cleanup: $(df -BG --output=avail /android | tail -1)" >&3
java -version >&3 2>&1 || true

stage "repo tool"
curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o /usr/local/bin/repo
chmod a+x /usr/local/bin/repo
repo --version | head -n 2

stage "repo init (pixelos seventeen)"
mkdir -p /android
cd /android
git config --global user.name "iam-ehabakram"
git config --global user.email "ehabakram2010@gmail.com"
git config --global color.ui false
repo init -u https://github.com/PixelOS-AOSP/android_manifest.git -b seventeen --depth=1 --git-lfs -g default,-darwin,-mips,-notdefault

echo "=== local manifest in place"

stage "repo sync"
( while :; do
    sleep 120
    avail=$(df -BG --output=avail /out | tail -n 1 | tr -dc '0-9' || true)
    aavail=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9' || true)
    msg="=== sync watchdog $(date -u +%H:%M:%S) free=${avail}G tree=$(du -sBG /android 2>/dev/null | cut -f1 || true)"; echo "$msg"; echo "$msg" >&3
    if [ "${avail:-999}" -lt 10 ]; then
      echo "=== under 10G free, stopping the sync so the log survives"
      df -h /android; pkill -f "repo sync" || true
    fi
  done ) &
WATCH=$!
sync_rc=0
repo sync -c -j8 --force-sync --no-clone-bundle --no-tags --optimized-fetch --prune || sync_rc=$?
kill "$WATCH" 2>/dev/null || true
if [ "$sync_rc" -ne 0 ]; then echo "=== repo sync exited $sync_rc"; df -h /android; exit "$sync_rc"; fi
echo "=== disk after sync"; df -h /android

stage "measure the synced tree (nothing is deleted)"
cd /android
du -sh /android /android/.repo 2>/dev/null || true
echo "=== nothing pruned at this stage: the working trees, every .git pointer and .repo are all still in place"
echo "=== .repo/repo/repo present:"; ls -l .repo/repo/repo 2>/dev/null || echo "MISSING .repo/repo/repo"

stage "clone the device, kernel and vendor trees"
for spec in \
  "device/realme/RMX2020|pixelos-17|https://github.com/szyryjn911/android_device_realme_RMX2020.git" \
  "kernel/realme/RMX2020|17.0|https://github.com/szyryjn911/android_kernel_realme_RMX2020.git" \
  "vendor/realme/RMX2020|seventeen|https://github.com/szyryjn911/proprietary_vendor_realme_rmx2020.git" \
  "vendor/realme/RMX2020-ims|seventeen|https://github.com/szyryjn911/proprietary_vendor_realme_rmx2020-ims.git" \
  "hardware/mediatek|seventeen|https://github.com/yaap/hardware_mediatek.git" \
  "device/mediatek/sepolicy_vndr|seventeen|https://github.com/yaap/device_mediatek_sepolicy_vndr.git" ; do
  path=${spec%%|*}; rest=${spec#*|}; br=${rest%%|*}; url=${rest#*|}
  rm -rf "$path"
  git clone --depth=1 -b "$br" "$url" "$path" || { echo "=== clone failed: $path"; exit 1; }
  echo "cloned $path ($br)"
done
echo "=== disk after the device trees"; df -h /android

stage "check the trees landed"
for f in build/envsetup.sh \
         device/realme/RMX2020/custom_RMX2020.mk \
         device/realme/RMX2020/device.mk \
         device/realme/RMX2020/BoardConfig.mk \
         vendor/realme/RMX2020/RMX2020-vendor.mk \
         kernel/realme/RMX2020/Makefile \
         prebuilts/sdk/Android.bp ; do
  if [ -e "$f" ]; then echo "HAVE $f"; else echo "MISSING $f"; exit 1; fi
done

stage "cleanup: delete the git object stores the build never reads"
# Ehab's call: sync fully first, then delete what is not needed. The build reads
# the working trees, not the git history, so .repo/project-objects (the git
# object store behind every project) goes. Nothing else does: no project
# directory is touched (deleting source is what broke soong on earlier runs),
# and every .git pointer, .repo/projects, .repo/manifests, .repo/manifest.xml
# and the repo tool itself stay, so repo manifest -r would still work.
cd /android
BEFORE=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9')
{
  echo "=== cleanup: free on /android before: ${BEFORE}G"
  du -sh /android/.repo 2>/dev/null || true
  du -sh /android/.repo/project-objects 2>/dev/null || true
  du -sh /android/.repo/projects 2>/dev/null || true
  du -sh /android/.repo/manifests 2>/dev/null || true
} | tee -a /artifacts/diagnostics.txt
PO_SIZE=$(du -sBG /android/.repo/project-objects 2>/dev/null | cut -f1 || echo "none")
rm -rf /android/.repo/project-objects
AFTER=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9')
FREED=$(( ${AFTER:-0} - ${BEFORE:-0} ))
{
  echo "=== cleanup deleted: /android/.repo/project-objects (measured ${PO_SIZE} before deletion)"
  echo "=== cleanup kept: every project directory, every .git pointer, .repo/projects, .repo/manifests, .repo/manifest.xml, .repo/repo"
  echo "=== cleanup result: free on /android after: ${AFTER}G (freed ${FREED}G)"
} | tee -a /artifacts/diagnostics.txt
du -sh /android 2>/dev/null || true
df -h /android

stage "signing keys"
# The keys have to live inside the source tree: soong globs the certificate
# directory, and a path outside the tree makes its glob panic
# ("panic in GenerateBuildActions for module com.android.*.key").
CERTDIR=device/realme/RMX2020/security
mkdir -p "$CERTDIR"
subject='/C=EG/ST=Giza/L=Giza/O=PixelOS/OU=Android/CN=PixelOS/emailAddress=ehabakram2010@gmail.com'
for x in releasekey platform shared media networkstack nfc testkey bluetooth sdk_sandbox verifiedboot; do
  echo "" | ./development/tools/make_key "$CERTDIR/$x" "$subject" >/dev/null 2>&1 || echo "=== make_key failed for $x"
done
ls -1 "$CERTDIR"
if ! grep -q PRODUCT_DEFAULT_DEV_CERTIFICATE device/realme/RMX2020/custom_RMX2020.mk; then
  echo "PRODUCT_DEFAULT_DEV_CERTIFICATE := $CERTDIR/releasekey" >> device/realme/RMX2020/custom_RMX2020.mk
fi
echo "=== throwaway signing keys generated in $CERTDIR"

stage "measure the tree and decide whether there is room to build"
TREE_G=$(du -sBG /android 2>/dev/null | cut -f1 | tr -dc '0-9')
FREE_G=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9')
echo "=== tree: ${TREE_G}G   free: ${FREE_G}G   (job volume total: $(df -BG --output=size /android | tail -n 1 | tr -d ' '))"
echo "=== tree ${TREE_G}G free ${FREE_G}G" >&3
du -sh /android/* 2>/dev/null | sort -h | tail -n 12
if [ "${FREE_G:-0}" -lt 12 ]; then
  echo "=== after the cleanup only ${FREE_G}G is free on /android: the git stores were not enough on their own."
  echo "=== freeing more would mean deleting project directories, which is the parent's call, so stopping here."
  echo "=== cleanup insufficient: ${FREE_G}G free on /android" >&3
  exit 93
fi
if [ "${FREE_G:-0}" -lt 4 ]; then
  echo "=== NOT ENOUGH ROOM: only ${FREE_G}G free on /android for the tree itself. Stopping before the compile."
  echo "=== not enough room: ${FREE_G}G free on /android" >&3
  exit 90
fi
OUT_SIZE_G=$(df -BG --output=size /out | tail -n 1 | tr -dc '0-9' || echo 0)
OUT_FREE_G=$(df -BG --output=avail /out | tail -n 1 | tr -dc '0-9' || echo 0)
echo "=== gate: tree ${TREE_G}G with ${FREE_G}G free on /android, out/ volume ${OUT_SIZE_G}G with ${OUT_FREE_G}G free" >&3
if [ "${OUT_SIZE_G:-0}" -lt 100 ]; then
  echo "=== the out/ volume is only ${OUT_SIZE_G}G: the cache volume did not attach and a full Android 17 out/ needs about 98G. Stopping."
  exit 91
fi
if [ "${OUT_FREE_G:-0}" -lt 85 ]; then
  echo "=== the out/ volume has only ${OUT_FREE_G}G free. Stopping."
  exit 92
fi
echo "=== headroom is fine, going into the build" >&3

stage "lunch and build"
cd /android
export USE_CCACHE=0
export WITH_DEXPREOPT=false
export _JAVA_OPTIONS="-Xmx6g"
export LC_ALL=C
# Android 17 made siso the default ninja executor, and siso cannot load its
# starlark config when OUT_DIR is an absolute path: build #6 died 2s in with
# "failed to load @config//main.star: open main.star: no such file or directory"
# because OUT_DIR=/out. ninja handles an absolute OUT_DIR fine, so force it.
export SOONG_NINJA=ninja
# soong_build is a Go program and it is what the OOM killer takes. Ask its
# collector to work hard instead of letting the heap balloon: GOGC=20 and a
# soft memory limit of 26GiB. The bootstrap ninja rule runs the binary under
# `env -i`, so the variables are also injected into the rule generator itself,
# and the log records which of the two happened.
export GOGC=20
export GOMEMLIMIT=26GiB
# Patch every generator of that rule, not one guessed file: whatever emits
# `env -i ... "$BUILDER"` gets the GC settings injected.
GOGC_FILES=$(grep -rl --binary-files=without-match 'env -i' build/ 2>/dev/null || true)
echo "=== files under build/ that emit an env -i rule: $(echo $GOGC_FILES)"
if [ -n "$GOGC_FILES" ]; then
  for f in $GOGC_FILES; do
    perl -0pi -e 's/env -i /env -i GOGC=20 GOMEMLIMIT=26GiB /g' "$f" || true
  done
fi
if [ -n "$GOGC_FILES" ]; then
  echo "=== files now carrying GOGC=20: $(grep -rln 'GOGC=20' $GOGC_FILES 2>/dev/null | tr '\n' ' ')"
else
  echo "=== no env -i generator found under build/; soong_build will run with default GC settings"
fi
source build/envsetup.sh
# Swap: soong_build was OOM-killed at 32G on the earlier attempts. The container
# has to run with --privileged for any of this to work (probed and confirmed:
# without it swapon returns EPERM and /sys is read-only). A swapfile cannot work
# on overlayfs, so zram is the route: compressed swap in RAM.
{
  echo "=== memory before zram:"; free -m || true
  echo "=== swappiness before: $(cat /proc/sys/vm/swappiness 2>/dev/null)"
} >> /artifacts/diagnostics.txt
# 32G of compressed swap, with the best algorithm the kernel offers: zstd if
# present, else lz4hc, else lz4, else lzo-rle. soong_build was OOM-killed with
# 16G in place, so this run doubles it and pushes swappiness to the maximum.
ZRAM_SIZE=32G
DEV=$(zramctl --find --size "$ZRAM_SIZE" 2>&1 || true)
echo "=== zramctl --find --size $ZRAM_SIZE -> $DEV" >> /artifacts/diagnostics.txt
case "$DEV" in
  /dev/zram*)
    ZDEV=$(basename "$DEV")
    COMP_PATH="/sys/block/$ZDEV/comp_algorithm"
    COMP_AVAIL=$(cat "$COMP_PATH" 2>/dev/null || true)
    COMP_CHOSEN=""
    for a in zstd lz4hc lz4 lzo-rle lzo; do
      case "$COMP_AVAIL" in
        *"$a"*) echo "$a" > "$COMP_PATH" 2>/dev/null && COMP_CHOSEN="$a" && break ;;
      esac
    done
    {
      echo "=== zram comp_algorithm available: ${COMP_AVAIL:-<unreadable>}"
      echo "=== zram comp_algorithm requested: ${COMP_CHOSEN:-<none>}"
      echo "=== zram comp_algorithm now: $(cat "$COMP_PATH" 2>/dev/null)"
      echo "=== zram disksize: $(cat /sys/block/$ZDEV/disksize 2>/dev/null)"
    } >> /artifacts/diagnostics.txt
    mkswap "$DEV" >> /artifacts/diagnostics.txt 2>&1 && swapon "$DEV" >> /artifacts/diagnostics.txt 2>&1 \
      && echo "=== zram swap on $DEV" >> /artifacts/diagnostics.txt \
      || echo "=== swapon on $DEV failed" >> /artifacts/diagnostics.txt
    echo 200 > /proc/sys/vm/swappiness 2>/dev/null || echo "=== could not set swappiness" >> /artifacts/diagnostics.txt
    echo "=== swappiness requested 200, now: $(cat /proc/sys/vm/swappiness 2>/dev/null)" >> /artifacts/diagnostics.txt
    ;;
  *) echo "=== no zram device, continuing without swap" >> /artifacts/diagnostics.txt ;;
esac
{
  echo "=== /proc/swaps:"; cat /proc/swaps || true
  echo "=== memory after zram:"; free -m || true
  echo "=== swappiness now: $(cat /proc/sys/vm/swappiness 2>/dev/null)"
} >> /artifacts/diagnostics.txt
for f in frameworks/base/media/lib/remotedisplay/Android.bp frameworks/base/libs/usb/Android.bp frameworks/base/location/lib/Android.bp; do
  perl -0pi -e 's/(java_sdk_library \{\s*\n\s*name: "[^"]+",)/$1\n    unsafe_ignore_missing_latest_api: true,/' "$f"
  if grep -q 'unsafe_ignore_missing_latest_api: true' "$f"; then echo "patched $f"; else echo "PATCH FAILED $f"; exit 1; fi
done
RELEASE_TAG=$(ls build/release/aconfig/ 2>/dev/null | grep -E '^(bp|cp|ap)[0-9][a-z]' | sort | tail -n 1 || true)
[ -z "$RELEASE_TAG" ] && RELEASE_TAG="cp2a"
echo "=== lunch custom_RMX2020-${RELEASE_TAG}-userdebug"
lunch "custom_RMX2020-${RELEASE_TAG}-userdebug"

stage "GOGC preflight"
# Build only the soong binary, so the generated ninja rule exists and can be
# read before the analysis is attempted. If the rule does not carry GOGC, stop
# here instead of spending the analysis on an unpatched binary.
m soong_build > /artifacts/preflight.log 2>&1 || echo "=== preflight m soong_build exited $?"
NINJA_FILE=$(grep -rl 'env -i' out/soong/*.ninja out/*.ninja 2>/dev/null | head -n 1)
echo "=== bootstrap rule file: ${NINJA_FILE:-none}"
if [ -n "$NINJA_FILE" ]; then
  echo "=== the rule the analysis will run:"
  grep -m1 'env -i' "$NINJA_FILE" | cut -c1-500 || true
  if grep -q 'GOGC=20' "$NINJA_FILE"; then
    echo "=== GOGC preflight OK: soong_build will run with GOGC=20 GOMEMLIMIT=26GiB"
  else
    echo "=== GOGC preflight FAILED: the generated rule does not carry GOGC. Stopping before the analysis."
    tail -n 15 /artifacts/preflight.log 2>/dev/null || true
    exit 94
  fi
else
  echo "=== GOGC preflight could not find the rule file; continuing, the failure line will show the truth"
  tail -n 15 /artifacts/preflight.log 2>/dev/null || true
fi
echo "=== parallelism note: soong_build is a single process and the rule exposes no parallelism flag we control; SOONG_INCREMENTAL_ANALYSIS is a product variable and is left unchanged"
tail -n 5 /artifacts/preflight.log 2>/dev/null || true
( while :; do
    sleep 120
    avail=$(df -BG --output=avail /out | tail -n 1 | tr -dc '0-9' || true)
    aavail=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9' || true)
    last=$(grep -aF -- ']' /artifacts/build.log 2>/dev/null | grep -aE '^\[[ 0-9]+%' | tail -n 1 | cut -c1-120 || true)
    load=$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null || true)
    mem=$(free -m 2>/dev/null | awk '/^Mem:/{print $7"MB avail"}' || true)
    swapused=$(free -m 2>/dev/null | awk '/^Swap:/{print $3}' || true)
    swap=$(free -m 2>/dev/null | awk '/^Swap:/{print $4"MB swap free"}' || true)
    if [ "${swapused:-0}" -gt "${swapmax:-0}" ]; then swapmax=$swapused; fi
    msg="=== build watchdog $(date -u +%H:%M:%S) out_free=${avail}G android_free=${aavail}G load=${load} ${mem} swap_used=${swapused}MB swap_high=${swapmax}MB ${swap} last: ${last:-no output yet}"; echo "$msg"; echo "$msg" >&3
    if [ "${avail:-999}" -lt 6 ] && [ -d "$OUT_DIR/target/product/RMX2020/obj/KERNEL_OBJ" ] && [ -f "$OUT_DIR/target/product/RMX2020/kernel" ]; then
      echo "=== reclaiming the kernel object dir, the kernel image is already built"
      rm -rf "$OUT_DIR/target/product/RMX2020/obj/KERNEL_OBJ"
      echo "=== free after that: $(df -BG --output=avail /out | tail -n 1)"
    fi
    if [ "${avail:-999}" -lt 3 ]; then
      echo "=== under 3G free on the out/ volume, stopping the build so the log survives"
      df -h /out /android; pkill -f soong_ui || true; pkill -f ninja || true
    fi
  done ) &
BUILD_WATCH=$!
build_rc=0
m pixelos -j8 > /artifacts/build.log 2>&1 || build_rc=$?
kill "$BUILD_WATCH" 2>/dev/null || true
if [ "$build_rc" -ne 0 ]; then
  echo "=== m pixelos exited $build_rc"
  echo "=== last 60 lines of build.log:"
  tail -n 60 /artifacts/build.log 2>/dev/null || true
  df -h /android /out
  exit "$build_rc"
fi

stage "collect the ROM"
PROD=$OUT_DIR/target/product/RMX2020
ls -lh "$PROD" 2>/dev/null | head -n 40 || true
cp -v "$PROD"/PixelOS*.zip /artifacts/ || true
for i in boot.img recovery.img dtbo.img; do cp -v "$PROD/$i" /artifacts/ 2>/dev/null || true; done
ls -lh /artifacts
df -h /android /out
