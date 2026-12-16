#!/bin/bash
# ship.sh (Mac): the four Rig trees and Trig's HEAD (git archive, read only) to pup.
set -eu
W=/zfs/worktrees/fix5-measure; S=notes:v1/r075/fix5/scripts
RG=$HOME/Data/Code/worktrees/rig/fix5-measure
ssh pup "mkdir -p $W/scripts $W/logs $W/trig-src"
for pair in base:c74b92752 fix4:fix5-measure fix5:fix5-measure-fix5 half:fix5-measure-half; do
  v=${pair%%:*}; ref=${pair#*:}
  ssh pup "rm -rf $W/rig-$v && mkdir -p $W/rig-$v"
  git -C $RG archive "$ref" | ssh pup "tar -x -C $W/rig-$v"
  echo "$v $(git -C $RG rev-parse --short=9 $ref)" | ssh pup "cat >> $W/rig-refs.txt"
done
git -C ~/Data/Code/trig archive HEAD src tools | ssh pup "tar -x -C $W/trig-src"
echo "trig $(git -C ~/Data/Code/trig rev-parse --short=9 HEAD)" | ssh pup "cat >> $W/rig-refs.txt"
scp -q $S/*.sh pup:$W/scripts/
ssh pup "cat $W/rig-refs.txt; du -sh $W"
