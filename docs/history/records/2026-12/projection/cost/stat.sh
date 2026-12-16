#!/bin/bash
# stat.sh N: N interleaved rounds (order shuffled each round) of every run in stat-runs.txt (LABEL BIN FLAG FILE), on
# P-core 6. One line per sample: LABEL instructions:u task-clock-ms wall-ms peak-RSS-KB.
D=$HOME/rig-proj-cost; cd $D || exit 1
export RIG_OUT_DIR=$D/o RIG_NO_CPUQ=1
mapfile -t runs < <(grep -v '^#' stat-runs.txt | grep .)
N=${1:-15}
for i in $(seq $N); do
  for r in $(shuf -e "${runs[@]// /|}"); do
    IFS='|' read -r label bin fl file <<< "$r"
    out=$( { RIG_PROJECTION=$fl /usr/bin/time -f "RSS %M WALL %e" taskset -c 6 perf stat -x, -e cpu_core/instructions/u,task-clock "$D/$bin" check "$file" >/dev/null; } 2>&1 )
    ins=$(echo "$out" | grep instructions | cut -d, -f1); tc=$(echo "$out" | grep task-clock | cut -d, -f1)
    rss=$(echo "$out" | sed -n 's/.*RSS \([0-9]*\).*/\1/p'); wall=$(echo "$out" | sed -n 's/.*WALL \([0-9.]*\).*/\1/p')
    echo "$label $ins $tc $wall $rss"
  done
done
