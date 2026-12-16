# test/views/views.py's known.txt round trip: `--apply` keeps every
# header line as written (one that holds `  # ` too), tags the lines it
# adds with `--reason`, keeps a tag while its line stays, and refuses a
# reason on a finding that is not a check's class 2, 4, or 9.
source "$ROOT/test/cli/_lib.sh"

mkdir -p views
cp "$ROOT/test/views/views.py" views/
cat >views/known.txt <<'TXT'
# A header. A line may end in `  # REASON`, which is kept.
#
2 a:--
3 b:--  # old
TXT
cp views/known.txt known.before
v() { python3 views/views.py "$@"; }

: >empty.txt
out=$(v --apply empty.txt 2>&1) || fail "an empty --apply: $out"
cmp -s known.before views/known.txt || fail "an empty --apply changed known.txt: $(diff known.before views/known.txt)"

printf '+ 2 c:--\n+ 4 d:--\n' >add.txt
out=$(v --apply add.txt --reason projection 2>&1) || fail "--apply --reason: $out"
expect_eq "$(sed -n 1p views/known.txt)" "# A header. A line may end in \`  # REASON\`, which is kept." "the header line"
expect_eq "$(grep '^2 c' views/known.txt)" "2 c:--  # projection" "a tagged line"
expect_eq "$(grep '^4 d' views/known.txt)" "4 d:--  # projection" "a tagged class 4 line"
expect_eq "$(grep '^3 b' views/known.txt)" "3 b:--  # old" "a kept tag"
expect_eq "$(grep '^2 a' views/known.txt)" "2 a:--" "an untagged line"

cp views/known.txt known.mid
printf '+ 3 e:--\n' >odd.txt
out=$(v --apply odd.txt --reason projection 2>&1)
expect_rc $? 1 "--reason on class 3"
expect_has "$out" "--reason tags classes 2, 4, and 9 only" "why it refuses"
cmp -s known.mid views/known.txt || fail "a refused --apply changed known.txt"
exit 0
