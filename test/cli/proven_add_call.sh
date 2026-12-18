# A debug build asserts each proven add (`addProven`, `verify_proofs`)
# inline, with no call: a range chain's cursor step is a proven add, and
# a call to `std.math.add` on every item made `(0..n).filter(f).count()`
# three times slower than its hand-written loop in a debug build.
source "$ROOT/test/cli/_lib.sh"

cat >main.rig <<'RIG'
use std.os

called fun chain_range(n: Int) -> Int
  (0..n).filter(|i| i % 3 == 0).count()

sub main()
  n = os.args().len * 10
  print(chain_range(n), chain_range(0))
RIG
rig build -o prog main.rig >out.txt 2>err.txt || fail $? "rig build: $(cat err.txt)"
expect_eq "$(./prog)" "4 0" "the program"
body=$(objdump -d --no-show-raw-insn prog | awk '/[<]_*__rig_main\.chain_range[>]:/ {f = 1; next} f && /^$/ {exit} f')
[[ -n $body ]] || fail $? "no __rig_main.chain_range in the program"
grep -q 'math\.add' <<<"$body" && fail "chain_range calls std.math.add: $body"
exit 0
