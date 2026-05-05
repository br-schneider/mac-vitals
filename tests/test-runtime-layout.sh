#!/bin/zsh
# Verify the installed-runtime layout has every asset bin/sample.sh needs at
# launch time. The LaunchAgent runs sample.sh from
# ~/Library/Application Support/MacVitals/bin/, so anything sample.sh resolves
# via ${0:A:h:h}/... must be copied into the runtime by install.sh.
#
# This is the canary for a real bug we hit: extracting the awk parser to
# lib/extract-top.awk silently broke production because install.sh wasn't
# copying it.

set -euo pipefail

REPO="${0:A:h:h}"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT

fail=0
assert() {
  local desc="$1" cond="$2"
  if eval "$cond"; then
    echo "  ✓ $desc"
  else
    echo "  ✗ $desc"
    fail=1
  fi
}

# ─── 1. install.sh references every runtime asset sample.sh depends on ─────
# Tracks every file resolved relative to REPO_ROOT inside bin/sample.sh so
# adding a new ${REPO_ROOT}/foo dependency without a matching install copy
# fails this test instead of breaking production.
sample_deps=( $(/usr/bin/grep -oE '\$\{REPO_ROOT\}/[a-zA-Z0-9_./-]+' "${REPO}/bin/sample.sh" \
  | /usr/bin/sed 's|^${REPO_ROOT}/||' \
  | /usr/bin/sort -u) )

if (( ${#sample_deps[@]} == 0 )); then
  echo "  ✗ no \${REPO_ROOT}/ references found in bin/sample.sh — test scraper broken?"
  fail=1
fi

for dep in "${sample_deps[@]}"; do
  assert "install.sh installs ${dep}" \
    "/usr/bin/grep -q '${dep}' '${REPO}/install.sh'"
done

# ─── 2. simulated runtime layout works end-to-end ──────────────────────────
# Mirror the directory layout install.sh produces and check sample.sh's
# REPO_ROOT calculation (${0:A:h:h}) actually lands on the awk file.
RUNTIME="${TMP}/MacVitals"
mkdir -p "${RUNTIME}/bin" "${RUNTIME}/lib"
/bin/cp -p "${REPO}/bin/sample.sh"       "${RUNTIME}/bin/"
/bin/cp -p "${REPO}/lib/extract-top.awk" "${RUNTIME}/lib/"

RUNTIME_SAMPLE="${RUNTIME}/bin/sample.sh"
SIMULATED_REPO_ROOT="${RUNTIME_SAMPLE:A:h:h}"
SIMULATED_AWK="${SIMULATED_REPO_ROOT}/lib/extract-top.awk"

assert "sample.sh's REPO_ROOT (\${0:A:h:h}) lands on lib/extract-top.awk" \
  "[[ -f '${SIMULATED_AWK}' ]]"

# Functional check: the awk file in the runtime layout actually parses input.
read -r -d '' INPUT <<'EOF' || true
PID    COMMAND          %CPU MEM
2      node             50.0 100M+
EOF
out="$(printf '%s\n' "$INPUT" | /usr/bin/awk -v marker=1 -v cap_cpu=1 -v cpu_max=6400 -f "$SIMULATED_AWK")"
assert "runtime extract-top.awk parses a valid row" \
  "[[ '$out' == *node* ]]"

exit $fail
