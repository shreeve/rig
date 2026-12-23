# Methods std's prelude declares on built-in types: `pub fun
# String.trim(?@) -> ?String` in std/prelude.rig is a method of every
# String, `?String`, and `Static`; `List[T: Ord].sort(!@)` one of every
# List, array, and slice; U8, Int, and Float likewise. `RIG_STD` stands
# in for the embedded library, with the prelude's text and methods of
# each kind added; the calls check as an object's methods do, and run.
# builds: shared
source "$ROOT/test/cli/_lib.sh"

mkdir lib
cp "$ROOT/std/prelude.rig" "$ROOT/std/text.zig" "$ROOT/std/char.zig" "$ROOT/std/char_tables.zig" "$ROOT/std/width_tables.zig" "$ROOT/std/sort.zig" lib/
cat >>lib/prelude.rig <<'EOF2'

pub fun String.shout(?@) -> String
  String(@, "!")

pub fun String.first_word(?@) -> ?String
  i = 0
  while i < @len and @[i] != ' '
    i += 1
  @[0..i]

pub sub String.bang(!@)
  !@append("!")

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
    !out.append(sep) if i > 0
    !out.append(@[i])
  out

pub fun List[T].take_all(<@) -> Int
  @len

pub fun Int.pick[U: Print](?@, x: U) -> Int
  @

pub fun Int.opt[U](?@, u: U?) -> Int
  @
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
  print(5.pick("a"), List([1, 2]).take_all())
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
4
5 2" "receivers"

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
  print(5.pick[Int](3))
  a = [1, 2]
  print(<a.take_all())
  print(5.opt(none))
  f = s.shout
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
expect_has "$out" "bad.rig:16:11: error: \`Int.pick\` takes no type arguments in brackets: its arguments give them, \`x.pick(...)\`" "type arguments"
expect_has "$out" "bad.rig:19:11: error: cannot infer \`U\` for \`opt\` from its arguments or the type expected of its result; give an argument a type" "inferred"
expect_has "$out" "bad.rig:20:9: error: type \`String\` has no field \`shout\`" "uncalled"
expect_has "$out" "bad.rig:18:9: error: \`take_all\` takes a List itself, \`<@\`, and this is a \`[2]Int\`: make a List of it, \`List(...)\`" "List itself"

# A program's addition to a built-in type may declare or adopt a method
# the prelude declares on it, as one the compiler implements: a call by
# the name alone is an error that names both.
cat >adds.rig <<'EOF2'
api Shouter
  fun shout(?@) -> String

add String: Shouter
  fun shout(?@) -> String
    String("mine")

api Twicer
  fun twice(?@) -> Int
    0

add Int: Twicer

api Sorter
  sub sort2(!@)

add List[T]: Sorter
  sub sort2(!@)
    _ = @len

api Clr
  sub clear(!@)
    _ = 0

add String: Clr

api Loud
  fun shout(?@) -> String

add Static: Loud
  fun shout(?@) -> String
    String("mine")

api Firsts
  fun first_word(?@) -> Int
    0

add Static: Firsts

sub main()
  print(1)
EOF2
out=$(RIG_STD="$PWD/lib" "$RIG" check adds.rig 2>&1); expect_rc $? 0 "additions no call reaches"
sed '/^sub main/,$d' adds.rig >calls.rig
cat >>calls.rig <<'EOF2'
sub main()
  s = String("a b")
  n = 5
  xs = List([3, 1, 2])
  t = "a b"
  print(s.shout())
  print(n.twice())
  !xs.sort2()
  !s.clear()
  print(t.shout())
  print(t.first_word())
  print(Shouter.shout(s), Twicer.twice(n), Loud.shout(t))
EOF2
out=$(RIG_STD="$PWD/lib" "$RIG" check calls.rig 2>&1); expect_rc $? 1 "additions called"
expect_has "$out" "\`s.shout()\` could be a String's own \`shout\` or \`Shouter.shout\`, which \`Shouter\` adds; write \`String.shout(s)\` or \`Shouter.shout(s)\`" "declares"
expect_has "$out" "\`n.twice()\` could be an Int's own \`twice\` or \`Twicer.twice\`, which \`Twicer\` adds; write \`Int.twice(n)\` or \`Twicer.twice(n)\`" "adopts"
expect_has "$out" "\`!xs.sort2()\` could be a List's own \`sort2\` or \`Sorter.sort2\`, which \`Sorter\` adds; write \`List.sort2(!xs)\` or \`Sorter.sort2(!xs)\`" "List"
expect_has "$out" "\`!s.clear()\` could be a String's own \`clear\` or \`Clr.clear\`, which \`Clr\` adds; write \`String.clear(!s)\` or \`Clr.clear(!s)\`" "built-in default"
expect_has "$out" "\`t.shout()\` could be a Static's own \`shout\` or \`Loud.shout\`, which \`Loud\` adds; write \`String.shout(t)\` or \`Loud.shout(t)\`" "Static"
expect_has "$out" "\`t.first_word()\` could be a Static's own \`first_word\` or \`Firsts.first_word\`, which \`Firsts\` adds; write \`String.first_word(t)\` or \`Firsts.first_word(t)\`" "Static default"

# The prelude's hidden \`use\` is the compiler's: no program names it,
# for the prelude's objects of methods or for its types.
printf 'sub main()\n  s = String("a")\n  print(__rig_prelude.__rig_String.shout(s))\n' >hidden.rig
out=$(RIG_STD="$PWD/lib" "$RIG" check hidden.rig 2>&1); expect_rc $? 1 "hidden"
expect_has "$out" "hidden.rig:3:9: error: \`__rig_prelude\` is the compiler's own name for std's prelude, which no program names" "hidden"
printf 'sub main()\n  print(Map[Int, Int]().len, __rig_prelude.Lanes)\n' >hidden.rig
out=$("$RIG" check hidden.rig 2>&1); expect_rc $? 1 "hidden Lanes"
expect_has "$out" "hidden.rig:2:30: error: \`__rig_prelude\` is the compiler's own name" "hidden Lanes"

# A method of a built-in type infers its type parameters from its
# arguments, as a call gives none in brackets.
mkdir lib2
cp lib/prelude.rig lib/*.zig lib2/
printf '\npub fun Int.conv[U](?@) -> Int\n  @\n' >>lib2/prelude.rig
out=$(RIG_STD="$PWD/lib2" "$RIG" check main.rig 2>&1); expect_rc $? 1 "uninferred"
expect_has "$out" "error: a method of a built-in type takes no type arguments in brackets, so the type of a parameter after self names each of its type parameters" "uninferred"

# A program's own module declares no method of a built-in type.
printf 'fun String.mine(?@) -> Int\n  1\n\nsub main()\n  print(1)\n' >own.rig
out=$(RIG_STD="$PWD/lib" "$RIG" check own.rig 2>&1); expect_rc $? 1 "own"
expect_has "$out" "own.rig:1:5: error: \`String\` is a built-in type; a method is declared on a type of this module" "own"

# Nor does the prelude declare one the compiler implements.
printf '\npub fun String.len(?@) -> Int\n  0\n\npub fun Int.hash(?@) -> Int\n  0\n' >>lib/prelude.rig
out=$(RIG_STD="$PWD/lib" "$RIG" check main.rig 2>&1); expect_rc $? 1 "collision"
expect_has "$out" "error: \`String.len\` is a method the compiler implements on \`String\`; the prelude declares only methods \`String\` does not have" "collision String"
expect_has "$out" "error: \`Int.hash\` is a method the compiler implements on \`Int\`" "collision Int"

# Each file of a module of several files reaches the prelude's methods:
# a `use` is its file's, so each file that calls one has its own.
mkdir -p several/words
printf 'pub fun first(s: ?String) -> ?String\n  s.trim()\n' >several/words/a.rig
printf 'pub fun second(s: ?String) -> Bool\n  s.starts_with("x")\n' >several/words/b.rig
printf 'use words\n\nsub main()\n  print(words.first(" a "), words.second("xy"))\n' >several/main.rig
out=$(cd several && "$RIG" run main.rig 2>&1); expect_rc $? 0 "several files: $out"
expect_eq "$out" "a true" "several files"
