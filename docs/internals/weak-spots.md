# Weak spots

Where the compiler's soundness work is not finished: areas reviewers keep
finding problems in, items held for a prerequisite, and questions for the
design owner. Change these areas carefully, and run the suite after. The
restructuring that removed most earlier bugs is in
[the consolidation](../history/records/revamp/consolidation.md). The ownership rules are
in [CORE](../CORE.md), and [HANDOFF](../../HANDOFF.md) says where the work
stands.

## Areas that need care

Reviewers keep finding problems in these areas. Change them carefully,
and run the suite after.

- **Statement temporaries** (Core §3). A header whose subject makes a
  temporary and reaches a place outside it binds the place's own: emit
  points at it (`lower.headerPoints`, the storage fact `header_value`
  held by pointer). One that reaches no place copies a value made in the
  header (`copiesHeader`, the storage fact `header_copy`) and is
  rejected, unless it takes its subject or binds plain data of a value
  made there. Tests: the cases `header points through temporary`,
  `header temporary points`, `header branch points`, and
  `header temporary rejected` of `test/rig/ownership-header.rig.test`.
  - *Resolved:* a place inside a view of a value the header
    makes (`id(?mk()).e`, `(?mk()).e`, `idh(?mkh()).xs`) lives in the
    header's own temporary, so the header copies it and stays rejected;
    pointing there would read the temporary after the header drops it.
    Tests: the `sema` unit test "storage: a header points at a place its
    temporaries reach, never into one" and the case
    `header place inside temporary` of `test/rig/ownership-header.rig.test`.
- **Payload views.** A read match's binding that is no plain data views
  the subject where emit matches it (`lower.matchesInPlace`: a place,
  a held part, a view a call returns, a value branching over views,
  through temporaries or a guard), so a view of it carries the subject's
  loan past the arm. Where a read match matches a copy, such a binding
  is usable within its arm only (`SymbolFlags.arm_view`); every such
  subject with a header temporary is also rejected (`lower.Lowerer.headerCopy`).
  Tests: the cases `match payload view outlives arm` and
  `match payload view escapes` of `test/rig/ownership-match.rig.test`.
  - *Resolved:* a generic read view a field or an element holds
    on the subject's path (`match w.r`, `match arr[1]`) is reached in
    place, `rig.viewedPtr(T, &w.r).*`, never through a `rig.viewed`
    copy whose payload a pointer would outlive. Tests:
    `test/cli/emit_shapes.sh` (no `&rig.viewed(` and no switch on a
    `rig.viewed(` copy), the cases `generic view field subject` and
    `generic view field guard` of `test/rig/emit-generic.rig.test`, and the
    escape, `generic view field escape` of `test/rig/ownership-generic.rig.test`.
- **Addresses of Zig rvalues.** `emitLeafPtr`'s `&@as(T, value)` and a
  temporary array passed to a call as a view are the storage fact `zig_temp`. Emit
  still takes the address of two kinds of Zig rvalue no fact names: a
  `?@` method on a made value no slot keeps, or on a branching value
  with a made leaf, and labeled value blocks' yields (docs/internals/INTERNALS.md,
  Emit, "Addresses of Zig temporaries"). They are latent: the checker
  keeps each view within its statement, and Zig keeps the rvalue's slot
  today. Next: make the chokepoint structural, so every `&` and `|*x|`
  targets a place, a slot, or fact-named storage whose `life` the
  chokepoint checks.
- **What a view could hold:** `carry` and `sema.viewReach`, and `?String`
  values in Cells, generics, and closures.
- **What a `^T` does not yet forward:** a box reaches its value's fields
  and methods, and gives its views, but `xs[i]`, `?xs[a..b]`, `for x in
  xs`, `==`, and arithmetic on a boxed array, List, or number name the
  box and are rejected; a box has an `unbox` of its own that hides a
  value's method of that name. A generic body cannot reach through a
  `^T` of a handle either (it cannot call a method of `T`), so the box
  and handle stacking rule is checked at generic instances only in
  fields and signatures.
- **Evaluation order versus what is emitted:** call arguments, and
  `print` and `String(...)` arguments. Assignments share one recorded
  order (`lir.SetOrder`).
- **`defer`/`errdefer` at exits,** owners behind `Cell`, `^T`, and
  `*T`, and generic instances.
- **Too strict: a `return` out of a loop over part of a temporary, after
  a `defer` that writes what the temporary views.** With `defer
  change(!x)` before `for q in mk(?x).v.xs`, `return mk(?x).get() + q`
  in the body is rejected with "cannot change `x` while a read view of
  it is still in use", though the temporary would be dropped before the
  `defer` runs. Leave the loop by `break` and return after it.
- **Review findings not fixed:**
  - A write-view local a payload view came through cannot be
    re-pointed while the view lives (`review-b4b-2-p43` of
    test/rig/probes-18.rig.test). This is CORE's rule, not an
    over-rejection: a view reached through the write view a binding
    holds counts as a view of the binding too (sentence 7). The
    reviews' other over-rejections there (`p22`, `p24`, `p25`) are
    fixed and accepted.
  - An operator, generic inference, and a binding with no type read a
    read view of a scalar as the value (`readsAsValue`), but keep a read
    view of a plain object, array, or optional as the view: copying
    those out there would change the type of accepted programs
    (`x = r` with `r: ?Point` binds a `?Point`). Where a type is
    expected, every value that copies is copied out (`sema.copies`).
  - A write view re-pointed while a closure holds what it saw
    (`f = |!w| w += 10`, then `w = !n`): the compiler rejects it, and
    the oracle accepts it, as the `known:` case `last use of a write
    view re-pointed while a closure holds what it saw` of
    test/rig/ownership-last-use.rig.test says Rig should (the closure's
    capture views `m`, what `w` saw); `test/oracle/differences` lists it
    `prod-strict`. (A `?@` result reaching an owned field beside a held
    view, once listed here with it, the oracle rejects: the case `self
    view result reaching an owned field beside a held view` of
    test/rig/ownership-self.rig.test.)
  - A generic body that returns a view of a local through a payload
    built with its type spelled (`return Opt[?T].some(v: v)`, `v` a
    match binding seen in place over `lv = ?l`): the compiler stops it
    at sema, and the oracle, given it with `--sema` only, abstains
    ("an expression without a type": sema gives the spelled callee
    `Opt[?T]` no type), so it is unknown, neither accepted nor
    rejected. The other shapes of the reviews of #1534 (L2) and #1587
    are C5 by `bareView` (test/rig/ownership-oracle-returns.rig.test).
  - A value of a user generic type at an owner or a view (`W[String]`,
    `W[?String]`): the oracle abstains (`plainInstance` in
    test/oracle/lower.zig, "a generic instance at an owner or a view"),
    so such a function is unknown, neither accepted nor rejected (`show`
    in the case `oracle return beside a local the by-value parameter
    moved into, at a view instance` of
    test/rig/ownership-oracle-returns.rig.test, at `W[?String]`).
    The compiler checks each instance where it is made.
  - A generic loop over a `?` view of a value its header makes, used only
    inside the loop (`for x in ?mkb(v).arr` / `k = ?x`, `_ = x`, or
    `k = +x`): the compiler accepts it, safely, since emit keeps the
    header's temporary alive through the `for`; CORE ("A view of a value
    made in the header is rejected") and the oracle reject it (C5). The
    deciding code is src/check/flow.zig, near line 807; ACCEPTANCE §7's
    last box holds the fix, and `test/oracle/differences` names the
    cases (g_q_body, g_q_plain, g_q_copy) in a comment.
    (The oracle's entry loan for a by-value generic parameter's values,
    once open here, is closed: #1604's made-value rule rejects what
    #1596 rejects, with C6.)
  - `bin/rig-oracle` in a worktree goes stale; `test/rig.rip` rebuilds it,
    so rebuild before using it by hand.

## Held, each waiting on the change named

- **Whole-program parameter summaries** (CORE §9, *planned*): a generic
  `Holder[?String]` built from literals is still rejected.
- **Field-precise re-pointing:** its own round (decision 1d): what a
  var holds is still per var, so re-pointing `p.v` keeps the old view's
  loans while `p` lives.
- **Branching values viewed implicitly:** a bare `a if c else b` passed
  where a `?T` goes, as to `xs.contains` or `sort.search`, is a type
  mismatch, where a bare name or literal becomes a view; `?(a if c else b)`
  makes one. Decide whether implicit views extend to branching values.
- **`into` for stores, function-type `from`, and path tokens:** Core
  changes, each its own reviewed change.

## Also open

- A header that copies a value made in it: what the header temporaries
  rule leaves.
- The structural address chokepoint (see "Addresses of Zig rvalues").
- The held items, as their prerequisites land.

## Open questions

These belong to the design owner.

- **A branching self:** a pointer per leaf (built) or a rejection?
- **Clone limits:** are the missing clones of a type from another
  module, or one holding a `Signal`, rules or gaps?

Settled and built: field-disjoint loans (CORE sentence 5 and §5, "A field
is a place of its own"). The other three rules the Core left open are
decided and built (CORE sentences 1, 6, and 7): a call's result that
holds no write view leaves a write argument read-only, and that
argument's write view ends as the call returns; dropping a container of
views uses them only through a `drop` body; a bare name or place only
reads, so `x = h.w`, like `x = w`, of a `!Int` copies the Int. An
object of `?String` values is a view, as CORE §1 says, and never plain
data; a `Cell` or `Signal` still holds one, since it copies and its
only views are `?String`s. Field-precise re-pointing waits for its own round.
