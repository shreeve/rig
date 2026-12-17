# A loop over a read view binds a plain-data element in place when the
# body views it (SPEC "Names a header binds"). A `?` through a field that
# holds a view, `?v.hv` of `hv: ?String` or `hv: (?String)?`, forwards
# that view, as bare `v.hv` does, so the two twins emit the same Zig.
# builds: shared
source "$ROOT/test/cli/_lib.sh"

twin() { # <field type> <use>
    printf 'obj H\n  hv: %s\n\nsub main()\n  t = String("hello")\n  hs = List[H]()\n  !hs.push(H(hv: ?t))\n  k: %s = none\n  for v0 in ?hs\n    k = %s\n  print(k ?? "none")\n' "$1" "$2" "$3"
}
for ty in '?String' '(?String)?'; do
    twin "$ty" "($ty)?" 'v0.hv' >bare.rig
    twin "$ty" "($ty)?" '?v0.hv' >marked.rig
    b=$("$RIG" emit bare.rig 2>&1); expect_rc $? 0 "$ty: emit bare"
    m=$("$RIG" emit marked.rig 2>&1); expect_rc $? 0 "$ty: emit marked"
    expect_eq "$m" "$b" "$ty: \`?v0.hv\` emits what \`v0.hv\` does"
    out=$(rig run marked.rig 2>&1); expect_rc $? 0 "$ty: run marked"
    expect_eq "$out" "hello" "$ty: run marked"
done
