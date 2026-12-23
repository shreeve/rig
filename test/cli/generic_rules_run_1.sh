# The cells of generic_rules.sh that keep their rules, part 1 of 8: each
# program builds, runs sanitizer-clean, and reaches every cell's body.
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_generic_rules.py" "$RIG" --out "$RIG_OUT_DIR/generic_rules" run 1 8) || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "generic rules: 844 cells, 0 failures" "the grid"
