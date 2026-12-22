#!/usr/bin/env bash
# timeout: 120
# builds: shared
# The per-run limit the scheduler scripts use: build the program, then run
# the executable under $TIMEOUT_CMD, so the limit counts from the run, not
# the build, and a program that hangs fails with status 124 within it.
# The program here never ends: a task spins on a flag no task sets, and
# main waits for it, with one worker and with several.
source "$ROOT/test/cli/_lib.sh"

cat > hang.rig <<'RIG'
use std.task

fun waiter(c: *Cell[Int]) -> Int
  spins = 0
  while c.get() == 0
    spins += 1
  spins % 1

sub main()
  c = *Cell(0)
  q = waiter(+c)&
  print(>q)
RIG

rig build --release -o hang hang.rig >build.txt 2>&1 || fail $? "build hang.rig: $(cat build.txt)"
for workers in 1 4; do
    from=$SECONDS
    RIG_WORKERS=$workers "$TIMEOUT_CMD" 3 ./hang >out.txt 2>&1
    rc=$?
    took=$((SECONDS - from))
    expect_eq "$rc" "124" "a hang on $workers worker(s) under a limit of 3 s"
    ((took <= 13)) || fail 1 "a hang on $workers worker(s) under a limit of 3 s ended after $took s"
done
