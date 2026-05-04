#!/bin/zsh
# Verify query.sh / vitals reject non-numeric and fractional DAYS/HOURS args
# instead of silently feeding them to BSD `date -v` (which falls back to
# today and produces wrong results).

set -euo pipefail

REPO="${0:A:h:h}"
QUERY="${REPO}/bin/query.sh"

fail=0

assert_exit_2() {
  local desc="$1"
  shift
  local ec
  "$QUERY" "$@" >/dev/null 2>&1 && ec=0 || ec=$?
  if [[ "$ec" == "2" ]]; then
    echo "  ✓ $desc → exit 2"
  else
    echo "  ✗ $desc → exit $ec (expected 2)"
    fail=1
  fi
}

assert_exit_0() {
  local desc="$1"
  shift
  local ec
  "$QUERY" "$@" >/dev/null 2>&1 && ec=0 || ec=$?
  if [[ "$ec" == "0" ]]; then
    echo "  ✓ $desc → exit 0"
  else
    echo "  ✗ $desc → exit $ec (expected 0)"
    fail=1
  fi
}

# top-cpu DAYS — must be positive integer (BSD date -v rejects fractional silently)
assert_exit_2 "top-cpu 0.5 (fractional)"  top-cpu 0.5
assert_exit_2 "top-cpu 0 (zero)"          top-cpu 0
assert_exit_2 "top-cpu -1 (negative)"     top-cpu -1
assert_exit_2 "top-cpu abc (alpha)"       top-cpu abc
assert_exit_0 "top-cpu 1 (valid)"         top-cpu 1
assert_exit_0 "top-cpu 7 (valid)"         top-cpu 7
assert_exit_2 "top-cpu rejects extra arg" top-cpu 1 extra

# gpu HOURS — same constraint
assert_exit_2 "gpu 0.5 (fractional)"      gpu 0.5
assert_exit_2 "gpu 0 (zero)"              gpu 0
assert_exit_2 "gpu xyz (alpha)"           gpu xyz
assert_exit_0 "gpu 1 (valid)"             gpu 1
assert_exit_0 "gpu 24 (valid)"            gpu 24
assert_exit_2 "gpu rejects extra arg"      gpu 1 extra

# peaks PCT — decimals ARE allowed (it's a ratio threshold)
assert_exit_2 "peaks abc (alpha)"         peaks abc
assert_exit_2 "peaks -0.5 (negative)"     peaks -0.5
assert_exit_0 "peaks 0.8 (valid decimal)" peaks 0.8
assert_exit_0 "peaks 1 (valid integer)"   peaks 1
assert_exit_2 "peaks rejects extra arg"    peaks 0.8 extra
# Note: `peaks 0` accepts the arg (exit 0) but the filter is strictly `> $pct`,
# so records with cpu_usage_pct == 0 are NOT returned. Semantically "above 0%",
# not "everything". `vitals raw` is the no-filter alternative.
assert_exit_0 "peaks 0 (valid; filter matches >0%)" peaks 0

assert_exit_2 "today rejects extra arg"    today extra
assert_exit_2 "raw rejects extra arg"      raw extra

exit $fail
