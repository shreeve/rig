# tools/drop-redundant-views: it removes each written `?` that the
# projection makes redundant, and only where the Zig stays the same, and a
# program that checked with the rule off (RIG_SELF_CHECK_PROJECTION=0, which
# only a self-check build, as the suite's rig, has) still does; a file whose removal breaks either is put back whole and named
# with why; test/, a `*_test.rig` file, and a `test` block are never
# edited; a Markdown file's ```rig blocks are, a `reject` block never; a
# dry run changes nothing.
source "$ROOT/test/cli/_lib.sh"

tool() { python3 "$ROOT/tools/drop-redundant-views" "$@"; }

mkdir -p tree/test
cat >tree/lib.rig <<'RIG'
pub obj R
  pub name: String
  pub n: Int

pub sub nm(r: ?R)
  print(?r.name)

pub sub first(rs: ?List[R])
  print(?rs[0].name)
RIG
cat >tree/bad.rig <<'RIG'
use lib

pub sub tag(r: ?lib.R)
  print(?r.name)
RIG
cat >tree/main.rig <<'RIG'
use bad
use lib

fun ln(r: ?lib.R) -> Int
  print(?r.name, r.n, ?r.name)
  r.name.len

sub main()
  r = lib.R(name: String("a!"), n: 1)
  rs = List[lib.R]()
  !rs.push(lib.R(name: String("b"), n: 2))
  lib.nm(?r)
  print(ln(?r))
  lib.first(?rs)
  bad.tag(?r)
RIG
cat >tree/test/twin.rig <<'RIG'
obj R
  name: String

fun nm(r: ?R) -> ?String
  ?r.name

sub main()
  print(nm(?R(name: String("t"))))
RIG
cat >doc.md <<'MD'
# A doc

```rig
obj R
  name: String

sub nm(r: ?R)
  print(?r.name)

sub main()
  nm(?R(name: String("d")))
```

```output
d
```

```rig reject
obj R
  name: String

fun keep(r: ?R) -> String
  ?r.name
```

```error
expected `String`
```
MD
cp -R tree tree.before
cp doc.md doc.before

# A stand-in for a removal that changes the Zig: while bad.rig has lost
# its `?`, the program's package differs.
cat >rig-wrap <<SH
#!/bin/sh
"$RIG" "\$@"; rc=\$?
if [ -f bad.rig ] && ! grep -q '?r.name' bad.rig && [ -f "\$RIG_OUT_DIR/__rig_main.zig" ]; then
  echo '// changed' >> "\$RIG_OUT_DIR/__rig_main.zig"
fi
exit \$rc
SH
chmod +x rig-wrap

# ---- a dry run counts and changes nothing.
out=$(tool --rig "$PWD/rig-wrap" tree doc.md 2>err.txt)
expect_rc $? 1 "a dry run with a file put back: $(cat err.txt)"
expect_has "$out" "tree      " "the tree's row: $out"
expect_eq "$(grep '^tree ' <<<"$out" | tr -s ' ')" "tree 5 4 1" "found, removed, reverted in tree"
expect_eq "$(grep '^doc.md ' <<<"$out" | tr -s ' ')" "doc.md 1 1 0" "found, removed, reverted in the doc"
expect_has "$out" "REVERTED tree/bad.rig (1 marks): " "the file put back"
expect_has "$out" "Zig of main.rig: __rig_main.zig" "why it was put back"
expect_has "$out" "REFUSED doc.md:" "the reject block's mark"
expect_has "$out" "SKIPPED: 1 test files (under test/, or named *_test.rig)" "test/ is skipped"
expect_has "$out" "(dry run: nothing written" "a dry run says so"
diff -r tree.before tree >/dev/null || fail $? "a dry run changed the tree: $(diff -r tree.before tree)"
cmp -s doc.before doc.md || fail $? "a dry run changed the doc"

# ---- --write applies the removals that keep the Zig, and only those.
out=$(tool --write --rig "$PWD/rig-wrap" tree doc.md 2>err.txt)
expect_rc $? 1 "--write: $(cat err.txt)"
expect_eq "$(sed -n 6p tree/lib.rig)" "  print(r.name)" "lib.rig's field"
expect_eq "$(sed -n 9p tree/lib.rig)" "  print(rs[0].name)" "lib.rig's element"
expect_eq "$(sed -n 5p tree/main.rig)" "  print(r.name, r.n, r.name)" "two marks on one line"
expect_eq "$(sed -n 12p tree/main.rig)" "  lib.nm(?r)" "an owner's \`?\` stays"
cmp -s tree.before/bad.rig tree/bad.rig || fail $? "bad.rig was written"
cmp -s tree.before/test/twin.rig tree/test/twin.rig || fail $? "a test was written"
expect_eq "$(sed -n 8p doc.md)" "  print(r.name)" "the doc's block"
expect_eq "$(sed -n 23p doc.md)" "  ?r.name" "the reject block is left"
out=$("$RIG" check tree/main.rig 2>&1) || fail $? "the written tree does not check: $out"

# ---- a second run finds nothing left but what it put back.
out=$(tool --rig "$PWD/rig-wrap" tree 2>err.txt)
expect_eq "$(grep '^tree ' <<<"$out" | tr -s ' ')" "tree 1 0 1" "a second run"

# ---- docs/history and docs/releases are left alone however the PATH
# names them: here `docs`, and each of them by itself.
mkdir -p docs/history docs/releases docs/learn
for d in history releases learn; do
  cat >docs/$d/r.rig <<'RIG'
obj R
  name: String

sub nm(r: ?R)
  print(?r.name)

sub main()
  nm(?R(name: String("h")))
RIG
done
cp -R docs docs.before
out=$(tool --write --rig "$RIG" docs 2>err.txt)
expect_rc $? 0 "--write docs: $(cat err.txt)"
expect_eq "$(grep '^docs/learn ' <<<"$out" | tr -s ' ')" "docs/learn 1 1 0" "docs/learn is edited"
grep -q history <<<"$out" && fail "docs/history is read: $out"
grep -q releases <<<"$out" && fail "docs/releases is read: $out"
cmp -s docs.before/history/r.rig docs/history/r.rig || fail $? "docs/history was written"
cmp -s docs.before/releases/r.rig docs/releases/r.rig || fail $? "docs/releases was written"
expect_eq "$(sed -n 5p docs/learn/r.rig)" "  print(r.name)" "docs/learn's mark"
out=$(tool --write --rig "$RIG" docs/history docs/releases/r.rig 2>err.txt)
grep -q "^docs" <<<"$out" && fail "naming docs/history or a file of docs/releases reads it: $out"
cmp -s docs.before/history/r.rig docs/history/r.rig || fail $? "docs/history, named, was written"
# ---- an edit must leave a program that checks with the rule off
# (RIG_SELF_CHECK_PROJECTION=0) checking so: a kept `?r.name` the rule makes
# redundant is needed with it off, so its file is put back. A program
# that already needs the rule is not held to it: `p2.rig`'s use mark goes.
mkdir -p off
cat >off/main.rig <<'RIG'
obj R
  name: String

fun nm(r: ?R) -> ?String
  ?r.name

sub main()
  print(nm(?R(name: String("o"))))
RIG
cat >off/p2.rig <<'RIG'
obj R
  name: String

fun nm(r: ?R) -> ?String
  r.name

sub show(r: ?R)
  print(?r.name)

sub main()
  r = R(name: String("p"))
  print(nm(?r))
  show(?r)
RIG
cp -R off off.before
out=$(tool --write --rig "$RIG" off 2>err.txt)
expect_rc $? 1 "--write off: $(cat err.txt)"
expect_has "$out" "REVERTED off/main.rig (1 marks): the program no longer checks with RIG_SELF_CHECK_PROJECTION=0: " "why main.rig is put back"
cmp -s off.before/main.rig off/main.rig || fail $? "off/main.rig was written"
expect_eq "$(sed -n 8p off/p2.rig)" "  print(r.name)" "a program that needs the rule"

# ---- a `*_test.rig` file and a `test` block are tests, wherever they are.
mkdir -p tb
cat >tb/lib.rig <<'RIG'
pub obj R
  pub name: String

pub sub show(r: ?R)
  print(?r.name)

test "show"
  r = R(name: String("t"))
  v = ?r
  print(?v.name)
RIG
cat >tb/main.rig <<'RIG'
use lib

sub main()
  r = lib.R(name: String("m"))
  lib.show(?r)
RIG
cat >tb/lib_test.rig <<'RIG'
use lib

sub main()
  r = lib.R(name: String("x"))
  v = ?r
  print(?v.name)
RIG
cp -R tb tb.before
out=$(tool --write --rig "$RIG" tb 2>err.txt)
expect_eq "$(sed -n 5p tb/lib.rig)" "  print(r.name)" "a module's mark"
expect_eq "$(sed -n 10p tb/lib.rig)" "  print(?v.name)" "a \`test\` block's mark stays"
cmp -s tb.before/lib_test.rig tb/lib_test.rig || fail $? "a *_test.rig file was written"
expect_has "$out" "SKIPPED: 1 test files (under test/, or named *_test.rig)" "the *_test.rig file is skipped"
exit 0
