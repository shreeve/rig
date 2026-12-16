# Soundness review: DESIGN-propagation.md (Rig 0.7.5 items 2-4)

Reviewer: soundness seat. Nothing of the design is built. I attacked each part by writing, for every new form,
the program that spells the same view today (its twin), and ran the twins on main 236252c0a and on
`origin/projection` 70b3ff74a with `RIG_PROJECTION=1`, under `RIG_SANITIZE=1`, and every accepted one also with
`--release` (all through `mete run`). I also built projection with the design's three grammar lines added
(nothing else) and ran `?match`/`?if`/`?loop` programs on that build. Programs and outputs:
`soundness-probes/` (top level and `r2`..`r5`, `rq`, `rq2`; outputs in `soundness-probes/out/`, one file per
probe, main and projection side by side).

## Verdict

**No High hole found.** For each of the three parts, every program I could build that would read freed or changed
memory is rejected today in its twin spelling, by the loan or lifetime check the design says it reuses. No form
allocates, clones, moves or grants write access implicitly, and no form changes evaluation order (the `?` places
no code; conditional made leaves are made and dropped only on their path, sanitizer-clean in both modes).
The argument in §4 ("no new kind of view, only new spellings") holds for every case I tried, **provided the
implementation desugars exactly to the twin**. The Medium items below are where the text is wrong or silent about
that desugaring, or about today's behaviour.

**Grammar: safe.** Nexus generates the parser with the three lines and reports no conflict (1114 rules, 2187
states vs 1111/2183; exit 0). As a control, adding `"?" operand:value` instead makes Nexus fail with an undeclared
conflict, so the check is live. The rewriter claim holds: `after_value` stays false after a prefix `?`
(src/rig.zig:1486), so `if` is the block IF. With the grammar alone, `?match` and `?if` already work through
Rule J (q1, q2, q4-q10 below).

## Attacks and results

Item 3 (`?if`/`?match`/`?loop`). Twins on both builds unless noted.

| attack | twin | result |
|---|---|---|
| arm/branch/loop-local leaf kept | b1, b2, b3, b9b (labeled `break $out ?t`), q4 | rejected: "`t` does not live long enough" |
| local that is a view of a branch local, so every leaf is established and needs no `?` | h1, h2, h4 | rejected, same error (the lifetime check, not the `?` rule, protects it) |
| `defer` in the arm/branch/loop body writes the leaf after the view is made | b11, b12, b13, b14, q8 | rejected: "cannot reassign `a` while a read view of it is still in use" |
| owner written after the kept view | b4, q6 | rejected; b4ok (write after last use) accepted |
| match payload binding of an owned subject, then subject reassigned | b5, q9 (`?match e` / `.v(s) => s`) | rejected (loan on `e`) |
| bare binding kept (for-use) | b5c, b7d | rejected: "`s` is for use ... write `?s`, or `match ?e`" |
| match on a made subject | b6 | rejected: `s` does not live long enough |
| `if o as x` header reads in place; kept `?x`; then `o = none` / new `o` | b7b, b7c, b7e, q5 | rejected (loan on `o`) |
| same, element of a List, then 4 pushes | b7f | rejected (loan on `xs`) |
| early `return` inside arms | b10 | accepted, correct, clean in both modes |
| `?if` without `else` | i1, q7 | rejected: "`if` used as a value requires an `else` branch" |
| made arm | q10 | rejected: view of the temporary `mk()` |

Item 2 (mixed `T`/`?T`/`!T` joins). The bare form is a type error today, so the twin is the written `?` form
(Rule J), which the design says the bare form lowers to.

| attack | twin | result |
|---|---|---|
| owner leaf moved in the join (`<b`), used | d1 | accepted on projection; `bee` then one `drop bee` at the statement's end, none at scope end (clean, both modes) |
| same, kept | d1b | rejected: view of the temporary `<b` |
| join read and owner leaf written/moved in the same call | d2, d2d (bare twins d2b, d2c) | rejected: "still used here, by the call" |
| returned view of a local leaf | g1 | rejected: "cannot return a view of `b`" |
| a leaf the `from` does not name | g2 | rejected (projection) |
| write-view leaf, then write through it | g3 | rejected (projection: "cannot assign to `w.name` while a read view of `w` is still in use"; main: `!P`/`P` incompatible) |
| join stored in a container, owner reassigned | g4c | rejected; bare `!xs.push(b)` into `List[?P]` asks for `?b` (g4, g4b) |

Item 4 (views of owned optionals). Twin of `?o ?? ?d` / `?(o?)` is `if ?o as x` with `x` / `?d`.

| attack | twin | result |
|---|---|---|
| `o = none`, new `o`, `<o` while the view lives | b8, c12, n3 | rejected |
| optional in a List, 3 pushes | c1, b7f | rejected (loan on `xs`) |
| optional in a Map value, 3 puts | c2 | rejected (loan on `m`) |
| write view `w: !H`, `reset(!w)` while `?w.o` view lives | c4 | rejected: "cannot change `w` while a read view of `w.o`" |
| handle `*H`: alias writes `h2.o = none` | c3, c3b, c3c | impossible: "cannot assign through a shared handle" (so §4's handle row has no aliasing hazard) |
| `defer o = none` in the branch that views `o` | b14 | rejected |
| view result through `from o`, caller sets `o = none` | c11 | rejected |
| returning a view of a local optional | c14 | rejected |
| bare `(o ?? d).name` used twice: does it move? | c6 | no: reads in place; `o`, `d` drop at scope end |
| made left `mk() ?? d`, used | e2 | `mk` once per call, `drop made` at the statement's end, clean |
| a `T!` held in a name (would make `catch` need the unwrap rule) | c7 | impossible: "fallible call ... must be wrapped" (the design's "a result is never a place" is right) |
| generic `o: ?(T?)`, bare `o ?? d` | c9, c9b | rejected: "`fun g[T]` copies a `T`: write `[T: Copy]`" |

## Medium: wrong or unclear about today's behaviour, or under-specified

1. **Nested optionals: the type is `?(R?)`, not `(?R)?`.** By the design's own rule, unwrapping one level of
   `?((R?)?)` gives a view of the inner optional. Today `if ?o as x` with `o: (R?)?` binds `x: ?R?` (c10), and a Map
   `get` of `R?` values gives the same (c2t). §4's row says `?o ?? x` gives `(?R)?` and "`none` at either level makes
   no view". The two types have different representations (`*const ?R` vs `?*const R`) and a different fallback
   (`none` is not a `?(R?)`). State it as `?(R?)`; the second unwrap gives `?R`.
2. **Handle leaves are not covered by the meet.** §2.1 meets `T`, `?T`, `!T`; §5.1 and §4 talk of "handle
   leaves". Today `?(a if c else h)` with `a: ?P`, `h: *P` is "incompatible types `?P` and `?*P`" on projection
   (d3). Say whether `*T` meets `?T` (reading a handle in place gives `?T`) or stays an error.
3. **Generic meet is unspecified for item 2, and contradictory for item 4.** For `a: ?T`, `b: T` in a generic
   body, `copies(T)` is `.depends`; §2.1 doesn't say which side the meet takes. §4's generic row says both
   "judged per instance" and "reported, as `fallbackCopy` does today". Per-instance typing would give one body
   two types (view in one instance, copy in another) and per-instance acceptance. Today's behaviour is the
   safe one and should be the rule: without `T: Copy`, a bare unwrap/join through a view is the
   "copies a `T`" error (c9), and with a `?` written it is always `?T` (Rule J already types `?(a if c else b)`
   as `?T` in a generic body: d4).
4. **The messages the tables promise are not today's.** `k = (o ?? d).name` (§2.3) and kept bare `x = o ?? d`
   today give two per-leaf errors, "`o` owns an `R?` ... write `<o`, `+o`, or `?o`" and the same for `d` (e5),
   not t3's join message, and the `?o` they suggest fails today. PR B has to route `??`/`catch` keeps through
   the join message for "No new message is needed" to be true.
5. **`?` over a plain `??`/join with an integer literal is rejected, a string literal is not.** `k = ?(x if c
   else 0)` is "a view of the temporary" (e4), but `?(s if c else "lit")` is accepted (g6, Static). So
   `k = ?(oi ?? 0)` stays rejected under the design ("always a view" with a written `?`), while §2.3 lists only
   `n = ?oi ?? 0` (a different program: the prefix `?` binds to `oi`). Add the row; it is safe, maybe surprising.
6. **Emit is not yet "the same Zig"; the walk misses `?match` nested in an arm.** With the grammar lines alone,
   the checker distributes, but emit treats `?match` as a view of a temporary: a `__rig_tmp` slot with a live
   flag and `rig.drop` (q1 vs m2: 12 diff lines; q2 vs m5: 8). It is harmless today: `rig.drop` is a no-op for
   view types (`needsDrop`), and a view held by value never has drop glue (`viewByValue`). But PR C's
   "byte-identical emit" gate is needed, not decorative. `tailSlot` stops at `(read (match))`, so
   `1 => ?match m ...` inside a `?match` is wrongly "a view of the temporary" (q11, a false rejection, whose
   message also prints the whole multi-line match). `?loop` needs PR C (q3).
7. **There are two leaf walks.** Distribution uses `Projection.partSlots`/`tailSlot` (blocks, `if`, `match`);
   the loan and keep checks use `sema.yieldedLeaves`/`eachTailPart` (also `??`, `catch`, `e?`, labeled
   statements, `raw` blocks, loop `break` values). §4(i) cites only the second. The PRs must keep the two equal,
   or extend `partSlots` from `valueParts`, and test the same leaf set both ways. A mismatch would not break
   safety, since the keep check still asks for any owner leaf it sees, but it would be a source of surprises.
8. **Small corrections.** §2.2 "`?loop` ... `break a`": `for`/`while` never give values (f2, f3), so `?loop` covers
   every value loop except a labeled one; say so. `?if` with no `else` is rejected by today's message (q7);
   say so. §2.1's "Today every such join is incompatible types" holds for the bare join only: a2, a5, d1 and g3
   are accepted on projection.

## Required cases for the builders (from the attacks above)

Each PR should carry, as permanent cases, the twin and the new spelling of: a branch-local kept leaf (b1/h1), a
`defer` writing the leaf (b11/q8), a header-bound `x` kept then `o = none` (b7b/q5), a List and a Map that
reallocate under an optional view (c1/c2), `reset(!w)` under `?w.o` (c4), a move leaf `<b` in a used and in a kept
join (d1/d1b), a made `catch` left that fails and succeeds in one used join (`mk(false)`/`mk(true)`; g7's program
is a type error today), and a made optional left of `??` with a view fallback (g8). Run each under
`RIG_SANITIZE=1` and `--release`, and diff the emit of each pair of spellings.
