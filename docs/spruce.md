# spruce on the GKD 350H Ultra

spruce runs on the 350H Ultra on top of BasedOS. Official spruce doesn't support the 350H Ultra
yet: support comes from an unofficial fork of spruce, built for this device.

> **Unofficial builds:** not made or supported by the spruce team. Report problems
> [here](https://github.com/theycallmeboxy/BasedOS/issues), not to spruce.

## Installing

1. Download the latest `spruceV<nightly>-gkd350hultra.7z` from the fork's
   [releases page](https://github.com/theycallmeboxy/spruceOS/releases/latest).
2. Extract it to the root of a FAT32 or exFAT SD card.

The card stays a normal spruce card for spruce's other devices. A new build is made automatically
after each spruce nightly. Builds aren't tried on a device first.

## Updating

Update spruce from the fork's releases page, not from spruce's own updater. That one offers official
spruce, and after an official update spruce won't start on the 350H Ultra until a build from the
fork is copied over it.

BasedOS updates show in spruce as the **Firmware Update** app. See [Updates](user-guide.md#updates).

## Known issues

- **N64 (Mupen64Plus):** under the Rice and Glide64mk2 plugins, the picture sits at the bottom of
  the screen until a fix reaches spruce.
- **Saturn (YabaSanshiro):** the picture sits at the top of the screen until a fix reaches spruce.
- **PSP (PPSSPP):** OpenGL only; its Vulkan backend isn't available.
- **PortMaster:** some ports have [known problems](port-issues.md).
- **Bluetooth:** not available in spruce.
- **ScummVM:** not set up yet.
- **32-bit RetroArch:** not available.
- **USB Storage Mode:** not tried yet.

The platform's [full status](spruce-on-gkd.md) lists what was checked and when.
