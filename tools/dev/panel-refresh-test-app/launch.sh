#!/bin/sh
cd "$(dirname "$0")"
BASEDOS_DRM_ROTATE_DISABLE=1 exec /mnt/SDCARD/spruce/flip/bin/python3 ./panel-refresh-test.py > /tmp/panel-refresh-test.log 2>&1
