# What projection_emit.sh and projection_emit_trig.sh share:
# `compare_emit ROOT...`, tools/emit-equal over those roots (or
# `--trig DIR`), which must report no difference but those listed in
# test/cli/projection_emit.allow.
source "$ROOT/test/cli/_lib.sh"

compare_emit() {
    # emit-equal's scratch (11 GB for projection_emit.sh) goes under this script's output
    # directory, so a run that is killed (a memory cap's SIGKILL leaves no trap
    # to run) leaves it there for the next run to clear, not in the TMPDIR.
    scratch=${RIG_OUT_DIR:?}/emit-equal-tmp
    rm -rf -- "${scratch:?}"; mkdir -p "$scratch"
    out=$(TMPDIR=$scratch python3 "$ROOT/tools/emit-equal" -j 4 --rig "$RIG" --allow "$ROOT/test/cli/projection_emit.allow" \
        "$@" 2>&1)
    rc=$?
    echo "$out" | tail -40
    # Only its own verdict says the Zig differs: a full disk or a fault of
    # emit-equal's own is a comparison that did not finish.
    if [[ $rc -eq 1 ]] && grep -qE '^emit-equal: .* [0-9]+ differences$' <<<"$out"; then
        fail "rule on and off emit differently (above)"
    fi
    [[ $rc -eq 0 ]] || fail "$rc" "emit-equal did not finish, so nothing says the Zig differs (exit $rc): $(grep '^emit-equal: ' <<<"$out" | tail -1)"
    expect_has "$out" "EQUAL" "the verdict"
}
