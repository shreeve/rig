# One `rig check --fixes=json` gives every fix of the program: an old
# spelling the fix-it table renames exactly is checked as its new one
# (`resolved`), so later errors are real, and a module whose only errors
# are such fixes is `fixed`, which lets its importers be checked. No
# checker after sema runs on a `fixed` module or below one, and nothing
# is lowered, emitted, or built while a fix is pending.
source "$ROOT/test/cli/_lib.sh"

# json FILE EXPR: EXPR, in Python, of the JSON document in FILE (`d`).
json() { python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"; }

# apply FILE.json: make every exact edit the document gives, in its file.
apply() {
    python3 - "$1" <<'PY'
import json, sys, collections
d = json.load(open(sys.argv[1]))
by = collections.defaultdict(list)
for f in d["fixes"]:
    if f["kind"] == "exact":
        by[f["edits"][0]["file"]] += f["edits"]
for path, edits in by.items():
    src = open(path, "rb").read()
    for e in sorted(edits, key=lambda e: -e["start"]):
        src = src[:e["start"]] + e["text"].encode() + src[e["end"]:]
    open(path, "wb").write(src)
PY
}

# A program whose imported module holds an old spelling, and whose root
# holds two more and a real error two lines on: all four in one pass.
mkdir -p app
cat >app/lib.rig <<'RIG'
pub fun fresh(m: !Map[Int, Int], k: Int) -> Bool
  (!m).put_new(k, 1)
RIG
cat >app/main.rig <<'RIG'
use lib
use std.math

sub main()
  m = Map[Int, Int]()
  a = lib.fresh(!m, 1) && true
  r: Float = math.PI
  print(a, r)
  bad: String = r
RIG
"$RIG" check --fixes=json app/main.rig >app.json 2>err.txt
expect_rc $? 1 "rig check --fixes=json of a program with old spellings in two modules"
[[ ! -s err.txt ]] || fail $? "rig check --fixes=json writes to stderr: $(cat err.txt)"
expect_eq "$(json app.json 'sorted((f["file"], f["line"], f["rule"], f["resolved"]) for f in d["fixes"])')" \
    "[('app/lib.rig', 2, 'Map.put_new', True), ('app/main.rig', 6, 'token.&&', True), ('app/main.rig', 7, 'math.PI', True)]" "every fix of the import graph"
expect_eq "$(json app.json '[(e["file"], e["line"], e["message"]) for e in d["errors"]]')" \
    "[('app/main.rig', 9, 'type mismatch: expected \`String\`, got \`Float\`')]" "the real error, and no cascade"

# Nothing is built while a fix is pending: no Zig is written.
RIG_OUT_DIR="$PWD/out" "$RIG" build app/main.rig >build.txt 2>&1
expect_rc $? 1 "rig build of a program with a fix pending"
[[ -z $(find out -name '*.zig' 2>/dev/null) ]] || fail $? "rig build wrote Zig with a fix pending: $(find out -name '*.zig' | head -1)"
"$RIG" emit app/main.rig >emit.txt 2>&1
expect_rc $? 1 "rig emit of a program with a fix pending"

# The fixes made, the real error is the one left.
apply app.json
"$RIG" check --fixes=json app/main.rig >after.json 2>/dev/null
expect_eq "$(json after.json '(d["fixes"], [e["message"] for e in d["errors"]])')" \
    "([], ['type mismatch: expected \`String\`, got \`Float\`'])" "the program fixed"

# A fix that is only a suggestion leaves its module failed, and its
# importers unchecked, as any error does.
mkdir -p sug
cat >sug/lib.rig <<'RIG'
use std.text

pub fun cut(s: ?String) -> String
  text.trim(s)
RIG
cat >sug/main.rig <<'RIG'
use lib

sub main()
  bad: Int = lib.cut(" a ")
  print(bad)
RIG
"$RIG" check --fixes=json sug/main.rig >sug.json 2>/dev/null
expect_eq "$(json sug.json '([(f["file"], f["rule"], f["resolved"]) for f in d["fixes"]], d["errors"])')" \
    "([('sug/lib.rig', 'text.trim', False)], [])" "an import with a suggestion is not fixed"

# The ownership checker runs neither on a `fixed` module nor on one that
# imports one: the move error below the fix is found once it is made.
mkdir -p own
cat >own/lib.rig <<'RIG'
pub obj Box
  pub name: String

pub fun make(m: !Map[Int, Int]) -> Box
  _ = (!m).put_new(1, 1)
  Box(name: String("x"))
RIG
cat >own/main.rig <<'RIG'
use lib

sub main()
  m = Map[Int, Int]()
  b = lib.make(!m)
  c = <b
  print(c.name, b.name)
RIG
"$RIG" check --fixes=json own/main.rig >own.json 2>/dev/null
expect_eq "$(json own.json '([f["rule"] for f in d["fixes"]], d["errors"])')" "(['Map.put_new'], [])" "no ownership below a fixed import"
apply own.json
"$RIG" check --fixes=json own/main.rig >own2.json 2>/dev/null
expect_rc $? 1 "the program fixed, with its move error"
expect_eq "$(json own2.json '(d["fixes"], [(e["file"], e["line"]) for e in d["errors"]])')" "([], [('own/main.rig', 7)])" "the move error, once the fix is made"

cat >self.rig <<'RIG'
use std.math

sub main()
  s = String("a")
  t = <s
  x: Float = math.PI
  print(s, t, x)
RIG
"$RIG" check --fixes=json self.rig >self.json 2>/dev/null
expect_eq "$(json self.json '([(f["rule"], f["resolved"]) for f in d["fixes"]], d["errors"])')" "([('math.PI', True)], [])" "no ownership in a fixed module"
apply self.json
"$RIG" check --fixes=json self.rig >self2.json 2>/dev/null
expect_eq "$(json self2.json '(d["fixes"], [e["line"] for e in d["errors"]])')" "([], [7])" "the module fixed, with its move error"

# The check of a module reads nothing of an import that a later pass of
# the import's writes (ownership's plain requirements and old `none`s,
# the proofs, the lowering): a module below a `fixed` import is checked
# exactly as below the import fixed. (In a self-checking rig, as the
# suite's is, such a read panics: `sema.SemContext.readLate`.)
mkdir -p same
cat >same/lib.rig <<'RIG'
use std.math

pub obj Box
  pub name: String
  pub n: Int

pub fun first[T](xs: ?List[T]) -> T?
  if xs.len == 0
    return none
  xs[0]

pub fun keep[T](x: T) -> T
  x

pub fun clamp(i: Int) -> Int
  i if i < 10 else 9

pub fun make(s: String) -> Box
  Box(name: <s, n: 1)

pub fun reset(b: !Box)
  o: Int? = 1
  o = none
  b.n = o ?? 0

pub fun area(r: Float) -> Float
  math.PI * r * r
RIG
cat >same/main.rig <<'RIG'
use lib

sub main()
  xs = List[Int]([1, 2, 3])
  f = lib.first(?xs) ?? 0
  b = lib.make(String("x"))
  lib.reset(!b)
  k = lib.keep(b.n)
  w: String = lib.clamp(f) + k
  print(w, b.name, lib.area(1.0))
RIG
"$RIG" check --fixes=json same/main.rig >same.json 2>err.txt
expect_rc $? 1 "a module below a fixed import, with an error of its own"
[[ ! -s err.txt ]] || fail $? "the check below a fixed import: $(cat err.txt)"
expect_eq "$(json same.json '[f["rule"] for f in d["fixes"]]')" "['math.PI']" "the import's fix"
json same.json '[(e["file"], e["line"], e["col"], e["message"]) for e in d["errors"]]' >below.txt
apply same.json
"$RIG" check --fixes=json same/main.rig >same2.json 2>/dev/null
json same2.json '[(e["file"], e["line"], e["col"], e["message"]) for e in d["errors"]]' >clean.txt
[[ -s below.txt && $(cat below.txt) != "[]" ]] || fail $? "the module below a fixed import reports no error of its own"
expect_eq "$(cat below.txt)" "$(cat clean.txt)" "the check below a fixed import and below the import fixed"

# A word whose new spelling is a literal is not checked as it, so the
# checks that test a leaf for `none` draw nothing more: one error each.
cat >word.rig <<'RIG'
fun h(x: Int?) -> Int
  if x == nil
    return 0
  if x != None
    return 1
  x ?? 2

J = True

sub main()
  print(h(1), J)
RIG
"$RIG" check --fixes=json word.rig >word.json 2>/dev/null
expect_eq "$(json word.json '(sorted((f["line"], f["rule"], f["resolved"]) for f in d["fixes"]), d["errors"])')" \
    "([(2, 'name.nil', False), (4, 'name.None', False), (8, 'name.True', False)], [])" "a literal word: its fix alone"
apply word.json
"$RIG" check word.rig >/dev/null 2>&1 || fail $? "the literal words fixed do not check"

# A module's member read as its new name is that member wherever the
# check looks: a module constant of it is known at compile time.
cat >konst.rig <<'RIG'
use std.math

K = math.PI * 2.0

sub main()
  print(K)
RIG
"$RIG" check --fixes=json konst.rig >konst.json 2>/dev/null
expect_eq "$(json konst.json '([(f["rule"], f["resolved"]) for f in d["fixes"]], d["errors"])')" "([('math.PI', True)], [])" "a module constant of a renamed member"

# `println` is checked as `print` only where it is called.
cat >value.rig <<'RIG'
sub main()
  f = println
  print(f)
RIG
"$RIG" check --fixes=json value.rig >value.json 2>/dev/null
expect_eq "$(json value.json '[(f["rule"], f["resolved"]) for f in d["fixes"]]')" "[('name.println', False)]" "println as a value"

# A module's errors come in order of position, a token's among them.
cat >order.rig <<'RIG'
sub main()
  a: Int? = nil
  b = true && false
  print(a, b)
RIG
out=$("$RIG" check order.rig 2>&1)
expect_eq "$(grep -o 'order.rig:[0-9]*:[0-9]*: error' <<<"$out" | tr '\n' ' ')" "order.rig:2:13: error order.rig:3:12: error " "errors in order of position"

# A member read as its new name is that member as a pattern too: a
# constant a `match` arm names is compared with, not rejected as a
# constant; one no pattern may name (a `Static`) draws the error its
# new name draws.
cat >pat.rig <<'RIG'
use std.utf8
use std.unicode

fun pick(v: Int) -> Int
  match v
    unicode.VERSION => 1
    _ => 2

sub main()
  r = utf8.REPLACEMENT
  match r
    utf8.REPLACEMENT => print(1)
    _ => print(2)
  print(pick(1))
RIG
"$RIG" check --fixes=json pat.rig >pat.json 2>/dev/null
expect_eq "$(json pat.json 'sorted((f["line"], f["rule"], f["resolved"]) for f in d["fixes"])')" \
    "[(6, 'unicode.VERSION', True), (10, 'utf8.REPLACEMENT', True), (12, 'utf8.REPLACEMENT', True)]" "renamed constants as patterns"
json pat.json '[(e["line"], e["col"], e["message"].replace("VERSION", "version")) for e in d["errors"]]' >pat.before
apply pat.json
"$RIG" check --fixes=json pat.rig >pat2.json 2>/dev/null
json pat2.json '[(e["line"], e["col"], e["message"]) for e in d["errors"]]' >pat.after
expect_eq "$(cat pat.before)" "$(cat pat.after)" "a renamed constant as a pattern, and its new name"
expect_has "$(cat pat.after)" "(6, 5, " "the \`Static\` constant's own error"
expect_eq "$(json pat2.json 'len(d["errors"])')" "1" "the one real error"

# A generic body's stated copy bound is a resolved fix, and the module is
# still checked for ownership, so another function's real error is among
# `errors`, not found only once the bound is written.
cat >bound.rig <<'RIG'
obj Box[T]
  value: T

fun cp[T](b: ?Box[T]) -> T
  b.value

fun helper(s: String) -> Int
  t = <s
  print(s)
  1

sub main()
  i = Box(value: 7)
  print(cp(?i), helper(String("x")))
RIG
"$RIG" check --fixes=json bound.rig >bound.json 2>/dev/null
expect_rc $? 1 "rig check --fixes=json of a bound and a use after a move"
expect_eq "$(json bound.json '[(f["rule"], f["resolved"]) for f in d["fixes"]]')" "[('bounds.write', True)]" "the bound's fix"
expect_eq "$(json bound.json '[(e["line"], e["message"]) for e in d["errors"]]')" "[(9, 'use of \`s\` after move')]" "helper's error"

