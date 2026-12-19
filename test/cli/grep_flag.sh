# `test/rig.rip --grep REGEX` runs every area that has a case whose source
# matches (and only those): a test file, examples/, test/torture, a doc, or a
# script of test/cli. `--list` prints the choice and stops before building.
# A REGEX that selects nothing is an error, never a silent green.
source "$ROOT/test/cli/_lib.sh"

mkdir -p r/test/rig r/test/cli r/test/torture r/docs r/examples
cp "$ROOT/test/rig.rip" r/test/
export RIG_BUILD_STORE="$PWD/store"
list() { (cd r && swarm test/rig.rip "$@" 2>&1); }

cat >r/test/rig/alpha.rig.test <<'EOF2'
test "one", "x"
  print("x")  # frobnicate

test "two", "y"
  print("y")  # frobnicate

test "three", "z"
  print("z")
EOF2
cat >r/test/rig/beta.rig.test <<'EOF2'
test "only", "q"
  print("q")
EOF2
cat >r/test/rig/probes-gamma.rig.test <<'EOF2'
test "probe", "p"
  print("p")  # frobnicate
EOF2
printf 'print("e")  # frobnicate\n# expect:\n# e\n' >r/examples/ex.rig
printf '# a script that mentions frobnicate\n' >r/test/cli/scr.sh
printf '# Doc\n\n```rig\nprint("d")  # frobnicate\n```\n' >r/docs/D.md

# The areas that have a matching case, with the cases that match.
out=$(list --grep frobnicate --list); expect_rc $? 0 "--grep --list: $out"
expect_has "$out" "alpha (2 cases)" "a test file's matching cases"
expect_has "$out" "probes-gamma (1 case)" "a probes file"
expect_has "$out" "examples (1 case)" "examples/"
expect_has "$out" "doc-D (1 case)" "a doc"
expect_has "$out" "cli.scr (1 case)" "a script of test/cli"
[[ $out != *beta* ]] || fail 1 "beta has no matching case, but is listed: $out"

# `--grep=REGEX` is the same; a regex matches where it is anywhere in a case.
out=$(list --grep='^ +print\("q' --list); expect_rc $? 0 "--grep=REGEX: $out"
expect_has "$out" "beta (1 case)" "--grep=REGEX"
[[ $out != *alpha* ]] || fail 1 "alpha is listed: $out"

# Combined with a name, the run is the union.
out=$(list alpha --grep '"q"' --list); expect_rc $? 0 "name and --grep: $out"
expect_has "$out" "alpha" "the named area"
expect_has "$out" "beta (1 case)" "the grepped area"

# Nothing matching, or no regex, is an error.
out=$(list --grep 'no such construct' --list); rc=$?
[[ $rc -ne 0 ]] || fail 1 "a regex that selects nothing exited 0: $out"
expect_has "$out" "no area tests /no such construct/" "no match"
out=$(list --grep); rc=$?
[[ $rc -ne 0 ]] || fail 1 "--grep with no regex exited 0: $out"
expect_has "$out" "--grep needs a regex" "no regex"

# An empty regex would match every area; a flag in its place is no regex.
out=$(list --grep '' --list); rc=$?
[[ $rc -ne 0 ]] || fail 1 "an empty regex exited 0: $out"
expect_has "$out" "--grep needs a regex" "empty regex"
out=$(list --grep --list); rc=$?
[[ $rc -ne 0 ]] || fail 1 "--grep --list exited 0: $out"
expect_has "$out" "--grep needs a regex" "--grep --list"
out=$(list --grep=--list --list); rc=$?
[[ $rc -ne 0 ]] || fail 1 "--grep=--list exited 0: $out"
expect_has "$out" "--grep needs a regex" "--grep=--list"

# A regex that does not compile: one line, no stack.
out=$(list --grep '(' --list); rc=$?
[[ $rc -ne 0 ]] || fail 1 "a bad regex exited 0: $out"
expect_has "$out" "bad regex /(/: " "bad regex"
[[ $(grep -c '^rig.rip: bad regex /(/: ' <<<"$out") -eq 1 ]] || fail 1 "not exactly one bad-regex line: $out"
if grep -qE 'SyntaxError|^ +at ' <<<"$out"; then fail 1 "a bad regex printed a stack: $out"; fi
