#!/bin/sh
# Full BasedOS build (the system layer, the initrd, the boot scripts, the recovery card's files), in
# WSL or on any Linux host (tools/container/run.sh runs it in the build container).
#   BASEDOS_WORK   work folder (default ~/basedos-work)
#   BASEDOS_STOCK  the prepared stock build (default prepared/rocknix-20260613-c8ed06c)
set -eu
REPO=$(cd "$(dirname "$0")/../.." && pwd)
W=${BASEDOS_WORK:-$HOME/basedos-work}
STOCK=${BASEDOS_STOCK:-$REPO/prepared/rocknix-20260613-c8ed06c}
mkdir -p "$W" "$REPO/out"
# A build that stops part-way must not leave a release-able out/: the manifest of a whole build
# (out/build.sha256, written last) goes first; tools/wsl/release.sh needs it.
rm -f "$REPO/out/build.sha256"
# The files taken as given (BusyBox, the maskrom loader and its licence) must be the pinned ones
# (manifest/prepared.sha256): they ship in every image and release.
(cd "$REPO/prepared" && grep -v '^#' "$REPO/manifest/prepared.sha256" | sha256sum -c --quiet) ||
	{ echo "prepared/ doesn't match manifest/prepared.sha256 (a file missing or another build of it)" >&2; exit 1; }
# Shell syntax of BasedOS's own scripts, before anything is built from them.
sh "$REPO/tools/wsl/syntax.sh"
# The stock build's name, without the carriage return a Windows-written BUILD file carries.
tr -d '\r' < "$STOCK/BUILD" > "$W/STOCK_BUILD"
# $STOCK's files must be that build's (manifest/stock-builds.txt): release.info pins their hashes.
awk -v s="[$(cat "$W/STOCK_BUILD")]" '/^\[/ { on = $0 == s; next } on && NF == 2 { print $1 "  " $2 }' \
	"$REPO/manifest/stock-builds.txt" > "$W/stock.sha256"
[ -s "$W/stock.sha256" ] || { echo "manifest/stock-builds.txt doesn't list stock build $(cat "$W/STOCK_BUILD")" >&2; exit 1; }
(cd "$STOCK" && sha256sum -c --quiet "$W/stock.sha256") ||
	{ echo "$STOCK doesn't match manifest/stock-builds.txt (a file missing or altered)" >&2; exit 1; }
# Stock's root, unpacked once per stock build (the links into /stock are made against it, and the
# BUILD_ID the layer needs comes from it; lib32-gaps reads it). stock-root.build says which build
# it is, and is written only once an unpack has finished: another STOCK, or an unpack that didn't
# finish, unpacks again.
if [ "$(cat "$W/stock-root.build" 2>/dev/null)" != "$(cat "$W/STOCK_BUILD")" ] || [ ! -d "$W/stock-root/usr/lib" ]; then
	rm -rf "$W/stock-root" "$W/stock-root.build"
	sh "$REPO/tools/wsl/unpack-stock.sh" "$STOCK/SYSTEM" "$W/stock-root"
	cp "$W/STOCK_BUILD" "$W/stock-root.build"
fi

# script_line <build script>: the build-info line naming the script a prepared/ part was built with,
# so a change to its flags builds the part again.
script_line() {
	echo "script $(sha256sum < "$1" | cut -c1-16)"
}
# sdl2_current <prepared dir> <arch>: 0 if that SDL2 build is of the SDL commit, the patches and
# the build script tools/sdl2 has now (its build-info records them), so it needn't be built again.
sdl2_current() {
	_i=$1/libSDL2.build-info
	[ -f "$_i" ] || return 1
	_a=$(sed -n 's/^arch //p' "$_i")
	[ "${_a:-aarch64}" = "$2" ] || return 1
	# The 32-bit build loads libpulse (tools/sdl2/build.sh); builds from before that don't.
	[ "$2" = aarch64 ] || grep -qx 'pulseaudio ON' "$_i" || return 1
	_v=$(sed -n 's/^SDL_COMMIT=\([0-9a-f]*\).*/\1/p' "$REPO/tools/sdl2/build.sh")
	grep -q "^SDL $_v " "$_i" || return 1
	grep -qx "$(script_line "$REPO/tools/sdl2/build.sh")" "$_i" || return 1
	_n=0
	for _p in "$REPO"/tools/sdl2/patches/sdl2-patch*; do
		grep -qx "patch ${_p##*/} $(sha256sum < "$_p" | cut -c1-16)" "$_i" || return 1
		_n=$((_n + 1))
	done
	[ "$(grep -c '^patch ' "$_i")" -eq "$_n" ]
}

sdl2_current "$REPO/prepared/sdl2" aarch64 || {
	echo "--- SDL2 (64-bit): building (missing or out of date)"
	rm -rf "$REPO/prepared/sdl2"
	bash "$REPO/tools/sdl2/build.sh" "$STOCK/SYSTEM" "$REPO/prepared/sdl2"
	script_line "$REPO/tools/sdl2/build.sh" >> "$REPO/prepared/sdl2/libSDL2.build-info"
}
# BasedOS's userland (glibc, OpenSSH, wpa_supplicant and wpa_cli, ALSA, ...): about an hour the first
# time, then only what changed.
bash "$REPO/tools/buildroot/build.sh" build
# Its 32-bit libraries for PortMaster's 32-bit ports (docs/lib32.md), and SDL2 for them, built with
# that root's toolchain.
bash "$REPO/tools/buildroot/build.sh" --armhf build
sdl2_current "$REPO/prepared/sdl2-armhf" armhf || {
	echo "--- SDL2 (32-bit): building (missing or out of date)"
	rm -rf "$REPO/prepared/sdl2-armhf"
	SDL2_ARCH=armhf bash "$REPO/tools/sdl2/build.sh" "$STOCK/SYSTEM" "$REPO/prepared/sdl2-armhf"
	script_line "$REPO/tools/sdl2/build.sh" >> "$REPO/prepared/sdl2-armhf/libSDL2.build-info"
}
# bash: built again when tools/bash/build.sh (its version included) changes.
grep -qx "$(script_line "$REPO/tools/bash/build.sh")" "$REPO/prepared/bash/build-info" 2>/dev/null || {
	echo "--- bash: building (missing or out of date)"
	rm -rf "$REPO/prepared/bash"
	bash "$REPO/tools/bash/build.sh" "$REPO/prepared/bash"
	script_line "$REPO/tools/bash/build.sh" >> "$REPO/prepared/bash/build-info"
}
# The panel refresh module (kernel/basedos-panel, docs/panel-refresh.md), built against the stock
# kernel's configuration: again when its sources, build script or stock's kernel change.
PANEL_SUM=$(cat "$REPO/kernel/basedos-panel/basedos_panel.c" "$REPO/kernel/basedos-panel/Makefile" "$REPO/tools/wsl/build-panel-module.sh" "$STOCK/Image" | sha256sum | cut -c1-16)
grep -qx "sources $PANEL_SUM" "$REPO/prepared/basedos-panel/build-info" 2>/dev/null || {
	echo "--- basedos_panel.ko: building (missing or out of date)"
	rm -rf "$REPO/prepared/basedos-panel"
	BASEDOS_WORK=$W BASEDOS_STOCK=$STOCK sh "$REPO/tools/wsl/build-panel-module.sh" "$REPO/prepared/basedos-panel"
	echo "sources $PANEL_SUM" > "$REPO/prepared/basedos-panel/build-info"
}
# BasedOS's boot files: the initrd and BasedOS's own boot script (initrd/boot.cmd, in place of
# stock's). Setup installs them, and the system layer carries the same ones for updates
# (basedos-boot boot-files), with the SHA-256 of the stock files they work on.
BF=$W/boot-files
rm -rf "$BF"; mkdir -p "$BF"
sh "$REPO/tools/boot-ui/build-tiny.sh" basedos-fbcon "$BF/fbcon"
python3 "$REPO/tools/mkboot.py" initrd "$REPO/prepared/alpine/busybox.static" "$BF/fbcon" "$BF/initrd.uimg" >/dev/null
python3 "$REPO/tools/mkboot.py" script "$REPO/initrd/boot.cmd" "$BF/boot.scr"
grep -E '  (Image|[^ ]*\.dtb)$' "$W/stock.sha256" > "$BF/stock.sha256"
[ "$(wc -l < "$BF/stock.sha256")" -eq 4 ] || { echo "stock's kernel and three DTBs aren't all in manifest/stock-builds.txt" >&2; exit 1; }
sh "$REPO/tools/wsl/build-rootfs.sh" "$REPO" "$W" "$REPO/prepared/alpine/busybox.static" "$REPO/prepared/alpine/busybox.list"
STOCK_BUILD_ID=$(cat "$W/system/usr/share/basedos/needs-stock")
mkdir -p "$REPO/out"
cp "$W/rootfs.squashfs" "$REPO/out/rootfs.squashfs"
# (Older builds' vendor sets and boot.env: BasedOS no longer has either.)
rm -rf "$REPO"/out/vendor-* "$REPO/out/boot.env"
# The boot files setup installs: the ones in the system layer. It must not need a newer initrd
# interface than this initrd gives.
cp "$W/system/usr/share/basedos/boot/initrd.uimg" "$W/system/usr/share/basedos/boot/boot.scr" "$REPO/out/"
INITRD_ABI=$(sed -n 's/^ABI=\([0-9][0-9]*\)$/\1/p' "$REPO/initrd/basedos/init")
NEEDS_INITRD=$(cat "$W/system/usr/share/basedos/needs-initrd")
case "$INITRD_ABI:$NEEDS_INITRD" in *[!0-9:]*|:*|*:) echo "initrd ABI '$INITRD_ABI' or needs-initrd '$NEEDS_INITRD' isn't a number" >&2; exit 1 ;; esac
[ "$NEEDS_INITRD" -le "$INITRD_ABI" ] || { echo "the system layer needs initrd interface $NEEDS_INITRD; initrd/basedos/init gives $INITRD_ABI" >&2; exit 1; }
# The recovery card's initrd and boot script (tools/recovery), and the setup script itself: with
# rootfs.squashfs, initrd.uimg and boot.scr, that's the release folder basedos-setup runs from.
# release.info: what basedos-setup checks before it asks anything or downloads the rest: this
# build, and the stock build it runs on (its BUILD_ID, the SHA-256 of the stock files BasedOS boots:
# the kernel and the DTBs, and of each file in SYSTEM it links to), so the device's own stock is
# matched first. Not SYSTEM's own hash: GKD's IUX factory image repacks SYSTEM around its own
# frontend, with every file BasedOS uses unchanged.
{
	sed -n 's/^BASEDOS_\(VERSION\|BUILD\)=/\1=/p' "$W/system/etc/basedos-release"
	echo "STOCK_BUILD=$(cat "$W/STOCK_BUILD")"
	echo "STOCK_BUILD_ID=$STOCK_BUILD_ID"
	for f in Image rk3576-gkd-atom.dtb rk3576-gkd-atom-hdmi.dtb rk3576-gkd-atom-usbdp.dtb; do
		# Checked here: a missing file would give an empty hash inside $(...) without stopping
		# the build, and a release no device can install.
		h=$(sha256sum < "$STOCK/$f" | cut -c1-64)
		case "$h" in *[!0-9a-f]*|"") h="" ;; esac
		[ ${#h} -eq 64 ] || { echo "release.info: no SHA-256 for stock's $f ($STOCK/$f)" >&2; exit 1; }
		echo "P1 $h $f"
	done
	# Inside SYSTEM: each file the system layer links to (usr/share/basedos/stock-links: <path>
	# /stock/<path in SYSTEM>), from the unpacked stock root.
	awk '{ sub("^/stock/", "", $2); print $2 }' "$W/system/usr/share/basedos/stock-links" | sort -u |
	while read -r f; do
		case "$f" in ""|/*|*..*|*" "*) echo "release.info: odd stock path '$f'" >&2; exit 1 ;; esac
		h=$(sha256sum < "$W/stock-root/$f" | cut -c1-64)
		case "$h" in *[!0-9a-f]*|"") h="" ;; esac
		[ ${#h} -eq 64 ] || { echo "release.info: no SHA-256 for stock's SYSTEM/$f" >&2; exit 1; }
		echo "SYS $h $f"
	done
} > "$REPO/out/release.info"
[ "$(grep -c '^P1 [0-9a-f]\{64\} ' "$REPO/out/release.info")" -eq 4 ] || { echo "release.info: stock's file hashes missing" >&2; exit 1; }
[ "$(grep -c '^SYS [0-9a-f]\{64\} ' "$REPO/out/release.info")" -eq "$(awk '{ print $2 }' "$W/system/usr/share/basedos/stock-links" | sort -u | wc -l)" ] ||
	{ echo "release.info: hashes missing for files in stock's SYSTEM" >&2; exit 1; }
# The RK3576 maskrom USB loader (Rockchip's rkbin DDR init and usbplug, packed by
# tools/maskrom/mk-usb-loader.py) and rkbin's licence: setup puts them on every recovery card, so a
# maskrom restore from a PC needs nothing else (docs/recovery.md). Distributable under rkbin's
# licence, which travels with it. Kept in prepared/maskrom/, both pinned in
# manifest/prepared.sha256 (checked at the start).
USB_LOADER=rk3576_usb_loader_ddr1.13_usbplug1.04.bin
cp "$REPO/prepared/maskrom/$USB_LOADER" "$REPO/prepared/maskrom/LICENSE.rkbin.txt" "$REPO/out/"
sh "$REPO/tools/recovery/build.sh" "$REPO" "$W" "$REPO/prepared/alpine/busybox.static" "$REPO/out"
cp "$REPO/tools/basedos-setup.sh" "$REPO/out/basedos-setup.sh"
rm -f "$REPO"/out/basedos-*.based
# The update payload: the system layer, nothing of stock's (publishable).
python3 "$REPO/tools/mkupdate.py" "$W/rootfs.squashfs" "$NEEDS_INITRD" 	"$STOCK_BUILD_ID" "$(cat "$REPO/VERSION")" 	"$(sed -n 's/^BASEDOS_BUILD=//p' "$W/system/etc/basedos-release")" "$REPO/out"
for r in harvest-report.txt base32-report.txt lib32-gaps.txt; do
	cp "$W/$r" "$REPO/out/$r" 2>/dev/null || true
done
# The manifest of this whole build, last: its name and every release file's SHA-256. release.sh
# publishes only files that match it, so files from builds that didn't finish never mix in.
BUILD_NAME=$(sed -n 's/^BASEDOS_BUILD=//p' "$W/system/etc/basedos-release")
(cd "$REPO/out" && {
	echo "# build $BUILD_NAME"
	sha256sum release.info rootfs.squashfs initrd.uimg boot.scr recovery-initrd.uimg recovery.scr basedos-setup.sh \
		"$USB_LOADER" LICENSE.rkbin.txt basedos-gkd350hultra-*.based
} > build.sha256.new && mv build.sha256.new build.sha256)
