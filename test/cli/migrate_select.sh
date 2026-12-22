# tools/migrate-select.py rewrites a select of closure arms as one of
# named arms, a select the compiler rejects as one it takes. It never changes
# what a program does: a closure that copies a capture in (`|+k, v|`)
# that another arm names may see that arm change it after the copy, so
# that select is reported (MANUAL) and left as it is.
source "$ROOT/test/cli/_lib.sh"

cat >ok.rig <<'EOF'
use std.task

fun twice(v: Int?) -> Int
  2 * (v ?? 0)

sub main()!
  a = *Chan[Int](1)
  b = *Chan[Int](1)
  !a.send(5)!
  !b.send(0)!
  k = 100
  x = task.select(
    (!a).on_recv(|+k, v| k + (v ?? 0)),
    (!b).on_send(1, || -1),
  )!
  !a.send(4)!
  y = task.select((!a).on_recv(twice), (!b).on_send(2, || -2))!
  print(x, y, (!b).recv()! ?? 0)
EOF
cat >copy.rig <<'EOF'
use std.task

fun bump(n: !Int) -> Int
  n += 1
  n

sub main()!
  a = *Chan[Int](1)
  b = *Chan[Int](1)
  !a.send(5)!
  !b.send(0)!
  k = 10
  x = task.select((!a).on_recv(|+k, v| k), (!b).on_send(<bump(!k), || -1))!
  print(x, k)
EOF
# `twice`'s call names what the arm took, by a name that nothing in scope
# has: a local `v`, a parameter, or a declaration of the file.
cat >taken.rig <<'EOF'
use std.task

fun twice(x: Int?) -> Int
  2 * (x ?? 0)

fun v3(x: Int?) -> Int
  3 * (x ?? 0)

fun local(a: !*Chan[Int]) -> Int!
  v = 10
  v2 = 1
  x = task.select((!a).on_recv(twice))!
  x + v + v2

fun param(a: !*Chan[Int], v: Int) -> Int!
  x = task.select((!a).on_recv(?twice))!
  x + v

fun free(a: !*Chan[Int]) -> Int!
  # The word v in a comment, and "v" in a string, take no name.
  print("v")
  x = task.select((!a).on_recv(|v| v ?? 0))!
  !a.send(4)!
  y = task.select((!a).on_recv(v3))!
  x + y

sub main()!
  a = *Chan[Int](1)
  !a.send(1)!
  p = local(!a)!
  !a.send(2)!
  q = param(!a, 100)!
  !a.send(3)!
  print(p, q, free(!a)!)
EOF
python3 "$ROOT/tools/migrate-select.py" taken.rig >out.txt 2>&1 || fail $? "migrate taken.rig: $(cat out.txt)"
expect_has "$(cat out.txt)" "taken.rig: 4" "every select of taken.rig rewritten"
expect_eq "$(grep -o '\.a([a-z0-9]*) => .*' taken.rig | tr '\n' ';')" ".a(v4) => twice(v4);.a(v2) => twice(v2);.a(v) => v ?? 0;.a(v) => v3(v);" "the names picked"
got=$("$RIG" run taken.rig 2>&1) || fail $? "taken.rig after: $got"
expect_eq "$got" "v
13 104 15" "taken.rig prints what its functions gave"

# A test case's expected text, between '''s, is a string whole: an
# apostrophe in it opens none, so the local `v` after it is seen.
cat >block.rig.test <<'EOF'
test "an apostrophe", '''
  it's 3
'''
  a = *Chan[Int](1)
  !a.send(2)!
  v = 1
  x = task.select((!a).on_recv(twice))!
  print("it's", x + v)
EOF
python3 "$ROOT/tools/migrate-select.py" block.rig.test >out.txt 2>&1 || fail $? "migrate block.rig.test: $(cat out.txt)"
expect_has "$(cat block.rig.test)" ".a(v2) => twice(v2)" "a name that is not the case's \`v\`"

before_ok=$("$RIG" check ok.rig 2>&1) && fail 1 "ok.rig: a select of closure arms was accepted"
expect_has "$before_ok" "tools/migrate-select.py rewrites the old form" "the error names the script"
cp copy.rig copy.orig
python3 "$ROOT/tools/migrate-select.py" ok.rig copy.rig >out.txt 2>&1 || fail $? "migrate: $(cat out.txt)"
expect_has "$(cat out.txt)" "ok.rig: 2" "both selects of ok.rig rewritten"
expect_has "$(cat out.txt)" "MANUAL copy.rig:13: a closure that copies \`k\` in, which another arm names" "a copy another arm changes"
cmp -s copy.rig copy.orig || fail $? "copy.rig changed: $(diff copy.orig copy.rig)"
grep -q 'match task.select(' ok.rig || fail $? "no named select: $(cat ok.rig)"
after_ok=$("$RIG" run ok.rig 2>&1) || fail $? "ok.rig after: $after_ok"
expect_eq "$after_ok" "105 8 0" "ok.rig prints what its closure arms gave"
