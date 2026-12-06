#!/bin/bash
# BasedOS Setup, in the stock OS's Ports, on a setup card only (roms/ports, beside the release in
# basedos-setup/; tools/wsl/release.sh): setup, basedos-setup.sh --screen: install or repair, a
# recovery card, uninstall. The installed BasedOS's own menu (Disable or Enable) is BasedOS Manager,
# in stock's Ports on the built-in storage.
# The release is copied into memory first and checked against its SHA256SUMS, on the screen (load,
# with the screens from the card's system layer), so the card can be taken out, or erased as the
# recovery card. It runs as a service of its own, because the screens stop stock's frontend while
# they run (stopping the frontend stops what it started, as this script). Stock runs a Ports script
# with its output going to a log, so what goes wrong before that is said through stock's own
# text_viewer.
UI=/tmp/basedos-ui M=/tmp/basedos-ui.layer
stop() {
	/usr/bin/text_viewer -e -w -t "BasedOS Setup" -m "$1" >/dev/null 2>&1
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
	[ -f $UI/screen.sh ] && [ -f $UI/load ] && [ -x $UI/basedos-splash ] && [ -x $UI/basedos-keys ]
}

src=""
while read -r _dev mp _rest; do
	[ -f "$mp/basedos-setup/basedos-setup.sh" ] && [ -f "$mp/basedos-setup/SHA256SUMS" ] && { src=$mp/basedos-setup; break; }
done < /proc/mounts
[ -n "$src" ] ||
	stop "The setup files aren't on the SD card. Unzip the setup card zip onto it again. Nothing was changed."
# The screens straight from the card's system layer, only to show the copy and the check (load);
# setup runs with the checked copy's. They run before the check, so the screen is up at once: a
# damaged layer mostly fails to mount or read, and nothing is written until the release in memory
# has checked out (load) and setup has been confirmed.
ui_from "$src/rootfs.squashfs" ||
	stop "The setup files on the SD card are damaged or out of date. Unzip the setup card zip onto it again. Nothing was changed."
rmdir $M 2>/dev/null
systemd-run --quiet --collect --unit=basedos-stock --setenv=UI=$UI /bin/bash $UI/load "$src"
# This waits beside it (stock's frontend shows a running port meanwhile) until stopping the
# frontend ends it.
while systemctl -q is-active basedos-stock; do sleep 1; done
