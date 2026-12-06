#!/usr/bin/env bash
#
# IAmRespondingKiosk installer -- lite version (branch rpi0)
#
# Turns Raspberry Pi OS Lite (32-bit, Trixie) on a Raspberry Pi Zero / Zero W
# into a kiosk that boots straight into an IAmResponding dashboard and logs
# itself in. A Pi Zero has too little memory for Chromium, so the lite version
# uses Cog (WPE WebKit) instead; see scripts/lite-session.sh.
#
#   sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/rpi0/install.sh)"
#
# Safe to re-run: every step checks before it changes anything.
# Run with --help for options.
#
set -euo pipefail
umask 022

INSTALL_DIR=/opt/iar-kiosk
CONF_DIR=/etc/iar-kiosk
CONF="$CONF_DIR/kiosk.conf"
STATE_DIR=/var/lib/iar-kiosk
REPO_URL="${IAR_KIOSK_REPO:-https://github.com/CtrlAltJesse/IAmRespondingKiosk.git}"
KIOSK_USER=kiosk
DEFAULT_URL=https://dashboard.iamresponding.com
# Lite installs follow lite release tags (lite-v1.2) or, without one, this
# branch; never the full version's v1.2 tags or master.
LITE_BRANCH=rpi0
LITE_TAG_RE='^lite-v[0-9]+(\.[0-9]+)*$'

PACKAGES=(cage seatd cog wpewebkit-driver jq curl fonts-noto-core git unattended-upgrades zram-tools)
UNITS=(
  iar-kiosk.service
  iar-kiosk-healthcheck.service iar-kiosk-healthcheck.timer
  iar-kiosk-restart.service iar-kiosk-restart.timer
  iar-kiosk-reboot.service iar-kiosk-reboot.timer
  iar-kiosk-update.service iar-kiosk-update.timer
  iar-kiosk-wifi-powersave.service
)
TIMERS=(iar-kiosk-healthcheck.timer iar-kiosk-restart.timer iar-kiosk-reboot.timer iar-kiosk-update.timer)
# Units a wall display doesn't need. man-db.timer rebuilds the manual-page
# index, which takes minutes of CPU on a Pi Zero.
UNUSED_UNITS=(
  bluetooth.service hciuart.service triggerhappy.service triggerhappy.socket
  avahi-daemon.service avahi-daemon.socket ModemManager.service man-db.timer
)
# apt's own timers run at 6:00 and 6:00/18:00 plus up to 12 h of random delay,
# so on a Pi Zero package downloads and upgrades slow the dashboard during the
# day. Move them to the night, clear of the 2:00 reboot and 3:00 restart.
APT_TIMER_DROPINS=(
  "apt-daily.timer|*-*-* 23:00"
  "apt-daily-upgrade.timer|*-*-* 00:00"
)

DRY_RUN=0
UNINSTALL=0
SKIP_CLONE=0
NO_RESTART=0
OPT_BRANCH=""
OPT_BRANCH_SET=0
OPT_URL=""
CHANGED=0
LAST_WRITTEN=0
JOURNALD_RESTART=0
NEED_REBOOT=0
WARNINGS=()

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
say()  { printf '==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; WARNINGS+=("$*"); }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Run a command that changes the system (printed instead in --dry-run).
run() {
  if ((DRY_RUN)); then
    printf '    [dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

# put_file DEST MODE OWNER [--secret] < content
# Writes stdin to DEST only if content, mode or owner differ.
put_file() {
  local dest=$1 mode=$2 owner=$3 secret=${4:-} tmp
  LAST_WRITTEN=0
  tmp="$(mktemp)"
  cat >"$tmp"
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest" \
     && [[ "$(stat -c '%a %U:%G' "$dest" 2>/dev/null)" == "${mode#0} $owner" ]]; then
    rm -f "$tmp"
    return 0
  fi
  CHANGED=1
  LAST_WRITTEN=1
  if ((DRY_RUN)); then
    if [[ -n "$secret" ]]; then
      note "[dry-run] would write $dest ($mode $owner, contents hidden)"
    else
      note "[dry-run] would write $dest ($mode $owner)"
    fi
    rm -f "$tmp"
    return 0
  fi
  # Write next to the file, flush it to the SD card, then rename over the old
  # one: if the Pi loses power, the file is either old or new, never empty.
  install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$tmp" "$dest.iar-new"
  rm -f "$tmp"
  sync "$dest.iar-new"
  mv -f "$dest.iar-new" "$dest"
  sync "$(dirname "$dest")"
  note "wrote $dest"
}

# copy_file SRC DEST MODE
copy_file() { put_file "$2" "$3" root:root <"$1"; }

remove_file() {
  if [[ -e "$1" || -L "$1" ]]; then
    CHANGED=1
    run rm -f "$1"
  fi
}

# conf_get FILE KEY: read one value from a shell-style config file in a
# subshell, so nothing else from the file (e.g. the password) leaks out.
conf_get() {
  (
    # shellcheck source=/dev/null
    source "$1" >/dev/null 2>&1 || true
    printf '%s' "${!2:-}"
  )
}

# changed_since_start FILE SERVICE: FILE is newer than SERVICE's last start,
# e.g. because an earlier run wrote it and was interrupted before restarting.
changed_since_start() {
  local started
  started="$(systemctl show -P ActiveEnterTimestamp "$2" 2>/dev/null || true)"
  [[ -f "$1" && -n "$started" ]] || return 1
  started="$(date -d "$started" +%s 2>/dev/null)" || return 1
  (($(stat -c %Y "$1") > started))
}

pkg_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'; }
unit_exists()   { [[ -n "$(systemctl list-unit-files --no-legend "$1" 2>/dev/null)" ]]; }

enable_unit() {
  if ! systemctl is-enabled --quiet "$1" 2>/dev/null; then
    run systemctl enable --quiet "$1"
  fi
}

usage() {
  cat <<'USAGE'
Usage: sudo install.sh [options]

  --url URL        Dashboard URL (default: https://dashboard.iamresponding.com)
  --branch NAME    Git branch to install and follow for updates
                   (default: newest lite-v* release tag, falling back to rpi0)
  --skip-clone     Use the files next to this script instead of cloning
  --dry-run        Show what would change without changing anything
  --uninstall      Remove the kiosk (packages are left installed)
  -h, --help       Show this help

Unattended installs: set IAR_AGENCY, IAR_USER, IAR_PASS and optionally KIOSK_URL
in the environment, e.g.  sudo IAR_AGENCY=MYAGENCY IAR_USER=me IAR_PASS=secret ./install.sh
USAGE
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
ORIG_ARGS=("$@")
while (($#)); do
  case "$1" in
    --dry-run)    DRY_RUN=1 ;;
    --uninstall)  UNINSTALL=1 ;;
    --skip-clone) SKIP_CLONE=1 ;;
    --no-restart) NO_RESTART=1 ;; # internal: used by scripts/update.sh
    --branch)     [[ $# -ge 2 ]] || die "--branch needs a value"; OPT_BRANCH=$2; OPT_BRANCH_SET=1; shift ;;
    --branch=*)   OPT_BRANCH=${1#*=}; OPT_BRANCH_SET=1 ;;
    --url)        [[ $# -ge 2 ]] || die "--url needs a value"; OPT_URL=$2; shift ;;
    --url=*)      OPT_URL=${1#*=} ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

# Directory this script lives in (empty when piped through bash -c).
SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------
preflight() {
  local problems=() arch=""
  [[ $EUID -eq 0 ]] || problems+=("must run as root (use sudo)")
  if [[ ! -f /etc/debian_version ]] || ! command -v dpkg >/dev/null 2>&1; then
    problems+=("needs a Debian-based OS (Raspberry Pi OS Lite, 32-bit, Trixie)")
  else
    arch="$(dpkg --print-architecture)"
    [[ "$arch" == arm64 || "$arch" == armhf || "$arch" == armel ]] \
      || problems+=("needs an ARM Raspberry Pi (this system is $arch)")
  fi
  command -v systemctl >/dev/null 2>&1 || problems+=("needs systemd")
  ((${#problems[@]})) || return 0
  local p
  if ((DRY_RUN)); then
    for p in "${problems[@]}"; do warn "$p (ignored for --dry-run)"; done
  else
    for p in "${problems[@]}"; do printf 'ERROR: %s\n' "$p" >&2; done
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Phase 1: get the repo into /opt/iar-kiosk, then hand over to its install.sh
# ---------------------------------------------------------------------------
resolve_ref() {
  if [[ -n "$1" ]]; then
    git -C "$INSTALL_DIR" rev-parse --verify --quiet "origin/$1^{commit}" >/dev/null \
      || die "branch '$1' not found in $REPO_URL"
    echo "origin/$1"
    return
  fi
  local tag
  # Lite release tags only (lite-v1.2.3): git's version sort would rank
  # suffixed tags such as lite-v1.2.3-rc1 above lite-v1.2.3.
  tag="$(git -C "$INSTALL_DIR" tag -l --sort=-v:refname | grep -E "$LITE_TAG_RE" | head -n1 || true)"
  echo "${tag:-origin/$LITE_BRANCH}"
}

bootstrap() {
  local branch=$OPT_BRANCH
  if ((!OPT_BRANCH_SET)) && [[ -r "$CONF" ]]; then
    branch="$(conf_get "$CONF" KIOSK_BRANCH)"
  fi

  if ((DRY_RUN)); then
    if [[ -d "$INSTALL_DIR/.git" ]]; then
      note "[dry-run] would fetch $REPO_URL in $INSTALL_DIR and check out ${branch:-the newest lite tag}"
    else
      note "[dry-run] would clone $REPO_URL to $INSTALL_DIR and check out ${branch:-the newest lite tag}"
    fi
    [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/systemd/iar-kiosk.service" ]] \
      || { note "[dry-run] no local copy of the repo to compare against; stopping here"; exit 0; }
    note "[dry-run] continuing with the files in $SCRIPT_DIR"
    SRC_DIR=$SCRIPT_DIR
    return
  fi

  if ! command -v git >/dev/null 2>&1; then
    say "Installing git"
    DEBIAN_FRONTEND=noninteractive apt-get update -q
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends git
  fi

  if [[ -d "$INSTALL_DIR/.git" ]]; then
    say "Fetching updates in $INSTALL_DIR"
    git -C "$INSTALL_DIR" fetch --quiet --tags --prune --force origin
  elif [[ -e "$INSTALL_DIR" ]]; then
    die "$INSTALL_DIR exists but is not a git checkout. Remove it, or run install.sh from it with --skip-clone."
  else
    say "Cloning $REPO_URL to $INSTALL_DIR"
    git clone --quiet "$REPO_URL" "$INSTALL_DIR"
  fi

  local ref
  ref="$(resolve_ref "$branch")"
  if [[ "$(git -C "$INSTALL_DIR" rev-parse HEAD)" != "$(git -C "$INSTALL_DIR" rev-parse "$ref^{commit}")" ]]; then
    say "Checking out $ref"
    git -C "$INSTALL_DIR" checkout --quiet --detach "$ref"
  fi

  # Continue with the installer from the checked-out version, so the
  # installer and the units it installs always match.
  local args=("${ORIG_ARGS[@]}")
  if ((!OPT_BRANCH_SET)) && [[ -n "$branch" ]]; then
    args+=(--branch "$branch")
  fi
  exec bash "$INSTALL_DIR/install.sh" --skip-clone "${args[@]}"
}

# Used with --skip-clone: make sure the files end up in /opt/iar-kiosk.
use_local_copy() {
  [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/systemd/iar-kiosk.service" ]] \
    || die "--skip-clone needs install.sh to be run from a copy of the repo"
  SRC_DIR=$SCRIPT_DIR
  [[ "$SCRIPT_DIR" == "$INSTALL_DIR" ]] && return 0
  if [[ -d "$INSTALL_DIR/.git" ]]; then
    die "$INSTALL_DIR is a git checkout managed by the updater; run $INSTALL_DIR/install.sh --skip-clone instead"
  fi
  say "Copying $SCRIPT_DIR to $INSTALL_DIR"
  if ((DRY_RUN)); then
    note "[dry-run] would copy the repo (without .git) to $INSTALL_DIR"
    return 0
  fi
  mkdir -p "$INSTALL_DIR"
  tar -C "$SCRIPT_DIR" --exclude=.git --exclude=tests/node_modules \
      --exclude=extensions/iar-autologin/config.js -cf - . \
    | tar -C "$INSTALL_DIR" --no-same-owner -xf - # root-owned: these scripts run as root
  SRC_DIR=$INSTALL_DIR
}

# ---------------------------------------------------------------------------
# Configuration: defaults < old config < kiosk.conf < environment < flags
# ---------------------------------------------------------------------------
read_tty() { # read_tty VAR PROMPT [secret]
  local _v
  printf '%s' "$2" >/dev/tty
  if [[ -n "${3:-}" ]]; then
    IFS= read -rs _v </dev/tty
    printf '\n' >/dev/tty
  else
    IFS= read -r _v </dev/tty
  fi
  printf -v "$1" '%s' "$_v"
}

tty_available() { [[ -t 0 ]] || { : </dev/tty; } 2>/dev/null; }

load_config() {
  # Environment values win over the saved file, so remember them first.
  local env_url=${KIOSK_URL:-} env_agency=${IAR_AGENCY:-} env_user=${IAR_USER:-} env_pass=${IAR_PASS:-}

  KIOSK_URL="" IAR_AGENCY="" IAR_USER="" IAR_PASS="" RESOLUTION="" DEVICE_SCALE="" COG_FLAGS="" KIOSK_BRANCH=""
  # Settings from the earlier greetd-based version of this installer.
  if [[ -r /etc/default/iar-kiosk ]]; then
    KIOSK_URL="$(conf_get /etc/default/iar-kiosk KIOSK_URL)"
  fi
  if [[ -r "$CONF" ]]; then
    # shellcheck source=/dev/null
    source "$CONF"
  fi

  [[ -n "$env_url" ]]  && KIOSK_URL=$env_url
  [[ -n "$env_agency" ]] && IAR_AGENCY=$env_agency
  [[ -n "$env_user" ]] && IAR_USER=$env_user
  [[ -n "$env_pass" ]] && IAR_PASS=$env_pass
  [[ -n "$OPT_URL" ]]  && KIOSK_URL=$OPT_URL
  ((OPT_BRANCH_SET))   && KIOSK_BRANCH=$OPT_BRANCH
  KIOSK_URL=${KIOSK_URL:-$DEFAULT_URL}

  if [[ -z "$IAR_AGENCY" || -z "$IAR_USER" || -z "$IAR_PASS" ]]; then
    if ((DRY_RUN)); then
      note "[dry-run] would prompt for the IAmResponding agency, username and password"
      IAR_AGENCY=${IAR_AGENCY:-dry-run-agency} IAR_USER=${IAR_USER:-dry-run-user} IAR_PASS=${IAR_PASS:-dry-run-pass}
    elif tty_available; then
      echo
      echo "IAmResponding login for the dashboard, exactly as on the IAmResponding"
      echo "login page (case sensitive; stored in $CONF, mode 0600)"
      [[ -n "$IAR_AGENCY" ]] || read_tty IAR_AGENCY "  Agency login name: "
      [[ -n "$IAR_USER" ]] || read_tty IAR_USER "  Username: "
      [[ -n "$IAR_PASS" ]] || read_tty IAR_PASS "  Password: " secret
      echo
    elif [[ -n "$IAR_USER" && -n "$IAR_PASS" ]]; then
      # e.g. the nightly self-update of an install made before IAR_AGENCY existed:
      # don't fail (that would roll the update back every night), just say so.
      warn "IAR_AGENCY is not set in $CONF, so the kiosk cannot sign in. Add it, then: sudo systemctl restart iar-kiosk"
    else
      die "no terminal to prompt on: set IAR_AGENCY, IAR_USER and IAR_PASS in the environment"
    fi
  fi
  [[ -n "$IAR_USER" && -n "$IAR_PASS" ]] || die "IAR username and password are required"

  [[ "$KIOSK_URL" =~ ^https?://[^[:space:]\"\\\`\$]+$ ]] || die "invalid URL: $KIOSK_URL"
  [[ -z "$RESOLUTION" || "$RESOLUTION" =~ ^[0-9]+x[0-9]+(@[0-9]+)?$ ]] \
    || die "RESOLUTION must look like 1920x1080 or 1920x1080@60 (got: $RESOLUTION)"
  [[ -z "$DEVICE_SCALE" || "$DEVICE_SCALE" =~ ^[0-9]+(\.[0-9]+)?$ ]] \
    || die "DEVICE_SCALE must be a number such as 1.25 (got: $DEVICE_SCALE)"
  [[ -z "$COG_FLAGS" || "$COG_FLAGS" =~ ^[A-Za-z0-9=,._:/\ -]+$ ]] \
    || die "COG_FLAGS contains unsupported characters (got: $COG_FLAGS)"
}

write_config() {
  say "Writing $CONF"
  [[ -d "$CONF_DIR" ]] || run install -d -m 0755 -o root -g root "$CONF_DIR"
  {
    echo "# IAmResponding kiosk settings. See $INSTALL_DIR/config/kiosk.conf.example"
    echo "# After editing: sudo systemctl restart iar-kiosk"
    local k
    for k in KIOSK_URL IAR_AGENCY IAR_USER IAR_PASS RESOLUTION DEVICE_SCALE COG_FLAGS KIOSK_BRANCH; do
      printf '%s=%q\n' "$k" "${!k}"
    done
  } | put_file "$CONF" 0600 root:root --secret
}

# ---------------------------------------------------------------------------
# Install steps
# ---------------------------------------------------------------------------
install_packages() {
  say "Checking packages"
  local wanted=("${PACKAGES[@]}") missing=() p
  [[ -e /sys/class/net/wlan0 ]] && wanted+=(iw)
  for p in "${wanted[@]}"; do pkg_installed "$p" || missing+=("$p"); done

  if ((${#missing[@]} == 0)); then
    note "all packages already installed"
    return
  fi
  note "installing ${missing[*]} (on a Pi Zero this can take 30 minutes or more)"
  export DEBIAN_FRONTEND=noninteractive
  run apt-get update -q
  CHANGED=1
  run apt-get install -y -q --no-install-recommends "${missing[@]}"
}

create_user() {
  say "Checking user '$KIOSK_USER'"
  local groups=() g
  for g in video render input; do getent group "$g" >/dev/null && groups+=("$g"); done
  if ! id -u "$KIOSK_USER" >/dev/null 2>&1; then
    CHANGED=1
    # No password (locked), no sudo, no login shell.
    run useradd --create-home --shell /usr/sbin/nologin --comment "IAmResponding kiosk" "$KIOSK_USER"
  fi
  for g in "${groups[@]}"; do
    if ! id -nG "$KIOSK_USER" 2>/dev/null | tr ' ' '\n' | grep -qx "$g"; then
      CHANGED=1
      run usermod -aG "$g" "$KIOSK_USER"
    fi
  done
}

render_runtime_config() {
  say "Rendering kiosk.env and the auto-login config"
  if ((DRY_RUN)); then
    note "[dry-run] would run $INSTALL_DIR/scripts/render-config.sh"
    return
  fi
  local before after
  local files=("$CONF_DIR/kiosk.env" "$INSTALL_DIR/extensions/iar-autologin/config.js") before after
  # "|| true": on a first install the files don't exist yet.
  before="$({ cat "${files[@]}" 2>/dev/null || true; } | cksum)"
  "$INSTALL_DIR/scripts/render-config.sh"
  after="$({ cat "${files[@]}" 2>/dev/null || true; } | cksum)"
  [[ "$before" == "$after" ]] || CHANGED=1
}

install_units() {
  say "Installing systemd units"
  local u
  for u in "${UNITS[@]}"; do
    if [[ "$u" == iar-kiosk-wifi-powersave.service && ! -e /sys/class/net/wlan0 ]]; then
      remove_file "/etc/systemd/system/$u"
      continue
    fi
    copy_file "$SRC_DIR/systemd/$u" "/etc/systemd/system/$u" 0644
  done
  remove_file /etc/systemd/system/iar-kiosk.service.d/x11.conf # not supported by the lite version

  say "Installing system configuration"
  copy_file "$SRC_DIR/config/journald.conf"        /etc/systemd/journald.conf.d/iar-kiosk.conf 0644
  JOURNALD_RESTART=$LAST_WRITTEN
  changed_since_start /etc/systemd/journald.conf.d/iar-kiosk.conf systemd-journald.service && JOURNALD_RESTART=1
  copy_file "$SRC_DIR/config/20auto-upgrades"      /etc/apt/apt.conf.d/20auto-upgrades 0644
  copy_file "$SRC_DIR/config/52iar-kiosk-upgrades" /etc/apt/apt.conf.d/52iar-kiosk-upgrades 0644
}

boot_dir() {
  if [[ -f /boot/firmware/config.txt ]]; then echo /boot/firmware
  elif [[ -f /boot/config.txt ]]; then echo /boot
  fi
}

tune_pi() {
  say "Applying Raspberry Pi Zero tuning"
  ((DRY_RUN)) || mkdir -p "$STATE_DIR"

  # zram swap instead of an SD-card swap file.
  put_file /etc/default/zramswap 0644 root:root <<'EOF'
# Managed by IAmRespondingKiosk: compressed swap in RAM (about half of RAM).
# lz4: much cheaper than zstd on the Pi Zero's single 1 GHz core.
ALGO=lz4
PERCENT=50
PRIORITY=100
EOF
  if unit_exists dphys-swapfile.service && systemctl is-enabled --quiet dphys-swapfile.service 2>/dev/null; then
    CHANGED=1
    run dphys-swapfile swapoff || true
    run systemctl disable --now --quiet dphys-swapfile.service
    ((DRY_RUN)) || touch "$STATE_DIR/dphys-swapfile-disabled"
  fi
  if swapon --show=NAME --noheadings 2>/dev/null | grep -q zram \
     && ! systemctl is-active --quiet zramswap.service 2>/dev/null; then
    note "zram swap is already provided by the OS; leaving zramswap.service off"
  elif unit_exists zramswap.service || ((DRY_RUN)); then
    enable_unit zramswap.service
    # Not fatal: swap is tuning, the kiosk must still get installed.
    systemctl is-active --quiet zramswap.service 2>/dev/null || run systemctl start zramswap.service \
      || warn "could not start zram swap now (see: journalctl -u zramswap); it will be retried at boot"
  fi

  # GPU driver needed by cage/Wayland.
  local boot
  boot="$(boot_dir)"
  if [[ -z "$boot" ]]; then
    warn "no config.txt in /boot/firmware or /boot; skipping display settings"
  else
    if grep -qE '^[[:space:]]*dtoverlay=vc4-kms-v3d' "$boot/config.txt"; then
      : # already set
    elif grep -qE '^[[:space:]]*dtoverlay=vc4-fkms-v3d' "$boot/config.txt"; then
      warn "$boot/config.txt uses vc4-fkms-v3d; change it to dtoverlay=vc4-kms-v3d for cage/Wayland (not changed automatically)"
    else
      CHANGED=1 NEED_REBOOT=1
      note "adding dtoverlay=vc4-kms-v3d to $boot/config.txt (needs a reboot)"
      [[ -e "$boot/config.txt.iar-kiosk.bak" ]] || run cp "$boot/config.txt" "$boot/config.txt.iar-kiosk.bak"
      if ((!DRY_RUN)); then printf '\n[all]\ndtoverlay=vc4-kms-v3d\n' >>"$boot/config.txt"; fi
    fi

    # A video= this installer added earlier, for a RESOLUTION that has since
    # been changed or removed: take it out (only ours, never the user's own).
    local old_video=""
    [[ -s "$STATE_DIR/cmdline-video" ]] && old_video="$(<"$STATE_DIR/cmdline-video")"
    if [[ -n "$old_video" && "$old_video" != "video=HDMI-A-1:$RESOLUTION" ]]; then
      CHANGED=1 NEED_REBOOT=1
      note "removing $old_video from $boot/cmdline.txt (needs a reboot)"
      run sed -i "s# $old_video##" "$boot/cmdline.txt"
      run rm -f "$STATE_DIR/cmdline-video"
    fi

    if [[ -n "$RESOLUTION" ]]; then
      if grep -qE '(^|[[:space:]])video=' "$boot/cmdline.txt"; then
        grep -qE "(^|[[:space:]])video=HDMI-A-1:$RESOLUTION([[:space:]]|$)" "$boot/cmdline.txt" \
          || warn "cmdline.txt already has a video= parameter; not changing it to $RESOLUTION"
      else
        CHANGED=1 NEED_REBOOT=1
        note "adding video=HDMI-A-1:$RESOLUTION to $boot/cmdline.txt (needs a reboot)"
        [[ -e "$boot/cmdline.txt.iar-kiosk.bak" ]] || run cp "$boot/cmdline.txt" "$boot/cmdline.txt.iar-kiosk.bak"
        run sed -i "1 s/\$/ video=HDMI-A-1:$RESOLUTION/" "$boot/cmdline.txt"
        ((DRY_RUN)) || echo "video=HDMI-A-1:$RESOLUTION" >"$STATE_DIR/cmdline-video"
      fi
    fi
  fi

  trim_background
}

# Everything running that isn't the kiosk costs a Pi Zero speed or memory.
trim_background() {
  say "Turning off background work a wall display doesn't need"
  local unit
  for unit in "${UNUSED_UNITS[@]}"; do
    # Only "enabled": static units (e.g. man-db.service) can't be disabled.
    if [[ "$(systemctl is-enabled "$unit" 2>/dev/null)" == enabled ]]; then
      CHANGED=1
      run systemctl disable --now --quiet "$unit"
      ((DRY_RUN)) || echo "$unit" >>"$STATE_DIR/disabled-units"
    fi
  done

  # The man-db index is also rebuilt after every package install or upgrade.
  if [[ -e /var/lib/man-db/auto-update ]]; then
    CHANGED=1
    run rm -f /var/lib/man-db/auto-update
    ((DRY_RUN)) || touch "$STATE_DIR/man-db-auto-update-off"
  fi

  # Bluetooth media-player proxy, started in every login session (including
  # the kiosk's). Bluetooth itself is off.
  if [[ -e /usr/lib/systemd/user/mpris-proxy.service && ! -L /etc/systemd/user/mpris-proxy.service ]]; then
    CHANGED=1
    run systemctl --global mask --quiet mpris-proxy.service
    ((DRY_RUN)) || touch "$STATE_DIR/mpris-proxy-masked"
  fi

  local entry timer when
  for entry in "${APT_TIMER_DROPINS[@]}"; do
    timer=${entry%%|*} when=${entry#*|}
    unit_exists "$timer" || continue
    printf '%s\n' "# Managed by IAmRespondingKiosk: run at night, not during the day." \
      "[Timer]" "OnCalendar=" "OnCalendar=$when" "RandomizedDelaySec=30min" \
      | put_file "/etc/systemd/system/$timer.d/iar-kiosk.conf" 0644 root:root
  done
}

# Earlier lite versions turned on the Pi's hardware watchdog (15 s, the most
# the Pi Zero's hardware allows). A Pi Zero can't keep that promise: during
# a systemd reload, which every install and many package upgrades do, PID 1
# waits on generators (cloud-init, netplan, rpi-swap) for longer than 15 s
# and the watchdog resets the Pi, half way through writing files. Turn it
# off now, over D-Bus (a reload is exactly what triggers the reset), and for
# good by removing the setting. The kiosk itself is still restarted by
# systemd (Restart=always) and the health check.
no_watchdog() {
  local f=/etc/systemd/system.conf.d/iar-kiosk-watchdog.conf
  [[ -e "$f" ]] || return 0
  say "Turning off the hardware watchdog (it resets a busy Pi Zero)"
  if [[ "$(systemctl show -P RuntimeWatchdogUSec 2>/dev/null || true)" != 0 ]]; then
    run busctl set-property org.freedesktop.systemd1 /org/freedesktop/systemd1 \
        org.freedesktop.systemd1.Manager RuntimeWatchdogUSec t 0 \
      || warn "could not turn the watchdog off now; it is off after the next reboot"
  fi
  remove_file "$f"
  ((DRY_RUN)) || sync
}

cleanup_legacy() {
  # Earlier greetd-based installer from this repo.
  if [[ -f /etc/greetd/config.toml ]] && grep -q 'cage -s' /etc/greetd/config.toml \
     && systemctl is-enabled --quiet greetd.service 2>/dev/null; then
    say "Disabling greetd from the previous version of this installer"
    CHANGED=1
    run systemctl disable --quiet greetd.service
  fi
  if [[ -e /etc/systemd/system/kiosk-selfupdate.timer ]]; then
    run systemctl disable --now --quiet kiosk-selfupdate.timer || true
  fi
  remove_file /etc/systemd/system/kiosk-selfupdate.timer
  remove_file /etc/systemd/system/kiosk-selfupdate.service
  remove_file /etc/cron.d/kiosk-reboot
  remove_file /etc/default/iar-kiosk
  # Weekly reboot from the old manual guide; replaced by iar-kiosk-reboot.timer.
  if grep -qE '^[[:space:]]*0[[:space:]]+2[[:space:]]+\*[[:space:]]+\*[[:space:]]+2[[:space:]]+root[[:space:]]+(/sbin/)?reboot' /etc/crontab 2>/dev/null; then
    say "Removing the old weekly reboot line from /etc/crontab"
    CHANGED=1
    run sed -i.iar-kiosk.bak -E '/^[[:space:]]*0[[:space:]]+2[[:space:]]+\*[[:space:]]+\*[[:space:]]+2[[:space:]]+root[[:space:]]+(\/sbin\/)?reboot/d' /etc/crontab
  fi
}

enable_units() {
  say "Enabling services"
  if ((CHANGED)) || ((DRY_RUN)); then
    run systemctl daemon-reload
  fi
  local target
  target="$(systemctl get-default 2>/dev/null || true)"
  if [[ "$target" != multi-user.target ]]; then
    if ((!DRY_RUN)) && [[ -n "$target" ]]; then echo "$target" >"$STATE_DIR/previous-default-target"; fi
    run systemctl set-default multi-user.target
  fi
  enable_unit iar-kiosk.service
  [[ -e /sys/class/net/wlan0 ]] && enable_unit iar-kiosk-wifi-powersave.service
  local t
  for t in "${TIMERS[@]}"; do
    enable_unit "$t"
    systemctl is-active --quiet "$t" 2>/dev/null || run systemctl start "$t"
  done

  if ((JOURNALD_RESTART)); then
    run systemctl restart systemd-journald
  fi
}

security_checks() {
  if command -v sshd >/dev/null 2>&1; then
    local sshd_cfg
    sshd_cfg="$(sshd -T 2>/dev/null || true)"
    if grep -qiE '^(passwordauthentication|kbdinteractiveauthentication) yes' <<<"$sshd_cfg"; then
      warn "SSH allows password logins. Consider key-only SSH: set 'PasswordAuthentication no' in /etc/ssh/sshd_config.d/ (not changed by this installer)."
    fi
  fi
  if command -v ss >/dev/null 2>&1; then
    local others
    others="$(ss -Htlnp 2>/dev/null | awk '$4 !~ /:22$/ && $4 !~ /^(127\.|\[::1\]|\[::ffff:127\.)/' || true)"
    [[ -z "$others" ]] || warn "TCP services other than sshd are listening:"$'\n'"$others"
  fi
}

summary() {
  echo
  say "IAmResponding kiosk installed$( ((DRY_RUN)) && echo ' (dry run, nothing changed)')"
  note "Dashboard URL : $KIOSK_URL"
  note "IAR agency    : ${IAR_AGENCY:-(not set)}"
  note "IAR username  : $IAR_USER"
  note "Browser       : Cog (WPE WebKit), lite version"
  note "Code          : $INSTALL_DIR @ $(git -C "$INSTALL_DIR" describe --tags --always 2>/dev/null || echo 'local copy')"
  note "Updates       : ${KIOSK_BRANCH:-newest lite release tag, else $LITE_BRANCH} (nightly, iar-kiosk-update.timer)"
  note "Settings      : $CONF"
  note "Logs          : journalctl -t iar-kiosk -f   (service events: -u iar-kiosk)"
  note "Schedules     : browser restart 03:00 daily, reboot Tuesday 02:00, health check every 5 min"
  if ((${#WARNINGS[@]})); then
    echo
    local w
    for w in "${WARNINGS[@]}"; do printf 'WARNING: %s\n' "$w"; done
  fi
  echo
}

offer_reboot() {
  ((DRY_RUN)) && return 0
  # Everything written above (including /boot, which is FAT) reaches the SD
  # card now, not only when the kernel gets round to it.
  sync
  if ((CHANGED == 0)); then
    note "Nothing changed."
    return 0
  fi
  if systemctl is-active --quiet iar-kiosk.service && ((!NEED_REBOOT)); then
    if ((!NO_RESTART)); then
      say "Restarting iar-kiosk.service to apply changes"
      systemctl restart iar-kiosk.service
    fi
    return 0
  fi
  tty_available || { note "Reboot to apply the changes and start the kiosk: sudo reboot"; return 0; }
  local answer=""
  read_tty answer "Reboot now to apply the changes and start the kiosk? [y/N] "
  if [[ "$answer" =~ ^[Yy] ]]; then
    systemctl reboot
  else
    note "Start it later with: sudo reboot"
  fi
}

# ---------------------------------------------------------------------------
# Uninstall
# ---------------------------------------------------------------------------
uninstall() {
  say "Uninstalling the IAmResponding kiosk"
  local u
  for u in "${TIMERS[@]}" "${UNITS[@]}"; do
    if unit_exists "$u"; then run systemctl disable --now --quiet "$u" || true; fi
    remove_file "/etc/systemd/system/$u"
  done
  remove_file /etc/systemd/system/iar-kiosk.service.d/x11.conf
  [[ -d /etc/systemd/system/iar-kiosk.service.d ]] && run rmdir --ignore-fail-on-non-empty /etc/systemd/system/iar-kiosk.service.d
  remove_file /etc/systemd/system.conf.d/iar-kiosk-watchdog.conf
  remove_file /etc/systemd/journald.conf.d/iar-kiosk.conf
  remove_file /etc/apt/apt.conf.d/52iar-kiosk-upgrades
  local entry
  for entry in "${APT_TIMER_DROPINS[@]}"; do
    remove_file "/etc/systemd/system/${entry%%|*}.d/iar-kiosk.conf"
    [[ -d "/etc/systemd/system/${entry%%|*}.d" ]] && run rmdir --ignore-fail-on-non-empty "/etc/systemd/system/${entry%%|*}.d"
  done
  if [[ -e "$STATE_DIR/mpris-proxy-masked" ]]; then
    run systemctl --global unmask --quiet mpris-proxy.service || true
  fi
  run systemctl daemon-reload

  local boot
  boot="$(boot_dir)"
  if [[ -n "$boot" && -s "$STATE_DIR/cmdline-video" ]]; then
    local token
    token="$(<"$STATE_DIR/cmdline-video")"
    note "removing $token from $boot/cmdline.txt"
    run sed -i "s# $token##" "$boot/cmdline.txt"
  fi
  if [[ -s "$STATE_DIR/disabled-units" ]]; then
    local unit
    while read -r unit; do run systemctl enable --quiet "$unit" || true; done <"$STATE_DIR/disabled-units"
  fi
  if [[ -e "$STATE_DIR/man-db-auto-update-off" ]]; then
    run touch /var/lib/man-db/auto-update
  fi
  if [[ -e "$STATE_DIR/dphys-swapfile-disabled" ]]; then
    run systemctl disable --now --quiet zramswap.service || true
    run systemctl enable --now --quiet dphys-swapfile.service || true
  fi
  if [[ -s "$STATE_DIR/previous-default-target" ]]; then
    run systemctl set-default "$(<"$STATE_DIR/previous-default-target")"
  fi

  if id -u "$KIOSK_USER" >/dev/null 2>&1; then
    # userdel refuses while the user's systemd --user manager is still running.
    run loginctl terminate-user "$KIOSK_USER" 2>/dev/null || true
    run systemctl stop "user@$(id -u "$KIOSK_USER").service" || true
    run userdel --remove "$KIOSK_USER" || warn "could not remove user $KIOSK_USER; run: sudo userdel --remove $KIOSK_USER"
  fi
  [[ -e "$CONF_DIR" ]] && run rm -rf "$CONF_DIR"      # includes the stored credentials
  [[ -e "$INSTALL_DIR" ]] && run rm -rf "$INSTALL_DIR"
  [[ -e "$STATE_DIR" ]] && run rm -rf "$STATE_DIR"

  echo
  say "Uninstalled. Packages (cage, cog, ...) and /etc/default/zramswap were left in place."
  note "Remove them with: sudo apt-get purge cage seatd cog wpewebkit-driver jq zram-tools"
  note "Reboot to get the login prompt back on tty1: sudo reboot"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
preflight
((DRY_RUN)) && say "Dry run: nothing will be changed"

if ((UNINSTALL)); then
  uninstall
  exit 0
fi

SRC_DIR=""
if ((SKIP_CLONE)); then
  use_local_copy
else
  bootstrap # execs the checked-out installer (except in --dry-run)
fi

no_watchdog # first: package installs can trigger a systemd reload too
load_config
install_packages
create_user
write_config
render_runtime_config
install_units
tune_pi
cleanup_legacy
enable_units
security_checks
summary
offer_reboot
