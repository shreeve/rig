#!/bin/bash
# `rig-oracle --coverage`: a set that decides fewer functions than its
# floor fails the run and says what it is undecided for, one that decides
# more says to raise the floor, and one with no floor fails: a reference
# checker that stops deciding finds no difference, and so would pass. A set
# may have a ceiling of undecided functions instead, and the number seen,
# and one for each reason.
# Then what once made it stop, on Trig: a type that leads to more than 256
# others is decided, by all of them.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >p.rig <<'RIG'
sub good()
  v: List[Int] = List()
  !v.push(1)
  print(v.len)

sub main()
  good()
RIG
printf 'even 2\nhigh 3\nlow 1\n' >floors
out=$("$ORACLE" --coverage floors --set even p.rig 2>&1); rc=$?
expect_rc $rc 0 "a set at its floor"
[[ $out != *" coverage:"* ]] || fail 1 "a set at its floor: $out"
out=$("$ORACLE" --coverage floors --set high p.rig 2>&1); rc=$?
expect_rc $rc 1 "a set below its floor"
expect_has "$out" "FAIL coverage: 2 decided functions, below the floor of 3 for \`high\`" "a set below its floor"
out=$("$ORACLE" --coverage floors --set low p.rig 2>&1); rc=$?
expect_rc $rc 0 "a set above its floor"
expect_has "$out" "RAISE coverage: 2 decided functions, above the floor of 1 for \`low\`" "a set above its floor"
out=$("$ORACLE" --coverage floors --set none p.rig 2>&1); rc=$?
expect_rc $rc 1 "a set with no floor"
expect_has "$out" "FAIL coverage: no floor for \`none\`" "a set with no floor"

# A ceiling of undecided functions. The oracle does not follow a statement
# after a jump, so `unsure` is one.
cat >u.rig <<'RIG'
sub unsure()
  print(1)
  return
  print(2)

sub main()
  unsure()
RIG
printf 'even unknown 1 of 2\nhigh unknown 0 of 2\nlow unknown 2 of 2\nfew unknown 1 of 3\n' >ceilings
out=$("$ORACLE" --coverage ceilings --set even u.rig 2>&1); rc=$?
expect_rc $rc 0 "a set at its ceiling"
[[ $out != *" coverage:"* ]] || fail 1 "a set at its ceiling: $out"
out=$("$ORACLE" --coverage ceilings --set high u.rig 2>&1); rc=$?
expect_rc $rc 1 "a set above its ceiling"
expect_has "$out" "FAIL coverage: 1 undecided functions, above the ceiling of 0 for \`high\`" "a set above its ceiling"
out=$("$ORACLE" --coverage ceilings --set low u.rig 2>&1); rc=$?
expect_rc $rc 0 "a set below its ceiling"
expect_has "$out" "LOWER coverage: 1 undecided functions, below the ceiling of 2 for \`low\`" "a set below its ceiling"
out=$("$ORACLE" --coverage ceilings --set few u.rig 2>&1); rc=$?
expect_rc $rc 1 "a set that sees too few functions"
expect_has "$out" "FAIL coverage: 2 functions seen, under 90% of the 3 recorded for \`few\`" "a set that sees too few functions"

# Reasons with ceilings of their own: one more function undecided for one
# fails, though the set as a whole is under its ceiling, and so does a
# reason with no line.
why=$("$ORACLE" --stats u.rig 2>&1 | sed -n 's/^ *1  //p' | head -n 1)
[[ -n $why ]] || fail 1 "no reason printed for the undecided function"
printf 'at unknown 2 of 2\nat unknown 1 for %s\nover unknown 2 of 2\nover unknown 0 for %s\nother unknown 2 of 2\nother unknown 2 for another reason\n' "$why" "$why" >ceilings
out=$("$ORACLE" --coverage ceilings --set at u.rig 2>&1); rc=$?
expect_rc $rc 0 "a reason at its ceiling"
for set in over other; do
    out=$("$ORACLE" --coverage ceilings --set $set u.rig 2>&1); rc=$?
    expect_rc $rc 1 "a reason above its ceiling, or with none ($set)"
    expect_has "$out" "FAIL coverage: 1 functions of \`$set\` undecided for \`$why\`, above the 0 recorded" "the reason named ($set)"
done

# 300 types, each a field of the one before. `clean` ends in a String; the
# last of `stores` holds a write view through an associated type, which the
# compiler refuses before its ownership checks (`--sema`).
chain() {
    printf 'api Mk\n  type Item\n\n  fun make(!@) -> Item from @\n\nobj X: Mk\n  s: String\n\n  fun make(!@) -> !String from @\n    !@s\n\nobj Last[M: Mk]\n  x: M.Item\n\n'
    for i in $(seq 0 299); do printf 'obj O%d\n  o: O%d\n\n' "$i" $((i + 1)); done
    printf 'obj O300\n  o: %s\n\nsub f(o: ?O0)\n  p = o\n  _ = p\n\nsub main()\n  print("built")\n' "$1"
}
chain String >clean.rig
chain 'Last[X]' >stores.rig
out=$("$ORACLE" -v clean.rig 2>&1); rc=$?
expect_rc $rc 0 "a type that leads to 300 others"
expect_has "$out" "clean.rig f prod=accept ref=accept" "a type that leads to 300 others"
out=$("$ORACLE" -v --sema stores.rig 2>&1)
expect_has "$out" "stores.rig f prod=sema ref=reject" "the last of 300 types stores a write view"
expect_has "$out" "Core §5" "the last of 300 types stores a write view"
exit 0
