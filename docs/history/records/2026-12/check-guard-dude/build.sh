#!/bin/bash
# plain build and a build whose --time counts instructions, for each commit
# W: a folder with a clone in rig/ and count.py beside it
w=$W; mkdir -p "$w/t"; cd "$w/rig" || exit 1
for x in old1:af91cc1a0 old2:6e6d0d8e5 v040:e57e544e5 v050:4176621ea v060:2a64213fd v070:1a9cd77a3 v075:10ab00e94 v0710:c986b4718 new:46654e590; do
  n=${x%%:*} c=${x#*:}; d=$w/t/$n
  [ -d "$d" ] || git worktree add -q --detach "$d" "$c"
  cd "$d"
  ripsaw run -l rig:guard -t 30m -- zig build -j6 > ../$n.build 2>&1; a=$?
  cp bin/rig ../$n.rig
  python3 -I "$w/count.py" src/timing.zig
  ripsaw run -l rig:guard -t 30m -- zig build -j6 >> ../$n.build 2>&1; b=$?
  cp bin/rig ../$n.count; git checkout -q src/timing.zig; rm -rf .zig-cache
  echo "$n $c plain rc $a count rc $b $(../$n.rig --version) $(shasum -a 256 ../$n.rig | cut -c1-16) $(shasum -a 256 ../$n.count | cut -c1-16)"
  cd "$w/rig"
done
echo built
