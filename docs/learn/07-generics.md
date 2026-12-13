# Write it once, for every type

Every programmer has written this function: the largest item of a list.
The trouble starts when the list holds a second type. C copies the
function per type, or hides it in a macro. Go once took `interface{}`
and checked the type at run time. C++ templates accept anything and
answer a mistake with a page of errors from inside the library. Rust
asks you to name, up front, everything the body does:

```rust
fn largest<T: PartialOrd + Copy>(xs: &[T]) -> Option<T> {
    let mut best = *xs.first()?;
    for &x in xs {
        if x > best { best = x; }
    }
    Some(best)
}
```

Rig asks for the same contract, in the same brackets, but it writes it
with you: a body that does with a `T` what its signature does not
promise is an error at the parameter, naming the bounds to write.

## One body for many types

A name in brackets after a function's name is a type parameter:

```rig
fun largest[T: Ord + Copy](xs: []T) -> T?
  return none if xs.len == 0
  best = xs[0]
  for x in xs
    best = x if x > best else best
  best

sub main()
  print(largest([3, 9, 4]), largest(["fig", "pear", "apple"]))
  empty: [0]Int = []
  print(largest(empty))
  print(largest[U8]([1, 2]))
```

```output
9 pear
none
2
```

`[T: Ord + Copy]` makes `largest` generic: `T` stands for any type
that can be ordered and copied, and `[]T` is a slice of them. Brackets
after a name hold what is known when compiling, and parentheses what is
known when running. The return type `T?` covers the empty list, as
journey 03 showed. The section after next says what `Ord + Copy`, the
bounds, mean.

Each call infers `T` from its arguments: `Int`, then text.
`largest[U8]([1, 2])` names the type instead, so the literals become
bytes. Naming it is for when nothing else settles it.

## What the compiler makes

A generic function costs nothing at run time. `rig emit` shows the Zig
the program above becomes, cut to the lines that matter:

```zig
pub fn largest(comptime T: type, xs: []const T) rig.Opt(T) {
    ...
}

    rig.print(.{ largest(i64, &[_]i64{ 3, 9, 4 }), ... });
```

The body is written once, with `T` as a compile-time parameter, and Zig
makes one instance per type: one `largest` for `i64` and one for
text. Each is as fast as the function written out by hand for its
type, with nothing boxed. The price is code size: each type a program
uses gets its own copy.

## Values known when compiling

A type can take a number as well as a type. Here is a buffer of the
last few readings, its size fixed when compiling:

```rig
obj Recent[T: Copy, n: Int]
  items: [n]T
  count: Int = 0

  sub add(!@, x: T)
    @items[@count % n] = x
    @count += 1

  fun full(?@) -> Bool
    @count >= n

fun sum[n: Int](xs: [n]Int) -> Int
  total = 0
  for x in xs
    total += x
  total

sub main()
  r = Recent[Int, 3](items: [3 of 0])
  for t in [21, 23, 22, 25]
    !r.add(t)
  print(r.items, r.full(), sum(r.items))
  w = Recent(items: [2 of 0.0])
  !w.add(1.5)
  print(w.items, w.full(), $size(Recent[Int, 3]), $size(Recent[Int, 64]))
```

```output
[25, 23, 22] true 70
[1.5, 0.0] false 32 520
```

`n: Int` is a value parameter. It sizes the array `[n]T` and reads as
a number in the methods, `@count % n`. A type parameter starts with a
capital letter and a value parameter with a lowercase one, so the two
read apart.

`Recent[Int, 3]` names both arguments. `Recent(items: [2 of 0.0])`
infers both from the array it is given: a `Recent[Float, 2]`. `sum`
infers its `n` from the array's length. `$size` shows the array stored
inline: three `Int`s and a count are 32 bytes, and 64 of them are 520.
No allocation is hidden in a `Recent`.

The number is part of the type, so `Recent[Int, 3]` and
`Recent[Int, 4]` are two types, and one is never assigned to the
other.

## Functions the compiler runs

Brackets mean compile time, so a function written with brackets alone,
and no parentheses, runs while the program compiles. Its value is a
constant wherever it is used, a type included:

```rig
obj Recent[T: Copy, n: Int]
  items: [n]T

fun slots[n: Int] -> Int
  if n < 1
    panic("need at least one slot")
  size = 1
  while size < n
    size *= 2
  size

fun squares[n: Int] -> [n]Int
  t = [n of 0]
  for i in 0..n
    t[i] = i * i
  t

SQUARES = squares[8]

sub main()
  r = Recent[Int, slots[3]](items: [4 of 0])
  print(slots[3], slots[100], SQUARES[7], r.items.len)
```

```output
4 128 49 4
```

`slots[3]` is 4 before the program runs: the compiled program holds the
number, not the loop, and `squares[8]` becomes a table of eight numbers.
A compile-time function takes integers, `Bool`, and plain enums, and
gives one of those or a fixed array of them. Its body may bind locals,
do arithmetic, branch, loop, fill arrays, and call compile-time
functions, itself included; it cannot print, allocate, or call a
function that runs when the program does.

A mistake in it is found when compiling, and reported where it was
asked:

```rig reject
fun slots[n: Int] -> Int
  if n < 1
    panic("need at least one slot")
  n

EMPTY = slots[0]

sub main()
  print(EMPTY)
```

```error
compile-time call `slots[0]` panics: need at least one slot
```

Overflow, an index out of range, and a loop that never ends are found
the same way: the compiler stops after ten million steps and says so.

## What a body may do with a `T`

`largest` compares with `>` and copies with `best = xs[0]`. Neither
works for every type, so its signature says it needs both. Leave the
bounds out, and the error is at the parameter, with the bound to write:

```rig reject
fun largest[T](xs: []T) -> T?
  return none if xs.len == 0
  best = xs[0]
  for x in xs
    best = x if x > best else best
  best

sub main()
  print(largest([3, 9, 4]))
```

```error
`fun largest[T]` orders `T`s: write `[T: Ord]`
```

A note under it points at the body line that needs it, `x > best`.
`rig check --fixes=json` carries the fix, and a script may write it.
The copy is found by the ownership check, which runs after the types,
so with `[T: Ord]` written the next error is "`fun largest[T: Ord]`
copies a `T`: write `[T: Copy + Ord]`". A body that does several
things with one `T` gets one error that names them all.

`T: Ord + Copy` reads "any `T` that can be ordered and copied". `Ord`
and `Copy` are two of the built-in APIs, the named sets of
capabilities a type provides. `+` joins them.

```rig
fun largest[T: Ord + Copy](xs: []T) -> T?
  return none if xs.len == 0
  best = xs[0]
  for x in xs
    best = x if x > best else best
  best

obj Version: Ord
  major: Int
  minor: Int

enum Size: Ord
  small
  medium
  large

sub main()
  print(largest([3, 9, 4]), largest(["fig", "pear"]))
  v = largest([Version(major: 1, minor: 9), Version(major: 1, minor: 10)]) ?? return
  print(v.major, v.minor, largest([Size.medium, Size.large, Size.small]))
```

```output
9 pear
1 10 .large
```

Numbers and text are ordered already, but a float: a NaN is neither
below nor above a number, so a float provides `Num`, which gives `<`
and arithmetic, and not `Ord`. An object or an enum is ordered only
when its header names `Ord`: `obj Version: Ord` orders by its fields in
the order they are declared, so `1.10` is above `1.9`. `enum Size: Ord`
orders by its variants. A `Point` that does not name `Ord` is rejected
at the call, with the fix:

```rig reject
obj Point
  x: Int
  y: Int

fun largest[T: Ord + Copy](xs: []T) -> T?
  return none if xs.len == 0
  best = xs[0]
  for x in xs
    best = x if x > best else best
  best

sub main()
  print(largest([Point(x: 1, y: 2)]))
```

```error
`largest[Point]` cannot use `T = Point`: `Point` cannot be ordered; name `Ord` on its header: `obj Point: Ord`
```

The error is at the call, on the line you wrote, and it names the
instance, `largest[Point]`: the call is wrong, not the function.
Copying is checked the same way. A `String` owns its bytes, and a copy
would leave two owners of one allocation:

```rig reject
fun largest[T: Ord + Copy](xs: []T) -> T?
  return none if xs.len == 0
  best = xs[0]
  for x in xs
    best = x if x > best else best
  best

sub main()
  names: List[String] = List()
  !names.push(String("fig"))
  print(largest(?names[..]))
```

```error
`largest[String]` cannot use `T = String`: `String` cannot be copied
```

`Copy`, `Clone`, `Owned`, `Sends`, and `Syncs` are facts of a type's
parts, which no type declares. `Eq`, `Hash`, `Ord`, and `Print` are
capabilities a type may give its own meaning, and `Num` is arithmetic.
A body that only moves, stores, and gives back a `T` needs no bound:

```rig
fun pick[T](a: T, b: T, first: Bool) -> T
  if first
    return <a
  <b

sub main()
  print(pick(String("fig"), String("pear"), false), pick(1.5, 2.5, true))
```

```output
pear 1.5
```

Ownership is checked once, in the body, as if `T` owned a resource. So
moves, drops, and views are right for every instance. This is the model
of Zig's `comptime`, but every error is a Rig diagnostic, at the
parameter or the call, never one from inside the generated code.

## Calling a `T`'s methods

A body calls a method on a `T` through a bound that names it: an API,
a set of methods a type provides, which the next journey declares at
length:

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

obj Circle: Shape
  r: Float

  fun area(?@) -> Float
    3.14159 * @r * @r

fun total_area[T: Shape](shapes: []T) -> Float
  t = 0.0
  for s in shapes
    t += s.area()
  t

sub main()
  print(total_area([Square(side: 2.0), Square(side: 3.0)]), total_area([Circle(r: 1.0)]))
```

```output
13.0 3.14159
```

`s.area()` calls the `area` each instance's type gives `Shape`. The
call is a direct call in each instance, as if written by hand. Without
the bound, the error names the API to write, or says to declare one:

```rig reject
api Shape
  fun area(?@) -> Float

fun total_area[T](shapes: []T) -> Float
  t = 0.0
  for s in shapes
    t += s.area()
  t

sub main()
  print(1)
```

```error
`fun total_area[T]` calls `area` on a `T`, which a generic does through a bound: write `[T: Shape]`
```

Which API, you choose: every type the function is called with must
then provide it. A bound may name several, and built-in ones beside
them, `[T: Shape + Print]`.

## A failure as a parameter

A helper that runs a function it is given fails however that function
fails. Its error set is a parameter, `E`, written after `!`:

```rig
use std.text

error Config
  missing
  not_a_number

fun value_of(line: ?String) -> Int!Config
  c = text.cut(line, "=") ?? return Config.missing
  text.parse_int(c.after.trim()) catch return Config.not_a_number

fun width(line: ?String) -> Int!
  return Config.missing if line.len == 0
  line.len

fun sum[E](lines: []?String, f: ?fun(?String) -> Int!E) -> Int!E
  n = 0
  for line in lines
    n += f(line)!
  n

sub main()
  for lines in [["a = 1", "b = 2"], ["a = 1", "b"]]
    v = sum(lines, value_of) catch |e|
      match e
        .missing => -1
        .not_a_number => -2
    print(v)
  print(sum(["ab", "cde"], width) catch -1)
```

```output
3
-1
5
```

`f: ?fun(?String) -> Int!E` is a view of a function that fails with
the set `E`. `sum(lines, value_of)` binds `E` to `Config`, so its
`match` names both members and needs no `_`, as journey 03 showed for a
declared set. `sum(..., width)` binds `E` to `error`, any error. In the
body, `!` passes on only `E`.

## Folding with `reduce`

Many generic loops walk a list and carry one value along. `reduce`
writes that loop: `xs.reduce(start, f)` passes the running value,
`start` first, and each element to `f`, and keeps what `f` gives:

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

obj Circle: Shape
  r: Float

  fun area(?@) -> Float
    3.14159 * @r * @r

fun total_area[T: Shape](shapes: []T) -> Float
  shapes.reduce(0.0, |sum, s| sum + s.area())

fun largest[T: Ord + Copy](xs: []T, first: T) -> T
  xs.reduce(first, |best, x| x if x > best else best)

sub main()
  print(total_area([Square(side: 2.0), Square(side: 3.0)]), total_area([Circle(r: 1.0)]))
  print(largest([3, 9, 4], 0), largest(["fig", "pear", "apple"], ""))
  words = ["generic", "once", "many"]
  print(words.reduce(0, |n, w| n + w.len))
```

```output
13.0 3.14159
9 pear
15
```

`total_area` is the loop from before, in one line. Each element is
passed to the closure as a read view, so `reduce` never copies one, and
`s.area()` reaches each instance's own method through `Shape`. `largest` is this
chapter's first function, in one line too: `x` is a `?T`, and the bound
`Copy` lets the closure hand back a `T` copied out of it. `reduce` works
on a slice, an array, or a `List`, and an empty one gives `start`.

The running value moves through each call, so it may own what it
holds, such as a `String` built up a piece at a time. A closure written
at the call is inlined in a release build, so the loop costs what the
loop written out costs.

When the closure can fail, so can `reduce`, and its call says what
happens to the failure:

```rig
use std.text

fun total(lines: []?String) -> Int!
  lines.reduce(0, |sum, l| sum + text.parse_int(l)!)!

sub main()
  print(total(["1", "2", "3"])!)
  print(total(["1", "x", "3"]) catch -1)
```

```output
6
-1
```

The first failure ends the fold, and `!` after `reduce` passes it up.

## The whole idea, on one table

| You write | It means |
|---|---|
| `fun largest[T: Ord + Copy](xs: []T)` | one body; its bounds name what it does with a `T`, and each call must provide them |
| `fun pick[T](a: T, b: T, first: Bool)` | no bound: the body only moves a `T` |
| `largest[U8](...)` | the type named; otherwise it is inferred from the arguments |
| `obj Recent[T: Copy, n: Int]` | a value known when compiling, part of the type |
| `fun slots[n: Int] -> Int`, `slots[3]` | a function the compiler runs; its value is a constant |
| `s.area()` on a `T: Shape` | the method the instance's type gives the API, a direct call |
| `fun sum[E](f: ?fun() -> Int!E) -> Int!E` | an error set as a parameter |
| `xs.reduce(start, f)` | a fold over a slice, an array, or a List, inlined in a release build |

**A generic body is written once, and its bounds say what every type it
meets must do.**

## What is not there yet

A value parameter of a generic type or function is an integer, and a
compile-time function cannot yet be called with one: `[slots[n]]T`
inside a generic body, text parameters, and objects are on the
[roadmap](../ROADMAP.md).

## Where to go next

- [Many types, one contract](08-apis.md) is the next journey: APIs of
  a program's own, and values of many types in one list.
- [SPEC, Generic types](../../SPEC.md#generic-types),
  [Generic functions](../../SPEC.md#generic-functions), and
  [Generic bodies](../../SPEC.md#generic-bodies) state the rules for
  instances and inference, [Bounds](../../SPEC.md#bounds) every
  built-in API, and [Generic sets](../../SPEC.md#generic-sets) a set
  as a parameter.
- [DESIGN, Per-instance checking](../DESIGN.md#per-instance-checking-bounds-and-apis)
  gives the reasons for bounds on every generic.
- [STD, reduce](../STD.md#reduce) and a List's sorts show the generic
  functions the standard library offers.
