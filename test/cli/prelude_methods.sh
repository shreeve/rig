# Methods std's prelude declares on built-in types: `pub fun
# String.trim(?@) -> ?String` in std/prelude.rig is a method of every
# String, `?String`, and `Static`; `List[T: Ord].sort(!@)` one of every
# List, array, and slice; U8, Int, and Float likewise. `RIG_STD` stands
# in for the embedded library, with the prelude's text and methods of
# each kind added; the calls check as an object's methods do, and run.
# builds: shared
source "$ROOT/test/cli/_lib.sh"

mkdir lib
cp "$ROOT/std/prelude.rig" lib/prelude.rig
cat >>lib/prelude.rig <<'EOF2'

pub fun String.shout(?@) -> String
  String(@, "!")

pub fun String.first_word(?@) -> ?String
  i = 0
  while i < @len and @[i] != ' '
    i += 1
  @[0..i]

pub sub String.bang(!@)
  !@add("!")

fun String.secret(?@) -> Int
  @len

pub fun String.loud_first(?@) -> String
  @first_word().shout()

pub fun String.size(?@) -> Int
  @secret()

pub fun U8.is_digit2(?@) -> Bool
  @ >= '0' and @ <= '9'

pub fun Int.twice(?@) -> Int
  @ * 2

pub fun Float.half(?@) -> Float
  @ / 2.0

pub sub List[T: Ord].sort2(!@)
  for i in 1..@len
    j = i
    while j > 0 and @[j] < @[j - 1]
      !@swap(j, j - 1)
      j -= 1

pub fun List[T: Print].join2(?@, sep: ?String) -> String
  out = String()
  for i in 0..@len
    !out.add(sep) if i > 0
    !out.add(@[i])
  out
EOF2

# Each receiver kind: a String, a `Static`, a `?String`, a String
# written in place, a `U8`, an `Int` and a `Float` literal or value, a
# List, an array, and a slice of a List; a method calling another, and
# a private one, which the prelude alone calls.
cat >main.rig <<'EOF2'
obj Pt
  x: Int

  fun shout(?@) -> Int
    @x

sub main()
  s = String("hello world")
  print(s.shout())
  print(s.first_word(), "abc def".first_word())
  v: ?String = ?s
  print(v.first_word())
  b: U8 = v[0]
  print(b.is_digit2(), "7"[0].is_digit2())
  !s.bang()
  print(s, s.loud_first(), s.size())
  print(21.twice(), 3.0.half())
  xs = List([3, 1, 2])
  !xs.sort2()
  print(xs.join2(", "))
  a = [5, 4, 6]
  !a.sort2()
  print(a.join2("-"))
  w = ?xs[1..]
  print(w.join2("+"))
  print(Pt(x: 4).shout())
EOF2
out=$(RIG_STD="$PWD/lib" rig run main.rig 2>&1); expect_rc $? 0 "receivers: $out"
expect_eq "$out" "hello world!
hello abc
hello
false true
hello world! hello! 12
42 1.5
1, 2, 3
4-5-6
2+3
4" "receivers"

# The methods call as functions of another module: the call goes
# through the prelude's object of the type's methods, self first.
out=$(RIG_STD="$PWD/lib" "$RIG" emit main.rig 2>&1); expect_rc $? 0 "emit: $out"
expect_has "$out" "__rig_String'\".shout(s.bytes())" "String self"
expect_has "$out" "__rig_List'\".sort2(i64, xs.items())" "List self"
expect_has "$out" "__rig_List'\".join2(i64, &a, \"-\")" "array self"

# Without them, the embedded prelude declares none.
out=$("$RIG" check main.rig 2>&1); expect_rc $? 1 "embedded"
expect_has "$out" "error: type \`String\` has no method \`shout\`" "embedded"

# Each is checked as an object's method is: the mark self takes, the
# bounds of its type, its arguments; a private one is the prelude's.
cat >bad.rig <<'EOF2'
obj Pt
  x: Int

sub main()
  s = String("a b")
  xs = List([3, 1, 2])
  xs.sort2()
  print(!s.shout())
  print(<s.first_word())
  ps = List[Pt]()
  !ps.sort2()
  print(xs.join2())
  print(s.shout(1))
  print(s.shot())
  print(s.secret())
EOF2
out=$(RIG_STD="$PWD/lib" "$RIG" check bad.rig 2>&1); expect_rc $? 1 "errors"
expect_has "$out" "bad.rig:7:6: error: method \`sort2\` needs a write view of \`self\`; write \`!xs.sort2()\`" "missing !"
expect_has "$out" "bad.rig:8:9: error: \`shout\` does not write \`self\`; remove the \`!\`" "extra !"
expect_has "$out" "bad.rig:9:9: error: \`first_word\` does not consume \`self\`; remove the \`<\`" "extra <"
expect_has "$out" "bad.rig:11:7: error: \`sort2[Pt]\` cannot use \`T = Pt\`: \`Pt\` cannot be ordered" "bound"
expect_has "$out" "bad.rig:12:12: error: call to \`join2\` expects 1 argument, got 0" "too few"
expect_has "$out" "bad.rig:13:11: error: call to \`shout\` expects 0 arguments, got 1" "too many"
expect_has "$out" "bad.rig:14:11: error: type \`String\` has no method \`shot\`; did you mean \`shout\`?" "near"
expect_has "$out" "bad.rig:15:11: error: type \`String\` has no method \`secret\`" "private"

# A program's own module declares no method of a built-in type.
printf 'fun String.mine(?@) -> Int\n  1\n\nsub main()\n  print(1)\n' >own.rig
out=$(RIG_STD="$PWD/lib" "$RIG" check own.rig 2>&1); expect_rc $? 1 "own"
expect_has "$out" "own.rig:1:5: error: \`String\` is a built-in type; a method is declared on a type of this module" "own"

# Nor does the prelude declare one the compiler implements.
printf '\npub fun String.len(?@) -> Int\n  0\n\npub fun Int.hash(?@) -> Int\n  0\n' >>lib/prelude.rig
out=$(RIG_STD="$PWD/lib" "$RIG" check main.rig 2>&1); expect_rc $? 1 "collision"
expect_has "$out" "error: \`String.len\` is a method the compiler implements on \`String\`; the prelude declares only methods \`String\` does not have" "collision String"
expect_has "$out" "error: \`Int.hash\` is a method the compiler implements on \`Int\`" "collision Int"
