# `rig check --fixes=json` prints every error as one JSON document on
# stdout: those that carry a fix from the fix-it table (src/fixits.zig)
# under `fixes`, with the rule, its kind, and its edits as byte ranges of
# the file as it is on disk, and the rest under `errors`. Notes are left
# out, and nothing is capped.
source "$ROOT/test/cli/_lib.sh"

# json FILE EXPR: EXPR, in Python, of the JSON document in FILE (`d`).
json() { python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"; }

cat >old.rig <<'RIG'
use std.math

sub main()
  m = Map[Int, Int]()
  _ = !m.put_new(1, 2)
  x: Float? = nil
  print(math.PI, x)
RIG
"$RIG" check --fixes=json old.rig >out.json 2>err.txt
expect_rc $? 1 "rig check --fixes=json of a program with old spellings"
[[ ! -s err.txt ]] || fail $? "rig check --fixes=json writes to stderr: $(cat err.txt)"
expect_eq "$(json out.json 'd["rig"] != ""')" "True" "the document names rig's version"
expect_eq "$(json out.json 'len(d["errors"])')" "0" "no error but the fixes"
expect_eq "$(json out.json '[(f["rule"], f["kind"], f["resolved"], f["line"], f["col"]) for f in d["fixes"]]')" \
    "[('Map.put_new', 'exact', True, 5, 10), ('name.nil', 'exact', False, 6, 15), ('math.PI', 'exact', True, 7, 14)]" "the three fixes, the literal word's not resolved"
expect_eq "$(json out.json '[[(e["file"], e["start"], e["end"], e["text"]) for e in f["edits"]] for f in d["fixes"]]')" \
    "[[('old.rig', 56, 63, 'put_if_absent')], [('old.rig', 84, 87, 'none')], [('old.rig', 101, 103, 'pi')]]" "the edits"
expect_eq "$(json out.json 'd["fixes"][1]["message"]')" "use of unbound name \`nil\`; Rig's absent value is \`none\`" "a fix's message is the error's"

# Each edit names the bytes of the old spelling, and the edits applied
# give a program that checks.
expect_eq "$(json out.json '[open("old.rig", "rb").read()[e["start"]:e["end"]].decode() for f in d["fixes"] for e in f["edits"]]')" \
    "['put_new', 'nil', 'PI']" "the bytes each edit replaces"
python3 - out.json old.rig new.rig <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
src = open(sys.argv[2], "rb").read()
for e in sorted((e for f in d["fixes"] for e in f["edits"]), key=lambda e: -e["start"]):
    src = src[:e["start"]] + e["text"].encode() + src[e["end"]:]
open(sys.argv[3], "wb").write(src)
PY
out=$("$RIG" check new.rig 2>&1) || fail $? "the fixed program does not check: $out"

# A suggestion carries no edit, and an error with no fix is listed under
# `errors`, with its place; a note is not listed.
cat >mixed.rig <<'RIG'
use std.text

sub main()
  print(text.trim(" a "))
  print(nope)
RIG
"$RIG" check --fixes=json mixed.rig >mixed.json 2>/dev/null
expect_rc $? 1 "rig check --fixes=json of a program with a suggestion and an error"
expect_eq "$(json mixed.json '[(f["rule"], f["kind"], f["edits"]) for f in d["fixes"]]')" "[('text.trim', 'suggestion', [])]" "a suggestion"
expect_eq "$(json mixed.json '[(e["file"], e["line"], e["col"]) for e in d["errors"]]')" "[('mixed.rig', 5, 9)]" "the error with no fix"

# An exact row is a suggestion where its new spelling would mean
# something else: `println` beside a `sub print` of the program's own.
cat >shadow.rig <<'RIG'
sub print(x: Int)
  pass

sub main()
  println(1)
RIG
"$RIG" check --fixes=json shadow.rig >shadow.json 2>/dev/null
expect_eq "$(json shadow.json '[(f["rule"], f["kind"], f["edits"]) for f in d["fixes"]]')" "[('name.println', 'suggestion', [])]" "println beside a print of the program's own"

# A message that quotes a byte that is not UTF-8 gives valid JSON, the
# byte written as U+FFFD.
printf 'sub main()\n  print("a\xffb".len())\n' >badutf.rig
"$RIG" check --fixes=json badutf.rig >badutf.json 2>/dev/null
expect_eq "$(python3 -c 'import json, sys; d = json.loads(open(sys.argv[1], "rb").read().decode("utf-8")); print(d["fixes"][0]["rule"], "a\ufffdb" in d["fixes"][0]["message"])' badutf.json)" "habit.len_call True" "a byte that is not UTF-8"

# A directory module: each edit's offsets are into its own file.
mkdir -p app
cat >app/a.rig <<'RIG'
use std.math

pub fun half() -> Float
  math.PI / 2.0
RIG
cat >app/b.rig <<'RIG'
use std.math

sub main()
  print(half(), math.E)
RIG
"$RIG" check --fixes=json app >app.json 2>/dev/null
expect_rc $? 1 "rig check --fixes=json of a directory module"
expect_eq "$(json app.json 'sorted((e["file"], e["start"], e["end"], open(e["file"], "rb").read()[e["start"]:e["end"]].decode(), e["text"]) for f in d["fixes"] for e in f["edits"])')" \
    "[('app/a.rig', 45, 47, 'PI', 'pi'), ('app/b.rig', 46, 47, 'E', 'e')]" "each edit in its own file"

# A member's fix renames the member, not a module given the same name:
# `E.E` through `use std.math as E`, where a size goes too, whose error
# spans the member.
cat >alias.rig <<'RIG'
use std.math as E

sub main()
  a: [E.E]U8 = [2 of 0]
  print(a)
RIG
"$RIG" check --fixes=json alias.rig >alias.json 2>/dev/null
expect_eq "$(json alias.json '[(e["start"], e["end"], open("alias.rig", "rb").read()[e["start"]-2:e["end"]].decode(), e["text"]) for f in d["fixes"] for e in f["edits"]]')" \
    "[(38, 39, 'E.E', 'e')]" "the member of a module spelled as it"

# A rewrite is exact only where it keeps the meaning and compiles: not
# with a comment between the self and a leading-dot call (it would go
# into the template), a sigil on the call, `??` moving out of a place
# that does not copy, or an index counted from the end; a call's result
# is taken out exact, and a self in parentheses fills a template's
# parentheses without its own.
cat >habits.rig <<'RIG'
fun make() -> String?
  String("a")

sub main()
  n: Int? = 3
  x = n # the count
    .unwrap()
  o: String? = String("b")
  s = o.unwrap()
  t = ?o.unwrap()
  u = make().unwrap()
  xs = List[Int]([1, 2])
  y = !xs.delete_at(-1)
  q = String("c")
  print(x, s, t, u, y, (<q).to_string())
RIG
"$RIG" check --fixes=json habits.rig >habits.json 2>/dev/null
expect_eq "$(json habits.json '[(f["rule"], f["line"], f["kind"], [e["text"] for e in f["edits"]]) for f in d["fixes"]]')" \
    "[('habit.unwrap', 7, 'suggestion', []), ('habit.unwrap', 9, 'suggestion', []), ('habit.unwrap', 10, 'suggestion', []), ('habit.unwrap', 11, 'exact', ['make() ?? panic(\"unwrap\")']), ('habit.delete_at', 13, 'suggestion', []), ('habit.to_string', 15, 'exact', ['String(<q)'])]" \
    "where a rewrite or rename is exact"

# An added `use` goes above the first code and its doc comment, past a
# `#!` line, with the file's line ending, and two errors it fixes list
# it once; a module imported under another name is a suggestion to
# write that name.
printf '#!/usr/bin/env rig\r\n# A doc.\r\nsub main()\r\n  print(text.count("ab", "a"))\r\n  print(text.count("b", "b"))\r\n' >uses.rig
"$RIG" check --fixes=json uses.rig >uses.json 2>/dev/null
expect_eq "$(json uses.json '[(f["kind"], [(e["start"], e["text"]) for e in f["edits"]]) for f in d["fixes"]]')" \
    "[('exact', [(20, 'use std.text\\r\\n\\r\\n')]), ('exact', [])]" "one added use, above the doc comment"
printf 'use std.text as t\n\nsub main()\n  print(text.count("ab", "a"))\n' >aliased.rig
"$RIG" check --fixes=json aliased.rig >aliased.json 2>/dev/null
expect_eq "$(json aliased.json '[(f["kind"], f["message"]) for f in d["fixes"]]')" \
    "[('suggestion', 'use of unbound name \`text\`; \`std.text\` is imported here as \`t\`: write \`t.count\`')]" "a module imported under another name"

# More errors than `rig check` prints are all listed.
{ printf 'sub main()\n'; for i in $(seq 1 120); do printf '  print(nil)\n'; done; } >many.rig
"$RIG" check --fixes=json many.rig >many.json 2>/dev/null
expect_eq "$(json many.json 'len(d["fixes"])')" "120" "no cap on the fixes"

# A program that checks gives an empty document and exits 0.
printf 'sub main()\n  print(1)\n' >ok.rig
"$RIG" check --fixes=json ok.rig >ok.json || fail $? "rig check --fixes=json of a program that checks"
expect_eq "$(json ok.json '(d["fixes"], d["errors"])')" "([], [])" "nothing to fix"

out=$("$RIG" emit --fixes=json ok.rig 2>&1)
expect_rc $? 2 "rig emit --fixes=json"
expect_has "$out" '`--fixes` applies to check' "rig emit --fixes=json"
