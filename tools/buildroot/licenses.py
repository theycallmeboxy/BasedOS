#!/usr/bin/env python3
"""Copy the licence texts of a Buildroot tree's packages into a folder.

  licenses.py <Buildroot output folder> <dest>     (reads "make show-info" on stdin)

Each target package's own licence files (its <PKG>_LICENSE_FILES) go to <dest>/<package>-<version>/,
with their paths kept. tools/buildroot/build.sh licenses runs it, and tools/wsl/build-rootfs.sh puts
the result in the image at /usr/share/licenses. A package without any stops the build, unless it is
listed below: an image must not ship a package without its licence.
"""
import json
import os
import shutil
import sys

# BasedOS's own (LICENSE goes in by itself), and Buildroot's skeleton files, which aren't harvested.
NONE_NEEDED = {"basedos-drm-rotate", "ifupdown-scripts", "skeleton-init-common", "skeleton-init-none"}


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    out, dest = sys.argv[1:]
    packages = files = 0
    missing = []
    for name, p in sorted(json.load(sys.stdin).items()):
        if p.get("type") != "target" or p.get("virtual") or name in NONE_NEEDED:
            continue
        texts = p.get("license_files") or []
        if not texts:
            missing.append(f"{name}: names no licence file")
        folder = os.path.join(dest, f"{name}-{p['version']}" if p.get("version") else name)
        for t in texts:
            src = os.path.join(out, p["source_dir"], t)
            if not os.path.isfile(src):
                missing.append(f"{name}: no {t} in {p['source_dir']}")
                continue
            os.makedirs(os.path.dirname(os.path.join(folder, t)), exist_ok=True)
            shutil.copyfile(src, os.path.join(folder, t))
            files += 1
        packages += 1
    if missing or not packages:
        sys.exit("licences missing:\n  " + "\n  ".join(missing or ["no packages listed"]))
    print(f"licences: {files} files of {packages} packages")


main()
