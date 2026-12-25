#!/bin/bash
# `rig-oracle` over a program of two modules: a generic of one is checked at
# the types the other gives it, written out in the program's modules read as
# one text, whatever names both use; and an accept that rests on an instance
# it can't write is no accept (`incomplete`), counted apart and under a
# floor of its own (`SET.whole`).
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

# `keep` is right at a type whose `hold` keeps nothing, and wrong at one
# whose `hold` keeps the view: `o` would hold a view of itself.
cat >lib.rig <<'RIG'
pub api Holds
  sub hold(!@, v: ?String) keeps v

pub obj Own[X: Holds]
  pub a: X
  pub s: String

pub limit: Int = 2

fun text(n: Int) -> String
  String("a text long enough for the heap, ", n)

pub sub keep[T: Holds](x: T)
  o = Own(a: <x, s: text(limit))
  for i in 0..limit
    print(text(i).len)
  !o.a.hold(?o.s)

pub obj Plain: Holds
  pub n: Int
  pub sub hold(!@, v: ?String)
    @n = v.len

pub sub inside()
  keep(Plain(n: 1))
RIG

# Names both modules use, each with its own meaning: `text`, `limit`.
cat >main.rig <<'RIG'
use lib

obj View: lib.Holds
  v: ?String = ""
  sub hold(!@, v: ?String) keeps v
    @v = v

fun text() -> Int
  7

sub bad()
  limit = View()
  lib.keep(<limit)

sub good()
  lib.keep(lib.Plain(n: text()))

sub main()
  good()
  lib.inside()
RIG
out=$("$ORACLE" -v main.rig 2>&1)
expect_has "$out" "main.rig bad prod=reject ref=reject C9" "an instance of the other module's generic"
expect_has "$out" "its instance \`keep" "the instance named"
expect_has "$out" "main.rig good prod=accept ref=accept" "one that keeps nothing"
expect_has "$out" "main.rig lib.inside prod=accept ref=accept" "one the other module makes"
expect_has "$out" " 0 accepted with an instance undecided" "every instance is written"

# An error in the other module leaves this one unchecked, and that one's
# own functions are still decided whole.
cat >lib.rig <<'RIG'
pub fun first[T: Copy](x: T, y: T) -> T
  _ = y
  x

pub sub both()
  l = List([1])
  v = ?l
  !l.push(2)
  print(v.len, first(1, 2))

pub sub one()
  s = String("a text")
  print(first(?s, ?s))
RIG
printf 'use lib\n\nsub main()\n  lib.both()\n  lib.one()\n' >main.rig
out=$("$ORACLE" -v main.rig 2>&1)
expect_has "$out" "main.rig lib.both prod=reject ref=reject" "the module with an error"
expect_has "$out" "main.rig lib.one prod=accept ref=accept" "its other function"
expect_has "$out" " 0 accepted with an instance undecided" "nothing left open"

# Every kind of text, with what would be code outside it: a brace, a quote,
# a `#`; and names both modules use in a template's slots and its specs.
cat >lib.rig <<'RIG'
pub fun first[T: Copy](x: T, y: T) -> T
  _ = y
  x

limit: Int = 7
wide: Int = 4

pub sub texts()
  print("{", "\"}", '\', '"{', 'it''s #1', `#{limit} \{ \` {limit:>{wide}} {List([limit]).len:3}`)
  print("""
    } "one" # {
      limit
    """, '''
    '} \ {limit}
    ''')
  print(`
    #{limit:<{wide}}|
      \} {first("}", "{")}
    `)
RIG
printf 'use lib\n\nlimit: Int = 2\nwide: Int = 1\n\nsub main()\n  print(limit, wide)\n  lib.texts()\n' >main.rig
"$RIG" check main.rig >check.out 2>&1 || fail 1 "the texts' program: $(cat check.out)"
out=$("$ORACLE" -v main.rig 2>&1)
expect_has "$out" "main.rig lib.texts prod=accept ref=accept" "a module of texts"
expect_has "$out" " 0 accepted with an instance undecided" "its instances are written"

# A body says some things otherwise at the types written out: a view it
# returns gets its `?`, plain data has nothing to drop, a method's `from`
# names no field of its first parameter, a text given for a compile-time
# parameter is no type, and a `!V` at a `?String` or a
# `Bool` has no spelling of its own.
cat >forms.rig <<'RIG'
obj Slot[V]
  value: V?

obj Slots[V: Copy]
  items: List[Slot[V]] = List()
  spare: List[V] = List()

  fun value(?@, i: Int, other: ?V) -> ?V from @, other
    if i < @items.len
      v: (?V)? = ?@items[i].value
      if v as vv
        return vv
    other

  sub put(!@, i: Int, v: V)
    old = @items[i].value
    @items[i].value = <v
    <old

  fun edit(!@, i: Int) -> (!V)? from @spare
    return none if i >= @spare.len
    !@spare[i]

fun has[set: ?String](s: ?String) -> Bool
  for i in 0..s.len
    return true if s[i] == set[0]
  false

sub main()
  print(has["a,"]("b,"))
  a = Slots[Int?]()
  one: Int? = 1
  print(a.value(0, ?one) == 1)
  b = Slots[?String]()
  print(b.value(0, "a"))
  c = Slots[Int]()
  print(c.value(0, 1))
  d = Slots[Bool]()
  print(d.value(0, true))
RIG
"$RIG" check forms.rig >check.out 2>&1 || fail 1 "the program of forms: $(cat check.out)"
out=$("$ORACLE" -v forms.rig 2>&1)
expect_has "$out" "forms.rig main prod=accept ref=accept" "what its instances are written as"
expect_has "$out" " 0 accepted with an instance undecided" "none is left open"

# An index into a constant, or into a text written there, is run as any
# other is: what it takes is gone, and what it writes no view may see.
# `is_empty` reads what it is asked of.
cat >constants.rig <<'RIG'
K: [3]Int = [1, 2, 3]

fun eat(l: List[Int]) -> Int
  l.len

fun grow(l: !List[Int]) -> Int
  !l.push(1)
  0

sub right()
  l = List([1])
  print("abc"[l.len], "abc".len, "abc"[1..].len, K[eat(<l)])

sub gone()
  l = List([1])
  print(K[eat(<l)], l.len)

sub gone_text()
  l = List([1])
  print("abc"[eat(<l)], l.len)

fun empty(s: String, l: !List[Int]) -> Bool
  n = l.is_empty() or s.is_empty()
  !l.push(1)
  t = <s
  n or t.is_empty()

sub gone_empty(s: String)
  t = <s
  print(s.is_empty(), t.is_empty())

sub viewed()
  l = List([1])
  v = ?l[0]
  print("abc"[grow(!l)])
  print(v)

sub main()
  right()
RIG
out=$("$ORACLE" -v constants.rig 2>&1)
expect_has "$out" "constants.rig right prod=accept ref=accept" "indexes that only read"
expect_has "$out" "constants.rig gone prod=reject ref=reject C1" "an index that takes a name, into a constant"
expect_has "$out" "constants.rig gone_text prod=reject ref=reject C1" "one into a text"
expect_has "$out" "constants.rig empty prod=accept ref=accept" "\`is_empty\`, which only reads"
expect_has "$out" "constants.rig gone_empty prod=reject ref=reject C1" "\`is_empty\` of a name that is gone"
expect_has "$out" "constants.rig viewed prod=reject ref=reject C4" "one that writes what a view sees"

# A form the oracle can only read as a near one gives no accept, and hides
# nothing: the rest of its function is checked, and a fault there rejects it.
# A `for` over a write view of a List of views binds each view where it is,
# not a copy (`it_push` pushes to what a binding stands in).
cat >written.rig <<'RIG'
enum G[T]
  a(r: T)
  b(r: T)

fun mk() -> String
  String("abcdefgh", " and more text")

sub wm(x: ?List[Int])
  w: G[?List[Int]] = .a(r: x)
  match !w
    .a(r) => print(r.len)
    .b(r) => print(r.len)

sub wm_fault(x: ?List[Int])
  xs: List[String] = List()
  !xs.push(mk())
  v = ?xs[0]
  w: G[?List[Int]] = .a(r: x)
  match !w
    .a(r) => print(r.len)
    .b(r) => print(r.len)
  !xs.push(mk())
  print(v)

sub it(x: ?List[Int])
  vv: List[?List[Int]] = List()
  !vv.push(x)
  for r in !vv
    print(r.len)

sub it_fault(x: ?List[Int])
  xs: List[String] = List()
  !xs.push(mk())
  v = ?xs[0]
  vv: List[?List[Int]] = List()
  !vv.push(x)
  for r in !vv
    print(r.len)
  !xs.push(mk())
  print(v)

sub it_push(x: ?List[Int])
  vv: List[?List[Int]] = List()
  !vv.push(x)
  for r in !vv
    !vv.push(x)
    print(r.len)

sub in_closure(x: ?List[Int], s: String)
  vv: List[?List[Int]] = List()
  !vv.push(x)
  g = |!vv|
    for r in !vv
      print(r.len)
  g()
  t = <s
  print(s, t)

sub main()
  print(1)
RIG
out=$("$ORACLE" -v written.rig 2>&1)
why="ref=unknown (a write match of a generic type's field that is a view)"
expect_has "$out" "written.rig wm prod=accept $why" "a write match of a view field"
expect_has "$out" "written.rig wm_fault prod=reject ref=reject C4" "one, and a fault after it"
expect_has "$out" "written.rig it prod=accept $why" "a \`for\` over a write view of views"
expect_has "$out" "written.rig it_fault prod=reject ref=reject C4" "one, and a fault after it"
expect_has "$out" "written.rig it_push prod=reject ref=reject C4" "a push to the List it walks"
expect_has "$out" "written.rig in_closure prod=reject ref=reject C1" "one in a closure, and a fault after it"

# A test of the tag alone, of a value whose view is gone, is refused (C5).
# Where the value's type is generic and has no body to write out it is left
# open, for the owner to decide, and the rest of the function is checked.
cat >tags.rig <<'RIG'
enum Opt[T]
  some(v: T)
  none_

enum Tok
  name(s: ?String)
  num(n: Int)

fun mk() -> String
  String("abcdefgh", " and more text")

fun some(t: ?String) -> Opt[?String]
  Opt.some(v: t)

fun tok(t: ?String) -> Tok
  Tok.name(s: t)

fun pick[T: Copy](t: T) -> Opt[T]
  Opt.some(v: t)

sub plain()
  match tok(?mk())
    .name => print("name")
    _ => print("other")

sub generic()
  match pick(?mk())
    .some => print("some")
    _ => print("other")

sub both()
  match some(?mk())
    .some => print("some")
    _ => print("other")
  match pick(?mk())
    .some => print("some")
    _ => print("other")

sub open()
  match some(?mk())
    .some => print("some")
    _ => print("other")
  match tok(?mk())
    .num(3) => print("three")
    _ => print("other")

fun returns() -> ?String
  s = mk()
  match some(?mk())
    .some => print("some")
    _ => print("other")
  ?s

sub changes()
  xs: List[String] = List()
  !xs.push(mk())
  v = ?xs[0]
  print(some(?mk()) matches .some)
  !xs.push(mk())
  print(v)

sub binds()
  match some(?mk())
    .some(v) => print(v)
    _ => print("other")

sub reads()
  match some(?mk())
    .some("abc") => print("some")
    _ => print("other")

sub main()
  open()
RIG
out=$("$ORACLE" -v tags.rig 2>&1)
expect_has "$out" "tags.rig plain prod=accept ref=reject C5 " "the tag of a plain type's value"
expect_has "$out" "tags.rig generic prod=accept ref=reject C5 " "one a generic function gives"
expect_has "$out" "tags.rig both prod=accept ref=reject C5 " "one, and another left open"
expect_has "$out" "tags.rig open prod=accept ref=unknown (match on the tag of a gone view)" "one of a generic type with no body"
expect_has "$out" "tags.rig returns prod=reject ref=reject C5 " "one, and a view of a local returned"
expect_has "$out" "tags.rig changes prod=reject ref=reject C4" "one, and a write under a view"
expect_has "$out" "tags.rig binds prod=reject ref=reject C5 " "an arm that binds the view"
expect_has "$out" "tags.rig reads prod=reject ref=reject C5 " "an arm that reads its text"

# A generic of a std module is not written out: the function that calls it
# is no accept, and the floor of those decided whole says so.
cat >opaque.rig <<'RIG'
use std.hint

sub main()
  print(hint.opaque(3))
RIG
out=$("$ORACLE" -v opaque.rig 2>&1)
expect_has "$out" "opaque.rig main prod=accept ref=incomplete" "an instance of a std module's generic"
expect_has "$out" "0 decided (0 accepted, 0 rejected), 1 accepted with an instance undecided" "the count"
printf 'one 1\n' >floors
out=$("$ORACLE" --set one --coverage floors opaque.rig 2>&1); rc=$?
expect_rc $rc 1 "a set with such accepts and no floor of its own for the rest"
expect_has "$out" "FAIL coverage: no floor for \`one.whole\`" "the missing floor's message"
printf 'one 1\none.whole 0\n' >floors
out=$("$ORACLE" --set one --coverage floors opaque.rig 2>&1); rc=$?
expect_rc $rc 0 "the floor with those accepts"
printf 'one 1\none.whole 1\n' >floors
out=$("$ORACLE" --set one --coverage floors opaque.rig 2>&1); rc=$?
expect_rc $rc 1 "the floor of those decided whole"
expect_has "$out" "FAIL coverage: 0 decided functions, below the floor of 1 for \`one.whole\`" "the floor's message"

# A program that is not there is a failure, never a pass over nothing.
out=$("$ORACLE" missing.rig 2>&1); rc=$?
expect_rc $rc 1 "a program that can't be read"
expect_has "$out" "FAIL missing.rig: cannot load" "its message"
