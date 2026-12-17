#!/bin/bash
# watch-o9.sh MAXMIN: outside the pool, every 5 minutes: compact memory, log free order-9 blocks (Normal zone);
# stop at the first reading of 300 or more, or after MAXMIN minutes.
W=/zfs/worktrees/fix5-measure; L=$W/runs/o9-watch.log; mkdir -p $W/runs
end=$(( $(date +%s) + ${1:-90} * 60 ))
while [ $(date +%s) -lt $end ]; do
  echo 1 | sudo -n tee /proc/sys/vm/compact_memory > /dev/null; sleep 2
  o=$(awk '$4=="Normal"{print $(NF-1)}' /proc/buddyinfo)
  echo "$(date +%T) o9=$o free_mb=$(awk '/MemFree/{print int($2/1024)}' /proc/meminfo) arc_mb=$(awk '$1=="size"{print int($3/1048576)}' /proc/spl/kstat/zfs/arcstats) load=$(cut -d' ' -f1 /proc/loadavg)" >> $L
  [ $o -ge 300 ] && { echo "READY" >> $L; exit 0; }
  sleep 298
done
echo "TIMEOUT" >> $L
