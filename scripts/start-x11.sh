#!/usr/bin/env bash
# X11 fallback for the IAmResponding kiosk: xinit + Chromium, no window manager.
# Only used when install.sh was run with --x11 (it installs a drop-in that
# makes iar-kiosk.service run this instead of cage). Environment comes from
# /etc/iar-kiosk/kiosk.env via the service.
#
# Keep the Chromium flags below in sync with systemd/iar-kiosk.service.
set -euo pipefail

if [[ "${1:-}" != "--client" ]]; then
  # Server side: start Xorg on the service's VT (tty1) with this script as the client.
  exec xinit "$(readlink -f "$0")" --client -- /usr/bin/Xorg :0 vt1 -keeptty -nolisten tcp -nocursor -s 0 -dpms
fi

# Client side: running inside X.
xset s off -dpms s noblank 2>/dev/null || true

read -r -a extra_flags <<<"${CHROMIUM_EXTRA_FLAGS:-}"

# For audible alerts set CHROMIUM_FLAGS="--autoplay-policy=no-user-gesture-required"
# in /etc/iar-kiosk/kiosk.conf (disabled by default).
exec "${CHROMIUM_BIN:-chromium}" \
  --kiosk \
  --no-memcheck \
  --ozone-platform=x11 \
  --user-data-dir=/run/iar-kiosk/profile \
  --load-extension=/opt/iar-kiosk/extensions/iar-autologin \
  --noerrdialogs \
  --disable-session-crashed-bubble \
  --disable-infobars \
  --no-first-run \
  --disable-sync \
  --disable-component-update \
  --disable-background-networking \
  --disable-features=Translate,MediaRouter \
  --password-store=basic \
  --disable-smooth-scrolling \
  --renderer-process-limit=1 \
  --disk-cache-size=52428800 \
  "${extra_flags[@]}" \
  "${KIOSK_URL:?KIOSK_URL not set}"
