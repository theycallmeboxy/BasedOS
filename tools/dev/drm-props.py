#!/usr/bin/env python3
# drm-props.py: list the DRM CRTCs, connectors and planes with their properties and the
# current mode timing. Read-only: needs no DRM master. Run with BASEDOS_DRM_ROTATE_DISABLE=1
# so the rotation library reports the real (portrait) mode.
import ctypes, ctypes.util, sys

drm = ctypes.CDLL("libdrm.so.2")
u32p = ctypes.POINTER(ctypes.c_uint32)

class ModeInfo(ctypes.Structure):
    _fields_ = [("clock", ctypes.c_uint32),
                ("hdisplay", ctypes.c_uint16), ("hsync_start", ctypes.c_uint16),
                ("hsync_end", ctypes.c_uint16), ("htotal", ctypes.c_uint16), ("hskew", ctypes.c_uint16),
                ("vdisplay", ctypes.c_uint16), ("vsync_start", ctypes.c_uint16),
                ("vsync_end", ctypes.c_uint16), ("vtotal", ctypes.c_uint16), ("vscan", ctypes.c_uint16),
                ("vrefresh", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("type", ctypes.c_uint32),
                ("name", ctypes.c_char * 32)]

class Res(ctypes.Structure):
    _fields_ = [("count_fbs", ctypes.c_int), ("fbs", u32p),
                ("count_crtcs", ctypes.c_int), ("crtcs", u32p),
                ("count_connectors", ctypes.c_int), ("connectors", u32p),
                ("count_encoders", ctypes.c_int), ("encoders", u32p),
                ("min_width", ctypes.c_uint32), ("max_width", ctypes.c_uint32),
                ("min_height", ctypes.c_uint32), ("max_height", ctypes.c_uint32)]

class Crtc(ctypes.Structure):
    _fields_ = [("crtc_id", ctypes.c_uint32), ("buffer_id", ctypes.c_uint32),
                ("x", ctypes.c_uint32), ("y", ctypes.c_uint32),
                ("width", ctypes.c_uint32), ("height", ctypes.c_uint32),
                ("mode_valid", ctypes.c_int), ("mode", ModeInfo), ("gamma_size", ctypes.c_int)]

class Conn(ctypes.Structure):
    _fields_ = [("connector_id", ctypes.c_uint32), ("encoder_id", ctypes.c_uint32),
                ("connector_type", ctypes.c_uint32), ("connector_type_id", ctypes.c_uint32),
                ("connection", ctypes.c_int), ("mmWidth", ctypes.c_uint32), ("mmHeight", ctypes.c_uint32),
                ("subpixel", ctypes.c_int), ("count_modes", ctypes.c_int), ("modes", ctypes.POINTER(ModeInfo)),
                ("count_props", ctypes.c_int), ("props", u32p), ("prop_values", ctypes.POINTER(ctypes.c_uint64)),
                ("count_encoders", ctypes.c_int), ("encoders", u32p)]

class PlaneRes(ctypes.Structure):
    _fields_ = [("count_planes", ctypes.c_uint32), ("planes", u32p)]

class ObjProps(ctypes.Structure):
    _fields_ = [("count_props", ctypes.c_uint32), ("props", u32p),
                ("prop_values", ctypes.POINTER(ctypes.c_uint64))]

class Enum(ctypes.Structure):
    _fields_ = [("value", ctypes.c_uint64), ("name", ctypes.c_char * 32)]

class Prop(ctypes.Structure):
    _fields_ = [("prop_id", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("name", ctypes.c_char * 32),
                ("count_values", ctypes.c_int), ("values", ctypes.POINTER(ctypes.c_uint64)),
                ("count_enums", ctypes.c_int), ("enums", ctypes.POINTER(Enum)),
                ("count_blobs", ctypes.c_int), ("blob_ids", u32p)]

drm.drmModeGetResources.restype = ctypes.POINTER(Res)
drm.drmModeGetCrtc.restype = ctypes.POINTER(Crtc)
drm.drmModeGetConnector.restype = ctypes.POINTER(Conn)
drm.drmModeGetPlaneResources.restype = ctypes.POINTER(PlaneRes)
drm.drmModeObjectGetProperties.restype = ctypes.POINTER(ObjProps)
drm.drmModeGetProperty.restype = ctypes.POINTER(Prop)

OBJ = {"crtc": 0xcccccccc, "connector": 0xc0c0c0c0, "plane": 0xeeeeeeee}

def mode_str(m):
    rate = m.clock * 1000.0 / (m.htotal * m.vtotal) if m.htotal and m.vtotal else 0
    return (f"{m.name.decode()} clock={m.clock}kHz h={m.hdisplay}/{m.hsync_start}/{m.hsync_end}/{m.htotal} "
            f"v={m.vdisplay}/{m.vsync_start}/{m.vsync_end}/{m.vtotal} vrefresh={m.vrefresh} "
            f"-> {rate:.3f} Hz flags=0x{m.flags:x} type=0x{m.type:x}")

def props(fd, oid, kind):
    p = drm.drmModeObjectGetProperties(fd, oid, OBJ[kind])
    if not p:
        return
    for i in range(p.contents.count_props):
        pr = drm.drmModeGetProperty(fd, p.contents.props[i])
        if not pr:
            continue
        c = pr.contents
        extra = ""
        if c.count_values and (c.flags & (1 << 1)):  # DRM_MODE_PROP_RANGE
            extra = f" range[{c.values[0]}..{c.values[1]}]"
        if c.count_enums:
            extra = " enum{" + ",".join(f"{c.enums[j].value}={c.enums[j].name.decode()}" for j in range(c.count_enums)) + "}"
        print(f"    {c.name.decode():28s} id={c.prop_id} val={p.contents.prop_values[i]} flags=0x{c.flags:x}{extra}")

_dev = open(sys.argv[1] if len(sys.argv) > 1 else "/dev/dri/card0", "rb+", buffering=0)
fd = _dev.fileno()
drm.drmSetClientCap(fd, 2, 1)  # DRM_CLIENT_CAP_UNIVERSAL_PLANES
drm.drmSetClientCap(fd, 3, 1)  # DRM_CLIENT_CAP_ATOMIC (to list atomic-only props)
r = drm.drmModeGetResources(fd).contents
for i in range(r.count_crtcs):
    cid = r.crtcs[i]
    c = drm.drmModeGetCrtc(fd, cid).contents
    print(f"CRTC {cid}: fb={c.buffer_id} {c.width}x{c.height} mode_valid={c.mode_valid}")
    if c.mode_valid:
        print("    mode: " + mode_str(c.mode))
    props(fd, cid, "crtc")
for i in range(r.count_connectors):
    k = drm.drmModeGetConnector(fd, r.connectors[i]).contents
    print(f"CONNECTOR {k.connector_id}: type={k.connector_type} connection={k.connection} modes={k.count_modes}")
    for j in range(k.count_modes):
        print("    mode: " + mode_str(k.modes[j]))
    props(fd, k.connector_id, "connector")
pr = drm.drmModeGetPlaneResources(fd).contents
for i in range(pr.count_planes):
    print(f"PLANE {pr.planes[i]}")
    props(fd, pr.planes[i], "plane")
