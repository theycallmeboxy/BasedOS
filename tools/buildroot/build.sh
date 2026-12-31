#!/bin/bash
# BasedOS's userland from Buildroot (docs/vendor-minimal.md): the pinned LTS release and this
# repo's external tree (buildroot/, defconfig basedos_gkd350hultra_defconfig), built in WSL or in the build container
# (tools/container/run.sh, any Linux host).
#
#   build.sh config     fetch and check Buildroot, apply the defconfig, check every option took
#   build.sh sources    config, then list each package source Buildroot would download
#   build.sh build      config, then build (the root lands in $BR_OUT/target)
#   build.sh licenses <dir>  copy the built packages' licence texts into <dir> (licenses.py)
#   build.sh --armhf ...  the same for the 32-bit root (basedos_gkd350hultra_armhf_defconfig,
#                       in $BR32_OUT, default $BR_WORK/out-armhf): the libraries 32-bit ports need
#                       ($BR_OUT, default $BR_WORK/out, is the 64-bit root's alone)
#
# Needs (Ubuntu 24.04, in WSL or the build container): build-essential file wget cpio unzip rsync bc python3 perl
# Downloads go to ~/basedos-br-dl (BR2_DL_DIR) and are checked against Buildroot's own hashes.
set -euo pipefail
# WSL appends Windows' PATH (folders with spaces), which Buildroot refuses.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
REPO=$(cd "$(dirname "$0")/../.." && pwd)
W=${BR_WORK:-$HOME/basedos-br}
DEFCONFIG=basedos_gkd350hultra_defconfig
BR_OUT=${BR_OUT:-$W/out}
if [ "${1:-}" = --armhf ]; then
	DEFCONFIG=basedos_gkd350hultra_armhf_defconfig
	BR_OUT=${BR32_OUT:-$W/out-armhf}
	shift
fi
VER=2025.02.20
# From the release's signed buildroot-$VER.tar.gz.sign (https://buildroot.org/downloads/).
SHA256=44904ee44ac6750e06135454ed5cbcb8ea9354e6d5b7e2b2668581bd8b6ba1b6
TAR=buildroot-$VER.tar.gz
SRC=$W/buildroot-$VER

config() {
	mkdir -p "$W"
	cd "$W"
	[ -f "$TAR" ] || curl -fsSLO "https://buildroot.org/downloads/$TAR"
	echo "$SHA256  $TAR" | sha256sum -c --quiet
	[ -d "$SRC" ] || tar xzf "$TAR"
	make -s -C "$SRC" O="$BR_OUT" BR2_EXTERNAL="$REPO/buildroot" "$DEFCONFIG" >/dev/null
	# Kconfig drops options it doesn't know (a typo, or a package this release lacks) without a
	# word: every "=y" in the defconfig must be set in the result.
	missing=""
	for opt in $(sed -n 's/^\(BR2_[A-Z0-9_]*\)=y$/\1/p' "$REPO/buildroot/configs/$DEFCONFIG"); do
		grep -q "^$opt=y$" "$BR_OUT/.config" || missing="$missing $opt"
	done
	[ -z "$missing" ] || { echo "not set by Buildroot $VER:$missing" >&2; exit 1; }
	# Buildroot never takes a package's files out of target/ when the package leaves the
	# defconfig, so the image could still harvest them (and the source offer would lack them):
	# a package dropped since target/ was built needs a clean build first. So does one added: a
	# package already built isn't built again to use it (32-bit OpenAL, built before PulseAudio was
	# added, had no PulseAudio backend).
	_now=$(sed -n 's/^\(BR2_PACKAGE_[A-Z0-9_]*\)=y$/\1/p' "$REPO/buildroot/configs/$DEFCONFIG" | sort)
	_was=$BR_OUT/.basedos-defconfig-packages
	if [ -d "$BR_OUT/target" ] && [ -f "$_was" ]; then
		_gone=$(printf '%s\n' "$_now" | comm -13 - "$_was" | tr '\n' ' ')
		[ -z "${_gone// /}" ] || { echo "left the defconfig since $BR_OUT/target was built: $_gone
target/ still has their files: delete $BR_OUT (or make clean there) and build again" >&2; exit 1; }
		_new=$(printf '%s\n' "$_now" | comm -23 - "$_was" | tr '\n' ' ')
		[ -z "${_new// /}" ] || { echo "new in the defconfig since $BR_OUT/target was built: $_new
what is built already doesn't use them: delete $BR_OUT (or make clean there) and build again" >&2; exit 1; }
	fi
	printf '%s\n' "$_now" > "$_was"
	echo "Buildroot $VER configured in $BR_OUT"
}

case "${1:-}" in
config) config ;;
sources)
	config
	# One line per download: package, file and where it comes from.
	make -s -C "$SRC" O="$BR_OUT" show-info | python3 -c '
import json, sys
info = json.load(sys.stdin)
n = 0
for name, p in sorted(info.items()):
    for d in p.get("downloads", []):
        uris = d.get("uris", [])
        src = d.get("source", "")
        url = uris[0].split("|")[-1] if uris else ""
        print("%-28s %-50s %s" % (name, src, url))
        n += 1
print("%d downloads" % n, file=sys.stderr)
' ;;
build)
	config
	# Buildroot copies a SITE_METHOD = local package's source once and never again when it
	# changes, so an edited BasedOS package would build into an image as its old self. These are
	# small: clean each one (found from the .mk files) so every build starts from the source tree.
	for _mk in "$REPO"/buildroot/package/*/*.mk; do
		grep -q '^[A-Z0-9_]*_SITE_METHOD *= *local' "$_mk" || continue
		_pkg=$(basename "$_mk" .mk)
		echo "--- $_pkg: local source, cleaning so it is copied again"
		make -s -C "$SRC" O="$BR_OUT" BR2_EXTERNAL="$REPO/buildroot" "$_pkg-dirclean"
	done
	# Nor does Buildroot patch a package again once it is unpacked: clean each one whose patches
	# here (buildroot/patches/<package>/) aren't what its build folder was patched with.
	for _dir in "$REPO"/buildroot/patches/*/; do
		_pkg=$(basename "$_dir")
		_want=$(cat "$_dir"*.patch | sha256sum | cut -d' ' -f1)
		_mark=$BR_OUT/.basedos-patched-$_pkg
		[ "$(cat "$_mark" 2>/dev/null)" = "$_want" ] && continue
		echo "--- $_pkg: its patches changed, cleaning so they are applied"
		make -s -C "$SRC" O="$BR_OUT" BR2_EXTERNAL="$REPO/buildroot" "$_pkg-dirclean"
		make -C "$SRC" O="$BR_OUT" BR2_EXTERNAL="$REPO/buildroot" "$_pkg-patch"
		echo "$_want" > "$_mark"
	done
	make -C "$SRC" O="$BR_OUT" -j"$(nproc)" ;;
licenses)
	[ -n "${2:-}" ] || { echo "licenses: which folder?" >&2; exit 2; }
	make -s -C "$SRC" O="$BR_OUT" show-info | python3 "$REPO/tools/buildroot/licenses.py" "$BR_OUT" "$2" ;;
*) echo "usage: $0 [--armhf] config|sources|build|licenses <dir>" >&2; exit 2 ;;
esac
