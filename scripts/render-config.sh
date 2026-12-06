#!/usr/bin/env bash
# Renders the kiosk's runtime files from /etc/iar-kiosk/kiosk.conf:
#   /etc/iar-kiosk/kiosk.env                     (no secrets; read by systemd)
#   <extension>/config.js                         (credentials; root:kiosk 0640;
#                                                 injected by lite-session.sh)
#
# Run as root by iar-kiosk.service (ExecStartPre=+...) and by install.sh.
# Never prints credentials.
set -euo pipefail

CONF="${IAR_KIOSK_CONF:-/etc/iar-kiosk/kiosk.conf}"
ENV_OUT="${IAR_KIOSK_ENV:-/etc/iar-kiosk/kiosk.env}"
EXT_DIR="${IAR_KIOSK_EXT_DIR:-/opt/iar-kiosk/extensions/iar-autologin}"
KIOSK_USER="${IAR_KIOSK_USER:-kiosk}"

die() { echo "render-config: $*" >&2; exit 1; }

[[ -r "$CONF" ]] || die "cannot read $CONF (run install.sh first)"

KIOSK_URL="" IAR_AGENCY="" IAR_USER="" IAR_PASS="" DEVICE_SCALE="" COG_FLAGS=""
# shellcheck source=/dev/null
source "$CONF"

[[ -s "$CONF" ]] || die "$CONF is empty (lost in a power cut?). Re-enter the settings: sudo /opt/iar-kiosk/install.sh --skip-clone"
[[ "$KIOSK_URL" =~ ^https?://[^[:space:]\"\\\`\$]+$ ]] || die "KIOSK_URL is missing or invalid in $CONF"

extra_flags=""
if [[ -n "$DEVICE_SCALE" ]]; then
  [[ "$DEVICE_SCALE" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "DEVICE_SCALE must be a number, e.g. 1.25"
  extra_flags="--scale=$DEVICE_SCALE"
fi
if [[ -n "$COG_FLAGS" ]]; then
  [[ "$COG_FLAGS" =~ ^[A-Za-z0-9=,._:/\ -]+$ ]] || die "COG_FLAGS contains unsupported characters"
  extra_flags="${extra_flags:+$extra_flags }$COG_FLAGS"
fi

# Escape a value as a JSON string literal (including the quotes).
json_string() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  # Drop any remaining control characters.
  s=$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037')
  printf '"%s"' "$s"
}

# Write stdin to $1 only if the content changed, then set owner and mode.
write_if_changed() {
  local dest=$1 owner=$2 mode=$3 tmp
  tmp="$(mktemp "${dest}.XXXXXX")" # mktemp creates it 0600
  cat >"$tmp"
  chown "$owner" "$tmp"
  chmod "$mode" "$tmp"
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest" \
     && [[ "$(stat -c '%U:%G %a' "$dest")" == "$(stat -c '%U:%G %a' "$tmp")" ]]; then
    rm -f "$tmp"
  else
    # Flushed before the rename: after a power cut the file is old or new,
    # never empty.
    sync "$tmp"
    mv -f "$tmp" "$dest"
    sync "$(dirname "$dest")"
  fi
}

write_if_changed "$ENV_OUT" root:root 0644 <<EOF
# Generated from $CONF by render-config.sh -- do not edit. Contains no secrets.
KIOSK_URL="$KIOSK_URL"
COG_EXTRA_FLAGS="$extra_flags"
EOF

tpl="$(<"$EXT_DIR/config.js.tpl")"
# Quoted replacements: with bash 5.2's patsub_replacement an unquoted "&" in
# a password would otherwise be replaced by the matched pattern.
tpl=${tpl//__IAR_AGENCY__/"$(json_string "$IAR_AGENCY")"}
tpl=${tpl//__IAR_USER__/"$(json_string "$IAR_USER")"}
tpl=${tpl//__IAR_PASS__/"$(json_string "$IAR_PASS")"}

group="$KIOSK_USER"
getent group "$group" >/dev/null || group=root
printf '%s\n' "$tpl" | write_if_changed "$EXT_DIR/config.js" "root:$group" 0640
