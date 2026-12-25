# On the Mac and Linux a release build's `os.exit` first stops the other
# workers and gives back the program's Tables, segments and free fiber
# stacks on all of them, when every other worker can be stopped (`sched.tearDown`;
# docs/history/records/2026-11/exit/parallel-teardown.md). With
# RIG_SCHED_STATS=1 it says which path it took. Elsewhere, and in a
# debug build, `os.exit` ends the process as before, and says nothing.
# `os.exit` as the workers start, and from another worker:
# exit_teardown_early.sh.
# builds: shared
# timeout: 600
# (Their time goes to builds: on pup, on one CPU beside four busy loops,
# this and exit_teardown_early.sh, then one script, took 303 s, 254 of
# it in builds.)
source "$ROOT/test/cli/_exit_teardown_lib.sh"

# `os.exit` waits 2 ms for the other workers to stop, then ends plainly.
# On a loaded machine the system may not run a worker in that time, which
# is correct and is not what these programs show: that every worker stops
# and tears down. So they wait up to 30 s. `sudden` and `awake`
# (exit_teardown_early.sh) keep the 2 ms.
export RIG_EXIT_STOP_US=30000000

# `parked` exits once its tasks sleep. Given 5 ms for that, 1 run of 2,000
# on one CPU still had a task running, which ends the exit plainly, so
# here it gives them 100 ms.
sed 's/time.sleep(ms: 5)!/time.sleep(ms: 100)!/' parked.rig >parked.new && mv parked.new parked.rig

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
  errdefer <ts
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
  errdefer <ts
  for i in 0..4
    !ts.add(nap(100000 + i)&)
  time.sleep(ms: 5)!
  print("exiting")
  os.exit(3)
EOF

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
