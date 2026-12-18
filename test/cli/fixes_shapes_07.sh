# The edits of 0.7's deferred renames where the code around would read
# them otherwise (`rig check --fixes=json`): `batch(on)` is
# `set_no_delay(not on)` with `on` in parentheses unless it binds as
# tightly as a call, and `not a`'s `not` dropped; a BigInt's `clone()`
# that is only read, by a method or a conversion, is dropped, and one
# kept is `+a`; only a `port()` call's `U16` is widened
# where an `Int` is expected; and `rune_size`, which gave `none` where
# `rune_at(s, i).len` gives 1 or 0, is a suggestion.
source "$ROOT/test/cli/_lib.sh"

# json FILE EXPR: EXPR, in Python, of the JSON document in FILE (`d`).
json() { python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"; }

cat >old.rig <<'RIG'
use std.bigint
use std.net
use std.utf8

fun width(n: Int) -> Int
  n

sub go(s: !net.Stream, a: Bool, b: Bool, l: ?net.Listener)
  !s.batch(a or b)
  !s.batch(a and b)
  !s.batch(not a)
  !s.batch(a)
  !s.batch((a or b))
  x = bigint.BigInt(3)
  y = x.clone().sign()
  z = x.clone()
  w: U16 = 5
  print(width(w), width(l.port()), y, z)
  n: Int? = utf8.rune_size("a", 0)
  print(n)
  print(String(x.clone().pow(3)), Float(x.clone()), String(x.clone()))
RIG
"$RIG" check --fixes=json old.rig >out.json 2>/dev/null
expect_eq "$(json out.json '[(f["rule"], f["kind"], f["line"], [e["text"] for e in f["edits"]]) for f in d["fixes"]]')" \
    "[('net.Stream.batch', 'exact', 9, ['set_no_delay(not (a or b))']), ('net.Stream.batch', 'exact', 10, ['set_no_delay(not (a and b))']), ('net.Stream.batch', 'exact', 11, ['set_no_delay(a)']), ('net.Stream.batch', 'exact', 12, ['set_no_delay(not a)']), ('net.Stream.batch', 'exact', 13, ['set_no_delay(not (a or b))']), ('bigint.BigInt.clone', 'exact', 15, ['x']), ('bigint.BigInt.clone', 'exact', 16, ['+x']), ('net.Listener.port', 'exact', 18, ['Int(l.port())']), ('utf8.rune_size', 'suggestion', 19, []), ('bigint.BigInt.clone', 'exact', 21, ['x']), ('bigint.BigInt.clone', 'exact', 21, ['x']), ('bigint.BigInt.clone', 'exact', 21, ['x'])]" \
    "each fix's edit"
expect_eq "$(json out.json '[e["message"] for e in d["errors"]]')" "['type mismatch: expected \`Int\`, got \`U16\`']" "a U16 no port() gave has no fix"

# The script's fixes of a BigInt's clones leave a program that checks,
# and a second pass has nothing to do.
# Its own repository: the script's dry run copies the repository a
# file is in, past any `.zig-cache` it holds, and the test runs in one.
mkdir -p clones
( cd clones && git init -q . )
cat >clones/main.rig <<'RIG'
use std.bigint

sub main()
  a = bigint.BigInt(3)
  y = a.clone()
  print(String(a.clone().pow(3)), Float(y.clone()), a.clone().sign(), String(y.clone()))
  z = a.clone()
  print(z, y)
RIG
python3 "$ROOT/tools/migrate-0.7.py" --rig "$RIG" --once-steps=off --apply clones >/dev/null 2>&1
"$RIG" check clones/main.rig >check.txt 2>&1 || fail $? "the migrated clones check: $(cat check.txt)"
expect_eq "$(sed -n 5,7p clones/main.rig)" "  y = +a
  print(String(a.pow(3)), Float(y), a.sign(), String(y))
  z = +a" "each clone migrated"
out=$(python3 "$ROOT/tools/migrate-0.7.py" --rig "$RIG" --once-steps=off clones 2>&1)
expect_eq "$out" "migrate-0.7: 0 files would change" "a second pass makes no edit"
