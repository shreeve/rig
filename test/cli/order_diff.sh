# timeout: 300
# A program's meaning never depends on where unrelated declarations stand,
# nor on how many there are: tools/order-diff.py checks a sample of the
# cases of test/rig ($RIG_TESTS), and programs of two modules made for it,
# again with unused types ahead, with their declarations reordered, with
# unused functions, an API, and an import added, and with the bounds of
# each in other orders (those run, too, with the sanitizer), and fails
# where a verdict, a message, or an output changes, unless test/order-known lists it, and on
# a listed one that no longer differs. A release's gates run it over every
# case (tools/release/run/order). The run fails, too, when `rig check`
# ends as no verdict does, when fewer programs than `floor` are judged or
# fewer than `moved` of them have a declaration to move, or when a compiler
# with a fault of one of these kinds passes (--self-test).
source "$ROOT/test/cli/_lib.sh"

floor=500
moved=200
python3 "$ROOT/tools/order-diff.py" --self-test || fail $? "order-diff misses a compiler with a fault it is for, or blames a sound one (above)"
[[ -d ${RIG_TESTS:-} ]] || fail $? "no \$RIG_TESTS"
python3 "$ROOT/tools/order-diff.py" --rig "$RIG" --tree "$RIG_TESTS" -j 1 --tmp "$RIG_OUT_DIR" --sample 1/40 --modules 1/6 --grid 1/5 --bounds 1/20 --most 4 --seeds 1 --floor "$floor" --moved-floor "$moved" || fail $? "a program's meaning hangs on what must not matter (above)"
