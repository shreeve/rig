# A statement whose `+` over a join, written on each leaf
# (`Checker.spreadClones`), is rejected so and then checked whole again, is
# the statement as it stood: nothing the check of the other form wrote in
# its tree stays. Here `+(h.t if c else h.xs[0]).tag(...)` is accepted only
# whole; each of its leaves is a place reached through a read view, whose
# `?` the check writes (`??h.t` is what a slot alone put back gave). In the
# other two the join's leaf, or an argument beside it, holds a chain, which
# the check of the other form rewrites as a loop. A self-checking build
# compares the tree, its marks, names, and scopes before and after
# (`check/spread.zig`), so each program is checked by that, too.
# timeout: 120
source "$ROOT/test/cli/_lib.sh"

cat >place.rig <<'EOF2'
obj T
  name: String
  n: Int

fun T.tag(?@, s: ?String, k: Int) -> T
  T(name: +s, n: @n + k)

fun mk(n: Int) -> T
  T(name: String("m"), n: n)

fun yes() -> Bool
  true

obj H
  t: T
  xs: List[T]

fun go(h: ?H, c: Bool, d: Bool, s: ?String, t: ?String, b: ?T) -> T
  +(h.t if c else h.xs[0]).tag(+(s if d else t), 4)

sub main()
  xs = List[T]()
  !xs.push(mk(7))
  h = H(t: mk(1), xs: <xs)
  s = String("s")
  t = String("t")
  b = mk(3)
  k = go(?h, yes(), yes(), ?s, ?t, ?b)
  print(k.name, k.n)
EOF2
cat >leaf.rig <<'EOF2'
obj T
  name: String
  n: Int

fun T.tag(?@, s: ?String, k: Int) -> T
  T(name: +s, n: @n + k)

fun mk(n: Int) -> T
  T(name: String("m"), n: n)

fun yes() -> Bool
  true

sub main()
  c = yes()
  d = yes()
  b = mk(2)
  s = String("s")
  t = String("t")
  xs = [1, 2, 3]
  k = +(mk(xs.map(|x| x + 1).sum()) if c else b).tag(+(s if d else t), 4)
  print(k.name, k.n)
EOF2
cat >argument.rig <<'EOF2'
obj T
  name: String
  n: Int

fun T.tag(?@, s: ?String, k: Int) -> T
  T(name: +s, n: @n + k)

fun mk(n: Int) -> T
  T(name: String("m"), n: n)

fun yes() -> Bool
  true

sub main()
  c = yes()
  d = yes()
  b = mk(2)
  s = String("s")
  t = String("t")
  xs = [1, 2, 3]
  k = +(mk(xs.map(|x| x + 1).sum()) if c else b).tag(+(s if d else t), [1, 2].map(|y| y * 2).sum())
  print(k.name, k.n)
EOF2

# doubled PROGRAM: each made `?` of PROGRAM's tree that stands on another
# with the same span.
doubled() {
  "$RIG" check --facts "$1" | awk '
    $1 == "(node" && $3 == "read" { span[$2] = $4 " " $5 }
    $1 == "(role" && $3 == "operand" { of[$2] = substr($4, 1, length($4) - 1) }
    END { for (n in span) if (of[n] in span && span[of[n]] == span[n]) print n }'
}
for p in place leaf argument; do
  "$RIG" check --facts "$p.rig" | grep -q '^(node [0-9]* clone ' || fail "$p.rig: no clone in the facts"
  d=$(doubled "$p.rig")
  [ -z "$d" ] || fail "$p.rig: a view of a view stays at nodes: $d"
done
