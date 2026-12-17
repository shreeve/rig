# Rig 0.7.5 items 2-4: read-view propagation across value-producing expressions

**Status: APPROVED by the owner 2026-12-15 21:05 ("approve the defaults"): decisions 1-6 on the owner page, as written.**

## For the owner (one page)

**Your question:** can one outer `?` set read intent across branching, matching, unwrapping and recovery? **Yes**:
one rule, one small syntax addition, no new concept.

**The rule (CORE text):**
1. A value that may come from several places (an `if`, `match` or `loop` value, `a ?? b`, `e catch b`, the value
   `e?` unwraps) is used and kept *leaf by leaf*: a `?` or `+` over it is one on each leaf, and with neither it is
   a read view where any leaf is one, established where every leaf is.
2. Unwrapping through a read view is a read: it gives a read view of the value inside; plain data is copied.
3. A kept view holds every leaf's loan, so an owner leaf takes its one `?`, and a value made in the statement
   cannot be kept as a view; `<` and `!` change their source, so they stay on each leaf.

**Examples** (`a: ?P`, `u: ?U` parameters; `b`, `dflt`, `cache`, `r` local owners; `o: R?`; `U.nick: String?`):

| program | today (0.7.4) | with this design |
|---|---|---|
| `print((a if c else b).name)` | "incompatible types `?P` and `P`" | prints either; nothing kept |
| `k = (a if c else b).name` | "incompatible types" | `` `(a if c else b).name` may give `b.name`, which `b` owns: write `?(a if c else b).name` to view it or `+(a if c else b).name` to clone it `` |
| `k = ?match r` / `.found(p) => p` / `.missing => dflt` | parse error | `k` views `p` (in `r`) or `dflt`; both read-only while `k` is used |
| `shown = u.nick ?? u.name` | "expected `String`, got `?String`; … write `+u.name` to clone it" (which fails) | a `?String`, no mark |
| `n = u.nick?` (in a `-> Int?` function) | "`u.nick` owns a `String?` … write `+u.nick` … or `?u.nick`" | a `?String`; `none` returns `none` |
| `k = ?(o ?? d).name` | "cannot make a view of `o ?? d`" | a view; later `o = none`: "cannot reassign `o` while a read view of it is still in use" |
| `shown = u.nick ?? "friend"` | says `u.nick` "owns" | a `?String`: a literal is static data |
| `rec = cache.get(k) ?? load(k)` | offers `+(… ?? ?load(k))`, which also clones a freshly loaded record | offers `+(cache.get(k) ?? load(k))`: clones only a cached record; `load` runs only on a miss |
| `cfg = load(p) catch dflt` | offers `<dflt`, `+dflt`, and a `?dflt` that fails | offers `catch <dflt` or `catch +dflt` |

**Syntax added:** `?` before a block `if`, `match` or `loop` (`k = ?match r`); three grammar lines, no conflicts.
Taught in one line: *a `?` views what follows it*: `match ?r` views `r`; `?match r` views what the match gives.

**Stays an error:** keeping a view of something you own without its `?`; keeping a view of a value made in the
statement; `<` or `!` over a join; a handle beside a view in one join; anything inside a cell.

**Guarantees, each a gate:** every fix a message offers compiles (a test per message; no clone is offered for a
type without one); nothing accepted today is rejected; every new spelling emits the same Zig as today's
per-branch spelling.

**Cost:** three PRs (unwrapping, joins, grammar), 600-900 lines and ~75 cases, 3-4 builder-days plus an
independent review each; run-time cost zero. Risk medium in the unwrapping PR (the loan covers the whole optional).

**Decisions (defaults first):**
1. Adopt the rule above. Default: yes.
2. Add `?if`, `?match`, `?loop`. Default: yes.
3. Every literal is static data (`?(oi ?? 0)` works); where an owned `String` is expected, a literal still
   becomes a `String`, as today. Default: yes.
4. `+` of a made value takes it, in or out of a join (no clone; unobservable but for fewer allocations). Default: yes.
5. In a generic body, a `T` without `T: Copy` joins and unwraps as a view `?T` (a plain instance keeps a view where
   concrete code copies: stricter, never unsound). Default: yes.
6. Build as three PRs (A unwrapping, B joins, C grammar), after 0.7.4's rule is on by default; `+` of a `(?R)?`
   giving `R?` goes to item 6. Default: yes.

---

Lead designer's text for the panel. Nothing built. Probes: main 236252c0a and the 0.7.4 `projection` branch
70b3ff74a with `RIG_PROJECTION=1` (both `RIG_SANITIZE=1`), section 7. Builds on the 0.7.4 rule
(core-panel/SYNTHESIS.md) and Rule J (projection/NOTES.md, "Joins"). Reviews: REVIEW-design-soundness.md (section
8), REVIEW-design-usability.md (section 9).

## 1. The general rule, and its terms

The rule is the three sentences above. A *join* is `a if c else b`, a block `if` with `else`, `match`, `loop` (its
`break` values), `a ?? b`, `e catch b` (one-line or block handler), and `e?` / `e!` (one leaf; the other outcome
leaves the function). Its *leaves* are the values that may reach it, found through blocks and nested joins by one
walk (section 4 (i)). A jump, `panic`, or `none` where an optional view goes is no leaf. *Established* is 0.7.4's
word: a `?` written in a type or on a value, and what is read from it. A *made* leaf is a value made in the
statement: a call's owned result, a constructor, `String(...)`. A literal is not made: **every literal (a number,
`true`/`false`, a string, an enum or symbol literal) is static data**, so a view of it never ends (today only a
string literal is: section 9.4). Where an owned `String` is expected (a typed binding, a return type, an owning
parameter or field), a literal leaf is made a `String`, as today; the meet in 2.1 applies only where no owned type
is expected.

`+` of a value made there takes it: it is already a value of its own, so nothing is cloned, in or out of a join
(`+mk()` is `mk()`; a part of a made value, `mk().name`, is cloned as today). No program can observe the
difference: a type whose clone could be seen (a `drop` body) has no clone at all (w2, w7). So `+` over a join is
`+` on each leaf: a leaf a place holds, or a view, is cloned; a made leaf is taken.
`<` and `!` change their source (a move empties a place, a write view lets it change), so each stays on its leaf:
"dangerous things explicit", per place.

The teaching model is unchanged; this is sentence 3 ("once established, a read view flows naturally through
subsequent reads") applied to choosing and unwrapping, which are reads.

## 2. The three items

### 2.1 Item 2: a join of an owner and a read view

**What the rule says.** The leaves of `a if c else b` with `a: ?P`, `b: P` are a view and an owner. Each is read
as a bare place is: `a` is copied (a view copies), `b` is read in place. So the join is a `?P` (sentence 1 of
CORE: "reads owners in place"), established only if every leaf is, which `b` is not. Used, it needs no mark;
kept, `b`'s leaf needs its one `?`. A write-view leaf (`w: !P`) joins as a read, never as a write.

**The typing change:** a join's leaf types `T`, `?T`, `!T` meet at `?T` when `T` does not copy, and at `T` when it
does (plain data copied). A `Static` is an established `?String` (CORE: read as one where text is only read), so
`String`, `?String` and `Static` meet at `?String` where no owned `String` is expected (section 1). Today a *bare* mixed join is "incompatible types `?P` and `P`"
(a1, a3, a4, m3), and `t if c else "lit"` with `t: String` is "incompatible types `String` and `Static`" (k3,
k4); with a `?` written or where a view goes, projection already accepts the mixed join (a2, a5, d1, g3, k3).

**Generic bodies.** A type parameter `T` without `T: Copy` is not known to be plain data, so a join or unwrap
through a view in a generic body is `?T`, never a copy; with `T: Copy` it copies. Typing never depends on the
instance (one body, one type), and the one-`?` rule then asks for any owner leaf's `?` as anywhere. Today these
are "`fun g[T]` copies a `T`: write `[T: Copy]`" (c9); no message is added (section 9.6).

**Handle leaves stay an error.** `?(a if c else h).name` with `h: *P` stays "incompatible types `?P` and `?*P`"
(d3): `?h` views the handle. M4 adds the fix that views the field on each leaf, which compiles today (h1, h2).

| program (`a: ?P`, `b: P`, `name: String`, `age: Int`) | result |
|---|---|
| `print((a if c else b).name)` | accepted: a temporary read of either |
| `nm(a if c else b)` with `fun nm(p: ?P)` | accepted: views each leaf for the call (Rule J's bare argument) |
| `n = (a if c else b).age` | accepted: copies the Int; nothing is kept |
| `k = ?(a if c else b).name` | accepted: `k: ?String`; loans `a`'s source and `b` |
| `k = (a if c else b).name`, `x = a if c else b` | rejected: M1; both fixes compile today (t4, c2) |
| `k = ?(a if c else b).name` / `b = P(...)` / `print(k)` | rejected: "cannot reassign `b` while a read view of it is still in use" (a6) |
| `q = pa if c else pb`, `pa: ?Point`, `pb: Point`, Point plain | accepted: a `Point` copy |
| `print(t if c else "lit")`, `t: String` | accepted (today k3 rejects it) |
| `k = t if c else "lit"` | rejected: M1, `?(t if c else "lit")` (compiles today: k3 line 4) |
| `fun pick(t: String, c: Bool) -> String` / `t if c else "lit"`; `label: String = <nick ?? "anon"`; `k: String = <t if c else "lit"` | accepted, as today (w1c, w9, w1b): an owned `String` is expected, so the literal is one |
| `k = ?(a if c else h).name`, `h: *P` | rejected, stays a type error: M4 |

`(a if c else ?b).name` is also accepted (the `?` on the owner's leaf) and is the same program; errors offer the
outer form, except where section 2.4 says.

**Lowering.** What `?(?a if c else ?b).name` emits on projection today: `const k: *const String = &(if (c) a else
&b).name;`. The bare mixed join inserts the unwritten `?` on the owner leaf (Rule J's `bare_parts`): one code
path, the same Zig for each spelling.

### 2.2 Item 3: `?match` (and `?if`, `?loop`)

**What the rule says.** Nothing new: a `?` over a `match` is a `?` on each arm's value (Rule J). The gap is that it
cannot be written: `?match` is a parse error (m1), and a multi-line `match` cannot be parenthesized, since lines
inside parentheses are joined (m6). The same holds for a block `if` (m4) and `loop`.

| program (`a`, `b`, `dflt` owned `String`s; `s`, `t: ?String`; `r` an owned enum) | result |
|---|---|
| `k = ?match n` / `1 => a` / `_ => b` | accepted: `k: ?String`; loans `a` and `b` (= `1 => ?a` / `_ => ?b`, m2) |
| `k = ?if n == 1` / `a` / `else` / `b` | accepted: the same (= m5) |
| `k = match n` / `1 => s` / `_ => t` | accepted, no `?`: every leaf established |
| `k = match n` / `1 => s` / `_ => b`; `k = match r` / `.found(p) => p` / `.missing => dflt` | rejected: M1, fix `?match n` / `?match r` (today "incompatible types", m3, t06) |
| `k = match ?r` / `.found(p) => p` / `.missing => dflt` | rejected: M1 with the fix on the leaf, `.missing => ?dflt` (u06 compiles today); never `?match ?r` |
| `k = ?match n` / `1 => mk()` / `_ => a` | rejected: M3 |
| `k = ?match n` / `1 => a` / `_ => return none` | accepted: a jump is no leaf |
| `k = ?loop` / ... / `break a` | accepted: each `break` value of this loop is a leaf; `loop` is the only loop that gives a value (`for`/`while` never do: f2, f3) |
| `k = ?if c` / `a` (no `else`) | rejected, today's text: "`if` used as a value requires an `else` branch" (q7) |
| `1 => ?match m` / ... inside a `?match n` | accepted: the inner `?match` is a join (projection's walk stops at `(read (match))` and calls it a temporary: q11; fixed in PR C) |

**Lowering.** `const k: *const String = switch (n) { 1 => &a, else => &b };`, byte for byte the per-arm spelling.
Distribution *replaces* the written `(read X)`, X an `if`/`match`/`loop`, by X with a `(read leaf)` on each leaf
(marked written), so the checker, the ownership pass and emit see exactly the per-arm tree; no `read` node stays
over the block, so emit makes no `__rig_tmp` slot, live flag, or `rig.drop` (the grammar lines alone still do:
q1 vs m2, 12 Zig lines; harmless, not equal). PR C's gate: byte-identical emit for every `?match`/`?if`/`?loop`
case against its per-leaf twin, debug and `--release`.

### 2.3 Item 4: owned optionals, `??`, `e?`, `catch`

**What the rule says.** Unwrapping is a read. A read view of an optional, `?o` with `o: R?` (type `?(R?)`), is
unwrapped by `??`, `e?`, `if … as`, and `match` to a read view of its value, `?R`; plain data is copied out, as
today. The header form already does this (`if ?o as x` binds `x: ?R`, lowered `rig.somePtr(&o)`); the expression
forms copy the value out and so reject any value that does not copy ("a view cannot give up the resource inside
it", o2, o4, o5, o8). With that change, Rule J reaches `??`'s left side and `e?`'s operand like any leaf:
`?(o ?? d)` is `?o ?? ?d`, and `?(o?)` is `(?o)?` (`?o?` already parses as `?(o?)`).

One level per unwrap: with `o: (R?)?`, `?o` unwrapped once is `?(R?)`, a view of the inner optional (`*const ?R`,
as `if ?o as x` binds today: c10), and again `?R`. A fallback matches the level: `?(R?)` needs a view of an
optional place or a jump (`none` is a value, not a place).

| program (`o: R?`, `d: R` owned; `r2: ?R`; `h: ?H` with `H.o: R?`; `so: String?`; `oi: Int?`) | result |
|---|---|
| `print((o ?? d).name)` | accepted (as today, o3) |
| `k = ?(o ?? d).name` | accepted: `k: ?String`; loans `o` (the whole optional) and `d` (today o1 rejects) |
| `k = (?o ?? ?d).name`; `v = ?o` / `w = v ?? ?d` | accepted: the same program (today o2/o4 reject) |
| `k = (h.o ?? r2).name` | accepted, no `?` (today p3 rejects) |
| `fun nm(o: ?(R?)) -> (?String)? from o` / `(o?).name` | accepted: `none` returns `none` (today o5 rejects) |
| `k = ?(so ?? "none")`; `shown = u.nick ?? "friend"` with `u: ?U` | accepted: the literal is static |
| `k = ?(oi ?? 0)`, `k = ?(x if c else 0)` | accepted: a `?Int` view of `oi`'s value or of the constant `0` (today e4/c3 reject: view of a temporary) |
| `n = ?oi ?? 0` | accepted, unchanged: the prefix `?` binds to `oi`; copies the Int |
| `k = (o ?? d).name`; `x = o ?? d` | rejected: M1, fixes `?(o ?? d)…` (after PR A) and `+(o ?? d)…` (c1, today) |
| `k = ?(so ?? String("none"))` | rejected: M3, fix `+(so ?? String("none"))` |
| `rec = cache.get(k) ?? load(k)` | rejected: M3, fix `+(cache.get(k) ?? load(k))`: clones on a hit, takes the made record on a miss |
| `cfg = load(p) catch dflt` | rejected: M1 on the owner leaf: `catch <dflt` or `catch +dflt` (today's fixes, which compile) |
| `k = ?(o ?? d).name` / `x = <o` | rejected: "cannot move `o` while a read view of it is still in use" |
| `print((mk() catch d).name)` | accepted |

**The loan, and what `none` means.** A view of an optional's value is a read loan on the optional's place, the
whole `o`: `o = none`, `<o`, `!o`, `!o.take()`, and the end of `o`'s scope write that place and are refused while
the view is in use (n3: the loan `if ?o as x` holds today). `none` means no view was made: `??` takes the fallback
leaf (evaluated only then: n2), `e?` returns `none` before anything is kept, and an optional view result `(?R)?`
holding `none` loans nothing beyond what its `from` names.

Rule J does not reach into `catch` or `??` today (o9, o1); PR A extends `spread` to both. `catch` and `e!` need no
unwrap-through-view rule: a result (`T!`) is never a place (c7), so their left leaf is a call's value, made or an
established view result.

**Lowering.** `?o ?? ?d`: `(rig.somePtr(&o) orelse &d)`. `(o?).name` with `o: *const ?R`:
`&(rig.somePtr(o) orelse return null).name`. `+(cache.get(k) ?? load(k))`: `if (get) |v| clone(v) else
load(k)`. A viewed literal is a constant (`&@as(i64, 0)`, in read-only data). No allocation, no new runtime helper.

### 2.4 The messages (exact)

Each lands in the PR that makes its fix compile, with a test that compiles the fix it offers. `J` is the join as
written (parenthesized when a path `P` follows or it is a `??`, `catch` or ternary; a block form is shown by its
first line, `match r`).

**Only fixes that compile are offered** (a test per message compiles each). A clone fix is offered only when the
type has a clone (no `drop` body inside it: w2, w7, as today's per-leaf message already does, w8), and then on
every leaf that is not made, never on one leaf alone (one clone beside an owner or a view leaf fails: w4, w5).

- **M1, a kept join with an owner leaf and no made leaf** (replaces the per-leaf errors and "owns" for joins):
  `` `JP` may give `L`, which `X` owns: write `?JP` to view it or `+JP` to clone it ``, e.g.
  `` `(a if c else b).name` may give `b.name`, which `b` owns: write `?(a if c else b).name` to view it or `+(a if c else b).name` to clone it ``.
  For a block form `+match` does not parse, so the clone goes on every leaf: `` `match r` may give `dflt`, which
  you own: write `?match r` to view it, or `+p` and `+dflt` to clone it `` (w4b compiles); `` `if a.score >= b.score` may give `a` and `b`, which you own: write `?if a.score >= b.score` to view it, or `+a` and `+b` to clone it ``.
  When the block's subject or header already has a written `?` (`match ?r`, `if ?o as x`), the `?` goes on the
  owner leaves instead (`` write `?dflt` to view it ``; u06). With no clone, the clone half is left out.
- **M1 with a made leaf beside the owner leaf** (no `?` is offered; it would fail): the owner leaf takes today's
  per-leaf fixes, `` `load(p) catch dflt` may give `dflt`, which you own: write `catch <dflt` to move it or `catch +dflt` to clone it ``
  (`?? <d` / `?? +d`; `<b` / `+b` for a branch).
- **M3, a kept view or view-holding value with a made leaf:** `` `cache.get(k) ?? load(k)` may give the new value `load(k)`, and a view of a value made here ends with the statement: write `+(cache.get(k) ?? load(k))` for a value of its own ``.
  With a `?` written: `` a view of the temporary `String("none")` outlives its statement, which drops it: write `+(so ?? String("none"))` for a value of its own ``.
  For a type with no clone there is no one-name fix (a view and a new owner cannot share a name), so the message
  says so and names the form, with no code to paste: `` …, and an `R` has no clone: use each where it is made, with `if cache.get(k) as c` … `else` … ``.
  "Bind the value to a name first" is no longer offered for a join's leaf (it would change evaluation, and is
  impossible for a `catch`'s left).
- **M4, a handle leaf with a path after the join:** `` incompatible types `?P` and `?*P`; a handle is a shared owner: view the field on each branch, `?(a.name if c else h.name)` ``.

## 3. Grammar

```
expr     = value
         | if
         ...
         | "?" operand:if                           → (read)    # `k = ?if c` ... `else` ...
         | "?" operand:match                        → (read)    # `k = ?match n` ...
         | "?" operand:loop                         → (read)    # `k = ?loop` ... `break a`
```

- **No LALR conflict.** `IF`, `MATCH`, `LOOP` are reserved and none is in FIRST(`unary`). The soundness review
  generated the parser with these lines: no conflict (1114 rules, 2187 states); `"?" operand:value` instead
  fails with a conflict, so the check is live.
- **The rewriter lets it through:** `after_value` is false after a prefix `?`, so `if` is the block IF.
- **Where it stands:** wherever `expr` does (binding, `return`, `break`, an arm, a block's last line). Not inside
  parentheses (lines are joined there), as for any block form.
- **Not added:** `?` before a labeled loop (its `break $l ?v` takes it); `!`/`<`/`+` before a block form; `?`
  before a block `catch |e|` handler (it starts with a value and would conflict with `"?" unary`).
- **Editors:** regenerate TextMate, hljs and Vim from Nexus `--describe`; `?` already highlights before a keyword.

Corpus (std, examples, bench, test, Trig): `= match` 248, block `= if` 95, `= loop` 136, arms `=> ?x` 74,
`break ?x` 7. `?match` is an option, never a requirement; M1 is how people find it.

## 4. Soundness

A `?` over a join is the same program as a `?` on each leaf (Rule J), and a bare join's owner leaves get the
unwritten `?`; every leaf is then a view the 0.7.4 checker already judges. The kept view's loans are the union of
its leaves'. A `+` over a join is a `+` on each leaf (a clone, a new owner) or the made value taken. So no new kind
of view or value exists, only new spellings, and soundness reduces to (i) the leaf set is exact, (ii) the
optional-value view's loan is on the right place, (iii) evaluation order is unchanged. The soundness review found
no High hole in ~90 probes on the twins (section 8).

(i) **One leaf walk.** Two exist today: distribution's `Projection.partSlots`/`tailSlot` (blocks, `if`, `match`)
and the loan and keep checks' `sema.yieldedLeaves`/`eachTailPart` (also `??`, `catch`, `e?`, labeled statements,
`raw` blocks, `break` values). PR A builds `partSlots` on the same walk (a slot-yielding `yieldedLeaves`), with a
unit test that, over a fixture of every join form nested in every other (a written `?match` in an arm included),
the slots distribution rewrites are exactly the leaves the loan check sees. PRs B and C extend the one walk and
the test.

(ii) A view of an optional's value loans the optional place, whole, while the view is used; moving, assigning,
write-viewing or dropping it is refused, so the value cannot be taken out, replaced or freed under the view.

(iii) A `?` evaluates nothing; distribution inserts no evaluation and hoists nothing: conditions, subjects,
guards, `??`'s fallback and `catch`'s handler run exactly when they did. A made leaf is made in its branch, held
in a statement slot, and dropped at the statement's end only if made (t1, n2: `mk` runs only on its path,
sanitizer-clean). `+` over a join clones only on the paths whose leaf is a place or view.

| case | what is loaned, for how long | why nothing outlives its source |
|---|---|---|
| payload moved later: `k = ?(o ?? d).name` / `x = <o` | `o` (whole) and `d`, while `k` is used | `<o` writes `o`: refused (n3's loan) |
| `e?` early return: `k = ?(o?).name` | `o`, from the unwrap; on `none`, none is made | the `none` path leaves before `k` exists |
| `e?` with a view result, `-> (?String)? from o` | the caller's argument, through `from o` | 0.7.4 calls rule (c11) |
| made fallback: `?(so ?? String("x"))`, `?(mk() catch d)` | a statement-scoped view of the temporary | kept: M3; used in the statement: dropped at its end |
| `catch |e|` handler giving a view of `e` | none: `e` ends with the handler | kept: rejected, as any view of a name that ends first |
| nested `o: (R?)?` | `?(R?)` then `?R`, every level loans `o` | each level reads the same place |
| optional inside a view, `(h.o ?? r2).name` | `h`'s and `r2`'s own loans | nothing new is loaned |
| handle `s: *H` / write view `w: !H` | `?(s.o ?? d)` as `?s.name` (no alias can assign through it: c3); `?(w.o ?? d)` freezes `w.o` (c4) | today's rules |
| a cell, `?(c.o ?? d)` | none: rejected | nothing reaches inside a cell |
| join and write in one statement, `f((a if c else b).name, !b)` | the statement read of `b` | refused as `f(b.name, !b)` is (d2) |
| generic `?(T?)`, no `T: Copy` | `?T`, loans its leaves' sources | stricter than a copy for a plain instance, never looser |
| viewed literal, `?(oi ?? 0)` | `oi` on that path; a constant on the other | a constant lives for the whole program |

## 5. What stays an error, and why

1. A kept view of a join with an owner or write-view leaf, with no `?`: the one `?` between a view and its owner.
2. A kept view of a made leaf: it would outlive its statement. `+(…)` is offered (M3).
3. Taking a join that has a view leaf (`<(…)`, an owning parameter, returning a `P`): a view cannot give up what
   it views; `+(…)` clones, explicitly.
4. `<` and `!` over a join: each stays on its leaf (a move or a write changes that place).
5. A handle leaf beside a view leaf (M4); nothing reaches inside a cell; no view of a temporary outlives its
   statement; nothing changes what a read view sees while it is in use.
6. Spelling limits: no `?` before a labeled loop or a block `catch |e|` handler; no block form in parentheses.

## 6. Cost and risk

Prerequisite: 0.7.4's projection rule on by default.

| PR | change | size | risk |
|---|---|---|---|
| A, item 4 | one leaf walk and its test; `synthCoalesce`/`synthPropagateNone`: through a read view, a value that does not copy gives `?inner`, one level per unwrap; the unwrap's loan on the whole optional (the `if ?o as` path); `spread` into `??`, `catch`, `e?`; emit `rig.somePtr(...) orelse ...`; every literal static (viewed literals emitted as constants); M3 | 300-450 lines, ~35 cases | medium: the loan's place; `e?` with defers; nested levels |
| B, item 2 | join typing: `T`/`?T`/`!T`/`Static` meet (an expected owned `String` still makes a literal one); generic `T` without `Copy` gives `?T`; unwritten `?` on owner leaves; `+` of a made value takes it, in or out of a join; M1 (all forms, by leaf kind and clone), M4 | 200-300 lines, ~30 cases | low-medium: only programs rejected today change; gate includes w1b, w1c, w9; a census of `+` over made values confirms fewer clones, same output |
| C, item 3 | grammar (3 lines); distribution replaces `(read X)` (no temp slot); nested `?match` (q11); `break` leaves; M1's block forms; editor grammars | 100-180 lines, ~15 cases | low: byte-identical emit gate |

About 3-4 builder-days plus an independent review per PR, in the order A, B, C. Gates per PR: no new rejections
(every accepted program unchanged, same emit), each message's fix compiled, the reviews' required cases (section
8) under `RIG_SANITIZE=1` and `--release`, and the 0.15% check-cost bar. Run-time cost zero by construction.

## 7. Evidence (probes)

Files: <scratchpad, not kept>/p075 and p075r (scratch, summarized here); the reviews'
probes are in soundness-probes/ and usability-probes/ beside this file.

| probe | what | main | projection | design |
|---|---|---|---|---|
| a1 / a3 / a4 | mixed join: printed / kept `.name` / `.age` | incompatible types | same | accepted / M1 / copy |
| a2, a5 | mixed `?(…)`, mixed argument where a view goes | rejected | accepted | accepted |
| a6, t2 | kept `?(…)`, then reassign `b` | | rejected with the loan on `b` | same |
| t3 | owner-only `k = (a if c else b).name` | rejected | offers `+(…)`, `?(…)` | M1 |
| t1, n2 | made leaf runs only on its path | `mk` once, clean | same | same |
| m1, m4 / m2, m5 | `?match`, `?if` / per-arm `?` | parse error / accepted | same | accepted, same Zig |
| m3 | mixed arms, bare | incompatible types | same | M1, `?match n` |
| o1, o2, o4, o5, o7, o8 | views of owned optionals' values | rejected | rejected | accepted |
| o3 | `print((o ?? d).name)` | accepted | accepted | accepted |
| o6, p3 | `(h.o ?? r2).name` through `h: ?H` | expected `R`, got `?R` | same | accepted |
| o9 | `?(mk(true) catch d).name` | rejected | asks `?d` | M3 |
| n1, n3 | nested `if ?o as x`; `o = none` under it | accepted; refused | same | the loan item 4 reuses |
| e1 | emit of `if ?o as x` | `rig.somePtr(&(o))` | | item 4's lowering |
| h1, h2 | `?(a.name if c else h.name)`, `h: *P` | | accepted | M4's fix |
| c1, c2 | `+(o ?? d)`, `+(a if c else b).name` | | accepted | M1's clone fixes |
| c3 / c4 | `?(oi ?? 0)` / `?oi ?? ?z` | | rejected / accepted | both accepted |
| c5, k3 | `?(s if c else t)` with `t` a Static; `?(t if c else "lit")` | | accepted | accepted |
| k3, k4 | bare `print(t if c else "lit")`, `String(t if c else "lit")` | | incompatible types `String` and `Static` | accepted |
| k1, k2 | `+mk()`; `+(m.get(k) ?? ?mk())` | | accepted (k2 clones the made record) | `+(m.get(k) ?? mk())` takes it |

## 8. Review response (soundness review, REVIEW-design-soundness.md)

No High findings. The seven Mediums:

1. **Nested optionals.** One level per unwrap; `(R?)?` unwraps to `?(R?)` (c10), then `?R`; the first-level
   fallback is a view of an optional place or a jump (2.3, section 4).
2. **Handle leaves.** Stay an error; M4 offers the field-per-branch fix, which compiles (h1, h2).
3. **Generic joins.** Settled differently after the usability review (9.6): a generic `T` without `T: Copy` is not
   known plain, so a join or unwrap through a view is always `?T`; typing never depends on the instance, which was
   the soundness concern; with `T: Copy` it copies.
4. **Messages.** Section 2.4, chosen by leaf kind so every fix compiles; kept `??`/`catch` joins use M1, not
   per-leaf errors whose `?o` fails (e5). A test compiles each offered fix.
5. **Literals.** Now: every literal is static data, so `?(oi ?? 0)` is accepted like `?(so ?? "none")` (9.4).
6. **`?match` emit.** Distribution replaces `(read X)`, so no temp slot; byte-identical gate in PR C; nested
   `?match` in an arm is a join (q11).
7. **Two leaf walks.** One walk in PR A, with the equality test (section 4 (i)).

Also: `?loop` covers every value loop but a labeled one; `?if` without `else` keeps today's error. Required cases
from the soundness review (b1/h1, b11/q8, b7b/q5, c1/c2, c4, d1/d1b, the made `catch` left both ways, g8) are
gates of the PR that touches each.

## 9. Usability response (REVIEW-design-usability.md)

First try: 2/12 today, 6/12 in the reviewed design; after one message 5/12 and 10/12. The changes below fix the two
partial tasks (3 and 11), so after one message the design should reach 12/12; to be re-run on the build.

1. **Made leaves (task 11).** Rule: every message's fix compiles. Fixes are chosen by leaf kind: no `?` is offered
   when a leaf is made; an owner fallback beside a made leaf gets today's `catch <dflt` / `catch +dflt` (2.4).
2. **Cached or fresh (task 3).** One name cannot keep "a view into `cache`, or a new record": a view needs
   `cache`, a new record needs an owner. Within the constraints (no implicit clone or allocation), the best explicit
   spelling is `rec = +(cache.get(k) ?? load(k))`: `+` over a join goes on each leaf, so a cached record is cloned
   (explicitly, by the written `+`) and a fresh one is taken as made; `load` runs only on a miss, and nothing is
   cloned twice. M3 offers exactly that. The alternative that clones nothing keeps the two cases apart:
   `if cache.get(k) as c` / `use(c)` / `else` / `use(load(k))`. Related, outside items 2-4 (to item 6): `+cache.get(k)`
   today keeps a view of `cache` instead of cloning the record (u03clone); `+` of a `(?R)?` should give an `R?`.
3. **`?match r` vs `match ?r`.** One line in CORE and the docs: *a `?` views what follows it*: `match ?r` views `r`,
   `?match r` views what the match gives (same for `if ?o as x` / `?if c`). M1 never produces `?match ?r`: when the
   subject or header already has a `?`, the fix goes on the owner leaf (`.missing => ?dflt`).
4. **Literals.** Taken: every literal is static data, so a view of one never ends (zero cost: a constant in
   read-only data, no allocation). This removes the `"lit"` / `0` split and M3's plain-data branch. A `Static`
   meets an owned `String` at `?String`, as an established view: `print(t if c else "lit")` works, and keeping
   it asks for `t`'s `?`.
5. **M1 wording.** "may give `L`, which `X` owns" for every join; "owns" is no longer said of a view.
6. **Special cases removed.** (a) M2 is gone: a generic join or unwrap through a view is `?T` without `T: Copy`
   (the cost: a plain instance keeps a view where concrete code copies; stricter, never unsound). (b) Literals:
   all static. (c) M1b's split is gone: one M1 for owner-only and mixed joins, line or block. Kept, as the
   reviewer advised: write intent per leaf, handle leaves (M4), and the grammar limits (labeled loop, block
   `catch |e|`).

**Round 2.**
1. **Fixes that fail.** Clone fixes go on every non-made leaf or nowhere (w4, w5), and never for a type without a
   clone (w2, w7); M3 then names the `if … as` form instead of a fix (2.4).
2. **Literals.** The expected-type sentence is in (section 1): where an owned `String` is expected, a literal is a
   `String` as today, so w1b, w1c, w9 stay accepted and join PR B's gate. Nothing accepted today is rejected.
3. **`+`.** "`+` of a made value takes it" is one rule, `+mk()` included (which also accepts `+mk(1)` for a no-clone
   `R`, w2); the "exception" line is gone, since no program can observe it.
4. **Owner page.** Rows for `u.nick ?? u.name`, `u.nick?` and `cache.get(k) ?? load(k)` now quote today's errors;
   the two guarantees are stated as gates; a decision list with defaults ends the page. The `a = ?oi ?? 0` (copy)
   vs `a = ?(oi ?? 0)` (view) split goes in the QINT table, as `p.age` vs `?p.age`.

## 10. Errata (the lead's decisions, 2026-12-16)

Found while the cases were written from this design before the code (PR #1530); decided by the lead within the
owner-approved design. The cases pin these.

1. **M1's and M3's quote (2.4).** J is always parenthesized when it is a `??`, `catch` or ternary join, as 2.4's
   rule says: M1's `(load(p) catch dflt) may give ...`, M3's `(cache.get(k) ?? load(k)) may give the new value
   ...`. The bare quotes in 2.4's examples are errata.
2. **M1's owner wording (2.4)** (revised by the lead). The message never says "you". When a leaf is itself the
   owner it needs no clause: "may give `b`", "may give `dflt`", "may give `a` or `b`". When a leaf is a path, the
   clause names its owner: "may give `b.name`, which `b` owns"; with several, every owner, in source order ("which
   `b` and `e` own"). The examples that say "which you own" are errata. An unwrapped optional leaf is quoted as written:
   "`(o ?? d)` may give `o` or `d`: write …" (both whole-leaf owners, so neither takes the clause).
   "May give" always joins the leaves with "or", since a join gives one of them; the owner clause joins with "and",
   naming everyone whose value is kept in view: "may give `b.name` or `e.name`, which `b` and `e` own".
3. **M3 on a block form (2.2 q10, 2.4)** (revised by the lead). `+(J)` cannot apply to a block (`+match` does not parse and is not being
   added). For a made arm of a block form, M3 offers the per-leaf fix that keeps evaluation order: the made arm
   stays and `+` goes on every other leaf (`1 => mk()` / `_ => +a`), M1's block rule with decision 4. Binding the
   temporary first (`t = mk()`) is not offered: it would run `mk()` on every path (2.4).
4. **`?` before a block `catch |e|` (3, "Not added").** It parses as `(?e) catch`, since a prefix `?` binds to its
   operand, and main's check error for it is right: there is no parse-error case.
5. **"Compiles today" claims (2.1, 7), against main c1a374d70.** `+(a if c else b).name` (c2) does not compile on
   main ("incompatible types `?P` and `P`"): it is a PR B contract. These rows, given as new, are accepted on main
   and are guards: `nm(a if c else b)` (a5); `q = pa if c else pb` for a plain `Point`; a write-view leaf joined
   and used; `print((mk() catch d).name)`.
