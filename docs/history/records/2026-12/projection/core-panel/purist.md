# CORE panel, 0.7.4: the core purist's revision

Role: core purist and spec author. Read: docs/CORE.md at lead073 (236252c0a), PROJECTION-spec.md with Q0-Q14,
proj-review/QUESTIONS.md, r074/projection/DECISION.md and NOTES.md, and the projection's test area
(projection worktree, test/rig/projection.rig.test, 34ccc34f8) and src/check/projection.zig's header.

## 0. The one idea, and why it is not an exception

CORE already says a bare read view copies (sentence 1), and that an existing read view is forwarded with no `?`
(sentence 4). A part of a read view grants nothing the view did not: whoever holds `p: ?P` may already read
`p.name` and may already keep `p` bare. So a part of a read view is **not a new view**. That is the whole
justification, and it lets the rule stand as one sentence with no exception list (§10).

Keeping rules then follow by one step of induction, which is also how B+ and the projection fit together:

> **A part is kept as its whole is.** A part of a read view that may be kept bare may be kept bare. A part of a
> view that needs a `?` (a header's name for use, a call's result given an owner bare) needs it too.

B+ fixes the roots (which header names are views, which are for use); the projection is the inductive step.
Q1 is the same step for call results. Nothing new decides where a value came from.

### The spec's proposed principle wording: reject "of an owned value"

The spec proposes "creating a retained read view **of an owned value**" are explicit. That phrase is not exactly
true: `p.name` with `p: ?P` *is* a view of an owned value (the caller's `P` owns the `String`), and it needs no
`?`; while `?w.name` with `w: !P` is a view of the same kind of value and does need one. The phrase does not
draw the line where the rule draws it, so the next sentence would read as an exception to it. The line is
**new view vs a part of an existing read view**. Keep the principle's first sentence as it is and add the rule
as the second.

## 1. Replacement passages

### 1a. The ownership principle (CORE line 46)

Old:

> **The ownership principle.** *Moving ownership, cloning an owned resource,
> granting write access, and creating a retained read view are explicit.
> Temporary reads may be implicit.* The first three are written `<x`, `+x`,
> and `!x`, and the fourth, a read view that is kept, `?x` (sentence 4).

New:

> **The ownership principle.** *Moving ownership, cloning an owned resource,
> granting write access, and creating a retained read view are explicit.
> A place reached through a read view is itself a read view. Temporary reads
> may be implicit.* The first three are written `<x`, `+x`, and `!x`, and the
> fourth, a read view that is kept, `?x` (sentence 4). A place reached through
> a read view creates nothing: its holder could already read it, so keeping
> it takes no `?`, as copying the view takes none.

### 1b. Sentence 1's body (line 191)

The bold headline "A bare name or place only reads." stays: a projected place only reads.

Old (first clause and the built list):

> It copies plain data and read
> views, and reads owners and handles in place; ...
> *(built:* copies, `return x`, ...

New:

> It copies plain data and read
> views, a place reached through a read view among them (sentence 4), and
> reads owners and handles in place; ...
> *(built:* copies, a place reached through a read view (`k = r.name` of an
> `r: ?R`), `return x`, ...

*(built)*: projection tests "a field kept in a binding", "a field of a read view parameter, returned".

### 1c. Sentence 4, the keep rule (line 373)

Old:

> **Write `?` to keep a view. Leave it out to use one.** A view is kept by a
> name, a field, or a `return`, and by a call, closure, or task that holds on
> to it; and a result that holds a view is kept the same way: `r = ?v`,
> `r = head(?v)`, `xs = ?b.all()`, `!p.watch(?t)`, `!xs.push(head(?v))`. An
> existing read view can be forwarded without another `?`: `return v` of a
> `v: ?T`. On plain data, ...

New:

> **Write `?` to keep a new view. Leave it out to use a view, or to keep one
> that exists.** A view is kept by a
> name, a field, or a `return`, and by a call, closure, or task that holds on
> to it; and a result that holds a view is kept the same way: `r = ?v`,
> `r = head(?v)`, `xs = ?b.all()`, `!p.watch(?t)`, `!xs.push(head(?v))`. An
> existing read view is forwarded without another `?`: `return v` of a
> `v: ?T`, and any place reached through one (below). On plain data, ...

(The rest of the paragraph is unchanged and stays true.)

### 1d. Sentence 4, new paragraph, placed between "Write `?` to keep..." and B+

> **A place reached through a read view is itself a read view. Plain data is
> still copied.** A field, element, or slice of a read view, or of a place
> reached through one, is reached through it, and so is a name a header binds
> from one; a handle or box on the way is read through, as `?` reads it (§4).
> Where such a place `x` is used as a value, it means exactly `?x`: the same
> checks, the same loans, the same code, so it views what that view views
> (sentence 7). It is kept as that view is: bare where the view may be kept
> bare, and with a `?` where the view needs one, on the part or where the view
> is made: with `rs` an owner, `k = first(rs).name` is rejected, and
> `k = first(?rs).name` and `k = ?first(rs).name` keep it. From an owner or a
> write view a kept view is new and takes its `?` (`k = ?o.name`,
> `k = ?w.name`); a read view held in a field or element exists wherever it is
> held (`k = w.r.name` with `r: ?R`). A part that copies is copied and keeps
> nothing (`n = r.n`), and no owner is made from a view: `s: String = r.name`
> is rejected, offering `+r.name`. A `?` written on such a place is legal and
> changes nothing. *(built)*

Examples, each a projection test today (they become ordinary CORE examples only when the switch is gone; see §4):

```rig
obj R
  name: String

fun first(r: ?R) -> ?String
  k = r.name
  k

sub main()
  rr = R(name: String("a!"))
  k = first(?rr)
  a = +k
  rr = R(name: String("b!"))
  print(a, rr.name)
```

```output
a! b!
```

```rig reject
obj R
  name: String

fun nm(r: ?R) -> ?String
  r.name

sub main()
  rr = R(name: String("a"))
  k = nm(?rr)
  rr = R(name: String("b"))
  print(k)
```

```error
while a read view of it is still in use
```

```rig reject
obj R
  name: String

fun first(rs: ?List[R]) -> ?R
  ?rs[0]

sub main()
  rs = List[R]()
  !rs.push(R(name: String("a")))
  k = first(rs).name
  print(k)
```

```error
`?first(rs).name`
```

Claim by claim:

| claim | status |
|---|---|
| field, index, slice of a `?` parameter, kept and returned | *(built)* tests 1, 2, 4 |
| `@` of a `?@` method; a part given to a call or as a method's self, kept (Q9) | *(built)* tests 5, 6 |
| header names over a projected place are views (`if as`, `match` payload, `for` over slice / Map / chain) | *(built)* tests 10, "a loop over a Map, a slice, and a chain" |
| loans are the view's: owner change and List clear rejected | *(built)* two `fail` cases |
| a view held in a field of an owner or write view starts (Q2), with that view's loans | *(built)* test 11, Map case (Q2) |
| from an owner / a write view, a kept view takes `?` | *(built)* two `fail` cases |
| `first(rs).name` rejected, offering `?first(rs).name` (Q1) | *(built)* |
| plain data copied (`Int`, plain object) | *(built)* |
| owner type expected: rejected, offers `+r.name` (Q11) | *(built)* three cases |
| generic `?T` body; `-> T` asks `[T: Copy]` | *(built)* |
| "means exactly `?x`: same code" | corpus zig.py only (34,370 pairs): **needs a suite test** (one `rig emit` pair, debug and `--release`) |
| `k = first(?rs).name` and `k = ?first(rs).name` both keep it | **needs a test** (trap `o_call_q_outer` is corpus only) |
| a handle or box on the way is read through (`p.h.name`, `h: *In` and `^In`; and `k = p.h` itself) | **needs a test**: none in the area |
| a `?` written on such a place is silent | corpus only: **needs a test** (no warning) |
| `r.o ?? "none"` keeps today's verdict (Q4) | **needs a test**; CORE need not say it (it follows from "means exactly `?x`", whose twin is rejected) |

### 1e. B+, the header rule (line 386)

Old:

> **When a header reads an owned value with no `?`, the names it binds are for
> use: to keep one, or a part of one, write the `?` there (`best = ?line`) or
> on the header (`for line in ?text.lines()`).** The header is a `for`, a
> `match`, a `matches`, or an `if` or `while ... as`. Both places make the same
> program. A header's `?` covers the views the header makes; a new view of an
> owned field takes its own (`b = ?p.name`), as one of a field of any `p: ?P`
> does. A value that is already a view, one read by `?`, held in a name, or
> found in what the header reads, gives its names as views, to forward bare.
> Plain data is copied, and needs no mark. No `?` keeps a value the header
> makes: a view of `mk().name` ends with the header that calls `mk`. *(built)*

New:

> **When a header reads an owned value with no `?`, the names it binds are for
> use: to keep one, or a part of one, write the `?` there (`best = ?line`,
> `b = ?p.name`) or on the header (`for line in ?text.lines()`,
> `for p in ?ps`).** The header is a `for`, a `match`, a `matches`, or an `if`
> or `while ... as`, and an owned value is an owner's or one a write view sees.
> Both places make the same program. A header that reads a read view, one
> read by `?`, held in a name, or found in what the header reads, binds read
> views, and a place reached through one is one too: `for p in ?ps` then
> `b = p.name` keeps it bare. Plain data is copied, and needs no mark. No `?`
> keeps a value the header makes: a view of `mk().name` ends with the header
> that calls `mk`. *(built)*

The deleted sentence ("a new view of an owned field takes its own ..., as one of a field of any `p: ?P` does") is
the one sentence the rule makes false. Its loss closes B+'s class 8: the header's `?` now covers parts, so "Both
places make the same program" holds for parts as it does for whole names.

Add one example under the existing `longest` example *(built: test 3)*:

```rig
obj R
  name: String

sub main()
  rs = List[R]()
  !rs.push(R(name: String("r0!")))
  !rs.push(R(name: String("r1!")))
  k: ?String = "q"
  for r in ?rs
    k = r.name
  print(k)
  !rs.clear()
```

```output
r1!
```

and one reject *(built: "a loop over an owner, bare, binds names for use"; the full text, which also offers the
header's `?` (Q10), **needs a test**)*:

```rig reject
obj R
  name: String

sub main()
  rs = List[R]()
  !rs.push(R(name: String("a")))
  k: ?String = "q"
  for r in rs
    k = r.name
  print(k)
```

```error
`?r.name`
```

The existing reject (`line` is for use ... `for line in ?body.lines()`) stays true unchanged.

### 1f. §5, the field bullets (line 1901)

Old:

> - `p.f` and `v[i]` read it (sentence 1);

New:

> - `p.f` and `v[i]` read it (sentence 1), and are a read view of it where
>   `p` or `v` is reached through a read view (sentence 4);

### 1g. §9, one classification per expression (line ~2656)

Old: "... of what it hands over: a place, a made value, a sigil's view, branches, or a jump ..."

New: "... of what it hands over: a place, a made value, a sigil's view (a place reached through a read view is
its `?x`), branches, or a jump ..."

This is the builder's design (each projected place is written as its `?x`, and every later pass sees only that),
so it is true and §9's "no pass decides them again by looking at syntax" stays true. *(built)*

## 2. What changes in section 2's ten sentences

- **No headline changes.** Sentence 1 ("A bare name or place only reads") stays true: a projected place is a read.
  Sentence 4's headline (`?x` makes a read view ... whichever the context expects) stays true. Still ten sentences;
  the rule lives in sentence 4 as a bold sub-paragraph, as B+ does.
- Sentence 1: its body names the projected place among the read views it copies (1b).
- Sentence 4: the keep paragraph's bold line becomes "Write `?` to keep a new view. Leave it out to use a view, or to
  keep one that exists." (1c); the new paragraph 1d; B+ revised (1e).
- Sentence 7: no text change. "A view reached through a read view that a value holds counts as that view" is exactly
  Q2. (Pre-existing, not the rule's: Q6 says today rejects `k = r.hv` then `rr = ...` where sentence 7 accepts it, so
  sentence 7 overclaims today for a copied view field. It is on the part 2 list; CORE should mark that case or the
  fix should land. Not made worse by the rule.)

## 3. B+ and the projection, read together

1. B+ decides the roots. A header that reads an owned value bare binds names *for use*; one that reads a read view
   or writes its `?` binds read views. The projection reads B+'s verdict on the name and does not override it
   (`headerViews` in the build; "a loop over an owner, bare" case).
2. The projection is the step: a part is kept as its whole is. So `for r in rs` / `k = r.name` still asks for a
   `?` (offering `?r.name` or `for r in ?rs`), and `for r in ?rs` / `k = r.name` is fine.
3. Q1 is the same step for a call's result: given an owner bare, the result is for use, and so are its parts.
   The two spellings B+ allows (at the keep or at the source) are the two Q1 allows: `?first(rs).name` or
   `first(?rs).name`. So Q1's "inconsistency" (that `?first(rs).name` is accepted) is B+'s "both places make the
   same program", not a hole. What would be inconsistent is `k = ?first(rs)` (the whole result) being rejected;
   **needs a test** to confirm it is accepted.
4. The only B+ text that contradicts the rule is the deleted sentence in 1e.

## 4. Concerns and asks

1. **§10, "Its rules follow the value's type, never where the value came from."** The rule's root test is by type
   (a value of a read view type), but "for use" is by spelling (was a `?` written on the way). That is B+'s, not new,
   and it decides only where a `?` is written, never a verdict, a loan, or code. Suggested clarity, if the panel
   wants §10 exactly true: "Its rules follow the value's type, never where the value came from; where a `?` must be
   written follows only whether the view it narrows needed one." Otherwise leave §10 and note B+ as the reading.
2. **The Cell exclusion is an exception CORE cannot derive.** The build skips a place whose value is a `Cell[T]`
   (`plainless`, Q5). Sentence 9 explains why nothing reaches *inside* a Cell, not why `s.c` itself is not a view.
   Ask: a test of `k = s.c` vs `k = ?s.c` (and `s.c.get()`) under the switch. If the twin is legal and sound, drop the
   exclusion; if `?s.c` is not legal, "means exactly `?x`" already covers it and CORE says nothing. Either way CORE
   should get no Cell clause.
3. **Handles on the way** (`p.h.name`, and `k = p.h` giving a `?In`) are in the rule and the build but in no test.
4. **Landing.** CORE's examples run without the switch. Either the CORE edit lands in the PR that makes the rule the
   default (preferred: one PR, examples ordinary), or it lands first marked *(planned)* with `rig pending` blocks.
   It must not land as *(built)* while the rule sits behind `RIG_PROJECTION=1`.
5. SPEC, SYNTAX and the welcome page need the same change after CORE; the teaching line "Write `?` to keep a view of
   an owner. A view of a view needs none." is fine for the welcome page but is not exact enough for CORE (a part of
   a call's result given an owner bare is "a view of a view" and needs a `?`).
