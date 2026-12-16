# Review: the implicit read-view projection (origin/projection 5dac6c05b, RIG_PROJECTION=1)

Independent soundness review, 2026-12-15. Probes and harness: `probes/proj/` (gen in each probe batch; `p.sh NAME`
checks NAME.rig flag on against NAME.q.rig, its `?` twin, flag off, diffs `rig emit` debug and --release, and with
RUN=1 runs both, RIG_SANITIZE=1 and --release; `onoff.sh` compares one source flag off vs on; `offcmp.py` compares
main 0396af4f5 and the branch, flag off). Results in `probes/proj/r*.txt`.

## Verdict

No unsoundness found. The design carries it: every projected place is rewritten in the tree as the `?x` a user could
write, the statement's facts are rolled back, and the statement is checked again, so the loan check, lower and emit see
only twins. Every accepted probe ran clean in both modes and printed what its twin printed; every rejected probe was
rejected by the same loan error as its twin. One spec deviation (Medium), three Low/Info items.

## Findings

### M1 (Medium): a Map loop's value names start a path even over an owner or a write view (no mark asked)

```rig
sub main()
  m = Map[Int, In]()
  !m.put(1, mki("a"))
  k: ?String = "q"
  for a, v in m          # m: a local owner, read bare (also: mh.m, and m: !Map[...])
    k = v.name           # main: "a view of `v.name` is kept here, so it is written `?v.name`"; flag on: accepted
    print(a)
  print(k)
```

Spec item 1 (B+: a name a header binds over an owner read bare is for use) and item 2 (write views) say MARK. Flag on
accepts `map_own`, `map_fld_own`, `map_w` (`!out.push(v.name)` from `m: !Map`), `map_w2`. Not unsound: the twin
`?v.name` keeps the loan on `m` (`map_own_chg`: `!m.clear()` after is rejected as for the twin), and outputs match.
The corpus misses it because its Map values are `String` (no field to project); Set loops, `for i, x in rs`,
`for x in t.lines()`, chains, `if m.get(1) as v` are all MARK as on main.

Likely cause: `for k, v in m` binds `v` to a part of the loop's hidden item (`ViewCheck.checkKeptSet`,
views.zig:2441-2445, subject `item.value`, `whole = true`); `headerViews` then asks `isStart(item.value)`, and
projection.zig:186 (`if (p.isKind(.member) or p.isKind(.index)) return true`, Q2) takes the item's view-typed field as a
view found part-way. Q2 should not apply to a path rooted at a hidden leaf: resolve its root through `hidden_values`
(the loop's source) instead.

### L1 (Low): generic `-> T` returning `b.value`: bare and twin give different errors

`fun cp[T](b: ?Bx[T]) -> T` / `b.value`: flag on says "expected `T`, got `?T`; ... write `+b.value` to clone it"; the
twin `?b.value` says "`fun cp[T]` copies a `T`: write `[T: Copy]`". Following the bare hint gives a second error
(`[T: Clone]`). Same verdict, different text; `ownerExpected` should not fire where the expected type is a bare type
parameter.

### L2 (Info): `+r.name` (accepted on main) emits different debug Zig with the flag on

`return r.name.clone()` becomes `return rig.String.of(.{ r.name.bytes() })`, which is exactly the twin `+?r.name`'s
Zig; --release is the same. Spelling-consistent, but the flag changes the Zig of programs main accepts. Fine for
the experiment; note for the cost/adoption look.

### L3 (Info): messages

No message says "implicit" or names a walk (`grep` of the diff; probes). The `?@`->`!@` and `?P`->`!P` flip
(`flip_m`, `flip_p`) does not give the spec's "a read view kept from a write view takes a `?`, at the keep": it gives
main's "cannot return a view of `k`, which belongs to this function" at the return, the same as main gives for the
bare `?` version. That is the known missing-marks follow-up (Q9/Q14), not new.

## Flag off == main

Code: every hook is guarded (`sema.projection`, `projection_stats`, or an empty `projected` set), but the emit fix
(emit.zig, `?s.f.is_empty()`), which is unguarded by design. Test: `offcmp.py` over 150 random corpus rows and 127
probe files, main vs branch flag off, `check` output and `emit` debug and --release: 0 differ. The emit change only
alters Zig that main could not build (`em1.rig`: main fails `zig run`; branch prints `false 2 false 1 false 1`). It
belongs on main on its own.

## The 376 rows the builder calls mislabelled

Checked 20 (seed 11, `probes/proj/c20/`): 13 are headers over a `?` parameter written bare (`match s`, `for v in s`,
`if s matches`, `s.find(..) as v`, `while s as v`, `s: ?List[R]`/`?ER`/`?(R?)`) that return or keep `v.name`, 1 is
`for x in ?ps` (bptrap part_fld_own). The spec names "a name a header binds over a view subject (B+)" as a read view,
and its own example (`for q in ps` with `ps: ?List[P]`, `k = q.name  # a view`) settles it: these are OK, or OWN where
the owner changes after (`chgo`, `chgt`), which is what flag on gives. **The builder is right; the corpus labels
(bplus twins.py `wf(mark and hm == '-')`) are wrong.** The other 6 (`bp.part.while`, 3 bare and 3 with `?` written) are invalid programs:
`return ...` then `break` is "unreachable code" on main and flag on, `?` forms included; those rows test nothing.

## Attacks that held (all bare == twin verdict, runs equal)

Q1 call starts (`first(?mkrs())`, `passi(?mki())`, `pass(?rr).inn.nam()`); Q2 views part-way in made and local holders
(`mkw(?rr).r`, `W(r: ?mkr())`, `Bx(value: ?mkr())`, `[?mkr()][0]`); Q3 local handle (MARK kept); handles and boxes
part-way (`r.sh.name`, `r.bx`); generics at Int and String (`get`, `Bx.at`, `[T: Copy]`); closures (`|?r| r.name`,
owned closure rejected as twin); tasks (`work(r.name)&` across a reassign: rejected; joined: runs); loop re-pointing;
match arms writing the owner; slices, arrays, `idv`, `trim`, Map `get ??`; destructured results (`a, b = two(?rr)`);
for-use names laundered through locals (`y = pass(x)`, `y = x`: first error kept, the second report dropped).


## Round 2 (2026-12-15, origin/projection ccb640fa4)

Probes: `probes/proj2/` (`gen.py` + `kinds.json` for M1, `ev.py` judges them; `samp.py` for the corrections sample;
`offcmp.py` for flag off). Results: `m1.txt`, `m1b.txt`, `samp.txt`, `t1/` (traps-m1).

### M1 fix (badc095dc): holds, with one new false rejection (M2, Medium)

traps-m1.jsonl: 130 of 130 as labelled (39 MARK, 91 OK), flag on, judge.py. My 28 probes (`m1.txt`, `m1b.txt`): Maps
nested in objects (`h.m`, `o.h.m`), Map of Maps (`h.mm` then `mm`), `for e in m` (`e.value.name`), `values()` with and
without a chain, a `for`-use name holding the Map (`for h in hs` / `for a, v in h.m`), generic Maps (`[K]` over `!Map`
and `?Map`, `Map[Int, Bx[T]]`), String keys, loans after (`!h.m.clear()`). Every owner and write-view start is MARK as
on main; every read-view start gives the twin's verdict and runs clean (sanitize, --release, same output as the twin).
No unsoundness.

**M2 (Medium, false rejection, new with the fix):** a Map loop over a read view *held in a field* of an owner or a
write view (Q2) asks for a `?`:

```rig
obj HV
  m: ?Map[Int, In]
sub main()
  h = mkhm()                 # an HM whose m: Map[Int, In] holds 1 -> In("a")
  hv = HV(m: ?h.m)
  k: ?String = "q"
  for a, v in hv.m           # also `fun f(w: !HV)` / `for a, v in w.m`
    print(a)
    k = v.name               # flag on: "a view of `v.name` is kept here, so it is written `?v.name`"
  print(k)
```

The `?` twin is accepted; the same view field gives views in a List loop (`for v in hl.xs`) and `if hv.m.get(1) as
v`. Likely cause: `readStarts` on the loop's `?hv.m.items()` self goes to `through(hv.m)`, which starts at `hv.m`'s
object and never asks whether `hv.m` itself is a view (`isStart(o)` when `o`'s type is a read view). traps-m1 has no
view-field holder (`fld`/`own`/`q`/`rv`/`wv` only).

L1 fix (ccb640fa4): `g3` now gives the twin's "`fun cp[T]` copies a `T`: write `[T: Copy]`".

### Flag off == main at ccb640fa4

main 0396af4f5 vs ccb640fa4, flag off, `check` + `emit` debug and --release, 150 corpus rows (seed 1215) + 268 probe
files: 1 differs, `em1.rig`, the unguarded emit fix (main's Zig does not build there), as in round 1.

### The 376 -> 292 reconciliation

376 is judge lines, not rows. From the builder's first-round output (`projection/work/corpus/full2/bad-on.txt`, at
b27073c03), the families `bp.part.*:ret:*` and `bptrap.part_*` give 388 lines on 238 rows; the builder's 376 leaves
out 12 of the 18 class-3 `bp.part.while` lines (it counted 6 as group C and the rest under 3 A). Every one of the 238
rows is in corrections.json: 198 A (330 lines), 4 B (4 lines), 36 C. The 376 = 330 + 4 + 42 (24 C rows: 6 class 3 and
18 rows in two class-5 kinds). corrections.json's 292 = A 216 (198 + 18 `bp.part.vals` rows that `values()` over a
`?Map` now accepts, at ccb640fa4) + B 4 + C 72 (the 36 above + 36 `while` rows the judge never flagged, as their
rejection matched the label). All 72 `bp.part.while:*:ret` rows have `return` then `break` (checked textually).
Note: my round-1 sample (seed 11) was drawn from the 238 rows, not exactly the builder's 376.

### Corrections sample (seed 20261215: `random.seed`, then `random.sample(sorted ids, k)`, A then C)

- A (15): bp.part.if:own:deep:ret:chgt:--, bp.part.find:own:otr:ret:chgo:--, bp.part.last:own:own:ret:chgt:--, bp.part.fori:own:otr:ret:none:--, bp.part.mat:own:item:ret:none:--, bp.part.mat:own:ocl:ret:none:--, bp.part.rev:own:deep:ret:chgo:--, bp.part.get:own:otr:ret:chgo:--, bp.part.mat:own:osl:ret:chgt:--, bp.part.find:own:own:ret:chgt:--, bp.part.sli:own:otr:ret:chgt:--, bp.part.fori:own:item:ret:none:--, bp.part.vals:own:own:ret:none:--, bp.part.arr:own:own:ret:chgt:--, bp.part.mat:own:otr:ret:none:--. All are a bare header over a `?` parameter returning a part of its name; flag on gives
  the corrected verdict for all 15 (6 OK, 9 OWN), which is also the keep-`?` sibling's label; the 6 OK run clean
  (sanitize, --release) and print what the sibling prints on main. **CONFIRMED.**
- B (all 4): bptrap.part_call2#?-, bptrap.part_fld#?-, bptrap.part_fld_own#?-, bptrap.part_sl#?-. All `for x in ?ps`; 3 OK run clean with the `#??` sibling's output, part_fld_own
  OWN. **CONFIRMED.**
- C (10): bp.part.while:own:ocl:ret:none:-?, bp.part.while:own:deep:ret:none:??, bp.part.while:own:own:ret:none:--, bp.part.while:own:osl:ret:chgo:--, bp.part.while:own:deep:ret:chgt:-?, bp.part.while:own:ocl:ret:chgt:??, bp.part.while:own:item:ret:chgo:-?, bp.part.while:own:otr:ret:chgt:--, bp.part.while:own:own:ret:chgo:-?, bp.part.while:own:own:ret:none:-?. Flag on rejects all 10 for unreachable code; on main 3 bare ones (C02 `own:own:none`,
  C03 `osl:chgo`, C07 `otr:chgt`) stop at their MARK error first, but the `return`/`break` is there in every row, so
  every one is invalid. **CONFIRMED** (DROP).

No sampled row was labelled right after all. corrections.json is marked CONFIRMED per class, with these ids and the
date (its rows unchanged).


## Round 3 (2026-12-15, origin/projection 8d24183be: the M2 fix)

Probes: `probes/proj3/` (`gen.py`, `kinds.json`, `ev.py`; results `r3.txt`, `zig.txt`). Flag off counts as main
(rounds 1-2), so each twin is judged by the same binary with the switch off.

**M2 fixed; no unsoundness found.** The repro (`for a, v in hv.m` over `hv = HV(m: ?h.m)`) and its write-view form
(`w: !HV`) now give views; 23 probes, every bare verdict = its twin's, all 13 accepted ones run clean (RIG_SANITIZE=1,
--release) printing the twin's output, and emit the twin's Zig, debug and --release (26 of 26):

- view-typed fields not views at run time: `om: (?Map[Int, In])?` some and none (`if hv.om as mm` / `for a, v in mm`);
- the field or holder reassigned inside the loop (`hv.m = ?h2.m`, `hv = HV(..)`, `hi.inner = HV(..)`): accepted as the
  twin is, and sound (the loop and `k` view `h.m`, not the holder);
- the holder moved inside the loop (`g = <hv`), or scoped to an `if` and dropped before `k` is used: accepted, clean;
- the owner changed in or after the loop (`!h.m.clear()`, `h = mkhm()`): rejected, as the twin;
- a view field of a write view's field (`w.hv.m`, `w: !WH`), with the owner changed after: twin's verdicts; rebinding
  `w.hv` inside: rejected as the twin (`keeps h2`);
- nested `hi.inner.m`, a holder in a List (`hs[0].m`, then `!hs.clear()` or `h = ..`), a holder a function returns;
- a generic holder `G[T]`: `G(m: ?h.m)` gives views; `G(m: <h.m)`, local or as `!G[..]`, stays MARK.
