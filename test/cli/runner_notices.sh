# Ripsaw's notices are not deaths: a task that waited for memory or disk
# space and then gave its verdict keeps it (its exit code decides), and one
# Ripsaw ended at its time limit still has none. A `ripsaw` that prints the
# notices and runs the command stands for the pool, and refuses a compiler
# build, or a script marked `# disk: 512M`, that does not say what it
# writes (`--disk-need`); a `rig` whose `check` rejects every program with
# "no" stands for the compiler. On macOS the oracle's Trig job is not
# queued without TRIG, and the run says so.
source "$ROOT/test/cli/_lib.sh"

mkdir -p r/test/rig r/test/cli r/docs r/examples r/fake r/bin
git -C "$ROOT" show 5e327bfd3:test/rig.rip >"r/test/rig.rip"
printf '#!/bin/sh\nexit 0\n' >r/fake/zig
printf '#!/bin/sh\nexit 0\n' >r/bin/rig-oracle
cat >r/bin/rig <<'EOF2'
#!/bin/sh
[ "$1 $2" = "check --fixes=rules" ] && exit 0
[ "$1" = check ] && { echo "$2:1:1: error: no"; exit 1; }
exit 0
EOF2
cat >r/fake/ripsaw <<'EOF2'
#!/bin/bash
[[ " $* " == *" rig:build "* && " $* " != *" --disk-need "* ]] && { echo "a rig:build with no --disk-need: $*" >&2; exit 2; }
[[ " $* " == *"/big.sh "* && " $* " != *" --disk-need 512M "* ]] && { echo "big.sh with no --disk-need 512M: $*" >&2; exit 2; }
while [[ $1 != -- ]]; do shift; done; shift
echo "ripsaw: note: job 7 waits for memory: a task may need 8.0 GiB (--memory-need, else --memory-max)" >&2
echo "ripsaw: note: job 7 waits for disk space: a task may write 6.0 GiB (--disk-need)" >&2
[[ -e ${FAKE_LATE:-/nonexistent} && $* == *" check "* ]] && { echo "ripsaw: timeout" >&2; exit 124; }
"$@"
EOF2
# On Linux the runner puts tools/no-swap before a build it gives the pool;
# one that runs its command stands for it.
mkdir -p r/tools
printf '#!/bin/sh\nexec "$@"\n' >r/tools/no-swap
chmod +x r/fake/zig r/bin/rig r/bin/rig-oracle r/fake/ripsaw r/tools/no-swap
printf '# disk: 512M\nexit 0\n' >r/test/cli/big.sh
cat >r/test/rig/notice.rig.test <<'EOF2'
fail "rejected", "no"
  x
EOF2
notice() { (cd r && PATH="$PWD/fake:$PATH" RIPSAW_ACTIVE= RIG_UNIT_LAUNCHER="$PWD/fake/ripsaw run -l rig:t --" swarm test/rig.rip notice cli.big -q 2>&1); }
out=$(notice); expect_rc $? 0 "a case that waited for memory and disk space and was rejected as it must be: $out"
expect_has "$out" "waits for memory" "the memory notice is shown"
expect_has "$out" "waits for disk space" "the disk notice is shown"
touch r/late
out=$(FAKE_LATE="$PWD/r/late" notice); [[ $? != 0 ]] || fail $? "a case Ripsaw ended at its time limit passed: $out"
expect_has "$out" "1 died" "the late case has no verdict"
skip="oracle.trig: not run here (needs 48G; runs on burst, or set TRIG)"
out=$(cd r && env -u TRIG HOME="$PWD" PATH="$PWD/fake:$PATH" RIPSAW_ACTIVE= RIG_UNIT_LAUNCHER="$PWD/fake/ripsaw run -l rig:t --" swarm test/rig.rip oracle -q 2>&1)
n=$(grep -cxF "$skip" <<<"$out")
if [[ $(uname) == Darwin ]]; then
  [[ $n == 1 ]] || fail 1 "macOS with no TRIG: the oracle's Trig job is not named once ($n): $out"
else
  [[ $n == 0 ]] || fail 1 "Linux: the macOS line printed: $out"
fi
