# Building and installing your own BasedOS

1. Prepare your stock OS files from a backup of your eMMC (see [recovery.md](recovery.md)):
   `python tools/prepare_stock.py <backup>/mmcblk0.img prepared`. The build links BasedOS against
   them; nothing of the stock OS's goes into BasedOS. `prepared/` also needs BusyBox (`alpine/`) and
   the maskrom loader (`maskrom/`), which nothing here downloads:
   [prepared.sha256](../manifest/prepared.sha256) names the files and their hashes.
2. Build in WSL (Ubuntu 24.04) with `tools/wsl/build.sh`, or on any Linux host with podman or
   docker with `tools/container/run.sh tools/wsl/build.sh` (about 30 GB in `~/basedos-host`).
   The output goes to `out/`.
3. With the 350H Ultra running the stock OS, copy `out/` and `tools/install-dev.sh` to `/tmp`
   on it and run `sh /tmp/install-dev.sh /tmp/out`. It adds BasedOS's files and swaps in BasedOS's boot script,
   keeping the stock OS's. `sh /tmp/install-dev.sh revert` puts the stock OS's boot script back.
4. Reboot.
