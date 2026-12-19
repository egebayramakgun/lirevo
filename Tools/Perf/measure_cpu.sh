#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# M8-T1: çalışan Lirevo'nun ortalama CPU'su (1 çekirdek = %100) ve isteğe bağlı profil.
# Kullanım: Tools/Perf/measure_cpu.sh [saniye=30] [etiket] [--sample]
#   --sample: aynı süre için `sample` profili (build/perf.noindex/<etiket>.sample.txt)
set -euo pipefail
SECONDS_TO_MEASURE="${1:-30}"
LABEL="${2:-run}"
PID="$(pgrep -x Lirevo | head -1 || true)"
[ -n "$PID" ] || { echo "Lirevo çalışmıyor" >&2; exit 1; }
OUT="$(cd "$(dirname "$0")/../.." && pwd)/build/perf.noindex"
mkdir -p "$OUT"

cputime() { # [[dd-]hh:]mm:ss.xx → saniye
  ps -o cputime= -p "$PID" | awk '{ n=split($1,a,":"); s=0; for(i=1;i<=n;i++){ s=s*60+a[i] } print s }'
}
if [[ "${3:-}" == "--sample" ]]; then
  sample "$PID" "$SECONDS_TO_MEASURE" -file "$OUT/$LABEL.sample.txt" >/dev/null 2>&1 &
fi
START_CPU="$(cputime)"; START=$(date +%s.%N)
sleep "$SECONDS_TO_MEASURE"
END_CPU="$(cputime)"; END=$(date +%s.%N)
wait 2>/dev/null || true
PERCENT=$(echo "($END_CPU - $START_CPU) / ($END - $START) * 100" | bc -l)
RSS=$(ps -o rss= -p "$PID" | awk '{printf "%.0f", $1/1024}')
printf "%s: CPU %%%.1f, bellek %s MB, %ss, pid %s\n" "$LABEL" "$PERCENT" "$RSS" "$SECONDS_TO_MEASURE" "$PID" | tee -a "$OUT/results.txt"
