# The cases start as soon as bin/rig and bin/rig-oracle are built, beside
# the unit tests' build, whose verdict still counts: a run whose every
# case passes is red when that build fails, when a signal ends it, or
# when it never says how it ended. A rig that does not compile starts no
# case. A `zig` that creates build.zig's `ready` file, and then waits for
# a case to have run before it ends, stands for the build.
source "$ROOT/test/cli/_lib.sh"

mkdir -p r/test/rig r/test/cli r/docs r/examples r/fake r/bin
cp "$ROOT/test/rig.rip" r/test/
printf '#!/bin/sh\nexit 0\n' >r/bin/rig-oracle
cp r/bin/rig-oracle r/bin/rig
cat >r/fake/zig <<'EOF2'
#!/bin/bash
[[ $1 == version ]] && { echo 0; exit 0; }
[[ $1 == build ]] || exit 0
echo "$*" >>builds
[[ $PLAY == norig ]] && { echo "src/main.zig:1:1: error: no rig" >&2; exit 1; }
for a; do [[ $a == -Dready=* ]] && touch "${a#-Dready=}"; done
[[ " $* " == *" test "* ]] || exit 0
for ((i = 0; i < 300; i++)); do [[ -e case-ran ]] && break; sleep 0.1; done
[[ -e case-ran ]] || { echo "error: no case ran while the unit tests compiled" >&2; exit 1; }
case $PLAY in
  fail) printf '%s\n' "lexer.test.a name...FAIL (TestUnexpectedResult)" "huge pages: Linux refused a huge page just now (figures)" >&2; exit 1 ;;
  crash) kill -ABRT $$ ;;
esac
exit 0
EOF2
chmod +x r/fake/zig r/bin/rig r/bin/rig-oracle
printf 'touch "$ROOT/case-ran"\n' >r/test/cli/small.sh
cat >r/test/rig/none.rig.test <<'EOF2'
EOF2
run() { rm -rf r/case-ran r/builds r/.swarm; (cd r && PLAY=$1 PATH="$PWD/fake:$PATH" RIPSAW_ACTIVE= RIG_UNIT_LAUNCHER= swarm test/rig.rip "${@:2}" -q -w 2 2>&1); }

out=$(run pass unit cli.small); expect_rc $? 0 "a case beside the unit tests' build: $out"
expect_eq "$(ls r/.swarm/done | tr '\n' ' ')" "build.unit cli.small " "both jobs passed"
expect_eq "$(grep -c . r/builds)" 1 "one zig build makes rig, rig-oracle, and the unit tests"

out=$(run fail unit cli.small); expect_rc $? 1 "a failed unit build with every case passing: $out"
expect_eq "$(ls r/.swarm/died)/$(ls r/.swarm/done)" "build.unit/cli.small" "only the unit job died"
expect_has "$out" "lexer.test.a name...FAIL" "the unit test that failed is named"
expect_has "$out" "huge pages: Linux refused a huge page just now (figures)" "what a test that needs huge pages says of the host is shown"
[[ -x $ROOT/tools/gate-flaky ]] && { got=$(tr '\n' ' ' <r/.swarm/errors.log | "$ROOT/tools/gate-flaky" classify 2>&1); expect_has "$got" "fail build.unit" "a gate classes it a failure, whatever Linux did"; }
expect_has "$(cat r/.swarm/kept/build.unit/run-1.stderr)" "lexer.test.a name...FAIL" "the build's output is kept"

out=$(run crash unit cli.small); expect_rc $? 1 "a unit build a signal ended: $out"
expect_has "$out" "SIGABRT" "the signal is named"
[[ -x $ROOT/tools/gate-flaky ]] && { got=$(tr '\n' ' ' <r/.swarm/errors.log | "$ROOT/tools/gate-flaky" classify 2>&1); expect_has "$got" "crash" "a gate classes it a crash"; }

out=$(run norig unit cli.small); [[ $? != 0 ]] || fail "a rig that does not compile passed: $out"
expect_has "$out" "error: no rig" "the compile error is shown"
[[ ! -e r/case-ran ]] || fail "a case ran without a rig"

out=$(run pass cli.small); expect_rc $? 0 "a run without the unit tests: $out"
grep -q " test" r/builds && fail "a run without the unit tests built them: $(cat r/builds)"
exit 0
