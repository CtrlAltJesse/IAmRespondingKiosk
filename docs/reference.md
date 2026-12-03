# IAmRespondingKiosk – technical reference

Turns a Raspberry Pi into a wall display that boots straight into your
IAmResponding dashboard and logs itself in. There's no desktop, no keyboard and
no mouse. It is built for Raspberry Pi OS Lite (Bookworm or Trixie) on a
Pi 3B+ (1 GB), and works on newer Pis too.

Chromium runs fullscreen under [cage](https://github.com/cage-kiosk/cage) as an
unprivileged `kiosk` user. A small bundled extension accepts the cookie banner
and signs in. systemd restarts the browser if it crashes, nightly at 03:00, and
when the network comes back after an outage. It also reboots the Pi weekly and
updates the kiosk itself nightly.

The old manual guide (nodm, matchbox, Tampermonkey) is kept in
[docs/legacy/](legacy/README.md).

## Install

1. Flash **Raspberry Pi OS Lite** with Raspberry Pi Imager. In its settings, set
   the hostname, Wi-Fi, time zone and an SSH key.
2. SSH in and run:

   ```sh
   sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/master/install.sh)"
   ```

3. Enter your IAmResponding agency login name, username and password when
   asked, then say yes to the reboot.

For unattended installs, pass the settings as environment variables:

```sh
curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/master/install.sh -o install.sh
sudo IAR_AGENCY=MYAGENCY IAR_USER=station1 IAR_PASS='secret' KIOSK_URL=https://dashboard.iamresponding.com bash install.sh
```

Re-running the installer is safe: a second run changes nothing.

### Installer flags

| Flag | Meaning |
|---|---|
| `--url URL` | Dashboard URL (default `https://dashboard.iamresponding.com`) |
| `--branch NAME` | Install and follow this git branch (default: newest release tag, else `master`) |
| `--x11` | Use the X11 fallback (`xinit`, no window manager) instead of cage/Wayland |
| `--skip-clone` | Use the files next to `install.sh` instead of cloning from GitHub |
| `--dry-run` | Show what would change, change nothing |
| `--uninstall` | Remove the kiosk (see below) |

## Configuration

Settings live in `/etc/iar-kiosk/kiosk.conf` (root only, mode 0600). See
[config/kiosk.conf.example](../config/kiosk.conf.example).

| Setting | Meaning |
|---|---|
| `KIOSK_URL` | Page to show |
| `IAR_AGENCY`, `IAR_USER`, `IAR_PASS` | Agency login name, username and password the extension signs in with (case sensitive) |
| `RESOLUTION` | Optional, e.g. `1920x1080@60`. Added as `video=HDMI-A-1:…` to `cmdline.txt` |
| `DEVICE_SCALE` | Optional Chromium zoom, e.g. `0.8` to fit more on screen |
| `CHROMIUM_FLAGS` | Optional extra Chromium flags (see audible alerts below) |
| `KIOSK_BRANCH` | Branch to follow for updates (empty = newest tag) |
| `KIOSK_DISPLAY` | `wayland` (default) or `x11` |

After editing, run `sudo systemctl restart iar-kiosk`. `RESOLUTION`,
`KIOSK_BRANCH` and `KIOSK_DISPLAY` also need
`sudo /opt/iar-kiosk/install.sh --skip-clone`, and `RESOLUTION` needs a reboot.

The credentials are stored in `kiosk.conf` and in the extension's generated
`config.js` (owner root, group kiosk, mode 0640), and nowhere else. Never
commit `config.js`.

## Logs

```sh
journalctl -t iar-kiosk -f                 # browser and cage output (errors, crashes)
journalctl -u iar-kiosk -f                 # service starts, stops and restarts
journalctl -u iar-kiosk-healthcheck -n 50  # network, temperature, throttling
journalctl -u iar-kiosk-update             # self-updates
systemctl list-timers 'iar-kiosk*'         # schedules
```

Logs are kept in RAM only, to spare the SD card, so they are lost on reboot.

## Updating

Updates happen nightly. To update now:

```sh
sudo systemctl start iar-kiosk-update
```

The updater checks out the newest release tag, or your `--branch`. It
syntax-checks the scripts, re-runs the installer and restarts the kiosk. If
anything fails, it rolls back to the previous version. OS packages, including
Raspberry Pi kernel and firmware, update through `unattended-upgrades`.

## Uninstalling

```sh
sudo /opt/iar-kiosk/install.sh --uninstall
```

This removes the services, the `kiosk` user, `/opt/iar-kiosk` and
`/etc/iar-kiosk` (including the stored password). It also re-enables any
services the installer turned off and restores the previous boot target.
Packages are left installed.

## Troubleshooting

**Black screen / nothing on HDMI**
- Check `systemctl status iar-kiosk` and `journalctl -t iar-kiosk -b` (browser output).
- Make sure `/boot/firmware/config.txt` contains `dtoverlay=vc4-kms-v3d`
  (the installer adds it), then reboot.
- If the monitor shows "no signal", set `RESOLUTION=1920x1080@60` (or your
  screen's mode), re-run the installer and reboot.
- Still stuck? Try the X11 fallback: `sudo /opt/iar-kiosk/install.sh --skip-clone --x11`.
- Press Ctrl+Alt+F2 for a text console on the Pi.

**Login loop or stuck on the login page**
- The extension submits the login at most twice per browser session, so a
  wrong password can't lock the account. After two failures it stops.
- Fix `IAR_AGENCY` / `IAR_USER` / `IAR_PASS` in `/etc/iar-kiosk/kiosk.conf`, then
  `sudo systemctl restart iar-kiosk`.
- If IAmResponding changed its login page, the form may no longer be
  recognised. The extension logs to Chromium's console with the prefix
  `[iar-kiosk]`.

**Slow, laggy or throttled**
- Run `vcgencmd get_throttled`. Anything other than `throttled=0x0` means
  under-voltage or overheating. The health check logs this every 5 minutes.
- Under-voltage (bit 0 or 16): use a proper **5 V 2.5 A** supply and a short,
  thick cable.
- Overheating (bit 2 or 18): fit a **heatsink**, and add a fan if it's in an
  enclosure.

## Pi 3B+ tips

The installer already applies these settings:
- zram swap (zstd, about half of RAM) instead of a swap file on the SD card.
- Logs in RAM only (`Storage=volatile`, 20 MB cap).
- The Chromium profile and its 50 MB cache live on tmpfs.
- Chromium runs with one renderer process, and page animations are turned off.
- Wi-Fi power saving is off, and Bluetooth, triggerhappy, avahi and
  ModemManager are disabled.
- The hardware watchdog resets the Pi if it hangs for 15 seconds.

Things you can do yourself:
- Use a 2.5 A power supply and a heatsink. Both matter on a 3B+.
- Use wired Ethernet if you can. It's more reliable than Wi-Fi on a 3B+.
- Use a dashboard layout with little scrolling. Smooth scrolling is the
  heaviest thing the Pi does.
- For audible alerts, set
  `CHROMIUM_FLAGS="--autoplay-policy=no-user-gesture-required"` in
  `kiosk.conf` and restart (off by default).
- SSH is the only service listening on the network. Use key-only SSH: the
  installer warns if password logins are enabled but doesn't change it.

## Development

```sh
bash tests/lint.sh                    # bash -n, shellcheck, systemd-analyze, JS checks
cd tests && npm install && npm test   # jsdom tests for the extension
sudo ./install.sh --skip-clone        # install from a local checkout
```
