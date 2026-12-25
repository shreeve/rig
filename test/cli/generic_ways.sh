# A generic body is checked at every type a program uses it at, however the
# program reaches it: 20 ways to reach a method (a bound, an API object, an
# operator, `for`, a default, an associated type, a closure, ...), each
# inside each other, down to a generic function that breaks an ownership
# rule at the cell's type, asks of it what it does not give (a `Table`'s
# element, a `*Frozen` value, a task's argument), or is safe at it. 398
# cells of each: `rig check` must refuse every one but the safe, which
# must build, run sanitizer-clean, and run each cell's own body as often as
# its ways reach it (test/cli/_generic_ways.py).
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_generic_ways.py" "$RIG" --out "$RIG_OUT_DIR/generic_ways") || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "generic ways: 398 cells, 0 failures" "the grid"
