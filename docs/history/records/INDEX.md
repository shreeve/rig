# Records

Why Rig is the way it is: the designs the owner approved, the panels and
reviews behind them, measurements, bisects, and the work ledger. The
docs at the root and in docs/ say what is true; these say how it was
decided and what was measured. Records are history: each keeps its date
and is not updated after the fact, and none is run as a doc test.

- [ledger.md](ledger.md): the work log; its newest "RESUME HERE" entry is the summary of record.
- [archive-tags.md](archive-tags.md): work kept as `archive/*` tags rather than branches: what each holds, what was decided, and its records.
- `2026-10/`: the rounds of 2026-10-21 and 22, by topic (below).
- `2026-12/check-guard-dude/`: the check guard's new baseline (2026-12-24), the one before it whole, and what `rig check` has lost since 0.4.0, 4.8% in time and 3.4% in instructions, by release and by pass; every run, the scripts, and the conditions ([README.md](2026-12/check-guard-dude/README.md)).
- `2026-12/reference-items/`: the reference checker where an associated type is a write view (2026-12-24): of 1,780 programs that must be refused it refuses 24, is undecided on 1,420, and does not judge 336; the programs, and how to count again.
- `2026-12/mac-reach/`: preemption past an arm64 call's reach on the Mac (2026-12-05): Zig 0.17 folds the program's section into `__text`, one run per object in path order, with its stubs (`<target>__thunk`) in groups by size; `bin/rig` finds the runs by the objects' names and writes them into the runtime's word, re-hashing the one page in the ad hoc signature; Trig's 16-unit debug build, 139 MiB apart against 121 MiB folded, is preempted with 17 ranges, and a stub group forced into the program's code is cut out; no dSYM ([README.md](2026-12/mac-reach/README.md)).
- `2026-12/fp-floats/`: Zig's coming float formatting and parsing (ziglang/zig PR #37793, research.swtch.com/fp) vendored as `src/fp/` ahead of the Zig upgrade that deletes the Ryu functions Rig called (2026-12-02): `writeFloat` and `shortest_bits` on it, byte-identical on every F32 and 17.2 billion random F64s; on the Mac writeFloat 3-32% faster, `math.shortest` 33-127%; `fp.parse` the same as `parseFloat` on 1.28 billion texts and 3-17% faster, but 3-9% slower on integer text, so `std.text.parse_float` stays on `parseFloat`; std.json keeps its Eisel-Lemire (1.6-2.5 times as fast as `fp.parse` on float-heavy files, same bits on 4.5 million numbers) and stays level; Ryu's F128 shortest digits not the closest in 12 of 10^8 ([README.md](2026-12/fp-floats/README.md)).
- `2026-12/projection/`: the read-view projection of 0.7.4 (2026-12-14 to 16): the owner's decisions and the CORE panel's four, the design (each projected place rewritten as its `?` twin and checked again, in one pass), the evidence at 70b3ff74a (100,247 corpus programs and 432 traps: 0 new rejections; 62,210 run, 0 differ from their twin; twins' Zig identical but 135 that hold a call's result in a temporary), four independent reviews, the cost (Trig's check 0.53% more instructions, accepted for 0.7.5 to fix), and the gate tools and cost scripts themselves ([README.md](2026-12/projection/README.md)).
- `2026-12/ripsaw/`: the reviews of the move from mete to Ripsaw (test/rig.rip, tools/burst-core; #1512-#1514), 2026-12-15 ([REVIEW-ripsaw.md](2026-12/ripsaw/REVIEW-ripsaw.md), [REVIEW-1513.md](2026-12/ripsaw/REVIEW-1513.md)).
- `2026-12/v075-plan/`: copies of 0.7.5's plan (owner-approved 2026-12-15), the propagation design with its six decisions (approved 2026-12-15), its two reviews, the missing-marks findings, the scout of earlier handoffs, and the loop-view soundness sweep (sound for every element type; the owner approved binding concrete copied elements in place too) ([README.md](2026-12/v075-plan/README.md)).
- `2026-12/g25-generic-view-param.md`: the second soundness hole of 2026-12-19 (g25, advisory #1602): a generic function's `from`/`keeps` was not checked for a `T` read through a view of a by-value or view parameter that reached it through a local, a call or nested holders; v0.3.0-v0.7.5; the compiler (`generic.taintHeld`) and the reference checker (`kinds`: a value reaching a view-capable `T` holds views; `ownedTypeVarValue`, and why it is sound for a view `T`) both missed it; the 360-program sweep against CORE (58 hits on main and 0.7.5, 68 on 0.3.0-0.7.4), the `+x` spellings and the review's extra checks; the lessons: agreement with the oracle can't catch a gap both share, and generic view routes need a sweep against CORE's own rules ([g25-generic-view-param.md](2026-12/g25-generic-view-param.md)).
- `2026-12/held-header-loan.md`: root cause of the loop-temporary soundness hole fixed in #1594 (2026-12-19): `bindsInPlace` bound a plain-data or generic part of a header's temporary in place while the checker held only `.held` parts, so element views carried no loan; v0.7.5 (concrete) and v0.7.2-v0.7.5 (generic) returned views into ended frames; why the sanitizer (stack memory) and the first grid (no escape routes) missed it; the escape grid's 19 hits and the independent review; the lesson: an in-place binding and its loan land together ([held-header-loan.md](2026-12/held-header-loan.md)).
- `2026-11/v0.4.0-rc1-vs-revamp-base/`: the cleanup round's before and after (2026-11-28): revamp-base's measurements rerun on `v0.4.0-rc1` (0764e091f), base and rc1 alternating in one session on the Mac and pup; `rig check` of Trig 2.07x faster on the Mac (2,333 to 1,128 ms) and 1.93x on pup (3,180 to 1,649 ms), 36-40% less memory, every pass faster but lex and parse (3-5% slower) and proofs; building Rig 18% (Mac) and 6% (pup) slower, `bin/rig` 3.5-4.8% larger; Trig's release build on the Mac 6% slower best to best, its binary 2.4% larger, pup's not measured; the check guard 23% fewer instructions, the json, hash and text guards level and `HashMap` 4-32% fewer; the concurrency benches level, http's p99 on pup to watch; the compiler 5% more lines in 57 files; Trig against tsrs from race 761 to slot 773, wall lead 1.6-3.9% larger and no lost cell, memory 1.2-1.8% more against tsrs ([README.md](2026-11/v0.4.0-rc1-vs-revamp-base/README.md)).
- `2026-11/remote-free-slim/`: batched remote frees in half #1363's code (2026-11-27): one batch slot per class, flushed when a block of another heap arrives, when full, or at a trim or thread exit; on Trig on pup the remote compare-and-swaps fall 59-75% (webpack c4 310k to 76k, nuxt c4 299k to 122k) against 63-81% with #1363's 16 hashed slots, the allocator's cycles on webpack c4 21% fewer, CPU and RSS level; 21 lines of logic net against 45; the probe method that places uprobes by file offset, and why the earlier counts are not comparable ([README.md](2026-11/remote-free-slim/README.md)).
- `2026-11/revamp-base/`: the before state of the cleanup round, measured at the tag `revamp-base` (645996606, 2026-11-24), with every command kept to rerun it: Zig 0.17.0 and Nexus 2.3.1 on the Mac, pup and burst (one parser everywhere); clean builds 86 s (Mac) and 156 s (pup), no warnings; the core suite and the full suite green, both light gates GREEN; 1,137 doc examples, the oracle's 5,160 rejections and 142 differences; the emit snapshot of 38 programs and 1,067 files with its sha256 manifest, and two findings on `tools/emit-diff` (Trig never compared, embed paths); `rig check` of Trig 2.08-2.11 s (Mac) and 3.12 s (pup) by pass, 610-674 MB; Trig's release build 549-668 s (Mac) and 1,039-1,053 s (pup); the guards' raw numbers; the concurrency benches on both machines; lines by area and the passes ([README.md](2026-11/revamp-base/README.md)).
- `2026-11/narrow-placement/`: where the workers go when a wide phase narrows, measured: a negative (2026-11-24): the runtime sets no affinity, idle and parked workers do not spin, and a parked heap stays a donor whose blocks every free sends back through `freeSlow`; Trig's narrow-split found race 754's slower check bimodal, two checkers stacked on one P-core's siblings costing 50 ms (nuxt) and 106 ms (webpack) a run, plus cross-heap frees; a scratch build (d77e182d0, archive/narrow-place) with `RIG_SPREAD`, `RIG_PIN` and `RIG_GIVE`, and race 755, 16 projects at c2-c8 on pup's P-cores: no arm faster than main by more than 0.7%, pinning about 1% slower (main pinned 1.5% at c2, 0.6% at c4), the stacking absent from race medians, giving heaps away 0.4-0.7 points back at 0.3-0.6 points more memory ([README.md](2026-11/narrow-placement/README.md), [narrow-split.md](2026-11/narrow-placement/narrow-split.md)).
- `2026-11/phase-workers/`: a worker count that widens for one phase, designed, then measured: a negative (2026-11-23/24): Trig's load on every hardware thread and its check on one worker per physical core, as `task.widen()` … `task.narrow()`, the extra workers parked and their heaps donors; slot 731's 12 workers gave a ceiling of 1.1-1.3% of wall at c2 and c4 against a bar of 1.5%, W′ (slot 424) had failed on check time and RSS, and the owner parked it, then approved one race of the scratch build (e26d0196a, archive/phase-wide): race 754, 16 projects at c1-c8 on pup's P-cores, puts summed wall level in every arm (wide 0.996-1.002 of main, wide with binds in the load 0.994-1.000), the front end 3-7% faster (39-90 ms over the 16) and the check 0.3-0.9% slower, about as much time, and peak RSS 2.6-6.1% higher at c2-c8: the shape of W′ ([README.md](2026-11/phase-workers/README.md), [race-754.md](2026-11/phase-workers/race-754.md)).
- `2026-11/check-ceiling/`: what Trig's safety checks cost and what could remove them, measured first (2026-11-23/24): a ceiling with every check off (Zig's `-Ofast` and Rig's index, slice and length panics `unreachable`) takes 7-13% fewer instructions and 2.6-7.5% fewer cycles at c1, Rig's own checks three to four times Zig's; a census of the checks four proof rules would remove, on webpack --noCheck ((a) 8.5%, (b) 9.0%, (c) 11.8%, (d) 30.7% of the checks that run), on which the owner held (a)-(c), and the same census on full runs (Mac and pup's PGO build), where handle reads into the AST node store lead (20-27%, about 1.0-1.5% of cycles) and (a)-(c) fall to 6-10%; (d) as a design note, no sound List rule and a Table store per owner instead; and Rust's integer model as a scratch build, its core suite, and the three proof inferences that relied on an overflow trap, with the owner's decision to keep the checks; the patches and tools kept ([README.md](2026-11/check-ceiling/README.md)).
- `2026-11/alloc-frag/`: small-class fragmentation in Trig, measured first (2026-11-24): a per-heap census (`RIG_HEAP_RSS`) puts nearly all of typeorm's heap segments beyond its live heap, with huge pages off, in free small blocks inside partly used pages (21.6 MB free in 100 MB of class pages at c1, 0.9 MB in wholly free pages), live blocks of mixed lifetimes spread over nearly every page; a class borrowing from the class above cuts typeorm's c1 peak by 0.9% for 0.24% more instructions and 8-byte classes across 96-160 B save nothing, at c4 all inside the noise; only lifetime separation, a long-lived arena held under the owner's arena rule, could reach it; a per-heap huge-page knob (worker heaps ask only past N MiB) raced in slot 751 saves 1.0-2.9% of summed RSS for 0.6-5.2% more wall above c1, so it was not landed ([README.md](2026-11/alloc-frag/README.md)).
- `2026-11/last-read-release/`: releasing a file's front-end records during Trig's check, measured: parked (2026-11-24): an oracle that frees each file at its reader's next file boundary after its last read takes 24-32% off Trig's c1 peak on four large projects (summed Trig/tsrs 1.037 to 0.741 at c1, 0.986 to 0.885 at c4); release at the bare last read broke text (views held across calls), so only file boundaries; two run-time rules (leaf modules, and files whose transitive includers have all ended) read poisoned records on typeorm, nuxt and supabase through type printing's scan of every module's exports, checker-wide caches carrying declarations between unrelated files, and node counts; closed on Trig's side they would reach 2-7 points, where Trig is already level with tsrs or below, so no arena-rule discussion is opened ([README.md](2026-11/last-read-release/README.md)).
- `2026-11/region-lifetime/`: regions for Trig's load lifetime, modelled: a measured negative (2026-11-24): the end-state design's region discussion (NEEDS 88, beyond `Arena[T]`) set a heap-model stop rule of 3% of typeorm's c4 peak; ideal separation of the load's dead-by-peak blocks onto pages of their own raises that peak by 7.5 MiB (whole pages; +5.9 at best counting carved bytes), because Trig's c4/c8 peak is the load's end, where every transient is live, and a second open page per heap and class lifts it from 144.5 to 159.7 MiB; a real placement hint is worse in every cell, survivors pinning its pages, and wholly free pages given to any class with no hint saves 2.0% at best; S1-S3 unbuilt ([README.md](2026-11/region-lifetime/README.md)).
- `2026-11/table-reloads/`: Trig's extra loads at c1, a measured negative (2026-11-24): Trig retires 5-23% more loads than tsrs 0.23.0, and they are reloads of the Checker's own fields (Table heads 5.4-5.8% of all loads, `program`, `ids`, `binder_syms`), which fill an E-core's load buffer (+4.7-6.3% of cycles) but cost nothing on a P-core (slot 747: stalls on loads that hit L1 are 0.8-1.3% of cycles below tsrs's); the fixed-offset Table ceiling not built under the 1.5% rule, `noalias` still held for FORMAL stage 2, and the L1-miss residue (+1.2-1.3% raw, spread) not pursued; Trig level with tsrs on Compiler and typeorm and ahead on webpack and supabase ([README.md](2026-11/table-reloads/README.md)).
- `2026-11/map-replay/`: whether a std Map as fast as hashbrown would speed Trig, measured first (2026-11-24): every Map and Set operation Trig makes at c1 traced (`RIG_MAP_TRACE`, extended to walks, `at` and creation sites) on Compiler-Unions, typeorm, webpack and supabase-studio, and each project's top five maps and sites (49-79% of its operations) replayed on pup's E-core 18 against hashbrown and indexmap with FxHasher, as tsrs hashes; switching them all to hashbrown moves Trig's c1 wall by +0.42% to −0.69% and the best table per map gains at most 0.57%, since hashbrown wins on mid-sized maps probed on hits and loses on maps made by the thousand, a 559k-entry map and walks, and indexmap, the ordered table to compare, is slower on every stream; an 8-byte ordered Map behind one pointer costs 0.05-0.40% of the wall; no std Map change for speed; a census of Maps alive at peak RSS at c4 finds an 8-byte Map would save 0.02-0.87% of peak memory, so the 64-byte Map stays ([README.md](2026-11/map-replay/README.md)).
- `2026-11/thp-size/`: where huge pages start, measured first (2026-11-23): a census of Trig's reserved Tables and heap segments on pup shows that above one checker the heap segments hold most of the huge pages (nuxt at c4: 190 MiB AnonHuge in segments, 66 in Tables; Compiler: none in Tables); a threshold, `RIG_HUGE_MIN_MB`, keeps small pages for a heap's first N MiB of segments, large blocks under N MiB and a Table's first N MiB, and pup slot 738 (16 projects, c1 to c8, against main) finds it free at its default of 2 and a speed-for-memory trade with no free point above it, wall 0.8-2.7% higher for RSS 2.1-7.2% lower at 8 MiB and 1.9-4.7% higher for 3.4-9.6% lower at 32; Rig recommends keeping 2, the choice is the owner's, and the knob is parked in rig-knob.patch ([README.md](2026-11/thp-size/README.md)).
- `2026-11/alloc-remap/`: growth copies in Rig's allocator, measured first (2026-11-23): Trig copies 24-151 MiB a run as Lists and Ordered tables grow, 27-47% of it small blocks the caller copies and 45-60% spans, and memcpy is 15-27% of its load-miss latency against under 2% for tsrs; growing in place into fresh pages has nothing to grow into (the next span is always handed out), and `mremap` for spans of 16 pages or more takes 1.1-2.3% more cycles on pup's E-cores, since each move leaves the old range empty and its reuse faults again (82-91% more faults), so both are measured negatives, not built; in-place shrink is cycle-neutral and lets a copy-free parse tree keep peak memory within 0-0.8% of the fitted copy, parked with its 15-line `shrinkSpan` in rig-c.patch ([README.md](2026-11/alloc-remap/README.md)).
- `2026-11/binarytrees-200/`: what it takes for natural Rig to run binarytrees (depth 21) in 200 ms on the Mac (2026-11-21): a panel of three (performance, language, compiler), measured under `tools/mac-claim`; the plain port's 877 ms is 52% freeing each node, 20% allocating, and 22.5% thread-local reads on macOS; 200 ms is the machine's floor (a C model at 203 ms with 8-byte nodes, 231-237 with 16); the owner's decisions: one task read per drop and a cheaper thread-local read now, `Arena[T]` with an inlined `add`, warm chunks and place-first `add` (expected 220-260 ms), 4-byte links deferred, inferred arenas and splitting depths across tasks not planned ([SYNTHESIS.md](2026-11/binarytrees-200/SYNTHESIS.md)).
- `2026-11/arenas/`: arenas in a language that never names an allocator (2026-11-21): a panel of three (ownership and soundness, runtime and Zig emit, language design and prior art) on how Rig gains arena allocation; an `Arena[T]` behind `*` whose `!a.add(x)` gives a `?T` from `a`, escape checked by CORE sentences 5 to 7, contents that copy so dropping it is one free, and the one Core change, values in an arena viewing one another; inferred regions and a block that makes an arena current set aside, the latter as unsound; the evidence corrected (the fast binarytrees port reuses its pool; the plain port, 877 ms against Rust's 408 with typed-arena, is the gap); the owner's decisions: the design, the name `Arena`, the self-view rule first, Trig measured before the type ([SYNTHESIS.md](2026-11/arenas/SYNTHESIS.md)).
- `2026-11/constant-makers/`: the constant-argument rule, the datetime strategy's decision 2 (2026-11-22): `Date.new`, `Time.new`, and `DateTime.new` whose every argument is a constant (`sema.constIntOf`) are checked as Rig compiles and give the plain type, a refused constant is an error naming the part and its range, and `!` or `catch` on such a call is refused; the list in sema beside `stdArgCheck` rather than a marker in std, each case decided by the same rule (alias, module constant, function value, generic body, compile-time parameter, task), emit's unwrap panicking as a bug in Rig, and the migration of 521 calls with `tools/migrate-constant-makers.py` ([README.md](2026-11/constant-makers/README.md)).
- `2026-11/named-options/`: named options, groups and spreads (2026-11-22): a parameter with a default is an option, given by name, with no first-parameter exemption, measured at 326 call sites; a panel of three on that rule, a committee of three on options as a value (`..net: Net` groups, nominal `..v` spreads, object update, the `name:` shorthand), two red teams, and an outside review; the owner's decisions: the rule, groups and spreads with plain data only in v1, owners and read views in groups next, no function with options as a value, the datetime makers and `DateTime.add(duration:)`, and the order of work ([README.md](2026-11/named-options/README.md)).
- `2026-11/named-options-rule/`: step 1 of named options (2026-11-22): a parameter with a default is an option, given by name, with a closure written last filling its callback, no default on `_`, no required parameter after an option unless it takes a function, and no function with options as a value; `Time.new`'s second required and `DateTime.add(duration:)`; std.datetime's position checks deleted; the migration by `tools/migrate-options.py`, driven by the compiler's errors (Rig 497 rewrites, Trig 67, loco 24), with patches for Trig and loco ([README.md](2026-11/named-options-rule/README.md)).
- `2026-11/datetime-phase6/`: the datetime design's phase 6, `format` and `try_format` (2026-11-22): a small strftime with Jiff's meanings on `Date`, `Time`, `DateTime` and `ZonedDateTime`, its string checked against the type as Rig compiles (the directive table held twice, both ways tested on 208 strings for each type) so `format` gives a plain `String`, and `try_format` failing `invalid` where `format` would not compile; `%Z` from the zone tables; the oracle's 2,344,534 answers the same as Jiff, none different; journey 12 on dates and times ([README.md](2026-11/datetime-phase6/README.md)).
- `2026-11/named-options-groups/`: step 2 of named options (2026-11-22): groups (`..net: Net`), spreads (`..v`), object update (`T(x: 3, ..p)`), and the `name:` shorthand, built as a rewrite of the signature and the call checked twice, as iterator chains are; named leaves, whose text a rewrite chooses, for field names declared in any module; plain data only; std.datetime's `Period`, `DateFields`, and `ClockFields` as groups with their emitted Zig unchanged; how each of the code red team's constraints is met ([README.md](2026-11/named-options-groups/README.md)).
- `2026-11/named-options-owners/`: step 3 of named options (2026-11-22): a group's fields, and an updated object's, may own and view; a spread gives each field as its keyword would, `..<v` moving and `..+v` cloning the fields that move; a group is an object parameter in its body, and `from net` and `keeps net` name its view fields; a `drop` type is updated only by `..+v`, and neither it nor a `unique` type is a group; the Core paragraph that admits it, the oracle taught a group's name, and the gates ([README.md](2026-11/named-options-owners/README.md)).
- `2026-11/datetime-phase4/`: the datetime design's phase 4, `std.datetime`'s `TimeZone` (2026-11-22): the zone tables of IANA 2026f committed in std with a freshness test; `named` with its check of a literal as Rig compiles (the names file read through the std reader, the nearest name as the fix), `fixed` of constants checked the same, `utc`, `parse`, `name`, `offset_at`, equality and hashing by primary identifier, `zone_names`, `tzdb_version`, `local()` with `file.read_link`; the pinned test table reached only from `std/datetime/zone_test.rig`; the oracle's 174,086 zone answers the same as Jiff, none different; a `Date`-only program the same size as on main, a named zone about 100 KB ([README.md](2026-11/datetime-phase4/README.md)).
- `2026-11/datetime-tov/`: total or visible applied to datetime phases 1 to 3 (2026-11-22): a 16-byte `Duration` with `I128` readers; `!` on each `add`, `round`, `floor`, `Monotonic.at` and `add`, and `Duration`'s arithmetic, the `checked_` twins gone; the Unix makers and readers; `min()` and `max()`; a duration form known only as the program runs folded into a fallible call's own failure, clamped in a wait, or refused (a bare `Int` and `seconds:` among those that can fail, `Int.min` seconds being past the symmetric range); no `panic(` in std's time code; the oracle 920,982 the same with no saturation left out; `tools/migrate-tov.py`, driven by the compiler, and a patch for Trig; `elapsed()` 2.05 ns slower ([README.md](2026-11/datetime-tov/README.md)).
- `2026-11/datetime-strategy/`: datetime's strategy, "total or visible" (2026-11-22): every call in std.time and std.datetime total or returning `!`, none panicking and none saturating; a first panel (Rust, Zig and Go, API design) on making an `Instant` from a Unix time, the coordinator's proposal, a committee of three that chose the rule apart, the final strategy, and an independent rating (8 overall with it applied); the owner's decisions: the rule, constant arguments without `!`, no `Duration` operators, error traces first, and `Duration` in Jiff's 16 bytes so `since` and `unix()` are total ([README.md](2026-11/datetime-strategy/README.md)).
- `2026-11/error-traces/`: a failure's trace in debug builds (2026-11-21): after `error: E.name`, the Rig place of each site the failure passed, innermost first, from Zig's error return trace, the debug information, and a sites file `bin/rig` writes beside each module from marks emit leaves in its text; what Zig's trace keeps (inlined functions yes, a failure stored into a `var` no, hence a `const` before an inlined call's `var`), a task's, `task.isolate`'s and `par`'s sites carried to the waiter, release left out (Zig's traces would cost std.json up to 5% more instructions), and the cost when nothing fails: release guards and `rig check` level with main, std.json in debug level, a loop of nothing but an inlined fallible call 12.7% slower in debug ([README.md](2026-11/error-traces/README.md)).
- `2026-11/datetime-phase3/`: the datetime design's phase 3, `std.datetime`'s `Instant` and `datetime.now()` (2026-11-21): an exact point on the timeline in 16 bytes, `from_unix`, `unix` and `since` saturating beyond a `Duration`, `unix_s` exact anywhere, `round` and `floor` to an increment that divides a day, and RFC 3339 by Jiff's grammar; `time.unix_ns()` removed, with its migration and a patch for Trig; identical to Jiff on all 49,095 instant cases the oracle gives within the range, 891,707 with phases 1 and 2's ([README.md](2026-11/datetime-phase3/README.md)).
- `2026-11/datetime-phase2/`: the datetime design's phase 2, `std.datetime`'s `Date`, `Time`, `DateTime`, and `Weekday` (2026-11-21): Jiff 1.0.0's calendar math ported, the calendar sums in three groups, counts forward from the earlier value, `with`, the helpers of the month, `round` and `floor`, ISO 8601 in each type's own form, and the checks of their arguments where they are called; identical to Jiff on all 829,029 cases the oracle gives these types within the range ([README.md](2026-11/datetime-phase2/README.md)).
- `2026-11/datetime-phase1b/`: the datetime design's phase 1b (2026-11-21): several unit keywords in one call add up, `time.sleep(hours: 1, minutes: 30)`, at every place a call gives one; a parameter filled by its parts (`sema.ArgSlot.parts`), each part the `Int` of nanoseconds it counts and the sum a checked add; the decisions on each part's range, a constant sum, `days:` among units and `round` given several; `rig check` level with main ([README.md](2026-11/datetime-phase1b/README.md)).
- `2026-11/datetime-phase1/`: the datetime design's phase 1, `std.time` (2026-11-21): `Duration` as one `Int` of nanoseconds with its forms of one unit at every place a call gives one, its readers, arithmetic, rounding, and text, `Monotonic`, and waiting; `time.now()`, `time.Instant`, and the constants removed with `tools/migrate-datetime.py` and a patch for Trig; `Duration.parse`, `round`, and `floor` identical to Jiff 1.0.0 on every case within the range, 43,000 in all ([README.md](2026-11/datetime-phase1/README.md)).
- `2026-11/datetime-phase0/`: the datetime design's phase 0, measured before building (2026-11-20): `Duration` in 16 bytes against one `Int`, call by call (1.9 ns more on `elapsed()`, 0 to 0.3 elsewhere, for the owner to decide); the zone tables generated from Jiff's 2026f bundle in 110,979 bytes, 113 KB in a program, checked against the bundle at every name; and the Jiff oracle, 1,669,949 generated cases answered from the bundle alone ([README.md](2026-11/datetime-phase0/README.md)).
- `2026-11/loan-vocabulary/`: the view vocabulary (2026-11-20): place, read view and write view, read-only and unusable, and cell, replacing lend and loan; three expert panels, the owner's decisions, the step 1 draft, and the proofs that the last renames changed the emitted Zig only by name ([decisions.md](2026-11/loan-vocabulary/decisions.md)).
- `2026-11/std-sort/`: a fast `sort` and the stable path's two candidates (2026-11-15): "equal means identical" decided beside `rig.order` (`rig.orderIsIdentity`), pattern-defeating quicksort for such types, 2.1 to 10.3 times as fast as the merge sort on random Ints and level with Zig's pdq given value swaps; the two runtime faults it found (byte-wise swaps, `<` on objects through an `Order`); the stable candidates measured against Rust's driftsort, a buffered merge (2.8 times the old algorithm) and an in-place block merge (1.7 times), the compare's share (25%) against the algorithm's, a closure's compare inlined with no call site changed, and the recommendation, the buffered merge, for the owner ([README.md](2026-11/std-sort/README.md)). The stable path as built (2026-11-16): the buffered merge inline throughout, its merge step choosing branch or select every 32 steps, every stable row faster (3.8 times on a million random records), Rust still 3.3 times as fast there, and an integer `order` folded into one compare ([built.md](2026-11/std-sort/built.md)). The stable path at Rust's design (2026-11-16): driftsort written again in Zig as the ceiling, within 2% of Rust's `sort_by` or faster on 39 of 48 rows, and what it took (a `@min` narrowed to `u6`, pointer loops, elements moved as integers, aligned data, malloc, no checks in the kernels); the port, the algorithm in sort.rig and its element-moving loops in sort.zig, faster than the buffered merge on every row (3.3 to 15 times on random and 16-valued input), within 2% of Rust or faster on 58 of 64 rows (records level, sorted and reversed input faster, the run scan four steps a turn), 2 to 9% slower on random and small 16-valued Ints; text `<` eight bytes at a time, 1.4 to 2.5 times as fast as Rust's text sort ([drift.md](2026-11/std-sort/drift.md)).
- `2026-11/concurrency-bench-remeasure/`: the concurrency docs' benchmarks measured again with `--release` on the Mac (2026-11-15, main 7a2efd0f3): every claim's source, date, commit, and build mode ([inventory.md](2026-11/concurrency-bench-remeasure/inventory.md)); where the outside review's "2.8×" came from (Linux HTTP, one fast-mode run, never reproduced; the docs no longer state it) and hyper's setup, audited; the new numbers, among them `fanout` level with Tokio, a sleeping task at 17.1 KiB on a dense stack where it was 32.7, an idle connection's footprint under hyper's and Go's, loopback round trips 20-47% slower than Tokio's, by the machine and not a Rig change, and fork-join 18-53% behind Rayon ([README.md](2026-11/concurrency-bench-remeasure/README.md)); and the Linux runs routed to pup ([pup-requests.md](2026-11/concurrency-bench-remeasure/pup-requests.md)).
- `2026-11/spawn-1119/`: spawn after the fork-join stack (2026-11-19). The stack inlined the shared wake into `spawnApart` (432 to 1,747 bytes) and wrote the record twice; #1181 and #1183 took spawn on pup from 150 ns to 103 (pre-stack 125-138), with the record's size class found at compile time worth 210 instructions a spawn. Trig level with the morning's runtime; the Linux section pin closed; guards level; the Mac's spawn at ten workers slower since #1181/#1183 and being traced ([README.md](2026-11/spawn-1119/README.md)).
- `2026-11/psum-gap/`: closing psum's gap with Rayon (2026-11-18): three experts' reports (the leaf's 16-byte vectors, #1151; the cold first pass's huge-page zeroing and thread start; the walk order), the race in #1147 found by review and fixed in #1157, the stacked board (psum at 12 workers 4.18 ms against Rayon's 4.69), Trig's A/B and bisect that dropped #1156 and reworked #1158, and Zig 0.17.1 measured and declined ([README.md](2026-11/psum-gap/README.md)).
- `2026-11/list-grow/`: a List grown past 16 MiB on macOS (2026-11-19). On Linux `mremap` already moves a mapping's pages, and Rig grows faster than Rust's `Vec` in every case measured. On macOS a large block that grows now moves its pages into a fresh mapping with `mach_vm_remap`, where it used to copy them: a 16 MiB List doubled takes 1.21 ms where it took 2.41 (Rust 1.19), fork.rig's qsort at 10 workers takes 5% less time over three code placements, and peak memory is level ([README.md](2026-11/list-grow/README.md)).
- `2026-11/early-memory/`: what workers started with `main` cost in memory, and getting it back (2026-11-19). Each early worker's heap faulted a 2 MiB huge page for its first segment; it now keeps small pages for that segment's first 2 MiB (`alloc.startSmall`). Measured on pup at 12 workers: a two-task program's peak goes from 57.9 back to 35.1 MiB, bench/tasks' from 25.1 to 5.5 MiB, and psum stays at 3.9 ms against Rayon's 4.7. fork.rig's peak is 1.3-1.8x Rayon's, all of it live memory: yield checks in qsort's partition loop yield to its own forked halves, so at one worker the fork-join runs breadth-first ([README.md](2026-11/early-memory/README.md)).
- `2026-11/standings-1118/`: after #1076, #1077 and #1144-#1147 (2026-11-18): nothing got slower (pup's board AH, the Mac's board, Trig at one and four checkers, each with an A/A arm; #1077 cut 1% of a trivial request's instructions), then standings on pup: Rig against Rayon 22% faster on qsort at 12 workers and 4% at one, 30% and 21% slower on psum; std.json 18.6% faster than yyjson and 4.9% slower than simdjson by geomean, 29% faster than on 2026-10-15; on the Mac, Rig level with Rayon at 10 workers and 11% and 25% slower at one, std.json 7.6% faster than yyjson by geomean ([README.md](2026-11/standings-1118/README.md), [rayon-pup.md](2026-11/standings-1118/rayon-pup.md), [json-pup.md](2026-11/standings-1118/json-pup.md), [rayon-mac.md](2026-11/standings-1118/rayon-mac.md), [json-mac.md](2026-11/standings-1118/json-mac.md), [regression-mac.md](2026-11/standings-1118/regression-mac.md)).
- `2026-11/fork-order/`: the fork-join board's Rig program offered the left half where `rayon::join` offers the right, so with one worker it summed the array backward (2026-11-18). [README.md](2026-11/fork-order/README.md): the program in Rayon's order ([fork.rig](2026-11/fork-order/fork.rig)), both orders for both runtimes, and the Mac's board of the four over 100 rounds: the backward walk costs each runtime 12% on psum at one worker; in the same order Rig is 5% slower than Rayon there (the old pair read 19%), 8.5% slower on qsort at one worker, and level on both at 10 workers.
- `2026-11/free-fork-join/`: the free fork-join build round (2026-11-18), three experts. [SYNTHESIS.md](2026-11/free-fork-join/SYNTHESIS.md): psum at 12 workers is decided by the first pass (#1156, #1158), not by forks; per join a Zig ceiling pays 3.7 ns, Rayon 9.9, Rig 67.6; the preemption monitor costs qsort 15% at one worker; recursive forks inline by a room rule (a task's stack reserves 1 MiB past `main`'s 64 MiB), on a Chase-Lev fork deque; an isolate-ordering hazard and missing Lean models found before code; the build order. [ceiling.md](2026-11/free-fork-join/ceiling.md), [runtime.md](2026-11/free-fork-join/runtime.md), [language.md](2026-11/free-fork-join/language.md).
- `2026-11/qsort-mac/`: qsort against Rayon on the Mac at 10 workers (2026-11-19). [README.md](2026-11/qsort-mac/README.md): level overall (Rig 51.7 ms, Rust 52.2) as the sum of a 17% gain in the maker's own half and losses to a List copied as it grows past 16 MiB (macOS has no `mremap`), fresh Lists' first touch, and forks starting late; the leaf sort level, the partition 22% faster; where the linker places qsort moves the board 6-18%, which explains most of main's 1.27 at one worker; with #1168, 8% faster than Rayon at one worker and level at 10.
- `2026-11/code-align/`: aligning Rig's hot code (2026-11-19), two experts. [design.md](2026-11/code-align/design.md), [measure.md](2026-11/code-align/measure.md): qsort-mac's slow placement is a short inner loop crossing a 4 KiB boundary on the M5, not a cache line; function alignment only reshuffles which loops cross, and Zig 0.17 can pass no loop alignment to LLVM, so no compile-time means fixes it; the defaults: align the program's section to 16 KiB on the Mac so runtime-only changes move no program code, keep a straddle check for boards, keep two or three placements per arm, leave Linux until a pup job shows whether x86 pays, and check that `--pgo`'s clang -O3 does not turn on the loop vectorizer Zig 0.17 disables.
- `2026-11/mac-fewer-workers/`: on the Mac, fewer workers awake (2026-11-17): Rig kept all ten workers in play, each looking at the others' pollers (echo made 9.0 system calls a round trip, 4.5 of them those looks, on 8.6 busy cores against Tokio's 5.1), and the Mac's efficiency cores made each extra worker cost more; one poller for every socket took echo from 16.5% behind Tokio to 6% ahead, and idle workers leaving a busy worker's connections alone took the HTTP closed loop to 1.14 times hyper's on 38% fewer cycles a request; what did not matter; why the closed loop's rounds varied; Linux's 120k row and its cause ([README.md](2026-11/mac-fewer-workers/README.md), with the three experts' reports).
- `2026-11/http-review/`: a deep review of the HTTP server and the scheduler's sleep and wake (2026-11-17): the p99 gap to hyper was bench/mixed's generator, which slept up to 1 ms late (with requests sent on time, 50 µs against hyper's 51 at 80,000 a second on one core of pup); one request could end the whole server (a GET or DELETE with a Content-Length, a chunk size of 2^64 - 1), a 204 or 304 carried body bytes, `Content-Length : 5` was passed by, and a body cut short was handed on as whole, each confirmed on a running server and fixed (#1131, #1136); three gaps in the scheduler where a duty one sleeping worker holds for the others is not handed on; kernel time is 78% of a trivial request; binding threads to CPUs gives nothing on one core ([README.md](2026-11/http-review/README.md), with the two reviewers' reports, [http-correctness.md](2026-11/http-review/http-correctness.md) and [sched-soundness.md](2026-11/http-review/sched-soundness.md)).
- `2026-11/concurrency-standings/`: where Rig's HTTP stood against hyper, Go and Pingora on pup and the Mac at the end of the 2026-11-16/17 line (2026-11-17), every latency row on the on-time generator and the closed loop by median and range: Rig leads on CPU a request (4-10% under hyper on Linux, 5-12% on the Mac), the Linux one-core ceiling, the Linux closed loop (2.1x) and Mac connect (18%), is level at p99 at 40k-80k, and trails in three rows: one core at 120k on Linux (6 µs), Mac echo (23% slower than Tokio) and the Mac closed loop (4%) ([README.md](2026-11/concurrency-standings/README.md)).
- `2026-11/concurrency-watch/`: (corrected: its p99 rows measured the load generator's own lateness; with a spin-paced generator main and hyper are level at 50-51 µs) an event-driven watch nesting the busy workers' pollers in the watcher's (2026-11-17, archived after three designs): D2 took pup's one-core p99 at 80k to 328 µs, tight, against hyper's 580-653, but every design cost p50, 12-50% more cycles and ping-pong, because while all workers sleep each arrival woke both its owner and the watcher; the lesson is one thread woken per arrival and no system call per sleep ([README.md](2026-11/concurrency-watch/README.md)).
- `2026-11/concurrency-holder/`: (corrected: its p99 rows measured the load generator's own lateness; with a spin-paced generator main and hyper are level at 50-51 µs) a sleeping worker holding a busy worker's poller as a doorbell, for HTTP's p99 at a moderate load (2026-11-17, archived after two rounds): every arm cut pup's p99 at 80k on one core below hyper's (454-570 µs against 591-632) but cost p50 three to four times main's, 4-6% of the ceiling, 2-5% more cycles and 11-16% slower connects; the counters rule out the post-ring window and holds at saturation, so the Linux cost is per sleep, still unmeasured ([README.md](2026-11/concurrency-holder/README.md)).
- `2026-11/concurrency-pollers/`: spreading `http.serve`'s connections over the workers' pollers, measured on the Mac (2026-11-16): worker 0's poller carries 100% of the events; registering from the connection's task spreads nothing, and registering by turns costs 79-80% more CPU (a wake per event in place of one poller's batches) and fails every row it touches; no arm clears "no row slower"; the gap to hyper under 8 spinners is CPU per request (14-15% more cores, p50 2-3 times hyper's) with the same system calls, faults and switches, and neither the monitor, the poller's batch size, nor fewer workers closes it ([README.md](2026-11/concurrency-pollers/README.md)).
- `2026-11/concurrency-mixed/`: the first run of bench/mixed, the open-loop mixed-workload HTTP benchmark (2026-11-16, Mac): one request in four hashing 4 KiB eight times (31 µs), 5,000 idle connections, wrk2's schedule; Rig and hyper level up to saturation (p99 1.1 and 1.2 ms at 100,000 a second), Go's p99 12.7 ms there on 1.6 times the cores; saturation near 124,000 is the machine's; the idle connections set a ~1 ms p99.9 floor under every server alike; two 54-63 ms Rig stalls in 56 runs, not yet explained; and the commands for Linux ([README.md](2026-11/concurrency-mixed/README.md)).
- `2026-11/concurrency-fork-join/`: the free fork-join design round (2026-11-15): the brief, three experts on the runtime's mechanics ([runtime.md](2026-11/concurrency-fork-join/runtime.md)), where psum's and qsort's time goes against Rayon, measured like for like ([measurement.md](2026-11/concurrency-fork-join/measurement.md)), and soundness ([semantics.md](2026-11/concurrency-fork-join/semantics.md)); forks are under 1% of psum, whose gap is the first parallel call's start-up, and qsort's is mostly std.sort; the synthesis and the owner's decisions ([SYNTHESIS.md](2026-11/concurrency-fork-join/SYNTHESIS.md)).
- `2026-11/concurrency-startup/`: where psum's first parallel call spends its 0.44 ms over a warm one (2026-11-15, Mac): virtual-memory work done while ten threads start, which macOS serializes (a stack reservation takes 7 µs alone and about 160 µs in the ramp), the boards of each prototype against Rayon, a Zig ceiling of the reservation, the gap after idle, and the fixes ranked by measured share: workers started early, each mapping its first stacks, leave the first call 0.04 ms over warm against Rayon's 0.12, and change documented behavior ([README.md](2026-11/concurrency-startup/README.md)).
- `2026-11/concurrency-lend-doctrine/`: one rule for what `!` lends to a shared value (2026-11-15): the inventory of every handle's lend ([inventory.md](2026-11/concurrency-lend-doctrine/inventory.md)), the brief and the panels ([brief.md](2026-11/concurrency-lend-doctrine/brief.md), [soundness.md](2026-11/concurrency-lend-doctrine/soundness.md), [clarity.md](2026-11/concurrency-lend-doctrine/clarity.md), [panel-brief.md](2026-11/concurrency-lend-doctrine/panel-brief.md), [panel-soundness.md](2026-11/concurrency-lend-doctrine/panel-soundness.md), [panel-breaker.md](2026-11/concurrency-lend-doctrine/panel-breaker.md), [panel-wording.md](2026-11/concurrency-lend-doctrine/panel-wording.md)), the design the owner approved ([design.md](2026-11/concurrency-lend-doctrine/design.md)), and what was built and checked ([build.md](2026-11/concurrency-lend-doctrine/build.md)).
- `2026-11/concurrency-task-all/notes.md`: `task.all` of tasks that give no value (owner, 2026-11-03; built 2026-11-16): what the call gives, why a mix stays rejected, why loans and the reference checker need no change, the cases, and the gates ([notes.md](2026-11/concurrency-task-all/notes.md)).
- `2026-11/concurrency-par-errors/notes.md`: a closure written in `par.map` or `par.workers` whose body was in error (2026-11-15), which `rig check` accepted and emit stopped on: why the quiet check's errors were lost (the call stopped on the poison value and checked the closure again with no parameter types), the fix where a call stops, why the quiet check itself may not report (a select arm typed by the join), the same for a generic call's "cannot infer", and every quiet pass over a closure with its verdict ([notes.md](2026-11/concurrency-par-errors/notes.md)).
- `2026-11/concurrency-lend-doctrine/select-read-view.md`: a receive or send arm of `task.select` through a read view of a channel's handle (2026-11-15), which `rig check` accepted and which changed the channel: the arm's `!` now goes through the check a marked method's self does, and the reference checker gains C10; every probe's verdict before and after, the oracle built against the old compiler included; and what review found after: channels and actors of views made in generic bodies, a send arm's unchecked value, handles changed through a read-only slice, and two verdicts that changed unlisted ([select-read-view.md](2026-11/concurrency-lend-doctrine/select-read-view.md)).
- `2026-11/concurrency-sched-test/notes.md`: the scheduler unit test of two tasks answering over a socket, which failed under load in debug builds (2026-11-15): which look at a poller moves a side, counted by path with and without load (no wake or steal moved one; the watcher's look and a worker's look as it goes to sleep did), why work after a send, a debug build's slow path among it, splits the pair and keeps it split, the test now counting what each wake does, and the audit of every timed unit test with the nine fixed, and the four reworked after a run of eight binaries at once ([notes.md](2026-11/concurrency-sched-test/notes.md)).
- `2026-11/concurrency-sched-test/spawn-wake.md`: `test/cli/spawn_wake.sh`, which required four tasks made in turn to start within 300 µs and failed under load (2026-11-15): a C program of kqueue wakes alone misses the bound in most rounds under the same load, while Rig made every wake (24 steals, no preemption); the unit test that counts the `spread` wake in its place, its two mutations, and the audit of every timed script in test/cli ([spawn-wake.md](2026-11/concurrency-sched-test/spawn-wake.md)).
- `2026-11/concurrency-fifo/notes.md`: the core suite's `cli.std_file_ops` killed at 20 s under load (2026-11-15): a stall, not slowness (150 loaded runs, 143 at 1.44-1.47 s and 7 stuck in read(2) on the pool), a macOS kernel race shown without Rig (`cat` and a C program: a FIFO writer that opens and closes, writing nothing, as its reader enters its first read, leaves the read waiting for good, 4.2% of rounds under load), macOS's poll and kqueue never reporting a FIFO's writers gone, and the fix, FIFO reads on macOS that never park in read(2) but poll for at most 64 ms ([notes.md](2026-11/concurrency-fifo/notes.md)).
- `2026-11/goose/review.md`: Goose, a memory-safe language with no heap that bills itself as faster than C++ and Rust, and Rig read the same way (2026-11-15), read-only: Goose's ideas (grow-only arrays, inline variable-size data, variable-size enums, relative links, `checkfree`) and what is behind its 1.13-1.19 times Rust (layouts, a best-of-each average, one machine); Rig's strengths and what is behind its own claims (benchmark rows from the fast mode it no longer builds, Trig behind tsrs at one checker); what Rig can take, now in docs/IDEAS.md; and six open items for the owner ([review.md](2026-11/goose/review.md)).
- `2026-11/never-returns/design.md`: functions that never return emitted with Zig's result `noreturn` (2026-11-14): Trig's shared `debug.fail` cost its parse phase 1.2% as a `void` function; the fact, which functions it covers (a `Void` function that cannot fail, not `main`), recursion by the least fixed point, methods, generics, closures, what users see (nothing a program means changes), and `os.exit`, left for a decision on how an `extern` says it ([design.md](2026-11/never-returns/design.md)).
- `2026-11/templates-t1.md`: backtick templates as T1 builds them (2026-11-07): October's approved design and the owner's revision of 2026-11-07 in one place: three quote forms, the place deciding what a template becomes (written straight in `print`, a statement temporary in a 256-byte buffer where a `?String` goes, an owned String where a `String` goes), folding, the strict rules, one margin rule for `"""`, `'''`, and multi-line backticks, the tokens and the lowering, and the stages ([templates-t1.md](2026-11/templates-t1.md)).
- `2026-11/revamp-compiler/`: the revamp of the compiler, phase 1 (front end and types, #914-#917): five audits, the ledger with check speed's history since 10-13, the phase 2 brief ([next-phase.md](2026-11/revamp-compiler/next-phase.md)), and the decisions waiting for the owner ([owner-decisions.md](2026-11/revamp-compiler/owner-decisions.md)). The three reviews of patterns behind binding fields by name are in [pattern-review/](2026-11/revamp-compiler/pattern-review/) (soundness, evolution, formal; evolution.md gives the reasons).
- `2026-11/zero-copy/`: loading Trig's pre-built libs without decoding (2026-11-04): the measured share (mitt 37%, neverthrow 26%, zod3 3.2%, ts-pattern 0.5% of a run), three designs (a copy-on-write List, a `Records[T]` view, pages mapped `MAP_PRIVATE` by `extend_from_bytes`), and the recommendation, the last, with the owner's decisions ([design.md](2026-11/zero-copy/design.md)); its Zig ceiling on Trig (mitt 17.3% fewer cycles, nothing slower) and what was built, #953, #963, #967, #968 ([ceiling.md](2026-11/zero-copy/ceiling.md)).
- `2026-11/json/`: std.json's v0.3.1 speed work against yyjson (2026-11-05): the Mac's standing table against yyjson, simdjson and Go's json/v2 (yyjson 11% ahead by geomean, Go v2 8.2x behind) ([standing-2026-11-05.md](2026-11/json/standing-2026-11-05.md)); three faster whitespace skips by instructions that were slower in time, since a computed advance stalls Apple's cores where main's predicted branches do not ([skip-space-2026-11-05.md](2026-11/json/skip-space-2026-11-05.md)); the panel of three that ranked the gap ([panel/SYNTHESIS.md](2026-11/json/panel/SYNTHESIS.md)); and indentation taken after a separator, 4.6-12.7% faster on indented input and level on minified ([indent-2026-11-05.md](2026-11/json/indent-2026-11-05.md)); the tape's arithmetic with wrapping operators, 0.5-4.4% faster on every file ([tape-wrap-2026-11-06.md](2026-11/json/tape-wrap-2026-11-06.md)); a key's colon at once, an inlined key, and an integer's early exit, 0.5-3.4% faster on five files and twitterescaped level, with the faster key path that slowed twitterescaped kept as an open lead ([key-int-2026-11-06.md](2026-11/json/key-int-2026-11-06.md)); a key's `: ` at once, the lead's gain with twitterescaped whole, citm_catalog 4.7% faster ([colon-2026-11-06.md](2026-11/json/colon-2026-11-06.md)); and `List.push` inline, measured and not taken, Trig gaining nothing and gsoc-2018 3.0% slower ([list-push-2026-11-06.md](2026-11/json/list-push-2026-11-06.md)); std.json level with yyjson by geomean, the profiles of what is left, and a string's first 8 bytes tested inline, 1.8-3.5% faster ([head-2026-11-06.md](2026-11/json/head-2026-11-06.md)); and `\u` runs two at a time with indentation as yyjson takes it, twitterescaped 11.4% faster and every indented file 2.6-5.2%, with the Zig ceilings tried ([runs-2026-11-07.md](2026-11/json/runs-2026-11-07.md)).
- `2026-11/text/`: std.text against the memchr crate and Go's `bytes.Index` on the Mac, 17-30% faster than memchr over a whole text and twice as slow for one byte in 16 B to 4 KiB; the checks its search proves left out of optimized builds, 12-44% faster in Zig's safe mode with `--release=fast` the same code; and a 1-byte search of 16 and 64 bytes a step, 17-86% faster on one byte, measured and not taken for what it moved on short cases ([memchr-2026-11-06.md](2026-11/text/memchr-2026-11-06.md)).
- `2026-11/check-creep/`: `rig check`'s instruction creep since the check guard's baseline, bisected on the Mac with interleaved runs (2026-11-05): about 0.8% in the code, 0.6% of it from one commit of #941 (249cd5002), the price of seven newly recorded decisions; it is paid for by a fix to an older redundancy, `reaches_leaf` running `sema.handsOver` again instead of reading the recorded `hands` (0.6% fewer). `verifyDecisions` costs 5.2% in a release build, which is a question for the owner ([README.md](2026-11/check-creep/README.md)).
- `2026-11/loop-split/`: counted loops in blocks with one yield check each, built and not taken (2026-11-05): 14-21% fewer cycles on the Mac's CPU loops, but on Trig, pup, 0.5-1.4% more instructions and no gain, so it is the tag `archive/loop-split` (#966, closed); the profile that found the cost in short searches, the seeded-schedule probe, and the arm64 question left open for the owner ([README.md](2026-11/loop-split/README.md)).
- `2026-11/pgo-teardown/`: a program built by profile tears down at exit (2026-11-09): the optimized link shared the flag that skipped teardown for training; Trig 1.3-15.2% faster at 4 and 8 checkers on the Mac's small projects.
- `2026-11/mac-pgo/`: `rig build --release --pgo` on arm64 macOS (2026-11-09): the design, why Apple's `ld` links the instrumented build, and Trig 5.3-15.4% faster on projects it was not trained on, with output byte-identical.
- `2026-11/huge-pages/small-heap-tables/`: Tables of a heap that does little wait to ask for huge pages (2026-11-09): what the ask cost Trig at 8 checkers on its smallest projects, and why the heap's growth, not its size when a Table is made, tells them apart.
- `2026-11/huge-pages/panel/`: four experts (Linux kernel memory, allocators, macOS, a critic) ask how tsrs gets its memory performance and what Rig can still do with huge pages (2026-11-06). At one thread, huge pages explain half of tsrs's edge, and that half is tsrs's luck with the kernel's compactor. At four checkers they explain about a sixth of the gap. tsrs's huge pages are cheap because all its records share one bump range per thread, while Trig grows about 43 Tables per checker. Linux 7.0 has no stall-free way past the free 2 MiB blocks. The Mac has no user huge pages. Next: one pup slot, THP on and off for both programs, with a kill threshold; machine state in every race row; a Table density census; two small gate fixes. A dense record arena waits on those ([SYNTHESIS.md](2026-11/huge-pages/panel/SYNTHESIS.md)).
- `2026-11/huge-pages/gate-modes.md`: the panel's item 6, built (2026-11-06): the allocator reads Linux's THP mode once and decides each request by one table (under `always` nothing asks for huge pages and what should stay small says so; under `never` nothing asks or reads; under `madvise` with `defrag` `defer` or `never` it asks with no test), and its buddyinfo test counts only the asking thread's NUMA node; pup, `madvise` on one node, is unchanged ([gate-modes.md](2026-11/huge-pages/gate-modes.md)).
- `2026-11/panels/`: three panels of three experts revisit the night's three skipped speed ideas (2026-11-05). The loop split is dropped: its Mac gain is LLVM's code for one arithmetic loop, not the yield check, Trig with it is 0.3-1.0% slower on the Mac, and signal preemption replaces it: Trig with no yield checks at all takes 2.2-4.2% fewer instructions on the Mac and is up to 3.9% faster, so a Mac port can pay. The exit handoff is dropped in every form: it moves cost off the caller. Trig's exit is kernel page freeing (about 0.1 ms per resident MiB), and a parallel release at the end waits on one probe. Packed Tables and colored Tables are dropped: the walks they save are an E-core effect, and no shared-page read path avoids a test ([README.md](2026-11/panels/README.md)).
- `2026-11/taskbench/`: how tasks scale over cores against Tokio, Rayon, and Go, and what a sleeping task holds, page tables included (2026-11-04): step 1 of the approved concurrency plan; on the Mac Rig scales as well (7.1-7.6 times at ten workers) but its CPU loop is 25-32% slower, a split costs about 2 µs, allocation scales 4.4 times better than Tokio's, and a sleeping task holds 32.7 KiB, half of it page tables; on pup (x86) it scales 10.5-11.4 times at 16 workers, allocates fastest at every count, and a sleeping task holds 8.9 KiB ([README.md](2026-11/taskbench/README.md)).
- `2026-11/scaling/`: why Trig falls further behind tsrs with more checkers (2026-11-04): total CPU grows alike (27% for both from one to four checkers), but Trig's cores are 73% busy at four against tsrs's 89%; Rig's share is how Tables are mapped (1,304 mappings against 107 at eight checkers: exit, faults, TLB misses, forced flushes), with ceilings for a dense per-thread arena ([investigation.md](2026-11/scaling/investigation.md)). The packed Tables built from it measured 6-12% slower on Trig (a held-slot check on every read) and were not taken ([table-arena.md](2026-11/scaling/table-arena.md); code at the tag `archive/table-arena`). Workers asking macOS for performance cores by a thread class (user-initiated or user-interactive) measured the same as the default at 1 to 10 checkers, quiet or contended, so Rig sets none, and on hybrid x86 Linux nothing honest does more than the kernel's own ranking ([perf-cores.md](2026-11/scaling/perf-cores.md)). Faulting in ahead for busy workers (NEEDS 74) measured at 1.1% of the critical path on ts-pattern at four checkers and 0.45% on zod3, not built; releasing a finished task's memory without drops (NEEDS 73) needs a new boundary rule, while dropping each checker in its own task needs nothing new ([task-memory.md](2026-11/scaling/task-memory.md)). The exit handoff (the process forks as it starts; the parent exits with the child's status once its output is written, and the child tears down behind it) takes the whole exit off the wall Trig's caller sees: 5.9% on ts-pattern at four checkers, 8.0% at eight, 8.2% and 12.7% on zod3, measured by tracing Trig's exit; a prototype kept only in the record: the owner set it aside, since it hides the teardown rather than removing it, for dropping each checker in its own task ([exit-handoff.md](2026-11/scaling/exit-handoff.md)).
- `2026-11/concurrency-review/`: Rig's concurrency against Rayon, Tokio, Go, Swift, and Erlang (2026-11-04), a read-only review by four experts: where Rig already leads (spawn, chain, yield, hog) and trails (`fanout`, and 16.6 KiB a sleeping task on the Mac against Tokio's 270 B and Go's 2.9 KiB, a cost of separate guarded stacks rather than of the hardware), the plan the owner approved for v0.3.1 (ROADMAP, "Concurrency"), and what not to take ([SYNTHESIS.md](2026-11/concurrency-review/SYNTHESIS.md)).
- `2026-11/concurrency-design-decisions.md`: the history behind docs/design/concurrency.md, moved out of it when docs/CONCURRENCY.md became the overview (2026-11-07): the three expert reviews and the adversarial one behind the model, its first comparison with Tokio and its example programs as first written, why Rig has its own scheduler rather than Zig 0.17's evented backends, and the owner's fourteen decisions ([concurrency-design-decisions.md](2026-11/concurrency-design-decisions.md)).
- `2026-11/formal-amp.md`: the gap map of `formal/` against CORE and the concurrency proof obligations (2026-11-07), ranked by memory-safety risk, and what was proved for the top two: statement temporaries lent to a call (`temps_run`, `temp_from_rejected`) and loans lent to a task (`spawn_any_moment`, `task_runs`).
- `2026-11/formal-amp2.md`: round two (2026-11-07): views kept and stored, proved over values (`stores_live`), fields and partial moves (`fields_run`), and a research note on a differential test of `bin/rig`'s checker against λRig's, with its steps and cost.
- `2026-11/formal-agree.md`: the agreement test (2026-11-07): `rig-oracle --lambda`, `lrig`, and `test/cli/agree.sh` run bin/rig's checker beside λRig's on the corpus; 22 programs in scope, 20 agree, 2 rejected by the compiler alone, none unsound.
- `2026-11/crystal-review/`: Crystal 1.23 through five lenses, Ruby, Zig, Rust, Swift, and Go (2026-11-04), read-only: scores by area (syntax 7.8 of 10 on average, grammar 5.0, cost model 4 and safety 4 from one expert each), the ideas worth taking, now in docs/IDEAS.md, and what every expert would leave ([SYNTHESIS.md](2026-11/crystal-review/SYNTHESIS.md)). One huge-page policy for the Tables' whole region was measured first and not built: a mapping costs 0.3-0.8 µs at exit and a page-table page about 0.65 µs, so Trig's 1,304 mappings and sparse page tables are about 1 ms of its 25-28 ms exit, which follows its resident memory ([table-vmas.md](2026-11/scaling/table-vmas.md)). Workers asking macOS for performance cores by a thread class (user-initiated or user-interactive) measured the same as the default at 1 to 10 checkers, quiet or contended, so Rig sets none, and on hybrid x86 Linux nothing honest does more than the kernel's own ranking ([perf-cores.md](2026-11/scaling/perf-cores.md)). Faulting in ahead for busy workers (NEEDS 74) measured at 1.1% of the critical path on ts-pattern at four checkers and 0.45% on zod3, not built; releasing a finished task's memory without drops (NEEDS 73) needs a new boundary rule, while dropping each checker in its own task needs nothing new ([task-memory.md](2026-11/scaling/task-memory.md)). The exit handoff (the process forks as it starts; the parent exits with the child's status once its output is written, and the child tears down behind it) takes the whole exit off the wall Trig's caller sees: 5.9% on ts-pattern at four checkers, 8.0% at eight, 8.2% and 12.7% on zod3, measured by tracing Trig's exit; a prototype kept only in the record: the owner set it aside, since it hides the teardown rather than removing it, for dropping each checker in its own task ([exit-handoff.md](2026-11/scaling/exit-handoff.md)).
- `2026-11/exit/`: parallel teardown at `os.exit` on the Mac (2026-11-06): why it is not the dropped exit handoff, the gate and its soundness argument (workers claimed in their pollers or stopped at their loops' tops, the pool's lock held for good), the Mac's kernel walking a mapping's whole range at exit (2.4 µs a GiB, so Mac Table regions are 32 GiB), and Trig's numbers: 9-18% faster at four and eight checkers on mitt, neverthrow and superstruct, 4-7% on tiny-invariant, level on zod3 and ts-pattern ([parallel-teardown.md](2026-11/exit/parallel-teardown.md)).
- `2026-11/spawn/`: a task's maker keeps its worker while idle workers take what it makes (research 29 #6, 2026-11-06): the producer's loss measured (25% at 9 µs a task, against none in Go), the rule and the two refinements its first form needed (a burst stays local; a recursive check's notice stands), bench/tasks and bench/actors level, `produce` 8.7% faster, and Rayon's wake at the push measured against the check's: `chain` 77% slower, so the check's is kept ([README.md](2026-11/spawn/README.md)).
- `2026-11/task-memory/`: making tasks as small as the best runtimes' (2026-11-07). Preemption's room on a task's stack: switch to the worker's stack right after saving the registers, so the room is a computed constant (about 1.2 KiB on arm64, 3.4 KiB on x86-64 with AVX-512) where it is 32 KiB, and slab stacks need not add 32 KiB to every task ([preempt-room.md](2026-11/task-memory/preempt-room.md)). The small-stacks design for the panel: one region per size class, classes from a bound proven on the linked executable (2, 8, 32 KiB and large), segments that never move for recursive tasks, canaries and a bound check in place of guards, toward under Go's 2.9 KiB a sleeping task ([small-stacks.md](2026-11/task-memory/small-stacks.md)).
- `2026-11/fork-join/`: Rayon's fork-join behind Rig's one `&` (2026-11-07). The owner's direction: one way to stop a long computation per target, chosen by the compiler; fork-join at no cost as a path of the same `&`; `par` splitting by what is left; a design round of three once #1001 lands. Where Rig stood: psum 15.2 ms against Rayon's 2.7 ms, qsort 125.5 ms against 69.4 ms ([decisions-2026-11-07.md](2026-11/fork-join/decisions-2026-11-07.md)).
- `2026-11/preempt/`: preemption by signal in place of the yield checks (2026-11-04): the design, its hazards and their evidence, the prototype behind `RIG_PREEMPT=signal`, Trig's ceiling, and the fairness probe ([design.md](2026-11/preempt/design.md)). The Mac port (2026-11-05): Darwin delivers a signal in about 80 µs; x15 reserved costs nothing measurable; Zig's Mach-O linker keeps the section apart only from an object marked so; Trig 1.9-4.2% fewer instructions and up to 2.8% faster at one checker ([mac-port-2026-11-05.md](2026-11/preempt/mac-port-2026-11-05.md)). A task that lives in system calls, whose signals land outside the program's code, pays the yield check they owe at its next waiting point: a 20 ms timer that waited up to 4.8 s on the Mac and 17.6 s on x86-64 fires at 21 ms ([owed-2026-11-06.md](2026-11/preempt/owed-2026-11-06.md)). Four "run next" slots, so a task made and waited for runs past the ring: `hog`'s first step under preemption on the Mac goes from 19-134 ms to 0.1-0.7 ms, and `contend` is 43% faster ([run-next-2026-11-07.md](2026-11/preempt/run-next-2026-11-07.md)).
- `2026-11/revamp-runtime/`: the revamp of the runtime and std (2026-11-03): three audits, the review of #904, the ledger of rounds 1 and 2, round 3's brief ([next-round.md](2026-11/revamp-runtime/next-round.md)), and the decisions waiting for the owner ([owner-decisions.md](2026-11/revamp-runtime/owner-decisions.md)).
- `2026-11/concurrency-loopback/`: loopback round trips on the Mac, the fastest Zig first (2026-11-15): system calls per round trip for Rig, Tokio, and a Zig ceiling (Rig 9.1 and 11.6 against Tokio's 7.9 and 6.1 in pingpong and echo), the ceiling 6% and 24% faster than Tokio, and three runtime changes (a short read drains, a standing kick, a look gap) that take echo 22% faster and HTTP 5% more requests, other rows level, spawn left to pup ([profile.md](2026-11/concurrency-loopback/profile.md)).
- `revamp/`: the records of the revamp rounds before them (reports, designs, studies), as they were kept in `.git/revamp/`, and the consolidation that followed them ([consolidation.md](revamp/consolidation.md)).
- `simd/`: how `Simd[T, n]` was designed and measured: the approved proposal ([simd-proposal.md](simd/simd-proposal.md)), its decisions and rounds ([simd.md](simd/simd.md)), what Zig 0.17's `@Vector` compiles to on each target ([simd-lowering.md](simd/simd-lowering.md)), the Apple silicon opcodes and the Rig operation that reaches each ([simd-opcodes.md](simd/simd-opcodes.md)), and the Zig probes behind them ([zig/](simd/zig/)).

A record keeps its report and the small text data behind it: timings, counts, scripts, and probe programs. Binaries, build output, profiles, source snapshots, and any file over 1 MB are not kept here; each report summarizes what that data showed, and raw data a record cites but does not keep is on pup, in `/zfs/trig-pup/records-data/`.

## 2026-10: the rounds of 2026-10-21 and 22

| Topic | What it settled | Records |
|---|---|---|
| std.json made fast (2026-10) | how std.json was measured and tuned against yyjson, simdjson and the others, on both machines ([json-results.md](2026-10/json/json-results.md)); which instructions its speed needs and the safe Rig operation for each ([json-opcodes.md](2026-10/json/json-opcodes.md)); and what the work found in the language, numbered entries the timing rules of docs/internals/tests.md come from ([rig-notes.md](2026-10/json/rig-notes.md)) | [json/](2026-10/json/) |
| Rust triage (2026-10-14) | every difference from Rust sorted by what Rig should do about it: take, take later, or leave | [rust-triage.md](2026-10/rust-triage.md) |
| Rig, emdb, and WebAssembly (2026-10-13) | what Rig on WebAssembly, emdb there, emdb from Rig, and emdb's core in Rig would take; none of it planned | [emdb-wasm.md](2026-10/emdb-wasm.md) |
| The concurrency panel (2026-10-20) | six experts reviewed the concurrency model as built (runtime, language, adversarial soundness, testing, formal methods, I/O); the owner approved every default | [concurrency-panel/](2026-10/concurrency-panel/README.md) |
| The traits panels | two panels of three designed traits and reviewed the design; the owner's decisions are docs/design/apis.md's, in today's words `api` and `add` | [traits-panel/](2026-10/traits-panel/README.md) |
| The naming panel | four seats chose the word for a named set of methods; all ranked `role` first, and the owner chose `api` | [naming-panel/](2026-10/naming-panel/README.md) |
| Memory and speed both (row 21, 2026-10-31) | arms of the allocator for a heap that does not fault in ahead, against #785's memory cut: arm a (#815) keeps 1 MiB of freed large blocks resident, kv with 64 KiB values 34% less memory for 1.1-1.5% fewer requests a second by the median, xmalloc-test 71% less and level, Trig unchanged | [mem-both/](2026-10/mem-both/README.md) |
| Measured and not taken, from the backlog (2026-11-03) | bench/hash after inlining a generic type's small members (#246), and 4-byte stored hashes in Map and Set: both measured, nothing built | [backlog-measured.md](2026-10/backlog-measured.md) |
| A statement's loans end at their last use (33D, #859; the oracle taught CORE §6, #861; 2026-11-01) | CORE §6 rewritten: a call's arguments run left to right, plain data read as a value is copied where it stands, and what an earlier argument hands over stays lent until the call returns; the checker ends a loan at the last use of the value carrying it; drafts, three expert reviews (CORE, compiler, adversarial programs), the owner's six decisions, and the next row approved but not started, the `for` header (t05) (`next-handoff.md`, row 2). The probe programs are not kept | [core-33d/](2026-10/core-33d/) |
| The matrix gate (row 66, 2026-11-01) | the matrix's programs are built and run, not only checked: in every `swarm all` those whose own Zig changed (`--own --delta`, in packs), and the whole matrix nightly on pup; a known case names its failure; the build store is capped at 40 GB; the five defaults the owner approved | [matrix-gate/](2026-10/matrix-gate/) |
| Function values and compile-time functions (#532) | a plain `fun` value crosses tasks; `fun cap[n: Int] -> Int`, called `cap[8]`, runs in the checker | [functions/](2026-10/functions/) |
| `return if c` with a block (2026-11-02) | a guard `if` takes no block: #871 made `return if c` with deeper branches the jump's value, and #872 undid it on a panel's review, since the `return` is redundant in a function's tail and the next line decided what `return if x > 0` meant; a deeper line after any guard is rejected at its `if`, with the fix | [return-if/](2026-10/return-if/) |
| Closure field-path captures (#539) | `\|?@template\|` captures one field | [functions/closure-path-captures.approved.md](2026-10/functions/closure-path-captures.approved.md) |
| Lazy member tables | built in Trig, measured small (symbols are about a tenth of the heap), removed | [lazy-members/](2026-10/lazy-members/) |
| Safety checks | every check removed is worth 11.2% on ts-pattern; index tests 8.0%; by site and family | [safety-checks/](2026-10/safety-checks/) |
| Map and Set internal checks | a 1.3-1.9% ceiling on ts-pattern; the restructure that let proofs cover the probes gained nothing (0.2% slower), so it was not landed; the rest needs a typed entry index or `find` returning the entry (an ownership-checker limit) | [safety-checks/len-and-map-notes.md](2026-10/safety-checks/len-and-map-notes.md), [map-set-patches/](2026-10/safety-checks/map-set-patches/) |
| List length invariant (#538) | a List's length is below 2^62 by construction, so reading it makes no test: Trig 0.8-2.9% faster | [safety-checks/len-and-map-notes.md](2026-10/safety-checks/len-and-map-notes.md) |
| Table and Slot (#536) | indexes with no bounds test; about 3% on Trig's stores in a stand-in build (store indexes treated as proven; Trig has not migrated yet); two adversarial reviews | [table-slot/](2026-10/table-slot/) |
| Proving away Rig's checks (2026-10-24) | the ceiling measured again after #538 and Trig's Table migration (7.4% on ts-pattern, index tests 5.9%); most of what is left is lookups by stored ids, which only index types remove; a ranked plan (`Span[n]` and more slot-typed stores first, then length arithmetic from `fits`), what LLVM folds by itself, and a build order | [perf-stage/checks.md](2026-10/perf-stage/checks.md) |
| Spans and false-edge proofs (#686, #687, closed) | `Span[n]` (branch `span-type`) and guard facts on the false edge with proven offsets by bit cast (branch `proof-edges`), built and measured on Trig: both within the noise (ts-pattern 0.7% slower to 0.2% faster) and 0.01-0.25% more instructions; the index tests they remove are predicted, so removing them saves nothing | [perf-stage/proofs.md](2026-10/perf-stage/proofs.md) |
| List growth on Trig (2026-10-25) | Rig's List already grows as `Vec` does (doubling from 4, a memcpy, an inlined compare-and-store push); most of Trig's "List" family is inlined push and load code that tsrs's breakdown counts under its checker. The cost left is 3.22M short-lived Lists (83% drop at three or fewer); a first buffer straight from the allocator, an inline small-block judgment, and an always-inlined `push` saved 0.94% of ts-pattern's instructions on top of #696, under the bar, and made two std.json programs slower (placement; the inlined push), so #697 was closed; Trig's scratch-list sites listed | [perf-stage/list-grow.md](2026-10/perf-stage/list-grow.md) |
| Table and List reads inside Trig (2026-10-25) | a `Table` read is the bare load, a `List` read adds only a sign test; the cycles charged to them are the element loads' misses, which tsrs pays too. Kept: an inlined call's `?T` result made a run-time value in place, not through `rig.rt`'s memory round trip (34% fewer blocked loads), one compare for a signed index against a held length, and `rarely` `noinline`: 1.5% fewer instructions on ts-pattern and zod3, 1.2-2.2% fewer cycles | [perf-stage/table-reads.md](2026-10/perf-stage/table-reads.md) |
| std.json's instruction guard (2026-10-26) | main failed the guard by 2.9-3.1%; bisected to 22bf02111 of #696 (one unsigned compare for a signed index against a held length): 3.5-3.8% more instructions per byte on twitter, twitterescaped and github_events, and twitter 2.0-4.2% slower; the guard was not refreshed | [json-guard/](2026-10/json-guard/) |
| Hash race (2026-10-27) | bench/hash races Rig's maps against abseil, boost, ankerl, hashbrown, indexmap, Rust std, Zig and Go on random keys, latency, churn, text and big values, built native; faithful Zig ports of boost and ankerl lead on the Mac and trail on x86; a three-expert panel's twelve decisions are approved; Zig's std.HashMap collapses under churn; the built-in Map rewritten in Rig on zig-ordered's design, Trig 4-6% fewer cycles ([map-rewrite-rig.md](2026-10/hash-race/map-rewrite-rig.md)); then its table made a compiler built-in, the prototype in the runtime, Trig 2.9-3.6% fewer cycles more ([map-builtin.md](2026-10/hash-race/map-builtin.md)), and its soundness review ([map-builtin-review.md](2026-10/hash-race/map-builtin-review.md)); where Trig stands against tsrs after both, 1.29× on ts-pattern and 1.37× on zod3 at one checker, with the profile by share ([tsrs-standing.md](2026-10/hash-race/tsrs-standing.md)); the unordered HashMap and HashSet built the same way on zig-hash ([hashmap-builtin.md](2026-10/hash-race/hashmap-builtin.md)); Trig's wide-key Maps, whose lookups already run as the hand-written Zig's and whose cost is the index's cache and TLB misses, a plain key's entry kept without its hash, Trig's peak memory 3.1% lower ([map-wide-keys.md](2026-10/hash-race/map-wide-keys.md)); the gaps to the prototypes closed at the edges: `String(...)` allocated once, HashMap walks by `next_slot`, the inserts left to the allocator ([table-gaps.md](2026-10/hash-race/table-gaps.md)); a Map of 64 bytes, a line, its small tags in the index's place, Trig's peak memory 3.5% (ts-pattern) and 4.3% (zod3) lower ([small-maps.md](2026-10/hash-race/small-maps.md)); Trig against tsrs again after #740 to #754, 1.19× on ts-pattern and 1.37× on zod3 by the median, #754 3.8% faster on ts-pattern (61% fewer page faults) and 1.8% slower on zod3, with peak memory 4.0% and 7.5% higher ([tsrs-standing-2.md](2026-10/hash-race/tsrs-standing-2.md)); Trig against tsrs after #758 to #767, 1.19× on ts-pattern and 1.33× on zod3 by the median (standing-2's binary 1.15× and 1.33× the same day), the huge-page gate shut in most runs at 88-139 free 2 MiB blocks and ts-pattern 4.9% slower for it, and zod3's gap by phase and kind: parse and bind 12 ms, the checker's module-resolution hot spots up to 9 ms, the kernel's memory work 8 ms ([tsrs-standing-3.md](2026-10/hash-race/tsrs-standing-3.md)); Trig against tsrs at main af6e0e6bf, all six projects, 1.18× on ts-pattern and 1.33× on zod3, Rig's step since standing-3 0.9-5.3% faster, the gap ranked by owner: the check's own work Trig's, the kernel's memory work Rig's (`madvise` alone 17% of ts-pattern's gap), and the harness fix of rotating the first variant of each round ([tsrs-standing-4.md](2026-10/hash-race/tsrs-standing-4.md)); Trig against tsrs at four checkers, Trig4 56.6% less time than tsrs on one thread on ts-pattern and 13.9% on zod3, but 8.5% and 48% slower than tsrs on four, slower than Trig1 on mitt and neverthrow, and 107% more peak RSS than tsrs1 on zod3 ([tsrs-standing-5.md](2026-10/hash-race/tsrs-standing-5.md)); Trig against tsrs after the lexer and the parser, 12-35% slower at one checker and 20-43% at four, the small projects 2-8% faster since standing-5, ts-pattern unmoved like for like, and Trig's peak RSS in two modes by whether the huge-page gate opens, which moved zod3's median 20% while the code moved nothing (a bisect found only file-backed text pages) ([tsrs-standing-6.md](2026-10/hash-race/tsrs-standing-6.md)); Trig against tsrs on the shuffled harness, against tsrs both as shipped and in Go's mode: 15-38% slower than Go's mode at one checker and 8-28% at four, 13-39% and 7-63% slower than shipped tsrs, the four-checker gap to Go's mode down from 20-43% since standing-6, Trig's peak memory 4-8% lower like for like, and the three lib files tsrs lacks costing 2% or less ([tsrs-standing-7.md](2026-10/hash-race/tsrs-standing-7.md)); Trig against tsrs after packed small objects (Rig #873) and Trig #241-#248: 10.6% slower than shipped tsrs on ts-pattern and 31.8% on zod3 at one checker (16.7% and 39.3% in standing-7), mitt 1.3% faster at four, and standing-7's Trig built with the id checks on, which cost 0.4-5% ([tsrs-standing-8.md](2026-10/hash-race/tsrs-standing-8.md)); on x86-64 a HashMap growth places entries by lane counts, not by loading groups it just wrote: growing inserts 5-36% faster on pup, no row slower, arm64 unchanged ([rehash-counts.md](2026-10/hash-race/rehash-counts.md)) | [hash-race/](2026-10/hash-race/) |
| Bounds tests and enum conversion in Trig (2026-10-26) | each index test is Rust's one compare and branch; the cycles the disassembly diff charged to them (row 4, and row 8's `fromInt`) are load misses landing on the next instruction, as PEBS shows; one shape made two tests, a signed index against a compile-time bound (`Table`, arrays, `Slot[n].of`), now one compare: Trig PGO 0.5-0.7% fewer instructions alone (under the bar), 1.5-1.7% with #706; std.json's instructions per byte unchanged | [perf-stage/bounds-enum.md](2026-10/perf-stage/bounds-enum.md) |
| Table reads in loops and yield checks (2026-10-26) | a Table's base is reloaded in a loop because the index test before it leaves the loop and Zig gives LLVM no `dereferenceable`, as much as because of the yield call; `noalias` on views gains nothing on Trig today (0.2% fewer instructions), and running range loops' turns in runs is worse (2.8-3.9% more); built: the yield checks call the scheduler through a function that keeps every register: Trig release 1.9% fewer instructions, with PGO 0.8-0.9% fewer and time within the noise, under the bar | [perf-stage/loop-hoist.md](2026-10/perf-stage/loop-hoist.md) |
| The huge-page gate (2026-10-28) | Rig asks for huge pages (Table `reserve`, segments, large blocks) only while `/proc/buddyinfo` shows more than 128 free 2 MiB blocks, read in one cold function at each request: Trig PGO quiet 4.6% faster than no huge pages on ts-pattern and 3.0% on zod3 (main 5.4% and 4.0%), fragmented within 0.4% of no huge pages where main is 54-57% slower; kept. A Table is still advised once, at `reserve`: a window at a time would cost every `push` a load | [perf-stage/thp-gate.md](2026-10/perf-stage/thp-gate.md) |
| The huge-page gate's spare (2026-10-29) | the gate asks while more than 64 free 2 MiB blocks are left, where it asked above 128, which shut it for most runs at pup's idle level (114-168 free): Trig PGO 5.8% faster than 128 on ts-pattern and 1.9% on zod3 there, the same as 128 quiet (within 1.4%), and with memory partly fragmented (34-67 free) asking for nothing and running as no huge pages does, where a spare of 32 stalled in 17 of 20 ts-pattern runs (up to 70% slower) and 16 ran 33.5% slower by the median | [perf-stage/thp-spare.md](2026-10/perf-stage/thp-spare.md) |
| Memory traffic, Trig against tsrs (2026-10-28) | Trig and tsrs miss L1 and L2 alike; Trig has 1.9× tsrs's L3 misses, 3.2× its STLB misses and 2.2× its faults. Map indexes take a third of its L3 and half its STLB misses, Tables a quarter and a third, and 81% of its faults, where tsrs keeps the same data in one arena on huge pages. By bytes Trig allocates about what tsrs does (the "6.4×" was instructions); 81% of its blocks are copies of stored lists. Ceilings: Tables faulted in 64 KiB ahead, 2.7% fewer cycles and 64% fewer faults, for 0.6-2.0% more memory; the Relater copied in place, 2.0% fewer user cycles; huge pages for large indexes, 24% fewer STLB misses and no cycles. Ranked Rig-side requirements and Trig-side findings | [perf-stage/memory-traffic.md](2026-10/perf-stage/memory-traffic.md) |
| Table fault-ahead (2026-10-28) | built into the runtime, it cut Trig's faults 65% but its cycles only 0.4%: populating a page saves only its trap, about 850 of 5,000-5,600 kernel cycles, and the frontier check stopped `push` from inlining; the kernel gap to tsrs is page size, 53,600 pages of 4 KiB against 63 of 2 MiB; archived for huge pages | [perf-stage/fault-ahead/](2026-10/perf-stage/fault-ahead/README.md) |
| The kernel time Rig's allocator causes in Trig (2026-10-31) | each `madvise`, `munmap` and `mremap` of a Trig run attributed to its site: `madvise` is all prefault, whose cost is the pages' own (0.93 µs a page against a fault's 1.0); 6% (ts-pattern) and 12% (zod3) of prefaulted pages are never touched, the class pages' unused ends; `keepBound` never binds; the `munmap` time is the Tables' teardown at exit, the same wall time as leaving it to the exit, which `perf stat` does not count; Tables take 77% of ts-pattern's faults; no allocator change worth timing | [perf-stage/kernel-time.md](2026-10/perf-stage/kernel-time.md) |
| Huge pages for Tables while memory is fragmented (2026-10-31) | asking for each 2 MiB Table window as `push` first reaches it, gated on 8 free blocks then, never stalls (0 in 240 Trig runs) and takes the free blocks there are, but its hook in `push` costs 0.8% of instructions in every form built (jit, hybrid, hybrid2): the Tables' windows net 1.4% on ts-pattern where main's gate is shut and lose about 1% elsewhere; most of jit's gain came from segments: gated on their need plus 8 free blocks just before they fault (`alloc.zig` only), zod3 is 2.6-3.0%, ts-pattern 0.8-2.1% and the small projects 3.2-5.4% faster where main's gate is shut, level quiet, peak RSS at most 2 MB higher; `MADV_COLLAPSE`, a compacting breaker, and a helper thread lose on one core or stall; any huge pages raise peak RSS where the gate is shut | [perf-stage/table-huge.md](2026-10/perf-stage/table-huge.md) |
| Tables' address space and a kept buddyinfo reading (2026-10-31) | beat-tsrs item 15, Rig side (#832): a reading of `/proc/buddyinfo` answers for 4 ms (a kept yes opens only a Table's gate; a segment's yes is read afresh), and release builds on Linux hand reserved Tables ranges of 256 GiB regions with no system call per Table while the gate is shut, `MADV_DONTNEED` at drop; at 4 checkers buddyinfo reads 174 to 4 and `mmap` 240 to 69, 3.4-4.3% fewer instructions on E-cores and 1.8-3.7% on P-cores on the small projects, wall within the noise alone and 1.6-4.5% less stacked with Trig's checker-tasks; outputs identical, peak RSS level | [perf-stage/table-arena.md](2026-10/perf-stage/table-arena.md) |
| How much of Trig's gap to tsrs is Rig's code generation (2026-10-31) | Trig PGO profiled and its hottest code read; ceilings built and timed on pup: every check removed takes 5.9% and 6.4% of user cycles, 54% of ts-pattern's user-cycle gap to tsrs and 31% of zod3's; otherwise the emitted code matches hand-written Zig. New cost: store forwarding, 13.9M blocked loads against tsrs's 6.2M, a third `rig.rt` copies of small objects, a quarter Map inserts copying 16-byte keys; a hand ceiling with object parameters bound directly is 1.1% and 0.2% fewer cycles. Trig's caches as HashMap: 12% more memory, no faster. Trig's excess peak memory is zero bytes in Table records holding Go's extras. Changes ranked by gain per line. The checks by kind: all checks are 9.3% of ts-pattern's retired instructions and 10.7% of zod3's, bounds two thirds of them; ids read from memory are a third of ts-pattern's check instructions and 44% of zod3's, which only an index type removes; the proofs pass reaches about 0.8% and 0.4%. Row 1 built in full (#816, `archive/rt-by-value`): Trig 0.6-1.1% slower on ts-pattern and 1.7-2.2% on zod3, not taken; a volatile Map key copy 2.0-2.7% slower | [perf-stage/codegen-gap.md](2026-10/perf-stage/codegen-gap.md) |
| More proven indexes and length adds, measured before building (2026-10-31) | beat-tsrs items 2 and 3 as a hand ceiling on Trig's emitted Zig: a countdown, an index one below a guarded one, a loop's exit edge, and every add of a literal to a length or `+= 1` to a Map's len, taken out at the hot sites; 0.61-0.64% fewer instructions on ts-pattern and 0.16-0.23% on zod3, cycles unchanged, under the bar, so nothing was built; lengths are 0.08-0.16% and 0.09-0.12% of it, counters (the owner's call) another 0.34-0.38% and 0.24-0.25% | [perf-stage/proof-pass.md](2026-10/perf-stage/proof-pass.md) |
| Short text compares and appends, measured before building (2026-11-01) | rows 38 and 39 (Trig NEEDS 65 and 66) as a hand ceiling in the runtime: `==` against a literal comparing lengths and up to 16 bytes inline saves 0.6% of Trig's instructions on the empty project and mitt, time level; `String.add` of up to 16 bytes moved inline saves nothing; neither stacks to the bar with the other or with row 35, so nothing was built; on a P-core the instruction counts of one binary spread 5% between runs, so count on an E-core and time on a P-core | [perf-stage/short-text.md](2026-10/perf-stage/short-text.md) |
| Map memory against hashbrown (2026-11-01) | row 42, measured: bytes per entry for four key and value shapes at every size to 64 and both sides of each growth to 1M, against hashbrown and indexmap; Trig's 118,931 `Map[U32, U32]` tables take 28.3 MiB against hashbrown's 25.6 and indexmap's 57.8, the gap exactly Map's 24 B larger object; up to 16 entries Map is the smallest; from 1,000 entries its ordered index costs 5.3 B a lane against hashbrown's 1; HashMap's first table of 30 slots makes a small HashMap 3.6 to 6.3 times hashbrown's; nothing built | [hash-race/map-memory.md](2026-10/hash-race/map-memory.md) |
| Trig's large blocks: growth slack and how they grow (2026-11-01) | row 43, measured: every block over 32 KiB at Trig's heap peak, its room, the most of it ever used (blocks start zeroed), and its resident pages; ts-pattern 80.1 MiB of room, 65.9 used, 14.2 MiB (18%) slack, zod3 6.0 MiB (20%) (residency overstated, see slack-sources), all of it resident from faulting in ahead, huge pages and kept blocks; half of ts-pattern's slack is three Map entry arrays; 98 grows by `mremap`, every free kept; nothing built | [perf-stage/large-blocks.md](2026-10/perf-stage/large-blocks.md) |
| Faulting in only what a large List uses (2026-11-01) | row 45, measured: a new large block faulting in only the half its copy writes, and none on an `mremap` grow, lowers Trig's peak RSS 0.2-2.4 MB at one checker and 6.0 MB (2.4%) on ts-pattern at four, for 1.5-2.1% more cycles on mitt and neverthrow; faulting in nothing ahead saves no more and costs up to 5%; large Lists grown by half again save nothing; nothing built | [perf-stage/fault-used.md](2026-10/perf-stage/fault-used.md) |
| Where the large blocks' slack lives (2026-11-01) | rows 43 and 45 followed up, measured: row 43's 14.2 MiB of resident unwritten room was mostly a miscount (its scan mapped the zero page, which `mincore` counts and RSS does not); from `/proc/self/pagemap`, ts-pattern's large blocks hold 4.3 MiB unwritten at the heap peak, zod3's 1.8: faulting ahead 3.5, the one 16 MiB huge-page block 1.15, kept blocks 0.76 at most; arms recover it all (ts-pattern 4.3 MiB at one checker, 6.6 at four); the larger swing is the Tables' huge-page mode, 11 and 22 MiB; nothing built | [perf-stage/slack-sources.md](2026-10/perf-stage/slack-sources.md) |
| Typed table ids, measured before designing (2026-11-01) | beat-tsrs item 1 as a hand ceiling on Trig's emitted Zig, plain release builds, pup 20 rounds: every lookup by an id read from memory unchecked is 1.17% faster on ts-pattern and 2.59% on zod3 (4.44% and 6.06% fewer instructions), and with span reads 2.66% and 3.34% faster (5.29% and 6.74% fewer), peak RSS level: the cycles move, and ids with spans clear Trig's bar on both; the hot sites codegen-gap sampled (files, `recs[n.id]`, binder symbols, symbol data, Ids) are 83-86% of the ids' instructions, the tail of 1,336 sites the rest | [perf-stage/typed-ids-ceiling.md](2026-10/perf-stage/typed-ids-ceiling.md) |
| A Table that reserves at its first write (2026-11-01) | queue row 50, for Trig's phase B (a Table per Ast): built (`archive/lazy-table`) and correct, with no view of a table living across its first write, but not merged. Phase B's Asts all write at birth (the nil record), so it changes nothing as written. With the nil record deferred, phase B's kernel cost on pup halves, yet it still loses: 1.8-24% slower on E-cores, 1.2-84% more instructions on the Mac. On Trig main it costs 0.08-0.36% user instructions and up to 1.5% peak RSS for no gain. macOS charges a mapping by its width and commits a page per read fault | [perf-stage/lazy-table.md](2026-10/perf-stage/lazy-table.md) |
| Three kernel-time leads (2026-11-01) | queue row 44, built as plain arms and measured on pup's E-cores at three levels of free memory: a Table's first 2 MiB on a huge page raises Trig's peak RSS 27-408% (2 MiB per Table written), large blocks on huge pages from 2 MiB raise ts-pattern's 0.96% (unwritten tails) for 0.8-3.6% faster runs with free blocks only, and every heap's first segment faulted in ahead raises it 1.2-34% for no gain (ceiling under 0.1% of cycles); none lands, the code kept as `archive/kernel-leads` | [perf-stage/kernel-leads.md](2026-10/perf-stage/kernel-leads.md) |
| A Map's value in its key's tail padding (2026-11-01) | read from layouts, not built: about 0.3 MiB on ts-pattern alone (`CachedSignatureKey` and `UnionOfUnionKey` entries 8 bytes smaller); 4 MiB (1.7% of peak RSS) on ts-pattern and 0.5 MiB on zod3 if Trig also narrows the instantiation owner to a U32, with no repacking on lookup; the entry must lay out the key's fields and the value side by side, never use the padding of a key that can be assigned whole | [perf-stage/tail-padding.md](2026-10/perf-stage/tail-padding.md) |
| Which checks cost Trig's time (2026-10-28) | the 6-8% that every check costs Trig is diffuse: each kind and each group costs in proportion to the instructions and code it removes, and they add up; no hot sites; builds that change no check read up to 1.3% either way (the layout lottery); List index tests 4.6-6.3% of the instructions, of them the checker's id accessors 1.6-2.2% and the AST's record reads 1.1-2.3%, together 2.3% and 3.6% faster with PGO, both Trig-side moves onto `Table`/`Slot`; Zig's overflow tests 1.9-2.3%; Zig's tests in the runtime's own Zig 1.3-1.7%, the one group a Rig change alone could take | [perf-stage/check-bisect.md](2026-10/perf-stage/check-bisect.md) |
| The runtime's proven checks (2026-10-28) | fourteen blocks in runtime.zig, table.zig, and alloc.zig leave out, in an optimized build, the Zig checks the runtime's own invariants prove (debug builds keep them and assert the invariant): Trig 1.66% and 1.35% fewer instructions (PGO 1.71% and 1.07%), as many as all of the runtime's Zig checks; 0.8% and 1.4% faster plain, 1.2% and 0.5% with PGO; over the instruction bar, under the time bar; most of the share is the checks' cost in their callers, not their own compare and branch | [perf-stage/runtime-unchecked.md](2026-10/perf-stage/runtime-unchecked.md) |
| Huge pages when memory is fragmented (2026-10-28) | with no free 2 MiB block left, every `MADV_HUGEPAGE` fault compacts (`defrag=madvise`): Trig PGO on ts-pattern 34-41% slower than with no huge pages (kernel cycles 0.25G to 2G), zod3 up to 78%; the Tables' advice (#754) stalls most, the segments' (#740) too, the large blocks' not measurably; quiet, huge pages are 5.3% (ts-pattern) and 4.8% (zod3) faster. A check of free 2 MiB blocks in `/proc/buddyinfo` with 128 to spare kept the quiet gain and never stalled; `MADV_COLLAPSE` and a `defrag` test do not; recommended: gate all three, close #760 | [perf-stage/thp-fragmented.md](2026-10/perf-stage/thp-fragmented.md) |
| The speed ceiling of Trig's emitted Zig (2026-10-27) | step 1 of the owner's method for Trig: the hottest functions of the emitted package tuned by hand. The safe ceiling (six edits, checks kept) is within 1% of main and within the noise under PGO; with every check removed, Trig PGO is 5.5% faster on ts-pattern and 7.5% on zod3, from 1.21× tsrs to 1.14× and from 1.34× to 1.24×. Index tests are three fifths of that, yield checks 1.4-2.9%. Requirements ranked by gain and classed (emit or runtime, proof or fact, language, Trig-side); partial inlining measured slower; Trig's list builders in bulk 0.4-1.1% faster | [perf-stage/trig-zig-ceiling.md](2026-10/perf-stage/trig-zig-ceiling.md) |
| Profile-guided optimization (2026-10-25) | LLVM PGO through Zig's bitcode and `zig cc`, trained away from the project timed: Trig 10% faster with 14% fewer instructions on ts-pattern and zod3, 5-9% faster than BOLT alone, BOLT on top adding nothing; built as `rig build --release --pgo`, with a freestanding profile writer the runtime calls in `--pgo` packages only | [perf-stage/pgo.md](2026-10/perf-stage/pgo.md) |
| Scheduler ping-pong (#541) | a regression bisected to one line of #451, and its fix | [scheduler/](2026-10/scheduler/) |
| Allocator with tasks (Trig G9) | no change needed; prefault per heap gains nothing | [allocator-g9/](2026-10/allocator-g9/) |
| Fast program exit (#680) | `os.exit(code)` taken; a release build's end of `main` skipping memory-only drops measured as noise on Trig (its stores drop inside its own functions), not taken | [fast-exit/](2026-10/fast-exit/) |
| Prefault by the heap that does the work | a heap faults in ahead while it has taken four times what the others have: Trig at one checker 2.1-2.9% faster, half the page faults; benches as before; Trig's teardown measured | [prefault-lead/](2026-10/prefault-lead/) |
| Prefault by every large heap | a heap that has taken two segments (8 MB) also faults in ahead: Trig at four checkers 44% (ts-pattern) and 35% (zod3) fewer page faults, 5-6% more peak memory, zod3 4-6% faster; every bench heap stays at one segment, benches as before | [prefault-lead/](2026-10/prefault-lead/) |
| The blocking pool's lock | a waiter reads before taking and never yields; the pool reads the clock outside its lock; loco and a two-core oversubscription measured against yielding and a parking lock | [pool-lock/](2026-10/pool-lock/) |
| A hash given whole, and frame pointers (#682) | `Hasher.set` built and dropped: no gain on Trig, whose hot keys are packed ids that made ts-pattern 30 times slower when given unmixed; release builds omit frame pointers: Trig 2.5-2.9% fewer instructions and 1-2% faster, gsoc-2018 1-2% slower (code layout, accepted), `RIG_FRAME_POINTERS=1` for profiling with callers | [hash-set-fp/](2026-10/hash-set-fp/) |
| The allocator's fast path | a small block taken and given back with no call, two always-true checks dropped with proofs: Trig 1.8-2.0% fewer instructions, walls and benches within noise; the small-block remap skip measured (0.35%) and dropped | [alloc-fast/](2026-10/alloc-fast/) |
| Large blocks (2026-10-27) | a freed block over 32 KiB serves any request it fits, the rest kept apart, and a heap keeps them up to the most it has handed out at once and 16 MiB: bench/hash's big inserts 17-65% faster on pup, Trig's peak memory 1.0-3.0% lower, its time and instructions unchanged; huge pages from 2 MiB measured and left out (ts-pattern's peak memory 1.3-2.0% higher), from 16 MiB measured (memory even, the 4M rows 14% faster) for the owner | [alloc-large/](2026-10/alloc-large/) |
| Huge pages from 16 MiB (#726) | on Linux a new large block of 16 MiB or more, or one `mremap` grows to it, is aligned to 2 MiB with `MADV_HUGEPAGE`, as the owner approved: bench/hash's 3M and 4M-key rows 11% faster on pup, `big1000000` inserts 36%; Trig's peak memory 0.4% higher on ts-pattern at one checker and the same elsewhere, its time and instructions unchanged; the runtime benches and std.json unchanged | [alloc-thp16/](2026-10/alloc-thp16/) |
| Huge pages for segments (2026-10-27) | on Linux a heap that faults in ahead advises each new segment `MADV_HUGEPAGE`: Trig 1.7-3.2% faster at one checker and 2.9-4.6% at four, dTLB misses 22-36% fewer, peak memory 0.1-0.7% higher on ts-pattern and 1.5-2.0% on zod3, for the owner (default not taken); every segment advised raised it 1.9-9.0%; tables past their first 2 MiB (3.3-3.9% faster on ts-pattern, zod3 not) raised it 4-16%, not taken | [alloc-seg-thp/](2026-10/alloc-seg-thp/) |
| mimalloc as the allocator (2026-10-28) | Trig on pup with mimalloc 3.5.3, glibc malloc, and alloc.zig with libc linked: linking libc alone costs 4-5%; mimalloc is 2.1-2.5% faster than alloc.zig with libc, by huge pages over its arenas, at 17-28% more peak memory, so 1.0-2.4% slower than Rig as it ships; glibc malloc 5-7% slower; not pursued; what an integration would take | [mimalloc-ceiling/](2026-10/mimalloc-ceiling/) |
| Large blocks that grow (2026-10-28) | a growing large block moves into a kept block that fits, else on Linux by `mremap` from 64 KiB (was 1 MiB): bench/hash 100,000-key inserts 7-30% faster, all rows 1.7%; Trig time unchanged, peak memory 2.8-2.9% lower; the kept block alone raised it 1.0-3.1%, `mremap` from 64 KiB alone was slower on bench/hash | [alloc-grow/](2026-10/alloc-grow/) |
| Huge pages for the allocator's 4 KiB memory, remedy 2 (2026-10-28) | the segment region is already in huge pages (#740: 44 of 44 MiB on ts-pattern, 20 of 20 on zod3, at peak); the fault profile's "57 MiB at 4K" is large blocks of 32 KiB to 16 MiB, populated in stretches mostly under 2 MiB: 8 MiB of ts-pattern's 49 lies in whole huge pages, none of zod3's, and 26 MiB is resident in whole 2 MiB windows at ts-pattern's peak; no change, as no form of it can clear the speed bar with peak memory no higher | [alloc-seg-huge/](2026-10/alloc-seg-huge/) |
| Kept blocks and peak memory (2026-10-27) | #725's bound counted a growth's untouched new block, so the block it grew from stayed resident (bench/hash's 4M-key map 51.0 bytes an entry, from 39.7); the peak is now counted after a free: 39.5, bench/hash and Trig unchanged; a fixed 16 MiB bound (fix A) measured and not taken, its big inserts 23-73% slower | [alloc-peak/](2026-10/alloc-peak/) |
| Pair hashing (2026-10-26) | an object of integer parts hashes its words two at a time, one folded multiply a pair (foldhash, abseil): Trig 1.0-1.2% fewer instructions and 1.5-2.5% fewer cycles with RSS no higher; std.json identical; two CRC32s measured slower | [pair-hash/](2026-10/pair-hash/) |
| A lent header's store-forwarding stall (2026-10-31) | #780's basenc regression on the Mac is a paired 16-byte load of a lent String's length and capacity right after the 8-byte store of its length; the Zig ceiling: the header held in a local and written back takes basenc's loop to 83 ms of user time (main 218, before #780 119); `noalias` does nothing (Zig gives no `dereferenceable`), and narrow runtime fixes either move the pairing or are slower; on Trig the hold and row 26's two arms are within the noise on the Mac, x86 pending; a design for holding lent String and List headers, for Rig - Swiss | [store-forward/](2026-10/store-forward/) |

| Map quick items (2026-10-24) | a table that grows is made with its zeros at once: Trig 1.5% fewer instructions and cycles; a two-multiply hash for small multi-word keys probes as a random hash but saves only 0.5% of instructions, and 2× growth saves 5-6% of memory at 1.5-3.8% more cycles, so neither landed | [map-quick/](2026-10/map-quick/) |
| Memory: List growth slack | exact presizing saves 4% on Linux, nothing on the Mac; not pursued | [memory/](2026-10/memory/) |
| Audit of #532-#547 | no test or oracle weakened; one memory hole from #532 (a closure literal to an actor's task) and three check-then-fail bugs fixed; headline numbers corrected to measured ranges | [audit/](2026-10/audit/) |
| R4's placement swing (#565) | twitter on pup 2.3% slower and citm 7% faster from one 32-byte shift of identical code; accepted once by the owner | [errors-r4/accepted.md](2026-10/errors-r4/accepted.md) |
| Declared error sets (R2, #542) | its first review, and its fixes | [errors-r2/](2026-10/errors-r2/) |
| Clones across modules, and Map's `+` | its review: a nested generic hid a drop body, fixed | [clone/](2026-10/clone/) |
| Error data in the runtime (R3a) | its design, and a review with no blocker | [errors-r3a/](2026-10/errors-r3a/) |
| CORE's "A failure moves its error" | a panel of four, and the final text | [errors-core/](2026-10/errors-core/) |
| Errors that carry fields (R3, #555) | its design, and a review of eight findings, all fixed before it landed | [errors-r3/](2026-10/errors-r3/) |
| One representation for `error` (Option U) | the design check of R3's mode switch: `error` is always an `ErrorValue`, the slot has no bits without fields, and 7 latent bug classes | [errors-r3/design-check-u.md](2026-10/errors-r3/design-check-u.md) |
| Generic sets (R2.5, #569) | a function takes its set as a type parameter after `!`; a callable view of any fallible function takes the slot, so one view type serves every instance; a review of six findings, resolved | [errors-r25/](2026-10/errors-r25/) |
| Frozen values (`*Frozen[T]`) | a handle counted atomically for a value no one changes, read by many tasks; Rig's review | [frozen/](2026-10/frozen/) |
| Fix: `Stop.canceled` after a failed `par.map` | a waiter takes no cancel from the task it waits on; `par.map`, `par.each`, and `http.serve` were affected | [fixes/parmap-cancel.md](2026-10/fixes/parmap-cancel.md) |
| The consolidation round (ready, 2026-10-23) | the brief for a fresh session after errors with data: one classifier per fact, no bug open, docs, tooling, speed baseline, and optionally v0.3.0 | [consolidation/PLAN.md](2026-10/consolidation/PLAN.md) |
| The scheduler's sleep handshake (#581) | the `relook` gap was already closed in the code; the 2-second miss was the old `next_quiet` rule's test (reproduced 85 of 40,000 runs on pup's E-cores); a worker going to sleep cleared the run-next notice, fixed by `clearWaiting` | [consolidation/sched-handshake.md](2026-10/consolidation/sched-handshake.md) |
| pup's memory rule (consolidation track 4) | a proposal for Trig: `tools/release-slot` takes a slot only with 12 GB available and at most one other release build | [consolidation/pup-slot-memory.md](2026-10/consolidation/pup-slot-memory.md) |
| APIs Stage 3's refresh (2026-10-23) | Stage 3 of docs/design/apis.md for this period's changes: an API method fails with exactly the API's set, witnesses of a generic type are its parameters, facts no API names stay per instance, public generics state their bounds as the last step; a six-phase build plan and 15 questions with defaults; phase 1's notes and its [review](2026-10/apis-stage3/review-p1.md); phase 2's notes and its [review](2026-10/apis-stage3/review-p2.md); phase 3's and phase 4's notes; the [review of phases 3 and 4](2026-10/apis-stage3/review-p34.md); phase 6's notes, Trig's migration, and its [review](2026-10/apis-stage3/review-p6.md) | [apis-stage3/](2026-10/apis-stage3/) |
| The docs pass (consolidation track 3) | README, WELCOME, QUICK, SPEC §19, Learn Rig 03 and 04, STD, ROADMAP, and INTERNALS cover this period's features; the seven pending blocks checked | [consolidation/docs-pass.md](2026-10/consolidation/docs-pass.md) |
| The round's speed baseline (consolidation track 6) | main against ace79d579 on both machines: std.json, tasks, actors, net, http, `rig check` of Trig, Trig's projects; one regression, #538 (pup's safe json 3-6%, the Mac's canada fast 2.6%); aligning std.json's hot functions removes R4's swing but is slower than main's placement, so not opened | [consolidation/speed-baseline.md](2026-10/consolidation/speed-baseline.md), [census/](2026-10/consolidation/census/) |
| The speed census | how to time main against the reference after merges, and a row per run | [consolidation/census.md](2026-10/consolidation/census.md) |
| The consolidation round, done (2026-10-23) | what it landed (tracks 1 to 6), measured (within 2% after the night), stopped and redid, and left for the owner | [consolidation/round-report.md](2026-10/consolidation/round-report.md) |
| Consolidation round 2 (plan, 2026-10-24) | the round after APIs Stages 3 to 5: one classifier per fact for the new machinery, 34 parked defects from every review and the backlog each classified (fix, ROADMAP, or owner), the oracle (Trig's 6 disagreements first, then plain `fun` values, `from @`, Map/Set, tasks), docs, a speed census against f55fe3d9a and ace79d579, the Lean proofs, and v0.3.0's migration guide and release notes | [consolidation-2/PLAN.md](2026-10/consolidation-2/PLAN.md) |
| Trig's oracle disagreements (consolidation round 2, track 3) | all seven are oracle imprecisions (C5 an `E?` of an `E: Copy`, C6 a callee's `from` read in the wrong module, C1 a value block's earlier statements, C9 a store into a `String`); fixed with Map and Set checked by their signatures: Trig 0 disagreements, 5,251 decided | [consolidation-2/oracle-triage.md](2026-10/consolidation-2/oracle-triage.md) |
| A plain `fun` value is plain data (consolidation round 2, track 3, step 2) | the oracle decides a type holding function values (CORE §7: an address holds nothing): Trig 5,251 → 9,618 decided of 9,861; its 44 new disagreements are two oracle imprecisions (43: a path through a read-view field under a write view lent `@`, which CORE s7 rules lends what the view views; 1: a held function value counted as viewing anything), both fixed, Trig 0 disagreements, no compiler hole | [consolidation-2/oracle-fun.md](2026-10/consolidation-2/oracle-fun.md) |
| A release build of objects nested by value (consolidation round 2, track 2, row 4) | the runtime's reflective `==`, hash, and clone inlined every level of a chain into the one above, so a release build grew as the square of the chain (400 levels: 211 s); reaching a field nested more than eight deep out of line builds 400 in 4.9 s and 1000 in 11.2 s, and compiles shallower objects as before | [consolidation-2/nested-build.md](2026-10/consolidation-2/nested-build.md) |
| One classifier per fact for Stages 3 to 5 (consolidation round 2, track 1) | each item's paths mapped with places, whether they decide one fact, and the case two would split on: 1.1 a value hidden from the rules that wait for a task (an erasure, `task.isolate`, an owned closure's capture) checked by one function, so a generic owned closure over a task meets the task rule, not the loan rule; 1.3 every erasure reads through a result's `!` in one place, so `(^{Shape})!` erases its last expression; 1.6 the runtime reads an iterator's item as sema does, through `Payload` (it failed in Zig for an item whose optional is a struct); 1.2 accept and reject agree on every object and home probed, and why an object may hold a loan is one reason with its fix; 1.4 mapped, no split found | [consolidation-2/track1.md](2026-10/consolidation-2/track1.md) |
| v0.3.0's newly rejected forms (consolidation round 2, track 7) | the 4,836 programs `v0.2.9` accepted, checked by `main` after every rename: 42 forms it now rejects, each confirmed against both compilers; the task-bound and `std.json` changes of the 0.3 line; the removed self, label, built-in, and `const` scripts an owner question | [consolidation-2/release-0.3.0.md](2026-10/consolidation-2/release-0.3.0.md) |
| Huge pages for large tables (consolidation round 2) | `MADV_HUGEPAGE` past a table's first 2 MiB: ts-pattern 2.4% faster with one checker, zod3 0.9% slower, nothing with all cores on top of prefault; over the whole table up to 5.2% faster but 49% to 144% more RSS; Trig's 2 million dTLB misses were never the cost; not taken | [consolidation-2/hugepages.md](2026-10/consolidation-2/hugepages.md) |
| Faulting large tables in ahead (2026-10-26) | `MADV_POPULATE_WRITE` and `MADV_HUGEPAGE` per 2 MiB stretch of a large table, on pushes and slot writes or on pushes alone, measured on Trig main and arena-tables: Trig's faults at one checker fall to about tsrs's (19.0K against 17.8K), but kernel time follows memory touched (about 1.6 times tsrs's), not faults; huge pages with populate save 1.2% of cycles at one checker for 9.4% more RSS at four, huge pages on pushes alone save nothing within 4% RSS; not taken, code on branches `table-prefault` and `table-prefault-arm6` | [table-prefault/](2026-10/table-prefault/README.md) |
| Inline file calls on an idle worker (consolidation round 2) | a bounded file call runs on its worker when the worker has nothing else to run: futex calls 702 to 32 and Trig's front end 5% faster, but Trig's whole run and loco unchanged, for 736 lines; not taken, code on branch `inline-idle` | [consolidation-2/inline-idle.md](2026-10/consolidation-2/inline-idle.md) |
| Trig's file calls and the blocking pool (2026-10-31) | Trig makes 4 `realpath` calls a run on every project (0.1-0.2 ms); zod3's pool cost is its 290 `stat` calls, about 4 µs of hand-off each on a quiet Mac; the metadata calls run on the calling thread make zod3 2.2-2.9% and mitt 3.5-3.9% faster on the Mac, unpinned, but on pup as standing-4 times Trig (PGO, one P-core) only 0.4-0.9% fewer cycles and no wall time, under the bar; not built | [file-calls/zod3-file-calls.md](2026-10/file-calls/zod3-file-calls.md) |
| Trig's file calls across cores on pup (2026-10-31) | the metadata calls on the calling thread, against the bar of zod3 or mitt more than 1.5% faster with nothing slower: on two physical P-cores zod3 1.5% faster, ts-pattern 1.2% and neverthrow 2.3% slower; unpinned zod3 0.5% faster, mitt 4.9% slower; kernel cycles 2-6% fewer; not built | [file-calls/cross-core.md](2026-10/file-calls/cross-core.md) |
| A smaller Map for many small ones (Trig NEEDS 58) | where a Map's 104 bytes and its blocks go on Trig; a table only past 16 entries tried and not landed (String lookups 6-9% slower on x86, Trig unchanged); the table behind a box tried and not landed (bench/hash's lookups 1-7% slower, Trig 2 MB smaller); the Map left as it is | [compact-map/](2026-10/compact-map/README.md) |
| The Map/Set stage's survey and design (2026-10-24) | SwissTable, hashbrown, F14, Go 1.24, Boost, Python's compact dict, indexmap, and others against Rig's ordered Map; the table grows four times over, not twice (20-80% full); the top candidate keeps small plain entries in their table slots with Swiss control bytes and a List of slot numbers for the order, and the rest dense behind the same SIMD index; why it should not repeat the slots experiment; a small path with no hash; judged by a replay of Trig's map operations, which bounds it (2026-10-25): as written it saves 1.0% of ts-pattern's cycles, below the 2% bar; with a rebuild in memory order, a first table of 32 slots, and no `V?` in the slot, 3.1-3.7% | [map-stage/](2026-10/map-stage/) |
| The Map stage built (2026-10-26): measured, not taken | entries of plain keys and values in Swiss-probed slots (`$plain` fills the free ones), on branch `map-stage` (#702, closed): ts-pattern 2.5-4.5% fewer cycles and 5.4% less RSS, but the shipping PGO build 1.5-3.8% slower in wall time at four checkers, zod3 5% more RSS with PGO, and bench/hash's million-key inserts 70-96% slower with the walk 10.7 times as slow. Inlining the hot path cut the Map's spills and reloads in Trig's PGO build from 426M to 82M instructions, the piece tried next on its own; U32 to U32 maps dense until 64 entries, a rebuild in place, and a called probe were measured and dropped | [map-stage/build.md](2026-10/map-stage/build.md) |
| Map's hot path inlined on the dense layout (2026-10-26) | `find` and an insert into room inlined, growth cold and out of line, no layout change; interim: Trig release 3.1-3.5% fewer instructions, RSS 0.1-0.4% higher from 3.9% more code | [map-inline/](2026-10/map-inline/) |
| A narrower set fitting a generic body (consolidation track 2) | tried and held for Stage 3: the slot convention and self passing broke `!@` methods; the `Int!!` fix and message landed | [consolidation/generic-sets-review.md](2026-10/consolidation/generic-sets-review.md) |
| A method's view names the path of self it views (`from @field`) | CORE sentence 7: `-> ?String from @text` carries self's loans and a loan on that path alone; a field declared as a read view puts none on self, so Map's and Set's iterators say `from @map`/`from @set` and go through `[I: Iter]`; a panel of four, and the owner's approval | [from-field/](2026-10/from-field/) |
| APIs Stage 4's refresh (2026-10-23) | Stage 4 of docs/design/apis.md for what Stage 3 built: an object's table calls its conformance's witness, a dynamic call is checked as a call through a bound (the API's clauses and set, the slot through the table), one API of a program's own per braces, an object of an associated-type API names the type, an object of a plain view's copy stays in its block; a Core change first, then phases for the type, views, boxes, the proof, and associated types; 21 questions with defaults, approved by the owner; phase 1's notes and its [review](2026-10/apis-stage4/review-p1.md); phase 2's notes and its [review](2026-10/apis-stage4/review-p2.md); phase 3's notes and its [review](2026-10/apis-stage4/review-p3.md) | [apis-stage4/](2026-10/apis-stage4/) |
| CORE's "An API object hides its value's type, never its loans" (Stage 4, phase 0) | §1's and §4's rows and a paragraph with its list: the object may hold anything, so its loans end at its last use or, for a box, its drop; a copy decided by kind, local to its block; only `^{A}` has `+`; it meets only the bounds its braces or API name; no default, never a type argument; a panel of four (H1 to H13), and the owner's approval | [apis-stage4/core-panel/](2026-10/apis-stage4/core-panel/) |
| APIs Stage 5's design (2026-10-23) | `*{A}`, a counted handle to an API object whose count operations live in its table, atomic as the hidden allocation is; `~{A}` its weak handle; `Sends` and `Syncs` in the braces as facts of the hidden value checked at erasure, each form crossing by its own row of SPEC §18; `*{A + Syncs}` only of a frozen value; owned closures as objects of one method if measured faster; two holes of Stage 4's boxes (an owned closure hidden from a local task, a task hidden from `task.isolate`); a build plan, 22 questions with defaults, and a draft CORE paragraph for the panel and the owner | [apis-stage5/](2026-10/apis-stage5/) |
| CORE's "A shared API object counts a value of hidden type" (Stage 5, phase 0) | §1's handle row, §4's `*T` row, a clause each to sentences 8 and 9, Stage 4's list's last line, and a paragraph with a list of five: the holding follows from the braces (`*{A}` a `*T`'s, `*{A + Syncs}` a frozen value's, no `~`, no `Owned`), erasure only moves or counts a handle, `~{A}` carries its loans, an object crosses only by a bound it names and without it goes to no task, a local one included, and no object or owned closure holds a task; a panel of three (compiler, adversary, reviewer) and the owner's approval with the reviewer's three fixes | [apis-stage5/core-panel/](2026-10/apis-stage5/core-panel/) |
| Why Trig scales worse than tsrs on every core (2026-10-24) | Rig does not oversubscribe: one worker per CPU, four run, idle ones sleep once; scheduler 0.03% of samples, no allocator contention, no false sharing. The gap (2.35× against 2.96× from one core to all) is Trig's work shape: unbalanced checkers in Go's partition (longest 1.41× the mean, about 25% of the all-core time), a serial 54 ms head (parse and bind), and a ~20 ms teardown at exit | [perf-stage/scaling.md](2026-10/perf-stage/scaling.md) |
| Why Trig loses more than tsrs from one checker to four (2026-10-28) | on E-cores Trig is 1.22× tsrs at one checker and 1.31× (1.35× by the fastest) in Go order at four, 1.55× against tsrs's default; the loss is mostly serial: a 53 ms head (parse and bind on one thread, 1.8× tsrs's, which tsrs also runs in parallel; checkers made one after another), about 22 ms on ts-pattern and 17 on zod3, and a 17 ms tail of freeing memory at exit, 11 and 7.5; then Go's checker 0 group being Trig-slow (1.41× tsrs's against 1.27× for all), 14 ms; then kernel costs only Trig grows, TLB shootdowns from `rig.alloc.remap` (4,200 IPIs a run against 53) and faults, 7-12 ms; the scheduler and allocator nothing. #754's huge pages are per Table, so its memory grows about 10 MB a checker (13% at four on ts-pattern) | [perf-stage/scaling-2.md](2026-10/perf-stage/scaling-2.md) |
| CORE's "A view reached through a write view that a binding holds" (sentence 7) | `if !@slots[j] as s` may `return !s.value` `from @`: the view carries the binding's loans, path for path, and a loan on the binding that ends with its scope; nothing in that scope, its defers included, uses `s` while the view lives (§7 Defer: what a scope gives back is live while its defers run); a designer, an adversary (H1 to H6), a reviewer whose holes 1 and 2 shipped first as the defer hotfix (#663), and the owner's approval | [wview-return/](2026-10/wview-return/) |

| CORE's "A field of an owned object moves like a name" (partial moves, 2026-10-24) | `<p.f` of a field of an object a local or parameter owns moves it as a name, leaving `p` partly moved until it is assigned again; only the fields still held drop, each behind a flag; never through a view, a handle, a box, an element, or an optional's value, nor out of a type with a `drop` body; a designer, an adversary (13 holes, each a sanitizer case), a reviewer's four fixes, Trig's census (82 of 111 `swap` workarounds), and the owner's approval; built oracle first (#668) | [partial-moves/](2026-10/partial-moves/) |
| A frozen value's allocation (#767, 2026-10-28) | `*Frozen[T]` holds a strong count and the value, no weak count (8 bytes less), and its last drop is one atomic decrement; the weak count's cost to every `*T` on Trig measured: one `*T` allocation of 3.4M on ts-pattern, so storing it only when a weak handle exists is not worth a design round | [frozen-no-weak/](2026-10/frozen-no-weak/) |
| Atomics without orderings (2026-10-30, proposed) | seq_cst costs nothing against acquire, release or acq_rel on Apple M5 (the same instructions, or equal speed), and only the seq_cst store differs on x86-64; ordering costs only against relaxed, in four places, two of which move inside built-in forms: a cache line per shared Cell (adjacent ones 4–29× slower), `update(f)` (2.4× faster on one thread), a per-core counter (88× at 8 threads), `wait_until`, and a snapshot Cell; Zig ceilings and Rust measured | [atomics/](2026-10/atomics/) |
| Split builds (2026-10-31) | Trig's release build spends 440 of 448 s in LLVM on one core; 8 units cut by the call graph build Zig's part in 56 s at the same peak memory, but Trig runs 7.5-9.4% slower (4 or 8 module units, 14-21%), and the Mac has no LTO; approved: split debug builds, test packs and `rig run`, `--release` one unit unless `--units N`, ThinLTO measured on pup next | [build-split/](2026-10/build-split/) |
| Split debug builds (2026-11-01) | row 23c, measured before building: Trig's debug build on the Mac 291.5 s as one unit, 31.9 s as 8 (LLVM, 9.1 times faster), on pup 17.1 s against 21.2 s (Zig's own x86 backend, already threaded; the link alone 10.9 s); so a debug build splits only through LLVM, from two 9k-line chunks of the program's own modules; a Linux split needs std's thread-local layout and auxiliary vector handed to each unit | [build-split/debug.md](2026-10/build-split/debug.md) |
| Cheaper yield checks (2026-10-31) | the per-loop count stays: a flag per turn starves timers (a 10 ms sleep waited 1.2 s), loops that call left unchecked starve a queued task (1.15 s), and a check at every function entry costs 2.2-3.9% more instructions; with no loop checks Trig takes 2.5% fewer instructions, time within the Mac's noise; #782's strips closed and archived; the owner's four decisions | [sched-check/](2026-10/sched-check/) |
| Yield checks in scan loops bounded by their input (2026-10-31) | beat-tsrs item 14 (row 36): written twice and chosen at entry, which keeps today's behavior exactly, a std scan loop with no check takes 0.04-0.71% more instructions than main on every project on pup, so it is not built; skipping the check outright saves 1.77% and 1.19% of instructions on the empty project and mitt (no wall gain, nothing on ts-pattern or zod3) but bounds the work between checks by the input's length, a scheduler guarantee left to the owner | [perf-stage/scan-yield.md](2026-10/perf-stage/scan-yield.md) |
| The timing audit (2026-10-31) | decisions timed with one variant first in every round, ranked by how likely each is to flip, and the likeliest timed again on pup with the order rotated: no decision flips; #678's zod3 gain was the order, but on today's main it makes ts-pattern 3.4% faster at four checkers; #754 costs zod3 about 1%, not 1.8%; #674's `leads` is level on today's main, since #678's rule covers it, and stays | [timing-audit/](2026-10/timing-audit/README.md) |
| A shuffled timing order (2026-11-01) | a rotated order still favours some arms: the arm after the round's wrap pays 1-2 ms on a 25 ms project, so a byte-identical copy measured 5.8% faster than its original on mitt; `time-ab.sh` shuffles the arms each round (seeded) after a warm-up, and its A/A test spreads 0.0-1.2% on the large projects and up to 3.7% on the 25 ms ones, on both sides; those take 60 rounds and every A/B an A/A arm | [timing-audit/harness.md](2026-10/timing-audit/harness.md) |
| Waking a worker for a spawned task (2026-11-01, closed) | a spawn whose spawner goes on running put in the ring with `notifyNew`, rather than the run-next slot: on the shuffled harness with an A/A arm it is level with main on every Trig project at one checker and four (the earlier 3% at four was the rotated order), so it was not landed | [scheduler/spawn-wake.md](2026-10/scheduler/spawn-wake.md) |
| What the allocator keeps resident, per heap (2026-11-02, measured) | walk-ahead's 1-3 MiB more RSS at four checkers (trig#245) holds no more memory: the allocator's peak is the same; it is freed large blocks kept and more heaps touched. A heap costs about 0.2 MiB resident on pup; segments are 90% occupied; workers follow the CPU mask, so a run on every core of pup carries about 4 MiB of heap overhead (9% of mitt's RSS), a timed run about 0.8 MiB. Fewer workers (queue row 63) is queued low | [memory/heap-residency.md](2026-10/memory/heap-residency.md) |
| Inlining ray_color (2026-10-30, a study) | #777 changed no machine code for ray-dyn: LLVM already inlined what the size rule now inlines, and its recorded 6% x86 loss does not reproduce (all arms within 0.6% on pup). On arm64 keeping `ray_color` out of line runs 6.2% fewer instructions and 2.2% fewer cycles, as the merged function leaves no callee-saved FP register for World.hit's loop invariant; a rule for it waits on 20 quiet rounds and Trig | [ray-inline/](2026-10/ray-inline/) |
| std.crypto (#800, 2026-10-31) | ChaCha20-Poly1305 and XChaCha20-Poly1305, X25519, BLAKE2s and HMAC-BLAKE2s in Rig, with a Zig shim for DIT, wipes, and a value barrier; the panel's speed in both release modes, X25519 1.3x dalek, BLAKE2s 5-14% faster than blake2, the AEAD 13-16% faster than ring at 8192 bytes and 7-15% slower on short seals; dudect passes with DIT around X25519 only; eight Rig gaps worked around | [std-crypto/](2026-10/std-crypto/) |
| `rig check` faster and smaller (#834, 2026-10-31) | Trig's check 3.9 s to 1.9 s and 2.15 GB to 0.65 GB on the Mac, emit identical: integer keys hashed by one multiply (35% fewer instructions), view reach once per pair of types (resolve 750 to 124 ms), decisions and types by node id (storage 1,015 to 620 ms), and the compiler on `smp_allocator`, which a one-arena compiler had hidden a wrong free in `sema.plainLeaves` from; `rig build --release` of Trig level | [check-speed/](2026-10/check-speed/README.md) |
| The owner's decisions, 2026-10-24 to 26 | the running summary kept for the owner over three days: what landed (APIs Stages 3-5, the blocking pool, consolidation round 2), the decisions put to him with defaults and his answers in his words, the beat-tsrs committees' results, and the scoreboards against tsrs | [owner-decisions-1024-1026.md](2026-10/owner-decisions-1024-1026.md) |
| Why the oracle abstains (2026-10-23) | the oracle decided 96% of the suite's functions and 98% of the matrix's but abstained on 47.5% of Trig's, 95% of them on a function or closure value; the ranked steps consolidation round 2's track 3 took | [consolidation-2/oracle-abstain.md](2026-10/consolidation-2/oracle-abstain.md) |
| The beat-tsrs committees (2026-10-24) | two committees hunted tsrs's tricks from a shared brief: member listing with a keyed sort landed in Trig (1.3% faster, zod3 4.2%); a name filter, 8-byte relation slots and a key-in-slot table measured slower or even; profile estimates ran 1.2-25 times high, so every change is judged by measured time | [perf-stage/beat-tsrs-committees/](2026-10/perf-stage/beat-tsrs-committees/) |
| Review of #609 | a call through a bound passing a method's own compile-time arguments: nothing blocking, every probe rejected or accepted correctly | [reviews/pr-609.md](2026-10/reviews/pr-609.md) |
| Review of #616 | generic task closures: nothing blocking; one gap of the same class (API default methods), one contract leak for `pub` generics, and one false rejection for the owner | [reviews/pr-616.md](2026-10/reviews/pr-616.md) |
| `$plain(T)` narrowing (#701, 2026-10-26) | the SPEC generics paragraph the packed Map needed: inside `if $plain(T)` a body is checked for plain data, and only plain instances compile the branch; a designer, an adversary (six holes, all closed) and a reviewer; no CORE change; approved by the owner | [core-plain/](2026-10/core-plain/) |
| Review of #684, `par.workers` | fix first: a state's write view escaped into the result (`\|s, x\| s`), with two smaller findings for the same round | [reviews/pr-684.md](2026-10/reviews/pr-684.md) |
| A parameter's optional field moves (#688) | CORE §5: an optional field is taken, leaving `none`, where `p.f = x` could assign it, and moves like any field of a parameter, a capture, or a `=!` local; two adversaries found it sound, a reviewer fixed the wording | [param-opt/](2026-10/param-opt/) |
| The errors track's handoff (2026-10-26) | the errors-with-data track's state when its session ended: everything landed (#535 to #569), nothing open, its loose ends and opinions; and R2.5's first review in full, with its probe programs inline | [errors-core/track-handoff.md](2026-10/errors-core/track-handoff.md), [errors-r25/review-1-full.md](2026-10/errors-r25/review-1-full.md) |
| The generic-value rule (#741, 2026-10-27) | a generic body's own values of a type parameter could be given a view that outlived what it viewed (Map's `update`, `retain`, `ensure_with`, and programs' own generics); three experts agreed on the SPEC rule that closes it, CORE unchanged, built as #741 | [generic-rule/](2026-10/generic-rule/) |
| Google's Rust style guide, applied to Rig (2026-10-27) | about half the guide is dissolved by Rig's design; the committee's six defaults the owner approved (Float loses `Ord`, errors only, the discard rule, rejecting invisible characters and unused `use`, `rig fmt` and STYLE.md, `assert` with values) | [rust-style/](2026-10/rust-style/) |
| Task bounds' names | the case for renaming `Moves` and `Shares`; the owner chose `Sends` and `Syncs` | [naming/task-bounds.md](2026-10/naming/task-bounds.md) |
| Keep or cut (2026-10-28) | three experts on the census's rare features: cut nothing; freeze `*{A}`, `~{A}`, `once ?fun`, and user `api`/`add`; the owner approved | [feature-cut/](2026-10/feature-cut/) |
| The Rig reference library (2026-10-29 to 31) | four, then six, Rust projects ported to Rig as idiomatic, fast code: the panel's brief and consensus, the paren rule (built, #772), mini-redis's design, the idiom and speed reviews of each port, the memory reviews behind two approved PRs, the coreutils wave and its std additions (row 25), and the builders' rules; the probe folders the reports name are not kept, but for bg2's speed probes, kept as small-table's data | [rust-ports/](2026-10/rust-ports/) |
| The sanstun panel (2026-10-30) | the AEAD, curve-and-hash, and protocol experts behind std.crypto: Rig within reach of ring, dalek and the Zig ceilings; and #800's adversarial review, three defects found, every algorithm byte-identical to Zig's | [std-crypto/panel/](2026-10/std-crypto/panel/), [std-crypto/review.md](2026-10/std-crypto/review.md) |
| Review of #761, `runtime-unchecked` | every check the PR removes from `--release` builds is sound to remove (14 blocks); one `swap(i, i)` aliasing to fix, one hardening, and the defense in depth it gives up | [perf-stage/runtime-unchecked-review.md](2026-10/perf-stage/runtime-unchecked-review.md) |
| Would a rewrite of Rig pay? (2026-10-31) | three reviewers found about a third of the checker and emit cruft, and the same five causes (no lowered IR, facts keyed by position, mutable context, and more); five decisions for the owner, all defaults accepted (rows 33A-G); three items deferred to a rewrite | [compiler-review/](2026-10/compiler-review/) |
| Feature census (2026-10-31) | each Rig feature counted in Trig, loco and the six ports, and the Rust forms of their originals and of four libraries; behind the keep-features decisions | [census/](2026-10/census/) |
| Items 15 and 16: start-up at four checkers (2026-10-31) | four checkers start slower than one on small projects, and binding is serial; fix 1 timed with no Trig PR, a spawn-wake A/B not enough for a scheduler PR; the designs for a parallel bind and for waking a worker | [perf-stage/startup-15-16.md](2026-10/perf-stage/startup-15-16.md), [startup-bind-design.md](2026-10/perf-stage/startup-bind-design.md), [startup-wake-design.md](2026-10/perf-stage/startup-wake-design.md) |
| Item 1: Trig against tsrs by function, and ids typed by their container (2026-10-31 to 11-02) | the function-by-function gap; what is left of the ids' checks after phase A; the design note: CORE's `Table` and `Slot` already are ids typed by their container, with the owner's defaults and a correction | [perf-stage/typed-ids-findings.md](2026-10/perf-stage/typed-ids-findings.md), [typed-ids-phase-b.md](2026-10/perf-stage/typed-ids-phase-b.md), [typed-ids-rule.md](2026-10/perf-stage/typed-ids-rule.md) |
| CPU features in std.target (row 32, 2026-10-31) | `target.has(.avx2)` over the built-in enum `Feature`, Zig's x86-64 and arm64 names merged, `Feature` reserved; approved by the owner and built | [target-features/design.md](2026-10/target-features/design.md) |
| Blocking calls and EINTR (row 25g, #835) | off the scheduler a blocking call on `main`'s thread now stops on a cancel, a deadline, or an interrupt, where std's loops retried EINTR forever | [fixes/blocking-eintr.md](2026-10/fixes/blocking-eintr.md) |
| Concurrency audit (2026-11-01) | Rig's tasks are not where Trig loses at four checkers: no extra memory per checker, page walks at most 2%, yield checks 1-1.5%; the loss is serial work before checking and single-thread cost | [perf-stage/conc-audit.md](2026-10/perf-stage/conc-audit.md) |
| Trig's serial head by phase (2026-11-01) | against tsrs, at one checker load (parse and resolve) is 7 ms behind and bind 4 ms; at four, 20 ms in all, partly each file call hopping to the blocking pool | [perf-stage/head-phases.md](2026-10/perf-stage/head-phases.md) |
| Trig's load phase at four checkers (2026-11-01) | by task timestamps: the walk blocks 3.7-4.2 ms on lib.dom's parse while three cores idle, then walks the project's files serially | [perf-stage/load-phase.md](2026-10/perf-stage/load-phase.md) |
| Lazy binding of declaration files (2026-11-01) | the bound: about 1.7-1.9 ms of bind time on zod3 and ts-pattern; the owner chose no prototype | [perf-stage/lazy-dts.md](2026-10/perf-stage/lazy-dts.md) |
| A known function argument made direct (row 40, 2026-11-01, closed) | a hand ceiling saves about 1% of instructions on small projects and nothing on large ones; mitt clears the bar alone, but the change is a program-wide fact and five emit paths | [perf-stage/direct-calls.md](2026-10/perf-stage/direct-calls.md) |
| The Interner's `ends` lookups (row 48, 2026-11-01) | 0.17-0.31% of Trig's cycles (upper bound 0.44%): not worth a change | [perf-stage/interner-ends.md](2026-10/perf-stage/interner-ends.md) |
| A regular file's read in its task (#856, 2026-11-01) | a regular file's read and the path-only calls (exists, stat, and the rest) run in the calling task, skipping the blocking pool's two hops, as Go and tsrs read on the calling thread | [file-calls/pool-inline.md](2026-10/file-calls/pool-inline.md) |
| Release builds without stack canaries (#855, 2026-11-01) | safe Rig cannot overrun a stack buffer, so canaries guard only `raw` and the Zig shims; release builds leave them out, as Rust and tsrs do | [stack-canary/DESIGN.md](2026-10/stack-canary/DESIGN.md) |
| Split builds' units and cells (row 23c, #854, 2026-11-01) | the measurement that decided split builds (Trig's debug build 291.5 s as one unit, 61.9 s as four on the Mac), the rule it set, and the runtime's variables as cells held by unit 0; the prototype is in build-split's tools | [build-split/units-design.md](2026-10/build-split/units-design.md), [build-split/cells.md](2026-10/build-split/cells.md), [build-split/tools/](2026-10/build-split/tools/) |
| CORE §9's one fact (33C, #848, 2026-11-01) | what a value's loans name, decided once: drafts and three expert reviews (CORE, compiler, adversarial programs); draft 1 classified by the type's kind and was wrong | [core-33c/](2026-10/core-33c/) |
| Four checkers against tsrs (2026-11-01 and 02) | work inflation from one checker to four, checker 0's extra calls, the inclusive per-call map, unions and inference counted, kernel time (4 KiB faults on Tables), store-forward blocks, small functions left out of line, and the design and plan of small integer objects held as one word (#873) | [perf-stage/four-checkers/](2026-10/perf-stage/four-checkers/) |
| Why Trig misses the TLB (2026-11-01 and 02) | two thirds of Trig's STLB misses land on page 0 of a reserved Table, all in one STLB set; coloring each Table's start fixes the micro (2.1 times as fast) but is level on Trig on P-cores | [perf-stage/stlb-aliasing.md](2026-10/perf-stage/stlb-aliasing.md) |
| The next win against tsrs, ranked (2026-11-01) | tsrs's lazy members are worth far more than the Go-mode bar shows: about half of ts-pattern's one-checker gap and 14-20% of peak RSS; broad training is worth about a point | [perf-stage/next-win-ranking.md](2026-10/perf-stage/next-win-ranking.md) |
| The gap map (2026-11-02) | Trig against tsrs top-down, by family, at one checker; v2 by source function replaces its family table, and a correction fixes its tsrs rule | [perf-stage/gap-map.md](2026-10/perf-stage/gap-map.md), [gap-map-v2.md](2026-10/perf-stage/gap-map-v2.md) |
| Item 22: Map, hash and interner calls (2026-11-02) | the gap map's 262 Mcycles of runtime and std are mostly accounting: classified by each function's own crate, Trig is 0.7% behind on ts-pattern and 1.0% on zod3 | [perf-stage/map-hash-calls.md](2026-10/perf-stage/map-hash-calls.md) |
| Item 23: instantiation and members (2026-11-02) | by source function, instantiation is level or ahead of tsrs (ts-pattern 0.7%, zod3 2.6%) and members/properties 3.1-3.9% behind; the member-bits arm's memory | [perf-stage/instantiation-members.md](2026-10/perf-stage/instantiation-members.md) |
| Memory census and walk (2026-11-02) | Trig makes the same objects as tsrs in Go mode; against shipped tsrs the gap is mostly laziness (more objects), against Go mode bigger objects and a few kinds Trig keeps; the census by kind and the walk by stage | [memory/mem-census.md](2026-10/memory/mem-census.md), [memory/mem-walk.md](2026-10/memory/mem-walk.md) |
| Trig's heap profile (2026-10-28) | Trig's memory against tsrs's on ts-pattern: Map and Set storage is about 90 of the 133 MiB peak live heap, and 116,704 small maps average 138 bytes: the profile, its raw runs, and the scripts | [perf-stage/memory-traffic-data/heap-profile/](2026-10/perf-stage/memory-traffic-data/heap-profile/) |
| `matches` (#883, 2026-11-02) | the owner's design after three panel rounds (Rust, Ruby, Swift): `x matches P` is a Bool anywhere, alternatives in parentheses, binding alternatives only where each binds the same names and types | [matches/decision.md](2026-10/matches/decision.md), [matches/](2026-10/matches/) |
| Iterator chains (#885, #887, #888, #892, #893, #895; 2026-11-03) | the owner's seven decisions after a Zig, Rust and Swift panel: a type form only the rewrite writes; `min`/`max`/`min_by`/`max_by` peel the first item, every other consumer is one loop; ties follow Rust (min keeps the first, max the last); an empty `sum()` is 0; a failing closure works with `!`, `catch` on a chain later; `T` meeting `none` and range values deferred. On pup `trim` as a chain is 10-13% faster than the hand loop, `sum` level | [chains/decision.md](2026-10/chains/decision.md), [chains/](2026-10/chains/) |
| Arms of removed worktrees (2026-11-02) | uncommitted arms kept beside their records: large lists and a narrow prefault in fault-used's data, row 35's inline `slice` in short-text's | [perf-stage/fault-used-data/](2026-10/perf-stage/fault-used-data/), [perf-stage/short-text-data/](2026-10/perf-stage/short-text-data/) |

## Every record

### 2026-10/allocator-g9/

- [ab-pf.txt](2026-10/allocator-g9/ab-pf.txt)
- [prefault-benches.log](2026-10/allocator-g9/prefault-benches.log)
- [scale-e.txt](2026-10/allocator-g9/scale-e.txt)

### 2026-10/apis-stage3/

- [build-plan.md](2026-10/apis-stage3/build-plan.md): where Stages 1 and 2 live, where each Stage 3 piece goes, six phases with their cases, risks, and sizes; the count of `pub` generics needing bounds
- [open-questions.md](2026-10/apis-stage3/open-questions.md): what the record does not settle, each with a default
- [phase1-notes.md](2026-10/apis-stage3/phase1-notes.md): phase 1 as built (declarations and conformance), its decisions beyond the design, its new messages, and what each later phase takes
- [phase2-notes.md](2026-10/apis-stage3/phase2-notes.md): phase 2 as built (calls through a bound, witnesses, defaults, additions lowered), its decisions beyond the design, its new messages, and what later phases take
- [phase3-notes.md](2026-10/apis-stage3/phase3-notes.md): phase 3 as built (method-level bounds, additions to types with value parameters), its decisions beyond the design, and its new messages
- [phase4-notes.md](2026-10/apis-stage3/phase4-notes.md): phase 4 as built (associated types, `Iter`, std.iter), its decisions beyond the design, and its new messages
- [phase6-notes.md](2026-10/apis-stage3/phase6-notes.md): phase 6 as built (implied bounds, public generics state their bounds, `tools/state-bounds.py`), its decisions beyond the design, the migrations of std, examples, the suite, and Trig, and what Trig must know
- [trig-migration.diff](2026-10/apis-stage3/trig-migration.diff): the bounds `tools/state-bounds.py` writes in Trig's src/ (51 type parameters of 49 declarations), as a patch from Trig's root
- [review-p1.md](2026-10/apis-stage3/review-p1.md): the adversarial review of phase 1: findings by severity with their fixes and cases, points for phase 2, and what was probed without findings
- [review-p2.md](2026-10/apis-stage3/review-p2.md): the adversarial review of phase 2: findings by severity with their fixes and cases, decisions 8 and 9 checked, what was parked, and what was probed without findings
- [review-p34.md](2026-10/apis-stage3/review-p34.md): the adversarial review of phases 3 and 4: findings by severity with their fixes and cases (an item viewing its iterator's own memory, witnesses of methods with no self or beside the type's bounds, `Iter` met by a view), decisions checked, what was parked, and what was probed without findings
- [review-p6.md](2026-10/apis-stage3/review-p6.md): the adversarial review of phase 6: findings with their fixes and cases (a bound implied by a type declared later, the fix naming the bound needed, a declaration over several lines), a gap of calls through bounds recorded, and the builder's decisions checked
- [naming-sends-syncs.md](2026-10/apis-stage3/naming-sends-syncs.md): the owner's decision to name the task bounds `Sends` and `Syncs`, not `Moves` and `Shares`, and why (Rust's words; the sigils name moves and sharing within a task)

### 2026-10/apis-stage4/

- [build-plan.md](2026-10/apis-stage4/build-plan.md): what Stage 4 reuses from Stage 3, where each piece goes, the Core change first, five phases with their cases and exact messages, the oracle's and Lean's parts, risks, and sizes
- [open-questions.md](2026-10/apis-stage4/open-questions.md): what the record does not settle, each with a default, all approved by the owner (2026-10-23)
- [phase1-notes.md](2026-10/apis-stage4/phase1-notes.md): Stage 4's phase 1 as built (API object types and their rules), its decisions beyond the design, what later phases take, and the Trig comparison
- [phase2-notes.md](2026-10/apis-stage4/phase2-notes.md): Stage 4's phase 2 as built (views of API objects, the erasure, calls through tables, the copy local to its block, the oracle's part), its decisions beyond the design, its cases, the call-cost benchmark, and the Trig comparison
- [phase3-notes.md](2026-10/apis-stage4/phase3-notes.md): Stage 4's phase 3 as built (boxes of API objects: the erasure of a box, drops through the table, `<@` entries, clones and prints, loans to the drop, `Owned`'s homes, no default, local tasks, Stage 5's Cell), its decisions beyond the design, its cases, and the Trig comparison
- [review-p1.md](2026-10/apis-stage4/review-p1.md): the adversarial review of phase 1: findings by severity with their fixes and cases (a call through a type holding an object reached Zig, a frozen object, a List of objects meeting `Print`, brace messages), the builder's decisions checked, what was parked, and what was probed without findings
- [review-p2.md](2026-10/apis-stage4/review-p2.md): the adversarial review of phase 2: findings by severity with their fixes and cases (a table's names meeting the module's own, `?w` of a write object, a copy in a branch of one line, an object in a field printed), the builder's decisions checked, the call cost and a way to recover it, what was parked, and what was probed without findings
- [review-p3.md](2026-10/apis-stage4/review-p3.md): the adversarial review of phase 3: findings by severity with their fixes and cases, the builder's decisions checked, the Stage 5 designer's two holes, what was parked, and what was probed without findings

### 2026-10/apis-stage4/core-panel/

- [approved.md](2026-10/apis-stage4/core-panel/approved.md): the owner's approval, quoted
- [6-final.md](2026-10/apis-stage4/core-panel/6-final.md): the final CORE text (§1's rows, §4's row, the paragraph and list, the examples), the holes it closes, and its accepted limits
- [4-draft.md](2026-10/apis-stage4/core-panel/4-draft.md): the combined draft, each hole with its rule
- [1-core.md](2026-10/apis-stage4/core-panel/1-core.md), [2-compiler.md](2026-10/apis-stage4/core-panel/2-compiler.md), [3-adversary.md](2026-10/apis-stage4/core-panel/3-adversary.md), [5-review.md](2026-10/apis-stage4/core-panel/5-review.md): the panel's reports

### 2026-10/apis-stage5/

- [build-plan.md](2026-10/apis-stage5/build-plan.md): what Stage 5 reuses from Stage 4, where each piece goes, the Core change first, four phases (crossing bounds, shared and weak objects, the proof, owned closures as objects) with their cases and exact messages, the oracle's and Lean's parts, risks, and sizes
- [open-questions.md](2026-10/apis-stage5/open-questions.md): what the record does not settle, each with a default and a reason, approved by the owner with the panel's changes marked; 13 and 14 close holes of Stage 4's boxes
- [phase1-notes.md](2026-10/apis-stage5/phase1-notes.md): Stage 5's phase 1 as built (crossing bounds in the braces and the API, `objectBounds`, canonical view braces, the erasure's checks, the object task, no owned closure holding a task, the oracle's rule T1), its decisions beyond the design, and its cases
- [review-p1.md](2026-10/apis-stage5/review-p1.md): the adversarial review of phase 1: findings by severity with their fixes and cases (a generic body's erasure skipping each instance's bounds, `par.map` over object views reaching Zig, a held object's reason, SPEC §18's rows), the builder's four decisions checked, what was parked, what was probed without findings, and the Trig check
- [phase2-notes.md](2026-10/apis-stage5/phase2-notes.md): Stage 5's phase 2 as built (`*{A}`, `~{A}`, and `*{A + Syncs}`: the erasure of a counted handle with its holding, `frozenObject`, the braces' rules, calls, lends, counts, weak handles, crossing, `rig.ApiShared` and `rig.ApiWeak`, the table's holding and weak entries, the oracle's kinds), its decisions beyond the design, its cases, and Trig's comparison
- [review-p2.md](2026-10/apis-stage5/review-p2.md): the adversarial review of phase 2: findings by severity with their fixes and cases (a value aligned below its allocation, an optional handle counted, a frozen value as an inferred type argument, a long frozen chain's last drop), the builder's three decisions checked, the pup runs, what was parked, and what was probed without findings
- [core-draft.md](2026-10/apis-stage5/core-draft.md): the draft CORE text for the panel (§1's and §4's rows, clauses to sentences 8 and 9, a paragraph with each sentence's source, `rig pending` examples, SPEC §18's rows, and what to probe)

### 2026-10/apis-stage5/core-panel/

- [approved.md](2026-10/apis-stage5/core-panel/approved.md): the owner's approval, quoted
- [6-final.md](2026-10/apis-stage5/core-panel/6-final.md): the final CORE text (§1's and §4's rows, the clauses to sentences 8 and 9, Stage 4's list's last line, the paragraph and its list), the reviewer's three fixes folded in, the real programs it accepts and rejects (the GUI render limit), and the examples
- [4-draft.md](2026-10/apis-stage5/core-panel/4-draft.md): the combined draft, each hole with its rule, and SPEC §18's rows
- [2-compiler.md](2026-10/apis-stage5/core-panel/2-compiler.md), [3-adversary.md](2026-10/apis-stage5/core-panel/3-adversary.md), [5-review.md](2026-10/apis-stage5/core-panel/5-review.md): the panel's reports (buildability and sizes; holes A1 to A7; holes, fixes, and verdict)

### 2026-10/atomics/

- [README.md](2026-10/atomics/README.md): the design note: Rig's atomics today, what seq_cst costs, the five built-in forms with their measured gains and costs to build, what stays out, and the order of building
- [measurements.md](2026-10/atomics/measurements.md): seq_cst against the weaker orderings on Apple M5, in Zig and Rust, with arm64 and x86-64 instructions, and the counter, `update(f)`, waiting, snapshot, and false-sharing tables

### 2026-10/build-split/

- [README.md](2026-10/build-split/README.md): building Trig as several units compiled in parallel: what Zig 0.17 offers, the prototype, build time and memory, the run-time cost, what blocks a split, the compiler work, and the owner's decisions
- [data/](2026-10/build-split/data/): each build's `/usr/bin/time -l`, the cut's statistics, and every timed run
- [debug.md](2026-10/build-split/debug.md): split debug builds: Trig one unit against 2 to 10 on the Mac and pup, the rule they set, and std's per-unit start-up state

### 2026-10/check-speed/

- [README.md](2026-10/check-speed/README.md): `rig check` of Trig faster and smaller, step by step (multiply hash, module contexts by id, view reach memo, facts by node id, `smp_allocator`), the wrong free the arena hid, and the gates

### 2026-10/clone/

- [review-1.md](2026-10/clone/review-1.md): Review: clones across modules, and the fix of its finding

### 2026-10/errors-core/

- [final.md](2026-10/errors-core/final.md): the panel's result, and the final text's choices
- [brief.md](2026-10/errors-core/brief.md), [expert-1-spec-author.md](2026-10/errors-core/expert-1-spec-author.md), [expert-2-ownership.md](2026-10/errors-core/expert-2-ownership.md), [expert-3-writer.md](2026-10/errors-core/expert-3-writer.md), [expert-4-core-purist.md](2026-10/errors-core/expert-4-core-purist.md)

### 2026-10/errors-r3a/

- [design.md](2026-10/errors-r3a/design.md): R3a, the runtime's error-data plumbing
- [review-1.md](2026-10/errors-r3a/review-1.md): its review, and the resolution

### 2026-10/errors-r3/

- [design-r3-1.md](2026-10/errors-r3/design-r3-1.md): R3, fields on error members: calls, catch, match, print, main
- [review-1.md](2026-10/errors-r3/review-1.md): Review: errors that carry fields (PR #555), and how each finding was fixed
- [design-check-u.md](2026-10/errors-r3/design-check-u.md): the design check that dissolved R3's `error_data` switch (Option U)
- [u-timing.md](2026-10/errors-r3/u-timing.md): Option U against main: std.json on both machines, the instruction guard, and the micro-benchmarks

### 2026-10/errors-r25/

- [design.md](2026-10/errors-r25/design.md): R2.5, generic sets: the rules, what they lower to, and where they are built
- [review-1.md](2026-10/errors-r25/review-1.md): its review: two HIGH (a re-raise into a read-only slot, `select`'s fallible arms), one MEDIUM, three LOW, and how each was resolved

### 2026-10/errors-r2/

- [review-1.md](2026-10/errors-r2/review-1.md): Review: declared error sets (branch `errsets`, PR #542)
- [review-1-fixes.md](2026-10/errors-r2/review-1-fixes.md): how each of review 1's findings was fixed

### 2026-10/file-calls/

- [cross-core.md](2026-10/file-calls/cross-core.md): Trig's file calls across cores on pup, two physical P-cores and unpinned, against the bar for building the change
- [zod3-file-calls.md](2026-10/file-calls/zod3-file-calls.md): Trig's file calls and the blocking pool: which calls, their hand-off, and the Zig ceiling on the Mac

### 2026-10/file-calls/data/

- [buildtrig.sh](2026-10/file-calls/data/buildtrig.sh)
- [direct.diff](2026-10/file-calls/data/direct.diff)
- [instrument.patch](2026-10/file-calls/data/instrument.patch)
- [mac-counts.txt](2026-10/file-calls/data/mac-counts.txt)
- [mac-round1.txt](2026-10/file-calls/data/mac-round1.txt)
- [mac-round2.txt](2026-10/file-calls/data/mac-round2.txt)
- [meta.diff](2026-10/file-calls/data/meta.diff)
- [pgo-one.sh](2026-10/file-calls/data/pgo-one.sh)
- [pup-build.out](2026-10/file-calls/data/pup-build.out)
- [pup-summary.txt](2026-10/file-calls/data/pup-summary.txt)
- [pup-summary-2.txt](2026-10/file-calls/data/pup-summary-2.txt)
- [pup-times-6-8.txt](2026-10/file-calls/data/pup-times-6-8.txt)
- [pup-times-all.txt](2026-10/file-calls/data/pup-times-all.txt)
- [pup-times-rot.txt](2026-10/file-calls/data/pup-times-rot.txt)
- [summarize.py](2026-10/file-calls/data/summarize.py)
- [time-rot.sh](2026-10/file-calls/data/time-rot.sh)
- [time-rot-2.sh](2026-10/file-calls/data/time-rot-2.sh)
- [timetrig.py](2026-10/file-calls/data/timetrig.py)

### 2026-10/fixes/

- [parmap-cancel.md](2026-10/fixes/parmap-cancel.md): `Stop.canceled` after a failed `par.map`

### 2026-10/from-field/

- [approved.md](2026-10/from-field/approved.md): the owner's approval, quoted
- [6-final.md](2026-10/from-field/6-final.md): the paragraph, its rules as built, and the must-pass tests
- [4-draft.md](2026-10/from-field/4-draft.md): the combined draft, each rule with its reason
- [1-core.md](2026-10/from-field/1-core.md), [2-compiler.md](2026-10/from-field/2-compiler.md), [3-adversary.md](2026-10/from-field/3-adversary.md), [5-review.md](2026-10/from-field/5-review.md): the panel's reports
- [review.md](2026-10/from-field/review.md): the adversarial review of the build: a task's lend of self and a path past the checker's cut fixed, the oracle's carry copied at the call

### 2026-10/frozen/

- [design.md](2026-10/frozen/design.md): `*Frozen[T]`: a value many tasks read
- [review-1.md](2026-10/frozen/review-1.md): Review: `*Frozen[T]` (branch `frozen`), and its fixes

### 2026-10/frozen-no-weak/

- [README.md](2026-10/frozen-no-weak/README.md): the frozen layout as built, its gates, and the measurement of the weak count on Trig's `*T`, with its verdict

### 2026-10/functions/

- [capture-free.md](2026-10/functions/capture-free.md): Can a plain `fun` value cross between tasks? Soundness review
- [closure-path-captures.approved.md](2026-10/functions/closure-path-captures.approved.md): Closures that capture a field path
- [comptime.md](2026-10/functions/comptime.md): Compile-time functions (`fun cap[n: Int] -> Int`): review and v1 design
- [ctfun-build.md](2026-10/functions/ctfun-build.md): Compile-time functions v1: build report
- [grammar-recommended.diff](2026-10/functions/grammar-recommended.diff)
- [syntax-cost.md](2026-10/functions/syntax-cost.md): Compile-time functions and fun values in tasks: syntax and cost review

### 2026-10/hash-race/

- [tsrs-standing-3.md](2026-10/hash-race/tsrs-standing-3.md): Where Trig stands against tsrs, after #758 to #767, and where zod3's gap comes from
- [tsrs-standing-4.md](2026-10/hash-race/tsrs-standing-4.md): Where Trig stands against tsrs at Rig main af6e0e6bf, the gap ranked by owner, and the timing fix of rotating the first variant
- [tsrs-standing-5.md](2026-10/hash-race/tsrs-standing-5.md): Where Trig stands against tsrs at four checkers, against tsrs on one thread and on four, all six projects
- [tsrs-standing-6.md](2026-10/hash-race/tsrs-standing-6.md): Where Trig stands against tsrs after the lexer and the parser, at one checker and four, with peak memory by huge-page mode
- [tsrs-standing-7.md](2026-10/hash-race/tsrs-standing-7.md): Where Trig stands against tsrs, by the shuffled harness, against both tsrs modes and with tsrs's lib files
- [tsrs-standing-8.md](2026-10/hash-race/tsrs-standing-8.md): Where Trig stands against tsrs after packed small objects, with the cost of the id checks
- [map-memory.md](2026-10/hash-race/map-memory.md): Map memory against hashbrown (2026-11-01)

### 2026-10/hash-race/map-memory-data/

- [mapmem.rig](2026-10/hash-race/map-memory-data/mapmem.rig)
- [rig-dbg.txt](2026-10/hash-race/map-memory-data/rig-dbg.txt)
- [rig-rel.txt](2026-10/hash-race/map-memory-data/rig-rel.txt)
- [rust.txt](2026-10/hash-race/map-memory-data/rust.txt)
- [rust/Cargo.lock](2026-10/hash-race/map-memory-data/rust/Cargo.lock)
- [rust/Cargo.toml](2026-10/hash-race/map-memory-data/rust/Cargo.toml)
- [rust/src/main.rs](2026-10/hash-race/map-memory-data/rust/src/main.rs)
- [summary.txt](2026-10/hash-race/map-memory-data/summary.txt)

### 2026-10/hash-race/tsrs-standing-3-data/

- [analyze.py](2026-10/hash-race/tsrs-standing-3-data/analyze.py)
- [build.out](2026-10/hash-race/tsrs-standing-3-data/build.out)
- [build.sh](2026-10/hash-race/tsrs-standing-3-data/build.sh)
- [cmds.sh](2026-10/hash-race/tsrs-standing-3-data/cmds.sh)
- [diag.sh](2026-10/hash-race/tsrs-standing-3-data/diag.sh)
- [extdiag.txt](2026-10/hash-race/tsrs-standing-3-data/extdiag.txt)
- [faults-summary.txt](2026-10/hash-race/tsrs-standing-3-data/faults-summary.txt)
- [faults.py](2026-10/hash-race/tsrs-standing-3-data/faults.py)
- [fixed-summary.txt](2026-10/hash-race/tsrs-standing-3-data/fixed-summary.txt)
- [fixed.py](2026-10/hash-race/tsrs-standing-3-data/fixed.py)
- [fixed.txt](2026-10/hash-race/tsrs-standing-3-data/fixed.txt)
- [huge2m.txt](2026-10/hash-race/tsrs-standing-3-data/huge2m.txt)
- [lbr-summary.txt](2026-10/hash-race/tsrs-standing-3-data/lbr-summary.txt)
- [lbr.py](2026-10/hash-race/tsrs-standing-3-data/lbr.py)
- [mem-summary.txt](2026-10/hash-race/tsrs-standing-3-data/mem-summary.txt)
- [mem.py](2026-10/hash-race/tsrs-standing-3-data/mem.py)
- [prof-summary.txt](2026-10/hash-race/tsrs-standing-3-data/prof-summary.txt)
- [prof.py](2026-10/hash-race/tsrs-standing-3-data/prof.py)
- [run.sh](2026-10/hash-race/tsrs-standing-3-data/run.sh)
- [strace-c-trig.txt](2026-10/hash-race/tsrs-standing-3-data/strace-c-trig.txt)
- [strace-c-tsrs.txt](2026-10/hash-race/tsrs-standing-3-data/strace-c-tsrs.txt)
- [time.sh](2026-10/hash-race/tsrs-standing-3-data/time.sh)
- [times-b-summary.txt](2026-10/hash-race/tsrs-standing-3-data/times-b-summary.txt)
- [times-b.txt](2026-10/hash-race/tsrs-standing-3-data/times-b.txt)
- [times-both-summary.txt](2026-10/hash-race/tsrs-standing-3-data/times-both-summary.txt)
- [times-summary.txt](2026-10/hash-race/tsrs-standing-3-data/times-summary.txt)
- [times.txt](2026-10/hash-race/tsrs-standing-3-data/times.txt)
- [walks.sh](2026-10/hash-race/tsrs-standing-3-data/walks.sh)
- [walks.txt](2026-10/hash-race/tsrs-standing-3-data/walks.txt)

### 2026-10/hash-race/tsrs-standing-4-data/

- [analyze.py](2026-10/hash-race/tsrs-standing-4-data/analyze.py)
- [build.out](2026-10/hash-race/tsrs-standing-4-data/build.out)
- [build.sh](2026-10/hash-race/tsrs-standing-4-data/build.sh)
- [clock-fixed-order.txt](2026-10/hash-race/tsrs-standing-4-data/clock-fixed-order.txt)
- [clock-rotated.txt](2026-10/hash-race/tsrs-standing-4-data/clock-rotated.txt)
- [clock.py](2026-10/hash-race/tsrs-standing-4-data/clock.py)
- [cmds.sh](2026-10/hash-race/tsrs-standing-4-data/cmds.sh)
- [diag.sh](2026-10/hash-race/tsrs-standing-4-data/diag.sh)
- [extdiag.txt](2026-10/hash-race/tsrs-standing-4-data/extdiag.txt)
- [faults-summary.txt](2026-10/hash-race/tsrs-standing-4-data/faults-summary.txt)
- [faults.py](2026-10/hash-race/tsrs-standing-4-data/faults.py)
- [fixed-summary.txt](2026-10/hash-race/tsrs-standing-4-data/fixed-summary.txt)
- [fixed.py](2026-10/hash-race/tsrs-standing-4-data/fixed.py)
- [fixed.txt](2026-10/hash-race/tsrs-standing-4-data/fixed.txt)
- [huge2m.txt](2026-10/hash-race/tsrs-standing-4-data/huge2m.txt)
- [lbr-shares.txt](2026-10/hash-race/tsrs-standing-4-data/lbr-shares.txt)
- [lbr-summary.txt](2026-10/hash-race/tsrs-standing-4-data/lbr-summary.txt)
- [lbr.py](2026-10/hash-race/tsrs-standing-4-data/lbr.py)
- [mem-summary.txt](2026-10/hash-race/tsrs-standing-4-data/mem-summary.txt)
- [mem.py](2026-10/hash-race/tsrs-standing-4-data/mem.py)
- [prof-summary.txt](2026-10/hash-race/tsrs-standing-4-data/prof-summary.txt)
- [prof.py](2026-10/hash-race/tsrs-standing-4-data/prof.py)
- [run.sh](2026-10/hash-race/tsrs-standing-4-data/run.sh)
- [shares.py](2026-10/hash-race/tsrs-standing-4-data/shares.py)
- [strace-c-trig.txt](2026-10/hash-race/tsrs-standing-4-data/strace-c-trig.txt)
- [strace-c-tsrs.txt](2026-10/hash-race/tsrs-standing-4-data/strace-c-tsrs.txt)
- [time-rot.sh](2026-10/hash-race/tsrs-standing-4-data/time-rot.sh)
- [time.sh](2026-10/hash-race/tsrs-standing-4-data/time.sh)
- [times-b-summary.txt](2026-10/hash-race/tsrs-standing-4-data/times-b-summary.txt)
- [times-b.txt](2026-10/hash-race/tsrs-standing-4-data/times-b.txt)
- [times-both-summary.txt](2026-10/hash-race/tsrs-standing-4-data/times-both-summary.txt)
- [times-rot-summary.txt](2026-10/hash-race/tsrs-standing-4-data/times-rot-summary.txt)
- [times-rot.txt](2026-10/hash-race/tsrs-standing-4-data/times-rot.txt)
- [times-summary.txt](2026-10/hash-race/tsrs-standing-4-data/times-summary.txt)
- [times.txt](2026-10/hash-race/tsrs-standing-4-data/times.txt)

### 2026-10/hash-race/tsrs-standing-5-data/

- [analyze.py](2026-10/hash-race/tsrs-standing-5-data/analyze.py)
- [time.sh](2026-10/hash-race/tsrs-standing-5-data/time.sh)
- [times-summary.md](2026-10/hash-race/tsrs-standing-5-data/times-summary.md)
- [times.txt](2026-10/hash-race/tsrs-standing-5-data/times.txt)

### 2026-10/hash-race/tsrs-standing-6-data/

- [analyze.py](2026-10/hash-race/tsrs-standing-6-data/analyze.py)
- [build-trig.sh](2026-10/hash-race/tsrs-standing-6-data/build-trig.sh)
- [build.sh](2026-10/hash-race/tsrs-standing-6-data/build.sh)
- [modes.py](2026-10/hash-race/tsrs-standing-6-data/modes.py)
- [modes.txt](2026-10/hash-race/tsrs-standing-6-data/modes.txt)
- [shas.txt](2026-10/hash-race/tsrs-standing-6-data/shas.txt)
- [time.sh](2026-10/hash-race/tsrs-standing-6-data/time.sh)
- [times-summary.md](2026-10/hash-race/tsrs-standing-6-data/times-summary.md)
- [times.txt](2026-10/hash-race/tsrs-standing-6-data/times.txt)

### 2026-10/hash-race/tsrs-standing-7-data/

- [analyze.py](2026-10/hash-race/tsrs-standing-7-data/analyze.py)
- [build.sh](2026-10/hash-race/tsrs-standing-7-data/build.sh)
- [gate-summary-large.md](2026-10/hash-race/tsrs-standing-7-data/gate-summary-large.md)
- [gate-summary-small.md](2026-10/hash-race/tsrs-standing-7-data/gate-summary-small.md)
- [run.sh](2026-10/hash-race/tsrs-standing-7-data/run.sh)
- [s7.conf](2026-10/hash-race/tsrs-standing-7-data/s7.conf)
- [shas.txt](2026-10/hash-race/tsrs-standing-7-data/shas.txt)
- [times-large.txt](2026-10/hash-race/tsrs-standing-7-data/times-large.txt)
- [times-small.txt](2026-10/hash-race/tsrs-standing-7-data/times-small.txt)
- [times-summary.md](2026-10/hash-race/tsrs-standing-7-data/times-summary.md)
- [trig-log.txt](2026-10/hash-race/tsrs-standing-7-data/trig-log.txt)
- [tsc-check.sh](2026-10/hash-race/tsrs-standing-7-data/tsc-check.sh)
- [tsc-check.txt](2026-10/hash-race/tsrs-standing-7-data/tsc-check.txt)

### 2026-10/hash-race/tsrs-standing-8-data/

- [analyze.py](2026-10/hash-race/tsrs-standing-8-data/analyze.py)
- [build.sh](2026-10/hash-race/tsrs-standing-8-data/build.sh)
- [build2.sh](2026-10/hash-race/tsrs-standing-8-data/build2.sh)
- [gate-summary-large.md](2026-10/hash-race/tsrs-standing-8-data/gate-summary-large.md)
- [gate-summary-small.md](2026-10/hash-race/tsrs-standing-8-data/gate-summary-small.md)
- [s8.conf](2026-10/hash-race/tsrs-standing-8-data/s8.conf)
- [shas.txt](2026-10/hash-race/tsrs-standing-8-data/shas.txt)
- [slot.sh](2026-10/hash-race/tsrs-standing-8-data/slot.sh)
- [times-large.txt](2026-10/hash-race/tsrs-standing-8-data/times-large.txt)
- [times-small.txt](2026-10/hash-race/tsrs-standing-8-data/times-small.txt)
- [times-summary.md](2026-10/hash-race/tsrs-standing-8-data/times-summary.md)
- [trig-log.txt](2026-10/hash-race/tsrs-standing-8-data/trig-log.txt)
- [tsc-check.sh](2026-10/hash-race/tsrs-standing-8-data/tsc-check.sh)
- [tsc-check.txt](2026-10/hash-race/tsrs-standing-8-data/tsc-check.txt)

### 2026-10/hash-set-fp/

- [README.md](2026-10/hash-set-fp/README.md): A hash given whole, and frame pointers in release builds

### 2026-10/lazy-members/

- [PLAN.md](2026-10/lazy-members/PLAN.md): Lazy member tables in Trig: the plan
- [exactness.md](2026-10/lazy-members/exactness.md): Lazy member tables in Trig: exactness and measurement plan
- [port-map.md](2026-10/lazy-members/port-map.md): Port map: lazy member tables (#64475, #64526) into Trig
- [rig-fit.md](2026-10/lazy-members/rig-fit.md): Lazy member tables in Trig: how they fit Rig

### 2026-10/memory/

- [heap-residency.md](2026-10/memory/heap-residency.md): what the allocator keeps resident, per heap, and why walk-ahead raised peak RSS (2026-11-02)
- [heap-residency-data/](2026-10/memory/heap-residency-data/): the heap report's patch, pup's run script, and the Mac and pup runs
- [presize-ab-mac.txt](2026-10/memory/presize-ab-mac.txt)
- [presize-ab-pup.txt](2026-10/memory/presize-ab-pup.txt)

### 2026-10/perf-stage/

- [checks.md](2026-10/perf-stage/checks.md): Proving away Rig's checks: a survey and plan (2026-10-24)
- [proofs.md](2026-10/perf-stage/proofs.md): Spans and false-edge proofs, built and measured (2026-10-25)
- [list-grow.md](2026-10/perf-stage/list-grow.md): List growth on Trig, where it goes, what was built, and why it closed (2026-10-25)
- [table-reads.md](2026-10/perf-stage/table-reads.md): Table and List reads inside Trig, measured, and two classes taken out (2026-10-25)
- [pgo.md](2026-10/perf-stage/pgo.md): Profile-guided optimization, measured and built (2026-10-25)
- [bounds-enum.md](2026-10/perf-stage/bounds-enum.md): Bounds tests and checked enum conversion in Trig, what they execute, and the one two-test shape made one (2026-10-26)
- [codegen-gap.md](2026-10/perf-stage/codegen-gap.md): How much of Trig's gap to tsrs is Rig's code generation (2026-10-31)
- [proof-pass.md](2026-10/perf-stage/proof-pass.md): More proven indexes and length adds, measured before building (2026-10-31)
- [short-text.md](2026-10/perf-stage/short-text.md): Short text compares and appends, measured before building (2026-11-01)
- [large-blocks.md](2026-10/perf-stage/large-blocks.md): Trig's large blocks: growth slack and how they grow (2026-11-01)
- [fault-used.md](2026-10/perf-stage/fault-used.md): Faulting in only what a large List uses, measured (2026-11-01)
- [fault-used-data/](2026-10/perf-stage/fault-used-data/): the arms' patches and builds, the time-ab.sh config, and every timed run
- [typed-ids-ceiling.md](2026-10/perf-stage/typed-ids-ceiling.md): Typed table ids, measured before designing (2026-11-01)
- [lazy-table.md](2026-10/perf-stage/lazy-table.md): A Table that reserves at its first write: built, measured, stopped (2026-11-01)
- [kernel-leads.md](2026-10/perf-stage/kernel-leads.md): Three kernel-time leads, measured as one set of arms (2026-11-01)
- [tail-padding.md](2026-10/perf-stage/tail-padding.md): A Map's value in its key's tail padding: reach, read from layouts (2026-11-01)
- [scan-yield.md](2026-10/perf-stage/scan-yield.md): Yield checks in scan loops bounded by their input: the reach, the sound form, and the guarantee (2026-10-31)

### 2026-10/perf-stage/scan-yield-data/

- [builds.txt](2026-10/perf-stage/scan-yield-data/builds.txt)
- [classify-summary.txt](2026-10/perf-stage/scan-yield-data/classify-summary.txt)
- [classify.py](2026-10/perf-stage/scan-yield-data/classify.py)
- [ecount.sh](2026-10/perf-stage/scan-yield-data/ecount.sh)
- [mac-30.md](2026-10/perf-stage/scan-yield-data/mac-30.md)
- [mac-ver.md](2026-10/perf-stage/scan-yield-data/mac-ver.md)
- [mk-mac.sh](2026-10/perf-stage/scan-yield-data/mk-mac.sh)
- [mk.sh](2026-10/perf-stage/scan-yield-data/mk.sh)
- [pup-e3.md](2026-10/perf-stage/scan-yield-data/pup-e3.md)
- [pup-p3.md](2026-10/perf-stage/scan-yield-data/pup-p3.md)
- [summ-pup.py](2026-10/perf-stage/scan-yield-data/summ-pup.py)
- [time-mac.py](2026-10/perf-stage/scan-yield-data/time-mac.py)
- [version.py](2026-10/perf-stage/scan-yield-data/version.py)

### 2026-10/perf-stage/large-blocks-data/

- [lg43-ts-pattern.txt](2026-10/perf-stage/large-blocks-data/lg43-ts-pattern.txt)
- [lg43-zod3.txt](2026-10/perf-stage/large-blocks-data/lg43-zod3.txt)
- [measure.patch](2026-10/perf-stage/large-blocks-data/measure.patch)

### 2026-10/perf-stage/short-text-data/

- [confirm.sh](2026-10/perf-stage/short-text-data/confirm.sh)
- [eq-literal.patch](2026-10/perf-stage/short-text-data/eq-literal.patch)
- [instr-ecore.txt](2026-10/perf-stage/short-text-data/instr-ecore.txt)
- [short-add.patch](2026-10/perf-stage/short-text-data/short-add.patch)
- [timeceil.sh](2026-10/perf-stage/short-text-data/timeceil.sh)
- [times-1.txt](2026-10/perf-stage/short-text-data/times-1.txt)
- [times-2.txt](2026-10/perf-stage/short-text-data/times-2.txt)

### 2026-10/perf-stage/proof-pass-data/

- [arm.sh](2026-10/perf-stage/proof-pass-data/arm.sh)
- [bench.py](2026-10/perf-stage/proof-pass-data/bench.py)
- [ceil.py](2026-10/perf-stage/proof-pass-data/ceil.py)
- [shapes-proven.txt](2026-10/perf-stage/proof-pass-data/shapes-proven.txt)
- [shapes.rig](2026-10/perf-stage/proof-pass-data/shapes.rig)
- [times-1.txt](2026-10/perf-stage/proof-pass-data/times-1.txt)
- [times-2.txt](2026-10/perf-stage/proof-pass-data/times-2.txt)

### 2026-10/perf-stage/kernel-leads-data/

- [ab.sh](2026-10/perf-stage/kernel-leads-data/ab.sh)
- [build.sh](2026-10/perf-stage/kernel-leads-data/build.sh)
- [builds.txt](2026-10/perf-stage/kernel-leads-data/builds.txt)
- [e1.conf](2026-10/perf-stage/kernel-leads-data/e1.conf)
- [e2.conf](2026-10/perf-stage/kernel-leads-data/e2.conf)
- [emit.sh](2026-10/perf-stage/kernel-leads-data/emit.sh)
- [full.sh](2026-10/perf-stage/kernel-leads-data/full.sh)
- [l1.patch](2026-10/perf-stage/kernel-leads-data/l1.patch)
- [l2.patch](2026-10/perf-stage/kernel-leads-data/l2.patch)
- [l3.patch](2026-10/perf-stage/kernel-leads-data/l3.patch)
- [mk.sh](2026-10/perf-stage/kernel-leads-data/mk.sh)
- [n.conf](2026-10/perf-stage/kernel-leads-data/n.conf)
- [q.conf](2026-10/perf-stage/kernel-leads-data/q.conf)
- [summ.py](2026-10/perf-stage/kernel-leads-data/summ.py)
- [summary-e1.txt](2026-10/perf-stage/kernel-leads-data/summary-e1.txt)
- [summary-e2.txt](2026-10/perf-stage/kernel-leads-data/summary-e2.txt)
- [summary-n.txt](2026-10/perf-stage/kernel-leads-data/summary-n.txt)
- [summary-q.txt](2026-10/perf-stage/kernel-leads-data/summary-q.txt)
- [times-e1.txt](2026-10/perf-stage/kernel-leads-data/times-e1.txt)
- [times-e2.txt](2026-10/perf-stage/kernel-leads-data/times-e2.txt)
- [times-n.txt](2026-10/perf-stage/kernel-leads-data/times-n.txt)
- [times-q.txt](2026-10/perf-stage/kernel-leads-data/times-q.txt)

### 2026-10/perf-stage/lazy-table-data/

- [bench.py](2026-10/perf-stage/lazy-table-data/bench.py)
- [builds.txt](2026-10/perf-stage/lazy-table-data/builds.txt)
- [ecore.sh](2026-10/perf-stage/lazy-table-data/ecore.sh)
- [emit.sh](2026-10/perf-stage/lazy-table-data/emit.sh)
- [esumm.py](2026-10/perf-stage/lazy-table-data/esumm.py)
- [mac-c1-zero-sized.txt](2026-10/perf-stage/lazy-table-data/mac-c1-zero-sized.txt)
- [mac-c1.txt](2026-10/perf-stage/lazy-table-data/mac-c1.txt)
- [micro-pushloop.txt](2026-10/perf-stage/lazy-table-data/micro-pushloop.txt)
- [micro-run.py](2026-10/perf-stage/lazy-table-data/micro-run.py)
- [mk.sh](2026-10/perf-stage/lazy-table-data/mk.sh)
- [pbdefer.diff](2026-10/perf-stage/lazy-table-data/pbdefer.diff)
- [pup-ecore-summary.txt](2026-10/perf-stage/lazy-table-data/pup-ecore-summary.txt)
- [pup-ecore.txt](2026-10/perf-stage/lazy-table-data/pup-ecore.txt)
- [pushloop.rig](2026-10/perf-stage/lazy-table-data/pushloop.rig)
- [run-mac.sh](2026-10/perf-stage/lazy-table-data/run-mac.sh)
- [run-mac2.sh](2026-10/perf-stage/lazy-table-data/run-mac2.sh)

### 2026-10/perf-stage/typed-ids-ceiling-data/

- [arms.txt](2026-10/perf-stage/typed-ids-ceiling-data/arms.txt)
- [bench.py](2026-10/perf-stage/typed-ids-ceiling-data/bench.py)
- [builds.txt](2026-10/perf-stage/typed-ids-ceiling-data/builds.txt)
- [ceil.py](2026-10/perf-stage/typed-ids-ceiling-data/ceil.py)
- [mk.sh](2026-10/perf-stage/typed-ids-ceiling-data/mk.sh)
- [sites.txt](2026-10/perf-stage/typed-ids-ceiling-data/sites.txt)
- [summ.py](2026-10/perf-stage/typed-ids-ceiling-data/summ.py)
- [summary-pup.txt](2026-10/perf-stage/typed-ids-ceiling-data/summary-pup.txt)
- [time.sh](2026-10/perf-stage/typed-ids-ceiling-data/time.sh)
- [times-mac-1.txt](2026-10/perf-stage/typed-ids-ceiling-data/times-mac-1.txt)
- [times-mac-2.txt](2026-10/perf-stage/typed-ids-ceiling-data/times-mac-2.txt)
- [times-pup.txt](2026-10/perf-stage/typed-ids-ceiling-data/times-pup.txt)

### 2026-10/perf-stage/codegen-gap-data/

- [builds.sh](2026-10/perf-stage/codegen-gap-data/builds.sh)
- [builds2.sh](2026-10/perf-stage/codegen-gap-data/builds2.sh)
- [cats.py](2026-10/perf-stage/codegen-gap-data/cats.py)
- [checks-lines-ts-pattern.txt](2026-10/perf-stage/codegen-gap-data/checks-lines-ts-pattern.txt)
- [checks-ts-pattern.txt](2026-10/perf-stage/codegen-gap-data/checks-ts-pattern.txt)
- [checks-zod3.txt](2026-10/perf-stage/codegen-gap-data/checks-zod3.txt)
- [chk.py](2026-10/perf-stage/codegen-gap-data/chk.py)
- [chkclass.py](2026-10/perf-stage/codegen-gap-data/chkclass.py)
- [cmds.sh](2026-10/perf-stage/codegen-gap-data/cmds.sh)
- [fdiff.py](2026-10/perf-stage/codegen-gap-data/fdiff.py)
- [hand-se.patch](2026-10/perf-stage/codegen-gap-data/hand-se.patch)
- [hdr.py](2026-10/perf-stage/codegen-gap-data/hdr.py)
- [main.ts-pattern.attr](2026-10/perf-stage/codegen-gap-data/main.ts-pattern.attr)
- [main.zod3.attr](2026-10/perf-stage/codegen-gap-data/main.zod3.attr)
- [mkpgo.sh](2026-10/perf-stage/codegen-gap-data/mkpgo.sh)
- [n1-mapper-array.patch](2026-10/perf-stage/codegen-gap-data/n1-mapper-array.patch)
- [n1.py](2026-10/perf-stage/codegen-gap-data/n1.py)
- [nochk.ts-pattern.attr](2026-10/perf-stage/codegen-gap-data/nochk.ts-pattern.attr)
- [ordered-volatile.patch](2026-10/perf-stage/codegen-gap-data/ordered-volatile.patch)
- [prof.sh](2026-10/perf-stage/codegen-gap-data/prof.sh)
- [rss.py](2026-10/perf-stage/codegen-gap-data/rss.py)
- [rt-inline.patch](2026-10/perf-stage/codegen-gap-data/rt-inline.patch)
- [rtb-bench-hash-pup.txt](2026-10/perf-stage/codegen-gap-data/rtb-bench-hash-pup.txt)
- [rtb-build.sh](2026-10/perf-stage/codegen-gap-data/rtb-build.sh)
- [rtb-times.txt](2026-10/perf-stage/codegen-gap-data/rtb-times.txt)
- [rtb-tp.sh](2026-10/perf-stage/codegen-gap-data/rtb-tp.sh)
- [rtinl.py](2026-10/perf-stage/codegen-gap-data/rtinl.py)
- [rtparam.py](2026-10/perf-stage/codegen-gap-data/rtparam.py)
- [sfh.attr](2026-10/perf-stage/codegen-gap-data/sfh.attr)
- [sfp.attr](2026-10/perf-stage/codegen-gap-data/sfp.attr)
- [summ.py](2026-10/perf-stage/codegen-gap-data/summ.py)
- [summary-1.txt](2026-10/perf-stage/codegen-gap-data/summary-1.txt)
- [summary-2.txt](2026-10/perf-stage/codegen-gap-data/summary-2.txt)
- [time-rot.sh](2026-10/perf-stage/codegen-gap-data/time-rot.sh)
- [time-rot2.sh](2026-10/perf-stage/codegen-gap-data/time-rot2.sh)
- [times-rot-1.txt](2026-10/perf-stage/codegen-gap-data/times-rot-1.txt)
- [times-rot-2.txt](2026-10/perf-stage/codegen-gap-data/times-rot-2.txt)
- [waitbuild.sh](2026-10/perf-stage/codegen-gap-data/waitbuild.sh)
- [zeros-trig-ts-pattern.txt](2026-10/perf-stage/codegen-gap-data/zeros-trig-ts-pattern.txt)
- [zeros-trig-zod3.txt](2026-10/perf-stage/codegen-gap-data/zeros-trig-zod3.txt)
- [zeros-tsrs-ts-pattern.txt](2026-10/perf-stage/codegen-gap-data/zeros-tsrs-ts-pattern.txt)
- [zeros-tsrs-zod3.txt](2026-10/perf-stage/codegen-gap-data/zeros-tsrs-zod3.txt)
- [zeros.py](2026-10/perf-stage/codegen-gap-data/zeros.py)

### 2026-10/perf-stage/bounds-enum-data/

- [ab.sh](2026-10/perf-stage/bounds-enum-data/ab.sh)
- [buildtrig.sh](2026-10/perf-stage/bounds-enum-data/buildtrig.sh)
- [census.py](2026-10/perf-stage/bounds-enum-data/census.py)
- [chains.py](2026-10/perf-stage/bounds-enum-data/chains.py)
- [pprof.sh](2026-10/perf-stage/bounds-enum-data/pprof.sh)
- [sites.py](2026-10/perf-stage/bounds-enum-data/sites.py)
- [bench.sh](2026-10/perf-stage/bounds-enum-data/bench.sh)
- [hashab.sh](2026-10/perf-stage/bounds-enum-data/hashab.sh)
- [jsonab.sh](2026-10/perf-stage/bounds-enum-data/jsonab.sh)
- [v.c](2026-10/perf-stage/bounds-enum-data/v.c)
- [w.c](2026-10/perf-stage/bounds-enum-data/w.c)
- [loop-hoist.md](2026-10/perf-stage/loop-hoist.md): Table reads in loops, and what a yield check costs (2026-10-26)
- [thp-spare.md](2026-10/perf-stage/thp-spare.md): The huge-page gate's spare, 128, 64, 32 and 16 measured at pup's levels of free 2 MiB blocks, and 64 taken (2026-10-29)
- [thp-gate.md](2026-10/perf-stage/thp-gate.md): The huge-page gate on free 2 MiB blocks, measured quiet and fragmented, and kept (2026-10-28)
- [memory-traffic.md](2026-10/perf-stage/memory-traffic.md): Where Trig's memory traffic comes from, against tsrs, and what Rig can remove (2026-10-28)
- [thp-fragmented.md](2026-10/perf-stage/thp-fragmented.md): Huge pages when memory is fragmented, which users stall, and a gate on free 2 MiB blocks (2026-10-28)
- [scaling-2.md](2026-10/perf-stage/scaling-2.md): Why Trig loses more than tsrs from one checker to four, ranked by milliseconds (2026-10-28)
- [trig-zig-ceiling.md](2026-10/perf-stage/trig-zig-ceiling.md): The speed ceiling of Trig's emitted Zig, safe and unchecked, against main and tsrs (2026-10-27)
- [kernel-time.md](2026-10/perf-stage/kernel-time.md): The kernel time Rig's allocator causes in Trig, call by call, and the prefaulted pages never touched (2026-10-31)
- [table-huge.md](2026-10/perf-stage/table-huge.md): Huge pages for Tables while memory is fragmented: a window at a time, MADV_COLLAPSE, a breaker, a helper thread (2026-10-31)
- [table-arena.md](2026-10/perf-stage/table-arena.md): Tables' address space and a kept buddyinfo reading, designed, built and measured on Trig alone and stacked with checker-tasks (2026-10-31)

### 2026-10/perf-stage/loop-hoist-data/

- [bench-tasks-ab.py](2026-10/perf-stage/loop-hoist-data/bench-tasks-ab.py)
- [build.sh](2026-10/perf-stage/loop-hoist-data/build.sh)
- [licm-index-test.zig](2026-10/perf-stage/loop-hoist-data/licm-index-test.zig)
- [licm-no-index-test.zig](2026-10/perf-stage/loop-hoist-data/licm-no-index-test.zig)
- [licm-runs.zig](2026-10/perf-stage/loop-hoist-data/licm-runs.zig)
- [noalias-and-runs.patch](2026-10/perf-stage/loop-hoist-data/noalias-and-runs.patch)
- [time.sh](2026-10/perf-stage/loop-hoist-data/time.sh)

### 2026-10/perf-stage/thp-spare-data/

- [arms.diff](2026-10/perf-stage/thp-spare-data/arms.diff)
- [build.sh](2026-10/perf-stage/thp-spare-data/build.sh)
- [builds.log](2026-10/perf-stage/thp-spare-data/builds.log)
- [cmds.sh](2026-10/perf-stage/thp-spare-data/cmds.sh)
- [frag.c](2026-10/perf-stage/thp-spare-data/frag.c)
- [summ.py](2026-10/perf-stage/thp-spare-data/summ.py)
- [summary.txt](2026-10/perf-stage/thp-spare-data/summary.txt)
- [time.sh](2026-10/perf-stage/thp-spare-data/time.sh)
- [times-leave35.txt](2026-10/perf-stage/thp-spare-data/times-leave35.txt)
- [times.txt](2026-10/perf-stage/thp-spare-data/times.txt)
- [unfrag.c](2026-10/perf-stage/thp-spare-data/unfrag.c)

### 2026-10/perf-stage/table-huge-data/

- [build-hybrid.log](2026-10/perf-stage/table-huge-data/build-hybrid.log)
- [build-hybrid2.log](2026-10/perf-stage/table-huge-data/build-hybrid2.log)
- [build-jit.log](2026-10/perf-stage/table-huge-data/build-jit.log)
- [build-main.log](2026-10/perf-stage/table-huge-data/build-main.log)
- [build-seg.log](2026-10/perf-stage/table-huge-data/build-seg.log)
- [build.sh](2026-10/perf-stage/table-huge-data/build.sh)
- [cmds.sh](2026-10/perf-stage/table-huge-data/cmds.sh)
- [frag.c](2026-10/perf-stage/table-huge-data/frag.c)
- [hybrid.patch](2026-10/perf-stage/table-huge-data/hybrid.patch)
- [hybrid2.patch](2026-10/perf-stage/table-huge-data/hybrid2.patch)
- [jit.patch](2026-10/perf-stage/table-huge-data/jit.patch)
- [micro-summary.txt](2026-10/perf-stage/table-huge-data/micro-summary.txt)
- [micro.sh](2026-10/perf-stage/table-huge-data/micro.sh)
- [micro.txt](2026-10/perf-stage/table-huge-data/micro.txt)
- [microsumm.py](2026-10/perf-stage/table-huge-data/microsumm.py)
- [seg.patch](2026-10/perf-stage/table-huge-data/seg.patch)
- [stash.patch](2026-10/perf-stage/table-huge-data/stash.patch)
- [summ.py](2026-10/perf-stage/table-huge-data/summ.py)
- [summary-hybrid.txt](2026-10/perf-stage/table-huge-data/summary-hybrid.txt)
- [summary-seg.txt](2026-10/perf-stage/table-huge-data/summary-seg.txt)
- [summary.txt](2026-10/perf-stage/table-huge-data/summary.txt)
- [tabcheck.rig](2026-10/perf-stage/table-huge-data/tabcheck.rig)
- [tabjit.c](2026-10/perf-stage/table-huge-data/tabjit.c)
- [time.sh](2026-10/perf-stage/table-huge-data/time.sh)
- [times-frag.txt](2026-10/perf-stage/table-huge-data/times-frag.txt)
- [times-h-l35.txt](2026-10/perf-stage/table-huge-data/times-h-l35.txt)
- [times-h-nq.txt](2026-10/perf-stage/table-huge-data/times-h-nq.txt)
- [times-natural.txt](2026-10/perf-stage/table-huge-data/times-natural.txt)
- [times-s-l35.txt](2026-10/perf-stage/table-huge-data/times-s-l35.txt)
- [times-s-nq.txt](2026-10/perf-stage/table-huge-data/times-s-nq.txt)
- [unfrag.c](2026-10/perf-stage/table-huge-data/unfrag.c)

### 2026-10/perf-stage/table-arena-data/

- [analyze.py](2026-10/perf-stage/table-arena-data/analyze.py)
- [buildct.sh](2026-10/perf-stage/table-arena-data/buildct.sh)
- [buildtrigs.sh](2026-10/perf-stage/table-arena-data/buildtrigs.sh)
- [ecore-counts.txt](2026-10/perf-stage/table-arena-data/ecore-counts.txt)
- [macbench.sh](2026-10/perf-stage/table-arena-data/macbench.sh)
- [measure.sh](2026-10/perf-stage/table-arena-data/measure.sh)
- [pcore-times.md](2026-10/perf-stage/table-arena-data/pcore-times.md)
- [rbench.sh](2026-10/perf-stage/table-arena-data/rbench.sh)
- [runtime-benches-mac.txt](2026-10/perf-stage/table-arena-data/runtime-benches-mac.txt)
- [runtime-benches.txt](2026-10/perf-stage/table-arena-data/runtime-benches.txt)
- [summary.py](2026-10/perf-stage/table-arena-data/summary.py)
- [time.sh](2026-10/perf-stage/table-arena-data/time.sh)
- [times.txt](2026-10/perf-stage/table-arena-data/times.txt)

### 2026-10/perf-stage/kernel-time-data/

- [attr-ts-pattern.t.txt](2026-10/perf-stage/kernel-time-data/attr-ts-pattern.t.txt)
- [attr-ts-pattern.tslg.txt](2026-10/perf-stage/kernel-time-data/attr-ts-pattern.tslg.txt)
- [attr-zod3.t.txt](2026-10/perf-stage/kernel-time-data/attr-zod3.t.txt)
- [attr-zod3.tslg.txt](2026-10/perf-stage/kernel-time-data/attr-zod3.tslg.txt)
- [attr.py](2026-10/perf-stage/kernel-time-data/attr.py)
- [attr.sh](2026-10/perf-stage/kernel-time-data/attr.sh)
- [build-proto.out](2026-10/perf-stage/kernel-time-data/build-proto.out)
- [build.out](2026-10/perf-stage/kernel-time-data/build.out)
- [build.sh](2026-10/perf-stage/kernel-time-data/build.sh)
- [counts-1-summary.txt](2026-10/perf-stage/kernel-time-data/counts-1-summary.txt)
- [counts-1.txt](2026-10/perf-stage/kernel-time-data/counts-1.txt)
- [counts.sh](2026-10/perf-stage/kernel-time-data/counts.sh)
- [csum.py](2026-10/perf-stage/kernel-time-data/csum.py)
- [proto.patch](2026-10/perf-stage/kernel-time-data/proto.patch)
- [tear.c](2026-10/perf-stage/kernel-time-data/tear.c)
- [tear.txt](2026-10/perf-stage/kernel-time-data/tear.txt)
- [trace.bt](2026-10/perf-stage/kernel-time-data/trace.bt)
- [where.py](2026-10/perf-stage/kernel-time-data/where.py)
- [where.txt](2026-10/perf-stage/kernel-time-data/where.txt)

### 2026-10/perf-stage/thp-gate-data/

- [bench.sh](2026-10/perf-stage/thp-gate-data/bench.sh)
- [benches-pup.log](2026-10/perf-stage/thp-gate-data/benches-pup.log)
- [benchsum.py](2026-10/perf-stage/thp-gate-data/benchsum.py)
- [build-g.sh](2026-10/perf-stage/thp-gate-data/build-g.sh)
- [cmds.sh](2026-10/perf-stage/thp-gate-data/cmds.sh)
- [frag.c](2026-10/perf-stage/thp-gate-data/frag.c)
- [quietrun-g.sh](2026-10/perf-stage/thp-gate-data/quietrun-g.sh)
- [summ.py](2026-10/perf-stage/thp-gate-data/summ.py)
- [summary.txt](2026-10/perf-stage/thp-gate-data/summary.txt)
- [time.sh](2026-10/perf-stage/thp-gate-data/time.sh)
- [times-g-quiet.txt](2026-10/perf-stage/thp-gate-data/times-g-quiet.txt)
- [times-g.txt](2026-10/perf-stage/thp-gate-data/times-g.txt)
- [unfrag.c](2026-10/perf-stage/thp-gate-data/unfrag.c)

### 2026-10/perf-stage/memory-traffic-data/

- [alloc-trace.diff](2026-10/perf-stage/memory-traffic-data/alloc-trace.diff)
- [cat.py](2026-10/perf-stage/memory-traffic-data/cat.py)
- [cmds.sh](2026-10/perf-stage/memory-traffic-data/cmds.sh)
- [counts-raw.tsv](2026-10/perf-stage/memory-traffic-data/counts-raw.tsv)
- [counts.sh](2026-10/perf-stage/memory-traffic-data/counts.sh)
- [csum.py](2026-10/perf-stage/memory-traffic-data/csum.py)
- [faults.sh](2026-10/perf-stage/memory-traffic-data/faults.sh)
- [ipattr.py](2026-10/perf-stage/memory-traffic-data/ipattr.py)
- [layout.py](2026-10/perf-stage/memory-traffic-data/layout.py)
- [memtrace.py](2026-10/perf-stage/memory-traffic-data/memtrace.py)
- [mkx.py](2026-10/perf-stage/memory-traffic-data/mkx.py)
- [pebs.sh](2026-10/perf-stage/memory-traffic-data/pebs.sh)
- [report.py](2026-10/perf-stage/memory-traffic-data/report.py)
- [setup.sh](2026-10/perf-stage/memory-traffic-data/setup.sh)
- [xsum.py](2026-10/perf-stage/memory-traffic-data/xsum.py)
- [xtime-raw.tsv](2026-10/perf-stage/memory-traffic-data/xtime-raw.tsv)
- [xtime.sh](2026-10/perf-stage/memory-traffic-data/xtime.sh)
- `out/`: the summaries each script wrote; `tsrs/`: tsrs's mimalloc statistics and memory split

### 2026-10/perf-stage/thp-fragmented-data/

- [build.sh](2026-10/perf-stage/thp-fragmented-data/build.sh)
- [c-no-segment-huge.patch](2026-10/perf-stage/thp-fragmented-data/c-no-segment-huge.patch)
- [cmds.sh](2026-10/perf-stage/thp-fragmented-data/cmds.sh)
- [collapse.c](2026-10/perf-stage/thp-fragmented-data/collapse.c)
- [d-no-huge.patch](2026-10/perf-stage/thp-fragmented-data/d-no-huge.patch)
- [e-buddy-gate.patch](2026-10/perf-stage/thp-fragmented-data/e-buddy-gate.patch)
- [e2-buddy-gate-128.patch](2026-10/perf-stage/thp-fragmented-data/e2-buddy-gate-128.patch)
- [frag.c](2026-10/perf-stage/thp-fragmented-data/frag.c)
- [micro.sh](2026-10/perf-stage/thp-fragmented-data/micro.sh)
- [micro.txt](2026-10/perf-stage/thp-fragmented-data/micro.txt)
- [quietrun.sh](2026-10/perf-stage/thp-fragmented-data/quietrun.sh)
- [summ.py](2026-10/perf-stage/thp-fragmented-data/summ.py)
- [summary.txt](2026-10/perf-stage/thp-fragmented-data/summary.txt)
- [time.sh](2026-10/perf-stage/thp-fragmented-data/time.sh)
- [times-e2.txt](2026-10/perf-stage/thp-fragmented-data/times-e2.txt)
- [times-quiet.txt](2026-10/perf-stage/thp-fragmented-data/times-quiet.txt)
- [times-r10.txt](2026-10/perf-stage/thp-fragmented-data/times-r10.txt)
- [times-r20.txt](2026-10/perf-stage/thp-fragmented-data/times-r20.txt)
- [unfrag.c](2026-10/perf-stage/thp-fragmented-data/unfrag.c)
### 2026-10/perf-stage/scaling-2-data/

- [analyze.py](2026-10/perf-stage/scaling-2-data/analyze.py)
- [bychecker.py](2026-10/perf-stage/scaling-2-data/bychecker.py)
- [bychecker.txt](2026-10/perf-stage/scaling-2-data/bychecker.txt)
- [cmds.sh](2026-10/perf-stage/scaling-2-data/cmds.sh)
- [counters-summary.txt](2026-10/perf-stage/scaling-2-data/counters-summary.txt)
- [counters.py](2026-10/perf-stage/scaling-2-data/counters.py)
- [counters.sh](2026-10/perf-stage/scaling-2-data/counters.sh)
- [counters.txt](2026-10/perf-stage/scaling-2-data/counters.txt)
- [dynamic.sh](2026-10/perf-stage/scaling-2-data/dynamic.sh)
- [extdiag.txt](2026-10/perf-stage/scaling-2-data/extdiag.txt)
- [memory.txt](2026-10/perf-stage/scaling-2-data/memory.txt)
- [mm-summary.txt](2026-10/perf-stage/scaling-2-data/mm-summary.txt)
- [mm.py](2026-10/perf-stage/scaling-2-data/mm.py)
- [mm.sh](2026-10/perf-stage/scaling-2-data/mm.sh)
- [parse.py](2026-10/perf-stage/scaling-2-data/parse.py)
- [perfile.py](2026-10/perf-stage/scaling-2-data/perfile.py)
- [perfile.txt](2026-10/perf-stage/scaling-2-data/perfile.txt)
- [probes.sh](2026-10/perf-stage/scaling-2-data/probes.sh)
- [profile-summary.txt](2026-10/perf-stage/scaling-2-data/profile-summary.txt)
- [profile.py](2026-10/perf-stage/scaling-2-data/profile.py)
- [profile.sh](2026-10/perf-stage/scaling-2-data/profile.sh)
- [sched-stats.ts-pattern.txt](2026-10/perf-stage/scaling-2-data/sched-stats.ts-pattern.txt)
- [sched-stats.zod3.txt](2026-10/perf-stage/scaling-2-data/sched-stats.zod3.txt)
- [time.sh](2026-10/perf-stage/scaling-2-data/time.sh)
- [timeline-summary.txt](2026-10/perf-stage/scaling-2-data/timeline-summary.txt)
- [timeline.sh](2026-10/perf-stage/scaling-2-data/timeline.sh)
- [timeline2-summary.txt](2026-10/perf-stage/scaling-2-data/timeline2-summary.txt)
- [timeline3-summary.txt](2026-10/perf-stage/scaling-2-data/timeline3-summary.txt)
- [times-summary.txt](2026-10/perf-stage/scaling-2-data/times-summary.txt)
- [times.txt](2026-10/perf-stage/scaling-2-data/times.txt)

### 2026-10/perf-stage/trig-zig-ceiling-data/

- [builds.txt](2026-10/perf-stage/trig-zig-ceiling-data/builds.txt)
- [edits/se1_index.py](2026-10/perf-stage/trig-zig-ceiling-data/edits/se1_index.py)
- [edits/se2_mapper.py](2026-10/perf-stage/trig-zig-ceiling-data/edits/se2_mapper.py)
- [edits/se3_instantiate.py](2026-10/perf-stage/trig-zig-ceiling-data/edits/se3_instantiate.py)
- [edits/se4_active.py](2026-10/perf-stage/trig-zig-ceiling-data/edits/se4_active.py)
- [edits/se5_inference.py](2026-10/perf-stage/trig-zig-ceiling-data/edits/se5_inference.py)
- [edits/se6_bulk.py](2026-10/perf-stage/trig-zig-ceiling-data/edits/se6_bulk.py)
- [edits/sub.py](2026-10/perf-stage/trig-zig-ceiling-data/edits/sub.py)
- [emit.sh](2026-10/perf-stage/trig-zig-ceiling-data/emit.sh)
- [hot.py](2026-10/perf-stage/trig-zig-ceiling-data/hot.py)
- [main-rel.attr](2026-10/perf-stage/trig-zig-ceiling-data/main-rel.attr)
- [mk.sh](2026-10/perf-stage/trig-zig-ceiling-data/mk.sh)
- [mkpgo.sh](2026-10/perf-stage/trig-zig-ceiling-data/mkpgo.sh)
- [noyield.patch](2026-10/perf-stage/trig-zig-ceiling-data/noyield.patch)
- [polite.sh](2026-10/perf-stage/trig-zig-ceiling-data/polite.sh)
- [prof.sh](2026-10/perf-stage/trig-zig-ceiling-data/prof.sh)
- [queue.sh](2026-10/perf-stage/trig-zig-ceiling-data/queue.sh)
- [safe.patch](2026-10/perf-stage/trig-zig-ceiling-data/safe.patch)
- [se1-index.patch](2026-10/perf-stage/trig-zig-ceiling-data/se1-index.patch)
- [se2-mapper-outline.patch](2026-10/perf-stage/trig-zig-ceiling-data/se2-mapper-outline.patch)
- [se3-instantiate-inline.patch](2026-10/perf-stage/trig-zig-ceiling-data/se3-instantiate-inline.patch)
- [se4-active-mappers.patch](2026-10/perf-stage/trig-zig-ceiling-data/se4-active-mappers.patch)
- [se5-inference-loop.patch](2026-10/perf-stage/trig-zig-ceiling-data/se5-inference-loop.patch)
- [se6-bulk-lists.patch](2026-10/perf-stage/trig-zig-ceiling-data/se6-bulk-lists.patch)
- [summ.py](2026-10/perf-stage/trig-zig-ceiling-data/summ.py)
- [summary.txt](2026-10/perf-stage/trig-zig-ceiling-data/summary.txt)
- [time.sh](2026-10/perf-stage/trig-zig-ceiling-data/time.sh)
- [times.txt](2026-10/perf-stage/trig-zig-ceiling-data/times.txt)
- [unchecked-index-main.patch](2026-10/perf-stage/trig-zig-ceiling-data/unchecked-index-main.patch)
- [unchecked-main.patch](2026-10/perf-stage/trig-zig-ceiling-data/unchecked-main.patch)
- [unchecked.patch](2026-10/perf-stage/trig-zig-ceiling-data/unchecked.patch)
- [zigw](2026-10/perf-stage/trig-zig-ceiling-data/zigw)

### 2026-10/perf-stage/list-grow-data/

- [abk.sh](2026-10/perf-stage/list-grow-data/abk.sh)
- [bench-mac-1.log](2026-10/perf-stage/list-grow-data/bench-mac-1.log)
- [bench.sh](2026-10/perf-stage/list-grow-data/bench.sh)
- [build.sh](2026-10/perf-stage/list-grow-data/build.sh)
- [fam.py](2026-10/perf-stage/list-grow-data/fam.py)
- [json-mac-2.log](2026-10/perf-stage/list-grow-data/json-mac-2.log)
- [json-mac-3.log](2026-10/perf-stage/list-grow-data/json-mac-3.log)
- [json-mac-4.log](2026-10/perf-stage/list-grow-data/json-mac-4.log)
- [json-pup.txt](2026-10/perf-stage/list-grow-data/json-pup.txt)
- [jsonab.sh](2026-10/perf-stage/list-grow-data/jsonab.sh)
- [jsonab2.sh](2026-10/perf-stage/list-grow-data/jsonab2.sh)
- [listprof.patch](2026-10/perf-stage/list-grow-data/listprof.patch)
- [quiet.sh](2026-10/perf-stage/list-grow-data/quiet.sh)
- [sites.txt](2026-10/perf-stage/list-grow-data/sites.txt)
- [sum.py](2026-10/perf-stage/list-grow-data/sum.py)
- [sym.sh](2026-10/perf-stage/list-grow-data/sym.sh)

### 2026-10/perf-stage/checks-data/

- [build.sh](2026-10/perf-stage/checks-data/build.sh)
- [ceiling-2.txt](2026-10/perf-stage/checks-data/ceiling-2.txt)
- [ceiling.txt](2026-10/perf-stage/checks-data/ceiling.txt)
- [families.txt](2026-10/perf-stage/checks-data/families.txt)
- [family.py](2026-10/perf-stage/checks-data/family.py)
- [mac-standin.tsv](2026-10/perf-stage/checks-data/mac-standin.tsv)
- [mactime.py](2026-10/perf-stage/checks-data/mactime.py)
- [shapes.zig](2026-10/perf-stage/checks-data/shapes.zig)
- [sites.py](2026-10/perf-stage/checks-data/sites.py)
- [span.zig](2026-10/perf-stage/checks-data/span.zig)
- [stand.sh](2026-10/perf-stage/checks-data/stand.sh)
- [summ.py](2026-10/perf-stage/checks-data/summ.py)
- [timeit.py](2026-10/perf-stage/checks-data/timeit.py)

### 2026-10/partial-moves/

- [approved.md](2026-10/partial-moves/approved.md): the owner's approval, quoted
- [5-final.md](2026-10/partial-moves/5-final.md): the CORE text, its desugaring, examples, and build
- [3-draft.md](2026-10/partial-moves/3-draft.md): the combined draft, each rule with the hole it closes
- [1-design.md](2026-10/partial-moves/1-design.md), [2-adversary.md](2026-10/partial-moves/2-adversary.md), [4-review.md](2026-10/partial-moves/4-review.md): the panel's reports
- [4-census.txt](2026-10/partial-moves/4-census.txt): Trig's `swap(!x.f, empty)` sites by binding kind
- [review.md](2026-10/partial-moves/review.md): the adversarial review of the build: a parent and a child both moved out, and fields Zig renames, fixed in the drops

### 2026-10/ray-inline/

- [README.md](2026-10/ray-inline/README.md): the study: the arms, pup's cycles and frontend counters, the Mac's cycles, World.hit's loop on arm64 and x86-64, and the recommendation for the size rule
- [hit-loop.txt](2026-10/ray-inline/hit-loop.txt), [mac-rounds.txt](2026-10/ray-inline/mac-rounds.txt), [pup-rounds.txt](2026-10/ray-inline/pup-rounds.txt), [pup-perf.txt](2026-10/ray-inline/pup-perf.txt): the loop excerpts and every run

### 2026-10/safety-checks/

- [expert-B-proof-ranges.md](2026-10/safety-checks/expert-B-proof-ranges.md): Panel B: extending the proof pass (ranges, hoisting, slices, unwraps)
- [len-and-map-notes.md](2026-10/safety-checks/len-and-map-notes.md): Length invariant and Map/Set checks: notes
- [measurement.md](2026-10/safety-checks/measurement.md): What safety checks cost Trig (2026-10-21)
- [plan.md](2026-10/safety-checks/plan.md): Next Rig round (after fun-and-comptime lands): what safety checks cost Trig

### 2026-10/safety-checks/data/

- [census-all.summary.txt](2026-10/safety-checks/data/census-all.summary.txt)
- [census-base.summary.txt](2026-10/safety-checks/data/census-base.summary.txt)
- [census-bounds.summary.txt](2026-10/safety-checks/data/census-bounds.summary.txt)
- [census-cast.summary.txt](2026-10/safety-checks/data/census-cast.summary.txt)
- [census-fast.summary.txt](2026-10/safety-checks/data/census-fast.summary.txt)
- [census-index.summary.txt](2026-10/safety-checks/data/census-index.summary.txt)
- [census-other.summary.txt](2026-10/safety-checks/data/census-other.summary.txt)
- [census-overflow.summary.txt](2026-10/safety-checks/data/census-overflow.summary.txt)
- [census-tags.summary.txt](2026-10/safety-checks/data/census-tags.summary.txt)
- [measure-switch.diff](2026-10/safety-checks/data/measure-switch.diff)
- [rank-base-tsp.txt](2026-10/safety-checks/data/rank-base-tsp.txt)
- [times2.summary.txt](2026-10/safety-checks/data/times2.summary.txt)
- [times3.check](2026-10/safety-checks/data/times3.check)
- [times3.medians.txt](2026-10/safety-checks/data/times3.medians.txt)
- [times3.summary.txt](2026-10/safety-checks/data/times3.summary.txt)

### 2026-10/sched-check/

- [README.md](2026-10/sched-check/README.md): the study of cheaper yield checks: what the count costs, each alternative measured (a memory-effects hint, a flag per turn, a check per function entry, call-free loops only, short counted loops, signals), what Go and Erlang do, the preemption each keeps, the recommendation and the owner's decisions
- [data/](2026-10/sched-check/data/): the summaries of the Trig, benchmark and latency runs, and fannkuch-fast's flip loop

### 2026-10/scheduler/

- [pingpong-bisect.md](2026-10/scheduler/pingpong-bisect.md): bench/net pingpong regression on pup (2026-10-21)
- [wake-fix.md](2026-10/scheduler/wake-fix.md): Fix for the pingpong regression: PR #541 (merged as f14b86c58), rows in PR #543
- [align.md](2026-10/scheduler/align.md): Each worker on cache lines of its own (#552), and the full field layout measured against it (2026-10-22)
- [spawn-wake.md](2026-10/scheduler/spawn-wake.md): waking a worker for a spawned task, timed on the shuffled harness with an A/A arm: level, closed (2026-11-01)
- [spawn-wake-data/](2026-10/scheduler/spawn-wake-data/): the patch, the config, the times and table, and the two earlier rotated runs

### 2026-10/table-slot/

- [build-notes.md](2026-10/table-slot/build-notes.md): Table/Slot build: details
- [design-expert-A.md](2026-10/table-slot/design-expert-A.md): Panel A: typed ids into append-only stores, and counters that only count up
- [review-1-holes.md](2026-10/table-slot/review-1-holes.md): Table/Slot: holes for the builder (adversarial review of A-typed-ids.md, option B)
- [review-2-holes.md](2026-10/table-slot/review-2-holes.md): Table/Slot: second review, against 6fde90632 (table-slot)
- [store-unchecked-ab.txt](2026-10/table-slot/store-unchecked-ab.txt)

### 2026-10/timing-audit/

- [README.md](2026-10/timing-audit/README.md): the timing audit: which decisions rest on a fixed order, the three re-timed with it rotated (#678, #754, #674), and the numbers each record now has
- [data/](2026-10/timing-audit/data/): the ranked candidates, the harnesses and scripts, and every re-timed table
- [harness.md](2026-10/timing-audit/harness.md): a rotated order still favours the arm after the wrap; time-ab.sh shuffles each round after a warm-up, with its A/A test
- [data/harness/](2026-10/timing-audit/data/harness/): time-ab.sh, the A/A config, data and summary, and the rotated run that showed the bias

### 2026-10/wview-return/

- [approved.md](2026-10/wview-return/approved.md): the owner's approval, quoted
- [5-final.md](2026-10/wview-return/5-final.md): the CORE text, what it accepts and still rejects, and the build
- [3-draft.md](2026-10/wview-return/3-draft.md): the combined draft, each rule with its reason
- [1-design.md](2026-10/wview-return/1-design.md), [2-adversary.md](2026-10/wview-return/2-adversary.md), [4-review.md](2026-10/wview-return/4-review.md): the panel's reports
- [review.md](2026-10/wview-return/review.md): the adversarial review of the build: no hole; the oracle's gaps at a `break` value and `from @a` recorded, a `for` over a local write view fixed

### revamp/

- [CORE-draft.md](revamp/CORE-draft.md): Rig Core (draft 3)
- [audit-brackets-emit.md](revamp/audit-brackets-emit.md): Audit: `brackets` branch, emitter correctness and code review
- [audit-brackets-frontend.md](revamp/audit-brackets-frontend.md): Audit: brackets branch, front end and type checker
- [audit-brackets-ownership.md](revamp/audit-brackets-ownership.md): Audit: brackets branch, ownership soundness of generic functions and methods
- [audit-ca.md](revamp/audit-ca.md): Audit: closure-args (borrowed callables, `|?x|` / `|!x|`)
- [audit-cmp.md](revamp/audit-cmp.md): Audit: cmp-foundations (structural `==`, String/`[]U8` ordering)
- [audit-ctsizes-frontend.md](revamp/audit-ctsizes-frontend.md): Audit: ct-sizes, front end (grammar, checker, diagnostics, docs)
- [audit-ctsizes-soundness.md](revamp/audit-ctsizes-soundness.md): Audit: ct-sizes, soundness and emit correctness
- [audit-docs.md](revamp/audit-docs.md): Audit: documentation truth and quality (revamp @ 5f2bdbc)
- [audit-emit.md](revamp/audit-emit.md): Audit: code generator and runtime (`src/emit.zig`, `src/runtime.zig`)
- [audit-final.md](revamp/audit-final.md): Final verification: revamp @ 94df525
- [audit-followups.md](revamp/audit-followups.md): Audit: `main..followups` (nested arrays, borrowed operands, expected-type inference)
- [audit-frontend.md](revamp/audit-frontend.md): Front-end audit (revamp, base 5f2bdbc)
- [audit-fuzz.md](revamp/audit-fuzz.md): Generative fuzz audit: accept means correct (branch `revamp`, base 5f2bdbc)
- [audit-gaps.md](revamp/audit-gaps.md): Completeness audit: small gaps (revamp @ 206ea77)
- [audit-modgen-frontend.md](revamp/audit-modgen-frontend.md): Audit: generics across modules (grammar, checker, diagnostics, docs)
- [audit-modgen-soundness.md](revamp/audit-modgen-soundness.md): Audit: generics across modules — soundness lens
- [audit-ownership.md](revamp/audit-ownership.md): Audit: ownership checker (`src/ownership.zig`), revamp @ 5f2bdbc
- [audit-refuzz.md](revamp/audit-refuzz.md): Re-fuzz of the merged revamp (snapshot 5263941)
- [audit-sb.md](revamp/audit-sb.md): Adversarial audit: `slices-bytes` (main..slices-bytes, 4 commits)
- [audit-sc2.md](revamp/audit-sc2.md): Audit: syntax-cleanup-2 (adversarial review, R13)
- [audit-sema.md](revamp/audit-sema.md): Audit: declaration pass and semantic core (src/resolve.zig, src/sema.zig)
- [audit-tests.md](revamp/audit-tests.md): Audit: tests, build and CI; diagnostics and the newcomer experience
- [audit-typecheck.md](revamp/audit-typecheck.md): Audit: expression type checker (src/typecheck.zig)
- [brief-common.md](revamp/brief-common.md): Common brief for revamp implementers (phase B)
- [brief-simplify.md](revamp/brief-simplify.md): Brief: simplification pass (no behavior change)
- [burst-brief.md](revamp/burst-brief.md)
- [design-step2.md](revamp/design-step2.md): Step 2 design: array sizes from compile-time values, and value parameters on generic types
- [design-step3.md](revamp/design-step3.md): Design: generics across modules (based on `ct-sizes`)
- [design-step3c.md](revamp/design-step3c.md): Step 3c design summary (Plan agent, 2026-09-26, read-only vs main ff9aa85)
- [rig-update-2026-10-15.md](revamp/rig-update-2026-10-15.md)
- [syntax-review.md](revamp/syntax-review.md): Syntax review (5 read-only agents, 2026-09-27) — condensed findings

### revamp/r3/

- [audit-step1-facts.md](revamp/r3/audit-step1-facts.md): REVAMP-3 audit: HANDOFF step 1, "Type facts"
- [audit-step2-classify-exit.md](revamp/r3/audit-step2-classify-exit.md): REVAMP-3 audit: HANDOFF step 2, "One classifier and one exit"
- [audit-steps3-6.md](revamp/r3/audit-steps3-6.md): REVAMP-3 audit: HANDOFF steps 3–6 (the Core's planned rules)
- [bigint-report.md](revamp/r3/bigint-report.md): std.bigint report (2026-10-16)
- [bigint-review.md](revamp/r3/bigint-review.md): Review of PR #287, std.bigint (head 00965cb2d), 2026-10-16
- [brief-buildcpu.md](revamp/r3/brief-buildcpu.md): Queued round: `rig build --cpu` (owner-approved 2026-10-15, after inline2)
- [brief-common.md](revamp/r3/brief-common.md): Common brief for REVAMP-3 subagents (Rig)
- [brief-copies.md](revamp/r3/brief-copies.md): Brief: one "copies" fact (the design owner's item 3)
- [brief-declreqs.md](revamp/r3/brief-declreqs.md): Queued round: declared requirements for built-in methods
- [brief-destination-passing.md](revamp/r3/brief-destination-passing.md): Queued round: destination-passing for large aggregates
- [brief-enumorder.md](revamp/r3/brief-enumorder.md): Queued round: enums order (Trig NEEDS 44; owner-approved 2026-10-16)
- [brief-frameowners.md](revamp/r3/brief-frameowners.md): Round brief: frameowners
- [brief-grapheme-name.md](revamp/r3/brief-grapheme-name.md): Brief: one short name for "how many characters a reader sees"
- [brief-inline2.md](revamp/r3/brief-inline2.md): Brief: inline (step 3), on frameowners
- [brief-noalias.md](revamp/r3/brief-noalias.md): Queued round: `noalias` for write views (owner-approved 2026-10-15, after `rig build --cpu`)
- [brief-roundA-field-loans.md](revamp/r3/brief-roundA-field-loans.md): Round A brief: disjoint field loans (NEEDS 28)
- [brief-roundB-keeps.md](revamp/r3/brief-roundB-keeps.md): Round B brief: `keeps s` (NEEDS 11)
- [brief-step3.md](revamp/r3/brief-step3.md): Brief: HANDOFF step 3, "Reads and lends" (REVAMP-3)
- [brief-step4-5.md](revamp/r3/brief-step4-5.md): Brief: HANDOFF step 4 ("Containers hold anything") + the rest of step 5 (REVAMP-3)
- [brief-widemasks.md](revamp/r3/brief-widemasks.md): Queued round: fast wide masks in Simd (json.rig NEEDS, 2026-10-15)
- [brief-zignames.md](revamp/r3/brief-zignames.md): Queued round: names that collide in emitted Zig (found by #247's review, 2026-10-16)
- [bulk.sh](revamp/r3/bulk.sh)
- [checkprof-uncommitted.patch](revamp/r3/checkprof-uncommitted.patch)
- [ci-forensics.md](revamp/r3/ci-forensics.md): Rig CI forensic report
- [classify_equiv.py](revamp/r3/classify_equiv.py)
- [cold-evidence.md](revamp/r3/cold-evidence.md): Cold-path evidence for the oncecall rule / a `cold` marker (json.rig, 2026-10-13)
- [copies-boundary.md](revamp/r3/copies-boundary.md): Design note: where a read view of a value that copies is copied out
- [ctrlc-proposal.md](revamp/r3/ctrlc-proposal.md): Ctrl-C: an interrupt cancels `main`
- [design-proofs-v2.md](revamp/r3/design-proofs-v2.md): Design v2: checks the compiler proves away, rebuilt on units
- [design-proven-checks.md](revamp/r3/design-proven-checks.md): Design: checks the compiler proves away
- [design-reference-checker.md](revamp/r3/design-reference-checker.md): Design: a reference ownership checker for Rig (the oracle)
- [emit_equiv.py](revamp/r3/emit_equiv.py)
- [flakes-report.md](revamp/r3/flakes-report.md): Test flakes (PR #300)
- [followup-sema-dump.md](revamp/r3/followup-sema-dump.md): Follow-up: `check --facts=sema` panics on SPEC.md block at L5516
- [gate-report.md](revamp/r3/gate-report.md): What I built (all in #277)
- [gates.sh](revamp/r3/gates.sh)
- [gauntlet-design.md](revamp/r3/gauntlet-design.md): Test strategy and merge queue: Rig's gauntlet (expert report, 2026-10-17)
- [gauntlet-report.md](revamp/r3/gauntlet-report.md): Gauntlet report (2026-10-17)
- [hashmap-report.md](revamp/r3/hashmap-report.md): std.hash Map and Set against Trig's ordered map (NEEDS 42)
- [irdump.py](revamp/r3/irdump.py)
- [json-handoff.md](revamp/r3/json-handoff.md): std.json handoff from the "Rig - json.rig" session (2026-10-16)
- [json-resume.md](revamp/r3/json-resume.md): std.json: resume here ("Rig - json.rig" session, paused 2026-10-13)
- [json-to-rig.md](revamp/r3/json-to-rig.md): std.json → Rig: where it stands, and what it needs from the compiler
- [json-x86-20261013.log](revamp/r3/json-x86-20261013.log)
- [lend-base-redesign.md](revamp/r3/lend-base-redesign.md): lend-base, redesigned
- [lend-base-resume.md](revamp/r3/lend-base-resume.md): lend-base: resume notes (review round 1 fixes)
- [loc.sh](revamp/r3/loc.sh)
- [nexus-lsp-dryrun.md](revamp/r3/nexus-lsp-dryrun.md): Nexus PR #50 (`nexus --editor`) dry run on Rig, 2026-10-16
- [nexus-lsp-review.md](revamp/r3/nexus-lsp-review.md)
- [nexus-pin-recipe.md](revamp/r3/nexus-pin-recipe.md): Nexus pin through Zig's package manager (recipe from the Nexus session, 2026-10-10)
- [nexus-sync-keeps.diff](revamp/r3/nexus-sync-keeps.diff)
- [nexus-sync-polish.diff](revamp/r3/nexus-sync-polish.diff)
- [nexus-sync-rename.diff](revamp/r3/nexus-sync-rename.diff)
- [nexus-sync-seam2b.diff](revamp/r3/nexus-sync-seam2b.diff)
- [nexus-sync-v0.2.0.diff](revamp/r3/nexus-sync-v0.2.0.diff)
- [notes-0.1.4.md](revamp/r3/notes-0.1.4.md): Fixed
- [notes-0.1.5.md](revamp/r3/notes-0.1.5.md): Fixed
- [notes-0.1.6.md](revamp/r3/notes-0.1.6.md): Fixed
- [notes-0.2.0.md](revamp/r3/notes-0.2.0.md): New in the language
- [notes-0.2.1.md](revamp/r3/notes-0.2.1.md): Fixed
- [notes-0.2.2.md](revamp/r3/notes-0.2.2.md): Fixed
- [notes-0.2.3.md](revamp/r3/notes-0.2.3.md): Fixed
- [notes-0.2.4.md](revamp/r3/notes-0.2.4.md): Fixed
- [notes-0.2.5.md](revamp/r3/notes-0.2.5.md): The rule
- [notes-0.2.6.md](revamp/r3/notes-0.2.6.md): Fixed
- [notes-0.2.7.md](revamp/r3/notes-0.2.7.md): New
- [notes-0.2.8.md](revamp/r3/notes-0.2.8.md): Fixed
- [notes-0.2.9.md](revamp/r3/notes-0.2.9.md): Fixed
- [one-decider-inventory.md](revamp/r3/one-decider-inventory.md): One decider: inventory of emit's ownership and memory decisions
- [open-items.md](revamp/r3/open-items.md): Open items that must not be lost (post-v0.2.0)
- [owner-brief-ownership-regex.md](revamp/r3/owner-brief-ownership-regex.md): Owner brief: field loans, `keeps`, the `replace` fix, std.regex
- [payload-loan-redesign.md](revamp/r3/payload-loan-redesign.md): payload-loan, redesigned
- [polish_rewrite.py](revamp/r3/polish_rewrite.py)
- [pr-arm-temps.md](revamp/r3/pr-arm-temps.md): Keep a match arm's temporaries in the arm, and count an assignment target's uses after its value
- [pr-assign-desugar.md](revamp/r3/pr-assign-desugar.md): Check and emit an assignment as its value, then its store
- [pr-b4a.md](revamp/r3/pr-b4a.md): Summary
- [pr-b4b.md](revamp/r3/pr-b4b.md): Summary
- [pr-barefor.md](revamp/r3/pr-barefor.md): Bare `for`
- [pr-bits.md](revamp/r3/pr-bits.md): PR: bit methods and the wrapping left shift
- [pr-cache-cap.md](revamp/r3/pr-cache-cap.md): Cap the package cache by size (branch cache-cap)
- [pr-cell-mark.md](revamp/r3/pr-cell-mark.md): Mark every change to a shared Cell with a write lend
- [pr-cell-mut.md](revamp/r3/pr-cell-mut.md): Emit views of Cell holders as mutable pointers, and drop `@constCast`
- [pr-cell-temp.md](revamp/r3/pr-cell-temp.md): Lend or change a temporary holding a Cell, in its statement's slot
- [pr-cell-temp2.md](revamp/r3/pr-cell-temp2.md): Keep a temporary holding a Cell in its statement's slot, reached by one leaf walk
- [pr-closure-arity.md](revamp/r3/pr-closure-arity.md): PR closure-arity
- [pr-closures.md](revamp/r3/pr-closures.md): PR notes: closures as values, round 1 (`closures`)
- [pr-codev.md](revamp/r3/pr-codev.md): Generate src/parser.zig at build time
- [pr-copies.md](revamp/r3/pr-copies.md): One "copies" fact (ownership lane B)
- [pr-decide.md](revamp/r3/pr-decide.md): Decisions: `for x in !it`, and CORE on Static and holders
- [pr-docs-rules.md](revamp/r3/pr-docs-rules.md)
- [pr-errors-r1-notes.md](revamp/r3/pr-errors-r1-notes.md): PR notes: errors that carry data, round R1 (`errors`)
- [pr-errors.md](revamp/r3/pr-errors.md): What round 1 does
- [pr-fieldloans.md](revamp/r3/pr-fieldloans.md): The rule as built
- [pr-fold.md](revamp/r3/pr-fold.md): The fold (text plan, step 2): one text view
- [pr-for-iter.md](revamp/r3/pr-for-iter.md): Walk an iterator with `for`
- [pr-forlend.md](revamp/r3/pr-forlend.md): A soundness fix found on the way
- [pr-grid-delta.md](revamp/r3/pr-grid-delta.md): Rerun only what changed: `--delta` and a results cache
- [pr-gtloans.md](revamp/r3/pr-gtloans.md): The hole, on `main`
- [pr-hashapi.md](revamp/r3/pr-hashapi.md)
- [pr-hashfast.md](revamp/r3/pr-hashfast.md)
- [pr-header-paths.md](revamp/r3/pr-header-paths.md): Summary
- [pr-hotfix4.md](revamp/r3/pr-hotfix4.md): Summary
- [pr-hotfix5.md](revamp/r3/pr-hotfix5.md): Summary
- [pr-hotfix6.md](revamp/r3/pr-hotfix6.md): Summary
- [pr-hotfix7.md](revamp/r3/pr-hotfix7.md): Summary
- [pr-ignored-bang.md](revamp/r3/pr-ignored-bang.md): Summary
- [pr-inline.md](revamp/r3/pr-inline.md): Inline small, only-called functions
- [pr-keeps.md](revamp/r3/pr-keeps.md): The rule as built
- [pr-keywords.md](revamp/r3/pr-keywords.md): Keywords in the grammar
- [pr-lend-base.md](revamp/r3/pr-lend-base.md): Summary
- [pr-longtokens.md](revamp/r3/pr-longtokens.md): Design
- [pr-loop-lowering.md](revamp/r3/pr-loop-lowering.md): Lower every loop through one desugaring the checker walks
- [pr-mapfields.md](revamp/r3/pr-mapfields.md): The empty constructor `T()`
- [pr-mapset.md](revamp/r3/pr-mapset.md): R0: B1 to B3
- [pr-move-done.md](revamp/r3/pr-move-done.md): `<` always leaves its source done
- [pr-never-data.md](revamp/r3/pr-never-data.md): Mutation is never data
- [pr-objchain.md](revamp/r3/pr-objchain.md): Spell struct as obj, and continue a statement on a leading-dot line
- [pr-one-decider-2.md](revamp/r3/pr-one-decider-2.md): One decider, stage 2: the match, header, call, loop, and print decisions
- [pr-one-decider.md](revamp/r3/pr-one-decider.md): One decider: emit reads the checkers' decisions, never makes them
- [pr-payload-loan.md](revamp/r3/pr-payload-loan.md): Summary
- [pr-payload-names.md](revamp/r3/pr-payload-names.md): Summary
- [pr-polish-params.md](revamp/r3/pr-polish-params.md): Polish: parameter lists on every definition, Rig's own builtins, a style check
- [pr-polish.md](revamp/r3/pr-polish.md): Summary
- [pr-proofs.md](revamp/r3/pr-proofs.md): PR notes: proven checks, round 1 (`proofs`)
- [pr-proofs2.md](revamp/r3/pr-proofs2.md): PR notes: proven checks on units (`proofs2`)
- [pr-rem-min.md](revamp/r3/pr-rem-min.md): Summary
- [pr-rename.md](revamp/r3/pr-rename.md): v0.3.0 renames: `^T`, `List`, `String` / `?String`
- [pr-revamp.md](revamp/r3/pr-revamp.md): Summary
- [pr-rig-names.md](revamp/r3/pr-rig-names.md): `@name(T)` returns Rig's names
- [pr-rules.md](revamp/r3/pr-rules.md): Summary
- [pr-seam2b.md](revamp/r3/pr-seam2b.md): Summary
- [pr-seam3.md](revamp/r3/pr-seam3.md): Seam 3: a box, an optional, and a generic T hold a read view of an owner
- [pr-setorder.md](revamp/r3/pr-setorder.md): PR #128 (setorder): one recorded order for every assignment
- [pr-simd.md](revamp/r3/pr-simd.md): SIMD round 1 (`simd` branch): what was built, and open questions
- [pr-static.md](revamp/r3/pr-static.md): Static (text plan, step 1)
- [pr-syntax-a.md](revamp/r3/pr-syntax-a.md): Summary
- [pr-syntax-b.md](revamp/r3/pr-syntax-b.md): Summary
- [pr-targetarch.md](revamp/r3/pr-targetarch.md): Semantics
- [pr-test-infra.md](revamp/r3/pr-test-infra.md): Speed up the test tooling (no compiler semantics change)
- [pr-v022.md](revamp/r3/pr-v022.md): Summary
- [pr-while-step.md](revamp/r3/pr-while-step.md): Check a while step after the body, and send labeled continues through it
- [proofguard-parked.md](revamp/r3/proofguard-parked.md): proofguard: parked (2026-10-12)
- [proposal-call-stores.md](revamp/r3/proposal-call-stores.md): Proposal: a signature that reads an argument without keeping it
- [proposal-closures.md](revamp/r3/proposal-closures.md): Proposal: closures as values (Trig NEEDS 5)
- [proposal-compact-optionals.md](revamp/r3/proposal-compact-optionals.md): Proposal: compact optionals ("this object's none is id 0")
- [proposal-errors.md](revamp/r3/proposal-errors.md): Proposal: errors that carry data (Trig NEEDS 7)
- [proposal-field-loans.md](revamp/r3/proposal-field-loans.md): Proposal: field-disjoint loans
- [proposal-generic-loans.md](revamp/r3/proposal-generic-loans.md): Proposal: loans ride on `T`
- [proposal-hashfast.md](revamp/r3/proposal-hashfast.md): Proposal: hashfast, faster std.hash Map and Set, and a string interner
- [proposal-modules-constants.md](revamp/r3/proposal-modules-constants.md): Proposal: modules at scale, and constant tables
- [proposal-panic-print.md](revamp/r3/proposal-panic-print.md): Proposal: `panic`, `warn`, and `dbg` beside `print`
- [proposal-regex.md](revamp/r3/proposal-regex.md): Proposal: std.regex, a linear-time matching engine (NEEDS 24)
- [proposal-results-tuples.md](revamp/r3/proposal-results-tuples.md): Proposal: multiple results, not tuples
- [proposal-shared-scans.md](revamp/r3/proposal-shared-scans.md): Proposal: share std.json's general routines through std
- [proposal-small-spellings.md](revamp/r3/proposal-small-spellings.md): Proposal: small features Trig found, and how to spell them
- [proposal-symbols.md](revamp/r3/proposal-symbols.md): Proposal: symbols (`:name`), and labels move off `:`
- [proposal-text-names-v2.md](revamp/r3/proposal-text-names-v2.md): Proposal v2: the words and names for measuring text
- [proposal-text-names.md](revamp/r3/proposal-text-names.md): Proposal: the words and names for measuring text in Rig
- [proposal-traits-map.md](revamp/r3/proposal-traits-map.md): OWNER DECISIONS (2026-10-13, via the Trig session) — these override the text below
- [proposal-unicode.md](revamp/r3/proposal-unicode.md): Proposal: std.unicode, and the text helpers Trig asked for (NEEDS 22 follow-on)
- [pup-base.sh](revamp/r3/pup-base.sh)
- [pup-gates.sh](revamp/r3/pup-gates.sh)
- [pup-lib.sh](revamp/r3/pup-lib.sh)
- [pup.md](revamp/r3/pup.md): pup: the Linux test machine
- [pup.sh](revamp/r3/pup.sh)
- [review-307.md](revamp/r3/review-307.md): Review: PR #307 (stack-overflow-139), overflow handler
- [review-arm-temps-2.md](revamp/r3/review-arm-temps-2.md): Review 2: arm-temps (45fa39d4, e65b2bff; base main d6b0b6b2)
- [review-arm-temps.md](revamp/r3/review-arm-temps.md): Review: arm-temps (45fa39d4, base main b0f156c9)
- [review-assign-desugar.md](revamp/r3/review-assign-desugar.md): Review: assign-desugar (202b13fd)
- [review-b4a-round2.md](revamp/r3/review-b4a-round2.md): Review round 2: B4a fixes (b4-emit at b7e89291)
- [review-b4a.md](revamp/r3/review-b4a.md): Review: B4a (branch `b4-emit` at 26f0d3ce)
- [review-b4b-1.md](revamp/r3/review-b4b-1.md): Review: B4b part 1 (2d47a2db, d9225c3c)
- [review-b4b-2.md](revamp/r3/review-b4b-2.md): Review: B4b part 2 (ddefa968, "Let a read match's payload views outlive the arm where the match reads in place")
- [review-b4b-3.md](revamp/r3/review-b4b-3.md): Review: B4b part 2, second round (6b00e981) and part 3 (61b7cf53, 800bd825)
- [review-c-rules-round2.md](revamp/r3/review-c-rules-round2.md): Review round 2: the C rules (`c-rules` at `1c06aac9`)
- [review-c-rules.md](revamp/r3/review-c-rules.md): Review: the C rules (`c-rules` at `8f4ea627`)
- [review-cache-cap-1.md](revamp/r3/review-cache-cap-1.md): Review: cache-cap (src/main.zig, test/) -- can it delete/rename/modify what rig did not create, or a package in use?
- [review-cell-mark-1.md](revamp/r3/review-cell-mark-1.md): Review: cell-mark (PR #100, head c0721793), round 1
- [review-cell-mark-2.md](revamp/r3/review-cell-mark-2.md): Review: cell-mark (PR #100, head 340406f2), round 2
- [review-cell-mut.md](revamp/r3/review-cell-mut.md): Review: cell-mut (head 4c521b6a, against main 0cd9f3e3)
- [review-cell-temp-2.md](revamp/r3/review-cell-temp-2.md): Review round 2: cell-temp (1fb2acba, base main 5e551bc5)
- [review-cell-temp.md](revamp/r3/review-cell-temp.md): Review: cell-temp (09cc3e04, `git diff 81c75010...cell-temp`)
- [review-cell-temp2-2.md](revamp/r3/review-cell-temp2-2.md): Review: cell-temp2, round 2 (e5111234, then 7fb643b4)
- [review-cell-temp2.md](revamp/r3/review-cell-temp2.md): Review: cell-temp2 (543d4e2a, base 5db36f06)
- [review-copies-2.md](revamp/r3/review-copies-2.md): Review 2: branch `copies`, the fix commits
- [review-copies.md](revamp/r3/review-copies.md): Review: branch `copies` (one "copies" fact)
- [review-fold-1.md](revamp/r3/review-fold-1.md): Review: fold (601f9ecd vs main 3ed2964f), adversarial soundness, round 1
- [review-fold-2.md](revamp/r3/review-fold-2.md): Review: fold 0d9a73af, round 2 (argument evaluation order after the H1 fix)
- [review-for-iter-1.md](revamp/r3/review-for-iter-1.md): Review 1 of for-iter (ebc35dda on a2398d67)
- [review-for-iter-2.md](revamp/r3/review-for-iter-2.md): Review 2 of for-iter (857d86e8)
- [review-grid-delta.md](revamp/r3/review-grid-delta.md): Review: grid-delta (dc422902), can `--delta` give a false green?
- [review-header-paths-1.md](revamp/r3/review-header-paths-1.md): Review: header-paths (PR #96), round 1
- [review-header-paths-2.md](revamp/r3/review-header-paths-2.md): Review: header-paths (PR #96), round 2
- [review-hotfix7.md](revamp/r3/review-hotfix7.md): Review: hotfix-generic-payload (v0.2.1 candidate)
- [review-ignored-bang-2.md](revamp/r3/review-ignored-bang-2.md): Re-review: `ignored-bang` at a4325ccb (merges main 1d356a09)
- [review-ignored-bang-3.md](revamp/r3/review-ignored-bang-3.md): Review 3: ignored-bang at d4cd3085 (new since a4325ccb)
- [review-ignored-bang-4.md](revamp/r3/review-ignored-bang-4.md): Review 4: ignored-bang fix commits (d4cd3085..309a3e5c)
- [review-ignored-bang.md](revamp/r3/review-ignored-bang.md): Review: `ignored-bang` at 596161e4 (impl da4cf0b3)
- [review-lend-base-1.md](revamp/r3/review-lend-base-1.md): Review: PR #90 `lend-base` (e73f7390 vs main faceba15)
- [review-lend-base-2.md](revamp/r3/review-lend-base-2.md): Review 2: PR #90 `lend-base` (bb46d1a0 vs main faceba15) — PARTIAL
- [review-lend-base-3.md](revamp/r3/review-lend-base-3.md): Review 3: PR #90 `lend-base`, the redesign (f395daef vs main faceba15)
- [review-loop-lowering.md](revamp/r3/review-loop-lowering.md): Review: loop-lowering (head bd04787e)
- [review-move-done-2.md](revamp/r3/review-move-done-2.md): Review round 2: `move-done` at c1a7d3f4 (base c169ec89)
- [review-move-done.md](revamp/r3/review-move-done.md): Review: `move-done` (1738234f, a82ee668) on main c169ec89
- [review-never-data-1.md](revamp/r3/review-never-data-1.md): review-never-data-1: adversarial soundness review of `never-data` (7d224dab vs 0fc49541)
- [review-never-data-2.md](revamp/r3/review-never-data-2.md): review-never-data-2: F1 / F2 fixes at 3fa689e0
- [review-one-decider-2.md](revamp/r3/review-one-decider-2.md): Review: one-decider-2 at 173b6a6e (base main 53cbff4f)
- [review-payload-loan-1.md](revamp/r3/review-payload-loan-1.md): Review 1 of PR #94 (payload-loan), head 310f5ecb, base main 48f20f2a
- [review-payload-loan-2.md](revamp/r3/review-payload-loan-2.md): Review 2 of PR #94 (payload-loan), head 14d85287, base main 48f20f2a
- [review-payload-loan-3.md](revamp/r3/review-payload-loan-3.md): Review 3 of PR #94 (payload-loan), the redesign, head 4fd21fa6, base main 48f20f2a
- [review-payload-loan-4.md](revamp/r3/review-payload-loan-4.md): Review 4 of PR #94 (payload-loan), head d2a437c5, against 4fd21fa6 (base main 48f20f2a)
- [review-payload-loan-5.md](revamp/r3/review-payload-loan-5.md): Review 5 (final) of PR #94 (payload-loan), head d73cebf6, against 48f20f2a
- [review-payload-names.md](revamp/r3/review-payload-names.md): Review: payload-names at bf652b0e
- [review-polish-1.md](revamp/r3/review-polish-1.md): Review: PR #95 `polish` (head aea73c3f, base 48f20f2a), round 1
- [review-polish-2.md](revamp/r3/review-polish-2.md): Review: PR #95 `polish` (head ac9dcd8a), round 2: cache deletion only
- [review-polish-3.md](revamp/r3/review-polish-3.md): Review: PR #95 `polish` (head 48b6db55), round 3: locks, tag, recognizer
- [review-rename-1.md](revamp/r3/review-rename-1.md): Review of PR #109 (rename, 2fbed81c vs 369f1230)
- [review-rules-1.md](revamp/r3/review-rules-1.md): Review of PR #102 (rules), c60184c3 - reviewer 1
- [review-seam2-round2.md](revamp/r3/review-seam2-round2.md): Review: seam2 round 2 (fixes ee6744f9, d723648b, 5ecbb669, c4b5e9f8)
- [review-seam2.md](revamp/r3/review-seam2.md): Review: seam2 (`!` lends any value to write), round 1
- [review-seam2b-fixes.md](revamp/r3/review-seam2b-fixes.md): Review: seam2b fix commits (1f5e16c6, dff5d589, e4e327da, e416deb8)
- [review-seam2b.md](revamp/r3/review-seam2b.md): Review: seam2b (`!` lends any value to write), round 1
- [review-seam3-1.md](revamp/r3/review-seam3-1.md): Review seam3-1: use-after-free hunt in programs PR #104 newly accepts
- [review-seam3-2.md](revamp/r3/review-seam3-2.md): Review seam3-2: is `sema.reachedTypeVars` complete? (head 5f9fb4ff)
- [review-static-2.md](revamp/r3/review-static-2.md): Review of PR #105 (Static), a204f003: can a view of an owner get type Static?
- [review-stdjson.md](revamp/r3/review-stdjson.md): Review: std.json round (`stdjson`, worktree /Users/shreeve/Data/Code/rig-stdjson)
- [review-step1-round2.md](revamp/r3/review-step1-round2.md): Review round 2: REVAMP-3 step 1 fixes (`r3-step1` HEAD `67f88767`)
- [review-step1.md](revamp/r3/review-step1.md): Review: REVAMP-3 step 1, "Type facts" (`485e1a06..r3-step1` = `b7ca0e90`)
- [review-step10-round2.md](revamp/r3/review-step10-round2.md): Review round 2: step 10 storage facts (`r3-step10-facts` at `9594b403`)
- [review-step10.md](revamp/r3/review-step10.md): Review: REVAMP-3 step 10 storage facts (`r3-step10-facts` at `144dd575`)
- [review-step2.md](revamp/r3/review-step2.md): REVAMP-3 review: HANDOFF step 2, "One classifier and one exit"
- [review-step3-round2.md](revamp/r3/review-step3-round2.md): Review round 2: REVAMP-3 step 3 fixes (`r3-step3` HEAD `58250e50`)
- [review-step3.md](revamp/r3/review-step3.md): Review: REVAMP-3 step 3, "Reads and lends" (`r3-step3`, `911d91c0..5e38370e`)
- [review-step45-round2.md](revamp/r3/review-step45-round2.md): Review round 2: REVAMP-3 steps 4 and 5 fixes (`r3-step45` at `a2e72ce8`)
- [review-step45.md](revamp/r3/review-step45.md): Review: REVAMP-3 steps 4 and 5 (`r3-step45` at `3098df0f`)
- [review-step6.md](revamp/r3/review-step6.md): Review: REVAMP-3 step 6, result origins (`r3-step6` at `24b9759b`)
- [review-syntax-a-1.md](revamp/r3/review-syntax-a-1.md): Review: PR #92 `syntax-a` (head c755b7c0, base main c7085d43)
- [review-syntax-a-2.md](revamp/r3/review-syntax-a-2.md): Review: PR #92 `syntax-a`, round 2 (c755b7c0..689d9ddc)
- [review-syntax-b-1.md](revamp/r3/review-syntax-b-1.md): Review syntax-b, round 1 (PR #93, head 4d8cb4a8, base main 79768d0b)
- [review-syntax-b-2.md](revamp/r3/review-syntax-b-2.md): Review syntax-b, round 2 (PR #93, head 15b151da, base main 79768d0b)
- [review-test-infra-fixes.md](revamp/r3/review-test-infra-fixes.md): Re-review: `test-infra` fix commits (48e8ab77..93411ac1, diff 48e8ab77..09595e0f)
- [review-test-infra.md](revamp/r3/review-test-infra.md): Review: branch `test-infra` (48e8ab77, 6 commits over main 0cbf7e7a)
- [review-v022.md](revamp/r3/review-v022.md): Review: seam2-hotfixes, the v0.2.2 candidate
- [review-view-payload.md](revamp/r3/review-view-payload.md): Review: fix-view-payload-match (f5b0d00d), fast gate
- [review-while-step-2.md](revamp/r3/review-while-step-2.md): Review 2: while-step-hotfix (fix 955fa5c6)
- [review-while-step.md](revamp/r3/review-while-step.md): Review: while-step-hotfix
- [riff-templates.md](revamp/r3/riff-templates.md): Riff: string templates, "show the expression", and the inline wrap
- [rig-questions.md](revamp/r3/rig-questions.md): Open questions for the Rig session (design owner), REVAMP-3
- [round1-nexus-sync.diff](revamp/r3/round1-nexus-sync.diff)
- [round1-report.md](revamp/r3/round1-report.md): Round 1 — R + F + 0: rendering, flushing, `warn` and `panic`
- [round1-review.md](revamp/r3/round1-review.md): PR #292 review, round 1 (head 82ff55a6e)
- [simd64-overflow-report.md](revamp/r3/simd64-overflow-report.md): aarch64: vector `uadd.with.overflow` reports overflow where there is none when the sum is also used (32+ byte lanes)
- [stack-overflow-report.md](revamp/r3/stack-overflow-report.md): stack_overflow_recursion exit 139 (release, Linux x86_64)
- [step1-carveout.md](revamp/r3/step1-carveout.md): Step 1 carve-out: stopping 1.5 (in-place views), and what that does to 1.6
- [study-mutation-never-data.md](revamp/r3/study-mutation-never-data.md): Study: "mutation is never data"
- [study-prefix-xor.md](revamp/r3/study-prefix-xor.md): Study: the in-string mask (prefix XOR) on x86 and arm64, 2026-10-15
- [study-write-view-bindings.md](revamp/r3/study-write-view-bindings.md): Study: write views held in bindings (rules 3 and 4)
- [survey-move-done.md](revamp/r3/survey-move-done.md): Survey: `<` on a place that is neither ended nor emptied (move-done)
- [survey-move-done.tsv](revamp/r3/survey-move-done.tsv)
- [syntax-a-resume.md](revamp/r3/syntax-a-resume.md): syntax-a: resume here
- [templates-design.md](revamp/r3/templates-design.md): Backtick templates: how not to screw it up
- [terminology-guide.md](revamp/r3/terminology-guide.md): Terminology guide: lend, view, loan (REVAMP-3, HANDOFF step 7)
- [text-api-final.md](revamp/r3/text-api-final.md): Rig text API: the owner's final, consolidated (2026-10-13, via Trig)
- [where.sh](revamp/r3/where.sh)
- [zig-audit.md](revamp/r3/zig-audit.md): Zig 0.17 audit of the Zig that Rig owns
- [zig-guide-addendum.md](revamp/r3/zig-guide-addendum.md): 4.3 Folding and wrapping traps for code that generates Zig (silent or surprising)

### revamp/r3/cell-mark/

- [rewrite.py](revamp/r3/cell-mark/rewrite.py)

### revamp/r3/decide/

- [rewrite.py](revamp/r3/decide/rewrite.py)

### revamp/r3/errors/

- [bench2.sh](revamp/r3/errors/bench2.sh)

### revamp/r3/errors-panel/

- [1-languages.md](revamp/r3/errors-panel/1-languages.md): Errors that carry data: a languages survey, and the approved design measured against it
- [2-backend.md](revamp/r3/errors-panel/2-backend.md): Errors that carry data: the backend view (panel expert 2)
- [3-ownership.md](revamp/r3/errors-panel/3-ownership.md): Expert 3: ownership and real error use
- [4-review.md](revamp/r3/errors-panel/4-review.md): Review 4: an adversarial read of errors-spec.md
- [README.md](revamp/r3/errors-panel/README.md): Errors with data: panel and SPEC
- [errors-spec.md](revamp/r3/errors-panel/errors-spec.md): Errors that carry data: the SPEC

### revamp/r3/held/

- [0001-Search-std.sort-and-std.slices-for-a-view-of-the-val.patch](revamp/r3/held/0001-Search-std.sort-and-std.slices-for-a-view-of-the-val.patch)
- [0002-Move-a-loop-local-name-out-with-a-bare-break.patch](revamp/r3/held/0002-Move-a-loop-local-name-out-with-a-bare-break.patch)
- [0003-Release-a-view-field-s-old-loans-when-it-is-pointed-.patch](revamp/r3/held/0003-Release-a-view-field-s-old-loans-when-it-is-pointed-.patch)

### revamp/r3/json-tools/

- [colon.patch.md](revamp/r3/json-tools/colon.patch.md): colon: the `:` after a key decided with one read (std.json experiment, 2026-10-16)
- [make_wsspec.py](revamp/r3/json-tools/make_wsspec.py)

### revamp/r3/logs/

- [fieldloans-burst-matrix2.log](revamp/r3/logs/fieldloans-burst-matrix2.log)

### revamp/r3/objchain/

- [bulk.py](revamp/r3/objchain/bulk.py)
- [bulk2.py](revamp/r3/objchain/bulk2.py)
- [compare_rewrite.py](revamp/r3/objchain/compare_rewrite.py)
- [dockeys.py](revamp/r3/objchain/dockeys.py)

### revamp/r3/origins/

- [fit.md](revamp/r3/origins/fit.md): Origins: fit with Rig and its users
- [formal.md](revamp/r3/origins/formal.md): Origins: the formal model and Rust parity
- [impl.md](revamp/r3/origins/impl.md): Origins: the implementation plan
- [prior-art.md](revamp/r3/origins/prior-art.md): Origins: prior art
- [red-team.md](revamp/r3/origins/red-team.md): Origins: red team
- [synthesis-power.md](revamp/r3/origins/synthesis-power.md): Origins: the recommended design (synthesis, power lens)
- [synthesis-simplicity.md](revamp/r3/origins/synthesis-simplicity.md): Origins: one recommended design (synthesis, simplicity lens)

### revamp/r3/origins/probes-impl/

- [proto-inferred.diff](revamp/r3/origins/probes-impl/proto-inferred.diff)

### revamp/r3/parity/

- [BRIEF.md](revamp/r3/parity/BRIEF.md): Parity panel brief: what Rig needs to be on par with Rust
- [concurrency.md](revamp/r3/parity/concurrency.md): concurrency
- [formal-methods.md](revamp/r3/parity/formal-methods.md): formal-methods
- [rust-soundness.md](revamp/r3/parity/rust-soundness.md): rust-soundness
- [simplicity-assurance.md](revamp/r3/parity/simplicity-assurance.md): simplicity-assurance
- [systems-ffi.md](revamp/r3/parity/systems-ffi.md): systems-ffi
- [types-traits.md](revamp/r3/parity/types-traits.md): types-traits

### revamp/r3/polish/

- [rewrite.py](revamp/r3/polish/rewrite.py)

### revamp/r3/rename/

- [compare_rewrite.py](revamp/r3/rename/compare_rewrite.py)
- [docs_box.py](revamp/r3/rename/docs_box.py)
- [remap_oracle.py](revamp/r3/rename/remap_oracle.py)
- [rewrite.py](revamp/r3/rename/rewrite.py)
- [tagrename.py](revamp/r3/rename/tagrename.py)

### revamp/r3/rev147/

- [pupcmd.sh](revamp/r3/rev147/pupcmd.sh)

### revamp/r3/review-fold-2-probes/

- [run.sh](revamp/r3/review-fold-2-probes/run.sh)

### revamp/r3/review-for-iter-1-probes/

- [head_b.txt](revamp/r3/review-for-iter-1-probes/head_b.txt)

### revamp/r3/review-header-paths-1-probes/grid1/

- [results.log](revamp/r3/review-header-paths-1-probes/grid1/results.log)

### revamp/r3/review-header-paths-1-probes/grid2/

- [results.log](revamp/r3/review-header-paths-1-probes/grid2/results.log)

### revamp/r3/review-header-paths-1-probes/tools/

- [batch.sh](revamp/r3/review-header-paths-1-probes/tools/batch.sh)
- [gen.py](revamp/r3/review-header-paths-1-probes/tools/gen.py)
- [gen2.py](revamp/r3/review-header-paths-1-probes/tools/gen2.py)
- [one.sh](revamp/r3/review-header-paths-1-probes/tools/one.sh)
- [oracle-narrow-receiver-own-lend.diff](revamp/r3/review-header-paths-1-probes/tools/oracle-narrow-receiver-own-lend.diff)
- [oracle_all.sh](revamp/r3/review-header-paths-1-probes/tools/oracle_all.sh)
- [oracle_recv.sh](revamp/r3/review-header-paths-1-probes/tools/oracle_recv.sh)
- [p.sh](revamp/r3/review-header-paths-1-probes/tools/p.sh)
- [recv_files.txt](revamp/r3/review-header-paths-1-probes/tools/recv_files.txt)

### revamp/r3/review-lend-base-2-probes/

- [chk.sh](revamp/r3/review-lend-base-2-probes/chk.sh)
- [gen.py](revamp/r3/review-lend-base-2-probes/gen.py)
- [hint.gen.txt](revamp/r3/review-lend-base-2-probes/hint.gen.txt)
- [probe.sh](revamp/r3/review-lend-base-2-probes/probe.sh)
- [run1.sh](revamp/r3/review-lend-base-2-probes/run1.sh)
- [runall.sh](revamp/r3/review-lend-base-2-probes/runall.sh)

### revamp/r3/review-lend-base-3-probes/

- [hint.py](revamp/r3/review-lend-base-3-probes/hint.py)
- [probe.sh](revamp/r3/review-lend-base-3-probes/probe.sh)

### revamp/r3/review-lend-base-3-probes/s/

- [list.txt](revamp/r3/review-lend-base-3-probes/s/list.txt)

### revamp/r3/review-payload-loan-1-probes/

- [probe.sh](revamp/r3/review-payload-loan-1-probes/probe.sh)

### revamp/r3/review-payload-loan-2-probes/

- [probe.sh](revamp/r3/review-payload-loan-2-probes/probe.sh)
- [results.txt](revamp/r3/review-payload-loan-2-probes/results.txt)

### revamp/r3/review-payload-loan-4-probes/

- [probe.sh](revamp/r3/review-payload-loan-4-probes/probe.sh)
- [results.txt](revamp/r3/review-payload-loan-4-probes/results.txt)

### revamp/r3/review-payload-loan-5-probes/

- [probe.sh](revamp/r3/review-payload-loan-5-probes/probe.sh)
- [results.txt](revamp/r3/review-payload-loan-5-probes/results.txt)

### revamp/r3/review-payload-loan-5-probes/equiv30/

- [results.txt](revamp/r3/review-payload-loan-5-probes/equiv30/results.txt)

### revamp/r3/review-payload-loan-5-probes/gen/

- [acc.sh](revamp/r3/review-payload-loan-5-probes/gen/acc.sh)
- [g1.py](revamp/r3/review-payload-loan-5-probes/gen/g1.py)
- [g2.py](revamp/r3/review-payload-loan-5-probes/gen/g2.py)
- [g3.py](revamp/r3/review-payload-loan-5-probes/gen/g3.py)
- [g4.py](revamp/r3/review-payload-loan-5-probes/gen/g4.py)
- [g5.py](revamp/r3/review-payload-loan-5-probes/gen/g5.py)
- [g6.py](revamp/r3/review-payload-loan-5-probes/gen/g6.py)
- [g7.py](revamp/r3/review-payload-loan-5-probes/gen/g7.py)
- [g8.py](revamp/r3/review-payload-loan-5-probes/gen/g8.py)

### revamp/r3/review-seam3-1-probes/

- [SUMMARY.txt](revamp/r3/review-seam3-1-probes/SUMMARY.txt)

### revamp/r3/review-syntax-b-2-probes/

- [trial-fixes.diff](revamp/r3/review-syntax-b-2-probes/trial-fixes.diff)

### revamp/r3/revsimd2/

- [rw_end_grid_gen.py](revamp/r3/revsimd2/rw_end_grid_gen.py)

### revamp/r3/rules/

- [rewrite.py](revamp/r3/rules/rewrite.py)

### revamp/r3/sigil-test/

- [lengths.txt](revamp/r3/sigil-test/lengths.txt)
- [reader-questions.md](revamp/r3/sigil-test/reader-questions.md): Reading questions
- [translate.py](revamp/r3/sigil-test/translate.py)

### revamp/r3/sigil-test/cheatsheets/

- [A.md](revamp/r3/sigil-test/cheatsheets/A.md): Rig on one page
- [B.md](revamp/r3/sigil-test/cheatsheets/B.md): Rig on one page
- [C.md](revamp/r3/sigil-test/cheatsheets/C.md): Rig on one page
- [D.md](revamp/r3/sigil-test/cheatsheets/D.md): Rig on one page

### revamp/r3/sigil-test/key/

- [questions.md](revamp/r3/sigil-test/key/questions.md): Reading questions and answer key
- [writing-solutions.md](revamp/r3/sigil-test/key/writing-solutions.md): Writing tasks: solutions (variant A)

### revamp/r3/sigil-test/results/

- [GRADES.md](revamp/r3/sigil-test/results/GRADES.md): Sigil usability test: grades
- [read-A1.md](revamp/r3/sigil-test/results/read-A1.md): Answers
- [read-A2.md](revamp/r3/sigil-test/results/read-A2.md): Answers
- [read-B1.md](revamp/r3/sigil-test/results/read-B1.md): Answers
- [read-B2.md](revamp/r3/sigil-test/results/read-B2.md): Answers
- [read-C1.md](revamp/r3/sigil-test/results/read-C1.md): Answers
- [read-C2.md](revamp/r3/sigil-test/results/read-C2.md): Answers
- [read-D1.md](revamp/r3/sigil-test/results/read-D1.md): Answers
- [read-D2.md](revamp/r3/sigil-test/results/read-D2.md): Answers

### revamp/r3/sigil-test/results/write-A/

- [notes.md](revamp/r3/sigil-test/results/write-A/notes.md): Notes

### revamp/r3/sigil-test/results/write-B/

- [notes.md](revamp/r3/sigil-test/results/write-B/notes.md): Notes

### revamp/r3/sigil-test/results/write-C/

- [notes.md](revamp/r3/sigil-test/results/write-C/notes.md): Notes

### revamp/r3/sigil-test/results/write-D/

- [notes.md](revamp/r3/sigil-test/results/write-D/notes.md): Notes

### revamp/r3/sigil-test/results-clean/

- [GRADES.md](revamp/r3/sigil-test/results-clean/GRADES.md): Grades: clean no-guide test, variants A and D
- [clean-A-fable.md](revamp/r3/sigil-test/results-clean/clean-A-fable.md): Rig reading report
- [clean-A-haiku.md](revamp/r3/sigil-test/results-clean/clean-A-haiku.md): First guesses
- [clean-A-opus.md](revamp/r3/sigil-test/results-clean/clean-A-opus.md): Rig reading exercise
- [clean-A-sonnet.md](revamp/r3/sigil-test/results-clean/clean-A-sonnet.md): Rig: reading it cold
- [clean-D-fable.md](revamp/r3/sigil-test/results-clean/clean-D-fable.md): Rig: reading cold
- [clean-D-haiku.md](revamp/r3/sigil-test/results-clean/clean-D-haiku.md): Step 1: First guesses
- [clean-D-opus.md](revamp/r3/sigil-test/results-clean/clean-D-opus.md): Rig: first guesses, answers to the reading questions, and revised meanings
- [clean-D-sonnet.md](revamp/r3/sigil-test/results-clean/clean-D-sonnet.md): Rig: first-contact read
- [prompt.txt](revamp/r3/sigil-test/results-clean/prompt.txt)
- [prompt2.txt](revamp/r3/sigil-test/results-clean/prompt2.txt)

### revamp/r3/sigil-test/results-cold/

- [GRADES.md](revamp/r3/sigil-test/results-cold/GRADES.md): Cold sigil test: grades
- [cold-Ah.md](revamp/r3/sigil-test/results-cold/cold-Ah.md): Cold reading of Rig sigils: answers
- [cold-Ao.md](revamp/r3/sigil-test/results-cold/cold-Ao.md): Answers
- [cold-As.md](revamp/r3/sigil-test/results-cold/cold-As.md): Cold reading of Rig (set A)
- [cold-Dh.md](revamp/r3/sigil-test/results-cold/cold-Dh.md): Cold reading of Rig sigils: answers
- [cold-Do.md](revamp/r3/sigil-test/results-cold/cold-Do.md): Answers
- [cold-Ds.md](revamp/r3/sigil-test/results-cold/cold-Ds.md): Cold reading of Rig

### revamp/r3/sigil-test/writing/

- [tasks.md](revamp/r3/sigil-test/writing/tasks.md): Writing tasks

### revamp/r3/speed/

- [brief.md](revamp/r3/speed/brief.md): Brief: how do we iterate on Rig much faster?
- [infra.md](revamp/r3/speed/infra.md): infra: make verification much faster without weakening it
- [process.md](revamp/r3/speed/process.md): Speed: the process and the plan ("process")
- [timeline.md](revamp/r3/speed/timeline.md): timeline: where the wall-clock time goes

### revamp/r3/step10/

- [design.md](revamp/r3/step10/design.md): Step 10: one lowering for the checker and the emitter (design study)

### revamp/r3/study-write-view-bindings/

- [analyze.py](revamp/r3/study-write-view-bindings/analyze.py)
- [bugs.md](revamp/r3/study-write-view-bindings/bugs.md)
- [bugs.py](revamp/r3/study-write-view-bindings/bugs.py)
- [extract_docs.sh](revamp/r3/study-write-view-bindings/extract_docs.sh)
- [fallout.md](revamp/r3/study-write-view-bindings/fallout.md): Fallout: programs accepted on main that each config rejects
- [findings2.py](revamp/r3/study-write-view-bindings/findings2.py)
- [gen_matrix.py](revamp/r3/study-write-view-bindings/gen_matrix.py)
- [groups.json](revamp/r3/study-write-view-bindings/groups.json)
- [instrumentation.diff](revamp/r3/study-write-view-bindings/instrumentation.diff)
- [run_all.sh](revamp/r3/study-write-view-bindings/run_all.sh)
- [sites.md](revamp/r3/study-write-view-bindings/sites.md)
- [sites.py](revamp/r3/study-write-view-bindings/sites.py)
- [sweep.py](revamp/r3/study-write-view-bindings/sweep.py)

### revamp/r3/syntax-input/

- [RIG-SYNTAX.md](revamp/r3/syntax-input/RIG-SYNTAX.md): Rig spelling for Trig

### revamp/r3/syntax-input/rig-syntax/

- [README.md](revamp/r3/syntax-input/rig-syntax/README.md): Rig syntax: ideas from Trig, deferred
- [RIG-SYNTAX-OPTIONS.md](revamp/r3/syntax-input/rig-syntax/RIG-SYNTAX-OPTIONS.md): Rig syntax options: guards, conditionals, and how much freedom
- [RUBY-IDIOMS.md](revamp/r3/syntax-input/rig-syntax/RUBY-IDIOMS.md): The owner's Ruby, said in Rig

### revamp/r3/traits-map-probes/

- [run.sh](revamp/r3/traits-map-probes/run.sh)

### revamp/r3/widemasks/

- [inter.py](revamp/r3/widemasks/inter.py)
- [mac-build.sh](revamp/r3/widemasks/mac-build.sh)
- [mac-time.log](revamp/r3/widemasks/mac-time.log)
- [mac-time.py](revamp/r3/widemasks/mac-time.py)
- [pup-build.sh](revamp/r3/widemasks/pup-build.sh)
- [pup-time.sh](revamp/r3/widemasks/pup-time.sh)

### revamp/reports/

- [addpub.py](revamp/reports/addpub.py)
- [alldiff.sh](revamp/reports/alldiff.sh)
- [bench.sh](revamp/reports/bench.sh)
- [chk.sh](revamp/reports/chk.sh)
- [cmp.sh](revamp/reports/cmp.sh)
- [dead.py](revamp/reports/dead.py)
- [loc.py](revamp/reports/loc.py)
- [parenify.py](revamp/reports/parenify.py)
- [pr.md](revamp/reports/pr.md): Correctness
- [pr11.md](revamp/reports/pr11.md): Language
- [pr12.md](revamp/reports/pr12.md): Language
- [pr13.md](revamp/reports/pr13.md): Language
- [pr14.md](revamp/reports/pr14.md): Language
- [pr15.md](revamp/reports/pr15.md): Language
- [pr16.md](revamp/reports/pr16.md): Language
- [pr17.md](revamp/reports/pr17.md): The rule
- [pr26.md](revamp/reports/pr26.md): Language
- [pr27.md](revamp/reports/pr27.md): Changes
- [pr28.md](revamp/reports/pr28.md): Each error belongs to its set
- [pr29.md](revamp/reports/pr29.md): The bug
- [pr30.md](revamp/reports/pr30.md): Mechanism
- [pr9.md](revamp/reports/pr9.md): Language
- [scan.sh](revamp/reports/scan.sh)
- [verify.py](revamp/reports/verify.py)

### revamp/reports/R11a/

- [r.sh](revamp/reports/R11a/r.sh)

### revamp/reports/R11b/

- [fuzz.py](revamp/reports/R11b/fuzz.py)
- [fuzz1.py](revamp/reports/R11b/fuzz1.py)
- [t.sh](revamp/reports/R11b/t.sh)

### revamp/reports/R11b/perf/

- [gen.py](revamp/reports/R11b/perf/gen.py)

### revamp/reports/R11b/repro/F2_selfnesting_cubic/

- [gen.py](revamp/reports/R11b/repro/F2_selfnesting_cubic/gen.py)

### revamp/reports/R13/

- [fuzz.py](revamp/reports/R13/fuzz.py)
- [r.sh](revamp/reports/R13/r.sh)
- [rfuzz.py](revamp/reports/R13/rfuzz.py)
- [tfuzz.py](revamp/reports/R13/tfuzz.py)

### revamp/reports/R15/

- [fuzz.py](revamp/reports/R15/fuzz.py)
- [sfuzz.py](revamp/reports/R15/sfuzz.py)
- [t.sh](revamp/reports/R15/t.sh)

### revamp/reports/R16/

- [t.sh](revamp/reports/R16/t.sh)
- [tm.sh](revamp/reports/R16/tm.sh)

### revamp/reports/R3c1/

- [r.sh](revamp/reports/R3c1/r.sh)
- [rm.sh](revamp/reports/R3c1/rm.sh)

### revamp/reports/audit-docs/

- [links.py](revamp/reports/audit-docs/links.py)
- [notes.md](revamp/reports/audit-docs/notes.md): notes

### revamp/reports/audit-docs/p/

- [run.sh](revamp/reports/audit-docs/p/run.sh)

### revamp/reports/audit-emit/

- [cmp.sh](revamp/reports/audit-emit/cmp.sh)
- [t.sh](revamp/reports/audit-emit/t.sh)
- [zr.sh](revamp/reports/audit-emit/zr.sh)

### revamp/reports/audit-frontend/

- [p.sh](revamp/reports/audit-frontend/p.sh)

### revamp/reports/audit-fuzz/

- [casepack.py](revamp/reports/audit-fuzz/casepack.py)
- [fuzz_parse.py](revamp/reports/audit-fuzz/fuzz_parse.py)
- [gen_cf.py](revamp/reports/audit-fuzz/gen_cf.py)
- [gen_ctx.py](revamp/reports/audit-fuzz/gen_ctx.py)
- [gen_feat.py](revamp/reports/audit-fuzz/gen_feat.py)
- [gen_gen.py](revamp/reports/audit-fuzz/gen_gen.py)
- [gen_int.py](revamp/reports/audit-fuzz/gen_int.py)
- [gen_lit.py](revamp/reports/audit-fuzz/gen_lit.py)
- [gen_mod.py](revamp/reports/audit-fuzz/gen_mod.py)
- [gen_ovf.py](revamp/reports/audit-fuzz/gen_ovf.py)
- [gen_own.py](revamp/reports/audit-fuzz/gen_own.py)
- [gen_tmp.py](revamp/reports/audit-fuzz/gen_tmp.py)
- [harness.py](revamp/reports/audit-fuzz/harness.py)
- [runq.sh](revamp/reports/audit-fuzz/runq.sh)
- [split.py](revamp/reports/audit-fuzz/split.py)
- [summ.py](revamp/reports/audit-fuzz/summ.py)

### revamp/reports/audit-ownership/

- [gen_perf.py](revamp/reports/audit-ownership/gen_perf.py)
- [gen_perf2.py](revamp/reports/audit-ownership/gen_perf2.py)
- [gen_perf3.py](revamp/reports/audit-ownership/gen_perf3.py)
- [t.sh](revamp/reports/audit-ownership/t.sh)
- [t1.sh](revamp/reports/audit-ownership/t1.sh)

### revamp/reports/audit-tests/

- [cov.sh](revamp/reports/audit-tests/cov.sh)
- [gen.py](revamp/reports/audit-tests/gen.py)

### revamp/reports/core-audit/

- [CORE.md](revamp/reports/core-audit/CORE.md): Rig Core (draft for review)
- [WORK-ORDER.md](revamp/reports/core-audit/WORK-ORDER.md): Realizing the Rig Core: gap map and work order
- [containers.md](revamp/reports/core-audit/containers.md): Core audit: containers, assignment, and the standard library
- [docs.md](revamp/reports/core-audit/docs.md): Core audit: documents against the Core
- [emit.md](revamp/reports/core-audit/emit.md): Core audit: failure, syntax outside the core, and emit honesty
- [kinds.md](revamp/reports/core-audit/kinds.md): Core audit: value kinds and type facts
- [loans.md](revamp/reports/core-audit/loans.md): Core audit: loans, control flow, shared storage
- [reads.md](revamp/reports/core-audit/reads.md): Core audit: reads, lends, and temporaries

### revamp/reports/core-audit/probes/docs/

- [results-main.txt](revamp/reports/core-audit/probes/docs/results-main.txt)
- [results-rig-text.txt](revamp/reports/core-audit/probes/docs/results-rig-text.txt)

### revamp/reports/core-audit/probes/emit/

- [proto-d3-d6-newly-rejected.txt](revamp/reports/core-audit/probes/emit/proto-d3-d6-newly-rejected.txt)
- [proto-d3-d6.diff](revamp/reports/core-audit/probes/emit/proto-d3-d6.diff)
- [run.sh](revamp/reports/core-audit/probes/emit/run.sh)

### revamp/reports/core-audit/probes/emit/speed/

- [bench.py](revamp/reports/core-audit/probes/emit/speed/bench.py)
- [prof-debug-head.txt](revamp/reports/core-audit/probes/emit/speed/prof-debug-head.txt)
- [synth.py](revamp/reports/core-audit/probes/emit/speed/synth.py)
- [timer.patch](revamp/reports/core-audit/probes/emit/speed/timer.patch)

### revamp/reports/core-audit/probes/kinds/

- [run.sh](revamp/reports/core-audit/probes/kinds/run.sh)

### revamp/reports/core-audit/probes/loans/

- [results-check-main.txt](revamp/reports/core-audit/probes/loans/results-check-main.txt)
- [results-check-rig-text.txt](revamp/reports/core-audit/probes/loans/results-check-rig-text.txt)

### revamp/reports/core-audit/probes/reads/

- [results.txt](revamp/reports/core-audit/probes/reads/results.txt)
- [run.sh](revamp/reports/core-audit/probes/reads/run.sh)

### revamp/reports/docs/

- [blocks.py](revamp/reports/docs/blocks.py)
- [links.py](revamp/reports/docs/links.py)
- [t.sh](revamp/reports/docs/t.sh)

### revamp/reports/docs/ed/

- [apply.py](revamp/reports/docs/ed/apply.py)
- [renum.py](revamp/reports/docs/ed/renum.py)
- [spec1.py](revamp/reports/docs/ed/spec1.py)
- [spec2.py](revamp/reports/docs/ed/spec2.py)
- [spec3.py](revamp/reports/docs/ed/spec3.py)
- [spec4.py](revamp/reports/docs/ed/spec4.py)
- [spec5.py](revamp/reports/docs/ed/spec5.py)
- [spec6.py](revamp/reports/docs/ed/spec6.py)
- [spec7.py](revamp/reports/docs/ed/spec7.py)
- [spec8.py](revamp/reports/docs/ed/spec8.py)
- [spec9.py](revamp/reports/docs/ed/spec9.py)

### revamp/reports/docs/probes/rm/

- [p.sh](revamp/reports/docs/probes/rm/p.sh)
- [p2.sh](revamp/reports/docs/probes/rm/p2.sh)
- [p3.sh](revamp/reports/docs/probes/rm/p3.sh)

### revamp/reports/fe/t/

- [f6.sh](revamp/reports/fe/t/f6.sh)

### revamp/reports/fix/

- [stage.py](revamp/reports/fix/stage.py)

### revamp/reports/fix11/

- [runone.sh](revamp/reports/fix11/runone.sh)

### revamp/reports/mig/

- [fix_md.py](revamp/reports/mig/fix_md.py)
- [fix_rig.py](revamp/reports/mig/fix_rig.py)

### revamp/reports/own/

- [t1.sh](revamp/reports/own/t1.sh)

### revamp/reports/purity/

- [designer.md](revamp/reports/purity/designer.md): Rig: a designer's review for consistency, symmetry, and completeness
- [newbie.md](revamp/reports/purity/newbie.md): Rig through a newcomer's eyes
- [principles.md](revamp/reports/purity/principles.md): Rig principles audit: did the sigils hold?
- [rustzig.md](revamp/reports/purity/rustzig.md): Rig through Rust and Zig eyes

### revamp/reports/purity/newbie/

- [log.md](revamp/reports/purity/newbie/log.md): Newcomer error log

### revamp/reports/review-errors/

- [p.sh](revamp/reports/review-errors/p.sh)

### revamp/reports/review-lang4/

- [r.sh](revamp/reports/review-lang4/r.sh)

### revamp/reports/review-place/

- [cmp.sh](revamp/reports/review-place/cmp.sh)
- [run1.sh](revamp/reports/review-place/run1.sh)
- [runacc.sh](revamp/reports/review-place/runacc.sh)
- [split.sh](revamp/reports/review-place/split.sh)

### revamp/reports/review-revamp-checkers/

- [cmp.sh](revamp/reports/review-revamp-checkers/cmp.sh)

### revamp/reports/review-revamp-rest/mut/

- [acc.py](revamp/reports/review-revamp-rest/mut/acc.py)
- [acc2.py](revamp/reports/review-revamp-rest/mut/acc2.py)
- [crash.py](revamp/reports/review-revamp-rest/mut/crash.py)
- [mut.py](revamp/reports/review-revamp-rest/mut/mut.py)
- [mut2.py](revamp/reports/review-revamp-rest/mut/mut2.py)

### revamp/reports/review-sc5/

- [both.sh](revamp/reports/review-sc5/both.sh)

### revamp/reports/review-sc5/fuzz/

- [gen.py](revamp/reports/review-sc5/fuzz/gen.py)
- [num.py](revamp/reports/review-sc5/fuzz/num.py)
- [num2.py](revamp/reports/review-sc5/fuzz/num2.py)
- [num3.py](revamp/reports/review-sc5/fuzz/num3.py)

### revamp/reports/review-std/

- [r.sh](revamp/reports/review-std/r.sh)
- [x.sh](revamp/reports/review-std/x.sh)

### revamp/reports/review-subctor/

- [r.sh](revamp/reports/review-subctor/r.sh)

### revamp/reports/review-take/

- [r.sh](revamp/reports/review-take/r.sh)

### revamp/reports/review-text/

- [run.sh](revamp/reports/review-text/run.sh)

### revamp/reports/review-text2/

- [run.sh](revamp/reports/review-text2/run.sh)

### revamp/reports/review-text3/

- [run.sh](revamp/reports/review-text3/run.sh)

### revamp/reports/review-text4/

- [cmp.sh](revamp/reports/review-text4/cmp.sh)
- [run.sh](revamp/reports/review-text4/run.sh)

### revamp/reports/rv-sema/

- [hunks.py](revamp/reports/rv-sema/hunks.py)

### revamp/reports/rvtests/

- [base_cli1.tsv](revamp/reports/rvtests/base_cli1.tsv)
- [base_cli2.tsv](revamp/reports/rvtests/base_cli2.tsv)
- [base_cold.tsv](revamp/reports/rvtests/base_cold.tsv)
- [base_warm.tsv](revamp/reports/rvtests/base_warm.tsv)
- [pin.py](revamp/reports/rvtests/pin.py)

### revamp/reports/sb/

- [c4a.py](revamp/reports/sb/c4a.py)
- [c4b.py](revamp/reports/sb/c4b.py)
- [d5.py](revamp/reports/sb/d5.py)
- [docs3.py](revamp/reports/sb/docs3.py)
- [docs4.py](revamp/reports/sb/docs4.py)
- [i5.py](revamp/reports/sb/i5.py)
- [probe.sh](revamp/reports/sb/probe.sh)

### revamp/reports/sc2/

- [classify.py](revamp/reports/sc2/classify.py)
- [fill.py](revamp/reports/sc2/fill.py)
- [opth.py](revamp/reports/sc2/opth.py)

### revamp/reports/seams/

- [main-sweep.tsv](revamp/reports/seams/main-sweep.tsv)
- [one.sh](revamp/reports/seams/one.sh)
- [root-cause.md](revamp/reports/seams/root-cause.md): Why Rig's recent work keeps producing soundness bugs, and how to stop it
- [strategy.md](revamp/reports/seams/strategy.md): Is there merit in Rig? A strategy review
- [surface.md](revamp/reports/seams/surface.md): Rig's language surface: heartburn, and a path back to a small core
- [temporaries.md](revamp/reports/seams/temporaries.md): Temporaries in Rig: one rule
- [text-sweep.tsv](revamp/reports/seams/text-sweep.tsv)

### revamp/reports/seams/surface/

- [run.sh](revamp/reports/seams/surface/run.sh)

### revamp/reports/split/

- [split.py](revamp/reports/split/split.py)
- [verify.sh](revamp/reports/split/verify.sh)

### revamp/reports/split/out/0/docs/

- [INTERNALS.md](revamp/reports/split/out/0/docs/INTERNALS.md): Rig compiler internals

### revamp/reports/split/out/1/docs/

- [INTERNALS.md](revamp/reports/split/out/1/docs/INTERNALS.md): Rig compiler internals

### revamp/reports/split/out/2/docs/

- [INTERNALS.md](revamp/reports/split/out/2/docs/INTERNALS.md): Rig compiler internals

### revamp/reports/split/out/3/docs/

- [INTERNALS.md](revamp/reports/split/out/3/docs/INTERNALS.md): Rig compiler internals

### revamp/reports/split/out/4/docs/

- [INTERNALS.md](revamp/reports/split/out/4/docs/INTERNALS.md): Rig compiler internals

### revamp/reports/split/out/5/docs/

- [INTERNALS.md](revamp/reports/split/out/5/docs/INTERNALS.md): Rig compiler internals

### revamp/reports/split/out/6/docs/

- [INTERNALS.md](revamp/reports/split/out/6/docs/INTERNALS.md): Rig compiler internals

### revamp/reports/stdlib/

- [fnlen.py](revamp/reports/stdlib/fnlen.py)
- [rig-today.md](revamp/reports/stdlib/rig-today.md): Rig today: the de-facto standard library, and what blocks a real one
- [rust-std.md](revamp/reports/stdlib/rust-std.md): Rust's standard library as a model for Rig's
- [zig-std.md](revamp/reports/stdlib/zig-std.md): Backing Rig's standard library with Zig 0.16 std

### revamp/reports/stdlib/zig/

- [handedit.py](revamp/reports/stdlib/zig/handedit.py)
- [run.sh](revamp/reports/stdlib/zig/run.sh)

### revamp/reports/stdlib/zig/proto/

- [build.sh](revamp/reports/stdlib/zig/proto/build.sh)

### revamp/reports/stdlib/zig/req/

- [handedit.py](revamp/reports/stdlib/zig/req/handedit.py)

### revamp/reports/syntax-review/complete/

- [run.sh](revamp/reports/syntax-review/complete/run.sh)

### revamp/reports/syntax-review/symmetry/

- [probe.sh](revamp/reports/syntax-review/symmetry/probe.sh)

### revamp/reports/t/

- [probe.sh](revamp/reports/t/probe.sh)

### revamp/reports/tc/

- [checkall.sh](revamp/reports/tc/checkall.sh)
- [f01run.py](revamp/reports/tc/f01run.py)
- [stage.py](revamp/reports/tc/stage.py)
