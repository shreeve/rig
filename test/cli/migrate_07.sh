# tools/migrate-0.7.py: the fix loop applies every exact fix of `rig
# check --fixes=json` and checks again until nothing is left to apply; a
# suggestion is a MANUAL line; a `# migrate: keep` line is left; the
# once-steps (the loop swap) rewrite code only, and each file once, by
# the ledger, `migrate-0.7.ledger`; a dry run changes nothing.
source "$ROOT/test/cli/_lib.sh"

# The fixtures live under the suite's work folder, inside Rig's own
# checkout: git must not find Rig's repository from them, or a ledger
# would land at its top.
export GIT_CEILING_DIRECTORIES=$(pwd -P)
unset GIT_DIR GIT_WORK_TREE
# Rig's own ledger, which no fixture may change.
ledger_before=$(cat "$ROOT/migrate-0.7.ledger" 2>/dev/null)

mig() { python3 "$ROOT/tools/migrate-0.7.py" --rig "$RIG" "$@"; }
# The fix loop alone, for the fixtures in no git repository, where the
# once-steps would need a --ledger.
fixes() { mig --once-steps=off "$@"; }

# ---- the fix loop over a tree: a directory module, its `_test.rig`
# file among its files, and a program whose imported file is fixed in
# round one and its own text in round two.
mkdir -p tree/app
cat >tree/app/a.rig <<'RIG'
use std.math

pub fun half() -> Float
  math.PI / 2.0
RIG
cat >tree/app/b.rig <<'RIG'
use std.math

pub fun e() -> Float
  math.E
RIG
cat >tree/app/a_test.rig <<'RIG'
use std.math

test "half"
  print(half() < math.PI)
RIG
cat >tree/lib.rig <<'RIG'
pub fun f() -> Int
  m = Map[Int, Int]()
  _ = !m.put_new(1, 2)
  m.len
RIG
cat >tree/main.rig <<'RIG'
use std.math
use app
use lib

sub main()
  x: Float? = nil
  print(lib.f(), app.half(), app.e(), math.PI, x)
RIG
cp -R tree before

out=$(fixes tree 2>err.txt)
expect_rc $? 0 "a dry run of a tree it can fix"
expect_has "$out" "-  math.PI / 2.0" "the dry run's diff"
expect_has "$out" "+  math.pi / 2.0" "the dry run's diff"
diff -r before tree >/dev/null || fail $? "a dry run changed the tree: $(diff -r before tree)"
[[ ! -e tree/migrate-0.7.ledger ]] || fail $? "a dry run wrote a ledger"
expect_has "$(cat err.txt)" "5 files would change" "the dry run's count"

out=$(fixes --apply tree 2>err.txt)
expect_rc $? 0 "--apply on a tree it can fix: $(cat err.txt)"
expect_has "$out" "tree/app/a.rig:4: PI -> pi (math.PI)" "an edit in a directory module"
expect_has "$out" "tree/app/a_test.rig:4: PI -> pi (math.PI)" "an edit in a directory module's test file"
expect_has "$out" "tree/lib.rig:3: put_new -> put_if_absent (Map.put_new)" "the imported file's edit"
expect_has "$out" "tree/main.rig:6: nil -> none (name.nil)" "the program's own edit, a round later"
expect_has "$out" "tree/main.rig:7: PI -> pi (math.PI)" "the program's own edit"
expect_eq "$(sed -n 7p tree/main.rig)" "  print(lib.f(), app.half(), app.e(), math.pi, x)" "main.rig fixed"
out=$("$RIG" check tree/main.rig 2>&1) || fail $? "the migrated program does not check: $out"
[[ ! -e tree/migrate-0.7.ledger ]] || fail $? "a run with no once-step wrote a ledger"

# A second run changes nothing.
cp -R tree again
out=$(fixes --apply tree 2>err.txt)
expect_rc $? 0 "a second run"
expect_eq "$out" "" "a second run prints nothing"
diff -r again tree >/dev/null || fail $? "a second run changed the tree"

# ---- a suggestion is MANUAL, and leaves the run failing; a kept line
# keeps its old spelling.
mkdir -p manual
cat >manual/main.rig <<'RIG'
use std.text
use std.math

sub main()
  print(text.trim(" a "))
  print(math.PI)  # migrate: keep
  print(math.E)
RIG
out=$(fixes --apply manual 2>/dev/null)
expect_rc $? 1 "a run that leaves a suggestion"
expect_has "$out" "MANUAL manual/main.rig:5: " "the suggestion"
expect_has "$out" "KEPT manual/main.rig:6: no member \`PI\`" "the kept line"
expect_has "$out" "manual/main.rig:7: E -> e (math.E)" "the line beside it"
expect_eq "$(sed -n 5,7p manual/main.rig)" '  print(text.trim(" a "))
  print(math.PI)  # migrate: keep
  print(math.e)' "only the exact fix on a line not kept"

# An error with no fix is listed, and fails the run.
mkdir -p broken
printf 'sub main()\n  print(nope)\n' >broken/main.rig
out=$(fixes --apply broken 2>/dev/null)
expect_rc $? 1 "a run that leaves an error"
expect_has "$out" "ERROR broken/main.rig:2: " "the error"

# ---- a name a header binds, kept: the `?` goes at each keep, in an
# imported module first and then in what imports it.
mkdir -p kept
cat >kept/lib.rig <<'RIG'
pub fun longest(text: ?String) -> String
  body = +text
  best: ?String = ""
  for line in body.lines()
    best = line if line.len > best.len
  +best
RIG
cat >kept/main.rig <<'RIG'
use lib

enum Item
  named(n: String)
  other

obj Out
  item: Item

fun name(o: ?Out) -> ?String
  match o.item
    .named(n) => return n
    .other => return ""

sub main()
  text = String("a:b\nccc\nd")
  seen: List[?String] = List()
  for line in text.lines()
    !seen.push(line)
  for line in ?text.lines()
    !seen.push(line)
  if text.split_once(":") as key, rest
    !seen.push(key)
    !seen.push(rest[..1])
  print(lib.longest(text), seen, name(Out(item: .named(n: String("x")))))
RIG
out=$(fixes --apply kept 2>err.txt)
expect_rc $? 0 "names kept from a header: $(cat err.txt)"
expect_eq "$(sed -n 5p kept/lib.rig)" "    best = ?line if line.len > best.len" "a name kept in a module"
# `match o.item` over `o: ?Out` reads `?o.item` (a place reached through a
# read view is one), so the payload it binds is a read view already.
expect_eq "$(sed -n 12p kept/main.rig)" "    .named(n) => return n" "a payload returned"
expect_eq "$(sed -n 19,25p kept/main.rig)" '    !seen.push(?line)
  for line in ?text.lines()
    !seen.push(line)
  if text.split_once(":") as key, rest
    !seen.push(?key)
    !seen.push(?rest[..1])
  print(lib.longest(text), seen, name(Out(item: .named(n: String("x")))))' "each keep of one, a marked header left"
expect_eq "$("$RIG" run kept/main.rig 2>&1)" 'a:b ["a:b", "ccc", "d", "a:b", "ccc", "d", "a", "b"] x' "the migrated program"

# ---- CRLF and UTF-8: byte offsets, and line ends kept.
mkdir -p bytes
printf 'use std.math\r\n\r\nsub main()\r\n  print("h\xc3\xa9llo \xe2\x9c\x93", math.PI)\r\n' >bytes/crlf.rig
printf 'use std.math\n\nsub main()\n  s = "\xe2\x9c\x93\xe2\x9c\x93"\n  print(s, math.PI, math.E)\n' >bytes/utf8.rig
fixes --apply bytes >/dev/null 2>&1 || fail $? "CRLF and UTF-8 files"
expect_eq "$(od -An -c bytes/crlf.rig | tr -s ' ' | tr -d '\n')" "$(printf 'use std.math\r\n\r\nsub main()\r\n  print("h\xc3\xa9llo \xe2\x9c\x93", math.pi)\r\n' | od -An -c | tr -s ' ' | tr -d '\n')" "a CRLF file with UTF-8 before the fix"
expect_eq "$(sed -n 5p bytes/utf8.rig)" "  print(s, math.pi, math.e)" "a UTF-8 file"

# ---- test files and Markdown: a case or block that runs is fixed; a
# `fail` or `fix` case, and a ```rig reject block, hold old spellings on
# purpose and are left.
mkdir -p units
cat >units/m.rig.test <<'RIG'
use std.math

test "pi", 3.14159
  Float(Int(math.PI * 100000.0)) / 100000.0

fail "old pi", "no member `PI`"
  print(math.PI)

fix "math.PI", "print(math.pi)"
  print(math.PI)

test "e and pi"
  print(math.E > 2.0, math.PI > 3.0)
RIG
cat >units/doc.md <<'MD'
# Doc

```rig
use std.math

sub main()
  print(math.PI > 3.0)
```

```rig reject
use std.math

sub main()
  print(math.PI)
```

```error
no member `PI`
```
MD
out=$(fixes --apply units 2>err.txt)
expect_rc $? 0 "test and Markdown files: $out $(cat err.txt)"
expect_eq "$(sed -n 4p units/m.rig.test)" "  Float(Int(math.pi * 100000.0)) / 100000.0" "a test case's last line, printed"
expect_eq "$(sed -n 7p units/m.rig.test)" "  print(math.PI)" "a fail case"
expect_eq "$(sed -n 10p units/m.rig.test)" "  print(math.PI)" "a fix case"
expect_eq "$(sed -n 13p units/m.rig.test)" "  print(math.e > 2.0, math.pi > 3.0)" "a test case"
expect_eq "$(sed -n 7p units/doc.md)" "  print(math.pi > 3.0)" "a checked block"
expect_eq "$(sed -n 14p units/doc.md)" "  print(math.PI)" "a reject block"

# ---- an unused `use`: its line goes, with its line break, and in a test
# case with its indentation too; a hidden character in text is written
# as its escape, and one in a comment is MANUAL.
mkdir -p unused
printf 'use std.math\nuse std.text\n\nsub main()\n  print(math.e > 2.0, "a\xe2\x80\x8bb".len)\n' >unused/main.rig
cat >unused/u.rig.test <<'RIG'
# Cases.

test "one", "1"
  use std.math
  print(1)
RIG
printf '# a\xe2\x80\xaeb\nsub main()\n  print(1)\n' >unused/c.rig
out=$(fixes --apply unused 2>/dev/null)
expect_rc $? 1 "a run that leaves a hidden character in a comment"
expect_has "$out" "unused/main.rig:2: use std.text" "the unused use deleted"
expect_has "$out" "(use.unused)" "its rule"
expect_has "$out" "(hidden.text)" "the hidden character in text"
expect_has "$out" "MANUAL unused/c.rig:1: bidirectional control character U+202E in a comment" "the one in a comment"
expect_eq "$(cat unused/main.rig)" 'use std.math

sub main()
  print(math.e > 2.0, "a\u{200b}b".len)' "main.rig fixed"
expect_eq "$(sed -n 3,4p unused/u.rig.test)" 'test "one", "1"
  print(1)' "a case's use deleted with its indentation"

# ---- the last two lines unused uses, with no line break at the end:
# their edits do not overlap, so a client applies them all at once, and
# each report line names the line it deleted. A hidden character after
# a `\` (an invalid escape) is MANUAL: its escape would write a
# backslash. A comment after an unused use stays.
mkdir -p lastuses
printf 'sub main()\n  print(1)\n\nuse std.text\nuse std.os' >lastuses/main.rig
$RIG check --fixes=json lastuses/main.rig >fixes.json
python3 - fixes.json <<'PY' || fail $? "the use.unused edits overlap: $(cat fixes.json)"
import json, sys
edits = sorted((e["start"], e["end"]) for f in json.load(open(sys.argv[1]))["fixes"] for e in f["edits"])
assert len(edits) == 2 and edits[0][1] <= edits[1][0], edits
PY
printf 'use std.text # for later\nuse std.math\n\nsub main()\n  print(math.gcd(4, 6))\n' >lastuses/c.rig
printf 'sub main()\n  print("a\\\xe2\x80\x8bb")\n' >lastuses/b.rig
cp lastuses/b.rig b.orig
out=$(fixes --apply lastuses 2>/dev/null)
expect_has "$out" "lastuses/main.rig:4: use std.text ->  (use.unused)" "the first use's report line"
expect_has "$out" "lastuses/main.rig:5: use std.os ->  (use.unused)" "the last use's report line"
expect_eq "$(cat lastuses/main.rig)" 'sub main()
  print(1)' "both uses deleted in one round"
expect_eq "$(sed -n 1p lastuses/c.rig)" "# for later" "the comment after an unused use"
expect_has "$out" "MANUAL lastuses/b.rig:2: hidden character U+200B in text" "a hidden character after a backslash"
cmp -s b.orig lastuses/b.rig || fail $? "the text after a backslash changed: $(cat lastuses/b.rig)"

# ---- overlapping edits: a fake `rig` whose rules are `ab` -> `X` and
# `ba` -> `b` (and, for a file named loop.rig, `a` -> `aa`). In `aba` the
# two overlap; the later applies in round one, and the other, which the
# check gives again, in round two.
cat >fake-rig <<'PY'
#!/usr/bin/env python3
import json, os, sys
target = sys.argv[-1]
files = [os.path.join(target, f) for f in sorted(os.listdir(target))] if os.path.isdir(target) else [target]
fixes = []
for f in files:
    data = open(f, "rb").read()
    rules = [(b"a", "aa")] if f.endswith("loop.rig") else [(b"ab", "X"), (b"ba", "b")]
    for old, new in rules:
        at = data.find(old)
        while at >= 0:
            fixes.append({"rule": "fake." + new, "kind": "exact", "severity": "error", "resolved": False, "file": f,
                          "line": 1, "col": at + 1, "message": "fake",
                          "edits": [{"file": f, "start": at, "end": at + len(old), "text": new}]})
            at = data.find(old, at + 1)
print(json.dumps({"rig": "fake", "fixes": fixes, "errors": []}))
sys.exit(1 if fixes else 0)
PY
chmod +x fake-rig
mkdir -p overlap
printf 'aba\n' >overlap/o.rig
out=$(python3 "$ROOT/tools/migrate-0.7.py" --rig "$PWD/fake-rig" --once-steps=off --apply overlap 2>/dev/null)
expect_rc $? 0 "overlapping edits: $out"
expect_eq "$out" "overlap/o.rig:1: ba -> b (fake.b)
overlap/o.rig:1: ab -> X (fake.X)" "the overlapping edit waits a round"
expect_eq "$(cat overlap/o.rig)" "X" "both rules applied"

# Fixes that never end stop after 10 rounds, and fail the run.
mkdir -p endless
printf 'a\n' >endless/loop.rig
out=$(python3 "$ROOT/tools/migrate-0.7.py" --rig "$PWD/fake-rig" --once-steps=off --apply endless 2>&1)
expect_rc $? 1 "fixes that never end"
expect_has "$out" "fixes still to make after 10 rounds" "fixes that never end"
expect_eq "$(tr -d '\n' <endless/loop.rig | wc -c | tr -d ' ')" "1024" "ten rounds, each doubling the file"

# ---- the loop swap, a once-step: code only, each file once.
mkdir -p loops/src
( cd loops && git init -q . )
cat >loops/src/main.rig <<'RIG'
sub main()
  xs = [10, 20]
  for x, i in xs
    print(i, x)
  s = "for x, i in xs"  # for x, i in xs
  t = `for a, b in {xs.len}`
  print(s, t)
  for y, j in xs  # migrate: keep
    print(j, y)
RIG
cat >loops/notes.md <<'MD'
```rig
sub main()
  for c, k in ["a", "b"]
    print(k, c)
```

```rig reject
sub main()
  for c, k in "ab"
    print(k, c)
```

```error
something
```

Prose: `for x, i in xs`.

```rig fragment
for a, b in xs
  print(a)
```
MD
cat >loops/l.rig.test <<'RIG'
test "loop"
  for x, i in [5]
    print(i, x)

fail "an old loop", "no such"
  for x, i in [5]
    print(i, x)
RIG
cp -R loops loops-before
out=$(mig loops --once-steps=loops 2>err.txt)
expect_has "$out" "loops/src/main.rig:3: for x, i in -> for i, x in (loops)" "the swap, dry"
diff -r loops-before loops >/dev/null || fail $? "a dry run of the swap changed the tree"
[[ ! -e loops/migrate-0.7.ledger ]] || fail $? "a dry run wrote a ledger"
expect_has "$(cat err.txt)" "would enter 3 files in loops/migrate-0.7.ledger" "the dry run's ledger"

out=$(mig --apply --once-steps=loops loops 2>/dev/null)
expect_has "$out" "loops/src/main.rig:3: for x, i in -> for i, x in (loops)" "the swap"
expect_has "$out" "loops/notes.md:3: for c, k in -> for k, c in (loops)" "the swap in a doc block"
expect_has "$out" "CHECK loops/src/main.rig:5: for x, i in (loops)" "a loop in a string or a comment"
expect_has "$out" "CHECK loops/src/main.rig:6: for a, b in (loops)" "a loop in a template's text"
expect_has "$out" "CHECK loops/l.rig.test:6: for x, i in (loops)" "a loop in a fail case"
expect_has "$out" "CHECK loops/notes.md:9: for c, k in (loops)" "a loop in a reject block"
expect_has "$out" "CHECK loops/notes.md:17: for x, i in (loops)" "a loop in prose"
expect_has "$out" "CHECK loops/notes.md:20: for a, b in (loops)" "a loop in a fragment"
expect_eq "$(grep -c 'CHECK loops/src/main.rig:8' <<<"$out")" "0" "a kept line has no CHECK"
expect_eq "$(sed -n 3p loops/src/main.rig)" "  for i, x in xs" "the loop swapped"
expect_eq "$(sed -n 5,6p loops/src/main.rig)" '  s = "for x, i in xs"  # for x, i in xs
  t = `for a, b in {xs.len}`' "a string, a comment, and a template's text left"
expect_eq "$(sed -n 8p loops/src/main.rig)" "  for y, j in xs  # migrate: keep" "a kept loop left"
expect_eq "$(sed -n 2p loops/l.rig.test)" "  for i, x in [5]" "a test case's loop swapped"
expect_eq "$(sed -n 6p loops/l.rig.test)" "  for x, i in [5]" "a fail case's loop left"
expect_eq "$(sed -n 9p loops/notes.md)" "  for c, k in \"ab\"" "a reject block left"
[[ -f loops/migrate-0.7.ledger ]] || fail $? "no ledger at the git top level"
expect_eq "$(grep -v '^#' loops/migrate-0.7.ledger | cut -d' ' -f1,3)" "loops l.rig.test
loops notes.md
loops src/main.rig" "the ledger's rows"
expect_eq "$(grep ' src/main.rig$' loops/migrate-0.7.ledger | cut -d' ' -f2)" "$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' loops/src/main.rig)" "the ledger's hash is the file's"

# A second run swaps nothing back, though `for i, x` reads as an old loop.
cp -R loops loops-once
out=$(mig --apply --once-steps=loops loops 2>/dev/null)
expect_eq "$(grep -c '(loops)' <<<"$out")" "0" "a second run swaps nothing"
diff -r loops-once loops >/dev/null || fail $? "a second run changed the tree: $(diff -r loops-once loops)"

# A file moved unchanged is known by its hash.
mv loops/src/main.rig loops/src/moved.rig
out=$(mig --apply --once-steps=loops loops 2>/dev/null)
expect_rc $? 0 "a moved file"
expect_eq "$(sed -n 3p loops/src/moved.rig)" "  for i, x in xs" "a moved file is not swapped twice"
expect_has "$(cat loops/migrate-0.7.ledger)" " src/moved.rig" "the moved file entered"

# A file the ledger has not seen, under a path it holds files under, may
# be 0.7 code: it is reported, not swapped, and the run fails.
printf 'sub main()\n  for n, line in ["a", "b"]\n    print(n, line)\n' >loops/src/new.rig
out=$(mig --apply --once-steps=loops loops 2>/dev/null)
expect_rc $? 1 "an unseen file"
expect_has "$out" "UNSEEN loops/src/new.rig:2: for n, line in (loops)" "an unseen file"
expect_eq "$(sed -n 2p loops/src/new.rig)" '  for n, line in ["a", "b"]' "an unseen file is not swapped"
grep -q ' src/new.rig$' loops/migrate-0.7.ledger && fail "an unseen file entered"
expect_has "$out" "If this file is still 0.6 order: --once-steps=loops --swap loops/src/new.rig" "an unseen file's way out"
# One of 0.7 code is entered as it is with --mark, which says what it
# did not change ...
out=$(mig --apply --once-steps=loops --mark loops/src/new.rig 2>/dev/null) || fail $? "--mark"
expect_has "$out" "MARKED loops/src/new.rig:2: for n, line in -> for line, n in (loops)" "--mark prints each change not made"
expect_eq "$(sed -n 2p loops/src/new.rig)" '  for n, line in ["a", "b"]' "a marked file is not swapped"
out=$(mig --apply --once-steps=loops loops 2>/dev/null)
expect_rc $? 0 "a marked file is held: $out"
# ... and one of 0.6 code is swapped by --swap FILE, and only so: not by
# naming the step and the file.
printf 'sub main()\n  for v, n in [1]\n    print(n, v)\n' >loops/src/old.rig
mig --apply --once-steps=loops loops/src/old.rig >/dev/null 2>&1
expect_eq "$(sed -n 2p loops/src/old.rig)" "  for v, n in [1]" "a file named is not swapped"
out=$(mig --apply --once-steps=loops --swap loops/src 2>&1)
expect_rc $? 2 "--swap of a folder"
out=$(mig --apply --once-steps=loops --swap loops/src/moved.rig 2>&1)
expect_rc $? 2 "--swap of a file the ledger holds"
mig --apply --once-steps=loops --swap loops/src/old.rig loops >/dev/null 2>&1 || fail $? "--swap FILE"
expect_eq "$(sed -n 2p loops/src/old.rig)" "  for n, v in [1]" "--swap FILE"
grep -q ' src/old.rig$' loops/migrate-0.7.ledger || fail $? "--swap FILE entered"

# A file the ledger holds whose bytes changed (a 0.6 branch merged since)
# is reported with what the step would change, and its row is kept.
cp loops/migrate-0.7.ledger ledger-before
printf 'sub other()\n  for e, k in [5, 6]\n    print(k, e)\n' >>loops/src/moved.rig
cp loops/src/moved.rig moved-before.rig
out=$(mig --apply --once-steps=loops loops 2>/dev/null)
expect_rc $? 1 "a changed file"
expect_has "$out" "CHANGED loops/src/moved.rig:11: for e, k in (loops)" "a changed file"
cmp -s moved-before.rig loops/src/moved.rig || fail $? "a changed file was swapped"
cmp -s ledger-before loops/migrate-0.7.ledger || fail $? "a changed file's row moved"

# On a disk that ignores case, `LOOPS` is `loops`: one key, no second row.
if [[ -d LOOPS ]]; then
    out=$(mig --apply --once-steps=loops LOOPS/SRC 2>/dev/null)
    expect_has "$out" "CHANGED " "the same file by another case"
    cmp -s moved-before.rig loops/src/moved.rig || fail $? "a path in another case was swapped"
    grep -q ' SRC/' loops/migrate-0.7.ledger && fail "a row in another case"
fi

# Without its ledger the step takes the file for 0.6's, but rig warns of
# the swapped loop (`for x, i in xs`, the index named last), so the file
# is held as 0.7's: READS-0.7, nothing swapped back.
rm loops/migrate-0.7.ledger
out=$(mig --apply --once-steps=loops loops 2>/dev/null)
expect_eq "$(sed -n 3p loops/src/moved.rig)" "  for i, x in xs" "with no ledger rig holds the 0.7 loop"
expect_has "$out" "READS-0.7 loops/src/moved.rig:3:" "the held loop is named"

# A run stopped after the once-steps (here: no rig to run) has written
# the ledger, so the next run swaps nothing back. It exits 3.
mkdir -p crash
( cd crash && git init -q . )
printf 'sub main()\n  for x, i in [10, 20]\n    print(i, x)\n' >crash/a.rig
mig --apply --once-steps=loops --rig "$PWD/no-such-rig" crash >/dev/null 2>&1
expect_rc $? 3 "a run that fails"
expect_eq "$(sed -n 2p crash/a.rig)" "  for i, x in [10, 20]" "swapped before the failure"
grep -q ' a.rig$' crash/migrate-0.7.ledger 2>/dev/null || fail $? "the ledger was not written before the failure"
mig --apply --once-steps=loops crash >/dev/null 2>&1
expect_eq "$(sed -n 2p crash/a.rig)" "  for i, x in [10, 20]" "the rerun swaps nothing back"

# A link to a file outside the PATH is left, in a dry run and with --apply.
mkdir -p link/repo link/outside
( cd link/repo && git init -q . )
printf 'use std.math\n\nsub main()\n  for x, i in [1.0]\n    print(i, x, math.PI)\n' >link/outside/shared.rig
cp link/outside/shared.rig shared-before.rig
ln -s ../outside/shared.rig link/repo/a.rig
out=$(mig --once-steps=loops link/repo 2>/dev/null)
expect_rc $? 1 "a dry run with a link out"
expect_has "$out" "OUTSIDE link/repo/a.rig: " "a link out"
cmp -s shared-before.rig link/outside/shared.rig || fail $? "a dry run wrote through a link"
mig --apply --once-steps=loops link/repo >/dev/null 2>&1
cmp -s shared-before.rig link/outside/shared.rig || fail $? "--apply wrote through a link out of the PATH"

# Two runs at once on one repository take turns on its ledger: neither
# loses the other's rows. The first holds the lock through its slow
# check; the second waits, then enters its file with --mark.
mkdir -p twin/a twin/b
( cd twin && git init -q . )
printf 'sub main()\n  for x, i in [1]\n    print(i, x)\n' >twin/a/x.rig
printf 'sub main()\n  for y, j in [1]\n    print(j, y)\n' >twin/b/y.rig
printf '#!/bin/sh\nsleep 1\nexec "%s" "$@"\n' "$RIG" >slow-rig
chmod +x slow-rig
python3 "$ROOT/tools/migrate-0.7.py" --rig "$PWD/slow-rig" --apply --once-steps=loops twin/a >/dev/null 2>&1 &
pid=$!
sleep 0.5
python3 "$ROOT/tools/migrate-0.7.py" --rig "$PWD/slow-rig" --apply --once-steps=loops --mark twin/b >/dev/null 2>&1
wait $pid
expect_eq "$(grep -v '^#' twin/migrate-0.7.ledger | cut -d' ' -f1,3)" "loops a/x.rig
loops b/y.rig" "two runs' rows"
expect_eq "$(sed -n 2p twin/a/x.rig)" "  for i, x in [1]" "the first run's swap"

# A step's first run is decided for the whole repository: once its
# ledger holds a file, an unseen file is left whatever PATH names it: a
# new folder, the repository, a folder above it (h1), or an outer
# repository around it (h1b).
mkdir -p par/grow/a
( cd par/grow && git init -q . )
printf 'sub main()\n  for x, i in [1]\n    print(i, x)\n' >par/grow/a/x.rig
mig --apply --once-steps=loops par/grow/a >/dev/null 2>&1 || fail $? "migrating a/"
mkdir -p par/grow/b
printf 'sub main()\n  for n, s in ["a"]\n    print(n, s)\n' >par/grow/b/y.rig
cp par/grow/b/y.rig y-before.rig
out=$(mig --apply --once-steps=all par/grow 2>/dev/null)
expect_rc $? 1 "a new folder after the first run"
expect_has "$out" "UNSEEN par/grow/b/y.rig:2: for n, s in (loops)" "a new folder after the first run"
for p in par/grow/b par/grow par; do
    out=$(mig --apply --once-steps=loops $p 2>/dev/null)
    expect_has "$out" "UNSEEN par/grow/b/y.rig:2: " "a new folder, under the PATH $p"
    cmp -s y-before.rig par/grow/b/y.rig || fail $? "a new folder under the PATH $p was swapped"
done
mkdir -p outer/inner
( cd outer && git init -q . && printf 'inner/\n' >.gitignore )
( cd outer/inner && git init -q . )
printf 'sub main()\n  for x, i in [1]\n    print(i, x)\n' >outer/inner/a.rig
mig --apply --once-steps=loops outer/inner >/dev/null 2>&1 || fail $? "migrating the inner repository"
printf 'sub main()\n  for n, s in ["b"]\n    print(n, s)\n' >outer/inner/b.rig
printf 'sub main()\n  for y, j in [2]\n    print(j, y)\n' >outer/top.rig
out=$(mig --apply --once-steps=loops outer 2>/dev/null)
expect_has "$out" "UNSEEN outer/inner/b.rig:2: " "a nested repository's new file, under an outer PATH"
expect_eq "$(sed -n 2p outer/inner/b.rig)" '  for n, s in ["b"]' "a nested repository's new file is left"
expect_eq "$(sed -n 2p outer/top.rig)" "  for j, y in [2]" "the outer repository's first run"

# A folder renamed and a file in it edited: UNSEEN, left by a folder PATH.
mkdir -p ren/src
( cd ren && git init -q . )
printf 'sub main()\n  for x, i in [1, 2]\n    print(i, x)\n' >ren/src/a.rig
mig --apply --once-steps=loops ren >/dev/null 2>&1 || fail $? "migrating ren/"
mv ren/src ren/lib
printf '# edited\n' >>ren/lib/a.rig
cp ren/lib/a.rig a-before.rig
for p in ren/lib ren; do
    out=$(mig --apply --once-steps=loops $p 2>/dev/null)
    expect_has "$out" "UNSEEN ren/lib/a.rig:2: for i, x in (loops)" "a renamed and edited file under $p"
    cmp -s a-before.rig ren/lib/a.rig || fail $? "a renamed and edited file under $p was swapped back"
done

# In a git repository the ledger is its top level's, and --ledger may
# name only that one.
out=$(mig --apply --once-steps=loops --ledger ren/my.ledger ren 2>&1)
expect_rc $? 2 "--ledger in a git repository"
expect_has "$out" "--ledger is for files in none" "--ledger in a git repository"
[[ ! -e ren/my.ledger ]] || fail $? "--ledger in a git repository was written"
mig --once-steps=loops --ledger ren/migrate-0.7.ledger ren >/dev/null 2>&1
expect_rc $? 1 "--ledger naming the repository's own ledger"

# Outside git the ledger's place is given, never guessed.
mkdir -p nogit
printf 'sub main()\n  for x, i in [1]\n    print(i, x)\n' >nogit/a.rig
out=$(mig --apply --once-steps=loops nogit 2>&1)
expect_rc $? 2 "once-steps outside git"
expect_has "$out" "in no git repository: give --ledger PATH" "once-steps outside git"
expect_eq "$(sed -n 2p nogit/a.rig)" "  for x, i in [1]" "nothing swapped outside git"
mig --apply --once-steps=loops --ledger nogit/migrate-0.7.ledger nogit >/dev/null 2>&1 || fail $? "--ledger"
expect_eq "$(sed -n 2p nogit/a.rig)" "  for i, x in [1]" "swapped with --ledger"
grep -q ' a.rig$' nogit/migrate-0.7.ledger || fail $? "no row in the --ledger"
[[ ! -e nogit/migrate-0.7.ledger.lock ]] || fail $? "a lock left beside the --ledger"

# The step runs by default, and `--once-steps=off` runs none.
mkdir -p unnamed
( cd unnamed && git init -q . )
printf 'sub main()\n  for x, i in [1]\n    print(i, x)\n' >unnamed/main.rig
mig --apply --once-steps=off unnamed >/dev/null 2>&1
expect_eq "$(sed -n 2p unnamed/main.rig)" "  for x, i in [1]" "--once-steps=off swaps nothing"
[[ ! -e unnamed/migrate-0.7.ledger ]] || fail $? "a run with no once-step wrote a ledger"
mig --apply unnamed >/dev/null 2>&1 || fail $? "the swap by default"
expect_eq "$(sed -n 2p unnamed/main.rig)" "  for i, x in [1]" "the swap is on by default"

# A repository with no ledger takes every file for 0.6's, and the swap
# would turn a 0.7 file's loops back: `rig check` of the swapped file
# tells, for `name.len` of a String element reads `Int` there. That file
# is held (READS-0.7, not entered) while a 0.6 file beside it, which
# checks the same way in both orders, is swapped; `--swap` runs the step
# on the held file when its loops are 0.6's after all.
mkdir -p seven
( cd seven && git init -q . )
printf 'sub main()\n  names = ["ab", "cde"]\n  for i, name in names\n    print(i, name.len)\n' >seven/new.rig
printf 'sub main()\n  for x, i in [1]\n    print(i, x)\n' >seven/old.rig
cp seven/new.rig seven/new.before
out=$(mig --apply seven 2>/dev/null)
expect_eq "$(cat seven/new.rig)" "$(cat seven/new.before)" "a 0.7 file's loops are not swapped back"
expect_has "$out" "READS-0.7 seven/new.rig:3: for i, name in (loops): not run" "the held file is named"
expect_eq "$(sed -n 2p seven/old.rig)" "  for i, x in [1]" "a 0.6 file beside it is swapped"
grep -q ' new.rig$' seven/migrate-0.7.ledger && fail "the held file was entered in the ledger"
grep -q ' old.rig$' seven/migrate-0.7.ledger || fail $? "the swapped file was not entered"

# rig warns of a loop it reads in 0.6's order (`loop.index_name`, under
# "warnings"): a 0.7 loop whose body checks either way is held by that.
mkdir -p seven2
( cd seven2 && git init -q . )
printf 'sub main()\n  for i, x in [10, 20]\n    print(i, x)\n' >seven2/z.rig
cp seven2/z.rig seven2/z.before
out=$(mig --apply seven2 2>/dev/null)
expect_eq "$(cat seven2/z.rig)" "$(cat seven2/z.before)" "a 0.7 loop that checks either way is not swapped back"
expect_has "$out" "READS-0.7 seven2/z.rig:2:" "its warning holds it"

# A 0.6 file whose misread loop hides later errors: the swap unmasks two
# use-after-move errors elsewhere, which are no sign of 0.7.
mkdir -p masked
( cd masked && git init -q . )
cat >masked/a.rig <<'RIG'
sub main()
  names = ["ab", "cde"]
  for name, i in names
    print(name.len, i)
  s = "x"
  t = <s
  print(s)
  u = "y"
  v = <u
  print(u)
RIG
mig --apply masked >/dev/null 2>&1
expect_eq "$(sed -n 3p masked/a.rig)" "  for i, name in names" "errors the swap unmasks elsewhere do not hold a 0.6 file"

# A run stopped while the swapped files are checked leaves them as they were.
mkdir -p stopped
( cd stopped && git init -q . )
printf 'sub main()\n  for x, i in [10, 20]\n    print(i, x)\n' >stopped/a.rig
printf '#!/bin/bash\nkill -INT $PPID\nsleep 5\n' >stop-rig
chmod +x stop-rig
mig --apply --rig "$PWD/stop-rig" stopped >/dev/null 2>&1
expect_eq "$(sed -n 2p stopped/a.rig)" "  for x, i in [10, 20]" "a stop during the check restores the file"

# ---- the loops of 0.6 as 0.7 reads them: the swap, then the fix loop.
# A `zip`'s two names keep their order; a last `.enumerate()` is dropped,
# so `for x, i in xs.enumerate()` counts as it did; a Map's or a Set's
# `items()` is the table itself; one name stays one.
mkdir -p old
( cd old && git init -q . )
cat >old/main.rig <<'RIG'
sub main()
  xs = List[Int]([3, 1, 4])
  ys = [10, 20]
  for x, i in xs
    print(i, x)
  for x, y in xs.zip(ys)
    print(x, y)
  for x, i in xs.filter(|v| v > 1).enumerate()
    print(i, x)
  for x, i in xs.filter(
      |v| v > 1).zip(ys)
    print(x, i)
  m = Map[String, Int]()
  !m.put(String("a"), 1)
  for e in ?m.items()
    print(e.key, e.value)
  s = Set[Int]()
  !s.add(7)
  for k in ?s.items()
    print(k)
RIG
out=$(mig --apply old 2>err.txt)
expect_rc $? 1 "the loops of 0.6, two zip loops MANUAL: $out $(cat err.txt)"
expect_has "$out" "MANUAL old/main.rig:6: for x, y in (loops)" "a zip loop is MANUAL"
expect_has "$out" "old/main.rig:4: for x, i in -> for i, x in (loops)" "an index loop swapped"
expect_has "$out" "(loop.enumerate)" "a last enumerate dropped"
expect_has "$out" "(loop.items)" "a Map's items() dropped"
expect_eq "$(sed -n 4p old/main.rig)" "  for i, x in xs" "an index loop"
expect_eq "$(sed -n 6p old/main.rig)" "  for x, y in xs.zip(ys)" "a zip loop left"
expect_eq "$(sed -n 8p old/main.rig)" "  for i, x in xs.filter(|v| v > 1)" "an enumerate loop"
expect_eq "$(sed -n 10p old/main.rig)" "  for x, i in xs.filter(" "a zip loop over several lines left"
expect_eq "$(sed -n 15p old/main.rig)" "  for e in m" "a Map's items()"
expect_eq "$(sed -n 19p old/main.rig)" "  for k in s" "a Set's items()"
expect_eq "$("$RIG" run old/main.rig 2>&1)" "0 3
1 1
2 4
3 10
1 20
0 3
1 4
3 10
4 20
a 1
7" "the migrated loops run as the old ones did"

# ---- a `zip` anywhere in a loop's source, in parentheses or not:
# left as it is, MANUAL. A file the ledger has not seen gets no loop
# fix: dropping its `.enumerate()` would read 0.6's order as 0.7's.
mkdir -p zp/a zp/b
( cd zp && git init -q . )
cat >zp/a/main.rig <<'RIG'
sub main()
  xs = [1, 2]
  ys = [10, 20]
  for a, b in (xs.zip(ys))
    print(a, b)
  for x, y in xs.zip(ys)
    print(x, y)
RIG
out=$(mig --apply zp 2>/dev/null)
expect_rc $? 1 "a zip loop is MANUAL"
expect_has "$out" "MANUAL zp/a/main.rig:4: for a, b in (loops): left as it is" "a zip in parentheses"
expect_has "$out" "MANUAL zp/a/main.rig:6: for x, y in (loops)" "a zip loop"
expect_eq "$(sed -n 4p zp/a/main.rig)" "  for a, b in (xs.zip(ys))" "a zip in parentheses left"
cat >zp/b/main.rig <<'RIG'
sub main()
  xs = [5, 6]
  for x, i in xs.enumerate()
    print(i, x)
RIG
out=$(mig --apply zp 2>/dev/null)
expect_has "$out" "UNSEEN zp/b/main.rig:3" "a new file is UNSEEN"
expect_has "$out" "not made: this file's loops were not swapped" "no loop fix in an UNSEEN file"
expect_eq "$(sed -n 3p zp/b/main.rig)" "  for x, i in xs.enumerate()" "an UNSEEN file's enumerate kept"

out=$(mig --once-steps=nope unnamed 2>&1)
expect_rc $? 2 "an unknown step"
expect_has "$out" "no once-step nope" "an unknown step"

# ---- 0.6's `=!` in each binding form is `=`, exact, and the program
# then checks: a module's constant (`X =! 4`, `pub`), a typed local, a
# `new` one, results, and a fixed local used where a value must be
# known at compile time, which a local that never changes is.
mkdir -p bang
cat >bang/main.rig <<'RIG'
X =! 4
pub Y: Int =! 5

fun two() -> (Int, Int)
  return 1, 2

sub show[n: Int]()
  print(n)

sub main()
  x: Int =! 1
  new x =! x + 1
  q, r =! two()
  k =! 3
  a: [k]Int = [k of X]
  show[k * Y]()
  print(x, q, r, a.len)
RIG
fixes --apply bang >out.txt 2>&1 || fail $? "the =! forms: $(cat out.txt)"
expect_eq "$(grep -c '=!' bang/main.rig)" "0" "every =! fixed: $(cat bang/main.rig)"
expect_has "$(cat bang/main.rig)" "pub Y: Int = 5" "a pub constant"
expect_has "$(cat bang/main.rig)" "  new x = x + 1" "a new binding"
expect_has "$(cat bang/main.rig)" "  q, r = two()" "results"
"$RIG" check bang/main.rig >err.txt 2>&1 || fail $? "the fixed =! forms check: $(cat err.txt)"

# ---- `for b in s` over text is the index loop it was, exact: nested
# loops each get an index of their own, a loop that binds no element
# keeps `_`, and the program prints what it did.
mkdir -p textloops
cat >textloops/main.rig <<'RIG'
fun sum(s: ?String) -> Int
  h = 0
  for b in s
    for c in s
      for _ in s
        h += Int(b) * Int(c)
  h

sub main()
  print(sum("ab"))
RIG
fixes --apply textloops >out.txt 2>&1 || fail $? "the text loops: $(cat out.txt)"
expect_has "$(cat textloops/main.rig)" "  for i in 0..s.len
    b = s[i]
    for j in 0..s.len
      c = s[j]
      for _ in 0..s.len" "nested text loops: $(cat textloops/main.rig)"
expect_eq "$("$RIG" run textloops/main.rig 2>&1)" "76050" "the fixed text loops run"

[[ "$(cat "$ROOT/migrate-0.7.ledger" 2>/dev/null)" == "$ledger_before" ]] || fail $? "a fixture changed Rig's own ledger"
exit 0
