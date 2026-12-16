#!/usr/bin/env python3
# refresh-probe.py: change the 350H Ultra panel refresh rate and measure it, while a white
# bar sweeps across the panel so you can watch it. Developer tool, run over SSH.
#
#   refresh-probe.py none                       baseline, current mode unchanged
#   refresh-probe.py mode <vtotal> [htotal]     legacy SetCrtc with a retimed copy of the mode
#   refresh-probe.py vrr <hz> [--min N --max N] legacy property writes on the CRTC
#   add --seconds N (default 10), --dry-run (no master, no display change)
#
# Needs DRM master: stop the frontend (PyUI) first. Python 3 + ctypes over libdrm only.
# It re-executes itself with BASEDOS_DRM_ROTATE_DISABLE=1 (the rotation library refuses
# atomic and reports a landscape mode). Uses legacy (non-atomic) calls only.
# Always restores the original mode, VRR properties, FBs and master on exit.
import argparse, ctypes, errno, fcntl, mmap, os, signal, statistics, struct, sys, time

U32P = ctypes.POINTER(ctypes.c_uint32)

class ModeInfo(ctypes.Structure):
    _fields_ = [("clock", ctypes.c_uint32),
                ("hdisplay", ctypes.c_uint16), ("hsync_start", ctypes.c_uint16),
                ("hsync_end", ctypes.c_uint16), ("htotal", ctypes.c_uint16), ("hskew", ctypes.c_uint16),
                ("vdisplay", ctypes.c_uint16), ("vsync_start", ctypes.c_uint16),
                ("vsync_end", ctypes.c_uint16), ("vtotal", ctypes.c_uint16), ("vscan", ctypes.c_uint16),
                ("vrefresh", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("type", ctypes.c_uint32),
                ("name", ctypes.c_char * 32)]

class Res(ctypes.Structure):
    _fields_ = [("count_fbs", ctypes.c_int), ("fbs", U32P),
                ("count_crtcs", ctypes.c_int), ("crtcs", U32P),
                ("count_connectors", ctypes.c_int), ("connectors", U32P),
                ("count_encoders", ctypes.c_int), ("encoders", U32P),
                ("min_width", ctypes.c_uint32), ("max_width", ctypes.c_uint32),
                ("min_height", ctypes.c_uint32), ("max_height", ctypes.c_uint32)]

class Crtc(ctypes.Structure):
    _fields_ = [("crtc_id", ctypes.c_uint32), ("buffer_id", ctypes.c_uint32),
                ("x", ctypes.c_uint32), ("y", ctypes.c_uint32),
                ("width", ctypes.c_uint32), ("height", ctypes.c_uint32),
                ("mode_valid", ctypes.c_int), ("mode", ModeInfo), ("gamma_size", ctypes.c_int)]

class ObjProps(ctypes.Structure):
    _fields_ = [("count_props", ctypes.c_uint32), ("props", U32P),
                ("prop_values", ctypes.POINTER(ctypes.c_uint64))]

class Enum(ctypes.Structure):
    _fields_ = [("value", ctypes.c_uint64), ("name", ctypes.c_char * 32)]

class Prop(ctypes.Structure):
    _fields_ = [("prop_id", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("name", ctypes.c_char * 32),
                ("count_values", ctypes.c_int), ("values", ctypes.POINTER(ctypes.c_uint64)),
                ("count_enums", ctypes.c_int), ("enums", ctypes.POINTER(Enum)),
                ("count_blobs", ctypes.c_int), ("blob_ids", U32P)]

# drmVBlank is a union; request and reply are both 24 bytes on LP64.
class VBReq(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint32), ("sequence", ctypes.c_uint32), ("signal", ctypes.c_ulong)]

class VBRep(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint32), ("sequence", ctypes.c_uint32),
                ("tval_sec", ctypes.c_long), ("tval_usec", ctypes.c_long)]

class VBlank(ctypes.Union):
    _fields_ = [("request", VBReq), ("reply", VBRep)]

class CreateDumb(ctypes.Structure):          # struct drm_mode_create_dumb, 32 bytes
    _fields_ = [("height", ctypes.c_uint32), ("width", ctypes.c_uint32), ("bpp", ctypes.c_uint32),
                ("flags", ctypes.c_uint32), ("handle", ctypes.c_uint32), ("pitch", ctypes.c_uint32),
                ("size", ctypes.c_uint64)]

class MapDumb(ctypes.Structure):             # struct drm_mode_map_dumb, 16 bytes
    _fields_ = [("handle", ctypes.c_uint32), ("pad", ctypes.c_uint32), ("offset", ctypes.c_uint64)]

class DestroyDumb(ctypes.Structure):         # struct drm_mode_destroy_dumb, 4 bytes
    _fields_ = [("handle", ctypes.c_uint32)]

def _IOWR(nr, size):                         # asm-generic ioctl encoding (aarch64 and x86)
    return (3 << 30) | (size << 16) | (ord('d') << 8) | nr

IOCTL_CREATE_DUMB = _IOWR(0xB2, ctypes.sizeof(CreateDumb))
IOCTL_MAP_DUMB = _IOWR(0xB3, ctypes.sizeof(MapDumb))
IOCTL_DESTROY_DUMB = _IOWR(0xB4, ctypes.sizeof(DestroyDumb))

VBLANK_RELATIVE = 1
VBLANK_HIGH_CRTC_SHIFT = 1
VBLANK_HIGH_CRTC_MASK = 0x3e
VBLANK_SECONDARY = 0x20000000
OBJ_CRTC = 0xcccccccc
PROP_RANGE = 1 << 1

W, H = 1440, 1600
BAND_H = 48
BLOCK_W = 200                 # static 50% gray block lives in the rightmost columns
BLOCK_Y0, BLOCK_Y1 = 600, 1000
DARK, WHITE, GRAY = 0x30, 0xFF, 0x80

drm = ctypes.CDLL("libdrm.so.2", use_errno=True)
c_int, c_u32, c_vp = ctypes.c_int, ctypes.c_uint32, ctypes.c_void_p
drm.drmModeGetResources.restype = ctypes.POINTER(Res)
drm.drmModeGetResources.argtypes = [c_int]
drm.drmModeGetCrtc.restype = ctypes.POINTER(Crtc)
drm.drmModeGetCrtc.argtypes = [c_int, c_u32]
drm.drmModeObjectGetProperties.restype = ctypes.POINTER(ObjProps)
drm.drmModeObjectGetProperties.argtypes = [c_int, c_u32, c_u32]
drm.drmModeGetProperty.restype = ctypes.POINTER(Prop)
drm.drmModeGetProperty.argtypes = [c_int, c_u32]
drm.drmModeObjectSetProperty.argtypes = [c_int, c_u32, c_u32, c_u32, ctypes.c_uint64]
drm.drmModeSetCrtc.argtypes = [c_int, c_u32, c_u32, c_u32, c_u32, c_vp, c_int, c_vp]
drm.drmModePageFlip.argtypes = [c_int, c_u32, c_u32, c_u32, c_vp]
drm.drmModeAddFB.argtypes = [c_int, c_u32, c_u32, ctypes.c_uint8, ctypes.c_uint8, c_u32, c_u32, c_vp]
drm.drmModeRmFB.argtypes = [c_int, c_u32]
drm.drmWaitVBlank.argtypes = [c_int, c_vp]
drm.drmIoctl.argtypes = [c_int, ctypes.c_ulong, c_vp]
drm.drmSetMaster.argtypes = [c_int]
drm.drmDropMaster.argtypes = [c_int]
drm.drmSetClientCap.argtypes = [c_int, ctypes.c_uint64, ctypes.c_uint64]

def err():
    e = ctypes.get_errno()
    return f"errno {e} ({errno.errorcode.get(e, '?')}: {os.strerror(e)})"

def rate(m):
    return m.clock * 1000.0 / (m.htotal * m.vtotal)

def mode_str(m):
    return (f"{m.name.decode()} clock={m.clock}kHz h={m.hdisplay}/{m.hsync_start}/{m.hsync_end}/{m.htotal} "
            f"v={m.vdisplay}/{m.vsync_start}/{m.vsync_end}/{m.vtotal} vrefresh={m.vrefresh} "
            f"flags=0x{m.flags:x} type=0x{m.type:x} -> {rate(m):.3f} Hz")

def retime(orig, vtotal, htotal=None, clock=None):
    m = ModeInfo()
    ctypes.memmove(ctypes.byref(m), ctypes.byref(orig), ctypes.sizeof(ModeInfo))
    if clock:
        m.clock = clock               # pixel clock in kHz: the driver sets dclk and the DSI lane rate from it
    if vtotal:
        d = vtotal - orig.vtotal      # move the front porch: sync position follows the end of the active area
        m.vsync_start += d
        m.vsync_end += d
        m.vtotal = vtotal
    if htotal:
        d = htotal - orig.htotal
        m.hsync_start += d
        m.hsync_end += d
        m.htotal = htotal
    r = rate(m)
    m.vrefresh = int(round(r))
    m.name = f"{m.hdisplay}x{m.vdisplay}@{r:.2f}".encode()[:31]
    return m, r

def read_props(fd, oid, kind=OBJ_CRTC):
    """name -> (id, value, flags, range or None)"""
    out = {}
    p = drm.drmModeObjectGetProperties(fd, oid, kind)
    if not p:
        return out
    for i in range(p.contents.count_props):
        pr = drm.drmModeGetProperty(fd, p.contents.props[i])
        if not pr:
            continue
        c = pr.contents
        rng = (c.values[0], c.values[1]) if c.count_values >= 2 and c.flags & PROP_RANGE else None
        out[c.name.decode()] = (c.prop_id, p.contents.prop_values[i], c.flags, rng)
    return out

PROP_NAMES = ["variable refresh rate", "max refresh rate", "min refresh rate", "VRR_ENABLED"]
FALLBACK_IDS = {"variable refresh rate": 77, "max refresh rate": 78, "min refresh rate": 79, "VRR_ENABLED": 24}

def open_card(path):
    f = open(path, "rb+", buffering=0)    # keep this object alive: closing it closes the fd
    return f, f.fileno()

class Buf:
    pass

def make_buf(fd):
    cd = CreateDumb(height=H, width=W, bpp=32)
    if drm.drmIoctl(fd, IOCTL_CREATE_DUMB, ctypes.byref(cd)) != 0:
        raise RuntimeError(f"CREATE_DUMB failed: {err()}")
    b = Buf()
    b.handle, b.pitch, b.size = cd.handle, cd.pitch, cd.size
    b.fb = c_u32(0)
    b.mm = b.addr = b.cbuf = None
    b.last_y = None
    md = MapDumb(handle=b.handle)
    if drm.drmIoctl(fd, IOCTL_MAP_DUMB, ctypes.byref(md)) != 0:
        raise RuntimeError(f"MAP_DUMB failed: {err()}")
    b.mm = mmap.mmap(fd, b.size, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=md.offset)
    b.cbuf = ctypes.c_char.from_buffer(b.mm)
    b.addr = ctypes.addressof(b.cbuf)
    if drm.drmModeAddFB(fd, W, H, 24, 32, b.pitch, b.handle, ctypes.byref(b.fb)) != 0:
        raise RuntimeError(f"AddFB failed: {err()}")
    ctypes.memset(b.addr, DARK, b.size)
    for y in range(BLOCK_Y0, BLOCK_Y1):
        ctypes.memset(b.addr + y * b.pitch + (W - BLOCK_W) * 4, GRAY, BLOCK_W * 4)
    return b

def free_buf(fd, b):
    if b.fb.value:
        drm.drmModeRmFB(fd, b.fb.value)
        b.fb.value = 0
    b.cbuf = None
    if b.mm is not None:
        try:
            b.mm.close()
        except BufferError:
            pass
        b.mm = None
    if b.handle:
        dd = DestroyDumb(handle=b.handle)
        drm.drmIoctl(fd, IOCTL_DESTROY_DUMB, ctypes.byref(dd))
        b.handle = 0

BAND_BYTES = (W - BLOCK_W) * 4          # band stops short of the gray block

def band_rows(y):
    return {(y + i) % H for i in range(BAND_H)}

def draw_band(b, y):
    new = band_rows(y)
    old = band_rows(b.last_y) if b.last_y is not None else set()
    for r in old - new:
        ctypes.memset(b.addr + r * b.pitch, DARK, BAND_BYTES)
    for r in new - old:
        ctypes.memset(b.addr + r * b.pitch, WHITE, BAND_BYTES)
    b.last_y = y


# ---- in-place retiming through /dev/mem (method "inplace") ----
VOP_BASE, VOP_VTOTAL, VOP_CFG_DONE = 0x27d00000, 0xc50, 0x000
DSI_BASE, DSI_VFP = 0x27d80000, 0x33c

class Regs:
    def __init__(self):
        fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
        self.vop = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=VOP_BASE)
        self.dsi = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=DSI_BASE)
        self.orig_v = self.rd(self.vop, VOP_VTOTAL)
        self.orig_f = self.rd(self.dsi, DSI_VFP)
    @staticmethod
    def rd(m, o): return struct.unpack_from("<I", m, o)[0]
    @staticmethod
    def wr(m, o, v): struct.pack_into("<I", m, o, v)
    def set_vtotal(self, vtotal):
        vfp = self.orig_f + (vtotal - (self.orig_v >> 16))
        imd = 0x8000 if vtotal != (self.orig_v >> 16) else 0   # sw_dsp_vtotal_imd: apply at once
        self.wr(self.vop, VOP_VTOTAL, (vtotal << 16) | (self.orig_v & 0x7fff) | imd)
        self.wr(self.vop, VOP_CFG_DONE, (1 << 16) | 1)
        self.wr(self.dsi, DSI_VFP, vfp)
    def restore(self):
        self.wr(self.vop, VOP_VTOTAL, self.orig_v)
        self.wr(self.vop, VOP_CFG_DONE, (1 << 16) | 1)
        self.wr(self.dsi, DSI_VFP, self.orig_f)

# Seven-segment digits drawn in the landscape picture the user sees: the panel is "Left Side
# Up", so landscape (X right, Y down) is panel (x = Y, y = H - 1 - X).
SEG = {"0": "abcdef", "1": "bc", "2": "abged", "3": "abgcd", "4": "fgbc", "5": "afgcd",
       "6": "afgedc", "7": "abc", "8": "abcdefg", "9": "abcdfg", " ": "", "-": "g"}
DW, DH, T = 70, 140, 16            # digit width, height, stroke
TEXT_X, TEXT_Y = 1060, 1270        # landscape origin: bottom right, clear of the band and block

def land_rect(b, x0, y0, x1, y1, color):
    # landscape rectangle -> panel rows y = H-1-X for X in [x0, x1), columns x in [y0, y1)
    for X in range(x0, x1):
        ctypes.memset(b.addr + (H - 1 - X) * b.pitch + y0 * 4, color, (y1 - y0) * 4)

def draw_text(b, text, X0=None, Y0=None, clear=True):
    X0 = TEXT_X if X0 is None else X0
    Y0 = TEXT_Y if Y0 is None else Y0
    if clear:
        land_rect(b, X0 - 20, Y0 - 20, min(X0 + 520, H), Y0 + DH + 20, DARK)
    x = X0
    for ch in text:
        if ch == ".":
            land_rect(b, x, Y0 + DH - T, x + T, Y0 + DH, WHITE)
            x += T + 20
            continue
        for sgm in SEG[ch]:
            r = {"a": (0, 0, DW, T), "b": (DW - T, 0, DW, DH // 2), "c": (DW - T, DH // 2, DW, DH),
                 "d": (0, DH - T, DW, DH), "e": (0, DH // 2, T, DH), "f": (0, 0, T, DH // 2),
                 "g": (0, DH // 2 - T // 2, DW, DH // 2 + T // 2)}[sgm]
            land_rect(b, x + r[0], Y0 + r[1], x + r[2], Y0 + r[3], WHITE)
        x += DW + 25

def vblank_type(idx):
    t = VBLANK_RELATIVE
    if idx == 1:
        t |= VBLANK_SECONDARY
    elif idx > 1:
        t |= (idx << VBLANK_HIGH_CRTC_SHIFT) & VBLANK_HIGH_CRTC_MASK
    return t

def wait_vblank(fd, vtype):
    vb = VBlank()
    vb.request.type = vtype
    vb.request.sequence = 1
    vb.request.signal = 0
    if drm.drmWaitVBlank(fd, ctypes.byref(vb)) != 0:
        return None
    return vb.reply.sequence, vb.reply.tval_sec + vb.reply.tval_usec / 1e6

def main():
    ap = argparse.ArgumentParser(description="Change the panel refresh rate and measure it.")
    ap.add_argument("method", choices=["mode", "vrr", "none", "inplace"])
    ap.add_argument("args", nargs="*", help="mode: <vtotal> [htotal]; vrr: <hz>; inplace: <vtotal> ...")
    ap.add_argument("--seconds", type=float, default=10)
    ap.add_argument("--label", help="title card text: digits, '.', ' ', '-'; '/' starts a second line")
    ap.add_argument("--static", action="store_true", help="no moving band (title card)")
    ap.add_argument("--clock", type=int, help="mode: pixel clock in kHz (default: unchanged)")
    ap.add_argument("--step", type=int, default=16, help="band rows per frame (default 16)")
    ap.add_argument("--card", default="/dev/dri/card0")
    ap.add_argument("--crtc", type=int, default=73)
    ap.add_argument("--connector", type=int, default=179)
    ap.add_argument("--min", type=int, dest="vmin", help="vrr: min refresh rate (default min(hz,60))")
    ap.add_argument("--max", type=int, dest="vmax", help="vrr: max refresh rate (default max(hz,60))")
    ap.add_argument("--dry-run", action="store_true", help="no master, no display change; print what would be done")
    a = ap.parse_args()

    if os.environ.get("BASEDOS_DRM_ROTATE_DISABLE") != "1":
        env = dict(os.environ, BASEDOS_DRM_ROTATE_DISABLE="1")
        os.execvpe(sys.executable, [sys.executable] + sys.argv, env)

    if a.method == "mode" and not 1 <= len(a.args) <= 2:
        ap.error("mode needs <vtotal> [htotal]")
    if a.method == "vrr" and len(a.args) != 1:
        ap.error("vrr needs <hz>")
    if a.method == "inplace" and not a.args:
        ap.error("inplace needs one or more <vtotal>")
    if a.method == "none" and a.args:
        ap.error("none takes no arguments")

    # Read-only side fd with the atomic cap, only to see all CRTC property ids and values
    # (the atomic cap hides nothing from the legacy set ioctl; it just lists atomic-only props).
    f_ro, fd_ro = open_card(a.card)
    drm.drmSetClientCap(fd_ro, 2, 1)
    drm.drmSetClientCap(fd_ro, 3, 1)
    allprops = read_props(fd_ro, a.crtc)
    # Close it before the main fd opens: the first fd opened while no program holds the
    # display becomes DRM master, and SetMaster on the main fd would then fail with EBUSY.
    f_ro.close()

    f_main, fd = open_card(a.card)        # main fd: no client caps at all (legacy only)
    res = drm.drmModeGetResources(fd)
    if not res:
        sys.exit(f"drmModeGetResources failed: {err()}")
    crtcs = [res.contents.crtcs[i] for i in range(res.contents.count_crtcs)]
    if a.crtc not in crtcs:
        sys.exit(f"CRTC {a.crtc} not found in {crtcs}")
    idx = crtcs.index(a.crtc)
    vtype = vblank_type(idx)
    cp = drm.drmModeGetCrtc(fd, a.crtc)
    if not cp or not cp.contents.mode_valid:
        sys.exit("CRTC has no valid current mode (is the display up?)")
    orig_fb = cp.contents.buffer_id
    orig_mode = ModeInfo()
    ctypes.memmove(ctypes.byref(orig_mode), ctypes.byref(cp.contents.mode), ctypes.sizeof(ModeInfo))
    print(f"CRTC {a.crtc} (index {idx}, vblank type 0x{vtype:x}) fb={orig_fb}")
    print("original mode: " + mode_str(orig_mode))

    # plan
    new_mode = None
    prop_plan = []          # (name, value)
    if a.method == "mode":
        vt = int(a.args[0], 0)
        ht = int(a.args[1], 0) if len(a.args) > 1 else None
        new_mode, r = retime(orig_mode, vt, ht, a.clock)
        print("new mode:      " + mode_str(new_mode))
        print(f"computed rate: {r:.3f} Hz")
    elif a.method == "vrr":
        hz = int(a.args[0])
        vmin = a.vmin if a.vmin is not None else min(hz, 60)
        vmax = a.vmax if a.vmax is not None else max(hz, 60)
        prop_plan = [("max refresh rate", vmax), ("min refresh rate", vmin),
                     ("variable refresh rate", hz), ("VRR_ENABLED", 1)]

    ids = {}
    for n in PROP_NAMES:
        if n in allprops:
            ids[n] = allprops[n][0]
        else:
            ids[n] = FALLBACK_IDS[n]
    legacy_visible = read_props(fd, a.crtc)
    print("CRTC VRR properties (id, current value, range, visible without atomic cap):")
    for n in PROP_NAMES:
        info = allprops.get(n)
        print(f"  {n:24s} id={ids[n]}" + (f" val={info[1]} range={info[3]}" if info else " (not found by name; using fallback id)")
              + f"  legacy-visible={n in legacy_visible}")
    orig_vals = {n: (allprops[n][1] if n in allprops else 0) for n in PROP_NAMES}
    # restore targets: the spec's neutral values for the enable/target props, originals for min/max
    restore_vals = dict(orig_vals)
    restore_vals["VRR_ENABLED"] = 0
    restore_vals["variable refresh rate"] = 0
    if prop_plan:
        print("would set: " + ", ".join(f"{n}={v} (id {ids[n]})" for n, v in prop_plan))

    phases = []             # (seconds, vtotal) for inplace
    if a.method == "inplace":
        base_vt = orig_mode.vtotal
        phases.append((4.0, base_vt))
        for v in a.args:
            phases += [(8.0, int(v, 0)), (3.0, base_vt)]
        a.seconds = sum(p[0] for p in phases)
        for secs, vt in phases:
            print(f"phase {secs:.0f} s at vtotal {vt}: {orig_mode.clock * 1000.0 / (orig_mode.htotal * vt):.3f} Hz")
    if a.dry_run:
        print("dry run: no master taken, nothing changed")
        return

    # ---- real run ----
    if drm.drmSetMaster(fd) != 0:
        sys.exit(f"drmSetMaster failed ({err()}): another program holds DRM master. "
                 f"Stop the frontend (PyUI) first.")
    bufs = []
    state = {"mode_changed": False, "props_touched": False, "crtc_set": False}
    stop = {"flag": False}
    def on_sig(sig, frm):
        stop["flag"] = True
    signal.signal(signal.SIGINT, on_sig)
    signal.signal(signal.SIGTERM, on_sig)
    errors = []
    intervals, frames, first_seq, last_seq, first_t, last_t = [], 0, None, None, None, None
    try:
        bufs = [make_buf(fd), make_buf(fd)]
        if a.label:
            for b in bufs:
                for k, line in enumerate(a.label.split("/")):
                    draw_text(b, line, 500, 420 + k * (DH + 80), clear=False)
        if new_mode is not None:
            for b in bufs:
                draw_text(b, f"{rate(new_mode):05.1f}" if rate(new_mode) >= 99.95 else f"{rate(new_mode):05.2f}")
        draw_band(bufs[0], 0)
        conn = (c_u32 * 1)(a.connector)
        # first scan-out of our buffer with the ORIGINAL mode, so the apply-mode step is a clean change
        if drm.drmModeSetCrtc(fd, a.crtc, bufs[0].fb.value, 0, 0, conn, 1, ctypes.byref(orig_mode)) != 0:
            raise RuntimeError(f"SetCrtc (original mode) failed: {err()}")
        state["crtc_set"] = True
        front = 0

        if new_mode is not None:
            rc = drm.drmModeSetCrtc(fd, a.crtc, bufs[front].fb.value, 0, 0, conn, 1, ctypes.byref(new_mode))
            print(f"drmModeSetCrtc(new mode) -> {rc}" + ("" if rc == 0 else f" {err()}"))
            state["mode_changed"] = True
            if rc != 0:
                errors.append("SetCrtc new mode failed")
        for n, v in prop_plan:
            rc = drm.drmModeObjectSetProperty(fd, a.crtc, OBJ_CRTC, ids[n], v)
            e = "" if rc == 0 else " " + err()
            print(f"drmModeObjectSetProperty({n!r}, id {ids[n]}, {v}) -> {rc}{e}")
            state["props_touched"] = True
            if rc != 0:
                errors.append(f"set {n}={v}: rc {rc}{e}")

        regs = Regs() if phases else None
        if regs:
            state["regs"] = regs
            if regs.orig_v >> 16 != orig_mode.vtotal:
                raise RuntimeError(f"VOP vtotal {regs.orig_v >> 16} != mode vtotal {orig_mode.vtotal}")
        phase_i, phase_end, phase_log = -1, 0.0, []
        start = time.monotonic()
        end = start + a.seconds
        n = 0
        prev_seq = prev_t = None
        skip = 10
        while not stop["flag"] and time.monotonic() < end:
            vbr = wait_vblank(fd, vtype)
            if vbr is None:
                errors.append(f"WaitVBlank: {err()}")
                if len(errors) > 20:
                    break
                continue
            seq, t = vbr
            if regs and time.monotonic() >= phase_end and phase_i + 1 < len(phases):
                phase_i += 1
                secs, vt = phases[phase_i]
                regs.set_vtotal(vt)
                hz = orig_mode.clock * 1000.0 / (orig_mode.htotal * vt)
                label = f"{hz:05.2f}"
                for b in bufs:
                    draw_text(b, label)
                phase_end = time.monotonic() + secs
                phase_log.append([label, seq, t, None, None])
                if len(phase_log) > 1:
                    phase_log[-2][3], phase_log[-2][4] = seq, t
            if first_seq is None:
                first_seq, first_t = seq, t
            if prev_seq is not None and seq != prev_seq:
                dseq = (seq - prev_seq) & 0xffffffff
                if first_seq is not None and frames > skip:
                    intervals.append((t - prev_t) / dseq)
            prev_seq, prev_t = seq, t
            last_seq, last_t = seq, t
            n += 1
            back = 1 - front
            if not a.static:
                draw_band(bufs[back], (n * a.step) % H)
            rc = drm.drmModePageFlip(fd, a.crtc, bufs[back].fb.value, 0, None)
            if rc != 0:
                e1 = err()
                wait_vblank(fd, vtype)
                rc = drm.drmModePageFlip(fd, a.crtc, bufs[back].fb.value, 0, None)
                if rc != 0:
                    errors.append(f"PageFlip frame {n}: first {e1}, retry {err()}")
                    continue
            front = back
            frames += 1
    except Exception as ex:
        errors.append(f"exception: {ex!r}")
        print(f"error: {ex!r}")
    finally:
        # ---- restore, always ----
        try:
            if state.get("regs"):
                state["regs"].restore()
                print("restored registers")
            if state["props_touched"]:
                for n in ["VRR_ENABLED", "variable refresh rate", "min refresh rate", "max refresh rate"]:
                    rc = drm.drmModeObjectSetProperty(fd, a.crtc, OBJ_CRTC, ids[n], restore_vals[n])
                    print(f"restore {n}={restore_vals[n]} -> {rc}" + ("" if rc == 0 else " " + err()))
            if state["crtc_set"]:
                conn = (c_u32 * 1)(a.connector)
                fb = orig_fb if orig_fb else (bufs[0].fb.value if bufs else 0)
                rc = drm.drmModeSetCrtc(fd, a.crtc, fb, 0, 0, conn, 1, ctypes.byref(orig_mode))
                if rc != 0 and bufs:
                    print(f"restore SetCrtc with original fb failed ({err()}); using our own fb")
                    rc = drm.drmModeSetCrtc(fd, a.crtc, bufs[0].fb.value, 0, 0, conn, 1, ctypes.byref(orig_mode))
                print(f"restore mode -> {rc}" + ("" if rc == 0 else " " + err()))
        finally:
            for b in bufs:
                free_buf(fd, b)
            drm.drmDropMaster(fd)
            print("restored")

    # ---- report ----
    print("--- results ---")
    if intervals:
        mean = statistics.mean(intervals)
        sd = statistics.pstdev(intervals)
        print(f"vblank interval over {len(intervals)} samples (first 10 skipped): "
              f"mean {mean*1000:.4f} ms, min {min(intervals)*1000:.4f}, max {max(intervals)*1000:.4f}, stdev {sd*1000:.4f} ms")
        print(f"measured rate (mean interval): {1.0/mean:.3f} Hz")
    if first_seq is not None and last_seq is not None and last_seq != first_seq:
        span = (last_seq - first_seq) & 0xffffffff
        print(f"measured rate (whole run, {span} vblanks over {last_t-first_t:.3f} s): {span/(last_t-first_t):.3f} Hz")
        vblanks = span + 1
        print(f"frames flipped: {frames}, vblanks seen: {vblanks}, dropped: {max(0, vblanks - frames)}")
    if a.method == "inplace":
        if phase_log and phase_log[-1][3] is None:
            phase_log[-1][3], phase_log[-1][4] = last_seq, last_t
        for label, s0, t0, s1, t1 in phase_log:
            if s1 is not None and t1 and t1 > t0:
                print(f"phase {label}: measured {((s1 - s0) & 0xffffffff) / (t1 - t0):.3f} Hz over {t1 - t0:.1f} s")
    print(f"errors: {len(errors)}")
    for e in errors[:20]:
        print("  " + e)

if __name__ == "__main__":
    main()
