# Independent safety review: Rig 0.7.5 candidate (gate-075, 2e675d4e9)

Binaries: built from the candidate 2e675d4e9 (src/ identical to 2c2b377e5). All probes ran through `ripsaw run -l rig:check`.
HOLE count: **0**. Rig accepted no unsafe program in about 15,700 checks.

## Method
Each probe is generated as a set: an unsafe program (`chg`: change `xs`; `mov`: `eat_xs(<xs)`; `drop`: `xs` declared
in an inner block with `keep` outside it; `ret`: return a view of a local) and an `ok` control with the same body
and the use moved ahead of the change. A rejection counts only when the control was accepted. That way a rejection
for spelling (unused `vw`, a missing `?`) is not counted as evidence. For the brief's shapes, every unsafe program
whose control was accepted was rejected by the loan check ("cannot change/move `xs` while a read view…", "dropped
here … while a read view", "cannot return a view of `xs`").

## Family 1: SOUND
**Mechanism (desugaring, then ordinary loan flow):**
1. `src/rig.zig:7950-7956`: the chain source is bound to a hidden var. A place gets `chain_source = ?root`, so
   `vw[0..]` becomes `?vw[0..]`. A made value (call, array, sigil) is kept as written.
2. The elements are produced in two ways. In the reversed and index-keeping paths, `elem()` (`rig.zig:7547`)
   builds `?chain_source[i]`. In the forward path, `for chain_item in chain_source` runs through `bindLoopElems`
   (`transfer.zig:4547-4560`): for a read-view source (`through_read`, 4556), the element loans are
   `viewOn(source)`, which are the loans the view holds.
3. Consumers: `find`, `min`, `max`, `min_by` and `max_by` over elements with no `map` keep an index
   (`keepsIndex`, `lowerFindIndex` 8147, `lowerPeelIndex`). The result is `?chain_source[best]` (`indexResult`
   8163-8167), and it is broken out of a `while true`. With `map`, the result is the closure's result, which carries
   its argument's loans (sentence 7; `transfer.zig` ~2806, `carryResult`).
4. Slices and views: `walkView`/`walkElems` (`transfer.zig:1590-1700`) and `viewOn` (1749). A view of a read-view
   var carries what that var holds (`.read_view => held`). A view of a write-view var carries a deref loan plus
   what it holds. `throughReadView`/`walkThroughView` (`origins.zig:148, 221`) give `?s[i]` of a slice the slice's
   loans.
5. CORE basis: sentence 4 (`CORE.md:396`, "what is read from an established read view is one too … element, or
   slice of it … a call's read-view result") and sentence 6 (the place stays read-only until the last use of every
   view, wherever it went).

None of these steps depends on which consumer ends the chain. Every consumer reduces to an index, a loop element,
or a call result, and all three carry the source loans.

**Probes:** a grid of 7,000 programs. Ten sources (`vw[0..]`, `vw[1..]`, `?vw[0..]`, `vw[0..2]`, `?vw[1..][0..]`,
`?pass_xs(vw)[0..]`, `pass_xs(vw)[1..]`, `vw`, `xs[0..]`, `?xs[1..]`) × 19 consumers (find, min, max, min_by,
max_by, reverse/take/skip/filter/map combinations, `?? d`) and 13 `for` chains (reverse, enumerate over reverse,
zip either side, reverse+zip) × keep `v0`/`?v0` × chg/mov/drop/ret. All 903 valid bodies were rejected in every
unsafe form.

Hand-written variants, all rejected: a closure capturing the element; a closure storing `q` through a captured
`!h` or `!l` (its own rule rejects it); an object field; an enum payload; a push into `List[?String]`; reduce;
collect, including reverse and map; a view-returning key in `min_by`; zip's second source from another List;
zip+map; a loop-carried keep; `break v0`; a task `f(v0)&`; returning a view of a parameter or of an owned
parameter; generic helpers; nested chains; `List[List[String]]`; `Map.values()`; write-view sources `?hw[0..]`;
a repointed `vw`; a slice bound first; a `defer`; `while … as`; temporaries made in the header (`mkxs()[0..]…`,
`pass_xs(?mkxs())…`).

## Family 2: SOUND
**Mechanism:**
- For a call subject, `walkSubject` (`transfer.zig:4030-4036`) takes the subject as a value no var holds: `via =
  viewed`, and the value is the call result carrying `?xs`'s loan (sentence 7).
- `bindPattern` (4108-4112) gives the rest `scrut_value.loans ∪ info.rest`. `bindPayload` (4155-4180) then gives
  it `scrut_value.loans` when there is no root. When there is a root (`match hw` / `?hw` / `!xs`), the rest gets a
  loan on the root, a deref loan for a local write view, plus the root's flows when the subject is viewed or reads
  a view.
- The rest's type is `[]T`, or `![]T` under a writing match (`check/patterns.zig:990`). `?r[i]` then goes through
  `throughReadView` → `walkThroughView`, which gives r's loans. Under `![]T` it goes through `viewVar`/`viewOn`,
  which gives the deref loan plus r's loans.
- Arm-copied subjects (slice subjects such as `pass_xs(vw)[0..]` and `?hw[1..]`) get `arm_view` (`patterns.zig:995`)
  and a loan on a hidden arm var (`transfer.zig:4185-4195`). Keeping anything from them past the match is
  rejected, which is conservative.

**Probes:** a grid of about 14,500 programs. 15 subjects (`pass_xs(?xs)`, `pass_xs(xs)`, `pass_xs(vw)`,
`?pass_xs(vw)`, `pass_xs(pass_xs(…))`, `pass_xs(?hw)`, `hw`, `?hw`, `vw`, `?vw`, `xs`, `?xs`, slice subjects) ×
patterns `[_, ..r]`, `[_, ..r, _]`, `[..r, _]`, guarded × uses `?r[0]`, `?r[r.len-1]`, `?r[0][1..]`, `?r[0..][0]`,
`?r[1..][0]`, `.trim()`, `r.max_by`, `r.reverse().find` × nested rest, `match ?r`, `for z in r`, `match r[0]`,
`matches`, match as a value. All 1,015 valid bodies were rejected in every unsafe form.

Hand-written variants, all rejected: `pass_xss` with nested rests and `?r[0][1]`; a generic `pass[T]`; two-argument
`pick` (changing the second list); `wpass(!xs)`; an object field and a `?HL` accessor; an enum payload, then a rest;
a task; a closure; a loop; `while … matches`; a rest kept in a `[]String` var; a fixed array; return from an arm;
a write view `hw` scoped inside a block (`match hw`, `?hw`, `!hw`, `wpass(!hw)`, `!hw[0..]`, `!xs[1..]`) with
`keep` outside, then changing `xs` or returning. The scoped `hw` has the controls accepted and every unsafe form
rejected, so the loans on `xs` survive the end of `hw`'s scope.

## Item 3 (`vs: List[?String]`, `for v0 in vs`, `keep = v0`, `vs` reassigned): SOUND
An element that holds a read view is copied (`transfer.zig:1603`). The copy carries the loans `vs` holds (the loans
`!vs.push(?t[2..])` stored, which are on `t`), not a loan on `vs`. CORE `CORE.md:694`: "a view reached through a
read view that a value holds counts as that view, not as a view of the holder". `keep` views `t`'s bytes, and `t`
lives unchanged, so reassigning `vs` is safe.

Variants rejected: changing, reassigning, moving or dropping `t` (two scopes); returning; whole `?t`; a field
`H.hv`; `?v0`; `?v0[1..]`; `match vs`; a task; `chg_vs(!vs)`, then changing `t`; a loop rebuilding `vs` over `t`
then `u`; through `w = !vs`.

Variants accepted: base, field, `?v0` with `vs` reassigned, task (`<k` before `clr`), whole `?t`, and
`?v0[1..]`. Each was run with `RIG_SANITIZE=1` and `--release` after `smash()` (recursion over a 32-Int array, then
64 heap Strings). All printed the correct text: "pha beta…", "alpha beta…", "ha beta…".

## Limits
Two shapes went unprobed: alternative slice patterns (`[_, ..r] | [..r]`) and a slice pattern nested in a variant
payload. Both fail to parse in this candidate. Rejections are taken as evidence only alongside an accepted control.
I did not prove the general liveness engine itself (`live.zig`). The argument relies on it extending a view var's
loans while a loan on that var is live, and the scoped-`hw` probes support that.
