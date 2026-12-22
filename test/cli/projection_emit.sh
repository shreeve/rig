# The read-view projection changes no program's Zig: every package is the
# same, byte for byte, with the rule on and with RIG_PROJECTION=0, debug
# and --release, and every function keeps its `inline` status
# (tools/emit-equal). Emit writes a projected read as the bare place it
# was (`SemContext.isProjected`), and the inlining count counts it as the
# place (accounts.zig, `Walker.bare`): slow-rows row 9b. The programs:
# bench/shared, examples/, the cases of std's tests and of the projection
# tests, a body shaped like the Trig functions whose `inline` status the
# rule changed, and Trig's release program (TRIG, default
# ~/Data/Code/trig), which is required. The differences it may show
# are listed, each with its reason, in test/cli/projection_emit.allow.
# timeout: 900
# memory: 8G
# cpus: 4
# release-only: src/emit.zig src/inlining.zig src/accounts.zig src/lower.zig src/lir.zig src/facts.zig src/sema.zig src/check/projection.zig src/check/views.zig
source "$ROOT/test/cli/_lib.sh"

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
# generic optional view goes, which lowering holds by pointer. emit-equal
# compares every owner's operations, bytes and reach exactly, in every
# module, Trig's too (`--facts=frames-all`), so a count one op apart fails
# here though no function sits at the size limit.
cat >places.rig <<'RIG'
obj R
  name: String
  xs: List[String]
  ps: List[String]?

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

sub main()
  xs = List[String]()
  !xs.push(String("xm"))
  ys = List[String]()
  !ys.push(String("p"))
  r = R(name: String("ab"), xs: <xs, ps: <ys)
  w = String("b")
  show(?r)
  print(eq(?r, ?w), lt(?r, ?w), idx(?r, ?w), hashed(?r, ?w), arg(?r, ?w), recv(?r, ?w), held(?r))
RIG

roots=(shape.rig places.rig "$ROOT/bench/shared/shared.rig" "$ROOT"/examples/*.rig)
for area in std projection; do
    for c in "$RIG_TESTS/behavior/$area"/*; do
        [[ -d $c || $c == *.rig ]] && roots+=("$c")
    done
done
(( ${#roots[@]} > 100 )) || fail $? "too few roots (${#roots[@]}): is RIG_TESTS ($RIG_TESTS) filled?"
trig=${TRIG:-$HOME/Data/Code/trig}
# Trig is a required root: a run with no Trig checkout fails, as any
# comparison that does not run (burst's tools/burst-core clones one).
[[ -d $trig/src && -f $trig/tools/trig/main.rig ]] || fail $? "no Trig checkout at $trig (TRIG): Trig's packages and frames are not compared"
with_trig=(--trig "$trig")

# emit-equal's scratch (GBs for Trig) goes under this script's output
# directory, so a run that is killed (a memory cap's SIGKILL leaves no trap
# to run) leaves it there for the next run to clear, not in the TMPDIR.
scratch=${RIG_OUT_DIR:?}/emit-equal-tmp
rm -rf -- "${scratch:?}"; mkdir -p "$scratch"
out=$(TMPDIR=$scratch python3 "$ROOT/tools/emit-equal" -j 4 --rig "$RIG" --allow "$ROOT/test/cli/projection_emit.allow" \
    "${with_trig[@]}" "${roots[@]}" 2>&1)
rc=$?
echo "$out" | tail -40
[[ $rc -eq 0 ]] || fail $? "rule on and off emit differently (above)"
expect_has "$out" "EQUAL" "the verdict"
