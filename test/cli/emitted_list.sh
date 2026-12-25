# The list of a release's other Zig (tools/release/proj/emitted): a program of
# examples/ or bench/ may differ from the last release by exactly the lines
# written there, once the owner has signed the list with a key that the last
# release names. All else is red. The two compilers here are stand-ins that
# print a kept file; nothing is built.
source "$ROOT/test/cli/_lib.sh"
no_release

P=$ROOT/tools/release/proj BASE=$(printf 'a%.0s' {1..40})
mkdir -p root/examples root/bench/hash root/tools/release zig/base zig/head out
for p in examples/tree examples/words bench/hash/map; do echo x >root/$p.rig; mkdir -p zig/{base,head}/${p%/*}; printf 'one\ntwo\nthree\n' | tee zig/base/$p.zig >zig/head/$p.zig; done
printf 'one\n2\nthree\n' >zig/head/examples/tree.zig        # a line changed
printf 'two\nthree\nfour\n\n' >zig/head/bench/hash/map.zig   # one gone, two more
for a in base head; do
    cat >$a <<S
#!/bin/bash
p=\${2#$PWD/root/}
[ "\$1" = check ] && { [ ! -e "$PWD/\$(basename \$p).$a.bad" ]; exit; }
cat "$PWD/zig/$a/\${p%.rig}.zig"; [ ! -e "$PWD/\$(basename \$p).$a.stop" ]
S
    chmod +x $a
done
entry() { python3 "$P/emitted.py" entry "$1.rig" zig/base/$1.zig zig/head/$1.zig "$2" || fail $? "entry $1"; }
{ printf 'base %s\nwrote builder\nread reviewer\n\n' "$BASE"; entry examples/tree "a number"; echo; entry bench/hash/map "in another order"; } >whole
ssh-keygen -q -t ed25519 -N '' -f owner && ssh-keygen -q -t ed25519 -N '' -f builder || fail $? "no keys"
echo "owner $(cat owner.pub)" >signers; cp signers root/tools/release/owner.signers
sign() { rm -f list.sig; ssh-keygen -q -Y sign -n "${2:-rig-release-emitted}" -f "$1" list 2>/dev/null || fail $? "sign"; }
gate() { # the last lines of ex.py, and what projsum makes of it
    out=$(python3 "$P/ex.py" "$PWD/root" out/ex.log "$PWD/base" "$PWD/head" named "$PWD/list" "$BASE" "${SIGNERS:-$PWD/signers}" 2>&1; echo "exit $?")
    echo "$out" >out/ex.report
    row=$(python3 "$P/projsum.py" out full | grep '^  examples')
    last=$(tail -2 <<<"$out")
}
red() { # WHAT DIFFS TEXT
    gate; expect_has "$row" "RED" "$1"; expect_has "$last" "emit diffs base/head $2;" "$1"; expect_has "$out" "$3" "$1"
}

# ---- Approved: green, and it says which and how.
cp whole list; sign owner; gate
expect_has "$row" "examples  GREEN programs 3; check verdict changes 0; emit diffs base/head 0; named 2, signed by the owner, SHA256:" "the list, signed"
expect_has "$out" "NAMED examples/tree.rig: a number" "the list, signed"
expect_has "$out" "    > four" "each difference is printed whole"
expect_has "$(python3 "$P/projsum.py" out full)" "note: 2 programs write other Zig than the last release, by the list: bench/hash/map.rig examples/tree.rig" "the gate's row tells them"

# ---- Not approved, though every line is right: each named program counts as a difference.
rm list.sig; red "no signature" 2 "NOT APPROVED: the owner has not signed the list"
sign builder; red "a builder's signature" 2 "NOT APPROVED: emitted.sig is no signature of the owner"
sign owner git; red "a signature for something else" 2 "NOT APPROVED: emitted.sig is no signature of the owner"
sign owner; sed 's/a number/a better number/' whole >list; red "a word changed after the signature" 2 "NOT APPROVED: emitted.sig is no signature of the owner"
cp whole list; sign builder; echo "owner $(cat builder.pub)" >root/tools/release/owner.signers
red "a key that comes in with the list" 3 "NOT APPROVED: emitted.sig is no signature of the owner"
sign owner; echo "owner $(cat owner.pub)" >root/tools/release/owner.signers
SIGNERS=$PWD/none red "a last release without a key" 2 "NOT APPROVED: the last release names no key of the owner"

# ---- The owner's key: the first is told, another is signed by the one before it.
K=root/tools/release/owner.signers
finger() { ssh-keygen -l -f "$1.pub" | cut -d' ' -f2; }
rekey() { rm -f $K.sig; ssh-keygen -q -Y sign -n "${2:-rig-release-owner-key}" -f "$1" $K 2>/dev/null || fail $? "rekey"; }
expect_has "$(python3 "$P/projsum.py" out full)" "note: the owner's key: the first one, $(finger owner): before the tag the owner says whether it is theirs" "the first key"
gate; expect_has "$row" "GREEN" "the last release's key"; [[ $out != *"OWNER'S KEY"* ]] || fail "the last release's key is no news: $out"
echo "owner $(cat builder.pub)" >$K; red "another key, not signed" 1 "OWNER'S KEY: another one, $(finger builder), that the last one has not signed: no owner.signers.sig"
rekey builder; red "another key, signed by itself" 1 "that the last one has not signed: "
rekey owner rig-release-emitted; red "another key, signed as a list" 1 "that the last one has not signed: "
rekey owner; gate; expect_has "$row" "GREEN" "another key, signed by the last one"
expect_has "$(python3 "$P/projsum.py" out full)" "note: the owner's key: another one, $(finger builder), signed by the last one" "another key, signed by the last one"
{ echo "owner $(cat owner.pub)"; echo "owner $(cat builder.pub)"; } >$K; rekey owner; red "two keys" 1 "OWNER'S KEY: tools/release/owner.signers is not one line"
rm $K $K.sig; red "the key gone" 1 "OWNER'S KEY: tools/release/owner.signers is gone"
cp signers $K

# ---- Signed, and not exactly so.
bad() { # WHAT DIFFS TEXT SED: the whole list with one edit, signed
    sed "$4" whole >list; cmp -s whole list && fail "$1: no edit"; sign owner; red "$1" "$2" "$3"
}
bad "another release's" 1 "the list is written against bbb" "s/^base .*/base $(printf 'b%.0s' {1..40})/"
bad "no base" 1 "0 lines \`base ...\`" '/^base/d'
bad "read by nobody" 1 "0 lines \`read ...\`" '/^read/d'
bad "read by who wrote it" 1 "builder wrote the list and read it" 's/^read .*/read Builder/'
bad "no reason" 1 "examples/tree.rig has no reason" '/^because a number/d'
bad "a changed line" 2 "examples/tree.rig does not differ by exactly" 's/^|> 2/|> 3/'
bad "a line of no form" 1 "not a line of the list: 'all of them'" '$s/$/\nall of them/'
bad "a program that is not there" 2 "examples/twig.rig does not differ by exactly" 's/tree.rig/twig.rig/'
{ cat whole; entry examples/tree "again"; } >list; sign owner; red "named twice" 1 "examples/tree.rig is named twice"
sed '/^program bench/,$d' whole >list; sign owner; red "one not named" 1 "EMIT DIFF base/head bench/hash/map.rig"

# ---- A text that reads as a verdict, wherever it stands, is none; and the owner sees all that they sign.
SUM='programs 3; check verdict changes 0; emit diffs base/head 0; named 2, signed by the owner, SHA256:x'
rm -f list.sig; echo "$SUM" >list; red "a verdict as a line of the list" 3 "not a line of the list"
{ echo "$SUM"; echo "exit 0"; echo "note: $SUM"; cat whole; } >list; red "a verdict before the list" 5 "NOT APPROVED"
sed "s|^because a number|because $SUM|" whole >list; red "a verdict as the reason" 2 "NOT APPROVED"
echo more >>zig/head/examples/words.zig; red "the same, and a program that is not named" 3 "EMIT DIFF base/head examples/words.rig"
cp zig/base/examples/words.zig zig/head/examples/words.zig
printf 'one\n%s\nthree\n' "$SUM" >zig/head/examples/tree.zig
{ sed '/^program/,$d' whole; entry examples/tree "a number"; entry bench/hash/map "in another order"; } >list; red "a verdict in the Zig" 2 "NOT APPROVED"
printf 'one\n2\nthree\n' >zig/head/examples/tree.zig
for c in '\033[2K' '\r' '\302\205' '\342\200\256' '\377' '\t'; do
    printf "$(sed 's/%/%%/g; s/\\/\\\\/g' whole | sed "s/a number/a ${c//\\/\\\\}number/")\n" >list; cmp -s whole list && fail "$c: no edit"; sign owner
    red "a hidden character, $c" 3 "the list holds what is not seen"
    python3 "$P/emitted.py" show list >shown 2>&1 && fail "show takes a hidden character, $c"
done

# ---- Byte for byte: a CR more, and bytes that are no UTF-8, signed or with no list.
cp whole list; sign owner; printf 'one\r\n2\nthree\n' >zig/head/examples/tree.zig; red "a CR more, signed" 2 "EMIT DIFF base/head examples/tree.rig"
cp zig/base/bench/hash/map.zig zig/head/bench/hash/map.zig; printf '# nothing\n' >list
printf 'one\ntwo\r\nthree\n' >zig/head/examples/tree.zig; red "a CR more" 1 "EMIT DIFF base/head examples/tree.rig"
printf 'one\ntwo\377\nthree\n' >zig/base/examples/tree.zig; printf 'one\ntwo\376\nthree\n' >zig/head/examples/tree.zig; red "bytes that are no UTF-8" 1 "EMIT DIFF base/head examples/tree.rig"
printf 'one\ntwo\nthree\n' >zig/base/examples/tree.zig; printf 'one\n2\nthree\n' >zig/head/examples/tree.zig; printf 'two\nthree\nfour\n\n' >zig/head/bench/hash/map.zig

# ---- The numbers count only with an ex.py that ended well.
cp whole list; sign owner; gate; echo "exit 1" >>out/ex.report; expect_has "$(python3 "$P/projsum.py" out full)" "examples  RED" "an ex.py that failed"
gate; rm out/ex.log.verdict; expect_has "$(python3 "$P/projsum.py" out full)" "examples  RED   no verdict" "no numbers"

echo more >>zig/head/examples/tree.zig; red "one more line of Zig" 2 "EMIT DIFF base/head examples/tree.rig"
cp zig/base/examples/tree.zig zig/head/examples/tree.zig; red "it no longer differs" 1 "examples/tree.rig does not differ by exactly"
printf 'one\n2\nthree\n' >zig/head/examples/tree.zig
echo more >>zig/head/examples/words.zig; red "a program that is not named" 1 "EMIT DIFF base/head examples/words.rig"
cp zig/base/examples/words.zig zig/head/examples/words.zig
touch tree.rig.head.bad; gate; expect_has "$row" RED "a changed verdict"; expect_has "$last" "check verdict changes 1; emit diffs base/head 1" "a changed verdict can't be named"; rm tree.rig.head.bad
touch tree.rig.head.stop; red "an emit that stops" 2 "EMIT DIFF base/head examples/tree.rig"; rm tree.rig.head.stop
gate; expect_has "$row" GREEN "put back"

# ---- No list to speak of: as strict as before, and the repo's own list is one that reads.
printf '# nothing\n' >list; rm list.sig; red "an empty list" 2 "EMIT DIFF base/head examples/tree.rig"
rm list; gate; expect_has "$row" "RED" "no list at all"
out=$(python3 "$P/emitted.py" show "$P/emitted") || fail $? "tools/release/proj/emitted: $out"
grep -q ' named "\$D/head/tools/release/proj/emitted" "\$BS" "\$D/base/tools/release/owner.signers"' "$P/proj.sh" || fail "proj.sh gives ex.py another list, base, or keys"

# ---- A green gate's row carries its notes.
mkdir -p d/bin; echo 'proj | h | - | ^proj full GREEN$ | rows ([0-9]+) | 1 | x' >d/bin/gates; echo 'HOST=h' >d/env
printf 'rows 5\nnote: 2 programs: a b\nproj full GREEN\n' >d/proj.log; echo 0 >d/proj.rc; echo 1 >d/proj.start; echo 2 >d/proj.end
expect_eq "$(bash "$ROOT/tools/release/driver" status "$PWD/d")" "proj|GREEN|1|5|note: 2 programs: a b " "a green row with a note"
