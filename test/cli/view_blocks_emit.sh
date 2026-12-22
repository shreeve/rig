# A sigil before a block `if`, `match` or `loop` is that sigil on each of
# its leaves (each branch's or arm's value, each `break` value of that
# loop; a jump is no leaf), so each form emits its per-leaf twin's Zig
# byte for byte, debug and --release: no `__rig_tmp` slot, live flag, or
# `rig.drop` of its own (0.7.6 PR C, design 2.2's gate; the soundness
# review's Medium 6). `?` is PR C's; `+` before a block (the owner's
# change, 12-19) and `+(a if c else b)` against `+a if c else +b` wait
# for the PR that lowers `+` over any join per leaf. Each pair is
# written as `blk/NAME.rig` and `twin/NAME.rig`, the same name, so the
# root's name cannot differ. Debug is `rig emit`; --release is the root
# module `rig build --release` writes, with a Zig that builds nothing
# (tools/emit-equal's way). Every pair is checked; the script names each
# that differs, then fails.
source "$ROOT/test/cli/_lib.sh"

mkdir -p blk twin
bad=()
# A Zig that builds nothing: rig writes its package, then stops.
cat >fake-zig <<EOF
#!/bin/sh
case "\$1" in build-exe|build-obj|build-lib|run|test) exit 3 ;; esac
exec ${ZIG:-zig} "\$@"
EOF
chmod +x fake-zig

# zig_of MODE FILE: the root module's Zig, debug (`rig emit`) or release.
zig_of() {
    if [[ $1 == debug ]]; then
        "$RIG" emit "$2" 2>&1
        return
    fi
    local out=$RIG_OUT_DIR/release/${2%.rig}
    rm -rf -- "$out"; mkdir -p "$out"
    local err
    err=$(env -u RIG_BUILD_STORE RIG_OUT_DIR="$out" ZIG="$PWD/fake-zig" "$RIG" build --release -o "$out/bin" "$2" 2>&1)
    [[ -f $out/__rig_main.zig ]] || { echo "$err"; return 1; }
    cat "$out/__rig_main.zig"
}

# same NAME: blk/NAME.rig and twin/NAME.rig emit the same Zig, debug and
# --release, and neither has a temporary slot.
same() {
    local n=$1 m b t
    for m in debug release; do
        b=$(zig_of $m "blk/$n.rig") || { bad+=("$n $m: blk: $(grep -m1 error <<<"$b")"); continue; }
        t=$(zig_of $m "twin/$n.rig") || { bad+=("$n $m: twin: $(grep -m1 error <<<"$t")"); continue; }
        if [[ $b != "$t" ]]; then
            bad+=("$n $m: the block form's Zig is not its twin's")
            diff <(echo "$t") <(echo "$b") | head -12
        elif [[ $b == *__rig_tmp* ]]; then
            bad+=("$n $m: a temporary slot")
        fi
    done
}

# ---- `?` before a block (PR C)

cat >blk/q_match.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = ?match n
    1 => a
    _ => b
  print(k)
RIG
cat >twin/q_match.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = match n
    1 => ?a
    _ => ?b
  print(k)
RIG
same q_match

cat >blk/q_if.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 1
  k = ?if n == 1
    a
  else
    b
  print(k)
RIG
cat >twin/q_if.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 1
  k = if n == 1
    ?a
  else
    ?b
  print(k)
RIG
same q_if

cat >blk/q_loop.rig <<'RIG'
sub pick(limit: Int)
  a = String("ay")
  b = String("bee")
  i = 0
  k = ?loop
    i += 1
    break a if i > limit
    break b if i > 2
  print(k)

sub main()
  pick(1)
  pick(5)
RIG
cat >twin/q_loop.rig <<'RIG'
sub pick(limit: Int)
  a = String("ay")
  b = String("bee")
  i = 0
  k = loop
    i += 1
    break ?a if i > limit
    break ?b if i > 2
  print(k)

sub main()
  pick(1)
  pick(5)
RIG
same q_loop

cat >blk/q_jump.rig <<'RIG'
fun pick(n: Int) -> Int?
  a = String("ay")
  b = String("bee")
  k = ?match n
    1 => a
    2 => b
    _ => return none
  k.len

sub main()
  print(pick(1) ?? -1)
RIG
cat >twin/q_jump.rig <<'RIG'
fun pick(n: Int) -> Int?
  a = String("ay")
  b = String("bee")
  k = match n
    1 => ?a
    2 => ?b
    _ => return none
  k.len

sub main()
  print(pick(1) ?? -1)
RIG
same q_jump

cat >blk/q_panic.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = ?match n
    1 => a
    2 => b
    _ => panic("never")
  print(k)
RIG
cat >twin/q_panic.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = match n
    1 => ?a
    2 => ?b
    _ => panic("never")
  print(k)
RIG
same q_panic

# q11: a `?match` in an arm of a `?match`.
cat >blk/q_nested.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  k = ?match n
    1 => ?match n + 1
      2 => a
      _ => b
    _ => b
  print(k)

sub main()
  pick(1)
RIG
cat >twin/q_nested.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  k = match n
    1 => match n + 1
      2 => ?a
      _ => ?b
    _ => ?b
  print(k)

sub main()
  pick(1)
RIG
same q_nested

cat >blk/q_nested_if.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = ?match n
    1 => ?if n > 0
      a
    else
      b
    2 => b
    _ => e
  print(k)

sub main()
  pick(1)
RIG
cat >twin/q_nested_if.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = match n
    1 => if n > 0
      ?a
    else
      ?b
    2 => ?b
    _ => ?e
  print(k)

sub main()
  pick(1)
RIG
same q_nested_if

cat >blk/q_drop.rig <<'RIG'
obj P
  name: String

  drop(!@)
    print("drop", @name)

sub main()
  a = P(name: String("ay"))
  b = P(name: String("bee"))
  n = 2
  k = ?match n
    1 => a
    _ => b
  print(k.name)
RIG
cat >twin/q_drop.rig <<'RIG'
obj P
  name: String

  drop(!@)
    print("drop", @name)

sub main()
  a = P(name: String("ay"))
  b = P(name: String("bee"))
  n = 2
  k = match n
    1 => ?a
    _ => ?b
  print(k.name)
RIG
same q_drop

cat >blk/q_ifas.rig <<'RIG'
obj R
  name: String

sub main()
  o: R? = R(name: String("oh"))
  d = R(name: String("dee"))
  k = ?if o as x
    x
  else
    d
  print(k.name)
  o = none
RIG
cat >twin/q_ifas.rig <<'RIG'
obj R
  name: String

sub main()
  o: R? = R(name: String("oh"))
  d = R(name: String("dee"))
  k = if o as x
    ?x
  else
    ?d
  print(k.name)
  o = none
RIG
same q_ifas

cat >blk/q_enum.rig <<'RIG'
enum Lookup
  found(p: String)
  missing

sub main()
  dflt = String("nobody")
  r = Lookup.found(p: String("ada"))
  who = ?match r
    .found(p) => p
    .missing => dflt
  print(who)
RIG
cat >twin/q_enum.rig <<'RIG'
enum Lookup
  found(p: String)
  missing

sub main()
  dflt = String("nobody")
  r = Lookup.found(p: String("ada"))
  who = match r
    .found(p) => ?p
    .missing => ?dflt
  print(who)
RIG
same q_enum

# `?match ?r` (FINAL item 4): the inner `?` views the subject `r`; the
# outer one views each arm's value, a `?` on the owned fallback `dflt`
# (a payload of `?r` is a view already).
cat >blk/q_rr.rig <<'RIG'
enum Lookup
  found(p: String)
  missing

sub main()
  dflt = String("nobody")
  r = Lookup.found(p: String("ada"))
  who = ?match ?r
    .found(p) => p
    .missing => dflt
  print(who)
RIG
cat >twin/q_rr.rig <<'RIG'
enum Lookup
  found(p: String)
  missing

sub main()
  dflt = String("nobody")
  r = Lookup.found(p: String("ada"))
  who = match ?r
    .found(p) => p
    .missing => ?dflt
  print(who)
RIG
same q_rr

cat >blk/q_cmp.rig <<'RIG'
obj P
  name: String
  score: Int

sub main()
  a = P(name: String("a"), score: 3)
  b = P(name: String("b"), score: 5)
  w = ?if a.score >= b.score
    a
  else
    b
  print(w.name)
RIG
cat >twin/q_cmp.rig <<'RIG'
obj P
  name: String
  score: Int

sub main()
  a = P(name: String("a"), score: 3)
  b = P(name: String("b"), score: 5)
  w = if a.score >= b.score
    ?a
  else
    ?b
  print(w.name)
RIG
same q_cmp

cat >blk/q_elseif.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = ?if n == 1
    a
  else if n == 2
    b
  else
    e
  print(k)

sub main()
  pick(2)
RIG
cat >twin/q_elseif.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = if n == 1
    ?a
  else if n == 2
    ?b
  else
    ?e
  print(k)

sub main()
  pick(2)
RIG
same q_elseif

cat >blk/q_bare_tail.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = ?match n
    1 =>
      print("one")
      match n + 1
        3 => a
        _ => b
    _ => e
  print(k)

sub main()
  pick(1)
RIG
cat >twin/q_bare_tail.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = match n
    1 =>
      print("one")
      match n + 1
        3 => ?a
        _ => ?b
    _ => ?e
  print(k)

sub main()
  pick(1)
RIG
same q_bare_tail

cat >blk/q_guard.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = ?match n
    x if x > 5 => a
    x if x > 2 => b
    _ => e
  print(k)

sub main()
  pick(3)
RIG
cat >twin/q_guard.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = match n
    x if x > 5 => ?a
    x if x > 2 => ?b
    _ => ?e
  print(k)

sub main()
  pick(3)
RIG
same q_guard

# A leaf already written `?a` is not viewed twice.
cat >blk/q_already.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = ?match n
    1 => ?a
    _ => b
  print(k)
RIG
cat >twin/q_already.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = match n
    1 => ?a
    _ => ?b
  print(k)
RIG
same q_already

# A `?` leaf over plain data: a literal.
cat >blk/q_lit.rig <<'RIG'
sub main()
  a = String("ay")
  n = 2
  k = ?match n
    1 => a
    _ => "none"
  print(k)
RIG
cat >twin/q_lit.rig <<'RIG'
sub main()
  a = String("ay")
  n = 2
  k = match n
    1 => ?a
    _ => "none"
  print(k)
RIG
same q_lit

# A `?` leaf over plain data: an Int and the constant `0`.
cat >blk/q_int.rig <<'RIG'
sub main()
  x = 7
  n = 2
  k = ?match n
    1 => x
    _ => 0
  print(k)
RIG
cat >twin/q_int.rig <<'RIG'
sub main()
  x = 7
  n = 2
  k = match n
    1 => ?x
    _ => ?0
  print(k)
RIG
same q_int

# An inner loop's `break` values are not the `?loop`'s leaves.
cat >blk/q_inner.rig <<'RIG'
sub main()
  a = String("ay")
  i = 0
  k = ?loop
    i += 1
    m = loop
      break i * 2
    j = 0
    loop
      j += 1
      break if j > m
    break a if i > 2
  print(k)
RIG
cat >twin/q_inner.rig <<'RIG'
sub main()
  a = String("ay")
  i = 0
  k = loop
    i += 1
    m = loop
      break i * 2
    j = 0
    loop
      j += 1
      break if j > m
    break ?a if i > 2
  print(k)
RIG
same q_inner

# The leaf-walk trap (soundness R1): `break +b` in a `?match` arm is a
# jump for the match and a leaf of the outer loop, never viewed.
cat >blk/q_trap_break.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 1
  x = loop
    k = ?match n
      1 => a
      _ => break +b
    print(k)
    n += 1
  print(x)
RIG
cat >twin/q_trap_break.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 1
  x = loop
    k = match n
      1 => ?a
      _ => break +b
    print(k)
    n += 1
  print(x)
RIG
same q_trap_break

# ---- `+` before a block (the owner's change, 12-19): these also wait
# for `+` over a join lowered per leaf.

cat >blk/p_match.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = +match n
    1 => a
    _ => b
  b = String("zz")
  print(k)
RIG
cat >twin/p_match.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = match n
    1 => +a
    _ => +b
  b = String("zz")
  print(k)
RIG
same p_match

cat >blk/p_if.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = +if n == 1
    a
  else
    b
  b = String("zz")
  print(k.len, k)
RIG
cat >twin/p_if.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  n = 2
  k = if n == 1
    +a
  else
    +b
  b = String("zz")
  print(k.len, k)
RIG
same p_if

cat >blk/p_loop.rig <<'RIG'
sub main()
  a = String("ay")
  i = 0
  k = +loop
    i += 1
    break a if i > 2
  m = <a
  print(k)
  print(m)
RIG
cat >twin/p_loop.rig <<'RIG'
sub main()
  a = String("ay")
  i = 0
  k = loop
    i += 1
    break +a if i > 2
  m = <a
  print(k)
  print(m)
RIG
same p_loop

# A labeled loop: each `break $out` value, an inner loop's included, is a
# leaf; the inner loop's unlabeled `break` is its own.
cat >blk/q_labeled.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  i = 0
  k = ?$out: loop
    i += 1
    loop
      break $out a if i > 2
      break
    break $out b if i > 5
  print(k)
RIG
cat >twin/q_labeled.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  i = 0
  k = $out: loop
    i += 1
    loop
      break $out ?a if i > 2
      break
    break $out ?b if i > 5
  print(k)
RIG
same q_labeled

cat >blk/p_labeled.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  i = 0
  k = +$out: loop
    i += 1
    for x in [1, 2]
      break $out a if i > x
    break $out b if i > 5
  a = String("zz")
  print(k, a, b)
RIG
cat >twin/p_labeled.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  i = 0
  k = $out: loop
    i += 1
    for x in [1, 2]
      break $out +a if i > x
    break $out +b if i > 5
  a = String("zz")
  print(k, a, b)
RIG
same p_labeled

cat >blk/p_once.rig <<'RIG'
fun seen(hits: !Int, s: ?String) -> ?String
  hits += 1
  s

sub main()
  a = String("ay")
  b = String("bee")
  hits = 0
  n = 2
  k = +match n
    1 => seen(!hits, ?a)
    _ => seen(!hits, ?b)
  print(hits, k)
RIG
cat >twin/p_once.rig <<'RIG'
fun seen(hits: !Int, s: ?String) -> ?String
  hits += 1
  s

sub main()
  a = String("ay")
  b = String("bee")
  hits = 0
  n = 2
  k = match n
    1 => +seen(!hits, ?a)
    _ => +seen(!hits, ?b)
  print(hits, k)
RIG
same p_once

cat >blk/p_nested_q.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = +match n
    1 => ?match n + 1
      2 => a
      _ => b
    2 => b
    _ => e
  print(k)

sub main()
  pick(1)
RIG
cat >twin/p_nested_q.rig <<'RIG'
sub pick(n: Int)
  a = String("ay")
  b = String("bee")
  e = String("eee")
  k = match n
    1 => match n + 1
      2 => +a
      _ => +b
    2 => +b
    _ => +e
  print(k)

sub main()
  pick(1)
RIG
same p_nested_q

cat >blk/p_jumps.rig <<'RIG'
fun pick(n: Int, a: ?String, b: ?String) -> String?
  k = +match n
    1 => a
    2 => b
    9 => panic("never")
    _ => return none
  k

sub main()
  a = String("ay")
  b = String("bee")
  got = pick(1, ?a, ?b) ?? "none"
  print(got)
RIG
cat >twin/p_jumps.rig <<'RIG'
fun pick(n: Int, a: ?String, b: ?String) -> String?
  k = match n
    1 => +a
    2 => +b
    9 => panic("never")
    _ => return none
  k

sub main()
  a = String("ay")
  b = String("bee")
  got = pick(1, ?a, ?b) ?? "none"
  print(got)
RIG
same p_jumps

cat >blk/p_tail.rig <<'RIG'
fun pick(n: Int, a: ?String, b: ?String) -> String
  +match n
    1 => a
    _ => b

sub main()
  a = String("ay")
  b = String("bee")
  got = pick(2, ?a, ?b)
  print(got)
RIG
cat >twin/p_tail.rig <<'RIG'
fun pick(n: Int, a: ?String, b: ?String) -> String
  match n
    1 => +a
    _ => +b

sub main()
  a = String("ay")
  b = String("bee")
  got = pick(2, ?a, ?b)
  print(got)
RIG
same p_tail

# The one-line join: `+(a if c else b)` emits `+a if c else +b`'s Zig
# (today it clones the join's value, with live flags).
cat >blk/p_tern.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  c = a.len > 5
  k = +(a if c else b)
  b = String("zz")
  print(k)
RIG
cat >twin/p_tern.rig <<'RIG'
sub main()
  a = String("ay")
  b = String("bee")
  c = a.len > 5
  k = +a if c else +b
  b = String("zz")
  print(k)
RIG
same p_tern

for line in ${bad[@]+"${bad[@]}"}; do echo "DIFFERS: $line"; done
((${#bad[@]} == 0)) || fail "${#bad[@]} of the block forms do not emit their per-leaf twin's Zig (above)"
