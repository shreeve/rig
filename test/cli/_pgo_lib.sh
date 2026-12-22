# What pgo.sh and pgo_strip.sh share: the program, the tools the
# optimized build needs, and the first build by a workload.
source "$ROOT/test/cli/_lib.sh"

cat >p.rig <<'EOF2'
fun step(n: Int) -> Int
  if n % 3 == 0
    return n / 3
  n * 2 + 1

sub main()
  s = 0
  for i in 0..200000
    s += step(i) % 7
  print(s)
EOF2

zig=$(command -v "${ZIG:-zig}")

# Exits 0 where the optimized build cannot be checked, for want of tools.
need_tools() {
    if [[ $(uname -s) == Darwin ]]; then
        if ! xcrun --find llvm-profdata >/dev/null 2>&1; then
            echo "note: no Apple command-line tools: the optimized build is not checked"
            exit 0
        fi
    else
        llvm=$("$zig" cc --version | sed -n 's/.*clang version \([0-9]*\)\..*/\1/p' | head -1)
        if ! command -v "llvm-profdata-$llvm" >/dev/null && [[ ! -x /usr/lib/llvm-$llvm/bin/llvm-profdata ]]; then
            echo "note: no llvm-profdata of LLVM $llvm (Zig's): the optimized build is not checked"
            exit 0
        fi
    fi
}

# `prog`, optimized by the workload `./prog`, with its profile kept in
# p.profdata; `want` is what p.rig prints.
build_prog() {
    want=$(rig run --release p.rig 2>&1) || fail $? "rig run: $want"
    out=$(rig build --release --pgo --pgo-profile=p.profdata -o prog p.rig -- ./prog 2>&1); expect_rc $? 0 "build --pgo: $out"
    expect_eq "$(./prog)" "$want" "the optimized program"
}
