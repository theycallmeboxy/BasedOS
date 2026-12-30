#!/bin/sh
# basedos-setup: set up BasedOS on a GKD 350H Ultra. Run it ON the device, under stock ROCKNIX,
# over SSH (ssh -t root@<device>; stock's root has no password). The script on its own is enough:
# it reads its release's release.info first, and downloads the rest of the release (checked
# against the release's SHA256SUMS) only after you've confirmed. Nothing is needed on a PC:
#
#   curl -fsSL -o /tmp/basedos-setup.sh <the release's basedos-setup.sh URL> && sh /tmp/basedos-setup.sh
#
# (Run from a folder that already holds the release files, it uses those instead.)
#
# Or with no PC and no network, from stock's Ports: a setup card (the release's setup-card zip
# unpacked onto an SD card) has BasedOS Setup in its Ports (/usr/share/basedos/stock/BasedOS Setup.sh),
# which copies the release into memory and runs this with --screen: BasedOS's screens and the pad
# instead of a terminal (/usr/share/basedos/stock/screen.sh, which stops stock's frontend while
# setup runs). The same choices and steps; the confirmations are A, B, X, Y tapped in that order, as in
# BasedOS's maintenance menu. Before anything is written, B goes back to the menu, and from the menu
# back to stock.
#
# What it offers depends on what's on the device:
#
#   Install    BasedOS on the built-in storage (eMMC), next to stock (docs/plan.md, Architecture):
#              BasedOS's folder in stock's boot partition, its data in stock's data partition, its
#              boot script in place of stock's (kept). Stock's own files are used in place (its
#              kernel, device trees and SYSTEM) and never changed. Also finishes an install that
#              was interrupted.
#   Repair     BasedOS installed: this release's system layer, initrd and boot script put back,
#              its settings kept and its boot counter cleared. For a BasedOS that no longer starts
#              (the device then boots stock). A disabled BasedOS stays disabled. With another
#              version installed it's the same work, called Update to this release's version, or
#              Go back to it when it's the older one.
#   Uninstall  BasedOS (or what an unfinished install or uninstall left) removed: stock's boot
#              script back, BasedOS's folder, data and Ports entries gone. Stock is as it was.
#   Recovery card (always): a backup of the built-in storage as it is now, by region (the
#              partition table, the bootloader, p1, p2; together the whole main area, byte for
#              byte), a small recovery system that starts from the card and puts it back
#              (tools/recovery), and what a maskrom restore from a PC needs (Rockchip's USB loader
#              and the steps). It needs the device's own bootloader to start: a lost bootloader
#              takes maskrom and a PC, with the card's bootloader.img (docs/recovery.md).
#
# Install offers a recovery card first.
#
# It states its requirements first, checks every tool and stock's files, asks everything, shows a
# numbered summary and asks for the typed confirmations (capitals don't matter; a mistyped one goes
# back to the menu); only then does it download or write anything, and it runs to the end without
# asking more.
set -u

# --screen: run from stock's Ports (above), with UI the folder of BasedOS's screens.
SCREEN=""
if [ "${1:-}" = --screen ]; then
	SCREEN=1
	. "${UI:?}/screen.sh" || exit 1
	screen_on
fi

HERE=$(cd "$(dirname "$0")" && pwd)
# The release this script belongs to (tools/wsl/release.sh writes it in).
RELEASE_TAG=@RELEASE_TAG@
RELEASE_URL=https://github.com/theycallmeboxy/BasedOS/releases/download/$RELEASE_TAG
STOCK_P1=/flash
T=/tmp/basedos-setup            # RAM: nothing of setup's own goes on the eMMC
DL=$T/release
SDC=2a310000.mmc                # the SD slot's controller
EMMCC=2a330000.mmc              # the eMMC's

# Colours, on a terminal only.
if [ -t 1 ]; then
	C_B=$(printf '\033[1m') C_DIM=$(printf '\033[2m') C_RED=$(printf '\033[1;31m') C_GRN=$(printf '\033[1;32m')
	C_YEL=$(printf '\033[1;33m') C_CYN=$(printf '\033[1;36m') C_0=$(printf '\033[0m')
else
	C_B="" C_DIM="" C_RED="" C_GRN="" C_YEL="" C_CYN="" C_0=""
fi
say() { printf '%s\n' "$*"; }
step() { printf '\n%s== %s%s\n' "$C_CYN" "$*" "$C_0"; }
ok() { printf '%s  ok%s  %s\n' "$C_GRN" "$C_0" "$*"; }
warn() { printf '%s  !!%s  %s\n' "$C_YEL" "$C_0" "$*"; }
if [ -n "$SCREEN" ]; then
	# The step as the heading, its last lines under it (warnings highlighted), and UI_STATUS.
	UI_STEP="" UI_LOG="" UI_STATUS=""
	ui_show() {
		{
			echo "!$UI_STEP"
			printf '%s\n' "$UI_LOG" | tail -n 7
		} > $SPLASH_INFO
		"$UI/basedos-splash" "$UI_STATUS" >/dev/null 2>&1
	}
	say() {
		printf '%s\n' "$*"
		[ -n "$*" ] || return 0
		UI_LOG="${UI_LOG:+$UI_LOG
}$*"
		ui_show
	}
	step() { printf '\n== %s\n' "$*"; UI_STEP=$* UI_LOG=""; ui_show; }
	ok() { say "$*"; }
	warn() { say "!$*"; }
	# ui_last <text>: the last line on the screen replaced (a checklist entry ticked, a percentage).
	ui_last() {
		UI_LOG=$(printf '%s\n' "$UI_LOG" | sed '$d')
		UI_LOG="${UI_LOG:+$UI_LOG
}$*"
		ui_show
	}
else
	ui_last() { say "$*"; }
fi
# progress <pid> <total> <text> <counter...>: on the screen, while <pid> runs, the last line is
# <text> and how far it has got (the counter command prints the amount done, out of <total>),
# redrawn as it changes (checked every quarter second), so a long step is seen moving. On a
# terminal the same, on a line of its own that's cleared at the end.
progress() {
	[ -n "$SCREEN" ] || [ -t 1 ] || return 0
	_pg_pid=$1 _pg_total=$2 _pg_text=$3 _pg_last=""
	shift 3
	while kill -0 $_pg_pid 2>/dev/null; do
		_pg_done=$("$@" 2>/dev/null)
		_pg_pct=$(( ${_pg_done:-0} * 100 / (_pg_total > 0 ? _pg_total : 1) ))
		[ $_pg_pct -gt 99 ] && _pg_pct=99
		[ $_pg_pct -lt 0 ] && _pg_pct=0
		if [ "$_pg_pct" != "$_pg_last" ]; then
			if [ -n "$SCREEN" ]; then ui_last "$_pg_text ${_pg_pct}%"
			else printf '\r%s %s%%' "$_pg_text" "$_pg_pct"; fi
			_pg_last=$_pg_pct
		fi
		sleep 0.25
	done
	[ -n "$SCREEN" ] || printf '\r\033[K'
}
# fd_pos <pid> <fd>: how far that process has read its file (the fd's offset).
fd_pos() { awk '$1 == "pos:" { print $2 }' /proc/$1/fdinfo/$2; }
# read_since <disk> <bytes>: bytes read from that whole disk since its count was <bytes>.
disk_read() { awk '{ print $3 * 512 }' /sys/block/$1/stat; }
read_since() { echo $(( $(disk_read $1) - $2 )); }
# size_of <file>...: their total size in bytes.
size_of() { ls -lnL "$@" | awk '{ s += $5 } END { print s + 0 }'; }
die() {
	printf '\n%sSetup stopped:%s %s\n' "$C_RED" "$C_0" "$*" >&2
	[ -n "${PHASE2:-}" ] && printf '%s\n' "Run setup again to finish." >&2
	cleanup
	grep -q " $T/" /proc/mounts || rm -rf "$T"
	if [ -n "$SCREEN" ]; then
		message "A: back to the stock OS" "!Setup stopped" "$*" "" \
			"$([ -n "${PHASE2:-}" ] && echo "Run setup again to finish.")"
		screen_off
	fi
	exit 1
}
# remount_card: the setup card, released for the recovery card screen (release_setup) and then not
# used, mounted again by stock's own automount, as stock does when a card goes in (its udev rule,
# 99-automount.rules), so stock's Ports shows its entries again. Only before anything is written:
# a recovery card that's been made is never mounted for stock.
remount_card() {
	[ -n "${CARD_RELEASED:-}" ] || return 0
	CARD_RELEASED=""
	_rd=$(disk_of $SDC)
	[ -n "$_rd" ] || return 0
	grep -q "^/dev/$_rd" /proc/mounts && return 0
	systemctl restart rocknix-automount.service 2>/dev/null
}
# quit: on the screen, B before anything is written: back to stock.
quit() {
	remount_card
	cleanup
	grep -q " $T/" /proc/mounts || rm -rf "$T"
	screen_off
	exit 0
}
cleanup() {
	for m in $(awk -v t="$T/mnt/" 'index($2, t) == 1 { print $2 }' /proc/mounts | sort -r); do umount "$m" 2>/dev/null; done
	[ -n "${P1_RW:-}" ] && { sync; mount -o remount,ro $STOCK_P1 2>/dev/null; }
	P1_RW=""
	[ -n "${CARD_LOCKED:-}" ] && exec 4<&-
	CARD_LOCKED=""
	[ -n "${UDEV_HELD:-}" ] && udevadm control --start-exec-queue 2>/dev/null
	UDEV_HELD=""
	[ -n "${ES_STOPPED:-}" ] && systemctl start essway 2>/dev/null
	ES_STOPPED=""
}
# Ctrl-C (or the SSH session going away): clean up and stop. Before phase 2 nothing has been
# written; during it, a card or an install may be left part-done: setup run again erases the card
# again, or replaces the unfinished install's folder (stock's boot script is switched last).
interrupted() {
	printf '\n%sSetup stopped.%s %s\n' "$C_RED" "$C_0" \
		"$([ -n "${PHASE2:-}" ] && echo "It stopped part-way: run setup again to finish." || echo "Nothing was changed.")" >&2
	cleanup
	grep -q " $T/" /proc/mounts || rm -rf "$T"
	exit 130
}
trap interrupted INT TERM HUP
ask() {  # ask <prompt> <var>
	printf '%s%s%s ' "$C_B" "$1" "$C_0"
	read -r "$2" || die "No answer. Run setup from an SSH terminal (ssh -t)."
}
yes_no() {  # yes_no <question> <default y|n>: 0 for yes
	if [ "$2" = y ]; then ask "$1 [Y/n]:" _yn; case "$_yn" in n|N|no|No|NO) return 1 ;; esac; return 0; fi
	ask "$1 [y/N]:" _yn; case "$_yn" in y|Y|yes|Yes|YES) return 0 ;; esac; return 1
}
confirm_word() {  # confirm_word <word> <what>: the typed confirmation, in any capitals; 1 if not
	printf '%s' "$C_YEL"
	ask "Type $1 to $2 (caps insensitive):" _a
	printf '%s' "$C_0"
	[ "$(printf '%s' "$_a" | tr a-z A-Z)" = "$1" ] && return 0
	warn "Not confirmed. Nothing was changed."
	return 1
}

# disk_of <controller>: the mmcblk disk on it.
disk_of() {
	for b in /sys/block/mmcblk*; do
		case "$b" in *boot*|*rpmb*) continue ;; esac
		case "$(readlink -f "$b")" in */$1/*) echo "${b##*/}"; return ;; esac
	done
}
kib_used() { df -k "$1" | awk 'NR == 2 { print $3 }'; }
mib_up() { echo $(( ($1 + 1023) / 1024 )); }                         # KiB -> MiB, rounded up
gb() { echo $(( ($1 * 1048576 + 999999999) / 1000000000 )); }        # MiB -> GB (as cards are sold)
# card_gb <MiB>: the smallest card size sold (8, 16, 32 GB ...) that holds it (a card holds about
# 93 % of its label). What the screens ask for: "8 GB or bigger".
card_gb() {
	for _c in 8 16 32 64 128 256; do
		[ $(( _c * 1000000000 * 93 / 100 / 1048576 )) -ge "$1" ] && break
	done
	echo $_c
}
# fetch <url> <file>: the system layer, the one big file, with curl's progress bar on a terminal.
fetch() {
	_fq=-sS; case "$1" in */rootfs.squashfs) [ -t 2 ] && _fq=--progress-bar ;; esac
	curl -fL $_fq --retry 3 -o "$2" "$1"
}
# release_file <name>: the release's file in $HERE, downloaded from the release into RAM when it
# isn't beside the script, and checked either way: against the release's SHA256SUMS, or against
# a finished development build's own list (out/build.sha256, which tools/wsl/build.sh writes
# last). Files beside the script with neither list aren't used (a build stopped part-way, a stale
# file in /tmp): they're fetched from the release instead, which a copy of the script that belongs
# to no release can't do.
sums_file() {
	for _s in SHA256SUMS build.sha256; do [ -s "$HERE/$_s" ] && { echo "$HERE/$_s"; return 0; }; done
	return 1
}
release_file() {
	if [ ! -s "$HERE/$1" ] || ! sums_file > /dev/null; then
		case "$RELEASE_TAG" in @*) die "This copy of setup doesn't belong to a release. Run it from a release folder, or from a finished build's out/ folder." ;; esac
		[ "$HERE" = "$DL" ] || { HERE=$DL; rm -rf "$DL"; mkdir -p "$DL"; }
		[ -s "$DL/SHA256SUMS" ] || fetch "$RELEASE_URL/SHA256SUMS" "$DL/SHA256SUMS" ||
			die "Couldn't download the release's checksums. Check the Wi-Fi connection."
		fetch "$RELEASE_URL/$1" "$DL/$1" || die "Couldn't download $1. Check the Wi-Fi connection."
	fi
	_sums=$(sums_file) || die "There are no checksums to check $1 against."
	_w=$(awk -v f="$1" '$2 == f || $2 == "*" f { print $1 }' "$_sums")
	[ ${#_w} -eq 64 ] || die "$1 isn't in the release's checksums."
	[ "$(sha256sum < "$HERE/$1" | cut -c1-64)" = "$_w" ] || die "$1 doesn't match the release's checksums, so it may be damaged."
}

# ---------------------------------------------------------------------------------------------
# Phase 1: requirements, questions, the card, confirmations. Nothing is written or downloaded
# but release.info (a few KB).

step "Checking"
[ "$(id -u)" = 0 ] || die "Setup must run as root (ssh -t root@<device>)."
EMMC=$(disk_of $EMMCC)
[ "$EMMC" = mmcblk0 ] || die "This doesn't look like a GKD 350H Ultra."
grep -q "^/dev/${EMMC}p1 $STOCK_P1 " /proc/mounts || die "Run setup from the stock OS."
# What an earlier run left in RAM goes, but never through a mount: a bind of stock's data partition
# left under $T (a run killed hard) would take its files with it.
for m in $(awk -v t="$T/" 'index($2, t) == 1 { print $2 }' /proc/mounts | sort -r); do umount "$m" 2>/dev/null; done
if grep -q " $T/" /proc/mounts; then
	printf '\nSetup stopped: Something from an earlier run is still mounted (%s). Restart the device and run setup again.\n' "$T" >&2
	exit 1
fi
rm -rf "$T"; mkdir -p "$T" || die "Couldn't make setup's working folder in memory."

# Every tool setup uses, before anything else (stock's own: a missing one stops it here, not
# halfway through).
TOOLS="awk sed tr cut sort grep head dd tee mkfifo md5sum sha256sum zstd parted partprobe blkid flock
	mkfs.vfat udevadm systemctl wpa_passphrase mount umount df du sync curl cat ls wc sleep cp mv rm mkdir
	chmod date id dirname readlink od"
miss=""
for c in $TOOLS; do
	command -v $c >/dev/null 2>&1 || miss="$miss $c"
done
[ -z "$miss" ] || die "The stock OS is missing tools setup needs:$miss."
if [ -n "$SCREEN" ]; then
	printf '%s\n' "tools: $(echo $TOOLS)"
	ok "[x] Tools: all $(set -- $TOOLS; echo $#) found"
else
	say "checking tools..."
	say $TOOLS
fi

# This release, and the stock build it runs on: its BUILD_ID, then the files BasedOS boots in place
# (stock's kernel and DTBs) and, inside stock's SYSTEM, each file BasedOS links to, against
# release.info's SHA-256. Not SYSTEM as a whole: GKD's IUX factory image repacks it around its own
# frontend, with every file BasedOS uses unchanged.
release_file release.info
INFO=$HERE/release.info
VERSION=$(sed -n 's/^VERSION=//p' "$INFO") BUILD=$(sed -n 's/^BUILD=//p' "$INFO")
STOCK_BUILD=$(sed -n 's/^STOCK_BUILD=//p' "$INFO" | tr -d '\r') STOCK_ID=$(sed -n 's/^STOCK_BUILD_ID=//p' "$INFO")
[ -n "$VERSION" ] && [ -n "$STOCK_ID" ] && grep -q '^P1 ' "$INFO" && grep -q '^SYS ' "$INFO" ||
	die "The release's information file is incomplete."
# version_newer and release_name are basedos-update's own (keep them the same): what's an update
# there is one here.
version_newer() {
	_a=${1%%-*} _b=${2%%-*}
	while [ -n "$_a$_b" ]; do
		_x=${_a%%.*} _y=${_b%%.*}
		case "$_a" in *.*) _a=${_a#*.} ;; *) _a="" ;; esac
		case "$_b" in *.*) _b=${_b#*.} ;; *) _b="" ;; esac
		case "$_x" in ''|*[!0-9]*) _x=0 ;; esac
		case "$_y" in ''|*[!0-9]*) _y=0 ;; esac
		[ "$_x" -gt "$_y" ] && return 0
		[ "$_x" -lt "$_y" ] && return 1
	done
	case "$1" in *-*) ;; *) case "$2" in *-*) return 0 ;; *) return 1 ;; esac ;; esac
	case "$2" in *-*) ;; *) return 1 ;; esac
	_a=${1#*-} _b=${2#*-}
	while [ -n "$_a$_b" ]; do
		_x=${_a%%.*} _y=${_b%%.*}
		case "$_a" in *.*) _a=${_a#*.} ;; *) _a="" ;; esac
		case "$_b" in *.*) _b=${_b#*.} ;; *) _b="" ;; esac
		[ -z "$_x" ] && return 1
		[ -z "$_y" ] && return 0
		[ "$_x" = "$_y" ] && continue
		case "$_x$_y" in
		*[!0-9]*) [ "$(printf '%s\n%s\n' "$_x" "$_y" | sort | tail -1)" = "$_x" ]; return ;;
		*) [ "$_x" -gt "$_y" ]; return ;;
		esac
	done
	return 1
}
release_name() {
	_r=${1#v}
	[ "$_r" != "$1" ] || return 0
	case "$_r" in ''|*-*-*|*dirty*) return 0 ;; esac
	case "${_r%%-*}" in ''|*[!0-9.]*) return 0 ;; esac
	case "$_r" in *-*) case "${_r#*-}" in ''|*[!a-z0-9.]*) return 0 ;; esac ;; esac
	echo "$_r"
}
# shown <version> <build>: the version as people know it: a release by its name (0.1.0-pre.1), a
# development build by its version.
shown() { _s=$(release_name "$2"); echo "${_s:-$1}"; }
NAME=$(shown "$VERSION" "$BUILD")
HAVE_ID=$(sed -n 's/^BUILD_ID="\{0,1\}\([0-9a-f]*\)"\{0,1\}$/\1/p' /etc/os-release)
[ "$HAVE_ID" = "$STOCK_ID" ] ||
	die "This stock OS version isn't supported by this BasedOS release, which is made for $STOCK_BUILD."
# One line each, ticked as it checks out; the one being read shows how far it has got.
if [ -n "$SCREEN" ]; then say "Stock OS files:"
else say "checking stock's files..."; fi
grep '^P1 ' "$INFO" > "$T/p1"
while read -r _k _sha _f; do
	[ -f "$STOCK_P1/$_f" ] || die "The stock OS is missing $_f."
	[ -n "$SCREEN" ] && say "[ ] $_f"
	# How far it has got only for a big file (a small one is done before it'd show).
	_size=$(size_of "$STOCK_P1/$_f")
	if [ -n "$SCREEN" ] && [ "$_size" -ge 4194304 ]; then
		sha256sum < "$STOCK_P1/$_f" > "$T/sum" 2>/dev/null & _p=$!
		progress $_p "$_size" "[ ] $_f" fd_pos $_p 0
		wait $_p
	else
		sha256sum < "$STOCK_P1/$_f" > "$T/sum" 2>/dev/null
	fi
	[ "$(cut -c1-64 "$T/sum")" = "$_sha" ] || die "The stock OS's $_f isn't the file this BasedOS release expects."
	if [ -n "$SCREEN" ]; then ui_last "[x] $_f"; fi
done < "$T/p1"
rm -f "$T/p1" "$T/sum"
[ -n "$SCREEN" ] && say "[ ] SYSTEM"
[ -f "$STOCK_P1/SYSTEM" ] || die "The stock OS is missing SYSTEM."
mkdir -p "$T/mnt/system"
mount -t squashfs -o ro,loop "$STOCK_P1/SYSTEM" "$T/mnt/system" 2>/dev/null || die "The stock OS's SYSTEM won't mount."
awk '$1 == "SYS" { print $2 "  " $3 }' "$INFO" > "$T/sys.sha256"
(cd "$T/mnt/system" && sha256sum -c "$T/sys.sha256") > "$T/sys.out" 2>&1; _rc=$?
umount "$T/mnt/system"
if [ $_rc -ne 0 ]; then
	printf 'SYSTEM: %s\n' "$(grep -v ': OK$' "$T/sys.out" | head -1)" >&2
	die "The stock OS's SYSTEM isn't the build this BasedOS release expects."
fi
[ -n "$SCREEN" ] && ui_last "[x] SYSTEM"
rm -f "$T/sys.sha256" "$T/sys.out"
printf '%s\n' "stock OS version supported by this BasedOS release"

# Power: 30 %, or the charger in.
PCT="" CHG=""
for _p in /sys/class/power_supply/*; do
	case "$(cat $_p/type 2>/dev/null)" in
	Battery)
		PCT=$(cat $_p/capacity 2>/dev/null)
		case "$(cat $_p/status 2>/dev/null)" in Charging|Full) CHG=1 ;; esac ;;
	*) [ "$(cat $_p/online 2>/dev/null)" = 1 ] && CHG=1 ;;
	esac
done

# The recovery card's size: the backup, about what's in use on the eMMC's filesystems, compressed,
# with room to spare (the real size is known only once it's made; a card that fills up stops it
# cleanly), and the recovery files.
BK_MIB=$(( $(mib_up $(( $(kib_used $STOCK_P1) + $(kib_used /storage) ))) + 1024 ))
REC_MIB=$(( BK_MIB + 512 ))

[ -z "$SCREEN" ] && {
say ""
say "${C_B}BasedOS $NAME setup for the GKD 350H Ultra${C_0}"
}
[ -n "$CHG" ] || [ -z "$PCT" ] || [ "$PCT" -ge 30 ] || die "The battery is at $PCT%. Charge it or plug in the charger, then run setup again."

# What's on the built-in storage now:
#   installed  BasedOS's boot script is the active one, or BasedOS is disabled (its own saved, for
#              Enable BasedOS: DISABLED).
#   partial    a BasedOS folder with neither: an install that didn't finish (interrupted before it
#              switched the boot script).
#   leftovers  no folder, but BasedOS's data or Ports entries (an uninstall that didn't finish).
#   (BasedOS's boot script with no BasedOS folder counts as installed, and Repair or Uninstall
#   fixes it, as long as stock's own boot script is still kept beside it.)
# scr_sums <file>: 0 if the U-Boot script image's two checksums, of its header and its content, are
# right: U-Boot refuses it otherwise. gzip puts the same CRC32 at the end of what it packs, last
# byte first.
crc() { gzip -c | tail -c 8 | od -An -tx1 | awk '{print $4 $3 $2 $1; exit}'; }
scr_sums() {
	[ "$(dd if="$1" bs=4 skip=6 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "$(dd if="$1" bs=64 skip=1 2>/dev/null | crc)" ] &&
	[ "$(dd if="$1" bs=4 skip=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" = \
		"$({ dd if="$1" bs=4 count=1; printf '\0\0\0\0'; dd if="$1" bs=8 skip=1 count=7; } 2>/dev/null | crc)" ]
}
# scr_ok <file>: a whole U-Boot script image: its magic, the type "script", and the size its header
# gives (as basedos-boot checks them).
scr_ok() {
	[ -s "$1" ] || return 1
	[ "$(dd if="$1" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 27051956 ] || return 1
	[ "$(dd if="$1" bs=1 skip=30 count=1 2>/dev/null | od -An -tu1 | tr -d ' \n')" = 6 ] || return 1
	_len=$(dd if="$1" bs=1 skip=12 count=4 2>/dev/null | od -An -tu1 | awk '{print (($1*256+$2)*256+$3)*256+$4}')
	[ "$(wc -c < "$1" | tr -d ' ')" = "$((_len + 64))" ] && scr_sums "$1"
}
is_basedos_scr() { dd if="$1" bs=64 skip=1 2>/dev/null | grep -q "rdinit=/basedos/init"; }
B=$STOCK_P1/basedos
# Stock's own boot script, kept beside its place while BasedOS's is there: stock's file under
# another name, outside BasedOS's folder, so removing that folder never takes it. (Installs before
# 2026-11-21 kept it in BasedOS's folder: OLD_SS, moved by Repair.)
SS=$STOCK_P1/boot.scr.stock OLD_SS=$B/boot.scr.stock
BD=/storage/basedos-data
# Stock's Ports: games-internal/roms/ports, or p2's own roms/ports when stock's automount bound
# nothing on /storage/roms (its setting "external" with a spruce card in: overlay's basedos-boot,
# Stock's Ports). Both get BasedOS's menu; never the card. p2's own is reached through a plain bind of
# /storage, which shows p2 without what's mounted over /storage/roms. It's made private: /storage is
# a shared mount, so a card stock mounts meanwhile (remount_card) would show up under the bind too,
# and cleanup unmounting it there would unmount stock's own.
PORTS=/storage/games-internal/roms/ports
P2RAW=$T/mnt/p2
mkdir -p $P2RAW && mount --bind /storage $P2RAW && mount --make-private $P2RAW ||
	die "Couldn't read the stock OS's data partition."
OWN_PORTS=$P2RAW/roms/ports
# Every place BasedOS has put its Ports entries, and their names: its menu, and the entries before it.
PORTS_DIRS="$PORTS $OWN_PORTS /storage/.config/modules"
PORTS_NAMES="BasedOS Manager.sh|BasedOS.sh|Enable BasedOS.sh|Disable BasedOS.sh|Uninstall BasedOS.sh|Return to BasedOS.sh"
any_entry() {
	for _d in $PORTS_DIRS; do
		_IFS=$IFS; IFS='|'
		for _n in $PORTS_NAMES; do [ -f "$_d/$_n" ] && { IFS=$_IFS; return 0; }; done
		IFS=$_IFS
	done
	return 1
}
# The kept copy of stock's boot script (where an older install kept it if it isn't beside its
# place), and whether it's a whole script and not BasedOS's.
saved_stock() { if [ -f $SS ] || [ ! -f $OLD_SS ]; then echo $SS; else echo $OLD_SS; fi; }
stock_saved_ok() { scr_ok "$(saved_stock)" && ! is_basedos_scr "$(saved_stock)"; }
STATE=none DISABLED="" NOFOLDER=""
if is_basedos_scr $STOCK_P1/boot.scr; then
	STATE=installed
	if [ ! -d "$B" ]; then
		NOFOLDER=1
		stock_saved_ok || STATE=broken
	fi
elif [ -f "$B/boot.scr.basedos" ]; then
	STATE=installed DISABLED=1
elif [ -d "$B" ]; then
	STATE=partial
elif [ -d "$BD" ] || [ -f $SS ] || any_entry; then
	STATE=leftovers
fi
INSTALLED=""; [ $STATE = installed ] && INSTALLED=1
# The installed BasedOS's version, from its system layer (nothing when that's gone or won't open),
# and what putting this release over it is: an update, going back to an older version (back), or a
# repair (the same version, or it can't be told).
OLD_NAME="" OVER=repair
if [ $STATE = installed ] && [ -f "$B/rootfs.squashfs" ]; then
	mkdir -p "$T/mnt/now"
	if mount -t squashfs -o ro,loop "$B/rootfs.squashfs" "$T/mnt/now" 2>/dev/null; then
		_ov=$(sed -n 's/^BASEDOS_VERSION=//p' "$T/mnt/now/etc/basedos-release" 2>/dev/null)
		_ob=$(sed -n 's/^BASEDOS_BUILD=//p' "$T/mnt/now/etc/basedos-release" 2>/dev/null)
		umount "$T/mnt/now"
		if [ -n "$_ov" ]; then
			OLD_NAME=$(shown "$_ov" "$_ob")
			# Two releases by their names (previews of one version included), else by version.
			if [ -n "$(release_name "$BUILD")" ] && [ -n "$(release_name "$_ob")" ]; then _nv=$NAME _ov=$OLD_NAME
			else _nv=$VERSION; fi
			if version_newer "$_nv" "$_ov"; then OVER=update
			elif version_newer "$_ov" "$_nv"; then OVER=back; fi
		fi
	fi
fi
[ $STATE = broken ] &&
	die "BasedOS's files are gone and the stock OS's boot script wasn't kept, so setup can't repair or remove it. Use a recovery card to restore the eMMC."
case $STATE in
installed)
	if [ -n "$DISABLED" ]; then NOW="BasedOS${OLD_NAME:+ $OLD_NAME} is installed but disabled. The stock OS will boot until it is enabled."
	elif [ -n "$NOFOLDER" ]; then NOW="BasedOS is partly missing. Repair puts it back."
	else NOW="BasedOS${OLD_NAME:+ $OLD_NAME} is installed."; fi ;;
partial) NOW="An earlier install didn't finish (the stock OS still starts). Repair finishes it; Uninstall removes it." ;;
leftovers) NOW="BasedOS isn't installed, but some of its files are left. Uninstall removes them." ;;
none) NOW="BasedOS isn't installed." ;;
esac
# The choices for what's there: "<target>|<label>|<the screen's shorter label>" lines. Disable and
# Enable are the installed BasedOS's own (BasedOS Manager in stock's Ports).
UNINST=""
case $STATE in
none) CHOICES="install|Install BasedOS on the eMMC|Install BasedOS on the eMMC" ;;
leftovers) CHOICES="install|Install BasedOS on the eMMC|Install BasedOS on the eMMC"
	UNINST="uninstall|Uninstall BasedOS|Uninstall BasedOS" ;;
partial) CHOICES="install|Repair BasedOS|Repair BasedOS"
	UNINST="uninstall|Uninstall BasedOS|Uninstall BasedOS" ;;
installed) case $OVER in
	update) _l="Update to BasedOS $NAME" ;;
	back) _l="Go back to BasedOS $NAME" ;;
	*) _l="Repair BasedOS" ;;
	esac
	CHOICES="repair|$_l|$_l"
	UNINST="uninstall|Uninstall BasedOS|Uninstall BasedOS"
	;;
esac
CHOICES="$CHOICES
recovery|Make a recovery card|Make a recovery card${UNINST:+
$UNINST}"
# The menu, then what the choice needs, then the confirmation. Anything short of confirming
# (B, a wrong button or a mistyped word) comes back here; B on the menu itself goes back to the
# stock OS. Nothing is written until the loop is left.
while :; do
	if [ -n "$SCREEN" ]; then
		if [ -n "$CHG" ]; then _pw="charger in"; else _pw="${PCT:-?}% battery"; fi
		_old_ifs=$IFS; IFS='
'
		# shellcheck disable=SC2046
		pick "BasedOS $NAME setup" "Stock OS:${TAB}$(echo "$STOCK_BUILD" | sed 's/^rocknix-//')" "Power:${TAB}$_pw" "" "$NOW" "" \
			- $(echo "$CHOICES" | cut -d'|' -f3) || { IFS=$_old_ifs; quit; }
		IFS=$_old_ifs
		_a=$PICKED
	else
		[ $STATE = none ] || { say ""; say "$NOW"; }
		say ""
		say "${C_B}What do you want to do?${C_0}"
		_n=0
		echo "$CHOICES" | while IFS='|' read -r _t _l _s; do _n=$((_n + 1)); say "  $_n) $_l"; done
		_max=$(echo "$CHOICES" | wc -l)
		ask "Choose 1 to $_max:" _a
		case "$_a" in ''|*[!0-9]*) _a=0 ;; esac
		[ "$_a" -ge 1 ] && [ "$_a" -le "$_max" ] || { warn "Choose a number from 1 to $_max."; continue; }
	fi
	TARGET=$(echo "$CHOICES" | sed -n "${_a}p" | cut -d'|' -f1)
	# What the choice is called: finishing an unfinished install is the menu's Repair; a repair with
	# another version installed is an update, or going back.
	VERB=$TARGET; [ "$TARGET" = install ] && [ $STATE = partial ] && VERB=repair
	[ "$TARGET" = repair ] && VERB=$OVER
	# Uninstalling an enabled BasedOS puts stock's saved boot script back: it must be whole.
	if [ "$TARGET" = uninstall ] && is_basedos_scr $STOCK_P1/boot.scr && ! stock_saved_ok; then
		die "The saved copy of the stock OS's boot script is missing or damaged, so it can't be put back. Use a recovery card to restore the eMMC."
	fi

	# A recovery card first is offered before an install only. Repair and Uninstall don't ask (the
	# menu's own "Make a recovery card" is there for that).
	REC=no
	_does="BasedOS installs to built-in storage. It is recommended to make a recovery card first."
	if [ "$TARGET" = recovery ]; then
		REC=yes
	elif [ "$VERB" = install ] && [ -n "$SCREEN" ]; then
		pick "Make a recovery card first?" "$_does" "" - "Yes (recommended)" "No" || continue
		[ "$PICKED" = 1 ] && REC=yes
	elif [ "$VERB" = install ]; then
		say "$_does"
		yes_no "Make a recovery card first?" y && REC=yes
	fi

	# card_info: CARD's size (SIZE_MIB, SIZE_GB), its partitions (CARD_PARTS), CARD_DESC (both, for
	# the screen) and the problem with it if it won't do. The setup card is named as such (SETUP_CID:
	# its card ID).
	card_info() {
		SIZE_MIB=$(( $(cat /sys/block/$CARD/size) / 2048 ))
		SIZE_GB=$(( $(cat /sys/block/$CARD/size) * 512 / 1000000000 ))
		_n=$(ls -d /sys/block/$CARD/${CARD}p* 2>/dev/null | wc -l)
		_l=$(blkid -s LABEL -o value /dev/${CARD}p* 2>/dev/null | tr '\n' ',' | sed 's/,$//; s/,/, /g')
		if [ "$_n" -eq 0 ]; then CARD_PARTS="none"
		elif [ -n "$_l" ]; then CARD_PARTS=$_l
		else CARD_PARTS="$_n, unnamed"; fi
		_which=""
		[ -n "${SETUP_CID:-}" ] && [ "$(cat /sys/block/$CARD/device/cid 2>/dev/null)" = "$SETUP_CID" ] && _which=" (the setup card)"
		CARD_DESC="SD Card Inserted: ${SIZE_GB}GB$_which
Existing partitions found: $CARD_PARTS"
		problem=""
		[ "$(cat /sys/block/$CARD/device/type 2>/dev/null)" != SD ] && problem="it isn't an SD card"
		[ -z "$problem" ] && [ "$SIZE_MIB" -lt "$REC_MIB" ] && problem="it's too small"
	}

	# The card, if there's to be one. It's erased first.
	CARD=""
	if [ "$REC" = yes ] && [ -n "$SCREEN" ]; then
		# The slot as it is, every second, until A takes a card that will do. The setup card itself
		# will do: what setup needs is in memory.
		REC_GB=$(card_gb $REC_MIB)
		# The setup card released first, so it comes out clean: synced and unmounted (stock's
		# automount has it read-write), or read-only if something still has it open. Only when setup
		# runs from memory (its Ports file copied it there), never from the card itself. If something
		# is still writing to it, it's tried again every second, and the screen says so until then.
		_sd="" _busy=""
		case $HERE in /tmp/*) _sd=$(disk_of $SDC) ;; esac
		[ -n "$_sd" ] && SETUP_CID=$(cat /sys/block/$_sd/device/cid 2>/dev/null)
		release_setup() {
			CARD_RELEASED=1
			sync
			for m in $(awk -v d="/dev/$_sd" 'index($1, d) == 1 { print $2 }' /proc/mounts | sort -r); do
				umount "$m" 2>/dev/null || mount -o remount,ro "$m" 2>/dev/null
			done
			# Still written to (neither worked): not safe to take out while stock runs.
			_busy=""
			awk -v d="/dev/$_sd" 'index($1, d) == 1 && $4 ~ /^rw/ { f = 1 } END { exit !f }' /proc/mounts && _busy=1
		}
		[ -n "$_sd" ] && release_setup
		listen
		while :; do
			[ -n "$_busy" ] && [ "$(disk_of $SDC)" = "$_sd" ] && release_setup
			if [ -n "$_busy" ]; then
				_free="The setup card is still in use. Leave it in, or use it as the recovery card."
			else
				_free="Insert the SD card to write recovery files to. Continuing with the setup card inserted will convert it to a recovery card."
			fi
			CARD=$(disk_of $SDC)
			if [ -z "$CARD" ]; then _c="No SD card inserted." _st="B: back"
			else
				card_info
				if [ -n "$problem" ]; then
					_c="$CARD_DESC
!This card can't be used: $problem."
					_st="B: back"
				else _c=$CARD_DESC _st="A: use this card    B: back"; fi
			fi
			screen "$_st" "!Recovery card" "The recovery card needs an SD card of $REC_GB GB or bigger. Everything on it is erased." \
				"" "$_free" "" "$_c"
			case "$(key 1)" in
			"$UI_A") [ -n "$CARD" ] && [ -z "$problem" ] && break ;;
			"$UI_B") unlisten; remount_card; continue 2 ;;
			esac
		done
		unlisten
	elif [ "$REC" = yes ]; then
		REC_GB=$(card_gb $REC_MIB)
		say ""
		say "The recovery card needs an SD card of $REC_GB GB or bigger. ${C_B}Everything on it is erased.${C_0}"
		while :; do
			CARD=$(disk_of $SDC)
			if [ -z "$CARD" ]; then
				say "Insert the card. ${C_DIM}(waiting for a card; Ctrl-C to stop)${C_0}"
				while [ -z "$(disk_of $SDC)" ]; do sleep 1; done
				sleep 2
				CARD=$(disk_of $SDC)
			fi
			card_info
			say ""
			say "SD Card Inserted: ${SIZE_GB}GB"
			say "Existing partitions found: $CARD_PARTS"
			[ -z "$problem" ] && break
			if [ "$problem" = "it's too small" ]; then warn "This card can't be used: $problem (it needs $REC_GB GB or bigger)."
			else warn "This card can't be used: $problem."; fi
			say "Take it out and insert another (Ctrl-C to stop)."
			while [ -n "$(disk_of $SDC)" ]; do sleep 1; done
		done
	fi

	# The summary and the confirmations.
	step "Confirm"
	say ""
	# sum: a line of the summary, said, and kept for the screen's confirm (SUM, a line each; "!" first
	# for a warning). then_: what happens to the eMMC, after the recovery card if there is one.
	SUM=""
	sum() { say "$1"; SUM="$SUM$1
"; }
	sum_warn() { warn "$1"; SUM="$SUM!$1
"; }
	then_() { if [ "$REC" = yes ]; then sum "Next, $1"; else sum "$(printf '%s' "$1" | cut -c1 | tr a-z A-Z)$(printf '%s' "$1" | cut -c2-)"; fi; }
	if [ "$REC" = yes ]; then
		sum "The SD card will be erased and a backup of the eMMC written to the card."
		[ -n "$INSTALLED" ] && sum "BasedOS is on the eMMC now, so the card would restore it with BasedOS."
		[ "$TARGET" != recovery ] && sum ""
	fi
	case $TARGET in
	install)
		if [ $STATE = partial ]; then then_ "the unfinished install will be replaced with BasedOS $NAME. This modifies the device's built-in storage."
		else then_ "BasedOS will be installed to the eMMC. This modifies the device's built-in storage."; fi
		[ $STATE = leftovers ] && sum "BasedOS's settings left from before are kept." ;;
	repair)
		case $OVER in
		update) then_ "BasedOS $OLD_NAME will be updated to $NAME, keeping its settings. This modifies the device's built-in storage." ;;
		back) then_ "BasedOS $OLD_NAME will be replaced with the older $NAME, keeping its settings. This modifies the device's built-in storage." ;;
		*) then_ "BasedOS $NAME will be put back on the eMMC, keeping its settings. This modifies the device's built-in storage." ;;
		esac
		[ -n "$DISABLED" ] && sum "It stays disabled. To turn it on, use Ports > BasedOS Manager > Enable BasedOS in the stock OS."
		if [ -z "$DISABLED" ] && ! stock_saved_ok; then
			sum_warn "The saved copy of the stock OS's boot script is missing or damaged. Setup can't fix that, so Disable and Uninstall won't work afterwards. A recovery card can restore the eMMC."
		fi ;;
	uninstall)
		if [ $STATE = installed ]; then then_ "BasedOS will be removed from the eMMC, and the stock OS's boot script put back. This modifies the device's built-in storage."
		else then_ "what's left of BasedOS will be removed from the eMMC. This modifies the device's built-in storage."; fi ;;
	esac
	say ""
	if [ -n "$SCREEN" ]; then
		# The same summary and risk lines as the terminal, a line each (empty ones kept: a gap).
		[ "$TARGET" != recovery ] && SUM="$SUM
If something goes wrong, the device may not start until it's restored from a backup.
BasedOS is not responsible for any issues that arise.
"
		confirm_sum() {
			_sum=$(printf '%s' "$SUM")   # without the last line's newline: no extra gap
			set --
			while IFS= read -r _l; do set -- "$@" "$_l"; done <<EOF
$_sum
EOF
			confirm "Confirm" "$@"
		}
		if ! confirm_sum; then
			message "A: back to the menu" "!Not confirmed" "Nothing was changed."
			continue
		fi
	fi
	# ERASE only when the card is all there is to confirm; before Install, Repair or Uninstall, the
	# summary says the card is erased and their own word confirms it.
	if [ -n "$CARD" ] && [ -z "$SCREEN" ] && [ "$TARGET" = recovery ]; then
		confirm_word ERASE "erase this $SIZE_GB GB card" || continue
	fi
	if [ "$TARGET" != recovery ] && [ -z "$SCREEN" ]; then
		say "If something goes wrong, the device may not start until it's restored from a backup."
		say "BasedOS is not responsible for any issues that arise."
		say ""
		_w=$(echo "$VERB" | tr a-z A-Z)
		confirm_word "$_w" "confirm that you understand this and know the risks" || continue
	fi
	break
done

# ---------------------------------------------------------------------------------------------
# Phase 2: no more questions.
PHASE2=1
if [ -n "$SCREEN" ]; then UI_STATUS="Don't power off or take the card out."
else say ""; say "Don't power off until setup says it's done."; fi

# The rest of the release, now (Uninstall alone needs none of it).
if [ "$HERE" = "$DL" ]; then _get=Downloading _got="Download checked."; else _get=Checking _got="Files checked."; fi
[ "$REC" = yes ] || [ "$TARGET" = install ] || [ "$TARGET" = repair ] && step "$_get BasedOS $NAME"
if [ "$REC" = yes ]; then
	for f in recovery-initrd.uimg recovery.scr rk3576_usb_loader_ddr1.13_usbplug1.04.bin LICENSE.rkbin.txt; do release_file $f; done
fi
if [ "$TARGET" = install ] || [ "$TARGET" = repair ]; then
	for f in rootfs.squashfs initrd.uimg boot.scr; do release_file $f; done
	mkdir -p "$T/mnt/rootfs"
	mount -t squashfs -o ro,loop "$HERE/rootfs.squashfs" "$T/mnt/rootfs" || die "BasedOS's system file won't open, so it may be damaged."
	[ "$(cat "$T/mnt/rootfs/usr/share/basedos/needs-stock" 2>/dev/null)" = "$STOCK_ID" ] ||
		die "This BasedOS release isn't made for this stock OS version."
	umount "$T/mnt/rootfs"
fi
[ "$REC" = yes ] || [ "$TARGET" = install ] || [ "$TARGET" = repair ] && say "$_got"

# What to do after Install or Repair, recovery card or not. The setup card's screen without a
# recovery card offers "Restart now" itself, so it says that instead.
BOOT_NEXT="Power off the stock OS and remove the recovery SD card, if applicable.

Power on again to boot BasedOS."
if [ -n "$SCREEN" ] && [ "$REC" = yes ]; then
	BOOT_NEXT="Press A to power off, then remove the recovery SD card.

Power on again to boot BasedOS."
elif [ -n "$SCREEN" ]; then
	BOOT_NEXT="Restart to boot BasedOS."
fi

# put <src> <dst>: written as <dst>.new, synced, re-read (not from the page cache) and compared,
# then renamed, the old file held open until the new name is on the eMMC (basedos-boot's swap_in says
# why; dd, as stock has no fsync command).
swap_in() { mv "$1" "$2" && sync && dd if=/dev/null of="$2" conv=notrunc,fsync 2>/dev/null; }
put() {
	cp "$1" "$2.new" && sync && echo 3 > /proc/sys/vm/drop_caches &&
		[ "$(md5sum < "$1")" = "$(md5sum < "$2.new")" ] &&
		if [ -f "$2" ]; then swap_in "$2.new" "$2" 9< "$2"; else swap_in "$2.new" "$2"; fi && sync ||
		{ rm -f "$2.new"; die "Couldn't write ${2##*/}."; }
}

# Stock's frontend stops while this runs (the backup reads a quiet eMMC; nothing competes), and
# stock's automounter is held off the card while it's rebuilt.
if systemctl is-active -q essway 2>/dev/null; then systemctl stop essway; ES_STOPPED=1; fi
if [ -n "$CARD" ]; then
	udevadm control --stop-exec-queue && UDEV_HELD=1
	for m in $(awk -v d="/dev/$CARD" 'index($1, d) == 1 { print $2 }' /proc/mounts | sort -r); do
		umount "$m" || die "Couldn't unmount the SD card."
	done
	D=/dev/$CARD
fi

# The eMMC's main area as four regions back to back, the whole of it: the partition table (sectors
# 0..63), the bootloader (64 up to p1), p1 and p2 (to the end). R_<n>_START and R_<n>_SECTORS for
# n = 0..3; setup stops if the layout isn't that (stock's is), so a backup is always the whole
# main area. p1 and p2 start on a 4 MiB boundary (the reads and the recovery card's writes are in
# 4 MiB blocks).
regions() {
	_t=$(parted -s /dev/$EMMC unit s print 2>/dev/null)
	_p1s=$(echo "$_t" | awk '$1 == 1 { sub(/s$/, "", $2); print $2 }')
	_p1e=$(echo "$_t" | awk '$1 == 1 { sub(/s$/, "", $3); print $3 }')
	_p2s=$(echo "$_t" | awk '$1 == 2 { sub(/s$/, "", $2); print $2 }')
	_p2e=$(echo "$_t" | awk '$1 == 2 { sub(/s$/, "", $3); print $3 }')
	_end=$(( $(cat /sys/block/$EMMC/size) - 1 ))
	[ -n "$_p1s" ] && [ -n "$_p2e" ] && [ "$(echo "$_t" | awk '$1 ~ /^[0-9]+$/' | wc -l)" -eq 2 ] ||
		die "The eMMC doesn't have the stock OS's two partitions."
	[ "$_p2s" -eq $((_p1e + 1)) ] && [ "$_p2e" -eq "$_end" ] && [ "$_p1s" -gt 64 ] &&
		[ $((_p1s % 8192)) -eq 0 ] && [ $((_p2s % 8192)) -eq 0 ] ||
		die "The eMMC's partitions aren't laid out like the stock OS's."
	R_0_START=0 R_0_SECTORS=64
	R_1_START=64 R_1_SECTORS=$((_p1s - 64))
	R_2_START=$_p1s R_2_SECTORS=$((_p1e - _p1s + 1))
	R_3_START=$_p2s R_3_SECTORS=$((_p2e - _p2s + 1))
}

# backup_emmc <drive>: a full backup of the built-in storage's main area in <drive>/backup/, by
# region, images only:
#   <name>.0-partition-table.img        sectors 0..63, raw (32 KB)
#   <name>.1-bootloader.img             sectors 64 up to p1, raw (16 MB): what maskrom writes back
#                                       at 0x40 if the bootloader is ever lost
#   <name>.2-p1.img.zst.001, ...        p1, then p2, zstd in pieces of 2000 MiB of the eMMC, each
#   <name>.3-p2.img.zst.001, ...        piece its own stream (zstd decompresses them back to back)
# Laid end to end in name order (the .zst ones decompressed), they're the whole main area, byte for
# byte. Each region's MD5 is taken while it's read, and the backup is read back and checked against
# them. Sets BK_NAME and BK_MD5_0..3.
backup_emmc() {
	step "Backing up the eMMC"
	regions
	BK_DIR=$1/backup
	BK_NAME=GKD350HUltra-eMMC-$(date +%Y%m%d-%H%M)
	mkdir -p "$BK_DIR" || die "Couldn't write to the SD card."
	sync
	w0=$(awk '{ print $5 }' /sys/block/$EMMC/${EMMC}p2/stat)
	dd if=/dev/$EMMC of="$BK_DIR/$BK_NAME.0-partition-table.img" bs=512 count=$R_0_SECTORS 2>/dev/null ||
		die "Couldn't read the eMMC's partition table."
	dd if=/dev/$EMMC of="$BK_DIR/$BK_NAME.1-bootloader.img" bs=512 skip=$R_1_START count=$R_1_SECTORS 2>/dev/null ||
		die "Couldn't read the eMMC's bootloader."
	BK_MD5_0=$(md5sum < "$BK_DIR/$BK_NAME.0-partition-table.img" | cut -c1-32)
	BK_MD5_1=$(md5sum < "$BK_DIR/$BK_NAME.1-bootloader.img" | cut -c1-32)
	for r in 2 3; do
		eval "_start=\$R_${r}_START _sect=\$R_${r}_SECTORS"
		# _part names the piece files (the recovery card's restore and the check below read them by
		# it); _label is only what the screen and terminal say.
		_part=p$((r - 1)) _label="partition $((r - 1))"
		_bytes=$((_sect * 512)) _piece=$((500 * 4194304))   # 2000 MiB of the eMMC a piece
		_np=$(( (_bytes + _piece - 1) / _piece ))
		rm -f "$T/fifo"; mkfifo "$T/fifo"
		md5sum < "$T/fifo" | cut -c1-32 > "$T/read.md5" & _m=$!
		exec 3> "$T/fifo"
		_i=0
		while [ $_i -lt $_np ]; do
			_left=$((_bytes - _i * _piece)); [ $_left -gt $_piece ] && _left=$_piece
			_what="Backing up $_label (part $((_i + 1)) of $_np)"
			say "$_what..."
			_r0=$(disk_read $EMMC)
			dd if=/dev/$EMMC bs=4M skip=$((_start / 8192 + _i * 500)) count=500 2>/dev/null | head -c $_left | tee /dev/fd/3 |
				zstd -3 -T0 -q -c > "$BK_DIR/$BK_NAME.$r-$_part.img.zst.$(printf '%03d' $((_i + 1)))" & _p=$!
			progress $_p $_left "$_what:" read_since $EMMC $_r0
			wait $_p || { exec 3>&-; die "The backup didn't finish. Is the SD card full?"; }
			[ -n "$SCREEN" ] && ui_last "$_what: done"
			_i=$((_i + 1))
		done
		exec 3>&-
		wait $_m
		eval "BK_MD5_$r=\$(cat \"\$T/read.md5\")"
		rm -f "$T/fifo" "$T/read.md5"
	done
	w1=$(awk '{ print $5 }' /sys/block/$EMMC/${EMMC}p2/stat)
	sync
	echo 3 > /proc/sys/vm/drop_caches
	# The read-back: each region whole (its size in bytes) and as it was read (its MD5). The size
	# matters as much as the MD5: a read error from the eMMC ends that piece's read early without
	# stopping the pipeline, and the MD5 taken while reading is then of the short stream too.
	say "Checking the backup..."
	region_ok() {  # region_ok <n> <file or piece prefix> <raw|zst>
		eval "_want_md5=\$BK_MD5_$1 _want_bytes=\$((R_$1_SECTORS * 512))"
		[ ${#_want_md5} -eq 32 ] || return 1
		rm -f "$T/count"; mkfifo "$T/count"
		wc -c < "$T/count" > "$T/count.out" & _c=$!
		if [ "$3" = raw ]; then _got=$(tee "$T/count" < "$2" | md5sum | cut -c1-32)
		else
			# Read back from the card (the caches were dropped), so the card's read count is how
			# far it has got.
			_r0=$(disk_read $CARD)
			cat "$2".* | zstd -dc -q | tee "$T/count" | md5sum | cut -c1-32 > "$T/got" & _p=$!
			progress $_p "$(size_of "$2".*)" "Checking the backup of partition $(($1 - 1)):" read_since $CARD $_r0
			wait $_p
			_got=$(cat "$T/got"); rm -f "$T/got"
		fi
		wait $_c
		[ "$_got" = "$_want_md5" ] && [ "$(tr -d ' \n' < "$T/count.out")" = "$_want_bytes" ]
	}
	region_ok 0 "$BK_DIR/$BK_NAME.0-partition-table.img" raw &&
		region_ok 1 "$BK_DIR/$BK_NAME.1-bootloader.img" raw &&
		region_ok 2 "$BK_DIR/$BK_NAME.2-p1.img.zst" zst &&
		region_ok 3 "$BK_DIR/$BK_NAME.3-p2.img.zst" zst ||
		die "The backup on the SD card doesn't match the eMMC (a read error on the eMMC or the card)."
	rm -f "$T/count" "$T/count.out"
	[ "$w0" = "$w1" ] || warn "The stock OS wrote some data during the backup. The backup has the eMMC as it was read."
	sync
	say "Backup checked: $(du -sk "$BK_DIR" | awk '{ printf "%.1f", $1 * 1024 / 1e9 }') GB."
}

# The recovery card: MBR, one FAT32 partition (U-Boot reads FAT, not exFAT), bootable.
if [ "$REC" = yes ]; then
	# The card is erased and formatted first (a few seconds, up to about 10), under a heading of
	# its own so the screen isn't left on the download's; "Making the recovery card" comes after
	# the backup, with the rest of the card's files.
	step "Preparing the SD card"
	say "Erasing and formatting the card..."
	# The card held locked (BSD flock on the whole disk) while it's rebuilt: udevd re-reads a
	# disk's partition table on its own whenever a writer closes it (stock's 60-block.rules
	# "watch"), which removes and re-adds the partition under us; it leaves a locked disk alone
	# and holds its events back until the lock goes (systemd's block device locking).
	exec 4< "$D" && flock -x 4 || die "Couldn't lock the SD card."
	CARD_LOCKED=1
	dd if=/dev/zero of="$D" bs=1M count=8 conv=fsync 2>/dev/null
	parted -s "$D" mklabel msdos mkpart primary fat32 1MiB 100% set 1 boot on || die "Couldn't partition the SD card."
	partprobe "$D" 2>/dev/null
	_i=0; while [ ! -b ${D}p1 ] && [ $_i -lt 20 ]; do sleep 0.5; _i=$((_i + 1)); done
	[ -b ${D}p1 ] || die "The SD card's new partition didn't appear."
	mkfs.vfat -F 32 -n RECOVERY ${D}p1 >/dev/null || die "Couldn't format the SD card."
	mkdir -p "$T/mnt/card"
	mount -t vfat ${D}p1 "$T/mnt/card" || die "The SD card's new partition won't mount."
	C=$T/mnt/card
	backup_emmc "$C"
	step "Making the recovery card"
	mkdir -p "$C/recovery"
	# This device's own stock kernel and device trees (the recovery system runs on them).
	for f in Image rk3576-gkd-atom.dtb rk3576-gkd-atom-hdmi.dtb rk3576-gkd-atom-usbdp.dtb; do
		[ -f "$STOCK_P1/$f" ] || die "The stock OS is missing $f."
		put "$STOCK_P1/$f" "$C/recovery/$f"
	done
	put "$HERE/recovery-initrd.uimg" "$C/recovery/initrd.uimg"
	# What the recovery system checks before it restores: the backup's name, each region's start,
	# size and MD5, and the eMMC it's of (its ID and size).
	{
		echo "NAME=$BK_NAME"
		for r in 0 1 2 3; do
			eval "echo R${r}_START=\$R_${r}_START; echo R${r}_SECTORS=\$R_${r}_SECTORS; echo R${r}_MD5=\$BK_MD5_$r"
		done
		echo "EMMC_CID=$(cat /sys/block/$EMMC/device/cid)"
		echo "EMMC_SECTORS=$(cat /sys/block/$EMMC/size)"
		echo "DATE=$(date '+%Y-%m-%d %H:%M')"
		echo "STOCK=$(. /etc/os-release 2>/dev/null; echo "stock ${OS_NAME:-?} ${OS_VERSION:-?} ($(echo "${BUILD_ID:-?}" | cut -c1-7))")$([ -n "$INSTALLED" ] && echo ", with BasedOS")"
	} > "$T/backup.info"
	put "$T/backup.info" "$C/recovery/backup.info"
	# A maskrom restore from a PC, with nothing else needed: Rockchip's USB loader, its licence, and
	# the steps with this device's own sector numbers.
	mkdir -p "$C/maskrom"
	put "$HERE/rk3576_usb_loader_ddr1.13_usbplug1.04.bin" "$C/maskrom/rk3576_usb_loader_ddr1.13_usbplug1.04.bin"
	put "$HERE/LICENSE.rkbin.txt" "$C/maskrom/LICENSE.rkbin.txt"
	hex() { printf '0x%08X' "$1"; }
	cat > "$C/maskrom/MASKROM.txt" <<EOF
Restoring this GKD 350H Ultra from a PC, in maskrom (when the device won't start at all, or this
card can't start because the device's bootloader is gone).

What you need: this card's backup/ folder, this maskrom/ folder, a USB-A to USB-C cable (USB-C to
USB-C may not work), and on the PC either RKDevTool (Windows, from Rockchip) or rkdeveloptool
(Linux or macOS, open source).

1. Power off. Take this card out of the device (read it on the PC).
2. Connect the cable, hold Volume Down and press power. RKDevTool shows "Found One MASKROM Device";
   rkdeveloptool ld lists it.
3. Load the USB loader (into RAM only):
     RKDevTool: Advanced Function, Boot: maskrom/rk3576_usb_loader_ddr1.13_usbplug1.04.bin, Download.
     rkdeveloptool db maskrom/rk3576_usb_loader_ddr1.13_usbplug1.04.bin
4. Write what's needed, each at its sector (RKDevTool: Download Image, untick every row, Loader
   above all; one row per file with its address, Write by Address, Run. rkdeveloptool: wl).

   Only the bootloader lost (the device shows nothing at all, even with this card in):
     $BK_NAME.1-bootloader.img    at $(hex $R_1_START)   (rkdeveloptool wl $R_1_START <file>)

   Everything (as when this backup was made):
     $BK_NAME.0-partition-table.img   at $(hex $R_0_START)
     $BK_NAME.1-bootloader.img        at $(hex $R_1_START)
     p1.img                           at $(hex $R_2_START)   (rkdeveloptool wl $R_2_START <file>)
     p2.img                           at $(hex $R_3_START)   (rkdeveloptool wl $R_3_START <file>)
   p1.img and p2.img first: join each one's pieces in order and decompress them:
     Linux/macOS:  cat $BK_NAME.2-p1.img.zst.* | zstd -d -o p1.img
     Windows:      copy /b $BK_NAME.2-p1.img.zst.001 + ...002 + ... p1.img.zst, then zstd -d p1.img.zst
   (the same for p2). Laid end to end in name order, the four are the whole main area of the
   built-in storage, byte for byte.

5. The tool resets the device when it's done (rkdeveloptool rd). Unplug USB; it starts.

RKDevTool's addresses here are sectors (512 bytes) from the start of the built-in storage, with
no offset. The bootloader-only write was tested on a unit (2026-11-20, RKDevTool); rkdeveloptool
with this loader has not been.
EOF
	cat > "$C/RECOVERY.txt" <<EOF
BasedOS recovery card for one GKD 350H Ultra, made $(date) by basedos-setup.

With this card in, the device starts the restore screen instead of its own system. It checks the
backup, then puts the built-in storage back as it was when this card was made, but only once you
tap A, B, X and Y in that order. Tapping power powers off without writing anything. Take the
card out to start normally.

It needs the device's own bootloader to start. If that's gone, maskrom and a PC restore it from
this same card: maskrom/MASKROM.txt.

Keep this card as it is. backup/ holds the backup, by region: the partition table, the
bootloader, p1 and p2 (in numbered pieces). Laid end to end in name order, they're the whole
built-in storage's main area, byte for byte.
EOF
	# Its boot script last: until it's there, the card doesn't boot.
	put "$HERE/recovery.scr" "$C/boot.scr"
	sync
	umount "$C" || die "Couldn't unmount the recovery card."
	exec 4<&-; CARD_LOCKED=""
	say "Recovery card ready."
fi

# seed_data <BasedOS's data folder>: stock's SSH host keys, for BasedOS's own SSH (its Wi-Fi reads
# stock's saved networks in place).
seed_data() {
	DATA=$1
	mkdir -p $DATA/ssh; chmod 700 $DATA/ssh
	for k in /storage/.cache/ssh/ssh_host_ed25519_key /storage/.cache/ssh/ssh_host_rsa_key; do
		[ -f $k ] && [ ! -f $DATA/ssh/${k##*/} ] && cp $k $k.pub $DATA/ssh/ 2>/dev/null
	done
	chmod 600 $DATA/ssh/*_key 2>/dev/null
}

# clear_flags: BasedOS's one-boot flags and its boot counter, left from before (a count from a
# BasedOS that didn't start would send the next boot to stock; an uninstall flag would remove it).
clear_flags() {
	rm -f $BD/boot-attempts $BD/boot-stock-once $BD/uninstall $BD/uninstall.new $BD/update/requested
}
# entries: BasedOS Manager (BasedOS Manager.sh) from this release's system layer into stock's Ports, and
# the entries from before it removed.
entries() {
	for _d in $PORTS_DIRS; do
		_IFS=$IFS; IFS='|'
		for _n in $PORTS_NAMES; do rm -f "$_d/$_n"; done
		IFS=$_IFS
	done
	mkdir -p "$T/mnt/rootfs" $PORTS $OWN_PORTS
	if mount -t squashfs -o ro,loop "$HERE/rootfs.squashfs" "$T/mnt/rootfs"; then
		e="BasedOS Manager.sh"
		for _d in $PORTS $OWN_PORTS; do
			cp "$T/mnt/rootfs/usr/share/basedos/stock/$e" "$_d/" && chmod 755 "$_d/$e" ||
				warn "Couldn't add '${e%.sh}' to the stock OS's Ports. It's also in BasedOS's maintenance menu."
		done
		umount "$T/mnt/rootfs"
	else
		warn "Couldn't add BasedOS to the stock OS's Ports. It's also in BasedOS's maintenance menu."
	fi
}
# Developer leftovers in BasedOS's folder: the two-slot layout's second slot and pointer, a
# waiting update, copies kept by tools/dev/update-basedos.sh, unfinished writes.
dev_leftovers() {
	rm -f "$B/rootfs-b.squashfs" "$B/slot" "$B/rootfs.new" "$B/initrd.uimg.prev" "$B/boot.scr.prev" "$B"/*.new
	is_basedos_scr $STOCK_P1/boot.scr.prev 2>/dev/null && rm -f $STOCK_P1/boot.scr.prev
	return 0
}

case $TARGET in
install)
	step "Installing BasedOS"
	# Checked again here (phase 1 did): stock's boot script must be stock's before it's saved.
	is_basedos_scr $STOCK_P1/boot.scr && die "BasedOS's boot script is already in place. The eMMC wasn't changed."
	# It becomes the copy Disable and Uninstall put back: a whole script, or nothing is written.
	scr_ok $STOCK_P1/boot.scr || die "The stock OS's boot script is damaged. The eMMC wasn't changed."
	mount -o remount,rw $STOCK_P1 || die "Couldn't write to the eMMC."
	P1_RW=1
	# An earlier install that didn't finish: stock's boot script is still stock's, so nothing boots
	# its folder; it's replaced.
	if [ $STATE = partial ]; then rm -rf "$B" || die "Couldn't remove the unfinished install."; fi
	mkdir -p "$B" || die "Couldn't make BasedOS's folder on the eMMC."
	put $STOCK_P1/boot.scr $SS
	put "$HERE/rootfs.squashfs" "$B/rootfs.squashfs"
	put "$HERE/initrd.uimg" "$B/initrd.uimg"
	# BasedOS's boot script last: it switches the device over.
	put "$HERE/boot.scr" $STOCK_P1/boot.scr
	mount -o remount,ro $STOCK_P1
	P1_RW=""
	seed_data $BD
	clear_flags
	# BasedOS's menu in stock's Ports (the folder stock's Ports reads: /storage/roms is a bind of
	# games-internal/roms), from this release's system layer, so BasedOS can be disabled or removed
	# from stock too.
	entries
	sync
	say "Installed."
	if [ "$REC" = yes ]; then
		[ $STATE = partial ] && RESULT="BasedOS $NAME is repaired." || RESULT="BasedOS $NAME is installed."
		NEXT=$BOOT_NEXT
	else
		[ $STATE = partial ] && RESULT="BasedOS $NAME is repaired." || RESULT="BasedOS $NAME is installed."
		NEXT=$BOOT_NEXT
	fi ;;
repair)
	case $OVER in
	update) step "Updating BasedOS"; _done="BasedOS is updated to $NAME" ;;
	back) step "Going back to BasedOS $NAME"; _done="BasedOS is back on $NAME" ;;
	*) step "Repairing BasedOS"; _done="BasedOS $NAME is repaired" ;;
	esac
	mount -o remount,rw $STOCK_P1 || die "Couldn't write to the eMMC."
	P1_RW=1
	mkdir -p "$B" || die "Couldn't make BasedOS's folder on the eMMC."
	# Stock's boot script's copy beside its place, where this release's boot script looks for it:
	# moved from BasedOS's folder (older installs), or, disabled (stock's is the active one), saved
	# again if it's gone.
	[ ! -f $SS ] && stock_saved_ok && put $OLD_SS $SS
	if [ -n "$DISABLED" ] && ! stock_saved_ok; then
		scr_ok $STOCK_P1/boot.scr && put $STOCK_P1/boot.scr $SS
	fi
	[ -f $SS ] && rm -f $OLD_SS
	dev_leftovers
	put "$HERE/rootfs.squashfs" "$B/rootfs.squashfs"
	put "$HERE/initrd.uimg" "$B/initrd.uimg"
	# BasedOS's boot script last: where it's kept while disabled, else the active one.
	if [ -n "$DISABLED" ]; then put "$HERE/boot.scr" "$B/boot.scr.basedos"
	else put "$HERE/boot.scr" $STOCK_P1/boot.scr; fi
	mount -o remount,ro $STOCK_P1
	P1_RW=""
	seed_data $BD
	clear_flags
	entries
	sync
	say "$_done."
	if [ -n "$DISABLED" ]; then
		RESULT="$_done, and still disabled."
		NEXT="To turn it on, use Ports > BasedOS Manager > Enable BasedOS in the stock OS."
		[ "$REC" = yes ] && NEXT="Power off the stock OS and remove the recovery SD card.

$NEXT"
	elif [ "$REC" = yes ]; then
		RESULT="$_done."
		NEXT=$BOOT_NEXT
	else
		RESULT="$_done."
		NEXT=$BOOT_NEXT
	fi ;;
uninstall)
	step "Uninstalling BasedOS"
	mount -o remount,rw $STOCK_P1 || die "Couldn't write to the eMMC."
	P1_RW=1
	# Stock's boot script first, if BasedOS's is the active one (checked in phase 1).
	if is_basedos_scr $STOCK_P1/boot.scr; then put "$(saved_stock)" $STOCK_P1/boot.scr; fi
	# Then BasedOS's files: nothing boots them any more.
	rm -rf "$B" || die "Couldn't remove BasedOS's folder."
	# Stock's boot script is in its place: its copy goes, if it's that same file.
	if [ -f $SS ]; then
		if [ "$(md5sum < $SS)" = "$(md5sum < $STOCK_P1/boot.scr)" ]; then rm -f $SS
		else warn "Kept the saved copy of the stock OS's boot script, because it doesn't match the one in place."; fi
	fi
	is_basedos_scr $STOCK_P1/boot.scr.prev 2>/dev/null && rm -f $STOCK_P1/boot.scr.prev
	sync
	mount -o remount,ro $STOCK_P1
	P1_RW=""
	rm -rf $BD
	for _d in $PORTS_DIRS; do
		_IFS=$IFS; IFS='|'
		for _n in $PORTS_NAMES; do rm -f "$_d/$_n"; done
		IFS=$_IFS
	done
	sync
	say "Uninstalled."
	if [ "$REC" = yes ]; then
		RESULT="BasedOS is uninstalled. The stock OS is as it was."
		NEXT="Power off, take out the recovery card and keep it somewhere safe. To install BasedOS again, run setup."
	else
		RESULT="BasedOS is uninstalled. The stock OS is as it was."
		NEXT="To install BasedOS again, run setup."
	fi ;;
recovery)
	RESULT="The recovery card is ready."
	NEXT="Power off, take it out and keep it somewhere safe. To restore, power on with it in and follow the screen." ;;
esac

# The card stays out of stock's automounter until the next power-on: released now, it would mount
# the new card's partition and write to it.
[ -n "${UDEV_HELD:-}" ] && UDEV_HELD=""
cleanup
# setup's own folder in RAM, once nothing is mounted under it.
grep -q " $T/" /proc/mounts || rm -rf "$T"
step "Done"
say "${C_GRN}$RESULT${C_0}"
say ""
say "$NEXT"
if [ -n "$SCREEN" ]; then
	# The recovery card is in (and stock's automounter held off it): power off. A BasedOS to
	# start: restart, or stay on stock.
	if [ "$REC" = yes ]; then
		message "A: power off" "!Done" "$RESULT" "" "$NEXT"
		unlisten
		poweroff
	elif { [ "$TARGET" = install ] || [ "$TARGET" = repair ]; } && [ -z "$DISABLED" ]; then
		if pick "Done" "$RESULT" "" "$NEXT" "" - "Restart now" "Back to the stock OS" && [ "$PICKED" = 1 ]; then reboot; fi
		screen_off
	else
		message "A: back to the stock OS" "!Done" "$RESULT" "" "$NEXT"
		screen_off
	fi
fi
exit 0
