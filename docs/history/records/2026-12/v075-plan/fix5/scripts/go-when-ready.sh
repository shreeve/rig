#!/bin/bash
# go-when-ready.sh: outside the pool on pup: wait for watch-o9.sh to log READY (300+ free order-9 blocks after
# compaction), then run driver.sh with 4-minute gaps. On TIMEOUT, do nothing.
W=/zfs/worktrees/fix5-measure; L=$W/runs/o9-watch.log
until grep -q "READY\|TIMEOUT" $L; do sleep 20; done
grep -q READY $L || { echo "$(date +%T) not started: watcher timed out" >> $W/runs/driver.log; exit 0; }
echo "$(date +%T) starting driver (o9 ready)" >> $W/runs/driver.log
exec bash $W/scripts/driver.sh 4
