# timeout: 600
# (Its time goes to its builds: on pup, on one CPU beside four busy
# loops, its builds took 254 of 303 s and its 74 runs 7.)
# On the Mac and Linux a release build's `os.exit` first stops the other
# workers and gives back the program's Tables, segments and free fiber
# stacks on all of them, when every other worker can be stopped (`sched.tearDown`;
# docs/history/records/2026-11/exit/parallel-teardown.md). With
# RIG_SCHED_STATS=1 it says which path it took. Elsewhere, and in a
# debug build, `os.exit` ends the process as before, and says nothing.
# builds: shared
# timeout: 240
source "$ROOT/test/cli/_lib.sh"

# Tables of 24 MiB: on 4 workers their regions' pieces are 96 MiB, a
# multiple of a page table's 32 MiB but no power of two.
cat >parked.rig <<'EOF'
use std.os
use std.time

obj Big
  t: Table[Int, 3000000]

fun nap(ms: Int) -> Int!
  xs: List[Int] = List()
  time.sleep(ms: ms)!
  for i in 0..1000
    !xs.push(i)
  xs.len

sub main()!
  keep: List[Big] = List()
  for i in 0..64
    b = Big(t: Table())
    !b.t.push(i)
    !keep.push(<b)
  ts = Tasks[Int!]()
  for i in 0..16
    !ts.add(nap(100000 + i)&)
  time.sleep(ms: 5)!
  print("exiting", keep.len)
  os.exit(4)
EOF

# Tasks that never wait keep their workers from stopping. Main exits once
# each has said it started, not after a nap, which on a loaded machine
# can end before any has run.
cat >running.rig <<'EOF'
use std.os

obj Big
  t: Table[Int, 4000000]

# Says it has started, then never waits again.
sub spin(started: *Chan[Int])!
  !started.send(1)!
  n = 0
  while n >= 0
    n = (n + 1) % 1000

sub main()!
  keep: List[Big] = List()
  for i in 0..64
    b = Big(t: Table())
    !b.t.push(i)
    !keep.push(<b)
  started = *Chan[Int](3)
  ts = Tasks[Void!]()
  for _ in 0..3
    !ts.add(spin(+started)&)
  for _ in 0..3
    _ = !started.recv()!
  print("exiting", keep.len)
  os.exit(6)
EOF

# Little to free: waking the workers would cost more than it saves.
cat >small.rig <<'EOF'
use std.os
use std.time

fun nap(ms: Int) -> Int!
  time.sleep(ms: ms)!
  ms

sub main()!
  ts = Tasks[Int!]()
  for i in 0..4
    !ts.add(nap(100000 + i)&)
  time.sleep(ms: 5)!
  print("exiting")
  os.exit(3)
EOF

td=0; [[ $(uname) == Darwin || $(uname) == Linux ]] && td=1
for mode in "" --release; do
    for prog in parked running small; do
        rig build $mode -o $prog $prog.rig >build.log 2>&1 || fail $? "build $prog $mode: $(cat build.log)"
    done
    for round in 1 2 3; do
        RIG_SCHED_STATS=1 RIG_WORKERS=4 ./parked >out.txt 2>err.txt; expect_rc $? 4 "parked $mode"
        expect_eq "$(cat out.txt)" "exiting 64" "parked's output $mode"
        exits=$(grep '^rig: exit:' err.txt)
        if [[ -n $mode && $td == 1 ]]; then
            expect_has "$exits" "rig: exit: torn down on 4 of 4 workers" "parked tears down $mode"
        else
            expect_eq "$exits" "" "parked: no teardown $mode"
        fi
        RIG_SCHED_STATS=1 RIG_WORKERS=4 ./running >out.txt 2>err.txt; expect_rc $? 6 "running $mode"
        expect_eq "$(cat out.txt)" "exiting 64" "running's output $mode"
        exits=$(grep '^rig: exit:' err.txt)
        if [[ -n $mode && $td == 1 ]]; then
            expect_eq "$exits" "rig: exit: plain, a task runs" "running ends plainly $mode"
        else
            expect_eq "$exits" "" "running: no teardown $mode"
        fi
        RIG_SCHED_STATS=1 RIG_WORKERS=4 ./small >out.txt 2>err.txt; expect_rc $? 3 "small $mode"
        exits=$(grep '^rig: exit:' err.txt)
        if [[ -n $mode && $td == 1 ]]; then
            expect_eq "$exits" "rig: exit: plain, little to free" "small ends plainly $mode"
        fi
    done
done

# One worker: nothing to stop, nothing to help.
rig build --release -o parked parked.rig >build.log 2>&1 || fail $? "build parked: $(cat build.log)"
RIG_SCHED_STATS=1 RIG_WORKERS=1 ./parked >out.txt 2>err.txt; expect_rc $? 4 "parked on one worker"
if [[ $td == 1 ]]; then
    expect_eq "$(grep '^rig: exit:' err.txt)" "rig: exit: plain, one worker" "one worker ends plainly"
fi

# `os.exit` at once after the workers start, while worker 1 may still be
# starting the others (`sched.startRest`): a worker whose thread has not
# yet run, started or never to be, is claimed as one waiting in its
# poller is, so the teardown never waits out its 2 ms for threads the
# system has yet to schedule. It may still end plainly while a task runs.
# On a loaded machine a worker the system does not schedule within the
# 2 ms wait also ends the exit plainly ("the workers did not stop"):
# correct, as the `awake` half below accepts, but it must not be the
# rule, which a quiet machine shows. So a round that ends so is tried
# again, up to 5 times in all, and fails if every try does: a teardown
# that always waited out its 2 ms would. Each fallback is printed, and
# more than 5 of the 10 rounds needing a retry fails too, so a teardown
# that only sometimes stops its workers still shows. The program
# names `task.set_worker_count`, so its workers start at its first task, not as
# `main` starts.
{
    echo "use std.task"
    awk '/ts = Tasks\[Int!\]\(\)/ { print "  _ = task.set_worker_count(task.worker_count())" } !/time.sleep\(ms: 5\)!/' parked.rig
} >sudden.rig
rig build --release -o sudden sudden.rig >build.log 2>&1 || fail $? "build sudden: $(cat build.log)"
retried=0
for workers in 8 10; do
    for round in 1 2 3 4 5; do
        for try in 1 2 3 4 5; do
            RIG_SCHED_STATS=1 RIG_WORKERS=$workers ./sudden >out.txt 2>err.txt; expect_rc $? 4 "sudden on $workers"
            expect_eq "$(cat out.txt)" "exiting 64" "sudden's output on $workers"
            [[ $td == 1 ]] || break
            exits=$(grep '^rig: exit:' err.txt)
            [[ $exits == "rig: exit: plain, the workers did not stop" ]] || break
            echo "note: sudden on $workers workers, round $round, try $try: $exits" >&2
        done
        (( try > 1 )) && retried=$((retried + 1))
        if [[ $td == 1 ]]; then
            [[ $exits == "rig: exit: torn down on "* || $exits == "rig: exit: plain, a task runs" ]] ||
                fail $? "sudden on $workers workers, $try tries: $exits"
        fi
    done
done
(( retried <= 5 )) || fail $? "sudden: $retried of 10 rounds fell back plainly and needed a retry"

# `os.exit` at once after the first tasks of a program whose workers
# started as `main` did: every worker is awake, taking a task or going
# back to sleep, so none is claimed asleep and each must reach the top of
# its loop. On a busy machine one may not get there within the wait, and
# the exit is then plain; it is never wrong.
sed -e '/time.sleep(ms: 5)!/d' parked.rig >awake.rig
rig build --release -o awake awake.rig >build.log 2>&1 || fail $? "build awake: $(cat build.log)"
for workers in 4 10; do
    for round in 1 2 3 4 5; do
        RIG_SCHED_STATS=1 RIG_WORKERS=$workers ./awake >out.txt 2>err.txt; expect_rc $? 4 "awake on $workers"
        expect_eq "$(cat out.txt)" "exiting 64" "awake's output on $workers"
        if [[ $td == 1 ]]; then
            exits=$(grep '^rig: exit:' err.txt)
            [[ $exits == "rig: exit: torn down on "* || $exits == "rig: exit: plain, a task runs" || $exits == "rig: exit: plain, the workers did not stop" ]] ||
                fail $? "awake on $workers workers: $exits"
        fi
    done
done

# `os.exit` from `main` resumed on another worker, while worker 0, which
# runs `main` first and has never slept, runs tasks that never wait: a
# task wakes `main` from its own worker, often not worker 0. Worker 0 is
# never claimable while it runs (`sched.initWorker`), so it stops at its
# loop's top, where a safe build asserts no claim counted it, or the exit
# is plain. Never a crash: at two workers about one run in six reaches
# that assertion.
cat >elsewhere.rig <<'EOF'
use std.os
use std.task

obj Big
  t: Table[Int, 3000000]

fun touch(keep: ?List[Big], i: Int) -> Int
  xs: List[Int] = List()
  for j in 0..4
    !xs.push(i + j)
  xs.len + keep[i % 64].t.len

# Keeps a worker busy, never asleep, touching the heap and the Tables
# between its turns.
fun busy(keep: ?List[Big]) -> Int!
  n = 0
  loop
    task.check()!
    n = n + touch(?keep, n)
  n

# Wakes `main` from whichever worker it runs on.
sub ping(keep: ?List[Big], ch: *Chan[Int])!
  n = 0
  for j in 0..200
    task.check()!
    n = n + touch(?keep, j)
  !ch.send(n)!

sub main()!
  keep: List[Big] = List()
  for i in 0..64
    b = Big(t: Table())
    !b.t.push(i)
    !keep.push(<b)
  ts = Tasks[Int!]()
  for _ in 0..task.worker_count() + 1
    !ts.add(busy(?keep)&)
  ch = *Chan[Int](1)
  p = ping(?keep, +ch)&
  _ = !ch.recv()!
  print("exiting", keep.len)
  os.exit(5)
EOF
rig build --release -o elsewhere elsewhere.rig >build.log 2>&1 || fail $? "build elsewhere: $(cat build.log)"
for workers in 2 2 2 2 3; do
    for round in 1 2 3 4 5; do
        RIG_SCHED_STATS=1 RIG_WORKERS=$workers ./elsewhere >out.txt 2>err.txt; expect_rc $? 5 "elsewhere on $workers: $(cat err.txt)"
        expect_eq "$(cat out.txt)" "exiting 64" "elsewhere's output on $workers"
        if [[ $td == 1 ]]; then
            exits=$(grep '^rig: exit:' err.txt)
            [[ $exits == "rig: exit: torn down on "* || $exits == "rig: exit: plain, a task runs" || $exits == "rig: exit: plain, the workers did not stop" ]] ||
                fail $? "elsewhere on $workers workers: $exits"
        fi
    done
done

# Preempted by signal, the stopped workers and the exiting task are never
# stopped by one mid-teardown.
rig build --release -o parked_pre parked.rig >build.log 2>&1 || fail $? "build parked_pre: $(cat build.log)"
for round in 1 2 3; do
    RIG_SCHED_STATS=1 RIG_WORKERS=4 ./parked_pre >out.txt 2>err.txt; expect_rc $? 4 "parked, preempted"
    expect_eq "$(cat out.txt)" "exiting 64" "parked's output, preempted"
    if [[ $td == 1 ]]; then
        expect_has "$(grep '^rig: exit:' err.txt)" "rig: exit: torn down on 4 of 4 workers" "preempted parked tears down"
    fi
done

# Optimized by profile (`--pgo`, src/pgo.zig), a program tears down as
# any release build does: the build that trains, whose `os.exit` writes
# its profile first, and the build it optimizes. Both links share one
# bitcode, so the build's flag cannot tell them apart.
if [[ $td == 1 ]] && xcrun --find llvm-profdata >/dev/null 2>&1; then
    cat >train.sh <<'EOF2'
RIG_SCHED_STATS=1 RIG_WORKERS=4 ./parked_pgo >train.out 2>train.err
exit 0
EOF2
    rig build --release --pgo --pgo-profile=p.profdata -o parked_pgo parked.rig -- sh train.sh >build.log 2>&1 || fail $? "build parked --pgo: $(cat build.log)"
    [[ -s p.profdata ]] || fail $? "the build that trains wrote no profile"
    expect_has "$(grep '^rig: exit:' train.err)" "rig: exit: torn down on 4 of 4 workers" "the build that trains tears down"
    RIG_SCHED_STATS=1 RIG_WORKERS=4 ./parked_pgo >out.txt 2>err.txt; expect_rc $? 4 "parked --pgo"
    expect_eq "$(cat out.txt)" "exiting 64" "parked's output --pgo"
    expect_has "$(grep '^rig: exit:' err.txt)" "rig: exit: torn down on 4 of 4 workers" "parked --pgo tears down"
fi
exit 0
