# What projection_emit.sh and projection_emit_trig.sh share:
# `compare_emit ROOT...`, tools/emit-equal over those roots (or
# `--trig DIR`), which must report no difference but those listed in
# test/cli/projection_emit.allow.
source "$ROOT/test/cli/_lib.sh"

compare_emit() {
    # emit-equal's scratch (GBs for Trig) goes under this script's output
    # directory, so a run that is killed (a memory cap's SIGKILL leaves no trap
    # to run) leaves it there for the next run to clear, not in the TMPDIR.
    scratch=${RIG_OUT_DIR:?}/emit-equal-tmp
    rm -rf -- "${scratch:?}"; mkdir -p "$scratch"
    out=$(TMPDIR=$scratch python3 "$ROOT/tools/emit-equal" -j 4 --rig "$RIG" --allow "$ROOT/test/cli/projection_emit.allow" \
        "$@" 2>&1)
    rc=$?
    echo "$out" | tail -40
    [[ $rc -eq 0 ]] || fail $? "rule on and off emit differently (above)"
    expect_has "$out" "EQUAL" "the verdict"
}
