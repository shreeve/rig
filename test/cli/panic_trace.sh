# A panic's trace, where a test case cannot see it: a panic in a test
# under `rig test` shows the test's frames, named `test "name"`; a panic
# in a module names the module's file from the package root, and one in
# std code std's file;
# RIG_ZIG_TRACE=1 adds Zig's trace of the emitted Zig after the Rig one;
# a release build and a stripped one show the report alone; a program
# built as several units shows the same trace; panics on several threads
# do not mix, nor deadlock when reading a trace panics; a trace whose
# debug information is gone, or replaced by another build's, says so.
# test/rig/runtime-panic-trace.rig.test holds the trace of each kind of
# panic.
# timeout: 300
# disk: 512M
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
rig build -o mod mod.rig >build.txt 2>&1 || fail $? "build mod.rig: $(cat build.txt)"
out=$(./mod 2>err.txt); expect_rc $? 134 "the module's panic"
expect_eq "$out" 4 "what the module's program prints"
expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
  m/b.rig:2:3 in pick
  mod.rig:6:9 in main' "the trace of a panic in a module"

# Zig's trace after the Rig one, on request.
RIG_ZIG_TRACE=1 ./mod >/dev/null 2>err.txt
grep -q '^  mod\.rig:6:9 in main$' err.txt || fail $? "RIG_ZIG_TRACE=1 drops the Rig trace: $(cat err.txt)"
grep -qE '__rig_main\.zig:[0-9]+:[0-9]+: 0x[0-9a-f]+ in ' err.txt || fail $? "RIG_ZIG_TRACE=1 shows no Zig line: $(cat err.txt)"

# A release build and a stripped one: the report alone, from a package
# that carries no table of places, which a debug build's does.
grep -q '__rig_sites_anchor' "$RIG_OUT_DIR"/programs/mod/__rig_main.zig || fail $? "a debug build's package has no table of places"
for flag in --release --strip; do
    rig build $flag -o mod-bare mod.rig >build.txt 2>&1 || fail $? "build $flag mod.rig: $(cat build.txt)"
    if grep -lE $'__rig_sites_anchor|[\x01\x02]' "$RIG_OUT_DIR"/programs/mod/*.zig; then fail "a $flag build's package holds places"; fi
    ./mod-bare >/dev/null 2>err.txt; expect_rc $? 134 "the panic of a $flag build"
    expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds' "what a $flag build writes for a panic"
done

# A panic in std code names std's file, then the program's calls; the
# report names the `panic(...)` in every build. Its line is read from
# std, whose lines move.
cat >std.rig <<'EOF2'
use std.os
use std.text

fun head(s: ?String, n: Int) -> String
  String(text.first_chars(s, n))

sub main()
  print(head("abc", 2 - os.args().len * 3))
EOF2
at=$(grep -nF 'panic("text.first_chars: the count is negative")' "$ROOT/std/text.rig" | cut -d: -f1)
[[ $at =~ ^[0-9]+$ ]] || fail $? "no one line of std/text.rig holds first_chars's panic: '$at'"
report="std/text.rig:$at:5: panic: text.first_chars: the count is negative"
rig build -o std std.rig >build.txt 2>&1 || fail $? "build std.rig: $(cat build.txt)"
./std >/dev/null 2>err.txt; expect_rc $? 134 "the panic in std code"
expect_eq "$(grep -v 'killed by signal' err.txt)" "$report
  std/text.rig:$at:5 in first_chars
  std.rig:5:10 in head
  std.rig:8:9 in main" "the trace of a panic in std code"
rig build --release -o std-bare std.rig >build.txt 2>&1 || fail $? "build --release std.rig: $(cat build.txt)"
./std-bare >/dev/null 2>err.txt; expect_rc $? 134 "the panic in std code, release"
expect_eq "$(grep -v 'killed by signal' err.txt)" "$report" "what a release build writes for a panic in std code"

# Built as several units, each an object with debug information of its
# own: the same frames, those of calls Zig inlined among them, and none
# for the copy of a function that calls the unit owning it.
cat >big.rig <<'EOF2'
fun at(xs: ?List[Int], i: Int) -> Int
  total = 0
  for x in xs
    total += x
    if total > 1000
      print(total)
  for k in 0..3
    total += k * 2
    if total == 77
      print("seventy-seven")
  total + pick(?xs, i)

fun pick(xs: ?List[Int], i: Int) -> Int
  xs[i] * 2

fun go(n: Int) -> Int
  xs = List[Int]([1, 2, 3])
  at(?xs, n)

sub main()
  print(go(1))
  print(go(5))
EOF2
for n in 1 2 4; do
    rig build --units=$n -o big$n big.rig >build.txt 2>&1 || fail $? "build --units=$n big.rig: $(cat build.txt)"
    ./big$n >/dev/null 2>err.txt; expect_rc $? 134 "the panic of $n units"
    expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
  big.rig:14:3 in pick
  big.rig:11:11 in at
  big.rig:18:3 in go
  big.rig:22:9 in main' "the trace of a panic in a program of $n units"
done
cat >cut.rig <<'EOF2'
fun at(xs: ?List[Int], i: Int, again: Int) -> Int
  if again > 0
    return at(xs, i, again - 1)
  xs[i]

fun mid(xs: ?List[Int], i: Int, again: Int) -> Int
  if again > 0
    return mid(xs, i, again - 1)
  at(xs, i, 1) + 1

fun top(xs: ?List[Int], i: Int, again: Int) -> Int
  if again > 0
    return top(xs, i, again - 1)
  mid(xs, i, 1) + 1

sub main()
  xs = List[Int]([1, 2, 3])
  print(top(?xs, 2, 1))
  print(top(?xs, 3, 1))
EOF2
rig build --units=3 -o cut cut.rig >build.txt 2>&1 || fail $? "build --units=3 cut.rig: $(cat build.txt)"
./cut >/dev/null 2>err.txt; expect_rc $? 134 "the panic of calls between units"
expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
  cut.rig:4:3 in at
  cut.rig:3:12 in at
  cut.rig:9:3 in mid
  cut.rig:8:12 in mid
  cut.rig:14:3 in top
  cut.rig:13:12 in top
  cut.rig:19:9 in main' "the trace of a panic under calls between units"

# Panics that stop at isolates on several threads: each report is
# followed by its own trace before the next begins.
cat >many.rig <<'EOF2'
use std.task

fun at(xs: ?List[Int], i: Int) -> Int
  xs[i]

fun work(n: Int) -> Int
  xs = List[Int]([1, 2, 3])
  t = 0
  for i in 0..20000 + n
    t += at(?xs, i % 3) % 7
  t + at(?xs, 3 + n)

sub one(n: Int)
  print(task.isolate(|+n| work(n)) catch -1)

sub main()
  ts = Tasks[Void]()
  for i in 0..24
    !ts.add(one(i)&)
  >ts
EOF2
# expect_whole <lines>: 24 reports on stderr, each with its trace of so
# many lines before the next.
expect_whole() {
    expect_eq "$(grep -c '^panic: index out of bounds$' err.txt)" 24 "reports"
    awk -v want="$1" '/^panic: /{ if (NR > 1 && frames != want) bad = 1; frames = 0; next } /^  many\.rig:/{ frames++ } END { exit bad || frames != want }' err.txt || fail $? "a report is not followed by its trace: $(head -60 err.txt)"
}
rig build -o many many.rig >build.txt 2>&1 || fail $? "build many.rig: $(cat build.txt)"
for _ in 1 2 3 4 5; do
    out=$(./many 2>err.txt); expect_rc $? 0 "isolated panics on several threads: $(head -5 err.txt)"
    expect_eq "$(sort -u <<<"$out")" -1 "what each isolate gives"
    expect_whole 3
done

# A panic while a trace is read, which damaged debug information might
# raise, with Zig's lock on that information held: the first panic goes
# on without its trace, every later one shows no trace, and nothing waits
# on a lock that is never let go. The package's runtime is changed to
# raise one.
rig emit many.rig >/dev/null 2>&1 || fail $? "emit many.rig"
dir=$RIG_OUT_DIR/programs/many
grep -q '^        defer unlockInfo(info, debug_io);$' "$dir/rig/runtime.zig" || fail $? "the runtime reads no trace where this case breaks it"
sed -i.bak 's/^        defer unlockInfo(info, debug_io);$/& if (frames.len > 0) @panic("inside the trace");/' "$dir/rig/runtime.zig"
(cd "$dir" && ${ZIG:-zig} build-exe __rig_main.zig -lc -femit-bin="$OLDPWD/broken") >build.txt 2>&1 || fail $? "build the changed package: $(cat build.txt)"
out=$("$TIMEOUT_CMD" 60 ./broken 2>err.txt); expect_rc $? 0 "panics whose trace panics: $(head -5 err.txt)"
expect_eq "$(sort -u <<<"$out")" -1 "what each isolate gives without a trace"
expect_whole 0
expect_eq "$(grep -c "^  (no trace: reading the program's debug information failed)$" err.txt)" 1 "the line in the place of the trace"

# On macOS the debug information is in the object file the executable
# names, in a build of this script's own here: without it, one line says
# so.
if [[ $(uname -s) == Darwin ]] && command -v dsymutil >/dev/null; then
    mkdir -p own
    RIG_BUILD_STORE= RIG_OUT_DIR="$PWD/own" rig build -o gone mod.rig >build.txt 2>&1 || fail $? "build gone: $(cat build.txt)"
    dsymutil -s gone 2>/dev/null | sed -n "s/.*N_OSO.*'\(.*\)'.*/\1/p" | sort -u >objects.txt
    while read -r o; do
        [[ $o != "$PWD"/own/* ]] || rm -f "$o"
    done <objects.txt
    if ! grep -qE "^$PWD/own/.*\.o$" objects.txt; then fail "no object file of the build's own: $(cat objects.txt)"; fi
    ./gone >/dev/null 2>err.txt; expect_rc $? 134 "the panic without its debug information"
    expect_eq "$(grep -v 'killed by signal' err.txt)" "panic: index out of bounds
  (no trace: the program's debug information is gone)" "a panic whose debug information is gone"

    # A split build writes its units' objects where the last one did, so a
    # copy of the last one's executable names objects that describe
    # another program: it shows no place of either.
    cat >again.rig <<'EOF2'
use std.os

fun gf0(xs: ?List[Int], i: Int) -> Int
  xs[i] + 1

fun fail(n: Int) -> Int!
  return Odd.much if n > 2
  n

sub main()!
  xs = List[Int]([1, 2, 3])
  n = fail(os.args().len)!
  print(gf0(?xs, n + 4))

error Odd
  much
EOF2
    RIG_BUILD_STORE= RIG_OUT_DIR="$PWD/own" rig build --units=2 -o old again.rig >build.txt 2>&1 || fail $? "build again.rig: $(cat build.txt)"
    ./old >/dev/null 2>err.txt; expect_rc $? 134 "the panic of a split build"
    expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
  again.rig:4:3 in gf0
  again.rig:13:9 in main' "the trace of a split build"
    sed -i.bak 's/^fun gf0/fun other() -> Int\
  7\
\
&/; s/gf0/gf1/g' again.rig
    sleep 1.1 # the linker keeps an object's time in seconds
    RIG_BUILD_STORE= RIG_OUT_DIR="$PWD/own" rig build --units=2 -o new again.rig >build.txt 2>&1 || fail $? "build again.rig again: $(cat build.txt)"
    replaced='  (no trace: the program was built again, which replaced its debug information)'
    ./old >/dev/null 2>err.txt; expect_rc $? 134 "the panic of the build replaced"
    expect_eq "$(grep -v 'killed by signal' err.txt)" "panic: index out of bounds
$replaced" "a panic whose debug information was replaced"
    ./old a b >/dev/null 2>err.txt; expect_rc $? 1 "the failure of the build replaced"
    expect_eq "$(cat err.txt)" "error: Odd.much
$replaced" "a failure whose debug information was replaced"
    ./new >/dev/null 2>err.txt; expect_rc $? 134 "the panic of the build that replaced it"
    expect_eq "$(grep -v 'killed by signal' err.txt)" 'panic: index out of bounds
  again.rig:7:3 in gf1
  again.rig:16:9 in main' "the trace of the build that replaced it"
fi
exit 0
