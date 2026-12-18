# A `$embed` of more than 8 MB builds and reads its bytes. On arm64
# macOS the embed lies in a section of its own (`rig.Embed`): beside the
# compiler's constants, the assembler would reach one that follows it
# from the embed's symbol, by an offset past the 8 MB an arm64
# relocation's addend holds ("addend too big for relocation").
source "$ROOT/test/cli/_lib.sh"
trap 'rm -rf big big.txt out' EXIT

# 9,000,000 bytes: 450,000 lines `0123456789abcdefghi`.
yes 0123456789abcdefghi | head -c 9000000 >big.txt
cat >big.rig <<'EOF2'
BIG = $embed("big.txt")

sub main()
  print(BIG.len, BIG[0], BIG[19], BIG[BIG.len - 1], BIG[BIG.len - 20..BIG.len - 1])
EOF2
out=$(RIG_OUT_DIR="$PWD/out" "$RIG" build --release -o big big.rig 2>&1) || fail $? "rig build --release of a 9 MB embed: $out"
expect_eq "$(./big)" "9000000 48 10 10 0123456789abcdefghi" "a 9 MB embed's bytes"
