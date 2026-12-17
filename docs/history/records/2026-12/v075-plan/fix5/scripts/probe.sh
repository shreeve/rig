#!/bin/bash
# probe.sh: one run of each arm on Compiler c1/c4/c8 and date-fns c4: rc, output md5, max RSS, and the highest
# AnonHugePages sampled from smaps_rollup. A sanity check before timing; not timed.
W=/zfs/worktrees/fix5-measure; C=/zfs/trig-pup/corpus; T=$W/probe; mkdir -p $T
echo "# probe $(date +%T) o9=$(awk '$4=="Normal"{print $(NF-1)}' /proc/buddyinfo) cpus=$(taskset -cp $$ | sed 's/.*: //')"
for spec in "Compiler $C/typescript-benchmarking/cases/solutions/Compiler 1" "Compiler $C/typescript-benchmarking/cases/solutions/Compiler 4" "Compiler $C/typescript-benchmarking/cases/solutions/Compiler 8" "date-fns $C/date-fns/pkgs/core 4"; do
  set -- $spec; proj=$1 d=$2 c=$3; cfg=tsconfig.json; [ -f $d/tsconfig.trig.json ] && cfg=tsconfig.trig.json
  if [ $c = 1 ]; then fl=--singleThreaded; else fl="--checkers $c"; fi
  for a in base fix4 fix5 half; do
    (cd -P $d && exec env -u TRIG_PREBUILT_LIBS /usr/bin/time -f "%e %M" -o $T/time $W/bin/trig-$a -p $cfg --noEmit $fl > $T/out 2>&1) & pid=$!
    hp=0; while kill -0 $pid 2>/dev/null; do for k in $(pgrep -P $pid 2>/dev/null) $pid; do v=$(awk '/^AnonHugePages/ { print $2 }' /proc/$k/smaps_rollup 2>/dev/null); [ -n "$v" ] && [ $v -gt $hp ] && hp=$v; done; sleep 0.002; done
    wait $pid; rc=$?
    echo "$proj c$c $a rc=$rc time=$(cat $T/time | tail -1) hugeKB=$hp md5=$(md5sum < $T/out | cut -c1-8)"
  done
done
