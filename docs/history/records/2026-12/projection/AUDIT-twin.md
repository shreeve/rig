# Audit: syntax inspected before a child is checked (one-pass projection vs its `?x` twin)

Worktree `projection` @ 34ccc34f8. Read only. Scope: src/typecheck.zig, src/check/*.zig, LSP.

## Mechanics that decide most verdicts

- Node identity is the items pointer: `CompatCheck.sameNode` compares `list.ptr` (compat.zig:380), and
  `sameExpr` uses it. The one-pass design overwrites the place's items in place, so the holder's
  pointer and id now belong to `(read x')`, and `x'` gets a new pointer and id. After the check,
  every holder, every `expect.*` slot that held the node, and every id-keyed fact (`expected`,
  `value_tails`, `arg_types`, `fallbacks.types`, recordType) lines up with the twin's read node.
  So inspection after the check is safe (a), and a recorded id is safe too.
- `Sexp.kind()` reads `ptr[0]` live, so a local copy taken before the check (`const obj = ...`)
  sees the read afterwards. A local that holds a derived value does not (for example `mode`
  in checkFor, or `obj_ty` in methodOn).
- Holders keep the old `len`: a member or index is 3 items and a read is 2. Walkers over
  `e.items()` / `rig.children` see a stale third item (writesName, namesLeaf, makesTemps,
  effectIn, namesOnlyConstants). Set `items[2] = .nil` on overwrite.
- No LSP hover exists in this worktree (grep finds none). src/editor.zig semantic tokens
  (editor.zig:394-400) classify their own parse, so they are not affected. Verdict (b).

## (c) Before the check, and can differ

| # | file:line | function | what differs | fix |
|---|---|---|---|---|
| C1 | calls.zig:5184 → 5194-5380; stdforms.zig:3413-3415 | synthMemberCall → methodOn → StdFormCheck.noteMethod | The receiver can only be wrapped (`?x`, self_sigil) once noteMethod knows the mode is `.read`. Everything between `obj_ty = synthExpr(obj)` and that point sees a bare `obj` and an `obj_ty` of `T`; the twin sees a self-sigil read and `?T`. Concrete case: calls.zig:5279 (`mode == .read and isSelfSigil(obj)` → misplacedSigil "only reads the Cell") runs before noteMethod at 5280. The twin reports "remove the `?`" on source with no `?` (a `*Cell[List[T]]` field through a read view; PLAUSIBLE). The one-pass does not. The other pre-noteMethod sites give the same result (see B4), but only because every dispatcher peels views from `obj_ty`. | Decide early: in synthMemberCall, after typing obj, call `Projection.willProjectSelf(self, obj, obj_ty, method)`. It needs `obj_ty`, the types of the object chain (`through`), and the self mode the method resolves to (findMethod/prelude, plus the std-form read set: reduce, read/sum/prefetch, hash/order when undeclared, get/is_empty, typeParam `?`-less = read, API methods). Wrap in place, retype, and pass `?T` to methodOn. Exclude Cell-list `get` from self projection, or drop 5279's check for an unwritten `?`, so that twin and one-pass agree. |
| C2 | stdforms.zig:3600-3690, 3756, 3766-3777, 3792-3800, 3948-3980 | chainCall, ownReverse, tableRoot, entriesRoot, chainSource/synthSource | chainCall runs before `obj` is typed. The twin's root is a self-sigil `?xs` (chainRoot). Syntactic tests before chainSource give the same result (`root.isKind(.write)`; tableRoot/entriesRoot strip `?`). But their `synthQuiet(root/plain)` of a bare path object would, in one-pass, project the root as a value (in place, no self_sigil, surviving rollback). The twin quiet-synths the operand of `?`, which is never projected. Tests after chainSource (3680, 3689-3690, `madeHere` 3942 counts a read as made) are (a) only if the self wrap happens inside chainSource. | Do the self wrap in chainSource where chainRoot sits now: wrap in place with self_sigil, using the type from synthSource. Run every quiet synth of a root, ownReverse object, or stage object with value projection suppressed (`expect.in_place = root` or a no-project mark), as a path's object. |
| C3 | flow.zig:373, flow.zig:658, flow.zig:1562 (→ patterns.zig:343) | checkOptionalBinding, checkFor, checkMatchSubject → madeBase | `madeBase(subject)` runs before the subject is typed. For a projected place whose path starts at a call's or a branch's read-view result (Q1, e.g. `for x in first(?rs).items`), `hands(bare)` before typing is `.part_of_made` (the root has no type yet), so `held_base = first(?rs)`. In the twin, `hands(?…)` = `.view`, so `held_base = nil`. Effect: synthMember → synthReadTemp → readLeafAs records the base as `.take` (held) where the twin records a read of a temporary. Afterwards `subject_hands` is `.view`, so there is no `.held` header and no releaseHeld, and `held_base` leaks into the arms and body. | `if (try Projection.willProject(self, subject)) held_base = .nil else madeBase(...)`. willProject needs the types along the path (a quiet synth of the subject's object chain) and the place's own type. (For `for`, C4 also applies.) |
| C4 | flow.zig:629 (`var mode`, `eff`), uses at 688, 711-712, 727, 741-753, 766, 771 | checkFor (+ iterLoop 1061/1089, tableFor 963) | `mode` is read from the node before the source is typed. The one-pass sets the slot to `.read` during `synthExpr(source)` (678), but the local stays `.iter`. Differences: 742 records header `.viewed` (the twin records none); 712 iterLoop on an iterator field gives "write `for x in !it`" where the twin gives "`for x in ?it` would only read an iterator"; 688 runs `projected`/noteTableLoop for Map/Set (the twin does not); 727 headerViewsBranch sigil null vs `.read` (branch-rooted paths); 766/771 unbound/moving vs list. | After 678, re-read `mode = ir.For.mode(node).tag` and set `eff = .read` when it flipped, as 666-671 already do for slices. Then 688 sees `.read`, as the twin does. Make sure the one-pass puts the source id in `projected`, as walk does, so markedBefore/made at 818-819 stay true. |
| C5 | calls.zig:1781-1786, 1866, 1874 | synthSlice (usedSlice, viewedSlice) | Before the decision, `used = usedSlice(e)` and `arg = sameExpr(e, view_arg)` test the bare node, which is the holder (same ptr). In the twin these run on the inner `x` under makeViewOf with `written = true`, so both are false. The bare path then types the object through the `arg` branch (rejectSharedTemporary/rejectResourceTemporary) or synthOperand. viewedSlice records `.uses = view` plus an implicit view on `e`'s id, which after the overwrite is the read's id; the twin has neither. | Decide before typing the object: `willProject(self, e)` with a quiet synth of `object` (sliceViewsObject plus `through` need only the object chain's types), as flow.zig:666-671 does. Then go straight to the twin path: wrap, synthView(read) → viewSlice → synthSlice(x', written=true). |
| C6 | views.zig:1336-1364, calls.zig:1528-1551 (decision point) | synthMember, synthIndex | The place's object is typed in the bare context (the parent's `in_place`/`view_arg`/`view_used`/`index_use`, with no `recordUse(operand,.view)`), then typed a second time inside makeViewOf after the wrap. Facts and diagnostics from the first typing stay (recordUse asserts agreement, errors double), and identity tests against `expect.*` see the holder. | Same as C5: decide with a quiet synth before the object is typed, then wrap, so `x'` and its object are typed once, under makeViewOf, exactly as in the twin. |
| C7 | stdforms.zig:5260 (skipArms), flow.zig:668, stdforms.zig:3635/3770/3797/3757/3980 | quiet or direct synth of a path's object or a receiver | These synthesize a bare place that sits in a slot walk never projects (an object or a receiver), outside synthMember/synthMemberCall, so no `in_place`/`self_obj` marks it. One-pass would wrap it as a value in place. The twin never does. | Same suppression as C2. Projection must read the slot (in_place/self_obj or an explicit mark), never default to "value". |

## (a) After the child is checked: sees `?x` (grouped)

- **checkExpr pipeline after synth**: views.zig checkActual (1844) and everything it calls:
  writeViewRead, unmarkedView 3004, viewByRows 2002 (2021-2084), arrayAsSlice 2978,
  stringAsStringView 3116, mismatch 3133-3163, recordAdapted, erase 2185, eraseBox/eraseShared,
  handleThroughView 2302, Projection.ownerExpected 1856, recordLift 3830/3844, readsHeldWrite 2102.
  Also checkExpr's viewedBranch/viewedInPlace/plainArgCopy (1693-1705).
- **PatternCheck.synthExpr tail** (patterns.zig:1796-1810): cellMadeAway, recordType,
  ExprCheck.noteTakeable (expr.zig:46). ExprCheck.synthList's `head` is captured before the
  call but used only to dispatch.
- **Statements**: stmt.zig checkSet 872/876 (`rhs.isKind(.read)` → readThrough),
  defaultBindingType, isComptimeKnown/namesOnlyConstants/constInt/constVariant/foldFloat
  (899-945); checkKeptSet (views.zig:2442); checkReturn → keptViews (stmt.zig:51);
  checkExprStmt after synth (hasEffect, `stmt.isKind(.move)`, `-x` handsOver 196);
  checkBodyStmt/checkTail/synthTail keptViews.
- **Headers after the subject is typed**: checkOptionalBinding 384-469 (headerViewsBranch, hands,
  header_names `.views = expr.isKind(.read)`, `.marked = markedBefore`); checkMatchSubject
  1568-1660 (subject_hands, `subject.isKind(.read)` 1607); checkMatchIn 88/158 (viewed/read_subjects);
  bindMatchView 1526-1529; matchReach 1488; headerSubject/headerViewsBranch 408-430;
  checkFor 813-824 (header_names, copied_from; needs C4's mode re-read);
  checkResultsBinding 528.
- **B+ and last use**: views.zig keptViews/keptName 2469/2658, reportKeptName 2696-2708, callView
  2722, unmarkedIn 2540-2596 (`.read` arm: source `?` or Projection.made), readBare 2616,
  carriesOnlyViews, implicitArgument 2868, implicitSelfOf 2883-2895, reportKept. These depend on
  the one-pass putting both the read's id and `x'`'s id in `projected`, as `wrap` does today.
- **Move/clone suggestions**: calls.zig wastedClones 2873 (runs after every arg is checked),
  wastedCloneSelf 2897, writesRoot/writesName 2938-2970; Projection.argHint (calls.zig:4334);
  ownerExpected; mismatch's move hint 3157.
- **Call arguments after checkArg**: checkArgs 2825-2860 (implicitArgument/reportKept/keptViews,
  recordOnceClosure); checkViewsVisibly (stdforms.zig:2502); stdArgTypes; formatCall.
- **Methods after noteMethod** (assuming the wrap happens there, or earlier per C1): methodOn 5382-5465
  (checkSelfSigil, recordUse, readLeaf/rejectResourceTemporary, checkSelfMode, the `!obj.isKind(.read)`
  temp view 5443, implicitSelf 5462); typeParamCall 2702-2769; apiMethodCall 2877-2921;
  StdFormCheck.noteMethod's selfPlace/elem_viewed loop 3418-3430.
- **Equality and operators**: expr.zig memberCompared 1157 (bareErrorMember/hands after synth),
  synthEqualityOf 1287/1360/1419 (hands after synth), synthReached/readThrough.
- **Fallbacks**: expr.zig synthCoalesce/synthCatch after operand checks (readThrough,
  viewedFallbackText, recordFallbackLiterals). fallbackGives quiet-synths first, and its cache is
  id-keyed, so it holds as long as the wrap survives rollback (see C7 note).
- **Whole-module passes after checking**: views.zig checkViewBases/viewBase 3904-3965;
  typecheck.zig ViewBaseFix 3464-3800 (valueSigil 3635-3691, `.read =>` 3575).
- **Projection helpers**: projection.zig readStarts/isStart/viewedInput/viewsProjected/noteWritten
  (they ask typed nodes).

## (b) Before the check, but cannot see a projectable place there, or `x` and `?x` agree

- **Forms that are never a place or a read** (literal/lambda/kwarg/template/array/call/branch
  tests): checkArgs 2541-2556, 2678 (`stripSigil(a).isKind(.lambda)`); argViews 2997 (lambda/kwarg)
  and plainSlotViews 4282 (`.write`/`.move` only); closureParam/trailingClosure 3028; synthArgs
  2336-2339; inferBindings 3760-3803; checkFieldArgs 4971-4982; fieldSlot 5063; construct 4830;
  checkConversion 2352; checkSwap 2446; literalResult 4104; givesTextFirst 4094; synthElem 1969;
  listLiteral 2007; inlineResult 2070; checkShorthands (typecheck.zig:2216); StdFormCheck.bytesArg
  (`isKind(.array)`, yieldedLeaves of a non-branch = itself) and argFound/synthLeaves (quiet,
  id-keyed cache, see C7 note); checkFormatArgs 566 (template); checkTemplateGrows 802 (strips `?`,
  compares text); synthTemplate; ExprCheck.synthEqualityOf isContextual 1276;
  checkBodyStmt 2465-2470 (loopsForever/yieldsNoValue); checkStmt dispatch (stmt.zig:33; member and
  read both go to checkExprStmt); checkExprStmt 168-185 (lambda/task call/neg); checkReturn 308-317
  (`.results`, recordUse); checkResultsBinding 491 (a call only).
- **recordUse before the check** (views.zig:440): for a list it records only for `yieldsPart`
  forms; neither a member nor a read is one. Callers: checkSet 714, checkReturn 316,
  checkOptionalBinding 368, checkExprAgainstType 1795.
- **checkExprAgainstType before synth** (views.zig:1791-1833): `expected.put(nodeId)` (id kept),
  `isKind(.write)`, resultCall, `.array`, `.template`, viewedTempLiteral, plainArgValue (branches only),
  variantUnderView/dotUnderView (variant literals), checkContextual (its `.read` arm at 3635 is for
  numeric literals only; member and read both fall through to null).
- **Sigil operands, targets, and type positions** (walk never projects them): stmt.zig:68 (drop's `<e`),
  checkPlaceAssign 1030-1067 (target), checkSet `(q, r)`/target tests, typeArg 1212-1265 and
  optionalHandleArg 1291-1326 (type syntax), spreadOperand/spreadSigil (typecheck.zig:1936-2050),
  checkCapture (closures.zig:368), patterns guardWrite 327-333, sliceSubjectRejected 907, synthMove/
  synthShare/weakUpgrade operands, the `??` left operand (synthCoalesce), postfix `?`/`!` (`unwrapped`
  views.zig:258).
- **Receiver tests that agree for `x` and `?x`** (see C1 for the timing): synthMemberCall 5137-5156
  (a value place is no module or type), moduleNamed/namedType/numberType/apiNamedCallee/
  builtinTypeNamed; `isSelfSigil(obj) and !obj.isKind(.read)` in hashCall 1332, orderCall 1384,
  reduceCall 3545, sumCall 4251, prefetchCall 4282, bytesCall 4310; `isSelfSigil` for consuming forms
  in numberCall/powCall/floatCall/bitCall/stringCall 1110-1861 (never a read mode, so never
  projected); `obj.isKind(.move) and isSelfSigil` in elemsCall 3474, reduceCall 3541,
  listPushBytes 4364; `hands(obj).hasStorage()` (place vs view, both stored) in hashCall 1351,
  orderCall 1385, actorCall 3303, cellListCall 5700; isTemporary(obj) in reduceCall 3560, sumCall
  4270, prefetchCall 4290, bytesCall 4352 (both false); typeParamCall 2693 (`?` or bare both give
  `.read`); actorCall 3292-3295; preludeMethod read_self 546 (a write-view `obj_ty` is never
  projectable); writesElements 4419 (write methods only); hasherAdd/printerValue (write);
  taskSelect/taskSelectNamed 5056-5198 (arm receivers are not projected: no noteMethod);
  armName/armText 5291-5302; selectors in sequenceGet/is_empty via checkSelfSigil (read+read = no
  error). Dispatch on `obj_ty` peels views (findMethod, actorOfHandle, unwrapAccess,
  cellElementType via unwrapReadAccess, selfArgs via unwrapReadAccess, elemsCall/reduceCall
  unwrapViews).
- **Equality**: synthEqOperand 1549 (`?h` only of a *name* holding a handle; a field's read falls
  to synthReached as the bare place does); synthEqualityOf 1341 (`side.isKind(.member)` then
  namedType(object): a value's object is no type); bareErrorMember (error members are Copy).
- **Headers before the subject is typed, other than C3**: checkMatchSubject 1556 (mode: read for
  a member and for `?x`), `in_place`/`view_used` set by identity (pointer kept); checkFor 653
  (`peeled_source`: a for source is never wrapped), 634 (`..`), 666-671 (slices already flip to
  `.read` before the check); checkOptionalBinding 368/376 (recordUse, resultCall).
- **checkSet before the rhs is checked**: handsOverWriteView 988 (`.member` → false directly;
  `.read` → argType → a read view → false), checkTemplateGrows 712, recordUse 714,
  `bound_value`/`local_value` identity (pointer kept).
- **Tails**: noteValueTail (id kept), checkBodyStmt.
- **Inside the place's own synth before the decision** (other than C5/C6): synthMember 1336-1351
  (dotBeforeMember, moduleMember, numberType, namedType: not value places; `hands(obj)` is the same
  object in both), synthIndex 1530-1550 (instTarget, `hands(object)`), memberOf 134 (index-callee
  object: a path object), indexInto 1707 (`index_use` form defaults to `.read`, the same wording
  as makeViewOf's `.read`).

## Counts

- (c): 7 site groups (C1-C7). C1 and C2 cover about 25 lines of receiver and chain code, C4
  covers 7 uses of `mode`, C3 covers 3 headers.
- (a): about 60 functions / about 190 inspection lines.
- (b): about 95 functions / about 300 inspection lines (the 710-line grep index, less the (a)/(c)
  sites and the doc-comment hits).

## Cross-cutting requirements found on the way (not kind tests, but needed for twin equality)

1. Quiet or tentative synths (argFound, fallbackGives, synthQuiet in headers, flow.zig:668) will
   project in place. The overwrite, and the `projected` ids, must survive `ctx.rollback`.
   Otherwise caches keyed by id (arg_types, fallbacks.types) hold `?T` for a node that is bare
   again.
2. `projected` must hold the read's id (the original) and `x'`'s id, as `wrap` does today
   (made/markedBefore/readStarts/unmarkedIn/noteWritten).
3. On overwrite, set stale `items[2..]` to `.nil` (holders keep len 3).
