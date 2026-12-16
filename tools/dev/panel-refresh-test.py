#!/usr/bin/env python3
# panel-refresh-test.py: step the 350H Ultra panel refresh rate with the d-pad and watch
# how far the panel will go. Developer test app (spruce app, see panel-refresh-test-app/).
#
#   d-pad up/down      vtotal -1 / +1   (faster / slower, about 0.036 Hz per step)
#   d-pad right/left   htotal -2 / +2   (faster / slower)
#   hold               repeats after 0.4 s, every 0.08 s
#   A                  back to stock (1714 x 1650, 60.010 Hz)
#   B                  quit (everything restored)
#   no button for 180 s: quits by itself
#
# Screen (landscape view), lower right of the picture, three lines of digits:
#   one bar  : target rate from htotal x vtotal
#   two bars : measured rate from vblank timestamps (last ~1 s, updated once a second)
#   no bar   : "htotal vtotal"
# Registers are written through /dev/mem right after a vblank, and always restored on exit.
# Hidden: --selftest runs a scripted sequence without buttons and prints the rates.
import ctypes, errno, mmap, os, signal, struct, sys, time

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

class VBReq(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint32), ("sequence", ctypes.c_uint32), ("signal", ctypes.c_ulong)]

class VBRep(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint32), ("sequence", ctypes.c_uint32),
                ("tval_sec", ctypes.c_long), ("tval_usec", ctypes.c_long)]

class VBlank(ctypes.Union):
    _fields_ = [("request", VBReq), ("reply", VBRep)]

class CreateDumb(ctypes.Structure):
    _fields_ = [("height", ctypes.c_uint32), ("width", ctypes.c_uint32), ("bpp", ctypes.c_uint32),
                ("flags", ctypes.c_uint32), ("handle", ctypes.c_uint32), ("pitch", ctypes.c_uint32),
                ("size", ctypes.c_uint64)]

class MapDumb(ctypes.Structure):
    _fields_ = [("handle", ctypes.c_uint32), ("pad", ctypes.c_uint32), ("offset", ctypes.c_uint64)]

class DestroyDumb(ctypes.Structure):
    _fields_ = [("handle", ctypes.c_uint32)]

def _IOWR(nr, size):
    return (3 << 30) | (size << 16) | (ord('d') << 8) | nr

IOCTL_CREATE_DUMB = _IOWR(0xB2, ctypes.sizeof(CreateDumb))
IOCTL_MAP_DUMB = _IOWR(0xB3, ctypes.sizeof(MapDumb))
IOCTL_DESTROY_DUMB = _IOWR(0xB4, ctypes.sizeof(DestroyDumb))

VBLANK_RELATIVE = 1
VBLANK_HIGH_CRTC_SHIFT = 1
VBLANK_HIGH_CRTC_MASK = 0x3e
VBLANK_SECONDARY = 0x20000000

W, H = 1440, 1600
BAND_H = 48
BAND_COLS = 900                       # band only in panel columns 0..899 (landscape Y < 900)
DARK, WHITE = 0x30, 0xFF
CARD, CRTC_ID, CONN_ID = "/dev/dri/card0", 73, 179
INPUT = "/dev/input/event3"

PIXCLK = 169715000.0
STOCK_H, STOCK_V = 1714, 1650
STOCK_VREG, STOCK_HREG, STOCK_VFP, STOCK_HLINE = 0x0672000a, 0x06b2001e, 30, 0x02ca2a9d
V_MIN, V_MAX, H_MIN, H_MAX = 1621, 8191, 1595, 4000
IDLE_QUIT = 180.0

drm = ctypes.CDLL("libdrm.so.2", use_errno=True)
c_int, c_u32, c_vp = ctypes.c_int, ctypes.c_uint32, ctypes.c_void_p
drm.drmModeGetResources.restype = ctypes.POINTER(Res)
drm.drmModeGetResources.argtypes = [c_int]
drm.drmModeGetCrtc.restype = ctypes.POINTER(Crtc)
drm.drmModeGetCrtc.argtypes = [c_int, c_u32]
drm.drmModeSetCrtc.argtypes = [c_int, c_u32, c_u32, c_u32, c_u32, c_vp, c_int, c_vp]
drm.drmModePageFlip.argtypes = [c_int, c_u32, c_u32, c_u32, c_vp]
drm.drmModeAddFB.argtypes = [c_int, c_u32, c_u32, ctypes.c_uint8, ctypes.c_uint8, c_u32, c_u32, c_vp]
drm.drmModeRmFB.argtypes = [c_int, c_u32]
drm.drmWaitVBlank.argtypes = [c_int, c_vp]
drm.drmIoctl.argtypes = [c_int, ctypes.c_ulong, c_vp]
drm.drmSetMaster.argtypes = [c_int]
drm.drmDropMaster.argtypes = [c_int]

def err():
    e = ctypes.get_errno()
    return f"errno {e} ({errno.errorcode.get(e, '?')}: {os.strerror(e)})"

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
    b.text = {}                        # line index -> text currently drawn
    md = MapDumb(handle=b.handle)
    if drm.drmIoctl(fd, IOCTL_MAP_DUMB, ctypes.byref(md)) != 0:
        raise RuntimeError(f"MAP_DUMB failed: {err()}")
    b.mm = mmap.mmap(fd, b.size, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=md.offset)
    b.cbuf = ctypes.c_char.from_buffer(b.mm)
    b.addr = ctypes.addressof(b.cbuf)
    if drm.drmModeAddFB(fd, W, H, 24, 32, b.pitch, b.handle, ctypes.byref(b.fb)) != 0:
        raise RuntimeError(f"AddFB failed: {err()}")
    ctypes.memset(b.addr, DARK, b.size)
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

BAND_BYTES = BAND_COLS * 4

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

# ---- registers through /dev/mem ----
VOP_BASE, VOP_HTOTAL, VOP_VTOTAL, VOP_CFG_DONE = 0x27d00000, 0xc48, 0xc50, 0x000
DSI_BASE, DSI_HLINE, DSI_VFP = 0x27d80000, 0x31c, 0x33c

class Regs:
    def __init__(self):
        fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
        self.vop = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=VOP_BASE)
        self.dsi = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=DSI_BASE)
        self.orig = (self.rd(self.vop, VOP_VTOTAL), self.rd(self.vop, VOP_HTOTAL),
                     self.rd(self.dsi, DSI_VFP), self.rd(self.dsi, DSI_HLINE))
    @staticmethod
    def rd(m, o): return struct.unpack_from("<I", m, o)[0]
    @staticmethod
    def wr(m, o, v): struct.pack_into("<I", m, o, v)
    def stock_ok(self):
        return self.orig == (STOCK_VREG, STOCK_HREG, STOCK_VFP, STOCK_HLINE)
    def set_timing(self, ht, vt):
        self.wr(self.vop, VOP_HTOTAL, (ht << 16) | (STOCK_HREG & 0xffff))
        self.wr(self.dsi, DSI_HLINE, int(round(STOCK_HLINE * ht / float(STOCK_H))))
        self.wr(self.vop, VOP_VTOTAL, (vt << 16) | 0x8000 | (STOCK_VREG & 0x7fff))
        self.wr(self.dsi, DSI_VFP, STOCK_VFP + (vt - STOCK_V))
        self.wr(self.vop, VOP_CFG_DONE, (1 << 16) | 1)
    def restore(self):
        self.wr(self.vop, VOP_HTOTAL, STOCK_HREG)
        self.wr(self.dsi, DSI_HLINE, STOCK_HLINE)
        self.wr(self.vop, VOP_VTOTAL, STOCK_VREG | 0x8000)
        self.wr(self.dsi, DSI_VFP, STOCK_VFP)
        self.wr(self.vop, VOP_CFG_DONE, (1 << 16) | 1)
        self.wr(self.vop, VOP_VTOTAL, STOCK_VREG)
        self.wr(self.vop, VOP_CFG_DONE, (1 << 16) | 1)

# ---- seven-segment text in the landscape picture: panel x = Y, panel y = H - 1 - X ----
SEG = {"0": "abcdef", "1": "bc", "2": "abged", "3": "abgcd", "4": "fgbc", "5": "afgcd",
       "6": "afgedc", "7": "abc", "8": "abcdefg", "9": "abcdfg", " ": ""}
DW, DH, T = 70, 120, 14
STRIDE = DW + 22
LINE_Y = [920, 1080, 1240]            # landscape Y of each line (all >= 900)
TEXT_X = 140                          # landscape X of the first digit; markers sit left of it

def land_rect(b, x0, y0, x1, y1, color):
    for X in range(x0, x1):
        ctypes.memset(b.addr + (H - 1 - X) * b.pitch + y0 * 4, color, (y1 - y0) * 4)

def draw_markers(b):
    mid = DH // 2
    land_rect(b, 40, LINE_Y[0] + mid - T // 2, 100, LINE_Y[0] + mid + T // 2, WHITE)
    for dy in (-18, 18):
        land_rect(b, 40, LINE_Y[1] + mid + dy - T // 2, 100, LINE_Y[1] + mid + dy + T // 2, WHITE)

def draw_line(b, idx, text):
    if b.text.get(idx) == text:
        return
    y = LINE_Y[idx]
    land_rect(b, TEXT_X - 10, y - 10, W + 160, y + DH + 10, DARK)
    x = TEXT_X
    for ch in text:
        if ch == ".":
            land_rect(b, x, y + DH - T, x + T, y + DH, WHITE)
            x += T + 14
            continue
        for sg in SEG[ch]:
            r = {"a": (0, 0, DW, T), "b": (DW - T, 0, DW, DH // 2), "c": (DW - T, DH // 2, DW, DH),
                 "d": (0, DH - T, DW, DH), "e": (0, DH // 2, T, DH), "f": (0, 0, T, DH // 2),
                 "g": (0, DH // 2 - T // 2, DW, DH // 2 + T // 2)}[sg]
            land_rect(b, x + r[0], y + r[1], x + r[2], y + r[3], WHITE)
        x += STRIDE
    b.text[idx] = text

# ---- vblank ----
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

# ---- input ----
EV = struct.Struct("llHHi")
K_UP, K_DOWN, K_LEFT, K_RIGHT, K_A, K_B = 544, 545, 546, 547, 305, 304
DPAD = {K_UP: (0, -1), K_DOWN: (0, 1), K_RIGHT: (-2, 0), K_LEFT: (2, 0)}

def rate(ht, vt):
    return PIXCLK / (ht * vt)

def main():
    selftest = "--selftest" in sys.argv
    if os.environ.get("BASEDOS_DRM_ROTATE_DISABLE") != "1":
        os.execvpe(sys.executable, [sys.executable] + sys.argv, dict(os.environ, BASEDOS_DRM_ROTATE_DISABLE="1"))

    regs = Regs()
    if not regs.stock_ok():
        sys.exit("refusing to run: registers are not at the expected stock values: "
                 + " ".join(f"0x{v:08x}" for v in regs.orig)
                 + f" (expected 0x{STOCK_VREG:08x} 0x{STOCK_HREG:08x} {STOCK_VFP} 0x{STOCK_HLINE:08x})")

    infd = -1
    if not selftest:
        infd = os.open(INPUT, os.O_RDONLY | os.O_NONBLOCK)

    f_main = open(CARD, "rb+", buffering=0)       # the one and only card fd
    fd = f_main.fileno()
    res = drm.drmModeGetResources(fd)
    if not res:
        sys.exit(f"drmModeGetResources failed: {err()}")
    crtcs = [res.contents.crtcs[i] for i in range(res.contents.count_crtcs)]
    if CRTC_ID not in crtcs:
        sys.exit(f"CRTC {CRTC_ID} not found in {crtcs}")
    vtype = vblank_type(crtcs.index(CRTC_ID))
    cp = drm.drmModeGetCrtc(fd, CRTC_ID)
    if not cp or not cp.contents.mode_valid:
        sys.exit("CRTC has no valid current mode (is the display up?)")
    orig_fb = cp.contents.buffer_id
    orig_mode = ModeInfo()
    ctypes.memmove(ctypes.byref(orig_mode), ctypes.byref(cp.contents.mode), ctypes.sizeof(ModeInfo))
    if orig_mode.htotal != STOCK_H or orig_mode.vtotal != STOCK_V:
        sys.exit(f"refusing to run: mode is {orig_mode.htotal}x{orig_mode.vtotal}, expected {STOCK_H}x{STOCK_V}")
    if drm.drmSetMaster(fd) != 0:
        sys.exit(f"drmSetMaster failed ({err()}): another program holds DRM master (the frontend?)")

    stop = {"flag": False}
    def on_sig(sig, frm):
        stop["flag"] = True
    signal.signal(signal.SIGINT, on_sig)
    signal.signal(signal.SIGTERM, on_sig)

    bufs, crtc_set, touched = [], False, False
    n = frames = 0
    cur = {"h": STOCK_H, "v": STOCK_V}
    errors = []
    try:
        bufs = [make_buf(fd), make_buf(fd)]
        for b in bufs:
            draw_markers(b)
            draw_band(b, 0)
        conn = (c_u32 * 1)(CONN_ID)
        if drm.drmModeSetCrtc(fd, CRTC_ID, bufs[0].fb.value, 0, 0, conn, 1, ctypes.byref(orig_mode)) != 0:
            raise RuntimeError(f"SetCrtc failed: {err()}")
        crtc_set = True
        front = 0

        held = {}                    # code -> [next repeat time]
        pending = []                 # actions: ("step", dh, dv) or ("stock",)
        last_press = time.monotonic()
        win = []                     # (seq, t) vblank samples of the current ~1 s window
        measured = rate(STOCK_H, STOCK_V)
        last_upd = time.monotonic()

        steps = [(3.0, STOCK_H, STOCK_V, "stock"), (3.0, STOCK_H, 1621, "vtotal 1621"),
                 (3.0, 1650, STOCK_V, "htotal 1650"), (3.0, STOCK_H, STOCK_V, "stock again")]
        step_i, step_end, step_info, step_samples = -1, 0.0, None, []

        def finish_step():
            if step_info is None:
                return
            ss = [s for s in step_samples if s[2] >= step_info[1] + 0.8]
            m = "n/a"
            if len(ss) > 5 and ss[-1][1] > ss[0][1]:
                m = f"{((ss[-1][0] - ss[0][0]) & 0xffffffff) / (ss[-1][1] - ss[0][1]):.3f}"
            print(f"step {step_info[0]}: target {rate(step_info[2], step_info[3]):.3f} Hz, measured {m} Hz "
                  f"(htotal {step_info[2]} vtotal {step_info[3]})", flush=True)

        while not stop["flag"]:
            vbr = wait_vblank(fd, vtype)
            if vbr is None:
                errors.append(f"WaitVBlank: {err()}")
                if len(errors) > 20:
                    break
                continue
            seq, t = vbr
            now = time.monotonic()

            # input
            if infd >= 0:
                while True:
                    try:
                        data = os.read(infd, EV.size * 32)
                    except BlockingIOError:
                        break
                    except OSError:
                        break
                    if not data:
                        break
                    for off in range(0, len(data) - EV.size + 1, EV.size):
                        _s, _u, typ, code, val = EV.unpack_from(data, off)
                        if typ != 1:
                            continue
                        if val == 1:
                            last_press = now
                            if code == K_B:
                                stop["flag"] = True
                            elif code == K_A:
                                pending.append(("stock",))
                            elif code in DPAD:
                                pending.append(("step",) + DPAD[code])
                                held[code] = now + 0.4
                        elif val == 0:
                            held.pop(code, None)
                for code, nxt in list(held.items()):
                    if now >= nxt:
                        pending.append(("step",) + DPAD[code])
                        held[code] = now + 0.08
                if now - last_press > IDLE_QUIT:
                    stop["flag"] = True

            # selftest script
            if selftest and now >= step_end:
                finish_step()
                step_i += 1
                if step_i >= len(steps):
                    break
                secs, sh, sv, name = steps[step_i]
                pending.append(("set", sh, sv))
                step_end = now + secs
                step_info = (name, now, sh, sv)
                step_samples = []
            if selftest:
                step_samples.append((seq, t, now))

            # apply right after the vblank
            if pending:
                h, v = cur["h"], cur["v"]
                for p in pending:
                    if p[0] == "stock":
                        h, v = STOCK_H, STOCK_V
                    elif p[0] == "set":
                        h, v = p[1], p[2]
                    else:
                        h += p[1]
                        v += p[2]
                    h = max(H_MIN, min(H_MAX, h))
                    v = max(V_MIN, min(V_MAX, v))
                pending = []
                if (h, v) != (cur["h"], cur["v"]):
                    touched = True
                    regs.set_timing(h, v)
                    cur["h"], cur["v"] = h, v
                    win = []
                    last_upd = now

            # measured rate over the last ~1 s
            win.append((seq, t))
            while len(win) > 2 and t - win[0][1] > 1.1:
                win.pop(0)
            if now - last_upd >= 1.0 and len(win) > 5 and win[-1][1] > win[0][1]:
                measured = ((win[-1][0] - win[0][0]) & 0xffffffff) / (win[-1][1] - win[0][1])
                last_upd = now

            n += 1
            back = 1 - front
            texts = (f"{rate(cur['h'], cur['v']):.2f}", f"{measured:.2f}", f"{cur['h']} {cur['v']}")
            for i, s in enumerate(texts):
                draw_line(bufs[back], i, s)
            draw_band(bufs[back], (n * 16) % H)
            rc = drm.drmModePageFlip(fd, CRTC_ID, bufs[back].fb.value, 0, None)
            if rc != 0:
                e1 = err()
                wait_vblank(fd, vtype)
                rc = drm.drmModePageFlip(fd, CRTC_ID, bufs[back].fb.value, 0, None)
                if rc != 0:
                    errors.append(f"PageFlip frame {n}: first {e1}, retry {err()}")
                    continue
            front = back
            frames += 1
            # keep the other buffer's text current too (cheap: only redraws when changed)
            for i, s in enumerate(texts):
                draw_line(bufs[front ^ 1], i, s)
    except Exception as ex:
        errors.append(f"exception: {ex!r}")
        print(f"error: {ex!r}", flush=True)
    finally:
        try:
            regs.restore()
            print("restored registers", flush=True)
            if crtc_set:
                conn = (c_u32 * 1)(CONN_ID)
                fb = orig_fb if orig_fb else (bufs[0].fb.value if bufs else 0)
                rc = drm.drmModeSetCrtc(fd, CRTC_ID, fb, 0, 0, conn, 1, ctypes.byref(orig_mode))
                if rc != 0 and bufs:
                    rc = drm.drmModeSetCrtc(fd, CRTC_ID, bufs[0].fb.value, 0, 0, conn, 1, ctypes.byref(orig_mode))
                print(f"restore mode -> {rc}", flush=True)
        finally:
            for b in bufs:
                free_buf(fd, b)
            drm.drmDropMaster(fd)
            print(f"restored; frames {frames}, errors {len(errors)}", flush=True)
            for e in errors[:10]:
                print("  " + e, flush=True)

if __name__ == "__main__":
    main()
