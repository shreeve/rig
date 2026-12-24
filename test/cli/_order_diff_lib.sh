# What order_diff_1.sh to order_diff_3.sh share: `order_diff K`, part K of 3
# of one sample. A program's meaning never depends on where unrelated
# declarations stand, nor on how many there are: tools/order-diff.py checks
# a sample of the cases of test/rig ($RIG_TESTS), and programs of two modules
# made for it, again with unused types ahead, with their declarations
# reordered, with unused functions, an API, and an import added, and with the
# bounds of each in other orders (those run, too, with the sanitizer), and
# fails where a verdict, a message, or an output changes, unless
# test/order-known lists it, and on a listed one that no longer differs. A
# release's gates run it over every case (tools/release/run/order). The run
# fails, too, when `rig check` ends as no verdict does, or when fewer programs
# than `floor` are judged or fewer than `moved` of them have a declaration to
# move, in each part.
source "$ROOT/test/cli/_lib.sh"

floor=170
moved=70
order_diff() {
    [[ -d ${RIG_TESTS:-} ]] || fail $? "no \$RIG_TESTS"
    python3 "$ROOT/tools/order-diff.py" --rig "$RIG" --tree "$RIG_TESTS" -j 1 --tmp "$RIG_OUT_DIR" --sample 1/40 --modules 1/6 --grid 1/5 --bounds 1/20 --most 4 --seeds 1 --part "$1/3" --floor "$floor" --moved-floor "$moved" || fail $? "a program's meaning hangs on what must not matter (above)"
}
