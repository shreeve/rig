# tools/migrate-bare-for.py names the variable of every `for` that has
# none, `for xs` as `for _ in xs`, and leaves a loop over a range written
# there, `for 0..8`. A dry run, the default, changes nothing; a second run
# finds nothing; and the program then prints what it means.
source "$ROOT/test/cli/_lib.sh"

mkdir -p tree
cat >tree/a.rig <<'EOF'
obj Has
  for: Int

fun mk() -> List[Int]
  List([1, 2])

sub main()
  xs = [1, 2, 3]
  n = 0
  for xs  # for xs
    n += 1
  for ?xs
    n += 1
  for <mk()
    n += 1
  for mk()
    n += 1
  $o: for xs[0..2]
    n += 1
    continue $o
  for (0..2).reverse()
    n += 1
  for mk().map(|d|
    d + 1
  )
    n += 1
  match n
    0 => print("none")
    _ => for (xs)
      n += 1
  for 0..2
    n += 1
  for (0..=2)
    n += 1
  for i in 0..2
    n += i
  for i, x in xs
    n += i * x
  print(n, "for xs", Has(for: 1).for)
EOF
cat >tree/a.want <<'EOF'
obj Has
  for: Int

fun mk() -> List[Int]
  List([1, 2])

sub main()
  xs = [1, 2, 3]
  n = 0
  for _ in xs  # for xs
    n += 1
  for _ in ?xs
    n += 1
  for _ in <mk()
    n += 1
  for _ in mk()
    n += 1
  $o: for _ in xs[0..2]
    n += 1
    continue $o
  for _ in (0..2).reverse()
    n += 1
  for _ in mk().map(|d|
    d + 1
  )
    n += 1
  match n
    0 => print("none")
    _ => for _ in (xs)
      n += 1
  for 0..2
    n += 1
  for (0..=2)
    n += 1
  for i in 0..2
    n += i
  for i, x in xs
    n += i * x
  print(n, "for xs", Has(for: 1).for)
EOF
cat >tree/b.rig.test <<'EOF'
test "for xs", '''
  for xs
'''
  xs = [1]
  for xs
    print("for xs")

fail "a loop", "2:7: for xs"
  xs = [1]
  for xs
    print(xs)
EOF
cat >tree/c.md <<'EOF'
for xs in prose

```rig
sub main()
  for xs
    print(1)
```

```text
  for xs
```
EOF
printf '  for xs\n' >tree/notes.txt
cp -R tree before

tool="$ROOT/tools/migrate-bare-for.py"
out=$(python3 "$tool" tree 2>&1) || fail $? "dry run: $out"
expect_has "$out" "tree/a.rig:10: for xs  # for xs -> for _ in xs  # for xs" "each loop is listed"
expect_has "$out" "would name the variable of 11 loops in 3 files" "the dry run's totals"
diff -r before tree >diff.txt || fail $? "the dry run changed a file: $(cat diff.txt)"

out=$(python3 "$tool" --write --quiet tree 2>&1) || fail $? "migrate: $out"
expect_eq "$out" "named the variable of 11 loops in 3 files" "the totals"
diff tree/a.want tree/a.rig >diff.txt || fail $? "a.rig: $(cat diff.txt)"
expect_eq "$(diff before/b.rig.test tree/b.rig.test | grep -c '^>   for _ in xs$')" 2 "a case's code is rewritten, and its header and output are not"
expect_eq "$(diff before/b.rig.test tree/b.rig.test | grep -c '^>')" 2 "nothing else in a test file is"
expect_eq "$(diff before/c.md tree/c.md | grep '^[<>]')" $'<   for xs\n>   for _ in xs' "only a Markdown file's rig block is rewritten"
cmp -s before/notes.txt tree/notes.txt || fail $? "a file the directory walk does not read changed"

out=$(python3 "$tool" tree 2>&1) || fail $? "second run: $out"
expect_eq "$out" "would name the variable of 0 loops in 0 files" "a second run finds nothing"

out=$("$RIG" run tree/a.rig 2>&1) || fail $? "the rewritten program: $out"
expect_eq "$out" "33 for xs 1" "what it prints"
"$RIG" check before/a.rig >err.txt 2>&1
expect_eq "$(grep -c 'a `for` names its variable' err.txt)" 8 "the loops the compiler rejects before: $(cat err.txt)"
