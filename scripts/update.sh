#!/usr/bin/env bash
# Nightly self-update for the IAmResponding kiosk (iar-kiosk-update.timer).
#
# Lite version: checks out the newest lite release tag (lite-v1.2), else the
# rpi0 branch, or the branch chosen at install time (KIOSK_BRANCH in
# /etc/iar-kiosk/kiosk.conf). Never the full version's v1.2 tags or master,
# which need more memory than a Pi Zero has. Then syntax-checks the scripts,
# re-runs the installer to copy units, and restarts the kiosk. Any failure
# rolls back to the previous commit.
set -euo pipefail

INSTALL_DIR=/opt/iar-kiosk
CONF=/etc/iar-kiosk/kiosk.conf

log() { echo "update: $*"; }
git_() { git -C "$INSTALL_DIR" "$@"; }

if [[ ! -d "$INSTALL_DIR/.git" ]]; then
  log "$INSTALL_DIR is not a git checkout (installed with --skip-clone?); nothing to do"
  exit 0
fi

# Read only KIOSK_BRANCH; keep credentials out of this process's environment.
branch="$(
  # shellcheck source=/dev/null
  source "$CONF" >/dev/null 2>&1 || true
  printf '%s' "${KIOSK_BRANCH:-}"
)"

git_ fetch --quiet --tags --prune --force origin

if [[ -n "$branch" ]]; then
  target="origin/$branch"
else
  # Lite release tags only (lite-v1.2.3): git's version sort would rank
  # suffixed tags such as lite-v1.2.3-rc1 above lite-v1.2.3.
  target="$(git_ tag -l --sort=-v:refname | grep -E '^lite-v[0-9]+(\.[0-9]+)*$' | head -n1 || true)"
  target="${target:-origin/rpi0}"
fi

prev="$(git_ rev-parse HEAD)"
new="$(git_ rev-parse --verify --quiet "${target}^{commit}")" || { log "cannot resolve $target"; exit 1; }

if [[ "$prev" == "$new" ]]; then
  log "already at $target (${new:0:7})"
  exit 0
fi

log "updating ${prev:0:7} -> ${new:0:7} ($target)"
git_ checkout --quiet --detach "$new"

rollback() {
  log "rolling back to ${prev:0:7}: $*"
  git_ checkout --quiet --detach "$prev"
  "$INSTALL_DIR/install.sh" --skip-clone --no-restart || log "reinstalling previous version also failed"
  systemctl try-restart iar-kiosk.service || true
  exit 1
}

for f in "$INSTALL_DIR"/install.sh "$INSTALL_DIR"/scripts/*.sh; do
  bash -n "$f" || rollback "syntax error in $f"
done

"$INSTALL_DIR/install.sh" --skip-clone --no-restart || rollback "install.sh failed"

systemctl try-restart iar-kiosk.service
log "now at $target (${new:0:7})"
