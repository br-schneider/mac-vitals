#!/bin/zsh
# Verify lib/extract-top.awk:
#   - cap_cpu=1 drops rows whose CPU column is implausible (top_cpu pass).
#   - cap_cpu=0 preserves every parseable row, even if CPU is garbage. This
#     is critical for the top_mem pass: `top -l 1` reports CPU% as junk for
#     every process, so memory attribution must not be gated on CPU.

set -euo pipefail

REPO="${0:A:h:h}"
AWK_FILE="${REPO}/lib/extract-top.awk"

# Synthetic top output: one PID header, three rows. cfprefsd carries the
# 226063642% glitch we observed in the wild.
read -r -d '' INPUT <<'EOF' || true
2026/05/05 02:35:22
Load Avg: 1.00, 1.00, 1.00
CPU usage: 0.00% user, 0.00% sys, 100.00% idle
PID    COMMAND          %CPU MEM
1      cfprefsd         226063642 4672K-
2      node             50.0 100M+
3      WindowServer     8.0  256M
EOF

fail=0
assert() {
  local desc="$1" actual="$2" expected="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "  ✓ $desc"
  else
    echo "  ✗ $desc"
    echo "    expected: $expected"
    echo "    actual:   $actual"
    fail=1
  fi
}

# ─── top_cpu pass: cap_cpu=1 drops cfprefsd ────────────────────────────────
cpu_out="$(printf '%s\n' "$INPUT" | /usr/bin/awk -v marker=1 -v cap_cpu=1 -v cpu_max=6400 -f "$AWK_FILE")"
assert "cap_cpu=1: cfprefsd row filtered" \
  "$(printf '%s\n' "$cpu_out" | /usr/bin/awk -F'\t' '$2 == "cfprefsd"' | wc -l | /usr/bin/tr -d ' ')" \
  "0"
assert "cap_cpu=1: node row kept" \
  "$(printf '%s\n' "$cpu_out" | /usr/bin/awk -F'\t' '$2 == "node" {print $3}')" \
  "50.0"

# ─── top_mem pass: cap_cpu=0 preserves cfprefsd ────────────────────────────
mem_out="$(printf '%s\n' "$INPUT" | /usr/bin/awk -v marker=1 -v cap_cpu=0 -v cpu_max=6400 -f "$AWK_FILE")"
assert "cap_cpu=0: cfprefsd row kept despite absurd CPU" \
  "$(printf '%s\n' "$mem_out" | /usr/bin/awk -F'\t' '$2 == "cfprefsd"' | wc -l | /usr/bin/tr -d ' ')" \
  "1"
assert "cap_cpu=0: cfprefsd mem_mb parsed correctly (4672K → 4.5625 MB)" \
  "$(printf '%s\n' "$mem_out" | /usr/bin/awk -F'\t' '$2 == "cfprefsd" {print $4}')" \
  "4.5625"
assert "cap_cpu=0: cfprefsd mem_trend parsed (-)" \
  "$(printf '%s\n' "$mem_out" | /usr/bin/awk -F'\t' '$2 == "cfprefsd" {print $5}')" \
  "-"
assert "cap_cpu=0: all 3 rows present" \
  "$(printf '%s\n' "$mem_out" | /usr/bin/awk 'NF>0' | wc -l | /usr/bin/tr -d ' ')" \
  "3"

exit $fail
