# Which functions `rig emit` writes `inline`: small ones that are only
# called, and no other (docs/internals/INTERNALS.md, "Inlining"). Each is checked by
# the shape of its Zig; the `inline` cases of test/rig/emit-*.rig.test run
# the programs.
source "$ROOT/test/cli/_lib.sh"

# expect_lacks <text> <substring> <what>
expect_lacks() { ! grep -qF -- "$2" <<<"$1" || fail $? "$3: has [$2] in: $1"; }

# emit <file> [options]: the root module's Zig, by `rig emit [options]`.
emit() {
    local out
    out=$(rig emit "${@:2}" "$1" 2>/dev/null) || fail $? "rig emit ${*:2} $1"
    printf '%s' "$out"
}

cat >small.rig <<'RIG'
fun next(n: Int) -> Int
  n + 1

sub main()
  print(next(41))
RIG
out=$(emit small.rig)
expect_has "$out" 'pub inline fn next(__rig_in_' "a small function that is called"
# A parameter is a run-time value inside, so a literal argument cannot
# fold the arithmetic into a compile error.
expect_has "$out" 'const n = rig.rt(__rig_in_' "a parameter bound through rig.rt"
expect_has "$out" 'pub fn main(' "main"
expect_lacks "$out" 'inline fn main' "main"

cat >kept.rig <<'RIG'
fun fact(n: Int) -> Int
  1 if n <= 1 else n * fact(n - 1)

fun even(n: Int) -> Bool
  true if n == 0 else odd(n - 1)

fun odd(n: Int) -> Bool
  false if n == 0 else even(n - 1)

fun plus_one(n: Int) -> Int
  n + 1

fun apply(f: ?fun(Int) -> Int, x: Int) -> Int
  f(x)

fun twice(n: Int) -> Int
  n * 2

sub main()
  print(fact(5))
  print(even(4))
  print(apply(plus_one, 1))
  print(twice(3))
RIG
out=$(emit kept.rig)
expect_has "$out" 'pub fn fact(' "direct recursion"
expect_has "$out" 'pub fn even(' "mutual recursion"
expect_has "$out" 'pub fn odd(' "mutual recursion"
expect_has "$out" 'pub fn plus_one(' "a function passed as a value"
expect_has "$out" 'pub inline fn apply(' "the function that takes it"
expect_has "$out" 'pub inline fn twice(' "a function beside them"

# A method is inlined as a function is.
cat >method.rig <<'RIG'
obj Counter
  n: Int

  fun get(?@) -> Int
    @n

sub main()
  c = Counter(n: 2)
  print(c.get())
RIG
out=$(emit method.rig)
expect_has "$out" 'pub inline fn get(' "a method"

# A cycle of method calls, through a receiver, a type, or two types'
# methods, is found. A method call resolves by its receiver's type, as
# typecheck resolved it, so a method that calls another type's method of
# its name is a wrapper, inlined, and a method that calls itself is not.
cat >methods.rig <<'RIG'
obj Ping
  n: Int

  fun depth(?@, k: Int) -> Int
    0 if k == 0 else 1 + @depth(k - 1)

  fun count(k: Int) -> Int
    0 if k == 0 else 1 + Ping.count(k - 1)

  fun hop(?@, p: ?Pong, k: Int) -> Int
    0 if k == 0 else p.hop(?@, k - 1)

  fun size(?@) -> Int
    @n

obj Pong
  n: Int

  fun hop(?@, p: ?Ping, k: Int) -> Int
    0 if k == 0 else p.hop(?@, k - 1)

  fun size(?@, p: ?Ping) -> Int
    p.size() + @n

sub main()
  a = Ping(n: 1)
  b = Pong(n: 2)
  print(a.depth(3), Ping.count(2), a.hop(?b, 4), b.size(?a))
RIG
out=$(emit methods.rig)
expect_has "$out" 'pub fn depth(' "recursion through the receiver"
expect_has "$out" 'pub fn count(' "recursion through the type"
expect_lacks "$out" 'inline fn hop(' "recursion through two types' methods"
expect_has "$out" 'pub inline fn size(__rig_in_self: Ping)' "a method of a name another calls"
expect_has "$out" 'pub inline fn size(__rig_in_self: Pong' "a method calling another type's method of its name"
out=$(rig run methods.rig 2>&1) || fail $? "rig run methods.rig: $out"
expect_eq "$out" "3 2 0 3" "methods.rig"

# A wrapper reached through fields, as a binder's `kind` calls its file's
# tree's, is inlined; one that reaches its own method through a field of
# its own type is on a cycle.
cat >wrappers.rig <<'RIG'
obj Ast
  kinds: List[Int]

  fun kind(?@, n: Int) -> Int
    @kinds[n]

obj File
  ast: Ast

obj Binder
  file: File

  fun kind(?@, n: Int) -> Int
    @file.ast.kind(n)

obj Node
  next: ^Node?
  n: Int

  fun kind(?@) -> Int
    if @next as m
      return m.kind() + 1
    @n

sub main()
  kinds: List[Int] = List()
  !kinds.push(7)
  b = Binder(file: File(ast: Ast(kinds: <kinds)))
  n = Node(next: ^Node(next: none, n: 3), n: 1)
  print(b.kind(0), n.kind())
RIG
out=$(emit wrappers.rig)
expect_has "$out" 'pub inline fn kind(__rig_in_self: *const Ast' "the method a wrapper calls"
expect_has "$out" 'pub inline fn kind(__rig_in_self: *const Binder' "a wrapper of another type's method of its name"
expect_has "$out" 'pub fn kind(self: *const Node' "a method that calls itself through a field"
out=$(rig run wrappers.rig 2>&1) || fail $? "rig run wrappers.rig: $out"
expect_eq "$out" "7 4" "wrappers.rig"

# A small member of a generic type is inlined as any function is: Zig
# writes one declaration for all its instances, so the decision is one,
# under the largest frame of its instances. One whose frame passes 64 KiB
# at an instance is called.
cat >members.rig <<'RIG'
obj Wrap[T: Copy]
  v: T

  fun get(?@) -> ?T
    ?@v

  fun keeps(?@, i: Int) -> Int
    t = [9000 of @v]
    i + t.len

sub main()
  a = Wrap[Int](v: 1)
  b = Wrap[Bool](v: true)
  print(a.get(), b.get(), a.keeps(1), b.keeps(2))
RIG
out=$(emit members.rig)
expect_has "$out" 'pub inline fn get(__rig_in_self: *const __rig_Self)' "a small member of a generic type"
expect_has "$out" 'pub fn keeps(self: *const __rig_Self' "a member whose frame at one instance is 72 KB"
out=$(rig run members.rig 2>&1) || fail $? "rig run members.rig: $out"
expect_eq "$out" "1 true 9001 9002" "members.rig"
# Its parameters are bound through `rig.rt`, as any inlined function's:
# the case `inline generic member overflow` of test/rig runs it.
out=$(emit "$ROOT/test/cli/fixtures/inline_generic_member_overflow.rig")
expect_has "$out" 'pub inline fn bump(__rig_in_self: *const __rig_Self, __rig_in_n: i64) i64 {' "a member of a generic type with a literal argument"
expect_has "$out" 'const n = rig.rt(__rig_in_n);' "a member's parameter bound through rig.rt"

# Map's `ensure` and `ensure_with` are inlined into the code that
# calls them, so a lookup that finds its key costs no call, as `edit`'s
# does (bench/hash).
cat >ensure.rig <<'RIG'

fun zero(k: ?Int) -> Int
  0

sub main()
  m = Map[Int, Int]()
  a = (!m).ensure(1, 5)
  a += 1
  b = (!m).ensure_with(2, zero)
  b += 2
  if (!m).edit(1) as c
    c += 3
  print(m.get(1), m.get(2))
RIG
emit ensure.rig >/dev/null
lib=$(cat "$RIG_OUT_DIR"/programs/ensure/__rig_std_prelude.zig) || fail $? "std's module is not in the package"
expect_has "$lib" 'pub inline fn ensure(' "Map.ensure"
expect_has "$lib" 'pub inline fn ensure_with(' "Map.ensure_with"
expect_has "$lib" 'pub inline fn edit(' "Map.edit"
out=$(rig run ensure.rig 2>&1) || fail $? "rig run ensure.rig: $out"
expect_eq "$out" "9 2" "ensure.rig"

# HashMap's `ensure` and `ensure_added` take the value's view from the
# table's `ensure`, which makes it where its probe found or put the key,
# and `ensure_with` and `ensure_by` from `edit` when the key is there:
# none makes a slot index and reads it back (`value_mut`) on the way to
# a key it finds (docs/history/records/2026-10/hash-race/small-table.md).
cat >hensure.rig <<'RIG'

fun zero(k: ?Int) -> Int
  0

fun same(k: ?Int) -> Int
  +k

sub main()
  m = HashMap[Int, Int]()
  (!m).ensure(1, 5) += 1
  w, added = (!m).ensure_added(1, 0)
  w += 1
  (!m).ensure_with(2, zero) += 2
  (!m).ensure_by(2, same, 0) += 3
  print(m.get(1), m.get(2), added, m.len)
RIG
emit hensure.rig >/dev/null
lib=$(cat "$RIG_OUT_DIR"/programs/hensure/__rig_std_prelude.zig) || fail $? "std's module is not in the package"
python3 - "$lib" <<'PY' || fail $? "HashMap's ensure family reads a slot index back"
import re, sys
src = sys.argv[1]
start = src.index('pub fn HashMap(')
end = src.index('\npub fn ', start + 1)
block = src[start:end].split('\n')
bodies, name, depth = {}, None, 0
for line in block:
    m = re.match(r'^(\s*)pub inline fn (ensure\w*)\(', line)
    if m:
        name, indent, bodies[m.group(2)] = m.group(2), m.group(1), []
        continue
    if name:
        if line == indent + '}':
            name = None
        else:
            bodies[name].append(line)
bad = []
for n in ['ensure', 'ensure_added']:
    body = '\n'.join(bodies.get(n, []))
    if 'self.t.ensure(' not in body or 'value_mut' in body:
        bad.append(f'HashMap.{n} does not give a view of the value its table ensure finds')
for n in ['ensure_with', 'ensure_by']:
    body = '\n'.join(bodies.get(n, []))
    if 'self.t.edit(' not in body:
        bad.append(f'HashMap.{n} does not give a view of the value edit finds')
if bad:
    print('\n'.join(bad))
    sys.exit(1)
PY
out=$(rig run hensure.rig 2>&1) || fail $? "rig run hensure.rig: $out"
expect_eq "$out" "7 5 false 2" "hensure.rig"

# A Map's or Set's write method is inlined into its caller, a call of
# its table's member, which is inline too (src/ordered.zig): the method
# holds no loop, and the table's slow paths (making room, a walk past
# the home group, an insert past it) are out of line.
cat >writes.rig <<'RIG'

fun one(k: ?Int) -> Int
  1

sub main()
  m = Map[Int, Int]()
  !m.put(1, 2)
  old = (!m).replace(1, 3)
  added = (!m).put_if_absent(2, 4)
  a = (!m).ensure(3, 5)
  a += 1
  b = (!m).ensure_with(4, one)
  b += 1
  if (!m).edit(1) as c
    c += 1
  gone = (!m).remove(2)
  s = Set[Int]()
  fresh = (!s).add(7)
  out = (!s).remove(7)
  print(old, added, gone, fresh, out, m.len, s.len)
RIG
emit writes.rig >/dev/null
out=$(rig run writes.rig 2>&1) || fail $? "rig run writes.rig: $out"
expect_eq "$out" "2 true 4 true true 3 0" "writes.rig"
python3 - "$RIG_OUT_DIR"/programs/writes/__rig_std_prelude.zig "$RIG_OUT_DIR"/programs/writes/rig/ordered.zig <<'PY' || fail $? "an inlined write method holds a loop"
import re, sys
src = open(sys.argv[1]).read().splitlines()
fns, struct, i = {}, None, 0
while i < len(src):
    m = re.match(r'^(?:pub )?(?:fn (\w+)\(.*\) type \{|const (\w+) = struct \{)', src[i])
    if m:
        struct = m.group(1) or m.group(2)
        i += 1
        continue
    m = re.match(r'^(\s*)pub (inline |noinline )?fn (\w+)\(', src[i])
    if m:
        body, i = [], i + 1
        while i < len(src) and src[i] != m.group(1) + '}':
            body.append(src[i])
            i += 1
        fns[(struct, m.group(3))] = (m.group(2) == 'inline ', body)
    i += 1
bad = []
for struct, names in {'Map': ['put', 'replace', 'put_if_absent', 'ensure', 'ensure_with', 'edit', 'remove'], 'Set': ['add', 'remove']}.items():
    for n in names:
        if (struct, n) not in fns:
            bad.append(f'no {struct}.{n}')
            continue
        inline, body = fns[(struct, n)]
        if not inline:
            bad.append(f'{struct}.{n} is not inlined')
        bad += [f'{struct}.{n}: {l.strip()}' for l in body if re.search(r'\b(while|for) \(', l)]
table = open(sys.argv[2]).read()
for n in ['find', 'put', 'replace', 'put_if_absent', 'ensure', 'take', 'add', 'value_mut']:
    if not re.search(r'pub inline fn ' + n + r'\(', table):
        bad.append(f'the table\'s {n} is not inline')
for n in ['reserveOne', 'insertSmallSlow', 'probePastHome', 'placePast', 'addNew', 'rebuild']:
    if not re.search(r'noinline fn ' + n + r'\(', table):
        bad.append(f'the table\'s {n} is not out of line')
if bad:
    print('\n'.join(bad))
    sys.exit(1)
PY

# A body of more than inlining.max_size operations (60) is called.
{
    echo 'fun long(n: Int) -> Int'
    echo '  total = n'
    for i in $(seq 1 30); do echo "  total += $i * n"; done
    echo '  total'
    echo
    echo 'sub main()'
    echo '  print(long(2))'
} >long.rig
out=$(emit long.rig)
expect_has "$out" 'pub fn long(' "a long body"

# A statement that is a call is one operation, the call: 40 of them fit.
{
    echo 'called sub tick(n: Int)'
    echo '  print(n)'
    echo
    echo 'sub calls(n: Int)'
    for i in $(seq 1 40); do echo '  tick(n)'; done
    echo
    echo 'sub main()'
    echo '  calls(2)'
} >calls.rig
out=$(emit calls.rig)
expect_has "$out" 'pub inline fn calls(' "a body of 40 calls"

# A function holds at most 13 MiB of values on its stack, and Zig puts the
# frame of an inlined call in its caller's: a function that keeps much,
# and calls that add much to a frame, are not inlined.
cat >frames.rig <<'RIG'
fun keeps() -> Int
  a = [10000 of 1]
  a[3]

fun small() -> Int
  a = [2048 of 1]
  a[3]

sub main()
  print(keeps())
  print(small() + small() + small())
RIG
out=$(emit frames.rig)
expect_has "$out" 'pub fn keeps(' "a function with a large frame"
expect_has "$out" 'pub inline fn small(' "calls that add 48 KiB to a frame"
{
    echo 'fun small() -> Int'
    echo '  a = [2048 of 1]'
    echo '  a[3]'
    echo
    echo 'sub main()'
    echo -n '  print(small()'
    for i in 1 2 3 4 5; do echo -n ' + small()'; done
    echo ')'
} >frames5.rig
out=$(emit frames5.rig)
expect_has "$out" 'pub fn small(' "calls that would add 96 KiB to a frame"

# A chain of functions that each call the next twice would have Zig analyze
# the innermost 2^n times: a function that expands to more than
# inlining.max_expanded (320) operations is called.
{
    echo 'fun f0(n: Int) -> Int'
    echo '  n + 1'
    for i in $(seq 1 12); do
        echo
        echo "fun f$i(n: Int) -> Int"
        echo "  f$((i - 1))(n) + f$((i - 1))(n + 1)"
    done
    echo
    echo 'sub main()'
    echo '  print(f12(1))'
} >chain.rig
out=$(emit chain.rig)
expect_has "$out" 'pub inline fn f0(' "the innermost of a chain"
expect_has "$out" 'pub fn f' "a function that would expand too far is called"

# Callees are judged before their callers: the chain is called at one
# link, the first that would expand too far, and the links above it are
# small again; a small function that calls its top, declared before it,
# is inlined.
{
    echo 'fun top(n: Int) -> Int'
    echo '  f12(n) + 1'
    echo
    echo 'fun f0(n: Int) -> Int'
    echo '  n + 1'
    for i in $(seq 1 12); do
        echo
        echo "fun f$i(n: Int) -> Int"
        echo "  f$((i - 1))(n) + f$((i - 1))(n + 1)"
    done
    echo
    echo 'sub main()'
    echo '  print(top(1))'
} >chaintop.rig
out=$(emit chaintop.rig)
expect_has "$out" 'pub inline fn top(' "a small function that calls a chain too large to inline"
expect_has "$out" 'pub fn f7(' "the one link of the chain that is called"
expect_has "$out" 'pub inline fn f12(' "the top of the chain"

# A small entry that calls a large function inlines, and the large one is
# not inlined back into it: the size rule measures each body as written,
# so the large function stays one out-of-line copy for every call site.
{
    echo 'fun run(n: Int) -> Int'
    echo '  total = n'
    for i in $(seq 1 30); do echo "  total += $i * n"; done
    echo '  total'
    echo
    echo 'fun entry(n: Int) -> Int'
    echo '  n if n < 2 else run(n)'
    echo
    echo 'sub main()'
    echo '  print(entry(1) + entry(5) + entry(9))'
} >entry.rig
out=$(emit entry.rig)
expect_has "$out" 'pub inline fn entry(' "the small entry"
expect_has "$out" 'pub fn run(' "the large function it calls"
expect_lacks "$out" 'inline fn run(' "the large function it calls"

# The `next` a `for` over an iterator calls is a call: a `next` that loops
# over another of its own kind is on a cycle and called.
cat >iter.rig <<'RIG'
obj Count
  lo: Int
  hi: Int

  fun next(!@) -> Int?
    return none if @lo >= @hi
    @lo += 1
    if @hi > 100
      inner = Count(lo: 0, hi: 1)
      for x in !inner
        print("inner", x)
    @lo - 1

sub main()
  c = Count(lo: 0, hi: 3)
  for n in !c
    print(n)
RIG
out=$(emit iter.rig)
expect_has "$out" 'pub fn next(' "an iterator that loops over itself"
expect_lacks "$out" 'inline fn next' "an iterator that loops over itself"

# A call that may reach an inlined function is read through rig.rt, so the
# result is a run-time value.
out=$(emit small.rig)
expect_has "$out" 'rig.print(.{ rig.rt(next(41)), "\n" })' "a call of an inlined function"

# A function that keeps nearly all of `sema.max_frame_bytes` calls what
# would take it over, though the callee is small enough to inline.
cat >framefull.rig <<'RIG'
fun bump(i: Int) -> Int
  t = [4000 of i]
  t[i % 4000] + 1

fun near(i: Int) -> Int
  a = [850000 of 1]
  b = [850000 of 2]
  bump(i) + a[i] + b[i]

sub main()
  print(near(3))
RIG
out=$(emit framefull.rig)
expect_has "$out" 'pub fn bump(' "a callee that would overfill the caller's frame"
# Its frame is large, so it is never inlined either (`sema.noinline_reach`).
expect_has "$out" 'pub noinline fn near(' "the caller"

# A function with compile-time values (Bool, Int, enum) or types is sized
# and inlined as any function, under the largest frame of its instances,
# and so are the helpers it calls.
cat >ctvalue.rig <<'RIG'
enum Mode
  strict
  loose

fun step(s: ?String, i: Int) -> Int
  i + 1 if i < s.len else i

fun pick(s: ?String, i: Int) -> Int
  step(s, i) + 1

fun walk[dense: Bool](s: ?String) -> Int
  i = 0
  while i < s.len
    i = pick(s, i)
    i = step(s, i) if dense else i
  i

fun times[n: Int](x: Int) -> Int
  x * n

fun mode[m: Mode](x: Int) -> Int
  x + 1 if m == .strict else x - 1

fun same[T](x: T) -> T
  x

fun down[b: Bool](x: Int) -> Int
  x if x <= 0 else down[not b](x - 1)

sub main()
  print(walk[true]("abc"), walk[false]("abc"))
  print(times[3](2), mode[.strict](1), mode[.loose](1), same(5), down[true](4))
RIG
out=$(emit ctvalue.rig)
expect_has "$out" 'pub inline fn walk(comptime dense: bool' "a function with a compile-time Bool"
expect_has "$out" 'pub inline fn times(comptime n: i64' "a function with a compile-time Int"
expect_has "$out" 'pub inline fn mode(comptime m: ' "a function with a compile-time enum"
expect_has "$out" 'pub inline fn step(' "the callee of an instance"
expect_has "$out" 'pub inline fn pick(' "the callee of an instance"
expect_has "$out" 'pub inline fn same(comptime T: type' "a function with a compile-time type"
expect_has "$out" 'pub fn down(' "recursion through an instance"

# A function that is called from one place only, in a function with
# compile-time values, is exempt from inlining.max_expanded (each instance
# of the caller holds a copy): `once` here expands to over 320 operations. The
# same body called from an ordinary function, or from two places, is called.
{
    echo 'fun leaf(n: Int) -> Int'
    echo '  total = n'
    for i in $(seq 1 18); do echo "  total += $i * n"; done
    echo '  total'
    for name in once twice plain; do
        echo
        echo "fun $name(n: Int) -> Int"
        echo '  leaf(n) + leaf(n + 1) + leaf(n + 2) + leaf(n + 3) + leaf(n + 4) + leaf(n + 5) + leaf(n + 6) + leaf(n + 7) + leaf(n + 8)'
    done
    echo
    echo 'fun inst[b: Bool](n: Int) -> Int'
    echo '  once(n) if b else twice(n) + twice(n + 1)'
    echo
    echo 'sub main()'
    echo '  print(inst[true](1) + inst[false](2) + plain(3))'
} >once.rig
out=$(emit once.rig)
expect_has "$out" 'pub inline fn leaf(' "the leaf"
expect_has "$out" 'pub inline fn once(' "an expansion over the limit, called from one instance function"
expect_has "$out" 'pub fn twice(' "the same expansion, called from two places"
expect_has "$out" 'pub fn plain(' "the same expansion, called from an ordinary function"

# Inlining keeps what the proofs omitted: a Simd read proven in bounds
# stays proven in a function that is inlined, whether it is small or is
# called from one place only.
{
    echo 'fun scan(s: ?String, at: Int) -> Int'
    echo '  i = at'
    echo '  while i + 16 <= s.len : i += 16'
    echo '    v = s.read[Simd[U8, 16]](i)'
    echo '    if (v == 0x22).first() as k'
    echo '      return i + k'
    echo '  s.len'
    echo
    echo 'sub main()'
    echo '  print(scan("abc\"abcdefghijklmnopq", 0))'
} >proven.rig
out=$(emit proven.rig)
expect_has "$out" 'pub inline fn scan(' "a function with a proven read"
expect_has "$out" 'rig.simdReadProven(' "the read stays proven when inlined"

# A function that holds a value it drops is inlined only where one call
# reaches it: its drops run at each of its exits, and each copy Zig
# writes costs the build again. One that takes an owned value counts too.
{
    echo 'fun squares(n: Int) -> Int'
    echo '  xs = List[Int]()'
    echo '  for i in 0..n'
    echo '    !xs.push(i * i)'
    echo '  xs.len'
    echo
    echo 'fun built(n: Int) -> Int'
    echo '  xs = List[Int]()'
    echo '  !xs.push(n)'
    echo '  xs.len'
    echo
    echo 'fun taken(xs: List[Int]) -> Int'
    echo '  xs.len'
    echo
    echo 'fun plain(n: Int) -> Int'
    echo '  n * 2'
    echo
    echo 'sub main()'
    echo '  print(squares(3) + squares(4) + built(1) + plain(1) + plain(2))'
    echo '  print(taken(List[Int]()) + taken(List[Int]()))'
} >drops.rig
out=$(emit drops.rig)
expect_has "$out" 'pub fn squares(' "a function that holds a List, called twice"
expect_has "$out" 'pub inline fn built(' "a function that holds a List, called once"
expect_has "$out" 'pub fn taken(' "a function that takes a List, called twice"
expect_has "$out" 'pub inline fn plain(' "a small function with nothing to drop, called twice"

# A build optimized by a profile (`rig build --pgo`, whose Zig `rig emit
# --pgo` shows) holds the functions the rule inlines to narrower limits,
# and a build with no profile does not (`inlining.Limits`).
#
# There a function whose frame passes 1 KiB (`max_shared_frame_bytes`) is
# inlined only where one call reaches it: Zig gives each copy's locals
# slots of their own in the caller's frame.
{
    echo 'fun wide(n: Int) -> Int'
    echo '  xs = [200 of n]'
    echo '  xs[3] + xs[7]'
    echo
    echo 'fun once(n: Int) -> Int'
    echo '  xs = [200 of n]'
    echo '  xs[5]'
    echo
    echo 'fun narrow(n: Int) -> Int'
    echo '  xs = [8 of n]'
    echo '  xs[3]'
    echo
    echo 'sub main()'
    echo '  print(wide(1) + wide(2) + once(3) + narrow(1) + narrow(2))'
} >frame.rig
out=$(emit frame.rig --pgo)
expect_has "$out" 'pub fn wide(' "profiled: a frame over 1 KiB, called twice"
expect_has "$out" 'pub inline fn once(' "profiled: a frame over 1 KiB, called once"
expect_has "$out" 'pub inline fn narrow(' "profiled: a small frame, called twice"
out=$(emit frame.rig)
expect_has "$out" 'pub inline fn wide(' "no profile: a frame over 1 KiB, called twice"

# There the functions the rule inlines add at most 4 KiB
# (`max_owner_added_bytes`) to one frame owner: sixteen calls of a
# 328-byte frame pass it, so that function is called; three calls of one
# as large stay inlined.
cat >owner.rig <<'RIG'
fun piled(n: Int) -> Int
  xs = [40 of n]
  xs[3] + xs[5]

fun few(n: Int) -> Int
  xs = [40 of n]
  xs[2] + xs[6]

called fun many(n: Int) -> Int
  a = piled(n) + piled(n + 1) + piled(n + 2) + piled(n + 3) + piled(n + 4) + piled(n + 5)
  b = piled(n + 6) + piled(n + 7) + piled(n + 8) + piled(n + 9) + piled(n + 10) + piled(n + 11)
  c = piled(n + 12) + piled(n + 13) + piled(n + 14) + piled(n + 15)
  a + b + c

sub main()
  print(many(1) + few(1) + few(2) + few(3))
RIG
out=$(emit owner.rig --pgo)
expect_has "$out" 'pub fn piled(' "profiled: sixteen copies of a 328-byte frame in one owner"
expect_has "$out" 'pub inline fn few(' "profiled: three copies of a 328-byte frame"
out=$(emit owner.rig)
expect_has "$out" 'pub inline fn piled(' "no profile: sixteen copies of a 328-byte frame in one owner"

# Each function below is called once, so its 1 KiB frame is inlined even
# where it passes 1 KiB; three of them add 3 KiB to `main`, and six would
# add 6 KiB, so there `fit` stops inlining some until `main` fits.
{
    for i in 1 2 3 4 5 6; do
        echo "fun small$i() -> Int"
        echo '  a = [128 of 1]'
        echo '  a[3]'
        echo
    done
    echo 'sub main()'
    echo '  print(small1() + small2() + small3() + small4() + small5() + small6())'
} >frames6.rig
out=$(emit frames6.rig --pgo)
expect_has "$out" 'pub fn small1(' "profiled: calls that would add 6 KiB to a frame"
expect_has "$out" 'pub inline fn small6(' "profiled: calls that would add 6 KiB to a frame, less three"
out=$(emit frames6.rig)
expect_has "$out" 'pub inline fn small1(' "no profile: calls that add 6 KiB to a frame"

# `rig emit --pgo` takes no profile: the Zig is any profiled build's.
err=$(rig emit --pgo --pgo-profile=x.profdata frames6.rig 2>&1) && fail "emit with a profile: $err"
expect_has "$err" 'needs no profile' "emit with a profile"
