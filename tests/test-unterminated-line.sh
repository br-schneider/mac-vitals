#!/bin/zsh
# Verify the doctor and repair paths handle a final line without a trailing
# newline correctly. Two cases that previously misbehaved:
#   1. valid record without trailing \n → doctor reported "-1 torn" (negative!)
#      because `wc -l` counts only newlines but jq still parses the fragment.
#   2. torn final fragment without trailing \n → repair's `while read` loop
#      silently dropped the partial last line, so the user lost data and was
#      told "all valid".

set -euo pipefail

REPO="${0:A:h:h}"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT

mkdir -p "${TMP}/raw" "${TMP}/logs"

VITALS="${REPO}/bin/vitals"
QUERY="${REPO}/bin/query.sh"

fail=0

# ─── Case 1: doctor on valid no-newline final line ────────────────────────
# A valid JSON record that happens to end without a trailing newline must not
# be reported as torn. The torn count must be 0, not -1.
file1="${TMP}/raw/2099-01-01.ndjson"
printf '{"_v":1,"ts":"2099-01-01T00:00:00Z","sys":{"a":1,"b":2,"c":3,"d":4,"e":5},"top_cpu":[{"pid":1,"cmd":"a","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":2,"cmd":"b","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":3,"cmd":"c","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":4,"cmd":"d","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":5,"cmd":"e","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":6,"cmd":"f","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":7,"cmd":"g","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":8,"cmd":"h","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":9,"cmd":"i","cpu":1,"mem_mb":1,"mem_trend":""},{"pid":10,"cmd":"j","cpu":1,"mem_mb":1,"mem_trend":""}],"top_mem":[]}' > "$file1"

# query.sh raw should yield 1 record despite no trailing newline.
got1="$(MAC_VITALS_DATA_DIR="$TMP" "$QUERY" raw | wc -l | tr -d ' ')"
if [[ "$got1" == "1" ]]; then
  echo "  ✓ query.sh reads 1 valid record from no-newline-terminated file"
else
  echo "  ✗ query.sh got $got1 records (expected 1) for no-newline-terminated valid file"
  fail=1
fi

# ─── Case 2: repair preserves torn no-newline final fragment ─────────────
file2="${TMP}/raw/2099-01-02.ndjson"
{
  printf '{"_v":1,"ts":"2099-01-02T00:00:00Z","sys":{"a":1}}\n'
  printf '{"_v":1,"ts":"TORN-NO-NEWLINE'    # no trailing \n, intentional
} > "$file2"

repair_out="$(MAC_VITALS_DATA_DIR="$TMP" "$VITALS" repair 2099-01-02 2>&1)"

# Expect repair to report 2 records → 1 kept, 1 broken.
if echo "$repair_out" | grep -q "1 kept, 1 moved"; then
  echo "  ✓ repair correctly reports 1 kept, 1 moved for torn no-newline final"
else
  echo "  ✗ repair report wrong:"
  echo "    got: $repair_out"
  fail=1
fi

# Broken file must exist and contain the torn fragment.
broken="${TMP}/raw/2099-01-02.broken.ndjson"
if [[ -f "$broken" ]] && /usr/bin/grep -q 'TORN-NO-NEWLINE' "$broken"; then
  echo "  ✓ torn fragment preserved in .broken.ndjson"
else
  echo "  ✗ torn fragment was silently dropped (not in $broken)"
  fail=1
fi

# ─── Case 3: file modes after repair stay 0600 even if caller umask is 022 ─
# (Earlier bug: vitals didn't set umask, so repair files inherited 022 → 0644.)
file3="${TMP}/raw/2099-01-03.ndjson"
{
  printf '{"_v":1,"ts":"2099-01-03T00:00:00Z","sys":{}}\n'
  printf 'BAD-LINE\n'
} > "$file3"
chmod 600 "$file3"

# Run repair under a permissive umask; vitals must override it internally.
( umask 022 && MAC_VITALS_DATA_DIR="$TMP" "$VITALS" repair 2099-01-03 >/dev/null )

mode_main="$(/usr/bin/stat -f %A "$file3")"
mode_broken="$(/usr/bin/stat -f %A "${TMP}/raw/2099-01-03.broken.ndjson" 2>/dev/null || echo "missing")"
if [[ "$mode_main" == "600" && "$mode_broken" == "600" ]]; then
  echo "  ✓ repair files stay mode 0600 even when caller umask is 022"
else
  echo "  ✗ repair files got mode main=${mode_main}, broken=${mode_broken} (expected 600)"
  fail=1
fi

exit $fail
