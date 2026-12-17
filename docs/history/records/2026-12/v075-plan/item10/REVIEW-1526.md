# Review of PR #1526 (head 1bcc147ab), 0.7.5 item 10

Independent review, 2026-12-16. Base: origin/main 6e3707faf (src identical to c74b92752). Mac only, `-n 3`.
Probes: `rev/probes/`. Gate outputs: `rev/out/`.

**Verdict: changes needed.** The checker cuts are fine. The emit change breaks programs that main builds:
a text ordering against a `?String` or a literal no longer compiles (H1). It also turns a correct result
into a wrong one for a member test written variant first (H2). H2's root cause is an older emit bug, but
the PR is what exposes it in read-view code. Both fixes are small, a few lines in `emitInfix`.

## High

**H1. Ordering a projected String place against a text view or a literal emits Zig that does not compile.**
`emitInfix` strips the projected `?` from both operands (`seeProjected`), and then `orderOperator` still
picks the bytes path, because the other operand is a `string_view`/`Static`. So `rig.textLess` gets a
`rig.String`:

    fun e18(a: ?R) -> Bool          # head: return rig.textLess(a.name, "m");          Zig error
      a.name < "m"                  # main: return rig.textLess(a.name.bytes(), "m");  runs, true
    fun early(?@) -> Bool           # in a read method, same failure
      @name < "m"

The same happens with `s <= a.name`, `a.name < s`, `a.xs[0] > s` and `s[1..] < a.name` (s: `?String`).
All of these build and run on main (`probes/q_e13..e19.rig`, `p4.rig`). The checker accepts them, so
this is a build failure, not unsoundness. It contradicts the PR body's line that "nothing that was accepted
is rejected now".

The PR's premise (bare place = rule-off code) doesn't hold here: rule-off rejects these programs
("operands have different types `?String` and `String`"), so there is no rule-off code to match.
Equality with mixed operands is fine, because `rig.eql` takes both (e16, e17).

Fix: in the `order.bytes` branch, pass the unstripped operands; or strip only when `orderOperator` gives
the same answer for both forms. Add these probes as tests.

**H2. A member test written variant first gives a wrong result, silently.**
The `isMemberTest` branch chooses the variant side with `operands[1].isKind(.member)`. Once
`seeProjected` strips `(read r.name)`, both sides are members, so `Tok.eof == r.name` becomes
`rig.isVariant(@as(Tok, Tok.eof), .name)`.

`probes/p6.rig` (R has a field `name: Tok`) prints `false` on head, debug with the sanitizer and release
alike. Main prints `true`. With a payload variant, or when the field name is not a variant name, the Zig
fails to compile instead (`p5.rig`: main `true true false true`, head a Zig error).

This bug is **already on main** for a bare place: with `RIG_PROJECTION=0`, and with a plain local
`Tok.eof == a.name`, main prints `false` (`p7.rig`). Fix it in the member-test branch: choose the side
that names a variant of the type, not any member. Then the PR stops exposing it. Add a test.

## Checked and fine

- **Checker cuts keep every verdict.**
  - `argBranches`: the switch is the same as `spreads()` (match, or `if`; kwarg value; atoms skipped).
  - `distribute`: `made` is pure, and `root == nil` returns either way.
  - `throughFrom`/`cellBefore`: they test the same levels for a Cell. The only change in order is that
    `isStart` (and through `callViews`, `namedType`'s idempotent `recordName`) now runs before the Cell
    test.
  - `synthMember`: a pretyped object is never a module, a number type, a type name or a `.(...)` call,
    since it was typed as a value through a view. The in_place/view_used state is the same.
  - Corpus sample: 2,000 shuffled rows, chk base vs head, **0 verdict differences, 0 crashes**, and
    `judge.py --proj --corrections` output identical.
- **Emit, runtime:** 450 accepted rows, stratified on `+`, `==` and ordering, through `run.py` (debug with
  RIG_SANITIZE=1, and --release). 448 are clean, and head's outputs are **identical** to main's. The 2 rows
  that are not clean fail the same way on main. My own probes: clones of String, `String?`, List, object,
  `^`, `*`, an element, a nested field, a slice and `@name`; generic `T: Clone + Ord + Hash` with String
  and Int; `==`/`!=` on optionals, payload enums and `none`; and `hash` on a field, an element and a slice.
  All are sanitizer-clean, the same in debug and release, and the same as main. A clone stays independent
  after its owner is reassigned.
- **Zig, rule on vs off:**
  - examples/ and bench/ (38): head is identical. The known `bench/shared` `+s[i]` difference is gone.
  - std, all 23 modules' `rig test` packages: identical on head (debug). json, text, bigint, sort, shared,
    terminal and net also checked in release. Main differs in 8 of the 23.
- **Mark lifetime:** set only in `project` and `chainRoot`, on the new `read` node. `copyTree` makes new
  ids, so it never copies marks, and `reset` drops them. Generic bodies behave correctly (p3).

## Low

1. No tests were added for the emit change. A `test/cli` check that emit with the rule on equals emit with
   it off, on bench/shared plus the probes, would pin row 9b.
2. Docs are stale or inconsistent:
   - gates.md, the "Examples and bench" row, still lists the `bench/shared` Zig difference, which this PR
     removes.
   - `Mark.projected`'s doc names only `project`, but `chainRoot` sets the mark too.
3. The figures disagree with the run kept in `cost/item10/`:
   - slow-rows row 9 gives Trig 0.483 ± **0.006**, workload ± **0.003**, rule off **0.043 ± 0.009**,
     c74 **0.513**, and RSS **0.15%**.
   - stat.out/an.txt, and the PR body, give ± 0.009, ± 0.002, 0.041 ± 0.011, 0.514 and 0.113%.
   - Use one run.
4. The `emitInfix` comment "a comparison reads its operands in place" overstates. It holds only when both
   forms pick the same lowering.
