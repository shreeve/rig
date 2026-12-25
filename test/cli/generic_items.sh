# A signature that names an associated type, `M.Item`, is read at every
# call as the type the instance gives it, wherever the method's bound on
# `M` stands: 20 places the item stands in a signature, five of them a
# field declared as an item, declared in 11 ways, at 2 items that view a
# String and 2 that own what they hold, as one file and with all but the
# calls in an imported module (test/cli/_generic_items.py).
# timeout: 600
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_generic_items.py" "$RIG" --out "$RIG_OUT_DIR/generic_items") || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "generic items: 3360 cells, 0 failures" "the grid"
