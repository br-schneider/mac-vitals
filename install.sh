#!/bin/zsh
# mac-vitals: install the sampler and rotator as user LaunchAgents.
# Idempotent. Never runs as root. Stays inside ~/Library/.
#
# Architecture: install.sh copies bin/* and uninstall.sh into a stable runtime
# directory (~/Library/Application Support/MacVitals/) so monitoring keeps
# working even if the source clone is later moved or deleted.
#
# Flags:
#   --no-macmon   skip the Homebrew macmon dependency (top-only mode)

set -euo pipefail
umask 077   # restrictive default for everything we create.

HERE="${0:A:h}"
NO_MACMON=0
for arg in "$@"; do
  case "$arg" in
    --no-macmon) NO_MACMON=1 ;;
    -h|--help)
      echo "usage: $0 [--no-macmon]"
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $arg" >&2
      echo "usage: $0 [--no-macmon]" >&2
      exit 2
      ;;
  esac
done

# ─── 1. preflight ──────────────────────────────────────────────────────────

if [[ "$(uname)" != "Darwin" ]]; then
  echo "ERROR: macOS only." >&2
  exit 1
fi
if [[ "$(uname -m)" != "arm64" ]]; then
  echo "warning: macmon needs Apple Silicon; falling back to top-only mode." >&2
  NO_MACMON=1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required. Install with: brew install jq" >&2
  exit 1
fi

uid="$(id -u)"
if [[ "$uid" == "0" ]]; then
  echo "ERROR: do not run mac-vitals with sudo or as root." >&2
  echo "       It installs per-user LaunchAgents and stores data under your user home." >&2
  exit 1
fi
if ! launchctl print "gui/${uid}" >/dev/null 2>&1; then
  echo "ERROR: no GUI session for uid=${uid}. mac-vitals is a LaunchAgent and" >&2
  echo "       must be installed from a Terminal running inside the user's" >&2
  echo "       desktop session, not over a bare SSH connection." >&2
  exit 1
fi

# ─── 2. macmon (sudo-free GPU/ANE/temp metrics) ────────────────────────────

if (( ! NO_MACMON )); then
  if ! command -v macmon >/dev/null 2>&1; then
    if command -v brew >/dev/null 2>&1; then
      echo "Installing macmon via Homebrew (sudo-free GPU/ANE/temp metrics)..."
      brew install macmon
    else
      echo "ERROR: Homebrew not found. Install it from https://brew.sh, then re-run." >&2
      echo "       (or pass --no-macmon to install without GPU/ANE metrics)" >&2
      exit 1
    fi
  else
    echo "macmon already installed: $(macmon --version 2>/dev/null || echo present)"
  fi
fi

if command -v zstd >/dev/null 2>&1; then
  echo "zstd present at $(command -v zstd) — rotate will use zstd -19"
else
  echo "zstd not found — rotate will fall back to gzip -9 (install zstd via 'brew install zstd' for ~20% smaller archives)"
fi

# ─── 3. runtime layout ─────────────────────────────────────────────────────

RUNTIME="${HOME}/Library/Application Support/MacVitals"
RUNTIME_BIN="${RUNTIME}/bin"
RUNTIME_LIB="${RUNTIME}/lib"

mkdir -p "${RUNTIME_BIN}" "${RUNTIME_LIB}" "${RUNTIME}/raw" "${RUNTIME}/logs"
/bin/chmod 700 "${RUNTIME}" "${RUNTIME_BIN}" "${RUNTIME_LIB}" "${RUNTIME}/raw" "${RUNTIME}/logs"

# Pre-touch log files so first `tail -f` doesn't fail; chmod 600 so even if
# the parent dir's mode ever loosens, contents stay private.
for f in sample.out sample.err rotate.out rotate.err rotate.log; do
  /usr/bin/touch "${RUNTIME}/logs/${f}"
  /bin/chmod 600 "${RUNTIME}/logs/${f}"
done

# ─── 4. copy runtime scripts (cp -p preserves timestamps; chmod after) ────

for src in "${HERE}/bin/sample.sh" "${HERE}/bin/rotate.sh" \
           "${HERE}/bin/query.sh"  "${HERE}/bin/vitals"; do
  /bin/cp -p "$src" "${RUNTIME_BIN}/"
done
# bin/sample.sh resolves these awk libs relative to itself (${0:A:h:h}/lib/),
# so every file it references via ${REPO_ROOT}/lib/* must travel with the
# runtime copy. tests/test-runtime-layout.sh scrapes sample.sh for those
# references and asserts install.sh mentions each one — adding a new lib
# to sample.sh without updating this list fails that test loudly.
/bin/cp -p "${HERE}/lib/extract-top.awk"         "${RUNTIME_LIB}/"
/bin/cp -p "${HERE}/lib/etime-to-seconds.awk"    "${RUNTIME_LIB}/"
/bin/cp -p "${HERE}/lib/enrich-process-info.awk" "${RUNTIME_LIB}/"
/bin/cp -p "${HERE}/uninstall.sh" "${RUNTIME}/uninstall.sh"
/bin/chmod 700 "${RUNTIME_BIN}"/* "${RUNTIME}/uninstall.sh"
/bin/chmod 600 "${RUNTIME_LIB}"/*

# Record the source clone path so `vitals install` (e.g. for upgrades) can
# locate this script later.
printf '%s\n' "${HERE}" > "${RUNTIME}/.installed-from"
/bin/chmod 600 "${RUNTIME}/.installed-from"

# Also chmod existing data files (idempotent across reinstalls; covers data
# created before umask 077 landed).
/usr/bin/find "${RUNTIME}/raw"  -maxdepth 1 -type f -exec /bin/chmod 600 {} \;
/usr/bin/find "${RUNTIME}/logs" -maxdepth 1 -type f -exec /bin/chmod 600 {} \;

# ─── 5. install `vitals` symlink (smart safety check) ──────────────────────

link_target="${RUNTIME_BIN}/vitals"

# A symlink is "ours" if its target file contains the dispatcher marker.
# This works across versions and across clone-vs-runtime targets.
is_our_vitals_symlink() {
  local link="$1"
  [[ -L "$link" ]] || return 1
  local resolved="${link:A}"
  [[ -f "$resolved" ]] || return 1
  /usr/bin/grep -q '^# vitals — entry point for mac-vitals\.' "$resolved" 2>/dev/null
}

link_path=""
for dir in /opt/homebrew/bin /usr/local/bin "${HOME}/.local/bin"; do
  if [[ "$dir" == "${HOME}/.local/bin" ]]; then
    mkdir -p "$dir"
  fi
  if [[ -d "$dir" && -w "$dir" ]]; then
    link_path="${dir}/vitals"
    break
  fi
done

if [[ -n "$link_path" ]]; then
  if [[ -L "$link_path" ]]; then
    # Use readlink to get the literal symlink target (works on dangling links).
    literal_target="$(/usr/bin/readlink "$link_path")"
    if [[ ! -e "$literal_target" && ! -e "${link_path:A}" ]]; then
      # Dangling symlink — likely from a prior install whose target was deleted
      # (e.g. someone rm -rf'd ~/Library/Application Support/MacVitals/). Safe
      # to clean up; the target file is already gone.
      echo "Removing dangling symlink: $link_path -> $literal_target (target gone)"
      /bin/rm -f "$link_path"
    elif is_our_vitals_symlink "$link_path"; then
      /bin/rm -f "$link_path"
    else
      echo "ERROR: $link_path already exists as a symlink to a non-mac-vitals target:" >&2
      echo "         $link_path -> $literal_target" >&2
      echo "       Refusing to overwrite. Remove or rename it manually." >&2
      exit 1
    fi
  elif [[ -e "$link_path" ]]; then
    echo "ERROR: $link_path already exists as a regular file (not a symlink)." >&2
    echo "       Refusing to overwrite — that file may belong to another tool." >&2
    echo "       Remove or rename it manually if you want the vitals symlink there." >&2
    exit 1
  fi
  /bin/ln -s "$link_target" "$link_path"
  echo "Linked: $link_path -> $link_target"
  if [[ ":$PATH:" != *":${link_path:h}:"* ]]; then
    echo "  NOTE: ${link_path:h} is not on your PATH."
    echo "  Add this to ~/.zshrc:  export PATH=\"${link_path:h}:\$PATH\""
  fi
else
  echo "warning: could not find a writable bin dir for the 'vitals' symlink." >&2
  echo "         You can still run scripts directly from ${RUNTIME_BIN}/" >&2
fi

# ─── 6. generate plists from templates (pure zsh substitution; no sed) ─────

mkdir -p "${HOME}/Library/LaunchAgents"

# Source xml_escape from the shared library so that tests/test-plist-escape.sh
# exercises the SAME function this script uses in production.
source "${HERE}/lib/xml-escape.zsh"

generate_plist() {
  local label="$1"
  local template_path="${HERE}/launchd/${label}.plist"
  local target_path="${HOME}/Library/LaunchAgents/${label}.plist"

  # Read template; XML-escape placeholder values BEFORE substitution. Pure
  # zsh ${var//pattern/replacement} is literal (handles & and | safely from a
  # sed perspective), but the result still has to be valid XML.
  local template content
  template="$(<"$template_path")"
  content="${template//@@RUNTIME@@/$(xml_escape "$RUNTIME")}"
  content="${content//@@HOME@@/$(xml_escape "$HOME")}"
  print -r -- "$content" > "$target_path"
  /bin/chmod 600 "$target_path"

  # Verify the generated plist is well-formed.
  if ! /usr/bin/plutil -lint "$target_path" >/dev/null 2>&1; then
    echo "ERROR: generated plist failed plutil -lint: $target_path" >&2
    exit 1
  fi
}

for label in com.mac-vitals.sample com.mac-vitals.rotate; do
  generate_plist "$label"
done

# ─── 7. (re)load via modern launchctl bootstrap ────────────────────────────

for label in com.mac-vitals.sample com.mac-vitals.rotate; do
  launchctl bootout "gui/${uid}/${label}" 2>/dev/null || true
  if ! launchctl bootstrap "gui/${uid}" "${HOME}/Library/LaunchAgents/${label}.plist"; then
    echo "ERROR: launchctl bootstrap failed for ${label}" >&2
    exit 1
  fi
done

echo
echo "Installed at: ${RUNTIME}"
echo "First sample lands in <= 60 seconds."
if [[ -n "${link_path:-}" ]]; then
  echo
  echo "Try it:"
  echo "  vitals status"
  echo "  vitals doctor"
  echo "  vitals fire        # fire one sample now"
  echo "  vitals today       # pretty-print today's records"
  echo "  vitals peaks       # records where weighted CPU > 80%"
  echo "  vitals help"
fi
