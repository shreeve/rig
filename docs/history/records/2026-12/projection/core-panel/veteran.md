# CORE panel: the read-view projection. The Rust and Swift veteran's revision

Role: Rust and Swift veteran. Read: CORE.md (lead073), PROJECTION-spec.md with Q0-Q14, QUESTIONS.md, DECISION.md, NOTES.md,
and the suite's area test/rig/projection.rig.test (projection worktree; its uncommitted one-pass work changes no test).
"(built)" below means the area covers it; "(corpus)" means only the spec-first corpus and traps do.

## 0. The one idea to teach

Rust users learn "one `&` where owned becomes borrowed; after that, reborrows are mostly free". Rig can now say the same thing
more honestly, in its own words:

> **A kept read view has a `?` between it and its owner.** The `?` is written (on the owner's place, a header, or a call's input)
> or it is in a type that holds the view (a `?T` parameter or field, `@` of a `?@` method). A place reached through a read view
> already has it.

This one sentence explains every case of the rule, including the two the panel was asked to make exact:

- `for p in ps` over an owner: nothing between `ps` and `p` has a `?`, so `p.name` has none; keeping it takes one.
- `first(rs).name` with `rs` an owner: nothing between `rs` and the result has a `?`; keeping it takes one, on `rs` or
  outside (`first(?rs).name`, `?first(rs).name`). This also makes Q1's "inconsistency" (`?first(rs).name` is accepted) consistent: the
  `?` stands between owner and kept view, just at the far end.
- `w: !P`: a `!` stands between, not a `?`; `k = w.name` takes `?w.name`. A view the write view's value *holds* (`w.r: ?R`) has its
  `?` in the field's type, so `w.r.name` needs none (Q2).
- A local handle `s = *mk()`: no `?` anywhere; `?s.name` (Q3).
- Plain data: no view at all; copied.

## 1. Replacement passages

### 1a. The ownership principle (CORE line ~47)

Old:
> *Moving ownership, cloning an owned resource, granting write access, and creating a retained read view are explicit.
> Temporary reads may be implicit.* The first three are written `<x`, `+x`, and `!x`, and the fourth, a read view that is
> kept, `?x` (sentence 4).

New:
> *Moving ownership, cloning an owned resource, granting write access, and keeping a read view of a place no read view
> reaches are explicit. A place reached through a read view is itself a read view. Temporary reads may be implicit.* The
> first three are written `<x`, `+x`, and `!x`, and the fourth `?x`, so a kept read view always has a `?` between it and its
> owner (sentence 4).

Why not the spec's "a retained read view of an owned value": `k = r.name` with `r: ?R` *is* a view of an owned value (the
caller's), so that wording reads as requiring the `?` the rule removes; and it says nothing of write views or handles.
"A place no read view reaches" is exact for owners, write views, handles, for-use names, and calls given those.

### 1b. Sentence 1 (line ~191)

Old:
> **1. A bare name or place only reads.** It copies plain data and read views, and reads owners and handles in place; ...

New:
> **1. A bare name or place only reads.** It copies plain data and read views, a place reached through a read view among
> them (sentence 4), and reads owners and handles in place; ...

Rest of sentence 1 unchanged. This is the smallest true change: `k = r.name` copies a read view, which never clones, writes,
drops, or moves. *(built: "a field kept in a binding")*

### 1c. Sentence 4, "Write `?` to keep a view" (line ~373)

Old (bold line and first sentences):
> **Write `?` to keep a view. Leave it out to use one.** A view is kept by a name, ... `!xs.push(head(?v))`. An existing
> read view can be forwarded without another `?`: `return v` of a `v: ?T`. On plain data, `?` creates a view instead of
> copying the value. Anywhere else a view is only used and needs no `?`: ... A `?` may be written for a use too, and no `?`
> lets a view outlive what it views. Every `!` is written, ...

New:
> **Write `?` to keep a view. Leave it out to use one, or to keep a part of a read view, which is one already.** A view is
> kept by a name, a field, or a `return`, and by a call, closure, or task that holds on to it; and a result that holds a view
> is kept the same way: `r = ?v`, `r = head(?v)`, `xs = ?b.all()`, `!p.watch(?t)`, `!xs.push(head(?v))`. A read view, and a
> place reached through one, is kept or forwarded with no other `?`: with `r: ?R`, `return r`, `return r.name`,
> `k = r.items[0]`, and `k = r.name.trim()` keep views of what `r` views, with `r`'s loans (sentence 7). Such a place `x`
> means exactly `?x`: the same verdict, the same loans, the same program. On plain data, `?` creates a view instead of
> copying the value; with no `?`, plain data is copied, through a view too (`n = r.n`). Anywhere else a view is only used and
> needs no `?`: an argument, a method's self, what `print` and `String` read, and a header's subject with every place a call
> there reads (`for line in body.lines()`), which is read-only while the loop walks it. A `?` may be written for a use too,
> and on a place a read view reaches; it changes nothing there. No `?` lets a view outlive what it views. Every `!` is
> written, so a held write view given bare where a read view goes is only read. *(built)*

New paragraph after it:
> **A kept read view has a `?` between it and its owner.** The `?` is written on the owner's place (`?o.name`), on a header
> (`for p in ?ps`), or on a call's input (`first(?rs)`), or it is in a type that holds the view: a `?T` parameter or field,
> `@` of a `?@` method, an element of a `List[?T]`. A place is reached through a read view when its path starts at a value
> that has that `?` and takes only fields, elements, and slices, reading through any handle on the way and never into a
> `Cell`'s value. A header over such a place binds read views, and a call returns one when every input its result may view
> (sentence 7) is one. Two values of a view type have no `?` yet, so nothing is reached through them:
>
> - a name a header binds when it reads an owner or a write view with no `?` (`for p in ps`, `if o as x`, `match e`,
>   `for k, v in m`, `for v in ps.reverse()`): it is for use (below);
> - a call's view result when an input it may view, self included, is given bare and is not a read view: an owner
>   (`first(rs)`, `rs.first()`), a handle, or a write view (`pass(w)`).
>
> A part of either is a place of the owner, and keeping it takes the `?`: `?p.name` or `for p in ?ps`; `first(?rs).name` or
> `?first(rs).name`. A value made in the statement has no owner to keep it: `pass(mk()).name` ends with its statement, `?`
> or not (§3). From a write view (`w: !P`, `@` of a `!@` method, the names of `match !e` and `for x in !xs`), a kept read view
> is new: it leaves the write view's place read-only while it lives, so it is written `?w.name`. A view the write view's
> value holds has its `?` in its type: with `w.r: ?R`, `k = w.r.name` needs none. Where `?x` is not legal, bare `x` keeps
> its old meaning, and where an owner type is expected, a part of a read view is an error that offers a clone, `+r.name`.
> *(built)*

Examples to add (run under the flag until adopted):

```rig
obj P
  name: String
  n: Int

fun name(p: ?P) -> ?String
  p.name

sub main()
  ps: List[P] = List()
  !ps.push(P(name: String("a"), n: 1))
  k: ?String = "none"
  for p in ?ps
    k = p.name
  n = ps[0].n
  print(name(?ps[0]), k, n)
```

```output
a a 1
```

```rig reject
obj P
  name: String

sub main()
  p = P(name: String("a"))
  k = p.name
  print(k)
```

```error
`?p.name`
```

```rig reject
obj R
  name: String

fun first(rs: ?List[R]) -> ?R
  rs[0]

sub main()
  rs: List[R] = List()
  !rs.push(R(name: String("a")))
  k = first(rs).name
  print(k)
```

```error
`?first(rs).name`
```

(Use the full message texts from the build; the area's `fail` cases match these substrings.)

### 1d. The header rule, B+ (line ~387)

Old:
> **When a header reads an owned value with no `?`, the names it binds are for use: to keep one, or a part of one, write the
> `?` there (`best = ?line`) or on the header (`for line in ?text.lines()`).** The header is a `for`, a `match`, a `matches`,
> or an `if` or `while ... as`. Both places make the same program. A header's `?` covers the views the header makes; a new
> view of an owned field takes its own (`b = ?p.name`), as one of a field of any `p: ?P` does. A value that is already a view,
> one read by `?`, held in a name, or found in what the header reads, gives its names as views, to forward bare. Plain data
> is copied, and needs no mark. No `?` keeps a value the header makes: a view of `mk().name` ends with the header that calls
> `mk`. *(built)*

New:
> **When a header reads an owner or a write view with no `?`, the names it binds are for use: to keep one, or a part of one,
> write the `?` there (`best = ?line`, `b = ?p.name`) or on the header (`for line in ?text.lines()`, `for p in ?ps`).** The
> header is a `for`, a `match`, a `matches`, or an `if` or `while ... as`. Both places make the same program. A name for use
> is the owner's place read in place under another name, not a read view, so its parts are not read views either
> (sentence 4). A header that reads a read view, one held in a name, found in what the header reads, or read by `?`, binds
> read views, and a place reached through one is one: after `for p in ?ps`, `b = p.name` keeps a view of `ps`. Plain data is
> copied, and needs no mark. No `?` keeps a value the header makes: a view of `mk().name` ends with the header that calls
> `mk`. *(built)*

The struck clause "a new view of an owned field takes its own (`b = ?p.name`), as one of a field of any `p: ?P` does" is the
one sentence in CORE the rule makes false; both of its halves flip.

### 1e. Sentence 7 (optional, one clause)

After "A view reached through a read view that a value holds counts as that view, not as a view of the holder." add:
"and is kept with no `?` (sentence 4)". Loans unchanged; this only ties Q2 to its loans.

### 1f. §10, "Its rules follow the value's type, never where the value came from" (see concern 1)

Proposed: "Its rules follow the value's type and the marks the program writes, never a guess at where a value came from."

## 2. Section 2's ten sentences

- Sentence 1: one clause (1b). Bare places still only read; one more kind of thing is copied as a read view.
- Sentence 4: the head stays ("`?x` makes a read view of the place `x`..."). The teaching line, its paragraph, the new
  "a `?` between" paragraph, and B+ change (1c, 1d).
- Sentence 7: unchanged in substance; optional clause (1e). Its loan rule for held views is exactly what Q2 relies on.
- Sentences 2, 3, 5, 6, 8, 9, 10: unchanged. The rule is spelling only; the loan check sees `?x`.

## 3. B+ and the projection, read together

They do not contradict, because they ask the same question: is there a `?` between the owner and this name?
B+ answers "no" for a header over an owner or write view with no `?`: its names are the owner's places read in place, so
keeping one, or a part of one, takes a `?`. The projection answers "yes" for a header over a read view, or one with its
`?` written: its names are read views, and their parts are read views. What changes in B+ is only class 8: a header's `?`
now covers the parts of its names, so `for p in ?ps` / `b = p.name` is legal, and `?p.name` and `for p in ?ps` become two
spellings of one program for parts as they already were for whole names. A for-use name's *type* is a view type, but it is
not a read view in the projection's sense; the CORE text must say so (1c's two bullets), or a reader will apply the rule to
`for p in ps` and be wrong.

## 4. The Rust and Swift view

**Rust.** `fn nm(r: &R) -> &String { r.name }` is E0507 ("cannot move out of `r.name`, which is behind a shared reference");
Rust wants `&r.name`. Rust is already inconsistent here: match ergonomics (default binding modes) make `match &opt { Some(x) => .. }`
bind `x: &T` with no `&`, and `for p in &ps` binds `p: &P`, yet `let k = p.name;` inside that loop is still E0507. Rig's rule is
match ergonomics extended to field paths, with one rule for both. Rig beats Rust's spelling in every common case: `r.name`,
`@items[i]` in a `?@` method (Rust: `&self.items[i]`), `for p in ?ps` / `k = p.name` (Rust: `&p.name`).

Where a Rust user is surprised:
1. From an owner, `k = rr.name` in Rust is a *partial move*; in Rig it is an error offering `?rr.name` or `+rr.name`. Good:
   no silent partial move, and the message names both meanings.
2. `for p in ps` in Rust *consumes* `ps`; in Rig it reads it in place, for use. Rust users will reach for `for p in ?ps`
   (their `&ps`), which is exactly the form that now makes `p.name` keepable. The habit lands on the right spelling.
3. From `&mut`, Rust writes `&w.name` to keep a shared reborrow, and Rig writes `?w.name`. Same shape. Rust's implicit
   `&mut T` to `&T` coercion at call sites matches Rig's "a held write view given bare where a read view goes is only read".
4. Lifetimes: `&r.name` with `r: &'a R` is `&'a String`, independent of the local `r`. Rig's sentence 7 gives the same:
   the kept part has `r`'s loans, so re-pointing `r` after is fine. No surprise.
5. Rust 2024 had to tighten match ergonomics because the binding mode became invisible. Rig's risk is the same: whether
   `k = x.name` keeps or errors depends on `x`'s kind, which the line does not show. The mitigation is that the only
   outcomes are "a view, with loans checked" or "an error naming the `?`": never a move, never a clone.

**Swift.** `let k = r.name` copies (CoW, a retain), and later mutation of the owner is fine. Swift has no stored borrowed
local short of `~Escapable` types and lifetime dependence (`Span`, `@lifetime(borrow r)`); its `borrowing` parameters and
`_read`/yielding accessors project a borrow through a property only for the length of one access. Rig's rule is Swift's
access projection made to last as long as a name uses it.

Where a Swift user is surprised:
1. `k = r.name` looks like Swift's copy but is a view: `rr = ...` later is rejected "while a read view ... is still in use".
   This is the biggest surprise for Swift users, and the price of never cloning implicitly. The error is at the change,
   names the view, and `+r.name` is the Swift meaning spelled out. CORE should say why bare cannot be a copy (1c: through a
   read view, a non-plain place cannot be moved or cloned with no mark, so the only thing it can be is what it already is).
2. A class instance (a Rig handle `*T`) is "already a reference" to a Swift user, but `s.name` from a local handle takes
   `?s.name` (Q3). A handle is a count, not a view. Worth one sentence in the handles section, not here.
3. Plain data behaves as Swift structs do: `pt = r.pos` copies. No surprise.

## 5. Claims and tests

(built), covered by test/rig/projection.rig.test: a part of a `?T` parameter returned and kept; owner changes after last
use; element of `for r in ?rs` kept and the List cleared (fail); index then field; slice of a field; `?@` self's field and
element; a projected place given to a call and as a self, kept; array of projected places; generic `?Box[T]` body;
`r.m.get(1) ?? "none"`; headers over projected places (`if r.o as v`, `match r.tk`); a view held in an owner's field (Q2);
a Map loop over a view held in a write view's field (Q2); plain data copied; a task given a projected place; clone of a
projected slice; owner (fail, `?rr.name`); write view (fail, `?w.name`); call given an owner (fail); local handle (fail);
temporary (fail); owner type expected offers `+` (fail, twice); header over owner bare (fail); chain over owner bare (fail);
loop over a call given an owner bare (fail); Map loops over an owner, an owner's field, a write view (fail); Map loop with
`?` on owner or over a view; `if ?ps.find(...) as v` then `v.name` kept.

(corpus) only, need a suite case before CORE marks them built:
1. A call given `?` keeps bare: `k = first(?rs).name` accepted. (Only the failing twin is in the suite.)
2. A call given a read view bare: `k = pass(r).name` with `r: ?R`.
3. A held view in an element: `vs: List[?R]`, `k = vs[0].name`; and in a write view's field as a value, `w: !W`,
   `k = w.r.name` (the suite has only a Map loop there).
4. `match ?e` with a payload's part kept bare.
5. `!@` method: `k = @name` rejected with `?@name`; `@items[i]` with `items: ?List[T]` kept bare.
6. A handle part-way through a read view (`r.h.name`, `h: *In`) kept bare.
7. Q5: another field of an object holding a `Cell`, kept bare.
8. Twin equality: one pair checked bare and with `?` side by side for output; same-Zig is corpus-only (zig.py), which is fine
   for the claim "the same program" but CORE should not say "the same Zig" without a suite check.
9. Q10: the for-use message offering the header's `?` for a part (`for p in ?ps`). Not built, as far as views.zig's diff
   shows (`reportKeptName` still offers only `?p.name` for an owned part). If it stays unbuilt, 1d's "or on the header" for
   parts is true of the language but not of the message.

## 6. Concerns, ranked

1. **§10 says "rules follow the value's type, never where the value came from."** The two non-start cases are values of a
   view type whose meaning depends on origin. B+ already strained this; the projection leans on it. Either amend §10 (1f), or
   CORE must present for-use names and calls given owners as "no `?` written yet" (my wording), which is about marks, not
   provenance guessing.
2. **The call-given-owner message offers `?first(rs).name`**, the far-end form (test "a call given an owner bare..."). Both
   are legal, but the teaching line is "the `?` goes on the owner": offer `first(?rs).name` first.
3. **Q12** (`+rr.name[1..]` takes a `?` though a clone keeps nothing) and **Q7** (a generic `?T` result copies out at `Int`
   but stays a view at a plain object) will bite Rust users, who expect `&T` uniformly. Neither is the rule's; keep them on
   the owner's list.
