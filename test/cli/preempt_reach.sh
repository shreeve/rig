#!/usr/bin/env bash
# timeout: 300
# On arm64 macOS a program built to be preempted is linked from its
# objects as Zig wrote them, its section folded into `__text`, where
# Zig's linker makes the stubs that carry a call past 128 MiB, and
# `bin/rig` writes where its code lies (`linkSealed`, `sched.CodeWord`):
# no `__rig_text`, no dSYM, and signals stop a busy task, at any size.
# A stripped build, whose functions have no names to find, keeps its
# section apart (`keepCodeApart`), for which Zig's linker makes no stub:
# past the reach a debug one is linked again from the objects as Zig
# wrote them, without preemption, with a note, its tasks paying the
# checks signals leave owed at their waiting points; a release one fails. Building a program that large is too
# slow for the suite, so RIG_TEST_CALL_REACH (`call_reach` in
# src/main.zig, read only by `bin/rig`) lowers the reach to a few bytes.
# Each path that links such a program is covered: `rig build` split in
# units (`buildSplit`), `rig run` (`buildApart`), and `rig batch build
# --preempt`.
source "$ROOT/test/cli/_lib.sh"
[[ "$(uname -s)/$(uname -m)" == Darwin/arm64 ]] || exit 0

cat > reach.rig <<'RIG'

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
section() { otool -l "$1" | has 'sectname __rig_text'; }

# signaled FILE: the signals every worker's line in a RIG_SCHED_STATS
# report says it was sent, summed.
signaled() { grep -oE 'signaled [0-9]+' "$1" | awk '{s += $2} END {print s + 0}'; }

# word BIN: how many ranges of the program's code `bin/rig` wrote into
# BIN (`sched.CodeWord`), 0 when none.
word() { python3 -I "$ROOT/test/cli/_sealed.py" --count "$1"; }

# Sealed, whatever the reach, split in two units: no section, no dSYM,
# the ranges written, a valid signature, and the busy worker signaled
# while the other task waits on one worker.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-far" "$RIG" build --units=2 -o far reach.rig 2>&1) || fail $? "a sealed build: $out"
expect_eq "$out" "" "a sealed build's output"
! section far || fail $? "a sealed build has __rig_text"
[[ ! -e far.dSYM ]] || fail $? "a sealed build wrote a dSYM"
(( $(word far) >= 2 )) || fail $? "a sealed build of two units holds $(word far) ranges"
codesign -v --strict far 2>/dev/null || fail $? "a sealed build's signature is not valid: $(codesign -v --strict far 2>&1)"
python3 -I "$ROOT/test/cli/_sealed.py" far out-far/__rig_unit_*.o >sealed.err 2>&1 || fail $? "a sealed build's ranges: $(head -3 sealed.err)"
RIG_WORKERS=1 RIG_SCHED_STATS=1 ./far >far.run 2>far.stats || fail $? "run a sealed build: $(cat far.run far.stats)"
expect_eq "$(cat far.run)" "true true" "a sealed build's output"
(( $(signaled far.stats) > 0 )) || fail $? "no signal in a sealed build: $(cat far.stats)"

# The same build again copies the executable kept (`reuseBuild`).
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-far" "$RIG" build --units=2 -o far2 reach.rig 2>&1) || fail $? "the same build again: $out"
(( $(word far2) >= 2 )) || fail $? "the kept build holds $(word far2) ranges"
[[ ! -e far2.dSYM ]] || fail $? "the kept build wrote a dSYM"

# `rig run`, one unit.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-run" "$RIG" run reach.rig 2>run.err) || fail $? "rig run sealed: $out $(cat run.err)"
expect_eq "$out" "true true" "rig run's output sealed"
expect_eq "$(cat run.err)" "" "rig run's notes sealed"
(( $(word out-run/__rig_split) >= 1 )) || fail $? "rig run's executable holds no ranges"

# A preempted batch.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-batch" "$RIG" batch build --preempt b reach.rig 2>&1) || fail $? "a sealed batch: $out"
expect_eq "$("$RIG" batch run b 0)" "true true" "a sealed batch's output"
(( $(word "$(readlink -f b/bin 2>/dev/null || echo b/bin)") >= 1 )) || fail $? "a sealed batch holds no ranges"

# Stripped, within the reach: the section apart, preempted.
RIG_OUT_DIR="$PWD/out-near" "$RIG" build --strip -o near reach.rig >near.out 2>&1 || fail $? "a stripped build within the reach: $(cat near.out)"
section near || fail $? "a stripped build within the reach has no __rig_text"
RIG_WORKERS=1 RIG_SCHED_STATS=1 ./near >near.run 2>near.stats || fail $? "run a stripped build within the reach: $(cat near.run near.stats)"
(( $(signaled near.stats) > 0 )) || fail $? "no signal in a stripped build within the reach: $(cat near.stats)"

# Stripped, past it: linked again without preemption, with a note.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-strip" "$RIG" build --strip --units=2 -o strip reach.rig 2>&1) || fail $? "a stripped build past the reach: $out"
expect_has "$out" "past the 0 MiB an arm64 call reaches, so it is built without preemption" "the note past the reach"
! section strip || fail $? "a stripped build past the reach still has __rig_text"
RIG_WORKERS=1 ./strip >strip.run 2>&1 || fail $? "run a stripped build past the reach: $(cat strip.run)"
expect_eq "$(cat strip.run)" "true true" "output past the reach"

# The same build again copies the executable kept: no link, no note.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-strip" "$RIG" build --strip --units=2 -o strip reach.rig 2>&1) || fail $? "the same build again: $out"
expect_eq "$out" "" "the same build again, kept"
RIG_WORKERS=1 ./strip >strip.run 2>&1 || fail $? "run the kept build past the reach: $(cat strip.run)"
expect_eq "$(cat strip.run)" "true true" "the kept build's output past the reach"

# A normal build of the same package is not the one kept under the lower
# reach: its section is apart, preempted.
out=$(RIG_OUT_DIR="$PWD/out-strip" "$RIG" build --strip --units=2 -o strip reach.rig 2>&1) || fail $? "the same build at the real reach: $out"
section strip || fail $? "the build at the real reach reused the one kept under the lower reach"

# Past the reach, a signal still leaves the yield check owed, which a
# task pays at its next waiting point (`atWaitingPoint`): eight tasks
# that loop on `file.read` hand over their workers there, and a task
# sleeping 20 ms beside them on four workers wakes (test/cli/preempt_reads.sh).
printf 'some bytes to read\n' > small.txt
cat > reads.rig <<'RIG'
use std.file
use std.task
use std.time

fun reader(k: Int, stop: *Cell[Int]) -> Int!
  n = 0
  while stop.get() == 0
    s = file.read("small.txt")! ?? String()
    n += s.len
    time.sleep(ms: k % 2)!
  n

fun sleeper() -> Int!
  t = time.Stopwatch.start()
  time.sleep(ms: 20)!
  Int(t.elapsed().ms())

sub main()!
  task.set_worker_count(4)
  stop = *Cell(0)
  r0 = reader(0, +stop)&
  errdefer <r0
  r1 = reader(1, +stop)&
  errdefer <r1
  r2 = reader(2, +stop)&
  errdefer <r2
  r3 = reader(3, +stop)&
  errdefer <r3
  r4 = reader(4, +stop)&
  errdefer <r4
  r5 = reader(5, +stop)&
  errdefer <r5
  r6 = reader(6, +stop)&
  errdefer <r6
  r7 = reader(7, +stop)&
  errdefer <r7
  q = sleeper()&
  ms = >q!
  !stop.add(1)
  total = >r0! + >r1! + >r2! + >r3! + >r4! + >r5! + >r6! + >r7!
  print("woke", ms < 2000, total > 0)
RIG
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-reads" "$RIG" build --strip -o reads reads.rig 2>&1) || fail $? "build reads.rig past the reach: $out"
expect_has "$out" "built without preemption" "reads.rig's note past the reach"
for i in 1 2 3; do
    out=$("$TIMEOUT_CMD" 60 ./reads 2>&1) || fail $? "reads.rig past the reach, run $i (timeout 60 s): $out"
    expect_eq "$out" "woke true true" "reads.rig past the reach, run $i"
done

# A stripped release build past the reach fails, and leaves no executable.
out=$(RIG_TEST_CALL_REACH=4096 RIG_OUT_DIR="$PWD/out-rel" "$RIG" build --release --strip -o rel reach.rig 2>&1) && fail "a stripped release build past the reach built: $out"
expect_has "$out" "more than the 0 MiB an arm64 call reaches" "the release build's error"
[[ ! -e rel ]] || fail $? "a release build past the reach left its executable"
exit 0
