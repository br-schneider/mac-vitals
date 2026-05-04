#!/bin/zsh
# Run every tests/test-*.sh in the repo. Each test exits 0 on pass, non-zero
# on fail. Prints a per-test result and an overall PASS/FAIL summary.

set -euo pipefail
setopt NULL_GLOB

HERE="${0:A:h}"
total=0
passed=0
failed=0

for t in "${HERE}"/test-*.sh; do
  total=$((total + 1))
  echo
  echo "── $(basename "$t") ──────────────────────────────"
  if /bin/zsh "$t"; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
  fi
done

echo
echo "═══════════════════════════════════════════════════════════"
echo "tests: ${total}, passed: ${passed}, failed: ${failed}"
echo "═══════════════════════════════════════════════════════════"
[[ $failed -eq 0 ]]
