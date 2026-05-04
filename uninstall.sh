#!/bin/zsh
# mac-vitals: remove the LaunchAgents + symlink. Preserves data unless --purge.
# Works whether invoked from the source clone OR from the runtime copy at
# ~/Library/Application Support/MacVitals/uninstall.sh.

set -euo pipefail

PURGE=0
for arg in "$@"; do
  case "$arg" in
    --purge) PURGE=1 ;;
    -h|--help)
      echo "usage: $0 [--purge]"
      echo "  --purge   also delete ~/Library/Application Support/MacVitals/"
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $arg" >&2
      echo "usage: $0 [--purge]" >&2
      exit 2
      ;;
  esac
done

uid="$(id -u)"
if [[ "$uid" == "0" ]]; then
  echo "ERROR: do not run mac-vitals uninstall with sudo or as root." >&2
  echo "       It removes per-user LaunchAgents and data from your user home." >&2
  exit 1
fi
RUNTIME="${HOME}/Library/Application Support/MacVitals"

# 1. Bootout LaunchAgents and remove plists.
for label in com.mac-vitals.sample com.mac-vitals.rotate; do
  launchctl bootout "gui/${uid}/${label}" 2>/dev/null || true
  /bin/rm -f "${HOME}/Library/LaunchAgents/${label}.plist"
done
echo "LaunchAgents removed."

# 2. Remove the `vitals` symlink wherever it landed. Identify ours by the
# dispatcher marker in the resolved file, not by path comparison — that way
# we handle clone-target and runtime-target symlinks identically and survive
# upgrades that move the target.
is_our_vitals() {
  local link="$1"
  [[ -L "$link" ]] || return 1
  local resolved="${link:A}"
  [[ -f "$resolved" ]] || return 1
  /usr/bin/grep -q '^# vitals — entry point for mac-vitals\.' "$resolved" 2>/dev/null
}

for dir in /opt/homebrew/bin /usr/local/bin "${HOME}/.local/bin"; do
  link="${dir}/vitals"
  if is_our_vitals "$link"; then
    /bin/rm -f "$link"
    echo "Removed symlink: $link"
  elif [[ -L "$link" ]]; then
    echo "left intact (different target): $link -> ${link:A}"
  fi
done

# 3. Optionally remove the runtime + data dir.
if (( PURGE )); then
  expected="${HOME}/Library/Application Support/MacVitals"
  if [[ -z "${HOME:-}" || "$RUNTIME" != "$expected" || "$RUNTIME" != */MacVitals ]]; then
    echo "ERROR: refusing to purge unexpected runtime path: ${RUNTIME}" >&2
    exit 1
  fi
  /bin/rm -rf "${RUNTIME}"
  echo "Runtime + data directory removed."
else
  echo "Runtime preserved at ${RUNTIME}"
  echo "  (raw data, log files, runtime scripts, .installed-from)"
  echo "Pass --purge to delete it."
fi
