# Nested closures check in exponential time: root cause, lesson, fixes

SCOUT row 29. Investigated on origin/main c74b92752, Mac, ReleaseSafe build (the
default `zig build`). Nothing was committed. The scratch patch used as proof is
`probe-memo.patch` in this folder. The other-sites survey is `CLOSURES-sites.md`, and
item 2 is in `NESTED-VARIANTS.md`.

## The architectural lesson (stands on its own)

**What happened.** Rig's type checker is bidirectional, and in about fifteen
places it checks a subtree *speculatively* before checking it for real. It
checks a closure literal quietly to learn the type of its result, which lets it
infer a generic call's `T`. It checks a `??` fallback quietly to learn its type
before checking it against the type it is wanted as. It tries a `par.map` or
`reduce` closure as one that cannot fail, then as one that can. Each site on its
own costs a constant factor (2 or 3). The sites **compose
multiplicatively**: a subtree under d speculative ancestors is checked
k₁·k₂·…·k_d times. So closures nested d deep inside generic calls cost 2^d, and
inside fallbacks 3^d or 6^d. No single site looks wrong. The blow-up exists only
in how the sites compose.

**Why it could not simply be cached.** Speculation was built by *rollback*, not
by *purity*. A quiet check runs the full, effectful checker and then undoes what
it recorded (`SemContext.rollback`). Reusing its result is only correct if the
check is a function of a small, explicit key, and in Rig it is not:

1. **Ambient context.** `Checker.expect` is an implicit context of 67 fields on
   the checker object (typecheck.zig:697). It is not reset when checking enters
   a closure body. Measured: when the same closure is checked speculatively and
   then for real, 7 fields differ (`result_expected`, `fn_tail`, `fn_ret`,
   `viewed_temp`, `viewed_callable`, `view_arg`, `slot`). So no key made of
   (node, parameter types, result type, captures) is *provably* complete.
2. **History-dependent diagnostics.** Errors are deduplicated through global
   sets such as `uncaptured_reported` (expr.zig:301-307). A quiet check's error
   count therefore depends on what was reported earlier. A memo keyed on the
   inputs gave wrong answers on 2 of 400 fuzzed *rejected* programs until it was
   restricted to programs with no diagnostics yet.
3. **Mutation of shared tables.** A closure's parameter types are written into
   the symbol table on each check (closures.zig:159).

**The patches made it worse in one place.** The caches added later to cut the
cost are keyed by *node only*: `arg_types` (calls.zig:4092) and `Fallbacks`
(typecheck.zig:674). A node-only key is wrong whenever the same node is checked
under different contexts, and speculation does exactly that.
- `Fallbacks` avoids the error by clearing itself at every closure body
  (closures.zig:86). That clearing is what leaves closures exponential.
- `arg_types` does not clear, and it **miscompiles**. Here `g`'s parameter is
  first checked with no type and then with `String`, and the cached argument
  type from the first check is reused:

  ```rig
  fun ap3[T, U](g: ?fun(T) -> U, f: ?fun(Int) -> T, x: Int) -> U
    g(f(x))
  fun id[V](v: V) -> V
    v
  ...
  r = ap3(|c| id(c.len + 1), |b| String("q"), n)
  ```

  `rig check` accepts this program, and `rig run` fails with "internal error:
  cannot emit this expression (sema should have rejected it)". This is a new
  finding (probe `stale-argtypes-ice.rig`; also `id(c * 2)` with Int). Giving
  each closure body its own `arg_types` makes all three variants run correctly.
  This was proven with the probe flag `RIG_ARGTYPES_SCOPED`.

**What a future design should do.**
- **Typing is a pure function of explicit inputs.** "Type of node N under
  context C" is a function whose result can be memoized by (N, hash(C)). C holds
  the expected type, the parameter types and the captured names' types: nothing
  ambient. Diagnostics and facts are *outputs* collected once, after the types
  are fixed. They are never side effects that speculation must undo.
- **Infer generics by unification in one pass.** Check a closure argument once,
  against a result type that is an inference variable (`?T`), then solve. Never
  "check it to learn its type, then check it again". Fallibility should also be
  found in one pass, not by trying the closure both ways.
- **Pass expression context as arguments, and reset it at every function and
  closure boundary.** A body's check must not see its caller's expression flags.
- **No node-only caches.** Key every cache by node and context, or scope it to
  the context it was computed in.
- **No speculation-visible global state.** Diagnostic deduplication happens when
  output is emitted, never in sets that quiet passes read.
- **A budget test.** In self-check builds, assert that each node is typed O(1)
  times per context. Keep depth-24 performance tests for each construct (generic
  argument, fallback, std forms, chains, `defer`). The same pattern also shows up
  in ownership: a `defer` body is walked where it is written and again at every
  exit, so nested `defer`s cost 2^d (CLOSURES-sites.md E10).

## 1. Reproduction and growth (Mac, plain main)

Probes: `probes/gen.py SHAPE DEPTH OUT` and `probes/run.sh RIG SHAPE MAX`. The
times are `rig check` wall seconds; the load average was 5–10, so read them as
±30%. The counts are exact closure-body checks from the instrumented build
(`RIG_LAMBDA_PROBE=1`).

| Shape (level k wraps level k−1) | Growth | Wall times | Checks of the level-k closure |
|---|---|---|---|
| `argg`: `ap(\|b\| <next>, x)`, where `fun ap[T](f: ?fun(Int) -> T, x: Int) -> T` | **2×** | d18 0.58, d19 1.17, d20 2.51, d21 4.83 | 2^k: 1 quiet inference check + 1 real check, per check of its parent |
| `argg2`: two closure arguments to a generic call | **2×** | d19 1.95, d20 3.89 | 2^k each |
| `ownedg`: `apo(*\|b\| <next>, x)` | **2×** | d20 2.64, d21 5.43 | 2^k |
| `reduce`: `[1,2].reduce(0, \|a, x\| a + x + <next>)` | **2×** | d19 1.85, d20 3.54 | 2^k (`lambdaErrorsQuietly` + real check) |
| `fb` (lm12): `oi(n) ?? (\|+n, a\| oi(a) ?? (<next>))(n)` | **3×** | d11 0.39, d12 1.19, d13 3.97 | 2·3^(k−1) |
| `fbg`: a closure in `??`, passed to a generic call | **6×** | d6 0.10, d7 0.55, d8 3.22 | 2·6^(k−1) |
| Controls: closure argument to a non-generic function, immediately called closures, nested `??` without closures, nested generic calls without closures, `[1,2].map(\|x\| …).sum()` | linear | about 0.012 s at d30 | — |

The std-form shapes from CLOSURES-sites.md are also exponential: `par.map`, `task.isolate`
and `task.select` arms at 2× (3× when the body uses `!`), and 5× on the error
path.

## 2. Root cause, precisely

**Generic call with a closure argument (2× per level).**
1. Inference: `inferBindings` (calls.zig:3791) collects closure arguments and,
   in its progress loop (calls.zig:3888), calls `viewedLambdaType`
   (calls.zig:3946). That function checks the closure body quietly:
   `beginQuiet`, then `checkLambdaGiven`, then `endQuiet`, with rollback
   (calls.zig:3965-3969; flow.zig:42-55). Its result type binds `T`.
2. Real check: the call's arguments are then checked against the substituted
   parameter type, and the `.lambda` case of the contextual check (views.zig:3716,
   3724 `viewedLambda`, 3739 `ownedClosure`) checks the same body again with
   `checkLambda`.
3. `checkLambdaGiven` (closures.zig:80) has no cache. Each of the two walks of
   the parent re-runs steps 1 and 2 for every child, so the level-k body is
   walked 2^k times. The counter trace for argg at depth 4 is 8/4/2/1 quiet plus
   8/4/2/1 real walks, innermost first.

**A closure inside a `??` fallback (3× per level in lm12).**
- `synthCoalesce` (expr.zig:1676) learns the fallback's type through
  `fallbackGives` (expr.zig:1720), which calls `synthQuiet`, then checks the
  fallback for real (expr.zig:1713).
- The per-form cache `Fallbacks` (typecheck.zig:674) saves one of the four walks
  across the two nested `??` forms of each level (3 instead of 4).
- Each closure body resets that cache (closures.zig:84-92, by design: "a
  closure's parameters may take other types each time"), so the factor restarts
  at every level. `fbg` multiplies both mechanisms (2 × 3 = 6).

**Proof by fix.** The probe patch does two things:
- it gives each closure body a clean `expect` (keeping `under_poison`);
- it memoizes *quiet* closure checks by (node, expected type, given parameter
  types, `fails`, the outer captured names' types, `under_poison`). It stores
  only checks that made no diagnostics, uses entries only while the program has
  no diagnostics, and clears them at each function body and at each rewrite.

With the patch, all six shapes are flat: about 0.02 s at depth 32, against 2^d
before. The memo alone, without the `expect` reset, missed every hit because
of the 7 differing fields, and argg stayed 2×. That isolates ambient context as
the blocker.

## 3. Other sites with the same pattern (from CLOSURES-sites.md)

**Exponential:**

| Site | Location | Factor per level | Closure needed? |
|---|---|---|---|
| E1 `closureType` (`par.map`/`par.each`, `task.isolate`, `select` arms, `cost:`) | stdforms.zig:5504 | 2×, 3× with `!` | yes |
| E2 `closureErrors` (error path) | stdforms.zig:5535 | 5× | yes |
| E3 `reduce` with `!` | stdforms.zig:3576 | 3× | yes |
| E4 `plainArgValue` | views.zig:1779 | 2× | no |
| E5 `viewedTempLiteral` | views.zig:2020 | 2× | no |
| E6 a statement `catch` with a block handler | expr.zig:1899 | 2× | no |
| E7 `inferredArray` | stmt.zig:660 | 2× | no |
| E8 `Projection.madeBase` | projection.zig:391 | 2× | no |
| E9 chain root, checked quietly 3 times | stdforms.zig:3622/3649/4147 | 3×, 6× for an array-literal root | no |
| E10 ownership, a `defer` inside a `defer` body | ownership/exits.zig:156 + 229 | 2× | no |

Also exponential: `lambdaLeftUnbound` (calls.zig:3989), 2× on the error path.

**Bounded:**
- `checkUnderMark` (typecheck.zig:2618): rewrites are durable, so the cost is
  additive.
- `argFound` (cached per node).
- `chainFnResult`, `min_by`, `reduce`'s start, `take`/`skip` counts and range
  bounds: quadratic or linear.
- `walkLoop`: linear, so the INTERNALS:4112 fix holds.
- A plain `defer` re-walked at each exit: linear.
- About 15 quiet checks that run once on an error path.

## 4. Fix options

### (a) Minimal: one closure-body walk per context (the probe patch, made clean)

**What:**
- In `checkLambdaGiven`: (1) reset `self.expect` for the body (keep
  `under_poison`); (2) the quiet-check memo described in section 2, consulted
  only when `ctx.quiet > 0` and the program has no diagnostics; (3) give each
  closure body its own `arg_types`, which fixes the ICE.
- Clear the memo in `checkBody` for non-closure bodies and in `checkUnderMark`'s
  rewrite path.

**Size:** about 80 lines in closures.zig and 4 in typecheck.zig, plus tests:
depth-24 tests for argg, argg2, ownedg, reduce, fb, fbg, `par.map` and
`task.isolate`, each failing first on main as in #1496, and the ICE as a run
test.

**Hours:** 4–6 to write, plus review and gates (core suite, the full
`tools/equiv.py`, `bench/check` guard instructions on pup, Trig light gate).

**Evidence that it changes nothing:**

| Check | Programs | Sections compared | Differences |
|---|---|---|---|
| `tools/equiv.py`, restricted to programs with a closure (1,962: test cases, docs, examples) | 1,962 | check, `--facts`, `--facts=sema`, emit | 0, memo on |
| The same corpus in verify mode (re-check on every hit and compare) | 1,962 | same | 0 |
| The same corpus, final gated build | 1,962 | same | 0 |
| Fuzz mixing all nested shapes (`probes/fuzz.py`) | 800, 623 of them accepted | check | 0, after gating on no diagnostics; 0 verify mismatches |
| `probes/emitcmp.py` on the accepted fuzz programs | 623 | `--facts`, `--facts=sema`, emit | 0 |

Only 15 corpus programs actually hit the memo (18 hits), so the fuzz carries
most of the memo's evidence.

**Check cost (Mac, unproven for the bar):** summed instructions over the 60
closure-heaviest test programs: main 3.454/3.450 G, memo 3.455/3.454 G, inside
the Mac's ±0.1% noise. The `bench/check` workload has no closures, so the patch
costs it nothing. **The 0.15% bar still has to be measured on pup.**

**What (a) does not fix:**
- Error-path growth: programs that already have a diagnostic keep exponential
  behaviour.
- Closures that capture a field path: the memo is skipped for them.
- E1/E3 when the body uses `!`: the plain trial has errors, so it is never
  stored. Measured with the patch: `par.map` with `!` d13 5.4 s,
  `task.isolate` with `!` d14 11.8 s, `reduce` with `!` d13 4.2 s. These are
  still 3×. Plain `par.map` became linear (d24 0.05 s).
- The non-closure sites E4–E10. Each could take a per-node quiet-type cache like
  `argType`'s (about 10–20 lines each, 1–2 h each); E10 is a change in
  ownership/exits.zig.

**Risk:** low to medium. The real check always runs, so every fact and
diagnostic still comes from a real walk. The memo only answers quiet checks in
error-free programs. The remaining risk is a dependency the key does not hold,
which could change a type learned quietly and with it inference. Mitigation:
keep the verify mode as a debug flag and run it in self-check builds.

**Fits 0.7.5?**
- **Yes for the `arg_types` scoping.** It is a correctness fix for an accepted
  program that fails to build.
- **Yes, conditionally, for the memo with the `expect` reset**, if pup
  instructions are within 0.15% on `bench/check` and the Trig workload, and the
  core suite plus the full equiv are clean. It changed nothing accepted or
  rejected in any program tested.
- If the lead wants zero risk in a patch release, ship the `arg_types` fix and
  the depth tests, and leave the memo for 0.8.

### (b) Full architectural fix

**Phase 1:**
- Replace ambient `Checker.expect` with explicit context arguments, reset at
  function and closure boundaries.
- Make "type of node under context" a pure, memoized query keyed by (node,
  context hash).
- Move diagnostics and fact recording to one walk after typing, with
  deduplication at output.

**Phase 2:** infer generic calls and fallibility by unification in one pass, so
the speculative sites disappear (`viewedLambdaType`, `closureType`,
`lambdaErrorsQuietly`, `fallbackGives`, `plainArgValue`, the chain roots).

**Ownership:** walk each `defer` body once per distinct entry state, not once
per exit.

**Size:** it touches most of the checker's about 25k lines (typecheck.zig and
check/\*.zig). Unproven estimate: 80–160 h over several weeks.

**Risk:** high. It needs a full equiv, a Trig differential and new soundness
review. It belongs to 0.8/0.9 or a separate track, not 0.7.5.

**A middle step (b′):** one shared `quietType(node, context)` utility that every
`synthQuiet` site uses, active only in error-free programs, as in (a). About 1–2
days. It would bound E1–E9 and the closure sites together.

## 5. Item 2 (nested variant patterns, constants in payloads)

See `NESTED-VARIANTS.md`.

- **Constants in payloads (`.circle(K)`): yes for 0.7.5, low risk.** About
  60–90 lines in 6 files, 3–5 h. Every such program is rejected today, so no
  accepted program changes meaning.
- **Nested variant patterns with fields (`.at(.circle(r))`): no.** About
  400–700 lines in 8–10 files, or about 250 as a desugaring, with an ownership
  review. It also touches emit.zig and views.zig, which another builder is
  editing.

## Probes

All in `probes/`:
- `gen.py` and `run.sh`: the shapes in section 1.
- `gen2.py` and `run2.sh`: the 35 shapes of CLOSURES-sites.md.
- `fuzz.py`: mixed nesting; compares main against the memo build, on and in
  verify mode.
- `emitcmp.py`: facts and emit of accepted programs.
- `equiv_closures.py`: `tools/equiv.py` restricted to programs with closures and
  to the check, facts, sema and emit sections.
- `stale-argtypes-ice.rig`: the miscompile.

The scratch patch is `../probe-memo.patch`. It holds the instrumentation
(`RIG_LAMBDA_PROBE`), the memo (`RIG_LAMBDA_MEMO`=1 on, 2 verify) and
`RIG_ARGTYPES_SCOPED`. It is proof code, not for landing.
