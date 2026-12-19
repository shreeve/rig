# A loop's header temporary with no loan (#1594), 2026-12-19

**The hole.** A `for` over a part of a value that its header makes kept no
loan on that value: `for x in ?mk(v).arr` over plain data, and in a generic
body `for x in ?mkb(v).arr` or `for x in mkb(v).arr`. A view of an element
could therefore leave the loop. It could be kept past the loop, returned,
stored in a field or List the caller reaches, given to a `keeps` call, or
left with by `break`.

**How bad it was.** A returned or stored view read another frame's memory.
`return ?x`, after a call that reuses the stack, printed `10 10` in debug
and `16 4309487632` in `--release` where `6 106` was right.

**Where.**
- Affected: v0.7.5 for plain data (#1535), and v0.7.2 to v0.7.5 in a generic
  body (31f8c652c).
- Fixed in #1594; the public advisory is docs/advisories/2026-12-19-loop-temporary.md (#1597).
- The advisory's workaround holds on main: bind the value to a name first,
  `h = mk(v)`, then `for x in ?h.arr`.

## Cause

`lower.bindsInPlace` decides whether a loop binds its elements where they
stand (`|*x|`). It treats only one kind of source as the loop's own: a
header that sema marks `.taken`, or, with no header fact, a source with no
storage.

A part of a made value is held for the construct (`Header.held`, a hidden
var the checker keeps until the construct ends) only when the part is not
plain data. A plain-data or type-parameter part gets no such fact. It has
storage, so `bindsInPlace` bound it in place in the header's Zig
temporary. The ownership checker, though, tied that temporary's life to
`.held` alone, so the elements' views carried a loan on nothing.

Two changes meant to make the same program meet in this gap:
- #1535 widened in-place binding to plain data read through `?`;
- 31f8c652c bound a generic element in place.

Neither added a loan for the case where the source is a temporary rather
than a place. The fix (transfer.zig `holdLoopTemp`) gives such a loop the
same hidden var a held value gets: one rule, no new syntax. It is released
at the loop's head, so a holder still live on a next pass or after the loop
is rejected.

## Why the sanitizer missed it

The temporary lives on the stack, and the sanitizer watches only the heap.
Every probe of a view kept past the loop ran right in debug and
`--release` under `RIG_SANITIZE=1`. That covered loops in sequence with
temporaries of different sizes, nested blocks, and a `called` and an
inlined caller, because Zig keeps the slot until the function returns.
Only a view that left the frame read wrong values.

A clean sanitizer run is evidence of successful execution under the conditions tested. It is never proof of memory safety.

## Why the first grid missed the live failure

The first sweep covered every header (`for`, `match`, `if … as`, `matches`,
`while … as`) × read and write × concrete and generic × bare and `?`.
Each probe tested one thing: a view kept past the construct, read in the
same function. That shape found the hole, but it could never fail at run
time, because the frame was still live. It had no escape routes. The lead
asked for them and the `return` case followed: a live failure.

## The escape grid and the review

- **Escape grid** (held/escape_grid.py, 160 programs): 5 headers × 8
  escapes (return, a returned field, a field store, a push, a `keeps` call,
  a `break` value, a closure, kept), concrete and generic, `?` and bare.
  Each accepted program ran in debug and `--release` after a stack-reusing
  call.
  - On v0.7.5 there were 19 hits, all `for` loops; 12 read wrong values.
  - Every other header already copied or rejected.
  - #1594 rejects all 19.
- **Independent review** (REVIEW-1): 75 attacks written before reading the
  PR's tests.
  - It found no hole: 34 escapes main accepts, all rejected.
  - Finding 1: the first fix asked the holder's liveness at the end of the
    loop's body, so it rejected safe holders declared before the loop
    (used only inside it, reassigned after it, or in an enclosing loop's
    block). It now asks at the loop's head.
  - Finding 2: the hint to bind the value first was offered where it
    fails (an open `defer`, a taken `t`, a holder outside the loop's
    block).
- **Permanent cases:** test/rig/ownership-header-temp.rig.test holds the
  review's programs and the grid's 19. The compiler and the oracle agree on
  each.

## Lesson for compiler work

The compiler checks ownership and emits code from two separate decisions.
- Emit's decision: where a value lives (`bindsInPlace`, and the header
  facts).
- The checker's decision: what a view holds (loans).

This hole sat between them. Emit bound an element in place in a value the
checker never modeled. Any change that makes emit read a value where it
stands needs the matching loan in the same PR. Its review should ask, of
every place emit takes an address: what var does the checker hold for
this, and when does it end?

Tests for such a change need escape routes, not just uses, and must run
with a caller that reuses the stack. The oracle, a second checker written
from CORE, rejected every hit from the start: a prod-accepts/oracle-rejects
difference is a soundness lead until it is explained.
