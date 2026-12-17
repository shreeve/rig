# Items 2 and 3: a closure's argument types, and nested closures' check time

What was built for ACCEPTANCE items 2 and 3, and what it was measured
and gated with. The investigation is [CLOSURES-root-cause.md](CLOSURES-root-cause.md);
the probes are in `closures/probes/`.

## Item 2: what a closure body's check keeps (#1532)

A closure given to a generic call is checked quietly to learn its type,
sometimes before the call's other arguments bind its parameters (its
parameters are then poison), and again for real. Two things the first
check found were kept into the next, both keyed by node only:

1. **The types of its calls' arguments** (`Checker.arg_types`). The
   record's finding: `ap3(|c| id(c.len + 1), |b| String("q"), n)` passes
   `rig check` and fails in emit. Each check of a closure body now has
   its own `arg_types`, as it already had its own `fallbacks`.
2. **A rewrite.** Found while writing the siblings; the record had not
   tried it. A closure body checked while `c` is poison found the chain
   `[c].map(|x| x + 1).sum()` and rewrote it from the types it lacked.
   The rewrite is durable (`checkUnderMark` rolls the statement back and
   writes the chain as its loop, inside the quiet check), so the checks
   that know `c`'s type check the loop written for a poison `c`. On main
   `ap3(|c| [c].map(|x| x + 1).sum(), |b| 5, n)` passes check and fails
   in emit, and `ap3(|c| [c].map(|x| x.len).sum(), |b| String("q"), n)`
   passes check (where `[c]` copies an owner) and fails in emit. Scoping
   `arg_types` alone does not fix these: the self-check build reports
   the call "typed `invalid`, and no error says why". The fix: while a
   closure body with a poison parameter is checked
   (`Checker.untyped_params`), `checkUnderMark` makes no rewrite, and the
   body drops the rewrites it found (`Checker.dropRewrites`) on its way
   out, so the statement's own `checkUnderMark` does not make them
   either; the check that knows the types finds them again. A chain,
   a byte literal, an owned string, a prelude call, and a maker call are
   the rewrites this covers (the lists `checkUnderMark` reads). The last
   program is now rejected with the error `[c]` gets anywhere; it did not
   build on main, so nothing that builds today is newly rejected.

### The variants tried (2026-12-16)

`ap3`, `ap2` and `id` as in `closures/probes/stale-argtypes-ice.rig`; `n =
"ab".len`. "main" is c1a374d70; "fixed" is this PR.

| Variant | main | fixed |
|---|---|---|
| `ap3(\|c\| id(c.len + 1), \|b\| String("q"), n)` (the probe) | ICE in emit | 2 |
| `ap2(\|b\| String("q"), \|c\| id(c.len + 1), n)` (other order) | 2 | 2 |
| `ap3(\|c\| id(c * 2), \|b\| b + 1, n)` (Int) | ICE | 6 |
| `ap(\|a\| ap3(\|c\| id(c.len + 1), \|b\| String("q"), a), n)` (in a closure) | ICE | 2 |
| `ap3(\|c\| ap(\|+c, d\| id(d + c.len), 1), \|b\| String("q"), n)` (holding a closure) | ICE | 2 |
| `f = \|k: Int\| ap3(\|+k, c\| id(c.len + k), \|b\| String("q"), k)` | ICE | 3 |
| `ap3(\|c\| id(id(c.len) + 1), ...)` (nested call) | ICE | 2 |
| two `ap3` calls in a row, the second given the first's result | ICE | 3 |
| `may(n) ?? ap3(\|c\| id(c.len + 1), \|b\| String("q"), n)` (`??` fallback) | 2 | 2 |
| `may(n) ?? (\|m: Int\| ap3(\|+m, c\| id(c.len + m), ...))(n)` | ICE | 3 |
| `xs.map(\|+n, c\| id(c.len + n)).sum()` (a chain's closure) | 7 | 7 |
| `xs.map(\|c\| ap3(\|e\| id(e.len + 1), \|b\| String("q"), c.len)).sum() + n` | ICE (untyped loop value) | 6 |
| `[1, 2].map(\|x\| ap3(\|+x, c\| id(c.len + x), ...)).sum() + n` | ICE | 7 |
| `ap3(\|c\| [c.len].map(\|x\| id(x + 1)).sum(), ...)` (holding a chain) | ICE | 2 (needs the rewrite fix) |
| `ap3(\|c\| [c.len].map(\|x\| x).sum(), ...)`, `.count()` | ICE | 1, 1 (rewrite fix) |
| `ap3(\|c\| [c].map(\|x\| x + 1).sum(), \|b\| 5, n)` | ICE | 6 (rewrite fix) |
| `ap3(\|c\| [c].map(\|x\| x.len).sum(), \|b\| String("q"), n)` | ICE | rejected: `[c]` copies an owner (rewrite fix) |
| `ap3(\|c\| [c.len].sum(), ...)`, `[c.len].filter(\|x\| x > 0).sum()` | 1, 1 | 1, 1 |
| `ap3(\|c\| c.map(\|x\| x + 1).sum(), \|b\| [1, b], n)` | 5 | 5 |
| an error in the body, `id(c.len + true)` | one error | the same error, once |

The cases are in `test/rig/types-closure.rig.test` ("closure argument
types ..."); the probes in the builder's notes, `task3/sib/`.

## Item 3: nested closures' check time, fix (a) (#1533)

Fix (a) of [CLOSURES-root-cause.md](CLOSURES-root-cause.md), built from
`closures/probe-memo.patch` with the choices below. A closure given to a
generic call, in a `??` fallback, or to `reduce`, `par.map` or
`task.isolate` is checked quietly to learn its type and then for real,
at every check of the closure around it, so the innermost of k levels
was checked 2^k to 6^k times.

- **A clean context.** `ClosureCheck.checkClosure` starts each body from
  a clean `Checker.expect`, so its check depends on its own inputs and
  not on the expression flags of the call it sits in.
- **The memo.** `Checker.ClosureMemo`, read and written by
  `checkLambdaGiven`: a quiet check (`ctx.quiet > 0`) of a body that
  reported nothing is kept, and the next quiet check with the same key
  returns its type and the `never_gives` it left, without a walk. A
  check that is not quiet always runs, so every fact and diagnostic comes
  from a walk. Used only while the module has no diagnostic; emptied at
  the start of every body that is not a closure's (`checkBody`) and at
  each rewrite (`checkUnderMark`'s rollback). A closure that holds no
  closure is never kept: it is checked again only as often as the
  closure around it, whose check is kept, so keeping it saves no walk
  that matters and costs a key and a hash on every quiet check (the
  first pup measurement, with leaves kept and a clear at each body's
  end too, was +0.004% on Trig and +0.008% on the workload, both CIs
  just above zero).
- **Verify mode.** `RIG_CLOSURE_MEMO_VERIFY=1` checks the body again at
  each hit and prints `same` or `MISMATCH` with both types.

### The key, and why each part

The key is everything the body's check reads from outside the body, as
far as reading `checkClosure` and what it calls showed. Where a field
might matter and the reading could not rule it out, it is in the key:
a needless field costs only a missed hit, a missing one a wrong type.

| Part | Why |
|---|---|
| the closure's node | the body |
| a hash of the closure's tree (`treeHash`: each list's items and where they are, each leaf) | the checker changes a closure's tree where it learns its type (`dropTail`, `padLambda`, a loop or a projection elaborated in place); a check that changed it is not kept. Added after the review: the node alone let a check kept before `dropTail` answer one after it (verify mode: `checks as sub(String), kept as fun(String) -> String`; no output differed) |
| the expected function type, or none | binds parameters and the result |
| `fails` | whether the result may be a failure changes `!` and `return`'s check |
| the given parameter types | `viewedLambdaType` gives each its own, poison for unbound |
| each captured name's outer symbol and that symbol's type | the body reads them; a symbol's type changes with narrowing |
| `under_poison`, `trial_take` | `Expect` fields the clean context keeps: they are modes of the whole check (the probe patch reset `trial_take`; kept here, since a trial take records nothing and a body inside one must not either) |
| (kept, not keyed) `pending`, `pending_names` | the names a `new` is declaring, not visible yet; the clean context keeps them (the second review: resetting them let `\|+x\|` in `new x = ...` capture the `x` being declared, which check passed and emit could not build). They are in the key through the captures: each capture's outer symbol is found as the check finds it |
| `tentative != 0` | read only as zero or not, by the argument checks inside the body |
| `untyped_params != 0` | item 2's rewrite hold: a body checked under it makes no rewrite |
| `never_gives` before the check | the only reader (`taskSelect` after `armResult`) sees it after; its value after is stored and restored |

A closure that captures a field path (`@.x`, `a.b`) or more than eight
names is never kept: its captures' types are not one symbol each, and
eight keeps the key on the stack. A hit also sets each capture's own
symbol to the type and origin the kept check left on it, since code
after the closure's check reads them (`parCapture`, `ownedClosure`, the
capture loops of `task.isolate` and `Actor.supervised`); found in review,
where a hit had left them as the last rollback did. Not in the key, because the memo is
used only with no diagnostic: what was reported before (the trail's
`*_reported` sets), which decides whether a quiet check's error counts.

### Results

Depth 24 on the Mac (`test/rig/types-closure-depth.rig.test`; the
programs from `mkdepth.py` in the builder's notes):

| Shape | main | fixed |
|---|---|---|
| argg, argg2, ownedg, reduce, fb, fbg, par.map, task.isolate | over 30 s each (killed) | 0.011–0.020 s (argg 0.30–0.60 s on a loaded Mac) |
| controls: argp, iic, fbonly | 0.021–0.038 s | 0.010–0.020 s |

An error in a nested closure (`argg`, `fbg`, `par.map` at depth 6) gives
main's diagnostic, once, at the same place (the three `fail` cases).

| Check | Programs | Compared | Differences |
|---|---|---|---|
| fuzz.py's mixed nested shapes, depth 2–4, #1532 against this PR (`fuzz3.py`) | 800, 550 accepted by both | check; for accepted: `--facts`, `--facts=sema`, emit | 0; 610 memo hits in 167 programs, 0 verify mismatches (before leaves were left out: 3,755 hits in 472, 0 mismatches) |
| verify mode over every program with a closure (`equiv_closures.py`'s corpus) | 2,060 | check | 0 mismatches; no hits once leaves are left out, but the 8 depth-24 programs, which time out in verify mode since each hit walks again |
| verify mode on the depth-8 programs | 11 | check | 0 mismatches in 234 to 223,927 hits each |
| the review's probes (`task3/review-probes`, p1–p9) | 9 | check, `--facts`, `--facts=sema`, emit, verify | 0; p7 was the `dropTail` MISMATCH before the tree hash |
| `tools/equiv.py` in full, main against this PR (`--no-cache`) | 15,100 | every section | 36, none from the memo: 27 `pkg` only, an embedded file's temporary path (each compiler's run has its own temp dir); #1532's 6 cases and probe (main fails to emit, or accepted them); depth-24 `fb` and `fbg` (main does not finish) |

**Check cost (pup, `instructions:u` of `rig check`, CPU 6, 15 shuffled
rounds, an A/A arm, paired 95% CIs; not solo, as an emdb VM gate held
the pool; main and this PR both built on burst for meteorlake):**

| Build | Trig | bench/check workload |
|---|---|---|
| A/A (main against main) | -0.0015% [-0.0048, +0.0018] | -0.0003% [-0.0030, +0.0024] |
| #1532 against main (both built on pup) | -0.0015% [-0.0045, +0.0014] | -0.0002% [-0.0025, +0.0022] |
| this PR against main, first version (leaves kept, clears inline) | +0.0041% [+0.0002, +0.0080] (8 rounds) | +0.0077% [+0.0032, +0.0121] (8 rounds) |
| this PR, leaves left out | +0.0032% [-0.0011, +0.0074] | +0.0055% [+0.0027, +0.0083] |
| this PR, final (clearing out of line) | +0.0060% [-0.0001, +0.0121] | +0.0042% [+0.0016, +0.0068] |

The workload has no closures (5 in the prelude), so its 0.004% (about
60,000 instructions of 1.445 G) is not the memo's work; it is code
shape in the hot checker paths, which a burst build of #1532 against
the same main is to tell apart from #1532's own. The Trig CI includes
zero; the workload's lies 0.002–0.007% above it, far inside the 0.15%
outer limit, and is reported to the lead as such.

### What (a) does not fix

Each still checks in exponential time; measured on the Mac with this PR:

- **The error path.** A program that already has a diagnostic never uses
  the memo: `par.map` with an error in the innermost closure took 11.4 s
  at depth 10. (An `argg` chain with an error stops early: 0.03 s at 13.)
- **Field-path captures.** Never kept (above).
- **A module where a trial take dropped a report that filled a
  reported-once set.** `noteTakeable` drops its trial's diagnostics but
  not the reported-once sets the report may have filled; the memo, which
  reads "no diagnostic" as "nothing reported", is off for the rest of
  such a module (`Checker.trial_reported`; the second review's L4).
  (Taking the whole trial back with a mark, tried first, was dropped
  when 25 of the 800 fuzz programs failed with "internal error: `` is
  typed `invalid`"; that was the compiler's self-check (`zig build
  -Dself-check=true`, the suite's build), which fails the same 25 on
  main and on #1532: a bug of main's, not of the mark.) The flag is set only when one of the sets grew during
  the trial: set whenever the trial reported anything, it tripped in 76
  of the 12,507 test cases (examples/tree.rig's `find(@root, key)`, an
  optional owned field passed as an argument), none of whose trials grew
  a set, and that shape followed by 24 nested closures took 48 s instead
  of 0.04 s (the recheck's Medium; test/cli/closure_memo_trial.sh).
- **`reduce`, `par.map`, `task.isolate` bodies that use `!`.** The plain
  trial reports an error, so it is never kept, and each level still costs
  3 checks: `par.map` 6.3 s, `task.isolate` 2.7 s, `reduce` 4.0 s at
  depth 13.
- **The non-closure sites E4–E10.** Untouched; each could take a per-node
  quiet-type cache like `argType`'s.
- **Fix (b),** checking a closure body once with its parameters' types
  learned first, is not built.
