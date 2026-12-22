# Safety advisory: a generic function can return a view its signature doesn't name

**Published:** 2026-12-19. **Affects:** Rig 0.3.0 through 0.7.5. **Fixed
in:** the next release (the fix is in review). **Severity:** memory safety.
An accepted program can read freed memory and print wrong values.

## What is wrong

A function's `from` (or `keeps`) clause names the parameters its result may
view, and its callers rely on that list (CORE §3). In a generic function,
the compiler did not check the list for a value of type `T`, when `T` itself
is a view (such as `?String` or a slice) and is read through another
parameter. If the clause names some parameters but leaves out the one the
`T` came from, the program is accepted. A caller can then free that
argument while it still uses the result:

```
fun pick[T: Copy](a: ?W[T], mk: W[T]) -> T? from a   # the T comes from mk
  o = R(r: ?mk)
  w = deep(?o)
  match w.o
    .some(x) => x
    .nothing => none
```

The same holds when the `T` is pushed or stored through a view parameter
such as `mk: ?W[T]`, or returned from one. It also holds for a store under a
`keeps` clause made inside a closure that captures a local holding a view
of the parameter:

```
h = R(r: mk)
g = |!dst, ?h| !dst.push(h.r.v)
g()
```

- **Affected:** 0.3.0 through 0.7.5. Older releases cannot compile the test
  programs.
- **What happens:** the caller reads freed memory. The sanitizer reports it
  in a debug build, and `--release` builds printed overwritten strings and
  stale slices.

## Not affected

- A function with no `from` or `keeps` clause, whose result the compiler
  ties to every parameter.
- A clause that names every parameter the `T` can come from.
- A `T` instantiated as an owned type, such as `String` or `List[Int]`.
  Such a program runs safely, but the fixed compiler checks a generic body
  once for every `T`, so it rejects the function unless the clause names
  the parameter. Name it now, as below.

Rig's own code (std, examples, bench, loco) and Trig have no instance. Of
319 generic signatures, 20 have a clause that leaves a parameter out, and in
each that parameter never supplies a `T`.

## What to do

Upgrade when the fix ships. The compiler then rejects such a function.
Until then, name every parameter the `T` can come from in the clause:
`from a, mk` (or `keeps a, mk`). The compiler then checks each caller and
rejects one that frees the argument too early.

Cloning with `+x` is **not** a workaround here: when `T` is a view type,
`+x` is still that view.

## How it was found

An independent review of a related fix found the first case. A sweep then
ran 360 programs: 210 unsafe shapes and 150 safe ones next to them. 0.7.5
and main accepted 58 of the unsafe ones; 0.3.0 through 0.7.4 accepted 68.
The reference checker (`bin/rig-oracle`) accepted most of them too, so the
two checkers shared the gap. The fix makes all 68 permanent tests, which the
compiler and the reference checker must both reject.

The workaround was checked on main: with the clause naming `mk`, all 58
unsafe callers are rejected, and 58 safe callers are accepted and print the
right values in debug and `--release` builds.

**Closures (updated 2026-12-21):** a later sweep of closures found more
programs of this kind: a generic function whose closure stores a captured
view, or that passes the closure on or calls it through another function.
They are in the same releases; main accepts 420 of them. The workaround above
covers them all. With the parameter named in `from` or `keeps`, all 280
callers that would read freed memory are rejected. The other 560 callers are
accepted, as they should be: the 140 that pass an `Int` hold no view, and the
safe callers print the right values in debug and `--release` builds.

## Function values given a write view (added 2026-12-21)

The fix's own testing found two more shapes in the same releases. A generic
function passes a function value a write view, and the function value's
result (or what it stores) is a `T` that views memory the body then
changes or frees:

```
fun go[T](w: !P, f: ?fun(!P) -> T) -> T
  r = f(!w)            # at T = ?String, r can view w.name
  w.name = String("…") # the old name is freed
  r
```

```
fun bf[K, N](start: N, prep: ?sub(!Lvl[K, N]), shw: ?sub(?List[K])) -> Int
  …
  lvl = Lvl[K, N](ks: List(), src: ?jobs)
  prep(!lvl)                   # at K = ?String, prep can push views of jobs
  level = swap(!lvl.ks, List())
  jobs = List()                # what level views is freed
  shw(?level)
```

- **Affected:** 0.3.0 through 0.7.5 accept the first. The second is accepted
  by 0.7.4 and 0.7.5, and in a form without `remove_at` by 0.3.0. At
  `T = ?String` (or `K = ?String`) the caller reads freed memory. The
  sanitizer reports it, and the programs print overwritten bytes.
- **Not affected:** owned instances such as `String` or `Int`. Rig's own code
  and Trig have no view instance of such a function.
- **What to do until the fix ships:** add `Owned` to the type parameter the
  function value's result or store reaches: `fun go[T: Owned](…)`,
  `fun bf[K: Owned, N](…)`. The compiler then refuses a view instance at the
  call, and owned instances build and run as before. This was checked on
  0.3.0, 0.7.4, 0.7.5 and main, with the sanitizer clean for the safe callers.
  Naming the write parameter in `from`/`keeps` does **not** help here.
- **The fix** refuses the view instance at the call. A sweep of 48 programs
  for these two shapes is now part of the release audit: main accepts 11
  unsafe ones; the fixed compiler accepts none.

The fix's final review found two more shapes of the same kind.

**A function value that views the body's memory, passed beside a write
view.** A closure over a body local is passed next to a write view of a
value that holds `K`s. What the closure gives may view the local, so the
callee can put a view of it in that value:

```
fun bf[K](prep: ?sub(!List[K], ?fun() -> ?String), shw: ?sub(?List[K])) -> Int
  ks: List[K] = List()
  t = String("abc")
  g = |?t| t
  prep(!ks, ?g)     # at K = ?String, prep can push g(), a view of t
  t = String("…")   # the old t is freed
  shw(?ks)
  ks.len
```

**A function value called inside a closure.** The closure gives the
function value a view of a body local it captured, and the result, a
`K`, leaves the body:

```
fun bf[K](mk: ?fun(?String) -> K) -> K
  t = String("abc")
  g = |?mk, ?t| mk(t)   # at K = ?String, mk(t) can be t itself
  g()                   # t is freed at return
```

- **Affected:** 0.7.4 and 0.7.5 accept both, with a `?String` instance
  (`bf[?String](|ks, g| !ks.push(g()), …)` and `bf[?String](|t| t)`).
  The sanitizer reports a read of freed memory, and a debug run prints
  empty or overwritten bytes. The same holds when the closure pushes
  `mk(t)` into a `List[K]` the body keeps.
- **Not affected:** owned instances (`String` with a clone, `Int`).
- **What to do until the fix ships:** add `Owned` to the type parameter,
  as above: `fun bf[K: Owned](…)`. The compiler then refuses
  `bf[?String]` at the call, and `bf[String]` builds and runs as before.
  This was checked on 0.7.4 and 0.7.5 for both shapes, with the
  sanitizer clean for the owned callers.
- **Fixed in 0.7.6.** The fix refuses the view instance at the call.

A second review of the fix found two more.

**A view of a write view parameter, passed beside a write view.** The
body passes a view of what a write view parameter holds next to a write
view of a value that holds `K`s, then writes through the parameter:

```
fun bf[K](w: !P, prep: ?sub(!List[K], ?String), shw: ?sub(?List[K])) -> Int
  ks: List[K] = List()
  prep(!ks, ?w.name)   # at K = ?String, prep can push a view of w.name
  w.name = String("…") # the old name is freed
  shw(?ks)
  ks.len
```

**A result that holds a view of its own beside a `K`.** The function
value's result is a type with a view field and a `K` field (or several
results, `-> (K, ?String)`), and the body reads the `K` out of it:

```
obj Pr[K]
  s: ?String
  k: K

fun bf[K: Copy](mk: ?fun(?String) -> Pr[K]) -> K
  t = String("abc")
  mk(?t).k   # at K = ?String, k can view t, freed at return
```

- **Affected:** 0.7.4, 0.7.5 and main accept both, with a `?String`
  instance (`bf[?String](!p, |ks, s| !ks.push(s), …)` and
  `bf[?String](|t| Pr[?String](s: "", k: t))`). The sanitizer reports a
  read of freed memory, and a debug run prints empty or overwritten
  bytes. A body that never writes through the write view parameter, or
  passes a read view parameter instead, is safe and stays accepted.
- **Not affected:** owned instances (`String` with a clone, `Int`).
- **What to do until the fix ships:** add `Owned` to the type parameter:
  `fun bf[K: Owned](…)`, `fun bf[K: Copy + Owned](…)`. The compiler then
  refuses `bf[?String]` at the call, and owned callers build and run as
  before. This was checked on 0.7.4, 0.7.5 and main for both shapes and
  the two-result form, with the sanitizer clean for the owned callers.
- **Fixed in 0.7.6.** The fix refuses the view instance at the call.

A third and a fourth review of the fix found the same hole through
associated types.

**An API method's result, given a view of a local.** The body calls a
method of the API it is bound by, passing a view of a local, and holds
the result as the associated type:

```
api Maker
  type Item
  fun make(?@, s: ?String) -> Item from s

fun bf[M: Maker, M.Item: Copy](m: ?M) -> M.Item
  t = String("abc")
  m.make(?t)   # at an M whose make returns s (Item = ?String), a view of t
```

The same happens with the static form `Maker.make(?m, ?t)`, and with a
function value whose result is the associated type,
`f: ?fun(?String) -> M.Item` (or `-> List[M.Item]`), called with `?t`.

**An API default method.** A default body does the same through `@`:

```
api Dm
  type Item
  fun make(?@, s: ?String) -> Item from s

  fun dflt(?@) -> Item from @
    t = String("abc")
    @make(?t)  # at a type whose make returns s, d.dflt() views a freed t
```

- **Affected:** 0.7.4, 0.7.5 and main accept all of these at a type
  whose `make` returns its argument (`-> ?String from s`). The sanitizer
  reports a read of freed memory, and a debug run prints empty bytes.
  The default is affected however it is reached: `d.dflt()`,
  `Dm.dflt(?d)`, from a generic body (`m.dflt()`), or from a method of
  a generic type.
- **Not affected:** a type whose associated type owns what it holds
  (`make` returning an `Int` or a `String`), and a type that gives its
  own `dflt`.
- **What to do until the fix ships:** for a generic function, bound the
  associated type `Owned`: `fun bf[M: Maker, M.Item: Copy + Owned](…)`.
  The compiler then refuses `bf[Mv]` at the call, and callers whose
  `Item` is owned build and run as before. An API cannot bound its own
  associated type, so for a default give each type whose `make` returns
  a view its own `dflt`. Both were checked on 0.7.4, 0.7.5 and main,
  with the sanitizer clean for the owned callers and the type's own
  `dflt`.
- **Fixed in 0.7.6.** The fix refuses the instance at the call, and a
  call of the default at such a type.

This is the second advisory today; see also
[a view of a loop over a temporary](2026-12-19-loop-temporary.md).
