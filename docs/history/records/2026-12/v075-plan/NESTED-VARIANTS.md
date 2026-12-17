# Item 2 (SCOUT row 30): constants in payloads, nested variant patterns

Investigated on origin/main c74b92752 (worktree `closures-probe`, read only),
compiler `scratchpad/rig-main`, probes in `scratchpad/vp2/` (c1–c10, n1–n3,
e1–e2, g1–g2). No code was changed. No prototype was built: the verdicts rest
on reading the code and on probes of today's behavior.

## Verdicts

| Item | 0.7.5? | Size | Hours |
|---|---|---|---|
| (a) bare module constant in a payload, `.circle(K)` / `.circle(r: K)` | **Yes.** Straightforward and low risk, if all 6 sites below are done together | ~60–90 lines in 6 files, plus ~100 lines of tests and docs | 3–5 h with review |
| (a') `m.K` (imported, qualified) in a payload | Optional. It needs a grammar change and a regenerated parser | +15 lines and parser regeneration | +1–2 h |
| (b) nested variant patterns with fields, `.at(.circle(r))` | **No.** Not low risk for ownership, and too large | 400–700 lines in 8–10 files (true recursion), or ~250 (desugaring) | 2–4 days, or 1–2 days |

## 1. Constants in payloads

### How a top-level `K` arm becomes a constant pattern

- **Parser:** a bare name in arm position is a plain leaf (`patatom = name`, rig.grammar:1286). A payload name is a leaf too (`pnest = name`, rig.grammar:1340). Literals in a payload are wrapped as `value_pattern` (rig.grammar:1342); a name is never wrapped.
- **Resolver:** `bindPattern` (src/resolve.zig:1439) handles a top-level `.src` leaf with `constPattern` (resolve.zig:1423–1431). If the name is a module constant (`sema.isModuleConst`, a `.local` symbol in module scope) and no local hides it (`visibleLocal`), the resolver records the constant's symbol on the leaf and binds nothing. A `variant_pattern` takes the other branch (resolve.zig:1444–1445): `bindField`, then `bindFresh`, for every binding, with no constant test. That branch is where the error comes from. `checkShadowing` → `checkShadowsDeclaration` → `reportShadowsDeclaration` (resolve.zig:546–553) gives "pattern binding `K` has the same name as the module-level declaration". The alternatives branch has the same gap (resolve.zig:1465–1489): it runs `constPattern(alt)` on a whole alternative, but not on a payload leaf inside one.
- **Checker:** `checkPattern` for `.src` (src/check/patterns.zig:805) uses `sema.patternConst` (src/sema.zig:18825). That is the one classifier: the leaf has a symbol and the symbol is a module constant, or it is `m.NAME` through `foreignMember`. It then calls `BuiltinCheck.checkConstPattern` (src/check/builtins.zig:302). That function allows only Int, Bool, or an enum value Rig knows when it checks the program, of the subject's exact type. It refuses a per-target constant, which a guard must compare instead.
- **Emit:** `writePatternHead` (src/emit.zig:5868) writes the constant's value as a literal (`{d}`, `true`/`false`, `.name`), not its Zig name.

Which names count, per SPEC.md:8204 and docs/SYNTAX.md:2095:
- `NAME` (a bare module constant) and `m.NAME` (another module's).
- A local made with `new` hides the constant, and the name then binds, which is an error because it shadows that local.
- Enum values are written `.red` and are already payload values (`pvalue` `enum_lit`). Today `Color.red` is rejected at top level, with "names a variant without its enum" (probe c6). In a payload it is a parse error, "unexpected `.`" (probe c5), because `pvalue` has no `member` alternative.

### No accepted program changes meaning

Probes c1, c2, c3 and c8 show that every payload leaf naming a module-level declaration is rejected today by resolve.zig:551. That covers constants, functions and types. The one exemption is `decl_pos == builtin_decl_pos`, and no module-scope `.local` symbol carries it: the builtins are functions and types, and the only `.kind = .local` creations are src/sema.zig:5097 (symbol 0) and resolve.zig:156 (groups, function scope). So turning a payload constant into a test accepts only programs that are rejected now. Functions and types keep today's error.

### The smallest change: all 6 sites are needed

1. **src/resolve.zig:1444–1445 and 1482–1486.** Before `bindField` / `bindFieldFresh`, take the binding's leaf: the positional `.src`, or the `Kwarg.value` when that leaf is not the `:K` shorthand. The shorthand is one leaf in both slots and always names a field. If `constPattern(leaf)` holds, skip the binding. ~8 lines.
2. **src/check/patterns.zig `payloadValuesOf` (1425–1450).** Also treat a leaf with `sema.patternConst(...) != null` as a value: set `v = leaf` and `b = .nil`. `checkFieldValue` (1452) then runs `checkPattern` on the leaf, which reaches `checkConstPattern` with the field's type. That gives the same rules and messages as top level. Because the binding becomes `.nil` in `payload_binds`, the facts that ownership (src/ownership/transfer.zig:4091) and emit read see no binding, so ownership is untouched. ~4 lines.
3. **src/lower.zig:3626 `matchGuarded` (wrong code if missed).** It uses the syntactic `rig.patternTests` (src/rig.zig:3301), which looks only for `value_pattern`, `some_pattern` and `none_pattern`. A constant leaf would leave the match as a Zig `switch` prong with no field test, so `.circle(K)` would match every circle. Fix: also ask `ctx.payloadValues(p) != null` (`ctx` is in scope), or make `patternTests` take ctx. ~4 lines.
4. **src/emit.zig:6309 `writeValueTest`.** It calls `emitExpr(v)` for a leaf. For an int constant that works. For an enum-valued constant on a payload enum field (`D = Shape.dot`, field `s: Shape`), Zig refuses `tagged_union == D`. Mirror emit.zig:5868 and write `facts.patternConst(v)` as its literal (`.dot`, `2`, `true`). ~6 lines.
5. **src/rig.zig:3345 `eachPatternBinding` → `unreadBinding` (5940) (parser).** Probe c9: `b = s matches .circle(K)` is rejected by the parser with "`K` is bound but never read; write `.circle`", a fix that changes the meaning. The parser cannot know constness. Choose one:
   - skip leaves that name a top-level `NAME = …` of the module being parsed (~12 lines), or
   - drop the parser check for payload leaves and rely on the sema lint (src/sema.zig:7963), which only fires for real symbols.

   `matchesBinds` (rig.zig:5865) also sends `if s matches .circle(K)` the `as_match` way. That is harmless: the arm then binds nothing.
6. **src/check/patterns.zig:1199 `valueMeets` / `valueWithin`.** These compare non-integers by source text. Int constants already go through `cteval.constIntOf` → `patternConst` (src/cteval.zig:2500). Enum and Bool constants (`W` against `.red`) would miss the "never runs" and "alternatives overlap" errors. That is a missed diagnostic, not wrong code. Normalize through `sema.constScalar`. ~8 lines.

Already right, no change: `checkVariantPattern`'s `recordTested` (patterns.zig:1343–1360) records the arm as tested, so it covers none of its variant, as SPEC.md:7958 requires. Also right: `payload_fields` and `viewed_values` (views), the error-union path (`errorFieldsText`), and consume drops ("a field the pattern tests is dropped with the rest", from test/rig/types-payload-values.rig.test:162). The editor (src/editor.zig:408) needs no change.

**Docs.** docs/SYNTAX.md:2106 and SPEC.md:7958 list payload values as "a literal, an enum value, or a symbol". Add "or a module constant's name (`.circle(K)`)". SPEC.md:8204 is the paragraph on constant patterns: say that it holds in a payload too.

**Tests** (test/rig/types-payload-values.rig.test):
- run tests:
  - `.circle(K)` and `.circle(r: K)` in `match`, in Bool `matches`, and in `if … matches … and`
  - alternatives `.circle(K), .circle(3)`
  - a `U8` constant
  - an enum constant on a plain-enum field and on a payload-enum field
  - `match <s` and `match !s`
  - a field behind a view
  - an error member `e matches .bad(at: K)`
- fail tests:
  - a String constant
  - a per-target constant
  - a type mismatch (Int constant on a U8 field)
  - `new K` hiding the constant: the name binds and shadows
  - `.circle(K)` after `.circle(2)` never runs, with K = 2
  - `.circle(K), .circle(2)` overlap
  - `:K` shorthand is still a binding
  - a function name in a payload keeps today's error

## 2. Nested variant patterns with fields

### Pipeline today

- **Parser.** `pbind → pnest → pvalue` already accepts `"." name "(" pbinds ")" → variant_pattern` inside `value_pattern` (rig.grammar:1350–1351), so `.at(.circle(r))` and `.at(s: .circle(2))` parse today, recursively. `as` with any variant pattern is rejected (src/rig.zig:5285, probe n1): `if m matches .at(...)` is the form, so the `if m as` question is moot. The syntactic helpers are `rig.patternTests` (3301), `eachPatternBinding` (3345: does not recurse into `value_pattern`), `unboundText` (5960), and `sema.bindingName` (17328: `value_pattern` → nil).
- **Resolver.** `bindField` binds only the top-level leaves (resolve.zig:1444). The nested `r` is never declared, which gives "use of unbound name `r`" (probe e2).
- **Checker** (src/check/patterns.zig):
  - `fieldBindings` (1609) maps written bindings to fields.
  - `payloadTestsOf` (1390) gives `r?` / `none`, recorded as `payload_tests`.
  - `payloadValuesOf` (1425) → `checkFieldValue` (1452) rejects a nested variant at 1453–1456. Otherwise it checks the value as a scratch `checkPattern` in `.read` mode, and the scratch coverage is thrown away.
  - `checkVariantPattern` (1300) records `payload_binds`. It calls `recordTested` (covers none, overlap through `valuesMeet` / `testedHolds`) or `recordCovered`, then gives each binding its type with `bindMatchView(b, mode, field_ty, .part)` and the `arm_view` flag.
- **Ownership.** src/ownership/transfer.zig:4089–4093 `bindPattern` binds each `payloadBindings` entry with `bindPayload(…, scrut_value)`, which is how loans and moves of the subject reach a binding.
- **Lowering.** src/lower.zig:1987–1991 and 2109–2118 set `by_address` and the hidden payload storage from `payloadBindings`. `matchSelects` / `matchGuarded` (3626) choose an if-chain over a `switch`. `patternComparesViewed` (4019) is the third user.
- **Emit.**
  - `writePatternTest` / `writeValueTest` (src/emit.zig:6237, 6309) handle tests.
  - Bindings go through `guardBindings` (6327), `armBindings` (6369), `payloadAliases` (6592: an `Alias{payload, field}` of one level), `consumedPayload` (6118), `selectedAlts` / `altsProng` (5953–6119), and the switch captures (5613).
  - All 11 uses of `payloadBindings` assume one level, `payload.field`.

### Design options

**True recursion.** The value of a payload field may be a variant pattern, which the checker checks with `checkVariantPattern` against the field's enum type. The changes:
- Every pass needs nested bindings with a **path** (outer variant → field → inner variant → field). Record a fact `nested_binds: [](path, binding)` per top-level pattern, so lower, ownership and emit iterate one list instead of recursing.
- Emit tests as `(f == .circle and f.circle.r == 2)`, recursing in `writeValueTest` with the inner `MatchInfo`.
- Bind with `payloadAliases` over a path.

The hard parts are these:
1. **Ownership.** Every nested name must be bound in transfer.zig with the subject's loans. A view into `m.at.s.circle.name` that ownership does not know about is a use-after-free or aliasing hole, for example a String field read after `m = …` in the arm.
2. **`match <m`.** Taking `r` out of a nested payload means dropping the inner payload's other fields and the outer payload's other fields, which `consumedPayload` does for one level only.
3. **`match !m`.** Write views through two field levels and `by_address`.
4. A field that holds a view (`viewDerefs`, `readsThroughView`) at each level.
5. Alternatives that bind the same nested names (`altsBind`, `selectedAlts`).

Estimate: 400–700 lines in resolve, rig.zig (parser helpers), check/patterns, sema (fact), lower, emit (6 or more sites), ownership/transfer, and editor. 2–4 days plus an ownership review.

**Desugaring in the parser (lower risk, still not small).**
- A guard cannot carry the nested names to the body: probe g1, `.at(s) if s matches .circle(r) => print(r)`, is rejected because guard bindings don't reach the body.
- A nested `match` in the body cannot fall through to later arms.

The workable shape is `.at(.circle(r)) if g => body` → `.at(s: ␣h) if ␣h matches .circle(r) and g => match ␣h { .circle(r) => body; _ => (never) }`. Here `␣h` is a hidden name with a space, as chains use (resolve.zig:502). The arm's mode passes through `match <␣h` and `match !␣h`. In `matches` form it becomes `m matches .at(␣h) and ␣h matches .circle(r)`, a chain that works today (probe e2, line 1).
- What it reuses: the existing resolver, checker, ownership and emit as they are, so the soundness risk is far smaller.
- What it costs: a test made twice; diagnostics that may name or point at hidden nodes; a "never" arm; multi-field nesting (`.pair(a: .x(i), b: .y(j))`) needing several hidden names and chained guards.

Estimate: ~200–300 lines, mostly in src/rig.zig's Parser lowering, plus message mapping. 1–2 days.

### Exhaustiveness

Today an arm that tests a field's value covers none of its variant, even when the arms test every value (SPEC.md:7958–7966). Probe e1: `.paint(.red)` + `.paint(.blue)` + `.dot` is "not exhaustive". Probe n3 shows the same for `.at(.dot)`. Consistent with that rule, `.at(.circle(_))` + `.at(.dot)` + `.off` must **not** count as covering: the user adds `.at(_)` or `_`. That keeps coverage unchanged in both designs. Real nested exhaustiveness needs the usefulness-matrix algorithm (docs/history/records/2026-10/matches/rust2.md:109), which is post-1.0 work.

### Binding modes and optional fields

- **Modes:** read, write and consume must hold through every level. That is free with desugaring and is the main work with recursion.
- **Optional fields:** `checkFieldValue` rejects a value test on an optional field (patterns.zig:1460). Keep that for nesting: `.at(s: .circle(r))` with `s: ?Shape` gets today's "bind `s: v?` and match" message. `.circle(r)?` does not parse, and should not.

## 3. Risks

1. **(a) Wrong code if `lower.matchGuarded` is missed (site 3).** A run test catches it. It must be in the same PR.
2. **(a) The parser's unread-binding check (site 5).** Without the fix, `b = s matches .circle(K)` gets a misleading rejection. That is not unsound, but it contradicts the new feature.
3. **(a) Enum-valued constants on payload-enum fields need the literal emission (site 4)**, or the Zig build fails.
4. **(b) Ownership soundness of nested views and partial moves.** This alone rules (b) out for a patch release under "no soundness risk".
5. **(b) Size.** It touches resolve, check, lower, emit and ownership, which another builder is editing now (emit.zig, views.zig), so it would conflict with that work.

SPEC/docs promise: SPEC.md:7972 says "A variant with fields inside a payload (`.a(s: .circle(r))`) is not a pattern yet". docs/SYNTAX.md does not list constants as payload values, though "the pattern a `match` on the field would take" (SPEC.md:7958) arguably implies them. Both items are new features. (a) fits 0.7.5's rule; (b) belongs in 0.8 or later.
