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
out=$(tree); [[ $? != 0 ]] || fail "options after a closing ''' were read as text: $out"
expect_has "$out" "open.rig.test:3: \`'''\` closes a result alone on its line; its case's options go before it" "where the text is left open"

# A result no line closes, with a case after it, and with none.
cat >r/test/rig/open.rig.test <<'EOF2'
test "first", '''
  a

fail "second", "no"
  x
EOF2
out=$(tree); [[ $? != 0 ]] || fail "a case in a result was read as text: $out"
expect_has "$out" "open.rig.test:4: a case starts inside the result that \`'''\` opens at line 1" "the case in the text"
printf "test \"first\", '''\n  a\n" >r/test/rig/open.rig.test
out=$(tree); [[ $? != 0 ]] || fail "an unclosed result was read: $out"
expect_has "$out" "open.rig.test:1: no \`'''\` alone closes the result" "the unclosed result"
