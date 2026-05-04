#!/bin/zsh
# Verify the derived-view commands (latest, hot, pressure) render the right
# rollups from a known-good fixture. These commands have no schema or storage
# side effects — they aggregate over existing NDJSON — so the test only needs
# to assert the *facts* in the rendered output (peak values, top entry order,
# section presence). Cosmetic alignment is not asserted.

set -euo pipefail

REPO="${0:A:h:h}"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT

mkdir -p "${TMP}/raw" "${TMP}/logs"

VITALS="${REPO}/bin/vitals"
TODAY="$(/bin/date +%Y-%m-%d)"
NOW="$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)"
T1="$(/bin/date -u -v-2M +%Y-%m-%dT%H:%M:%SZ)"
T2="$(/bin/date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)"

# Three samples in the last hour. ChromeRender appears in all three top_cpu
# lists (so it must rank first under frequency-weighting). Node appears twice
# in one sample to prove "seen N/M samples" counts distinct samples, not
# process entries. Slack appears in all three top_mem lists with growing memory
# (so it must rank first in residents AND in growers).
cat > "${TMP}/raw/${TODAY}.ndjson" <<EOF
{"_v":1,"ts":"${T1}","sys":{"cpu_usage_pct":0.30,"gpu_usage":[400,0.05],"cpu_power":0.5,"gpu_power":0.1,"ane_power":0.0,"all_power":0.6,"temp":{"cpu_temp_avg":50.0,"gpu_temp_avg":48.0},"memory":{"ram_total":17179869184,"ram_usage":8000000000,"swap_total":4294967296,"swap_usage":0}},"top_cpu":[{"pid":1,"cmd":"ChromeRender","cpu":12.0,"mem_mb":400,"mem_trend":""},{"pid":2,"cmd":"WindowServer","cpu":8.0,"mem_mb":300,"mem_trend":""}],"top_mem":[{"pid":3,"cmd":"Slack","mem_mb":1200,"mem_trend":"+"}]}
{"_v":1,"ts":"${T2}","sys":{"cpu_usage_pct":0.85,"gpu_usage":[600,0.30],"cpu_power":1.5,"gpu_power":0.6,"ane_power":0.1,"all_power":2.3,"temp":{"cpu_temp_avg":75.0,"gpu_temp_avg":70.0},"memory":{"ram_total":17179869184,"ram_usage":14000000000,"swap_total":4294967296,"swap_usage":1000000000}},"top_cpu":[{"pid":1,"cmd":"ChromeRender","cpu":52.0,"mem_mb":420,"mem_trend":"+"},{"pid":4,"cmd":"node","cpu":40.0,"mem_mb":900,"mem_trend":"+"},{"pid":5,"cmd":"node","cpu":35.0,"mem_mb":800,"mem_trend":"+"}],"top_mem":[{"pid":3,"cmd":"Slack","mem_mb":1300,"mem_trend":"+"},{"pid":6,"cmd":"Slack","mem_mb":900,"mem_trend":"+"},{"pid":4,"cmd":"node","mem_mb":900,"mem_trend":"+"}]}
{"_v":1,"ts":"${NOW}","sys":{"cpu_usage_pct":0.42,"gpu_usage":[500,0.10],"cpu_power":0.8,"gpu_power":0.3,"ane_power":0.0,"all_power":1.1,"temp":{"cpu_temp_avg":58.0,"gpu_temp_avg":55.0},"memory":{"ram_total":17179869184,"ram_usage":13000000000,"swap_total":4294967296,"swap_usage":500000000}},"top_cpu":[{"pid":1,"cmd":"ChromeRender","cpu":18.0,"mem_mb":410,"mem_trend":""},{"pid":4,"cmd":"node","cpu":15.0,"mem_mb":920,"mem_trend":"+"}],"top_mem":[{"pid":3,"cmd":"Slack","mem_mb":1310,"mem_trend":""}]}
EOF

fail=0

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if printf '%s' "$haystack" | /usr/bin/grep -qF -- "$needle"; then
    echo "  ✓ $desc"
  else
    echo "  ✗ $desc"
    echo "    expected to find: $needle"
    echo "    in output:"
    printf '%s\n' "$haystack" | /usr/bin/sed 's/^/      /'
    fail=1
  fi
}

# ─── latest ──────────────────────────────────────────────────────────────
out_latest="$(MAC_VITALS_DATA_DIR="$TMP" "$VITALS" latest)"
# Must show the most recent timestamp, not an earlier one.
assert_contains "latest shows newest ts (${NOW})" "${NOW}" "$out_latest"
# Must compute current cpu% from cpu_usage_pct=0.42 → 42%.
assert_contains "latest renders cpu 42%" "42%" "$out_latest"
# Must contain a memory section heading.
assert_contains "latest has memory section" "memory" "$out_latest"
# Must list a top_cpu and top_mem entry from the latest record.
assert_contains "latest shows top cpu entry" "ChromeRender" "$out_latest"
assert_contains "latest shows top mem entry" "Slack" "$out_latest"

# ─── hot ─────────────────────────────────────────────────────────────────
out_hot="$(MAC_VITALS_DATA_DIR="$TMP" "$VITALS" hot 1)"
# Sample count surfaced in the header.
assert_contains "hot reports 3 samples" "3 samples" "$out_hot"
# Peak CPU is 0.85 → 85%, sourced from T2.
assert_contains "hot peak cpu 85% at T2" "85%" "$out_hot"
assert_contains "hot peak attributed to T2" "${T2}" "$out_hot"
# Peak total power is 2.3 W.
assert_contains "hot peak power 2.3 W" "2.3 W" "$out_hot"
assert_contains "hot counts node distinct samples, not entries" "node                                      seen 2/3  entries 3" "$out_hot"
# ChromeRender (3/3 samples × 52% max) must rank above node (2/3 × 40%) in the
# frequency-weighted top offenders. We assert ordering by checking ChromeRender
# appears earlier in the output than node.
chrome_line="$(printf '%s' "$out_hot" | /usr/bin/grep -n 'ChromeRender' | /usr/bin/head -1 | /usr/bin/cut -d: -f1)"
node_line="$(printf '%s'   "$out_hot" | /usr/bin/grep -n 'node'         | /usr/bin/head -1 | /usr/bin/cut -d: -f1)"
if [[ -n "$chrome_line" && -n "$node_line" && "$chrome_line" -lt "$node_line" ]]; then
  echo "  ✓ hot ranks ChromeRender above node (line $chrome_line < $node_line)"
else
  echo "  ✗ hot ranking wrong: ChromeRender@${chrome_line:-?} vs node@${node_line:-?}"
  fail=1
fi

# ─── pressure ────────────────────────────────────────────────────────────
out_pressure="$(MAC_VITALS_DATA_DIR="$TMP" "$VITALS" pressure 1)"
# Peak ram in window is 14 GB (14_000_000_000 / 1024^3 ≈ 13.0 → floor at one decimal = 13).
assert_contains "pressure peaks heading present" "peaks in window" "$out_pressure"
# Slack residency: appears in all 3 samples; max 1310 MB.
assert_contains "pressure shows Slack max 1310 MB" "1310 MB" "$out_pressure"
assert_contains "pressure shows seen 3/3 and 4 entries for Slack" "Slack                                     seen 3/3  entries 4" "$out_pressure"
# Slack grew in 2 of 3 samples (T1 + T2 had trend "+"; latest had ""), across
# 3 process entries because T2 had two Slack helper rows.
assert_contains "pressure: Slack grew in 2 of 3" "Slack" "$out_pressure"
assert_contains "pressure: growth samples distinct from entries" "grew in 2 of 3 samples  entries 3" "$out_pressure"

# ─── local-file / UTC-ts boundary ────────────────────────────────────────
# File names are local dates; timestamps are UTC. Around local evening, a
# recent UTC timestamp can live in the previous local-day file relative to the
# UTC cutoff day. Keep a fixture that catches over-aggressive filename skips.
BOUNDARY_TMP="$(mktemp -d)"
mkdir -p "${BOUNDARY_TMP}/raw"
YESTERDAY="$(/bin/date -v-1d +%Y-%m-%d)"
cat > "${BOUNDARY_TMP}/raw/${YESTERDAY}.ndjson" <<EOF
{"_v":1,"ts":"${NOW}","sys":{"cpu_usage_pct":0.11,"gpu_usage":[100,0.02],"cpu_power":0.2,"gpu_power":0.1,"ane_power":0.0,"all_power":0.3,"temp":{"cpu_temp_avg":40.0,"gpu_temp_avg":39.0},"memory":{"ram_total":17179869184,"ram_usage":4000000000,"swap_total":4294967296,"swap_usage":0}},"top_cpu":[{"pid":7,"cmd":"BoundaryProc","cpu":7.0,"mem_mb":70,"mem_trend":""}],"top_mem":[{"pid":7,"cmd":"BoundaryProc","mem_mb":70,"mem_trend":""}]}
EOF
out_boundary="$(MAC_VITALS_DATA_DIR="$BOUNDARY_TMP" "$VITALS" latest)"
assert_contains "latest includes recent UTC ts in prior local-day file" "BoundaryProc" "$out_boundary"
/bin/rm -rf "$BOUNDARY_TMP"

# ─── empty-window edge case ──────────────────────────────────────────────
# `vitals hot` with HOURS large enough to span a fixture-free past window
# behaves the same way; the more direct test is to point at an empty data dir.
EMPTY_TMP="$(mktemp -d)"
mkdir -p "${EMPTY_TMP}/raw"
ec=0
MAC_VITALS_DATA_DIR="$EMPTY_TMP" "$VITALS" hot 1 >/dev/null 2>&1 || ec=$?
if [[ "$ec" -ne 0 ]]; then
  echo "  ✓ hot exits non-zero when no records in window"
else
  echo "  ✗ hot returned 0 with no records"
  fail=1
fi
/bin/rm -rf "$EMPTY_TMP"

# ─── arg validation ──────────────────────────────────────────────────────
ec=0
MAC_VITALS_DATA_DIR="$TMP" "$VITALS" hot 0.5 >/dev/null 2>&1 || ec=$?
if [[ "$ec" == "2" ]]; then
  echo "  ✓ hot rejects fractional HOURS with exit 2"
else
  echo "  ✗ hot 0.5 should exit 2, got $ec"
  fail=1
fi

ec=0
MAC_VITALS_DATA_DIR="$TMP" "$VITALS" pressure abc >/dev/null 2>&1 || ec=$?
if [[ "$ec" == "2" ]]; then
  echo "  ✓ pressure rejects alpha HOURS with exit 2"
else
  echo "  ✗ pressure abc should exit 2, got $ec"
  fail=1
fi

ec=0
MAC_VITALS_DATA_DIR="$TMP" "$VITALS" hot 1 extra >/dev/null 2>&1 || ec=$?
if [[ "$ec" == "2" ]]; then
  echo "  ✓ hot rejects extra args with exit 2"
else
  echo "  ✗ hot 1 extra should exit 2, got $ec"
  fail=1
fi

ec=0
MAC_VITALS_DATA_DIR="$TMP" "$VITALS" pressure 1 extra >/dev/null 2>&1 || ec=$?
if [[ "$ec" == "2" ]]; then
  echo "  ✓ pressure rejects extra args with exit 2"
else
  echo "  ✗ pressure 1 extra should exit 2, got $ec"
  fail=1
fi

ec=0
MAC_VITALS_DATA_DIR="$TMP" "$VITALS" latest extra >/dev/null 2>&1 || ec=$?
if [[ "$ec" == "2" ]]; then
  echo "  ✓ latest rejects extra args with exit 2"
else
  echo "  ✗ latest extra should exit 2, got $ec"
  fail=1
fi

exit $fail
