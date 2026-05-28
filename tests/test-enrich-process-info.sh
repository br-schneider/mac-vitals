#!/bin/zsh
# Verify lib/enrich-process-info.awk:
#   - augments a 5-col TSV with age_s + ppid_cmd from synthetic ps data
#   - normalises .app bundle paths to the helper name (no /Contents/MacOS/)
#   - leaves age_s="" and ppid_cmd="" when a PID isn't in the ps output
#     (the "process exited between top and ps" / short-lived signal)
#   - falls back to top's cmd when ps's command lookup is missing

set -euo pipefail

REPO="${0:A:h:h}"
ETIME_AWK="${REPO}/lib/etime-to-seconds.awk"
ENRICH_AWK="${REPO}/lib/enrich-process-info.awk"

# Synthetic ps outputs — formatted the way macOS BSD ps actually emits them
# (right-aligned PID/PPID columns, then etime, then COMMAND with embedded
# spaces). We include:
#   PID 100: a Slack Helper inside the standard .app/Contents/MacOS layout
#   PID 200: node spawned by zsh
#   PID 300: a process whose ps row is MISSING (short-lived; exited between
#            top sampling and the enrichment ps call)
#   PID 400: a regular /bin path (kernel-style basename fallback)
PIDINFO="  100   50 02:30 /Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper --type=renderer
  200   75 1-04:23:32 /Users/brett/.nvm/versions/node/v22.22.0/bin/node /Users/brett/git/app/node_modules/next/dist/bin/next dev
  400   1  16-04:23:32 /sbin/launchd
  500 500 05:00 -/bin/zsh"

# Parent ps output: covers each ppid above EXCEPT 75 (so we exercise the
# "parent lookup missing" branch too).
PPINFO="   50 /Applications/Slack.app/Contents/MacOS/Slack
    1 /sbin/launchd"

# Input 5-col TSV (mirrors what extract-top.awk emits). PID 300 is in the
# TSV but absent from PIDINFO above — that's the short-lived case.
INPUT=$'100\tSlack Helper (Re\t12.5\t512\t+\n200\tnode\t303.2\t9144\t+\n300\tnode\t0.0\t2048\t\n400\tlaunchd\t0.1\t8\t\n500\tzsh\t0.0\t4\t'

# BSD awk's -v rejects literal newlines in values, so we pack newlines into
# ASCII 0x1F (US, Unit Separator) before passing. The awk script splits on
# 0x1F. 0x1F can't appear in ps output, so the encoding is lossless.
# Use `tr` rather than zsh's ${var//pat/rep} — zsh's parameter expansion
# does NOT re-evaluate $'\037' inside the replacement field, so the naïve
# form leaves literal "$'\037'" characters in the value (one of those
# "obvious until it isn't" zsh-vs-bash differences).
PIDINFO_PACKED="$(printf '%s' "$PIDINFO" | /usr/bin/tr '\n' '\037')"
PPINFO_PACKED="$(printf '%s' "$PPINFO"  | /usr/bin/tr '\n' '\037')"

OUTPUT="$(printf '%s' "$INPUT" | /usr/bin/awk \
  -v pidinfo="$PIDINFO_PACKED" \
  -v ppinfo="$PPINFO_PACKED" \
  -f "$ETIME_AWK" -f "$ENRICH_AWK")"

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

# ─── output shape ─────────────────────────────────────────────────────────
assert "all 5 rows emitted" \
  "$(printf '%s\n' "$OUTPUT" | /usr/bin/awk 'NF>0' | wc -l | /usr/bin/tr -d ' ')" \
  "5"

# Field count: every row has exactly 7 tab-separated columns.
assert "every row has 7 columns" \
  "$(printf '%s\n' "$OUTPUT" | /usr/bin/awk -F'\t' 'NF != 7 {print "wrong:" NF} END{}' | wc -l | /usr/bin/tr -d ' ')" \
  "0"

# ─── PID 100: .app bundle helper, full ps + parent data ──────────────────
row100="$(printf '%s\n' "$OUTPUT" | /usr/bin/awk -F'\t' '$1 == "100"')"
assert "PID 100 cmd normalised to bundle name (not top's truncation)" \
  "$(printf '%s\n' "$row100" | /usr/bin/awk -F'\t' '{print $2}')" \
  "Slack Helper"
assert "PID 100 age_s = 150 (2m30s)" \
  "$(printf '%s\n' "$row100" | /usr/bin/awk -F'\t' '{print $6}')" \
  "150"
assert "PID 100 ppid_cmd = parent app name (Slack)" \
  "$(printf '%s\n' "$row100" | /usr/bin/awk -F'\t' '{print $7}')" \
  "Slack"

# ─── PID 200: regular interpreter, parent absent from ppinfo ─────────────
row200="$(printf '%s\n' "$OUTPUT" | /usr/bin/awk -F'\t' '$1 == "200"')"
assert "PID 200 cmd = node (basename of argv[0])" \
  "$(printf '%s\n' "$row200" | /usr/bin/awk -F'\t' '{print $2}')" \
  "node"
# 1d + 4h + 23m + 32s = 86400 + 14400 + 1380 + 32 = 102212
assert "PID 200 age_s = 102212 (1-04:23:32)" \
  "$(printf '%s\n' "$row200" | /usr/bin/awk -F'\t' '{print $6}')" \
  "102212"
assert "PID 200 ppid_cmd empty when parent not in ppinfo" \
  "$(printf '%s\n' "$row200" | /usr/bin/awk -F'\t' '{print $7}')" \
  ""

# ─── PID 300: short-lived — top saw it, ps didn't ────────────────────────
row300="$(printf '%s\n' "$OUTPUT" | /usr/bin/awk -F'\t' '$1 == "300"')"
assert "PID 300 cmd falls back to top's cmd when ps lookup empty" \
  "$(printf '%s\n' "$row300" | /usr/bin/awk -F'\t' '{print $2}')" \
  "node"
assert "PID 300 age_s = '' (not 0) when ps row missing — short-lived signal" \
  "$(printf '%s\n' "$row300" | /usr/bin/awk -F'\t' '{print $6}')" \
  ""
assert "PID 300 ppid_cmd = '' when ps row missing" \
  "$(printf '%s\n' "$row300" | /usr/bin/awk -F'\t' '{print $7}')" \
  ""

# ─── PID 400: regular /bin path, parent = init (PID 1) ───────────────────
row400="$(printf '%s\n' "$OUTPUT" | /usr/bin/awk -F'\t' '$1 == "400"')"
assert "PID 400 cmd basename ok (/sbin/launchd → launchd)" \
  "$(printf '%s\n' "$row400" | /usr/bin/awk -F'\t' '{print $2}')" \
  "launchd"
# 16d 4h 23m 32s — same number we proved in test-etime-to-seconds.sh
assert "PID 400 age_s = 1398212 (16-04:23:32)" \
  "$(printf '%s\n' "$row400" | /usr/bin/awk -F'\t' '{print $6}')" \
  "1398212"
assert "PID 400 ppid_cmd = launchd (parent is PID 1)" \
  "$(printf '%s\n' "$row400" | /usr/bin/awk -F'\t' '{print $7}')" \
  "launchd"

# ─── PID 500: login shell — leading "-" in argv[0] gets stripped ────────
row500="$(printf '%s\n' "$OUTPUT" | /usr/bin/awk -F'\t' '$1 == "500"')"
assert "PID 500 cmd = zsh (leading '-' from login-shell convention stripped)" \
  "$(printf '%s\n' "$row500" | /usr/bin/awk -F'\t' '{print $2}')" \
  "zsh"

# ─── original numeric columns preserved verbatim ─────────────────────────
assert "PID 200 cpu preserved" \
  "$(printf '%s\n' "$row200" | /usr/bin/awk -F'\t' '{print $3}')" \
  "303.2"
assert "PID 200 mem_mb preserved" \
  "$(printf '%s\n' "$row200" | /usr/bin/awk -F'\t' '{print $4}')" \
  "9144"
assert "PID 200 mem_trend preserved" \
  "$(printf '%s\n' "$row200" | /usr/bin/awk -F'\t' '{print $5}')" \
  "+"

exit $fail
