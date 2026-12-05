#!/usr/bin/env bash
# timeout: 300
# On arm64 macOS a program built to be preempted keeps its code in
# `__TEXT,__rig_text`, linked from a copy of its object with that
# section marked as holding no instructions (`keepCodeApart`), for which
# Zig's linker makes no stub that carries a call past 128 MiB. A debug
# build whose code spans more than that is linked again from the object
# as Zig wrote it, and built without preemption: no `__rig_text`, a note
# that says so, and a program that runs, its tasks yielding only at
# their waiting points, to which the monitor sends no signal. A release
# build past the reach still fails. Building a program that large is
# too slow for the suite, so RIG_TEST_CALL_REACH (`call_reach` in
# src/main.zig, read only by `bin/rig`) lowers the reach to a few bytes.
# Each path that links a kept-apart program is covered: `rig build`
# split in units (`buildSplit`), `rig run` (`buildApart`), and `rig
# batch build --preempt`.
source "$ROOT/test/cli/_lib.sh"
[[ "$(uname -s)/$(uname -m)" == Darwin/arm64 ]] || exit 0

cat > reach.rig <<'RIG'
use std.task

fun spin(n: Int) -> Int
  s = 0
  for i in 0..n
    s = (s + i * 7) % 1000003
  s + 1

sub main()
  a = spin(3000000)&
  b = spin(3000000)&
  print(>a > 0, >b > 0)
RIG

# section BIN: whether BIN has a `__rig_text` section.
section() { otool -l "$1" | grep -q 'sectname __rig_text'; }

# signaled FILE: the signals every worker's line in a RIG_SCHED_STATS
# report says it was sent, summed.
signaled() { grep -oE 'signaled [0-9]+' "$1" | awk '{s += $2} END {print s + 0}'; }

# Within the reach: preempted, so the busy worker is signaled while the
# other task waits on one worker.
RIG_OUT_DIR="$PWD/out-near" "$RIG" build -o near reach.rig >near.out 2>&1 || fail "build within the reach: $(cat near.out)"
section near || fail "a debug build within the reach has no __rig_text"
RIG_WORKERS=1 RIG_SCHED_STATS=1 ./near >near.run 2>near.stats || fail "run within the reach: $(cat near.run near.stats)"
expect_eq "$(cat near.run)" "true true" "output within the reach"
(( $(signaled near.stats) > 0 )) || fail "no signal within the reach, so nothing shows it is sent past it: $(cat near.stats)"

# Past it, split in two units.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-far" "$RIG" build --units=2 -o far reach.rig 2>&1) || fail "debug build past the reach: $out"
expect_has "$out" "past the 0 MiB an arm64 call reaches, so it is built without preemption" "the note past the reach"
[[ $(grep -c . <<<"$out") == 1 ]] || fail "more than one line past the reach: $out"
! section far || fail "a debug build past the reach still has __rig_text"
[[ ! -e far.dSYM ]] || fail "a debug build past the reach wrote a dSYM"
RIG_WORKERS=1 RIG_SCHED_STATS=1 ./far >far.run 2>far.stats || fail "run past the reach: $(cat far.run far.stats)"
expect_eq "$(cat far.run)" "true true" "output past the reach"
expect_eq "$(signaled far.stats)" 0 "signals sent past the reach"

# The same build again copies the executable kept (`reuseBuild`).
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-far" "$RIG" build --units=2 -o far2 reach.rig 2>&1) || fail "the same build again: $out"
! section far2 || fail "the kept build past the reach has __rig_text"
[[ ! -e far2.dSYM ]] || fail "the kept build past the reach wrote a dSYM"

# `rig run`, one unit.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-run" "$RIG" run reach.rig 2>run.err) || fail "rig run past the reach: $out $(cat run.err)"
expect_eq "$out" "true true" "rig run's output past the reach"
expect_has "$(cat run.err)" "built without preemption" "rig run's note past the reach"
! section out-run/__rig_split || fail "rig run's executable past the reach has __rig_text"

# A preempted batch.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-batch" "$RIG" batch build --preempt b reach.rig 2>&1) || fail "batch past the reach: $out"
expect_has "$out" "built without preemption" "the batch's note past the reach"
expect_eq "$("$RIG" batch run b 0)" "true true" "the batch's output past the reach"
! section "$(readlink -f b/bin 2>/dev/null || echo b/bin)" || fail "the batch past the reach has __rig_text"

# A release build past the reach fails, and leaves no executable.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-rel" "$RIG" build --release -o rel reach.rig 2>&1) && fail "a release build past the reach built: $out"
expect_has "$out" "more than the 0 MiB an arm64 call reaches" "the release build's error"
[[ ! -e rel ]] || fail "a release build past the reach left its executable"
exit 0
