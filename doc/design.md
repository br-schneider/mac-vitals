# Design notes

Short rationale for the choices that aren't self-evident from the code.

## Why not `powermetrics`?

`powermetrics` requires root, and the only way to run it from a periodic LaunchAgent without prompting is a passwordless `sudoers` entry. That's a security tradeoff that doesn't pay back, because [`macmon`](https://github.com/vladkens/macmon) reads the same Apple Silicon power/temp data via private IOKit interfaces with no privileges. We gain nothing by using `powermetrics` and lose by needing root.

The one thing `powermetrics` gives that macmon doesn't is per-process GPU attribution (the `tasks` sampler with `--show-process-gpu`). For the heuristic "what made my machine slow," we don't need that — `top` gives us per-process CPU/RAM, which is the dominant signal.

## Why not just `top -l 1`?

The macOS `top` man page is explicit: per-process %CPU is computed as a delta between samples, so the *first* sample of any invocation has invalid CPU%. Running `top -l 2 -s 1` and parsing the second sample is the only way to get accurate per-process CPU% from a one-shot invocation. (For per-process memory, `-l 1` is fine — RSS is a snapshot, not a delta.)

We could persist a long-running `top` and read its output stream, but that conflicts with the launchd-driven, "run for ~1 second every minute" model that gives us near-zero overhead. The 1s blocking cost of `-l 2 -s 1` is the right tradeoff.

## Why not `ps`?

`ps` reports `%CPU` as the *lifetime average* of a process. A browser open for two days at "8% CPU" might have just spiked to 100% — you can't tell. Useless for spotting incidents.

## Why NDJSON, not a SQLite table?

- One process appends one line per minute; no concurrency to design around.
- `zstd -19` (or `gzip -9` fallback) gives ~5–8× compression on these records, no schema migrations needed.
- Forensics cost is `vitals raw | jq` / `zgrep` — every Mac has both, and `vitals` wraps the rest.
- A year of data is ~150 MB. There's no scale problem to solve.

If queries get slow, the answer is to add a parallel rolled-up format (hourly summaries) — not a database. SQLite, Parquet, etc. trade off ergonomics (no `jq`, no `zgrep`) for capabilities we don't need at this scale.

## Atomicity of appends — what's actually guaranteed

`getconf PIPE_BUF /` on macOS returns **512** bytes. A typical mac-vitals record is ~2 KB, so it exceeds the per-write atomicity bound. POSIX `O_APPEND` only guarantees *offset advancement* is atomic; the actual byte writes can be split. So in principle a torn line could land if a writer is interrupted mid-`write(2)`.

In practice the risk is small:

- **Only one writer.** launchd never runs two instances of the same Label concurrently. There's no producer-side race.
- **One `printf '%s\n'` call** = one `write(2)` syscall in zsh/coreutils. Splitting only happens on signal / kernel pre-emption mid-call, which is rare for a 2 KB write.
- **Defense in depth on the read side.** `bin/query.sh` filters every record through `jq -c 'select(type == "object")'` so even if a torn line ever lands, it's silently dropped at query time. `vitals doctor` reports parse anomalies, and `vitals repair YYYY-MM-DD` rewrites a day's file dropping any non-object line into `<day>.broken.ndjson` for inspection.

Earlier drafts of this doc claimed "PIPE_BUF is 4096 on macOS" — that was wrong. Single-writer + line-buffered + read-side filter is the real story, not kernel atomicity.

## Why launchd `StartInterval`, not `StartCalendarInterval`?

We don't care if samples land at exactly `:00` of each minute. `StartInterval` is simpler (one integer) and won't accumulate clock-drift error. Importantly, neither will wake the system from sleep — launchd only fires on next wake, missed intervals coalesce.

## Why `ProcessType=Background` and no `Nice`/`LowPriorityIO`?

`launchd.plist(5)` recommends `ProcessType` over `Nice`/`HardResourceLimits`/`SoftResourceLimits`. `Background` applies the kernel's `DARWIN_BG` class, which already covers low-priority CPU and I/O scheduling in one knob. Setting `Nice` *and* `LowPriorityIO` alongside it is redundant and (per Apple) discouraged.

## Why `ExitTimeOut` and `AbandonProcessGroup=false`?

The script's normal wall time is ~1.5 seconds. If `top` or `macmon` ever hangs, we'd accumulate orphans of the script's children. `ExitTimeOut=30` (sample) and `300` (rotate) tell launchd to `SIGTERM`/`SIGKILL` a stuck job. `AbandonProcessGroup=false` brings the entire process group down with the parent.

## Why no `KeepAlive`?

`KeepAlive` is for long-running processes. Our scripts run for ~1 second and exit. Adding `KeepAlive=true` would cause launchd to immediately respawn (subject to the 10s anti-thrash throttle), defeating the once-per-minute cadence.

## Why split sample and rotate into two LaunchAgents?

- Different cadences (every minute vs. once daily).
- Rotation has different failure semantics: we'd rather skip a rotation than spam errors every minute.
- Smaller scripts each, easier to reason about.

## Storage cap behavior

The default 1 GB cap is the safety net, not the design point. The actual yearly footprint (~150 MB at 16 awake hours/day) leaves ~6 years of headroom. If you want truly indefinite retention, raise `MAC_VITALS_CAP_MB`; if you want to be tighter, lower it. Eviction is oldest-first by mtime of `.ndjson.gz` / `.ndjson.zst` files; the current day's `.ndjson` is never touched. Every eviction is logged to `~/Library/Application Support/MacVitals/logs/rotate.log` and surfaced as a count in `vitals status`.

## Schema versioning

Every record carries `_v: 1`. The schema can evolve (new macmon fields, additional samplers) without breaking old files. `vitals doctor` flags records missing `_v`. Bumping the version is the gate for any change that's not strictly additive.

## Compression: zstd over gzip

`zstd -19` typically beats `gzip -9` by 15–30% on repetitive JSON and decompresses 3–5× faster. macOS doesn't ship zstd in `/usr/bin`, but Homebrew users have it; `rotate.sh` auto-picks zstd when available and falls back to gzip silently. `query.sh` reads both `.ndjson.gz` and `.ndjson.zst` transparently.

## Per-process memory measurement methodology

`top -stats pid,command,cpu,mem` produces a memory column like `1801M+` or `5712K-`. We parse it into:

- `mem_mb` (number, MB-normalized — `K` divided by 1024, `G` multiplied by 1024, etc.)
- `mem_trend` (`"+"`, `"-"`, or `""` — top's "growing/shrinking since prior sample" indicator)

This makes numeric filtering and threshold comparisons trivial in jq, instead of forcing every query to parse a string suffix.

## Process names and privacy

macOS `top` can truncate the COMMAND column (`Slack Helper (Re`, `Google Chrome He`, etc.). For app-bundle helpers, `sample.sh` does a best-effort cleanup by asking `ps -p <pid> -o command=` for the executable path and storing only the executable basename, such as `Slack Helper (Renderer)`. It deliberately does **not** store the full argv string, because browser helpers and developer tools often include URLs, file paths, project names, or other sensitive context in command-line arguments. If `ps` fails or the process exits between `top` and `ps`, the original `top` command is kept.

### Per-process observability (age + parent)

Every `top_cpu[]` and `top_mem[]` row carries two additional identity fields, both populated from one batched `ps` lookup (`pid=,ppid=,etime=,command=`) per top sample:

- `age_s` — integer seconds since the process started, parsed from `ps -o etime=`. `null` means top saw the process but it had exited by the time the enrichment ps call ran (a positive "short-lived" signal — distinct from `0`, which is the legitimate value for a process started this same second).
- `ppid_cmd` — parent process command basename, with the same `.app/Contents/MacOS/` cleanup applied as for the process's own cmd. `""` when the parent's ps lookup failed (parent reaped between calls).

These two fields exist to answer the question "what is this `node`?" without crossing the argv boundary. Together they distinguish:

- a freshly-spawned transient (`node, age_s: 4, ppid_cmd: "npm"`) from a long-running dev server (`node, age_s: 64822, ppid_cmd: "Zed"`)
- a TypeScript language server (`node ← Zed`) from a Next.js dev server (`node ← zsh` or `node ← npm`) from a worker (`node ← node`)
- a Slack renderer (`Slack Helper ← Slack`) from a system helper (`Slack Helper ← launchd`)

What we deliberately still do **not** capture:

- `argv[1..n]` — full command-line tokens after the executable. This is where URLs, file paths, secrets-in-flags, and project names live.
- `cwd` (process working directory basename) — would identify which project a `node` belongs to, but would also record a per-minute history of what the user is working on. Out of scope at this privacy tier.

A single batched `ps -p PID1,…,PIDN -o pid=,ppid=,etime=,command=` covers all top PIDs at once, and a second batched call covers unique parent PIDs. Total ps invocations per sample: 2, independent of N. The previous per-PID lookup in `display_name_for_pid` is gone — `enrich_with_ps_data` replaces it.

The two fields are strictly additive on the schema (no `_v` bump). Pre-existing records simply lack them; consumers that read these fields treat missing values the same as `null`/`""`.

## Self-observability

`vitals doctor` checks: both LaunchAgents loaded, `sample.err` size and last-write age, schema version on the most recent record, `sys` block has at least 5 keys (catches macmon failures), `top_cpu` has at least 10 entries (catches `top` parse degradation), and gaps >90s in today's timeline (sleep periods are usually longer than this; a 91s gap is more interesting than a 6-hour one).
