# How BasedOS works

BasedOS is a small Linux system that sits on the 350H Ultra's built-in storage (the eMMC) next
to the stock OS. Its job is to start a frontend from your SD card. It doesn't replace stock, and
it doesn't bring its own kernel or drivers: it borrows stock's.

## What's on the eMMC

BasedOS adds a few files to stock's own partitions and renames stock's boot script. There are no
new partitions, and the bootloader is never written. Uninstalling removes BasedOS's files and
puts stock's boot script back.

![The eMMC with BasedOS installed: stock's bootloader and two partitions, with BasedOS's files added beside stock's](img/emmc-basedos.svg)

## What happens when you press power

The stock bootloader checks for a boot script (`boot.scr`). When BasedOS is installed, it
provides its own boot script. The boot flow is as follows:

![BasedOS's boot sequence: stock's bootloader, BasedOS's boot script, stock's kernel, BasedOS's initrd and its checks, the boot screen, then the frontend; each check can hand over to stock](img/boot-flow.svg)

## Libraries

BasedOS provides frontends and applications several libraries built from source (excluding
closed-source graphics libraries, which are harvested from the stock OS).

- **Graphics:** the stock OS's Mali GPU drivers (OpenGL ES, EGL, GBM and Vulkan).
- **SDL2**, with SDL2_image and SDL2_ttf.
- **Display rotation:** the panel is 1440x1600 portrait, held landscape. One library, `libbasedos_drm_rotate.so`, is loaded into every program (through `/etc/ld.so.preload`). It shows programs a 1600x1440 landscape screen and turns each frame with the RGA before the panel scans it out, so no program needs a patch of its own. The console framebuffer (boot and maintenance screens) is turned by the kernel (`fbcon=rotate:3`).
- **Audio:** ALSA, OpenAL, and PipeWire with PulseAudio support.
- **Bluetooth:** BlueZ.
- **Downloads:** curl (the library and the command) with Mozilla's CA certificates, and jq.
- **Common libraries:** OpenSSL, SQLite, zlib, xz, zstd, FreeType, HarfBuzz, fontconfig,
  GLib, ncurses, json-c, LuaJIT, libevdev, libusb, D-Bus and others.
- **32-bit:** a 32-bit set in `/usr/lib32`, laid out as in the stock OS.

Full lists by source:

- BasedOS Buildroot: [manifest/base.list](https://github.com/theycallmeboxy/BasedOS/blob/main/manifest/base.list) (64-bit) and
  [manifest/base32.list](https://github.com/theycallmeboxy/BasedOS/blob/main/manifest/base32.list) (32-bit)
- SDL2, built separately: [tools/sdl2/build.sh](https://github.com/theycallmeboxy/BasedOS/blob/main/tools/sdl2/build.sh)
- Harvested from the stock OS: [manifest/harvest.list](https://github.com/theycallmeboxy/BasedOS/blob/main/manifest/harvest.list)

## Frontends

### Base OS identification

To tell frontends they are on BasedOS, it follows the [H700 BaseOS project](https://github.com/pvaibhav/BaseOS)'s mechanism and sets
`BASEDOS_TARGET=gkd350hultra` in `/etc/basedos-release`. As
[FlipBase](https://github.com/apommel/FlipBase) does, it uses its own file and key names instead of
BaseOS's, so a frontend's checks for BaseOS don't mistake BasedOS for an H700 device.

### Wi-Fi

Wi-Fi is part of BasedOS: the driver, the firmware and the tools to connect. The frontend manages
it, choosing and joining networks from its own menus.

### SSH

Most frontends run their own SSH server. Some, such as NextUI, ship none and expect the OS to provide one. For these, BasedOS starts its own
SSH server (user `root`, password from [basedos.conf](user-guide.md#basedosconf)) before loading the
frontend.

The frontends that get BasedOS's SSH are listed in `/usr/share/basedos/frontend-ssh.conf`, one per
line, by the file on the SD card that starts them (NextUI's is `.tmp_update/updater`). To change the
list, copy the file to one of these places and edit the copy:

- From maintenance mode, over SSH: `/data/frontend-ssh.conf`
- From the stock OS: `/storage/basedos-data/frontend-ssh.conf` (the stock OS can't see the original:
  take it from [GitHub](https://github.com/theycallmeboxy/BasedOS/blob/main/overlay/usr/share/basedos/frontend-ssh.conf))

## Maskrom restore

Maskrom is the RK3576's own USB download mode, built into the chip. It works even when nothing on
the eMMC does, a damaged bootloader included, so it's the last way back. It needs a computer, a
USB-A to USB-C cable (USB-C to USB-C may not work), and Rockchip's RKDevTool (Windows) or
rkdeveloptool (Linux, macOS).

1. Power off the 350H Ultra and connect it to the computer.
2. Hold **Volume Down** and press power. The screen stays black, and RKDevTool shows "Found One
   MASKROM Device".
3. Load the RK3576 USB loader into the 350H Ultra's memory (RKDevTool: **Advanced Function**,
   Boot, **Download**). This writes nothing. The loader comes with every BasedOS release and every
   recovery card. The RK3568 loaders that come with RKDevTool don't work on this chip.
4. Write the backup's parts at their addresses (RKDevTool: **Download Image**, untick every row,
   **Loader** above all, then one row per file with its address, **Write by Address**, **Run**).
   For a lost bootloader, the bootloader alone is enough.
5. RKDevTool restarts the 350H Ultra when it's done. Long-pressing power leaves maskrom without
   writing anything.

| Part | Sector | Address |
|---|---|---|
| Partition table | 0 | `0x00000000` |
| Bootloader | 64 | `0x00000040` |
| Partition 1 | 32768 | `0x00008000` |
| Partition 2 | 6176768 | `0x005E4000` |

These are the stock OS's layout. A recovery card's `maskrom/MASKROM.txt` gives the ones read from
that 350H Ultra's own partition table. On the card, partitions 1 and 2 are compressed and split into
pieces: join each one's pieces in name order and decompress them with zstd before writing.

Tested on the 350H Ultra with RKDevTool: the whole eMMC written as one image, and the bootloader
alone. Writing the four parts separately, and rkdeveloptool, haven't been tried.
