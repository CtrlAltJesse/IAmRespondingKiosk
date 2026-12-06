#!/usr/bin/env bash
# Static checks for the repo. Run on Linux (e.g. on the Pi) from the repo root:
#   bash tests/lint.sh
# Needs: shellcheck, systemd-analyze, node (optional: npm for the jsdom tests).
set -euo pipefail
cd "$(dirname "$0")/.."

status=0
fail() { echo "FAIL: $*"; status=1; }

echo "== bash -n"
for f in install.sh scripts/*.sh tests/*.sh; do bash -n "$f" || fail "bash -n $f"; done

echo "== shellcheck"
shellcheck -x install.sh scripts/*.sh tests/*.sh || fail shellcheck

echo "== systemd-analyze verify"
# Units reference /opt/iar-kiosk; verify against a temp copy of the unit dir.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp systemd/*.service systemd/*.timer "$tmp"/
# On a machine without the kiosk installed, missing /opt/iar-kiosk scripts and
# /usr/bin/cage are expected; anything else is a real problem.
out="$(SYSTEMD_UNIT_PATH="$tmp:" systemd-analyze verify "$tmp"/*.service "$tmp"/*.timer 2>&1 || true)"
[[ -z "$out" ]] || printf '%s\n' "$out"
if grep -vE "Command (/opt/iar-kiosk/|/usr/bin/cage|/usr/sbin/iw).* is not executable|Unit .* has a bad unit file setting|^$" <<<"$out" | grep -q .; then
  fail "systemd-analyze verify"
fi

echo "== cursor theme"
# The service hides the pointer with this theme (see XCURSOR_PATH in
# iar-kiosk.service): a 1x1 transparent Xcursor file.
head -c 4 cursors/default/cursors/left_ptr 2>/dev/null | grep -q '^Xcur$' || fail "cursors/default/cursors/left_ptr"

echo "== extension"
node -e 'JSON.parse(require("fs").readFileSync("extensions/iar-autologin/manifest.json","utf8"))' || fail manifest.json
node --check extensions/iar-autologin/content.js || fail content.js
sed 's/__IAR_[A-Z]*__/""/g' extensions/iar-autologin/config.js.tpl >"$tmp/config.js"
node --check "$tmp/config.js" || fail config.js.tpl

if [[ -d tests/node_modules/jsdom ]]; then
  echo "== jsdom tests"
  (cd tests && node --test) || fail "jsdom tests"
else
  echo "== jsdom tests skipped (run: cd tests && npm install)"
fi

exit "$status"
