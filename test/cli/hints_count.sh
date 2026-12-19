# The ratchet on the fixes the hints check cannot try (test/hints.py
# --count): over every rejected program of the mirror ($RIG_TESTS) and of
# the docs' reject blocks beside it (doc-reject), the fixes it cannot place
# and those that are no one edit match the record in test/hints-allow. A
# count above its record fails, as does one below it, so that a change
# that places more lowers the record with it.
# cpus: 4
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

[[ -d $RIG_TESTS/../doc-reject ]] || fail 1 "no doc-reject beside \$RIG_TESTS"

HINTS_JOBS=4 python3 "$ROOT/test/hints.py" "$RIG" --count "$RIG_TESTS/reject,$RIG_TESTS/../doc-reject" >out.txt 2>&1 ||
    fail $? "$(grep -m1 '^FAIL\|Error' out.txt || tail -1 out.txt)"

# A count above its record fails: one program whose fix is no one edit,
# against a record of none.
mkdir -p tree/never
cat >tree/never/a.rig <<'RIG'
fun fail(msg: ?String) -> Never
  panic(msg)

sub main()
  x = fail("a")
  print(x)
RIG
echo '# record: unplaced 0, none 0' >record
python3 "$ROOT/test/hints.py" "$RIG" --count tree --record record >above.txt 2>&1
expect_rc $? 1 "a count above its record"
expect_has "$(cat above.txt)" "FAIL none: 1, above the record, 0" "the count above its record"
echo '# record: unplaced 0, none 1' >record
python3 "$ROOT/test/hints.py" "$RIG" --count tree --record record >even.txt 2>&1 ||
    fail $? "a count at its record: $(cat even.txt)"
