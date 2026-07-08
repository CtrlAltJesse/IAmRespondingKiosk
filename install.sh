#!/usr/bin/env bash
#
# IAmRespondingKiosk installer
#
# Turns a fresh Raspberry Pi OS Bookworm (Lite recommended) install into an
# unattended, self-updating, keyboard/mouse-free kiosk that boots straight
# into an IAmResponding dashboard.
#
# First run (as root, from a git clone or piped via curl):
#   sudo ./install.sh --url https://dashboard.iamresponding.com
#
# This script is idempotent -- it's safe to re-run, and it re-runs itself
# automatically every night via the kiosk-selfupdate timer to pick up
# config/OS changes without anyone touching the device.
#
set -euo pipefail

CONFIG_FILE="/etc/default/iar-kiosk"
INSTALL_DIR="/opt/iar-kiosk"

# ---------------------------------------------------------------------------
# 1. Resolve configuration: built-in fallback -> saved config -> CLI flags
#    (each stage overrides the one before it)
# ---------------------------------------------------------------------------
KIOSK_USER="kiosk"
KIOSK_URL="https://dashboard.iamresponding.com"
REBOOT_CRON="0 4 * * *"
ENABLE_EXTENSION="1"

# Values saved from a previous run (e.g. the --url you set on day one)
# become the new defaults, so the nightly self-update never resets them.
if [[ -f "$CONFIG_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
fi

REPO_URL="https://github.com/CtrlAltJesse/IAmRespondingKiosk.git"
SKIP_CLONE="0"

usage() {
  cat <<USAGE
Usage: sudo $0 [options]

  --url URL             Dashboard URL to display (current: $KIOSK_URL)
  --user NAME           System user the kiosk runs as (current: $KIOSK_USER)
  --reboot-cron EXPR    Cron schedule for the nightly reboot (current: "$REBOOT_CRON")
  --repo URL            Git repo to clone for self-updates (default: $REPO_URL)
  --no-extension        Don't load the cookie-consent helper extension
  --skip-clone          Use this script's own directory instead of cloning
  -h, --help            Show this help text

Settings are saved to $CONFIG_FILE and persist across the nightly
self-update, so you only need to pass --url etc. once.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url) KIOSK_URL="$2"; shift 2 ;;
    --user) KIOSK_USER="$2"; shift 2 ;;
    --reboot-cron) REBOOT_CRON="$2"; shift 2 ;;
    --repo) REPO_URL="$2"; shift 2 ;;
    --no-extension) ENABLE_EXTENSION="0"; shift ;;
    --skip-clone) SKIP_CLONE="1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ "$EUID" -ne 0 ]]; then
  echo "This script needs to run as root, e.g.: sudo $0" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# 2. Get our own files onto the box
# ---------------------------------------------------------------------------
if [[ "$SKIP_CLONE" == "1" ]]; then
  INSTALL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  echo "==> Using local checkout at $INSTALL_DIR"
elif [[ -d "$INSTALL_DIR/.git" ]]; then
  echo "==> Updating existing checkout at $INSTALL_DIR"
  git -C "$INSTALL_DIR" pull --ff-only
else
  echo "==> Cloning $REPO_URL to $INSTALL_DIR"
  git clone --depth 1 "$REPO_URL" "$INSTALL_DIR"
fi

# ---------------------------------------------------------------------------
# 3. Packages
# ---------------------------------------------------------------------------
echo "==> Installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  cage greetd chromium git cron unattended-upgrades

# ---------------------------------------------------------------------------
# 4. Kiosk user
# ---------------------------------------------------------------------------
if ! id -u "$KIOSK_USER" &>/dev/null; then
  echo "==> Creating user '$KIOSK_USER'"
  useradd -m -s /bin/bash "$KIOSK_USER"
fi
usermod -aG video,input,render "$KIOSK_USER"
mkdir -p "/home/${KIOSK_USER}/.config/kiosk-chromium"
chown -R "${KIOSK_USER}:${KIOSK_USER}" "/home/${KIOSK_USER}/.config"

# ---------------------------------------------------------------------------
# 5. greetd: unattended login straight into the browser
# ---------------------------------------------------------------------------
echo "==> Configuring greetd"

EXT_DIR="$INSTALL_DIR/extensions/iar-autologin"
LOAD_EXT_FLAG=""
if [[ "$ENABLE_EXTENSION" == "1" && -d "$EXT_DIR" ]]; then
  LOAD_EXT_FLAG="--load-extension=$EXT_DIR"
fi

CHROMIUM_CMD="chromium --kiosk --ozone-platform=wayland --noerrdialogs --disable-infobars --disable-session-crashed-bubble --disable-features=TranslateUI --check-for-update-interval=31536000 --user-data-dir=/home/${KIOSK_USER}/.config/kiosk-chromium ${LOAD_EXT_FLAG} ${KIOSK_URL}"
CHROMIUM_CMD="$(echo "$CHROMIUM_CMD" | tr -s ' ')"

mkdir -p /etc/greetd
cat > /etc/greetd/config.toml <<EOF
[terminal]
vt = 1

[default_session]
command = "cage -s -- ${CHROMIUM_CMD}"
user = "${KIOSK_USER}"
EOF

systemctl enable greetd

# ---------------------------------------------------------------------------
# 6. Scheduled reboot
# ---------------------------------------------------------------------------
echo "==> Scheduling nightly reboot ($REBOOT_CRON)"
cat > /etc/cron.d/kiosk-reboot <<EOF
${REBOOT_CRON} root /sbin/reboot
EOF
chmod 644 /etc/cron.d/kiosk-reboot

# ---------------------------------------------------------------------------
# 7. Background updates: OS packages + the kiosk config itself
# ---------------------------------------------------------------------------
echo "==> Configuring unattended-upgrades"
install -m 644 "$INSTALL_DIR/config/20auto-upgrades" /etc/apt/apt.conf.d/20auto-upgrades
systemctl enable unattended-upgrades

echo "==> Installing self-update timer"
install -m 644 "$INSTALL_DIR/config/kiosk-selfupdate.service" /etc/systemd/system/kiosk-selfupdate.service
install -m 644 "$INSTALL_DIR/config/kiosk-selfupdate.timer" /etc/systemd/system/kiosk-selfupdate.timer
systemctl daemon-reload
systemctl enable --now kiosk-selfupdate.timer

# ---------------------------------------------------------------------------
# 8. Persist settings for next time (manual re-run or nightly self-update)
# ---------------------------------------------------------------------------
cat > "$CONFIG_FILE" <<EOF
KIOSK_USER="${KIOSK_USER}"
KIOSK_URL="${KIOSK_URL}"
REBOOT_CRON="${REBOOT_CRON}"
ENABLE_EXTENSION="${ENABLE_EXTENSION}"
EOF

# ---------------------------------------------------------------------------
# 9. Apply immediately if the kiosk is already running
# ---------------------------------------------------------------------------
if systemctl is-active --quiet greetd; then
  echo "==> Restarting greetd to apply changes"
  systemctl restart greetd
fi

echo
echo "==> Install complete."
echo "    Dashboard URL : $KIOSK_URL"
echo "    Kiosk user    : $KIOSK_USER"
echo "    Nightly reboot: $REBOOT_CRON"
echo
echo "First install? Reboot now to launch the kiosk: sudo reboot"
