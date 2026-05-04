# Security policy

## Reporting a vulnerability

If you find a security issue in mac-vitals — anything that could let one user read or modify another user's data, escalate privilege, leak credentials, or run arbitrary code — please report it privately first. **Do not open a public GitHub issue.**

Use **GitHub's private vulnerability reporting** ("Report a vulnerability" button on the [Security tab](../../security)), or email the maintainer directly. We aim to respond within 72 hours.

Include:
- A description of the issue.
- The macOS version, chip (Apple Silicon model), and mac-vitals commit you reproduced it on.
- Steps to reproduce. A minimal repro is much more valuable than a long write-up.

We'll acknowledge receipt, propose a fix or mitigation, and credit you in the release notes if you'd like.

## Scope and threat model

mac-vitals is a **single-user, local-only** tool. Its threat model is:

- **In scope.** Bugs that let unauthorized processes/users access another user's mac-vitals data, the installer clobbering unrelated files outside `${HOME}/Library/`, command injection in the sampler/rotator, or symlink-based privilege escalation through paths an attacker controls.
- **Out of scope.** macmon, jq, zstd, gzip, or other upstream tools we depend on — please report those to their respective projects. The contents of `~/Library/Application Support/MacVitals/` (process names, memory snapshots, GPU temps) are explicitly user-owned and protected by file permissions only; mac-vitals does not encrypt them.

## What mac-vitals does NOT do

- It never asks for `sudo`. If you see it asking for an admin password, that's a bug — report it.
- It refuses to install or uninstall when run as root; use it from your normal user account.
- It does not contact any network service (no telemetry, no auto-updates, no bug reporting).
- It does not modify anything outside `${HOME}/Library/{Application Support,LaunchAgents}/` and the user-writable bin directory it picks for the `vitals` symlink (`/opt/homebrew/bin`, `/usr/local/bin`, or `~/.local/bin`).
