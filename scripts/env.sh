#!/usr/bin/env bash
# Shared build configuration. Override these through workflow inputs or env vars.
set -o allexport

export ROM_ROOT="${ROM_ROOT:-/home/runner/rom}"
export SRC="${SRC:-${ROM_ROOT}/src}"
export REPO_DIR="${REPO_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

export ROM_VERSION="${ROM_VERSION:-17.0}"
export DEVICE="${DEVICE:-RMX2020}"

# ============================ EDIT FOR YOUR ROM ============================
# PixelOS 17 (AOSP android-17.0.0_r1 + LineageOS 24.0 + PixelOS repos).
# Build: lunch custom_RMX2020-<release>-userdebug, then m pixelos.
ROM_NAME="PixelOS"
ROM_MANIFEST_URL="https://github.com/PixelOS-AOSP/android_manifest"
ROM_BRANCH="seventeen"                     # manifest branch or refs/tags/...
ROM_PRODUCT="custom_RMX2020"               # product name in device/realme/RMX2020/custom_RMX2020.mk
ROM_LUNCH_TARGET="auto"                    # resolved from build/release/aconfig by scripts/lunch.sh
ROM_BUILD_TARGET="pixelos"                 # make target: m pixelos
ROM_RELEASE_PREFIX="PixelOS-17-RMX2020"
ROM_ANDROID="17"
ROM_BUILD_USERNAME="iam-ehabakram"
ROM_BUILD_HOSTNAME="pixelos-rmx2020-ci"
# Path of the ROM's roomservice script, or "" when the local manifest lists everything.
ROM_ROOMSERVICE=""
# Holds build/ and config/ makefiles that name the clang revisions to keep.
ROM_VENDOR_DIR="vendor/lineage vendor/custom vendor/pixel"
# Signing keys live inside the device tree: Soong globs the certificate directory,
# and PRODUCT_DEFAULT_DEV_CERTIFICATE points here (see patches/17.0/fixes/30-rmx2020-product.sh).
ROM_KEYS_DIR="device/realme/RMX2020/security"
# Extra exports as "KEY=value KEY2=value" (a caller's value wins).
# These are the space-saving flags from the Buildkite build.sh.
ROM_EXPORTS="USE_CCACHE=0 WITH_DEXPREOPT=false SKIP_ABI_CHECKS=true BREAKPAD_GENERATE_SYMBOLS=false _JAVA_OPTIONS=-Xmx4g"
# ===========================================================================

export ROM_NAME ROM_ANDROID ROM_RELEASE_PREFIX ROM_ROOMSERVICE ROM_VENDOR_DIR ROM_KEYS_DIR
export MANIFEST_URL="${MANIFEST_URL:-$ROM_MANIFEST_URL}"
export MANIFEST_BRANCH="${MANIFEST_BRANCH:-$ROM_BRANCH}"
# Same groups as the working Buildkite script: skip Darwin/MIPS and non-default projects.
export SYNC_GROUPS="${SYNC_GROUPS:-default,-darwin,-mips,-notdefault}"
export LUNCH_TARGET="${LUNCH_TARGET:-$ROM_LUNCH_TARGET}"
export BUILD_TARGET="${BUILD_TARGET:-$ROM_BUILD_TARGET}"
export VARIANT="${VARIANT:-userdebug}"
# Extra per-ROM exports (a caller's value wins).
for kv in ${ROM_EXPORTS:-}; do
  k="${kv%%=*}"; v="${kv#*=}"
  [[ -n "${!k:-}" ]] || export "$k=$v"
done

export BUILD_USERNAME="${BUILD_USERNAME:-$ROM_BUILD_USERNAME}"
export BUILD_HOSTNAME="${BUILD_HOSTNAME:-$ROM_BUILD_HOSTNAME}"
export TZ=UTC
export LC_ALL=C.UTF-8
export USE_CCACHE=0
export SKIP_ABI_CHECKS=true
# Go garbage-collection limits for soong_build. patches/17.0/fixes/25-soong-gc-env.sh
# injects these into the bootstrap rule, which otherwise runs soong_build under env -i.
export GOGC="${GOGC:-20}"
export GOMEMLIMIT="${GOMEMLIMIT:-9GiB}"
export PATH="${HOME}/bin:${PATH}"

set +o allexport
