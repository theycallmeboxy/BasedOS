# GKD 350H Ultra: eMMC backup and restore

Take a full backup before anything writes to the eMMC. It is also the only
copy of stock: no official stock image has turned up.

## Taking the backup

The first backup (2026-11-16) was taken step by step with `gkdssh.py dump`.
`backup-emmc.sh` packages those same steps but hasn't been run end to end yet.
From the repo root on the PC, with the device on Wi-Fi running stock:

```sh
export MSYS_NO_PATHCONV=1 GKD_HOST=<device address> GKD_PASS=
sh tools/dev/backup-emmc.sh ../backup/<date>
```

- It finds the eMMC by type (`MMC` on controller `2a330000`) instead of
  assuming `mmcblk0`. On stock it is `mmcblk0`: 30,535,680 sectors (15.6 GB),
  MBR, p1 vfat `/flash` at sector 32768, p2 ext4 `/storage` to the end.
- It saves the whole user area, both hardware boot partitions, and a hash of
  everything as read on the device. It ends with `VERIFIED` when the PC image's
  md5 matches the device's.
- It writes nothing to the device. `/storage` stays mounted read-write, so
  `p2-writes.txt` records p2's write counter before and after. Equal counters
  mean the image is a clean snapshot. On the first run, stock wrote nothing to
  p2 over about 50 minutes.
- Compare hashes of the **whole disk** device (`/dev/mmcblk0`). Don't use
  `/dev/mmcblk0p2` while `/storage` is mounted. Reading the partition device
  returns the kernel's in-memory copy of some ext4 metadata, not what is on
  disk. On the first run, one block differed this way: the bitmap of a
  `BLOCK_UNINIT` group, which ext4 builds in memory and never reads from disk.
- About 2 minutes over Wi-Fi for the empty parts, and about 10 minutes for the
  2.2 GB compressed system image inside p1, which doesn't compress further.

What the regions hold:

| Region | Sectors | Holds |
|---|---|---|
| loader area | 0 to 32767 (16 MiB) | MBR; idbloader (`RKNS`) at 64; U-Boot FIT at 16384 (8 MiB) |
| p1 `/flash` | 32768, +6,144,000 | `Image`, DTBs, `boot.scr`, `SYSTEM` squashfs |
| p2 `/storage` | 6,176,768 to the end | settings, saves, ROMs on the eMMC |
| `boot0`/`boot1` | 4 MiB each | an unused Amlogic BL2 (see recon.md). Read-only in Linux. Never needs restoring. |

## Known stock builds

These fingerprints identify which stock build a backup holds. They are also the
start of the allowlist that the installer's harvest step will check against.
They are hashes only, so no vendor files are redistributed.

**ROCKNIX 20260613 community `dev`, build `c8ed06c`**
(`BUILD_ID=c8ed06c7e9222f739308219f4678010f250100c5`, built Jun 13 2026
12:39:53 HKT), as shipped on the first unit backed up (2026-11-16):

| File / region | sha256 |
|---|---|
| `/flash/Image` | `6fcfbd235c5e921116b7254da77f02c6171b33fe8b174ebac8daa25bd784eab0` |
| `/flash/SYSTEM` | `9581f8f9b5d6e5dd49ec709977a71fc3c3b6ed2d34bd88c4ada8e77c39450cb4` |
| `/flash/boot.scr` | `13e38342ac0b81881afab51bfac4959f4808215ed42bc9407f7b568379b20713` |
| `/flash/rk3576-gkd-atom.dtb` | `602147a55e84a1f0cc81734c6f832b963112c8d546739134f06b88e681e0074a` |
| `/flash/rk3576-gkd-atom-hdmi.dtb` | `82ae35d0a84e9c89d7a180bba4f80af28ca6a91a6703ef11513c9b022503dd91` |
| `/flash/rk3576-gkd-atom-usbdp.dtb` | `f80108a29f45c2a6eaf934d778311f3396c778178b6662d23eb4dde1159a7c28` |
| idbloader, sectors 64 to 16383 | `98d9db607f271ec60bae40de31a2073c07bef7dfff867ef592fd59aa648a51fd` |
| U-Boot FIT area, sectors 16384 to 32767 | `fc621b41351693392b42efc560c40f7ce4143beddafafc1634aa6d4447a1d77a` |

Whole-image and partition hashes are specific to each unit (`/storage`, the
resize log, the MBR disk ID), so they aren't listed here.

## Recovery card (basedos-setup)

`basedos-setup.sh` ("Make a recovery card", or offered before an install)
makes a card that restores the
built-in storage with no PC, then or later. Tested 2026-11-20 (pre.3): made on the device, booted,
the backup checked, and a real restore verified byte for byte against the card's backup and the
PC backup (with the earlier hold-A screen). Used again 2026-11-21, with a card made at pre.7 (the
tap sequence and the restore that skips the bootloader, below), after BasedOS's boot script hung
on the logo: the unit came back as the card had it.

**It needs the eMMC's own bootloader to start.** The boot ROM only ever starts the bootloader from
the eMMC (sectors 64 to 32767): tested 2026-11-20 with those sectors zeroed and a card carrying a
copy of them in the slot, the device showed only its power LED, and only maskrom (below) brought
it back. So a recovery card fixes everything but the bootloader (the partition table, stock's
files, BasedOS, the data partition), and a lost bootloader takes maskrom and a PC, with the
card's own `.1-bootloader.img` and `maskrom/` (writing just the bootloader at `0x40` through
maskrom was tested 2026-11-20).

- The card: MBR, one bootable FAT32 partition `RECOVERY` (U-Boot reads FAT, not exFAT) holding
  `boot.scr` (`tools/recovery/boot.cmd`), `RECOVERY.txt`, `recovery/` (this device's own stock
  `Image` and DTBs, copied when the card is made, the recovery initrd, and `backup.info`: the
  backup's name, each region's start, size and MD5, the eMMC's ID and size), `backup/` and
  `maskrom/`.
- The backup (`backup/`) is the eMMC's main area by region, images only:
  `GKD350HUltra-eMMC-<date>.0-partition-table.img` (sectors 0 to 63, raw, 32 KB),
  `.1-bootloader.img` (64 up to p1, raw, 16 MB), and `.2-p1.img.zst.001`, ... and
  `.3-p2.img.zst.001`, ... (p1 and p2, zstd, 2000 MiB of the eMMC per piece, each piece its own
  stream so they decompress back to back). Laid end to end in name order (the partitions
  decompressed), they're the whole main area, byte for byte; setup refuses a layout where they
  wouldn't be. boot0 and boot1 (an unrelated Amlogic loader) aren't in it; RPMB can't be read
  without its key.
- `maskrom/`: Rockchip's RK3576 USB loader (`rk3576_usb_loader_ddr1.13_usbplug1.04.bin`, rkbin's
  DDR init and usbplug, shipped in BasedOS releases under rkbin's licence, which is beside it) and
  `MASKROM.txt`, the steps for RKDevTool and `rkdeveloptool` with this device's own sector numbers:
  the bootloader alone (`.1-bootloader.img` at `0x40`, as tested 2026-11-20), or everything.
- Every backup is checked when it's made: each region read back and compared with the MD5 taken
  while the eMMC was read, and with its size (a read error on the eMMC ends a piece early without
  stopping the copy, and the MD5 taken while reading would then be of the short copy too).
- Booted, the recovery initrd (`tools/recovery/init`: static BusyBox, zstd, BasedOS's boot screen
  and key reader; nothing of stock's) writes nothing until you confirm. It refuses a backup of
  another unit's eMMC (ID) or a different size, checks where it would write (the partition table
  at sectors 0..63; p1 and p2 back to back to the end, past the Rockchip loader area, where the
  backup's own partition table puts them), decompresses the backup and checks each region's MD5
  and size (the screen shows how far it has got), and wants 30 % battery or the charger. Then it shows what it would restore: tap A, B,
  X, Y in order to restore (a wrong key or a 5 s pause starts over; one key reader runs for each
  screen and reads the keys as events, so taps can't be missed), tap power to power off.
- The restore writes the partition table, p1 and p2, each at its sector, and leaves the bootloader
  region as it is: it's what started the card, and a restore that never touches it can always be
  tried again from the card. It checks the MD5 of what it decompressed, then reads each region back
  and checks it against the backup's. On a failure it says so and offers to try again.

## Rescue SD card (built and boot-tested 2026-11-16)

The rescue card is stock itself, running from the SD card. It's built on the
device from the device's own files, so nothing is downloaded or redistributed.
It boots whenever it's in the slot. Remove it to boot the eMMC again.

**Why stock can't simply be copied to a card:** stock's initramfs (inside
`Image`) mounts `/dev/mmcblk0p1` and `/dev/mmcblk0p2` by name and runs
`fsck -y` on both. It ignores the device it was booted from. The kernel numbers
`mmcblk` devices by the DT aliases, so `mmcblk0` is always the eMMC. Stock's
kernel on a card would therefore boot the eMMC's system.

**The fix:** the card's DTBs swap `/aliases/mmc0` and `mmc1`. The SD slot
becomes `mmcblk0` and the eMMC becomes `mmcblk1`, and that changes 2 bytes per
DTB. Stock's automount then leaves the eMMC alone, because it skips any disk
with `boot0` partitions ("might be Android").

How to build it, on stock with a spare card of 12 GB or more in the slot:

```sh
W=<scratch dir>
python tools/rescue/mkbootscr-card.py <stock boot.scr> $W/boot.scr
for d in rk3576-gkd-atom rk3576-gkd-atom-hdmi rk3576-gkd-atom-usbdp; do
  python tools/rescue/dtb-swap-mmc.py <stock $d.dtb> $W/$d.dtb; done
gkdssh.py push $W /tmp/rescue-files
gkdssh.py script tools/rescue/make-rescue-card.sh probe          # shows the card's CID
gkdssh.py script tools/rescue/make-rescue-card.sh write <CID>    # erases that card
zstd <backup>/mmcblk0.img                                        # optional, with the next line
gkdssh.py push <backup>/mmcblk0.img.zst /run/rescue-card/p2/rescue-backup/mmcblk0.img.zst   # optional
gkdssh.py script tools/rescue/make-rescue-card.sh finish         # unmount and reboot into it
```

| Card region | Contents |
|---|---|
| sectors 64 to 32767 | the eMMC's own idbloader and U-Boot FIT, copied byte for byte (never used: the boot ROM only starts the eMMC's, tested 2026-11-20) |
| p1 vfat `GKD-RESCUE` at 32768 (3 GB) | stock `Image` and `SYSTEM`; `boot.scr` loading from `mmc 1:1`; the swapped DTBs |
| p2 ext4 `GKD-RESCUE-ST` to the end | a copy of stock `/storage` (same Wi-Fi, SSH, hostname); `rescue-backup/` with the backup and its README |

Verified on the device on the first boot from the card:

- `/flash` and `/storage` came from the card (`mmcblk0`, on `2a310000.mmc`).
  The eMMC is `mmcblk1` (`2a330000.mmc`, has `boot0`), and none of it is
  mounted, including after automount ran.
- The eMMC's first 16 MiB and p1 hash identically to the backup.
  `e2fsck -fn` on its p2 is clean.
- The eMMC took 0 sectors of writes. The only write request was the cache flush
  from the read-only `e2fsck`.
- The 4 GB backup on the card decompresses to the image's md5.

With a damaged eMMC loader this card doesn't help: tested 2026-11-20 with the eMMC's loader
zeroed (see the recovery card below), the boot ROM didn't start the card. Only maskrom brings a
lost loader back.

## Restoring

**Restore write tested 2026-11-16.** From the rescue card, p1 was restored
from the card's own compressed backup to the eMMC. The bytes were identical,
so the content didn't change.

```sh
zstd -dc /storage/rescue-backup/mmcblk0.img.zst |
  dd of=/dev/mmcblk1p1 bs=4M skip=4 count=750 iflag=fullblock conv=fsync
```

- The extracted slice hashed to p1's md5 before writing (a dry run piped to
  `md5sum`).
- `dd` wrote 6,144,000 sectors in 53 s. After dropping caches, p1 read back
  with the same md5, and the loader area was unchanged.
- With the card removed, stock booted from the eMMC as before.

Region offsets in the image, in 4 MiB blocks (`bs=4M`, always with
`iflag=fullblock` when reading from a pipe):

| Region | `skip` | `count` | Write to |
|---|---|---|---|
| loader area (16 MiB) | 0 | 4 | `/dev/mmcblk1` (careful: sector 0 is the MBR) |
| p1 | 4 | 750 | `/dev/mmcblk1p1` |
| p2 | 754 | (rest) | `/dev/mmcblk1p2` |
| whole disk | 0 | (all) | `/dev/mmcblk1` |

1. **Restore only what broke.** The loader area, p1 and p2 are independent.
   A broken base OS usually means restoring p1 and p2 and leaving the loader
   alone.
2. **From the rescue card** (or any Linux booted off an SD card). On the
   rescue card the eMMC is `/dev/mmcblk1`. Check it anyway: type `MMC` on
   `2a330000.mmc`. Then:

   ```sh
   zstd -dc /storage/rescue-backup/mmcblk0.img.zst | dd of=/dev/mmcblk1 bs=4M iflag=fullblock conv=fsync
   ```

   For one region, use `skip`/`count` from the table above. Do a dry run into
   `md5sum` first. Only the p1 write has been tried; the loader area, p2 and
   whole-disk writes haven't.
3. **USB disk mode (U-Boot `ums`)**, see below. With admin rights, a raw disk
   writer on the PC (Rufus, Win32 Disk Imager, `dd`) should restore the whole image.
   This needs no special drivers. Not tried: only reading in this mode was tested.
4. **Maskrom** (see below), with RKDevTool (tested) or `rkdeveloptool` (not tried): `db <rk3576
   loader>`, then `wl 0 mmcblk0.img`. This is the only path that works if the
   loader at sector 64 is damaged. The RK3568 loaders that ship with RKDevTool
   don't work on this chip. Use the RK3576 USB loader below.

### RK3576 maskrom USB loader

`tools/maskrom/mk-usb-loader.py` builds the loader that `db` / RKDevTool's
"Download Boot" sends, from Rockchip's `rkbin`:

```sh
mk-usb-loader.py 3576 rkbin/bin/rk35/rk3576_ddr_lp4_2112MHz_lp5_2736MHz_v1.13.bin                       rkbin/bin/rk35/rk3576_usbplug_v1.04.bin rk3576_usb_loader.bin
```

- Its 471/472 entries are byte-identical to `boot_merger` 1.38's output for
  `RKBOOT/RK3576MINIALL.ini` (rkbin `3e288fe8`). It also rebuilds the
  `UsbHead` of both RK3568 loaders that ship with RKDevTool exactly.
- It has **no flash entries**, so it can only be loaded into RAM. No tool can
  use it to write a loader to sector 64.
- No vendor binary is committed. The script takes the two rkbin files as
  input.
- Tested 2026-11-16 in RKDevTool v2.96: Advanced Function, Boot = this file,
  then Download, Read Flash ID, Read Flash Info. Read only, nothing written.

SPI clips and a CH341A don't help: the board has no SPI flash.

## Full restore through maskrom (tested 2026-11-16)

This restores the whole eMMC (MBR, loader, U-Boot, p1, p2) from the PC
with nothing on the device working except the boot ROM.

1. Use the USB-A to USB-C cable. Hold **Volume Down** and press power. RKDevTool
   shows "Found One MASKROM Device".
2. **Advanced Function** tab: set Boot to the RK3576 USB loader (below), then
   click **Download**. The status bar keeps saying MASKROM, because the
   usbplug reports the same USB ID. If Read Flash Info works, the usbplug is
   running.
3. **Download Image** tab: untick every row, **especially Loader**. Add one
   item: Address `0x00000000`, Path `mmcblk0.img` (the raw image). Tick only
   that row, tick **Write by Address**, and click **Run**. RKDevTool accepted
   this from the maskrom state without a Loader row.
4. It takes about 10 to 15 minutes for 15.6 GB, then RKDevTool resets the 350H Ultra.
   Usbplug addresses are absolute: `0x0` is sector 0, with no `0x2000` offset
   (that offset only applies to U-Boot's rockusb mode).

How it was verified: the rescue card was in the slot when RKDevTool reset the
350H Ultra, so it booted from the card and the eMMC stayed unmounted. Then
`dd if=/dev/mmcblk1 bs=4M | md5sum` gave `7212628781e28398546546f4ed634ae8`,
the backup's md5. Then stock booted from the eMMC with the card out.

With USB plugged in, powering off turns into a boot. To swap cards, unplug
USB, shut down, pull the card, then power on.

## Recovery modes (tested 2026-11-16)

Use a **USB-A to USB-C** cable to the PC. With a C-to-C cable, the 350H Ultra showed
"USB mode" but Windows never saw it, because U-Boot doesn't negotiate USB-C
roles. To leave any of these modes, **long-press power**: the 350H Ultra reboots,
and the LEDs flash a pattern.

| Hold at power-on | Mode | What the PC sees | Tested |
|---|---|---|---|
| **Menu + Home** | GKD's U-Boot USB mass storage (`ums 0 mmc 0:0`). The screen says "USB mode, long press power to exit". | `2207:0010` "Linux UMS disk 0", 15,634,268,160 bytes: the whole eMMC user area. Windows mounts p1 (`EMUELEC`). | Read: all six `/flash` files matched the c8ed06c fingerprint, at about 32 MB/s. Raw read and write need an administrator. Not written. Came up again 2026-11-21 while the eMMC's boot script hung on the logo (not used: no PC at hand). |
| **Volume Down** | **Maskrom** (boot ROM download). Black screen. | `2207:350E` "Rockusb Device". RKDevTool reports "Found One MASKROM Device". | **Full restore tested.** The loader was downloaded to RAM, flash info read (Total Sector `0x1d1f000`, the whole eMMC), and the entire 15.6 GB image written from sector 0. Read back from the rescue card, the whole eMMC's md5 matched the backup exactly. Stock then booted. |
| none, rescue card in the slot | the rescue card (see above) | none | Booted, read, restore write. |

Notes:

- Menu + Home is read by U-Boot. It's hard-coded in GKD's board file
  (`evb_rk3576.c`, which prints `MENU_KEY`, `HOME_KEY`, `ums 0 mmc 0:0`), so
  USB disk mode needs the eMMC's own U-Boot to work: a U-Boot on a card never
  runs (docs/recon.md).
- Volume Down went **straight to maskrom**, not to U-Boot's rockusb loader
  mode. (Inferred) it is wired to the RK3576's boot-mode/maskrom input, which
  the boot ROM checks before loading anything. U-Boot's own download key is
  the ADC key its device tree labels "volume up", which should give loader
  mode (rockusb) instead. Holding Volume Up hasn't been tried.
- With the loader at sector 64 zeroed (tested 2026-11-20), the device showed
  only its power LED, didn't start a card in the slot, and maskrom brought it
  back. Whether it went to maskrom by itself or through Volume Down wasn't
  recorded, so Volume Down with a damaged loader, and with a loader that is
  valid but hangs, is still untested.
- U-Boot also has a display menu ("Boot Mode Selection": built-in panel or
  USB-C output), navigated with Up/Down/A. It isn't a recovery mode.
- Windows can write to the FAT p1 while it's mounted in USB disk mode. The
  `System Volume Information` folder in stock's p1, dated 2026-01-06, is from
  the factory image. Eject p1 with "Safely Remove Hardware" before leaving
  USB mode.
