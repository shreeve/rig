#!/usr/bin/env bash
# A task made by a maker that then blocks in a foreign call, where no
# signal stops it, starts on another worker meanwhile, and not as the call
# returns: also when the maker lately ran a task of its own itself, whose
# next tasks wake no worker as they are made (`sched.wakeForMade`).
source "$ROOT/test/cli/_lib.sh"
case "$(uname -s)/$(uname -m)" in
    Linux/x86_64 | Darwin/arm64) ;;
    *) exit 0 ;;
esac

cat > foreign.rig <<'RIG'
use std.hint
use std.task
use std.time

extern fun getchar() -> I32

fun now() -> Int
  Int(time.since_start().ns())

fun stamp() -> Int
  now()

fun leaf(i: Int) -> Int
  hint.opaque(i)

fun spin_until(until: Int) -> Int
  n = hint.opaque(1)
  while now() < until
    for i in 0..2000
      n = (n + i * 7) % 1000003
  n

sub main()
  task.workers(4)
  late = 0
  for 0..4
    time.sleep(ms: 5) catch panic("sleep failed")
    u = leaf(0)&
    v = <u
    _ = >v
    spin_until(now() + 10000000)
    ts = Tasks[Int]()
    t0 = now()
    !ts.add(stamp()&)
    raw
      getchar()
    xs = >ts
    late += 1 if xs[0] - t0 > 300000000
  print("late", late)
RIG
# A character every half second: each call blocks until the next.
"$RIG" build --release -o foreign foreign.rig || fail "foreign.rig does not build"
got=$(for _ in 1 2 3 4; do sleep 0.5; printf x; done | "$TIMEOUT_CMD" 60 ./foreign 2>err.txt) || fail "foreign.rig (timeout 60 s): $got $(cat err.txt)"
expect_eq "$got" "late 0" "tasks that waited for their maker's foreign call to return"
