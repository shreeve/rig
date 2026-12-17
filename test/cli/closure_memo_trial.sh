# A trial take (`ExprCheck.noteTakeable`) whose report is dropped turns
# the closure memo off for the rest of the module only when the report
# filled a reported-once set (docs/internals/INTERNALS.md, "Closures
# checked quietly"). An optional owned field passed as an argument, the
# shape of examples/tree.rig's `find(@root, key)`, is such a trial that
# fills none, so closures nested 24 deep after it check in well under a
# second, not the minute they take with the memo off.
# timeout: 60
source "$ROOT/test/cli/_lib.sh"

cat >main.rig <<'RIG'
obj Node
  key: Int
  left: ^Node?

obj Tree
  root: ^Node?

  fun has(?@, key: Int) -> Bool
    find(@root, key)

fun find(n: ?^Node?, key: Int) -> Bool
  n != none

fun ap[T](f: ?fun(Int) -> T, x: Int) -> T
  f(x)

sub main()
  t = Tree(root: none)
  print(t.has(1))
  s = String("a")
  n = s.len
  print(ap(|b24| ap(|b23| ap(|b22| ap(|b21| ap(|b20| ap(|b19| ap(|b18| ap(|b17| ap(|b16| ap(|b15| ap(|b14| ap(|b13| ap(|b12| ap(|b11| ap(|b10| ap(|b9| ap(|b8| ap(|b7| ap(|b6| ap(|b5| ap(|b4| ap(|b3| ap(|b2| ap(|b1| b1 + 1, b2), b3), b4), b5), b6), b7), b8), b9), b10), b11), b12), b13), b14), b15), b16), b17), b18), b19), b20), b21), b22), b23), b24), n))
RIG
out=$("$TIMEOUT_CMD" -s KILL 10 "$RIG" check main.rig 2>&1)
expect_rc $? 0 "rig check of closures nested 24 deep after a trial take, within 10 s: $out"
