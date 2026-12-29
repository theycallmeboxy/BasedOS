#!/usr/bin/env python3
"""Build a BasedOS update payload (.based) from a finished build.

  mkupdate.py <system rootfs.squashfs> <needs-initrd> <stock build id> <version> <build> <out dir>

Writes <out dir>/basedos-gkd350hultra-<version>.based: an uncompressed tar of `manifest` and
`rootfs.squashfs` (the system layer). Only BasedOS's own files: BasedOS uses the device's own
stock files in place (links into /stock), so the manifest names the stock build this system
layer's links are made against (`stock`, its BUILD_ID), and a device with another stock refuses
the payload. BasedOS's boot files (boot.scr, the initrd) are inside the system layer, which puts
them in place once it has started (basedos-boot boot-files); `boot-files=1` says so, and a device
that has this refuses a payload without it (an older system layer on newer boot files). The
manifest names the initrd interface the system layer needs (`needs-initrd`, its
usr/share/basedos/needs-initrd), and a device whose initrd is older refuses it. The name is
BasedOS's own, with its own extension: the BaseOS hosts install any *.bosupd at the card root,
and a card moves between devices. The format is BasedOS's own too (`basedos-update/1`;
overlay/usr/sbin/basedos-update applies it). Integrity is a SHA-256 per file, checked again
after writing; no signature, as the
BaseOS projects: a key would be a single point of failure, and these files carry no secrets.
"""
import hashlib
import io
import os
import sys
import tarfile

TARGET = "gkd350hultra"
FORMAT = "basedos-update/1"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    if len(sys.argv) != 7:
        sys.exit(__doc__)
    rootfs, needs_initrd, stock, version, build, outdir = sys.argv[1:]
    if not needs_initrd.isdigit():
        sys.exit(f"needs-initrd {needs_initrd!r} isn't a number")
    fields = [
        ("format", FORMAT),
        ("target", TARGET),
        ("version", version),
        ("build", build),
        ("stock", stock),
        ("rootfs-sha256", sha256(rootfs)),
        ("needs-initrd", needs_initrd),
        ("boot-files", "1"),
    ]
    manifest = "".join(f"{k}={v}\n" for k, v in fields).encode()
    os.makedirs(outdir, exist_ok=True)
    out = os.path.join(outdir, f"basedos-{TARGET}-{version}.based")
    with tarfile.open(out, "w", format=tarfile.USTAR_FORMAT) as tar:
        def add(name, data=None, path=None):
            info = tarfile.TarInfo(name)
            info.size = len(data) if data is not None else os.path.getsize(path)
            info.mtime = 0
            info.uid = info.gid = 0
            info.uname = info.gname = "root"
            info.mode = 0o644
            if data is not None:
                tar.addfile(info, io.BytesIO(data))
            else:
                with open(path, "rb") as f:
                    tar.addfile(info, f)
        add("manifest", data=manifest)
        add("rootfs.squashfs", path=rootfs)
    print(f"{out} ({os.path.getsize(out)} bytes)")
    print(manifest.decode(), end="")


if __name__ == "__main__":
    main()
