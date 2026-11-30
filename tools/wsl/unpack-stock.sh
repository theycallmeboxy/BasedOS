#!/bin/sh
# Unpack a prepared stock SYSTEM squashfs into a Linux filesystem (WSL's own, or the build
# container's work folder: case sensitive, keeps symlinks and modes). Usage: unpack-stock.sh <SYSTEM> <dest>
# Unpacked to <dest>.partial and renamed only once whole: an interrupted unpack is never taken for
# a finished one. As a normal user, unsquashfs can't make stock's device nodes and says so (those
# messages are left out); any other message is shown, and a write that failed or a tree without
# stock's os-release and libraries stops here.
set -eu
src=$1 dest=$2
[ -e "$dest" ] && { echo "$dest exists; remove it first" >&2; exit 1; }
mkdir -p "$(dirname "$dest")"
rm -rf "$dest.partial"
# unsquashfs exits non-zero for the device nodes alone, so its status says nothing: a write that
# failed (a full disk) is looked for in what it printed.
unsquashfs -q -no-xattrs -d "$dest.partial" "$src" > "$dest.unpack.log" 2>&1 || true
grep -vE "^(create_inode|.*Operation not permitted|$)" "$dest.unpack.log" | tail -20 >&2 || true
if grep -qE "Write on output file failed|No space left on device|[Ff]ailed to write" "$dest.unpack.log"; then
	echo "unpacking $src failed: files weren't written whole (disk full? see $dest.unpack.log)" >&2
	rm -rf "$dest.partial"
	exit 1
fi
[ -f "$dest.partial/etc/os-release" ] && [ -d "$dest.partial/usr/lib" ] ||
	{ echo "unpacking $src failed (see $dest.unpack.log)" >&2; exit 1; }
mv "$dest.partial" "$dest"
echo "unpacked: $(find "$dest" | wc -l) entries, $(du -sh "$dest" | cut -f1)"
