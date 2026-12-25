# Safety advisory: after `t = <t`, a program can read what `t` viewed once it is gone

**Published:** 2026-12-25. **Affects:** Rig 0.4.0 through 0.7.13. 0.3.0 is not affected.
**Fixed in:** 0.7.14. **Severity:** memory safety. An accepted program, with no `raw`, can read
or write memory that was freed, and gives a wrong result with no message.

**Who needs to look:** whoever has a line that moves a name to itself, `t = <t`, where the name
is a view or a value that holds one. Such a line does nothing, so it is rare. We found
none in Trig, in loco, or in Rig's standard library, examples, and benchmarks. One test of Rig's
has it, and there it does no harm.

## What is wrong

What a view sees may not change while the view is still used. `t = <t` uses `t`: it reads the old
value, then stores it again. The compiler took the two in the wrong order, as if `t` first got a new
value. So the old `t` counted as unused before the line, and what it views could be changed,
replaced, moved, or dropped there.

**A text, replaced while a view of it lives:**

```
sub main()
  s = String("a long enough text ", 1, " to be kept on the heap")
  t = ?s
  s = String("another long enough text ", 2, " for the heap")
  t = <t
  print(t)
```

`t` views the first text, which the fourth line frees. `print(t)` then reads freed memory. In our runs
the first bytes of the text were lost, and no error was given. Without the line `t = <t` the compiler refuses
the program, rightly: "cannot reassign `s` while a read view of it is still in use".

**A List that grows through a write view, while a slice of it lives:**

```
sub main()
  xs = List([5, 6])
  w = !xs
  p = ?xs[0..]
  w = <w
  for i in 0..100000
    !w.push(i)
  print(p[0], p[1])
```

`w = <w` hides that `w` is still used, so `p` may view the List beside it. The List grows, its elements
move, and `p` reads their old place. In our runs this printed `0 6`.

**The forms of the line.** Each of these does harm:

- `t = <t`, also in brackets, `t = (<t)`, or with its type written, `t: ?String = <t`;
- the line twice in a row;
- the line in a branch of an `if`, in an arm of a `match`, or in a loop, if every path from the change to a later use of `t` passes the line first. So it does harm where the change and the line are in the same
  branch, where every branch has the line or gives `t` another value, and where `t` is used only inside, after the line:

```
sub main()
  xs = List([5, 6])
  k = xs.len
  p = ?xs[0..]
  for i in 0..100000
    !xs.push(i)
  if k == 2
    p = <p
    print(p[0], p[1])
```

**The names.** Each of these does harm:

- a slice, a view of a text, and a view of an element;
- a write view: of a value, or of an element;
- an optional view;
- an array, an object, or an enum that holds a view, at any depth.

**Who changes the value** makes no difference: a call, an assignment, a move, a drop, the end of a block that the viewed value was declared in, or an
earlier round of a loop.

## Not affected

The compiler always counted the old value as used in these:

- a line with the move inside a call or a larger value: `t = f(<t)`, `t = <t if c else u`, `t = <t ?? u`, or a `match` that gives the value;
- the line in a branch or a loop, where a path from the change to a later use of `t` goes round the line: a change, then `t = <t if c`, then `print(t)`;
- a move by way of a second name, `u = <t` and `t = <u`;
- `t = t`, `t = ?t`, `w = !w`;
- a field or an element: `b.r = <b.r`;
- a List of views, a closure, and a task.

A value that is no view, and holds none, has nothing to lose: `s = <s` of a `String` is safe.

## How to find it in your code

This finds a name moved to itself, wherever the statement stands on its line:

```sh
grep -rnE '(^|[^A-Za-z0-9_.@])([A-Za-z_][A-Za-z0-9_]*)( *:[^=]*)? *= *[( ]*<\2([ )]|$)' --include='*.rig' .
```

It also shows some lines that are not affected, such as `new x = <x`. It doesn't find a statement that is written over two lines.

## What to do

**Upgrade to 0.7.14** and build again. It refuses the affected programs, and the error says which value is still viewed.

**Or delete the line.** The program does the same without it, and every affected release then checks it rightly. If it is refused, it has the fault: take the view again
after the change, or use it for the last time before.

```
sub main()
  s = String("a long enough text ", 1, " to be kept on the heap")
  t = ?s
  print(t)
  s = String("another long enough text ", 2, " for the heap")
  t = ?s
  print(t)
```

```
sub main()
  xs = List([5, 6])
  w = !xs
  for i in 0..100000
    !w.push(i)
  p = ?xs[0..]
  print(p[0], p[1])
```

If a branch of an `if` or an arm of a `match` has nothing else, write what the branch is for, or leave the branch out.

## How it was found, and what we did

We found it ourselves on 2026-12-25, after 0.7.13, with programs that a generator writes at random, each checked by the compiler and by the reference checker, our second, independent one. The
reference refused programs that the compiler took. Nobody reported it to us, and we know of no program outside our tests that has it.

The fault came with a change of 2026-11-26, when the compiler began to find a view's last use by the order in which a program runs. The rule that a store finds its place before
it reads a plain value is right for a field or an element. For a name it is wrong. Now a name takes its new value after that value is read.

We checked the mend against programs written for it:

- Of 924 generated programs that must be refused, 0.7.13 accepts 73, and the mended compiler none. Of the 273 programs beside them that may be accepted, 0.7.13 accepts 181, and the mended compiler accepts every one of these.
- In 3,000 random programs, 0.7.13 accepts 243 that the reference refuses, and 88 of them went wrong in our runs. The mended compiler accepts one of the 243. That one is right, and the reference is too strict there.
- 32,609 other programs get the same answers, the same messages, and the same Zig from 0.7.13 and from the mended compiler. Of 155,041 older test programs of ours, 0.7.13 accepts 89,381, and the mended compiler accepts the same.

The tests that came with the mend fail without it.

A clean sanitizer run is evidence of successful execution under the conditions tested. It is never proof of memory safety.

## Which releases

| Release | Affected | How we know |
|---|---|---|
| 0.3.0 | no | built from its tag; it refuses the programs |
| 0.4.0 through 0.7.13 | yes | each built from its tag, and the programs above run on Linux (x86-64), with the sanitizer, without it, and with `--release`; 0.7.13 on macOS (arm64) too |
| before 0.3.0 | no, by reading | the fault came in after 0.3.0: the commit before the change refuses the programs, and the change accepts them; both were built and run |

Before 0.7.0 `append` is called `add`; the two programs above use neither. The published binaries were not run.
