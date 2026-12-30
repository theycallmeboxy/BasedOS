#!/usr/bin/env python3
"""The boot sequence diagram in docs/how-it-works.md: docs/img/boot-flow.svg.

  python tools/site/boot_flow.py        (standard library only)

The steps run down the middle. A check's outcome sits on its branch, to the right when it ends
in stock (the "Boot stock OS" box on the far right) and to the left when BasedOS carries on. One
plain style throughout. Sources: initrd/boot.cmd, initrd/basedos/init (an update is put in place
before the stock version check, so "Install update" goes back to that check),
overlay/usr/sbin/frontend-session (its entry points, in its order).
"""
import html
import os

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(os.path.dirname(HERE)), "docs", "img", "boot-flow.svg")

LANE = 22                           # the line from "Reboot..." back up to the bootloader
LX, LW = 36, 206                    # outcomes on the left
MX, MW = 286, 320                   # the steps
OX, OW = 650, 160                   # outcomes on the right
RX, RW = 842, 130                   # the "Boot stock OS" box
W = RX + RW + 16
ROW, ROW_GAP = 22, 4

# A branch: (side, label on the arrow, outcome or None, where it goes after):
#   "stock" (the "Boot stock OS" box), "next" (the check below), "bootloader", or None.
# A step: (title, subtitle, [(row text, branch or None)], branch from the step itself or None)
STEPS = [
    ("Bootloader", "idbloader and U-Boot", [], None),
    ("boot.scr", "Loads kernel and initrd", [
        ("Stock boot flag?", ("right", "Yes", "Clear flag", "stock")),
    ], ("right", "Fails", "Run stock boot.scr", "stock")),
    ("Kernel", "Image and device trees", [], None),
    ("initrd", "Prechecks", [
        ("Pending uninstall job?", ("right", "Yes", "Uninstall BasedOS", "stock")),
        ("3 consecutive failures?", ("right", "Yes", "Change boot to stock", "stock")),
        ("Update pending?", ("left", "Yes", "Install update", "next")),
        ("Correct stock OS version?", ("right", "No", None, "stock")),
    ], None),
    ("BasedOS starts", "Mount SYSTEM read-only", [], None),
    ("Boot screen", "Check boot override keys", [
        ("Start held?", ("left", "Yes", "Reboot with stock boot flag", "bootloader")),
        ("Select held?", ("left", "Yes", "Maintenance menu", None)),
        ("New boot files?", ("left", "Yes", "Install and reboot", "bootloader")),
    ], None),
    ("Frontend", "First on the SD card; restarts if it exits", [
        ("1. System/frontend", None),
        ("2. System/launch_frontend.sh", None),
        ("3. spruce/scripts/runtime.sh", None),
        ("4. .tmp_update/updater", None),
    ], None),
]

STYLE = """
  text { font-family: ui-monospace, "Cascadia Mono", "SF Mono", Menlo, Consolas, monospace; }
  .bg { fill: #000; }
  .box { fill: #0a0a0a; stroke: #4a4a4a; stroke-width: 1.5; }
  .t { fill: #f2f2f2; font-size: 13px; font-weight: 600; }
  .s { fill: #9a9a9a; font-size: 11.5px; }
  .row { fill: #141414; stroke: #2e2e2e; }
  .rt { font-size: 11.5px; fill: #d6d6d6; }
  .out { fill: #141414; stroke: #4a4a4a; }
  .ot { fill: #d6d6d6; font-size: 11.5px; }
  .bl { font-size: 10.5px; fill: #8e8e8e; }
  .pill { fill: #141414; stroke: #8e8e8e; }
  .pill-t { fill: #f2f2f2; font-size: 12.5px; font-weight: 600; }
  .ln { stroke: #6a6a6a; stroke-width: 1.5; fill: none; }
  .ah { fill: #6a6a6a; }
"""


def esc(s):
    return html.escape(s, quote=True)


def head(out, x, y, d):
    """An arrowhead with its tip at (x, y), pointing d: "r", "l" or "d"."""
    shape = {"r": "l-7 -5 v10", "l": "l7 -5 v10", "d": "l-5 -7 h10"}[d]
    out.append('<path class="ah" d="M%d %d %s z"/>' % (x, y, shape))


def down(out, x, y0, y1):
    out.append('<path class="ln" d="M%d %d V%d"/>' % (x, y0, y1 - 6))
    head(out, x, y1, "d")


def arrow(out, y, x0, x1, label=None):
    """A level arrow from x0 to x1, either way."""
    tip = x1 - 7 if x1 > x0 else x1 + 7
    out.append('<path class="ln" d="M%d %d H%d"/>' % (x0, y, tip))
    head(out, x1, y, "r" if x1 > x0 else "l")
    if label:
        out.append('<text class="bl" x="%d" y="%d" text-anchor="middle">%s</text>' % ((x0 + x1) // 2, y - 5, esc(label)))


def outcome(out, x, w, y, text):
    out.append('<rect class="out" x="%d" y="%d" width="%d" height="%d"/>' % (x, y - ROW // 2, w, ROW))
    out.append('<text class="ot" x="%d" y="%d">%s</text>' % (x + 10, y + 4, esc(text)))


def branch(out, y, br, bootloader_y):
    """A check's branch at height y (the middle of its row). Returns the y of its arrow into the
    stock box, if it has one."""
    side, label, text, then = br
    if side == "right":
        if text is None:                      # straight to stock
            arrow(out, y, MX + MW, RX, label)
            return y
        arrow(out, y, MX + MW, OX, label)
        outcome(out, OX, OW, y, text)
        if then == "stock":
            arrow(out, y, OX + OW, RX)
            return y
        return None
    arrow(out, y, MX, LX + LW, label)
    outcome(out, LX, LW, y, text)
    if then == "next":                        # down, and back into the check below
        cx, ny = LX + LW // 2, y + ROW + ROW_GAP
        out.append('<path class="ln" d="M%d %d V%d H%d"/>' % (cx, y + ROW // 2, ny, MX + 12 - 7))
        head(out, MX + 12, ny, "r")
    elif then == "bootloader":                # out to the lane, up, and into the bootloader
        out.append('<path class="ln" d="M%d %d H%d V%d H%d"/>' % (LX, y, LANE, bootloader_y, MX - 7))
        head(out, MX, bootloader_y, "r")
    return None


def draw():
    out, cx = [], MX + MW // 2
    y = 16
    out.append('<rect class="pill" x="%d" y="%d" width="120" height="28" rx="14"/>' % (cx - 60, y))
    out.append('<text class="pill-t" x="%d" y="%d" text-anchor="middle">Power on</text>' % (cx, y + 19))
    y += 28
    to_stock, bootloader_y = [], None
    for title, sub, rows, br in STEPS:
        down(out, cx, y, y + 16)
        y += 16
        if bootloader_y is None:
            bootloader_y = y + 26
        h = 52 if not rows else 52 + len(rows) * (ROW + ROW_GAP) + 4
        out.append('<rect class="box" x="%d" y="%d" width="%d" height="%d"/>' % (MX, y, MW, h))
        out.append('<text class="t" x="%d" y="%d">%s</text>' % (MX + 12, y + 20, esc(title)))
        out.append('<text class="s" x="%d" y="%d">%s</text>' % (MX + 12, y + 38, esc(sub)))
        if br:
            to_stock.append(branch(out, y + 36, br, bootloader_y))
        ry = y + 52
        for text, rbr in rows:
            out.append('<rect class="row" x="%d" y="%d" width="%d" height="%d"/>' % (MX + 12, ry, MW - 24, ROW))
            out.append('<text class="rt" x="%d" y="%d">%s</text>' % (MX + 22, ry + 15, esc(text)))
            if rbr:
                to_stock.append(branch(out, ry + ROW // 2, rbr, bootloader_y))
            ry += ROW + ROW_GAP
        y += h
    # The "Boot stock OS" box, from the first arrow into it to the last.
    ys = [v for v in to_stock if v is not None]
    top, bottom = min(ys) - 18, max(ys) + 18
    out.append('<rect class="box" x="%d" y="%d" width="%d" height="%d"/>' % (RX, top, RW, bottom - top))
    out.append('<text class="t" x="%d" y="%d" text-anchor="middle">Boot stock OS</text>'
               % (RX + RW // 2, (top + bottom) // 2 + 5))
    h = y + 16
    title = "BasedOS's boot sequence"
    desc = ("Power on; the bootloader (idbloader and U-Boot) runs boot.scr: a stock boot flag is cleared "
            "and stock boots; otherwise it loads the kernel and initrd, and if that fails, it runs stock's "
            "boot.scr and boots the stock OS. The initrd's prechecks: "
            "a pending uninstall job uninstalls BasedOS and boots stock; "
            "3 consecutive failures change the boot to stock; a pending update is installed, "
            "then the stock OS version is checked; if it's not the correct version, stock boots. BasedOS "
            "then starts and mounts SYSTEM read-only. The boot screen checks the boot override keys: Start "
            "held reboots with the stock boot flag, back to the bootloader; Select held opens the "
            "maintenance menu. New boot files, after an update, are installed, and it reboots, back to the "
            "bootloader. The frontend is the first found on the SD card, in this order: "
            "System/frontend, System/launch_frontend.sh, spruce/scripts/runtime.sh, .tmp_update/updater; "
            "it's restarted if it exits.")
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" viewBox="0 0 %d %d" role="img" aria-labelledby="t d">\n'
            '<title id="t">%s</title>\n<desc id="d">%s</desc>\n<style>%s</style>\n'
            '<rect class="bg" width="%d" height="%d"/>\n%s\n</svg>\n'
            % (W, W, h, esc(title), esc(desc), STYLE, W, h, "\n".join(out)))


def main():
    open(OUT, "w", encoding="utf-8", newline="\n").write(draw())
    print("docs/img/boot-flow.svg")


if __name__ == "__main__":
    main()
