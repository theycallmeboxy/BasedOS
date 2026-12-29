#!/bin/sh
# build-tiny.sh <name> <out>: one of the programs here with no C library (tiny.h), for arm64. No build
# ID: the initrd's bytes must come out the same from the same sources (manifest/boot-files.txt).
set -eu
H=$(cd "$(dirname "$0")" && pwd)
aarch64-linux-gnu-gcc -Os -Wall -Werror -static -nostdlib -ffreestanding -fno-stack-protector \
	-fno-asynchronous-unwind-tables -Wl,--build-id=none -o "$2" "$H/$1.c"
aarch64-linux-gnu-strip "$2"
chmod 755 "$2"
