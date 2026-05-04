#!/bin/zsh
# mac-vitals: compress yesterday's raw log; enforce total size cap.
# Runs once per day from launchd at 03:30 local. Uses zstd -19 if available
# (faster, ~15-30% smaller for repetitive JSON), falling back to gzip -9.

set -euo pipefail
setopt NULL_GLOB
umask 077   # match the sampler's permissions on rotated archives.

DATA_DIR="${HOME}/Library/Application Support/MacVitals"
RAW_DIR="${DATA_DIR}/raw"
LOG_DIR="${DATA_DIR}/logs"
SIZE_CAP_MB="${MAC_VITALS_CAP_MB:-1024}"

mkdir -p "${RAW_DIR}" "${LOG_DIR}"

EVICT_LOG="${LOG_DIR}/rotate.log"
log() { printf '%s rotate: %s\n' "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$EVICT_LOG"; }

# Pick the best compressor available; fall back to gzip if zstd is missing.
if command -v zstd >/dev/null 2>&1; then
  COMPRESS=(zstd -19 --quiet --rm)   # --rm deletes the source on success
  COMPRESS_EXT="zst"
else
  COMPRESS=(gzip -9)                 # gzip removes source by default
  COMPRESS_EXT="gz"
fi

# `today` uses LOCAL time so it matches the launchd plist's local 03:30 schedule.
# (Timestamps inside records remain UTC; only filenames are local-day.)
today="$(/bin/date +%Y-%m-%d)"

# Compress every .ndjson file that is not today's.
for f in "${RAW_DIR}"/*.ndjson(N.); do
  base="${f:t:r}"   # strip dir and .ndjson
  [[ "$base" == "$today" ]] && continue
  if "${COMPRESS[@]}" -- "$f" 2>>"$EVICT_LOG"; then
    log "compressed ${f:t} → ${f:t}.${COMPRESS_EXT}"
  else
    log "WARN compress failed for ${f:t}"
  fi
done

# Enforce total size cap, oldest-first eviction.
total_kb="$(/usr/bin/du -sk "${RAW_DIR}" | /usr/bin/awk '{print $1}')"
cap_kb=$(( SIZE_CAP_MB * 1024 ))
evicted=0

if (( total_kb > cap_kb )); then
  # zsh glob: N=nullglob, .=plain files, Om=ascending mtime (oldest first).
  # Match both legacy .gz and new .zst archives.
  archives=( "${RAW_DIR}"/*.ndjson.gz(N.Om) "${RAW_DIR}"/*.ndjson.zst(N.Om) )
  # Re-sort the merged list by mtime (zsh array-of-globs preserves per-glob order).
  archives=( "${(@on)archives}" )   # this re-sorts by name; we want mtime
  # Actually re-sort by mtime by stat'ing — keep it simple and accurate:
  archives=( "${(@f)$(for a in "${archives[@]}"; do
    /usr/bin/stat -f '%m	%N' "$a"
  done | /usr/bin/sort -n | /usr/bin/cut -f2-)}" )

  for f in "${archives[@]}"; do
    [[ -z "$f" ]] && continue
    size_before="$total_kb"
    /bin/rm -- "$f"
    total_kb="$(/usr/bin/du -sk "${RAW_DIR}" | /usr/bin/awk '{print $1}')"
    evicted=$(( evicted + 1 ))
    log "evicted ${f:t} (${size_before}KB → ${total_kb}KB, cap ${cap_kb}KB)"
    (( total_kb <= cap_kb )) && break
  done
fi

if (( evicted > 0 )); then
  log "summary: evicted ${evicted} archive(s) to fit ${SIZE_CAP_MB}MB cap"
fi
