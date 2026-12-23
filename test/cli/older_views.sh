# A name may view a younger one that has nothing to drop (CORE §3): its
# drop then reads the younger name's storage, so emit declares both in one
# Zig block, and a self-checking compiler holds it to that
# (`Emitter.checkOlderViews`). With RIG_SELF_CHECK_NEST=1, which declares
# the younger name in a block of its own, it stops the build; so it does in
# a list, in an object with a `drop` body, and in a loop's body.
source "$ROOT/test/cli/_lib.sh"

cat >list.rig <<'RIG'
obj P
  n: Int

obj H
  v: ?P

  drop(!@)
    print("reads", @v.n)

sub main()
  h: List[H] = List()
  x = P(n: 7)
  y = P(n: 8)
  !h.push(H(v: ?x))
  !h.push(H(v: ?y))
RIG
cat >obj.rig <<'RIG'
obj H
  v: ?Int

  drop(!@)
    print("reads", @v)

sub main()
  a = 1
  h = H(v: ?a)
  x = 7
  h = H(v: ?x)
RIG
cat >loop.rig <<'RIG'
obj H
  v: ?Int

  drop(!@)
    print("reads", @v)

sub main()
  a = 1
  for i in 0..2
    h = H(v: ?a)
    x = i + 7
    h = H(v: ?x)
RIG

for p in list obj loop; do
    rig emit "$p.rig" >"$p.zig" 2>"$p.err" || fail $? "$p: $(cat "$p.err")"
    RIG_SANITIZE=1 rig emit "$p.rig" >"$p.zig" 2>"$p.err" || fail $? "$p, sanitized: $(cat "$p.err")"
    RIG_SELF_CHECK_NEST=1 rig emit "$p.rig" >"$p.nest" 2>"$p.err"
    expect_rc $? 1 "$p, the younger name in a block of its own"
    expect_has "$(cat "$p.err")" "internal error: cannot emit \`h\`, which views the younger" "$p, the check's own message"
done
