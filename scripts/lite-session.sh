#!/usr/bin/env bash
# Lite kiosk session (Raspberry Pi Zero): runs inside cage as the kiosk user.
#
# Chromium needs more memory than a Pi Zero has, so the lite version uses Cog
# (WPE WebKit). Cog has no extension system, so this script drives it through
# WebKit's WebDriver server (listening on 127.0.0.1 only) and keeps the same
# helper as the full version injected into every page: kiosk.css, config.js
# and content.js from extensions/iar-autologin.
#
# Exits when Cog or the driver goes away; systemd then restarts the kiosk.
set -euo pipefail

EXT_DIR="${IAR_KIOSK_EXT_DIR:-/opt/iar-kiosk/extensions/iar-autologin}"
PORT="${IAR_WEBDRIVER_PORT:-4444}"
URL="${KIOSK_URL:?KIOSK_URL is not set}"
WD="http://127.0.0.1:$PORT"

log() { echo "lite-session: $*" >&2; }

# Everything the page needs, as one script. config.js assigns
# globalThis.IAR_KIOSK_CONFIG; a local "globalThis" keeps the credentials in
# this closure instead of on the page's window object.
helper="$(
  printf '%s\n' '(() => {' \
    '  if (window.__iarKioskHelper) { return false; }' \
    '  window.__iarKioskHelper = true;' \
    '  const style = document.createElement("style");'
  printf '  style.textContent = %s;\n' "$(jq -Rs . <"$EXT_DIR/kiosk.css")"
  printf '%s\n' '  (document.head || document.documentElement).append(style);' \
    '  const globalThis = {};'
  cat "$EXT_DIR/config.js" "$EXT_DIR/content.js"
  printf '%s\n' '  return true;' '})()'
)"
inject_body="$(jq -n --arg js "return $helper;" '{script: $js, args: []}')"

wd() { # wd METHOD PATH [JSON]
  curl -fsS --max-time 30 -X "$1" -H 'Content-Type: application/json' \
    ${3:+--data-binary "$3"} "$WD$2"
}

# Cog's output (page loads, console messages) goes to the journal through the
# driver. Cut query strings from it: the login redirects carry one-time codes.
WPEWebDriver --host=local --port="$PORT" > >(sed -u -E 's/\?[^[:space:]>"]*/?.../g') 2>&1 &
driver=$!
trap 'kill "$driver" 2>/dev/null || true' EXIT

for _ in $(seq 50); do
  wd GET /status >/dev/null 2>&1 && break
  kill -0 "$driver" 2>/dev/null || { log "WPEWebDriver exited"; exit 1; }
  sleep 0.2
done

# shellcheck disable=SC2086 # COG_EXTRA_FLAGS is a validated, space-separated list
caps="$(jq -n --args '{capabilities: {alwaysMatch: {"wpe:browserOptions": {binary: "/usr/bin/cog", args: $ARGS.positional}}}}' \
  -- --automation --platform=wl --set-permissions=none --webprocess-failure=exit \
  --enable-write-console-messages-to-stdout=true --enable-smooth-scrolling=false \
  --web-mem-limit="${COG_WEB_MEM_LIMIT:-220}" ${COG_EXTRA_FLAGS:-})"
session="$(wd POST /session "$caps" | jq -r '.value.sessionId')"
[[ -n "$session" && "$session" != null ]] || { log "could not start Cog"; exit 1; }
log "Cog started"

wd POST "/session/$session/url" "$(jq -n --arg url "$URL" '{url: $url}')" >/dev/null \
  || log "first page load did not finish (will keep trying)"

# Re-inject after every page load. Errors while a page is loading are normal;
# only a gone session (Cog exited) ends the loop. Check every 2 s until the
# helper is in the page, then every 10 s: each check costs a Pi Zero CPU time,
# and the dashboard rarely loads a new page.
while kill -0 "$driver" 2>/dev/null; do
  pause=2
  if out="$(wd POST "/session/$session/execute/sync" "$inject_body" 2>&1)"; then
    [[ "$out" =~ \"value\":\ *false ]] && pause=10 # already in the page
  elif ! wd GET "/session/$session/url" >/dev/null 2>&1 \
       && ! wd GET "/session/$session/window" >/dev/null 2>&1; then
    log "Cog is gone: ${out:0:200}"
    exit 1
  fi
  sleep "$pause"
done
log "WPEWebDriver exited"
exit 1
