# Safety advisory: a labeled loop at the end of a body can return a view of a local

**Published:** 2026-12-22. **Affects:** Rig @@FROM1@@ through 0.7.6. **Fixed
in:** 0.7.7. **Severity:** memory safety. An accepted program can read memory
that is no longer valid.

## What is wrong

Rig's ownership rules (CORE §2, §3) forbid a view from outliving what it
views. The compiler did not check the values that `break $label` gives when
a **labeled** `loop` is the last line of a body, so its value is the body's:

```
fun f(n: Int) -> ?String
  b = String("...")
  $out: loop
    break $out ?b        # accepted; the view points into `b`, which ends here
```

- **Affected:** the last line of a function, a method, or a closure; a view
  of a local, for reading or writing, or an object that holds one.
- **What happens:** the caller reads freed memory. The sanitizer stops the
  program ("use of freed memory").

## Not affected

- A `loop` with no label, which is checked as it should be.
- `return $out: loop`, and a loop bound to a name first.
- A labeled loop at the end of an `if` branch or a `match` arm.
- A labeled loop whose `break`s give owners, plain data, or views of the
  caller's values.

Rig's own code (std, examples, bench) and Trig have no instance.

## What to do

Upgrade to 0.7.7. The compiler then rejects every such program: "cannot
return a view of `b`, which belongs to this function". Until then, write
`return` before the labeled loop, and the compiler checks its values.

## How it was found

By testing a new feature's programs with the sanitizer on. A generated set
of 2,655 programs then covered the places a labeled loop can stand and the
values it can give. 0.7.6 accepted 677 unsafe ones. 0.7.7 accepts none of
them, and its nine new rejection tests are permanent.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
