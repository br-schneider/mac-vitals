#!/bin/zsh
# mac-vitals: capture one minute-resolution snapshot of system + per-process load.
# Appends one validated NDJSON record to ~/Library/Application Support/MacVitals/raw/YYYY-MM-DD.ndjson.
# Designed to run from launchd. Never requires sudo. Single writer per launchd label.

set -euo pipefail
umask 077   # records expose process names + memory; keep them owner-only.

DATA_DIR="${HOME}/Library/Application Support/MacVitals"
RAW_DIR="${DATA_DIR}/raw"
LOG_DIR="${DATA_DIR}/logs"
mkdir -p "${RAW_DIR}" "${LOG_DIR}"

REPO_ROOT="${0:A:h:h}"
EXTRACT_TOP_AWK="${REPO_ROOT}/lib/extract-top.awk"
ETIME_TO_SECONDS_AWK="${REPO_ROOT}/lib/etime-to-seconds.awk"
ENRICH_PROCESS_INFO_AWK="${REPO_ROOT}/lib/enrich-process-info.awk"

ts="$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)"
day="$(/bin/date +%Y-%m-%d)"   # local-time filename to match rotate's local-time schedule
out="${RAW_DIR}/${day}.ndjson"

# warn() goes to stderr; launchd captures it to logs/sample.err.
warn() { printf '%s WARN sample.sh: %s\n' "$ts" "$*" >&2; }

# ─── system metrics via macmon (degrade gracefully) ─────────────────────────
sys='{}'
if command -v macmon >/dev/null 2>&1; then
  raw_sys="$(macmon pipe -s 1 -i 200 2>/dev/null | /usr/bin/tail -n 1)" || raw_sys=""
  if [[ -n "$raw_sys" ]] && printf '%s' "$raw_sys" | jq -e 'type == "object"' >/dev/null 2>&1; then
    sys="$raw_sys"
  else
    warn "macmon output empty or not a JSON object"
  fi
fi

# ─── per-process awk extractor ──────────────────────────────────────────────
# Awk program lives in lib/extract-top.awk so it can be unit-tested in
# isolation. cap_cpu=1 drops bogus CPU values (set for the top_cpu pass);
# cap_cpu=0 preserves rows regardless of CPU column (set for the top_mem pass,
# where the CPU column is invalid in `top -l 1` and shouldn't gate memory
# attribution).
extract_top() {
  local sample_marker="$1"        # 1 or 2 (which top sample to read)
  local cap_cpu="${2:-0}"         # "1" → filter implausible CPU rows
  /usr/bin/awk -v marker="$sample_marker" -v cap_cpu="$cap_cpu" -v cpu_max=6400 \
    -f "$EXTRACT_TOP_AWK"
}

# Enrich the 5-col TSV from extract_top with two additional fields:
#   age_s     process age in seconds (parsed from `ps -o etime=`)
#   ppid_cmd  parent process command basename (with .app bundle cleanup)
#
# Also normalises the `cmd` column itself by replacing top's truncated
# COMMAND (e.g. "Slack Helper (Re") with the bundle name from ps (e.g.
# "Slack Helper") when the process is an .app bundle helper. This was
# previously done by display_name_for_pid via one `ps` call per top PID;
# here we batch all the ps calls into two, regardless of N:
#
#   1. `ps -p PID1,…,PIDN -o pid=,ppid=,etime=,command=`  — for the top PIDs
#   2. `ps -p PPID1,…       -o pid=,command=`               — for unique parents
#
# Privacy boundary (see doc/design.md "Process names and privacy"): we read
# argv[0] (the executable path) and ps's etime/ppid only. We DO NOT read
# argv[1..n], so URLs, file paths, project names, and other command-line
# payloads stay out of the log. Parent identity is also basename-only.
#
# Race: a PID may exit between top and our ps call. When that happens
# the ps row is missing → age_s="" and ppid_cmd="" propagate through.
# That's the "short-lived" signal: it tells consumers the process existed
# for <~1s during the top sample. We don't conflate it with age_s=0
# (which is a legit value for a process that started this same second).
enrich_with_ps_data() {
  local tsv pids pidinfo ppids ppinfo
  tsv="$(/bin/cat)"
  [[ -z "$tsv" ]] && return 0

  # Collect every numeric first-column value (PIDs) as a comma list.
  pids="$(printf '%s\n' "$tsv" | /usr/bin/awk -F'\t' '$1 ~ /^[0-9]+$/ {print $1}' \
            | /usr/bin/paste -sd, -)"
  if [[ -z "$pids" ]]; then
    printf '%s\n' "$tsv"
    return 0
  fi

  # Pass 1: one ps for everything we need about the top PIDs.
  pidinfo="$(/bin/ps -p "$pids" -o pid=,ppid=,etime=,command= 2>/dev/null)" || pidinfo=""

  # Unique parent PIDs from pass 1 (column 2 after leading whitespace).
  ppids="$(printf '%s\n' "$pidinfo" | /usr/bin/awk '$2 ~ /^[0-9]+$/ {print $2}' \
            | /usr/bin/sort -u \
            | /usr/bin/paste -sd, -)"

  # Pass 2: command lookup for parents. Skip the call if there are no PPIDs.
  ppinfo=""
  if [[ -n "$ppids" ]]; then
    ppinfo="$(/bin/ps -p "$ppids" -o pid=,command= 2>/dev/null)" || ppinfo=""
  fi

  # BSD awk's -v rejects literal newlines in values, so pack newlines into
  # ASCII 0x1F (Unit Separator). The enrich script splits on 0x1F. 0x1F
  # cannot appear in ps output, so the encoding is lossless. tr is used
  # rather than ${var//$'\n'/$'\037'} because zsh's parameter expansion
  # does NOT re-evaluate ANSI-C quoting inside the replacement field.
  local pidinfo_packed ppinfo_packed
  pidinfo_packed="$(printf '%s' "$pidinfo" | /usr/bin/tr '\n' '\037')"
  ppinfo_packed="$(printf '%s' "$ppinfo"  | /usr/bin/tr '\n' '\037')"

  printf '%s\n' "$tsv" | /usr/bin/awk \
    -v pidinfo="$pidinfo_packed" \
    -v ppinfo="$ppinfo_packed" \
    -f "$ETIME_TO_SECONDS_AWK" \
    -f "$ENRICH_PROCESS_INFO_AWK"
}

# ─── per-process CPU (top -l 2 -s 1: parse 2nd sample for valid CPU%) ──────
# 7-col TSV from enrich_with_ps_data: pid, cmd, cpu, mem_mb, mem_trend, age_s, ppid_cmd.
# age_s is integer-or-empty: empty means the PID exited between top and ps
# ("short-lived" signal — distinct from age_s=0, which is a legit
# just-started value). We map empty → null so consumers can `select(.age_s == null)`.
top_cpu_raw="$(/usr/bin/top -l 2 -s 1 -n 15 -o cpu -stats pid,command,cpu,mem 2>/dev/null)" || top_cpu_raw=""
top_cpu="$(printf '%s\n' "$top_cpu_raw" | extract_top 2 1 | enrich_with_ps_data | jq -R -s '
  split("\n") | map(select(length>0) | split("\t") |
    {pid:       (.[0]|tonumber? // 0),
     cmd:       (.[1] // ""),
     cpu:       (.[2]|tonumber? // 0),
     mem_mb:    (.[3]|tonumber? // 0),
     mem_trend: (.[4] // ""),
     age_s:     (.[5]|tonumber?),
     ppid_cmd:  (.[6] // "")})
')" || top_cpu='[]'

# ─── per-process MEM (top -l 1: cpu invalid here, so we omit it) ───────────
top_mem_raw="$(/usr/bin/top -l 1 -n 10 -o mem -stats pid,command,cpu,mem 2>/dev/null)" || top_mem_raw=""
top_mem="$(printf '%s\n' "$top_mem_raw" | extract_top 1 | enrich_with_ps_data | jq -R -s '
  split("\n") | map(select(length>0) | split("\t") |
    {pid:       (.[0]|tonumber? // 0),
     cmd:       (.[1] // ""),
     mem_mb:    (.[3]|tonumber? // 0),
     mem_trend: (.[4] // ""),
     age_s:     (.[5]|tonumber?),
     ppid_cmd:  (.[6] // "")})
')" || top_mem='[]'

# ─── parse-degradation heartbeat ────────────────────────────────────────────
cpu_n="$(printf '%s' "$top_cpu" | jq 'length' 2>/dev/null || echo 0)"
mem_n="$(printf '%s' "$top_mem" | jq 'length' 2>/dev/null || echo 0)"
[[ "$cpu_n" -lt 5 ]] && warn "top_cpu parse degraded (got $cpu_n entries)"
[[ "$mem_n" -lt 5 ]] && warn "top_mem parse degraded (got $mem_n entries)"

# ─── build the record (jq buffers; one shell write at the end) ─────────────
line="$(jq -cn \
  --arg ts "$ts" \
  --argjson sys "$sys" \
  --argjson top_cpu "$top_cpu" \
  --argjson top_mem "$top_mem" \
  '{_v: 1, ts: $ts, sys: $sys, top_cpu: $top_cpu, top_mem: $top_mem}' 2>/dev/null)" || {
    warn "jq merge failed; skipping record"
    exit 0
  }

# Validate the record is a single complete JSON object before writing.
if ! printf '%s' "$line" | jq -e 'type == "object" and has("_v") and has("ts")' >/dev/null 2>&1; then
  warn "record validation failed; skipping write"
  exit 0
fi

# Single printf → single write(2) on macOS for sub-buffer-size strings.
# At ~2 KB this exceeds PIPE_BUF (512), so atomicity is *not* kernel-guaranteed,
# but: (a) launchd serializes invocations of one label so there is exactly one
# writer here, (b) the only torn-line risk is power loss / SIGKILL mid-write.
# query.sh applies a torn-line filter to stay safe.
printf '%s\n' "$line" >> "$out"
