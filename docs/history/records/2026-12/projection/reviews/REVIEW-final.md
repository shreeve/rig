# Final review: rule074 (70b3ff74a..61000565b) and dropviews (7a85dec2b, 950dfa83f)

Independent review, 2026-12-15. Build: worktree rev074 at origin/rule074 61000565b, `zig build` plus `zig build oracle`
(through Ripsaw). "on" means the default; "off" means `RIG_PROJECTION=0`. v0.7.3 is ~/Data/Code/worktrees/rig/proj-main.
Probes are in `probes-final/`. `ev.sh NAME...` checks a probe on and off, then runs each accepted one with RIG_SANITIZE=1
and with --release. `rig-oracle-old` is the oracle built with 1f0fe9331 reverted locally; `-new` is 61000565b.

## Verdict: CLEAR

I found no unsoundness in the compiler. Every program the rule newly accepts ran clean under sanitize and --release,
with the expected output. Every "owner changes or dies while the view lives" probe was rejected. The cascade
suppression and the plainless cuts cannot make a rejected program accepted. Dropviews kept the Zig byte-identical and
cannot change what a program means. Two Medium findings follow (one about the oracle, one about the tool) and three
Low ones. None blocks the release.

## Medium

### M1: the oracle accepts a generic body that returns a `match` binding viewing a local. This predates 1f0fe9331.

```rig
enum Opt[T]
  some(v: T)
  nothing
obj W[T]
  o: Opt[T]
fun pick[T](a: ?W[T], d: ?T, mk: W[T]) -> ?T from a, d
  l = <mk
  lv = ?l
  match lv.o                 # also: match (?a if c else ?l).o, match ?(a if c else ?l).o,
    .some(v) => return v     #       match getw(?l).o, match ?getw(?l).o
    .nothing => return d
```

Prod rejects this ("cannot return a view of `l`"). The oracle (old and new alike) says `STRICTER ... prod=reject
ref=accept`. Probes: g05, g09, g10, g13, r01, r02. The non-generic versions are rejected by the oracle with C5 (g08,
r03), and so is `k = v` followed by `return k` (r04). The cause is the in-place header read in generic bodies
(`in_place` and then `readPlainThrough`): a `return v` straight from the arm carries no loan on `l`.

1f0fe9331 itself is narrow. Each leaf must be typed `read_view`. A leaf that views a temporary (`?mkw(a)`, g02/g03) is
still rejected with C5. The old oracle accepted g02, so the change made the oracle stricter there, not looser. It did
not widen anything in my probes. But this gap is exactly where the default rule now sends bare code (`match lv.o` is
`?lv.o`). If a future prod change accepted this escape, the oracle would not catch it. Fix: when an arm returns a
binding read in place, carry the view's loans into the return. Then add g13 and g05 to the oracle's own verdict tests
(`# oracle: pick reject`).

### M2: once dropviews has run on std, `RIG_PROJECTION=0` stops working for every program

This release keeps `RIG_PROJECTION=0` to compare and to bisect. Dropviews checks only with the rule on. HANDOFF item 8
plans to run it on std. The prelude alone has 14 redundant marks (Map/Set `?@t.get(k)` and others). To reproduce, copy
std, drop the one mark at prelude.rig:65 as the tool would, then run with `RIG_STD=copy` and `RIG_PROJECTION=0` on any
Map program (`m1.rig`, `m.get(1) ?? "none"`):

```
stdcopy/prelude.rig:65:5: error: `@t.get(k)` keeps a view of `@t` in the value it returns; write `?@t.get(k)`
```

With the rule on, it prints `a` as before. Fix: while the switch exists, leave std alone (`--exclude std`, or refuse a
tree that holds prelude.rig), or also require that each edited root still checks with `RIG_PROJECTION=0`.
Examples, bench and docs break under `=0` the same way, which matters less.

## Low

### L1: the cascade hides real errors in other functions, and `--fixes=json` then reports `"errors": []`

c04_order.rig: `fun cp[T](b: ?Box[T]) -> T  b.value`, plus a separate `helper` that uses `s` after moving it. Off,
both errors are shown. On, only the bound error is shown. The module becomes `fixed` (its only error is a resolved
exact fix), so the ownership pass never runs on it, and `helper`'s use-after-move appears only after `[T: Copy]` is
written. c01 shows the same thing inside one body. This is not unsound: `fixed` still means `hasErrors`, `rig run`
exits 1, and nothing is emitted. I could not make the cascade drop the bound error itself: it is reported with no
trail open, it always has error severity, and its index is remapped. Consider dropping only the errors that name a
`T`, or say in the note that other errors may follow.

### L2: views.py `read_known` cuts every line at `  # `, header comments included

known.txt line 10 ends in "A line may end in `  # REASON`". After any `--update` or `--apply`, that line becomes
"...may end in `" (read_known and write_known round trip: diff shown in this review's session). Fix: split off the
reason only on finding lines (after the `#` test).

On whether a regression could hide under a tag: tags are comments only. Matching uses `(class, id)`, a new finding is
always added untagged by `--update`, and safety classes are REFUSED. I checked 11 evenly spaced `# projection` rows
with `views.py --show` against off. All 11 are projection-caused: 10 fail with the MARK message and 1
(`ip:call:fld:val`) with v0.7.3's String/Static join type error. One residual risk: oracle findings are not REFUSED, so
`--apply --reason projection` could list one under a benign tag. There are none today. Consider adding `oracle` to
REFUSED, or rejecting `--reason` for non-class-2/4/9 lines.

### L3: dropviews edits tests that live outside `test/`

`std/crypto/aead_test.rig`, `std/datetime/zone_test.rig`, and `test "..."` blocks in std modules (terminal.rig) are
tests, but they are not under a `test` folder. HANDOFF says "not tests". Today they hold no redundant marks
(aead_test's `?key` are owners), so nothing changes. Skip `*_test.rig` and `test` blocks, or document the exception.

## Held

- **Default flip.** `RIG_PROJECTION` unset means on and `=0` means off; other values mean on, which matches `Env.flag`.
  Unit tests: `stmt_root` is set only in `checkProjecting`, so with no parser `place` never reaches `project`'s
  `parser.?`.
- **Rule J with no slot (`viewTempIn`).** `?(a if c else b)` and `?(... ).name` work with view, slice, `pass(?mk())`
  and `?mk()` leaves. Changing an owner, dropping a scope, or a temporary in a leaf is rejected (j01–j05, v01–v03).
  v05 is accepted and prints `two 3` (sanitize and --release).
- **Generic joins and call views in headers** (g01, g04 accepted and running; h01–h04 changes rejected; g02, g03 temps
  rejected).
- **Plainless cuts.** Reordering `place` is pure (`copiesAlways` and `throughTyped` record nothing). The nominal fast
  path reads a field's TypeId from the shared program store (`importType` is the identity plus `noteUsed`). Three
  modules, where main never imports the field's module, ran clean (m3/main.rig, main2.rig). `sigilBase` and write-view
  objects stay as written (k01, k02). Handles through views behave as before (k03–k05).
- **New rejections.** `Wrap[Int].get` and `get[T]` copying `b.value` are rejected by v0.7.3 as well (n01, n02), so the
  test edit at types-generic:104 is not a new rejection.
- **Dropviews.** Rig emits every function, including unused ones (`lib.unused`) and a generic as one Zig generic, so
  byte-identical Zig per module covers every instance and caller. On dv1 (21 marks: values, returns, args, ctor
  fields, push, `defer`, tasks, `??`, a join, an index, a chain source, `if ... as`, closures) all 21 were removed
  with Zig identical and the same output. `test/` is skipped, both directory walks and explicit paths. A failed check
  or a Zig difference reverts the whole file (by halving). The column-shift equivalence touches only Rig place text,
  and Rig has no source-location value a program can print. Nits: `Runner.n += 1` races across threads, which can
  only crash (`makedirs` raises) and never writes. A CRLF .md comes back as LF.
