# Panel refresh rate (work in progress)

Goal: let the frontend or emulator set the panel's refresh rate to the game's, as BaseOS does on the
H700 (`pvaibhav/BaseOS` `docs/14-panel-refresh-rate.md`). BasedOS's interface will sit at
`/sys/kernel/basedos_panel/` with BaseOS's node names and millihertz values (`refresh_mhz`,
`stock_mhz`, `safe_min_mhz`, `safe_max_mhz`, `min_mhz`, `max_mhz`, `allow_unsafe`, `revert_ms`,
`reset`, `info`). Not part of 0.0.2.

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

## What follows

A setting any program can write while a game holds the display needs the kernel. Options:

1. A BasedOS module providing `/sys/kernel/basedos_panel/` that rewrites the vertical timing in
   place (VOP2 video port vtotal and vertical front porch, and the DSI host's vertical timing),
   latched in vertical blanking, as BaseOS does with the H700's TCON. Fine steps, no blanking.
   Register layouts come from Rockchip's open 6.1 kernel; the stock kernel's own code is closed.
2. Rockchip's VRR with `min-refresh-rate`/`max-refresh-rate` added to the panel DT: maybe seamless,
   whole hertz only, and still needs the DRM master to set the property.
