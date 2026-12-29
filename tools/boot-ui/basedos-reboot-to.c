/*
 * basedos-reboot-to <reason>: restart now, with a restart reason for the next boot. The kernel's
 * reboot-mode driver turns the reason into its number (stock's device tree: reboot-mode, mode-*)
 * and leaves it in a register that survives the restart and not a power-off.
 *
 *   winusb   the stock OS for one boot: nothing in U-Boot or stock uses this one, so it reaches
 *            BasedOS's boot script (initrd/boot.cmd), which clears it and runs stock's own.
 *
 * As reboot -f, this shuts nothing down: rcK runs it last. BusyBox's reboot can't pass a reason.
 * No C library: there's nothing here to need one.
 */
#include "tiny.h"

__attribute__((used, noreturn)) void start(long *sp)
{
	if (sp[0] == 2) {
		sys(81, 0, 0, 0, 0);	/* sync */
		/* reboot(MAGIC1, MAGIC2, LINUX_REBOOT_CMD_RESTART2, reason) */
		sys(142, 0xfee1dead, 672274793, 0xa1b2c3d4, sp[2]);
	}
	quit(1);			/* no reason given, or it didn't restart */
}
