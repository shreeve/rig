#!/bin/bash
# build-stage2.sh: on pup, outside the pool, after the first pair of Trig builds: waits for them, then the other two
# Trig builds (each starts only with 8 GB available), then each variant's unit tests one at a time (same rule).
W=/zfs/worktrees/fix5-measure; L=$W/logs/build-all.out
avail() { awk '/MemAvailable/ { print int($2 / 1048576) }' /proc/meminfo; }
gate() { until [ $(avail) -ge 8 ]; do sleep 20; done; }
rs() { ~/.local/bin/ripsaw run -l rig:build -t $1 -- bash $W/scripts/build-one.sh $2 $3 > $W/logs/$2-$3.out 2>&1; echo "$(date +%T) $2 $3 rc=$? $(tail -1 $W/logs/$2-$3.out)" >> $L; }
until grep -q "trig base rc=" $L && grep -q "trig fix4 rc=" $L; do sleep 20; done
gate; rs 30m trig fix5 & sleep 90; gate; rs 30m trig half & wait
for V in base fix4 fix5 half; do gate; rs 30m unit $V; done
echo "$(date +%T) all done" >> $L
