# Speed and memory tweaks

The changes, small and large, that made Rig programs, the runtime, std,
or the compiler faster or lighter: what each does, what it gained, where
its code is, and the pull request that tells the rest. Newest first in
each part.

- **The gain** is what its pull request measured then, against Rig as it
  was. Gains don't add up, and later changes moved many of these numbers.
- **pup** is the x86-64 Linux machine, **Mac** the arm64 one. Names such
  as ts-pattern, zod3, mitt, mui and nuxt are projects that Trig, the
  TypeScript checker written in Rig, checks; "4 checkers" or c4 is how
  many tasks check at once. twitter, canada and citm are JSON files.
- **Not here:** what was tried and dropped ([records](../history/records/INDEX.md)),
  and work older than the first pull request.

- [Generated code](#generated-code)
- [Build settings and inlining](#build-settings-and-inlining)
- [Lists, Tables and slices](#lists-tables-and-slices)
- [Maps and sets](#maps-and-sets)
- [Strings and text](#strings-and-text)
- [JSON](#json)
- [Numbers, printing and I/O](#numbers-printing-and-io)
- [Hashing, sorting and crypto](#hashing-sorting-and-crypto)
- [Tasks and scheduler](#tasks-and-scheduler)
- [Memory allocator](#memory-allocator)
- [Network and HTTP](#network-and-http)
- [Compiler speed](#compiler-speed)
- [Replaced since](#replaced-since)

## Generated code

| What it does | Gain | Code | PR |
|---|---|---|---|
| `+` over a join clones the leaf chosen in its branch, as `+` written on each leaf does, not the join's value after it, so the leaves it reads in place need no drop flags | not measured (`+(a if c else b)`: two drop flags fewer) | `src/check/views.zig` `cloneEachLeaf`, `src/typecheck.zig` `spreadClones` | plus-lower |
| A counter of a `for` over a List's or a slice's elements, 0 as the loop starts, added to once an iteration at most and read nowhere else in it, adds without an overflow test, so LLVM vectorizes the loop | 50M-Int `filter(...).count()` 98 ms down to 7 ms on Mac, release | `src/proofs.zig` `countFacts` | [#1434](https://github.com/shreeve/rig/pull/1434) |
| A signed integer narrowed to an unsigned type is bit-cast and tested once instead of twice | not measured | `src/emit.zig` `openUnsignedCast` | [#1350](https://github.com/shreeve/rig/pull/1350) |
| On the Mac the program's code starts on a 16 KiB page, so runtime changes leave its loops put | not measured | `src/runtime.zig` `programSectionAnchor` | [#1180](https://github.com/shreeve/rig/pull/1180) |
| A function that never returns is written with Zig's noreturn result so the compiler ends the path at calls | not measured | `src/returns.zig` `decide` | [#1089](https://github.com/shreeve/rig/pull/1089) |
| A match on a plain enum tells the optimizer the value is a named tag, dropping Zig's corrupt-switch test | 5-variant enum match 18 instructions down to 10 on arm64 | `src/runtime.zig` `namedTag` | [#1084](https://github.com/shreeve/rig/pull/1084) |
| E.from_int(n) becomes a range test when the enum's values fill a range, and a switch otherwise | 50M from_int calls 6.22 s down to 0.12 s on Mac | `src/runtime.zig` `enumFromInt` | [#933](https://github.com/shreeve/rig/pull/933) |
| Small objects of integers filling 8 to 64 bits are held as one word | Trig ts-pattern 1.59% faster, 1.67% fewer cycles on pup | `src/sema.zig` `wordBits` | [#873](https://github.com/shreeve/rig/pull/873) |
| Writing none into a large optional sets only its flag byte instead of zeroing every byte | empty pop 0.26 ns, from 1.94 ns on Mac | `src/runtime.zig` `flagNone` | [#818](https://github.com/shreeve/rig/pull/818) |
| A function with a write view of a String or List keeps its header in a local, so append loops use registers | not measured | `src/lir.zig` `held_header` | [#810](https://github.com/shreeve/rig/pull/810) |
| A large optional result of an API object's method is written straight into the caller's place | ray-dyn 28% fewer cycles safe, 10% fewer fast on Mac | `src/sema.zig` `resultOut` | [#781](https://github.com/shreeve/rig/pull/781) |
| Optional boxes and weak handles (^T?, ~T?) use the null address for none, so they take 8 bytes | 10M-node list peak memory 1033 MB against 1193 MB on pup | `src/runtime.zig` `Niche` | [#773](https://github.com/shreeve/rig/pull/773) |
| The ownership checker skips drops of fields known to be empty; drop queue and last-drop release are cheaper | list push and pop 17-56% less time overall on pup | `src/runtime.zig` `dropLast` | [#773](https://github.com/shreeve/rig/pull/773) |
| Hot runtime helpers skip Zig safety checks that the runtime's own invariants already prove, in optimized builds | Trig ts-pattern 0.83% faster, 1.66% fewer instructions on pup | `src/runtime.zig` `proven_checks` | [#761](https://github.com/shreeve/rig/pull/761) |
| A `rarely` in a branch marks only that branch unlikely, where it marked the code cold | not measured | `src/emit.zig` `unlikely` | [#731](https://github.com/shreeve/rig/pull/731) |
| Indexes masked by length minus one need no bounds test | Trig within noise: no gain measured | `src/proofs.zig` `nonempty` | [#729](https://github.com/shreeve/rig/pull/729) |
| m.lanes() walks a mask's true lanes in the target's fastest form | 1 lane per group 26% faster than bits() on Mac | `src/runtime.zig` `maskTrueLanes` | [#728](https://github.com/shreeve/rig/pull/728) |
| A signed index against a compile-time bound is one unsigned compare | ts-pattern 0.52-0.56% fewer instructions alone | `src/runtime.zig` `indexBelow` | [#705](https://github.com/shreeve/rig/pull/705) |
| Optional results of inlined calls stay in registers instead of going through memory | ts-pattern 1.54% fewer instructions on pup | `src/runtime.zig` `copiedOut` | [#696](https://github.com/shreeve/rig/pull/696) |
| A program pays for the clock and allocation counts only if it names time.since_start or os.memory | twitter on Mac: 6.9% slower on main, 0.7% slower after | `src/alloc.zig` `counts` | [#665](https://github.com/shreeve/rig/pull/665) |
| An object's optional keeps none in a niche so the optional is the size of the object | Cheese? 32 bytes, was 40 | `src/runtime.zig` `Niche` | [#513](https://github.com/shreeve/rig/pull/513) |
| An object that names its none value has an optional the size of the object | not measured | `src/runtime.zig` `nicheOf` | [#502](https://github.com/shreeve/rig/pull/502) |
| A function whose every path ends in a panic is treated as cold and kept out of line | Trig binder cycles 3.3% fewer with go_panic as panic(msg) | `src/rig.zig` `alwaysPanics` | [#464](https://github.com/shreeve/rig/pull/464) |
| Release builds go back to omitting the checks the compiler proves | 2.7% faster on bench/json | `src/main.zig` | [#330](https://github.com/shreeve/rig/pull/330) |
| Wide masks on x86 use pmovmskb through an opaque hold; NEON and WASM get cheaper not/any/all forms | x86 classifier: 120 lane moves to 0 per block | `src/runtime.zig` `maskBitsOpaque` | [#249](https://github.com/shreeve/rig/pull/249) |
| Masks of more than 16 lanes are held as bytes so they stay in vector registers across blocks | 32-lane mask loop 183 to 32 instructions on aarch64 | `src/runtime.zig` `WideMask` | [#191](https://github.com/shreeve/rig/pull/191) |
| Proves a caller's add of a field the callee bounds, so the overflow test is dropped | not measured | `src/proofs.zig` `ResultBound` | [#179](https://github.com/shreeve/rig/pull/179) |
| Proves SIMD byte reads and writes in range, so their bounds tests are dropped | gsoc 5.5% faster, github 2.8% faster on Mac | `src/proofs.zig` `numSize` | [#149](https://github.com/shreeve/rig/pull/149) |
| Wide SIMD byte reads and writes go through unaligned vector pointers | 64-lane read loop: call and spill become two inline loads | `src/runtime.zig` `simdRead` | [#141](https://github.com/shreeve/rig/pull/141) |
| The SIMD mask helpers are inline, so wide masks are no longer moved lane by lane | first32 and first64 lose all lane moves (32 and 64 before) | `src/runtime.zig` `maskAny` | [#140](https://github.com/shreeve/rig/pull/140) |
| Proof pass drops index, byte-access and add checks a guard already made, unit by unit | SWAR loop 15 to 10 instructions, 7 to 4 branches (arm64) | `src/proofs.zig` `provenOf` | [#138](https://github.com/shreeve/rig/pull/138) |
| Mask first() finds the first true lane with one vector-to-register move; any and all use umaxv/uminv | 64-lane scan 0.151 s to 0.066 s | `src/runtime.zig` `maskFirst` | [#132](https://github.com/shreeve/rig/pull/132) |

## Build settings and inlining

| What it does | Gain | Code | PR |
|---|---|---|---|
| With --pgo, inlined functions add at most 4 KiB to one frame owner, cutting Zig build work | Trig release build 70.5% fewer Zig instructions, 8.36 GB against 14.31 GB | `src/inlining.zig` `max_owner_added_bytes` | [#1400](https://github.com/shreeve/rig/pull/1400) |
| An expression statement counts as its operations, so std.json's load is inlined again | twitter 6.5526 to 6.3025 instructions per byte | `src/accounts.zig` `ops` | [#1320](https://github.com/shreeve/rig/pull/1320) |
| Inlining judges a function's expansion after its callees' and raises the expansion limit back to 320 | not measured | `src/inlining.zig` `trim` | [#1316](https://github.com/shreeve/rig/pull/1316) |
| A bolt-laid-out executable keeps its preemption code ranges, found through a word the build writes | Trig 4 checkers 1.1-4.5% fewer cycles on large projects on pup | `src/sched.zig` `CodeWord` | [#1081](https://github.com/shreeve/rig/pull/1081) |
| rig build --strip builds without debug information | Trig release build one unit 687 s down to 224 s on burst | `src/main.zig` `-fstrip` | [#1076](https://github.com/shreeve/rig/pull/1076) |
| The PGO bitcode step runs none of LLVM's passes, since its result was discarded | Trig --pgo build 1,351 s down to 1,253 s on burst | `src/pgo.zig` `-fopt-bisect-limit=0` | [#1076](https://github.com/shreeve/rig/pull/1076) |
| A program built by profile tears down memory at os.exit on the Mac, as other release builds do | Trig superstruct at 8 checkers 15.2% faster on Mac | `src/runtime.zig` `exitNow` | [#1052](https://github.com/shreeve/rig/pull/1052) |
| rig build --release --pgo works on the Mac, linking the instrumented build with Apple's ld | Trig ts-pattern at 1 checker 14.2% faster on Mac | `src/pgo.zig` `build` | [#1047](https://github.com/shreeve/rig/pull/1047) |
| An embedded file on macOS is a local symbol, not a weak one, so dyld binds none at launch | Trig mitt 99.1M instructions down to 89.3M on Mac | `src/runtime.zig` `Embed` | [#963](https://github.com/shreeve/rig/pull/963) |
| An embedded file is placed at 16-byte alignment through an assembler .incbin | Trig release build 465 s against 546 s with @embedFile (one run, Mac) | `src/runtime.zig` `Embed` | [#953](https://github.com/shreeve/rig/pull/953) |
| Release builds pass -fno-stack-protector, leaving out stack canaries | Trig ts-pattern 7.0% fewer instructions, 2.9% fewer cycles on Mac | `src/main.zig` `releaseFlags` | [#855](https://github.com/shreeve/rig/pull/855) |
| A large program's debug build splits into units that compile on every core | Trig debug build 291.5 s down to 30 s on Mac | `src/units.zig` `decide` | [#854](https://github.com/shreeve/rig/pull/854) |
| The yield-check cycle analysis treats each compile-time instance of a function as its own node | spectralnorm self-call 12% fewer cycles on pup, 1.68x on Mac | `src/inlining.zig` `cutCycles` | [#777](https://github.com/shreeve/rig/pull/777) |
| rig build --release --pgo trains LLVM profile-guided optimization on a workload | ts-pattern 10.0-10.5% faster on pup | `src/pgo.zig` | [#698](https://github.com/shreeve/rig/pull/698) |
| Release builds omit frame pointers | ts-pattern 2.7% fewer instructions on pup | `src/main.zig` `releaseFlags` | [#682](https://github.com/shreeve/rig/pull/682) |
| rig build --release --bolt re-lays the release executable by a perf profile (Linux) | ts-pattern 7.90% fewer cycles on pup | `src/bolt.zig` `optimize` | [#506](https://github.com/shreeve/rig/pull/506) |
| Adds called and rarely function markers: a real call, and a real call marked cold | std.json citm 8.3% faster, canada 4.0% faster | `src/inlining.zig` `decide` | [#224](https://github.com/shreeve/rig/pull/224) |
| Removes the cap on inlined calls per function, which had kept a std.json helper out of line | std.json instructions within 0.1% of main, time within noise | `src/inlining.zig` `max_expanded` | [#181](https://github.com/shreeve/rig/pull/181) |
| Inlines functions whose compile-time parameters are all values, per instance; one-call functions skip the expansion limit | std.json citm 7.70 to 6.94 instructions per byte | `src/inlining.zig` `max_expanded` | [#154](https://github.com/shreeve/rig/pull/154) |
| The compiler inlines small functions that are only called, by a size rule with a frame budget | std.json rig-safe: github 13% faster, twitter 8.8% faster | `src/inlining.zig` `decide` | [#125](https://github.com/shreeve/rig/pull/125) |

## Lists, Tables and slices

| What it does | Gain | Code | PR |
|---|---|---|---|
| List.fit gives back room past the elements, and a large block shrinks where it lies | Trig allocator cycles 1-4% fewer; RSS within 0.2% on pup | `src/alloc.zig` `shrinkLarge` | [#1361](https://github.com/shreeve/rig/pull/1361) |
| A Table's length reads as an Int with no test, as a List's does | not measured | `src/runtime.zig` `lenHeld` | [#1239](https://github.com/shreeve/rig/pull/1239) |
| List.extend appends a slice of plain data with one reservation and one copy | not measured | `src/runtime.zig` `extend` | [#1113](https://github.com/shreeve/rig/pull/1113) |
| A signed index tests its bound with one unsigned compare | Trig user instructions 0.6-1.8% fewer on pup | `src/runtime.zig` `indexHeld` | [#1084](https://github.com/shreeve/rig/pull/1084) |
| List.filled(n, 0) takes zeroed memory unwritten, and worker records are written as workers start | Trig peak memory 0.1-0.5% less on Mac, times level | `src/alloc.zig` `allocZeroed` | [#1055](https://github.com/shreeve/rig/pull/1055) |
| A large embedded run is mapped from the executable instead of copied in a macOS release build | Trig zod3 peak memory 68.8 MiB down to 59.3 MiB on Mac | `src/alloc.zig` `mapRun` | [#1008](https://github.com/shreeve/rig/pull/1008) |
| A large embedded run added to an empty List is mapped from the executable instead of copied, on Linux | Trig mitt 17.3% fewer cycles on pup (ceiling build) | `src/alloc.zig` `mapRun` | [#968](https://github.com/shreeve/rig/pull/968) |
| List.clone of plain data copies once with one memcpy instead of cloning each slot | cloning 1,000-element List[Int] 5M times: 0.45 s, was 1.33 s on Mac | `src/runtime.zig` `fromSlice` | [#902](https://github.com/shreeve/rig/pull/902) |
| reverse swaps over half the length with proven indexes, so no bounds checks run | fannkuchredux 9% fewer cycles on Mac and pup | `std/prelude.rig` `List.reverse` | [#777](https://github.com/shreeve/rig/pull/777) |
| xs.prefetch(i) asks for an element ahead of its read, with no range test | branchy lookups 46.8 ns to 11.5 ns on Mac | `src/runtime.zig` `prefetch` | [#730](https://github.com/shreeve/rig/pull/730) |
| List.swap_remove_at removes an element by moving the last one into the gap | remove(0) 63 us against swap_remove_at 4 ns on 100k objects | `src/runtime.zig` `swap_remove_at` | [#720](https://github.com/shreeve/rig/pull/720) |
| Reading a length makes no test, since lengths are at most 2^62-1 by construction | ts-pattern 1.4% faster, zod3 2.9% faster on pup | `src/runtime.zig` `lenOf` | [#538](https://github.com/shreeve/rig/pull/538) |
| Table[T, n] and Slot[n]: indexes with no bounds test, backed by lazily mapped memory | ts-pattern about 3% faster in a stand-in build | `src/table.zig` `Slot` | [#536](https://github.com/shreeve/rig/pull/536) |
| List[T, inline: n] keeps its first n elements inside the List and allocates only past them | 10M short Int Lists: 89 ms to 27 ms | `src/runtime.zig` `ListOf` | [#496](https://github.com/shreeve/rig/pull/496) |
| A List index is tested once against its length; the proof pass bounds Lists and ranges and makes flags | tiny-invariant 12.3% fewer instructions | `src/runtime.zig` `constSlot` | [#477](https://github.com/shreeve/rig/pull/477) |
| Lists, Strings and boxed records skip the byte fill that Zig's safe builds write over new and freed memory | growing Lists, Strings and boxes: 13-14 to 10-11 ms on the Mac | `src/runtime.zig` `allocSlice` | [#407](https://github.com/shreeve/rig/pull/407) |
| List.filled(n, x) makes n copies with one allocation and one memset; resize fills the same way | List.filled(n,0) 80 us against push loop 580 us | `src/runtime.zig` `filled` | [#238](https://github.com/shreeve/rig/pull/238) |
| Clearing a List of plain elements just sets the length; other elements drop through the raw pointer | List[Int].clear O(1), 5 instructions on arm64 | `src/runtime.zig` `clear` | [#130](https://github.com/shreeve/rig/pull/130) |
| List.push and String.push keep a small inlinable fast path with growth out of line; String.clear sets length 0 | not measured | `src/runtime.zig` `push` | [#121](https://github.com/shreeve/rig/pull/121) |

## Maps and sets

| What it does | Gain | Code | PR |
|---|---|---|---|
| HashMap lookups drop safety tests its invariants rule out, and takes clear a lane by writing its group whole | HashMap hits 18-47% faster on pup | `src/unordered.zig` `find` | [#1369](https://github.com/shreeve/rig/pull/1369) |
| HashMap ensure checks the key's home group first and gives the value straight from the slot it found | knucleotide counts 33% less time on pup (4-key table) | `src/unordered.zig` `claimHomeFirst` | [#791](https://github.com/shreeve/rig/pull/791) |
| On x86-64, HashMap growth places entries by group lane counts instead of loading control bytes | growing inserts 7-36% faster on pup (golden Int keys) | `src/unordered.zig` `rehash` | [#786](https://github.com/shreeve/rig/pull/786) |
| A Map takes 64 bytes: its small-table tags share space with the index of a larger table | Trig ts-pattern peak memory 3.5% less on pup | `src/ordered.zig` `OrderedMap` | [#758](https://github.com/shreeve/rig/pull/758) |
| A HashMap walk steps by the table's next_slot with no checked arithmetic; slot prefetch fits 40-byte slots | HashMap iterate on pup from 10-22% behind zig-hash to level | `src/unordered.zig` `next_slot` | [#746](https://github.com/shreeve/rig/pull/746) |
| A plain Map key of at most four words keeps no hash in its entry | ts-pattern peak RSS 3.1% lower on pup | `src/ordered.zig` `wordCount` | [#743](https://github.com/shreeve/rig/pull/743) |
| Adds unordered HashMap and HashSet over zig-hash's table, as compiler built-ins | rnd4000000 hit 7.42 ns against ordered Map 11.48 ns on Mac | `src/unordered.zig` `UnorderedMap` | [#738](https://github.com/shreeve/rig/pull/738) |
| Map and Set sit over compiler built-in tables, OrderedMap and OrderedSet, ported from zig-ordered | ts-pattern 2.2% faster, zod3 5% faster on pup | `src/ordered.zig` `OrderedMap` | [#736](https://github.com/shreeve/rig/pull/736) |

## Strings and text

| What it does | Gain | Code | PR |
|---|---|---|---|
| far's first step compares 16 bytes, and its pair is chosen as indexes so it stays in registers | hit at 256 of 4 KiB: 22% slower to 3% faster on pup E-core | `std/text.zig` `rarest` | [#1378](https://github.com/shreeve/rig/pull/1378) |
| s.prefetch(i) on text asks for byte i with one prefetch instruction and no range test | not measured | `src/check/stdforms.zig` `prefetchCall` | [#1352](https://github.com/shreeve/rig/pull/1352) |
| Text search for a needle of 2+ bytes steps 32 or 64 bytes at a time where the target allows | long hit 37% faster on pup E-core | `std/text.zig` `step_lanes` | [#1351](https://github.com/shreeve/rig/pull/1351) |
| String(a, b) of text pieces allocates once at their summed length and copies each piece once | Trig mui one checker 4.60% fewer instructions on pup | `src/runtime.zig` `ofText` | [#1077](https://github.com/shreeve/rig/pull/1077) |
| std.text's search functions drop Zig safety checks their own invariants prove, in optimized builds | needles of 3-40 bytes 12-44% faster in --release on Mac | `std/text.zig` `proven_checks` | [#988](https://github.com/shreeve/rig/pull/988) |
| Text compares by one byte-equality routine of overlapping word and vector loads, wide even in cold code | time 0.48-0.97 of Zig's at lengths 0-128 on Mac | `src/runtime.zig` `bytesEql` | [#946](https://github.com/shreeve/rig/pull/946) |
| std.terminal bounds its memory on untrusted output: a char keeps at most 64 runes and unused styles are dropped | 2M truecolor SGRs: 164 MB down to 4.8 MB | `std/terminal.rig` `restyle` | [#905](https://github.com/shreeve/rig/pull/905) |
| text.Interner rebuilds at half full instead of four fifths, so lookups probe less | 100k strings: hit 12.6 ns down to 8.6 ns on Mac | `std/text.rig` `id_table_size` | [#905](https://github.com/shreeve/rig/pull/905) |
| find_last is vectorized: find's pair test run backward, with a one-byte form | 1-byte search in 64 KiB text 75,701 ns down to 721 ns | `std/text.zig` `searchLastApart` | [#905](https://github.com/shreeve/rig/pull/905) |
| utf8.is_valid checks 64 bytes at a time with one shared block check | 1 MiB of mixed text 80 us, was 127 us | `std/utf8.rig` `block_errors` | [#903](https://github.com/shreeve/rig/pull/903) |
| std.text find tests 16 places at once instead of calling Zig's one-place-at-a-time search | 3-byte miss over a 2.4 MB text 2,979 us down to 72 us on Mac | `std/text.zig` `findIn` | [#869](https://github.com/shreeve/rig/pull/869) |
| String and List appends grow through one out-of-line function taking the buffer by value, so loops keep it in registers | Trig ts-pattern 1.6% faster on pup | `src/runtime.zig` `growBy` | [#780](https://github.com/shreeve/rig/pull/780) |
| String(...) of up to 256 bytes is built on the stack and allocated once | HashMap str100000 hit 16.25 ns to 6.63 ns on Mac | `src/runtime.zig` `ofPieces` | [#746](https://github.com/shreeve/rig/pull/746) |
| Terminal mode 2027 finds a rune's char class and width in one table lookup | 7.6% fewer cycles on utf8-2027 | `std/char.zig` `char_step_width` | [#427](https://github.com/shreeve/rig/pull/427) |
| std.terminal finds styles by key instead of a linear scan past 32 styles | truecolor output 0.4 MB/s to 202 MB/s | `std/terminal.rig` `intern` | [#411](https://github.com/shreeve/rig/pull/411) |
| std.terminal checks the first 16 bytes of a printable run with two U64 reads (SWAR) | text 8.6% faster, scroll 4.5% faster | `std/terminal.rig` `printable_end` | [#411](https://github.com/shreeve/rig/pull/411) |
| A run of ASCII is widened into terminal cells sixteen at a time | text 35% faster | `std/terminal.zig` `widen` | [#411](https://github.com/shreeve/rig/pull/411) |
| std.terminal decodes UTF-8 in runs and writes them straight into cells | utf8 corpus 222 to 390 MB/s | `std/terminal.rig` `print_utf8` | [#395](https://github.com/shreeve/rig/pull/395) |
| utf8.rune_count and utf16.unit_count count runes in 64-byte SIMD blocks, validating in the same pass | rune_count on non-ASCII text 2664 us to 225 us | `std/utf8.rig` `rune_count` | [#193](https://github.com/shreeve/rig/pull/193) |
| Adds utf8.ascii_end, which finds the first non-ASCII byte by SIMD blocks; is_valid and byte_index use it | hit 129-256 bytes: 47.8 ns to 4.2 ns per call | `std/utf8.rig` `ascii_end` | [#193](https://github.com/shreeve/rig/pull/193) |
| Grapheme tables and decoder are reshaped so the safety checks are provable and removed from hot paths | Latin 11% faster, CJK 11% faster, emoji 6% faster | `std/char.zig` `walk` | [#178](https://github.com/shreeve/rig/pull/178) |
| text.edit_distance reads runes with the new utf8.rune_at decoder instead of a Zig one | edit_distance 2.8x fewer cycles over identifier pairs | `std/text.rig` `edit_distance` | [#170](https://github.com/shreeve/rig/pull/170) |
| String push with keep: stores a whole block with one unaligned store and keeps k bytes; std.json escapes use it | gsoc-2018 4% faster on Mac | `src/runtime.zig` `pushKeep` | [#150](https://github.com/shreeve/rig/pull/150) |

## JSON

| What it does | Gain | Code | PR |
|---|---|---|---|
| A held length is declared non-negative to the optimizer, so bound tests fold to one compare | std.json 0.5-2.5% fewer instructions | `src/runtime.zig` `heldLen` | [#1084](https://github.com/shreeve/rig/pull/1084) |
| Three-byte unicode escapes decode two at a time; indentation after a value is tested 16 pairs at once | twitterescaped 11.4% faster on Mac | `std/json.rig` `three_byte_run` | [#1003](https://github.com/shreeve/rig/pull/1003) |
| A string's first 8 bytes are tested inline before the scan | twitter and twitterescaped 3.5% faster on Mac | `std/json.rig` `special64` | [#984](https://github.com/shreeve/rig/pull/984) |
| A key's colon followed by one space and the value's first byte returns at once | citm_catalog 4.7% faster on Mac | `std/json.rig` `key_at` | [#983](https://github.com/shreeve/rig/pull/983) |
| A key after a comma is parsed inline, a key's colon is taken at once, and short integers exit early | twitter 3.4% faster on Mac | `std/json.rig` `key_at` | [#982](https://github.com/shreeve/rig/pull/982) |
| The json tape's entries and depth are written with wrapping arithmetic, so no overflow check runs | citm_catalog 4.4% faster on Mac | `std/json.rig` `tape` | [#981](https://github.com/shreeve/rig/pull/981) |
| After a separator, a line break and its indentation are skipped as fixed steps | citm_catalog 12.7% faster on Mac | `std/json.rig` `skip_indent` | [#975](https://github.com/shreeve/rig/pull/975) |
| std.json checks an escaped string's length once so safe builds keep an earlier gain | twitter 4.2% faster, github_events 5.7% faster on pup safe | `std/json.rig` `skip_plain_ascii` | [#619](https://github.com/shreeve/rig/pull/619) |
| std.json decides a plain ASCII string with one guarded read, dropping a re-read of the stop byte | twitter 3.5% faster on Mac, 4.3% faster on x86 | `std/json.rig` `string_rest` | [#248](https://github.com/shreeve/rig/pull/248) |
| On x86_64, std.json's string scan starts with 16-lane SIMD instead of SWAR | github_events 9.1% faster on x86 | `std/json.rig` `TIER` | [#221](https://github.com/shreeve/rig/pull/221) |
| std.json checks non-ASCII UTF-8 text 16 bytes at a time with SIMD lookups | twitter 9% faster, github_events 9% faster on Mac | `std/json.rig` `utf8_text` | [#187](https://github.com/shreeve/rig/pull/187) |
| std.json's float conversion is inlined; its rare path moves to a small function | canada 2.7% faster on Mac | `std/json.rig` `settle_hi` | [#167](https://github.com/shreeve/rig/pull/167) |
| std.json keeps nesting in the tape instead of a separate stack list | 1.5% fewer instructions on canada, citm_catalog, twitterescaped | `std/json.rig` `Doc` | [#160](https://github.com/shreeve/rig/pull/160) |

## Numbers, printing and I/O

| What it does | Gain | Code | PR |
|---|---|---|---|
| Float printing uses Zig's coming fp code instead of Ryu | writeFloat of short decimals 32% faster on Mac | `src/fp/fp.zig` `shortest` | [#1411](https://github.com/shreeve/rig/pull/1411) |
| A fold adds the widest vectors the target has, up to 32 bytes, instead of sixteen 16-byte vectors | a recursive sum 12.43 ms to 10.69 on pup | `src/runtime.zig` `foldLanes` | [#1151](https://github.com/shreeve/rig/pull/1151) |
| std.file calls take directory and path buffers from the allocator, so no 0xAA fill runs over large stack buffers | directory walk 48% less user CPU, 3.6% faster on Mac | `std/file.zig` `entriesHere` | [#1082](https://github.com/shreeve/rig/pull/1082) |
| File read, write and sync move a duplicate descriptor of their own into the pool call, with no shared locked table | io.copy per block: 0 dups, 0 locks, 0 allocations (was 2, 4, 2) | `src/net.zig` `callFd` | [#909](https://github.com/shreeve/rig/pull/909) |
| std.file reads a regular file and looks at a path in the calling task, not on the blocking pool | Trig mitt at 4 checkers 6.4% faster on pup | `std/file.zig` `readHere` | [#856](https://github.com/shreeve/rig/pull/856) |
| file.read stops at the file size with one stat; read_dir copies each name once; small reads use the stack | file.read 6 system calls become 4 | `std/file.zig` `read` | [#625](https://github.com/shreeve/rig/pull/625) |
| print is emitted as straight-line code: compile-time text runs are joined and written by one call per length | print site code 1332 to 62 bytes; 5M-line loop 10% faster | `src/runtime.zig` `print` | [#267](https://github.com/shreeve/rig/pull/267) |
| text.parse_int makes one pass with a digit table and skips overflow checks for short digit runs | base 10, 1 digit: 63 to 27 instructions per call | `std/text.zig` `parseLong` | [#192](https://github.com/shreeve/rig/pull/192) |

## Hashing, sorting and crypto

| What it does | Gain | Code | PR |
|---|---|---|---|
| Integer sort uses ipnsort in a Zig kernel that still yields to other tasks | fork qsort one worker 15% faster on Mac; Int sorts 1.65-12.6x faster | `std/sort.zig` `unstable_int` | [#1145](https://github.com/shreeve/rig/pull/1145) |
| sort_by uses driftsort (stable quicksort plus lazy merges), and text compares eight bytes at a time | random records 2^20 from 52.04 to 15.28 ns per element on Mac | `std/prelude.rig` `List.sort_with` | [#1116](https://github.com/shreeve/rig/pull/1116) |
| sort uses pattern-defeating quicksort when equal elements are identical, and swaps small elements as whole values | random Ints 10.3x faster at 4M elements on Mac | `std/prelude.rig` `pdq` | [#1106](https://github.com/shreeve/rig/pull/1106) |
| On x86-64, ChaCha20-Poly1305 over 192 bytes runs Poly1305 on 64-bit limbs, one block at a time | 8192 B seal 3,093 ns against 4,222 ns on pup | `std/crypto/aead.rig` `run_long` | [#814](https://github.com/shreeve/rig/pull/814) |
| An object of integers hashes its words two at a time with one folded multiply per pair | two-word keys: hit 17.1% faster on bench/hash | `src/runtime.zig` `hashWords` | [#711](https://github.com/shreeve/rig/pull/711) |

## Tasks and scheduler

| What it does | Gain | Code | PR |
|---|---|---|---|
| A task made and waited for at once skips tests only woken fibers need; its wait uses plain stores | wake.rig moved 9.0% faster on pup E-cores | `src/sched.zig` `Made` | [#1422](https://github.com/shreeve/rig/pull/1422) |
| A task whose maker is stuck in a C call starts on a sleeping worker instead of waiting | starts at once instead of waiting for the call | `src/sched.zig` `oldestNext` | [#1421](https://github.com/shreeve/rig/pull/1421) |
| A task made into an empty run-next slot wakes a sleeping worker, once per burst | made-task start lag 3002 µs to 7.3 µs at 10 workers on Mac | `src/sched.zig` `wakeForMade` | [#1414](https://github.com/shreeve/rig/pull/1414) |
| On Linux workers run on one thread of each core while they number no more than the cores | nuxt c4 wall 8 ms less, paired median, on pup | `src/sched.zig` `placeWorkers` | [#1386](https://github.com/shreeve/rig/pull/1386) |
| par.map, each and push take cost:, ordering elements costliest first and claiming by the cost left | six giants among 2,000 items 27% less time on Mac | `src/tasks.zig` `CostClaims` | [#1343](https://github.com/shreeve/rig/pull/1343) |
| A burst keeps its first task in a slot, so its maker's in-order wait hands it the worker | Compiler c8 wall 11.2% faster than main on pup | `src/sched.zig` `wakeQueued` | [#1229](https://github.com/shreeve/rig/pull/1229) |
| A burst's first four tasks into full slots swap the slots; later ones go to the ring's tail | Trig mui c8 peak RSS 5.74% less on pup | `src/sched.zig` `wakeQueued` | [#1228](https://github.com/shreeve/rig/pull/1228) |
| main's stack is mapped as a task's, so main runs an idle actor's method inline again | Trig c1 total 3.0-3.4% faster; wins back #1161's 2.5% loss | `src/runtime.zig` `task_stack_extra` | [#1227](https://github.com/shreeve/rig/pull/1227) |
| On Apple silicon a task's record is zeroed a cache line at a time with dc zva before its fill | spawn at 10 workers 125.0 to 107.8 ns on Mac | `src/sched.zig` `claimRecord` | [#1186](https://github.com/shreeve/rig/pull/1186) |
| A burst of tasks goes to the ring, and a task record's size class is found at compile time | bench/tasks spawn 21% faster on pup | `src/alloc.zig` `allocRecord` | [#1183](https://github.com/shreeve/rig/pull/1183) |
| A plain spawn calls its wake instead of inlining it, fills its record in place; record back to 448 bytes | spawn 12-13% faster than main on pup | `src/sched.zig` `startIn` | [#1181](https://github.com/shreeve/rig/pull/1181) |
| A fork not yet started when its waiter reaches it runs on the waiter's own stack | not measured | `src/sched.zig` `runHere` | [#1175](https://github.com/shreeve/rig/pull/1175) |
| A fork's task record lies in its maker's stack frame instead of on the heap | join at one worker 11% faster than #1168 on Mac | `src/sched.zig` `frameRecord` | [#1171](https://github.com/shreeve/rig/pull/1171) |
| The preemption monitor leaves forks (tasks kept in their maker's frame) to the time slice | fork qsort at one worker 15% faster on Mac | `src/sched.zig` `claimWaiting` | [#1168](https://github.com/shreeve/rig/pull/1168) |
| Workers start as main starts, not at the first task, in programs that can make a task | psum at 10 workers 4.9% faster on Mac | `src/sched.zig` `startAhead` | [#1158](https://github.com/shreeve/rig/pull/1158) |
| A handoff's own stores use release or relaxed order instead of full fences | task join 17% faster at one worker on pup | `src/sched.zig` `beginPlainWait` | [#1152](https://github.com/shreeve/rig/pull/1152) |
| On the Mac, worker 0 keeps its sockets' work while its tasks are short | HTTP server CPU per request 40% lower on the Mac | `src/sched.zig` | [#1144](https://github.com/shreeve/rig/pull/1144) |
| On the Mac every descriptor waits in worker 0's poller, so a round trip makes fewer system calls | echo 5.85 µs against 8.05 (27% faster) on Mac | `src/sched.zig` `busyPoller` | [#1143](https://github.com/shreeve/rig/pull/1143) |
| On the Mac a look at a poller uses an immediate kevent call that returns at once | empty look 11.7 µs to 0.16 µs; trivial cycles 12.5% fewer on Mac | `src/sched.zig` `KEVENT_FLAG_IMMEDIATE` | [#1127](https://github.com/shreeve/rig/pull/1127) |
| Of fibers one batch of poller events wakes, only the first takes a local slot; others go to the ring | 4-5% fewer cycles a request on pup | `src/sched.zig` `spread` | [#1123](https://github.com/shreeve/rig/pull/1123) |
| Worker 1 maps the other workers' first stacks and starts them, so main does not wait | psum first call 9.0% faster on Mac | `src/sched.zig` `startRest` | [#1111](https://github.com/shreeve/rig/pull/1111) |
| par.push fills a table's next slots at once on several tasks, one run per task | Trig Ids.of 1.2% faster at c4 and 1.7% at c8 on pup | `src/tasks.zig` `parPushInto` | [#1087](https://github.com/shreeve/rig/pull/1087) |
| A task that cannot need much stack takes a dense one in a shared reservation, so tasks share page tables | memory per task 33.5 KB down to 17.6 KB on Mac | `src/emit.zig` `spawnDense` | [#1045](https://github.com/shreeve/rig/pull/1045) |
| The monitor waits longer between signals to a worker that keeps declining them | signals in a stalled run 11,551 down to 885 on Mac | `src/sched.zig` `resignalAfter` | [#1033](https://github.com/shreeve/rig/pull/1033) |
| A worker switching to a fiber while others wait in its queues wakes an idle worker | four tasks start within 300 us in 8 of 8 rounds, was 1 of 8 | `src/sched.zig` `spread` | [#1032](https://github.com/shreeve/rig/pull/1032) |
| A yield check services its worker's timers and poller on the worker's stack | not measured | `src/sched.zig` `afterTick` | [#1030](https://github.com/shreeve/rig/pull/1030) |
| Stdout flushes, a panic's report and the deadlock walk run on the worker's stack, not the task's | stack need bounded for 6 of 9 task types on pup, was 1 | `src/sched.zig` `onWorkerStack` | [#1023](https://github.com/shreeve/rig/pull/1023) |
| Free task stacks are shared between workers and the surplus is returned to the system in runs | TLB shootdowns with 2 workers 872 down to 10-14 on pup | `src/sched.zig` `Spare` | [#1021](https://github.com/shreeve/rig/pull/1021) |
| A preemption stop switches to the worker's stack before it decides, so a task needs little room below its stack | room below the stack 32 KiB down to 2.9 KiB on arm64 | `src/sched.zig` `preemptSwitch` | [#1020](https://github.com/shreeve/rig/pull/1020) |
| Preemption by signal becomes the default on x86-64 Linux and arm64 macOS, so yield checks leave the code | Trig at one checker 1.3-3.3% faster on pup | `src/sched.zig` `preempted` | [#1007](https://github.com/shreeve/rig/pull/1007) |
| A worker keeps four run-next slots in a circle, so a task made and waited for runs past the ring | hog first step 19-134 ms down to 0.1-0.7 ms with signals on Mac | `src/sched.zig` `lifo_head` | [#1001](https://github.com/shreeve/rig/pull/1001) |
| On the Mac, a release build's os.exit has four workers unmap the program's memory in parallel before exiting | mitt at 8 checkers 18% faster on Mac | `src/sched.zig` `tearDown` | [#987](https://github.com/shreeve/rig/pull/987) |
| A task's maker keeps its worker while idle workers take what it makes | produce row 8.7% faster on Mac | `src/sched.zig` `leftToIdle` | [#977](https://github.com/shreeve/rig/pull/977) |
| RIG_PREEMPT=signal works on arm64 macOS with x15 reserved and a separate code section | Trig 1.9-4.2% fewer instructions on Mac with the option | `src/sched.zig` `preemptEntryArm` | [#976](https://github.com/shreeve/rig/pull/976) |
| Under preemption, locks taken outside the program's code section go uncounted | not measured | `src/sched.zig` `lockApart` | [#972](https://github.com/shreeve/rig/pull/972) |
| Under preemption each scheduler entry a task operation reaches is one never-inlined call | preempted spawn overhead 14.0% down to 7.4% on pup | `src/sched.zig` `commitWait` | [#970](https://github.com/shreeve/rig/pull/970) |
| task.check is a plain yield check, and the last-task wake notifies only when other work waits | check probe 0.05 s down to 0.00 s real, 10 workers | `src/sched.zig` `tick` | [#904](https://github.com/shreeve/rig/pull/904) |
| Each ending task joins a list of ended tasks, so Tasks.dropEnded takes each at its recorded index | not measured | `src/tasks.zig` `dropEnded` | [#904](https://github.com/shreeve/rig/pull/904) |
| A waiter on a blocking-pool call spins 64 times, then yields its thread while the call finishes | Trig mitt 7% faster on pup | `src/sched.zig` `finishing_spins` | [#819](https://github.com/shreeve/rig/pull/819) |
| The allocation behind a one-word *Cell gets a cache line of its own in programs with tasks | Cells of four tasks 0.153-0.366 s down to 0.038 s on Mac | `src/runtime.zig` `cache_line` | [#790](https://github.com/shreeve/rig/pull/790) |
| Each thread's alternate signal stack is an untouched mapping, unmapped when the thread ends | Trig ts-pattern peak memory 2.1% less on pup | `src/runtime.zig` `AltStack` | [#779](https://github.com/shreeve/rig/pull/779) |
| Yield checks call the scheduler through a call that saves every register, so they cost surrounding code no registers | ts-pattern 1.9% fewer instructions in release | `src/runtime.zig` `callKeeping` | [#706](https://github.com/shreeve/rig/pull/706) |
| The scheduler's spin lock waits by reading and never yields, fixing pool lock contention | 200 file-reading tasks median 0.60 s to 0.57 s on pup | `src/sched.zig` `SpinLock` | [#683](https://github.com/shreeve/rig/pull/683) |
| Yield checks sit only in a feedback vertex set of the call graph; loops count turns in the continue expression | ts-pattern 2.0% faster, 5.1% fewer instructions on pup | `src/inlining.zig` `cutCycles` | [#677](https://github.com/shreeve/rig/pull/677) |
| The blocking pool keeps a few threads busy instead of waking one per call | loco 15-16% faster than main's default | `src/sched.zig` `soft` | [#624](https://github.com/shreeve/rig/pull/624) |
| Each scheduler worker starts on a cache line and fills whole lines | yield 9.46 ns to 5.03 ns on Mac | `src/sched.zig` `Worker` | [#552](https://github.com/shreeve/rig/pull/552) |
| A task woken to run next on its waker's worker wakes no other worker, so a ping-pong pair stays on one core | ping-pong round trip on pup was 7.7 to 16.3 µs; now stays on one core | `src/sched.zig` `wakeQueued` | [#541](https://github.com/shreeve/rig/pull/541) |
| An actor call that finds the actor idle runs the method inline on the caller's stack with one atomic claim | Mac solo call 99 ns to 4.9 ns | `src/tasks.zig` `call` | [#386](https://github.com/shreeve/rig/pull/386) |
| A waiting task sleeps until it is woken once, instead of spinning | 100 tasks sleeping 1 s use 0.00 s CPU | `src/sched.zig` `Wait` | [#352](https://github.com/shreeve/rig/pull/352) |
| Stacks come from reservations, a waiter hands off to its task, and only fallible sets share a count | spawn 206 ns to 102 ns per task on Mac | `src/sched.zig` `takeStack` | [#351](https://github.com/shreeve/rig/pull/351) |
| Tasks run on a worker per core, with work stealing, run-next slots and futex sleeping | fanout from 8.5 times Tokio's time to 1.1 times on Mac | `src/sched.zig` `Worker` | [#349](https://github.com/shreeve/rig/pull/349) |
| Tasks run as fibers with their own reused stacks on one worker, switched in assembly | spawn 12.13 us to 104 ns per task on Mac | `src/sched.zig` `Fiber` | [#348](https://github.com/shreeve/rig/pull/348) |

## Memory allocator

| What it does | Gain | Code | PR |
|---|---|---|---|
| The Table keeper backs off waiting Tables, skips pieces already huge, and counts huge pieces in the fill budget | keeper looks per turn 42% fewer on mikro-orm c8 (burst counts) | `src/alloc.zig` `huge_ahead` | [#1412](https://github.com/shreeve/rig/pull/1412) |
| The keeper asks for huge pages for a Table's next piece 512 KiB ahead, faults it 32 KiB ahead | Trig 64 cells on pup: c4 wall 2.3% faster, summed 1.0% | `src/alloc.zig` `keepTurn` | [#1408](https://github.com/shreeve/rig/pull/1408) |
| A Table gets huge pages only for the 2 MiB pieces it has filled, made on the monitor's thread | mikro-orm at two checkers 23-26% faster | `src/alloc.zig` `keepTables` | [#1403](https://github.com/shreeve/rig/pull/1403) |
| A heap's first blocks of each small class share 8 KiB of one page, not a 64 KiB page each | Compiler c4 peak RSS 11.1% less on pup | `src/alloc.zig` `starter_len` | [#1389](https://github.com/shreeve/rig/pull/1389) |
| A heap's waiting Tables ask for huge pages together in one batched call | mmap-lock write wait 3.4-12.7 ms to 0.35-0.65 ms per nuxt c4 run | `src/alloc.zig` `askWaitingTables` | [#1385](https://github.com/shreeve/rig/pull/1385) |
| A sleeping worker's trim gives back all its pages in one process_madvise call | TLB shootdown interrupts 8% fewer on nuxt c8 on pup | `src/alloc.zig` `trimPages` | [#1370](https://github.com/shreeve/rig/pull/1370) |
| Frees of another heap's small blocks are batched, up to 16 per compare-and-swap on the owner | remote compare-and-swaps 75% fewer on webpack c4 on pup | `src/alloc.zig` `outgoing` | [#1367](https://github.com/shreeve/rig/pull/1367) |
| Popping a free block prefetches the next free block's line for writing | allocator cycles 17% fewer on webpack c4; total CPU unchanged | `src/alloc.zig` `prefetchNext` | [#1362](https://github.com/shreeve/rig/pull/1362) |
| On macOS a block growing past 16 MiB moves its pages with mach_vm_remap instead of copying | 15.1 MB span grown past 16 MiB, 2.26 to 1.08 ms on Mac | `src/alloc.zig` `movePages` | [#1173](https://github.com/shreeve/rig/pull/1173) |
| A worker started ahead keeps small pages for its first segment's first 2 MiB, so idle workers hold less | bench/tasks peak RSS 25,056 to 5,460 KiB on pup | `src/alloc.zig` `firstHalfSmall` | [#1170](https://github.com/shreeve/rig/pull/1170) |
| Large blocks take only 4 KiB units, and small blocks up to 8 KiB use eight size classes per doubling | Trig peak RSS 3.2% less memory at c1 on pup | `src/alloc.zig` `class_count` | [#1088](https://github.com/shreeve/rig/pull/1088) |
| Large blocks under 16 MiB become spans carved from segments, so taking, growing and freeing make no system call | not measured | `src/alloc.zig` `coolSpans` | [#1079](https://github.com/shreeve/rig/pull/1079) |
| On Linux every new segment and mapping of 2 MiB or more asks for huge pages behind the free-block gate | supabase-studio 3.3% faster at one checker, 4.9% at four on pup | `src/alloc.zig` `hugeFreeFor` | [#1079](https://github.com/shreeve/rig/pull/1079) |
| A new class page in a huge-page segment is not faulted in ahead; a task's record uses Rig's allocator | supabase-studio parse at 4 checkers 764 ms down to 685 ms on pup | `src/alloc.zig` `prefault` | [#1075](https://github.com/shreeve/rig/pull/1075) |
| A worker asleep 10 ms gives back its heap's free memory, and lets other heaps use its free blocks | Material UI at 4 checkers peak memory 4.1% less on pup | `src/alloc.zig` `trimIdle` | [#1073](https://github.com/shreeve/rig/pull/1073) |
| A class's first page faults in only its first block, and later pages whole, not 1 MiB stretches | Trig zod3 at 4 checkers peak memory 2.7% less on pup | `src/alloc.zig` `prefault` | [#1054](https://github.com/shreeve/rig/pull/1054) |
| A Table of a heap that does little waits to ask for huge pages until its heap grows | Trig mitt at 4 checkers 4.3% faster on pup | `src/alloc.zig` `took` | [#1048](https://github.com/shreeve/rig/pull/1048) |
| A kept /proc/buddyinfo reading serves bursts, and release Tables take ranges from large reserved regions | 4 checkers 3.4-4.3% fewer instructions on pup E-cores | `src/alloc.zig` `reserveTable` | [#832](https://github.com/shreeve/rig/pull/832) |
| New heap segments and large blocks ask for huge pages at a low floor of free 2 MiB blocks | Trig zod3 2.6% faster on pup | `src/alloc.zig` `huge_floor` | [#825](https://github.com/shreeve/rig/pull/825) |
| A heap that does not fault in ahead keeps only 1 MiB of freed large blocks resident | kv 64 KiB values peak memory 34% less on pup | `src/alloc.zig` `keep_resident` | [#815](https://github.com/shreeve/rig/pull/815) |
| The huge-page test asks while more than 64 free 2 MiB blocks remain, not 128 | ts-pattern 5.8% faster than the 128 gate on idle pup | `src/alloc.zig` `huge_spare` | [#778](https://github.com/shreeve/rig/pull/778) |
| A frozen value's allocation keeps no weak count, since a frozen value has no weak handle | Frozen(i64) allocation 16 bytes instead of 24 | `src/runtime.zig` `Counted` | [#767](https://github.com/shreeve/rig/pull/767) |
| Huge pages are asked for only while /proc/buddyinfo shows spare free 2 MiB blocks, avoiding compaction stalls | fragmented pup: ts-pattern 0.4% slower, main 56.8% slower | `src/alloc.zig` `hugeFree` | [#764](https://github.com/shreeve/rig/pull/764) |
| A growing large block moves into a kept block that fits, or on Linux grows by mremap from 64 KiB | big100000 insert 26.7% faster on pup | `src/alloc.zig` `remap` | [#749](https://github.com/shreeve/rig/pull/749) |
| A heap that faults in ahead advises huge pages for each new 4 MiB segment (Linux) | ts-pattern 1.7% faster, kernel cycles 5.0% fewer on pup | `src/alloc.zig` `newPage` | [#740](https://github.com/shreeve/rig/pull/740) |
| A heap's settled peak counts only what stays handed out after a free, so old blocks are not kept resident | 4M-key map 51.0 to 39.5 bytes an entry on Mac | `src/alloc.zig` `large_peak` | [#733](https://github.com/shreeve/rig/pull/733) |
| New large blocks of 16 MiB or more are 2 MiB aligned and advised for huge pages (Linux) | big1000000 insert 82.15 ns to 52.52 ns on pup | `src/alloc.zig` `MADV_HUGEPAGE` | [#726](https://github.com/shreeve/rig/pull/726) |
| A freed large block serves any request it fits; a heap keeps them up to its peak plus 16 MiB | bench/hash big1000 inserts 65% faster on pup | `src/alloc.zig` `keep_large` | [#725](https://github.com/shreeve/rig/pull/725) |
| A heap that has taken two segments (8 MB) pre-faults ahead whatever the other heaps take | zod3 4 checkers 35% fewer page faults, 4-6% faster | `src/alloc.zig` `prefault_big` | [#678](https://github.com/shreeve/rig/pull/678) |
| Small blocks of common sizes are allocated and freed from the thread's free list with no call | ts-pattern 1.8% fewer instructions on pup | `src/alloc.zig` `allocSlow` | [#676](https://github.com/shreeve/rig/pull/676) |
| The heap that does the program's work pre-faults ahead while it leads the other heaps (Linux) | zod3 4.0-7.2% faster; faults 19.7K to 8.5K | `src/alloc.zig` `leads` | [#674](https://github.com/shreeve/rig/pull/674) |
| The allocator's totals sit on cache lines of their own, undoing a spawn slowdown on Apple cores | Mac spawn 237-258 ns back to 129-136 ns | `src/alloc.zig` `counts` | [#654](https://github.com/shreeve/rig/pull/654) |
| Release builds allocate from a lock-free heap per thread with size classes and kept large blocks | ts-pattern memory system calls 10,072 to 509 | `src/alloc.zig` `threadExit` | [#478](https://github.com/shreeve/rig/pull/478) |

## Network and HTTP

| What it does | Gain | Code | PR |
|---|---|---|---|
| On Linux sockets read with recvfrom and write with sendto, skipping the file layer | pingpong 2.9% faster on pup | `src/net.zig` `sockRead` | [#1189](https://github.com/shreeve/rig/pull/1189) |
| A request's head is found and parsed in one vector pass | 58-621 ns to 15-82 ns a head | `src/net.zig` `HeadScan` | [#1121](https://github.com/shreeve/rig/pull/1121) |
| An HTTP answer's status line comes from a table built at compile time, and its length is written directly | not measured | `src/net.zig` `statusLine` | [#1120](https://github.com/shreeve/rig/pull/1120) |
| Each HTTP connection keeps one deadline timer, which moves only when it fires | one-core ceiling 1.2% higher on pup | `src/sched.zig` `Deadline` | [#1117](https://github.com/shreeve/rig/pull/1117) |
| A short socket read marks the socket empty, so the next read waits for the poller instead of calling read | echo 6.7% faster pinned on pup; 40% fewer system calls | `src/net.zig` `readKept` | [#1105](https://github.com/shreeve/rig/pull/1105) |
| http.serve's connection tasks take dense stacks, so idle connections share page tables | idle connection 32.8 KiB down to 17.2 KiB on Mac | `src/net.zig` `dense` | [#1051](https://github.com/shreeve/rig/pull/1051) |
| Reads grow a String without a safe-mode fill; a read without tasks reserves exactly the maximum | socket read reserves 16 KiB, was 28 KiB | `src/runtime.zig` `roomFor` | [#788](https://github.com/shreeve/rig/pull/788) |
| A waiting server holds no read buffer; a socket read grows a String by only the bytes that came | kv with 1,000 connections peak 128-137 MB down to 10.5 MB on pup | `src/net.zig` `read_from` | [#779](https://github.com/shreeve/rig/pull/779) |
| An idle HTTP keep-alive connection holds no read/write buffer; blocks come from a per-worker cache | Mac idle connection 32.6 KiB to 16.6 KiB | `src/net.zig` `fill` | [#402](https://github.com/shreeve/rig/pull/402) |

## Compiler speed

| What it does | Gain | Code | PR |
|---|---|---|---|
| The compiler's 18 sort calls use one small stable merge sort instead of std.mem.sort | building bin/rig 4.2% fewer instructions, binary 2.5% smaller on Mac | `src/stable.zig` `sort` | [#1388](https://github.com/shreeve/rig/pull/1388) |
| The ownership checker finds variables by symbol id and frees each module's compile-time body once walked | Trig rig check 5.7% fewer instructions on Mac | `src/ownership/state.zig` `syms` | [#1308](https://github.com/shreeve/rig/pull/1308) |
| Expression facts about a leaf are held in dense arrays by leaf id, not hash maps | Trig rig check 2.6% faster on Mac | `src/fastmap.zig` `DenseMap` | [#1294](https://github.com/shreeve/rig/pull/1294) |
| Storage decisions become pure functions and emit reads lowering's answers, dropping the recorded-decision walk | Trig rig check 18.6% faster and 37% less memory on Mac | `src/lower.zig` `answer` | [#1278](https://github.com/shreeve/rig/pull/1278) |
| Node facts are held in a table indexed by node id instead of hash maps | Trig rig check 1.7% faster on Mac | `src/nodes.zig` `NodeTable` | [#1274](https://github.com/shreeve/rig/pull/1274) |
| A for over an iterator is rewritten in place so sema checks each module once, not twice | Trig rig check 31.8% faster on Mac | `src/check/flow.zig` `elaborateFor` | [#1259](https://github.com/shreeve/rig/pull/1259) |
| reaches_leaf reads the recorded hands instead of recomputing them | rig check 0.6% fewer instructions on Mac | `src/lower.zig` `reaches_leaf` | [#973](https://github.com/shreeve/rig/pull/973) |
| A type's method names go into two sets built once, so name lookups in emit are set lookups | rig emit of a 4,000-method object 0.57 s down to 0.18 s on Mac | `src/emit.zig` `nameTaken` | [#930](https://github.com/shreeve/rig/pull/930) |
| The ownership checker reports dropped values with a narrower test, so large functions check faster | 16k-statement function 145 ms down to 38 ms | `src/ownership/notes.zig` `reportDropped` | [#927](https://github.com/shreeve/rig/pull/927) |
| The optional-loop check walks a chain of generic types once, in linear time | rig check of 20,000 generic links 198 s down to 0.53 s | `src/sema.zig` `OptionalWalk` | [#925](https://github.com/shreeve/rig/pull/925) |
| holdsByValue deduplicates types by a bit set instead of a slower lookup | 2,000 chained objects: resolve 37 ms, was 130 ms | `src/sema.zig` `holdsByValue` | [#914](https://github.com/shreeve/rig/pull/914) |
| Each table member's origins are worked out by the first module and read by the rest | not measured | `src/resolve.zig` `registerTables` | [#914](https://github.com/shreeve/rig/pull/914) |
| rig check hashes integer keys by one multiply and looks up decisions and expression types by node id | rig check of Trig 2.0x as fast, 58% fewer instructions on Mac | `src/fastmap.zig` `Map` | [#834](https://github.com/shreeve/rig/pull/834) |
| The compiler runs on the general allocator instead of an arena it never frees | rig check of Trig peak memory 70% less on Mac | `src/main.zig` `smp_allocator` | [#834](https://github.com/shreeve/rig/pull/834) |
| The checker records each distinct API call once, and looks up an instance before building its name | 400 identical calls check in 2.1 ms instead of 9-12 ms | `src/sema.zig` `api_call_set` | [#610](https://github.com/shreeve/rig/pull/610) |
| rig check: a call by name is one edge to a group of functions, so inlining scales with modules | inlining pass 6.6 ms to 5.5 ms on Trig snapshot | `src/inlining.zig` `fit` | [#189](https://github.com/shreeve/rig/pull/189) |
| rig check: drop-order answers are remembered per type, so ownership no longer walks every enum variant at each exit | ownership pass 17.1 ms to 16.1 ms on Trig snapshot | `src/sema.zig` `type_memo` | [#189](https://github.com/shreeve/rig/pull/189) |
| rig check: fields and methods of big types are found through an index instead of a linear scan | typecheck pass 28.5 ms to 23.5 ms (18% faster) | `src/sema.zig` `MemberIndex` | [#189](https://github.com/shreeve/rig/pull/189) |
| Regenerates the parser with a faster Nexus generator; trees and API stay identical | Rig's parser about 65% faster | `src/parser.zig` | [#98](https://github.com/shreeve/rig/pull/98) |
| Fixes exponential constant checks and deep struct chains; makes the recursive-type cycle search iterative | nested_loops_settle_quickly test 106 s to 0.01 s | `src/typecheck.zig` | [#24](https://github.com/shreeve/rig/pull/24) |

## Replaced since

A later change took their place.

| What it did | Gain | PR | Replaced by |
|---|---|---|---|
| A dropped Table's range keeps its huge-page advice instead of being re-advised, avoiding the memory-map lock | not measured | [#1358](https://github.com/shreeve/rig/pull/1358) | [#1403](https://github.com/shreeve/rig/pull/1403) |
| sort_by uses a buffered stable merge with the compare inlined, replacing the in-place merge | random records 2^20 from 196.77 to 51.39 ns per element on Mac | [#1114](https://github.com/shreeve/rig/pull/1114) | [#1116](https://github.com/shreeve/rig/pull/1116) |
| Preemption by signal behind RIG_PREEMPT=signal removes the loop and recursion yield checks (prototype) | design ceiling: ts-pattern 2.4% fewer cycles, 4.4% fewer instructions | [#952](https://github.com/shreeve/rig/pull/952) | [#1007](https://github.com/shreeve/rig/pull/1007) |
| A reserved Table over 2 MiB is mapped from a 2 MiB boundary and asks for huge pages on Linux | ts-pattern 3.3% faster, 62% fewer page faults on pup | [#754](https://github.com/shreeve/rig/pull/754) | [#1403](https://github.com/shreeve/rig/pull/1403) |
| Built-in Map and Set use zig-ordered's design in Rig: tag groups, entry list, SIMD lane matching | ts-pattern 6.1% less time, 8.0% less peak memory on pup | [#735](https://github.com/shreeve/rig/pull/735) | [#736](https://github.com/shreeve/rig/pull/736) |
| Map and Set find and insert are inlined, with growth kept cold | Trig release 3.0-3.5% fewer instructions | [#710](https://github.com/shreeve/rig/pull/710) | [#735](https://github.com/shreeve/rig/pull/735) |
| Reverts the one-compare signed index test, which made std.json slower | undoes 3.5-3.8% more instructions per byte on twitter | [#708](https://github.com/shreeve/rig/pull/708) | [#1084](https://github.com/shreeve/rig/pull/1084) |
| A Map's table is rebuilt with List.filled instead of clear, grow and push-by-push | ts-pattern 1.5% fewer instructions; Mac int insert 13.0% faster | [#675](https://github.com/shreeve/rig/pull/675) | [#736](https://github.com/shreeve/rig/pull/736) |
| A Map or Set with a key of 8 bytes or less keeps no stored hash per entry | Int inserts 2.5-5.5% faster; ts-pattern RSS 425 to 403 MB | [#528](https://github.com/shreeve/rig/pull/528) | [#735](https://github.com/shreeve/rig/pull/735) |
| While a program has one heap, it pre-faults memory it is about to fill (Linux) | ts-pattern 2.2% faster, mitt 5.9% faster on pup | [#525](https://github.com/shreeve/rig/pull/525) | [#674](https://github.com/shreeve/rig/pull/674) |
| rig build --pgo inlines hot functions and hints branches from a profile | ts-pattern 3.69% fewer cycles on pup | [#489](https://github.com/shreeve/rig/pull/489) | [#698](https://github.com/shreeve/rig/pull/698) |
| Skips the zero fill of an array a loop writes whole before reading it | cycles 7.6% fewer on a 4096-element fill test | [#480](https://github.com/shreeve/rig/pull/480) | [#497](https://github.com/shreeve/rig/pull/497) |
| std.hash stores each entry's hash, uses no table for up to 8 entries, and lays entries out leaner | int hit 23.8% faster, int iterate 33.4% faster on Mac | [#236](https://github.com/shreeve/rig/pull/236) | [#735](https://github.com/shreeve/rig/pull/735) |
