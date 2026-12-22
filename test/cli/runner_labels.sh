# Each case the runner gives Ripsaw names its run, so `ripsaw status` and
# `ripsaw history` show which case a task is: a launcher's `-l rig:t`
# becomes `-l rig:t --name JOB`, JOB the case's job in .swarm
# (`notice.000`, `cli.small`), and the job rig:t stays shared so Ripsaw
# learns one memory need for it. A launcher that sets `--max-label` gets
# no name. With the default launcher (RIG_UNIT_LAUNCHER unset) a pack's
# build and a concurrency case's program are jobs of their own, rig:pack
# and rig:wait.
source "$ROOT/test/cli/_lib.sh"

mkdir -p r/test/rig r/test/cli r/docs r/examples r/fake r/bin r/tools
cp "$ROOT/test/rig.rip" r/test/
printf '#!/bin/sh\nexit 0\n' >r/fake/zig
printf '#!/bin/sh\nexit 0\n' >r/bin/rig-oracle
cat >r/bin/rig <<'EOF2'
#!/bin/sh
[ "$1 $2" = "check --fixes=rules" ] && exit 0
if [ "$1 $2" = "batch build" ]; then
  shift 2
  while [ "${1#--}" != "$1" ]; do shift; done
  dir=$1; shift; n=0
  mkdir -p "$dir/bin"; : >"$dir/programs"
  for f; do printf '%s\t%s\n' "$n" "$f" >>"$dir/programs"; n=$((n + 1)); done
  exit 0
fi
[ "$1 $2" = "batch run" ] && { echo ok; exit 0; }
[ "$1" = check ] && { echo "$2:1:1: error: no"; exit 1; }
exit 0
EOF2
# The stand-in pool writes each submission's options, one line each.
cat >r/fake/ripsaw <<'EOF2'
#!/bin/bash
shift
opts=()
while [[ $1 != -- ]]; do opts+=("$1"); shift; done; shift
echo "${opts[*]}" >>"$RIPSAW_LOG"
"$@"
EOF2
printf '#!/bin/sh\nexec "$@"\n' >r/tools/no-swap
chmod +x r/fake/zig r/bin/rig r/bin/rig-oracle r/fake/ripsaw r/tools/no-swap
printf 'exit 0\n' >r/test/cli/small.sh
cat >r/test/rig/notice.rig.test <<'EOF2'
fail "rejected", "no"
  x
EOF2
run() { (cd r && PATH="$PWD/fake:$PATH" RIPSAW_ACTIVE= RIPSAW_LOG="$PWD/../$1.log" RIG_UNIT_LAUNCHER="$PWD/fake/ripsaw run $2 --" swarm test/rig.rip notice cli.small -q 2>&1); }

out=$(run one "-l rig:t"); expect_rc $? 0 "the cases pass: $out"
log=$(cat one.log)
expect_has "$log" "-l rig:t --name notice.000 " "a test file's case names its run"
expect_has "$log" "-l rig:t --name cli.small " "a script names its run"
grep -q -- "rig:t/" <<<"$log" && fail "a case made a job of its own: $log"

out=$(run two "-l rig:t --max-label 3"); expect_rc $? 0 "the cases pass under a label limit: $out"
log=$(cat two.log)
expect_has "$log" "-l rig:t --max-label 3 " "a label under --max-label stays shared"
grep -q -- "--name" <<<"$log" && fail "a run under --max-label was named: $log"

# The default launcher: a cold pack build, a concurrency case's program,
# and a case of another area, each in its own job.
for a in concurrency-nap plain; do printf 'test "naps", "ok"\n  print("ok")\n' >"r/test/rig/$a.rig.test"; done
out=$(cd r && unset RIG_UNIT_LAUNCHER && PATH="$PWD/fake:$PATH" RIPSAW_ACTIVE= RIPSAW_LOG="$PWD/../three.log" RIG_BUILD_STORE="$PWD/../store" swarm test/rig.rip notice concurrency-nap plain -q 2>&1)
expect_rc $? 0 "the cases pass under the default launcher: $out"
log=$(cat three.log)
expect_has "$log" "-j rig:wait --name concurrency-nap.000 --max-job 200 " "a concurrency case's program is a rig:wait"
expect_has "$log" "-l rig:unit --name plain.000 " "another case's program is a rig:unit"
expect_has "$log" "-l rig:unit --name notice.000 " "a check is a rig:unit"
expect_has "$log" "-j rig:pack --name build.zig." "a pack's build is a rig:pack"
grep -q -- "rig:unit --name build.zig" <<<"$log" && fail "a pack's build ran as a rig:unit: $log"
[[ $(uname) != Linux ]] || expect_has "$(grep rig:pack <<<"$log")" "--memory-need 1G " "a pack's build needs 1G until Ripsaw learns it"
exit 0
