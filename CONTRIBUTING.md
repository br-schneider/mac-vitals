# Contributing to mac-vitals

Thanks for taking a look. This is a small, opinionated tool — PRs and issues are welcome, with a few notes to set expectations.

## Issues

Open an issue for: bugs, regressions on a new macOS release, schema changes that broke your queries, or a feature that genuinely fits the "minute-resolution log you can grep months later" goal.

Helpful issue contents:
- macOS version (`sw_vers`), chip (Apple Silicon model), mac-vitals commit.
- Output of `vitals doctor`.
- The tail of `~/Library/Application Support/MacVitals/logs/sample.err` (and `rotate.err`/`rotate.log` if relevant).

## Pull requests

Run these locally before opening a PR. CI runs the same checks.

```sh
# Syntax check every shell script
zsh -n bin/sample.sh bin/rotate.sh bin/query.sh bin/vitals install.sh uninstall.sh

# Validate plists
plutil -lint launchd/*.plist

# Behavioral tests (catch bugs that linting can't — XML escaping, mid-file
# invalid line recovery, argument validation)
./tests/run-all.sh
```

`zsh -n` is the canonical syntax check. We don't run `shellcheck` in CI: it can't parse zsh glob qualifiers (`*.ndjson(N.Om)`) or zsh parameter flags (`${(@on)files}`), so its output is dominated by parse errors unrelated to actual bugs.

If you change one of these areas, add or update the corresponding test in `tests/`:

- Plist generation, paths, or escaping → `tests/test-plist-escape.sh`
- The NDJSON read filter (`read_log` / `read_log_safe`) → `tests/test-invalid-line-recovery.sh`
- Argument parsing in `bin/query.sh` → `tests/test-arg-validation.sh`

End-to-end smoke check:

```sh
./uninstall.sh         # in case something is currently installed
./install.sh
sleep 75
vitals status          # both agents should be loaded; records >= 1
vitals doctor          # should report no issues
vitals fire            # writes a sample on demand
vitals today | jq 'length'      # at least 1 (today already prints an array)
./uninstall.sh
```

## Style

- Shell: zsh, `set -euo pipefail`, BSD utilities by absolute path. Respect the existing structure.
- Comments: explain *why* when it's non-obvious (a hidden constraint, a workaround), don't restate *what* the code does.
- New runtime fields (e.g., a new sampler) should bump `_v` in `bin/sample.sh` and add an entry to `doc/design.md`.
- Don't introduce new external runtime dependencies without discussion. The current set is `zsh`, `jq`, `top`, `awk`, `gzip` (system), and `macmon` + `zstd` (Homebrew, optional).

## Scope

mac-vitals stays small on purpose. If a feature pushes us toward becoming a full observability stack (web UI, alerting, multi-host, dashboards), it probably belongs in a different tool — Netdata is excellent for that. We are a `jq`-grep-able log.

By contributing, you agree your changes are licensed under the [MIT License](LICENSE).
