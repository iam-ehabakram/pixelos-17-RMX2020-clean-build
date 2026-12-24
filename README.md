# PixelOS 17 for Realme C3 / Narzo 10A (RMX2020) — free GitHub Actions CI

Staged, resumable GitHub Actions build of **PixelOS 17 (Android 17)** for the Realme C3 / Narzo 10A (`RMX2020`). It uses the free `ubuntu-24.04` GitHub-hosted runner and needs no paid server, Tailscale, or student pack.

This repository is unofficial and not affiliated with or supported by the PixelOS team or the device maintainers. Flash at your own risk.

## What it builds

| Part | Value |
|---|---|
| ROM manifest | `https://github.com/PixelOS-AOSP/android_manifest` branch `seventeen` |
| Product / lunch | `custom_RMX2020`, lunch `custom_RMX2020-<release>-userdebug` (release resolved from `build/release/aconfig`, fallback `cp2a`) |
| Make target | `pixelos` |
| Output | `out/target/product/RMX2020` ZIP and images, published as a GitHub Release when complete |
| Signing | throwaway keys generated in `device/realme/RMX2020/security`; the key archive is uploaded as the `signing-keys` artifact and copied next to the release as `PixelOS-17-RMX2020-keys.tar.gz` |

Local device sources in `manifests/17.0/device.xml`:

| Path in the tree | Repository | Branch |
|---|---|---|
| `device/realme/RMX2020` | `szyryjn911/android_device_realme_RMX2020` | `pixelos-17` |
| `kernel/realme/RMX2020` | `szyryjn911/android_kernel_realme_RMX2020` | `17.0` |
| `vendor/realme/RMX2020` | `szyryjn911/proprietary_vendor_realme_RMX2020` | `seventeen` |
| `vendor/realme/RMX2020-ims` | `szyryjn911/proprietary_vendor_realme_RMX2020-ims` | `seventeen` |
| `hardware/mediatek` | `yaap/hardware_mediatek` | `seventeen` |
| `device/mediatek/sepolicy_vndr` | `yaap/device_mediatek_sepolicy_vndr` | `seventeen` |

## Why the build is staged

A standard free GitHub runner has roughly 145 GB of disk and about 15 GB of RAM. A full Android 17 PixelOS checkout plus `out/` does not fit in a single job. The workflow therefore:

1. Creates a compressed Btrfs workspace inside a preallocated image on the runner, with zram and a small disk swapfile.
2. Syncs the manifest once and pins every project to a resolved commit (`pinned-manifest` artifact).
3. Applies the device fixes in `patches/17.0/fixes/` (SDK-library API flag, product variables, signing, pinned build manifest, Go GC limits for `soong_build`).
4. Prunes unused clang revisions, `.repo` object packs, and only those source directories in `manifests/17.0/trim.list` that nothing else references.
5. Builds for at most 300 minutes per stage. If the build is not finished, `out/` is packed with zstd and uploaded as `out-stage-N`; the next stage restores it and continues. Siso keeps incremental state across stages.
6. Stops gracefully a few minutes before the deadline so Siso can save state before the job ends.

A run has up to 8 stages (roughly 40 hours of build time). On a completed build the final ZIP, images, checksums and signing keys are attached to a GitHub Release and uploaded as the `ROM-RMX2020` artifact. The `out-stage-N` artifacts use short retention and are only for resuming.

## Running it

1. Open **Actions** → **Check PixelOS 17 configuration (RMX2020)** → **Run workflow** (leave inputs blank). Fix any reported error before starting a real build.
2. Open **Actions** → **Build PixelOS 17 (RMX2020)** → **Run workflow**. Leave `manifest_branch` as `seventeen` and other inputs blank for a fresh build.
3. If a stage fails or runs out of time, stage N+1 continues automatically within the same workflow run. If the run is cancelled or a job fails hard, download the last successful `out-stage-N` and start a new **Build PixelOS 17 (RMX2020)** run with:
   - `resume_run_id`: the failed run's ID,
   - `resume_from_stage`: the last successful `out-stage-N` number (for example `2`),
   - `resume_manifest_run_id`: the run holding the pinned manifest (same as `resume_run_id` unless stage 1 itself failed before the pinned manifest was uploaded).
4. To build a later update with the **same signing key**, download `PixelOS-17-RMX2020-keys.tar.gz` from the earlier release, create a GitHub Release containing that file, and pass that release tag as `keys_release_tag` on the next build. Otherwise new keys are generated and you must wipe data when flashing.

## Repository layout

| Path | Purpose |
|---|---|
| `scripts/env.sh` | ROM configuration: manifest URL/branch, device, target, exports |
| `scripts/lunch.sh` | Resolves the `custom_RMX2020-<release>-userdebug` lunch combo |
| `scripts/build-stage.sh` | Runs one build window with time/memory guards and graceful Siso stop |
| `scripts/pack-out.sh`, `scripts/unpack-out.sh` | Compress/restore `out/` across stages |
| `scripts/sync.sh` | Repo init/sync, local manifest merging, pinned manifest generation |
| `scripts/apply-patches.sh`, `patches/17.0/fixups.sh` | Applies CI patches and runs `patches/17.0/fixes/*.sh` |
| `patches/17.0/fixes/20-sdk-library-api.sh` | Adds `unsafe_ignore_missing_latest_api: true` to the three SDK libraries |
| `patches/17.0/fixes/25-soong-gc-env.sh` | Injects `GOGC`/`GOMEMLIMIT` into Blueprint's `env -i` bootstrap rule |
| `patches/17.0/fixes/30-rmx2020-product.sh` | Adds signing cert path and smaller Java debug info to `custom_RMX2020.mk` |
| `patches/17.0/fixes/50-build-manifest.sh` | Makes `build-manifest.xml` read the pinned manifest instead of calling `repo manifest -r` after pruning |
| `manifests/17.0/device.xml` | RMX2020 device/kernel/vendor/MediaTek projects |
| `manifests/17.0/trim.list` | Source directories `trim.py` may remove when unreferenced |
| `scripts/prune.sh`, `scripts/trim.py` | Clang/`.repo` pruning and reference-checked source trimming |
| `scripts/sign-keys.sh` | Generates, packs, and restores the throwaway signing keys |
| `.github/workflows/build.yml` | Staged build launcher |
| `.github/workflows/stage.yml` | One build stage |
| `.github/workflows/check.yml` | `m nothing` configuration check |
| `.github/workflows/diag.yml` | Source disk-usage diagnostic |

## Notes and limitations

- Free runners are still tight for Android 17 PixelOS. The first fresh stage syncs the whole tree before pruning, and the build can fail if the runner has less disk/RAM than expected. The `check` and `diag` workflows exist to surface that early.
- `patches/17.0/fixups.sh` runs every fix in numeric order. Set `SKIP_FIXES="25 30"` in the environment to skip specific fixes while debugging.
- Trimming is conservative: `trim.py` only deletes a directory if no remaining `.bp`/`.mk` file references it. Set `TRIM=0` to disable trimming, or `KEEP_GIT=1` to keep `.repo/project-objects` (uses much more disk).
- No Telegram, Tailscale, SSH, GoFile, or SourceForge secrets are required. Everything runs on GitHub's infrastructure and publishes to GitHub Releases/artifacts.
- `sign-keys.sh` uses the email embedded in the script (`ehabakram2010@gmail.com`) as the certificate subject. Edit it if you want a different certificate owner.
- The older Buildkite files (`build.sh`, `pipeline.yml`) are kept for reference; the GitHub Actions workflows do not use them.

## License

Apache License 2.0, see [LICENSE](LICENSE). Device/kernel/vendor sources and PixelOS keep their own licenses.
