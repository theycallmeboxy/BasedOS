# User Guide

How to install BasedOS on your GKD 350H Ultra, use it day to day, and get back to the stock OS. For
what it changes on the device and how it boots, see [How it works](how-it-works.md).

## What you need

- A GKD 350H Ultra, plugged in to power or charged above 30%.
- A supported stock OS version installed (verify in the
  [release notes](https://github.com/theycallmeboxy/BasedOS/releases)).
- Depending on your install path, either:
  - a device with an SSH client (a computer, phone or tablet), on the same network as the 350H
    Ultra, or
  - a spare SD card of any size for a setup card (its files are about 40 MB). You won't need
    the card after installing.
- (Optional but highly recommended) an SD card to create a recovery card; setup will confirm the
  size, but it requires at least 8 GB. If you want to reuse the card, you may copy the contents to a
  PC after creation.
- An SD card with a supported frontend on it (FAT32 or exFAT). See the currently supported list
  on the [home page](https://theycallmeboxy.github.io/BasedOS/#frontends).

## Setup methods

BasedOS has two install paths: a script run over SSH, and an SD card install.

### SSH path

1. Boot the stock OS.
2. Press Start and open the network settings.
3. Make sure Wi-Fi and SSH are enabled.
4. Connect to your Wi-Fi network.

   > The stock OS's Wi-Fi firmware doesn't support WPA3, and has trouble with networks that offer
   > WPA2 and WPA3 together. If you can't connect, use the [SD card path](#sd-card-path).

5. Leave the network settings, go back in, and note the IP address.
6. From an SSH client, connect to the 350H Ultra's IP address as user `root`. By default the
   password is blank.
7. Paste this command to run the BasedOS setup script:

        curl -fsSL -o /tmp/basedos-setup.sh https://github.com/theycallmeboxy/BasedOS/releases/latest/download/basedos-setup.sh && sh /tmp/basedos-setup.sh

Next, see [Using the setup script](#using-the-setup-script).

### SD card path

1. Format a spare SD card as FAT32 or exFAT. This is your setup card.
2. Download the setup card zip (`basedos-setup-card-<version>.zip`) from the
   [latest release](https://github.com/theycallmeboxy/BasedOS/releases/latest) and unzip it to
   the root of the setup card.
3. Shut down the 350H Ultra.
4. Insert the setup card and boot into the stock OS.
5. Open the Ports list and select **BasedOS Setup**.

Next, see [Using the setup script](#using-the-setup-script).

### Using the setup script

Both install paths run the same setup. Over SSH it runs in the terminal. From a setup card it runs
on the 350H Ultra.

Setup first checks that the stock OS is a supported version and that its files are intact. The
menu items shown depend on the installation state of BasedOS.

#### Install BasedOS on the eMMC

Installs BasedOS next to the stock OS (see [How it works](how-it-works.md)). The installer offers to
[make a recovery card](#make-a-recovery-card) first, which is recommended, and makes it before
installing.

#### Repair BasedOS

Installs this setup's version of BasedOS again. If a different version is installed, the menu shows
**Update to BasedOS** or **Go back to BasedOS** with the version instead. Settings are kept. When
it's done:

- SSH: power off, then power on to start BasedOS.
- Card: choose **Restart now** to start BasedOS.

If BasedOS was disabled, it stays disabled: enable it again from [BasedOS Manager](#basedos-manager).

#### Make a recovery card

Writes a backup of the eMMC, and a small system that can restore it, to an SD card of 8 GB or
bigger. Everything on the card is erased.

When using an SD card, the full setup is loaded into memory. This gives the option to rewrite the
setup card itself into a recovery card.

This takes 5 to 25 minutes. Keep the card somewhere safe, or copy its contents to a computer and
reuse the card. To use a copy, format an SD card as FAT32 and copy the contents back to it.

Booting with a recovery card inserted will boot it. See [Recovery](#recovery).

#### Uninstall BasedOS

Removes BasedOS files and restores the stock boot script. Nothing of BasedOS is left behind.

## SD card

The frontend lives on the SD card, formatted as FAT32 or exFAT.

A bootable SD card, such as a [recovery card](#make-a-recovery-card), boots before the eMMC.
Remove it to start BasedOS.

If an SD card was not properly unmounted, or otherwise won't mount on boot, BasedOS checks and
repairs it before starting the frontend.

The stock OS uses a card that wasn't unmounted cleanly without checking it. When booting the stock
OS from BasedOS (a boot key or the maintenance menu) with such a card, BasedOS asks first: **A** checks the card, **B** starts the stock OS without
the check.

## Escape hatch and boot overrides

### Escape hatch

If the system hangs, hold **Volume Up + Volume Down** for 3 seconds to have BasedOS initiate a
shutdown. This works on any screen, except while BasedOS checks its storage or the SD card at boot.
Running programs get 3 seconds to save and quit, then the 350H Ultra powers off.

### Boot keys

Hold **Select** while powering on to open the [maintenance menu](#maintenance-menu).

Hold **Start** while powering on to boot the stock OS.

Both also work while BasedOS waits for an SD card with a frontend on it.

### Custom boot keys

Other buttons can be set to open the maintenance menu, the stock OS, or a different frontend on the
card. Copy `/usr/share/basedos/boot-keys.conf` to one of these places and edit the copy:

- From maintenance mode, over SSH: `/data/boot-keys.conf`
- From the stock OS: `/storage/basedos-data/boot-keys.conf` (the stock OS can't see the original:
  take it from [GitHub](https://github.com/theycallmeboxy/BasedOS/blob/main/overlay/usr/share/basedos/boot-keys.conf))

The file explains the format and the button names. The boot screen shows up to three
of the buttons that are set.

### Boot logo

A frontend can show its own logo while it starts, instead of BasedOS's boot screen. The logo is
`boot-logo.bmp.gz` at the root of the SD card: a gzipped 24-bit BMP, 1440x1600 (the panel's own
portrait layout, so the picture is turned a quarter counterclockwise from how the device is held).
A smaller picture is centred.

It's shown on a normal boot only. Messages, such as a card check or an error, and maintenance mode
still use BasedOS's own screens. The boot keys work as usual, but the logo replaces the screen that
labels them, so a logo may want to: **Start** is 70.4% of the way down the screen's right edge, and
**Select** 83.9%.

To go back to BasedOS's boot screen, delete the file.

## Maintenance menu

Holding Select while powering on enters the maintenance menu. From this screen, device information
is displayed and various BasedOS functions can be completed on device. Additionally, BasedOS will
connect to Wi-Fi and enable its SSH server. By default it will use password `root` and the last
SSID the stock OS connected to. See [basedos.conf](#basedosconf) for modifying these settings.

- **Boot Stock OS**
- **Update BasedOS**: Install updates from the SD card or OTA. See [Updates](#updates).
- **Disable BasedOS**: the stock OS will boot until BasedOS is enabled again from [BasedOS Manager](#basedos-manager).
- **Uninstall BasedOS**: removes BasedOS and starts the stock OS, as it was before the install.
- **Restart** and **Power off**.

## BasedOS Manager

While BasedOS is installed, the stock OS's **Ports** has a **BasedOS Manager** entry. Opening it will
show information and actions for the current install.

> If the SD card has its own `roms` folder, as a setup card does, the stock OS shows the card's
> Ports instead. Remove the card to see BasedOS Manager.

- **Disable BasedOS**: the stock OS will boot until BasedOS is enabled again.
- **Enable BasedOS**: checks that the stock OS is still a supported version, then restarts into
  BasedOS.
- **Uninstall BasedOS**: removes BasedOS files and restores the stock boot script. Nothing of
  BasedOS is left behind except the uninstall log, `/storage/basedos-uninstall.log`.

## Wi-Fi and SSH

> **WPA2 only.** The 350H Ultra's Wi-Fi firmware has no WPA3, so WPA3-only networks don't work,
> in the stock OS or in BasedOS. A network that offers WPA2 and WPA3 together works if it's joined as
> WPA2, which is how BasedOS's own Wi-Fi joins it. The stock OS tries WPA3 on those and fails.

While BasedOS provides Wi-Fi and SSH, it does not initialize them automatically on start up. These services
are utilized in two cases:

- **Maintenance mode:** BasedOS will connect to Wi-Fi and start its SSH server automatically.
- **Frontends without their own SSH server:** for frontends that do not provide an SSH server, such
  as NextUI, BasedOS starts its own SSH server before loading the frontend itself. For more
  information on where and how this applies, see the [Frontends](how-it-works.md#frontends) section
  of How it works.

Since maintenance mode does not have a user facing Wi-Fi manager, to provide consistency in
multi-SSID environments, it will only attempt to connect to exactly one SSID. By default, BasedOS
automatically uses the SSID the stock OS last connected to. It can be manually configured in
[basedos.conf](#basedosconf).

BasedOS's SSH user is `root`. The default password is `root`, but it can be set in
[basedos.conf](#basedosconf).

### basedos.conf

BasedOS checks for an optional configuration file on boot, `basedos.conf`, to override various
default settings. To deploy a configuration file, create `basedos.conf` in the root of partition 1
of an SD card. See the example text below for the keys and their function:

    # write values without quotes
    # root's password for BasedOS's SSH (default: root)
    ssh_password=my secret
    # the device's network name (default: basedos)
    hostname=handheld
    # the one network maintenance mode joins (default: the last one the stock OS used)
    wifi_ssid=My Network
    # leave wifi_password out for an open network
    wifi_password=network password

## Updates

Each BasedOS release has an update file, `basedos-gkd350hultra-<version>.based`. Releases marked
as pre-releases on GitHub are previews. BasedOS installs an update only when asked:

- **From the frontend**, if it supports it (spruce's firmware update app does). It downloads the
  newest release, or uses a `.based` already at the root of the SD card, then restarts
  to install it.
- **From the maintenance menu**, under **Update BasedOS**:
  - **Install from SD card**: lists the `.based` files at the root of the SD card, older ones too
    (back to 0.1.0), and installs the one picked. Needs no Wi-Fi. With no `.based` on the card, a screen says so.
  - **Install from OTA (release)**: downloads the latest release over Wi-Fi and installs it. Needs
    no SD card.
  - **Install from OTA (preview)**: the same, for the latest preview.
- **From setup**, over SSH or from a setup card: a newer setup offers
  [**Update to BasedOS**](#repair-basedos).

Updates only modify BasedOS. Some also change how it boots: after installing one of those, BasedOS
restarts a second time to finish. If an update fails to start three times in a row, the stock OS
will boot.

A `.based` on the card is deleted once installed. One that BasedOS won't install is renamed so it
isn't offered again:

- `.based.skipped`: not newer than the installed version, or already installed once, when the
  frontend asks for an update.
- `.based.refused`: made for another device or stock OS build, or too old for the installed
  version, when the frontend asks for an update.
- `.based.failed`: failed to verify while installing, from anywhere.

Rename it back to `.based` to try again.

## Recovery

The single most important data a [recovery card](#make-a-recovery-card) holds is a full backup of
the built-in storage. There are a few different ways to restore the backup, depending on the
failure condition.

The eMMC backup is located in the `backup/` directory; it has four parts:

- **Partition table**
- **Bootloader**
- **Partition 1:** SYSTEM
- **Partition 2:** Data

### Boot recovery card

So long as the eMMC bootloader is intact, booting with a recovery card inserted will start the
recovery wizard to restore the backup. Nothing is changed until the restore starts, so powering off
before then is safe. The restore needs 30% battery or a charger connected.

This recovery method will restore the partition table, system, and data partitions only -- in other
words, **the bootloader is untouched**. If the bootloader is damaged, the 350H Ultra will turn on its
power LED, but the screen stays black. Use [maskrom](#maskrom) to restore the bootloader instead.

### Maskrom

Maskrom restores the built-in storage from a computer, even when nothing on the 350H Ultra starts.

Follow `maskrom/MASKROM.txt` on the recovery card for further instructions. It has the USB loader
and the steps, as applicable to that build of backup card. There are instructions to either restore
just the bootloader, or the entire eMMC byte for byte.

For how a maskrom restore works in general, see [Maskrom restore](how-it-works.md#maskrom-restore)
in How it works.

## Logs

- **BasedOS:** `/data/basedos.log` in BasedOS, `/storage/basedos-data/basedos.log` from the stock
  OS.
- **BasedOS Setup and BasedOS Manager:** `journalctl -u basedos-stock` from the stock OS.
- **BasedOS Manager's Uninstall:** `/storage/basedos-uninstall.log` from the stock OS.
