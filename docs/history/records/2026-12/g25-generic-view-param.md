# A `T` read through a view of a generic parameter (g25), 2026-12-19

**The hole.** In a generic function, a `from` or `keeps` clause that left
out a parameter was not checked against a `T` read through a view of that
parameter, when the view reached the `T` through a local, a call or nested
holders.

The parameter could be by value (`mk: W[T]`) or a view (`mk: ?W[T]`). For
example:

```
fun pick[T: Copy](a: ?W[T], mk: W[T]) -> T? from a   # the T comes from mk
  o = R(r: ?mk)
  w = deep(?o)
  match w.o
    .some(x) => x
    .nothing => none
```

When `T` is a view type (`?String`, a slice), the `T` views what the
caller's argument views. The caller trusts the clause, so it can free that
argument while it still uses the result.

**How bad it was.**
- Every accepted program read freed memory, and the sanitizer stopped each
  debug run.
- In `--release`, a `?String` printed the bytes of a string allocated after
  the free (`XXX-…` where `two-…` was right). A slice printed stale values.

**Where.**
- Affected: 0.3.0 through 0.7.5. Older releases cannot compile the grid's
  programs (no `obj`).
- The public advisory is
  [docs/advisories/2026-12-19-generic-view-source.md](../../../advisories/2026-12-19-generic-view-source.md)
  (#1602).
- Its workaround holds on main: name every parameter the `T` can come from
  (`from a, mk`, `keeps a, mk`).
- `+x` is no workaround, because `+x` of a view `T` is still that view.

**Found by** the independent review of #1596, as its finding 2
(misc/agents/builder/076/item6/own/review/g25_view_param_indirect.rig).

## Cause

**The compiler.** In a generic body, the checker learns which parameters a
`T` may come from by marking each parameter whose loan the read value
carries (`generic.taintLoans`).
- A `T` read through `?mk` carries a loan on `mk`, so `mk` was marked.
- A `T` read through `w = deep(?o)`, with `o = R(r: ?mk)`, carries a loan
  on the local `o`, not on `mk`, so nothing was marked.
- The clause check then saw no `T` from `mk` and accepted the function.
- A plain field chain (`h3.r.r.r`) went through the same path until
  0.7.5, which is why 0.3.0–0.7.4 have 10 more hits than 0.7.5.

**The oracle.** `kinds.of` gave a generic type that holds a `T`, such as
`Opt[T]` or `W[T]`, no views, since the type itself is marked as holding
none.
- So the payload a match bound, and a by-value `mk: W[T]`, carried no loan.
- A `T` returned through them looked like it views nothing.
- The oracle accepted 44 of main's 58 hits. It rejected only the 14 stores
  through a view parameter (C6), and for a different reason.

The two checkers agreed on almost every hit. The difference report, which
lists only disagreements, never showed them.

## The fix

One rule: a `T` read through any view of a generic parameter carries that
parameter's loans, whether the parameter is by value or a view, and however
many locals, calls or holders the view passes through (CORE sentence 7).

- **Compiler** (`src/ownership/generic.zig`).
  - `taintLoans` sends a loan on a local to `taintHeld`.
  - `taintHeld` walks the locals that local's loans are on, each once, and
    marks every parameter the walk reaches.
  - Where the walk cannot be made (out of memory), it marks every
    parameter.
  - There is no depth limit, so depths 16, 17 and 20 are rejected as
    depth 1 is.
- **Oracle** (`test/oracle/kinds.zig`).
  - In a generic body, a type reaching a type parameter that may be a view
    holds views: not one bounded `Owned`, and not an associated type.
  - So the payload, the binding and a by-value parameter carry the caller's
    loan, and C6 rejects the clause.
- **Oracle** (`test/oracle/lower.zig`, first `ownedTypeVarValue`, now
  `madeOfTypeVars` and `Op.made`, below).
  - A `T` the body makes, a `+x` or a call's result, carries what its
    `T`s carried, and no loan on the place it was made from, as a
    `T: Copy` value already did. A generic body makes a `T` only from a
    `T`.
  - This keeps `+x` with `from a, mk` accepted, and a call's `T` result
    (`f(x)` of an owned closure `f: *fun(T) -> R`, `id(?item)`) carries
    no loan on the callee or the place it was given a view of.
  - It does not apply to a copy. A binding that sees a payload where it
    stands still points into that payload, and so does a copy of it. An
    example is `return v` of a `match lv.o` binding with `lv = ?l`,
    which C5 rejects (test/rig/ownership-oracle-returns.rig.test).
  - The suite caught both ways to get this wrong:
    - applied to every owning `T`, the stated C5 verdicts of those
      returns failed;
    - applied to the clone only, 5 programs the compiler accepts were
      rejected (an owned closure's `R`, a `K` from `id(?item)`).
  - A callee given a view of a place here makes a `T` that views that
    place only at an instance whose `T` holds such a view. The compiler
    rejects that instance, and the oracle abstains on it, as with the
    carve-out below.
- **Oracle, built-ins** (`untypedArgs`). A built-in called on a place
  whose views come only through type parameters stores there only what
  its signature gives as a `T`. So an argument of a view type of its own
  (`!xs.extend_from_bytes(s)` with `s: ?String`) is copied, not kept.
  A declared function, an API's method or a function value says what it
  keeps, and keeps that (`put[T: Sets](x: !T, t: ?String)` stays
  rejected).
- **Stated verdicts.** The 4 "oracle return of a bare local" tests
  (`s = <mk; return s` with `from d`) now state C6 instead of C5. Both
  hold, and the oracle meets C6 first, at the return.

- **Oracle** (`test/oracle/lower.zig` `typeVarStores`, `flow.zig`
  `callerLoans`).
  - A generic body's call whose every write place holds views only
    through type parameters (`!@vs[0]` of a `List[V]`) is flagged
    (`core.Op.caller_only`).
  - What such a call stores there carries only the caller's loans. Each
    loan on a place here stands for what that place holds.
  - This keeps the compiler's design for self's and locals' storage
    reached through a function value, which it checks at each instance
    and not in the body. Examples: `f(?s, !@vs[0])` with
    `f: ?sub(?String, !V)`, and `!@vs.push(f(?@ks[0]))`.
  - The compiler's error for that is "`Pairs[String, List[?String]]`
    cannot use `V = List[?String]`: the generic body passes …", and
    test/rig/ownership-generic.rig.test pins it.
  - Without the carve-out, the oracle's new views in `V` values rejected
    7 such bodies the compiler accepts: Pairs.upd ×4, Pair.upd,
    Pairs.mk, and poke. Those are the same 7 as #1596's oracle WIP.

- **Compiler, closures and locals stored** (`generic.genericStoreIn`).
  A store in what a parameter leads to (`dst: !List[T]`) of a value
  with a loan on a local stores each parameter that local views,
  through any number of locals (`h = R(r: mk)`): the same walk as
  `taintHeld` (`walkHeld`, shared). A closure made with a write capture
  stores each other capture's value there when it is made, as for any
  closure, so `g = |!dst, ?h| !dst.push(h.r.v)` stores `mk` in `dst`.
  The fresh review of #1604 found this route open (its F1, 6 programs
  accepted from 0.3.0 on, each reading freed memory); the oracle
  already rejected all 6.
  - Conservative, as for a closure without generics: what a closure
    may store is summarized where it is made, not by what its body
    does, so a closure that captures `?h` and `!dst` stores `mk` in
    `dst` even if it stores only `a.v` (pinned as rejected, beside the
    same body without generics, which is rejected the same way).
    Accepted: the same with `T: Owned`, a closure with no write
    capture, and a body without a closure that reads `h.r.n`.
- **Compiler, a closure given to a call** (`origins.keepsCallable`,
  `origins.callsForGeneric`). The view-route audit's closure family
  (F10) found the rest of the class open: a closure whose result is a
  `T`, called through a generic `call(?g)`, written inline as
  `call(|?h1| h1.r.v)`, or given to a callee that stores what it
  returns (`runStore(!d, ?g)`), and a callable parameter passed on
  (`call(fn)` with `fn: ?fun() -> T`). A call kept a callable argument
  only when its result's type may hold a view, which a `T` does not in
  a generic body, so the closure's captures were dropped. A callable
  whose result holds a type parameter is kept now, and its value joins
  the call's result as the callee's own value does for `g()`: the
  closure's own check (a body whose `T` is a read view) bounds what it
  gives, so it is not a view of the body's memory given to an instance
  (`requireCallable`), which would reject the safe full-clause programs
  (84 in F10).
  - Conservative, as `g()` already was and as the same body over
    `?String` is: a closure value carries every capture's loans, so a
    closure that also captures a holder of `p` gives a `T` counted as
    `p`'s even if it gives `a`'s; a view of a plain function value,
    `call(?fn)` of `fn: fun() -> T`, counts as a view of `fn` (over
    `?String`: "cannot return a view of `fn`"). Pinned as rejected.
- **Compiler, a function value given a write view parameter**
  (`types.viewsOwnedOrWritten`). Found while triaging the oracle's
  Trig differences: `fun go[T](w: !P, f: ?fun(!P) -> T) -> T` with
  `r = f(!w)`, then `w.name = ...` while `r` lives. At `go[?String]`
  with `f = nm` returning `?q.name`, `r` viewed the old name, which the
  write freed (main and v0.7.5 accept it; the sanitizer stops it). The
  instance requirement (`requireCallable`) covered a result given a view
  of memory the body owns, `!@` among it, but not a write view
  parameter, which is the caller's memory and which the body may write
  while the `T` lives. It counts now: `go[?String]` is refused,
  `go[String]` and `go[Int]` run (tests "write view parameter").
- **Compiler, a function value given a write view of a holder of a
  `K` beside a view of the body's memory** (`walkCallBody`, after
  `absorbThroughWrites`). Found through the oracle's rejection of Trig's
  `breadth_first_search_parallel_ex`: `prep(!lvl)` with
  `lvl = Lvl(ks: List(), src: ?jobs)`, then `level = swap(!lvl.ks,
  List())` and `jobs` dropped before `level` is read. At `K = ?String`
  a `prep` that pushes `?l.src[0].s` left `level` viewing freed bytes
  (v0.3.0 through main; sanitizer). `heldStore` let the write argument's
  own loans, on `jobs`, go into its `K`s untracked. Now a function value
  given a write view of a value of the body's that holds a type
  parameter's type, whose value carries a loan on memory the body owns,
  requires each instance's to hold no view (`requireCallable`), as SPEC
  "Generic bodies" says for a write view beside another view.
  `bf[?String, Node]` is refused; `String` and `Int` run; Trig's
  instances pass (emit-diff identical).
- **Oracle, a made value of type-parameter type**
  (`madeOfTypeVars`). A call's result or a `+x` whose type holds views
  only through type parameters (`T`, `List[N]`, `Visit[R]`), none an
  associated type, carries what the places it was made from hold as it
  is made, no loan on them, through a view or not (`Op.made`,
  `flow.callerLoans`); so does what is taken out of such a place
  (`swap`). A callee makes one that views such a place only at an
  instance the compiler refuses, and the oracle abstains on those
  instances; an associated type's item may view its base at any
  instance, which `itemInstance` checks. A function value's call stores
  none of its own loans in what it is given (SPEC §11 "Captures": a
  closure stores captured views only through what it captured to
  write). Without these the oracle rejected seven Trig bodies the
  compiler accepts (`for_each_ancestor_directory` and its three
  variants, `do_in_context`, the two BFS searches). A made value also gets no loan on
  a named write view it was reached through (`r = f(!lw)` of `lw = !w`),
  which had refused a later write of `w` at every instance (audit F11
  `local` at `String` and `Int`).
- **No dependency lost to an allocation failure.** `recordResult`,
  `recordStore` and `recordParamStore` set the parameter's bit even
  when the table of message positions cannot grow; only where the
  message points is lost. The walks that cannot be made take every
  parameter (`taintEveryParam`, `heldParams`).

**The compiler's hint** offers two fixes, the general one first: name
`mk` (`from a, mk`, `keeps a, mk`), or "if `T` never holds a view, add
`Owned` to its bounds: `[T: Clone + Owned]`".
- The second is offered only where it fixes the error: a result whose
  type holds views only through a type parameter (`T?`), or a store into
  a place whose type does (`List[T]`, `FnCtx.stored_viewing`).
- It names the one type parameter both the left-out parameter's type and
  the result's or destination's type reach: `B` for `p.second` of a
  `p: ?Pair[A, B]`, never `A`. Where there is not exactly one, it offers
  only the first fix. A first version named the first type parameter of
  the parameter's type (OpenCode's and the review's F2), and following
  it did not compile.
- Both compile where offered. On the 58 owned-`T` cases, naming `mk`
  builds all 58 and runs them right, and so does adding `Owned`, under
  the sanitizer and in `--release`. A caller whose `T` is `?String` is
  then rejected at the instance, as SPEC says (the extra `ownedview`
  cases).
- This follows SPEC "Generic bodies" (SPEC.md:4029–4042) and the Bounds
  table (SPEC.md:4253): in an instance a `T` may hold a view "unless its
  bounds give `Owned`", and with `Owned` neither counts.
- So the fix brings the compiler in line with SPEC's existing rule. It
  is not a new restriction.
- The two fixes are not interchangeable, and both are pinned:
  - a caller with `T = ?String` that keeps its strings alive builds with
    `from a, mk`;
  - with `T: Clone + Owned`, that caller is rejected.

### Why the carve-out is sound, and what the oracle does not check

What a place holds, when its views come only through type parameters, is
`T`s. A `T` views only what the caller's `T`s viewed, so the caller's loans
are all such a store can carry.

The one way around that is a callee that puts a view of a place here into
a `V`, such as a closure `|k, v| !v.push(k)` given `?s`. That can happen
only at an instance whose `V` holds such a view:
- the compiler rejects every such instance ("cannot use `V = …`");
- the oracle abstains on it, since it abstains on every generic instance
  at an owner or a view (`plainInstance`, "a generic instance at an owner
  or a view"), as it did before this change.

So the carve-out never makes the oracle accept an unsafe instance.
- **The unsafe instances are pinned.** test/rig/ownership-generic.rig.test
  (6) and test/rig/emit-generic.rig.test (`poke`) pin each of the 7 with
  the compiler's error and two oracle lines: `# oracle: <body> accept`
  and `# oracle: main unknown`. An `unknown` that turns into a verdict
  fails the run (`checkStated`, which now takes `unknown`).
- **The safe instances are pinned too.** The same bodies at a `V` that
  holds no view (`List[Int]`, `Int`) are in
  test/rig/ownership-generic-held.rig.test. Both checkers accept them,
  and each prints the right value in debug and `--release`.

**Stated limitation:** the oracle does not model instance checks
(`plainInstance` abstains), so the oracle does not verify the compiler's
instance rejections. Per-instance checking through summaries is logged as
a project after 0.7.6.

### Why the oracle's owned-`T` rule is sound for a view `T`

The rule does not drop a loan; it substitutes one. `finish` marks a loan on
a local as not kept by such a var. The flow's `take` then replaces that loan
with what the local holds, and repeats until every loan is kept or the
caller's (core.Func.keeps, flow.zig `take`).

So a `+x` read through `w = deep(?o)` carries, in place of the loan on `o`,
what `o` holds: the loan on `mk` (`o = R(r: ?mk)`), and in turn the
caller's loan on `mk`. That is what CORE says a view `T` carries. C6 then
rejects a clause without `mk` and accepts one with it.

The substitution is wrong only for a value that points into the local itself
rather than at what the local holds. A `+x` of a `T` cannot do that:
- The body cannot write a view of its own places as a `T`. `?o` is an
  `?R[U]`, never a `T`, since the body does not know what `T` is.
- Every `T` it has came from a `T`: a parameter, a `T` read out of one, a
  call's `T` result, or `+` of a `T`. Each of those views only what the
  first `T` viewed, which is the caller's.
- A binding that sees a payload where it stands (`.some(x)` under
  `match w.o`), and any copy of it, is a view of that payload and points
  into it. It keeps the rule it had, and `ownedTypeVarValue` leaves it out
  (`core.Var.made_t` marks only a clone or a call's result).

The rule is about where a `T` points, not about whether it holds views.
- **An owned wrapper with view contents.** In
  `obj Hold` / `s: ?String`, passed as an owned `T: Clone`, the contents
  are views. A clone's `s` still views the caller's string, and the
  caller's loan stays on the value.
- **Tests.** The review's cases (cases-extra/ in the sweep folder) pin this:
  - a `Hold` returned, pushed or stored through `mk` with `mk` left out is
    rejected;
  - the return with `from a, mk` runs right (a by-value `mk` cannot be
    named in `keeps`, so push and store have no named form);
  - `T: Clone + Owned`, whose instances hold no view, is accepted with
    `mk` left out and `+x` returned, and runs right;
  - that bound at a caller whose `T` is `?String` is rejected
    ("`pick[?String]` cannot use `T = ?String`").

## The sweep

**The grid.** misc/agents/builder/076/item6/g25/ has gen.py, sweep.sh,
one.sh and the dated results-2026-12-19/. It holds 360 programs:

- **Routes:** a direct `?mk`, `idv(?mk)`, a holder's field, a holder
  through a call, two calls, nested holders at depths 1, 3, 15, 16, 17 and
  20 (also through a moved local), and field chains and `idv` chains at
  depths 3 and 16.
- **Exits:** return, push to a `keeps` List, store into a `keeps` holder,
  and a view return of an owned `T`.
- **Types of `T`:** `?String`, `[]Int` and `String`.
- **Parameters:** by value and a view.
- **Shapes:** 210 unsafe ones, and 150 safe neighbours that read the same
  route through `a`.
- **Runs:** each accepted program ran under `RIG_SANITIZE=1` and in
  `--release`, after a call that reuses the stack and a fresh
  allocation.

| version | unsafe accepted | misrun |
|---|---|---|
| main (a3415225f), 0.7.5 | 58 | 58 |
| 0.7.4, 0.7.3, 0.7.2, 0.7.1, 0.7.0, 0.6.0, 0.4.0, 0.3.0 | 68 | 68 |
| the fix | 0 | - |

- **Main's 58:**
  - by value: `?String` return 8, slice return 8;
  - view parameter: return, push and store, 14 each.
- **The owned `T`:** no hit.
- **The fix:**
  - the compiler and the oracle reject all 68, plus the 58 `+x` spellings
    (workaround-20261219/clone/);
  - the 75 safe neighbours main accepted are still accepted, and print the
    same output;
  - the 75 main rejected are rejected with the same messages.

**The review's extra checks** (gen_extra.py, cases-extra/, 158 programs):
- chains of 16, 17 and 32 locals for `from` and `keeps`. Nested holder
  types stop at 24 levels, so depth 32 goes through a recursive
  `obj N[U]` instead;
- the `Hold` wrapper, the `Owned` control and the `?String` caller above.
- The fix rejects all 93 unsafe ones and accepts 45 safe ones, each run
  right. The other 20 safe ones (push and store at depths 16, 17 and 32)
  are rejected on main too, for a reason of their own ("cannot drop
  `s2`").

**The view-route audit's deep copies** (076/audit/gen.py, F1): `fun
f[T: Copy](a: ?W[T], p: ?W[T]) -> T from a` copies its result out of `p`
through a local holder and a generic call chain (`deep(?h1).v`) at
depths 1, 3, 16 and 17. Main accepted all 8 with a view `T` (`?String`,
or a holder of one), and both builds printed freed bytes; main's oracle
rejected them (C6), a DIFF no test held. The fix rejects all 8 in both
checkers, and the `Int` instance too; naming `p` builds it and runs it
right.

**The view-route audit's closure family** (076/audit/gen.py, F10, 2,250
programs, expectations written before the runs): a closure reading a
`T` through a captured holder chain (depths 1, 3, 16, 17), `deep`
calls, a List of views, or an owned closure; the `T` returned, stored
through a write parameter or `!@`, or stored by the closure through a
captured `!d` or `!@`; called at once, after a loop, through `call(?g)`
or `run(?g)`, or inline. Main accepted 420 unsafe ones, the first gated
head (d9efbbef7) 294, the closure-store fix 126 (every route through
`call`, `run` or inline). With the callable fix: 0 unsafe accepted, 0
safe rejected (1,690 rejected as expected, 560 accepted), and every
accepted program prints right in debug and `--release` and is clean
under the sanitizer. The oracle gives no wrong verdict on F10: it
rejects 510 and abstains on or skips the rest; it also rejects the 112
`Int`-instance stores main's oracle accepted. The whole audit (4,331
programs) at this head: the F1-F9 findings are those of d9efbbef7 (4
Cell/Signal, 12 match-arm false rejects, 2 wrong sites), none new.

**Two shapes the grid had missed**, each with a family whose expectations
were written from CORE before its run: F11 (40 programs, a function value
given a write view parameter) and F12 (8, a write view of a holder of a
`K` beside a view of the body's memory). On main, 11 of their 17 unsafe
programs are accepted, and 7 of those abort under the sanitizer. In the
final audit (4,379 programs, c8406e6e1), F10, F11 and F12 have 0 unsafe
accepts. Their 8 false rejects are the instance rules' documented
conservatism: F11 `nowrite`/`selfnowrite` at view instances, and F12
`view`/`nothing` in the safe order. The F1 deep copies are 256 of 256
rejected, and F2-F9 are unchanged.

**Trig** had one body on the route: `breadth_first_search_parallel_ex`
(core/bfs.rig) stores in `visited` nodes that `neighbors_of(?jobs, j,
neighbors)` got by calling `neighbors`, which a direct `neighbors(n)`
in that body would already have kept; its clause becomes `keeps
neighbors, get_key`, which checks on main too. With it, emit-diff
against e74c0e3b5 is identical (40 programs, 1,425 files).

**Pinned:** test/rig/ownership-generic-held.rig.test, 480 cases: 277
`fail` (the 68 hits, the 58 `+x` spellings, the 93 extra, the audit's 8
and their 4 `Int` instances, the review's 6 closure stores and 8
neighbours, 7 hint cases, 20 F10 routes (a callable parameter passed on among them),
5 documented rejections) and 203 `test` (the 75 safe neighbours, the 58
named owned `T`s, the 45 safe extra, the 6 safe instances, the 4 named
`Int` copies, the 7 hints applied, 8 safe F10 neighbours). The oracle's rejections of them are in
test/oracle/rejections.

**The allowlists.** The oracle now rejects 42 bodies the compiler
rejected alone, so they leave test/oracle/differences (all `ref-gap`,
most of them "a generic body tracks no view in a value of a type
parameter's type") and join test/oracle/rejections, with the new file's
178. No difference was added.

## The final review (12-21)

An independent review wrote 180 programs, then 254 (37 unsafe programs
for C1 and C2 with a safe twin each), from CORE and the SPEC alone. On
7d061094a the compiler accepted 38 unsafe ones, each a freed read under
the sanitizer. All were in the PR's own classes:

- **C1, a callable view beside a write view.** `prep(!ks, ?g)` with
  `g = |?t| t` and `ks: List[K]`. The loans of a function value passed
  to a call were treated as its own, not as views the call is given
  (`heldStore`). But what a function value gives may view what it
  captured. So a passed function value's loans on memory the body owns
  now count as views beside the write view. The same holds for a
  declared call that keeps such a view in the body's own `K` holder
  (`rn.go(prep, !ks, ?g)` with `keeps g`): each instance's `K` must hold
  no view (`NoLoanHome.kept`, checked at the instance, never as a bound).
- **C2, a function-value call inside a closure.** `g = |?mk, ?t| mk(t)`,
  then `g()`. A closure body is checked as the instance whose type
  parameters are read views, so its `K` result never looked like a
  generic value, and neither instance rule fired. The call in a closure
  now needs the same plain instance as the call outside it.
- **M1, the oracle.** Its exemption assumed the compiler refuses every
  unsafe instance, so it accepted C1 and C2 too. The oracle now checks a
  generic body again at an instance whose type arguments may hold views
  (`viewFinding`, `Lowerer.strict`). There a `T` carries the loans of
  what it was made or stored from, and the carve-outs (`typeVarOnly`,
  `typeVarHolds`, `closureCallerOnly`) are off. Its keep table still
  treats a loan on a whole place whose type holds a type parameter
  (`h1: R[W[T]]`, a closure over `T`s) as standing for what that place
  holds. **Stated limitation:** that misses an instance whose `T` views
  such a place itself (`T = ?R[...]` of the body's own `R`), which the
  compiler's rules refuse anyway (a view of the body's memory given to a
  function value). It rejects all 37 widened unsafe programs except b10, b13, b16,
  b19 and b20, where it abstains or rejects the body. It rejects none of the
  safe twins the compiler accepts.
- **L2, over-broad rejections.** The result rule's write-view-parameter
  route (`r = f(w)` with `w: !P`, `T = ?String`) now asks only of a body
  that writes through a write view parameter, or hands one on, anywhere
  in it (`FnCtx.writes_param`, noted where a write or a write view is
  checked). A closure's deferred requirements wait for the enclosing
  body. So o06 and o11 (callbacks that only read) are accepted. Every
  write route stays rejected: assignment, compound assignment, a
  closure's write capture, `defer`, `put(!w)`, a local write view, a
  read closure then a write (audit family F15). The check is
  flow-insensitive: a write before the call also counts (F15 `before`,
  a documented rejection).
- **L1, `S.Item`.** The oracle misses g25 through an associated type
  `S.Item` (also on main). This is logged for 0.7.7.

## The second final review (12-21)

The re-review at 85790a0be found the reviewer's whole corpus closed and
the L2 narrowing holding against 10 fresh write routes, but two new
holes in the same classes. Each was accepted there, on main and on
0.7.5, and read freed memory under the sanitizer:

- **N1, a view of a write view parameter beside.** `prep(!ks, ?w.name)`,
  then `w.name = …`, then `shw(?ks)`. The beside rule asked only for
  views of memory the body owns. A loan on what a write view parameter
  sees was recorded as that parameter's store and never required. The
  body can change that memory while `ks` holds the view. Such a loan is
  now required of each instance, deferred as the L2 result route is: it
  applies if the body writes through a write view parameter anywhere
  (`requireWritten`, `WrittenReq.in_result`). A read view parameter
  beside stays accepted, as the body cannot change it.
- **N2, a result that holds a view of its own beside a `K`.**
  `mk: ?fun(?String) -> Pr[K]` with `obj Pr[K] (s: ?String, k: K)`, then
  `mk(?t).k` returned. The result rule fired only where the result type
  is a type parameter, or holds one with no view (`genericType`). It now
  fires wherever the result carries a type parameter the call makes,
  not one it views (`sema.carriesUnownedParam`, which stops at a view
  type: `?H[K]`'s `K` is what it views). This covers a field of a field,
  a `List[K]` or `K?` beside a view, several results (`-> (K, ?String)`,
  whose parts `requireCallable` now walks one by one), a variant arm, a
  generic method body, a function value a generic holder keeps, and a
  chain of generic bodies. The closure guard is the same predicate.
- **The oracle** abstained on m01–m03: in its strict check a `T` copied
  out of a value kept no loan. A `T` copied out of what a call made now
  keeps the loans on places whose type has no type parameter, as a `T`
  the call made does. It rejects m01–m03, N1 and most of the boundary
  programs. It still abstains on a few (a `T` read through a `List[K]`
  field, a generic method body, a chain, a kept function value), where
  the compiler rejects.

## The third review (12-21)

The re-review at 00e3ef8be found N1 and N2 closed for their whole
classes (28 fresh boundary attacks). It found one more hole, Q1, which
is on main, 0.7.5 and 0.7.4 too:

- **Q1, a bound API method's result.** `m.make(?t)` with `api Maker`
  declaring `type Item` and `fun make(?@, s: ?String) -> Item from s`.
  At `M = Mv`, whose `make` returns `s` itself (`Item = ?String`), the
  result views the body local `t`, which the body returned. The result
  rules asked only of a function value's call. Now a call through an API
  whose result carries a type parameter or an associated type the call
  makes (`sema.carriesUnownedParam`), given a view of memory the body
  owns, is required of each instance, as a function value's result is
  (`requireApiResult`, `PlainRequirement.api`). The requirement is on
  the parameter whose instance gives the type: an associated type's base
  (`M` of `M.Item`). An instance is refused where that type, at its
  arguments, can hold a view (`M.Item = ?String`), though the argument
  itself (`Mv`) holds none. A view of a write view parameter is deferred
  as before. This covers a method on `@` of a generic type, an API built
  on another, a chain of generic bodies, a closure, a result holding the
  item beside a view, and the static form `Maker.make(?m, ?t)`, where
  every argument counts (it had gone the function value's way, whose
  requirement landed on `M.Item` itself, which no instance checks).
- **A function value giving an associated type** (found attacking Q1;
  a12). `f: ?fun(?String) -> M.Item`, called with `?t`: N2's rule
  recorded its requirement on the associated type's symbol, never on
  `M`, and the instance check skipped an argument (`Mv`) that holds no
  view. A requirement reaching an associated type is now on its base
  and checked at every instance (`PlainRequirement.assoc`); so are
  `List[M.Item]` results (a14).
- **The oracle** checked an instance at an owner (`bf[Mv]`) by the
  signature alone. An instance whose associated type may hold a view is
  now checked as a view instance (`viewFinding`), and in that strict
  check an associated type's value may hold a view, as a type
  parameter's does.
- **R1, an API default method** (the fourth review, fam4/r06). `fun
  dflt(?@) -> Item from @` makes `t` and returns `@make(?t)`; at a `Dv`
  whose `Item` is a `?String`, the call `d.dflt()` returns a view of the
  freed `t` (main, 0.7.5 and 0.7.4 accept it). A default's body is
  checked once over its API's `Self`, and its requirement, recorded on
  `Self` with the method's position, was read only at calls of a
  generic type's methods. Now each place the program reaches a default
  (`sema.BodyReach`: a call on a type, a static call, a call from a
  generic body or a generic type's method, made concrete at its
  instances) answers it with that type's associated types
  (`generic.checkDefaults`); one over a generic body's own parameters
  is required of that body in turn. A type that gives its own `dflt`,
  or whose `Item` owns what it holds, is accepted. The oracle checks a
  default at each call that reaches it at a type whose associated type
  may hold a view, as a view instance (`defaultCall`), and under
  `strict` an unbounded associated type's value may hold a view.
  `checkDefaults` reads only a reach of an API's own method: a generic
  type's method that calls an API method (`Box[Mv].get`) is
  `checkMethodCalls`'s, and was reported twice before that (the first
  full core after the fix caught it, in "q1 a method on self").
- **tools/generic-diff.py, tightened.** An instance error excuses a
  flagged copy only when the wrapper's own call is refused at the copy's
  instance (`bf[?String]`), or, for a copy refused only as it makes
  another generic's view instance, at that one; the wrappers come before
  the program, so the instance check says the instance at their calls.
  The tool also copies API default bodies, at each plain object that
  takes the default; such a copy is excused only when a wrapper that
  calls the default on the object is refused there. A copy refused for
  no store is no longer excused by the store test: the empty set of
  stores passed it, so any wrapper error, even one in the wrapper's own
  signature, excused the copy (pre-existing; now `excused()`, checked
  by `--self-test` in cli.generic_diff). That fix surfaced 42 copies
  the empty set had hidden, and two more tool bugs: a store into `@`
  never matched STORE, and a wrapper passed a by-value parameter
  without `<`, so its only error was its own. With both fixed, 34
  remain, each concrete-stricter and listed in test/oracle/generic-diff:
  31 `pick` copies, which take a value read out of a holder as viewing
  the holder, and 3 that check a `$plain(T)` branch a view instance
  does not compile. Each runs sanitizer-clean at its view instance in
  debug and release, or is refused as written at the caller and runs
  clean in the safe order; none is a hole.
- **Oracle gaps, listed as such** (`ref-gap` in test/oracle/differences):
  a01, a04, a06 and a14 are use-after-frees the oracle does not find.
- **Documented conservatism.** A body that uses the method's result
  only inside itself (a11, printed there) is refused at a view
  instance all the same, as for a function value's result (L2).
- **p09s, documented.** The beside rule's write check is
  flow-insensitive, as L2's is. A body that writes through the write
  view parameter only after the value that holds the views is done
  (`n = ks.len`, then `w.n = 2`) is still refused at a view instance.

## Lessons

1. **Agreement with the oracle can't catch a gap both share.** The oracle
   is a second checker written from CORE. Its difference report shows only
   where the two disagree. Here both accepted the same 44 programs, so the
   report was empty while the hole was open.
2. **Generic view routes need a sweep against CORE's own rules.** Each
   generic route by which a view can carry a `T` out (holders, calls,
   depth, by-value and view parameters, return, push and store) needs a
   program whose verdict comes from CORE, run in debug and `--release`
   with a caller that reuses the stack. Checking a route against the
   oracle's verdict is not enough.
