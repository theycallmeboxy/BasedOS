# BasedOS for the GKD 350H Ultra

A small base OS for the eMMC of the GKD 350H Ultra (RK3576). Its only job
is to boot fast and hand the device to a frontend on a portable SD card, such
as spruceOS (a NextUI port is under way). That card stays an ordinary spruce card, so it
keeps working in your other spruce devices.

BasedOS follows the conventions of the two BaseOS projects it borrows from:
[apommel/FlipBase](https://github.com/apommel/FlipBase) (Miyoo Flip, formerly baseos-my355)
and [pvaibhav/BaseOS](https://github.com/pvaibhav/BaseOS) (Anbernic H700).
As FlipBase does, it uses its own names for them, so no other project's checks mistake it for
theirs: frontends detect it by `/etc/basedos-release` (`BASEDOS_TARGET=gkd350hultra`), and its
settings are `basedos.conf` at the card's root.

**Nothing vendor-made is in this repository or its releases.** The kernel,
GPU driver and Wi-Fi firmware are your own device's stock firmware's, used in
place: BasedOS is installed next to stock and links to them. See
[docs/plan.md](docs/plan.md).

Status: pre-releases, set up on the device itself (`basedos-setup`). Not ready for
general use.

## What it is

Not a fork of any distribution (dArkMoss, ROCKNIX or otherwise). It's three things put together:

| Part | Where it comes from |
|---|---|
| Bootloader | stock's (U-Boot), never written |
| Kernel, DTBs, the kernel's modules, Mali GPU drivers (GLES, GBM, Vulkan; 64- and 32-bit), Wi-Fi and Bluetooth firmware | stock ROCKNIX's own (build `c8ed06c`), the only ones that support this board, **used in place**: U-Boot loads stock's kernel and DTBs, and BasedOS mounts stock's SYSTEM read-only at `/stock` and links to what [manifest/harvest.list](manifest/harvest.list) names. Each BasedOS release is made for one stock build and checks it at every boot. Never copied, never published. The panel runs at 60 Hz instead of 59.11 Hz: the boot script sets it ([docs/power.md](docs/power.md)) |
| SDL2 | built from source by [tools/sdl2/build.sh](tools/sdl2/build.sh) (SDL 2.32.10, with patches) |
| Display rotation | one library, `libbasedos_drm_rotate.so`, loaded into every program through `/etc/ld.so.preload`: programs see the panel as 1600x1440 landscape and each frame is turned by the RGA onto the 1440x1600 panel. It uses Rockchip's librga 1.10.5; both are Buildroot packages (`basedos-drm-rotate`, `basedos-librga`) |
| BusyBox (shell and core tools) | Alpine's static aarch64 build |
| Boot script and initrd | BasedOS's own ([initrd/](initrd/)): its **boot files**, which setup installs, and an update's system layer replaces once it has started |
| Init scripts, card mount, frontend start, updates, boot screen, key tools | BasedOS's own ([overlay/](overlay/), [tools/boot-ui/](tools/boot-ui/)): with SDL2, the rotation library, `wpa_cli` and BusyBox, the **system layer**, which `.based` updates carry |

On the eMMC (stock's partition layout; the bootloader area is never written):

| Partition | Holds |
|---|---|
| p1 vfat (stock's) | stock's own files, untouched (BasedOS boots stock's kernel and DTBs and mounts its SYSTEM from here); BasedOS's boot files, `boot.scr` (stock's own kept beside it as `boot.scr.stock`, outside BasedOS's folder) and `basedos/initrd.uimg`; `basedos/rootfs.squashfs`: the system layer (an installed update waits beside it as `rootfs.new` until the restart) |
| p2 ext4 (stock's) | stock's data; `basedos-data/`, BasedOS's `/data`: SSH host keys, accounts, logs, update state, boot counter (its Wi-Fi config is built in RAM each time, never kept) |

Boot: U-Boot runs BasedOS's `boot.scr` → stock's kernel and DTB, the panel at 60 Hz,
BasedOS's initrd → the initrd puts an installed update in place, mounts the system layer as the
root and stock's SYSTEM at its `/stock`, checks stock is the build the layer was made for (falling
back to stock if not, or after three failed boots) → BusyBox init → `rcS` (`/data`,
card, Wi-Fi driver) → `frontend-session` finds the frontend on the card (spruce's `runtime.sh`)
and starts it, again if it exits.

Updates: a `basedos-gkd350hultra-<version>.based` at the card root is installed by
`basedos-update` only when asked for:

- by spruce's firmware updater (BasedOS's own copy fetches or finds one, runs
  `basedos-update request` and reboots; installed at the next boot, once the card is mounted and
  before the frontend starts);
- from the maintenance menu's Update BasedOS: "Install from SD card" (any payload on the card,
  older ones too, back to 0.1.0), or "Install from OTA (release)" and "(preview)" (`basedos-update latest` and
  `download`: the newest GitHub release, or pre-release, with an update for this device, fetched
  into RAM (`/tmp`, no card needed) with curl, GitHub's certificate checked against Mozilla's CA bundle, and the file
  against the release's `SHA256SUMS`).

The system layer is written beside the running one as `rootfs.new`, verified, and put in place by
the initrd at the restart. One that doesn't start sends the device to stock, where setup's
Repair puts a release back. One the frontend's request won't install is renamed on the card
(`.skipped`, `.refused`), as is one that fails to verify (`.failed`), so it isn't offered again. It carries nothing of stock's; each
release is made for one stock build, and one for another stock build is refused
([docs/plan.md](docs/plan.md), Architecture).

Sleep: frontends call `basedos-suspend`, which suspends and then runs BasedOS's wake fixes (what a
systemd base's system-sleep hooks do): today, putting the DAC's volume back, which the stock kernel
loses. Whatever is playing sound is paused until that's done, so it doesn't wake at full volume.

What it leaves out on purpose: systemd, udev (udevd runs only for the length of a PortMaster Weston
port, `basedos-udev`, or while PipeWire runs, `basedos-pipewire`), NetworkManager, Wayland/sway, a desktop. The frontend draws straight to the
display (KMS). 67 MB of RAM in use.

32-bit programs: a 32-bit (armhf) set of libraries in `/usr/lib32`, as stock lays it out, for
PortMaster's 32-bit ports (docs/lib32.md); BasedOS's own programs are all 64-bit.

## What's here

| Path | What |
|---|---|
| [docs/user-guide.md](docs/user-guide.md) | **start here**: install, everyday use, safeguards, recovery |
| [docs/spruce.md](docs/spruce.md) | spruce on the 350H Ultra: installing, updating, what works |
| [docs/spruce-on-gkd.md](docs/spruce-on-gkd.md) | spruce platform status: what was done and checked, and what's left |
| [docs/plan.md](docs/plan.md) | design, conventions, status |
| [docs/vendor-minimal.md](docs/vendor-minimal.md) | what BasedOS takes from stock (the closed drivers, firmware and kernel modules, linked in place) and what it builds itself: inventory |
| [docs/lib32.md](docs/lib32.md) | the 32-bit libraries in `/usr/lib32`, for PortMaster's 32-bit ports |
| [docs/portmaster-libs.md](docs/portmaster-libs.md), [docs/portmaster-libscan.md](docs/portmaster-libscan.md) | what PortMaster's ports load from the system: a scan of the whole catalogue, and what BasedOS adds |
| [docs/port-issues.md](docs/port-issues.md) | ports with known problems on the 350H Ultra: cause, whose fix, status |
| [docs/boot-time.md](docs/boot-time.md), [docs/power.md](docs/power.md) | measurements |
| [docs/building.md](docs/building.md) | building BasedOS and installing your own build |
| [docs/recovery.md](docs/recovery.md) | eMMC backup, rescue SD card, USB disk mode, maskrom, full restore: what each was tested for, and what wasn't |
| [docs/recon.md](docs/recon.md) | hardware and stock-firmware notes |
| [docs/spruce-handoff.md](docs/spruce-handoff.md) | what spruce needs to run on BasedOS |
| `overlay/`, `initrd/` | BasedOS's own init, scripts and config |
| `buildroot/` | BasedOS's Buildroot tree: the 64-bit and 32-bit (armhf) configurations |
| `manifest/` | what each layer takes: `base.list` and `base32.list` from BasedOS's Buildroot roots, `harvest.list`, the stock files the system layer links to in `/stock`; known stock-build fingerprints |
| `tools/` | prepare-stock, harvest, rootfs and boot-file builders (`wsl/build.sh` runs them all, in WSL or in the build container `container/run.sh` makes on any Linux host), dev install, the 32-bit gap report (`lib32-gaps.py`) and the PortMaster library scan (`pm-libscan.py`) |
| `tools/basedos-setup.sh` | setup, run on the device under stock: install, repair, uninstall, the recovery card |
| `tools/recovery/` | the recovery card's own system: it restores the eMMC from the card's backup |
| `tools/site/`, `site/` | the web docs: `python tools/site/build.py` makes `site/` (a static site, ready to host) from How it works, the user guide and spruce.md, in the boot screen's look and its own font |
| `tools/dev/` | SSH helper, rootfs update, recon, power and screenshot probes, eMMC backup, `lib-closure.py` (what a frontend's libraries need from the base) |
| `tools/rescue/` | rescue SD card built on the device from its own files |
| `tools/maskrom/` | builds the RK3576 maskrom USB loader from Rockchip's `rkbin` |

## License

MIT for everything in this repository (see `LICENSE`), except the parts [NOTICE.md](NOTICE.md)
names. It also says what can and can't be published.

## Credits

BasedOS stands on the work of BaseOS, FlipBase, dArkMoss, oakMOSS, dArkOS and ArkOS, plorpOS, ROCKNIX,
spruceOS, NextUI, PortMaster and a lot of generous people. They're all in
[NOTICE.md](NOTICE.md#credits). [Thwonp](https://github.com/thwonp) and
[nelynes](https://github.com/nelynes) wrote parts of BasedOS.
