# Safety advisory: a temporary's `drop` body can read memory that is no longer valid

**Published:** 2026-12-22. **Affects:** every release tested, Rig 0.3.0 through 0.7.7. **Fixed
in:** 0.7.8. **Severity:** memory safety. An accepted program can read memory
that is no longer valid.

Tested: 0.3.0, 0.6.0, and 0.7.0 through 0.7.7. 0.4 and 0.5 were not tested;
assume they are affected too.

## What is wrong

A value made and used within a statement is dropped where the statement ends,
the last made first (CORE §3). Its `drop` body may read what it views, so what
it views must last until then. In two places the compiler did not check that:

- for a temporary made in a part of a statement that runs only sometimes, whose
  views it forgot where the part ends;
- for a temporary in the last value of a function or a closure, where what it
  views has nothing to drop.

Below, `!mkh().keep(v)` makes an object, stores the view `v` in it, and
the object's `drop` body reads that view.

```
print(yes(k) and !mkh().keep(?mk(1).t) > 0)            # `mk(1)` is dropped before `mkh()`
print(o ?? !mkh().keep(?x.t), eat(<x))                 # `x` is moved while `mkh()` views it
print(o ?? !mkh().keep(?x.t), change(!x))              # or changed
print(!mkh().keep(?v.t) if first() as v else 0)        # `v` ends with the part, `mkh()` later

fun last() -> Int
  both(!mkk().keep(?mkp(3)), 0)                        # `mkp(3)`, plain data, ends before `mkk()`
```

- **Affected parts:** the right side of `and`, `or`, and `??`; either value of a
  one-line `if`, with or without `as`; a one-line `catch` handler, whose error
  can also be what is viewed. In any statement.
- **The last value of a function or a closure**, with no such part: affected
  where the viewed temporary has nothing to drop.
- **Affected values:** one whose `drop` body reads a view it holds: stored
  through a method or function whose signature says `keeps`, or, where the
  part binds a name (`if ... as v`, `catch |err|`), also a call's result
  (`hold(?v.t)`). Lists, Maps, optionals, boxes, and shared handles of such a value too.
- **What happens:** the `drop` body reads a value that was moved, changed,
  or freed. With the sanitizer on, a read of freed memory stops the program.
- **Where the sanitizer does not help:** a viewed value with nothing to drop
  (plain data, as `mkp(3)` above) is not freed; its storage ends. The `drop`
  body then reads whatever is in that storage, and the sanitizer does not report it:
  the program goes on with wrong values. This is every case of the last-value
  form, and the first form where what is viewed is plain data.

## Not affected

- A value whose type has no `drop` body that reads a view.
- The indented forms of `if` and `catch`, whose lines are statements of their own.
- A condition (`if a and b`, `while a and b`) and a `match` guard, where nothing
  later in the statement can move the value; a temporary viewed by an
  older one in the same condition is affected.
- A move or change in the next statement.

Rig's own code (std, examples, bench) and Trig have no instance: all of it
compiles with the fix.

## What to do

Upgrade to 0.7.8. The compiler then rejects every such program, and its error
says which value goes too soon. Bind the value to a name first, or write the part as an
indented block and bind the holder to a name in it:

```
n = if first() as v
  h = mkh()
  !h.keep(?v.t)
else
  0
```

Until then, write those forms yourself.

0.7.8 also fixes [two other holes](2026-12-22-deferred-and-moved.md), in
deferred code and in values moved on some paths only.

## How it was found

By reviewing a change to how the compiler orders temporaries, with the sanitizer on.
19,609 generated programs then covered the parts, statements, and holders.
The fixed compiler rejects 9,014 of them, and accepts 10,595. Every accepted
one was run with the sanitizer on, and none had a fault; one, which loops
forever by its own logic, was stopped after 300 seconds. For 8,221 of them the
values were checked too, by a check in the `drop` body or in the text it
printed, and none was wrong. The other 2,374 only ran. The reference ownership
checker missed one form (the names a part binds), and was corrected for that
one. It still accepts two chained forms that the compiler rejects: a field read
through a view that a method returns, and a method's view of a branching value.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
