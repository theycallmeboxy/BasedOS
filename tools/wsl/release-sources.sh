#!/bin/sh
# The sources a BasedOS release must offer (NOTICE.md), as one archive beside it:
#
#   release-sources.sh <tag>     writes out/release-<tag>/basedos-<tag>-sources.tar
#
# Needs: Buildroot's legal-info for both userland trees (make legal-info in $BR_WORK/out and
# out-armhf), Buildroot's own release tarball, bash's tarball (tools/bash/build.sh), and BusyBox's
# source for the Alpine build BasedOS ships, in ~/basedos-src-dl/busybox: busybox.net's tarball
# and Alpine's aports main/busybox (APKBUILD, patches, configs) at the matching release, both
# checked against the APKBUILD's sha512sums here again.
set -eu
REPO=$(cd "$(dirname "$0")/../.." && pwd)
TAG=${1:?usage: release-sources.sh <tag>}
BRW=${BR_WORK:-$HOME/basedos-br}
# The versions built, from the build scripts (not repeated here, so they can't drift apart).
BRVER=$(sed -n 's/^VER=//p' "$REPO/tools/buildroot/build.sh")
BASHVER=$(sed -n 's/^VER=//p' "$REPO/tools/bash/build.sh")
[ -n "$BRVER" ] && [ -n "$BASHVER" ] || { echo "can't read the Buildroot or bash version from their build scripts" >&2; exit 1; }
# The bash shipped must be that version (prepared/bash is what the image carries).
grep -q "^bash $BASHVER," "$REPO/prepared/bash/build-info" ||
	{ echo "prepared/bash isn't bash $BASHVER: build again first" >&2; exit 1; }
BB=$HOME/basedos-src-dl/busybox
R=$REPO/out/release-$TAG
[ -d "$R" ] || { echo "no $R: run release.sh $TAG first" >&2; exit 1; }
NAME=basedos-$TAG-sources
S=$HOME/basedos-release-src/$NAME
rm -rf "$S"; mkdir -p "$S/buildroot/sources" "$S/busybox" "$S/bash"

# Buildroot: its own tarball, and each tree's legal-info (manifest, config, licences); the
# package sources once, shared by both trees (the same package versions).
cp "$BRW/buildroot-$BRVER.tar.gz" "$S/buildroot/"
for t in out:aarch64 out-armhf:armhf; do
	L=$BRW/${t%%:*}/legal-info
	[ -f "$L/manifest.csv" ] || { echo "no legal-info in $L (make legal-info)" >&2; exit 1; }
	# legal-info must be of the packages built now: its saved config against the tree's .config
	# (the settings, not the comments or BasedOS's version string, which changes every commit).
	_cfg() { grep -v -e '^#' -e '^$' -e '^BR2_EXTERNAL_BASEDOS_VERSION=' "$1" | sort; }
	_cfg "$BRW/${t%%:*}/.config" > "$S/.config.now"
	_cfg "$L/buildroot.config" > "$S/.config.legal"
	cmp -s "$S/.config.now" "$S/.config.legal" || {
		echo "legal-info in $L isn't of the current config (packages changed since): make legal-info again" >&2
		diff "$S/.config.legal" "$S/.config.now" | grep '^[<>]' | head -20 >&2
		exit 1
	}
	rm -f "$S/.config.now" "$S/.config.legal"
	# A new version or patch (or BasedOS's own package source) reaches a build through a fresh
	# unpack or copy, with no change to .config: legal-info must be newer than every one.
	_new=$(find "$BRW/${t%%:*}/build" -mindepth 2 -maxdepth 2 \
		\( -name .stamp_patched -o -name .stamp_rsynced \) -newer "$L/manifest.csv")
	[ -z "$_new" ] || {
		echo "packages built since legal-info in $L was made: make legal-info again" >&2
		printf '%s\n' "$_new" | head -5 >&2
		exit 1
	}
	mkdir -p "$S/buildroot/${t#*:}"
	cp -r "$L/manifest.csv" "$L/buildroot.config" "$L/licenses" "$L/README" "$S/buildroot/${t#*:}/"
	cp -rn "$L/sources/." "$S/buildroot/sources/"
done

# BusyBox: Alpine's busybox-static, as prepared/alpine/SOURCE names it.
PV=$(sed -n 's/^busybox-static \([0-9.]*\)-r\([0-9]*\) .*/\1 \2/p' "$REPO/prepared/alpine/SOURCE")
set -- $PV
A=$(ls -d "$BB"/aports-*/main/busybox)
grep -qx "pkgver=$1" "$A/APKBUILD" && grep -qx "pkgrel=$2" "$A/APKBUILD" ||
	{ echo "$A/APKBUILD isn't busybox $1-r$2" >&2; exit 1; }
(cd "$BB" && grep "  busybox-$1.tar.bz2\$" "$A/APKBUILD" | sed 's/^[[:space:]]*//' | sha512sum -c --quiet)
(cd "$A" && sed -n '/^sha512sums="/,/"$/p' APKBUILD | sed 's/^sha512sums="//; s/"$//' | grep -v "busybox-$1.tar.bz2" |
	grep . | sha512sum -c --quiet)
cp "$BB/busybox-$1.tar.bz2" "$S/busybox/"
cp -r "$A" "$S/busybox/alpine-aports-main-busybox"

# bash: GNU's release tarball, unmodified.
cp "${BASH_WORK:-$HOME/basedos-bash}/bash-$BASHVER.tar.gz" "$S/bash/"

cat > "$S/README.txt" <<EOF
Sources for BasedOS $TAG (GKD 350H Ultra), as its NOTICE.md requires of a release.

BasedOS's own code (MIT) is the repository at tag $TAG:
  https://github.com/theycallmeboxy/BasedOS/tree/$TAG
It holds the build configuration used: buildroot/ (the Buildroot external tree and defconfigs),
tools/ (the build scripts), overlay/ and initrd/.

buildroot/    The userland in rootfs.squashfs, built by Buildroot $BRVER (buildroot-$BRVER.tar.gz,
              unmodified): sources/ holds every target package's source and patches, as
              "make legal-info" collected them; aarch64/ and armhf/ hold each tree's manifest.csv
              (package, version, licence, source), buildroot.config and licence texts.
busybox/      BusyBox $1, Alpine Linux's busybox-static $1-r$2 (in rootfs.squashfs, initrd.uimg and
              recovery-initrd.uimg): busybox.net's tarball, and Alpine's aports main/busybox
              (APKBUILD, patches, configs) it's built with.
bash/         bash $BASHVER, GNU's release tarball, unmodified (built by tools/bash/build.sh).

Every part's licence is in the image under /usr/share/licenses. Also in the release, not copyleft:
SDL2 with ArkOS's patches (zlib and MIT; patches in tools/sdl2/patches/), librga (Apache-2.0), zstd (BSD; their sources
are in buildroot/sources/), Terminus Font (OFL-1.1). Nothing of the stock firmware is in the
release: BasedOS uses each device's own stock files in place, linked from /stock.
EOF
rm -f "$R/$NAME.tar"
tar -C "$(dirname "$S")" -cf "$R/$NAME.tar" "$NAME"
ls -l "$R/$NAME.tar"
