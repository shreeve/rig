# `rig build --release --pgo -- WORKLOAD` optimizes the executable by
# LLVM's profile-guided optimization, trained on the workload
# (src/pgo.zig). On Linux it needs a program that links no C library, and
# llvm-profdata and the profile runtime of the LLVM Zig is built on; on
# the Mac, Apple's command-line tools. Elsewhere, or without them, it
# fails at once and says what it needs.
# Where they are there, the optimized program prints what the plain one
# does, a program that ends by `os.exit` writes its profile too, a saved
# profile (`--pgo-profile`) builds with no workload, and a profile of an
# older program is reported out of date, not refused. With `--strip` the
# optimized program has no debug information.
# Zig writes the bitcode with none of LLVM's passes
# (`-fopt-bisect-limit=0`), whose names LLVM prints as it leaves each
# out: the build shows none of them, and when Zig fails, what Zig said.
# A trained program on a dense stack, and one that ends by `os.exit`:
# pgo_exit.sh. Stripping, the bitcode step, and a program of tasks on the
# Mac: pgo_strip.sh.
# timeout: 900
# release-only: src/pgo.zig src/pgo_dump.c src/main.zig src/runtime.zig src/emit.zig
source "$ROOT/test/cli/_pgo_lib.sh"

out=$("$RIG" build --release --pgo -o prog p.rig 2>&1); expect_rc $? 2 "--pgo without a workload"
expect_has "$out" "needs a workload" "--pgo without a workload"
out=$("$RIG" build --pgo -o prog p.rig -- ./prog 2>&1); expect_rc $? 2 "--pgo on a debug build"
expect_has "$out" "add \`--release\`" "--pgo on a debug build"
out=$("$RIG" run --release --pgo p.rig 2>&1); expect_rc $? 2 "--pgo on run"
out=$("$RIG" build --release --pgo-profile=p.profdata -o prog p.rig 2>&1); expect_rc $? 2 "--pgo-profile alone"

case $(uname -s) in
Linux)
    prf_sections() { readelf -S "$1" | grep __llvm_prf; } ;;
Darwin)
    prf_sections() { otool -l "$1" | grep __llvm_prf; } ;;
*)
    out=$("$RIG" build --release --pgo -o prog p.rig -- ./prog 2>&1); expect_rc $? 1 "--pgo elsewhere"
    expect_has "$out" "needs Linux or the Mac" "--pgo elsewhere"
    exit 0 ;;
esac

# A Zig whose clang is LLVM 99: no such llvm-profdata, and the error
# names the version and what to install.
if [[ $(uname -s) == Linux ]]; then
cat >zig99 <<EOF2
#!/bin/sh
if [ "\$1 \$2" = "cc --version" ]; then echo "clang version 99.0.0"; exit 0; fi
exec "$zig" "\$@"
EOF2
chmod +x zig99
out=$(ZIG=$PWD/zig99 "$RIG" build --release --pgo -o prog p.rig -- ./prog 2>&1); expect_rc $? 1 "--pgo with no tools of Zig's LLVM"
expect_has "$out" "needs LLVM 99's llvm-profdata" "--pgo with no tools of Zig's LLVM"
fi
need_tools
build_prog
[[ -s p.profdata ]] || fail $? "--pgo-profile kept no profile"
[[ -z $(prf_sections prog) ]] || fail $? "the optimized program still counts: $(prf_sections prog)"
left=$(find "$RIG_OUT_DIR/programs" -mindepth 2 -maxdepth 2 -type d -name pgo)
[[ -z $left ]] || fail $? "--pgo left its working files: $left"
# The saved profile, with no workload: it fits, so nothing is said.
out=$(rig build --release --pgo --pgo-profile=p.profdata -o prog2 p.rig 2>&1); expect_rc $? 0 "build by a saved profile: $out"
expect_eq "$(./prog2)" "$want" "the program built by a saved profile"
[[ $out == *"out of date"* ]] && fail "a fitting profile reported out of date: $out"
# A profile of an older program fits the functions that did not change
# and says how many did.
cat >p2.rig <<'EOF2'
fun step(n: Int) -> Int
  if n % 3 == 0
    return n / 3
  if n % 5 == 0
    return n + 7
  n * 2 + 1

sub main()
  s = 0
  for i in 0..200000
    s += step(i) % 7
  print(s)
EOF2
want2=$(rig run --release p2.rig 2>&1) || fail $? "rig run p2: $want2"
out=$(rig build --release --pgo --pgo-profile=p.profdata -o prog3 p2.rig 2>&1); expect_rc $? 0 "build by an older profile: $out"
expect_has "$out" "out of date" "build by an older profile"
expect_eq "$(./prog3)" "$want2" "the program built by an older profile"
exit 0
