# exit_teardown.sh's teardown (that script says what it is) when `os.exit`
# comes at once after the workers start, at once after the first tasks,
# and from `main` resumed on another worker.
# builds: shared
# timeout: 600
# (exit_teardown.sh says why.)
source "$ROOT/test/cli/_exit_teardown_lib.sh"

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
  errdefer <ts
  for _ in 0..task.worker_count() + 1
    !ts.add(busy(?keep)&)
  ch = *Chan[Int](1)
  p = ping(?keep, +ch)&
  errdefer <p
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
exit 0
