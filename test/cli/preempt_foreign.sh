#!/usr/bin/env bash
# timeout: 300
# builds: shared
# A task whose maker blocks in a foreign call, where no signal stops it,
# starts on a sleeping worker while the call lasts (`sched.watchSlices`). The
# call returns only once the task has run, so without that the program
# hangs; no time is measured. Each maker first runs a task of its own
# itself, after which what it makes wakes no worker (`sched.wakeForMade`).
source "$ROOT/test/cli/_lib.sh"
case "$(uname -s)/$(uname -m)" in
    Linux/x86_64 | Darwin/arm64) ;;
    *) exit 0 ;; # no monitor there: the program keeps its yield checks
esac

cat > foreign.rig <<'RIG'
use std.hint
use std.task
use std.time

extern fun getchar() -> I32

fun leaf(i: Int) -> Int
  hint.opaque(i)

# Ask for the character its maker's call waits for.
fun ask() -> Int
  warn("ask")
  1

# Long enough for a worker its first task woke to sleep again.
fun compute() -> Int
  n = hint.opaque(1)
  t = time.Stopwatch.start()
  while t.elapsed().ms() < 5
    for i in 0..2000
      n = (n + i * 7) % 1000003
  n

sub main()
  task.set_worker_count(4)
  answered = 0
  for i in 0..20
    time.sleep(ms: 2) catch panic("sleep failed")
    u = leaf(i)&
    v = <u
    _ = >v
    compute()
    ts = Tasks[Int]()
    !ts.add(ask()&)
    raw
      answered += 1 if getchar() == 120
    _ = >ts
  print("answered", answered)
RIG
rig build --release -o foreign foreign.rig || fail $? "foreign.rig does not build"

# Each line the program writes to stderr is answered by one character on
# its stdin. Held open for both, the pipe's ends wait for no one.
mkfifo answers
exec 3<>answers
"$TIMEOUT_CMD" 60 ./foreign <&3 2>&1 >out.txt | while read -r _; do printf x >&3; done ||
    fail $? "foreign.rig: exit ${PIPESTATUS[0]} (124: a task waited for its maker's foreign call): $(cat out.txt)"
expect_eq "$(cat out.txt)" "answered 20" "foreign.rig"
