# tools/emit-equal tells "the Zig differs" (exit 1, `N differences`) from
# "the comparison did not finish" (exit 2, `did not finish`): a full disk,
# a rig that a signal ended, or a fault of its own. A full disk once read
# as a difference, and one that stopped every package as EQUAL. A stand-in
# rig plays each; projection_emit.sh and projection_emit_trig.sh report
# through the same `compare_emit`.
source "$ROOT/test/cli/_projection_emit_lib.sh"

cat >rig-stub <<'SH'
#!/bin/bash
# As a rig with a rule-off mode answers emit-equal's first question.
[[ $1 == check && $RIG_SELF_CHECK_PROJECTION == 0 && ${*: -1} == */needs_rule.rig && $PLAY != no-off ]] && exit 1
if [[ $1 == check ]]; then echo "== main"; echo "1:1 main ops=1 bytes=1 reach=1"; exit 0; fi
case $PLAY in
  full) echo "error: cannot write \`$RIG_OUT_DIR/rig/runtime.zig\`: NoSpaceLeft" >&2; exit 1 ;;
  full-off) [[ $RIG_SELF_CHECK_PROJECTION == 0 ]] && { echo "error: cannot write \`$RIG_OUT_DIR/x.zig\`: NoSpaceLeft" >&2; exit 1; } ;;
  killed) kill -KILL $$ ;;
  on-only) [[ $RIG_SELF_CHECK_PROJECTION == 0 ]] && { echo "a.rig:1:1: error: needs its \`?\`" >&2; exit 1; } ;;
esac
n=1; [[ $PLAY == differ && $RIG_SELF_CHECK_PROJECTION == 0 ]] && n=2
echo "pub fn main() void { _ = $n; }" >"$RIG_OUT_DIR/__rig_main.zig"
exit 1
SH
chmod +x rig-stub
printf 'sub main()\n  print(1)\n' >a.rig

# play <case> <exit status> <text of compare_emit's report>
play() {
    local got rc
    got=$(export PLAY=$1 RIG=$PWD/rig-stub RIG_OUT_DIR=$PWD/out; mkdir -p "$RIG_OUT_DIR"; compare_emit a.rig)
    rc=$?
    expect_rc "$rc" "$2" "$1: $got"
    expect_has "$got" "$3" "$1"
}
play equal 0 "2 packages compared"
play differ 1 "FAIL: rule on and off emit differently"
play on-only 1 "a.rig: checks only with the rule on, so it was not compared"
play full 1 "FAIL: emit-equal did not finish, so nothing says the Zig differs (exit 2): emit-equal: did not finish: rig build"
play full-off 1 "NoSpaceLeft"
play killed 1 "ended by signal 9"
# A rig with no rule-off mode would be compared with itself.
play no-off 1 "has no rule-off mode"

# A program that only the rule on checks passes when it is listed, and a
# line for one that both modes check is stale.
for c in "on-only 0 2 check only with the rule on" "equal 1 lists 2 packages that only the rule on writes; 0 are"; do
    read -r p want says <<<"$c"
    printf 'a.rig\t-\trule-on-only\t2\twhy\n' >listed
    got=$(PLAY=$p python3 "$ROOT/tools/emit-equal" --rig "$PWD/rig-stub" --allow listed a.rig 2>&1)
    expect_rc $? "$want" "$p, listed: $got"
    expect_has "$got" "$says" "$p, listed"
done

# A fault of its own: no room for its scratch folder.
got=$(python3 -c '
import runpy, sys, tempfile
def full(*a, **k): raise OSError(28, "No space left on device")
tempfile.mkdtemp = full
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")' "$ROOT/tools/emit-equal" --rig "$PWD/rig-stub" a.rig 2>&1)
expect_rc $? 2 "a full scratch disk: $got"
expect_has "$got" "emit-equal: did not finish: OSError" "a full scratch disk"
