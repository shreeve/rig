#!/usr/bin/env bash
# timeout: 120
# `task.cpus()` first called after the workers are placed still counts
# the process's CPUs, not the narrower set its workers run on: on Linux,
# two workers run on one thread of each fast core, `main`'s thread among
# them, and the count is the affinity mask the process started with.
source "$ROOT/test/cli/_lib.sh"

[[ $(uname -s) == Linux ]] || { echo ok; exit 0; }

cat > counts.rig <<'RIG'
use std.task

fun one() -> Int
  1

sub main()
  _ = task.set_worker_count(2)
  t = one()&
  _ = >t
  c = task.cpus()
  print(c.threads, c.quota == none)
RIG
"$RIG" build --release -o counts counts.rig >build.txt 2>&1 || fail $? "build counts.rig: $(cat build.txt)"
out=$("$TIMEOUT_CMD" 60 ./counts 2>err.txt) || fail $? "counts (status $?): $out $(tail -3 err.txt)"
case "$out" in
*" false") exit 0 ;;  # a cgroup quota caps the count; nproc does not say it
*) expect_eq "$out" "$(nproc) true" "task.cpus after placing two workers" ;;
esac
echo ok
