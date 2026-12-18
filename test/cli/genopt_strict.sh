# The cases of test/rig/emit-generic-optional.rig.test (a generic
# `(?T)?` at each kind of `T`) under RIG_STRICT_OPTIONALS=1, where every
# object's optional is a tagged struct that Zig never lifts a value into:
# each builds, with the sanitizer, and prints what its case says, so no
# optional of a view the helpers carry was written as Zig's own `?T`.
# The suite runs each case in debug and with `--release` itself.
# builds: shared
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

file="$ROOT/test/rig/emit-generic-optional.rig.test"
mkdir exp
# Each case's name and the lines of its result, two spaces in, as
# `exp/<name>.txt`, named as the suite writes the case's program
# (`$RIG_TESTS/behavior/emit/<name>.rig`).
awk -v dir=exp '
  /^test "/ && /'"'''"'$/ {
    name = $0; sub(/^test "/, "", name); sub(/".*/, "", name)
    gsub(/[ \/]/, "_", name); out = dir "/" name ".txt"; printf "" > out; inside = 1; next
  }
  inside && /^'"'''"'$/ { close(out); inside = 0; next }
  inside { sub(/^  /, ""); print > out }
' "$file"

names=()
progs=()
for e in exp/*.txt; do
    n=$(basename "$e" .txt)
    p="$RIG_TESTS/behavior/emit/$n.rig"
    [[ -f $p ]] || fail $? "no program for the case $n at $p"
    names+=("$n")
    progs+=("$p")
done
expect_eq "${#names[@]}" 34 "cases read from $file"

out=$(RIG_STRICT_OPTIONALS=1 RIG_SANITIZE=1 "$RIG" batch build pack "${progs[@]}" 2>&1)
expect_rc $? 0 "the strict batch build: $out"
for i in "${!names[@]}"; do
    got=$("$RIG" batch run pack "$i" 2>&1)
    expect_rc $? 0 "${names[$i]} under RIG_STRICT_OPTIONALS=1: $got"
    expect_eq "$got" "$(cat "exp/${names[$i]}.txt")" "${names[$i]} under RIG_STRICT_OPTIONALS=1"
done
