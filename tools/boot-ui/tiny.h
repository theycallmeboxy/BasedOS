/* What basedos-reboot-to and basedos-fbcon need instead of a C library: a start and system calls
 * (arm64). Each has start(sp): sp[0] is argc, sp[1] on are its arguments. */
static inline long sys(long n, long a, long b, long c, long d)
{
	register long x8 __asm__("x8") = n;
	register long x0 __asm__("x0") = a;
	register long x1 __asm__("x1") = b;
	register long x2 __asm__("x2") = c;
	register long x3 __asm__("x3") = d;

	__asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory", "cc");
	return x0;
}

static inline __attribute__((noreturn)) void quit(long status)
{
	for (;;)
		sys(93, status, 0, 0, 0);
}

__asm__(".globl _start\n_start:\n\tmov x0, sp\n\tb start\n");
