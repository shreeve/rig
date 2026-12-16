#!/bin/bash
# build-one.sh STEP V: on pup, inside one Ripsaw task (rig:build). STEP rig: Rig's bin/rig from $W/rig-V.
# STEP unit: Rig's Zig unit tests (zig build test). STEP trig: Trig's checker from $W/trig-src (git archive of Trig
# HEAD) with rig-V, as tools/bench/burst-build lays it out: release checks (CHECK_IDS off), libs pre-built,
# stripped, meteorlake, one unit. Output $W/bin/trig-V.
set -eu
STEP=$1 V=$2; W=/zfs/worktrees/fix5-measure; R=$W/rig-$V; D=$W/trig-$V
export PATH=$HOME/.local/bin:$PATH
NX=$HOME/Data/Code/nexus/bin/nexus
case $STEP in
rig)
  cd $R; echo "rig-$V: zig build $(date +%T)"
  zig build -Dnexus=$NX > $W/logs/rig-$V.build.log 2>&1 || { tail -20 $W/logs/rig-$V.build.log; exit 1; }
  bin/rig --version; echo "rig-$V built $(date +%T)";;
unit)
  cd $R; echo "rig-$V: zig build test $(date +%T)"
  if zig build test -Dnexus=$NX > $W/logs/rig-$V.unit.log 2>&1; then echo "unit PASS $(date +%T)"; else echo "unit FAIL"; tail -30 $W/logs/rig-$V.unit.log; exit 1; fi;;
trig)
  echo "trig-$V: build $(date +%T)"
  T=$W/trig-src
  rm -rf $D; mkdir -p $D/bld/src
  for m in $T/src/*/; do n=$(basename "$m"); [ "$n" = checks ] && continue; ln -s "${m%/}" "$D/bld/src/$n"; done
  ln -s $T/tools/trig/release/checks $D/bld/src/checks
  cp $T/tools/trig/main.rig $D/bld/src/main.rig
  zc=$T/tools/zig-cpu
  cat > $D/bld/zig-task <<EOS
#!/bin/sh
case "\${1:-}" in
build-exe | build-obj | build-lib) sub=\$1; shift; exec "$zc" "\$sub" -j1 -fstrip "\$@" ;;
*) exec "$zc" "\$@" ;;
esac
EOS
  chmod +x $D/bld/zig-task
  export RIG=$R/bin/rig TRIG_RIG_OVERRIDE=1 RIG_OUT_DIR=$D/bld/out TRIG_TARGET_CPU=meteorlake TRIG_REAL_ZIG=$(command -v zig) ZIG=$D/bld/zig-task TRIG_LIBTREES_UNITS=1 TMPDIR=$D
  { $T/tools/trig/gen-libtrees $D/bld/src && $RIG build --release -o $D/trig $D/bld/src/main.rig; } > $W/logs/trig-$V.build.log 2>&1 || { tail -20 $W/logs/trig-$V.build.log; exit 1; }
  mkdir -p $W/bin; cp $D/trig $W/bin/trig-$V
  rm -rf $D/bld
  echo "built $W/bin/trig-$V $(sha256sum $W/bin/trig-$V | cut -c1-16) $(date +%T)";;
esac
