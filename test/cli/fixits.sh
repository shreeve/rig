# The fix-it table (src/fixits.zig), its tests, and its record agree:
# each rule `rig check --fixes=rules` lists has exactly one `fix` case in
# test/rig/fixits*.rig.test, named by its id, and no case names a rule
# the table lacks; and test/cli/fixits.ids, the ids ever shipped, lists
# every rule, and every id it lists is still a rule, so none is dropped
# or reused.
source "$ROOT/test/cli/_lib.sh"

"$RIG" check --fixes=rules >rules.txt || fail $? "rig check --fixes=rules: $(cat rules.txt)"
cut -f1 rules.txt | sort >rules
[[ -s rules ]] || fail $? "rig check --fixes=rules lists no rule"
[[ -z $(cut -f2 rules.txt | grep -vxE 'exact|suggestion') ]] || fail $? "a rule of no kind: $(cut -f2 rules.txt | grep -vxE 'exact|suggestion' | head -1)"

sed -nE 's/^fix "((\\.|[^"\\])*)".*/\1/p' "$ROOT"/test/rig/fixits*.rig.test | sort >cases
dups=$(uniq -d cases)
[[ -z $dups ]] || fail $? "rules with more than one fix case: $dups"
missing=$(comm -23 rules cases)
[[ -z $missing ]] || fail $? "rules with no fix case in test/rig/fixits*.rig.test: $missing"
extra=$(comm -13 rules cases)
[[ -z $extra ]] || fail $? "fix cases of no rule: $extra"

grep -v '^#' "$ROOT/test/cli/fixits.ids" | grep -v '^$' | sort >ids
dups=$(uniq -d ids)
[[ -z $dups ]] || fail $? "ids listed twice in test/cli/fixits.ids: $dups"
gone=$(comm -13 rules ids)
[[ -z $gone ]] || fail $? "ids shipped that are no longer rules (an id is never dropped): $gone"
new=$(comm -23 rules ids)
[[ -z $new ]] || fail $? "rules test/cli/fixits.ids does not list (append them): $new"

# Append-only against what shipped: every id main's copy lists is still
# listed (skipped outside a git checkout, or before main has the file).
if shipped=$(git -C "$ROOT" show origin/main:test/cli/fixits.ids 2>/dev/null); then
    grep -v '^#' <<<"$shipped" | grep -v '^$' | sort >shipped
    dropped=$(comm -23 shipped ids)
    [[ -z $dropped ]] || fail $? "ids origin/main's test/cli/fixits.ids lists that this one drops (an id is never dropped): $dropped"
fi

out=$("$RIG" check --fixes=rules x.rig 2>&1)
expect_rc $? 2 "rig check --fixes=rules with a file"
