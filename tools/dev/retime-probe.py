#!/usr/bin/env python3
# retime-probe.py [vtotal ...]: change the panel's refresh rate in place, the way a BasedOS
# module would, by rewriting the vertical timing in the display controller (VOP2 video port 0,
# DSP_VTOTAL_VS_END) and the DSI host (IPI_VID_VFP_MAN_CFG) through /dev/mem, with the
# frontend still on screen. Each step holds for STEP seconds while the vblank rate is
# measured (WAIT_VBLANK needs no DRM master), then the original values go back.
# Experiment only: needs root, writes hardware registers, restores them on any exit.
import ctypes, mmap, os, struct, sys, time

VOP_BASE, VOP_VTOTAL, VOP_CFG_DONE = 0x27d00000, 0xc50, 0x000
DSI_BASE, DSI_VFP = 0x27d80000, 0x33c
CLOCK_KHZ, HTOTAL = 169715, 1714
STEP = 8.0
# --imd: set sw_dsp_vtotal_imd (bit 15), which applies vtotal at once instead of at config done
IMD = "--imd" in sys.argv
if IMD: sys.argv.remove("--imd")

fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
vop = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=VOP_BASE)
dsi = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=DSI_BASE)
rd = lambda m, o: struct.unpack_from("<I", m, o)[0]
def wr(m, o, v): struct.pack_into("<I", m, o, v)

drm = ctypes.CDLL("libdrm.so.2")
class VBReq(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint), ("sequence", ctypes.c_uint), ("signal", ctypes.c_ulong)]
class VBRep(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint), ("sequence", ctypes.c_uint),
                ("tval_sec", ctypes.c_long), ("tval_usec", ctypes.c_long)]
class VB(ctypes.Union):
    _fields_ = [("request", VBReq), ("reply", VBRep)]
card = open("/dev/dri/card0", "rb+", buffering=0)

def vblank():
    v = VB(); v.request.type = 0x1; v.request.sequence = 1   # DRM_VBLANK_RELATIVE, CRTC index 0
    if drm.drmWaitVBlank(card.fileno(), ctypes.byref(v)) != 0:
        raise OSError("drmWaitVBlank failed")
    return v.reply.sequence, v.reply.tval_sec + v.reply.tval_usec / 1e6

def measure(secs):
    s0, t0 = vblank(); s, t = s0, t0
    ivals, last = [], t0
    while t - t0 < secs:
        s, t = vblank(); ivals.append(t - last); last = t
    hz = (s - s0) / (t - t0)
    return hz, min(ivals) * 1000, max(ivals) * 1000

orig_v, orig_f = rd(vop, VOP_VTOTAL), rd(dsi, DSI_VFP)
print(f"original: VOP vtotal_vs_end=0x{orig_v:08x} (vtotal {orig_v >> 16}), DSI vfp={orig_f}")
if orig_v >> 16 != 1650 or orig_f != 30:
    sys.exit("unexpected original timing: not touching anything")

def apply(vtotal):
    vfp = orig_f + (vtotal - (orig_v >> 16))
    vblank()                                   # start right after a vblank
    wr(vop, VOP_VTOTAL, (vtotal << 16) | (orig_v & 0xffff) | (0x8000 if IMD else 0))
    wr(vop, VOP_CFG_DONE, (1 << 16) | 1)       # VP0 config done (write-enable bit 16)
    wr(dsi, DSI_VFP, vfp)

def restore():
    vblank()
    wr(vop, VOP_VTOTAL, orig_v)
    wr(vop, VOP_CFG_DONE, (1 << 16) | 1)
    wr(dsi, DSI_VFP, orig_f)

steps = [int(a) for a in sys.argv[1:]] or [1658, 1800, 1980]
try:
    hz, lo, hi = measure(2.0)
    print(f"baseline: {hz:.3f} Hz (interval {lo:.3f}-{hi:.3f} ms)")
    for vt in steps:
        want = CLOCK_KHZ * 1000.0 / (HTOTAL * vt)
        print(f"--- vtotal {vt}: target {want:.3f} Hz", flush=True)
        apply(vt)
        print(f"    registers now: VOP 0x{rd(vop, VOP_VTOTAL):08x}, DSI vfp {rd(dsi, DSI_VFP)}")
        hz, lo, hi = measure(STEP)
        print(f"    measured {hz:.3f} Hz (interval {lo:.3f}-{hi:.3f} ms)", flush=True)
        restore()
        hz, lo, hi = measure(2.0)
        print(f"    back: {hz:.3f} Hz (interval {lo:.3f}-{hi:.3f} ms)", flush=True)
finally:
    wr(vop, VOP_VTOTAL, orig_v); wr(vop, VOP_CFG_DONE, (1 << 16) | 1); wr(dsi, DSI_VFP, orig_f)
    print(f"restored: VOP 0x{rd(vop, VOP_VTOTAL):08x}, DSI vfp {rd(dsi, DSI_VFP)}")
