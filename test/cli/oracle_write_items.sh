# `rig-oracle` and the compiler on an associated type that is a write view of
# plain data (`Item = !Int`): given to a parameter `x: M.Item` it goes as the
# view, with its loan, and what the call gives back carries that loan (Core §5,
# §7). It is no read of the `Int`. Each function says what the reference
# checker decides, and the compiler must decide the same.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >write_items.rig <<'RIG'
api Mk
  type Item

  fun make(!@) -> Item from @

obj Y: Mk
  n: Int

  fun make(!@) -> !Int from @
    !@n

obj Z: Mk
  n: Int

  fun make(!@) -> (!Int)? from @
    !@n

obj Keep[M: Mk]
  k: Int

  fun pass(?@, x: M.Item) -> M.Item from x
    <x

  fun through(x: M.Item) -> M.Item from x
    <x

fun id[M: Mk](x: M.Item) -> M.Item from x
  <x

fun maybe[M: Mk](x: M.Item?) -> M.Item? from x
  <x

fun first[M: Mk](x: M.Item, y: M.Item) -> M.Item from x
  _ = <y
  <x

sub gone[M: Mk](x: M.Item, y: M.Item)
  _ = <x
  _ = <y

fun ends[M: Mk](x: M.Item) -> Int
  _ = <x
  1

# oracle: called reject C4
sub called()
  b = Y(n: 1)
  y = id[Y](!b.make())
  b = Y(n: 2)
  print(?y)

# oracle: read_early reject C4
sub read_early()
  b = Y(n: 1)
  y = id[Y](!b.make())
  print(b.n)
  y = y + 1

# oracle: from_name reject C4
sub from_name()
  b = Y(n: 1)
  z = !b.make()
  y = id[Y](<z)
  b = Y(n: 2)
  print(?y)

# oracle: twice reject C4
sub twice()
  b = Y(n: 1)
  gone[Y](!b.make(), !b.make())

# oracle: optional reject C4
sub optional()
  b = Z(n: 1)
  y = id[Z](!b.make())
  b = Z(n: 2)
  if <y as v
    v = v + 1

# oracle: made_optional reject C4
sub made_optional()
  b = Y(n: 1)
  y = maybe[Y](!b.make())
  b = Y(n: 2)
  if <y as v
    v = v + 1

# oracle: method reject C4
sub method()
  b = Y(n: 1)
  h = Keep[Y](k: 1)
  y = h.pass(!b.make())
  b = Y(n: 2)
  print(?y)

# oracle: static reject C4
sub static()
  b = Y(n: 1)
  y = Keep[Y].through(!b.make())
  b = Y(n: 2)
  print(?y)

# oracle: task_runs reject C4
sub task_runs()
  b = Y(n: 1)
  t = ends[Y](!b.make())&
  b = Y(n: 2)
  print(>t)

# oracle: outlives reject C5
fun outlives() -> !Int from static
  b = Y(n: 1)
  id[Y](!b.make())

# oracle: other accept
sub other()
  b = Y(n: 1)
  c = Y(n: 1)
  y = first[Y](!b.make(), !c.make())
  c = Y(n: 2)
  y = y + 1
  print(b.n, c.n)

# oracle: written accept
sub written()
  b = Y(n: 1)
  y = id[Y](!b.make())
  y = y + 1
  b = Y(n: b.n + 1)
  print(b.n)

# oracle: waited accept
sub waited()
  b = Y(n: 1)
  t = ends[Y](!b.make())&
  print(>t)
  b = Y(n: 2)
  print(b.n)

sub main()
  print(1)
RIG
out=$("$ORACLE" -v write_items.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "write_items.rig"
expect_has "$out" "; 0 differences, 0 allowlisted" "the compiler and the reference"
expect_eq "$(grep -c ' prod=reject ref=reject ' <<<"$out") $(grep -c '^# oracle: .* accept$' write_items.rig)" "10 3" "functions refused by both, and sound ones"
exit 0
