# mac-vitals: convert a BSD `ps -o etime=` string into integer seconds.
#
# This is a function-only library — no top-level patterns — so it can be
# loaded with `awk -f etime-to-seconds.awk -f <caller.awk>` without firing
# on every input line in the caller.
#
# Accepted formats (per ps(1) on macOS):
#   MM:SS              — under one hour     ("00:42"        → 42)
#   HH:MM:SS           — under one day      ("04:23:32"     → 15812)
#   D-HH:MM:SS         — one day or more    ("16-04:23:32"  → 1397012)
#
# Returns the empty string for input that doesn't match one of those shapes,
# so callers can distinguish "couldn't parse" from "0 seconds". (A process
# that started this same second legitimately returns 0.)

# NOTE: awk has no real local-variable syntax — the convention is to declare
# locals as "extra" args after a visible gap in the signature. ANY variable
# touched inside that isn't in that list (including loop counters!) is a
# global by default and will clobber the caller's state. `i` belongs in the
# local list for that reason.
function etime_to_seconds(s,    d, parts, n, i) {
  d = 0
  # Strip the optional "D-" prefix first; what's left must be HH:MM:SS or MM:SS.
  if (index(s, "-") > 0) {
    if (split(s, parts, "-") != 2) return ""
    if (parts[1] !~ /^[0-9]+$/)    return ""
    d = parts[1] + 0
    s = parts[2]
  }
  n = split(s, parts, ":")
  # Every remaining piece must be a non-negative integer; otherwise reject.
  for (i = 1; i <= n; i++) {
    if (parts[i] !~ /^[0-9]+$/) return ""
  }
  if (n == 2) return d * 86400 +                   parts[1] * 60 + parts[2] + 0
  if (n == 3) return d * 86400 + parts[1] * 3600 + parts[2] * 60 + parts[3] + 0
  return ""
}
