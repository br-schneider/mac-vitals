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
# `top -stats pid,command,cpu,mem` columns: PID | COMMAND | %CPU | MEM
# COMMAND may contain spaces ("Google Chrome Helper (GPU)") so we read CPU/MEM
# as the last two whitespace-delimited fields and reconstruct command from
# everything between PID and CPU. MEM is "<num><unit>[+|-]" where unit ∈
# {B,K,M,G,T}; we parse it into (mem_mb: number, mem_trend: "+"|"-"|"").
extract_top() {
  local sample_marker="$1"   # 1 or 2 (which top sample to read)
  /usr/bin/awk -v marker="$sample_marker" '
    BEGIN { p = 0 }
    /^PID/ { p++; next }
    p == marker && $1 ~ /^[0-9]+$/ {
      pid = $1
      cpu = $(NF-1); sub(/%$/, "", cpu)
      mem_str = $NF
      cmd = $2
      for (i = 3; i <= NF - 2; i++) cmd = cmd " " $i

      # parse mem: <num><unit>[+|-]
      trend = ""
      mlen = length(mem_str)
      last = (mlen > 0) ? substr(mem_str, mlen, 1) : ""
      if (last == "+" || last == "-") { trend = last; mem_str = substr(mem_str, 1, mlen-1); mlen-- }
      unit = (mlen > 0) ? substr(mem_str, mlen, 1) : ""
      num  = (mlen > 1) ? substr(mem_str, 1, mlen-1) + 0 : 0
      if      (unit == "K") mb = num / 1024.0
      else if (unit == "M") mb = num
      else if (unit == "G") mb = num * 1024
      else if (unit == "T") mb = num * 1024 * 1024
      else if (unit == "B") mb = num / (1024.0 * 1024.0)
      else                  mb = 0
      printf "%s\t%s\t%s\t%.6g\t%s\n", pid, cmd, cpu, mb, trend
    }
  '
}

# Best-effort name cleanup for GUI app helpers. macOS top truncates COMMAND,
# but `ps -o command=` usually has the executable path. Keep only the
# executable basename, never full argv, so we improve attribution without
# logging URLs, file paths, or other command-line payloads.
display_name_for_pid() {
  local pid="$1" fallback="$2" cmdline bundle name
  cmdline="$(/bin/ps -p "$pid" -o command= 2>/dev/null | /usr/bin/head -n 1)" || cmdline=""
  if [[ "$cmdline" == /* && "$cmdline" == *"/Contents/MacOS/"* ]]; then
    bundle="${cmdline%%/Contents/MacOS/*}"
    name="${bundle:t}"
    name="${name%.app}"
    if [[ -n "$name" ]]; then
      printf '%s\n' "$name"
      return
    fi
  fi
  printf '%s\n' "$fallback"
}

enrich_top_names() {
  local pid cmd cpu mem trend enriched
  while IFS=$'\t' read -r pid cmd cpu mem trend; do
    [[ -z "$pid" ]] && continue
    enriched="$(display_name_for_pid "$pid" "$cmd")"
    printf "%s\t%s\t%s\t%s\t%s\n" "$pid" "$enriched" "$cpu" "$mem" "$trend"
  done
}

# ─── per-process CPU (top -l 2 -s 1: parse 2nd sample for valid CPU%) ──────
top_cpu_raw="$(/usr/bin/top -l 2 -s 1 -n 15 -o cpu -stats pid,command,cpu,mem 2>/dev/null)" || top_cpu_raw=""
top_cpu="$(printf '%s\n' "$top_cpu_raw" | extract_top 2 | enrich_top_names | jq -R -s '
  split("\n") | map(select(length>0) | split("\t") |
    {pid:    (.[0]|tonumber? // 0),
     cmd:    (.[1] // ""),
     cpu:    (.[2]|tonumber? // 0),
     mem_mb: (.[3]|tonumber? // 0),
     mem_trend: (.[4] // "")})
')" || top_cpu='[]'

# ─── per-process MEM (top -l 1: cpu invalid here, so we omit it) ───────────
top_mem_raw="$(/usr/bin/top -l 1 -n 10 -o mem -stats pid,command,cpu,mem 2>/dev/null)" || top_mem_raw=""
top_mem="$(printf '%s\n' "$top_mem_raw" | extract_top 1 | enrich_top_names | jq -R -s '
  split("\n") | map(select(length>0) | split("\t") |
    {pid:    (.[0]|tonumber? // 0),
     cmd:    (.[1] // ""),
     mem_mb: (.[3]|tonumber? // 0),
     mem_trend: (.[4] // "")})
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
