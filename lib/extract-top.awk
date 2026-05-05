# mac-vitals: parse one sample of macOS top(1) output produced with
# `-stats pid,command,cpu,mem` and emit one TSV row per process:
#   pid<TAB>cmd<TAB>cpu<TAB>mem_mb<TAB>mem_trend
#
# Variables (set with -v):
#   marker   1 or 2 — which sample to read. `top -l 2 -s 1` prints two
#            "PID ... " header lines; only the second sample has valid CPU%.
#            For `top -l 1 -o mem` we read sample 1 (CPU% is invalid here and
#            is dropped downstream when building top_mem).
#   cap_cpu  "1" → drop rows whose CPU value is < 0 or > cpu_max. macOS top
#            occasionally emits multi-million-percent garbage (observed
#            cfprefsd at 226063642%) that poisons max-CPU rollups.
#            "0" → keep every parseable row (used for the memory pass, where
#            the CPU column is meaningless and shouldn't gate which
#            high-memory processes we surface).
#   cpu_max  ceiling for cap_cpu mode. 6400 = 64 cores × 100% — well above
#            any current Mac, conservative against future growth.
#
# COMMAND may contain spaces ("Google Chrome Helper (GPU)") so CPU/MEM are
# read as the last two whitespace-delimited fields and command is reconstructed
# from everything between PID and CPU. MEM is "<num><unit>[+|-]" where unit ∈
# {B,K,M,G,T}; we parse it into (mem_mb: number, mem_trend: "+"|"-"|"").

BEGIN { p = 0 }
/^PID/ { p++; next }
p == marker && $1 ~ /^[0-9]+$/ {
  pid = $1
  cpu = $(NF-1); sub(/%$/, "", cpu)
  if (cap_cpu == "1" && (cpu+0 < 0 || cpu+0 > cpu_max)) next
  mem_str = $NF
  cmd = $2
  for (i = 3; i <= NF - 2; i++) cmd = cmd " " $i

  trend = ""
  mlen = length(mem_str)
  last = (mlen > 0) ? substr(mem_str, mlen, 1) : ""
  if (last == "+" || last == "-") { trend = last; mem_str = substr(mem_str, 1, mlen-1); mlen-- }
  unit = (mlen > 0) ? substr(mem_str, mlen, 1) : ""
  num  = (mlen > 1) ? substr(mem_str, 1, mlen-1) + 0 : 0
  if      (unit == "K") mb = num / 1024.0
  else if (unit == "M") mb = num
  else if (unit == "G") mb = num * 1024
  else if (unit == "T") mb = num * 1024 * 1024
  else if (unit == "B") mb = num / (1024.0 * 1024.0)
  else                  mb = 0
  printf "%s\t%s\t%s\t%.6g\t%s\n", pid, cmd, cpu, mb, trend
}
