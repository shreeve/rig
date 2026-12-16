# CORE panel synthesis: the read-view projection, Rig 0.7.4

## For the owner: the change and four decisions

The key lines CORE gains or loses (full edits in section 2; example lines are from 2.5's blocks, their kind in parentheses). Context lines are unchanged CORE text.

```diff
 **The ownership principle.** *Moving ownership, cloning an owned resource,
-granting write access, and creating a retained read view are explicit.
-Temporary reads may be implicit.*
+granting write access, and creating a retained read view are explicit,
+and read intent is written once along each ownership path. Temporary
+reads may be implicit.* ... a kept read view has one `?` between it and
+its owner, in a type (`p: ?P`) or on a value (`?p`).

-**Write `?` to keep a view. Leave it out to use one.**
+**Use a value without a mark. Write `?` to keep a read view. Once
+established, a read view flows naturally through subsequent reads.**
+Plain data is copied. No view outlives what it views, whatever is written.

+**A read view is established where its `?` is written: in a type or on a
+value.** In a type: a `?T` parameter, field, or element, a name declared
+`?T`, or `@` of a `?@` method. On a value: `?x`. What is read from an
+established read view is one too, with no other `?`. So a kept read view
+has one `?` between it and its owner.

+**A new view of something you own or can write takes its one `?`.**
+  for p in ps                      (rig reject)
+    k = p.name
+write `for p in ?ps`              (error)
+  k = first(rs).name               (rig reject)
+`first(?rs).name` to view it      (error)
+  for p in ?ps                     (rig: the fixes)
+    k = p.name
+  j = first(?ps).name

 A header's `?` covers the views the header makes; a new view of an
-owned field takes its own (`b = ?p.name`), as one of a field of any `p: ?P`
-does.
```

**Decisions (defaults first):**

1. **Approve the wording above and in section 2.** Default: yes. It lands in the PR that turns the rule on by default,
   after every test in section 3 passes.
2. **Drop the Cell-value exclusion.** Default: yes. Only through an established view: `k = r.c` of an `r: ?R` keeps
   `?r.c`, with the same checks and code. A Cell field of something you own still takes `?s.c`. Nothing reaches inside a
   cell in any spelling; that rule stays.
3. **A bare join of an owner and a read view stays a type error in 0.7.4.** Default: revisit in 0.8. Today
   `(a if c else b).name` with `a: ?P` and `b: P` is rejected as "incompatible types". `?(a if c else b).name` is
   accepted (the `?` goes on each branch).
4. **Two spellings for one thing.** You chose to accept both `first(?rs).name` and `?first(rs).name`. They are the
   same view, with the same machine code, only where what is kept is not plain data (`.name`, a String). With plain data they
   differ: `first(?rs).age` copies the Int, `?first(rs).age` keeps a view of it (`?Int`). Default: accept both, compile
   both silently (no style warning), teach `first(?rs)` in the docs, and have errors offer it only where the two are
   equal in type, permission, lifetime and behavior. A style hint waits for a future lint, and a rewrite for a future
   fix tool. Rig has no `rig fmt` yet.

---

Draft for the lead's final pass. Sources: BRIEF.md; purist.md, writer.md, veteran.md, engineer.md; intent.md and
intent-probes/ (91 programs run, main vs `RIG_PROJECTION=1` at 34ccc34f8); projection/OWNER-INPUT-1215.md and
OWNER-INPUT-1215b.md; projection/HANDOFF-onepass.md; docs/CORE.md at lead073 (236252c0a). Nothing built or run here.

The owner's decisions bind every section: the principle "express read intent once along each ownership path"; "a kept
read view has one `?` between it and its owner"; his three sentences; no syntactic exceptions (joins, `?` over a branch,
loop elements of view type, nothing inside a cell); the two remaining cases as one case; `first(?rs).name` canonical.

## Lead's final pass (2026-12-15)

Accepted as drafted: section 1 is the text for the owner; sections 2-3 are the CORE edits and their tests, landing in
the PR that turns the rule on by default (CORE marks *(built)* only there). Settled here:
- "Established" is defined by the written `?` (in a type or on a value), not by a view type alone: exact, and it is the
  owner's "explicitly established" and his one-`?` rule.
- A branch used where a view goes (`f(a if c else b)`, owner leaves, `f(x: ?String)`): today §3 rejects it, which breaks
  "use a value without a mark". It joins Rule J: a use of a branch where a view goes views each leaf (twin
  `f(?a if c else ?b)`). Sent to the builder; §3's text follows the build.
- A join mixing an owner and a read view (`R` and `?R` leaves) stays a type error in 0.7.4: it is typing, not a `?`
  rule; with `?` written over it, it is accepted (Rule J). Listed for 0.8.
- Loop errors lead with the header fix (`for p in ?ps`), then `?p.name`: yes; the B+ error block in CORE changes.
- Cell value: the owner decides (default drop); both texts are kept below until he does.

---

## 1. For the owner (one page)

**The three sentences, as CORE teaches them (sentence 4's bold line, word for word):**

> **Use a value without a mark. Write `?` to keep a read view. Once established, a read view flows naturally through
> subsequent reads.**

With two safety lines beside them: **plain data is copied**, and **no view outlives what it views**.

**"Established."** A read view is established where its `?` is written: in a type (a `?T` parameter, field, or element,
a name declared `?T`, `@` of a `?@` method) or on a value (`?x`). What is read from an established view is established
too: a name bound to it, a field, element, or slice of it (through any handle or box on the way), a name a loop or
`match` binds from it, a call's view result when every input it may view is established, and an `if`/`match`/`??` value
when every value reaching it is. (The analysis said "a value of read-view type"; we say "its `?` is written" because two
values have a view type but no `?` yet: the two cases below. Same rule, exact.)

**The one-`?` rule.** A kept read view has one `?` between it and its owner. A `?` in a type counts. More `?` are legal
and change nothing.

**The one case that still needs `?`: a new view of something you own or can write.** It appears two ways.

(1) A loop over an owner, then keeping a part:

```
for p in ps            # ps: List[Person], yours
  k = p.name           # error: write `for p in ?ps`, or `?p.name`
```

Fix: `for p in ?ps`, after which `k = p.name` needs no `?`. Or keep the loop and write `k = ?p.name`.

(2) A call given an owner, then keeping a part:

```
k = first(rs).name     # rs: List[Person], yours
                       # error: write `first(?rs).name`
```

Fix: `k = first(?rs).name`.

**Call spellings.** `first(?rs).name` is canonical: the `?` sits where the owner is read, and it survives a split
(`d = first(?rs)`). `?first(rs).name` is also accepted, the same view and the same machine code, because `name` is not plain data; errors offer only the canonical one. With plain data the two differ: `first(?rs).age` copies, `?first(rs).age` views. With
`rs` already a read view, `first(rs).name` needs nothing. `first(?departments).manager.name` takes one `?` (and none if
`departments` is a read view).

**What still needs `?`, and why**

| keeping a view of | write | why the `?` stays |
|---|---|---|
| a part of a local owner | `k = ?p.name` | new view: `p` is read-only while `k` lives; the mark shows it |
| a whole owner | `<rr`, `+rr`, or `?rr` | bare already moves at `return`; you choose move, clone, or view |
| a part of a write view | `k = ?w.name` | the `!` said write; read is a second intent, and it freezes `w.name` |
| a name a loop binds over an owner | `for p in ?ps` (or `?p.name`) | case (1) |
| a call given an owner | `first(?rs).name` | case (2): the call hides that `rs` is now read-only |
| a part of a local handle | `k = ?s.name` | a handle is a shared owner, not a view |
| a join mixing owners and views | `?(a if c else b).name` | the owner's leaf is case (1)'s kind |
| plain data, as a view | `a = ?p.age` | bare copies; `?` asks for a view instead |

Not `?` rules, and no `?` changes them (safety): nothing reaches inside a cell; no view of a temporary outlives its
statement; nothing changes what a read view sees while it is in use.

**What changes from today (0.7.3)**

- `p.name`, `ps[0]`, `p.name[1..]` through an established view keep with no `?` (`?P` parameters, `?@`, `for p in ?ps`).
- `first(?rs).name` is accepted (today only `?first(rs).name`); `first(rs).name` with `rs` a view is accepted.
- `(a if c else b).name` and `(o ?? d).name` of views need no `?`; `?(a if c else b)` puts the `?` on each branch.
- `for v in vs` with `vs: List[?P]` binds a read view (today `vs[0].name` works but the loop does not).
- A cell reached through a view, `k = r.c`, keeps as `?r.c` (default; you are deciding).
- Errors offer the canonical fix: the header's `?` for loops, `first(?rs)` for calls.
- Unchanged: every loan, every check, the machine code, plain data copying, and every safety rule. Nothing 0.7.3
  accepts is rejected (a gate: the build today rejects three such programs, fixed by the join rule).

---

## 2. The CORE edits

Each item: old text, new text, and a one-line note where the panel split. All passages are marked *(built)* on the
condition in section 3: they land in the PR that turns the rule on by default, and every claim's test lands first.

### 2.1 The ownership principle (lines 47-50)

Old:

> **The ownership principle.** *Moving ownership, cloning an owned resource,
> granting write access, and creating a retained read view are explicit.
> Temporary reads may be implicit.* The first three are written `<x`, `+x`,
> and `!x`, and the fourth, a read view that is kept, `?x` (sentence 4).

New:

> **The ownership principle.** *Moving ownership, cloning an owned resource,
> granting write access, and creating a retained read view are explicit,
> and read intent is written once along each ownership path. Temporary
> reads may be implicit.* The first three are written `<x`, `+x`, and `!x`,
> and the fourth, a read view that is kept, `?x`: a kept read view has one
> `?` between it and its owner, in a type (`p: ?P`) or on a value (`?p`),
> and what is read through it needs no other (sentence 4).

Choice: keep "creating a retained read view" (purist, writer, engineer): reading through an established view creates
nothing, so it stays exactly true; the veteran's "a place no read view reaches" and the spec's "of an owned value" are
not used (the latter is false: `p.name` of a `p: ?P` is part of an owned value and needs no `?`).

### 2.2 Sentence 1 (line 191)

Old:

> **1. A bare name or place only reads.** It copies plain data and read
> views, and reads owners and handles in place; a write view of a value
> that copies (§1: plain data, or a read view) reads the value it sees,

New:

> **1. A bare name or place only reads.** It copies plain data and read
> views, and a place reached through an established read view is one
> (sentence 4): with `p: ?P`, `k = p.name` makes `k` a `?String`. It reads
> owners and handles in place; a write view of a value that copies (§1:
> plain data, or a read view) reads the value it sees,

and in its *(built:* list, after "copies,": "a place reached through a read view (`k = p.name` of a `p: ?P`),".

Choice: purist's clause plus the writer's one example (it stops a reader expecting `k = p.name` to copy the `String`).
The bold line stays: a read view only reads.

### 2.3 Sentence 4: the keep paragraph (lines 373-384)

Old:

> **Write `?` to keep a view. Leave it out to use one.** A view is kept by a
> name, a field, or a `return`, and by a call, closure, or task that holds on
> to it; and a result that holds a view is kept the same way: `r = ?v`,
> `r = head(?v)`, `xs = ?b.all()`, `!p.watch(?t)`, `!xs.push(head(?v))`. An
> existing read view can be forwarded without another `?`: `return v` of a
> `v: ?T`. On plain data, `?` creates a view instead of copying the value.
> Anywhere else a view is only used and needs no `?`: an argument, a method's
> self, what `print` and `String` read, and a header's subject with every
> place a call there reads (`for line in body.lines()`), which is read-only
> while the loop walks it. A `?` may be written for a use too, and no `?` lets
> a view outlive what it views. Every `!` is written, so a held write view
> given bare where a read view goes is only read. *(built)*

New:

> **Use a value without a mark. Write `?` to keep a read view. Once
> established, a read view flows naturally through subsequent reads.** A
> view is kept by a name, a field, or a `return`, and by a call, closure, or
> task that holds on to it; and a result that holds a view is kept the same
> way: `r = ?v`, `r = head(?v)`, `xs = ?b.all()`, `!p.watch(?t)`,
> `!xs.push(head(?v))`. Anywhere else a view is only used and needs no `?`:
> an argument, a method's self, what `print` and `String` read, and a
> header's subject with every place a call there reads
> (`for line in body.lines()`), which is read-only while the loop walks it.
> Plain data is copied; on plain data, `?` makes a view instead. No view
> outlives what it views, whatever is written. A `?` may be written for a use
> too, or on a read view already established, and changes nothing there.
> Every `!` is written, so a held write view given bare where a read view
> goes is only read. *(built)*

Choice: the owner's three sentences replace every panelist's bold line (writer's "Write `?` where a view begins", which
the owner's input rejects as asking where the compiler thinks a view begins; purist's "keep a new view"; veteran's and
engineer's extensions). "An existing read view can be forwarded" moves into 2.4, which says it for every step.

### 2.4 Sentence 4: new paragraph, after 2.3 (what "established" means)

> **A read view is established where its `?` is written: in a type or on a
> value.** In a type: a `?T` parameter, field, or element, a name declared
> `?T`, or `@` of a `?@` method. On a value: `?x`, as in `?rr`,
> `for p in ?ps`, or `first(?rs)`. What is read from an established read view
> is one too, with no other `?`: a name bound to it; a field, element, or
> slice of it, through any handle or box on the way (sentence 8); a name a
> header binds from it; a call's read-view result when every input the
> result may view (sentence 7) is established; and a value that is one of
> several, as an `if`, `match`, or `??` value is, when each of them is
> established. So a kept read view has one `?` between it and its owner. A
> place `x` reached this way means exactly `?x`: the same checks, the same
> loans, the same code. With `p: ?P`, `k = p.name` keeps a view and
> `return p.name` returns one; with `rs: ?List[P]`, so does
> `k = first(rs).name`; with `a, b: ?P`, so does `k = (a if c else b).name`,
> a view of what `a` and `b` view. In a generic body this holds at every
> `T`: `x = b.value` of a `b: ?Box[T]` makes `x` a `?T`, unless `T`'s bound
> says it copies (`[T: Copy]`). A value that copies is still copied
> (`n = p.n`), and where an owner is expected the place is still a view:
> `s: String = p.name` is rejected, offering `+p.name`. Nothing is reached
> inside a cell (sentence 9). *(built)*

Choice: "established" by the written `?` (veteran's "a `?` between", intent's "start"), not by type alone (writer's
concern 1: a loop's name over an owner and a call's result given an owner have a view type and no `?`). "Reached
through", never "path", for the steps (engineer: §5's path stops at elements and handles; this does not).

### 2.5 Sentence 4: new paragraph, after 2.4 (the one remaining case)

> **A new view of something you own or can write takes its one `?`.** An
> owner, a handle, and a write view are not established read views; neither
> is a name a header binds from one with no `?` (it is for use, below), nor a
> call's result given one bare. A view kept of any of them is new: it leaves
> its place read-only while it lives (sentence 5), so its `?` is written,
> once, where the owner is read: `k = ?p.name`, `k = ?w.name` of a `w: !P`,
> `k = ?s.name` of a handle `s`, `for p in ?ps`, `k = first(?rs).name`. A
> `?` where the view is kept says the same and, for a value that is not
> plain data, makes the same code:
> `k = ?p.name` inside `for p in ps`, `k = ?first(rs).name`. A whole owner
> kept takes a choice: `<rr` moves it, `+rr` clones it, `?rr` views it. A
> value made in the statement has no owner to keep it: a view of
> `mk().name` ends with its statement (§3). *(built)*

Then two examples, each with its fix:

````
```rig reject
obj P
  name: String

sub main()
  ps = List[P]()
  !ps.push(P(name: String("ann")))
  k: ?String = ""
  for p in ps
    k = p.name
  print(k)
```

```error
write `for p in ?ps`
```

```rig reject
obj P
  name: String

fun first(rs: ?List[P]) -> ?P
  rs[0]

sub main()
  rs = List[P]()
  !rs.push(P(name: String("ann")))
  k = first(rs).name
  print(k)
```

```error
`first(?rs).name` to view it
```

```rig
obj P
  name: String

fun first(rs: ?List[P]) -> ?P
  rs[0]

sub main()
  ps = List[P]()
  !ps.push(P(name: String("ann")))
  k: ?String = ""
  for p in ?ps
    k = p.name
  j = first(?ps).name
  print(k, j, first(?ps).name.len)
```

```output
ann ann 3
```
````

Choice: one paragraph for both cases (owner: "must read as one case"); the purist's "a part is kept as its whole is"
and the veteran's two bullets say the same thing at more length. The error substrings follow 4.3's proposed texts.

### 2.6 Sentence 4: the header rule, B+ (lines 386-395)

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

> **When a header reads something you own or can write with no `?`, the
> names it binds are for use: to keep one, or a part of one, write the `?` on
> the header (`for p in ?ps`, `for line in ?text.lines()`) or there
> (`k = ?p.name`, `best = ?line`).** The header is a `for`, a `match`, a
> `matches`, or an `if` or `while ... as`. Both places make the same program.
> A name for use is the owner's place under another name, not an established
> read view, so nothing read from it is one. A header that reads an
> established read view, or whose values are read views (`for v in vs` of a
> `vs: List[?P]`), binds established read views: after `for p in ?ps`,
> `k = p.name` keeps a view of `ps`. Plain data is copied, and needs no mark.
> No `?` keeps a value the header makes: a view of `mk().name` ends with the
> header that calls `mk`. *(built)*

Deleted: "a new view of an owned field takes its own (`b = ?p.name`), as one of a field of any `p: ?P` does", the one
sentence the rule makes false (all four panelists). "An owned value" becomes "something you own or can write" (engineer
and veteran: `r.xs` of a `r: ?R` is an owned value read with no `?`, and it binds read views). Header first in the bold
line, matching the canonical-fix order (owner's case 1). The `longest` example and its reject stay true as they are.

### 2.7 Sentence 7 (line ~593), one clause

Old: "A view reached through a read view that a value holds counts as that view, not as a view of the holder."

New: "A view reached through a read view that a value holds counts as that view, not as a view of the holder, and is
kept with no `?` (sentence 4)."

Choice: veteran's optional clause, kept: it ties the held-view case (Q2, and `List[?P]` elements) to its loans.

### 2.8 Sentence 8 (line ~910), after "Handles only read (... sentence 9)."

New sentences:

> A handle or box held in a name is no read view: a view kept of a part of
> `s: *P` is written `?s.name`. On the way from an established read view, a
> `*` or `^` is read through: with `r: ?R` and a field `h: *In`, `k = r.h.name`
> keeps a view.

### 2.9 Sentence 9 (line ~941), after "A cell changes only through its own calls, ... (§4)."

New, if the Cell-value exclusion is dropped (default; 5.1):

> Nothing is reached inside a cell, in any spelling: a place in what a cell
> holds (`r.hc[0]` of a field `hc: *Cell[List[String]]`) is rejected bare,
> with `?`, and with `+`, through any handle, box, or view on the way, since
> the cell's own calls may change or release it under any reader. What a cell
> holds comes out only through those calls. The cell itself is a place like
> any other: `k = r.c` of a `r: ?R` keeps `?r.c`.

If the owner keeps the exclusion, the last sentence becomes "The cell itself is not read through: `k = r.c` of a
`r: ?R` is written `k = ?r.c`." That is an exception CORE cannot derive (purist concern 2; §10's first line).

Choice: no Cell clause beyond the interior ban (purist, intent) over the engineer's 1.9, which states the exclusion.

### 2.10 §3 Temporaries (lines 1200-1215)

Old (the status line):

> *(built.* A view of a branching value that may be a name's,
> `?(a if c else b)`, is *planned*; today the sigil goes on each branch,
> `?a if c else ?b`, except for plain data passed bare (below).*)*

New: *(built)*

Old (from the bold line to "is only read."):

> **A branch is a value, never a place.** Wherever a branching value, or
> a path from one, is used where it stands as a view (a sigil, a `for`'s
> `?` or `!`, a header's subject, an argument where a view goes, or a
> write view passed or bound), a view of it is made there, and a leaf a
> name holds is rejected, with the one exception below: the sigil goes on
> each branch instead, `?a if c else ?b` or `!a if c else !b`. A branch of
> read views copies the view it takes, and is only read.

New:

> **A branch is a value, never a place.** A `?` over a branch is a `?` on
> each branch: `?(a if c else b)` is `?a if c else ?b`, and
> `k = ?(a if c else b).name` keeps a view of `a.name` or `b.name`. A branch
> whose every value is an established read view is one (sentence 4): it
> copies the view it takes, counts as a view of what each value views, and a
> place reached through it is a read view. Otherwise, wherever a branching
> value, or a path from one, is used where it stands as a view (a `!`, a
> `for`'s `!`, a header's subject, an argument where a view goes, or a write
> view passed or bound), a view of it is made there, and a leaf a name holds
> is rejected, with the one exception below: the sigil goes on each branch
> instead, `!a if c else !b`.

The `rig pending` block after it (`s = ?(a if c else b)`) becomes a `rig` block. The rest of §3 stays.

Choice: the owner's join rule replaces the engineer's E1 fix ("no branching value is a start"), which would have kept a
syntactic exception. `!` over a branch is unchanged (5.2c).

### 2.11 §5 (lines 1899-1910): the field bullets and "path"

Old: "- `p.f` and `v[i]` read it (sentence 1);"

New: "- `p.f` and `v[i]` read it (sentence 1), and reached through an established read view are read views of it
(sentence 4);"

Old: "**A field is a place of its own.** A path is a name and the fields after it, ..."

New: "**A field is a place of its own.** A path here is what a use touches (the ownership path of sentence 4, from an
owner to a view kept of it, also runs through elements, handles, and calls). A path is a name and the fields after it, ..."

Choice: the engineer's warning, kept: the principle's "ownership path" and §5's loan path are different things, so §5
says so once, and the rule's text says "reached through".

### 2.12 §9, per expression (line ~2659)

Old: "... of what it hands over: a place, a made value, a sigil's view, branches, or a jump ..."

New: "... of what it hands over: a place, a made value, a sigil's view (a place reached through an established read view
is its `?x`, and a `?` over a branch is one on each branch), branches, or a jump ..."

Keeps "no pass decides them again by looking at syntax" true: the build writes each such place as its `?x` once.

### 2.13 §10, second line (line 2675)

Old: "- Its rules follow the value's type, never where the value came from."

New: "- Its rules follow the value's type and the marks the program writes, never where the value came from."

Choice: the lead's wording over the veteran's "never a guess at where": a loop's name over `ps` and over `?ps`, and
`first(rs)` and `first(?rs)`, differ only by a written mark (engineer E7, purist concern 1).

### 2.14 Passages the panel raised, left as they are

- §4's slice sentence (engineer 1.10): stays true; 2.4 covers slices anywhere.
- §7 Closures (engineer 1.12): a `?` capture is a `?` written on a value, so 2.4 covers `|?r| r.name`; no edit (writer).
- §8 self-sigil (engineer 1.13): "means exactly `?x`" covers a method's self; his `for v in r.name.lines()` caution goes to
  tests (3, T16).
- §3 "no read view starts at a made value" (engineer 1.7): folded into 2.5's last sentence.
- The `?@`-to-`!@` error the writer's draft promised: not built (engineer E8); CORE promises no message.

---

## 3. Tests each new claim needs before *(built)*

The edits land in the PR that turns the rule on by default; every row below is in the suite (test/rig/projection.rig.test
or CORE's own blocks) and green on that PR. "Area" = a case exists today; "probe" = intent-probes only; "none" = no case.

| # | claim (edit) | test | today |
|---|---|---|---|
| T1 | field, element, slice, index-then-field of a `?T` parameter kept and returned (2.2, 2.4) | keep, return, owner changes after last use (OK) and while kept (rejected) | area |
| T2 | `?@`'s `@name`, `@items[i]` kept bare (2.4) | method keeps and returns | area |
| T3 | a name bound to an established view is one: `r = ?rr` then `k = r.name`; `x = a if c else b` then `x.name` (2.4) | both kept | area; probe |
| T4 | case 1: `for p in ps` / kept `p.name` rejected, error offers `for p in ?ps` then `?p.name` (2.5, 2.6, 4.3) | exact message, inside and after the loop | area (old text) |
| T5 | case 1 fixes: `for p in ?ps` / `k = p.name`; `k = ?p.name`; same output and code (2.5) | `rig emit` pair, debug and `--release` | probe |
| T6 | case 2: `first(rs).name` rejected, error offers only `first(?rs).name` (2.5, 4.3) | exact message, also the chain and the split | area (old text) |
| T7 | call spellings: `first(?rs).name`, `?first(rs).name`, `?first(?rs).name` accepted, same code; `k = ?first(rs)` whole accepted; regression: `first(?rs).age` is `Int` (a copy), `?first(rs).age` is `?Int`, and no message suggests one for the other | emit pairs; types | probe |
| T8 | `first(rs).name` with `rs: ?List[P]`; `first(?departments).manager.name`; `pass(r).name` of `r: ?R` (2.4) | accepted, kept | probe |
| T9 | joins: `print((a if c else b).name)`, `f((o ?? d).name)`, `k = (a if c else b).name` of views; `match` value; nested; loans are each leaf's (changing `a` or `b` while kept: rejected) (2.4, 2.10) | read, kept, loans | none (3 regressions today) |
| T10 | `?` over a branch: `k = ?(a if c else b).name` of owners = `(?a if c else ?b).name`, same code; §3's pending block runs (2.10) | emit pair; the block | probe (rejected today) |
| T11 | mixed join kept: `(a if c else b).name`, `a` a view, `b` an owner, rejected with the fix `?(a if c else b).name` (2.10, 4.3) | message | none (type error today) |
| T12 | loop elements of view type: `for v in vs` / `k = v.name` with `vs: List[?P]` owned; a `match` payload that is a held view (2.6, 2.7) | kept; loans are the held view's | builder's tree, uncommitted |
| T13 | header over an established view binds views: `for`, `match`, `matches`, `if as`, `while as`, Map loops (2.6) | kept | area (not `matches`, `while as`) |
| T14 | handles on the way: `r.h.name` (`h: *In`), `r.b.name` (`b: ^In`), `k = r.h`; local handle `k = s.name` rejected offering `?s.name` (2.8) | kept; message | area (local); corpus only (on the way) |
| T15 | cell: `k = r.c` accepted, `!h.c.set(5)` then `k.get()` prints 5, as `?r.c` does; `*Cell` field; nested `r.x.c`; interior `r.hc[0]` rejected bare, `?`, `+`, `print`, through `*`, `^`, a view, nested (2.9) | if 5.1 drops the exclusion | area tests assert the exclusion; flip them |
| T16 | `x` means `?x` everywhere: self (`p.name.trim()`), `for` source (`for c in r.name.lines()` vs its twin), argument, array `[r.name]`, task argument held across a reassign (rejected) (2.4) | each with its twin | area; task reassign corpus only |
| T17 | generics: `x = b.value` binds `?T`; `[T: Copy]` copies; `id(p.name)` from a view infers `T = ?String` (2.4) | at `Int` and `String` in one program | corpus; probe |
| T18 | copies and owners: `n = p.n` copies (owner changes after); `s: String = p.name` offers `+p.name`; `-> String` likewise (2.4) | message | area |
| T19 | a `?` written on an established view changes nothing: no warning, same code (2.3) | emit pair | corpus only |
| T20 | write view: `k = w.name` rejected offering `?w.name`; `k = ?w.name` then `!w` change rejected; `pick(!v).name` kept needs `?` (2.5) | messages | area (first); none (`pick`) |
| T21 | temporaries: `k = ?mk().name` rejected; `pass(mk()).name` kept rejected; `mkw(?a).r.name` kept (2.5) | messages | area (first two); probe |
| T22 | nothing 0.7.3 accepts is rejected, same output: corpus, core suite, CORE examples, bench, Trig (summary) | handoff gate 5 | open: 3 join programs fail today |
| T23 | twins byte-identical, debug and `--release` (2.4 "the same code") | zig.py over the corpus, plus one suite emit case | corpus only |

---

## 4. Open points the build must settle

### 4.1 The Cell-value exclusion (owner deciding; default: drop)

The build skips a place whose value is a `Cell` or `*Cell` (`k = r.c` rejected, "write `?r.c`"). Its twin `?r.c` is
legal, checked the same, and prints the new value after a change through the handle (NOTES "Cell trap"; area tests),
so the exclusion buys no safety; the interior ban (sentence 9, every spelling) does, and it stays. Drop: CORE gets 2.9's
first text, T15's area tests flip, and the builder's uncommitted change that extends the exclusion through `*`/`^`
becomes the interior ban's (E3) and stops excluding the cell itself. Keep: 2.9's second text, an exception in CORE.

### 4.2 The join rule

a. A value that is one of several (`if`, `match`, `??`, and the build's other branching values: `catch`, a loop's value)
   is established when every value reaching it is; its loans are every one's. Must fix the three E1 regressions (T9).
b. A `?` over a branch is one on each branch, nested branches included (T10).
c. `!` over a branch: default unchanged (`!a if c else !b`); not asked, and write intent is per place.
d. Mixed leaves, only used (`print((a if c else b).name)`, `b` an owner): a type error today ("incompatible types `?Person`
   and `Person`"). Default: not in 0.7.4; keeping needs `?(...)` (T11). A later typing rule may accept the use.
e. A branch of owners used bare where a view goes (`f(a if c else b)`, `String` leaves; `for x in (a if c else b)`): §3
   rejects it today, which "use a value without a mark" does not predict. Unprobed. Default: probe it, report to the
   owner; CORE keeps §3's text until decided.
f. `r.o ?? "none"` and `r.oi?.name` (Q4): the build leaves `??`'s left and `?.` as written. Under "no syntactic
   exceptions" the join rule should cover them; default: the build tries, CORE claims nothing until a test passes.
g. Cost: no second pass (the one-pass build's bar, 0.15% on Trig's check, holds for all of it).

### 4.3 The error messages

Proposed texts (the build settles the exact words; CORE's `error` blocks match the substrings in 2.5):

- Case 1, kept: "`p` is for use: the `for` that binds it reads `ps` with no `?`; to keep `p.name` in `k`, write
  `for p in ?ps`, or `?p.name`". The same fix replaces "write `+p.name` to clone it or `?p.name` to view it" when the
  root is a name for use: "write `+p.name` to clone it, or `for p in ?ps` to view it".
- Case 2: "`first(rs).name` owns a `String`, which can't be copied by `=`: write `+first(rs).name` to clone it or
  `first(?rs).name` to view it". Same for chains (`first(?departments).manager.name`) and many owners (`pick(?a, ?b).name`).
- Mixed join: "... write `?(a if c else b).name` to view it" (today "put the sigil on each branch: `?(?a if c else ?b).name`",
  three marks for one intent).
- Open: whether B+'s existing whole-name message ("write `?line`, or `for line in ?body.lines()`") also leads with the
  header. Default: yes, one CORE `error` block changes with it.
- Fix main's message bug that drops a branch's parentheses (it offers `?a if c else b.name`, wrong code).
- No message shows a `?` the user did not type (handoff 6).

### 4.4 Not CORE's, on the owner's list

E4 (the generic inference change carried by the flag) lands on its own, so the rule stays spelling only. Q6 (sentence 7
overclaims for a copied view field, before the rule), Q7, Q12. SPEC, SYNTAX, and the welcome page take the three
sentences after CORE.
