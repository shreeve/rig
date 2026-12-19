# The ratchet on the fixes the hints check cannot try (test/hints.py
# --count): over every rejected program of the mirror ($RIG_TESTS) and of
# the docs' reject blocks beside it (doc-reject), the fixes it cannot place,
# those that are no one edit, and the templates match the record in
# test/hints-allow. A count above its record fails, as does one below it,
# so that a change that places more lowers the record with it. Then the
# gate's own faults: a count over its record, an allowlist line out of its
# form, a stale line, and rig crashing on a fixed program each fail.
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
echo '# record: unplaced 0, none 0, template 0' >allow
python3 "$ROOT/test/hints.py" "$RIG" --count tree --allow allow >above.txt 2>&1
expect_rc $? 1 "a count above its record"
expect_has "$(cat above.txt)" "FAIL none: 1, above the record, 0" "the count above its record"
echo '# record: unplaced 0, none 1, template 0' >allow
python3 "$ROOT/test/hints.py" "$RIG" --count tree --allow allow >even.txt 2>&1 ||
    fail $? "a count at its record: $(cat even.txt)"

# A template, a placeholder the program does not have (`T`), is counted.
mkdir -p tree/generic
cat >tree/generic/a.rig <<'RIG'
obj Wrap[T]
  v: T

sub show(w: Wrap)
  print(w.v)

sub main()
  show(Wrap(v: 1))
RIG
python3 "$ROOT/test/hints.py" "$RIG" --count tree --allow allow >template.txt 2>&1
expect_rc $? 1 "a template above its record"
expect_has "$(cat template.txt)" "FAIL template: 1, above the record, 0" "the template count"
rm -r tree/generic

# A line of the allowlist out of its form fails: one with no class, one
# with no reason, and one listed twice.
tab=$'\t'
for bad in "c: x${tab}a - 1${tab}no class here" "c: x${tab}a - 1${tab}hint: " \
           "c: x${tab}a - 1${tab}hint: twice"$'\n'"c: x${tab}a - 1${tab}tool: twice"; do
    printf '# record: unplaced 0, none 1, template 0\n%s\n' "$bad" >allow
    python3 "$ROOT/test/hints.py" "$RIG" --count tree --allow allow >form.txt 2>&1
    expect_rc $? 1 "an allowlist line out of its form: $bad"
    expect_has "$(cat form.txt)" "FAIL allow:" "the line out of its form, named"
done

# A program whose one hint compiles, applied by its case's name.
cat >spaced.rig <<'RIG'
sub main()
  a = 3
  print(a -1)
RIG
python3 "$ROOT/test/hints.py" "$RIG" spaced.rig --case "c: spaced" --allow /dev/null >ok.txt 2>&1 ||
    fail $? "the spacing hints compile: $(cat ok.txt)"

# A line for a fix that compiles now is stale, and fails.
printf 'c: spaced\ta - 1\thint: once wrong\n' >allow
python3 "$ROOT/test/hints.py" "$RIG" spaced.rig --case "c: spaced" --allow allow >stale.txt 2>&1
expect_rc $? 1 "a stale allowlist line"
expect_has "$(cat stale.txt)" "is not wrong now: remove this line" "the stale line, named"

# rig crashing on the fixed program fails the hint; it is never exposed.
cat >crashing <<SH
#!/bin/sh
case "\$*" in *rig-hints-*) echo "thread 1 panic: reached unreachable code" >&2; exit 134 ;; esac
exec "$RIG" "\$@"
SH
chmod +x crashing
python3 "$ROOT/test/hints.py" ./crashing spaced.rig --case "c: spaced" --allow /dev/null >crash.txt 2>&1
expect_rc $? 1 "rig crashing on a fixed program"
expect_has "$(cat crash.txt)" "crashes rig: exit 134" "the crash, named"

# A move the fix makes, of a name the program uses after it, is the
# fix's own error: wrong, not exposed.
cat >moved.rig <<'RIG'
obj P
  x: Int

sub main()
  b = ^P(x: 1)
  c = b
  print(c.x, b.x)
RIG
python3 "$ROOT/test/hints.py" "$RIG" moved.rig --case "c: moved" --allow /dev/null >moved.txt 2>&1
expect_rc $? 1 "a move the fix makes, used after"
expect_has "$(cat moved.txt)" "use of \`b\` after move" "the use after the fix's move"
