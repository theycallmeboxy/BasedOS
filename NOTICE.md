# Notices

## BasedOS

Everything in this repository is under the MIT license (`LICENSE`), copyright theycallmeboxy,
except the panel refresh kernel module (`kernel/basedos-panel/`), which is GPL-2.0 as the kernel it
loads into, and the third-party files the table below names (the font, the SDL2 patches, the alsa-lib
patch).
Parts were written with Claude (Anthropic); commits say so in their `Co-Authored-By` lines.

## Credits

BasedOS follows the design and conventions of two projects. **No code is copied from either**:
the overlay scripts, initrd, build and recovery tools here were written for this device.

- **BaseOS for Allwinner H700 handhelds** by Prashant Vaibhav,
  https://github.com/pvaibhav/BaseOS: the product model (a base OS on internal storage that boots a
  frontend from a separate, portable card), the frontend entry points including spruce's
  `runtime.sh`, the release file with the frontend environment (`/etc/baseos-release` there,
  `/etc/basedos-release` here), and the settings file at the card's root with its `ssh_password`
  and `hostname` keys (`baseos.conf` there, `basedos.conf` here, read by BasedOS's own
  `basedos-config`). The panel refresh interface is BaseOS's too: the same
  `/sys/kernel/baseos_panel` files and meanings, so programs written for one work on the other.
- **FlipBase** (formerly BaseOS for the Miyoo Flip) by Aurélien Pommel (MIT),
  https://github.com/apommel/FlipBase:
  BusyBox init with `rcS`/`frontend-session`/`rcK`, the stock-harvest approach with a closed-set
  library check, update files at the card root (`<name>-<target>-<version>`), its own names in place of BaseOS's, the `/mnt/SDCARD` mount, and
  its NOTICE's stance on vendor files.

These projects laid the ground for BasedOS too, by their code or by their example:

- **dArkMoss**, https://github.com/spruceUI/dArkMoss, by the spruce team (Sundownersport,
  CatalyticArkun and others): BasedOS's SDL2 began as the one dArkMoss builds for its turned panels,
  and spruce's support for this device began from its dArkMoss code.
- **oakMOSS**, https://github.com/spruceUI/oakMOSS, by CatalyticArkun and Sundownersport: spruce's
  support for BasedOS is layered the way oakMOSS's is, one part for the base OS and one for the device.
- **ArkOS** and **dArkOS** by Christian Haitian, https://github.com/christianhaitian: dArkMoss is a
  fork of dArkOS, and BasedOS's SDL2 carries ArkOS's patches. One of them has **Batocera**'s display
  mode code.
- **plorpOS** by Thwonp and Eric Reinsmidt, https://github.com/thwonp/plorpOS: it ran on the 350H
  Ultra before BasedOS did, and its notes on the device were a starting point. It's also why BasedOS
  has PipeWire and Bluetooth.
- **ROCKNIX**, https://github.com/ROCKNIX/distribution, a fork of **JELOS**, and **GKD (GameKiddy)**:
  the stock firmware whose kernel and drivers BasedOS uses from the user's own device.

### People

- **Thwonp**, https://github.com/thwonp, wrote parts of BasedOS: PipeWire, WirePlumber and Bluetooth,
  32-bit sound through PipeWire, and the build container that lets it build on any Linux host.
- **nelynes**, https://github.com/nelynes, wrote the boot logo: a frontend can show its own while it
  starts.
- **Prashant Vaibhav**, for sharing how BaseOS's panel refresh works and agreeing one interface for
  both.
- **krisp**, for getting Shebuka's GTA Chinatown Wars port running with another build of libmpg123.
  That led to the 32-bit libmpg123 fix in BasedOS 0.0.3.
- **beebono**, https://github.com/beebono/DSperate: DSperate, the DS emulator that pushed BasedOS to
  carry Vulkan and get its display path right.
- **Eric Reinsmidt**, https://github.com/ericreinsmidt/diatom: Diatom, whose work matching a panel's
  refresh rate to the game was one of the examples BasedOS's was planned from.
- **TheGammaSqueeze**, https://github.com/TheGammaSqueeze/GammaOSNext: GammaOS Next, a reference for
  the RK3576's CPU voltages.

### Frontends and ports

- **spruceOS**, https://github.com/spruceUI/spruceOS, and the spruce team: the frontend BasedOS was
  first made for.
- **NextUI**, https://github.com/LoveRetro/NextUI, and **MinUI** by Shaun Inman, which it is based on:
  the other frontend BasedOS is tested with.
- **PortMaster**, https://portmaster.games, and everyone who ports games for it: many of the
  libraries BasedOS carries are there for their ports.

### What it's built from

- **Rockchip**: the kernel source the panel module is built against, librga, and the maskrom loader's
  parts. **JeffyCN** keeps the librga source BasedOS builds from, https://github.com/JeffyCN/mirrors.
- **Buildroot**, https://buildroot.org, which builds the userland, and **Alpine Linux**,
  https://alpinelinux.org, for its static BusyBox.
- **SDL**, https://libsdl.org, **PipeWire** and **WirePlumber**, **BlueZ**, and every other project
  in the table below and in the image's `/usr/share/licenses/`.
- **Dimitar Toshkov Zhekov**: Terminus Font, the letters on the boot screen and the web docs' headings.

## What builds contain, and what can be published

A BasedOS build is one read-only image, the **system layer** (`rootfs.squashfs`, and the
`.based` update that carries it). It holds only the parts marked "this repo" or "built from
source" below; the build fails if any stock file is in it. On the device it runs on the user's own
stock firmware in place: stock's kernel and DTBs, and the stock files below, which the system
layer links to in stock's own SYSTEM (mounted read-only at `/stock`), never copies. Together they
are:

| Part | From | License | In this repo? |
|---|---|---|---|
| BasedOS scripts and config (`overlay/`, `initrd/`) | this repo | MIT | yes |
| BasedOS's DRM rotation library (`libbasedos_drm_rotate.so`, preloaded into every program by `/etc/ld.so.preload`; `buildroot/package/basedos-drm-rotate`) | this repo, built by BasedOS's Buildroot (64-bit and armhf); compiled against librga's public headers (from `basedos-librga`, below) and loading librga at run time | MIT | yes |
| BasedOS's panel refresh module (`basedos_panel.ko`, in the image at `/usr/lib/basedos/`, loaded at boot; `kernel/basedos-panel`) | this repo, built by `tools/wsl/build-panel-module.sh` against Rockchip's public kernel source (develop-6.1) with the stock kernel's configuration; neither is in the image or the repo | GPL-2.0 | yes |
| The boot screen's font (`tools/boot-ui/font.h`, in `basedos-splash`) | converted from Terminus Font (bold 16x32), Copyright (c) 2010 Dimitar Toshkov Zhekov, by `tools/boot-ui/mkfont.py` | SIL Open Font License 1.1 (`tools/boot-ui/OFL-Terminus.txt`, also in the image at `/usr/share/licenses/basedos-splash/`) | yes |
| BusyBox (`busybox-static`, aarch64) | Alpine Linux v3.20 (its checksum is pinned in `manifest/prepared.sha256`) | GPL-2.0 (`licenses/busybox.txt`) | no |
| BasedOS's userland (`manifest/base.list`): glibc 2.41 and GCC 14's runtime, OpenSSH, wpa_supplicant and `wpa_cli`, iw, e2fsprogs, dosfstools, exfatprogs, ALSA, Wayland's and libdrm's libraries, the Vulkan loader, OpenSSL, curl, jq, Mozilla's CA certificates, the D-Bus library, glib, SDL2_image, SDL2_ttf, and the libraries spruce and PortMaster's ports expect | built from source by Buildroot 2025.02.20 (sha256 pinned) with this repo's `buildroot/` tree (`tools/buildroot/build.sh`) | each package's own: GPL-2.0/3.0, LGPL-2.1, BSD, MIT, MPL-2.0 (the CA certificates), zlib and others; Buildroot's `make legal-info` lists every package with its licence and source | the build configuration, and `libdrm.so.2` (MIT): its list of needed libraries is edited at build time (patchelf) to name `libbasedos_drm_rotate.so` first; no libdrm source is changed; and `alsa-lib` (LGPL-2.1-or-later), with the patch in `buildroot/patches/alsa-lib/` |
| Sound and Bluetooth for frontends that ask (`basedos-pipewire`, `basedos-bluetooth`; not started at boot): PipeWire and WirePlumber (MIT), bluez5 (GPL-2.0-or-later, LGPL-2.1-or-later libraries), D-Bus's daemon (AFL-2.1 or GPL-2.0-or-later), sbc (LGPL-2.1-or-later), PulseAudio's client library `libpulse` (LGPL-2.1-or-later; the armhf root's `/usr/lib32`), Lua 5.4 (MIT, for WirePlumber), and LuaJIT's library alone (`luajit-lib`, MIT, for ports) | built from source by Buildroot 2025.02.20 with this repo's defconfigs; `luajit-lib` is `buildroot/package/luajit-lib` | as listed | patches, package and config only |
| bash 5.2.37 (GNU, https://www.gnu.org/software/bash/) | built from GNU's release tarball (sha256 pinned) by `tools/bash/build.sh`, against glibc only, for PortMaster and its ports | GPL-3.0-or-later (in the image at `/usr/share/licenses/bash/COPYING`) | build script only |
| SDL2 2.32.10 with ArkOS's SDL2 patches (christianhaitian/rk3566_core_builds, MIT; copies in `tools/sdl2/patches/`) | built from source by `tools/sdl2/build.sh` | zlib (SDL, `licenses/SDL2.txt`), MIT (ArkOS's patches, `tools/sdl2/patches/LICENSE`) | patches and build script only |
| librga 1.10.5 (Rockchip, JeffyCN/mirrors linux-rga-multi, the RGA's user-space library; `basedos-drm-rotate` loads it) | built from source by Buildroot 2025.02.20 (`buildroot/package/basedos-librga`; the sha256 of its source is pinned); not stock's, whose librga 1.3.2 the kernel's RGA driver rejects | Apache-2.0 | package only |
| Kernel, DTBs (stock's boot files on p1); in stock's SYSTEM: the Mali GPU and Vulkan drivers, the Wi-Fi and Bluetooth firmware, the kernel's modules (`manifest/harvest.list`) | the user's own stock firmware, used in place on the device | proprietary (Mali, Broadcom firmware), GPL-2.0 (the kernel and modules) | no, hashes only (`manifest/`) |

**Stock's files, and any whole image of a device, are personal and must not be published.**
BasedOS never copies them: the system layer links to them on each device. The system layer and
`.based` updates hold BasedOS's own files only and can be released; a release that ships them must also
offer BusyBox's source (GPL-2.0: Alpine's `busybox` APKBUILD and source), bash's
(GPL-3.0: `bash-5.2.37.tar.gz` from ftp.gnu.org, unmodified) and the GPL and LGPL packages of the
Buildroot userland (the sources `make legal-info` collects), and carries the
licences above (`/usr/share/licenses/`: the build puts every package's own licence files there, and
stops if one is missing).

## Rockchip's maskrom USB loader

Releases carry, for recovery cards, `rk3576_usb_loader_ddr1.13_usbplug1.04.bin`: Rockchip's rkbin
`bin/rk35/rk3576_ddr_lp4_2112MHz_lp5_2736MHz_v1.13.bin` and `bin/rk35/rk3576_usbplug_v1.04.bin`
(https://github.com/rockchip-linux/rkbin, commit `3e288fe8`), unmodified, packed into one maskrom
loader by `tools/maskrom/mk-usb-loader.py`. Copyright Rockchip Electronics Co., Ltd., under rkbin's
licence, which allows using, copying and distributing them and travels with them
(`LICENSE.rkbin.txt`, also on every recovery card). Not in this repository.

## Tools that use third-party files at run time

- `tools/maskrom/mk-usb-loader.py` builds a maskrom loader from Rockchip's `rkbin` blobs
  (https://github.com/rockchip-linux/rkbin, under Rockchip's own license), which the user
  downloads. No `rkbin` file is in this repo.
- `tools/dev/gkdssh.py` uses paramiko (LGPL-2.1); the build scripts use squashfs-tools (GPL-2.0)
  and, optionally, zstandard (BSD). None are bundled.

## spruce changes

The spruce changes for this device live in the spruce fork
(https://github.com/theycallmeboxy/spruceOS, branch `gkd350h-ultra`) under spruce's own license.
Their board code began from spruce's for dArkMoss (https://github.com/spruceUI/dArkMoss), spruce's
fork of Christian Haitian's dArkOS.
The fork's `gkd350hultra-nightly.yml` workflow publishes full spruce builds with them, unofficial,
on the fork's releases page.
