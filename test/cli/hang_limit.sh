#!/usr/bin/env bash
# timeout: 120
# builds: shared
# The per-run limit the scheduler scripts use: build the program, then run
# the executable under $TIMEOUT_CMD, so the limit counts from the run, not
# the build, and a program that hangs fails with status 124 within it.
# The program here never ends: a task spins on a flag no task sets, and
# main waits for it, with one worker and with several. Then the scripts
# that time their programs are read: each runs every program as
# `"$TIMEOUT_CMD" N ./prog`, and none under `rig run`, whose limit would
# count the build, or under a limit that starts from a mark of its own,
# as `run_started` did (it waited for a mark `rig run` wrote only after
# the program ended, so it never fired).
source "$ROOT/test/cli/_lib.sh"

cat > hang.rig <<'RIG'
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

for f in fork_inline preempt_forks preempt_spin preempt_cover; do
    path="$ROOT/test/cli/$f.sh"
    bad=$(grep -nE '(^|[^.])\brig run\b|"\$RIG" run|RIG_RUN_STARTED|run_started' "$path" | grep -vE '^[0-9]+:[[:space:]]*#')
    [[ -z $bad ]] || fail 1 "cli.$f runs a program under rig run or a start mark: $bad"
    runs=$(grep -nE '^[[:space:]]*[a-z]+=\$\(' "$path" | grep -E '\./[a-z]')
    [[ -n $runs ]] || fail 1 "cli.$f runs no built program"
    bad=$(grep -vE '"\$TIMEOUT_CMD" [0-9]+ "?\./' <<<"$runs")
    [[ -z $bad ]] || fail 1 "cli.$f runs a program with no limit of its own: $bad"
done
