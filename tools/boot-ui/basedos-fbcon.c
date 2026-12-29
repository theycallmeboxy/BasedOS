/*
 * basedos-fbcon: give the panel to the kernel's text console, for the initrd's handovers to stock.
 * BasedOS's boot script keeps the console off the panel (fbcon=map:1), or it would clear the logo;
 * stock reads which way up the panel is from that console (/sys/class/graphics/fbcon/rotate), and
 * draws sideways without it (seen 2026-12-28). The kernel sets the console up as at a boot without
 * map:1, with the rotation from the command line.
 *
 * Exit status 0 if it's done. No C library, to keep the initrd small.
 */
#include "tiny.h"

struct con2fbmap { unsigned int console, framebuffer; };	/* linux/fb.h */

__attribute__((used, noreturn)) void start(long *sp)
{
	struct con2fbmap m = { 1, 0 };
	long fd = sys(56, -100, (long)"/dev/fb0", 2, 0);	/* openat(AT_FDCWD, , O_RDWR) */

	(void)sp;
	if (fd < 0)
		quit(1);
	quit(sys(29, fd, 0x4610, (long)&m, 0) < 0);		/* ioctl(, FBIOPUT_CON2FBMAP, ) */
}
