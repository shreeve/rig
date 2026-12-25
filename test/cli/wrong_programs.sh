# timeout: 300
# `rig check` of wrong programs (tools/wrong-programs.py). First that the tool
# finds what it is for, with stand-ins for two compilers: each fault is RED
# where the base has none or a lesser one, and never where it has the same;
# a check that did not end is run once more; a program newly accepted or
# newly refused is listed; and a part that died, or too few programs, is RED. Then about
# one in a hundred of the programs a release checks, with this compiler.
source "$ROOT/test/cli/_lib.sh"
W=$ROOT/tools/wrong-programs.py

# ---- Stand-ins: a tree whose `rig` does what the shell line on standard input says.
mkdir -p repo/test/rig && cat >repo/test/rig/a.rig.test <<'E'
test "a sum", 3
  x = 1 + 2
  x

test "a list", '''
  7
'''
  l = [7]
  for n in l
    print(n)
E
cat >repo/plain.rig <<'E'
sub main()
  y = "text"
  print(y)
E
printf 'Text.\n\n```rig\nz = 4\nprint(z)\n```\n' >repo/doc.md
git -C repo init -q && git -C repo add -A
compiler() { mkdir -p "$1/bin" "$1/std"; { echo '#!/bin/bash'; cat; } >"$1/bin/rig"; chmod +x "$1/bin/rig"; }
refuse='echo "main.rig:1:1: error: no \`x\` here" >&2; exit 1'
compiler refuses <<<"$refuse"
compiler accepts <<<"exit 0"
compiler signals <<<'kill -SEGV $$'
compiler panics <<<'printf "thread 7 panic: reached unreachable code\n/src/sema.zig:3:4: 0x1a2b in added (rig)\n/src/sema.zig:9:9: 0x1a2c in methodOn (rig)\n" >&2; kill -ABRT $$'
compiler internal <<<'printf "main.rig:1:1: error: internal error: \`y\` is typed \`invalid\`\n" >&2; exit 1'
compiler status <<<'exit 7'
compiler silent <<<'exit 1'
compiler hangs <<<'exec sleep 30'
compiler hangs_once <<<"[ -e \"$PWD/hung\" ] || { touch \"$PWD/hung\"; exec sleep 30; }; $refuse"
compiler names_it <<<'printf "main.rig:1:1: error: no function \`f\`\nX = f(\"a: internal error: b: 0x1f in x (\")\n" >&2; exit 1'

python3 "$W" seeds seeds --root repo >seeds.log || fail $? "seeds"
expect_eq "$(cat seeds.log)" "seeds: 4" "the seeds"
# run NAME STATUS TEXT WHAT NEW BASE [OPTION]...: the programs with NEW and BASE (`-`: none) end so.
run() {
    local name=$1 status=$2 text=$3 what=$4 base=(); shift 4
    local new=$1; [ "$2" = - ] || base=(--base "$2"); shift 2
    rm -rf "$name"; cp -R seeds "$name"
    python3 "$W" check "$name" --rig "$new" ${base[@]+"${base[@]}"} --per 2 --seconds 1 >/dev/null || fail $? "$what: check"
    out=$(python3 "$W" join "$name" --rig "$new" ${base[@]+"${base[@]}"} --seconds 1 "$@"); expect_rc $? "$status" "$what: $out"
    expect_has "$out" "$text" "$what"
}
all="8 programs with a fault that the base does not have"
run r 0 "wrong programs checked: 8" "both refuse" refuses refuses
run r 0 "wrong-programs GREEN" "an error that quotes a program" names_it refuses
run r 1 "wrong-programs RED: $all" "a signal" signals refuses
expect_has "$out" "8 crashes: signal 11" "a signal"
run r 1 "wrong-programs RED: $all" "a panic" panics refuses
expect_has "$out" "8 crashes: added < methodOn" "a panic"
run r 1 "wrong-programs RED: $all" "an internal error" internal refuses
expect_has "$out" '8 internal error: ' "an internal error"
run r 1 "wrong-programs RED: $all" "another exit status" status refuses
expect_has "$out" "8 ends with a strange status: exit status 7" "another exit status"
run r 1 "wrong-programs RED: $all" "a refusal with no error" silent refuses
run r 1 "wrong-programs RED: $all" "a crash where the base accepts" signals accepts
run r 1 "wrong-programs RED: $all" "a crash where the base has an internal error" signals internal
run r 1 "wrong-programs RED: 8 programs with a fault" "a crash, with no base" signals -
run r 0 "faults that the base has too: 8 programs of 1 kinds" "a crash that both have" signals panics
run r 0 "faults that the base has too: 8 programs of 1 kinds" "a lesser fault than the base's" internal signals
run r 0 "accepts 8" "both accept" accepts accepts
run r 0 "newly accepted, for an independent reviewer to read: 0 programs" "both accept" accepts accepts
run r 0 "newly accepted, for an independent reviewer to read: 8 programs of 1 kinds" "newly accepted" accepts refuses
expect_has "$out" "8 refuses: no \`_\` here" "newly accepted, by the base's error"
expect_has "$out" "    sub main()" "newly accepted, a whole program"
run r 0 "newly accepted, for an independent reviewer to read: 8 programs" "newly accepted, where the base crashed" accepts signals
run r 0 "newly refused, for an independent reviewer to read: 0 programs" "newly accepted, where the base crashed" accepts signals
run r 0 "newly refused, for an independent reviewer to read: 8 programs of 1 kinds" "newly refused" refuses accepts
expect_has "$out" "8 no \`_\` here" "newly refused, by the new error"
expect_has "$out" "wrong-programs GREEN" "newly refused"
expect_eq "$(grep -c "^    id: " <<<"$out")" 8 "newly refused, every id"
run r 0 "newly refused, for an independent reviewer to read: 0 programs" "refused, where the base crashed" refuses signals
run r 1 "wrong-programs RED: 8 programs checked, fewer than 9" "too few" refuses refuses --floor 9

# No end: once more, alone. One program is enough, as each costs its second twice.
one() { cp seeds/seeds.json all.json; python3 -c 'import json; s = json.load(open("all.json")); json.dump({"plain.rig": s["plain.rig"]}, open("seeds/seeds.json", "w"))'; }
one
run r 0 "run once more, alone, for not ending: 1 programs" "no end, but once" hangs_once refuses
expect_has "$out" "wrong-programs GREEN" "no end, but once"
expect_has "$out" "refuses 2" "no end, but once: counted as what it does alone"
run r 1 "2 does not end: no end in 1 s" "no end" hangs refuses

# A part that died left nothing, and that is RED.
rm -rf r; cp -R seeds r
RIPSAW_INDEX=2 RIPSAW_COUNT=2 python3 "$W" check r --rig refuses --per 2 >/dev/null || fail $? "one part of two"
out=$(python3 "$W" join r --rig refuses); expect_rc $? 1 "a part that died: $out"
expect_has "$out" "wrong-programs RED: 1 parts ended of 2" "a part that died"
rm -rf r; cp -R seeds r
out=$(python3 "$W" join r --rig refuses); expect_rc $? 1 "no part at all: $out"

# A program with nothing to break, and one that a deleted line leaves empty.
rm -rf r; mkdir r; echo '{"empty": {"main.rig": "\n"}, "one": {"main.rig": "pass\n"}}' >r/seeds.json
python3 "$W" check r --rig refuses --per 40 >/dev/null || fail $? "empty programs"
out=$(python3 "$W" join r --rig refuses) || fail $? "empty programs: $out"
expect_has "$out" "no place to break 52" "empty programs"

# A program with an associated type is broken in every place in turn too: a fault that one place alone meets is found.
rm -rf r; mkdir r; python3 - <<'E'
import json
json.dump({"assoc": {"main.rig": '''api Src
  type Item  # An Item of its own

  fun make(?@) -> Item from @

obj Text: Src
  s: String

  fun make(?@) -> ?String from @
    print("Item")
    ?@s

  fun other(?@) -> Int
    x = f(
      1
    )

    x

sub main()
  pass
'''}, "plain": {"main.rig": "x = Int(1)\n"}}, open("r/seeds.json", "w"))
E
compiler needs_make <<<'[ "$(grep -c "fun make" main.rig)" = 2 ] || kill -SEGV $$; '"$refuse"
python3 "$W" check r --rig needs_make --base refuses --per 0 >/dev/null || fail $? "every place in turn"
out=$(python3 "$W" join r --rig needs_make --base refuses); expect_rc $? 1 "every place in turn: $out"
# 8 type names, 4 functions, and the 5 lines of their bodies that are whole statements.
expect_has "$out" "wrong programs checked: 17" "every place in turn"
expect_eq "$(grep "^    id: " <<<"$out" | sort)" "    id: assoc #F1
    id: assoc #F2" "every place in turn: a function taken away"
expect_has "$(python3 "$W" show r "assoc #F2")" "      s: String

      fun other(?@) -> Int" "a function taken away, whole"
expect_has "$(python3 "$W" show r "assoc #L3")" "          nosuch
        )" "a line made an unknown name"

# An id gives the same program, whatever else there is.
mv all.json seeds/seeds.json
a=$(python3 "$W" show seeds "a a sum #2") || fail $? "show"
printf 'test "another", 1\n  1\n\n' | cat - repo/test/rig/a.rig.test >new && mv new repo/test/rig/a.rig.test
python3 "$W" seeds seeds2 --root repo >/dev/null || fail $? "seeds with one more"
expect_eq "$(python3 "$W" show seeds2 "a a sum #2")" "$a" "an id, after a test was added above it"

# ---- The programs of this repository, with this compiler and no base.
mkdir tree && mkdir tree/bin && ln -s "$RIG" tree/bin/rig && ln -s "$ROOT/std" tree/std
python3 "$W" seeds real || fail $? "the seeds of the repository"
python3 "$W" check real --rig tree --one-in 100 || fail $? "check"
out=$(python3 "$W" join real --rig tree --floor 400) || fail $? "wrong programs (tools/wrong-programs.py show gives one by its id): $out"
