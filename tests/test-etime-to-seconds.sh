#!/bin/zsh
# Verify lib/etime-to-seconds.awk parses BSD `ps -o etime=` strings correctly
# and rejects garbage with the empty string (not 0 — which is a legit value
# for a process that just started this very second).

set -euo pipefail

REPO="${0:A:h:h}"
AWK_FILE="${REPO}/lib/etime-to-seconds.awk"

# Drive the function through `awk -f LIB -f /dev/stdin`. We can't pass a
# positional program string when `-f` is already used (awk treats it as an
# input filename), so the BEGIN driver goes via stdin instead.
call() {
  /usr/bin/awk -f "$AWK_FILE" -f /dev/stdin <<<"BEGIN { print etime_to_seconds(\"$1\") }"
}

fail=0
assert() {
  local desc="$1" actual="$2" expected="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "  ✓ $desc"
  else
    echo "  ✗ $desc"
    echo "    expected: '$expected'"
    echo "    actual:   '$actual'"
    fail=1
  fi
}

# ─── valid shapes ─────────────────────────────────────────────────────────
assert "MM:SS              42 seconds"        "$(call '00:42')"       "42"
assert "MM:SS              one minute"        "$(call '01:00')"       "60"
assert "MM:SS              just-started (0)"  "$(call '00:00')"       "0"
assert "MM:SS              59:59 → 3599s"     "$(call '59:59')"       "3599"
assert "HH:MM:SS           1h exactly"        "$(call '01:00:00')"    "3600"
assert "HH:MM:SS           04:23:32 → 15812"  "$(call '04:23:32')"    "15812"
assert "D-HH:MM:SS         1 day"             "$(call '1-00:00:00')"  "86400"
# 16d 4h 23m 32s = 16*86400 + 4*3600 + 23*60 + 32 = 1,398,212
assert "D-HH:MM:SS         observed launchd"  "$(call '16-04:23:32')" "1398212"

# ─── garbage → empty string (not 0) ───────────────────────────────────────
assert "empty input rejected"                 "$(call '')"            ""
assert "non-numeric rejected"                 "$(call 'nope')"        ""
assert "single number rejected (no colons)"   "$(call '42')"          ""
assert "too many colons rejected"             "$(call '1:2:3:4')"     ""
assert "letters in fields rejected"           "$(call '0a:42')"       ""
assert "two dashes rejected"                  "$(call '1-2-3:4:5')"   ""
assert "dash but non-numeric day rejected"    "$(call 'x-01:00:00')"  ""

exit $fail
