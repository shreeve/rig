# A generic that nests itself in its own type arguments is refused at once,
# however fast its types grow: `Pair[T, T]` in the place of `T` is written with
# twice as many types at each level, so a pass that walks a type as it is
# written, or writes its name, takes 2^24 steps at the 24 levels an instance may
# nest (`sema.max_instance_depth`), and with eight arguments 8^24, which never
# ends. A function type is a level too. Each check here takes under a tenth of
# a second; the limits are for one that does not end.
# timeout: 900
source "$ROOT/test/cli/_lib.sh"

# check <file>: `rig check`, ended after 60 seconds or, where the system
# limits it, at 6 GB.
check() { (ulimit -v 6291456 2>/dev/null; exec "$TIMEOUT_CMD" 60 "$RIG" check "$1" 2>&1); }

ran=0
# refused <name> <place> <root> <kind> <through>: the program on standard
# input has this error, and no other.
refused() {
    local out why="a generic type's body cannot nest itself in its own type arguments"
    [[ $4 == functions ]] && why="a generic function cannot call itself with its own type parameters nested deeper"
    cat >"$1.rig"
    out=$(check "$1.rig"); expect_rc $? 1 "$1: ${out:0:2000}"
    expect_eq "$(grep 'error: ' <<<"$out")" "$1.rig:$2: error: \`$3\` leads to ever deeper instances of generic $4 (through \`$5\`); $why" "$1"
    ran=$((ran + 1))
}

# accepted <name>: the program on standard input has no error.
accepted() {
    local out
    cat >"$1.rig"
    out=$(check "$1.rig"); expect_rc $? 0 "$1: ${out:0:2000}"
    ran=$((ran + 1))
}

pair='obj Pair[A, B]
  a: A?
  b: B?
'
eight='obj P8[A, B, C, D, E, F, G, H]
  a: A?
'
T8='P8[T, T, T, T, T, T, T, T]'

# In a field, of a type the program makes, and of a public one it does not.
refused field 10:7 'Grow[Int]' types 'Grow[Pair[T, T]]' <<END
$pair
obj Grow[T]
  x: T
  next: *Grow[Pair[T, T]]?

sub main()
  g = Grow(x: 1, next: none)
  print(g.x)
END
refused field_public 5:9 'Grow[T]' types 'Grow[Pair[T, T]]' <<END
$pair
pub obj Grow[T]
  x: T
  next: *Grow[Pair[T, T]]?

sub main()
  print(1)
END
refused field_eight 9:7 'Grow[Int]' types "Grow[$T8]" <<END
$eight
obj Grow[T]
  x: T
  next: *Grow[$T8]?

sub main()
  g = Grow[Int](x: 1, next: none)
  print(g.x)
END

# Two generics that take turns.
refused turns 12:7 'A1[Int]' types 'A1[Pair[T, T]]' <<END
$pair
obj A1[T]
  next: *B1[Pair[T, T]]?

obj B1[T]
  next: *A1[Pair[T, T]]?

sub main()
  a = A1[Int](next: none)
  _ = ?a
  print(1)
END

# In a method, and in a function that calls itself.
refused method 14:11 'Wr[Int].deep' types 'Wr[Pair[T, T]]' <<END
$pair
obj Wr[T]
  v: T?

  fun deep(?@) -> Int
    w = Wr[Pair[T, T]](v: none)
    w.deep()

sub main()
  w = Wr[Int](v: 1)
  print(w.deep())
END
refused method_eight 13:11 'Wr[Int].deep' types "Wr[$T8]" <<END
$eight
obj Wr[T]
  v: T?

  fun deep(?@) -> Int
    w = Wr[$T8](v: none)
    w.deep()

sub main()
  w = Wr[Int](v: 1)
  print(w.deep())
END
refused function 12:9 'f[Int]' functions 'f[Pair[T, T]]' <<END
$pair
fun f[T](x: ?T, n: Int) -> Int
  _ = x
  return 0 if n == 0
  p = Pair[T, T](a: none, b: none)
  f(?p, n - 1)

sub main()
  print(f(?1, 3))
END
refused function_by_value 10:9 'f[Int]' functions 'f[Pair[T, T]]' <<'END'
obj Pair[A, B]
  a: A
  b: B

fun f[T: Copy](x: T, n: Int) -> Int
  return 0 if n == 0
  f(Pair(a: x, b: x), n - 1)

sub main()
  print(f(1, 3))
END
refused function_eight 11:9 'f[Int]' functions "f[$T8]" <<END
$eight
fun f[T](x: ?T, n: Int) -> Int
  _ = x
  return 0 if n == 0
  p = $T8(a: none)
  f(?p, n - 1)

sub main()
  print(f(?1, 3))
END

# Through an API, where another body makes the deeper type.
refused through_api 25:9 'probe[Sq, Int]' functions 'walk[Pair[K, K]]' <<END
$pair
fun pair[T](x: ?T) -> Pair[T, T]
  _ = x
  Pair[T, T](a: none, b: none)

api Walk
  fun walk[K](?@, k: ?K, n: Int) -> Int

obj Sq: Walk
  n: Int

  fun walk[K](?@, k: ?K, n: Int) -> Int
    return 0 if n == 0
    probe(@, k, n - 1)

fun probe[T: Walk, K](t: ?T, k: ?K, n: Int) -> Int
  p = pair(k)
  t.walk(?p, n)

sub main()
  s = Sq(n: 1)
  print(probe(?s, ?1, 3))
END

# In an associated type that names another twice, in a field and in a call,
# and in an iterator's item.
twice='api Mk
  type Item

  fun make(?@) -> Item from @

obj Z: Mk
  n: Int

  fun make(?@) -> Int
    @n

obj E[T: Mk]: Mk
  t: T?

  fun make(?@) -> Pair[T.Item, T.Item]
    Pair(a: none, b: none)
'
refused associated_field 26:11 'G[Z]' types 'G[E[M]]' <<END
$pair
$twice
obj G[M: Mk]
  i: M.Item?
  next: *G[E[M]]?

sub h(g: ?G[Z])
  _ = g

sub main()
  print(1)
END
refused associated_call 30:9 'f[Z]' functions 'f[E[M]]' <<END
$pair
$twice
fun f[M: Mk](m: ?M, n: Int) -> Int
  _ = m
  return 0 if n == 0
  e: E[M] = E(t: none)
  f(?e, n - 1)

sub main()
  z = Z(n: 1)
  print(f(?z, 3))
END
refused iterator 25:7 'G[Up]' types 'G[Two[I]]' <<END
$pair
obj Up: Iter
  n: Int

  fun next(!@) -> Int?
    @n

obj Two[I: Iter]: Iter
  i: I

  fun next(!@) -> Pair[I.Item, I.Item]?
    none

obj G[I: Iter]
  x: I.Item?
  next: *G[Two[I]]?

sub main()
  g = G[Up](x: none, next: none)
  _ = ?g
  print(1)
END

# Twenty such levels in a right program.
accepted associated_right <<END
$pair
$twice
$(awk 'BEGIN { print "type D1 = E[Z]"; for (i = 2; i <= 20; i++) printf "type D%d = E[D%d]\n", i, i - 1 }')

sub main()
  e: D20 = E(t: none)
  _ = <e
  print(1)
END

# In a function type, which is a level as any other.
refused function_type 6:7 'F[Int]' types 'F[fun(T) -> T]' <<END
obj F[T]
  n: Int = 0
  next: *F[fun(T) -> T]?

sub main()
  x = F[Int](next: none)
  print(x.n)
END
refused function_type_twice 6:7 'F[Int]' types 'F[*fun(T, T) -> T]' <<END
obj F[T]
  n: Int = 0
  next: *F[*fun(T, T) -> T]?

sub main()
  x = F[Int](next: none)
  print(x.n)
END
refused function_type_in_a_call 12:9 'f[Int]' types 'F[fun(T, T) -> T]' <<END
obj F[T]
  n: Int = 0

fun f[T](x: ?F[T], n: Int) -> Int
  _ = x
  return 0 if n == 0
  g: F[fun(T, T) -> T] = F()
  f(?g, n - 1)

sub main()
  x = F[Int]()
  print(f(?x, 3))
END

# At the limit, 24 levels, of function types and of Lists alike.
levels() {
    awk -v n="$1" -v first="$2" -v each="$3" 'BEGIN { printf "type D1 = " first "\n", "Int"; for (i = 2; i <= n; i++) printf "type D%d = " each "\n", i, "D" (i - 1) }'
    printf '\nobj H[T]\n  n: Int = 0\n\nobj Q[T]\n  n: Int = 0\n\n  fun h(?@) -> Int\n    x = H[T]()\n    x.n\n\nsub main()\n  q = Q[%s]()\n  print(q.h())\n' "$4"
}
over() {
    local out
    levels "${@:2}" >"$1.rig"
    out=$(check "$1.rig"); expect_rc $? 1 "$1: ${out:0:2000}"
    expect_eq "$(grep -c 'error: ' <<<"$out")" 1 "errors of $1"
    expect_has "$out" 'leads to instances of generic types whose type arguments nest more than 24 deep (through `H[T]`)' "$1"
    ran=$((ran + 1))
}
# A `*` is one level, and so is each function.
levels 23 'fun(%s) -> Int' 'fun(%s) -> Int' '*D23' | accepted functions_at_the_limit
over functions_over_the_limit 24 'fun(%s) -> Int' 'fun(%s) -> Int' '*D24'
levels 24 'List[%s]' 'List[%s]' D24 | accepted lists_at_the_limit
over lists_over_the_limit 25 'List[%s]' 'List[%s]' D25

# One that names itself at its own arguments is no deeper type, and one whose
# deeper instance no program makes is not asked for.
accepted itself <<'END'
obj Grow[T]
  x: T
  next: *Grow[T]?

sub main()
  a = Grow[Int](x: 1, next: none)
  print(a.x)
END
accepted plain_only <<'END'
fun f[T](x: ?T) -> Int
  if $plain(T)
    l = List[T]()
    return f(?l) + 1
  0

sub main()
  print(f(?1))
END

expect_eq "$ran" 23 "programs checked"
exit 0
