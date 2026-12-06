# IAmRespondingKiosk Lite – technical reference

The lite version (branch `rpi0`) of IAmRespondingKiosk, for the original
Raspberry Pi Zero and Zero W (ARMv6, 512 MB). It turns a Pi Zero into a wall
display that boots straight into your IAmResponding dashboard and logs itself
in. There's no desktop, no keyboard and no mouse. It is built for Raspberry Pi
OS Lite (32-bit, Trixie).

The main version (branch `master`) runs Chromium, which needs more memory than
a Pi Zero has and is not built for ARMv6 at all. The lite version runs
[Cog](https://github.com/Igalia/cog), a small browser built on WPE WebKit,
fullscreen under [cage](https://github.com/cage-kiosk/cage) as an unprivileged
`kiosk` user. Everything else is shared with the main version: the installer,
the timers, the health check and the self-update.

## How the auto-login works

Cog has no extension system. Instead, `scripts/lite-session.sh` starts WebKit's
WebDriver server (`WPEWebDriver`, listening on 127.0.0.1 and ::1 only), opens
the dashboard in Cog through it, and injects the same helper
the main version's extension uses (`extensions/iar-autologin/`: `kiosk.css`,
`config.js` and `content.js`) into the page if it isn't there yet. It checks
every 2 seconds until the helper is in, then every 10 seconds. The
credentials stay inside the injected function's closure rather than on the
page's `window`.

The WebDriver server allows one session, which `lite-session.sh` holds, and
the session ID is only known to that script, so other local programs can't
take the browser over. It is not reachable from the network.

If Cog or its page process exits (`--webprocess-failure=exit`), the script
exits and systemd restarts the kiosk.

## Install

1. Flash **Raspberry Pi OS Lite (32-bit)** with Raspberry Pi Imager. In its
   settings, set the hostname, Wi-Fi, time zone and an SSH key.
2. SSH in and run:

   ```sh
   sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/rpi0/install.sh)"
   ```

3. Enter your IAmResponding agency login name, username and password when
   asked, then say yes to the reboot.

For unattended installs, pass the settings as environment variables:

```sh
curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/rpi0/install.sh -o install.sh
sudo IAR_AGENCY=MYAGENCY IAR_USER=station1 IAR_PASS='secret' KIOSK_URL=https://dashboard.iamresponding.com bash install.sh
```

Re-running the installer is safe: a second run changes nothing.

### Installer flags

| Flag | Meaning |
|---|---|
| `--url URL` | Dashboard URL (default `https://dashboard.iamresponding.com`) |
| `--branch NAME` | Install and follow this git branch (default: newest `lite-v*` release tag, else `rpi0`) |
| `--skip-clone` | Use the files next to `install.sh` instead of cloning from GitHub |
| `--dry-run` | Show what would change, change nothing |
| `--uninstall` | Remove the kiosk (see below) |

The main version's `--x11` fallback is not part of the lite version.

## Configuration

Settings live in `/etc/iar-kiosk/kiosk.conf` (root only, mode 0600). See
[config/kiosk.conf.example](../config/kiosk.conf.example).

| Setting | Meaning |
|---|---|
| `KIOSK_URL` | Page to show |
| `IAR_AGENCY`, `IAR_USER`, `IAR_PASS` | Agency login name, username and password the helper signs in with (case sensitive) |
| `RESOLUTION` | Optional, e.g. `1280x720@60`. Added as `video=HDMI-A-1:…` to `cmdline.txt` |
| `DEVICE_SCALE` | Optional zoom (Cog `--scale`), e.g. `0.8` to fit more on screen |
| `COG_FLAGS` | Optional extra Cog flags, e.g. `--web-mem-limit=180` (see `cog --help-all`) |
| `KIOSK_BRANCH` | Branch to follow for updates (empty = newest lite tag, else `rpi0`) |

After editing, run `sudo systemctl restart iar-kiosk`. `RESOLUTION` and
`KIOSK_BRANCH` also need `sudo /opt/iar-kiosk/install.sh --skip-clone`, and
`RESOLUTION` needs a reboot.

The credentials are stored in `kiosk.conf` and in the helper's generated
`config.js` (owner root, group kiosk, mode 0640), and nowhere else. Never
commit `config.js`.

## Logs

```sh
journalctl -t iar-kiosk -f                 # Cog, page console and cage output
journalctl -u iar-kiosk -f                 # service starts, stops and restarts
journalctl -u iar-kiosk-healthcheck -n 50  # browser, memory, network, temperature
journalctl -u iar-kiosk-update             # self-updates
systemctl list-timers 'iar-kiosk*'         # schedules
```

Query strings are cut from Cog's log lines (`...?...`), because the login
redirects carry one-time codes. Logs are kept in RAM only, to spare the SD
card, so they are lost on reboot.

## Updating

Updates happen nightly. To update now:

```sh
sudo systemctl start iar-kiosk-update
```

The updater checks out the newest lite release tag (`lite-v1.2`, ignoring
suffixed tags such as `lite-v1.2-rc1`), else the `rpi0` branch, or your
`--branch`. It never follows the main version's `v1.2` tags or `master`. It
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
- Check `systemctl status iar-kiosk` and `journalctl -t iar-kiosk -b`.
- Make sure `/boot/firmware/config.txt` contains `dtoverlay=vc4-kms-v3d`
  (the installer adds it), then reboot.
- If the monitor shows "no signal", set `RESOLUTION=1280x720@60` (or your
  screen's mode), re-run the installer and reboot. A lower resolution is
  also noticeably faster on a Pi Zero.
- Press Ctrl+Alt+F2 for a text console on the Pi.

**Login loop or stuck on the login page**
- The helper submits the login at most twice per browser session, so a
  wrong password can't lock the account. After two failures it stops.
- Fix `IAR_AGENCY` / `IAR_USER` / `IAR_PASS` in `/etc/iar-kiosk/kiosk.conf`, then
  `sudo systemctl restart iar-kiosk`.
- The helper's messages appear in `journalctl -t iar-kiosk` with the prefix
  `[iar-kiosk]`.

**Slow, laggy or throttled**
- Some slowness is expected: a Pi Zero has a single 1 GHz ARMv6 core.
- Run `vcgencmd get_throttled`. Anything other than `throttled=0x0` means
  under-voltage or overheating. The health check logs this every 5 minutes.
- Under-voltage (bit 0 or 16): use a proper **5 V 2 A** supply and a short,
  thick cable.

## Pi Zero tips

The installer already applies these settings:
- Compressed swap in RAM. On Trixie, Raspberry Pi OS already does this itself
  (`rpi-swap`), and the installer leaves it alone. Otherwise it sets up zram
  (lz4, about half of RAM) instead of a swap file on the SD card.
- Logs in RAM only (`Storage=volatile`, 20 MB cap).
- Cog's cache and data live on tmpfs.
- The page's memory use is capped with `--web-mem-limit=220` (MB; WebKit
  frees caches as it approaches the cap), and page animations are turned off.
- The mouse pointer is hidden all the time. Cog ignores the page's CSS
  cursor, so unlike the main version it can't reappear while the mouse moves.
  The service points `XCURSOR_PATH` at `cursors/`, a cursor theme whose arrow
  is one transparent pixel. Clicks and touches still work.
- Wi-Fi power saving is off, and Bluetooth, triggerhappy, avahi and
  ModemManager are disabled.
- Other background work is turned off or moved:
  - The manual-page index (`man-db`) is no longer rebuilt daily or after
    package upgrades.
  - The Bluetooth media proxy (`mpris-proxy`) no longer starts in login
    sessions.
  - apt's package downloads and upgrades run between 23:00 and 00:30 instead
    of during the day.

  Uninstalling puts all of these back.
- The hardware watchdog is off. On a Pi Zero, systemd can pause for longer
  than the watchdog's 15-second maximum while it reloads its configuration
  (during installs and package upgrades), and the watchdog would then reset
  the Pi mid-write. Earlier lite versions turned it on; the installer turns
  it off again. A crashed kiosk is still restarted by systemd and the health
  check.

Things you can do yourself:
- Use a 2 A power supply.
- Use a 720p screen mode (`RESOLUTION=1280x720@60`): less than half the
  pixels of 1080p to draw. This makes the biggest difference.
- If you don't use Raspberry Pi Connect, turn it off with `rpi-connect off`.
  It runs all the time in your own account and uses CPU and memory.
- Use a dashboard layout with little scrolling.
- SSH is the only service listening on the network (WebDriver listens on
  localhost only). Use key-only SSH: the installer warns if password logins
  are enabled but doesn't change it.

Not part of the lite version: audio alerts (not set up or tested with Cog)
and the X11 fallback.

## Development

```sh
bash tests/lint.sh                    # bash -n, shellcheck, systemd-analyze, JS checks
cd tests && npm install && npm test   # jsdom tests for the helper
sudo ./install.sh --skip-clone        # install from a local checkout
```
