# mac-vitals: merge `ps` data into the per-process TSV from extract-top.awk.
#
# Inputs
#   -v pidinfo  one line per top PID:
#               "  PID PPID ETIME COMMAND..."   (from `ps -p PIDS -o pid=,ppid=,etime=,command=`)
#   -v ppinfo   one line per parent PID:
#               "  PPID COMMAND..."             (from `ps -p PPIDS -o pid=,command=`)
#               Records in pidinfo/ppinfo are separated by ASCII 0x1F (US,
#               Unit Separator), NOT newline. BSD awk's -v rejects literal
#               newlines in values, so the caller packs newlines into 0x1F
#               before invoking us. 0x1F never appears in ps output.
#   stdin       5-col TSV from extract-top.awk: PID  cmd  cpu  mem_mb  mem_trend
#
# Output
#   7-col TSV:                                  PID  cmd  cpu  mem_mb  mem_trend  age_s  ppid_cmd
#   - `cmd` is normalised: .app bundle helpers get the app name (e.g.
#     `Slack Helper` instead of top's truncated `Slack Helper (Re`).
#     If the ps command doesn't look like a bundle, falls back to top's cmd.
#   - `age_s` is integer seconds since the process started, or "" if the
#     process exited between top and ps (a positive signal — caller can
#     render that as "short-lived"). Never 0 for that case; 0 is the legit
#     value for a process started this same second.
#   - `ppid_cmd` is the parent's command basename, with the same bundle
#     cleanup applied. Empty if the parent's ps lookup failed.
#
# Requires lib/etime-to-seconds.awk loaded first:
#   awk -f lib/etime-to-seconds.awk -f lib/enrich-process-info.awk ...

# ─── helpers ───────────────────────────────────────────────────────────────

# basename(path): last "/"-delimited component of an absolute path.
# Used as the fallback when clean_cmd can't pull a bundle name.
function basename(path,    parts, n) {
  n = split(path, parts, "/")
  if (n < 1) return path
  return parts[n]
}

# first_token(cmdline): the first whitespace-separated token of a command
# line — i.e. argv[0], the executable path. We only ever look at argv[0];
# we never read argv[1..n] (privacy boundary documented in doc/design.md).
function first_token(cmdline,    parts) {
  if (cmdline == "") return ""
  split(cmdline, parts, /[[:space:]]+/)
  return parts[1]
}

# clean_cmd(cmdline, fallback): normalise an executable path into a display
# name. For an .app bundle helper at /…/Foo.app/Contents/MacOS/<exe> we
# return "Foo" — preserving spaces in the bundle name (e.g. "Slack Helper").
# For non-bundle paths we return basename(argv[0]). `fallback` is used when
# cmdline is empty (ps lookup failed) or yields nothing useful.
#
# Note: we search for /Contents/MacOS/ in the FULL cmdline first, not in
# first_token(cmdline). Bundle helper executables routinely have spaces in
# their paths (".../Slack Helper.app/Contents/MacOS/Slack Helper"), and ps
# doesn't escape argv separators — so first_token would truncate the path
# mid-name and miss the bundle. Only after ruling out the bundle case do we
# fall back to first_token for normal interpreter/system paths.
function clean_cmd(cmdline, fallback,    exe, idx, bundle, name) {
  if (cmdline == "") return fallback

  # Strip the login-shell prefix. Unix convention: argv[0] is "-<shell>"
  # (or "-/bin/<shell>") for a login shell. Without this, ppid_cmd renders
  # as "-/bin/zsh" instead of "zsh". Real executables don't conventionally
  # start with "-", so this is safe for non-shell paths too.
  if (substr(cmdline, 1, 1) == "-") cmdline = substr(cmdline, 2)
  if (cmdline == "") return fallback

  # Bundle case: anchor on /Contents/MacOS/, take everything before it as
  # the bundle path, strip trailing ".app".
  idx = index(cmdline, "/Contents/MacOS/")
  if (idx > 0) {
    bundle = substr(cmdline, 1, idx - 1)
    name   = basename(bundle)
    if (length(name) > 4 && substr(name, length(name) - 3) == ".app") {
      name = substr(name, 1, length(name) - 4)
    }
    if (name != "") return name
  }

  # Non-bundle path: first_token is good enough — interpreter/system paths
  # don't conventionally contain spaces in argv[0]. A bracketed name like
  # "[kernel_task]" passes through unchanged.
  exe = first_token(cmdline)
  if (substr(exe, 1, 1) == "/") {
    name = basename(exe)
    if (name != "") return name
  }
  return (exe != "") ? exe : fallback
}

# parse_ps_line(line, want_etime): split a `ps` output line into the
# associative arrays this script maintains. `want_etime=1` for pidinfo
# (4 columns: PID PPID ETIME COMMAND); 0 for ppinfo (2 columns: PID COMMAND).
# Stores into pid_to_ppid / pid_to_age / pid_to_cmd or ppid_to_cmd, by side
# effect on the BEGIN-block's globals.

# ─── BEGIN: parse the two -v strings into lookup tables ────────────────────

BEGIN {
  # pidinfo: one line per top PID. Leading whitespace from ps's right-align.
  n = split(pidinfo, lines, "\037")
  for (i = 1; i <= n; i++) {
    line = lines[i]
    sub(/^[[:space:]]+/, "", line)
    if (line == "") continue
    nf = split(line, fields, /[[:space:]]+/)
    if (nf < 4) continue
    # fields[1]=PID, [2]=PPID, [3]=ETIME, [4..nf] = COMMAND (may contain spaces).
    if (fields[1] !~ /^[0-9]+$/) continue
    if (fields[2] !~ /^[0-9]+$/) continue
    cmd = fields[4]
    for (j = 5; j <= nf; j++) cmd = cmd " " fields[j]
    pid = fields[1]
    pid_to_ppid[pid] = fields[2]
    pid_to_age[pid]  = etime_to_seconds(fields[3])
    pid_to_cmd[pid]  = cmd
  }

  # ppinfo: one line per parent PID.
  n = split(ppinfo, lines, "\037")
  for (i = 1; i <= n; i++) {
    line = lines[i]
    sub(/^[[:space:]]+/, "", line)
    if (line == "") continue
    nf = split(line, fields, /[[:space:]]+/)
    if (nf < 2) continue
    if (fields[1] !~ /^[0-9]+$/) continue
    cmd = fields[2]
    for (j = 3; j <= nf; j++) cmd = cmd " " fields[j]
    ppid_to_cmd[fields[1]] = cmd
  }
}

# ─── per-input-row: enrich the TSV ─────────────────────────────────────────

# Pass through any header / blank lines without enrichment (defensive — the
# upstream pipeline only emits data rows, but if that changes we don't
# silently swallow them).
NF == 0 { next }

{
  # Input TSV is tab-delimited; reparse with FS="\t" per record because
  # the BEGIN block changed FS for the -v string parsing above.
  n = split($0, in_f, "\t")
  if (n < 5) { print $0; next }
  pid       = in_f[1]
  cmd_top   = in_f[2]
  cpu       = in_f[3]
  mem       = in_f[4]
  trend     = in_f[5]

  ps_cmd  = (pid in pid_to_cmd)  ? pid_to_cmd[pid]  : ""
  age_s   = (pid in pid_to_age)  ? pid_to_age[pid]  : ""
  ppid    = (pid in pid_to_ppid) ? pid_to_ppid[pid] : ""

  cmd_clean = clean_cmd(ps_cmd, cmd_top)

  ppid_cmd_clean = ""
  if (ppid != "" && (ppid in ppid_to_cmd)) {
    ppid_cmd_clean = clean_cmd(ppid_to_cmd[ppid], "")
  }

  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", \
    pid, cmd_clean, cpu, mem, trend, age_s, ppid_cmd_clean
}
