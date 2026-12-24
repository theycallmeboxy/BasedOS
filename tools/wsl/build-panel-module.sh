#!/bin/sh
# build-panel-module.sh [out dir]: builds kernel/basedos-panel/basedos_panel.ko (into out/, or the
# given folder; tools/wsl/build.sh gives prepared/basedos-panel) against the stock kernel's configuration (WSL or
# any Linux host). The stock kernel's source isn't published: Rockchip's BSP tree (develop-6.1)
# is what it was built from, with the stock config (read out of the stock Image) on top. The
# module's vermagic must come out as the stock modules' string, "6.1.118 SMP mod_unload aarch64".
#   BASEDOS_WORK   work folder (default ~/basedos-work); the kernel source and config stay in it
#   BASEDOS_STOCK  the prepared stock build (default prepared/rocknix-20260613-c8ed06c)
# The stock Image, its config and the kernel source are never part of the repository.
set -eu
REPO=$(cd "$(dirname "$0")/../.." && pwd)
W=${BASEDOS_WORK:-$HOME/basedos-work}
STOCK=${BASEDOS_STOCK:-$REPO/prepared/rocknix-20260613-c8ed06c}
WANT=6.1.118
SRC=$W/kernel-src
TARBALL=$W/rockchip-kernel-develop-6.1.tar.gz
URL=https://codeload.github.com/rockchip-linux/kernel/tar.gz/refs/heads/develop-6.1
OUT=${1:-$REPO/out}
mkdir -p "$W" "$OUT"

need=
for p in "gcc-aarch64-linux-gnu:aarch64-linux-gnu-gcc" bc:bc flex:flex bison:bison \
	"libssl-dev:/usr/include/openssl/ssl.h" "libelf-dev:/usr/include/libelf.h" make:make; do
	pkg=${p%%:*}; probe=${p#*:}
	case $probe in
	/*) [ -e "$probe" ] || need="$need $pkg" ;;
	*) command -v "$probe" >/dev/null 2>&1 || need="$need $pkg" ;;
	esac
done
if [ -n "$need" ]; then
	echo "installing:$need"
	SUDO=; [ "$(id -u)" = 0 ] || SUDO=sudo
	$SUDO apt-get update -qq
	$SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $need
fi

# The kernel source, once.
if [ ! -f "$SRC/Makefile" ]; then
	[ -s "$TARBALL" ] || { echo "downloading $URL"; curl -fL --retry 3 -o "$TARBALL.part" "$URL"; mv "$TARBALL.part" "$TARBALL"; }
	rm -rf "$SRC.part"; mkdir -p "$SRC.part"
	echo "unpacking the kernel source"
	tar -xzf "$TARBALL" -C "$SRC.part" --strip-components=1
	mv "$SRC.part" "$SRC"
fi

# The stock config, from the stock Image (CONFIG_IKCONFIG).
if [ ! -s "$W/stock-kernel.config" ] || [ "$STOCK/Image" -nt "$W/stock-kernel.config" ]; then
	sh "$SRC/scripts/extract-ikconfig" "$STOCK/Image" > "$W/stock-kernel.config.part"
	mv "$W/stock-kernel.config.part" "$W/stock-kernel.config"
fi

# Kernel release exactly 6.1.118: the tree's SUBLEVEL differs; no local version, no git suffix.
sublevel=${WANT##*.}
sed -i "s/^SUBLEVEL = .*/SUBLEVEL = $sublevel/" "$SRC/Makefile"
touch "$SRC/.scmversion"; : > "$SRC/.scmversion"

KB="ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- LOCALVERSION= -C $SRC"
cp "$W/stock-kernel.config" "$SRC/.config"
make $KB olddefconfig >/dev/null
# modules_prepare needs the generated headers; the config must still say no local version.
sed -i 's/^CONFIG_LOCALVERSION=.*/CONFIG_LOCALVERSION=""/; s/^CONFIG_LOCALVERSION_AUTO=.*/# CONFIG_LOCALVERSION_AUTO is not set/' "$SRC/.config"
make $KB olddefconfig >/dev/null
make $KB -j"$(nproc)" modules_prepare >/dev/null
REL=$(make $KB -s kernelrelease)
[ "$REL" = "$WANT" ] || { echo "kernel release is '$REL', want $WANT" >&2; exit 1; }

# Out-of-tree build in a scratch copy of the module's sources, so the repository stays clean.
B=$W/panel-build
rm -rf "$B"; mkdir -p "$B"
cp "$REPO/kernel/basedos-panel/basedos_panel.c" "$REPO/kernel/basedos-panel/Makefile" "$B/"
make $KB M="$B" modules
cp "$B/basedos_panel.ko" "$OUT/basedos_panel.ko"

VM=$(strings "$OUT/basedos_panel.ko" | sed -n 's/^vermagic=//p')
echo "vermagic: $VM"
[ "$VM" = "$WANT SMP mod_unload aarch64 " ] || [ "$VM" = "$WANT SMP mod_unload aarch64" ] ||
	{ echo "vermagic differs from the stock modules' '$WANT SMP mod_unload aarch64'" >&2; exit 1; }
echo "built $OUT/basedos_panel.ko"
