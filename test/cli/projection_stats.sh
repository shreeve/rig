#!/usr/bin/env bash
# `RIG_PROJECTION_STATS=1` names each written `?` the projection makes
# redundant, and no other: each it names, removed, leaves a program that
# emits the same Zig; one the projection leaves as written (a closure's
# capture, a slice that is a path's object) is not named.
source "$ROOT/test/cli/_lib.sh"

cat > case.rig <<'RIG'
obj R
  name: String
  items: List[Int]
  text: String

  fun shown(?@) -> Int
    k = ?@name
    f = |?@items| @items.len
    n = Int((?@text[..])[0])
    k.len + f() + n

sub show(r: ?R)
  print(?r.name)
  for i in ?r.items
    print(i)

sub main()
  r = R(name: String("ab"), items: List(), text: String("c"))
  show(?r)
  print(r.shown())
RIG

out=$(RIG_PROJECTION=1 RIG_PROJECTION_STATS=1 RIG_OUT_DIR="$PWD/out/s" "$RIG" check case.rig 2>&1) || fail $? "check: $out"
marks=$(grep -o 'redundant ? [0-9]*:[0-9]*:[0-9]*' <<<"$out" | sed 's/redundant ? [0-9]*://' | sort -u -t: -k1,1n -k2,2n)
expect_eq "$(tr '\n' ' ' <<<"$marks")" "7:9 13:9 " "the marks named"

RIG_PROJECTION=1 RIG_OUT_DIR="$PWD/out/w" "$RIG" emit case.rig > written.zig 2> written.err || fail $? "emit: $(cat written.err)"
cp case.rig bare.rig
for m in $marks; do
    line=${m%%:*} col=${m##*:}
    awk -v l="$line" -v c="$col" 'NR == l { $0 = substr($0, 1, c - 1) substr($0, c + 1) } { print }' bare.rig > next.rig && mv next.rig bare.rig
done
sed 's/case\.rig/bare.rig/g' written.zig > written2.zig
RIG_PROJECTION=1 RIG_OUT_DIR="$PWD/out/b" "$RIG" emit bare.rig > bare.zig 2> bare.err || fail $? "the marks removed do not check: $(cat bare.err)"
cmp -s written2.zig bare.zig || fail $? "the marks removed change the Zig: $(diff written2.zig bare.zig | head -20)"
