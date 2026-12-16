# Checking a subtree more than once: every site, bounded or exponential

Investigated on origin/main c74b92752.
No source was changed. Timings come from the plain-main binary
(`rig check`, wall time, Mac). The Mac's load average was
8 to 10 during the runs, so read the times as about ±30%. The counts come
from the instrumented `bin/rig` with `RIG_LAMBDA_PROBE=1`: **L** is the number
of closure-body checks (`LAMBDA` lines) and **SQ** is the number of
`FlowCheck.synthQuiet` calls. The counts are exact. `rig check --time`
separated the typecheck phase from the ownership phase.

Probes: `probes/gen2.py SHAPE DEPTH OUTDIR` and `probes/run2.sh RIG SHAPE MAXDEPTH`.
Each run stops after the first depth that takes more than 3 s.

## Summary

**Exponential, found here** (not in the brief's established list). "No closure" means the growth needs no closure:

| # | Site | Re-checks | Factor/level | Closure needed? | Probe |
|---|---|---|---|---|---|
| E1 | `StdFormCheck.closureType`, stdforms.zig:5505–5509 (quiet plain, then quiet failing) + the call's aloud check. Callers: `par.map`/`par.each`/… `parFunction` 5437, `task.isolate` 4967, `task.select` arms `armResult` 5321, `par … cost:` `costClosure` 4722 | closure body | **2x**; **3x** when the body uses `!` | yes | parmap, parmapf, isolate, isolatef |
| E2 | `closureErrors`, stdforms.zig:5535–5537 (error path: 2 more quiet checks + 1 aloud, after closureType's 2) | closure body | **5x**, error path only | yes | parmaperr |
| E3 | `reduceFunction`, stdforms.zig:3576/3578 → `lambdaErrorsQuietly` 4234, when the body uses `!` | closure body | **3x** (2x without `!` was already known) | yes | reducef |
| E4 | `ViewCheck.plainArgValue`, views.zig:1779: an `if`/`match`/`??`/`catch`/block/loop passed bare to a `?T` parameter of plain data is checked quietly, then aloud (views.zig:1849) | the whole argument | **2x** | **no** | plainarg, plainargq, plainargm, plainargc |
| E5 | `ViewCheck.viewedTempLiteral`, views.zig:2020 then 2026: an array literal viewed as a `[]T` argument | the whole literal | **2x** | **no** | slicelit, slicelitc |
| E6 | `ExprCheck` `catch` whose value is dropped, expr.zig:1899 (quiet) then 1905 (aloud); the non-void branch adds `joinFallback` | the handler (a block may hold more statements) | **2x** | **no** | catchblk |
| E7 | `StmtCheck.inferredArray`, stmt.zig:660 (quiet) then the binding's aloud check (stmt.zig:802): `a: [_]T = v` with `v` not an array literal | the value | **2x** | no, but nesting needs a block, here a closure | inferarr |
| E8 | `Projection.madeBase`, projection.zig:391 (quiet), reached from flow.zig:374 (`if e as x`), flow.zig:663 (`for` header), flow.zig:1581 (read `match`): a header subject that is part of a value made there (`pr(...).o`, `pr(...).xs`) | the subject | **2x** | no, but nesting needs a block, here a closure | ifas, forpart |
| E9 | Chain root, checked quietly by `tableRoot` (stdforms.zig:3622→3770), `chainSource`→`synthSource` (3649→3980), and `chainTypes`→`chainSourceItem`→`synthSource` (4147), then aloud, before and after the rewrite | the chain's root | **3x** (root a call) / **6x** (root an array literal) | **no** | chainrootcall, chainroot |
| E10 | ownership: a `defer` body is walked where it is written (`walkDefer`, ownership/exits.zig:156) and again at each exit that runs it (`runDefers`→`checkDeferBody`, exits.zig:229). Inside a deferred body, jumps skip defers (exits.zig:239), so a nested level runs once at the write and once at its scope end | `defer` body | **2x** per `defer` nested in a `defer` body (1+exits at the top level) | **no** | deferdefer, deferblk, deferic |

**Exponential, re-measured from the brief's established list** (for the record):
- generic call with a closure, calls.zig:3965 `viewedLambdaType`, then the contextual check: 2x. Shapes argg2 (two closure arguments), ownedg (`*|x|` owned closure) and arggerr (error path through `lambdaLeftUnbound`, calls.zig:4239) are all 2x.
- `??` and closure, expr.zig:1723 `fallbackGives` (cache reset per closure body, closures.zig:94): 2x to 3x (fbfb 2x). The same holds for `catch` as a fallback (catchfb 3x, which shares `fallbackGives`).

**Bounded** (linear or quadratic in depth, or only one extra check on an error path):
- `checkUnderMark`, typecheck.zig:2618: a statement is checked again after each rewrite (byte strings, owned strings, prelude calls, makers, chains, groups/spreads). The rewrite is durable (`pauseTrail`), so a nested statement is rewritten once and later passes do not rewrite it. Additive. Measured indirectly: chainbody, minby and reducestart are quadratic.
- `elaborateFor` (flow.zig:1042), `tableLoop` (flow.zig:700–712), `countedLoop` (flow.zig:1150): a durable rewrite, then one more check. forslice is quadratic.
- `checkFor` slice source, flow.zig:681: `synthQuiet(object)` once. Quadratic, because of the iterator rewrite (forslice).
- `chainFnResult`, stdforms.zig:4191: the stage closure is checked quietly, then inlined by the rewrite and checked once. Quadratic (chainbody, minby).
- `argFound`/`synthLeaves`, calls.zig:4082/4111: cached per node in `arg_types`. A closure body does not clear the cache. Only `checkUnderMark` clears it, when `rewrites_open == 0`. A leaf argument is not cached, but a leaf is cheap.
- reduce's start, stdforms.zig:3733: quadratic (reducestart). take/skip count, stdforms.zig:4105: linear (takecount). Range bound, stdforms.zig:4153: linear (rangechain).
- `handleWritable`, stmt.zig:1337: only a place (a name, field or index path).
- `implicitSelfOf`, views.zig:2927: guarded by `typeOf(object) orelse`.
- `typeParamResult` "beside", stdforms.zig:3070: a method call on an unbounded `T` is rejected before the check reaches it (probe tparam: SQ=0, linear).
- spread place, stdforms.zig:403: only a place.
- `unusedChain`, stdforms.zig:3907: error path, one extra quiet check of the root.
- `ownReverse` (3757), `entriesRoot` (3797), Map/Set root (3635): one extra quiet check of the root each. They add to E9's factor only when a chain has a `reverse` stage, an `.items()` root, or a table root.
- `reversedBound`, flow.zig:614/617: error path (`0..n.reverse()`).
- ownership `walkLoop`, ownership/transfer.zig:4409: linear for nested `for`/`while`, with moves and with closures (nestfor, nestwhile, forclos to depth 24, ~15 ms). The INTERNALS fix holds. An inner loop inside an outer loop's fixpoint is quiet and skips its own final walk (4440).
- ownership `defer` re-walk per exit without nesting: (1 + exits) × body, linear (deferfor, deferplain).
- ownership `walkItemInstances`, ownership/generic.zig:461: one more walk per associated type of a generic function; functions do not nest.
- ownership `checkMethodCalls` fixpoint, generic.zig:300: over requirements, monotone.
- OwnerWalker `copies`, check/generics.zig:259: one walk with a saturating multiply.
- `match` arms holding closures (matchic) and ternaries holding closures (ternc): linear.
- Error-path quiet checks that run once, with no aloud check after: expr.zig:571, 576, 585; stmt.zig:411, 716; typecheck.zig:2012, 2018; calls.zig:1081, 1085, 1089, 1566, 1573, 1582; stdforms.zig:578.

## Full site table

Columns:
- **Subtree**: what is checked again.
- **Times**: checks per visit.
- **Cache**: whether a cache bounds it, and whether a closure breaks that cache.
- **Nests**: whether the subtree can hold the same site or a closure body.

| Site | Subtree | Times | Cache | Nests | Verdict |
|---|---|---|---|---|---|
| flow.zig:30 `synthQuiet` / :43 `beginQuiet` | (mechanism) | — | — | — | — |
| typecheck.zig:2618 `checkUnderMark` | statement | 1 + rounds | the rewrite is durable | yes | bounded (additive) |
| typecheck.zig:2012, 2018 spread operand | operand | 1 quiet, after an error | — | — | error path, bounded |
| expr.zig:571/576/585 misplaced `as`/spread | operand | 1 quiet, after an error | — | — | error path, bounded |
| expr.zig:1723 `fallbackGives` (`??`, `catch`) | fallback | quiet + aloud | `Fallbacks` by node; reset per closure body (closures.zig:94) and in checkUnderMark | yes | exponential 2–3x with closures (known) |
| expr.zig:1899 dropped `catch` handler | handler | quiet + aloud (+fallbackGives when non-void) | none | yes (block handler) | **exponential 2x, no closure (E6)** |
| stmt.zig:411 destructure non-results | value | 1 quiet, after an error | — | — | error path |
| stmt.zig:660 `inferredArray` | value | quiet + aloud | none | yes | **exponential 2x (E7)** |
| stmt.zig:716 `(q, r) = …` | rhs | 1 quiet, after an error | — | — | error path |
| stmt.zig:1337 `handleWritable` | place | quiet + aloud | — | no (place) | bounded |
| calls.zig:1081–1089 compile-time call fallback | args | 1 quiet, after an error | — | — | error path |
| calls.zig:1566/1573/1582 index errors | index | 1 quiet, after an error | — | — | error path |
| calls.zig:3965 `viewedLambdaType` | closure | quiet + aloud | none | yes | exponential 2x (known) |
| calls.zig:4082–4111 `argFound`/`synthLeaves` | argument | quiet once + aloud | `arg_types` by node; not reset by closures | yes | bounded |
| calls.zig:4239 `lambdaLeftUnbound` | closure | aloud in place of the contextual check | — | yes | 2x on the error path (arggerr) |
| flow.zig:614/617 `reversedBound` | bound, `.reverse()` | 1–2 quiet | — | rare | error path |
| flow.zig:678–712 `for`: slice object quiet, table-loop rewrite | source | 1 quiet + rewrite | rewrite durable | yes | bounded (quadratic, forslice) |
| flow.zig:1042 `elaborateFor` | `for` → `while` | rollback + 1 | rewrite durable | yes | bounded |
| flow.zig:374/663/1581 → projection.zig:391 `madeBase` | header subject | quiet + aloud | none | yes | **exponential 2x (E8)** |
| views.zig:1779 `plainArgValue` | branchy argument to `?T` | quiet + aloud | none | yes | **exponential 2x, no closure (E4)** |
| views.zig:2020 `viewedTempLiteral` | array literal to `[]T` | quiet + aloud | none | yes | **exponential 2x, no closure (E5)** |
| views.zig:2927 `implicitSelfOf` | range object | quiet only if untyped | `typeOf` | — | bounded |
| stdforms.zig:403 spread in generic construct | place | 1 quiet | — | no | bounded |
| stdforms.zig:578 `checkFormatArg` kwarg | value | 1 quiet, after an error | — | — | error path |
| stdforms.zig:3070 `typeParamResult` beside | other operand | quiet + aloud | — | would nest, but unreachable (unbounded `T` method rejected earlier) | bounded in practice |
| stdforms.zig:3576/3578 + 4234 `reduceFunction` | closure | quiet plain (+ quiet failing) + aloud | none | yes | exponential 2x (known) / **3x with `!` (E3)** |
| stdforms.zig:3622/3635/3649/3757/3770/3797/3980/4147 chain root (`tableRoot`, `chainSource`, `synthSource`, `chainSourceItem`, `ownReverse`, `entriesRoot`) | root | 3+ quiet + aloud, per pass | none | yes | **exponential 3x / 6x, no closure (E9)** |
| stdforms.zig:3733 reduce start | start | quiet + aloud | rewrite | yes | bounded (quadratic) |
| stdforms.zig:3907 `unusedChain` | root | 1 quiet, on an error | — | — | error path |
| stdforms.zig:4105 take/skip count | count | quiet + aloud | rewrite | yes | bounded (linear) |
| stdforms.zig:4153 range bound | bound | quiet + aloud | rewrite | yes | bounded (linear) |
| stdforms.zig:4191 `chainFnResult` | stage closure | quiet, then inlined by the rewrite | rewrite | yes | bounded (quadratic) |
| stdforms.zig:4199 `chainFnResult` non-closure | function value | 1 quiet | — | rarely | bounded |
| stdforms.zig:5505 `closureType` (via 5543 `closureQuietly`) | closure | quiet plain (+ quiet failing) + aloud | none | yes | **exponential 2x / 3x with `!` (E1)** |
| stdforms.zig:5535 `closureErrors` | closure | 2 more quiet + aloud | none | yes | **exponential 5x, error path (E2)** |
| ownership/transfer.zig:4409 `walkLoop` | loop body | rounds; no final walk when nested in a fixpoint | — | yes | bounded (linear) |
| ownership/exits.zig:156 + 229 `walkDefer` + `runDefers` | `defer` body | 1 + exits | none | yes (a `defer` in a `defer` body, or a closure in one) | **exponential 2x (E10)** |
| ownership/generic.zig:461 `walkItemInstances` | function body | 1 + associated types | — | no | bounded |
| ownership/generic.zig:300 `checkMethodCalls` | requirements | fixpoint | monotone | — | bounded |
| check/generics.zig:259 OwnerWalker `copies` | — | 1 walk | — | — | bounded |

## Probe results (rig-main, wall seconds; L/SQ from the probe build)

Each row shows the last depths before 3 s and the growth per level.

| Probe | Shape at depth k (Int expression unless noted) | Result |
|---|---|---|
| parmap | `par.map(?[1, 2], \|x\| x + E(k-1)).len` | L = 2^(k+1)−2; d17 0.39, d18 0.78, d19 2.1, d20 4.0 s → **2x** |
| parmapf | same, body `fl(x)! + …`, in a fallible fn | L = 3,12,39,…,265719 (×3); d11 0.55, d12 1.68, d13 5.0 → **3x** |
| isolate | `(task.isolate(\|\| 1 + E) catch 0)` | L ×2, SQ ×2; d19 0.99, d20 1.75, d21 3.6 → **2x** |
| isolatef | `task.isolate(\|\| fl(1)! + E)` | L ×3; d11 0.35, d12 1.07, d13 3.3 → **3x** |
| reducef | `[1, 2].reduce(0, \|a, x\| a + fl(x)! + E)!` | L ×3; d11 0.59, d12 1.93, d13 6.1 → **3x** |
| parmaperr | parmap with a type error at the leaf | L = 5,30,155,780,… (×5); d8 0.41, d9 2.3, d10 10.3 → **5x** |
| plainarg | `rf(E if n > 0 else 0)`, `fun rf(p: ?Int)` | L = 0, SQ = 2^k−1; d18 0.56, d19 1.15, d20 2.2, d21 4.3 → **2x, no closure** |
| plainargq | `rf(oi(E) ?? 0)` | SQ ×2; d18 0.84, d19 1.8, d20 3.2 → **2x** |
| plainargm | `rf(oi(n) ?? E)` | SQ ×2; d16 0.63, d17 1.5, d18 3.2 → **2x** |
| plainargc | `rf(apply(\|b\| b + E, 1) if … else 0)` | L ×2; d17 1.05, d18 2.2 → **2x** |
| slicelit | `sl([E, 2])`, `fun sl(xs: []Int)` | SQ = 2^k−1; d19 0.60, d20 1.0, d21 2.0, d22 4.4 → **2x, no closure** |
| slicelitc | `sl([apply(\|b\| b + E, 1), 2])` | L ×2; d18 1.1, d19 2.2, d20 4.2 → **2x** |
| chainroot | `[E, 2].map(\|x\| x + 1).sum()` | L 2,10,49,269,1570,9352,56015 (×6), SQ ×6; d7 0.11, d8 0.66, d9 3.5 → **6x, no closure** |
| chainrootcall | `two(E).map(\|x\| x + 1).sum()` | SQ = 3,12,39,…,265719 (×3); d11 0.34, d12 1.06, d13 2.9, d14 8.0 → **3x** |
| catchfb | `(fl(n) catch (\|+n, a\| (fl(a) catch E))(n))` | L ×3; d11 0.40, d12 1.3, d13 4.9 → **3x** |
| catchblk | statement `fl(1) catch \|e\|` whose block handler holds the next level | L = 0, SQ = 2^k−1; d18 0.60, d19 1.19, d20 2.6, d21 5.4 → **2x, no closure** |
| inferarr | `a: [_]Int = two((\|\| <next level> 1)())` | L ×2; d18 1.1, d19 2.5, d20 4.7 → **2x** |
| ifas | `if pr((\|\| <next level> 1)()).o as y` | L ×2; d18 1.2, d19 2.4, d20 5.1 → **2x** |
| forpart | `for w in pr((\|\| <next level> 1)()).xs` | L ×2; d18 1.2, d19 2.4, d20 5.0 → **2x** |
| argg2 | `ap2(\|b\| b + E, \|c\| c, 1)` | L = 2^(k+2)−4; d18 0.99, d19 2.05, d20 4.1 → 2x |
| ownedg | `apo(*\|b\| b + E, 1)` | L ×2; d19 1.35, d20 3.0, d21 7.1 → 2x |
| arggerr | `ap(\|b\| b + E, 1)`, leaf `true` | L ×2 → 2x |
| fbfb | `(oi(n) ?? (\|+n, a\| a + E)(n))` | L ×2 → 2x |
| deferdefer | `defer` block holding the next level's `defer` (no loop, no closure) | ownership; d19 0.67, d20 1.28, d21 2.5, d22 5.1 → **2x** |
| deferblk | `defer` block → `for` with continue/break → next level | ownership 855 ms of 859 at d13; d12 0.57, d13 0.97, d14 2.2, d15 4.5 → **2x** |
| deferic | `defer (\|+n\| <next level> … return if …)()` | ownership 575 ms of 577 at d16; d15 0.20, d16 0.51, d17 0.85, d18 2.5 → **~2x** |
| minby | `([1, 2].min_by(\|y\| y + E) ?? 0)` | L = k(k+3)/2: 2,5,9,…,324 at d24 (0.017 s) → bounded |
| chainbody | `[1, 2].map(\|x\| x + E).sum()` | L quadratic, 324 at d24 → bounded |
| reducestart | `[1, 2].reduce(E, \|a, x\| a + x)` | L = k(k+1), 600 at d24 → bounded |
| takecount | `[1, 2, 3].take(E).count()` | SQ = 4k → linear |
| rangechain | `(0..E).map(\|x\| x).sum()` | L = k+1 → linear |
| forslice | `for w in pr((\|\| …)()).xs[0..2]` (rejected by ownership, the typecheck path holds) | L = k(k+2) → quadratic |
| ternc, matchic | closure in a ternary branch; `match` arm holding a closure | L = k → linear |
| nestfor, nestwhile, forclos | nested `for` and `while` with a String reassigned and moved, closures in bodies | ~15 ms at d24 → linear |
| deferfor, deferplain | `defer` + `continue`/`break`/`return` in nested loops and ifs | ~15 ms at d24 → linear |
| tparam | `x.m() + (…)` on an unbounded `T` | rejected before the check; ~15 ms → n/a |

`--time` split at the depths where a run takes about 0.7 s: typecheck is the whole cost for plainarg, slicelit, chainroot, catchblk, ifas and inferarr (≥99%); ownership is the whole cost for deferblk and deferic.

## Notes for a fix

- E4, E5, E6, E7, E8 and E9 need no closure. They are the same pattern as `argType`: a quiet check made only to learn a type, followed by the aloud check. A per-node cache of the quiet type, like `arg_types` or `Fallbacks` (keyed by node id, cleared where `checkUnderMark` rolls back), would bound each of them. For E9, the three quiet checks of the root in one `chainCall` (`tableRoot`, `chainSource`, `chainSourceItem`) could share a single result.
- E1/E3 stack with the brief's 2x sites: a `par.map` closure whose body has `!` and also passes a closure to a generic is 3 × 2 = 6x per level.
- E10 is in ownership: a `defer` body walked where it is written and again at its scope end. Walking a nested `defer`'s body only at the exits, or skipping the at-write walk inside a deferred body (`in_defer`), would make it linear.
