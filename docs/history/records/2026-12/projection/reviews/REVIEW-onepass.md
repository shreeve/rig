# Review: the one-pass read-view projection (origin/projection d392220d9, RIG_PROJECTION=1)

Independent soundness review, 2026-12-15. Baseline v0.7.3 = ~/Data/Code/worktrees/rig/proj-main (7a571aa52).
Probes: `probes/onepass/` (`b*.txt` sources, `gen.py` writes NAME.rig bare and NAME.q.rig twin from `{?}` marks,
`ev.sh NAME` checks main bare / flag bare (with RIG_PROJECTION_VERIFY=1) / twin flag on / twin flag off / twin main,
diffs `rig emit` debug and --release bare-on vs twin-on and vs twin-off, runs accepted ones RIG_SANITIZE=1 and
--release, compares output to the twin and, where v0.7.3 accepts the bare program, to v0.7.3's run and --release Zig;
`runall.sh LIST` = one mete task per probe). Results: `probes/onepass/res/NAME.txt`.

## Verdict

**No unsoundness found.** 189 probes. 84 programs the flag accepts all ran clean (sanitize and --release). Every twin
pair printed the same (40 of 40) and emitted the same Zig in --release (72 compares). Debug Zig was the same too,
except where the twin is a different spelling. Every "owner changes while the view lives" probe was rejected with
the twin's loan error. No VERIFY report.

**Three new rejections of v0.7.3-accepted code (High)** and one spec deviation (Medium).

## Findings

### H1 (High): a read through a view in a `$plain(T)` branch becomes a view, so code v0.7.3 accepts no longer checks

```rig
obj Box[T]
  value: T

fun cp[T](b: ?Box[T], d: T) -> T
  if $plain(T)
    return b.value          # v0.7.3: copies, prints 7. Flag: "`fun cp[T]` copies a `T`: write `[T: Copy]`"
  d

sub main()
  i = Box(value: 7)
  print(cp(?i, 3))
```

Also rejected: `x: T = b.value`, `k = b.value` then `return k`, and `a = xs[0]` then `!ys.push(a)` with
`xs: ?List[T]` (gp1, gp2, gp4, gp5). Where the program still checks, the debug Zig changes from a copy to
`rig.readView` (g07). Cause: `copiesAlways`/`plainless` read `sema.copies(T) == .depends` and the bounds only. They
ignore the `$plain(T)` narrowing that v0.7.3 already applies there (`sema.narrowedAt`, the plain regions;
generics.zig:1056). Fix: treat a type parameter narrowed at the place's position as Copy.

### H2 (High): a header whose subject is reached through a view held in a made value

```rig
obj In
  name: String
obj R
  o: In?
obj W
  r: ?R
fun wrap(r: ?R) -> W
  W(r: r)
sub show(r: ?R)
  if wrap(r).r.o as v        # v0.7.3 accepts, prints "a". Flag: "this header binds a copy of its subject,
    print(v.name)            # since a temporary it makes ends with the header: bind `wrap(r)` to a name first"
sub main()
  a = R(o: In(name: String("a")))
  show(?a)
```

`match W(r: r).r.tk` behaves the same (h03, s11, s12). The rule makes the place `?wrap(r).r.o`, and v0.7.3 already
rejects that `?` form with the same message (h02q). So this is a false rejection of the twin (C3/madeBase), and the
projection now reaches bare code with it. Fix: either fix the twin (a view through `wrap(r).r` does not view the
temporary), or leave a header subject as written when the twin would be rejected.

### H3 (High): a `Cell[List[T]]`'s `get` through a read view, with an error naming a `?` the program never wrote

```rig
obj C
  log: Cell[List[Int]]
sub show(s: ?C)
  print(s.log.get(0) ?? -1)   # v0.7.3: 1. Flag: "`get` only reads the Cell; remove the `?`"
sub main()
  h = *C(log: Cell(List[Int]()))
  !h.log.push(1)
  show(?h)
```

A local `s = ?h` fails the same way (h06). `s.c.get()` on a `Cell[Int]` works (h07). AUDIT-twin C1 predicted this
(calls.zig:5279, "exclude Cell-list `get` from self projection"). NOTES says it "cannot arise", but that was true
only while the Cell exclusion stood. It was dropped in 4e1cdcf3c. Fix: never project a Cell's own receiver (`selfMode`
should return null for a Cell), or make 5279 test the source text.

### M1 (Medium): a bare join argument that a callee stores keeps a view with no `?`

`!vs.push(a if yes() else b)` (`vs: List[?R]`, `a`, `b` owners) is accepted (bp03). `!vs.push(a)` is rejected:
"keeps a view of `a` in what `push` stores; write `!vs.push(?a)`". The loan still holds: reassigning `a` after is
rejected (bp04), so this is not unsound. `bare_parts` reaches `reportKeptParts` for kept results only. Calls and
tasks ask for the `?` (bp05), and so do constructors (bp01).

## Held (selected; all bare == twin verdict, same output, same --release Zig)

- Nested calls: `pass(pass(r)).name`, `passi(first(?rs).inn).name`, mixed owner args (MARK), temporary args (rejected as
  the twin), `pass(wrap(?a).r)` (Q2 through a temporary; loans `a`).
- `for` over calls, slices, chains (`r.ins.filter`), `find`, Map loops: views; the loans hold.
- Generics: `get`/`fst`/`inner(outer)` at Int and String in both orders, `T = ?R`, generic methods, `[T: Copy]`
  (type-level too), `[T: Clone]`, lambdas into generic functions.
- Returns, closures (`|?r|` captures, `|x: ?R|` params) and tasks: every escape was rejected as the twin was.
- Rule J: mixed `?a` and view leaves, view-field leaves, write-view leaves, nested joins, `??` of views, `match`
  binds, joins inside generics, joins as arguments. After `?(ra if c else rb)` rebinds `ra`, `k` still prints the old
  target (v11, v12).
- Cells: `Cell[List]` through a view, an optional handle, a Map loop over a view, and a local view. For-use names,
  write views and owner Map loops keep the `?` (MARK). Nothing inside a Cell is reached.
- Refactoring: `k = first(?rs).name` and `d = first(?rs)` then `k = d.name` give the same verdict both ways: with the
  owner changed after, plain `.age`, `?first(rs).age`, the owner given bare, the deep `.inn`, for-use names, joins,
  headers and arguments.
- v0.7.3-accepted programs (strings, `+r.name`, `match` subjects, `push(+..)`, `List[?String]`, handles and boxes,
  tuples, Map and range loops, `defer`, generic arguments, lambdas): accepted, same output, same --release Zig.

## Known, not counted

- Spelling-only twins (NOTES 9 D): `for i in ?r.ins.filter(..)` written is the loop's `?`. The flag accepts the bare
  form (i04, i11).
- `if m.get(1) as v` over an owner `Map[Int, ?R]` stays MARK while its twin is accepted (v20). This follows Q1 (a
  call's result is a start only by its inputs). It is inconsistent with `for v in vs` over a `List[?R]`. Low.
