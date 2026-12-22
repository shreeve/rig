# 0.7.5 item 5: every outstanding diagnostic problem (2026-12-16)

PLAN's item 5: "All outstanding diagnostics: #1507's three Low wordings;
generic 'copies a T'; the iterator message." This page lists those and
every other error-message problem the records and docs know of, so item
5 can be worked to a finish. Its done criteria are in
[ACCEPTANCE.md](ACCEPTANCE.md), section 8.

How it was gathered: the v075-plan records, the projection's final
review, [weak-spots.md](../../../../internals/weak-spots.md),
[backlog.md](../../../../internals/backlog.md), test/views's known.txt,
and #1507's review (in the previous lead's notes, `v1/r073/review/REVIEW-1507.md`,
not in the repository; its rows are quoted here). `src/` and `test/`
have no TODO or FIXME about diagnostics, messages or fix-its. Nothing
was built or run: each reproduction is as its source records it, and a
row whose state on main was not checked says "verify".

The last column is **a recommendation, not a decision**: "0.7.5" (item
5 does it), "with item N" (lands with that item's PR), or "can wait"
(after 0.7.x; the closing audit lists it).

## Outstanding

| id | the problem | reproduction (as recorded) | source | 0.7.5 or can wait (recommendation) |
|---|---|---|---|---|
| D1 | A header fix-it over a Map chain quotes the whole file from line 1 up to the header. `headerMarked` (src/check/views.zig) looks back for the word `for` and runs to the top of the file. The `?v` edit is right; 0.7.4 prints the same. | `if m.values().find(f) as v` / `k = v` (also `.max()`); the review's probe `q/c06` | [item1/REVIEW-1524.md](item1/REVIEW-1524.md) (L1) | **done (0.7.8)**: the message says "the chain" and quotes from its source; cases `D1 ...` in ownership-header (was: 0.7.5 (HANDOFF names it)) |
| D2 | #1507 Low 1: the header forms are inconsistent. Over `if pass_os(os)[0] as v` and `matches`, the message says "reads `os`" and offers the argument placement `pass_os(?os)[0] as v`; for `match` the same argument `?` changes nothing; the header `?` works and is not offered. Verify on main: #1524 changed `callView`'s message. | `if pass_os(os)[0] as v`; the working fixes `if ?pass_os(os)[0] as v`, `while ?...` (probes hf/F9-F12, W0, W1) | [#1507](https://github.com/shreeve/rig/pull/1507) review round 2, Low 1 | **done**: the forms agree since #1524, and each place offered for the `?` runs; cases `D2 ...` in ownership-header (0.7.8) (was: 0.7.5) |
| D3 | #1507 Low 2: a message misdescribes a view. `x` is the caller's element, not this function's. | `fun pick[T](xs: !List[T]) -> ?T` / `for x in xs` / `return x`: "cannot return a view of `x`, which belongs to this function" (probe nb/w1_wv_bare.rig) | #1507 review round 2, Low 2 | **done (0.7.8)**: the element of a caller's List asks for `?x`, and of a List the function owns names the List; cases `D3 ...` in ownership-for (was: 0.7.5) |
| D4 | #1507 Low 3: a bare keep into a name declared before the match is accepted. Not a wording; likely closed by #1524's cause B, whose CHANGELOG entry names this shape. Verify, then close. | `k: ?String = "q"` / `match pass_xs(xs)[0]` / `v => k = v` (probes hf/A0-E0) | #1507 review round 2, Low 3; [CHANGELOG](../../../../../CHANGELOG.md) "Unreleased" | **done by #1524**: rejected, and both fixes run; cases `D4 ...` in ownership-header (0.7.8) (was: 0.7.5 (verify and close)) |
| D5 | Generic "copies a `T`": the message does not say what is copied or where. Items 2-4 remove it for joins and unwraps through a view (decision 5: `?T`), but it stays for other copies. Proposed wording (usability review): `` `o ?? d` copies a `T` out of a view, and a `T` may own a resource: write `?(o ?? d)` to keep a view, or require `[T: Copy]` ``, the local fix first. | `for x in xs` over `xs: ?List[T]` with `k = x` (new name): "`fun total[T: Print]` copies a `T`" (#1507 round 1, Low 4; probe rg09); generic bare `o ?? d`: "`fun g[T]` copies a `T`: write `[T: Copy]`" (c9) | [REVIEW-design-usability.md](REVIEW-design-usability.md) §5 (M2); [REVIEW-design-soundness.md](REVIEW-design-soundness.md) (c9) | **moved**: "where" is answered by the note at the copy; the proposed text needs new message vocabulary, which is the owner's (was: 0.7.5 (after PR B, which removes the c9 case)) |
| D6 | The iterator message: a `for` over a view a call returns is told it reads an iterator "made here". Check whether the loop is also a false rejection (then item 6). The message is at src/check/flow.zig, `madeIteratorFix`. | `for v in ?pass(m).values()`: "would only read an iterator made here, which `next` cannot advance; ..." | [#1507](https://github.com/shreeve/rig/pull/1507) body ("a follow-up") | **done (0.7.8)**: not a false rejection (the `?` views the iterator); the message now offers `for v in pass(m).values()`, which runs; cases `D6 ...` in ownership-for (was: 0.7.5) |
| D7 | With the rule on, a generic body's `T: Copy` bound error resolves as an exact fix, so the module counts as `fixed`, the ownership pass skips it, and real errors in other functions are hidden; `rig check --fixes=json` reports `"errors": []`. Sound (`rig run` exits 1). Suggested: drop only the errors that name a `T`, or say in the note that other errors may follow. | `c04_order.rig`: `fun cp[T](b: ?Box[T]) -> T` / `b.value`, plus a separate `helper` that uses `s` after moving it; off, both errors show; on, only the bound error | [REVIEW-final.md](../projection/reviews/REVIEW-final.md) (L1) | **done**: both errors are reported, in the text and with `--fixes=json`; case `D7 ...` in ownership-misc-1 (0.7.8) (was: 0.7.5) |
| D8 | Item 1 changed one offered fix: `?v` where main offered `<v` (both reject). Confirm `?v` compiles there; every offered fix must. | `if !op as v` / `keep = ?dp if c else v` | [item1/REPORT.md](item1/REPORT.md) ("Review": "Noted, not changed") | **done**: `?v` compiles and runs; cases `D8 ...` in ownership-header (0.7.8) (was: 0.7.5 (check; fix if it fails)) |
| D9 | test/views class 7, "the keep's fix is not in the message": 5,513 findings in known.txt. Item 1 moved 195 in (the message offers `?v` where the keep is `tail(?v1)` or `?v.trim()`). Some may be generator labels, not messages. | `views.py --show` on any `7` line of test/views/known.txt | [test/views/views.py](../../../../../test/views/views.py) (classes); [item1/REPORT.md](item1/REPORT.md) ("Class 7") | **done (triage, 0.7.8)**: generator labels, not wrong messages; see "D9" below (was: 0.7.5: triage by family (message or label); fixing them all can wait) |
| D10 | test/views class 4, "wants MARK, rejected by another rule": 639 findings; the mark's message is not the one given. | any `4` line of known.txt | [item1/REPORT.md](item1/REPORT.md) ("Class 4") | can wait (triage with D9) |
| D11 | A `?Int` payload tested with a literal arm, or `.at(3)`, is rejected with a type error that names no fix. A false rejection first. | `match` with a literal arm / `.at(3)` on a `?Int` payload: "expected `?Int`, got `Int`" (probes b08, f10 in `probes/scout-probes/`) | [SCOUT.md](SCOUT.md) row 11 | with item 6 |
| D12 | A hint that does not compile: the first error's fix, `?b.hit()`, gives a second error. Indexing works. | `for b in balls` over `List[Ball]` (Ball copies), `best = ?b.hit()` with `fun hit(?@) -> Hit from @`: "`b` is dropped here, at the end of its scope, while a read view of it is still in use" | [backlog.md](../../../../internals/backlog.md) ("A result that views a `for` element...") | **done**: `?b.hit()` compiles and runs; cases `D12 ...` in ownership-for (0.7.8) (was: 0.7.5 for the hint (offer `?balls[i].hit()` or none); accepting it goes with item 6) |
| D13 | Literal arithmetic given a read view is refused with a type mismatch, while `f(4)` and `f(x + 1)` work. Recheck after PR A (every literal static data). | `f(4 + 1)` with `f` taking a `?Int`: "type mismatch: expected `?Int`, got `Int`" | [backlog.md](../../../../internals/backlog.md) ("Literal arithmetic...") | with item 6 (after PR A) |
| D14 | A write view of an array where a read slice goes: the type mismatch names no form to write. | a `![4]U8` passed bare where a `[]U8` goes: "type mismatch: expected `[]U8`, got `![4]U8`"; the backlog's fix: name `?k` or `?k[..]` | [backlog.md](../../../../internals/backlog.md) ("A write view of an array is no read slice") | **done**: the message names `f(?k)`, and a write view passed bare is accepted; cases `D14 ...` in ownership-write (0.7.8) (was: 0.7.5 for the message; accepting it can wait (a language decision)) |
| D15 | Through a box, a default method is "no method"; the message should name the API either way. | `b.describe()` on a `^Square`: "no method `describe` on type `Square`" | [backlog.md](../../../../internals/backlog.md) ("The shorthand `c.area()`...") | can wait (needs the shorthand decision) |
| D16 | A write call's result as an assignment target does not parse; the error does not point at the long form. | `!a.at_mut(i).n = 1`: "unexpected `=`" (`(!a).at_mut(i).n = 1` works) | [backlog.md](../../../../internals/backlog.md) ("A write call's result as an assignment target...") | can wait (a grammar decision) |
| D17 | A module with a type error gets no ownership check, so a use after a move beside a type error is reported only after the type error is fixed. Sound, only quieter. | the assessment's `m1_multi.rig` | [backlog.md](../../../../internals/backlog.md) ("A module with a type error...") | can wait (design work) |
| D18 | Two diagnostics for one mistake. Not verified on main. | `Ring[4, Int]` gets one per slot; `make(Vec[Int]())` over `[x; 3]` gets both "keeps in an array" and "copies a `T`" | [revamp/audit-ctsizes-frontend.md](../../revamp/audit-ctsizes-frontend.md) (F17) | can wait (verify) |
| D19 | Error-path check time: a program that already has a diagnostic keeps exponential nested-closure checking after fix (a) (`closureErrors` 5x per level, `lambdaLeftUnbound` 2x). | `probes/gen2.py` shape `parmaperr`; `arggerr` | [CLOSURES-root-cause.md](CLOSURES-root-cause.md) §4 (a), [CLOSURES-sites.md](CLOSURES-sites.md) (E2) | can wait (fix (b), 0.8 or later) |
| D20 | Enum-constant spelling: `Color.red` in a payload is a parse error, "unexpected `.`"; at top level it is "names a variant without its enum". | probes c5 and c6 | [NESTED-VARIANTS.md](NESTED-VARIANTS.md) §1 | can wait (or with item 4 if cheap) |
| D33 | Another module's constant in a payload is a bare parse error, with no word that only a bare name tests a field there. | `.circle(m.K)`: "unexpected `.`; expected `,`, `)` or `?`" (#1531 review, I2, probe p18) | [reviews of #1531](https://github.com/shreeve/rig/pull/1531) (I2) | can wait (with `m.K` in a payload, a grammar change, 0.8) |
| D34 | An untyped character constant is a `Static`, and the constant-pattern message does not say how to make it a byte. | `CH = 'a'` / `.c(CH)` on a `U8` field: "`CH` is a constant of type `Static`; a pattern may name a constant that is an integer, a `Bool`, or an enum value"; `CH: U8 = 'a'` works (#1531 review, I3, probe p02) | [reviews of #1531](https://github.com/shreeve/rig/pull/1531) (I3) | can wait (offer `CH: U8 = 'a'`) |
| D35 | A written `?` on literal arithmetic is refused with a mismatch that names the same type twice. `f(4 + 1)` is accepted since #1537, so the bare form is the fix to offer. The same on main. | `fun id(x: ?Int) -> ?Int` / `!l.push(id(?(4 + 1)))`: "type mismatch: expected `?Int`, got `?Int`" (probe a18 of #1537's review, `v1/r075/reviews/1537-probes/`) | #1537 review (L6) | **done**: accepted, so no message is left; case `D35 ...` in types-misc-1 (0.7.8) (was: 0.7.5 (the message)) |
| D36 | A nested variant pattern with fields gets a second error for each name it binds: after "nested variant patterns come later", which already names the fix, the arm's use of the name is "use of unbound name". | `.at(.circle(r)) => print("r", r)`: "`.circle(r)` matches the field `s` by a variant with fields, and nested variant patterns come later: bind the field, `s: v`, and match `v`", then "use of unbound name `r`" (probe `item9/probes/r30_h03_nested.rig`, main 7b5a5fd0c) | [SCOUT.md](SCOUT.md) §C, row 30 | can wait (item 5 candidate: bind the pattern's names after the "come later" error; gone when nested patterns land, 0.8) |

### D9: what class 7 is

All 5,513 findings of class 7 keep a view through a call or a method,
`tail(v)` (3,019) or `v.trim()` (2,494), and no other. The generator
wants the whole keep, `tail(?v)` or `?v.trim()`, in the message's text;
the message offers `?v`, with the error at `v`, which written there
gives that same keep: so in 74 of 74 drawn at random and checked.
Teaching test/views/views.py to apply the fix where the error is would
empty the class. That changes a check, so it is left to its own change.

## Added by items 2-4 and item 4 (each lands with its PR)

The design's messages, exact text in [DESIGN-propagation.md](DESIGN-propagation.md)
§2.4. Each comes with a test that compiles the fix it offers.

| id | today's problem | reproduction (as recorded) | the new message | lands with |
|---|---|---|---|---|
| D21 | A mixed join is "incompatible types", with no fix; a multi-line `match` cannot be parenthesized, and `?match` does not parse | `k = (a if c else b).name` with `a: ?P`, `b: P` (a1, a3, t04b); `who = match r` / `.found(p) => p` / `.missing => dflt` (t06) | M1: `` `(a if c else b).name` may give `b.name`, which `b` owns: write `?(a if c else b).name` to view it or `+(a if c else b).name` to clone it ``; block forms offer `?match r` / `?if ...` | PR B (line forms), PR C (block forms) |
| D22 | A `String`/`Static` join is a type error | `print(t if c else "lit")`, `String(t if c else "lit")` (k3, k4) | accepted; kept, M1 asks for `?(t if c else "lit")` | PR B |
| D23 | A bare mixed join where a view goes is a type mismatch | `nm(a if c else b)` with `fun nm(p: ?P)`; weak-spots' "Branching values viewed implicitly" (`xs.contains(a if c else b)`) | accepted, viewed leaf by leaf | PR B |
| D24 | Kept `??` joins give two per-leaf errors whose `?o` fails | `k = (o ?? d).name`; `x = o ?? d` (e5) | M1 | PR B |
| D25 | An owner fallback beside a made leaf: today's `?dflt` fix fails | `cfg = load(p) catch dflt` (u10q) | M1 with a made leaf: `` write `catch <dflt` to move it or `catch +dflt` to clone it `` | PR B |
| D26 | A handle leaf beside a view: "incompatible types", no fix | `k = ?(a if c else h).name`, `h: *P` (d3) | M4: `` ...; a handle is a shared owner: view the field on each branch, `?(a.name if c else h.name)` `` | PR B |
| D27 | Clone fixes that fail: one clone beside an owner or view leaf, or a clone of a type with no clone | w4, w5 (one leaf cloned); w2, w7 (a `drop` body) | clone on every non-made leaf or nowhere; none for a type with no clone (as w8 already does) | PR B |
| D28 | "Owns" said of a view, and a `+u.name` fix that does not fix it | `shown = u.nick ?? u.name` (t07b); `n = u.nick?`: "`u.nick` owns a `String?` ... write `+u.nick` ... or `?u.nick`" (t08) | both accepted | PR A |
| D29 | The offered clone also clones a freshly made value; "bind the value to a name first" changes evaluation | `rec = cache.get(k) ?? load(k)`: offers `+(... ?? ?load(k))` (t03b, u03fix); `?(mk(true) catch d).name` asks `?d` (o9) | M3: `` `cache.get(k) ?? load(k)` may give the new value `load(k)`, and a view of a value made here ends with the statement: write `+(cache.get(k) ?? load(k))` for a value of its own ``; for an `R` with no clone, M3 names the `if cache.get(k) as c` form | PR A |
| D30 | A nested `?match` in an arm is "a view of the temporary", and the message prints the whole multi-line match | `1 => ?match m` ... inside a `?match n` (q11) | accepted | PR C |
| D31 | A payload constant is read as a binding by the parser, whose fix changes the meaning | `b = s matches .circle(K)`: "`K` is bound but never read; write `.circle`" (probe c9) | accepted | item 4 (site 5) |
| D32 | Enum and Bool payload constants miss the "never runs" and "alternatives overlap" errors | `W` against `.red` in a payload | the same errors as Int constants | item 4 (site 6) |

## Closed, for the record

- The cascade that printed a confusing first error before a generic
  body's complete bound hint: done in 0.7.4 ([PLAN.md](PLAN.md), "Item
  1 findings"). D7 is what remains of it.
- `?bs[..].len` said "an implicit view the ownership checker never
  walked": done in #1507 ([SCOUT.md](SCOUT.md) row 7).
- #1507 round 1, Low 3 (the error over a call named a `?` that was
  there, `match pass_xs(?xs)[0]`): round 2 changed `reportKeptName`
  and `callView`'s text. Verify with D2.

## Count

36 rows: 24 outstanding (D1-D20, D33-D36), 12 that items 2-4 and item 4
add or fix (D21-D32). Of the 24, the recommendation puts 12 in 0.7.5
(D1-D9, D12, D14 and D35, the last three for the message only), 2 with
item 6 (D11, D13), and 10 can wait (D10, D15-D20, D33, D34, D36).
