#!/bin/bash
# frag-run.sh: outside the pool on pup: the fragmented-regime check, Compiler and date-fns only, 15 scored rounds:
# one mc part (c4/c8 on P-cores 0,1,3,6), a 3-minute gap, one c1 part (CPU 6). Host checks before and after each.
W=/zfs/worktrees/fix5-measure; H=$W/runs/host.log; mkdir -p $W/runs
host() { { echo "## $1 $(date +%T) $(uptime)"; top -bn1 -w 160 | sed -n '7,14p'; ~/.local/bin/ripsaw status | sed -n '1,2p;/^ID/,$p'; awk '$4 == "Normal" { print "o9 Normal", $(NF-1) }' /proc/buddyinfo; } >> $H; }
host "before frag mc"
~/.local/bin/ripsaw run -l rig:timing --on timing --solo --why "fix5-measure: slow row 3, fragmented-host check, Trig c4/c8 Compiler+date-fns on P-cores 0,1,3,6, 5 arms" -t 15m -- bash $W/scripts/kit.sh mc 1 0 15 "Compiler date-fns" frag > $W/runs/part-frag-mc.out 2>&1
host "after frag mc rc=$?"
sleep 180
host "before frag c1"
~/.local/bin/ripsaw run -l rig:timing --on 6 --solo --why "fix5-measure: slow row 3, fragmented-host check, Trig c1 Compiler+date-fns, 5 arms" -t 15m -- bash $W/scripts/kit.sh c1 1 0 15 "Compiler date-fns" frag > $W/runs/part-frag-c1.out 2>&1
host "after frag c1 rc=$?"
echo "$(date +%T) frag done" >> $W/runs/driver.log
