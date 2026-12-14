# A panic's trace, where a test case cannot see it: a panic in a test
# under `rig test` shows the test's frames, named `test "name"`; a panic
# in a module names the module's file from the package root; a release
# build shows the message and a note naming the build that shows the
# trace, and no trace; RIG_ZIG_TRACE=1 adds Zig's trace of the emitted
# Zig after the Rig one. test/rig/runtime-panic-trace.rig.test holds the
# trace of each kind of panic.
# timeout: 300
# builds: shared
source "$ROOT/test/cli/_lib.sh"
export RIG_NO_CRASH_REPORT=1

cat >t.rig <<'EOF2'
fun at(xs: [3]Int, i: Int) -> Int
  xs[i]

test "fine"
  at([1, 2, 3], 1) == 2

test "past the end"
  at([1, 2, 3], 4) == 2
EOF2
out=$(rig test t.rig 2>err.txt); expect_rc $? 134 "rig test of a panicking test ($(cat err.txt))"
expect_has "$out" 'FAIL  test "past the end": panicked' "rig test's verdict"
expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
  t.rig:2:3 in at
  t.rig:8:3 in test "past the end"' "the trace of a panic in a test"

mkdir -p m
cat >m/b.rig <<'EOF2'
pub fun pick(xs: ?List[Int], i: Int) -> Int
  xs[i] * 2
EOF2
cat >mod.rig <<'EOF2'
use m

sub main()
  xs = List[Int]([1, 2])
  print(m.pick(?xs, 1))
  print(m.pick(?xs, 2))
EOF2
rig build -o mod mod.rig >build.txt 2>&1 || fail "build mod.rig: $(cat build.txt)"
out=$(./mod 2>err.txt); expect_rc $? 134 "the module's panic"
expect_eq "$out" 4 "what the module's program prints"
expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
  m/b.rig:2:3 in pick
  mod.rig:6:9 in main' "the trace of a panic in a module"

# Zig's trace after the Rig one, on request.
RIG_ZIG_TRACE=1 ./mod >/dev/null 2>err.txt
grep -q '^  mod\.rig:6:9 in main$' err.txt || fail "RIG_ZIG_TRACE=1 drops the Rig trace: $(cat err.txt)"
grep -qE '__rig_main\.zig:[0-9]+:[0-9]+: 0x[0-9a-f]+ in ' err.txt || fail "RIG_ZIG_TRACE=1 shows no Zig line: $(cat err.txt)"

# A release build: the message, then the note, and no trace.
rig build --release -o mod-release mod.rig >build.txt 2>&1 || fail "build --release mod.rig: $(cat build.txt)"
out=$(./mod-release 2>err.txt); expect_rc $? 134 "the release build's panic"
expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
note: a debug build (without `--release`) shows the panic'"'"'s trace' "the release build's panic"
exit 0
