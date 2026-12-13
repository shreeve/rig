# A diagnostic is `file:line:col: error: message` at the start of the
# node it is about (keywords and sigils included), then the source line
# with the node's span underlined on it. A module with type errors is
# not checked for ownership.
source "$ROOT/test/cli/_lib.sh"

cat >spans.rig <<'EOF'
fun pick(n: Int) -> Int
  if n > 0
    return
  n

sub main()
  s = String("a")
  t = <s
  x = *(*(1))
  print(pick(1), x, t)
  print(s)
EOF
"$RIG" check spans.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a rejected program"
expect_eq "$(cat out.txt)" "spans.rig:3:5: error: \`return\` needs a value of type \`Int\`
    return
    ^~~~~~
spans.rig:9:9: error: this value is already a shared handle \`*Int\`; \`*\` would nest handles. Clone it with \`+x\` for another handle
  x = *(*(1))
        ^~~~" "diagnostics at node spans"
cat >own.rig <<'EOF'
sub main()
  s = String("a")
  t = <s
  print(s, t)
EOF
"$RIG" check own.rig >out.txt 2>&1; expect_rc $? 1 "rig check of an ownership error"
expect_eq "$(cat out.txt)" "own.rig:4:9: error: use of \`s\` after move
  print(s, t)
        ^
own.rig:3:8:   note: \`s\` was moved here
  t = <s
       ^" "ownership diagnostic at its node span"

# A parse error points at the token the parser stopped on, and says
# what the parser expected there when that is a short list.
cat >parse.rig <<'EOF'
sub main()
  x = (1 + )
EOF
"$RIG" check parse.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a program that does not parse"
expect_eq "$(cat out.txt)" "parse.rig:2:12: error: unexpected \`)\`; expected an operand
  x = (1 + )
           ^" "parse error at its token"

# A bracket opened on an earlier line is noted only when nothing after
# the error closes it.
cat >closed.rig <<'EOF'
sub main()
  print(max(1,
    2 3))
EOF
"$RIG" check closed.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a parse error in closed brackets"
expect_eq "$(cat out.txt)" "closed.rig:3:7: error: unexpected \`3\`
    2 3))
      ^" "no note for a bracket that closes"
cat >open.rig <<'EOF'
sub main()
  print(max(1,
    2 3)
EOF
"$RIG" check open.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a parse error in an unclosed bracket"
expect_has "$(cat out.txt)" "open.rig:2:8:   note: the \`(\` opened here is not closed" "note for the bracket left open"

# At most 100 errors print; the rest are counted.
{ echo "sub main()"; for ((i = 0; i < 150; i++)); do echo "  print(missing$i)"; done; } >many.rig
"$RIG" check many.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a program with many errors"
expect_eq "$(grep -c ': error: ' out.txt)" "100" "errors printed"
expect_eq "$(tail -1 out.txt)" "50 more errors not shown" "errors counted"

# A column counts characters, not bytes.
printf 'sub main()\n  print("\xc3\xa9\xc3\xa9", missing)\n' >utf8.rig
"$RIG" check utf8.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a program with UTF-8"
expect_eq "$(cat out.txt)" "utf8.rig:2:15: error: use of unbound name \`missing\`
  print(\"éé\", missing)
              ^~~~~~~" "UTF-8 column and caret"

# A name whose type did not resolve is reported once: calling it adds
# nothing.
printf 'extern f: Nope\n\nsub main()\n  raw\n    f(1)\n' >poison.rig
"$RIG" check poison.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a call to a poisoned name"
expect_eq "$(grep ': error: ' out.txt)" "poison.rig:1:11: error: use of unbound type \`Nope\`" "one error"

# A type parameter left unbound because an argument or the expected
# type already has an error is not reported again: only the cause is.
cat >poison.rig <<'EOF2'
fun empty[T]() -> List[T]
  List()

fun id[T](a: T) -> T
  a

sub main()
  z: List[Foo] = empty()
  x = id(id(id(empty())))
  print(z.len, x.len)
EOF2
"$RIG" check poison.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a poisoned inference"
expect_eq "$(grep 'error:' out.txt)" "poison.rig:8:11: error: use of unbound type \`Foo\`
poison.rig:9:16: error: cannot infer \`T\` for \`empty\` from its arguments or the type expected of its result; give \`T\` in brackets: \`empty[...]()\`" "only the cause of a poisoned inference"

# An instance of another module's generic is reported where it is made,
# with a note at the operation in the other module's file.
cat >lib.rig <<'EOF2'
pub fun per_mille[T: Num](a: T) -> T
  a * 1000
EOF2
cat >main.rig <<'EOF2'
use lib

sub main()
  print(lib.per_mille(U8(3)))
EOF2
"$RIG" check main.rig >out.txt 2>&1; expect_rc $? 1 "rig check of a foreign instance that fails a requirement"
expect_eq "$(cat out.txt)" "main.rig:4:13: error: \`lib.per_mille[U8]\` cannot use \`T = U8\`: the generic body applies \`*\` to a \`T\` and the literal \`1000\`, which \`U8\` cannot hold
  print(lib.per_mille(U8(3)))
            ^
lib.rig:2:3:   note: \`*\` used here
  a * 1000
  ^" "a note in another module's file"

# Each note in another module's file names that file: a requirement
# reached through a chain (in `util.rig`), an array length, an array
# made, and a generic type's declaration.
m="$ROOT/test/cli/fixtures"
out=$("$RIG" check "$m/foreign_chain_requirement/main.rig" 2>&1)
expect_has "$out" "$m/foreign_chain_requirement/util.rig:2:3:   note: \`+\` used here" "a note through a chain names its file"
out=$("$RIG" check "$m/foreign_instance_ownership/main.rig" 2>&1)
expect_has "$out" "$m/foreign_instance_ownership/lib.rig:15:43:   note: \`n\` used as an array length here" "a note of an instance's body names its file"
out=$("$RIG" check "$m/foreign_array_len/main.rig" 2>&1)
expect_has "$out" "$m/foreign_array_len/lib.rig:12:11:   note: \`n\` used as an array length here" "an array length note names its file"
expect_has "$out" "$m/foreign_array_len/lib.rig:1:28:   note: the array is made here" "an array note names its file"
printf 'pub obj Wrap[T]\n  v: T\n' >lib.rig
printf 'use lib\n\nsub main()\n  print(lib.Wrap[Int].nope())\n' >main.rig
out=$("$RIG" check main.rig 2>&1); expect_rc $? 1 "rig check of a missing method of another module's generic"
expect_has "$out" "lib.rig:1:9:   note: \`lib.Wrap\` declared here" "a declaration note names its file"

# A missing method's "did you mean" offers only the built-in methods its
# type has: no `write` of text, which is read-only, and no `sum` of a
# List of text, which adds numbers.
cat >near.rig <<'EOF2'
sub main()
  s = "abc"
  print(s.rite(0))
  t = List[?String]()
  print(t.summ())
  n = List[Int]()
  print(n.summ())
EOF2
out=$("$RIG" check near.rig 2>&1); expect_rc $? 1 "rig check of missing built-in methods"
expect_eq "$(grep error: <<<"$out")" "near.rig:3:11: error: type \`Static\` has no method \`rite\`
near.rig:5:11: error: no method \`summ\` on type \`List\`
near.rig:7:11: error: no method \`summ\` on type \`List\`; did you mean \`sum\`?" "built-in methods offered by type"

# `x = x ?? return` keeps `x` a `T?`: the note naming `new x = ...` goes
# only on a later error about `x` itself, with no other assignment to `x`
# after the guard.
cat >rewrap.rig <<'EOF2'
fun f(o: Int?) -> Int
  x = o
  x = x ?? return 1
  x + 1

sub main()
  print(f(2))
EOF2
out=$("$RIG" check rewrap.rig 2>&1); expect_rc $? 1 "rewrap"
expect_has "$out" "rewrap.rig:3:3:   note: \`x\` is still an \`Int?\`: \`x = x ?? return 1\` keeps its type" "rewrap"
cat >rewrap_again.rig <<'EOF2'
fun next(n: Int) -> Int?
  none if n > 3 else n + 1

sub main()
  cur: Int? = 0
  loop
    cur = cur ?? break
    cur = next(cur ?? 0)
    print(cur + 1)
EOF2
out=$("$RIG" check rewrap_again.rig 2>&1); expect_rc $? 1 "rewrap, then assigned again"
expect_has "$out" "requires numeric operands" "rewrap, then assigned again"
grep -qF "is still" <<<"$out" && fail "rewrap, then assigned again: the note blames the guard: $out"
cat >rewrap_other.rig <<'EOF2'
sub main()
  x: Int? = 3
  y: Int? = 4
  x = x ?? return
  z: Int = y + (x ?? 0)
  print(z)
EOF2
out=$("$RIG" check rewrap_other.rig 2>&1); expect_rc $? 1 "rewrap, error about another name"
grep -qF "is still" <<<"$out" && fail "rewrap, error about another name: the note names x: $out"
exit 0
