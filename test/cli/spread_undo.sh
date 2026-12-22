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

# doubled FACTS: each made `?` of the tree in FACTS that stands on another
# with the same span.
doubled() {
  awk '
    $1 == "(node" && $3 == "read" { span[$2] = $4 " " $5 }
    $1 == "(role" && $3 == "operand" { of[$2] = substr($4, 1, length($4) - 1) }
    END { for (n in span) if (of[n] in span && span[of[n]] == span[n]) print n }' "$1"
}
for p in place leaf argument; do
  "$RIG" check --facts "$p.rig" >"$p.facts" || fail $? "$p.rig: rejected"
  grep -q '^(node [0-9]* clone ' "$p.facts" || fail "$p.rig: no clone in the facts"
  d=$(doubled "$p.facts")
  [ -z "$d" ] || fail "$p.rig: a view of a view stays at nodes: $d"
done

# A `+` over a join in a declaration, outside a body: a constant, a field's
# or a parameter's default, a group's field's. Each is refused, so a
# declaration's own check never spreads one (`Checker.checkUnderMark`, where
# a self-checking build panics if it accepts one), and no group's rewrite
# meets a spread.
n=0
refused() {
  printf '%s\n' 'A = "aa"' 'B = "bb"' 'C = true' 'N = 1' 'M = 2' 'obj Q' '  s: ?String = A' "$@" 'sub main()' '  print(N)' >decl.rig
  out=$("$RIG" check decl.rig 2>&1) && fail "accepted in a declaration: $*"
  grep -q '^decl.rig:[0-9]*:[0-9]*: error: ' <<<"$out" || fail "no error: $*: $out"
  if grep -qE 'panic|error: unexpected' <<<"$out"; then fail "$*: $out"; fi
  n=$((n + 1))
}
for j in '+(A if C else B)' '+(N if C else M)' '+(Q() if C else Q(s: B))' '+(Q() if C else Q(s: B)).s' '+((A if C else B) if C else B)' '+(gone if C else B)'; do
  refused "K = $j"
  refused "K: String = $j"
  refused "K = [$j, $j]"
  refused "K = Q(s: $j)"
  refused 'obj O' "  f: String = $j"
  refused 'obj O' "  f: Int = $j"
  refused "fun f(s: String = $j) -> Int" '  s.len'
  refused 'obj O' "  f: String = $j" 'fun f(o: *O) -> Int' '  o.f.len'
  refused 'obj O' '  f: Int = 1' '  fun g(?@, s: String = '"$j"') -> Int' '    s.len'
done
[ "$n" -eq 54 ] || fail "$n declarations checked, not 54"
