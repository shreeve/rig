# Backlog

Engineering work that is decided and not started: the probe cases that
found each item, measurements, and the change that would fix it. The
direction is in [ROADMAP](../ROADMAP.md), where the work stands in
[HANDOFF](../../HANDOFF.md), and the areas that need care in
[weak-spots](weak-spots.md).

- `List([...])` of owning elements: `List([Named(name: String("a"))])`
  is rejected ("`List(...)` copies plain data"), though a literal is a
  value made where it stands, whose elements could be moved into the
  List rather than copied. The change: where `List(a)`'s argument is an
  array literal (or fill), move each element in, one allocation, and keep
  the copy rule for any other array or slice. Probe: the panel's y.
- `return x, x` of an `x: T` under `T: Copy` is refused as a use after
  move, in v0.7.10 and since; `return +x, x` is accepted. SPEC "Giving
  them" reads a bare name of a value that copies as a copy. The change:
  the results of a generic body's `return` copy a `T` whose bounds say
  `Copy`, and the line in `test/oracle/differences` goes. Probe: "method
  bounds program: ret twice".
- A generic body that waits for a write view of a `T` is asked for a
  `keeps` though nothing is stored: `fun go[T](x: !T, y: ?Int) -> !T` with
  `t = gen(!x, y)&`, `a = >t`, `return a` gives "`go` stores a view of `y`
  in `x`". The same call with no task, and the same body at `!Int`, are
  accepted. Too strict and safe; the same in 0.7.12. The change: what a
  wait gives in a generic body keeps its task's views as what a call gives
  does, and is no store in what the task writes. Probe: the program above.
- A `defer` that changes what a later name viewed is refused where that
  name's type has a `drop` body, though it is right: `defer b.t = none`,
  then `h = H(v: ?b)`, with an `H` that has a `drop` body. `h` is dropped
  before the deferred body runs, so nothing views `b` by then. The
  compiler says "cannot assign to `b.t` while a read view of `b` is still
  in use", and the same of `defer <b.t`; the reference checker accepts
  both. Without the `drop` body the compiler accepts it too, and with `h`
  declared before the `defer` both refuse, rightly. The same in 0.7.12.
  The change: a deferred body is judged after the drops of the names
  declared after it. Probe: the program above, `b: !B` a parameter, with
  a call that can fail after `h`.
- **Two kinds of disagreement of the compiler and the reference checker that
  stand in no list; test entries come next.** Both are the same in 0.7.12.
  1. One gap of the reference to close: it is too strict after a call that
     failed. A value that views a place, and whose object has a `drop` body,
     is given to the call and dropped inside it, before the handler starts.
     The compiler lets the handler change the place; the reference refuses
     it (C4), for it still counts the value's view there. The same holds
     for the right side of `??`, the `else` of `if … as`, a failed task, a
     method that takes its object, a closure that holds the value, and
     `time.within`. Of 37 shapes, both refuse 18; the compiler accepts 19,
     all clean with the sanitizer, and the reference refuses 16 of these.
     The other three are inside a function that is given only `?x`. With the
     `drop` body taken out, the two agree on every shape.
     Probe: `n = give(Gd(s: ?x), -1) catch |_|`, with `!x.append(...)` in
     the handler, `fun give(g: Gd, n: Int) -> Gd! from g` that returns an
     error for `n < 0`, and a `Gd` with a `s: ?String` and a `drop` body.
  2. `fun addv(xs: !List[Vw], s: ?String) -> !Vw keeps s`, with
     `!xs.push(Vw(s: s))` and `return !xs[0]`. The compiler refuses the
     function: "`addv` returns a view of `s`, but a call of it does not
     count as a view of `s`"; the reference accepts it. As a `sub` that
     only stores, both accept it.
- **Safe programs that the compiler refuses and the reference checker accepts.** Found with generated programs on 2026-12-25, tried
  again on 0.7.14's compiler. No list in test/oracle has them; each needs a `fail` test and a line in `test/oracle/differences`, or a mend.
  The three classes of a view given to a call that lasts to the end of its statement, and `w = !w`, are in
  [0.7.14's known limits](../releases/v0.7.14.md#known-limits). The others:
  1. `r = ?w[0..]`, `w = !zs`, `print(r[0])`, with `w = !xs` before: "cannot reassign `w` while a read view of it is still in use". `r`
     views what `w` viewed, not `w`.
  2. `print(<s)`, `defer print(?s)`, `s = text(6)`: "use of `s` after move". The deferred line runs after `s` has its new value. It is
     too strict only where no path leaves the scope between the two lines.
  3. `v = !xs`, `s = may(?v[0..], k) catch ?xs[0..]`: "cannot use `xs` while a write view of it is still in use". The side that failed has
     had its last use. With `?xs[0..]` in the call, both accept.
  4. `w = pick(?aa[0..], ?bb[0..])`, with `fun pick[A: Copy, B: Copy](aa: []A, bb: []B) -> A`, an `A` of `?List[Int]`, and a `B` of
     `?String`: `w` counts as a view of what `bb` views.
  5. `sub copyv(a: !Hold[[]Int], b: !Hold[[]Int]) keeps a`, with `b.v = a.v`: after `copyv(!a, !b)`, `print(a.v[0])` is refused while
     `b` is still to be used, since `b` keeps the write view of `a`, though it can hold none. The compiler follows Core sentence 7
     to the letter ("unless the call keeps it"), so the sentence or the reference is to change: the owner decides.
  6. `b = box(?b.get())`, with `fun get(?@) -> []Int` of an object that holds only a `[]Int`: "cannot reassign `b` while a read view of it
     is still in use". What `get` gives can't be a view of `b`, by its type. In two statements it is accepted.
  7. `fun ps(v: Vo[Int]) -> Vo[Int]` that returns `v`, with `obj Vo[T]` and a field `r: []T`: "a call of it does not count as a view of
     `v`: its type cannot hold what the result views".
  8. `for q in !l`, `q = made(?ys)`, over a `List[Kp]` whose elements hold slices: "cannot store a view of `ys` through `q`: `q` views
     `l`, which outlives it".
- **An element stored by index in a generic body asks for `Copy`**: `sub put[T](xs: !List[T], x: T)` with `xs[0] = <x` gives "`sub put[T]`
  copies a `T`: write `[T: Copy]`", though nothing is copied. `_ = swap(!xs[0], <x)` is accepted. The same in 0.7.13.
- **Three places where the reference checker is too strict** (2026-12-25). The compiler accepts all three. A mend lets the reference
  accept more, so it needs the owner's yes; for the third it also makes it refuse more.
  1. In a method, `@k.r[0]` is refused while a write view of `@j`, another field, is in use.
  2. `w = slot(!q)`, `q.n = 3`, `print(w[0])`, with `fun slot(k: !Kp) -> []Int` that gives `k.r`: `w` counts as a view of `q`.
  3. A name that held one write view and then another still counts as a view of the first: `w = !ys`, `w = !zs`,
     `t = same(?w[0..])&`, `print(>t, ys.len)`. The other side: with `v = !zs`, `v = !xs`, `t = same(?v[0..])&`,
     `print(>t, xs.len)` it does not count `v` as a view of `xs`, and accepts; the compiler refuses, and is right. A change of `xs`
     there it still refuses.
- **The reference checker refuses to drop a view that a parameter gives**: `<y` as a statement, for a parameter `y: []Int`: "a parameter's
  view is the caller's; it is not dropped here" (C5). The compiler accepts it, and nothing is freed. Core sentence 2: "a view it drops ends".
- **A seeded test can fail on a busy machine when it uses the network.** The virtual clock waits for bytes on their way, but not for a new
  connection or a close (src/sched.zig), so a user's test can fail through no fault of its own.
- **Small finds of 2026-12-25:** `<helper`, with `helper` a function of the module, is accepted as a statement and does nothing. A misspelled
  name in `errdefer <name` gets no "did you mean". `errdefer <u` costs `rig check` about 0.1% more instructions, and the size of its entry in
  `Pending` (src/resolve.zig) is not the main cause. The cases `name grid tparam self` and `name grid tparam Self` of
  test/rig/names-name-grid.rig.test differ only in a capital letter: written out as files on macOS, one replaces the other.
- An optional field whose default is an object held with a niche, `c:
  Own? = Own()` (or `.()`) for an object with a `String` field, fails in
  Zig: the default is a comptime `rig.pack(rig.Opt(Own), Own{})`, and
  `Niche.wrap` writes the value through a pointer cast of its bytes,
  which Zig refuses at comptime for a struct with no well-defined layout.
  It fails the same on 0.5.0. The change: give such a field no Zig
  default and have each constructor (and `T()`) set it, or make `wrap`
  comptime-safe (an `@inComptime()` path that builds the bytes without
  a cast). Probe: `obj Own` with `s: String = String()`, `obj Holder`
  with `c: Own? = Own()`, `Holder()`.

- A known over-strict rejection: what a call stores from a view reached
  through a read view passed in should carry that view's loans, not a loan
  on the holder (Core sentence 7). `hold(!@, c: ?Cursor)` storing
  `c.items` must say `keeps c`, and then keeps `c` itself read-only while the
  holder is used, though only `c.items`' loans need to last. Narrowing
  it needs a new reach fact (what a view parameter's own view target is,
  apart from what it reaches through the views it holds) and a call rule
  that stores the argument's held loans instead of its own view. Probes:
  the cases `corekeeps-p4 store through view` and `corekeeps-p4b keeps
  through view` of test/rig/probes-08.rig.test.
- Several results, after v1 (SPEC "Several results"):
  - small results in registers: pack results of up to two words of
    integers, `Bool`s, and pointers into a `u128`, which Zig's default
    calling convention returns in registers where it returns a tuple
    or an object through memory; it serves objects too, and lands only
    if it passes the speed rule;
  - write views ended per argument: while a result holds a write view,
    the write views of the arguments its origins leave out could end at the
    return, as they do when no result holds one;
  - `from` per result, so a write view and a read view may come from
    different parameters whose types could both hold either (two
    write views as results stay refused in 1.0);
  - a `catch` or `??` fallback that gives every result (`catch 0, 0`);
  - a `for` over an iterator whose `next` gives several
    results, decided with iterators as values;
  - `ResultBound` per result, so a proven bound on a result reaches the
    name that takes it (`src/proofs.zig`).
- Keeping a function out of line when its loop makes a call that stays a
  call (through an API table, a `rarely` function, a closure) and it
  would be inlined into a caller with loops of its own. On arm64 the
  merged function runs out of callee-saved FP registers: ray-dyn with
  `ray_color` `noinline` runs 6.2% fewer instructions and 2.2% fewer
  cycles on the Mac; on x86-64, which saves no XMM register across a
  call, it is level. Needs 20 quiet rounds on the Mac and a measure on
  Trig before it is a candidate
  ([records](../history/records/2026-10/ray-inline/README.md)). Trig's
  200 KB higher peak memory in #777 (0.06%), against 8 KB more code, is
  not yet measured.
- Every copy out of a view in a generic body takes the per-instance
  `copies` requirement, as `Cell.get` and a `??` through a view of an
  optional do: today a view read where its `T` is expected (`p` in
  `fun copy[T](p: ?T) -> T`, `v` of `if m.get(k) as v`) and
  `m.get(k) ?? d` are rejected outright, as `T` may not copy in every
  instance.
- A generic body's own holding of a `T` (`h = *<x`, `List[*T]`, a call
  passing `<x` to `*T`) at an instance whose `T` is held (`T = ~U`
  makes `*~U`): rejected per instance, with the generic per-instance
  requirements round (option (b)). [SPEC](../../SPEC.md#boxes-t) shows it as pending.
- Destination-passing for values over about 64 KiB: emit passes,
  returns, and copies none by value through a Zig temporary, and lowers
  a `defer` or inlined body that declares one to a single call. A
  frame's real size is then bounded by construction; today it is a
  measured bound, `sema.reach_factor` (4) times its reach, which
  `test/cli/frame_reach.sh` checks, and a form Zig copies that reach
  does not model could exceed it. Two did in #230's review, both fixed:
  a payload part a `match <e` arm drops, passed by value at each exit
  (the case `rev230-discard-exits` of test/rig/probes-16.rig.test); and the same at 12,000
  exits, whose 48 GB frame made Zig's aarch64 build fail with `fixup
  value out of range` (`test/cli/discard_build.sh`; a frame over 4 GiB
  draws Zig's warning, and one that large fails to build).
  With it, build debug programs for x86_64 with `-fllvm`, as aarch64's
  are.
- The reference checker (`bin/rig-oracle`) leaves one task rule to the
  compiler: a fallible task the normal path drops without waiting is
  rejected (SPEC §18, "Drop"), a rule that its error is not lost, which
  Core §2 does not make (a dropped task drops its error), so the
  checker accepts the two tests of it (`task fallible lost`, `sets
  lost`). And CORE §4 says `!h` makes a write view of a handle itself, but not how long
  an arm of `task.select` holds that view: the compiler and the checker
  read `!ch.on_recv()` as a read view of the place holding `ch`, held
  until the select returns, so two arms may name one channel. The
  owner decides whether the Core says so.
- The reference checker (`bin/rig-oracle`) takes memory quadratic in
  the exits of one `match` arm. For an arm `.one(:n)` of `match <e`
  with that many `return ... if ...` lines, its peak resident memory:

  | Exits | Peak memory |
  |---|---|
  | 50 | 6.7 MB |
  | 100 | 10 MB |
  | 200 | 24 MB |
  | 400 | 74 MB |
  | 12,000 | 52 GiB (measured on Linux) |

  At 12,000 exits it took down a 7 GB CI runner, so that program is a
  CLI test (`test/cli/discard_build.sh`), which the checker never sees,
  rather than a case of test/rig. Make it linear, then the program can
  become a case.
- Big integers: `std.bigint` is built. Trig's own arbitrary-precision
  integers (its jsnum uses them in 3 places) pass all 32,076 of its test
  cases; the std one must pass the same cases and be as fast before Trig
  swaps.
- **`from @field` through an alias of self**: `whole = ?@` then
  `whole.text` in a `from @text` body is reported as a view of all of
  `@`, since an alias of self carries no path. Over-strict; it waits for
  a program that writes it.
- **A field of a bounded iterator's type**: `Hold[I: Iter]{inner: I}` is
  refused by `[I: Iter]` under `from @field`'s rule 4, which judges a
  field of a type variable at the declaration; judging it per instance
  would admit it, when an iterator adapter needs one.
- **API objects, the conservative edges**, each over-strict, none
  unsound, each waiting for a program that needs it:
  - a `?String` view of a `String` with `add String: Shape` is no
    `?{Shape}` ("a view provides no API"), though the `String` itself
    erases;
  - a local task over an object, `area_of(s)&` of a `?{Shape}` or
    `make()&` giving a `^{Shape + Owned}`, is refused as if it could
    leave its scope;
  - `fun me(?@) -> ?{Shape} from @` cannot leave, since self erased is
    a copy by kind (H12);
  - `swap(!h.g, v)` of a `^{Shape}` is refused as a value that may hold
    a view, where a `^{Shape + Owned}` swaps.
- **`$plain` of a type a generic body makes, answered where it is an
  error now.** The body's one bit per parameter does not say what
  `$plain(Tag[T])` is where `Tag` holds its `T` in no field, so such an
  instance is rejected (SPEC "Generic bodies"). An exact version was
  written, with two bits per parameter, and stopped: its first form took
  an object whose field is an associated type of its parameter for plain
  data, and freed it twice. Not before real application or library code
  needs it, and only if programs accepted before stay accepted, answers
  established before stay unchanged, and the newly accepted programs have
  sound, independently verified answers. The tests "generic plain of an
  object that holds an associated type of its parameter" and "imported
  plain of …" are that double free, and stay.
- **An unanswered `$plain` could also name the line in the generic body
  that asks**, in a note, above all when that body is in another module;
  the error is at the call that makes the instance.
- **An explicit emitter context**: the emitter keeps per-function state
  in `Emitter.fun`, swapped out around a closure's body; passing it
  explicitly would make what each helper reads visible.
- **Tighter generated code**: Debug builds pay for round trips such as
  `rig.readView(&rig.elemPtr(xs, j).*)` and `rig.eql((&p).*, (&q).*)`, and a
  generic `for x in xs` copies each element it only views. Release
  builds optimize these away.
- **A statement under `if target.is_debug` leaves a trace in a release
  build** (Trig's NEEDS 77). `target.is_debug` is known at compile time,
  so `@check_node(n) if target.is_debug` should vanish before emit in a
  release build. Trig put that line in about 450 of its AST readers
  (trig#338): on contracts at one checker on pup, the release build ran
  0.26% more instructions and its binary was 1.56 MB larger, though Zig
  prunes the call's body. The likely cause is before Zig: the call still
  reaches `src/inlining.zig`, which counts it in its caller's size, and
  `@check_node`'s body is emitted. The fix drops a statement whose
  compile-time condition is false, and the false branch of such an
  `if`, before inlining's budget and emit see it, with no change to the
  language. The case: a function whose only statement is `f(x) if
  target.is_debug` emits no call and no `f` in a release build (a `code`
  case), and Trig's 450 readers retire level instructions.
- **Nexus's `Span.text`** in place of slicing the source by position.
- **Runtime tests outside the runtime**: `src/runtime.zig` carries its
  unit tests into every emitted package; they could move to their own
  file.
- **A float's `math.pow` as accurate as libm's**: Zig's
  `std.math.pow` gives C's answers for zeros, infinities, and NaN, but
  its values can differ from libm's in the last digits: `pow(1.0000001,
  1e9)` is 2.688103843211962e43 where libm gives 2.6881038582144647e43
  (5.6e-9 relative), and `pow(0.999, 12345.6)` is about 500 ULP off.
- **A widening vector conversion and a vector store**
  (`Simd[U8, 16]` to `Simd[U64, 16]`, stored into a typed slice) would
  let a loop such as std.terminal's `widen` be vector code whatever the
  optimizer does. Nothing needs it while `widen` is written in Zig
  (ROADMAP, "Zig 0.18").
- `text.ByteSet`, a byte set built once when the program runs and
  searched with `set.find(s, at)`: the run-time sibling of
  `text.find_any[set]`. Built when a port needs a set known only at run
  time; none does yet.
- The rest of a String's appends by value. `add`'s text and values
  (`appendFixed`, `addValueOf`) still pass the String's address out of
  line, so a loop of `!s.add(..)` keeps its fields in memory as pushes
  did before growth by value (a mixed `add` and `push` loop measured
  the same on main and with it). `Table`'s committed growth and the
  Map's entry growth (`resizeEntries`) have the same shape. Each needs
  the print size guard, bench/hash, and std.json.
- Lengths known to LLVM can cost a register. With growth by value, a
  List a function fills to a constant length has that length as a
  constant, and in bench/hash's HashMap `text_miss` LLVM builds the
  loop bound (100,000) with two instructions on every lookup rather
  than holding it, 2 to 3% slower on the Mac (8.61 against 8.80-8.90
  cycles a lookup); the Map's code is the same. No change to the
  runtime holds the bound without taking a List's address again.
- fasta's plain port folds its probability tables only by chance: on
  main a `--release` build computes the cumulative sums at compile time
  and compares against constants, but with growth by value it loads
  them each draw (9% more cycles on the Mac), and with the two tables
  declared after the first section's `repeat` neither main nor the
  branch folds them (6.89 and 6.86G instructions). Keeping the tables
  in registers without the fold would need them proven uncaptured
  across the String's calls; Zig's fast mode is unaffected.
- Active workers tracked, rather than every worker scanned, as Linux
  7.4's workqueue flush does. `src/sched.zig` walks all workers in
  `earliestDue`, `claimWaiting` and `takeWaiting`, `busyDescriptors`
  and `serviceAll`, stealing, and the check for any work; a bitmask of
  the active ones, or one shared earliest deadline, would replace the
  walks. It matters only at 64 or more cores. Measure first, on such a
  machine: the share of a scheduler-bound bench's time those scans
  take. Source: Rig (fork)'s errors-track handoff.
- An unwrap of an optional that traps when it is `none`. The built-in Map's
  `Map.ensure` reaches its value, which is never `none` there, with a
  `loop` whose only exit is a `return`; the unwrap would replace it.
- `Map.ensure`, `Map.put_if_absent`, and `Set.add` taking a `?K` and cloning
  the key only when it is stored (owner approved), since `+k` of a
  `?K: Clone` clones in a generic body; the three take an owned `K` today.
- A clone in a generic body of a value that holds a type parameter
  behind a List or a box (`+xs` of a `?List[T]`, `+b` of a `^T`) is
  still "a type parameter has no deep clone in a generic body": its
  requirement would walk the parameters a value reaches
  (`reachedTypeVars`), not those it holds by value.
- Compiler memory on two generated shapes, the same on main, found by
  #270's review.
  - One straight-line function of 10,000 bindings takes 2.6 GB, and one
    of 20,000 takes 10 GB. Proofs take most of the time, and likely the
    memory.
  - A chain of generic functions, each calling the next at
    `(fun(T) -> Int)?` of its `T` (which adds no instance depth), grows
    about cubically: 300 links take 1 GB, 1000 take 19 GB.
- A view of an error with fields as a view of a set that holds it: `?a`
  of `a: A` where a `?L` or `?error` goes is a type mismatch, and the
  value is bound as the union first. Both read the same
  `rig.ErrorValue`, but the ownership checker's reach (`sema.viewReach`)
  would have to see a `?L` reach an `A`, or a view of a temporary `A`
  outlives it.
- A write view of a handle parameter is accepted as `!c` but rejected
  as a capture. In `sub poke(c: *Cell[Int])`, `!c.set(2)` makes a view of the
  Cell `c` holds, while `f = |!c| !c.set(3)` is "cannot make a write view of
  parameter `c`". So is `!o.h` for `o` an owned parameter. Decide whether
  a capture and a field make a view of what the handle holds, like `!c`.
- **A Map's value in its key's tail padding.** An ordered `Map`'s entry
  is `{key, value}` in Zig's layout, so a value that would fit the
  key's tail padding still pads the entry. Read from Trig's layouts it
  saves about 0.3 MiB on ts-pattern alone, and 4 MiB (1.7% of peak RSS)
  if Trig also narrows the instantiation owner to a U32. The entry must
  lay out the key's fields and the value side by side and hand keys out
  by value or field by field, since an assignment of a whole key may
  copy its padding. It waits for a round on the entry's layout
  ([records](../history/records/2026-10/perf-stage/tail-padding.md)).
- **A small optional result through memory stalls x86-64.** std.text's
  out-of-line search returned `?usize`; Zig wrote its two fields apart
  and the caller read them whole, so every match on x86-64 stalled on a
  failed store forward (a 3-byte needle in 16 bytes 54% slower than
  `std.mem.find`), while aarch64 did not show it. Returning a plain
  index with `maxInt` for none fixed it (#869). Rig's emitted `?T`
  results of functions LLVM keeps out of line may meet the same stall:
  count them in Trig's x86 profile (blocked loads by store forwarding)
  before deciding anything.
- **A large optional result of a direct call goes out by value.** An
  API object's table entry whose result is an optional wider than three
  words writes it through the caller's place (INTERNALS, "APIs and API
  objects"); a direct call, `Sphere.hit` or a witness's method, still
  returns it, and a miss that is not inlined writes the whole undefined
  payload. Doing the same there changes the Zig signature of every such
  function, which each use of it as a value follows: a witness's
  member, `rig.selfArg`, a table entry, a closure, a task, and a call
  Zig evaluates at compile time. ray.rig gains nothing (its `hit` is
  inlined, and `Material.scatter`'s `Scatter?` is too); it waits for a
  program whose large optional result crosses a call LLVM keeps, with
  the entry's numbers as the guide: 9% to 25% fewer cycles from 25
  bytes with a niche, a fast build.
- **A closure that stores nothing, at a value type that can hold a
  view** (deferred by the owner). `!m.update(|k, v| v = none)` on a
  `Map[String, (?String)?]` is refused with its instance (SPEC "Generic
  bodies"): the rule reads the function value's type, not the closure.
  A refinement would check a closure literal's body, or a declared
  function's, at each call, and discharge the requirement where it
  stores and gives no view of a parameter; it would accept that call,
  `retain(|k| k.len == 5)` on a `Map[?String, ?String]`, and
  `update(|k, v| v = "lit")`.
- **Seeded runs never use the "run next" slots.** With `RIG_SEED`,
  `sched.wakeIn` appends every woken fiber to the one ready list, so
  `seeds: 20` covers none of the slots' paths: the circle's displacement
  of the oldest, the streak limit, `handoff` from a slot, and a thief's
  take of the oldest. Only `test/cli/run_next_lost.sh` and
  `run_next_fair.sh`, real runs on several workers, catch a lost or
  starved fiber there, and not the same way twice. Model the slots in a
  seeded run: each simulated worker keeps its own circle and ring, the
  seed picks which worker runs and when one steals, so a fiber lost or
  left waiting fails under the same seed every time. Source: Rig,
  reviewing #1001.
- **Recursion never yields in a seeded run.** A recursive call yields
  only when `sched.waiting` is set (`rt.tickCall`), and a seeded run,
  whose ready fibers sit in one list, never sets it, so a recursion that
  looks for a Cell another task sets runs on alone, in `rig test` too
  (SPEC §18 says seeded runs yield in loops). Counting calls as a loop
  counts turns (`rt.turn`) would change the interleavings of every
  seeded test that recurses far enough.
- **A unit test needs more than 8 MB of main-thread stack.** Run
  directly, outside `zig build`, the debug unit-test binary overflows
  the default 8 MB stack at `src/sema.zig`'s "check: a long chain of
  types each holding the next by value" and dies with a segfault; with
  `ulimit -s 65536` it passes. A test that needs more than the default
  stack fails wherever the binary runs without a raised limit. Source:
  Rig, running #1092's tests on x86-64 Linux.
- **A result that views a `for` element cannot outlive the turn.**
  `for b in balls` (or `for b in ?balls`) over a `List[Ball]` whose
  `Ball` copies, then `best = ?b.hit()` with `fun hit(?@) -> Hit from @`,
  is rejected: "`b` is dropped here, at the end of its scope, while a
  read view of it is still in use". The first error's hint, `?b.hit()`,
  gives the second. Indexing, `best = ?balls[i].hit()`, runs, and so does a
  loop over `List[^Ball]`; Rust accepts the loop over `&self.list`. The
  rejection is sound for the Zig emitted, since a copyable element is
  bound by copy (`for (balls.items()) |b|`). Accepting it takes two
  changes: the loop binds a view of the element (`|*b|`) where a view
  of `b` leaves the turn, decided once in storage, and the ownership
  checker gives that view the loan on `balls`, as CORE's "`for x in ?v`
  reads each element in place" says. Found porting Rust (2026-10-29;
  probe in the Rust-ports notes, `r1-view-from-loop-element.rig`).
- **A write call's result as an assignment target keeps the long
  form.** `(!a).at_mut(i).n = 1` is accepted and `!a.at_mut(i).n = 1`
  does not parse ("unexpected `=`"): a statement that starts with `!`
  is an expression, not a place. The paren rule writes every other
  used write call short; decide whether an assignment's target should
  take the short form too. Trig has 60 such sites (2026-10-29).
- **Literal arithmetic given a read view is refused.** `f(4 + 1)`,
  where `f` takes a `?Int`, says "type mismatch: expected `?Int`, got
  `Int`", while `f(4)` and `f(x + 1)` are views of made values. Literal
  arithmetic checked against a view should be checked against the
  value it views. Found with the errors-only fixes (2026-10-29).
- **A `?^T` field cannot be filled from a parameter.** A
  parameter `?^T` is rejected (SPEC "Box"), but a field or a result of
  type `?^T` stays, and a `?T` parameter is no `?^T`. Decide whether a
  read view of a box is rejected wherever it is written, or a `?T`
  given a box may be held as one.
- **An object's own optional in its fields is rejected, not built.**
  `kids: List[Node?]`, `prev: ?Node?`, and `^(Node?)` in `obj Node`
  (or in a payload of `enum Node`) are
  refused (sema `checkOptionalLoops`), since `rig.Opt(Node)` asks Zig
  for `Node`'s layout while `Node` is laid out. A layout chosen lazily,
  inside a struct whose fields Zig resolves later, would let them
  compile; measure what it costs every object's optional first. Found
  with the port bugs (2026-10-29).
- **A write view of an array is no read slice.** A `![4]U8` passed
  bare where a `[]U8` goes is rejected ("type mismatch: expected `[]U8`,
  got `![4]U8`"), though a `![]U8` reads as the `[]U8` it views and a
  `?[4]U8` views its elements there. It is sound, only stricter: decide
  whether a write view of an array gives read views of its elements, as `?a`
  does, and otherwise name the form to write in the message (`?k` or
  `?k[..]`). Found with queue row 29 (2026-10-31).
- **A payload test on an error's member is rejected, not built.**
  `.bad(l?)` or `.bad(none)` on an error whose `bad` holds an optional
  field, in a `match` or after `matches`, on a set, a union of sets, or
  `error`, is rejected with a message that says to bind the field and
  test it (SPEC "Testing a pattern"; `types-matches`, "an error's
  optional field takes no test"). Lowering it would let such tests
  cover a member as they cover an enum's variant; it waits for a program
  that wants it. Found reviewing #923 (2026-11-04).
- **`format`'s fact is kept per call, not per instance of a generic
  body.** A call of std.datetime's `format` whose string passes its check
  is recorded once on its node (`Facts.const_makers`), which types it
  `String` and has emit unwrap it as a maker of constants. A generic body
  cannot call `format` today: its check refuses a `Static` argument for
  any `?String` parameter. If that is lifted, `show[T](x: T) =
  x.format("%H")` instantiated with a `Time` (checked, recorded) and with
  a type whose own `format -> String!` fails would unwrap that failure as
  `rig.makerPanic`. Whoever opens generic bodies to such arguments makes
  the fact per instance, or refuses the maker rule in generic bodies.
  Found reviewing datetime phase 6 (2026-11-22).

Found while writing the Learn Rig journeys. Check each before fixing.

- **The shorthand `c.area()` does not see through a box,** though the
  type's own methods do (`b.area()` on a `^Square`); `b.describe()`, a
  default, says "no method `describe` on type `Square`". Decide whether
  a box takes the shorthand, and name the API in the message either way.

Parked from the assessment fixes (#1433, #1435; owner, 2026-12-08).

- **A module with a type error gets no ownership check.** `check` in
  src/modules.zig skips the ownership pass for a module with any error
  that is not a lint, so a use after a move beside a type error goes
  unreported until the type error is fixed (the assessment's
  m1_multi.rig). Checking it soundly needs the pass per function, with
  the functions that reach an `invalid` type left out, and changes the
  counts the tests expect. Design work first; sound today, only quieter.
- **Out of memory under a runtime lock.** An isolate that stops an
  out-of-memory panic raised under std.shared's shard spin lock or the
  leak checker's lock leaves that lock held. User code no longer runs
  under either lock (#1435); out of memory is fatal in practice, so this
  waits for a program that recovers from it.
- **`OrderedMap.retain` after a panic in `f`.** A panic in `f` leaves
  the map's index naming dropped entries until `reindex`. The map is
  `f`'s own and abandoned (SPEC "Isolating a panic"), never dropped
  and out of reach of the program, so it is sound; harden it in a later cleanup so the index
  is right at every point.

- **Claims with no example.** A claim that the SPEC makes only in prose is
  never tested: the paragraph that gave `max`, `min`, and `clamp` as
  methods stayed after the methods went. List the SPEC's
  paragraphs that promise a form of call and have no example, and give
  each one.

Ideas from the huge-pages round (2026-11-30..12-02) that did not land as
built; their code is kept as archive tags (records/archive-tags.md).

- **A reserved Table's grow could fault in a step ahead.** Each grow of a
  reserved table asks the kernel to fault in only what it needs, one
  `MADV_POPULATE_WRITE` per grow. Faulting in a step past the new last
  slot (an eighth of the table, 64 KiB to 1 MiB) cut those calls by
  63-70% on Trig's mikro-orm c2 and c8 and by 24% on Compiler c8, with
  the same faults and huge pages on mikro-orm, but cost 9% more RSS on
  the small Compiler project (`archive/spike-main-6`; counts on burst,
  never timed). It needs a smaller step or a cap per Table to be a clean
  win, and a timing race to show the calls matter.
- **Code placement moves the tasks fanout row.** Any change to the
  runtime's size can move fanout's hot loop across a 4 KiB page, which
  reads up to 4.5% slower on pup's E-cores (#1408, #1421, #1422).
  Starting the program's section on a 16 KiB boundary on ELF, as on the
  Mac, makes the row stable but about 2% above main's best placement
  (`archive/fanout-fix`, `archive/fanout-fix-16k`). Zig has no
  loop-alignment control; a real fix places hot loops on purpose.

Decided by the owner and not yet started, moved here from the agents'
notes on 2026-12-16:

- **Drops at a panic's boundary** (owner, 2026-11-09, the panic-memory
  panel's defaults). Today a panic stopped by `task.isolate` abandons
  what the frames own (SPEC "Isolating a panic"), 165 KB a panic as
  measured, and a handler's open files leak; the goal is cleanup like
  BEAM's. Its own round: run real drops at the boundary, accepting 1-4%
  in code a boundary reaches, with the hash rows' case reduced before it
  lands; SPEC §18's text and one CORE paragraph change when it is built,
  through the CORE process. A panic budget, `task.panics()`, and a
  default restart limit wait on it.
- **Inlining, a narrower rule.** Trig keeps the 366 functions the
  inlining-measure change made inline (owner, 2026-11-28): they cost
  about 130 s of a 900 s Mac release build and buy about 1% on
  ts-pattern. A short design round on a narrower rule follows (one
  idea: leave out the 113 that hold a value with a drop), measured on
  pup and the Mac.
- **Overflow checks removed by proof.** Rig keeps its overflow and
  conversion checks in release builds (owner, 2026-11-24; Rust's
  wrapping was measured at 0.4-1.0% on Trig and three proofs rely on
  the trap). The proof pass may remove the checks it proves cannot fire;
  a census put them at 0.35-0.55% of cycles.
- **Bounds checks, no language change** (owner, 2026-11-28, "Route A"):
  more proof rules in the compiler, each measured by what it removes on
  Trig first; refined parameters and invariants on fields stay parked.
- **Features kept and frozen** (owner, 2026-10-28): a census found weak
  handles, API objects' holding forms, `*Frozen`, `once ?fun`, and boxes
  little used, and a panel of three still cut nothing, since each is the
  only safe way to do something (`~T` breaks a `*T` cycle, `^T` owns a
  recursive type that changes in place, `*Frozen` shares across tasks).
  `*{A}`, `~{A}`, `once ?fun`, and user `api`/`add` get no new forms
  until a program needs one; do not propose cutting them again without
  new evidence
  ([feature-cut/](../history/records/2026-10/feature-cut/)).
