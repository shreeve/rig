# tools/migrate-0.5.py rewrites `math.max(` (and `min`, `clamp`) to the
# built-in and drops a `use std.math` nothing reads any more. It reads
# code only: a template's text is not code and its slots are, and text
# in triple quotes is not. It keeps the blank line after a `use` it
# drops unless that `use` led its program, says MANUAL where a program
# declares its own `max` (a module's, or a `sub`; not a type's method)
# or names `math.max` as a value, and changes nothing a second time.
# Run by hand, with no ROOT, it works in a new temporary folder.
if [[ -z "${ROOT:-}" ]]; then
    ROOT=$(cd "$(dirname "$0")/../.." && pwd)
    RIG=${RIG:-$ROOT/bin/rig}
    cd "$(mktemp -d)" || exit 1
fi
# release-only: tools/migrate-* tools/rename-* src/fixits.zig
source "$ROOT/test/cli/_lib.sh"

M="$ROOT/tools/migrate-0.5.py"
mkdir -p tree
cat >tree/slot.rig <<'EOF'
use std.math

sub main()
  a = 1
  print(`it's {math.max(a, 2)}`)
EOF
cat >tree/block.rig <<'EOF'
use std.math

sub main()
  doc = """
    call math.max(a, b) here
    """
  print(doc, math.min(1, 2))
EOF
cat >tree/blank.rig <<'EOF'
use std.os
use std.math

sub main()
  print(math.max(1, 2), os.args().len > 0)
EOF
cat >tree/method.rig <<'EOF'
use std.math

obj P: Ord
  n: Int

  fun max(?@, o: ?P) -> Int
    1

sub main()
  print(math.max(1, 2))
EOF
cat >tree/sub.rig <<'EOF'
use std.math

sub min(a: Int)
  print(a)

sub main()
  min(math.min(1, 2))
EOF
cat >tree/value.rig <<'EOF'
use std.math

sub main()
  print(math.min(1, 2), math.PI)
  f = math.max
EOF

out=$(python3 "$M" tree 2>&1) || fail $? "dry run: $out"
expect_has "$out" "MANUAL tree/sub.rig:7: \`math.min(\` stays" "a module's own sub min keeps math.min"
expect_has "$out" "MANUAL tree/value.rig:5: \`math.max\` as a value stays" "math.max as a value is flagged"
grep -q "MANUAL tree/method.rig" <<<"$out" && fail "a type's own method max hid the built-in: $out"
grep -q "math.max" tree/slot.rig || fail $? "the dry run changed a file"

python3 "$M" --apply tree >/dev/null 2>&1 || fail $? "apply"
cat >want-slot.rig <<'EOF'
sub main()
  a = 1
  print(`it's {max(a, 2)}`)
EOF
cat >want-block.rig <<'EOF'
sub main()
  doc = """
    call math.max(a, b) here
    """
  print(doc, min(1, 2))
EOF
cmp -s tree/slot.rig want-slot.rig || fail $? "a template's slot is code, its text is not: $(cat tree/slot.rig)"
cmp -s tree/block.rig want-block.rig || fail $? "text in triple quotes is not code: $(cat tree/block.rig)"
expect_eq "$(cat tree/blank.rig)" "$(printf 'use std.os\n\nsub main()\n  print(max(1, 2), os.args().len > 0)')" "the blank line after the uses stays"
expect_eq "$(cat tree/method.rig | head -1)" "obj P: Ord" "a method max does not stop the rewrite"
grep -q "use std.math" tree/value.rig || fail $? "a use still read was dropped: $(cat tree/value.rig)"
for f in slot block blank method; do
    (cd tree && "$RIG" check $f.rig) >err.txt 2>&1 || fail $? "tree/$f.rig: $(cat err.txt)"
done

again=$(python3 "$M" tree 2>&1 | grep -v "^MANUAL")
expect_eq "$again" "0 files would change" "a second run changes nothing"

# Every block arm takes `=>`: the script puts ` =>` after the pattern
# (and its guard, before a comment) of each arm whose block is below it,
# in a `.rig` file, a `.rig.test` case, and a Markdown `rig` block,
# indented or not. It reads Rig's tokens, so text in a string, a text
# block, a template, or a comment is left as it is; a line the lexer
# rejects is read as blank, with a MANUAL line where it may be an arm.
mkdir -p arms
cat >arms/arms.rig <<'EOF'
enum Sh
  pair(a: Int, b: Int)
  nil

fun f(s: Sh, k: Int) -> Int
  match s  # match s
    .pair(:a,
      :b)
      a + b
    .nil if k > 0  # note
      match k
        1, 2
          3
        _ => 0
    .nil => match k
      1
        0
      _ => 1

sub main()
  doc = """
    match s
      .nil
        no
    """
  print(doc.len > 0, `match {doc.len}`, "x\n  .y")
  print(f(.nil, 1), f(.pair(a: 1, b: 2), 0), f(.nil, 0))
EOF
cat >want-arms.rig <<'EOF'
enum Sh
  pair(a: Int, b: Int)
  nil

fun f(s: Sh, k: Int) -> Int
  match s  # match s
    .pair(:a,
      :b) =>
      a + b
    .nil if k > 0 =>  # note
      match k
        1, 2 =>
          3
        _ => 0
    .nil => match k
      1 =>
        0
      _ => 1

sub main()
  doc = """
    match s
      .nil
        no
    """
  print(doc.len > 0, `match {doc.len}`, "x\n  .y")
  print(f(.nil, 1), f(.pair(a: 1, b: 2), 0), f(.nil, 0))
EOF
cat >arms/doc.md <<'EOF'
Prose: `match x` and its arms stay.

```rig
sub main()
  match 1
    1
      print("one")
    _ => print(2)
```

- An excerpt, indented:

  ```rig fragment
    match 2
      2
        pass
      _ => pass
  ```

```zig
switch (x) {
    1 => {},
}
```
EOF
cat >arms/cases.rig.test <<'EOF'
# Cases.

test "one", '''
  match
  1
'''
  print("match")
  match 1
    1
      print(1)
    _ => print(2)

fail "two", "unexpected"
  match 2
    _
      $bad
EOF
out=$(python3 "$M" arms 2>&1) || fail $? "arms dry run: $out"
expect_has "$out" "3 files would change" "the arms dry run"
cmp -s arms/arms.rig want-arms.rig && fail "the arms dry run changed a file"
python3 "$M" --apply arms >out.txt 2>&1 || fail $? "arms apply: $(cat out.txt)"
cmp -s arms/arms.rig want-arms.rig || fail $? "the arms of a .rig file: $(diff arms/arms.rig want-arms.rig)"
(cd arms && "$RIG" run arms.rig) >run.txt 2>&1 || fail $? "arms.rig: $(cat run.txt)"
expect_eq "$(cat run.txt)" "true match 21 x
  .y
3 3 1" "the migrated program runs"
doc=$(cat arms/doc.md)
expect_has "$doc" "Prose: \`match x\` and its arms stay." "prose"
expect_has "$doc" $'  match 1\n    1 =>\n      print("one")' "a doc's block"
expect_has "$doc" $'    match 2\n      2 =>\n        pass' "an indented block"
cases=$(cat arms/cases.rig.test)
expect_has "$cases" $'\'\'\'\n  match\n  1\n\'\'\'' "a case's result"
expect_has "$cases" $'    1 =>\n      print(1)' "a case"
expect_has "$cases" $'    _ =>\n      $bad' "a case the lexer rejects below its arm"
again=$(python3 "$M" arms 2>&1)
expect_eq "$again" "0 files would change" "a second run over the arms changes nothing"

# A line the lexer rejects is never written into: the script leaves it
# as it is and names it in a MANUAL line, whether or not it already had
# its `=>` (`.c` here). A file the lexer cannot read past a line gets a
# MANUAL line there, for the arms below it.
mkdir -p bad
printf 'sub main()\n  k = 1\n  match k\n    `odd`\n      pass\n    .b if `x`\n      pass\n    `odd`  # was: n =>\n      pass\n    1 if $x\n      pass\n    _ => pass\n' >bad/rejected.rig
cp bad/rejected.rig want-rejected.rig
cat >bad/dedent.rig <<'EOF'
sub main()
  if true
      x = 1
    y = 2
  match 3
    0
      print(0)
    _ => pass
EOF
cp bad/dedent.rig want-dedent.rig
out=$(python3 "$M" --apply bad 2>&1)
for l in 4 6 8 10; do
    expect_has "$out" "MANUAL bad/rejected.rig:$l: " "rejected line $l is named"
done
expect_has "$out" "MANUAL bad/dedent.rig:4: " "the line the lexer stops at is named"
cmp -s bad/rejected.rig want-rejected.rig || fail $? "a rejected line was written into: $(diff bad/rejected.rig want-rejected.rig)"
cmp -s bad/dedent.rig want-dedent.rig || fail $? "a file past a lexer stop changed: $(diff bad/dedent.rig want-dedent.rig)"
python3 "$M" --apply bad >/dev/null 2>&1
cmp -s bad/rejected.rig want-rejected.rig || fail $? "a second run wrote into a rejected line: $(diff bad/rejected.rig want-rejected.rig)"

# A closure laid out in a match's subject is not its arm list: the arms
# are the block at the `match` line's own depth.
mkdir -p closure
cat >closure/subject.rig <<'EOF'
fun pick(f: ?fun(Int) -> Int) -> Int
  f(1)

sub main()
  match pick(|x|
    if x > 0
      print("pos")
    x + 1
  )
    2
      print("two")
    _ => pass
EOF
python3 "$M" --apply closure >out.txt 2>&1 || fail $? "closure: $(cat out.txt)"
expect_has "$(cat closure/subject.rig)" $'    if x > 0\n' "the closure's if"
expect_has "$(cat closure/subject.rig)" $'    2 =>\n      print("two")' "the arm after the subject"
(cd closure && "$RIG" run subject.rig) >run.txt 2>&1 || fail $? "closure/subject.rig: $(cat run.txt)"
expect_eq "$(cat run.txt)" $'pos\ntwo' "the migrated subject runs"

# A `match` in a closure in another match's subject opens its own arms.
cat >closure/nested.rig <<'EOF'
fun pick(f: ?fun(Int) -> Int) -> Int
  f(1)

sub main()
  match pick(|x|
    match x
      1
        print("one")
      _ => pass
    x + 1
  )
    2
      print("two")
    _ => pass
EOF
python3 "$M" --apply closure >out.txt 2>&1 || fail $? "nested: $(cat out.txt)"
expect_has "$(cat closure/nested.rig)" $'      1 =>\n        print("one")' "the inner match's arm"
expect_has "$(cat closure/nested.rig)" $'    2 =>\n      print("two")' "the outer match's arm"
(cd closure && "$RIG" run nested.rig) >run.txt 2>&1 || fail $? "closure/nested.rig: $(cat run.txt)"
expect_eq "$(cat run.txt)" $'one\ntwo' "the migrated nested match runs"

# A `rig` with no `tokens` command stops the script, rather than reading
# no arms.
printf '#!/bin/sh\necho "unknown command: $1" >&2\nexit 2\n' >fake-rig
chmod +x fake-rig
RIG="$PWD/fake-rig" python3 "$M" closure >out.txt 2>&1 && fail "a rig with no tokens command passed: $(cat out.txt)"
expect_has "$(cat out.txt)" "rig tokens" "the failure names the command"
