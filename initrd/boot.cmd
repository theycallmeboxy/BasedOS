# BasedOS's boot script (initrd/boot.cmd; tools/mkboot.py script wraps it for U-Boot as boot.scr).
# BasedOS is installed next to stock on the eMMC (docs/plan.md, Architecture): this script takes the
# place of stock's boot.scr on stock's boot partition, and stock's own is kept beside it as
# boot.scr.stock (stock's file under another name: outside BasedOS's folder, so removing that
# folder never takes it). It boots stock's own kernel and device trees, from that same partition,
# with BasedOS's initrd, which mounts stock's SYSTEM read-only under BasedOS's own system layer.
#
#   Image, rk3576-gkd-atom*.dtb    stock's, as stock boots them
#   basedos/initrd.uimg            BasedOS's initrd: puts an installed update in place, checks the
#                                  system layer is made for this stock build, mounts stock's SYSTEM
#                                  at /stock
#
# If its files can't be loaded, stock's own boot script runs, so stock boots itself.
#
# (U-Boot's shell is old: one condition per if, and no ' outside comments: an apostrophe inside
# double quotes, in an echo, hung it on the logo when the fallback below ran (tested 2026-11-21:
# with one, stock's script never ran; without it, stock booted). tools/mkboot.py refuses them.)
setenv bdev "${devtype} ${devnum}:${distro_bootpart}"

# Stock for this one boot (basedos-boot stock-once): BasedOS restarted with the reason "winusb"
# (basedos-reboot-to), which stock's U-Boot has no use for and leaves in its register (the PMU GRF's
# at 0x26024040). Cleared, so the next restart is BasedOS's, and stock's own boot script runs, with
# stock's options and nothing of BasedOS's. A power-off clears it too. (No itest in this U-Boot: cmp
# compares it with a copy in memory.)
mw.l ${pxefile_addr_r} 0x5242c30f
if cmp.l 0x26024040 ${pxefile_addr_r} 1; then
	mw.l 0x26024040 0x5242c300
	if load ${bdev} ${pxefile_addr_r} boot.scr.stock; then
		source ${pxefile_addr_r}
	fi
fi

# Which output U-Boot's display menu chose (GKD's board code sets hdmi_detect): the panel, HDMI
# or the USB-C port. The panel is portrait, hence its console rotation.
setenv rotate 0
setenv panel 0
if test "${hdmi_detect}" = "1"; then
	setenv dtb rk3576-gkd-atom-hdmi.dtb
elif test "${hdmi_detect}" = "2"; then
	setenv dtb rk3576-gkd-atom-usbdp.dtb
else
	setenv dtb rk3576-gkd-atom.dtb
	setenv rotate 3
	setenv panel 1
fi

setenv loaded 0
if load ${bdev} ${kernel_addr_r} Image; then
	if load ${bdev} ${fdt_addr_r} ${dtb}; then
		if load ${bdev} ${ramdisk_addr_r} basedos/initrd.uimg; then
			setenv loaded 1
		fi
	fi
fi
if test "${loaded}" = "1"; then
	fdt addr ${fdt_addr_r}
	fdt resize 8192
	# No charger detection by the USB port (its USB2 PHY): it keeps the port locked for 0.65 s, and
	# about one boot in three waited for it (docs/boot-time.md). Charging does not use its answer:
	# the USB-C controller (husb311) and the charger chip (bq25892) settle that themselves.
	fdt set /syscon@2602e000/usb2-phy@0/otg-port rockchip,vbus-always-on
fi
setenv fbmap ""
if test "${loaded}${panel}" = "11"; then
	# The panel at 60 Hz: its mode asks for 172.26 MHz, which the VOP can't make (it divides
	# GPLL's 1188 MHz by a whole number: 169.714 MHz, so stock runs it at 59.11 Hz). Asking for
	# 169.715 MHz with a shorter front porch gives 60.01 Hz (docs/power.md). If these don't
	# take, the panel just runs at stock's timing. Stock's DTB file itself is never changed.
	fdt set /dsi@27d80000/panel@0/display-timings/timing0 clock-frequency <169715000>
	fdt set /dsi@27d80000/panel@0/display-timings/timing0 hfront-porch <124>
	# Keep the logo of U-Boot up until BasedOS or the frontend draws: the kernel takes the panel
	# over as it is, where it would otherwise restart it (black for a moment, and slower). U-Boot
	# fills in the memory node (reg) with where its logo is; what else the kernel asks for, this
	# U-Boot does not write: the logo (a 24-bit picture of the whole panel) and the mode. The mode
	# is the one above, not the one of U-Boot, whose lines are longer: basedos_panel.ko corrects
	# that in place. If reg stays 0, the kernel sets the panel up itself, as without this.
	fdt mknode /reserved-memory drm-logo@0
	fdt set /reserved-memory/drm-logo@0 compatible "rockchip,drm-logo"
	fdt set /reserved-memory/drm-logo@0 reg <0 0 0 0>
	fdt set /reserved-memory/drm-logo@0 phandle <0x1000>
	fdt set /display-subsystem memory-region <0x1000>
	fdt set /display-subsystem memory-region-names "drm-logo"
	fdt set /display-subsystem/route/route-dsi logo,offset <0>
	fdt set /display-subsystem/route/route-dsi logo,width <1440>
	fdt set /display-subsystem/route/route-dsi logo,height <1600>
	fdt set /display-subsystem/route/route-dsi logo,bpp <24>
	fdt set /display-subsystem/route/route-dsi video,clock <169715>
	fdt set /display-subsystem/route/route-dsi video,hdisplay <1440>
	fdt set /display-subsystem/route/route-dsi video,vdisplay <1600>
	fdt set /display-subsystem/route/route-dsi video,crtc_hsync_end <1594>
	fdt set /display-subsystem/route/route-dsi video,crtc_vsync_end <1640>
	fdt set /display-subsystem/route/route-dsi video,vrefresh <60>
	fdt set /display-subsystem/route/route-dsi video,flags <10>
	fdt set /display-subsystem/route/route-dsi video,aspect_ratio <0>
	fdt set /display-subsystem/route/route-dsi overscan,left_margin <100>
	fdt set /display-subsystem/route/route-dsi overscan,right_margin <100>
	fdt set /display-subsystem/route/route-dsi overscan,top_margin <100>
	fdt set /display-subsystem/route/route-dsi overscan,bottom_margin <100>
	# The text console stays off the panel, or it would clear the logo.
	setenv fbmap ",map:1"
fi
if test "${loaded}" = "1"; then
	# loglevel=1: only emergencies on the console, BasedOS's boot screen shows the rest.
	# initcall_blacklist=raid6_select_algo: the stock kernel has btrfs built in, whose RAID6 init
	# benchmarks for about 0.3 s; nothing here uses RAID6.
	# rcupdate.rcu_expedited=1: closing an input device waits for an RCU grace period; expedited,
	# the frontend's input reopens don't stall.
	# basedos.disk: the initrd's disk (U-Boot's mmc N is the kernel's mmcblkN, by the DT aliases).
	# The initrd's own handovers to stock (uninstall, a refused system layer, failed starts) run stock
	# on this same command line, the kernel being up already: quieter than stock's own (no
	# systemd.show_status, loglevel 1) and without RAID6, which stock doesn't use either; its SSH
	# is its own setting, not the kernel's "ssh". Only boot.scr.stock boots stock with stock's own.
	setenv bootargs "fbcon=rotate:${rotate}${fbmap} console=/dev/ttyFIQ0 quiet loglevel=1 consoleblank=0 vt.global_cursor_default=0 rdinit=/basedos/init initcall_blacklist=raid6_select_algo rcupdate.rcu_expedited=1 basedos.disk=mmcblk${devnum}"
	booti ${kernel_addr_r} ${ramdisk_addr_r} ${fdt_addr_r}
fi

echo "BasedOS: the stock kernel, its device tree or the BasedOS initrd did not load"
if load ${bdev} ${pxefile_addr_r} boot.scr.stock; then
	echo "BasedOS: booting stock"
	source ${pxefile_addr_r}
fi
