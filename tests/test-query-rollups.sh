#!/bin/zsh
# Verify query rollups distinguish distinct samples from repeated process
# entries within a single sample.

set -euo pipefail

REPO="${0:A:h:h}"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT

mkdir -p "${TMP}/raw"

QUERY="${REPO}/bin/query.sh"
TODAY="$(/bin/date +%Y-%m-%d)"
T1="$(/bin/date -u -v-2M +%Y-%m-%dT%H:%M:%SZ)"
T2="$(/bin/date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)"

cat > "${TMP}/raw/${TODAY}.ndjson" <<EOF
{"_v":1,"ts":"${T1}","sys":{"cpu_usage_pct":0.1},"top_cpu":[{"pid":1,"cmd":"node","cpu":20.0},{"pid":2,"cmd":"node","cpu":15.0},{"pid":3,"cmd":"WindowServer","cpu":8.0},{"pid":948,"cmd":"cfprefsd","cpu":226063642}],"top_mem":[]}
{"_v":1,"ts":"${T2}","sys":{"cpu_usage_pct":0.2},"top_cpu":[{"pid":1,"cmd":"node","cpu":10.0},{"pid":4,"cmd":"Chrome","cpu":9.0}],"top_mem":[]}
EOF

out="$(MAC_VITALS_DATA_DIR="$TMP" "$QUERY" top-cpu 1)"

fail=0

assert_jq() {
  local desc="$1" filter="$2"
  if printf '%s' "$out" | jq -e "$filter" >/dev/null; then
    echo "  ✓ $desc"
  else
    echo "  ✗ $desc"
    echo "    output:"
    printf '%s\n' "$out" | /usr/bin/sed 's/^/      /'
    fail=1
  fi
}

assert_jq "node counted in 2 distinct samples" '.[] | select(.cmd == "node" and .samples == 2)'
assert_jq "node exposes 3 process entries" '.[] | select(.cmd == "node" and .entries == 3)'
assert_jq "node max cpu preserved" '.[] | select(.cmd == "node" and .max_cpu == 20)'
# Implausible CPU% values (top occasionally emits multi-million-percent garbage,
# e.g. cfprefsd 226063642%) must be filtered out of rollups.
assert_jq "implausible cpu values dropped" '. | map(select(.cmd == "cfprefsd")) | length == 0'

exit $fail
