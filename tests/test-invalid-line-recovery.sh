#!/bin/zsh
# Verify the read-side filter recovers from invalid lines anywhere in a file.
# We invoke the REAL bin/query.sh (via MAC_VITALS_DATA_DIR pointing at a
# tempdir) so the test fails if query.sh itself reverts to the streaming
# `select(...)` form that drops every record after the first parse error.

set -euo pipefail

REPO="${0:A:h:h}"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT

mkdir -p "${TMP}/raw" "${TMP}/logs"

# Mixed-validity NDJSON: 3 valid records, 3 invalid (garbage, empty, torn).
mixed="${TMP}/raw/2026-01-01.ndjson"
{
  echo '{"_v":1,"ts":"2026-01-01T00:00:00Z","sys":{"cpu_usage_pct":0.1}}'
  echo 'GARBAGE-1'
  echo '{"_v":1,"ts":"2026-01-01T00:01:00Z","sys":{"cpu_usage_pct":0.2}}'
  echo ''
  echo 'STILL-INVALID'
  echo '{"_v":1,"ts":"2026-01-01T00:02:00Z","sys":{"cpu_usage_pct":0.3}}'
  echo '{"_v":1,"ts":"2026-01-01T00:0'   # truncated last line
} > "$mixed"

# Invoke the real production code via env-var redirection.
got="$(MAC_VITALS_DATA_DIR="$TMP" "${REPO}/bin/query.sh" raw | wc -l | tr -d ' ')"
want=3

if [[ "$got" == "$want" ]]; then
  echo "  ✓ bin/query.sh raw recovers ${got}/${want} valid records past mid-file invalid lines"
  exit 0
else
  echo "  ✗ bin/query.sh raw recovered only ${got}/${want} valid records"
  echo "  (expected the read filter to use 'jq -Rc fromjson?'; if it reverted to"
  echo "   'jq -c select(...)' the streaming parser stops at the first invalid line)"
  exit 1
fi
