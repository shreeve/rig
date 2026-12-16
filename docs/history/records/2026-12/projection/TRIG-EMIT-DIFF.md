# Why Trig runs 0.065% more instructions on Rig v0.7.4

The question: Trig's checker, built with Rig v0.7.4's release commit
bba976654, retires 0.065% more instructions than when built with 236252c0a.
Trig's source is the same. The v0.7.4 notes say "the code each program
makes is the same".

**Answer.** The read-view projection, turned on by default in **dc021fd1c**
("check: the read-view projection is the rule, on unless RIG_PROJECTION=0"),
changes Trig's emitted Zig. 6411e0955 added the projection behind
`RIG_PROJECTION=1`. A bare place that is reached through a read view (`@f`
inside a `?@` method, `p.key` of a loop item over `?m`) is now rewritten in
the tree as the `?x` it means (`projection.zig: project`). Two older pieces
of the compiler treat that `(read x)` node differently from the bare place
0.7.3 saw:

1. **Clone of a String place (`+@name`)** goes through emit's `?String`
   clone arm: `rig.String.of(.{ x.bytes() })` (a `noinline ofText` call)
   instead of `x.clone()`. There are 133 sites in 96 functions, mostly in
   module resolution and paths (tspath, compiler, module, tsoptions,
   symlinks, outputpaths, packagejson).
2. **The inlining size rule counts each `(read x)` as an operation**
   (`accounts.zig` `op`: `if (kind != .kwarg) w.ops += 1`). The projected
   reads push some bodies past `inlining.max_size` (60), and the totals
   then shift: 11 functions change `inline` status. Eight lose it,
   including the checker's `get_declaration_of_kind`,
   `get_declaration_node_flags_from_symbol`, `module_source_file` and
   `each_union_contains`, so each call now has a call, a preempt section
   and a `tickCall`. Three gain it (`is_constant_variable`,
   `get_effective_parameter_declaration`, `is_non_generic_top_level_type`).

The other differences change nothing at run time: `(&x).*` around a place
(41), `rig.eql`/`rig.hash`/`rig.compare` given `s.bytes()` in place of the
String (10), `rig.viewed(T, rig.readView(&x))` in std's `List.contains` and
Trig's core (2), and a call's result held in a temporary slice whose drop
does nothing (3). The last is the one difference the notes already name for
a bare form and its `?` twin.

## Method

- Rig binaries: `tools/baseline` for 236252c0a, bba976654, 6411e0955,
  dc021fd1c and dc021fd1c^. The patched Rig was built in the worktree
  `wt new emitdiff-074 bba976654` (removed after).
- Trig: `git archive HEAD` of ~/Data/Code/trig (62891c7c, pinned to
  236252c0a; read only) into the scratchpad, laid out as
  tools/bench/burst-build does it (src/* plus tools/trig/release/checks and
  tools/trig/main.rig). Its libtrees were generated once, with the base Rig,
  and both sides use them.
- Release Zig without compiling: `rig build --release` with `ZIG` set to a
  stand-in that fails, the trick tools/drop-redundant-views uses, and a
  separate `RIG_OUT_DIR` for each side. All 87 files were compared after
  normalizing `__rig_*_N` numbering and the out dir in embed paths.
- Files that differ (base → 0.7.4): checker 81 lines, compiler 52, module
  24, tspath 21, tsoptions 18, packagejson 16, outputpaths 12, core 9,
  execute 8, symlinks 8, ast 5, vfsmatch 5, parser 4, sourcemap 4,
  declarations 2, vfs 2, and one line each in std bigint, std prelude, jsnum,
  modulespecifiers, printer and transformers.

## Bisection

| Emit | vs 236252c0a |
|---|---|
| bba976654, `RIG_PROJECTION=0` | **identical** (all 87 files) |
| bba976654, default (on) | the differences above |
| dc021fd1c, on vs off at the same commit | the same set: 133 clones, the same 11 inline flips, the same cosmetic forms |
| 6411e0955, `RIG_PROJECTION=1` | Trig does not check (`?(T?)` inference not yet fixed) |

So the typecheck `?(T?)` inference, the lower/modules copy-bound change,
the sema changes, the std `?` removals, std/http and std/terminal add
nothing to Trig's Zig. Every difference is the projection, from the commit
that turned it on (dc021fd1c, which reached main in the #1515 merge
bba976654). The construct itself is 6411e0955's (`project` rewrites the
place to `(read place)`). It meets emit's `?String` clone arm and
accounts' op count, both older than this range.

## Judgment

- **Intended or not?** It is a side effect of an intended feature, the
  implicit read-view projection, not a planned change to emitted code.
  tools/drop-redundant-views proved that the bare form and its written `?`
  emit alike under 0.7.4. It never compared a bare form under 0.7.4 with
  the same bare form under 0.7.3, which 0.7.3 read as a plain place. That
  comparison is the one that changed.
- **Is the extra work real?** Yes, though it is small. (a) `String.of(.{s})`
  is a `noinline` `ofText` call (sum the lengths, allocate, copy), where
  `String.clone` is a plain function LLVM can inline: one extra call and
  return per clone, on paths that run per file and per module lookup.
  (b) The four checker helpers that lost `inline` are on checker paths, and
  each call now pays for a call, its preempt-section placement and a
  `tickCall`. The three that gained `inline` save some of that back. The
  cosmetic forms should compile to the same code (`bytes()` returns
  `list.items`; `readView` of a String is its bytes; dropping a slice does
  nothing).
- **Can it be avoided without changing behavior?** Yes. There are two
  small changes, both emit-only (see trig-emit-diff/experiment.patch):
  1. emit.zig, `.clone` `.text` arm: when the operand is `(read p)` and
     `p` is a String place, emit `p.clone()`. This is the same move
     5dac6c05b made for `.len`.
  2. The inlining count: do not count a `(read x)` that the projection
     made. In the experiment, `Checker.projected` is kept in a
     `SemContext.projected_nodes` set that accounts reads. A cleaner form
     is a parser mark like `self_sigil`.

  With both changes, Trig's emit matches 236252c0a except for the cosmetic
  forms above and one dead function (`range_dependencies`, which has no
  callers). Measured result: see "Measurement" below.

  *Alternative to change 2:* never count a `read`, whether written or
  projected, because a read view emits no operation. That is simpler and
  keeps "bare = twin" exact, but it also changes 0.7.3's decisions where
  `?` is written. On Trig, 12 more functions are inlined
  (`check_collisions_for_declaration_name`, `is_alias_resolved_to_value`,
  ...). That is an inlining change with its own speed trade-off, so it is
  for the owner to decide.
- **Is the notes' sentence wrong?** Yes, for programs that read places
  through read views, which includes Trig. Suggested wording for
  docs/releases/v0.7.4.md (line 5–6), if the fixes do not land first:

  > Nothing 0.7.3 accepts is rejected, and each program behaves the same.
  > Its generated code is the same except where a place reached through a
  > read view is now read as that view: a clone of such a String is built
  > from its bytes, and the implicit `?` counts toward the inlining limit,
  > so a few functions change inlining (Trig: 133 clones, 11 functions;
  > 0.065% more instructions).

  If both fixes land in a 0.7.4.x or 0.7.5, the sentence can stay true for
  that release, as "the code each program makes is the same, except where
  a `?` twin holds a call's result in a temporary first". That is the
  3-site case already documented.

## Measurement (Mac, arm64)

Three Trig checker release builds were made from the same tree and libtrees
(`rig build --release`, one unit, through `ripsaw run -l rig:build`):
base (236252c0a), new (bba976654) and fix (bba976654 plus both changes
above). Each was run through Trig's tools/bench/ab with `--instructions`
(`/usr/bin/time -l`), 15 shuffled rounds, an A/A arm, and the six default
projects. All outputs were identical. Median instructions, relative to base:

| project | base | new | fix | A/A |
|---|---|---|---|---|
| mitt | 69.7 M | -0.009% | -0.014% | +0.299% |
| tiny-invariant | 489 M | +0.033% | +0.003% | +0.061% |
| neverthrow | 88.0 M | -0.072% | +0.043% | +0.280% |
| superstruct | 172 M | -0.026% | +0.005% | +0.132% |
| zod3 | 950 M | -0.021% | -0.007% | +0.029% |
| ts-pattern | 6.32 G | -0.004% | +0.009% | +0.007% |

On the Mac the A/A spread (up to 0.3% on small projects) is larger than
the 0.065% reported, and on ts-pattern, the largest run, new vs base is
-0.004%. So the Mac cannot confirm the rise, and it cannot show that the
fix removes it. On arm64 the effect is under about 0.02%. The 0.065%
figure, uniform across 17 projects, needs pup's perf (x86) to confirm the
fix. Pup was not used here. The emit evidence stands on its own: with the
two changes, Trig's emitted Zig matches 236252c0a's apart from the forms
that change nothing at run time.

## Files

- trig-emit-diff/base-vs-074.diff: the normalized emit diff, 236252c0a
  vs bba976654.
- trig-emit-diff/base-vs-patched.diff: the same diff with both changes
  applied.
- trig-emit-diff/categories.txt: each category with an example.
- trig-emit-diff/experiment.patch: the two changes, applied to bba976654.
  This is an experiment, not a reviewed fix.
- trig-emit-diff/ab.out and ab-summary.txt: the Mac A/B.

The worktree emitdiff-074 and its branch were removed. Nothing was
committed. Trig was only read (`git archive`).
