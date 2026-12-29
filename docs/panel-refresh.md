# Panel refresh rate (work in progress)

Goal: let the frontend or emulator set the panel's refresh rate to the game's, as BaseOS does on the
H700 (`pvaibhav/BaseOS` `docs/14-panel-refresh-rate.md`). BasedOS's interface sits at
`/sys/kernel/baseos_panel/` with BaseOS's node names and millihertz values (`refresh_mhz`,
`stock_mhz`, `safe_min_mhz`, `safe_max_mhz`, `min_mhz`, `max_mhz`, `allow_unsafe`, `revert_ms`,
`reset`, `info`), from 0.1.0 on (and the 0.0.4 previews).

## The display path

- VOP2 video port 0 (CRTC 73) drives the DSI panel through the `dw-mipi-dsi2` host (connector 179).
- Mode with BasedOS's panel DTB: pixel clock 169.715 MHz, htotal 1714, vtotal 1650 (vfp 30):
  60.010 Hz. One extra line of vertical blanking is about 0.036 Hz; changing htotal and vtotal
  together reaches about 0.01 Hz steps at the same clock.
- The stock kernel (6.1.118) loads modules: no module signing, no modversions, `/proc/config.gz`
  present.

## Probe, 2026-12-15

Tools: `tools/dev/drm-props.py` (lists CRTC, connector and plane properties; read-only) and
`tools/dev/refresh-probe.py` (takes DRM master, animates a sweeping bar with page flips, measures
the vblank rate; restores the mode and properties on exit). Run as a spruce "game" through
`/tmp/cmd_to_run.sh` so PyUI releases DRM master, with `BASEDOS_DRM_ROTATE_DISABLE=1`.

Full mode change (legacy `SetCrtc`, same clock, longer vertical front porch):

| vtotal | Computed | Measured | Interval spread | Dropped | On the panel |
|---|---|---|---|---|---|
| 1650 | 60.010 Hz | 60.010 Hz | 16.625-16.703 ms | 0 / 601 | clean |
| 1658 | 59.721 Hz | 59.720 Hz | 16.693-16.792 ms | 0 / 598 | clean |
| 1800 | 55.009 Hz | 55.009 Hz | 18.133-18.219 ms | 0 / 551 | clean |
| 1980 | 50.009 Hz | 50.008 Hz | 19.950-20.036 ms | 0 / 501 | clean |

The panel takes 50-60 Hz from vertical blanking alone. Each mode change is a full disable and
enable of the video port and DSI host: about 0.4 s between "atomic disable" and "vop enable" in
the kernel log, so the panel blanks briefly. Only the DRM master (the program on screen) can do it.

Rockchip's own CRTC properties (`variable refresh rate`, `min refresh rate`, `max refresh rate`,
0-144, whole hertz; and `VRR_ENABLED`), set with the legacy property ioctl: every call returned
0, but the rate stayed at 60.010 Hz for 55 and for 50. The panel's DT node has no
`min-refresh-rate`/`max-refresh-rate`, which the vendor DSI driver reads for this feature; not
tried yet. Whole hertz would also not reach 59.73.

## In place, with the frontend on screen

Two registers set the vertical timing (names from Rockchip's open 6.1 kernel,
`rockchip_vop2_reg.c` and `dw-mipi-dsi2-rockchip.c`; the VOP2 version register reads
`0x50199765`, RK3576):

| Register | Address | Value at 60 Hz |
|---|---|---|
| VOP2 VP0 `DSP_VTOTAL_VS_END` (vtotal 31:16, `sw_dsp_vtotal_imd` 15, vsync end 12:0) | `0x27d00c50` | `0x0672000a` (1650, 10) |
| DSI2 `IPI_VID_VFP_MAN_CFG` (lines 12:0; RK3576 allows up to 8191) | `0x27d8033c` | 30 |

`tools/dev/regdump.py` reads them through `/dev/mem` (`CONFIG_STRICT_DEVMEM` without
`IO_STRICT_DEVMEM` leaves MMIO open to root). `tools/dev/retime-probe.py` and
`refresh-probe.py inplace` write them at a vblank:

- vtotal alone with VP0 config done (`0x27d00000` = `0x00010001`): not applied, still 60 Hz.
- vtotal with `sw_dsp_vtotal_imd` set: applied at once. Rockchip's driver sets that bit for its
  own VRR. The DSI host's front porch is set to match; with it alone the rate did not change
  and the kernel logged nothing.
- Measured with a game-like page-flip loop holding the display, rate shown on screen: 59.720,
  55.009 and 50.008 Hz, back to 60.009 between each, 2098 frames, none dropped, no kernel
  messages. Clean on the panel at every rate and at every switch (no flash, tear or roll).

A modeset rewrites both registers from the mode, so a frontend or game setting its mode puts
the panel back to stock by itself.

## Above 60 Hz: pixel clock

A full mode change with a higher pixel clock (`refresh-probe.py mode <vtotal> <htotal> --clock
<kHz>`, a 3 s title card at 60 Hz before each test). `dclk_vp0` comes from GPLL (1188 MHz) by a
whole divider, so the clock can only be 1188/N MHz: 169.7 (/7), 198 (/6), 237.6 (/5), 297 (/4),
396 (/3). The DSI2 driver sets the lane rate to pclk x 24 / 4 lanes x 10/9 (burst mode), capped at
the RK3576's 2.5 Gbit/s.

| Rate | Clock | htotal x vtotal | Lane rate | Panel |
|---|---|---|---|---|
| 70.01 | 198 | 1714 x 1650 | 1.32 Gbit/s | clean |
| 84.01 | 237.6 | 1714 x 1650 | 1.58 | clean |
| 90.01 | 237.6 | 1596 x 1654 (porches cut) | 1.58 | broken |
| 90.00 | 297 | 2000 x 1650 | 1.98 | clean |
| 100.0 | 297 | 1800 x 1650 | 1.98 | clean |
| 105.02 | 297 | 1714 x 1650 | 1.98 | clean |
| 114.51 | 297 | 1600 x 1621 (porches cut) | 1.98 | broken |
| 89.96 | 396 | 2667 x 1650 | 2.50 | black |
| 104.99 | 396 | 2286 x 1650 | 2.50 | black |
| 120.00 | 396 | 2000 x 1650 | 2.50 | black |
| 120.02 | 396 | 1714 x 1925 | 2.50 | black |
| 140.02 | 396 | 1714 x 1650 | 2.50 | black |

The panel needs its stock porches (or longer); cutting them breaks the picture. At a 1.98 Gbit/s
lane rate it shows 90, 100 and 105 Hz cleanly. At 2.5 Gbit/s it shows nothing, even at rates
that work at 1.98: the lane rate is the limit, not the refresh rate. The driver reads
`rockchip,lane-rate` from the DSI node to fix the lane rate instead of deriving it from the
clock. With about 2 Gbit/s fixed, 396 MHz and 2000 x 1650 (120 Hz) leaves a 5.05 us line for
about 4.4 us of burst data: worth a try, as a DTB change (one reboot per lane rate).

### Fixed lane rate (test boot script on the SD card)

`tools/dev/lane-rate-test.cmd`: BasedOS's boot script loading from the eMMC with
`fdt set /dsi@27d80000 rockchip,lane-rate <N>` added, put at the card root as `boot.scr`
(`mkboot.py script`). With 1980: the kernel reports the link at 1980000 x 4 Kbps and the menu
is normal at 60 Hz. At 396 MHz it does not help: 104.99 Hz (2286 x 1650) garbled, 120.00
(2000 x 1650) and 119.49 (2000 x 1657) blank. The DSI host takes pixels in at the pixel clock
during the active line, so the lane rate has to keep up with pclk x 24 / 4 (2.38 Gbit/s at
396 MHz), and the panel does not take 2.5. 396 MHz is out either way.

So 120 Hz needs a pixel clock between 297 and 396 MHz and a lane rate the panel takes between
1.98 and 2.5 Gbit/s. `dclk_vp0_src` can take GPLL, CPLL or VPLL (`clk_possible_parents`;
`CLK_SET_RATE_NO_REPARENT`, so only by DT). VPLL is unused (594 MHz, not enabled): parented to
it, the clock could be exact, e.g. 339.4 MHz for 120.0 Hz at stock porches (lane about
2.04-2.26 Gbit/s).

The panel's own link limit, booted at 60 Hz with the lane rate fixed: 1.98 Gbit/s normal,
2.1 black, 2.2 black. Its receiver tops out between 1.98 and 2.1. 120 Hz at stock porches needs
the link to carry 339.4 MHz x 24 / 4 = 2.04 Gbit/s of pixels plus packet overhead: out of reach.
A finer clock (VPLL) would add only a few hertz above 105, so it is not pursued.

Usable above 60 Hz: 90 Hz (3 x 30), 100 Hz (2 x 50, black frame insertion for PAL), up to
105 Hz, all at 297 MHz with stock or longer porches. Each needs a full mode change (about 0.4 s
blank); in-place steps (`DSP_VTOTAL_VS_END`) then fine-tune within a clock.

## What follows

Scope: the usual emulation range, about 50-61 Hz, in place at the stock clock. The high rates
above are recorded, not targeted.

A setting any program can write while a game holds the display needs the kernel. Options:

1. A BasedOS module providing `/sys/kernel/baseos_panel/` that writes the two registers above
   in vertical blanking, as BaseOS does with the H700's TCON. Fine steps, no blanking: shown to
   work from userspace (above). Still to settle: building a module that loads on the stock kernel,
   syncing to vblank inside the kernel, restoring on suspend, and the safe range.
2. Rockchip's VRR with `min-refresh-rate`/`max-refresh-rate` added to the panel DT: maybe seamless,
   whole hertz only, and still needs the DRM master to set the property.

## Module: basedos_panel.ko

`kernel/basedos-panel/basedos_panel.c`, built by `tools/wsl/build-panel-module.sh` against
Rockchip's open `develop-6.1` tree with the stock kernel's own config (read out of the stock
Image), release `6.1.118`, vermagic `6.1.118 SMP mod_unload aarch64`. No modversions, no
module signing, no Android KABI or struct randomisation in the stock config. It does the
in-place retime above from `/sys/kernel/baseos_panel/` (millihertz): at a scan line inside
the active area it writes vtotal with `sw_dsp_vtotal_imd` and the DSI front porch, and puts
stock back by itself on a modeset, `reset`, `revert_ms`, suspend or unload. `revert_ms` is a one-shot
timer, as in BaseOS: it goes back to 0 when it fires, and on `reset`, a stock write, suspend or
unload.

Registers are touched only while the VOP and the DSI host are runtime-active
(`pm_runtime_get_if_in_use`); otherwise reads report `ACTIVE=0` and writes return `EBUSY`.

Tested on the unit (2026-12-15), spruce's menu on screen, rate measured from vblank timestamps:
59727, 55000, 50000 and 61000 mHz measure 59.721, 55.007, 50.009 and 61.008 Hz; `reset` back to
60.010. Out-of-range writes return `EINVAL`; `allow_unsafe` opens 12.088 Hz (30000 measured
29.996). `revert_ms` restores stock after the set time; writing 0 cancels it. Sleep with the
panel at 50 Hz (spruce's sleep, RTC wake): back at 60.010 Hz after wake, DSI front porch 30, and
the next write (55000) and `reset` work. `rmmod` leaves the registers at stock.
