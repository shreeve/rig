# test/views/views.py's known.txt round trip: `--apply` keeps every
# header line as written (one that holds `  # ` too), tags the lines it
# adds with `--reason`, and keeps a tag while its line stays. Every line
# needs a reason the header names (the reviewed list): `--apply` refuses
# to add a line with no `--reason` or with one the header does not name,
# and a known.txt with a line of no such reason is refused.
source "$ROOT/test/cli/_lib.sh"

mkdir -p views
cp "$ROOT/test/views/views.py" views/
cat >views/known.txt <<'TXT'
# A header. A line may end in `  # REASON`, which is kept.
#   old         a reason the header names
#   projection  another
#
2 a:--  # old
3 b:--  # old
TXT
cp views/known.txt known.before
v() { python3 views/views.py "$@"; }

: >empty.txt
out=$(v --apply empty.txt 2>&1) || fail $? "an empty --apply: $out"
cmp -s known.before views/known.txt || fail $? "an empty --apply changed known.txt: $(diff known.before views/known.txt)"

printf '+ 2 c:--\n+ 4 d:--\n' >add.txt
out=$(v --apply add.txt --reason projection 2>&1) || fail $? "--apply --reason: $out"
expect_eq "$(sed -n 1p views/known.txt)" "# A header. A line may end in \`  # REASON\`, which is kept." "the header line"
expect_eq "$(grep '^2 c' views/known.txt)" "2 c:--  # projection" "a tagged line"
expect_eq "$(grep '^4 d' views/known.txt)" "4 d:--  # projection" "a tagged class 4 line"
expect_eq "$(grep '^3 b' views/known.txt)" "3 b:--  # old" "a kept tag"
expect_eq "$(grep '^2 a' views/known.txt)" "2 a:--  # old" "a tag on another line kept"

cp views/known.txt known.mid
printf '+ 3 e:--\n' >odd.txt
out=$(v --apply odd.txt --reason unlisted 2>&1)
expect_rc $? 1 "a --reason the header does not name"
expect_has "$out" "lines added need --reason REASON, one of known.txt's head" "why it refuses"
cmp -s known.mid views/known.txt || fail $? "a refused --apply changed known.txt"
out=$(v --apply odd.txt 2>&1)
expect_rc $? 1 "a line added with no --reason"
cmp -s known.mid views/known.txt || fail $? "a refused --apply changed known.txt"

printf '5 f:--\n' >>views/known.txt
out=$(v --apply empty.txt 2>&1)
expect_rc $? 1 "a line with no reason"
expect_has "$out" "1 line(s) with no reason its head names" "why it refuses"
exit 0
