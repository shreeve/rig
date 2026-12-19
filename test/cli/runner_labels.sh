# Each case the runner gives Ripsaw names itself in its label, so
# `ripsaw status` and `ripsaw history` show which case a task is: a
# launcher's `-l rig:t` becomes `-l rig:t/JOB`, JOB the case's job in
# .swarm (`notice.000`, `cli.small`). A launcher that sets
# `--max-label` shares its label on purpose, so its label stays as given.
source "$ROOT/test/cli/_lib.sh"

mkdir -p r/test/rig r/test/cli r/docs r/examples r/fake r/bin r/tools
cp "$ROOT/test/rig.rip" r/test/
printf '#!/bin/sh\nexit 0\n' >r/fake/zig
printf '#!/bin/sh\nexit 0\n' >r/bin/rig-oracle
cat >r/bin/rig <<'EOF2'
#!/bin/sh
[ "$1 $2" = "check --fixes=rules" ] && exit 0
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
expect_has "$log" "-l rig:t/notice.000 " "a test file's case names its job in its label"
expect_has "$log" "-l rig:t/cli.small " "a script names its job in its label"
grep -q -- "-l rig:t " <<<"$log" && fail "a case kept the bare label: $log"
# On Linux a unit job needs 2560M and is capped at 4G (the cap stays the limit).
[[ $(uname) = Linux ]] && expect_has "$log" "--memory-need 2560M --memory-max 4G" "a unit job states its need and keeps its cap"

out=$(run two "-l rig:t --max-label 3"); expect_rc $? 0 "the cases pass under a label limit: $out"
log=$(cat two.log)
expect_has "$log" "-l rig:t --max-label 3 " "a label under --max-label stays shared"
grep -q -- "rig:t/" <<<"$log" && fail "a label under --max-label was renamed: $log"
exit 0
