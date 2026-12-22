# `+` over a join is `+` on each leaf (CORE §3): `+(a if c else b)` emits
# the same Zig, byte for byte, as `+a if c else +b`, debug and --release,
# for every join form `+` can be written over: an `if` value, `else if`,
# nested joins, `??` (each side, chained, a join on each side), `e?`, a
# made leaf of a type that clones (cloned, as written on it), a
# never-returning leaf and a `return` (no `+`), `none` (no `+`),
# optional results, a string literal leaf (no `+`: a `String` beside the
# others), and the join where a call, a field, or a function's last value
# takes it. A debug build's site table may differ by a place where the
# two spellings start a statement at different columns: as a function's
# last value, `+("lit" if c else s)` marks the literal's `String` at its
# own column, where `"lit" if c else +s` starts the statement, so shares
# its mark (`Emitter.enterLine`); the code and a release build are the
# same, and a binding (`t = …`), which starts both, is the same throughout. Each pair is one program written
# two ways, in a folder of its own with the same file name, built with a
# Zig that fails once the package is written, as tools/emit-equal does. The forms whose
# `+` stays over the whole join, since no `+` is written on one of their
# leaves (`catch`, `e!`, an optional that gives a view, and a made value
# holding views), and a path whose argument or index opens a scope (a
# closure: its copy on each leaf would share the names it declares), are
# pinned in test/rig/ownership-propagation-join.rig.test. A chain on
# the path itself (`+(xs if c else ys).map(f).sum()`) is elaborated over
# the join first, so its `+` clones the chain's one result, as written.
# A block `if`, a `match` and a loop's `break` values take `+` once
# `+match` parses (PR C).
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

fake=$PWD/fakezig
cat >"$fake" <<EOF
#!/bin/sh
case "\$1" in
  build-exe|build-obj|build-lib|run|test) exit 3 ;;
esac
exec "${ZIG:-zig}" "\$@"
EOF
chmod +x "$fake"

# program RET STMT USE: the program whose `f` returns RET, binds STMT and
# gives USE.
program() {
    local ret=$1 stmt=$2 use=$3 call
    local args='true, false, ?a, ?b, ?o, ?q, ?s, 1, 2, ?v, ?w, k'
    if [[ $ret == "P?" ]]; then
        call=$'  if f('"$args"$') as r\n    print(r.name)'
    elif [[ $ret == String || $ret == Static ]]; then
        call="  print(f($args))"
    else
        call="  print(f($args).name)"
    fi
    cat <<EOF
error E
  bad

obj P
  name: String

  fun label(?@) -> ?String
    ?@name

  fun tag(?@, x: ?String) -> String
    +x

  fun run(?@, g: ?sub(Int)) -> String
    g(1)
    +@name

obj W
  p: P

fun mk(t: ?String) -> P
  P(name: +t)

fun mko(ok: Bool) -> P?
  return none if not ok
  P(name: String("o"))

fun id(p: P) -> P
  p

fun die() -> Never
  panic("die")

fun f(c: Bool, d: Bool, a: ?P, b: ?P, o: ?(P?), q: ?(P?), s: ?String, i: Int, j: Int, v: ?W, w: ?W, k: Static) -> $ret
  $stmt${use:+
  $use}

sub main()
  a = P(name: String("a"))
  b = P(name: String("b"))
  o: P? = P(name: String("o"))
  q: P? = none
  s = String("s")
  v = W(p: P(name: String("v")))
  w = W(p: P(name: String("w")))
  k: Static = "k"
$call
EOF
}

# emitted DIR MODE: the root module's Zig `rig build` writes for DIR/p.rig,
# debug or release, its own folder's path written OUT. A debug build's
# site table records the column of each call, which the two spellings
# put in different places: the columns are left out.
emitted() {
    local dir=$1 mode=$2 out rel=()
    out=$RIG_OUT_DIR/plus-join/$dir-$mode
    rm -rf -- "$out"; mkdir -p "$out"
    [[ $mode == release ]] && rel=(--release)
    (cd "$dir" && ZIG=$fake RIG_OUT_DIR=$out "$RIG" build ${rel[@]+"${rel[@]}"} -o "$out/bin" p.rig >/dev/null 2>"$out.err")
    [[ -f $out/__rig_main.zig ]] || fail "$dir ($mode): no package written: $(cat "$out.err")"
    sed "s#$out#OUT#g; s#$PWD/$dir#SRC#g" "$out/__rig_main.zig" |
        perl -pe 'if (/^pub const __rig_sites/) { s/ (\d+):\d+\\n/ $1\\n/g }'
}

n=0
# pair NAME RET WHOLE EACH [USE]: `+` over the join (WHOLE) and on each
# leaf (EACH) emit the same Zig; USE (default `x`, none when empty) ends
# the function.
pair() {
    local name=$1 ret=$2 whole=$3 each=$4 use=${5-x} mode w e
    n=$((n + 1))
    mkdir -p "w$n" "e$n"
    program "$ret" "$whole" "$use" >"w$n/p.rig"
    program "$ret" "$each" "$use" >"e$n/p.rig"
    for mode in debug release; do
        w=$(emitted "w$n" "$mode") || fail "$name: $w"
        e=$(emitted "e$n" "$mode") || fail "$name: $e"
        [[ $w == "$e" ]] || fail "$name ($mode): \`$whole\` and \`$each\` emit differently:
$(diff <(echo "$w") <(echo "$e") | head -20)"
    done
}

pair "an \`if\` value" P 'x = +(a if c else b)' 'x = +a if c else +b'
pair "\`else if\`" P 'x = +(a if c else b if d else mk("n"))' 'x = +a if c else +b if d else +mk("n")'
pair "a made leaf of a type that clones" P 'x = +(a if c else mk("n"))' 'x = +a if c else +mk("n")'
pair "two made leaves" P 'x = +(mk("m") if c else mk("n"))' 'x = +mk("m") if c else +mk("n")'
pair "a never-returning leaf" P 'x = +(a if c else die())' 'x = +a if c else die()'
pair "a \`return\` leaf" P 'x = +(o ?? return mk("r"))' 'x = +o ?? return mk("r")'
pair "nested" P 'x = +((a if d else b) if c else mk("n"))' 'x = (+a if d else +b) if c else +mk("n")'
pair "\`??\`" P 'x = +(o ?? b)' 'x = +o ?? +b'
pair "\`??\` of a made optional" P 'x = +(mko(c) ?? b)' 'x = +mko(c) ?? +b'
pair "\`??\` with a made fallback" P 'x = +(o ?? mk("n"))' 'x = +o ?? +mk("n")'
pair "\`??\` chained" P 'x = +(o ?? q ?? b)' 'x = +o ?? +q ?? +b'
pair "\`??\` with a join on each side" P 'x = +((o if c else q) ?? (a if d else b))' 'x = (+o if c else +q) ?? (+a if d else +b)'
pair "\`e?\`" "P?" 'x = +(o?)' 'x = (+o)?'
pair "\`e?\` of a made optional" "P?" 'x = +(mko(c)?)' 'x = (+mko(c))?'
pair "an optional result" "P?" 'x = +(o if c else q)' 'x = +o if c else +q'
pair "an optional result with \`none\`" "P?" 'x = +(mko(c) if d else none)' 'x = +mko(c) if d else none'
pair "a field's join" P 'x = P(name: +(s if c else a.name))' 'x = P(name: +s if c else +a.name)'
pair "a call's argument" P 'x = id(+(a if c else b))' 'x = id(+a if c else +b)'
pair "a function's last value" P '+(a if c else b)' '+a if c else +b' ''
pair "plain data" P 'n = +(i if c else j)' 'n = +i if c else +j' 'mk("n") if n > 1 else +a'
# A string literal leaf takes no `+` (`+"lit"` is a Static), and beside
# `+` on the others it is a `String` where they are.
pair "a string literal leaf beside a \`?String\`" P 't = +(s if c else "lit")' 't = +s if c else "lit"' 'P(name: <t)'
pair "a string literal leaf beside a field" P 't = +(a.name if c else "lit")' 't = +a.name if c else "lit"' 'P(name: <t)'
pair "a string literal leaf in a field" P 'x = P(name: +(s if c else "lit"))' 'x = P(name: +s if c else "lit")'
pair "a string literal leaf beside a \`Static\`" Static '+(k if c else "lit")' '+k if c else "lit"' ''
pair "a string literal leaf as the last value" String '+(s if c else "lit")' '+s if c else "lit"' ''
pair "a string literal leaf beside an owned local" P 'u = String("u")'$'\n  ''t = +(u if c else "lit")' 'u = String("u")'$'\n  ''t = +u if c else "lit"' 'P(name: <t)'
pair "a string literal leaf first" P 't = +("lit" if c else s)' 't = "lit" if c else +s' 'P(name: <t)'
pair "string literal leaves nested" P 't = +((s if d else "m") if c else "lit")' 't = (+s if d else "m") if c else "lit"' 'P(name: <t)'
# A path from a join goes on each leaf: `+(a if c else b).name` is
# `+a.name if c else +b.name`.
pair "a field path" P 'n = +(a if c else b).name' 'n = +a.name if c else +b.name' 'P(name: <n)'
pair "a field path in a field" P 'x = P(name: +(a if c else b).name)' 'x = P(name: +a.name if c else +b.name)'
pair "a nested path" P 'n = +(v if c else w).p.name' 'n = +v.p.name if c else +w.p.name' 'P(name: <n)'
pair "a path to an object" P 'x = +(v if c else w).p' 'x = +v.p if c else +w.p'
pair "a method call on the path" P 'n = +(a if c else b).label()' 'n = +a.label() if c else +b.label()' 'P(name: <n)'
pair "a method call on the path whose argument makes a temporary" String '+(a if c else b).tag(mk("m").name)' '+a.tag(mk("m").name) if c else +b.tag(mk("m").name)' ''
pair "a path from an \`else if\`" P 'n = +(a if c else b if d else mk("n")).name' 'n = +a.name if c else +b.name if d else +mk("n").name' 'P(name: <n)'
pair "a path as the last value" String '+(a if c else b).name' '+a.name if c else +b.name' ''
echo "$n pairs"
