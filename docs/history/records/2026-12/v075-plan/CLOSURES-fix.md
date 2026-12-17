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
