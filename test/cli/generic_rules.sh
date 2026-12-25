# What a generic body asks of a type is asked of every type a program uses
# it at, whatever holds the body and however the program reaches it: 20
# rules (a `*Frozen` value holds only data that never changes, a task takes
# no owned closure, a task that can fail is not dropped with its error, a
# literal fits, ...), each broken in the body itself, of
# 29 kinds of body (a type's own method, an addition's, a default's, a
# closure in one, `eq`, a method under bounds of its own, ...), each
# reached in 14 ways. `rig check` must refuse every cell in its rule's own
# words, and accept each at a type that keeps the rule, as one file and
# with all but the cells in an imported module (test/cli/_generic_rules.py).
# generic_rules_run_N.sh run the safe ones.
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

out=$(python3 "$ROOT/test/cli/_generic_rules.py" "$RIG" --out "$RIG_OUT_DIR/generic_rules" check) || fail $? "$out"
expect_eq "$(tail -1 <<<"$out")" "generic rules: 6672 cells, 0 failures" "the grid"
