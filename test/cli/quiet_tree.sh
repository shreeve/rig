# A check run only to learn something may rewrite the tree: a place read as
# `?x`, a chain as its loop, a closure padded with `_`. The rewrite stays
# though the check's facts go, so the check that is kept never says whether
# it wants it. Here a self-check build takes it back as well
# (RIG_SELF_CHECK_QUIET_TREE=undo-count, check/quiet.zig), the kept check
# makes each rewrite itself, and nothing may differ: every message of every
# case below, and the Zig and frames of those that are programs
# (tools/emit-equal --quiet-tree). A rewrite the kept check makes otherwise,
# or never makes, shows as a difference. The cases are every one of the
# suite's in which a quiet check rewrote something (2026-12-22, 43 of 14,171),
# each of which must still take one back, so a line that no longer tests
# anything fails; and three (`decided`) whose rewrite a quiet check decided,
# which taking it back once changed (`chainFnResult`'s padding, `madeBase`).
# timeout: 600
# cpus: 4
# memory: 4G
source "$ROOT/test/cli/_lib.sh"

list=$ROOT/test/cli/quiet_tree.txt
programs=() n=0
while IFS=$'\t' read -r path why; do
    [[ -z $path || $path == '#'* ]] && continue
    f=$RIG_TESTS/$path
    [[ -f $f ]] || fail "no case $path"
    kept=$("$RIG" check "$f" 2>&1); krc=$?
    undone=$(RIG_SELF_CHECK_QUIET_TREE=undo-count "$RIG" check "$f" 2>&1); urc=$?
    [[ $why == decided ]] || grep -q '^quiet-tree: taken back$' <<<"$undone" || fail "$path: no rewrite was taken back: is $RIG a self-check build, and does the line belong in quiet_tree.txt?"
    undone=$(grep -v '^quiet-tree: taken back$' <<<"$undone")
    [[ $krc -eq $urc ]] || fail "$path: exit $krc with the rewrites kept, $urc with them taken back: $undone"
    if [[ -n $why && $why != decided ]]; then
        # Its message may differ, and must: the line says why.
        [[ $kept != "$undone" ]] || fail "$path: the same message both ways now: drop its reason from quiet_tree.txt"
        [[ $(grep -c ': error: ' <<<"$kept") -eq $(grep -c ': error: ' <<<"$undone") ]] || fail "$path: more than a message differs"
    else
        [[ $kept == "$undone" ]] || fail "$path: $(diff <(echo "$kept") <(echo "$undone"))"
    fi
    [[ $krc -eq 0 ]] && programs+=("$f")
    n=$((n + 1))
done <"$list"
(( n >= 40 && ${#programs[@]} >= 15 )) || fail "only $n cases, ${#programs[@]} programs"

scratch=${RIG_OUT_DIR:?}/emit-equal-tmp
rm -rf -- "${scratch:?}"; mkdir -p "$scratch"
out=$(TMPDIR=$scratch python3 "$ROOT/tools/emit-equal" --quiet-tree -j 4 --rig "$RIG" "${programs[@]}" 2>&1) || fail $? "the Zig differs, or was not compared: $(tail -40 <<<"$out")"
expect_has "$out" "EQUAL" "the verdict"
echo "$n cases; $(tail -1 <<<"$out")"
