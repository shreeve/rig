# Safety advisory: which ways out of a function fail, in 0.7.11 and earlier

The compiler mistook which ways out of a function fail. This has two results, and they are not equally grave.

**Freed memory (parts 1 to 4).** The harm that we found takes a function that does all three of these. If you are in doubt, upgrade.
- It has an `errdefer` whose body assigns to a name as a whole, on its line, in its block, or under an `if` there: `errdefer v = "failed"`.
- A `defer` written before it uses that name when the function ends, `defer print(v)`, or, in part 4, uses a view of what the name held.
- On some way out, what the `defer` uses is no longer good by then: it views what was freed (parts 1, 2, and 4), or its value was
  moved away (part 3).

An `errdefer` that only calls or prints, `errdefer print("failed")`, is right. So is one that assigns a number or a `Bool`.

**A failure reported as success (part 5).** Upgrade if you have a function that gives an optional error, `(E?)!`, and that fails with
`return e`. The caller gets the error as a good result, and its `catch` does not run. No `errdefer` is needed for that. By itself it is
a wrong result, and harms no memory. Together with an `errdefer` as above, it reads freed memory too.

**To find yours, parts 1 to 3:** search for `errdefer`, and look at those whose body has an assignment, on the same line or in the block below it.
For each, take the `errdefer` out and run `rig check` on 0.7.11. If the compiler now refuses the function, it is one of these:
without the `errdefer`, it sees what the way that succeeds does. Of the 15 forms we tried, it refused all 15.

**Parts 4 and 5:** search for functions whose type ends in `?)!`, and look at those where the type before the `?` is an error set,
a union of them, or `error`. For part 4, look at a last line that is an error, and write `return` before it: 0.7.11 then refused all three
forms we tried. For part 5, look at each `return` of an error; `rig check` does not help there.

**Published:** 2026-12-24. **Affects:** every release, 0.1.0 through 0.7.11:

| Part | Releases |
|---|---|
| 1. A `return` that may fail or succeed | 0.1.0 through 0.7.11 |
| 2. A `return` that cannot fail, or `x?` | 0.4.0 through 0.7.11 |
| 3. A name whose value was moved away | 0.1.0 through 0.7.11 |
| 4. A last value that is an error | 0.2.0 through 0.7.11 |
| 5. A failure reported as success | 0.3.0 through 0.7.11 |

**Fixed in:** 0.7.12. **Severity:** memory safety. The compiler accepts a program, with no `raw`, that reads memory that was
freed, or writes to it. No task is needed. Part 5 alone: a wrong result.

0.7.12 also fixes [a hole in tasks that write](2026-12-24-task-that-writes.md) and [one in generic functions](2026-12-24-item-that-is-a-write-view.md).

## What is wrong

An `errdefer` runs only when the function fails. In parts 1 to 3, the compiler counted its body on ways out that do not fail, so it took the
assignment for done, and what the name held before for gone. In part 4 it is the other way round.

### 1. A `return` that may fail or succeed

```
error Bad
  no

fun f(ok: Bool) -> Int!
  a = String("the first text, long enough for the heap ", 1)
  v: ?String = "nothing yet"
  defer print(v)
  defer a = String("another text")
  v = ?a[..]
  errdefer v = "failed"
  return 1 if ok else Bad.no

sub main()
  print(f(true) catch -1)
```

`f(true)` succeeds, so the `errdefer` does not run, and `v` still views the first text. The second `defer` frees that text.
Then the first prints `v`. The compiler had `v = "failed"` in its account, and accepted it.

With the sanitizer, 0.7.11 stops with "use of freed memory". **Without it nothing is said, in a debug build or with `--release`:** both
print the text with its first eight bytes zero, and end with 0.

The same happens with `return match ...`, where one arm gives an error.

### 2. A `return` that cannot fail

```
error Bad
  no

fun f(ok: Bool) -> Int!
  return Bad.no if not ok
  a = String("the first text, long enough for the heap ", 1)
  v: ?String = "nothing yet"
  defer print(v)
  v = ?a[..]
  errdefer v = "failed"
  <a
  return 1

sub main()
  print(f(true) catch -1)
```

`<a` frees the text, and `return 1` always succeeds. The result is the same as in part 1. So it is with `return eat(<a)`, with a `return`
inside a loop, and with `eat(<a) + o?`, where `o?` leaves because `o` is `none`.

Both parts are also reached with an `errdefer` block, in a closure, with `errdefer v = none`, and where `v` is an object with a view in
it and the whole object is assigned.

### 3. A name whose value was moved away

```
error Bad
  no

sub eat(s: String)
  print("eat", s.len)

fun f(ok: Bool) -> Int!
  a = String("the first text, long enough for the heap ", 1)
  defer print(a)
  errdefer a = String("failed")
  eat(<a)
  return 1 if ok else Bad.no

sub main()
  print(f(true) catch -1)
```

`eat` takes the text and frees it. Only the `errdefer` gives `a` a new one, and it does not run. The first line of the output is `eat 42`,
then the same as in part 1. If the `defer` changes the name, `defer !a.append(...)`, the program writes to a text that is freed, or that
another name owns now. A debug build can then stop with "double free or free of memory"; with `--release` nothing is said.

This part needs a `return` that may fail or succeed. With `return 1`, `return eat(<a)`, or `o?`, 0.7.11 refuses it.

These were refused already: a function whose last line is the value, `1`, with no `return`; and an `errdefer` that assigns one
field, `errdefer log.text = "failed"`.

### 4. A last value that is an error, where the function gives an optional error

```
error Bad
  no

fun f() -> (Bad?)!
  a = String("the first text, long enough for the heap ", 1)
  v = ?a[..]
  defer print(v)
  errdefer a = String("none")
  Bad.no

sub main()
  r = f() catch |e|
    print("failed:", e)
    return
  print("gave:", r)
```

`f` can give a `Bad` as a good result, and the compiler took the last line, `Bad.no`, for one. The program that it wrote fails there instead. So the
`errdefer` runs, which the compiler had not counted, and frees the text that `v` views. The output is the text with its first eight bytes zero, then
`failed: Bad.no`.

This part needs a member of an error set in which no member has a payload. The function's type may be `(error?)!` too. With `return Bad.no` on the last line, 0.7.11 refuses the
program.

### 5. A failure reported as success

The most ordinary form passes on an error that was caught:

```
error Bad
  no

fun num() -> Int!
  return Bad.no

fun f() -> (error?)!
  n = num() catch |e| return e
  print(n)
  none

sub main()
  r = f() catch |e|
    print("failed:", e)
    return
  print("gave:", r)
```

`return e` fails: a function that can fail does so by returning an error. This program prints `gave: Bad.no`. **The failure is lost, with no message,
in a debug build and with `--release`.** So it is with an error that has a payload:

```
error Big
  small
  held(n: Int)

fun f() -> (Big?)!
  return Big.held(2)

sub main()
  r = f() catch |e|
    print("failed:", e)
    return
  print("gave:", r)
```

It takes a function that gives an optional error, `(E?)!`, and a `return` of an error of one of these types: `error`; a set in which some member has a
payload (`Big.small` too); a union that holds such a set. With a set in which no member has one, `return Bad.no` is right, also in a `(error?)!`.
So is every `return` of an error in a function that gives anything else, `Int!`, and in a generic function.

The compiler does count these as failing. So with `errdefer v = "failed"` as in part 1 and `return Big.held(2)`, it takes `v` for assigned, the `errdefer`
does not run, and `v` is read after its text was freed.

0.7.12 refuses the programs of parts 1 to 4:

- the first: ``cannot reassign `a` while a read view of it is still in use``;
- the second: ``cannot drop `a` while a read view of it is still in use``;
- the third: ``use of `a` after move``;
- the fourth: ``an error value meets `Bad?!` only as the operand of `return`: write `return Bad.no`; to give it as the result, hold it first, `x: Bad? = Bad.no` ``.
  The SPEC said so all along, and 0.7.11 refused it for every other `T!`.

Both programs of part 5 build, and fail as they are written: `failed: Bad.no` and `failed: Big.held(n: 2)`.

**Also refused, though they did what they say,** in a function that gives a `(Bad?)!`: a bare `.no`, as the last value or in `return .no`, for which write `return Bad.no`; `return w ?? Bad.no` with
a `w: Bad?`, for which write `e = w ?? Bad.no`, then `return e`; and `return e` with an `e: ?Bad`, for which write `return +e`. Every other `T!` refused these forms already. We held
121,562 programs of ours against the compiler before this mend: each has the same answer, and the same emitted Zig.

**Also refused, though safe,** in parts 1 to 3: a value that is moved only where the `return` fails, `return 1 if ok else gone(<a)`, with an `errdefer v = "failed"` as above. Both ways out are held to that move.
Write the two apart, `if ok` with `return 1`, and then `return gone(<a)`. Of 482,328 generated programs, 76 are newly refused though safe, all of this form.
There may be others.

## What to do

Upgrade to 0.7.12 and build again. In a program it rejects, write what follows below;
[MIGRATING-0.7](../MIGRATING-0.7.md#from-0711-to-0712) has both ways.

If you can't upgrade yet, there are two ways. Let the name own its text, not view it:

```
fun f(ok: Bool) -> Int!
  a = String("the first text, long enough for the heap ", 1)
  v = String("nothing yet")
  defer print(v)
  defer a = String("another text")
  v = String(a)
  errdefer v = String("failed")
  return 1 if ok else Bad.no
```

Or let the `errdefer` set a flag, and use the view before the end:

```
fun f(ok: Bool) -> Int!
  a = String("the first text, long enough for the heap ", 1)
  failed = false
  defer print("failed" if failed else "done")
  defer a = String("another text")
  v = ?a[..]
  print(v)
  errdefer failed = true
  return 1 if ok else Bad.no
```

For part 3, print a copy that you make before the move, `told = String(a)`, or set a flag in the same way.

For part 4, say which you mean: `return Bad.no` to fail, or, to give the error as a good result, its type:

```
  e: Bad? = Bad.no
  e
```

For part 5, let another function fail, and pass its error on with `!`:

```
error Big
  small
  held(n: Int)

sub fails()!
  return Big.held(2)

fun f() -> (Big?)!
  fails()!
  none

sub main()
  r = f() catch |e|
    print("failed:", e)
    return
  print("gave:", r)
```

It prints `failed: Big.held(n: 2)`. In place of `catch |e| return e`, write `num()!`, which does the same and is right.

The two ways for part 1, the same changes to the programs of parts 2 and 3, and the ways for parts 4 and 5 run clean with the sanitizer in 0.7.5 through 0.7.11, where `f` succeeds and
where it fails (parts 1 to 3). In 0.1.0 through 0.7.4
we ran the ways for parts 1 to 3. The copy is accepted and runs clean in each of them; 0.1.0 through 0.3.0 refuse some of the others. No program of these
that a release accepts does harm. The ways for parts 4 and 5 were not run there.

## How it was found, and what we did

We found it on 2026-12-24, while planning `errdefer <u` for 0.7.13, by asking what the compiler takes an `errdefer` to have done on
each way out. It now keeps three answers for a `return`: it fails, it does not, or it may do either. Where it may do either, both ways
are checked, each on its own. An error value is never the result of a `(E?)!`: returned, it is the failure. The reference checker, which we test the compiler against, had this
right: it refuses the programs of parts 1 to 3. No test had asked. Of the 482,328 programs, the compiler before the mend
wrongly took 7,998 for right, each for a way out that succeeds. We ran 63 of them, and all 63 did harm. Four new tests ask now, one of them with 63 functions that must be refused; all four fail with the compiler
before the mend. That is evidence, not proof.

## Which releases

We built all 35 releases, 0.1.0 through 0.7.11, each from its tag, and ran the programs on Linux (x86-64), with the sanitizer and with `--release`. In the older ones
the programs were put into the words of the release. The table at the top is what came out. A program that writes to freed memory, as in part 3, was run
from 0.7.0 on. In 0.1.0 through 0.3.0 the program of part 2 is refused. In every 0.1 release the way out of part 4 was wrong too, but the program that does harm is refused.
The published binaries were not run. On macOS (arm64) we ran the programs of all five parts on 0.7.11, with the same result.
