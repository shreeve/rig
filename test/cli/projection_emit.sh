# The read-view projection changes no program's Zig: every package is the
# same, byte for byte, with the rule on and off, debug and --release, and
# every function keeps its `inline` status (tools/emit-equal). Only a
# self-check build, as the suite's rig, can turn the rule off
# (RIG_SELF_CHECK_PROJECTION=0): the mode is kept for this. Emit writes a
# projected read as the bare place it was (`SemContext.isProjected`), and
# the inlining count counts it as the place (accounts.zig, `Walker.bare`): slow-rows row 9b. The programs:
# bench/, examples/, the cases of std's tests and of the projection
# tests, and a body shaped like the Trig functions whose `inline` status
# the rule changed. Trig's release program: projection_emit_trig.sh. The
# differences either may show are listed, each with its reason, in
# test/cli/projection_emit.allow.
# timeout: 900
# memory: 8G
# memory-need: 1G
# cpus: 4
# disk: 11G
source "$ROOT/test/cli/_projection_emit_lib.sh"

# A body near the size rule's limit (inlining.max_size) that reads
# places through `?@`: a method's self (`@files.trees[k].kind(0)`) and a
# String compared in place (`@label == who`), as Trig's
# `get_declaration_of_kind` does. Counted as written, the projected
# reads put it past the limit with the rule on, not with it off.
cat >shape.rig <<'RIG'
obj Tree
  kinds: List[Int]
  name: String

fun Tree.kind(?@, i: Int) -> Int
  @kinds[i]

obj Files
  trees: List[Tree]

obj Ck
  files: Files
  label: String

fun Ck.find(?@, want: Int, who: ?String) -> Int
  t = 0
  t = t + want * 1
  t = t + want * 2
  t = t + want * 3
  t = t + want * 4
  t = t + want * 5
  t = t + want * 6
  t = t + want * 7
  t = t + want * 8
  t = t + want * 9
  t = t + want * 10
  t = t + want * 11
  t = t + want * 12
  t = t + want * 13
  for k in 0..@files.trees.len
    if @files.trees[k].kind(0) == want and @label == who
      return k + t
  -1

sub main()
  c = Ck(files: Files(trees: List[Tree]()), label: String("x"))
  !c.files.trees.push(Tree(kinds: List[Int](), name: String("a")))
  !c.files.trees.push(Tree(kinds: List[Int](), name: String("b")))
  !c.files.trees[0].kinds.push(5)
  !c.files.trees[1].kinds.push(9)
  w = String("x")
  print(c.find(9, ?w))
RIG

# Projected places each shape reads in place, one function each: a String
# slice compared, ordered, printed, hashed as a method's self; `order` with
# the projected place on either side; an optional place given where a
# generic optional view goes, which lowering holds by pointer; a BigInt field
# and element that `Float(x)` converts, by a method that reads its self.
# emit-equal
# compares every owner's operations, bytes and reach exactly, in every
# module, Trig's too (`--facts=frames-all`), so a count one op apart fails
# here though no function sits at the size limit.
cat >places.rig <<'RIG'
use std.bigint

obj R
  name: String
  xs: List[String]
  ps: List[String]?
  n: bigint.BigInt
  ns: List[bigint.BigInt]

fun count[T](p: (?List[T])?) -> Int
  if p as v
    return v.len
  0

fun held(r: ?R) -> Int
  count(r.ps)

fun eq(r: ?R, who: ?String) -> Bool
  r.name[1..] == who

fun lt(r: ?R, who: ?String) -> Bool
  r.name[1..] < who

fun idx(r: ?R, who: ?String) -> Bool
  r.xs[0][1..] == who

sub show(r: ?R)
  print(r.name[1..])

fun hashed(r: ?R, who: ?String) -> Bool
  r.name[1..].hash() == who.hash()

fun arg(r: ?R, who: ?String) -> Bool
  who.order(r.name) == .less and who.order(r.xs[0]) == .greater

fun recv(r: ?R, who: ?String) -> Bool
  r.name.order(who) == .greater

fun float(r: ?R) -> Float
  Float(r.n)

fun floats(r: ?R) -> Float
  Float(r.ns[0]) + Float(r.ns[1])

sub main()
  xs = List[String]()
  !xs.push(String("xm"))
  ys = List[String]()
  !ys.push(String("p"))
  ns = List[bigint.BigInt]()
  !ns.push(bigint.BigInt(3))
  !ns.push(bigint.BigInt(4))
  r = R(name: String("ab"), xs: <xs, ps: <ys, n: bigint.BigInt(5), ns: <ns)
  w = String("b")
  show(?r)
  print(eq(?r, ?w), lt(?r, ?w), idx(?r, ?w), hashed(?r, ?w), arg(?r, ?w), recv(?r, ?w), held(?r), float(?r), floats(?r))
RIG

roots=(shape.rig places.rig "$ROOT"/examples/*.rig)
while IFS= read -r p; do roots+=("$p"); done < <(find "$ROOT/bench" -name '*.rig' | sort)
for area in std projection; do
    for c in "$RIG_TESTS/behavior/$area"/*; do
        [[ -d $c || $c == *.rig ]] && roots+=("$c")
    done
done
(( ${#roots[@]} > 100 )) || fail $? "too few roots (${#roots[@]}): is RIG_TESTS ($RIG_TESTS) filled?"
compare_emit "${roots[@]}"
