# A generic body is checked at every type a program uses it at, however the
# program reaches it: 15 ways to reach a method (a bound, an API object, an
# operator, `for`, a default, an associated type, a closure, ...), each
# inside each other, down to a generic function that is unsafe at the
# cell's type or safe at it. 223 cells, built as four programs of each:
# `rig check` must refuse every unsafe cell, and the safe programs must
# build and run sanitizer-clean (test/cli/_generic_ways.py).
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_generic_ways.py" "$RIG" --out "$RIG_OUT_DIR/generic_ways") || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "generic ways: 223 cells, 0 failures" "the grid"
