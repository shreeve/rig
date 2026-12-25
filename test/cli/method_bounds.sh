# The note that offers to bound a method alone, declared outside its
# type's body, stands only where that would be accepted: not for a method
# an API on the type's header calls, one it builds on included, not for a
# loop's `next`, and not for a field.
source "$ROOT/test/cli/_lib.sh"

cat >offered.rig <<'RIG'
obj Bag[T]
  v: T

  fun out(?@) -> T
    @v

sub main()
  print(Bag(v: 1).out())
RIG
out=$("$RIG" check offered.rig 2>&1); expect_rc $? 1 "a method of the body"
expect_has "$out" "or bound this method alone, declared outside the type's body: \`fun Bag[T: Copy].out\`" "a method of the body"

cat >not.rig <<'RIG'
api Sized
  fun size(?@) -> Int

api Big: Sized
  fun big(?@) -> Bool

obj Bag[T]: Big
  v: T

  fun size(?@) -> Int
    print(@v)
    1

  fun big(?@) -> Bool
    @size() > 1

obj Sig[T]
  v: *Signal[T]

sub main()
  pass
RIG
# A copy is reported once the types are clean, so in a file of its own.
cat >next.rig <<'RIG'
obj Turn[T]
  v: T

  fun next(!@) -> T?
    @v

sub main()
  pass
RIG
out=$("$RIG" check not.rig 2>&1; "$RIG" check next.rig 2>&1)
for t in Bag Sig Turn; do expect_has "$out" "error: \`obj $t[T]\`" "$t is reported"; done
[[ $out != *"this method alone"* ]] || fail "the note is offered where a bound could not stand: $out"
