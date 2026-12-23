# The cells of generic_rules.sh that keep their rules, part 6 of 8: each
# program builds, runs sanitizer-clean, and reaches every cell's body.
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_generic_rules.py" "$RIG" --out "$RIG_OUT_DIR/generic_rules" run 6 8) || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "generic rules: 796 cells, 0 failures" "the grid"
