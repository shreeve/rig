# CORE panel, the compiler and soundness engineer: the read-view projection

Read: `origin/main...origin/projection -- src` (branch tip 34ccc34f8 = 8d24183be plus a main merge), mainly
src/check/projection.zig and its hooks; test/rig/projection.rig.test (the area, 25 + later cases); CORE.md on main
(236252c0a); PROJECTION-spec.md with Q0-Q14; DECISION.md, NOTES.md; review/REVIEW-projection.md. No builds run, nothing edited.

## 0. What the build actually does (CORE must match this, not the spec's first draft)

The rule is a rewrite: each place it finds is replaced in the tree by `(read x)`, the statement's facts are rolled back,
and the statement is checked again (`Checker.checkUnderMark`). Every later pass sees only the twin. So wherever the build
writes `?x`, "x gets `?x`'s verdict" is true by construction, a rejection included. The CORE text then only has to say
exactly **which places** are rewritten and **where** the `?` goes.

**Which places** (`projectable`, `through`, `isStart`):

1. A field `p.f`, an element `v[i]`, or a slice `x[a..b]` whose value does not copy (`sema.copies != .yes`), is not
   itself a view type (`?T`, `!T`, `[]T`, `?String`, `Static`, a function, a callable), and is not a `Cell[T]`.
2. Walking its objects toward the root by fields and elements only, through any `*` or `^` (they are neither views nor
   `Cell`), stopping with "no" at a `Cell[T]` part, at a write view, or at anything that is not a field or element
   (a local owner, a handle name, a made value), the **first part whose type is a read view** must be a start.
3. Starts (`isStart`):
   - any `?x` the source writes (`readStarts`: a `?` at the node, or `markedBefore`), of anything, owner or temporary;
   - a name of read-view type (parameter, local, capture, closure parameter, `@` of `?@`), **unless** a header binds it
     without `?` and the header's subject is not itself a start (`headerViews`: B+'s for-use names);
   - a field or element whose type is a read view, whatever holds it, owner, write view, or made value (Q2), except a
     part of a loop's hidden item (Map loops), which is what the loop reads (`elaborated`/`hiddenViews`, M1, M2);
   - a call's read-view result when every input its result may view (`callParamsOf`, `resultCarries`, self by
     `resultCarriesSelf`; all inputs when the callee is unknown) is a start, a `?x`, or a projectable place (Q1);
   - a slice of a start, or of a place reached through one;
   - **any other value whose every yielded leaf is a start** (`sema.yieldedLeaves`: `if` tails, `??`/`catch` operands,
     `e!`, `e?`, loops used as values). See finding E1.

**Where the `?` goes** (`walk`): as a value or argument, `?x`; as the self of a read method, `?x.m()` (the self's `?`,
`self_sigil` set); as a `for` source, the loop's mode becomes `read` (`for v in ?x`); as a chain's root, its self.
**Never** rewritten: the object of a longer path, the operand of any sigil (`?`, `!`, `<`, `*`, `^`, `~`), a drop, `e?`,
`e!`, a destructure, a spread, an assignment target, the left of `??`, a closure's capture. There the bare form keeps
main's verdict (Q4: `r.o ?? "none"`, `r.oi?.name`).

## 1. Replacement passages

Status key: **(built, area N)** = covered by a case in test/rig/projection.rig.test; **(built, corpus)** = covered only by
the corpus, traps, or review probes (not in the suite); **(needs a test)** = no coverage found. Global caveat: all of it
is built only behind `RIG_PROJECTION=1`. CORE's examples run without that switch, so these passages can be marked
*(built)* only in the PR that turns the rule on (the one-pass build). Until then they are *(planned)*, examples as
`rig pending`.

### 1.1 The ownership principle (CORE lines 47-50)

Old:
> *Moving ownership, cloning an owned resource, granting write access, and creating a retained read view are explicit.
> Temporary reads may be implicit.* The first three are written `<x`, `+x`, and `!x`, and the fourth, a read view that
> is kept, `?x` (sentence 4).

New:
> *Moving ownership, cloning an owned resource, granting write access, and creating a retained read view are explicit.
> A place reached through a read view is itself a read view. Temporary reads may be implicit.* The first three are
> written `<x`, `+x`, and `!x`, and the fourth, a read view that is kept, `?x` (sentence 4). A part of a read view is no
> new view, so it is kept with no `?`.

Why this exact form: "creating a retained read view of an owned value" (the spec's proposal) is false for write views:
`k = w.name` with `w: !R` still takes `?` (area "from a write view...", built). The owner's own sentence plus "no new
view" is exactly what the build does.

### 1.2 Sentence 1 (line 191), first sentence of its body

Old:
> It copies plain data and read views, and reads owners and handles in place; a write view of a value that copies ...

New:
> It copies plain data and read views, and reads owners and handles in place, but a place reached through a read view
> is that read view (sentence 4): `k = r.name` with `r: ?R` binds a `?String`. A write view of a value that copies ...

(built, area 1, 2, 12). The bold sentence "A bare name or place only reads" stays true: a read view only reads.

### 1.3 Sentence 4, "Write `?` to keep a view" (lines 373-384)

Old (first and last parts):
> **Write `?` to keep a view. Leave it out to use one.** ... An existing read view can be forwarded without another `?`:
> `return v` of a `v: ?T`. ... A `?` may be written for a use too, and no `?` lets a view outlive what it views.

New:
> **Write `?` to keep a view. Leave it out to use one, and to keep a part of a read view.** ... An existing read view
> can be forwarded without another `?`: `return v` of a `v: ?T`, and so can a place reached through one, `return v.name`.
> ... A `?` may be written for a use too, or on a place that is already a read view, and changes nothing there; no `?`
> lets a view outlive what it views.

(built, area 1, 6, 17, 20). "Changes nothing": built by construction; the stats switch counts 1,982 such `?` in Trig.

### 1.4 New paragraph after 1.3: the rule and its starts

> **A place reached through a read view is itself a read view.** A place is reached through a read view `v` when it is
> a field, an element, or a slice of `v`, or of a place reached through `v`. A `*` or `^` on the way is read through, and
> nothing is reached through a `Cell`. Such a place `x`, unless its value copies (§1), means `?x`, the `?` on `x`: as a
> value, an argument, a method's self (`?x.m()`), a header's subject, or a `for`'s source (`for p in ?x`). It gets every
> check and loan `?x` gets, a rejection included. With `r: ?R`: `k = r.name` keeps a view; `return r.name` forwards one;
> `k = nm(r.inn)` and `k = r.name.trim()` keep what the call returns; `[r.name]` is a `[1]?String`; `for p in r.ps` and
> `match r.tk` bind read views. A value that copies is still copied: `n = r.n`, `pt = r.pos`, and `h = r.hv`, a read
> view a field holds.
>
> The read views a place is reached through:
> - a name whose type is a read view (a parameter, a local, a capture, `@` of a `?@` method), but one a header binds
>   for use (below);
> - a view written with `?`, of any value (`?rs`, `first(?rs)`);
> - a field or element whose type is a read view, whatever holds it (`w.r` of `obj W  r: ?R`, `vs[0]` of a
>   `List[?R]`); it counts as that view, not as a view of its holder (sentence 7);
> - a call's read-view result when each input it counts as a view of (sentence 7) is one of these, or a place reached
>   through one (`first(rs)` with `rs: ?List[R]`, `first(r.xs)`).
>
> Nothing else is a read view to start from: an owner, a handle or box held in a name (`s.name` of `s: *In` takes
> `?s.name`), a write view, a call given an owner bare or a write view (`first(rs)` of an owned `rs`), and a value made
> in the statement (`mk().name`, §3). From these, keeping a view still takes its `?`. Where an owner is expected
> (`s: String = r.name`, `-> String`, a `String` field), the place is still a view: clone it, `+r.name`. `?.`, `??`,
> and `e?` add no step: `r.o ?? "none"` and `r.oi?.name` stay as they are; unwrap the place in a header,
> `if r.o as v`.

Status, claim by claim:

| claim | status |
|---|---|
| field, element, slice, index-then-field, method on a field, call on a field | built, area 1, 4, 5, 6 |
| array literal `[r.name]` | built, area 7 |
| `for` over a projected place, Map, slice, chain | built, area 16 |
| `match r.tk` payloads, `if r.o as v` | built, area 10 |
| plain data and a view field copied | built, area 12 (Int, plain object); `h = r.hv` corpus (`hv`, `h`) |
| `?` written stays legal | built, area 17, 20 |
| name starts: parameter, local (`r = ?rr`), `@` of `?@` | built, area 1, 5, 7 |
| capture as a start (`|?r| r.name`) | built, corpus (trap closure_ret_field); needs an area case |
| view field of an owner (`w.r.name`) | built, area 11 |
| view element (`vs[0].name`), view field of a write view (non-Map) | built, corpus (velt, vfld); area only for Map loops (21) |
| call start (Q1): given a view | built, area 6; given an owner bare: area "a call given an owner bare" |
| call given a write view (`pick(!v).name`) is none | **needs a test** |
| local handle no start (Q3) | built, area "a local handle" |
| `*`/`^` part-way (`r.sh.name`, `r.bx.name`) | built, corpus (`shn`, `bxn`, `sh`, `bx`) |
| owner expected: offers `+x` | built, area F8, F10, F13, 18 |
| `??` after a call (`r.m.get(1) ?? "none"`) | built, area 9 |
| `?.`/`??` on an owned optional field unchanged (Q4) | built, corpus (`oq`, `oiq`, REF) |

### 1.5 Generics: one sentence for sentence 4 (or §4's view paragraph)

> In a generic body a place of type `T` is a read view at every `T`, unless `T`'s bound says it copies (`[T: Copy]`):
> `b.value` of `b: ?Box[T]` is `?b.value`, and `x = b.value` binds `x: ?T`. One body gives one verdict for every `T`.

(built, area 8, F17; `x: ?T` and `[T: Copy]` corpus only: traps gen_bind, gen_copyC). Do **not** add "where `T` is plain a
`?T` copies out as today": at the call site today a `?Int` result copies out and a `?Pt` result stays a view (Q7). CORE
§4 already states the `?Int` case; promising more would be false.

### 1.6 B+ (lines 386-396)

Old:
> **When a header reads an owned value with no `?`, the names it binds are for use: to keep one, or a part of one, write
> the `?` there (`best = ?line`) or on the header (`for line in ?text.lines()`).** The header is a `for`, a `match`, a
> `matches`, or an `if` or `while ... as`. Both places make the same program. A header's `?` covers the views the header
> makes; a new view of an owned field takes its own (`b = ?p.name`), as one of a field of any `p: ?P` does. A value that
> is already a view, one read by `?`, held in a name, or found in what the header reads, gives its names as views, to
> forward bare. Plain data is copied, and needs no mark. No `?` keeps a value the header makes: a view of `mk().name`
> ends with the header that calls `mk`. *(built)*

New:
> **When a header reads an owner, or what a write view sees, with no `?`, the names it binds are for use: to keep one,
> or a part of one, write the `?` there (`best = ?line`, `k = ?p.name`) or on the header (`for line in ?text.lines()`,
> `for p in ?ps`).** The header is a `for`, a `match`, a `matches`, or an `if` or `while ... as`. Both places make the
> same program. A header that reads a read view, one written with `?`, held in a name, or a place reached through one,
> binds read views, so a part of one is a read view too (sentence 4). A view an owner holds, found in what a header
> reads bare, is forwarded bare (`k = v`), but a part of it takes its `?` (`k = ?v.name`). Plain data is copied, and
> needs no mark. No `?` keeps a value the header makes: a view of `mk().name` ends with the header that calls `mk`.
> *(built)*

Status: header `?` now enough for a part (`for p in ?ps` / `k = p.name`): built, area 3, 17, 19, 20; corpus corrections B
confirmed. For-use names unchanged: built, area F9, F11, F12, F14-F16. The "view an owner holds ... a part takes its `?`"
sentence describes the build as it is (finding E2); if E2 is fixed, it becomes "and is a read view, as `vs[0]` is".

### 1.7 §3, a paragraph after "A loop reads a view a call returns where it points" (line 1400)

> **No read view starts at a value made in the statement.** A place reached through a made value, or through a call's
> result given one (`mk().name`, `pass(mk()).name`), takes its `?` as a place of an owner does, and that `?` is judged
> as any view of a temporary is: it is used only within its statement. A view a made value holds is a read view to start
> from (`mkw(?a).r.name` views `a`), and one that views a made value lives only as long (`W(r: ?mk()).r.name`). No form
> without `?` rescues a temporary.

Status: built, area "no projection rescues a temporary"; the held-view cases corpus/probes only (`mkw(?rr).r`,
`W(r: ?mkr())`, review round 1). Depends on Q0's fix (uaf-result) being on main.

### 1.8 Sentence 8 (line 910), after "Handles only read (...)"

> A handle or box held in a name is no read view: `s.name` of `s: *In` keeps a view only as `?s.name`. Part-way along a
> place reached through a read view, a `*` or `^` is read through (sentence 4): `r.sh.name` is a read view.

Status: first half built, area "a local handle is no read view"; second half corpus only.

### 1.9 Sentence 9, one sentence after "A cell changes only through its own calls ..."

> So no place is reached through a cell's `Cell` (sentence 4): `s.c` of `s: ?CS` is no read view by that rule, while the
> other fields of a value holding one are (`s.name`).

Status: built, corpus only (traps cell_obj_field, cell_obj_self, cell_handle_reassign). See finding E3 for `*Cell`.

### 1.10 §4, the slice sentence (line 1582)

Old: "A slice `x[a..b]` is the same view, of part of `x`, and goes unwritten as an argument where `x` does:
`total(w[1..3])` is `total(?w[1..3])`."
New: add "A slice of a place reached through a read view is a read view anywhere: `k = r.name[1..]` (sentence 4)."
(built, area 4, 14).

### 1.11 §5, list item (line 1901)

Old: "- `p.f` and `v[i]` read it (sentence 1);"
New: "- `p.f` and `v[i]` read it (sentence 1); reached through a read view, they are read views of it (sentence 4);"

Note for the writer: never call the rule's reach a "path". §5 defines a path for loans: "It stops at an element, a
handle, or an optional's value". The rule's reach crosses elements and handles. Use "reached through" everywhere.

### 1.12 §7 Closures (after "Captures are fixed: ...")

> A capture always takes its sigil. In the body, a name captured with `?` and a closure's read-view parameter are read
> views, so a place reached through one is one too (`|?r| r.name`). A task's argument is a call's: `work(r.name)&`
> gives `?r.name`, which the task holds until it is joined.

Status: task built, area 13 (joined; the reassign rejection is corpus trap task_change); capture body corpus only.

### 1.13 §8, the self-sigil rule

Add: "A method that reads its self, called on a place reached through a read view, is `?x.m()`, the `?` on `x`." (built,
area 5, 6, F13). Caution: in a `for` header a leading `?` is the loop's, so `for v in r.name.lines()` has no source twin
`for v in ?r.name.lines()`; that one is the loop's view of an iterator made there, rejected (NOTES 9 D). CORE must not say
"the bare form is the same program as the form with `?` written" without "the `?` on `x`".

## 2. Section 2's ten sentences

- Bold sentences: none changes. Sentence 1 ("only reads") and sentence 4 ("`?x` makes a read view ... whichever the
  context expects") stay true.
- Sentence 1 body: one clause (1.2).
- Sentence 4: the teaching line (1.3), the new rule paragraph (1.4), the generic sentence (1.5), and B+ (1.6).
- Sentence 7: unchanged. Its clause "A view reached through a read view that a value holds counts as that view, not as
  a view of the holder" is what makes Q2 starts sound; 1.4 cites it. (Q6: today's checker is stricter than this clause
  for a copied view field; CORE already over-promises there, independent of the rule.)
- Sentences 8 and 9: one sentence each (1.8, 1.9). Sentences 2, 3, 5, 6, 10: unchanged.

## 3. How B+ and the projection read together

B+ says what a header's names are when the header reads an **owner or a write view's value bare**: for use, no read
views to keep or to start from. The projection says what a place is when it is **reached through a read view**: a read
view. They meet at the header's subject and never overlap, because a place reached through a read view is read as
`?x`: a header over it reads a read view, so B+'s "for use" never applies to it. In the build this is literal: the
subject is rewritten to `(read x)`, and `headerViews` then finds a `?` (made) and calls the names starts. The one sentence
of B+ that contradicts the rule is "as one of a field of any `p: ?P` does", which must go; and "an owned value" must
become "an owner, or what a write view sees", since `r.xs` with `r: ?R` is an owned value read with no `?` written.

## 4. Findings: where CORE's sentences and the build could part

**E1 (High for the "spelling only, nothing main accepts is rejected" claim; needs a test before adoption).** `isStart`'s
last branch makes a branching value a start when every leaf is one, so `(a if c else b).name` and `(o ?? d).name`, with
`a`, `b`, `o`, `d` read-view names, are rewritten `?(a if c else b).name`. §3 rejects that twin: a view of a branch whose
leaf a name holds (`viewsBranch`, `heldLeaf`: a parameter or local is `.place`). But §3's exception accepts the bare form
where it is only read (`f((p if c else q).x)`, plain-data leaves, and a read view is plain data). The parser drops parens
(rig.grammar, `paren`), so nothing stops it. By my reading, `print((a if c else b).name)` with `a, b: ?R` is accepted on
main and rejected with the switch on. The corpus, traps, and review probes have no branch of read views. Fix: no
`sema.isBranchingForm` value is a start (keep loops used as values, for chain consumers). CORE then needs nothing new:
§3 already says "A branch is a value, never a place". Test: the bare and the `?` forms, as an argument, in `print`,
and kept.

**E2 (Medium, a false rejection; CORE wording).** Q2 holds for `vs[0].name` but not for `for v in vs` / `k = v.name`
(`vs: List[?R]` an owner), nor for a `match e` payload that is a view held in an owned enum: `headerViews` asks only
whether the header's subject is a start, never whether the bound value is a view the owner holds. Not covered by any
test. Either fix the build (a name bound bare to a view found in what the header reads starts at that view, with its
loans, as `vs[0]`) or keep 1.6's exact sentence. I'd fix it: it is Q2's own reasoning.

**E3 (Low; makes "nothing is reached through a Cell" exactly true).** `projectable` and `through` test
`isCell(unwrapViews(ty))`. `unwrapViews` peels `?`/`!` only, so a `*Cell[List[E]]` field is read through:
`r.hc[0]` with `E` not copying becomes `?r.hc[0]`, which main always rejects ("cannot make a view of an element of a
Cell's List"). If main accepts the bare read anywhere for such an `E`, the switch rejects it. Use
`sema.unwrapReadAccess` (which peels `*`) in both tests. Needs a test.

**E4 (Medium for the "spelling only" claim).** `bindArg` uses `Projection.viewOfOptional` behind the switch, so
`n(?o.paths)` (the `?` written) is accepted with the switch on and rejected on main (area "an optional place where a
generic optional view goes", case `g`). That is a typing change, not spelling. Land it on main on its own, unflagged, as
#1510 did for the emit fix, so the rule stays pure spelling; or say in DECISION that the switch carries it.

**E5 (Low; needs tests).** Places the build rewrites whose twins nobody has checked: a `*fun`/`*sub` field called through
a read view (`r.hook(x)`, `@hook(x)` in a `?@` method: type `.shared`, not excluded, so the callee may become
`(?r.hook)(x)`); `+r.sh` and `+r.bx` (I read `synthClone` as giving the same count and box, `?*In` and `?^In` clone
through, but untested); a weak field kept (`k = r.wk`); `pick(!v).name` (no start, MARK expected).

**E6 (Low, spelling, not memory).** A closure's `?T` parameter is a start whatever the call reads, so
`ps.map(|q| q.name)` over an owner `ps` read bare needs no `?` inside the closure. Whether keeping the result asks for
`?ps` is the existing missing-marks question (Q14), but the rule removes the one `?` that used to be written. Test it.

**E7 (Info).** CORE §10: "Its rules follow the value's type, never where the value came from." B+ already departs from
it, and the rule's starts do too: a for-use name and a parameter have the same `?R` type and differ only by where they
came from; so do `first(rs)` and `first(?rs)`. The panel should either amend §10 ("... except whether a `?` asked for
the view") or say why a `?` written counts as type. The other §10 line, "written as a desugaring into forms this page
already covers", holds exactly, and the one-pass build must keep it (write the `?` in the first check, same tree).

**E8 (Info).** The spec's "Errors" (the `?@` to `!@` flip reports at the keep, offering `?x`) is not built (review L3):
the flip gives main's "cannot return a view of `k`, which belongs to this function". CORE should promise no message.
Also "Plain data is still copied" is loose: an object holding a read view is a *view*-kind value by §1, yet copies. CORE
should say "a value that copies (§1)", as 1.4 does; the build tests `copies == .yes`.

## 5. Tests the CORE text needs before it can say *(built)* everywhere

Into test/rig/projection.rig.test (and CORE examples once the switch is gone):
1. E1: `print((a if c else b).name)`, `f((o ?? d).name)`, and kept forms, with read-view leaves.
2. E2: `for v in vs` / `k = v.name` with `vs: List[?R]` an owner; a `match` payload that is a held view.
3. E3: `r.hc[0]` with `hc: *Cell[List[E]]`, `E` not copying; `s.c` of `s: ?CS` (from the traps).
4. E5: `r.hook(x)` and `@hook(x)` in `?@`; `+r.sh`, `+r.bx` (output and type as main); `k = r.wk`; `pick(!v).name`.
5. E6: `ps.map(|q| q.name)` kept, `ps` an owner read bare.
6. Moves from corpus-only to the area: `vs[0].name`; `w.r.name` with `w: !W`; `r.sh.name`, `r.bx.name`;
   `|?r| r.name`; a task holding `r.name` across a reassign (rejected); `x = b.value` binds `?T`; `[T: Copy]` copies;
   `mkw(?a).r.name` kept, `W(r: ?mk()).r.name` rejected; `matches` and `while ... as` over a projected place
   (corpus `bp.part.while` rows are invalid programs, so `while ... as` has only the M1 probes).
