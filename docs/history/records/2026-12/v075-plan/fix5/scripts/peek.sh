#!/bin/bash
ssh pup 'bash -s' <<'R'
W=/zfs/worktrees/fix5-measure
uptime; awk '{ s += $(NF-1) } END { print "o9", s }' /proc/buddyinfo; free -g | sed -n 2p
cat $W/logs/build-all.out 2>/dev/null; for f in $W/logs/build-*.out; do echo "-- $f"; tail -4 $f; done
~/.local/bin/ripsaw status | tail -8
R
