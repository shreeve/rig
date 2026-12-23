# What a program means never depends on how many types stand before its own:
# 47 answers about types whose fields are in other modules, each at 121
# numberings, so that each pair of their types has one number at some point
# (test/cli/_same_number.py).
# timeout: 600
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_same_number.py" "$RIG" --out "$RIG_OUT_DIR/same_number") || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "same number: 121 numberings, 5687 answers, 0 failures" "the sweep"
