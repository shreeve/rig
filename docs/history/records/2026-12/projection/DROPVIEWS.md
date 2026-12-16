# tools/drop-redundant-views (0.7.4), notes

Branch `dropviews` on origin (no PR), from origin/projection 70b3ff74a; commit 7a85dec2b. Worktree
~/Data/Code/worktrees/rig/dropviews (kept; .zig-cache cleared). Files: tools/drop-redundant-views,
test/cli/drop_views.sh (passes, run by hand with ROOT/RIG set; `swarm test/rig.rip cli.drop_views`).
No src/ change was needed.

## How it works

- Marks: `RIG_PROJECTION=1 RIG_PROJECTION_STATS=1` prints `projection: redundant ? LEN:LINE:COL: TEXT`
  (projection.zig `noteWritten`). LEN is the length of the *checked source*, which for a directory module
  is its files joined in byte order of their names, each ending in `\n` (modules.zig `readDir`); with
  `_test.rig` files when it is a `rig test` root. The tool rebuilds those joined sources, matches LEN, the
  line's text, and the `?` byte, then maps the line to the part file. Unique match or it is not used.
- Every tree is copied to a temp work folder; edits happen only there (dry run), `--write` copies back.
- Zig: per root, debug = `rig emit` (or `rig test` for a root with no main) and release = `rig build
  --release` (or `rig test --release`) with `ZIG` set to a stand-in that fails `build-exe/obj/run/test`
  (passes `zig env` through). Rig writes the whole package before calling Zig, so nothing compiles.
  **`rig emit --release` is a usage error** ("--release applies to run, build, and test"), so
  r073 zig.py's "--release: the same Zig for all" compared two identical error strings: it was vacuous.
- Debug packages carry a site table (`__rig_sites` `.text`/`.lines`) of Rig line:col places, and
  columns after a removed `?` on its line move left by one. Comparison: byte-equal, or byte-equal
  after rewriting the *old* package's places in edited files exactly by the edit (rune columns, as
  `placeAt` counts). Nothing else is loosened. On Trig, 305 package files needed that move.
- A failure (Zig differs, or the check fails) is narrowed by halving the edited files; each culprit file
  is put back whole with the reason. Rounds repeat (max 3) for marks that become redundant; none did.
- Roots: `--root`, else files declaring `sub main(`/`fun main(`; a std tree (holds prelude.rig) uses
  RIG_STD=copy and `rig test std.NAME` for every module (top files and every folder).
- Docs: each ```rig program (with its `file=` modules) is a tree. `reject`/`pending`/`facts` blocks are
  checked for marks but never edited; `fragment` blocks are only counted.

## Dry-run counts (this checkout at 70b3ff74a, flag on)

| tree | found | removed | reverted |
|---|---|---|---|
| examples/ (14 programs) | 8 | 8 | 0 |
| bench/ (24 programs) | 14 | 14 | 0 (bigint 10, par-push 1, shared 3) |
| std/ (all modules incl. nested) | 43 | 43 | 0 (all in std/*.rig top files) |
| docs ```rig blocks (34 .md) | 18 | 18 | 0 (SPEC 8, CORE 2, design/apis 3, learn/01 1, learn/08 4) |
| Trig src copy (4a9fa239) | 1,946 | 1,918 | 28 |

Docs also: 3 marks in `reject` blocks (SPEC.md:7116, :10029, CORE.md:686) not edited; 4 fragment blocks
hold a `?` (never judged). Unreached (no function emitted, no mark): std hint, par, target,
crypto/x25519/table; Trig 93 (72 `_test.rig`, flag/const tables, checks/, glob/).

Trig per directory: checker 1,144; compiler 164 (137 removed); declarations 139; transformers 72; ast 56;
tsoptions 50; core 44; tspath 36; module 33; modulespecifiers 30; collections 20; vfsmatch 16;
packagejson 15; symlinks 13; harness 13; execute 12; tsbaseline 12; printer 11; vfs 9; outputpaths 9;
parser 9; diagnosticwriter 8; lexer 8; semver 8; binder 6; sourcemap 5 (4); slices 2; hashset 1; locale 1.
Run on a copy: src/ plus tools/trig/main.rig and tools/checker/driver.rig as roots (both excluded from
editing) and stand-ins for the generated libtrees/buildinfo modules. ~/Data/Code/trig untouched.

### Reverted (both are STATS false positives: the bare form does not check)

1. src/compiler/fileloader.rig (27 marks put back, 26 of them fine): line 731,
   `par.map(root_files, |?@cfg, ?fs, ?caches, file_name| ...)`. STATS counts a closure capture's `?` as a
   redundant read; removed, the capture list no longer parses ("unexpected ``").
2. src/sourcemap/decoder.rig:53 `Int((?@mappings[..])[i])`: bare `@mappings[..]` is rejected, "a slice of
   a String views it; write `?@mappings[..]`". STATS (the old `projectable` finder) says the one-pass rule
   projects this slice; the one-pass rule does not. For the projection builder: STATS should use the
   one-pass decision and skip captures.

### Why 1,946, not 1,982 or 2,341

- 1,982 = distinct STATS lines from `rig check` of the checker driver alone. Reproduced exactly at
  70b3ff74a: 1,982 = 1,934 in src + 29 in Rig's std (prelude etc.) + 19 in the driver itself
  (tools/checker/driver.rig). The tool counts src only and adds main.rig as a root, which reaches
  12 more (src/execute): 1,934 + 12 = 1,946.
- 2,341 is the other direction: bare places the rule *makes* `?x` (implicit views written nowhere).
  Those have no `?` to remove, so they are not comparable.

## Ideas not built

- Put back single marks, not whole files (fileloader loses 26 good removals to one capture).

## The real release Zig, and zig.py fixed (coordinator 12-15)

- src: `rig emit` takes no `--release` (main.zig: "`--release` applies to run, build, and test"). The release Zig
  is what `rig build --release` writes to RIG_OUT_DIR before it calls Zig. The only emit input a release
  build changes is `places` (emitPackage `.places = mode == .debug and !strip`): no place marks and no
  `__rig_sites` table. A release build is never split into units (`splitCount`), and hook, tests, seeded,
  and pgo are the same as emit's. So release Zig = debug Zig minus marks and site table, which is
  exactly `rig emit`'s stdout for the root (placeSites strips the marks; the table is added later, in writePackage).
  Measured on the corpus: release __rig_main.zig == emit stdout, byte for byte, in all 34,370 bare rows.
- zig.py (v1/r073/proj-review/zig.py, where the old one lived; the old one is kept as zig-vacuous-release.py,
  and zsum.py sits beside it): the debug arm is unchanged (emit stdout, comments stripped). The release arm
  runs `rig build --release` with a stand-in ZIG that fails build-exe/obj/run/test and passes `zig env`
  through, then compares every package file except the runtime, byte for byte. A new `rel_emit` arm records
  release root == emit stdout. The projection gate's own copy (scratchpad gate/in/zig.py, used by g.sh) is
  the projection builder's, so I left it alone; it still has the vacuous arm.
- Rerun on burst through mete (90 tasks), origin/projection 70b3ff74a, RIG_PROJECTION=1, the full6 on.res:
  **pairs 34,370: same debug 34,235, same release 34,235 (not 34,370), release root == emit 34,370.** The
  135 release diffs are exactly the 135 debug diffs, so none is new: path.pas 46, path.res 46, path.mpas 13, path.mres 13,
  path.made 13 (the twin `?pass(r).m.get(1) ?? ...` / `?pass(r).name.trim()` / `+?mkr(?t).name` views the call's
  result, which is held in a temporary; the bare row does not). First diff (path.mpas:mget:cln:none):
  bare `rig.String.of(.{ ((... pass(&__rig_tmp_5)).m.get(1) ...) orelse "none") })` vs the twin, which adds
  `var __rig_tmp_6: ?[]const u8 ... __rig_tmp_6 = (... .m.get(1) ...); ... (__rig_tmp_6 orelse "none")`.
  bp.part.rev 2 and bp.part.fori 2: the twin's source differs (`const zero` vs `var k`).
  Results: v1/r074/projection/work/corpus/zig-release/ (zig.res, zsum.txt). Burst folder deleted.
- The tool already used this path (`rig build --release` + stand-in ZIG, every package file compared); its
  docstring now says why that is the real release Zig.
