#!/usr/bin/env python3
# regdump.py <base-hex> <length-hex> [match-hex ...]: read 32-bit registers through /dev/mem
# (read-only) and print every non-zero word, marking words that hold a known value in either
# 16-bit half. Used to find the display controller's and DSI host's timing registers.
import mmap, os, struct, sys

base = int(sys.argv[1], 16)
length = int(sys.argv[2], 16)
want = {int(v, 16) for v in sys.argv[3:]}
page = mmap.PAGESIZE
start = base & ~(page - 1)
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, (base - start) + length, mmap.MAP_SHARED, mmap.PROT_READ, offset=start)
for off in range(0, length, 4):
    v = struct.unpack_from("<I", m, (base - start) + off)[0]
    if v == 0:
        continue
    hi, lo = v >> 16, v & 0xffff
    mark = ""
    if want and (v in want or hi in want or lo in want):
        mark = "  <-- " + ",".join(f"{x}" for x in sorted(want) if x in (v, hi, lo))
    print(f"{base + off:08x} (+{off:04x}): {v:08x}  hi={hi:5d} lo={lo:5d}{mark}")
