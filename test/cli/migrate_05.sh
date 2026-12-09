# tools/migrate-0.5.py rewrites `math.max(` (and `min`, `clamp`) to the
# built-in and drops a `use std.math` nothing reads any more. It reads
# code only: a template's text is not code and its slots are, and text
# in triple quotes is not. It keeps the blank line after a `use` it
# drops unless that `use` led its program, says MANUAL where a program
# declares its own `max` (a module's, or a `sub`; not a type's method)
# or names `math.max` as a value, and changes nothing a second time.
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
use std.io
use std.math

sub main()
  print(math.max(1, 2))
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

out=$(python3 "$M" tree 2>&1) || fail "dry run: $out"
expect_has "$out" "MANUAL tree/sub.rig:7: \`math.min(\` stays" "a module's own sub min keeps math.min"
expect_has "$out" "MANUAL tree/value.rig:5: \`math.max\` as a value stays" "math.max as a value is flagged"
grep -q "MANUAL tree/method.rig" <<<"$out" && fail "a type's own method max hid the built-in: $out"
grep -q "math.max" tree/slot.rig || fail "the dry run changed a file"

python3 "$M" --apply tree >/dev/null 2>&1 || fail "apply"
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
cmp -s tree/slot.rig want-slot.rig || fail "a template's slot is code, its text is not: $(cat tree/slot.rig)"
cmp -s tree/block.rig want-block.rig || fail "text in triple quotes is not code: $(cat tree/block.rig)"
expect_eq "$(cat tree/blank.rig)" "$(printf 'use std.io\n\nsub main()\n  print(max(1, 2))')" "the blank line after the uses stays"
expect_eq "$(cat tree/method.rig | head -1)" "obj P: Ord" "a method max does not stop the rewrite"
grep -q "use std.math" tree/value.rig || fail "a use still read was dropped: $(cat tree/value.rig)"
for f in slot block blank method; do
    (cd tree && "$RIG" check $f.rig) >err.txt 2>&1 || fail "tree/$f.rig: $(cat err.txt)"
done

again=$(python3 "$M" tree 2>&1 | grep -v "^MANUAL")
expect_eq "$again" "0 files would change" "a second run changes nothing"
