#!/usr/bin/env bash
# A view that is only used needs no `?` (Core sentence 4), and the `?`
# may be written there: both spellings are one program. Each case of
# fixtures/view_spellings.txt is compiled twice, `¿` read as `?` and as a
# space, which leaves every column where it was. A case that compiles
# (`=== name`) emits the same Zig, file for file; one that does not
# (`=== name ! line: message`) is refused with the same message at the same
# line.
#
# A name a header binds over an owner is kept with a `?`, at the keep (`¿`)
# or on the header (`¡`): a case that marks both places emits one Zig, or is
# refused alike, with either `?` and with both, and with neither every keep
# is refused.
source "$ROOT/test/cli/_lib.sh"

mkdir -p bare written
name="" count=0

check() {
    [[ -n $name ]] || return 0
    count=$((count + 1))
    grep -q '¿' case.txt || fail $? "$name: no place marked"
    local side rc
    if grep -q '¡' case.txt; then
        sed 's/¿/ /g; s/¡/ /g' case.txt > bare/case.rig
        (cd bare && RIG_OUT_DIR="$PWD/../out/none" "$RIG" emit case.rig > /dev/null 2> ../none.err) && fail "$name: compiles with no \`?\` written"
        local keeps reports
        keeps=$(grep -c '¿' case.txt) reports=$(grep -c ' is for use: ' none.err)
        [[ -n $refused || $keeps -eq $reports ]] || fail $? "$name: $keeps keeps, $reports reports: $(cat none.err)"
        pair 's/¿/?/g; s/¡/ /g' 's/¿/ /g; s/¡/?/g'
        pair 's/¿/?/g; s/¡/ /g' 's/¿/?/g; s/¡/?/g'
    else
        pair 's/¿/ /g' 's/¿/?/g'
    fi
}

# The two spellings of case.txt that sed programs $1 and $2 give are one
# program.
pair() {
    sed "$1" case.txt > bare/case.rig
    sed "$2" case.txt > written/case.rig
    for side in bare written; do
        rm -rf "out/$side"; mkdir -p "out/$side"
        (cd "$side" && RIG_OUT_DIR="$PWD/../out/$side" "$RIG" emit case.rig > ../"$side.zig" 2> ../"$side.err"); rc=$?
        if [[ -z $refused ]]; then
            [[ $rc -eq 0 ]] || fail $? "$name, $side: does not compile: $(cat "$side.err")"
        else
            [[ $rc -ne 0 ]] || fail $? "$name, $side: compiles; expected $refused"
            # The line and the message, with the column left out: it is
            # the view's, where its `?` stands or would.
            sed -nE 's/^case\.rig:([0-9]+):[0-9]+: error: /\1: /p' "$side.err" > "$side.msg"
            grep -qF -- "$refused" "$side.msg" || fail $? "$name, $side: expected [$refused], got: $(cat "$side.err")"
        fi
    done
    if [[ -z $refused ]]; then
        cmp -s bare.zig written.zig || fail $? "$name: the two emit different Zig: $(diff bare.zig written.zig | head -10)"
        diff -r out/bare out/written > files.diff || fail $? "$name: the two emit different files: $(head -10 files.diff)"
    else
        cmp -s bare.msg written.msg || fail $? "$name: the two are refused differently: $(diff bare.msg written.msg)"
    fi
}

while IFS= read -r line; do
    if [[ $line == "=== "* ]]; then
        check
        name=${line#=== } refused=""
        [[ $name == *" ! "* ]] && refused=${name#* ! } name=${name%% ! *}
        : > case.txt
    elif [[ -n $name ]]; then
        printf '%s\n' "$line" >> case.txt
    fi
done < "$ROOT/test/cli/fixtures/view_spellings.txt"
check
[[ $count -ge 30 ]] || fail $? "only $count cases"
echo "$count cases"
