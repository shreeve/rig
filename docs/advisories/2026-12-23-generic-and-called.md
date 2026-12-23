# Safety advisory: generic code, calls through a type, and closures can keep a view of memory that is no longer valid

**Published:** 2026-12-23. **Affects:** every release tested, Rig 0.3.0
through 0.7.8. **Fixed in:** 0.7.9. **Severity:** memory safety. An accepted
program can read memory that is no longer valid, or free it twice. In a release
build it can also write outside a `Table`, into another value, with no message.
And code with no `raw` can change a C program's data.

Tested: every tagged release, 0.3.0, 0.4.0, 0.4.1, 0.5.0, 0.5.1, 0.6.0, and
0.7.0 through 0.7.8, each built from its tag. Not every form is in every
release: [Which releases](#which-releases) lists them.

**Some of these are regressions of ours.** 0.7.0, 0.7.1, 0.7.2, 0.7.5, and 0.7.8
each began to accept unsafe programs that the release before rejected. The one
in 0.7.8 came with our own fix for deferred code.

## What is wrong

A value may hold a view, and what it views must last as long as the value is
used. In parts 1 to 5 below the compiler lost track of a view, or did not ask
about one. In part 6 it let any code use C's data. In parts 7 and 8 it did not
ask whether a generic body can work with the type it is used at.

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

### 7. A generic body used at a type it cannot work with

A generic body can need something of its type argument. To freeze a value, the
value may hold no view. To make values from bytes, every bit pattern must be
one. The compiler asks for that where the body is used. It did not ask where
the body is a method that an addition such as `add List[T]: Gives` adds, and the
call goes through an API object:

```
api Show
  sub show(?@)

api Gives
  fun give(!@) -> *{Show + Syncs}?

obj K: Show
  v: ?String

  sub show(?@)
    print(@v)

add List[T: Show + Syncs]: Gives
  fun give(!@) -> *{Show + Syncs}?
    x = !@pop() ?? return none
    *Frozen(<x)              # a `Frozen` value may hold no view

fun get() -> *{Show + Syncs}?
  s = String("a text long enough for the heap, ", 1)
  xs: List[K] = List()
  !xs.push(K(v: ?s))
  g: !{Gives} = !xs          # `!xs.give()` is rejected
  !g.give()

sub main()
  k = get() ?? return
  k.show()                   # reads freed memory: `s` ended with `get`
```

`extend_from_bytes` makes values from bytes, and not every number is a slot of
a table. Here it makes one that is not:

```
api Fill
  sub load(!@, bytes: ?String)

add List[T]: Fill
  sub load(!@, bytes: ?String)
    !@extend_from_bytes(bytes)

sub main()
  slots: List[Slot[100_000]] = List()
  bytes = String("\x00\x00\x04\x00")   # 262,144, where a slot is below 100,000
  if true
    f: !{Fill} = !slots                # `!slots.load(?bytes)` is rejected
    !f.load(?bytes)
  a: Table[Int, 100_000] = Table()
  b: Table[Int, 100_000] = Table()
  _ = !a.push(1)
  _ = !b.push(2)
  for s in slots
    a[s] = 777
    b[s] = 777
  print(a[0], b[0])
```

In a release build this prints `1 777`: the store meant for `a` changed `b`. No
message says so, because a `Slot[n]` is always below `n`, and so the store is
not checked. Any other build stops with "a proven check failed (compiler bug)".
An enum made in this way can have a tag that it does not declare, and a `Bool`
can hold a byte that is not one of its two.

**In an API's default a plain call is enough.** For some of these needs, the
compiler did not ask them of the default's `Self`, or of an associated type:

```
api Fill
  sub use(?@)

  sub load(?@, bytes: ?String)
    l: List[Self] = List()
    !l.extend_from_bytes(bytes)   # not asked: is every bit pattern a `Self`?
    l[0].use()
```

Take an object with the field `s: Slot[100_000]`, whose `use` stores at `a[@s]`
and `b[@s]` as above. `At(s: 2).load(?bytes)` does the same harm.

### 8. A method that asks more of an associated type than its API

A method must have the bounds that its API declares. The compiler compared
those of the type parameters, and not those of their associated types. A call
through the API is checked against the API, so nothing asked for the rest:

```
api Source
  type Item

  fun take(!@) -> Item? from @

api Show
  sub show[U: Source](?@, u: !U)

obj Texts: Source
  n: Int = 0

  fun take(!@) -> String?
    String("a text long enough for the heap, ", 1)

obj Twice: Show
  sub show[U: Source, U.Item: Copy + Print](?@, u: !U)   # `Show` asks no `Copy`
    x = (!u).take() ?? return
    y = x                    # a copy, as `Copy` allows
    print(x, y)

sub run[S: Show, U: Source](s: ?S, u: !U)
  s.show(!u)

sub main()
  t = Texts()
  w = Twice()
  run(?w, !t)                # `w.show(!t)` is rejected
```

`y = x` copies a `String` as if it were plain data, and both are dropped: the
text is freed twice.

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
| 7. A method of an addition, called through an API object: a frozen value that holds a view | 0.3.0 through 0.7.8 |
| 7. The same: values made from bytes | 0.3.0 through 0.7.8 |
| 7. An API's default that makes values from bytes, called in any way | 0.3.0 through 0.7.8 |
| 8. A method that asks more of an associated type than its API | 0.3.0 through 0.7.8 |

Some of the programs did not compile on an early release for another reason,
such as a method it did not have yet. Those were written again in that
release's spelling before we counted it.

- **What happens:** in parts 1 to 5, and in the first program of part 7, the
  code reads memory that was freed. With the sanitizer on, that stops the
  program, and so does the second free in part 8.
- **Where the sanitizer does not help:** where the memory is not freed, or is
  not read on that run, it reports nothing. Of 162 generated programs that are
  regressions of parts 1 and 4, 0.7.8 accepts all, and 116 stopped at a read of
  freed memory when run. The sanitizer does not report a change to C's data. A
  release build does not report a write outside a `Table` (part 7).

## Not affected

- A generic body used only at types that hold no view: numbers, a `String`, a
  `List[String]`, or an object of such fields, as far as parts 1 to 5 go.
- A program that spells its calls as `!c.set(?s)`, declares no field of an
  associated type, and stores no view in a closure, outside generic code, as
  far as parts 1 to 5 go.
- A method of an object, or of an enum with no type parameter, as far as part 5
  goes.
- A program with no `extern name: T`, as far as part 6 goes. An `extern`
  function was always checked.
- A program that adds no API to a generic type (`add List[T]: Gives`) and
  declares no API with a default, as far as part 7 goes.
- A program in which no method bounds an associated type (`U.Item: Copy`), as
  far as part 8 goes.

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
7. Look for `add` of an API to a type with a parameter, `add List[T]: Gives`,
   and for an API whose method has a body. In those bodies, look for
   `extend_from_bytes` and `*Frozen(`, also in the generic functions they call.
   Then look at each type that provides the API: can it hold a view, a `Slot`,
   a `Bool`, or an enum?
8. Look for a method with a bound on an associated type, `U.Item: Copy`, and
   compare it with the method that its API declares.

## What to do

Upgrade to 0.7.9. The compiler then rejects every program shown here. For a
generic body, the error names the type argument and the line in the body.
[RECHECK: B, final SHA]

Until then:

- **Write the types out.** Affected compilers do reject the first example as
  `fun go(x: S) -> S`, with `h.a` as its last line, and the second with
  `it: ?String`. They reject the generic closure of part 4 so too, also in
  deferred code.
- **For a `Table` or a `*Frozen` value in a generic body,** name the type in the
  function that calls through the API, `sub go(w: ?B[K])` in part 2. Affected
  compilers then refuse both programs.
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

- **State what the body of an addition needs, as a bound:** in part 7,
  `add List[T: Show + Syncs + Owned]` for the first program, since an `Owned`
  type holds no view, and `add List[T: Num]` for the second. Affected compilers
  then refuse both programs, and still accept the types that fit. Or call the
  method on the value itself, `!xs.give()`, which they check too.
- **Write a default that calls `extend_from_bytes` in the object itself,** not in
  the API. Affected compilers do check it there.
- **Give a method the bounds that its API declares, and no more.** If the body
  of `show` in part 8 needs `U.Item: Copy + Print`, write that in the API, in
  each method that meets it, and in each generic function that calls it, such as
  `run`. If it does not, leave it out. Affected compilers refuse the program both
  ways, and accept a safe one.

## How it was found

By checking each generic body against the same body with its types written out,
and by reading how the compiler checks a call. Parts 7 and 8 came last, from
asking of each rule in which ways of reaching a body the compiler asks it.
0.7.9 refuses every program above, and all 3,170 unsafe programs of a set of
3,748, most of them generated. That is evidence for those programs, and no
proof that no other is accepted. [RECHECK: B, final SHA]

The rule 0.7.9 uses for generic bodies is proved in Lean, for a small model of
the language. The proof says that the rule is right in that model. It does not
say that the compiler follows the rule, and it leaves out some of the language,
such as tasks and write views held in values.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
