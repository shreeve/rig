# timeout: 300
# A program's meaning never depends on where unrelated declarations stand,
# part 1 of 3 of the sample (_order_diff_lib.sh);
# and tools/order-diff.py finds each fault it is for (--self-test), in the
# part whose program shows it.
source "$ROOT/test/cli/_order_diff_lib.sh"

python3 "$ROOT/tools/order-diff.py" --self-test || fail $? "order-diff misses a compiler with a fault it is for, or blames a sound one (above)"
order_diff 1
