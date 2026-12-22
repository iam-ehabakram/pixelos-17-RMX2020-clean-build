This repository is my own build setup for PixelOS 17 on the Realme RMX2020. It is unofficial.

I am not a PixelOS maintainer. This project is not affiliated with, endorsed by, or supported by the PixelOS team or by the device's maintainers. Please do not report issues from these builds to them.

All device trees, kernel sources and vendor blobs used here come from public repositories and belong to their original authors. They are listed below and keep their own licenses.

These builds are provided as is, with no warranty and no support. Flashing is at your own risk.

## Sources

| Path in the tree | Repository | Branch |
| --- | --- | --- |
| manifest | https://github.com/PixelOS-AOSP/android_manifest | seventeen |
| device/realme/RMX2020 | https://github.com/szyryjn911/android_device_realme_RMX2020 | pixelos-17 |
| kernel/realme/RMX2020 | https://github.com/szyryjn911/android_kernel_realme_RMX2020 | 17.0 |
| vendor/realme/RMX2020 | https://github.com/szyryjn911/proprietary_vendor_realme_RMX2020 | seventeen |
| vendor/realme/RMX2020-ims | https://github.com/szyryjn911/proprietary_vendor_realme_RMX2020-ims | seventeen |
| hardware/mediatek | https://github.com/yaap/hardware_mediatek | seventeen |
| device/mediatek/sepolicy_vndr | https://github.com/yaap/device_mediatek_sepolicy_vndr | seventeen |

## What is here

- `build.sh` - the build itself: repo init and sync, the device, kernel and vendor clones above, throwaway signing keys, lunch `custom_RMX2020`, then `m pixelos`.
- `pipeline.yml` - the Buildkite step that runs `build.sh` in an `ubuntu:24.04` container on a hosted agent, with `out/` on its own cache volume and the zip and images uploaded as artifacts.

## License

Apache License 2.0, see [LICENSE](LICENSE). The sources listed above keep their own licenses.
