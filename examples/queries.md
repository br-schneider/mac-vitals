# Query recipes

Reach for these when something feels slow and you want to know what was actually happening.

The data lives at `~/Library/Application Support/MacVitals/raw/`. Today's file is plain NDJSON (`YYYY-MM-DD.ndjson`); older files are compressed (`*.ndjson.zst` if zstd is installed, `*.ndjson.gz` otherwise — the `vitals` CLI reads both transparently).

## Read this first

- **Record timestamps (`ts`)** are ISO 8601 in **UTC**: `"2026-05-04T19:35:20Z"`.
- **Filenames** (`YYYY-MM-DD.ndjson`) are **local time** to match the rotate schedule.
- **Schema version** is `_v` at the top of each record. Recipes below filter `select(._v >= 1)` so they remain valid as the schema grows. Records with no `_v` predate this versioning and are skipped by those recipes.
- For "what happened at 2 PM yesterday in my time," convert: PST is UTC-8, so 2 PM PST = `T22:00:00Z`. The `jq` recipes below assume you've made that mental adjustment.

## Quick checks via `vitals`

```sh
vitals status               # one-shot health check
vitals doctor               # gap detection, parse-error sniff
vitals today                # all of today's records
vitals peaks                # weighted system CPU > 80%
vitals peaks 0.6            # > 60%
vitals top-cpu 7            # top processes by max CPU over last 7 days
vitals gpu 24               # GPU power last 24 hours
vitals raw | jq -c '...'    # full stream for ad-hoc jq pipelines
vitals tail                 # follow today's log live
vitals repair YYYY-MM-DD    # drop any torn lines from a day
```

## Direct `jq` recipes

`vitals raw` streams every record across all logs, oldest first, transparently decompressing.

### What was using my CPU at a specific UTC hour?

```sh
# 2 PM UTC yesterday (≈ 7 AM PDT / 10 AM EDT)
vitals raw | jq -c '
  select(.ts | startswith("2026-05-03T14"))
  | {ts, cpu_pct: .sys.cpu_usage_pct, top: (.top_cpu[0:5] | map({cmd, cpu, mem_mb}))}'
```

### What was using my GPU last week?

```sh
vitals raw | jq -s '
  [.[] | select(.sys.gpu_power > 1.0)]    # > 1 watt
  | sort_by(-.sys.gpu_power)
  | .[0:20] | map({ts, gpu_w: .sys.gpu_power, gpu_pct: .sys.gpu_usage[1]})'
```

### Memory hogs ranked by peak resident size

```sh
# `select(._v >= 1)` skips pre-schema-versioning records that don't have mem_mb.
vitals raw | jq -s '
  [.[] | select(._v >= 1) | .top_mem[]? | select(.mem_mb != null)]
  | group_by(.cmd)
  | map({cmd: .[0].cmd, peak_mb: (map(.mem_mb) | max), samples: length})
  | sort_by(-.peak_mb) | .[0:20]'
```

### Memory hogs that were also actively growing

```sh
# Surfaces processes whose mem_trend was "+" most often.
vitals raw | jq -s '
  [.[] | select(._v >= 1) | .top_mem[]? | select(.mem_trend == "+")]
  | group_by(.cmd)
  | map({cmd: .[0].cmd, growths: length, peak_mb: (map(.mem_mb) | max)})
  | sort_by(-.growths) | .[0:15]'
```

### When was the machine actually busy?

```sh
vitals raw | jq -c '
  select((.sys.cpu_usage_pct // 0) > 0.5
      or (.sys.gpu_usage[1] // 0) > 0.5)
  | {ts, cpu_pct: .sys.cpu_usage_pct, gpu_pct: .sys.gpu_usage[1],
     hottest_proc: .top_cpu[0]}'
```

### Total power-on minutes today

```sh
today=$(date +%Y-%m-%d)
wc -l < "$HOME/Library/Application Support/MacVitals/raw/${today}.ndjson"
# each line == 1 awake minute
```

### Hour-of-day CPU heatmap (UTC, across all data)

```sh
# Output: HH<TAB>mean cpu_pct, 00..23 UTC.
vitals raw | jq -r '
  [(.ts[11:13] | tonumber), (.sys.cpu_usage_pct // 0)] | @tsv' \
  | awk '{sum[$1]+=$2; n[$1]++} END {for (h=0;h<24;h++) printf "%02d UTC  %.3f\n", h, (n[h]?sum[h]/n[h]:0)}'
```

### Did I thermal-throttle?

```sh
vitals raw | jq -c '
  select((.sys.temp.cpu_temp_avg // 0) > 85)
  | {ts, cpu_c: .sys.temp.cpu_temp_avg, gpu_c: .sys.temp.gpu_temp_avg, top: .top_cpu[0]}'
```

### Apple Neural Engine usage (anyone running a model?)

```sh
vitals raw | jq -c 'select((.sys.ane_power // 0) > 0.1) | {ts, ane_w: .sys.ane_power, top: .top_cpu[0]}'
```

### GPU frequency over time

```sh
vitals raw | jq -c '{ts, gpu_mhz: .sys.gpu_usage[0], gpu_pct: .sys.gpu_usage[1]}' | tail -50
```
