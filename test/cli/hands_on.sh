# timeout: 300
# What a call through an API hands on beside its arguments, the table of
# each API that a bound reaches, goes by declaration, however the bounds
# are written: the API's method, the type's own, an addition, a default,
# and the callers may each name them in another order, or name one that
# another builds on. Each program runs with the sanitizer.
# (`cli.order_diff` turns the bounds of every program of the suite.)
# builds: shared
source "$ROOT/test/cli/_lib.sh"

export RIG_SANITIZE=1

# runs <name> <output>: the program NAME.rig, laid out by `lay`.
runs() {
    local out
    out=$(rig run "$1.rig" 2>&1) || fail $? "$1: $out"
    expect_eq "$out" "$2" "$1"
}

# By every way of a call: direct, by the API's name, as a task, in a
# closure, and from a default.
cat >calls.rig <<'END'
api Mk
  fun tell(?@) -> Static

api Mj
  fun tell(?@) -> Static

api Go
  fun go[M: Mk + Mj](?@, m: ?M) -> Static

  fun twice[M: Mj + Mk](?@, m: ?M) -> Static
    print(@go(m))
    f = |?@, ?m| @go(m)
    f()

add Int: Mk
  fun tell(?@) -> Static
    "mk"

add Int: Mj
  fun tell(?@) -> Static
    "mj"

obj P: Go
  z: Int

  fun go[M: Mj + Mk](?@, m: ?M) -> Static
    Mk.tell(m)

fun direct[G: Go](g: ?G) -> Static
  z = 7
  g.go(?z)

fun named[G: Go](g: ?G) -> Static
  z = 7
  Go.go(g, ?z)

fun task[G: Go](g: ?G) -> Static
  z = 7
  t = g.go(?z)&
  >t

fun closed[G: Go](g: ?G) -> Static
  z = 7
  f = |?g, ?z| g.go(z)
  f()

fun dflt[G: Go](g: ?G) -> Static
  z = 7
  g.twice(?z)

sub main()
  p = P(z: 1)
  print(direct(?p))
  print(named(?p))
  print(task(?p))
  print(closed(?p))
  print(dflt(?p))
END
runs calls $'mk\nmk\nmk\nmk\nmk\nmk'

# `Mj.tell` views the value that `Mk.tell` does not.
cat >zl.rig <<'END'
pub obj Z
  pub s: String
END
cat >views.rig <<'END'
use zl

api Mk
  fun tell(?@) -> Static

api Mj
  fun tell(?@) -> ?String from @

api A
  fun go[M: Mk + Mj](?@, m: ?M) -> Static

obj X: A
  n: Int

  fun go[M: Mj + Mk](?@, m: ?M) -> Static
    Mk.tell(m)

add zl.Z: Mk
  fun tell(?@) -> Static
    "static"

add zl.Z: Mj
  fun tell(?@) -> ?String from @
    ?@s

fun ca[N: A](n: ?N) -> Static
  z = zl.Z(s: String("a text that lives in the heap ", 5))
  n.go(?z)

sub main()
  x = X(n: 1)
  r = ca(?x)
  t = String("something else in its place now ", 6)
  print(r)
  print(t)
END
runs views $'static\nsomething else in its place now 6'

# Equal bounds that name another number of APIs.
cat >number.rig <<'END'
api Ga
  fun a(?@) -> Int

api Gc: Ga
  fun c(?@) -> Int

api Go
  fun go[M: Gc + Ga, N: Gc](?@, m: ?M, n: ?N) -> Int

obj X: Gc
  n: Int

  fun a(?@) -> Int
    @n

  fun c(?@) -> Int
    @n + 10

obj Y: Gc
  n: Int

  fun a(?@) -> Int
    @n

  fun c(?@) -> Int
    @n + 20

obj P: Go
  n: Int

  fun go[M: Gc, N: Gc + Ga](?@, m: ?M, n: ?N) -> Int
    m.a() + n.c() + n.a()

fun by[G: Go](g: ?G) -> Int
  x = X(n: 1)
  y = Y(n: 2)
  g.go(?x, ?y)

sub main()
  p = P(n: 1)
  print(by(?p))
END
runs number 25

# `X` names `Ga` and `Gc`, which builds on it: `Q[X]` is one type, whether
# `X` is known or an `M: Gc`.
cat >instance.rig <<'END'
api Ga
  fun a(?@) -> Int

api Gc: Ga
  fun c(?@) -> Int

obj X: Ga + Gc
  n: Int

  fun a(?@) -> Int
    1

  fun c(?@) -> Int
    2

obj Q[M: Ga]
  m: M

  fun show(?@) -> Int
    @m.a()

fun wrap[M: Gc](m: M) -> Q[M]
  Q[M](m: <m)

fun wrap2[M: Gc + Ga](m: M) -> Q[M]
  Q[M](m: <m)

fun wrap3[M: Ga + Gc](m: M) -> Q[M]
  Q[M](m: <m)

fun see[M: Ga](q: ?Q[M]) -> Int
  q.show()

sub main()
  q: Q[X] = wrap(X(n: 1))
  print(q.show(), see(?q))
  r: Q[X] = wrap3(X(n: 1))
  print(r.show(), see(?r))
  s: Q[X] = wrap2(X(n: 1))
  print(s.show(), see(?s))
END
runs instance $'1 1\n1 1\n1 1'

# `X` reaches `Mk` by two APIs that build on it, and `by` by one.
cat >paths.rig <<'END'
api Mk
  fun make(?@) -> Int

api Cc: Mk
  fun cc(?@) -> Int

api Cd: Mk
  fun cd(?@) -> Int

obj Bag[M: Mk]
  m: M

  fun total(?@) -> Int
    @m.make()

obj X: Cd + Cc
  n: Int

  fun make(?@) -> Int
    @n

  fun cc(?@) -> Int
    @n + 1

  fun cd(?@) -> Int
    7

fun by[N: Cc](b: ?Bag[N]) -> Int
  b.m.cc() + b.total()

sub main()
  b = Bag(m: X(n: 1))
  print(by(?b))
END
runs paths 3

# Two modules with an API of one name, and one built on both.
cat >a1.rig <<'END'
pub api Ga
  fun go(?@) -> Static

add Int: Ga
  fun go(?@) -> Static
    "one"
END
cat >a2.rig <<'END'
pub api Ga
  fun go(?@) -> Static

add Int: Ga
  fun go(?@) -> Static
    "two"
END
cat >two.rig <<'END'
use a1
use a2

api Gc: a1.Ga + a2.Ga
  fun c(?@) -> Int

fun by1[M: a1.Ga](m: ?M) -> Static
  a1.Ga.go(m)

fun by2[M: a2.Ga](m: ?M) -> Static
  a2.Ga.go(m)

fun both[M: a2.Ga + a1.Ga](m: ?M) -> Static
  print(by1(m), by2(m))
  a1.Ga.go(m)

sub main()
  x = 1
  print(both(?x))
END
runs two $'one two\none'

cat >one.rig <<'END'
pub api Ga
  type Item

  fun go(?@) -> Item from @

  fun put(?@) -> Static
END
cat >other.rig <<'END'
pub api Ga
  type Item

  fun go(?@) -> Item from @

  fun set(?@) -> Static
END
cat >both.rig <<'END'
use one
use other

api Gc: one.Ga + other.Ga
  fun c(?@) -> Int

obj X: Gc
  n: Int

  fun go(?@) -> Int
    1

  fun put(?@) -> Static
    "put"

  fun set(?@) -> Static
    "set"

  fun c(?@) -> Int
    2

fun a1[M: one.Ga](m: ?M) -> Static
  one.Ga.put(m)

fun a2[M: other.Ga + one.Ga](m: ?M) -> Static
  m.set()

fun all[M: Gc](m: ?M) -> Int
  print(a1(m), a2(m))
  m.c()

sub main()
  x = X(n: 1)
  print(all(?x))
  o: ?{Gc} = ?x
  print(o.put(), o.set(), o.c())
END
runs both $'put set\n2\nput set 2'
