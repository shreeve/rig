# timeout: 300
# A generic body keeps what its view instance keeps: tools/generic-diff.py
# copies each generic function and object of test/rig's cases
# ($RIG_TESTS) with its type parameters written as a view (`?String`, or
# an object holding one), and fails on a program the compiler accepts
# whose copy it refuses, unless test/oracle/generic-diff lists it, and
# on a listed one no longer flagged. The run fails, too, when fewer
# programs than `floor`, or methods under bounds than `bounds_floor`, are
# judged, or more programs than `untyped`, or declarations than
# `untyped_decls`, have no copy that type-checks, so a tool that judges
# less cannot pass it. Both floors are what is judged today: a change that
# takes a program out of test/rig lowers them with it, and one that adds
# programs raises them.
source "$ROOT/test/cli/_lib.sh"

floor=2533
bounds_floor=337
untyped=95
untyped_decls=278
python3 "$ROOT/tools/generic-diff.py" --self-test || fail $? "generic-diff excuses a copy it should not (above)"
[[ -d ${RIG_TESTS:-} ]] || fail $? "no \$RIG_TESTS"
python3 "$ROOT/tools/generic-diff.py" --rig "$RIG" --tree "$RIG_TESTS" -j 1 --floor "$floor" --bounds-floor "$bounds_floor" --most-untyped "$untyped" --most-untyped-decls "$untyped_decls" || fail $? "a generic body keeps less than its view instance (above)"
