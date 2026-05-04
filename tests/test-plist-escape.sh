#!/bin/zsh
# Verify that generated plists stay valid even when HOME / RUNTIME contain
# XML-special characters. We source xml_escape from lib/ — the SAME function
# install.sh uses — so this test catches drift, not just self-consistency.

set -euo pipefail

REPO="${0:A:h:h}"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT

source "${REPO}/lib/xml-escape.zsh"

# A path that includes every XML-special character.
PATH_PATHO='/tmp/foo&bar/<dir>/"quoted"/'\''apos'\''/baz'

fail=0

for label in com.mac-vitals.sample com.mac-vitals.rotate; do
  template_path="${REPO}/launchd/${label}.plist"
  out_path="${TMP}/${label}.plist"

  template="$(<"$template_path")"
  content="${template//@@RUNTIME@@/$(xml_escape "${PATH_PATHO}/Library/Application Support/MacVitals")}"
  content="${content//@@HOME@@/$(xml_escape "${PATH_PATHO}")}"
  print -r -- "$content" > "$out_path"

  if /usr/bin/plutil -lint "$out_path" >/dev/null 2>&1; then
    echo "  ✓ ${label}: plutil -lint passed with pathological path"
  else
    echo "  ✗ ${label}: plutil -lint FAILED with pathological path"
    /usr/bin/plutil -lint "$out_path" || true
    fail=1
  fi

  # Round-trip the StandardOutPath value to confirm escaping is reversible.
  if [[ "${label}" == "com.mac-vitals.sample" ]]; then
    read_back="$(/usr/bin/plutil -extract StandardOutPath raw "$out_path" 2>/dev/null || echo "")"
    expected="${PATH_PATHO}/Library/Application Support/MacVitals/logs/sample.out"
    if [[ "$read_back" == "$expected" ]]; then
      echo "  ✓ ${label}: StandardOutPath round-trips through XML correctly"
    else
      echo "  ✗ ${label}: StandardOutPath round-trip mismatch"
      echo "    expected: $expected"
      echo "    got:      $read_back"
      fail=1
    fi
  fi
done

exit $fail
