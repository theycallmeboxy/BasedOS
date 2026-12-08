#!/usr/bin/env python3
"""The eMMC diagram in docs/how-it-works.md: docs/img/emmc-basedos.svg.

  python tools/site/emmc_diagrams.py        (standard library only)

Each row is a real path on the 350H Ultra's eMMC, in the region that holds it; a folder's rows
are indented under it. Kinds: "stock" (stock's, BasedOS doesn't use it), "used" (stock's, used in
place by BasedOS), "new" (added by BasedOS) and "moved" (stock's, renamed; put back on uninstall).
"""
import html
import os

HERE = os.path.dirname(os.path.abspath(__file__))
IMG = os.path.join(os.path.dirname(os.path.dirname(HERE)), "docs", "img")

# (region, [(indent, path, description, kind)])
REGIONS = [
    ("Bootloader area (before partition 1)", [
        (0, "MBR", "partition table", "stock"),
        (0, "idbloader", "first-stage loader", "used"),
        (0, "U-Boot", "bootloader: runs boot.scr", "used"),
    ]),
    ("Partition 1  ·  FAT  ·  /flash", [
        (0, "Image", "kernel", "used"),
        (0, "rk3576-gkd-atom*.dtb", "device trees (3 files)", "used"),
        (0, "SYSTEM", "system image: drivers, firmware", "used"),
        (0, "boot.scr", "BasedOS's boot script", "new"),
        (0, "boot.scr.stock", "stock's boot script", "moved"),
        (0, "basedos/", "BasedOS", "new"),
        (1, "initrd.uimg", "startup image", "new"),
        (1, "rootfs.squashfs", "the system, read-only", "new"),
    ]),
    ("Partition 2  ·  ext4  ·  /storage", [
        (0, ".cache/connman/", "saved Wi-Fi networks", "used"),
        (0, ".config/", "settings", "stock"),
        (0, "games-internal/roms/ports/", "stock's Ports", "stock"),
        (1, "BasedOS Manager.sh", "the BasedOS Manager entry", "new"),
        (0, "roms/ports/", "stock's Ports, games on a card", "stock"),
        (1, "BasedOS Manager.sh", "the BasedOS Manager entry", "new"),
        (0, "basedos-data/", "BasedOS's settings and state", "new"),
        (1, "etc/", "accounts", "new"),
        (1, "ssh/", "SSH host keys", "new"),
        (1, "basedos.log", "log", "new"),
        (0, "...", "the rest of stock's files", "stock"),
    ]),
]

PILL = {"used": "used in place", "new": "new", "moved": "renamed"}
KEY = [("stock", "stock's, not used by BasedOS"), ("used", "stock's, used in place by BasedOS"),
       ("new", "added by BasedOS"), ("moved", "stock's, renamed (put back on uninstall)")]

W, PAD, ROW, GAP, HEAD, INDENT, DESC_X = 760, 16, 24, 4, 32, 26, 300

STYLE = """
  text { font-family: ui-monospace, "Cascadia Mono", "SF Mono", Menlo, Consolas, monospace; }
  .bg { fill: #000; }
  .region { fill: #0a0a0a; stroke: #303030; stroke-width: 1.5; }
  .head { fill: #f2f2f2; font-size: 13.5px; font-weight: 600; }
  .title { fill: #ffc857; font-size: 15px; font-weight: 600; }
  .n { font-size: 12.5px; font-weight: 600; }
  .d { font-size: 11.5px; }
  .p { font-size: 10.5px; font-weight: 700; letter-spacing: 0.04em; }
  .r-stock { fill: #141414; stroke: #2e2e2e; }
  .r-stock-n { fill: #bdbdbd; } .r-stock-d { fill: #7a7a7a; }
  .r-used { fill: #102018; stroke: #39ff7a; stroke-width: 1.5; stroke-dasharray: 5 3; }
  .r-used-n { fill: #e6ffee; } .r-used-d { fill: #9fdcb3; }
  .r-new { fill: #102018; stroke: #39ff7a; stroke-width: 1.5; }
  .r-new-n { fill: #e6ffee; } .r-new-d { fill: #9fdcb3; }
  .r-moved { fill: #201a0a; stroke: #ffc857; stroke-width: 1.5; }
  .r-moved-n { fill: #fff3d6; } .r-moved-d { fill: #dcc48f; }
  .pill-used { fill: none; stroke: #39ff7a; } .pill-used-t { fill: #39ff7a; }
  .pill-new { fill: none; stroke: #39ff7a; } .pill-new-t { fill: #39ff7a; }
  .pill-moved { fill: none; stroke: #ffc857; } .pill-moved-t { fill: #ffc857; }
  .tree { stroke: #4a4a4a; stroke-width: 1.5; fill: none; }
"""


def esc(s):
    return html.escape(s, quote=True)


def draw():
    out, y = [], 16
    title = "eMMC with BasedOS"
    out.append('<text class="title" x="%d" y="%d">%s</text>' % (PAD, y + 14, esc(title)))
    y += 30
    for name, rows in REGIONS:
        h = HEAD + len(rows) * (ROW + GAP) + 8
        out.append('<rect class="region" x="%d" y="%d" width="%d" height="%d"/>' % (PAD, y, W - 2 * PAD, h))
        out.append('<text class="head" x="%d" y="%d">%s</text>' % (PAD + 12, y + 21, esc(name)))
        ry = y + HEAD
        parent_y = None
        for indent, path, desc, kind in rows:
            x = PAD + 12 + indent * INDENT
            if indent == 0:
                parent_y = ry
            else:  # the tree line from the folder above
                tx = PAD + 12 + 10
                out.append('<path class="tree" d="M%d %d V%d H%d"/>' % (tx, parent_y + ROW, ry + ROW // 2, x))
            w = W - PAD - 12 - x
            out.append('<rect class="r-%s" x="%d" y="%d" width="%d" height="%d"/>' % (kind, x, ry, w, ROW))
            out.append('<text class="n r-%s-n" x="%d" y="%d">%s</text>' % (kind, x + 10, ry + 16, esc(path)))
            out.append('<text class="d r-%s-d" x="%d" y="%d">%s</text>' % (kind, DESC_X, ry + 16, esc(desc)))
            if kind in PILL:
                label = PILL[kind].upper()
                pw = len(label) * 7 + 14
                px = x + w - pw - 6
                out.append('<rect class="pill-%s" x="%d" y="%d" width="%d" height="16" rx="8"/>' % (kind, px, ry + 4, pw))
                out.append('<text class="p pill-%s-t" x="%d" y="%d" text-anchor="middle">%s</text>'
                           % (kind, px + pw // 2, ry + 16, label))
            ry += ROW + GAP
        y += h + 14
    y += 4
    for i, (kind, label) in enumerate(KEY):
        kx, ky = PAD + (i % 2) * 360, y + (i // 2) * 26
        out.append('<rect class="r-%s" x="%d" y="%d" width="28" height="16"/>' % (kind, kx, ky))
        out.append('<text class="d r-stock-n" x="%d" y="%d">%s</text>' % (kx + 38, ky + 12, esc(label)))
    y += 2 * 26
    h = y + 8
    desc = ("The 350H Ultra's eMMC with BasedOS installed. Stock's bootloader, kernel, device trees, system image "
            "and saved Wi-Fi networks are used in place. BasedOS adds its boot script, its basedos folder, the BasedOS "
            "Manager entry in Ports and its data folder; stock's boot script is renamed boot.scr.stock and put back on uninstall.")
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" viewBox="0 0 %d %d" role="img" aria-labelledby="t d">\n'
            '<title id="t">%s</title>\n<desc id="d">%s</desc>\n<style>%s</style>\n'
            '<rect class="bg" width="%d" height="%d"/>\n%s\n</svg>\n'
            % (W, W, h, esc(title), esc(desc), STYLE, W, h, "\n".join(out)))


def main():
    os.makedirs(IMG, exist_ok=True)
    open(os.path.join(IMG, "emmc-basedos.svg"), "w", encoding="utf-8", newline="\n").write(draw())
    print("docs/img/emmc-basedos.svg")


if __name__ == "__main__":
    main()
