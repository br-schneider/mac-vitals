# mac-vitals

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS](https://img.shields.io/badge/macOS-Tahoe%2026%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%E2%80%93M5-success)
![No sudo](https://img.shields.io/badge/no%20sudo-required-brightgreen)

A tiny, indefinite system metrics logger for macOS. **No sudo. No daemons. No kernel hooks.**

You'll know what was hogging your Mac three weeks ago when something felt slow, without paying for a monitoring suite or burning gigabytes of disk. One JSON line per minute, compressed daily, capped at a configurable disk budget.

## 60-second demo

```sh
git clone https://github.com/br-schneider/mac-vitals.git
cd mac-vitals && ./install.sh
# wait ~60 seconds...
vitals status
vitals top-cpu 1
vitals peaks 0.7
```

## What it captures, every minute

```json
{
  "_v": 1,
  "ts": "2026-05-04T19:35:20Z",
  "sys": {
    "cpu_usage_pct": 0.18,
    "ecpu_usage": [2175, 0.228], "pcpu_usage": [1784, 0.060], "gpu_usage": [468, 0.105],
    "cpu_power": 0.41, "gpu_power": 0.12, "ane_power": 0.0, "all_power": 0.62,
    "temp": {"cpu_temp_avg": 52.8, "gpu_temp_avg": 49.3},
    "memory": {"ram_total": 17179869184, "ram_usage": 14198751232,
               "swap_total": 4294967296,  "swap_usage": 3518824448}
  },
  "top_cpu": [
    {"pid": 4421, "cmd": "Chrome Helper (Renderer)", "cpu": 14.2, "mem_mb": 412,  "mem_trend": "+", "age_s": 6321,  "ppid_cmd": "Google Chrome"},
    {"pid": 612,  "cmd": "WindowServer",             "cpu":  6.8, "mem_mb": 298,  "mem_trend": "-", "age_s": 86400, "ppid_cmd": "launchd"}
  ],
  "top_mem": [
    {"pid": 1023, "cmd": "Slack Helper",             "mem_mb": 1421, "mem_trend": "", "age_s": 12044, "ppid_cmd": "Slack"}
  ]
}
```

`sys` comes from [macmon](https://github.com/vladkens/macmon) (sudo-free Apple Silicon power/util/temps via private IOKit). `top_cpu` is a real-time delta read (uses `top -l 2 -s 1` because `top -l 1`'s per-process CPU% is invalid). `top_mem` is a snapshot. `cmd` comes from `top`, with a best-effort `ps` basename cleanup for macOS app helpers so names like `Slack Helper (Renderer)` do not get truncated; full command-line arguments are never stored. `mem_mb` is parsed numeric (MB), `mem_trend` is top's `+`/`-` growing/shrinking indicator. `age_s` is seconds since the process started (`null` means the process exited between `top` and the enrichment `ps` call — the short-lived signal), and `ppid_cmd` is the parent process command basename — together they distinguish a transient build script from a long-running dev server when the `cmd` itself is just `node`. See `doc/design.md` for the privacy boundary.

## Storage

| Awake hours/day | Records/day | Pre-compress | Compressed | Year |
|---|---|---|---|---|
| 8  | 480  | ~1 MB | ~150 KB | ~50 MB  |
| 16 | 960  | ~2 MB | ~300 KB | ~110 MB |
| 24 | 1440 | ~3 MB | ~450 KB | ~160 MB |

A daily rotator compresses yesterday's file (`zstd -19` if present, `gzip -9` otherwise) and enforces a total cap (default **1 GB**, override with `MAC_VITALS_CAP_MB` in the rotate plist). Oldest archives dropped first; eviction count is shown in `vitals status` and logged to `logs/rotate.log`.

## Install

```sh
git clone https://github.com/br-schneider/mac-vitals.git
cd mac-vitals
./install.sh
```

The installer:
- Checks you're on macOS, has `jq`, has Homebrew (or `--no-macmon`).
- Refuses to run as root / under `sudo`; mac-vitals is strictly per-user.
- Detects whether you have an active GUI session (`bootstrap gui/<uid>` requires one).
- Installs `macmon` if missing (sudo-free).
- Notes whether `zstd` is available (recommended; falls back to `gzip` if not).
- Creates `~/Library/Application Support/MacVitals/{bin,lib,raw,logs}/` (mode 0700, owner-only).
- **Copies `bin/*`, `lib/extract-top.awk`, and `uninstall.sh` into the runtime dir.** The LaunchAgents reference those copies, so monitoring keeps working even if the source clone is later moved or deleted. `bin/sample.sh` looks up `lib/extract-top.awk` relative to its own directory, so the lib file has to travel with it.
- Writes `~/Library/LaunchAgents/com.mac-vitals.{sample,rotate}.plist` (mode 0600).
- Loads them via `launchctl bootstrap`.
- Drops a `vitals` symlink into `/opt/homebrew/bin` (or `/usr/local/bin`, or `~/.local/bin`). Refuses to clobber an existing `vitals` that isn't ours.

First sample lands within 60 seconds. Once installed, everything is one command:

```sh
vitals help
```

## Upgrade

```sh
cd /path/to/mac-vitals
git pull
./install.sh         # idempotent — bootouts then re-bootstraps; data preserved
```

## Using it

```sh
vitals status            # is it running? when was the last sample? how big is the data?
vitals doctor            # check for gaps, parse errors, schema drift
vitals tail              # follow today's log live
vitals fire              # ask launchd to fire one sample now (debugging)

vitals latest            # pretty-print the most recent sample (normalized units)
vitals hot               # incident summary — last 1h: peaks, top offenders, latest
vitals hot 6             # ... over the last 6 hours
vitals pressure          # memory-focused view — last 24h: residents + growers
vitals pressure 1        # ... over the last 1 hour

vitals today             # raw JSON of today's records
vitals peaks             # records where weighted CPU > 80%
vitals peaks 0.6         # > 60%
vitals top-cpu 7         # top processes by max CPU% over last 7 days
vitals gpu 24            # GPU power timeline last 24 hours
vitals raw | jq '...'    # full stream, your own filter

vitals repair 2026-05-03 # drop any torn lines (rare; broken → *.broken.ndjson)
```

## Uninstall

```sh
vitals uninstall            # removes LaunchAgents and the `vitals` symlink, keeps data
vitals uninstall --purge    # also deletes ~/Library/Application Support/MacVitals/
```

## Troubleshooting

**"no records yet" / first sample didn't land**
```sh
vitals fire
vitals tail        # ctrl-C after a record appears
cat "$HOME/Library/Application Support/MacVitals/logs/sample.err"
```

**`vitals doctor` flags missing fields**
- `sys` <5 keys → macmon failed; try `which macmon`, `macmon --version`, `brew reinstall macmon`.
- `top_cpu` <10 entries → top output format may have shifted in a macOS update; check sample.err.

**Install fails with "no GUI session"**
You're SSH'd in. Run `./install.sh` from Terminal in your Mac's desktop session — `launchctl bootstrap gui/<uid>` only works when an Aqua session exists.

**Open an issue:** include `vitals doctor` output and the tail of `sample.err`.

## What touches your system

These are the only paths created/modified by `./install.sh`:

- `~/Library/LaunchAgents/com.mac-vitals.{sample,rotate}.plist` (mode 0600)
- `~/Library/Application Support/MacVitals/` and everything under it (mode 0700)
  - `bin/{sample.sh,rotate.sh,query.sh,vitals}` — runtime copies
  - `uninstall.sh` — runtime copy
  - `.installed-from` — text file recording the source clone path
  - `raw/` — daily NDJSON files (mode 0600)
  - `logs/` — sampler / rotator stdout / stderr / eviction log (mode 0600)
- A `vitals` symlink in `/opt/homebrew/bin`, `/usr/local/bin`, or `~/.local/bin` (whichever is first writable on PATH). The installer refuses to overwrite a pre-existing `vitals` it doesn't own.
- If `macmon` is missing and you didn't pass `--no-macmon`, `brew install macmon` runs and touches the usual Homebrew paths: `$(brew --prefix)/{bin,Cellar}` and `~/Library/Caches/Homebrew`. (`zstd` is *not* auto-installed — it's used opportunistically if already present; otherwise rotation falls back to `gzip`.)

Nothing in `/etc`, `/Library`, `/usr` (outside `/usr/local/bin` if that's where the symlink lands), `/private`, or `/System`. **No sudoers entry. No system daemons. Nothing root-owned.**

## Why not Netdata, iStat, etc.

| | mac-vitals | Stats | iStat Menus | Netdata |
|---|---|---|---|---|
| History on disk | indefinite, capped | none | days–weeks | tiered, configurable |
| Per-process attribution | top 15 by CPU + 10 by mem each minute | no | partial | yes (apps.plugin) |
| Storage budget | configurable cap | n/a | opaque | tiered |
| Continuous CPU cost | ~1.5s of light work per minute | similar | similar | continuous daemon |
| Sudo / daemon | no | no | no | yes (agent) |
| Free | yes (MIT) | yes | no | yes (open source) |

Netdata is the more powerful tool if you want pretty charts. mac-vitals is for "I just want a log I can grep months later."

## Issues, security, contributing

- **Bugs / feature requests:** open an issue at `https://github.com/br-schneider/mac-vitals/issues`. Include `vitals doctor` output and your macOS / chip / commit. No template required.
- **Security issues:** use GitHub's private vulnerability reporting or email — see [SECURITY.md](SECURITY.md). Don't open a public issue for those.
- **PRs:** see [CONTRIBUTING.md](CONTRIBUTING.md) for the local lint + smoke-check pre-flight.
- **Code of conduct:** [Contributor Covenant 2.1](CODE_OF_CONDUCT.md).
- **Changelog:** [CHANGELOG.md](CHANGELOG.md).

## License

MIT — see [LICENSE](LICENSE).
