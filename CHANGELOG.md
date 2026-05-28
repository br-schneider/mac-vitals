# Changelog

All notable changes to mac-vitals are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows [Semantic Versioning](https://semver.org/) (loosely — schema bumps go through `_v` in record format, not version numbers).

## [Unreleased]

### Added — per-process observability
- Every `top_cpu[]` and `top_mem[]` row now carries `age_s` (seconds since the process started, from `ps -o etime=`) and `ppid_cmd` (parent process command basename, with the same `.app/Contents/MacOS/` cleanup applied as for the process's own cmd). Distinguishes a transient build script (`node, age_s: 4, ppid_cmd: "npm"`) from a long-running dev server (`node, age_s: 64822, ppid_cmd: "Zed"`) when the cmd itself is just `node`. `age_s: null` is the explicit "process exited between top and ps" signal (short-lived); `0` remains the legitimate value for a process started this same second. Argv is still never stored — see `doc/design.md` "Process names and privacy" for the boundary.
- `bin/sample.sh` enrichment batched into two `ps` calls per sample, down from one per top PID. `display_name_for_pid` is gone — replaced by `enrich_with_ps_data`.
- `lib/etime-to-seconds.awk` — function-only library that parses BSD `[D-][HH:]MM:SS` strings into integer seconds (empty string for unparseable, never `0`).
- `lib/enrich-process-info.awk` — merges the two ps outputs into the per-process TSV before it becomes JSON. Newlines in ps output are packed to ASCII `0x1F` before passing to awk's `-v` because BSD awk's `-v` rejects literal newlines.
- `tests/test-etime-to-seconds.sh` and `tests/test-enrich-process-info.sh` cover the new parsers, including the short-lived case (PID missing from ps), the .app helper case (paths with spaces), and the login-shell case (argv[0] prefixed with `-`).
- `vitals latest` now appends `<age>  via <parent>` to each top_cpu/top_mem row, or `short-lived` when age is unknown.
- `install.sh` copies the two new awk libs into the runtime; `tests/test-runtime-layout.sh` catches future omissions automatically by scraping `${REPO_ROOT}/` references out of sample.sh.

### Added
- Initial public release. Minute-resolution metrics logger driven by launchd:
  - `bin/sample.sh` — captures system metrics via [macmon](https://github.com/vladkens/macmon) (sudo-free Apple Silicon CPU/GPU/ANE) and per-process metrics via `top` (top 15 by CPU using `top -l 2 -s 1`, top 10 by memory using `top -l 1`). Writes one NDJSON record per minute with schema `_v: 1`.
  - `bin/rotate.sh` — daily compression (`zstd -19` if available, `gzip -9` fallback) and oldest-first eviction against a configurable `MAC_VITALS_CAP_MB` cap (default 1 GB).
  - `bin/query.sh` — convenience queries: `today`, `peaks`, `top-cpu`, `gpu`, `raw`. Reads `.ndjson`, `.ndjson.gz`, and `.ndjson.zst` transparently.
  - `bin/vitals` — single CLI dispatcher: `vitals latest`, `vitals hot`, `vitals pressure`, `vitals status`, `vitals doctor`, `vitals tail`, `vitals fire`, `vitals repair`, plus the queries above and lifecycle (`install`/`uninstall`).
- Two LaunchAgents, both `ProcessType=Background` with `ExitTimeOut`, `AbandonProcessGroup=false`, `LC_ALL=C`. No Nice / LowPriorityIO (redundant per `launchd.plist(5)`).
- Stable runtime layout — install copies `bin/*` and `uninstall.sh` to `~/Library/Application Support/MacVitals/`, so monitoring continues even if the source clone is later moved or deleted.
- File-permission discipline — `umask 077`, all data dirs `0700`, log files `0600`.
- Root/sudo guardrails — install/uninstall refuse to run as root, and purge validates the exact runtime path before deleting data.
- Smart symlink installer: identifies "ours" by a marker line in the dispatcher script, refuses to clobber unrelated tools at the same path.
- Plist generation via pure zsh string substitution (no `sed`) with XML escaping of `&`, `<`, `>`, `"`, `'` before insertion. Safe against pathological characters in `${HOME}` or repo path; `plutil -lint` is run on every generated plist as a self-check.
- Self-observability: `vitals doctor` reports gaps >90 s in today's timeline, schema-version drift, `sys`/`top_cpu` parse degradation, and a non-empty `sample.err`. `vitals repair YYYY-MM-DD` rewrites a day's file dropping invalid lines into `<day>.broken.ndjson`.
- Schema versioning: every record carries `_v: 1`; query recipes guard with `select(._v >= 1)`.
- Process-name cleanup: app-bundle helpers are best-effort enriched from executable basenames via `ps`, while full command-line arguments are intentionally not stored.

### Documentation
- README, `doc/design.md`, `examples/queries.md`.
- OSS scaffolding: `LICENSE` (MIT), `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md` (Contributor Covenant 2.1), `SECURITY.md`, `CHANGELOG.md`.

### Tests
- Behavioral test fixtures in `tests/` (run via `tests/run-all.sh`):
  - `test-plist-escape.sh` — generated plists stay valid XML when `${HOME}` / runtime paths contain `&`, `<`, `>`, `"`, `'`.
  - `test-invalid-line-recovery.sh` — read filter recovers all valid records past mid-file invalid lines.
  - `test-arg-validation.sh` — `query.sh` rejects fractional / non-numeric `DAYS` / `HOURS`, accepts decimal `PCT`.
  - `test-query-rollups.sh` — process rollups distinguish distinct samples from repeated same-command process entries.
  - `test-derived-views.sh` — `latest`, `hot`, and `pressure` render expected peak/resident/growth summaries and validate edge cases.
- CI runs the test fixtures alongside `zsh -n` and `plutil -lint`.

[Unreleased]: https://github.com/br-schneider/mac-vitals/commits/main
