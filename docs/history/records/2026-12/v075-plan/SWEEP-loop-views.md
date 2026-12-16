# Sweep: generic loop views (`for x in xs` / `return ?x`), 2026-12-15

Binaries: main 236252c0a (`lead073/bin/rig`) and `origin/rule074` 3ef47bb5a
(`sweep074`, built here). Both give the same verdicts on every probe.
Probes: `sweep-loop-views-probes/` beside this file.

## Verdict: (b) sound for every T

Generic acceptance does not hide a view of a loop-local copy. When the
compiler accepts `return ?x` in a generic read loop, it binds `x` to the
element's slot in the source. Emit and the ownership checker read that
choice from one lowered fact, so they can't disagree. The concrete-`Int`
rejection is a false rejection: it is safe to accept, and the same
mechanism would make it so. It does match the SPEC table as written
("plain data | is a copy"), so fixing it is a rule change, not a bug fix.

## 1. Why generic gives a view and `Int` a copy

- Typecheck treats both the same way. `sema.decideBindingAccess`
  (`.loop`, `.read`) does this: `copies(elem) == .no` gives `.read`,
  otherwise the binding is a copy. Both `T: Copy` and `Int` give
  `copies == .yes`, so `x` is a copy binding in both cases (lir:
  `%1 x binding drop=value`).
- They split in `lower.bindsInPlace` (src/lower.zig ~3908). A read
  `for` binds in place if all of these hold:
  - the bound type is no view;
  - `sema.moves(bound) == .depends`, which only a type parameter gives.
    `Int` is `.no`;
  - the header did not make the source (`headerOf == .taken`, or no
    storage and no view type);
  - the body writes `?x` / `?x.f` (`writesViewOf`), or `x` is
    `kept_bare`.
- The result is stored once in `lir.Step.each.in_place`, and two
  passes read it:
  - emit (`emitFor`, `by_ptr`) produces `for (src) |*x|`;
  - ownership (`bindLoopElems`) sets `in_slot`, so `viewOn` gives `?x`
    the source's loans instead of a loan on `x`.
- `Int` fails the `moves == .depends` test. It gets `|x|` by value, and
  `?x` loans the local `x`, which is rejected.

## 2. Matrix (accepted; correct output in debug and `--release` with RIG_SANITIZE=1, on both binaries)

Each function is `called` (emitted `noinline`) and recurses 3 deep before
it loops. It returns slot 1. A recursive `clobber` with a 64-word frame
runs before the results are read.

Element types:
- Int, Small, Large (8 Int), [4]Int;
- `VO {s: ?String, n}`, a copyable obj that holds a read view;
- Int?, Large?;
- Simd[Bool, 32], a wide mask;
- `?{Shape}`, an API view;
- `?String`.

Sources:
- `?[3]T`;
- `?List[T]`;
- `?xs[..]` of a `?[3]T`;
- a `[]T` parameter;
- `?xs[1]` directly.

Every combination prints the slot-1 value. The emitted Zig (t_Large.zig)
shows what memory backs the returned view in each case:
- `for (xs) |*x|` over `*const [3]T`;
- `for (xs.*.items()) |*x|`;
- `for (rig.slice(xs,0,null)) |*x|`;
- `for (xs) |*x|` over `[]const T`;
- `return rig.readView(x)` in each loop.

Each `x` is a pointer into the caller's array or List buffer. Read views
of arrays and Lists are always pointers (`copiedByReadView`). Where
`ReadView(T)` copies (scalars, masks, views), `readView` dereferences,
so the result is a value and points at nothing.

More cases that are accepted and run correctly:
- a Map's `values()`, with `?v` and with bare `v` (`(?T)?`);
- a branching source `(a if c else b)`;
- `?h.arr` of `h: ?H[T]`;
- nested loops;
- a closure in the body;
- a source returned by a call (`pick(a, b, c) -> ?[3]T`);
- reassigning the view local mid-loop (`x` stays on the first array);
- `for i, x`;
- through a function value `fun(?[3]L) -> ?L`;
- `!out.push(?x)` with `keeps xs`, read after the return.

## 3. Cases correctly rejected

- `x = xs[0]; return ?x` at T and at Int.
- A source the header makes, `for x in ?mk3(v)`: not in place, so it is
  a copy.
- A by-value `[3]T` parameter.
- A local array or a local List.
- A `*List[T]` parameter.
- A `!it` iterator yielding `T`: write mode is never in place.
- Writing to the source mid-loop or while a kept `?x` lives. This is
  rejected for Int too, so a bind-time copy and a read at use can't be
  told apart.
- `x = y` in the loop.
- Bare `return x` / `k = x` / `push(x)`. These are rejected or need
  `?x`. There is no bare keep for `T: Copy`, because `kept_bare` needs
  `copies == .depends`.

At concrete types, `return ?x` is:
- rejected for Int, Large, [4]Int, VO, Large? and the mask;
- accepted for `?String`, `?{Shape}` and String: the first two copy a
  view, which is sound; String is non-Copy, so it is already viewed.

## 4. Teaching

"x names the element; bare use copies plain data; `?x` views the element"
matches the observable semantics for every element type. Loans freeze the
source for the whole loop, so a copy taken at binding and a read at use
always agree.

It matches the emitted code literally in three cases:
- non-Copy elements;
- generic bodies that write `?x`;
- element types that are views.

For a concrete Copy element, emit captures by value, so `?x` views a
loop-local copy. That is the only reason the escape is rejected.

## 5. Recommendation (owner decisions)

1. Make concrete and generic agree by removing the `moves == .depends`
   test from `bindsInPlace` for a read loop that writes `?x`, so concrete
   Copy elements also bind in place. Then concrete `Int` accepts what the
   generic accepts, using the same emit and `in_slot` path. Default: yes,
   with a SPEC table row change ("plain data: a copy for use; `?x` views
   the slot") and a matching oracle change. The oracle's `genericLoopCopy`
   walked-source rule already does this for `?List[T]`.
2. Until then, the oracle's rejection of the generic `?[3]T` case is
   stricter than the compiler but on the safe side. It is not a soundness
   bug. Default: log it as a known difference and don't block 0.7.4.
