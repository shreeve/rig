#!/bin/bash
# build-all.sh: on pup, outside the pool. Each step one Ripsaw task: the four Rigs at once, then Trig builds two at a
# time (memory), each variant's unit tests beside them.
W=/zfs/worktrees/fix5-measure; mkdir -p $W/logs
rs() { ~/.local/bin/ripsaw run -l rig:build -t $1 -- bash $W/scripts/build-one.sh $2 $3 > $W/logs/$2-$3.out 2>&1; echo "$(date +%T) $2 $3 rc=$? $(tail -1 $W/logs/$2-$3.out)" >> $W/logs/build-all.out; }
for V in base fix4 fix5 half; do rs 30m rig $V & done; wait
for pair in "base fix4" "fix5 half"; do
  for V in $pair; do rs 30m trig $V & done
  for V in $pair; do rs 30m unit $V & done
  wait
done
echo "$(date +%T) all done" >> $W/logs/build-all.out
