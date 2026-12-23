# Safety advisory: generic code, calls through a type, and closures can keep a view of memory that is no longer valid

**Published:** 2026-12-23. **Affects:** every release tested, Rig 0.3.0
through 0.7.8. **Fixed in:** 0.7.9. **Severity:** memory safety. An accepted
program can read memory that is no longer valid, and code with no `raw` can
change a C program's data.

Tested: every tagged release, 0.3.0, 0.4.0, 0.4.1, 0.5.0, 0.5.1, 0.6.0, and
0.7.0 through 0.7.8, each built from its tag. Not every form is in every
release: [Which releases](#which-releases) lists them.

**Some of these are regressions of ours.** 0.7.0, 0.7.1, 0.7.2, 0.7.5, and 0.7.8 each
began to accept unsafe programs that the release before rejected. The one in
0.7.8 came with our own fix for deferred code.

## What is wrong

A value may hold a view, and what it views must last as long as the value is
used. In five places the compiler lost track of a view, or did not ask. In a
sixth, it let any code use C's data.

The first and the fourth use this code. `S` keeps the view it is given:

```
api Keeps
  sub keep(!@, v: ?String) keeps v

  sub show(?@)

obj S: Keeps
  v: ?String = ""

  sub keep(!@, v: ?String) keeps v
    @v = v

  sub show(?@)
    print(@v)

obj Beside[T]
  a: T
  v: ?String = ""

fun text() -> String
  String("a text long enough for the heap, ", 1)
```

### 1. A generic body whose type argument can hold a view

A generic body was checked once, as if a `T` held no view. Few of the questions
that only the type argument can answer were asked. Here `S` holds a view of
`s`, which ends with the function:

```
fun go[T: Keeps](x: T) -> T
  s = text()
  h = Beside(a: <x)
  !h.a.keep(?s)
  <h.a                       # returns a view of `s`

sub main()
  r = go(S())
  r.show()                   # reads freed memory
```

The view can also be read by a `drop` body, or after `s` is moved or changed.
It can go in through a write view that a method of `T` returns, through a
function value, or as an item of an associated type (`List[M.Item]`). A task can
be given such a value too.

### 2. A field whose type is an associated type

A type with a field `it: J.Item` was taken to hold no view and to own nothing,
whatever `Item` is. This needs no generic body:

```
api Maker
  type Item

  fun make(?@) -> Item from @

obj M: Maker
  s: String

  fun make(?@) -> ?String from @
    ?@s

obj Hold[J: Maker]
  it: J.Item

fun get() -> Hold[M]
  m = M(s: String("a text long enough for the heap, ", 1))
  Hold[M](it: ?m.make())     # returns a view of `m`

sub main()
  h = get()
  print(h.it)                # reads freed memory
```

Where `Item` owns memory, a copy of such a value was accepted too, and leaked.

**What a `Table` or a `*Frozen` value may hold could also go unasked.** Neither
holds a view, and the compiler asks that of each type a generic body is used at.
It did not ask where the body is reached from another generic body by a call
through a bound, as here, `Run.run(?w)`, an API's default, an item of a `Set` or
a key of a `Map` or `HashMap`, which are hashed, or `for`, directly or further
down. This program puts a view of `y` in a `Table`:

```
api Run
  sub run(?@)

api Keep
  fun dup(?@) -> Self from @

obj K: Keep
  own: String = String()
  v: ?String = ""

  fun dup(?@) -> K from @
    K(own: String("another text long enough for the heap, ", 2), v: ?@own)

  drop(!@)
    print("drop", @v)

sub fill[T: Keep](x: T)
  t: Table[T, 2] = Table()
  y = <x
  _ = swap(!t[0], y.dup())   # `t` holds a view of `y`, which is dropped first

obj B[T: Keep]: Run
  c: T

  sub run(?@)
    fill(@c.dup())

sub go[W: Run](w: ?W)        # as `w: ?B[K]`, it is refused
  w.run()

sub main()
  go(B(c: K(own: String("a text long enough for the heap, ", 1))))
```

It reads freed memory, and so does the same program with this `fill`:

```
sub fill[T: Keep](x: T)
  fs: List[*Frozen[T]] = List()
  y = <x
  !fs.push(*Frozen(y.dup()))   # views `y`, which is dropped first
```

What a value given to a task may hold went unasked in the same way. We know of no
unsafe effect of that rule alone. In each of our programs for it,
`rig check --tasks` says that the tasks stay on their maker's thread, and nothing
went wrong when it ran. 0.7.9 refuses all of these programs.

### 3. A call that is not written as a plain method call

The compiler checks what a method keeps, and what its body needs of a type
argument, where the method is called. It missed calls spelled other ways:

```
sub eat(s: String)
  print(s.len)

sub main()
  s = String("a text long enough for the heap, ", 1)
  start: ?String = ""
  c = *Cell(start)
  Cell[?String].set(!c, ?s)  # `!c.set(?s)` is rejected
  eat(<s)
  print(c.get())             # reads freed memory
```

- **Through the type:** `Cell[?String].set(!c, ?s)`, the same for a `Signal`,
  `Map[String, W].update(!m, f)`, the same for a `HashMap`, and `G[S].go(x)` of
  your own generic type. The first four need no generic code of yours.
- **Through a shared handle** (`*H[S]`), **or through an API** that the type
  provides.
- **By an operator or by `print`,** where the type has its own `print`, `==`,
  hash, or order.
- **Through `Iter`:** a `for` loop or a `next` call, in a generic body, on a
  type with its own `next`.

### 4. A closure that stores a view of its captured value

A value may not hold a view of itself. The compiler checks that where code
stores one, and missed it in a closure. No generic code is needed:

```
obj Slot
  v: ?String

  sub put(!@, v: ?String) keeps v
    @v = v

obj Pair
  slot: Slot
  text: String

sub main()
  p = Pair(slot: Slot(v: ""), text: String("a text long enough for the heap, ", 1))
  f = |!p| !p.slot.put(?p.text)
  f()
  p.text = String("another text long enough for it, ", 2)
  print(p.slot.v)            # reads freed memory
```

In a generic body, a closure can also store a view of another value in a `T`:

```
fun go[T: Keeps](x: T) -> T
  s = text()
  h = <x
  f = |!h, ?s| !h.keep(?s)
  f()
  h                          # returns a view of `s`

sub main()
  r = go(S())
  r.show()                   # reads freed memory
```

### 5. A method of a generic enum

A method's signature says what it keeps, and what its result views. The
compiler checked a method's body against that for objects and plain enums, but
not for an enum with a type parameter:

```
obj Slot
  v: ?String

  sub put(!@, v: ?String) keeps v
    @v = v

enum E[X]
  has(x: X)
  no

  sub fill(?@, slot: !Slot, v: ?String)
    !slot.put(v)             # keeps `v`, and the signature does not say so

sub eat(s: String)
  print(s.len)

sub main()
  e = E.has(1)
  slot = Slot(v: "")
  s = String("a text long enough for the heap, ", 1)
  e.fill(!slot, ?s)
  eat(<s)
  print(slot.v)              # reads freed memory
```

The same goes for a method that returns a view its `from` does not name, and
for a method written outside the enum. Nor was such a method checked at an
instance whose type argument holds a view, as in part 1.

### 6. C data without `raw`

`extern name: T` declares a C variable. Rig cannot check it, as it cannot check
a C function, but only the function's call needed a `raw` block. Code with no
`raw` could read, change, and view C's data:

```
extern environ: Int          # C's own pointer to the environment

sub inc(n: !Int)
  n += 1

sub main()
  inc(!environ)              # now it points elsewhere
```

A `raw` block did not stop this either. A view made in one could be returned,
or kept in a value, and used after the block by code with no `raw`:

```
fun env() -> !Int
  raw
    !environ                 # the view leaves the block

sub main()
  inc(env())                 # the same change, with no `raw` here
```

In 0.7.9 any use of C data needs `raw`, and a view of it is only a call's
argument or self, where the call keeps no view of it and gives none back.

## Which releases

| Form | Accepted by |
|---|---|
| 1. Most generic bodies | 0.3.0 through 0.7.8 |
| 1. The value goes into a `Map` or `HashMap`, and its `drop` body reads the view | **0.7.5** through 0.7.8: a regression (ed968b66a) |
| 2. A field of an associated type | 0.3.0 through 0.7.8 |
| 2. A `Table` or a `*Frozen` value holds a view, in a body reached from another generic body through a method of an API | 0.3.0 through 0.7.8 |
| 2. The same, where the API's method is the hash of an item of a `Set` or a key of a `Map` or `HashMap` | **0.7.1** through 0.7.8: a regression (a513a11d0) |
| 2. The same for what a value given to a task may hold: no unsafe effect of this rule alone known | 0.3.0 through 0.7.8 |
| 3. Calls through a type, a handle, an API, an operator, or `Iter` | 0.3.0 through 0.7.8 |
| 4. A closure stores a view of its captured value in that value | **0.7.0** through 0.7.8: a regression (e3b2f1913) |
| 4. In a generic body, a closure stores a view in a `T` that is a field of a holder | **0.7.2** through 0.7.8: a regression (548470abf) |
| 4. The same, in a name that is a `T` itself, or in a `List[T]` | 0.3.0 through 0.6.0, and **0.7.2** through 0.7.8: 0.7.0 and 0.7.1 reject it, and 0.7.2 lost that (548470abf) |
| 4. The same, where the closure is in deferred code | **0.7.8** alone: no earlier release tested accepts it. Our own fix for deferred code in 0.7.8 opened it (0efcc4937) |
| 5. A method of a generic enum | 0.3.0 through 0.7.8 |
| 6. C data without `raw` | 0.3.0 through 0.7.8 |
| 6. A view of C data that leaves its `raw` block | 0.3.0 and 0.7.8, the two releases tested; assume that every release between them does too |

Some of the programs did not compile on an early release for another reason,
such as a method it did not have yet. Those were written again in that
release's spelling before we counted it.

- **What happens:** the code reads memory that was freed. With the sanitizer
  on, a read of freed memory stops the program.
- **Where the sanitizer does not help:** where the memory is not freed, or is
  not read on that run, it reports nothing. Of 162 generated programs that are
  regressions of parts 1 and 4, 0.7.8 accepts all, and 116 stopped at a read of
  freed memory when run. The sanitizer does not report a change to C's data.

## Not affected

- A generic body used only at types that hold no view: numbers, a `String`, a
  `List[String]`, or an object of such fields.
- A program that spells its calls as `!c.set(?s)`, declares no field of an
  associated type, and stores no view in a closure, outside generic code.
- A method of an object, or of an enum with no type parameter, as far as part 5
  goes.
- A program with no `extern name: T`. An `extern` function was always checked.

std, the examples, bench, and Trig needed no change for 0.7.9. That does not
show that they were safe before, only that 0.7.9 accepts them as they are.

## How to find it in your code

1. Look for generic types and functions used at a type that holds a view: a
   `?T`, a `?String`, or an object, `List`, or optional of one. In the body,
   look for a call that keeps a view in a `T`, or in an item of an associated
   type.
2. Look for a field whose type is an associated type, `it: J.Item`. Then look
   for a generic body that makes a `Table[T, n]` or freezes a `T`, and at every
   type it is used at, also from other generic bodies: does the type hold a view?
3. Look for a method called through its type: `Cell[`, `Signal[`, `Map[`, or
   `HashMap[`, then `].set(` or `].update(`, and the same for your own generic
   types.
4. Look for a closure that captures a value by `!` and calls a method that
   `keeps` its argument.
5. Look for an enum with a type parameter, `enum E[X]`, and in its methods for
   a view that is stored or returned.
6. Look for `extern` with a `:` after the name.

## What to do

Upgrade to 0.7.9. The compiler then rejects every program shown here. For a generic body,
the error names the type argument and the line in the body.

Until then:

- **Write the types out.** Affected compilers do reject the first example as
  `fun go(x: S) -> S`, with `h.a` as its last line, and the second with
  `it: ?String`. They reject the generic closure of part 4 so too, also in
  deferred code.
- **For a `Table` or a `*Frozen` value in a generic body,** name the type in the function that calls
  through the API, `sub go(w: ?B[K])` in part 2. Affected compilers then refuse
  both programs.
- **Let the type own its text.** Then there is no view to lose:

```
obj S: Keeps
  v: String = ""

  sub keep(!@, v: ?String)   # and no `keeps v` in the API
    @v = String(v)
```

  Before 0.7.1, a `String` field's default is written `String()`.

- **Or store the view before the generic call,** where the compiler tracks it:

```
sub main()
  s = text()
  x = S()
  !x.keep(?s)
  r = go(<x)                 # and no `keep` in `go`
  r.show()
```

- **Write a call as a method call,** `!c.set(?s)` and `!m.update(f)`. The
  compiler then checks it. This does not help inside a generic body.
- **Do not store a view in a closure.** Call the method directly,
  `!p.slot.put(?p.text)`, and the compiler rejects it; or let the field own its
  text.
- **In a method of a generic enum, write what it keeps and returns:** `keeps v`
  on `fill` above, and in `from` each parameter that the result may view. The
  compiler does check the calls against that. This does not help where the type
  argument holds a view: write the types out.
- **Use C data only in a `raw` block,** and give other code its value, never a
  view of it:

```
extern optind: I32

fun next_index() -> I32
  raw
    optind
```

## How it was found

By checking each generic body against the same body with its types written out,
and by reading how the compiler checks a call. 0.7.9 refuses every program
above, and all 3,170 unsafe programs of a set of 3,748, most of them generated.
That is evidence for those programs, and no proof that no other is accepted.

The rule 0.7.9 uses for generic bodies is proved in Lean, for a small model of
the language. The proof says that the rule is right in that model. It does not
say that the compiler follows the rule, and it leaves out some of the language,
such as tasks and write views held in values.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
