# Review of rig#1510 (emit-strlen, 384a4c73a), 2026-12-15

Verdict: CLEAR. The fix is right, complete for `.len`/`.is_empty()` on a
read view of a String place, and changes no emit that main produced.

## The fix
`emitMemberNamed`: when the object is `(read X)` and X's type unwraps to
String, emit X's own `.length()`. Before, `?String` (a `string_view`) passed
`hasLen` and emitted `rig.lenOf(<the place>)`, but `emitMemberBase` strips the
`read` and writes the String place, so Zig failed with
"no field named 'len' in struct 'rig.runtime.String'". The new branch is the
existing String branch applied to the operand. The write analogue
(`!@value.len`, `!s.is_empty()`) is rejected by the checker, so no change is
needed there.

## Probes (probes/1510/, run1.sh; results in res/)
26 programs, each under the branch and main (release-0.7.3/bin/rig), debug
with RIG_SANITIZE=1 and --release. The branch printed the right values in
all 4 x 26 runs, debug and release agreeing.

Failed on main, fixed on the branch (all with the error above):
p01 `?@value.is_empty()`/`.len` (PR case), p02 `?k.value`, p03 `?xs[0].value`,
p10 shared handle `*K`, p11 nested `?@a.value`, p12 local `?s.len`, p14 in
arithmetic, p17 `<@` self and generic `Box[T]`, p20 inside a `!@` method,
p21 `?xs[0]` of List[String] and `?arr[0]` of [2]String, p23 through a
shared `*H` holding List[K].

Worked on main, same output and byte-identical emit on the branch:
p04 `?String` param, p05 `!String` field and param, p06 `?List` field,
p07 `[]U8` field, p08 `?.` on an optional object field, p09 `String?` field,
p13 `?`/`!` String params, p15 `?@value[0]`, `==`, p16 `?String` field,
p18 `?@value.len` in a range bound and argument (already `.length()` on
main via another path), p19 temporary and branching views, p22 slices,
p24 match payload, p25 `get`, `chars()`, `[..]`, p26 `*String` local and
field (already `.value.length()` on main).

## tools/emit-diff origin/main
"identical: 40 programs, 1425 files" (examples, benches, std, Trig). No
differences to explain: no program that built on main reaches the new branch.

## Not run
Core suite and Trig's gate (the PR's own open boxes).
