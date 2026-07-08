# IAmRespondingKiosk

Turns a Raspberry Pi into an unattended, self-updating kiosk that boots
straight into an IAmResponding dashboard — no keyboard, no mouse, no manual
login, ever.

## What it does

- Installs everything with one script (`install.sh`)
- Boots directly into a fullscreen browser, no window manager, no cursor,
  no login prompt (`greetd` + `cage`)
- Reboots itself on a schedule (`cron`)
- Logs in unattended and stays logged in across reboots (persistent Chromium
  profile)
- Keeps both the OS (`unattended-upgrades`) and its own config
  (`kiosk-selfupdate.timer`) up to date in the background

## Hardware / OS

- Raspberry Pi OS **Bookworm, Lite** (no desktop environment needed or
  wanted — this avoids fighting Wayfire/labwc autostart quirks entirely)
- **RAM:** Chromium wants at least ~1GB to run smoothly. An original Pi Zero
  W (512MB, single core) will work but can get sluggish under memory
  pressure. A Pi 3A+, Zero 2 W, or Pi 4 will feel noticeably better.

## Quick start

1. **Flash the SD card with Raspberry Pi Imager.** Click the gear icon
   (Ctrl+Shift+X) before writing to preconfigure hostname, Wi-Fi, locale,
   and an SSH key. This is what makes the whole setup keyboard/mouse-free —
   you never plug in a keyboard or monitor for OS setup at all.

2. **Boot it and SSH in:**
   ```
   ssh youruser@<hostname>.local
   ```

3. **Run the installer:**
   ```
   sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/master/install.sh)" -- --url https://dashboard.iamresponding.com
   ```
   or, from a cloned copy:
   ```
   git clone https://github.com/CtrlAltJesse/IAmRespondingKiosk.git
   cd IAmRespondingKiosk
   sudo ./install.sh --url https://dashboard.iamresponding.com
   ```

4. **Reboot and attach the display:**
   ```
   sudo reboot
   ```
   The Pi boots straight to the dashboard, fullscreen, with no login step.

## Configuration

All options are flags on `install.sh`. Whatever you pass on the first run
is saved to `/etc/default/iar-kiosk` and reused automatically by the nightly
self-update, so you only need to set these once.

| Flag | Default | Description |
|---|---|---|
| `--url URL` | `https://dashboard.iamresponding.com` | Dashboard URL to display |
| `--user NAME` | `kiosk` | Dedicated system user the browser runs as |
| `--reboot-cron EXPR` | `0 4 * * *` | Cron schedule for the nightly reboot |
| `--repo URL` | this repo | Where self-updates are pulled from |
| `--no-extension` | off | Skip loading the cookie-consent helper extension |
| `--skip-clone` | off | Use the script's own directory instead of cloning to `/opt/iar-kiosk` (useful when testing local changes before pushing) |

To change settings later, just re-run `install.sh` with new flags (locally,
or over SSH) — it's fully idempotent.

## How it fits together

- **`install.sh`** — the only thing you run by hand. Installs packages,
  creates the kiosk user, writes `/etc/greetd/config.toml`, drops the reboot
  cron job, configures `unattended-upgrades`, and installs the self-update
  timer. Safe to re-run any time.
- **`config/20auto-upgrades`** — non-interactive `unattended-upgrades`
  config (no TUI prompt during install).
- **`config/kiosk-selfupdate.{service,timer}`** — runs nightly at 03:00,
  `git pull`s this repo into `/opt/iar-kiosk`, and re-runs `install.sh` so
  config changes roll out to the device without anyone touching it. Per-device
  settings (URL, user, reboot time) are read from `/etc/default/iar-kiosk`
  and are never overwritten by a pull.
- **`extensions/iar-autologin/`** — a small unpacked Chromium extension that
  auto-dismisses cookie/consent banners so the kiosk never gets stuck
  waiting on a click no one is there to make. It does **not** handle
  credentials — actual login persistence comes from Chromium's
  `--user-data-dir` profile, which keeps the session cookie across reboots.
  Update the `SELECTORS` in `cookie-consent.js` to match the real banner on
  your dashboard.

## Why greetd + cage instead of a desktop environment

Raspberry Pi OS Bookworm defaults to Wayland, and the usual desktop
autostart mechanisms (Wayfire/labwc `autostart`, LXDE autostart files) are a
common source of flaky kiosk behavior — browser opening on the wrong HDMI
port, a few seconds of visible desktop before the browser launches, cursor
hiding tools like `unclutter` not working under Wayland at all.

`greetd` sidesteps all of that: it's a minimal login manager built
specifically to auto-start one command as one user, and `cage` is a Wayland
compositor that does exactly one thing — run a single app fullscreen, no
window manager, no desktop, no cursor unless something moves one. If
Chromium crashes, `greetd` restarts the session automatically.

## Troubleshooting

- **Nothing shows up on boot:** `systemctl status greetd` and
  `journalctl -u greetd -b` on the console (or over SSH).
- **Test the kiosk command manually:** log in on the physical console as the
  kiosk user and run the `cage -s -- chromium ...` command from
  `/etc/greetd/config.toml` directly — `-s` lets you switch back to another
  VT if something goes wrong.
- **Confirm the reboot job is installed:** `cat /etc/cron.d/kiosk-reboot`
- **Confirm self-update is running:** `systemctl list-timers kiosk-selfupdate`

## Security notes

- The kiosk runs as a dedicated, unprivileged `kiosk` user — never the
  default `pi` account.
- If you're managing more than one of these (multiple stations, multiple
  screens), consider putting each device on a private mesh network (e.g.
  Tailscale/WireGuard) rather than exposing SSH publicly — the self-update
  timer only needs outbound access to pull from GitHub, and you still get
  remote shell access for maintenance without opening any inbound ports.
