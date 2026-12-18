#!/usr/bin/env bash
# tools/straddle lists the short loops of a program's section that cross a
# 4 KiB boundary (and with --line or --window, a 64-byte line or a 32-byte
# window), on Linux x86-64 and on arm64 Macs. A program is assembled
# whose section (`rig_text`, or `__TEXT,__rig_text` on a Mac) holds one
# loop of each kind at a known place: one across 4 KiB, one across a
# 64-byte line, one across a 32-byte window alone, one that crosses
# nothing, and one across 4 KiB too long to count but under --max.
# (Names starting with l are private to the Mac linker, so none does.)
source "$ROOT/test/cli/_lib.sh"

STRADDLE=$ROOT/tools/straddle

# check <binary> <arch word>: what the tool says of the program below.
check() {
    local bin=$1 what=$2 out rc
    out=$("$STRADDLE" "$bin" 2>&1); rc=$?
    expect_rc $rc 1 "$what: a crossing loop"
    expect_has "$out" "5 loops, 1 of at most" "$what: the count"
    expect_has "$out" "    cross " "$what: the crossing loop"
    [[ $out == *window* || $out == *aline* || $out == *clear* || $out == *big* ]] && fail "$what: lists another loop: $out"

    out=$("$STRADDLE" --line --window "$bin" 2>&1); rc=$?
    expect_rc $rc 1 "$what --line --window"
    expect_has "$out" "cross 4 KiB, 1 a 64-byte line, 1 a 32-byte window" "$what --line --window: the counts"
    expect_has "$out" "4K cross " "$what --line: the 4 KiB loop"
    expect_has "$out" "64 aline" "$what --line: the line loop"
    expect_has "$out" "32 window " "$what --window: the window loop"
    [[ $out == *clear* ]] && fail "$what: lists the clear loop: $out"

    out=$("$STRADDLE" --max 512 "$bin" 2>&1)
    expect_has "$out" "2 of at most 512 bytes cross 4 KiB" "$what --max 512"
    expect_has "$out" "    big " "$what --max 512: the big loop"

    out=$("$STRADDLE" "$bin" clear window 2>&1); rc=$?
    expect_rc $rc 0 "$what, named functions with no crossing"
    expect_has "$out" "2 loops, 0 of at most" "$what, named functions: the count"
}

# Linux x86-64: the loops' tops at 4096-16, then 64n+48, 64n+24, 64n.
cat >x86.s <<'EOF'
.section rig_text,"ax",@progbits
.p2align 12
.globl cross
cross:
  .space 4080, 0x90
1: add $1, %rax
  add $2, %rdx
  add $3, %rsi
  add $4, %rdi
  add $5, %r8
  add $6, %r9
  add $7, %r10
  add $8, %r11
  dec %rcx
  jne 1b
  ret
.p2align 6
.globl aline
aline:
  .space 48, 0x90
1: add $1, %rax
  add $2, %rdx
  add $3, %rsi
  dec %rcx
  jne 1b
  ret
.p2align 6
.globl window
window:
  .space 24, 0x90
1: add $1, %rax
  add $2, %rdx
  dec %rcx
  jne 1b
  ret
.p2align 6
.globl clear
clear:
1: add $1, %rax
  add $2, %rdx
  dec %rcx
  jne 1b
  ret
.p2align 12
.globl big
big:
  .space 4000, 0x90
1: add $1, %rax
  .space 400, 0x90
  dec %rcx
  jne 1b
  ret
.text
.globl _start
_start:
  mov $60, %eax
  xor %edi, %edi
  syscall
EOF
"$ZIG" cc -target x86_64-linux-musl -nostdlib -static -o x86 x86.s >build.log 2>&1 || fail $? "assemble x86-64: $(cat build.log)"
if [[ $(uname -s) != Darwin ]] && ! command -v objdump >/dev/null && ! compgen -c llvm-objdump | grep -q .; then
    echo "skip: no objdump here, so the x86-64 cases are not checked"
else
    check x86 x86-64

    # A program with no section of its own (no tasks): all its code.
    sed 's/^\.section rig_text.*/.text/' x86.s >plain.s
    "$ZIG" cc -target x86_64-linux-musl -nostdlib -static -o plain plain.s >build.log 2>&1 || fail $? "assemble plain: $(cat build.log)"
    out=$("$STRADDLE" plain 2>&1); expect_rc $? 1 "plain: a crossing loop"
    expect_has "$out" "plain (no rig_text: all code): 5 loops, 1 of at most 128 bytes" "plain: the count"

    # The edges. ends_at's loop ends exactly on 4 KiB (its last byte is
    # 4095) and crosses nothing; over's last byte is at 4096. latches has
    # two branches back to one top, the second across 4 KiB: one loop, to
    # the second. tail_g's jump back to tail_f, just before it and across
    # 4 KiB, is a tail call, not a loop.
    cat >edge.s <<'EOF'
.section rig_text,"ax",@progbits
.p2align 12
.globl ends_at
ends_at:
  .space 4079, 0x90
1: add $1, %rax
  add $2, %rdx
  add $3, %rsi
  dec %rcx
  jne 1b
  ret
.p2align 12
.globl over
over:
  .space 4080, 0x90
1: add $1, %rax
  add $2, %rdx
  add $3, %rsi
  dec %rcx
  jne 1b
  ret
.p2align 12
.globl latches
latches:
  .space 4064, 0x90
1: add $1, %rax
  dec %rcx
  jne 1b
  add $2, %rdx
  add $3, %rsi
  add $4, %rdi
  add $5, %r8
  add $6, %r9
  dec %r10
  jne 1b
  ret
.p2align 12
.globl pad
pad:
  .space 4090, 0x90
  ret
.globl tail_f
tail_f:
  add $1, %rax
  ret
.globl tail_g
tail_g:
  jmp tail_f
.globl after
after:
  ret
.text
.globl _start
_start:
  mov $60, %eax
  xor %edi, %edi
  syscall
EOF
    "$ZIG" cc -target x86_64-linux-musl -nostdlib -static -o edge edge.s >build.log 2>&1 || fail $? "assemble edge: $(cat build.log)"
    out=$("$STRADDLE" --line --window edge 2>&1); expect_rc $? 1 "edge: crossing loops"
    expect_has "$out" "edge: 3 loops, 2 of at most 128 bytes cross 4 KiB, 0 a 64-byte line, 0 a 32-byte window" "edge: the counts"
    [[ $out == *ends_at* || $out == *tail_* ]] && fail "edge: lists a loop ending on 4 KiB or a tail call: $out"
    # Where each listed loop starts and ends within its page.
    for want in "over 4080 4097" "latches 4064 4098"; do
        set -- $want
        line=$(grep " $1 " <<<"$out") || fail $? "edge: no $1 in: $out"
        read -r top end <<<"$(sed -E 's/.* ([0-9a-f]+)\.\.([0-9a-f]+) .*/\1 \2/' <<<"$line")"
        expect_eq "$((16#$top % 4096)) $((16#$end - 16#$top + 16#$top % 4096))" "$2 $3" "edge: where $1 sits"
    done

    # Stripped: loops are listed by section, and the first line says so;
    # with none listed it exits 2 rather than report nothing.
    "$ZIG" cc -target x86_64-linux-musl -nostdlib -static -s -o stripped edge.s >build.log 2>&1 || fail $? "assemble stripped: $(cat build.log)"
    out=$("$STRADDLE" stripped 2>&1); expect_rc $? 1 "stripped: crossing loops"
    expect_has "$out" "stripped (no symbols: each section reads as one function)" "stripped: the first line"
    out=$("$STRADDLE" --max 8 stripped 2>&1); expect_rc $? 2 "stripped, nothing listed"
    expect_has "$out" "has no symbols" "stripped, nothing listed: the message"

    # No objdump at all: exit 2, with the reason.
    py=$(command -v python3)
    out=$(PATH=/nonexistent "$py" "$STRADDLE" x86 2>&1); expect_rc $? 2 "no objdump"
    expect_has "$out" "straddle: " "no objdump: the message"
fi

# arm64 Mac: the same places, the same shapes.
if [[ $(uname -s) == Darwin ]]; then
    cat >a64.s <<'EOF'
.section __TEXT,__rig_text,regular,pure_instructions
.p2align 12
.globl cross
cross:
  .space 4080, 0
1: add x0, x0, #1
  add x2, x2, #2
  add x3, x3, #3
  add x4, x4, #4
  add x5, x5, #5
  add x6, x6, #6
  subs x1, x1, #1
  b.ne 1b
  ret
.p2align 6
.globl aline
aline:
  .space 48, 0
1: add x0, x0, #1
  add x2, x2, #2
  add x3, x3, #3
  subs x1, x1, #1
  b.ne 1b
  ret
.p2align 6
.globl window
window:
  .space 24, 0
1: add x0, x0, #1
  add x2, x2, #2
  subs x1, x1, #1
  b.ne 1b
  ret
.p2align 6
.globl clear
clear:
1: add x0, x0, #1
  add x2, x2, #2
  subs x1, x1, #1
  b.ne 1b
  ret
.p2align 12
.globl big
big:
  .space 4000, 0
1: add x0, x0, #1
  .space 400, 0
  subs x1, x1, #1
  b.ne 1b
  ret
.text
.globl _main
_main:
  mov w0, #0
  ret
EOF
    # Zig's linker folds the section into __text; the system linker keeps it,
    # as it does for rig's own Mac builds.
    cc -arch arm64 -o a64 a64.s >build.log 2>&1 || fail $? "assemble arm64: $(cat build.log)"
    check a64 arm64
fi

# Not a program it reads.
echo "not a program" >text.txt
"$STRADDLE" text.txt >out.txt 2>&1; expect_rc $? 2 "a text file"
expect_has "$(cat out.txt)" "not an arm64 or x86-64" "a text file: the message"
