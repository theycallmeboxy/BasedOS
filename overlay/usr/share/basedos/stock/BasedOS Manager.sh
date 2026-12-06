#!/bin/bash
# BasedOS Manager, in the stock OS's Ports: the installed BasedOS's menu (menu, beside this file):
# Disable or Enable, Uninstall. Setup and BasedOS put it in stock's Ports on the built-in storage
# (both places stock may read Ports from: basedos-boot, STOCK_PORTS), where it stays while BasedOS
# is installed. A card with its own roms folder (a setup card) hides it: stock shows the card's.
# Setup itself is the setup card's entry, BasedOS Setup.
# The screens and actions come from the installed BasedOS's system layer (/usr/share/basedos/stock/
# and BasedOS's two screen programs), copied into memory, so they change with BasedOS's updates.
# They run as a service of their own, because they stop stock's frontend while they run (stopping
# the frontend stops what it started, as this script). Stock runs a Ports script with its output
# going to a log, so what goes wrong before that is said through stock's own text_viewer.
UI=/tmp/basedos-ui M=/tmp/basedos-ui.layer
stop() {
	/usr/bin/text_viewer -e -w -t "BasedOS Manager" -m "$1" >/dev/null 2>&1
	umount $M 2>/dev/null; rmdir $M 2>/dev/null
	rm -rf $UI
	exit 1
}
# ui_from <system layer>: its screens and actions into $UI.
ui_from() {
	rm -rf $UI; mkdir -p $UI $M
	mount -t squashfs -o ro,loop "$1" $M 2>/dev/null || return 1
	cp $M/usr/share/basedos/stock/* $M/usr/bin/basedos-splash $M/usr/bin/basedos-keys $M/etc/basedos-release $UI/ 2>/dev/null
	umount $M
	[ -f $UI/screen.sh ] && [ -f $UI/menu ] && [ -x $UI/basedos-splash ] && [ -x $UI/basedos-keys ]
}

[ -d /flash/basedos ] ||
	stop "BasedOS isn't installed. To install it, use BasedOS Setup from a setup card. Nothing was changed."
# An installed update waits as rootfs.new: its menu first.
for s in /flash/basedos/rootfs.new /flash/basedos/rootfs.squashfs; do
	[ -f $s ] && ui_from $s && break
	rm -rf $UI
done
[ -f $UI/menu ] || stop "BasedOS's files are missing or damaged. Run BasedOS Setup to repair it. Nothing was changed."
rmdir $M 2>/dev/null
systemd-run --quiet --collect --unit=basedos-stock --setenv=UI=$UI /bin/bash $UI/menu
# This waits beside it (stock's frontend shows a running port meanwhile) until stopping the
# frontend ends it.
while systemctl -q is-active basedos-stock; do sleep 1; done
