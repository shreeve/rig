# The runner (test/rig.rip) reads every case of a test file: text of an
# expected result that another case's header falls in, because no `'''`
# alone closes it, stops the run, where the cases after it were once
# read as its text and never ran.
source "$ROOT/test/cli/_lib.sh"

mkdir -p r/test/rig r/docs r/examples
cp "$ROOT/test/rig.rip" r/test/
export RIG_BUILD_STORE="$PWD/store"
tree() { (cd r && swarm test/rig.rip tree 2>&1); }

cat >r/test/rig/good.rig.test <<'EOF2'
test "first", release: true, '''
  a
'''
  print("a")

fail "second", "no"
  x

EOF2
out=$(tree); expect_rc $? 0 "two whole cases: $out"
expect_has "$(cat r/.zig-cache/rig-tests/tree.list)" 'second.rig' "both cases are written"

# Options after the closing `'''`, which then closes nothing.
cat >r/test/rig/open.rig.test <<'EOF2'
test "first", '''
  a
''', release: true
  print("a")

fail "second", "no"
  x

test "third", '''
  b
'''
  print("b")
EOF2
out=$(tree); [[ $? != 0 ]] || fail $? "options after a closing ''' were read as text: $out"
expect_has "$out" "open.rig.test:3: \`'''\` closes a result alone on its line; its case's options go before it" "where the text is left open"

# A result no line closes, with a case after it, and with none.
cat >r/test/rig/open.rig.test <<'EOF2'
test "first", '''
  a

fail "second", "no"
  x
EOF2
out=$(tree); [[ $? != 0 ]] || fail $? "a case in a result was read as text: $out"
expect_has "$out" "open.rig.test:4: a case starts inside the result that \`'''\` opens at line 1" "the case in the text"
printf "test \"first\", '''\n  a\n" >r/test/rig/open.rig.test
out=$(tree); [[ $? != 0 ]] || fail $? "an unclosed result was read: $out"
expect_has "$out" "open.rig.test:1: no \`'''\` alone closes the result" "the unclosed result"

# A case's file that changes while its pack builds: the pack may hold the
# other program, so its job fails, nothing records it as built, and the
# case runs no program but its own. A `rig` that copies what it is given
# stands for the compiler: while `tamper` is there it changes the second
# case's file before it copies it, so the pack holds the other program
# every time.
rm r/test/rig/*.rig.test
mkdir -p r/bin r/test/cli r/fake
printf '#!/bin/sh\nexit 0\n' >r/fake/zig
printf '#!/bin/bash\nhere=%q\n' "$PWD/r" >r/bin/rig
cat >>r/bin/rig <<'EOF2'
says() {
    if grep -q '^use lib$' "$1" && [[ ! -e ${1%/*}/lib.rig ]]; then echo "no module lib" >&2; return 1; fi
    sed -n 's/.*print("\(.*\)").*/\1/p' "$1"
}
case "$1 $2" in
'batch build')
    shift 2
    while [[ $1 == --* ]]; do shift; done
    dir=$1; shift
    echo built >>"$here/builds"
    mkdir -p "$dir/bin"
    : >"$dir/programs"
    n=0
    for f in "$@"; do
        [[ -e $here/tamper && $f == */second.rig ]] && printf 'sub main()\n  print("other")\n' >"$f"
        says "$f" >"$dir/bin/$n"
        printf '%s\t%s\n' "$n" "$f" >>"$dir/programs"
        n=$((n + 1))
    done ;;
'batch run') cat "$3/bin/$4" ;;
run\ *) says "${!#}" ;;
'check --fixes=rules') ;;
check\ *) echo "$2:2:3: error: type mismatch: expected \`Int\`, got \`String\`"; exit 1 ;;
*) exit 2 ;;
esac
EOF2
chmod +x r/bin/rig r/fake/zig
cat >r/test/rig/pack.rig.test <<'EOF2'
test "first", "a"
  print("a")

test "second", "b"
  print("b")
EOF2
packs() { (cd r && PATH="$PWD/fake:$PATH" RIG_UNIT_LAUNCHER= swarm test/rig.rip pack -w 2 -q 2>&1); }
touch r/tamper
out=$(packs); expect_rc $? 1 "a file changed while its pack built: $out"
expect_has "$out" "second.rig holds another program than this case's: the pack's build is not kept" "the pack's job"
expect_has "$out" "second.rig holds another program than this case's: the case did not run" "the changed case"
expect_has "$out" "2 died" "the other case ran alone and passed"
[[ -z $(find r/.zig-cache/rig-tests/packs -name key) ]] || fail $? "a pack of another program was recorded as built"
rm r/tamper
out=$(packs); expect_rc $? 0 "the next run: $out"
expect_eq "$(wc -l <r/builds | tr -d ' ')" 2 "the next run builds the pack again"
out=$(packs); expect_rc $? 0 "the run after it: $out"
expect_eq "$(wc -l <r/builds | tr -d ' ')" 2 "a pack that holds its cases is not built again"

# A case's folder holds its own files alone, in a checkout used again too:
# a test that says `use lib` and gives no `lib.rig` never finds the one of the
# case that had its number before, nor what that one's runs left.
rm r/test/rig/*.rig.test
cat >r/test/rig/pack.rig.test <<'EOF2'
test "gives its module", "a"
  use lib

  sub main()
    print("a")

  file "lib.rig"
    pub fun one() -> Int
      1
EOF2
out=$(packs); expect_rc $? 0 "a case with a module: $out"
home=r/.zig-cache/rig-tests/pack/cases/000
[[ -e $home/lib.rig ]] || fail $? "the module is not at $home/lib.rig"
mkdir -p "$home/main.rig.out" && echo old >"$home/main.rig.out/old"
out=$(packs); expect_rc $? 0 "the same case again: $out"
[[ -e $home/main.rig.out/old ]] || fail $? "what the runs of an unchanged case left is gone, so each run builds it again"
cat >r/test/rig/pack.rig.test <<'EOF2'
test "gives no module", "a"
  use lib

  sub main()
    print("a")

  file "other.rig"
    pub fun one() -> Int
      1
EOF2
out=$(packs); expect_rc $? 1 "a case whose module is another case's: $out"
expect_eq "$(cd "$home" && find . -type f | sort | tr '\n' ' ')" "./main.rig ./other.rig " "the folder's files"

# A `fail` item: text an error contains, or a /regex/ one matches. A
# regex that matches no error fails its case, and so does one that is
# no regex (its text, or its flags), never matching everything.
fails() { (cd r && PATH="$PWD/fake:$PATH" RIG_UNIT_LAUNCHER= swarm test/rig.rip re -w 2 -q 2>&1); }
cat >r/test/rig/re.rig.test <<'EOF2'
fail "a text", "expected `Int`, got"
  x

fail "a regex", /^type mismatch: expected `Int`, got `String`$/, "type mismatch"
  x
EOF2
out=$(fails); expect_rc $? 0 "a text and a regex that match: $out"
for re in '/^nothing like this$/:no diagnostic matches /^nothing like this$/' '/^type mismatch$/:no diagnostic matches /^type mismatch$/' '/type (mismatch/:Invalid regular expression' '/type/q:Invalid flags'; do
    printf 'fail "a regex", %s\n  x\n' "${re%%:*}" >r/test/rig/re.rig.test
    out=$(fails); expect_rc $? 1 "${re%%:*} fails its case: $out"
    expect_has "$out" "${re#*:}" "${re%%:*} says why"
done
