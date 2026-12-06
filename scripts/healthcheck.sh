#!/usr/bin/env bash
# IAmResponding kiosk health check. Run every 5 minutes by
# iar-kiosk-healthcheck.timer; output goes to the journal:
#   journalctl -u iar-kiosk-healthcheck
#
# - Logs whether the browser (Cog) is running, the SoC temperature and throttling state.
# - Checks the network (ping the default gateway, resolve the IAR hostname).
# - If the network was down on the previous run and is back now, restarts
#   iar-kiosk.service so the dashboard reconnects cleanly.
set -euo pipefail

ENV_FILE=/etc/iar-kiosk/kiosk.env
STATE_DIR="${RUNTIME_DIRECTORY:-/run/iar-kiosk-health}"
DOWN_FLAG="$STATE_DIR/network-down"

# Lines starting with <N> set the journal priority (4 = warning).
info() { echo "<6>$*"; }
warn() { echo "<4>$*"; }

mkdir -p "$STATE_DIR"

# --- Browser (Cog) ----------------------------------------------------------
if pgrep -u kiosk -x cog >/dev/null 2>&1; then
  info "browser: running"
elif systemctl is-active --quiet iar-kiosk.service; then
  started_us="$(systemctl show -P ActiveEnterTimestampMonotonic iar-kiosk.service)"
  uptime_us="$(awk '{printf "%d", $1 * 1000000}' /proc/uptime)"
  if ((uptime_us - started_us < 60000000)); then
    info "browser: starting (iar-kiosk.service started less than a minute ago)"
  else
    warn "browser: NOT running although iar-kiosk.service is active"
  fi
else
  warn "browser: NOT running (iar-kiosk.service is $(systemctl is-active iar-kiosk.service || true))"
fi

# --- Temperature and throttling --------------------------------------------
if [[ -r /sys/class/thermal/thermal_zone0/temp ]]; then
  milli="$(</sys/class/thermal/thermal_zone0/temp)"
  info "cpu temp: $((milli / 1000)).$(((milli % 1000) / 100))C"
fi
if command -v vcgencmd >/dev/null 2>&1; then
  throttled="$(vcgencmd get_throttled 2>/dev/null || echo 'throttled=unknown')"
  if [[ "$throttled" == "throttled=0x0" ]]; then
    info "$throttled"
  else
    # Bit 0/16: under-voltage (use a 2.5 A supply). Bit 2/18: throttled (add a heatsink).
    warn "$throttled (non-zero: under-voltage or overheating; see README troubleshooting)"
  fi
fi

# --- Memory (a Pi Zero has 512 MB; the dashboard uses most of it) -------------
mem_avail=$(awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo)
swap_used=$(awk '/^SwapTotal:/ {t=$2} /^SwapFree:/ {f=$2} END {print int((t-f)/1024)}' /proc/meminfo)
if ((mem_avail < 50)); then
  warn "memory: only ${mem_avail} MB available, ${swap_used} MB swap in use"
else
  info "memory: ${mem_avail} MB available, ${swap_used} MB swap in use"
fi

# --- Network ---------------------------------------------------------------
host=""
if [[ -r "$ENV_FILE" ]]; then
  url="$(sed -n 's/^KIOSK_URL="\(.*\)"$/\1/p' "$ENV_FILE")"
  host="${url#*://}"
  host="${host%%[/:?#]*}"
fi
host="${host:-dashboard.iamresponding.com}"

network_ok=1
gateway="$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}')"
if [[ -z "$gateway" ]]; then
  warn "network: no default route"
  network_ok=0
elif ! ping -c 1 -W 3 "$gateway" >/dev/null 2>&1; then
  warn "network: gateway $gateway not answering ping"
  network_ok=0
fi
if ! getent ahosts "$host" >/dev/null 2>&1; then
  warn "network: cannot resolve $host"
  network_ok=0
fi

if ((network_ok)); then
  info "network: ok (gateway ${gateway}, ${host} resolves)"
  if [[ -e "$DOWN_FLAG" ]]; then
    rm -f "$DOWN_FLAG"
    warn "network: recovered after an outage; restarting iar-kiosk.service"
    systemctl try-restart iar-kiosk.service
  fi
else
  touch "$DOWN_FLAG"
fi
