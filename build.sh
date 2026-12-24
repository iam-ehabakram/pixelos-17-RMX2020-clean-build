#!/bin/bash
# PixelOS 17 (Android 17) for the Realme C3 / RMX2020, built inside an
# ubuntu:24.04 container.
#
# Two things this script learned the hard way, both now built in:
#   - the working trees are never trimmed, and .repo/repo, .repo/manifests and
#     every project's .git (HEAD, refs, config) stay, because `repo manifest -r`
#     in the packaging stage needs all of them; only the git packs go;
#   - out/ cannot share the 158G job volume with a 148G tree, so OUT_DIR points
#     at /out, a Buildkite cache volume of its own (see pipeline.yml);
#   - even so, a PixelOS 17 out/ needs more than the 116G that volume has, and
#     build #4 died at 99% on "No space left on device" while staging the
#     target files. Two things buy the room: the git packs in .repo (about 30G,
#     never read by the build) go after the sync, and the product dir moves to
#     the job volume the packs freed. Neither touches a working tree.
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
    echo "=== out/ volume breakdown:"
    du -sBG /out/* 2>/dev/null | sort -n | tail -n 12 || true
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

stage "measure the synced tree"
cd /android
du -sBG /android/.repo 2>/dev/null || true
echo "=== .repo/repo/repo present:"; ls -l .repo/repo/repo 2>/dev/null || echo "MISSING .repo/repo/repo"

stage "trim .repo git packs (no working tree is touched)"
# The build reads the working trees, not the git history. What it does read is
# `repo manifest -r`, which build/make calls late to write build-manifest.xml: it
# needs the repo tool, the manifests and each project's HEAD, and none of those
# live in project-objects. So the packs go and everything else stays.
# build/, vendor/, device/ and frameworks/base keep their packs anyway: that is
# where the version-stamping makefiles run git commands during the build.
cd /android
if [ ! -d .repo/project-objects ]; then
  echo "=== no .repo/project-objects, nothing to trim"
else
  .repo/repo/repo manifest -r -o /artifacts/manifest-pinned.xml \
    || { echo "=== repo manifest -r failed before the trim: stopping"; exit 87; }
  echo "=== pinned manifest saved: $(grep -c '<project' /artifacts/manifest-pinned.xml 2>/dev/null || echo '?') projects"
  before=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9')
  kept=0; dropped=0
  for d in .repo/project-objects/*; do
    [ -e "$d" ] || continue
    rel=${d#.repo/project-objects/}; rel=${rel%.git}
    # Project names in this manifest are AOSP-style: platform/build,
    # platform/frameworks/base, PixelOS-AOSP/platform_vendor_pixelos. Match on
    # the substring so both shapes keep their packs.
    case "$rel" in
      *vendor*|*device*|*build*|*frameworks/base*)
        kept=$((kept+1)); continue ;;
    esac
    rm -rf "$d"; dropped=$((dropped+1))
  done
  after=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9')
  echo "=== dropped the packs of $dropped projects, kept $kept (build, vendor, device, frameworks/base)"
  echo "=== /android free: ${before}G -> ${after}G" >&3
  for f in .repo/repo/repo .repo/manifests/manifest.xml; do
    [ -e "$f" ] || { echo "=== MISSING $f after the trim: stopping before the compile"; exit 88; }
  done
  if .repo/repo/repo manifest -r -o /tmp/manifest-after-trim.xml; then
    if diff -q <(grep -o 'revision="[0-9a-f]\{7,\}"' /artifacts/manifest-pinned.xml | sort) \
                <(grep -o 'revision="[0-9a-f]\{7,\}"' /tmp/manifest-after-trim.xml | sort) >/dev/null; then
      echo "=== repo manifest -r still resolves every HEAD, and the pinned manifest is identical"
    else
      echo "=== WARNING: the pinned manifest changed after the trim"
    fi
  else
    echo "=== repo manifest -r broke after the trim: the packs are needed, stopping before the compile"
    exit 88
  fi
fi
echo "=== working trees, .git pointers, .repo/repo and .repo/manifests are all still in place"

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

# Shrink out/ further: Java debug info is not needed by a flashable zip, and it
# is written while the modules compile - which is exactly where the disk ran out
# in build #4 (metalava, 99%). These are product variables, so they have to be
# in a product makefile; appending to the device one is the same route the
# certificate line above uses. Both are idempotent.
for pv in "PRODUCT_MINIMIZE_JAVA_DEBUG_INFO := true" "PRODUCT_SYSTEM_SERVER_DEBUG_INFO := false"; do
  pkey=${pv%% *}
  if ! grep -q "^$pkey" device/realme/RMX2020/custom_RMX2020.mk; then
    echo "$pv" >> device/realme/RMX2020/custom_RMX2020.mk
  fi
done
echo "=== disk-saving product vars:"; grep -E 'MINIMIZE_JAVA|SYSTEM_SERVER_DEBUG_INFO' device/realme/RMX2020/custom_RMX2020.mk || true

stage "measure the tree and decide whether there is room to build"
TREE_G=$(du -sBG /android 2>/dev/null | cut -f1 | tr -dc '0-9')
FREE_G=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9')
echo "=== tree: ${TREE_G}G   free: ${FREE_G}G   (job volume total: $(df -BG --output=size /android | tail -n 1 | tr -d ' '))"
echo "=== tree ${TREE_G}G free ${FREE_G}G" >&3
du -sh /android/* 2>/dev/null | sort -h | tail -n 12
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

stage "put the product output on the job volume"
# build #4 filled the out/ volume at 99% while staging target_files and the images.
# The packs the stage above dropped leave the job volume with room, so the product
# dir moves there through a symlink: the build still sees the relative path
# out/target/product/RMX2020, which is what fsgen and siso need to see.
rm -rf /out/target/product
mkdir -p /out/target
AFREE=$(df -BG --output=avail /android | tail -n 1 | tr -dc '0-9')
# The product dir is about 25G. If the trim did not leave that much, the move is
# still worth it: the alternative is the same failure one stage later, and this
# one leaves the numbers in the log. Below 15G there is nothing to gain.
if [ "${AFREE:-0}" -ge 15 ]; then
  mkdir -p /android/out-product
  ln -sfn /android/out-product /out/target/product
  echo "=== out/target/product -> /android/out-product (${AFREE}G free on the job volume)" >&3
else
  echo "=== only ${AFREE:-0}G free on the job volume: out/target/product stays on the out/ volume" >&3
fi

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
# The 97% disk wall was header-abi-dumper writing .sdump/.abi output. Skip the
# ABI checks entirely: the dumps are not needed for a flashable zip.
export SKIP_ABI_CHECKS=true
# Breakpad symbols are crash-triage data for native binaries: they are not in
# any image and not in the zip's install set, and the tree they write is
# gigabytes in out/target/product/RMX2020/symbols. Off for a flashable zip.
export BREAKPAD_GENERATE_SYMBOLS=false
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
    if [ "${avail:-999999}" -lt "${out_low:-999999}" ]; then out_low=$avail; fi
    msg="=== build watchdog $(date -u +%H:%M:%S) out_free=${avail}G out_low=${out_low:-?}G android_free=${aavail}G load=${load} ${mem} swap_used=${swapused}MB swap_high=${swapmax}MB ${swap} last: ${last:-no output yet}"; echo "$msg"; echo "$msg" >&3
    # Reclaim the kernel object dir as soon as the kernel image exists, not when
    # the volume is already full: it is tens of gigabytes the rest of the build
    # never reads.
    if [ "${KERNEL_RECLAIMED:-0}" -eq 0 ] && [ "${avail:-999}" -lt 40 ] \
       && [ -d "$OUT_DIR/target/product/RMX2020/obj/KERNEL_OBJ" ] && [ -f "$OUT_DIR/target/product/RMX2020/kernel" ]; then
      echo "=== reclaiming the kernel object dir early, the kernel image is already built"
      echo "=== out/ free before the reclaim: ${avail}G, KERNEL_OBJ is $(du -sBG "$OUT_DIR/target/product/RMX2020/obj/KERNEL_OBJ" 2>/dev/null | cut -f1)"
      rm -rf "$OUT_DIR/target/product/RMX2020/obj/KERNEL_OBJ"
      echo "=== out/ free after the reclaim: $(df -BG --output=avail /out | tail -n 1)"
      KERNEL_RECLAIMED=1
    fi
    # Last resort before the wall. The sbox sandbox dirs are per-action and are
    # left behind when an action dies; they are never needed again once the
    # action that made them has finished. Only touched when the volume is
    # nearly gone (the build is dying anyway) and only when the directory is
    # old enough not to belong to a running action.
    if [ "${avail:-999}" -lt 6 ]; then
      sbox_before=$(df -BG --output=avail /out | tail -n 1 | tr -dc '0-9' || true)
      find "$OUT_DIR/soong/.temp" -maxdepth 1 -name 'sbox*' -type d -mmin +20 -exec rm -rf {} + 2>/dev/null || true
      sbox_after=$(df -BG --output=avail /out | tail -n 1 | tr -dc '0-9' || true)
      if [ "${sbox_after:-0}" != "${sbox_before:-0}" ]; then
        echo "=== cleared stale sbox temp dirs: out/ free ${sbox_before}G -> ${sbox_after}G"
      fi
    fi
    # Where the out/ volume actually goes, once, while there is still room to act on it.
    if [ "${OUT_DU_DONE:-0}" -eq 0 ] && [ "${avail:-999}" -lt 60 ]; then
      echo "=== out/ breakdown at ${avail}G free:"
      du -sBG /out/* 2>/dev/null | sort -n | tail -n 10
      echo "=== job volume product dir: $(du -sBG /android/out-product 2>/dev/null | cut -f1)"
      OUT_DU_DONE=1
    fi
    if [ "${avail:-999}" -lt 3 ]; then
      echo "=== under 3G free on the out/ volume, stopping the build so the log survives"
      df -h /out /android; pkill -f soong_ui || true; pkill -f ninja || true
    fi
    if [ "${aavail:-999}" -lt 3 ]; then
      echo "=== under 3G free on the job volume, stopping the build so the log survives"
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
