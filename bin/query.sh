#!/bin/zsh
# mac-vitals: convenience queries over captured logs.
# Usage:
#   query.sh today                     pretty-print today's records
#   query.sh peaks [PCT]               records where weighted CPU > PCT (default 0.8)
#   query.sh top-cpu [DAYS]            top processes by max CPU% over last N days (default 7)
#   query.sh gpu [HOURS]               GPU power timeline last N hours (default 24)
#   query.sh raw                       cat all records as one stream

set -euo pipefail
setopt NULL_GLOB

# DATA_DIR is normally ~/Library/Application Support/MacVitals, but tests
# override it via MAC_VITALS_DATA_DIR so they exercise this exact code path
# against fixture data without touching real records.
DATA_DIR="${MAC_VITALS_DATA_DIR:-${HOME}/Library/Application Support/MacVitals}"
RAW_DIR="${DATA_DIR}/raw"

# ─── argument validators ──────────────────────────────────────────────────

# is_number: accepts integers and decimals (e.g., "0.8", "7", "0.65"). Used
# for ratio thresholds like peaks PCT.
is_number() {
  [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]]
}

# is_positive_int: 1, 7, 24 — but NOT 0, 0.5, -1, "abc". Used for DAYS and
# HOURS, which feed `date -v-${N}d|H` (BSD date rejects fractional values
# silently and falls back to today, producing wrong results).
is_positive_int() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

usage_error() {
  # ZSH_ARGZERO is the script's path even inside a function; $0 inside a
  # function refers to the function name. We want the script name.
  local prog="${ZSH_ARGZERO:-$0}"
  echo "$@" >&2
  echo "usage: ${prog:t} {today|peaks [PCT]|top-cpu [DAYS]|gpu [HOURS]|raw}" >&2
  exit 2
}

# Read one log file (.ndjson, .ndjson.gz, or .ndjson.zst), filtering out torn
# lines defensively. Power-loss / SIGKILL mid-write could leave a partial line.
#
# We use `jq -Rc 'fromjson? | select(...)'` rather than `jq -c 'select(...)'`:
# the streaming form stops at the first parse error, dropping every later
# valid record. The raw-input form ingests one line as a string, parses each
# independently with `fromjson?` (the `?` swallows parse errors), and recovers
# cleanly past torn lines anywhere in the file — not just at the end.
read_log() {
  local f="$1" reader
  case "$f" in
    *.ndjson.gz)  reader=(/usr/bin/gzcat "$f") ;;
    *.ndjson.zst)
      if command -v zstdcat >/dev/null 2>&1; then
        reader=(zstdcat "$f")
      else
        reader=(zstd -dc "$f")
      fi
      ;;
    *.ndjson)     reader=(/bin/cat "$f") ;;
    *)            return 0 ;;
  esac
  "${reader[@]}" 2>/dev/null | jq -Rc 'fromjson? | select(type == "object")' 2>/dev/null || true
}

# Stream every record across all logs (oldest first).
stream_all() {
  local -a files
  files=( "${RAW_DIR}"/*.ndjson(N.) "${RAW_DIR}"/*.ndjson.gz(N.) "${RAW_DIR}"/*.ndjson.zst(N.) )
  files=( "${(@on)files}" )
  for f in "${files[@]}"; do read_log "$f"; done
}

# Stream records from logs whose filename day is >= today minus N days (LOCAL).
stream_days() {
  local days="$1"
  local cutoff
  cutoff="$(/bin/date -v-"${days}"d +%Y-%m-%d 2>/dev/null || /bin/date +%Y-%m-%d)"
  local -a files
  files=( "${RAW_DIR}"/*.ndjson(N.) "${RAW_DIR}"/*.ndjson.gz(N.) "${RAW_DIR}"/*.ndjson.zst(N.) )
  files=( "${(@on)files}" )
  for f in "${files[@]}"; do
    local base="${f:t:r}"
    base="${base%.ndjson}"   # strip .ndjson if .gz/.zst chained
    [[ "$base" < "$cutoff" ]] && continue
    read_log "$f"
  done
}

cmd="${1:-today}"

case "$cmd" in
  today)
    [[ "$#" -le 1 ]] || usage_error "today: takes no arguments"
    today="$(/bin/date +%Y-%m-%d)"
    f="${RAW_DIR}/${today}.ndjson"
    if [[ -f "$f" ]]; then
      # Use the safe reader so a torn last line never crashes the pretty-print.
      read_log "$f" | jq -s '.'
    else
      echo "no records for today yet" >&2
      exit 0
    fi
    ;;

  peaks)
    [[ "$#" -le 2 ]] || usage_error "peaks: too many arguments"
    pct="${2:-0.8}"
    is_number "$pct" || usage_error "peaks: PCT must be numeric (got '$pct'), e.g. 0.8"
    stream_all | jq -c --argjson pct "$pct" '
      select((.sys.cpu_usage_pct // 0) > $pct)
      | {ts, cpu_pct: .sys.cpu_usage_pct, top: (.top_cpu[0:3] | map({cmd, cpu}))}'
    ;;

  top-cpu)
    [[ "$#" -le 2 ]] || usage_error "top-cpu: too many arguments"
    days="${2:-7}"
    is_positive_int "$days" || usage_error "top-cpu: DAYS must be a positive integer (got '$days'), e.g. 7"
    stream_days "$days" | jq -s '
      [.[] as $sample
        | $sample.top_cpu[]?
        | select((.cpu // 0) >= 0 and (.cpu // 0) <= 6400)
        | . + {sample_ts: $sample.ts}] |
      group_by(.cmd) |
      map({cmd: .[0].cmd,
           max_cpu: (map(.cpu) | max),
           samples: ([.[].sample_ts] | unique | length),
           entries: length}) |
      sort_by(-.max_cpu) | .[0:20]'
    ;;

  gpu)
    [[ "$#" -le 2 ]] || usage_error "gpu: too many arguments"
    hours="${2:-24}"
    is_positive_int "$hours" || usage_error "gpu: HOURS must be a positive integer (got '$hours'), e.g. 24"
    days="$(( (hours + 23) / 24 ))"
    cutoff_ts="$(/bin/date -u -v-"${hours}"H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || /bin/date -u +%Y-%m-%dT%H:%M:%SZ)"
    stream_days "$days" | jq -c --arg cutoff "$cutoff_ts" '
      select(.ts >= $cutoff)
      | {ts,
         gpu_w:   (.sys.gpu_power // null),
         gpu_pct: (.sys.gpu_usage[1] // null),
         gpu_mhz: (.sys.gpu_usage[0] // null)}'
    ;;

  raw)
    [[ "$#" -le 1 ]] || usage_error "raw: takes no arguments"
    stream_all
    ;;

  *)
    usage_error "unknown command: '$cmd'"
    ;;
esac
