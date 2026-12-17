#!/bin/bash
# driver.sh [GAP_MIN] [PARTS...]: outside the pool on pup. Alternates c1 and mc parts (4 rounds each; part 1 holds the
# warm-up round 0), each its own short solo Ripsaw job, with a host check before and after each and a gap between.
set -u
W=/zfs/worktrees/fix5-measure; GAP=${1:-4}; shift
H=$W/runs/host.log; mkdir -p $W/runs
PARTS=${*:-"c1:1:0:3 mc:1:0:3 c1:2:4:7 mc:2:4:7 c1:3:8:11 mc:3:8:11 c1:4:12:15 mc:4:12:15"}
host() { { echo "## $1 $(date +%T) $(uptime)"; top -bn1 -w 160 | sed -n '7,14p'; ~/.local/bin/ripsaw status | sed -n '1,2p;/^ID/,$p'; awk '$4 == "Normal" { print "o9 Normal", $(NF-1) }' /proc/buddyinfo; } >> $H; }
first=1
for p in $PARTS; do
  IFS=: read mode part r0 r1 <<< "$p"
  [ $first = 1 ] || sleep $((GAP * 60)); first=0
  if [ $mode = c1 ]; then on=6; why="fix5-measure: slow row 3 memory trade, Trig c1 wall+RSS, 5 arms, rounds $r0-$r1"
  else on=timing; why="fix5-measure: slow row 3 memory trade, Trig c4/c8 wall+RSS on P-cores 0,1,3,6, 5 arms, rounds $r0-$r1"; fi
  host "before $mode p$part"
  ~/.local/bin/ripsaw run -l rig:timing --on $on --solo --why "$why" -t 15m -- bash $W/scripts/kit.sh $mode $part $r0 $r1 > $W/runs/part-$mode-$part.out 2>&1
  rc=$?
  host "after $mode p$part rc=$rc"
  echo "$(date +%T) $mode p$part rc=$rc" >> $W/runs/driver.log
  [ $rc = 0 ] || { echo "stop: $mode p$part rc=$rc" >> $W/runs/driver.log; exit 1; }
done
echo "$(date +%T) done" >> $W/runs/driver.log
