# Safety advisory: a view of a loop over a temporary can outlive it

**Published:** 2026-12-19. **Affects:** Rig 0.7.2 through 0.7.5. **Fixed
in:** 0.7.6 (PR #1594). **Severity:** memory safety. An accepted program can
read memory that is no longer valid and print wrong values.

## What is wrong

Rig's ownership rules (CORE §2, §3) forbid a view from outliving what it
views. The compiler breaks that rule for one shape. A read `for` loop walks
an array that is part of a value the loop's header makes, and a view of the
loop variable then leaves the loop:

```
for x in ?mk(v).arr      # mk(v) is made by the header and dies with the loop
  if x.a == v + 1
    return ?x            # accepted; the view points into mk(v)'s storage
```

The same holds when the view is returned as a field, stored in a field or a
list, passed to a `!` parameter that keeps it, or kept in a name and used
after the loop.

- **Affected:** a concrete element type in 0.7.5, and a generic one
  (`[T: Copy]`) in 0.7.2 through 0.7.5.
- **What happens:** the compiled program reads the temporary's storage after
  it is gone. Debug and `--release` builds printed wrong values. The
  sanitizer did not report it, because the storage is on the stack.

## Not affected

- `match`, `if … as`, `matches`, and `while … as` headers.
- A loop over a name (`for x in ?xs`).
- An array stored on the heap (a `List` field), which is already rejected.
- A view used only inside the loop.
- Copying the element out (`k = x` of plain data, or `+x`).

Rig's own code (std, examples, bench) and Trig have no instance.

## What to do

Upgrade to 0.7.6 when it ships. The compiler then rejects every such
program: "cannot return a view of `mk(v)`, which belongs to this function".
Until then, either:

- **copy instead of view:** `return x` or `k = x` for plain data, `+x` to
  clone; or
- **bind the value to a name first,** so the compiler checks its lifetime:
  `m = mk(v)` / `for x in ?m.arr`.

## How it was found

The reference ownership checker (`bin/rig-oracle`) rejected the programs
that the compiler accepted. A sweep then ran 160 programs: every loop and
match header, with eight ways a view can leave. It found 19 unsafe programs
the compiler accepted, and 12 of them printed wrong values. The fix makes all 19
permanent tests, on which the compiler and the reference checker must agree.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.

See also the second advisory published the same day:
[a generic function can return a view its signature doesn't name](2026-12-19-generic-view-source.md).
