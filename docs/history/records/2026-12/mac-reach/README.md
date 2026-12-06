# Preemption past an arm64 call's reach on the Mac (2026-12-05)

On arm64 macOS a program that makes tasks is built to be preempted: its
code goes in `__TEXT,__rig_text`, and the runtime stops a task only
there (`sched.findCode`). Zig 0.17's Mach-O linker folds every section
marked as instructions into `__text`, so `bin/rig` linked a copy of the
object with the section's flags cleared (`keepCodeApart`); the linker
makes range-extension stubs only for sections of instructions, so past
128 MiB a call would land in the wrong code, and `checkCodeReach` failed
the build. Trig's debug packs (16 units) reached 131-139 MiB.

Part 1 (branch `mac-reach`, owner-approved): past the reach a debug build
is linked again from the objects as Zig wrote them, without preemption,
with a note; a release build still fails; the monitor sends no signal
when no code is found.

This spike (branch `mac-reach-spike`) keeps preemption at any size: link
the objects as Zig wrote them, flags intact, find the program's code in
`__text` after the link, and write its ranges into the executable
(`sched.CodeWord`, as `--bolt` builds do on Linux).

## 1. Does the folded code stay together?

Yes: one run for each object, with the linker's stubs told apart by name.

- Zig 0.17 lays out its input objects in the order of their paths, not
  of the command line: the same objects given first, in the middle, or
  last gave identical symbol tables; a padding object named
  `__aaa_pad.o` beside the units was laid out first.
- Within `__text`, each object's own `__text` functions come first, then
  its `__rig_text` ones, together. Trig at ts71-rc (46fbd03b), debug:
  6 units give 7 runs of the program's functions (a 16 KiB run for the
  anchor, `rt.programSectionAnchor`, and one per unit); 16 units give 17.
  Runs alternate strictly with the runtime's code; no name is defined in
  both an object's `__rig_text` and another of its sections of code
  (1,817 program names repeat across units, all of them the program's).
- The linker's stubs are symbols named `<target>__thunk`
  (`adrp x16; add x16; br x16`), placed in a group after about 124 MiB
  of functions and at the end. Trig with 16 units (121 MiB of `__text`)
  has one group, of 123 stubs for imported functions, at the end. With
  20 MiB of padding functions laid out first (141 MiB), a group of 554
  stubs fell at 0x107b04104, between two of unit 14's runtime
  functions, and 107 at the end. Where a group falls follows size, not
  objects, so one may fall between two of the program's functions; the
  ranges are cut there.
- A padding object of one 20 MiB function made Zig fail ("failed to
  resolve relocations and write atoms: Overflow"); the same 20 MiB as
  20 functions linked and ran. Rig's functions are far smaller.

## 2. How `bin/rig` finds the ranges

By name (src/macho_seal.zig): the program's functions are the objects'
symbols defined in `__rig_text` and in no other section of code; in the
executable, the ranges are the runs of the program's functions, cut by
any other symbol (the runtime's, Zig's library's, a stub). Each run
ends where its last function does, as long as the function's object
says (to its next symbol in `__rig_text`); past that, up to the next
symbol, only the linker's zero padding may lie, or the seal fails: code
that a future linker added without a symbol, such as a stub, never
falls in a range. A name in both sets counts as the runtime's, the safe
side. The ranges go into the runtime's word (src/code_word.zig, shared
by the runtime and `bin/rig`), alone in the section `__DATA,__rig_word`
on the Mac, since a release build merges the runtime's variables and
leaves it no symbol; the page that holds it is hashed again in each
code directory of the linker's ad hoc signature, and every page is
checked against its hash before the file is written (`codesign -v
--strict` passes; no external tool). The runtime reads the word on the Mac as it does after
BOLT (`fromWord`); `max_code_ranges` grows from 8 to 64.

Robustness: it needs the executable's local symbols, which every build
has but a `--strip` one; a stripped build keeps its section apart, and
Part 1's rule. Any failure to find the code (no symbols, no word, more
than 64 ranges, code with no name, an unknown signature) prints a note
saying which, and falls back to the apart link. It depends on Zig
0.17's layout (object by object), which the sealer itself checks as
above; test/cli/_sealed.py checks each sealed executable apart from
the sealer (preempt_section.sh, preempt_reach.sh): every symbol in a
range is one of the program's functions, only zeros follow each
range's last function to the next symbol, and a range starts on a 16
KiB boundary unless something else cut its run there.

## 3. x15 and thread-locals

The object is the same one `test/cli/preempt_section.sh` already reads
(the apart copy differed only in the section's flags), and each range
holds only that object's `__rig_text` functions: the checks for x15 and
TLV relocations on the object stand. The linker adds only stubs, which
use x16 and no thread-local, and are outside the ranges.

## 4. Cost

Trig, 16 units, debug, on the loaded Mac:

- Link: folded 1.8 and 2.3 s, apart 2.1, 2.3 and 2.0 s (no difference).
- Finding and writing the ranges: 1.2 s for the 164 MB executable with
  the sealer built in debug mode (bin/rig's build is ReleaseSafe).
- Size: 171,063,272 bytes folded, 170,873,736 apart (0.11% larger);
  `__TEXT` 54 KB smaller.
- No dSYM: `dsymutil` took 8 s a build and wrote 232 MB.
- Span: the apart layout puts `__TEXT,__const` and `__cstring` (18 MiB
  for Trig: 13.85 MiB `__const`, 10.67 of it libtrees' embeds, and
  4.19 MiB `__cstring`) between `__text` and `__rig_text`. The 16-unit
  build spans 139 MiB apart; its folded `__text` is 121 MiB, all of the
  program's code and the runtime's.

## Results of the prototype

Branch `mac-reach-spike` (on `mac-reach` after the review's fixes):
src/macho_seal.zig; `linkSealed` in `buildSplit`, `buildApart` (`rig
build` of one unit, `rig run`, `rig test`) and `rig batch build
--preempt`; `--pgo` (release only) keeps the section apart; the runtime
reads the word on Mach-O (`findSection`, `fromWord`); `max_code_ranges`
64 in sched.zig and bolt.zig.

- **Trig, 16 units, debug** (ts71-rc, the spike's bin/rig): built in
  1017 s with no note, no `__rig_text`, no dSYM; 17 ranges, 88.6 MiB of
  the program's code; `codesign -v` passes. On 300 generated files
  with `--fast`, 6 runs print the same 300 diagnostics as the folded
  build without preemption, with 4 to 8 preemptions a run (one run: 39
  signals, 30 outside the program's code).
- **A stub group inside the program's code:** the same objects linked
  after a 23 MiB padding object (144 MiB of `__text`): 761 stubs, a group
  of 654 at 0x107b05e14 inside unit 13's run, which the sealer cut (18
  ranges; range 14 starts just past the group); no stub in any range;
  3 runs print the same diagnostics, preempted 4 to 6 times.
- **Span, before and after:** 139 MiB apart (code and the 18 MiB of
  constants between) against 121 MiB of `__text` folded. After Trig's
  own trims (its NEEDS.md item 93: 111.3 MiB debug, 118.4 MiB for the
  light-gate pack at 16 units, apart) the folded spans are about 18 MiB
  smaller still; the spike's builds have no limit at 128 MiB either way.
- **Tests** (one at a time, as the suite runs them): preempt_reach
  (sealed builds preempted past a lowered reach through each path, the
  kept build, a valid signature; `--strip` builds under Part 1's rule,
  fair at waiting points), preempt_section (the object's checks, and on
  the sealed executables: ranges on 16 KiB boundaries or just past a
  stub group, no stub inside), preempt_cover, _reads, _align, _spin,
  _forks, _foreign, preempt_trace (a panic's trace shows the program's
  line with no dSYM, and no build runs `dsymutil`): all pass.
  `zig build test` passes. The core suite was not run (the Mac was
  loaded to 30-120).
- **Not done:** `--pgo` sealing. A Zig upgrade that changes the layout
  makes the seal fail with a note (or more ranges), and one that adds
  code without a symbol fails it too (`UnnamedCode`); test/cli/_sealed.py
  checks each sealed executable apart from the sealer.

## Review round (2026-12-06)

An independent review found no bug and asked for guards; all are in:

- Each range ends where its last function does, as long as one of its
  objects says; past it only zeros may lie up to the next symbol, or the
  seal fails (`UnnamedCode`). Units can hold copies of one name with
  different lengths (Trig: `create_promise_type` at 0xa0 and 0x1c0), so
  the sealer takes the shortest length followed only by zeros.
- test/cli/_sealed.py checks each sealed executable apart from the
  sealer (preempt_section.sh, preempt_reach.sh); on Trig's 16-unit
  build it passes, and it fails on a copy whose range was made longer or
  started earlier.
- Unit tests of macho_seal.zig: ranges from a synthetic object and
  executable (padding, a stub, a name shared with the runtime's, code
  with no name, a stripped executable, 65 runs), and a page of the
  test's own executable changed and hashed again, which
  `codesign -v --strict` accepts, and rejects unhashed.
- One definition of the word for the runtime and `bin/rig`
  (src/code_word.zig, written beside the runtime). On the Mac it is
  alone in `__DATA,__rig_word`: a release build merged it into
  `__MergedGlobals`, with no symbol, and a program holding the magic's
  text fell back.
- Every page is checked against its hash before the file is written,
  the signature's tables are read with bounds, and only the word and
  the signature are written back.
- A failed seal's note says why in words.

After it, Trig's 16-unit debug build is sealed in 17 ranges, passes
`codesign -v --strict` and _sealed.py, and on the 300 generated files
prints the same diagnostics in 3 runs, preempted 4 to 5 times each.

Verdict: the evidence is clean. The spike is ready to be reviewed as a
PR on top of Part 1.
