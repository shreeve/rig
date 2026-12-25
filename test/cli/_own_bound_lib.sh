# What own_bound_1.sh to own_bound_5.sh share: `own_bound K`, part K of 5 of
# test/cli/_own_bound.py: every fifth of its 110 programs, each in all its
# 24 orders. The five are the whole of it, no sample.
source "$ROOT/test/cli/_lib.sh"

own_bound() {
    local out
    out=$(python3 "$ROOT/test/cli/_own_bound.py" "$RIG" --out "$RIG_OUT_DIR/own_bound" --part "$1/5") || fail $? "$out"
    expect_eq "$(tail -1 <<<"$out")" "own bound: 22 programs, 528 orders, 0 failures" "part $1"
}
