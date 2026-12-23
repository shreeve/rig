# A type parameter whose bounds reach two APIs that each declare an `Item`
# (`M: Mk + Mj`) is judged as under the one bound the type it names has:
# 16 bodies that copy a `Q[M]` or put it where no view is tracked, and at 5
# items 6 that keep one and 3 that ask `$plain` of it, under 4 bounds, as
# one file and with the bodies in an imported module
# (test/cli/_two_items.py).
# timeout: 600
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_two_items.py" "$RIG" --out "$RIG_OUT_DIR/two_items") || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "two items: 488 cells, 0 failures" "the grid"
