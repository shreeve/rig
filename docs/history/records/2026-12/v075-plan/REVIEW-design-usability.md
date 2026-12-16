# Usability review: DESIGN-propagation.md (Rig 0.7.5 items 2-4)

Reviewer: usability seat. "Today" means `origin/projection` 70b3ff74a with `RIG_PROJECTION=1 RIG_SANITIZE=1`
(what 0.7.4 ships), run through `mete run` on the Mac. "Design" means my reading of the revised design text; nothing
of it is built. Programs and outputs: `usability-probes/` beside this file (`t*.rig`, `r2/`, `r3/`, `res1-4.txt`).

## Verdict

The design is a clear usability win: on 12 realistic tasks, the line a newcomer writes first compiles in 2 today and
6 under the design, and after one error message 5 today and 10 under the design. Most of the gain is in item 4:
optional fields read through a `?U` parameter (`u.nick ?? u.name`, `u.nick?`) just work, where today they fail with
messages that say "owns" of something read through a view. Two things need fixing before the owner sees it. Both
come from the same blind spot: **a made leaf** (a call's owned result, `String("x")`, a `catch`'s left side).
- M1 offers `?(J)` even where a leaf is made, and then M3 rejects that fix. For `catch` it also drops today's best
  fix, `catch <dflt`. On `cfg = load(p) catch dflt` this makes the error message worse than today's.
- The task "cached record, else load a fresh one" (`rec = cache.get(k) ?? load(k)`, kept) has no good answer.
  The `?` fix is rejected. M3's "bind the value to a name first" changes evaluation (`load` would always run).
  The working fix, `+(…)`, also clones the fresh record.

## 1. First-try exercise

A newcomer who knows only the teaching model has never seen a join. To them, choosing between two values is just
using a value, so they write it bare. Where a plain owner is bound directly, they write the `?` the model teaches.
"Fix" means: the first error's fix compiles and means what they wanted. `p`, `r`, `cache`, `people`, `dflt`, `local`
are local owners; `u: ?U` and `a: ?P` are parameters.

| # | task, first try | today | design |
|---|---|---|---|
| 1 | count with default: `n = counts.get(w) ?? 0` | ok | ok |
| 2 | record or guest, kept: `p = people.get(id) ?? guest` | no; fix `+(people.get(7) ?? ?guest)` compiles but clones (u02fix) | no; M1 `?(people.get(id) ?? guest)`: fix ok |
| 3 | cached or fresh, kept: `rec = cache.get(k) ?? load(k)` | no; fix `+(… ?? ?load(1))` compiles, clones both | **no; `?` fix fails (M3), "name it" changes evaluation; `+(…)` works** |
| 4 | the same, used: `print((cache.get(k) ?? load(k)).name)` | **no**: asks for a clone for a print (t03c) | ok |
| 5 | view or local, kept: `w = a if a.score >= local.score else local` | no: "incompatible types", no fix (t04b) | no; M1: fix ok |
| 6 | block `w = if …` / `a` / `else` / `b`, both owners, kept | no; per-leaf `?a`, `?b`: fix ok | no; same (M1b skips owners-only): fix ok |
| 7 | `who = match r` / `.found(p) => p` / `.missing => dflt` | no: "incompatible types", no fix (t06) | no; M1b `?match r`: fix ok |
| 8 | `shown = u.nick ?? u.name` | no: offers `+u.name`, which does not fix it (t07b) | **ok** (p3) |
| 9 | `shown = u.nick ?? "friend"` | no: says `u.nick` "owns" (t07c, false) | ok (static leaf: state it, below) |
| 10 | `n = u.nick?` / `n.len` in `-> Int?` | no: says "owns" (t08); `(?u.nick)?` also fails (t08b) | **ok** (o5) |
| 11 | `cfg = load(path) catch dflt` | no; per-leaf `<dflt`/`+dflt` ok, `?dflt` fails (u10q) | **no; M1's `?(J)` fails, `+(J)` needlessly clones, `<dflt` no longer offered** |
| 12 | `cfg = load(path) catch defaults()` | ok (t09) | ok |

**First try: today 2/12, design 6/12. After one message: today 5/12 (2 more need a clone they did not ask for),
design 10/12 (3 and 11 partial).** A model-literate newcomer who writes the outer `?` on 2, 5, 6, 7 succeeds under
the design (today: 5 only, via `?local`, u04). With the `?` written over the whole, 3 and 11 still fail.

Also checked: `best(a: ?P, b: ?P) -> ?P from a, b` / `a if … else b` is ok on both (t04). `label = nick ?? "anon"`
with a local `nick: String?` fails today with a per-leaf message (t11); under the design it gets M1, and the fix
compiles. `?people.get(1)` and `if ?people.get(1) as q` / `k = q.name` both work today (u16, u17).

**Fix for 3 and 11 (recommended, small).** Choose M1's fixes by the kinds of leaf:
- A made leaf rules out the `?` fix.
- An owner leaf in a `??`/`catch` fallback is offered `<d` and `+d` on the leaf, as today's per-leaf message does.

Then 11 reads: `` `load(p) catch dflt` may give `dflt`, which owns a `C`: write `catch <dflt` to move it or `catch +dflt` to clone it ``.

For 3 the design needs one sentence on what a kept join of a view leaf and a made leaf asks for. Three options:
- (a) Offer `+(J)`, accepting the extra clone of the made value.
- (b) Let `+` over a join apply leaf by leaf, as `?` does, with `+` of a made value being that value, so no clone is
  made. This adds no new spelling, and it follows from the leaf-by-leaf rule already proposed.
- (c) Offer the `if cache.get(k) as c` / `+c` / `else` / `load(k)` block (t03e, works today).

I lean to (b). It is the same rule as `?` over a join.

## 2. Surprises

1. **`?match r` vs `match ?r`, and `?if c` vs `if ?o as x`.** The same sigil, one token apart, does different
   things. On the keyword it covers the arm values. On the subject it views what is matched. `?match ?r` is legal
   and will appear: task 7 written with `match ?r` (the model's header habit, as `for p in ?ps`) gets M1b's
   `?match ?r`. Fix: when exactly one leaf is an owner, M1b offers the `?` on that leaf (`.missing => ?dflt`, one
   `?` per path; u06 compiles today). The docs should show the two positions side by side.
2. **`"lit"` vs `0` vs `String("lit")`.** All three are rejected or accepted for different reasons:
   - `?(so ?? "none")` is accepted.
   - `?(oi ?? 0)` is rejected (a view of the temporary `0`).
   - `?(so ?? String("none"))` is rejected.
   - Precedence adds to it: `?oi ?? 0` is accepted and silently copies (u15), while `?(oi ?? 0)` is rejected.
     `?o?` is `?(o?)`, but `?o ?? d` is `(?o) ?? d`.

   Removable (special case 6 below).
3. **Static against an owned String.** Today `k = t if c else "lit"`, with `t` an owned String, is "incompatible
   types `String` and `Static`" (u_lit3). It is accepted bare when `t` is a `?String` parameter (u_lit). The design's
   meet covers `T`/`?T`/`!T` only and never says how `Static` meets `String` or `?String`. Task 9 depends on it. Add a
   row: a `Static` leaf is an established `?String`.
4. **`+` over an optional view does not clone the record.** `x = +cache.get(k)` keeps a view of `cache` (u03clone),
   but `+(cache.get(k) ?? ?d)` clones the record (u02fix). So `+cache.get(k) ?? load(k)` fails (t03f), which is the
   natural fix for task 3. This is outside items 2-4 but is the same idea as "unwrapping is a read": `+` of `(?R)?`
   should give `R?`. Route it to item 6.
5. **M1 says "owns" of a join that is a view.** `(a if c else b).name`, with `a: ?P`, is a `?String` under the
   design, so "owns a `String`" is untrue. M1b's "may give `b`, which owns" is right. Use it for both.
6. **Line vs block joins with owners only.** `w = a if c else b` gets one M1, with `?(…)`. The same choice as a
   block gets two per-leaf errors, and `?if` is never mentioned. Lookalike programs get differently shaped fixes.
7. **The fix "bind the value to a name first"** (M3) is wrong for a conditional made leaf (`?? load(k)`): naming it
   makes `load` run every time. It is impossible for a `catch`'s left leaf: `m = mk()` is "fallible call … must be
   wrapped" (v1).
8. Minor: `?$found: loop` is refused while `?loop` is accepted. A generic body rejects a bare mixed join (M2) that
   the same concrete code accepts.

No mark is demanded that the teaching model does not predict, except in two places: the per-leaf errors of an
owners-only block (item 6 above), and the made-leaf cases (3 and 11), where the model predicts `?` but `?` cannot
work.

## 3. Special cases (rules not implied by the three sentences plus the two guarantees)

| # | rule | implied? | could go? |
|---|---|---|---|
| 1 | Joins meet at `?T`, or at `T` when it copies | yes (use bare; plain data copied) | n/a |
| 2 | Write intent never distributed (`!a if c else !b`) | no; from the ownership principle | keep: dangerous things explicit |
| 3 | Handle leaf beside a view leaf stays a type error (M4) | no | keep for 0.7.5 (rare, good message); revisit with joins in 0.8 |
| 4 | Generic `T` without `Copy`: bare mixed join or unwrap is an error (M2) | no | **could go**: type it `?T` whenever a view leaf exists. Kept, the one-`?` rule then asks for the `?` as anywhere. The cost is that a `T: Copy` instance yields `?T` where concrete code copies (the QINT split) |
| 5 | One level per unwrap; the fallback must match the level; `none` is no `?(R?)` | yes ("unwrapping is a read") | n/a, edge |
| 6 | A string literal is a static view, so `?"lit"` is fine but `?0` views a temporary | half (no view outlives…) | **could go**: treat every literal as static data, so `?0` views a constant (zero cost, no allocation). This removes M3's plain-data branch and surprise 2 |
| 7 | Errors offer only the outer form; the leaf form is also accepted | message policy | **soften**: offer the leaf when it is one owner leaf among views (surprise 1) |
| 8 | M1b only for mixed block joins; owners-only keeps per-leaf errors | message policy | **could go**: one M1b for any kept block join with an owner leaf |
| 9 | No `?` before a labeled loop or a block `catch \|e\|`; no block form in parentheses | grammar limits | keep; list them in the docs |
| 10 | A jump, `panic`, or `none` is no leaf; the `?` evaluates nothing | yes | n/a |

Everything else (made leaves rejected when kept, loans on the whole optional, the union of loans) follows from "no
view outlives what it views" and needs no teaching.

## 4. `?if` / `?match` / `?loop`

Worth having. Without them, the outer `?` works on every join except the block forms. That is itself a special case,
and the owner's "one `?` per path" cannot be written over a block. The cost is three grammar lines with no conflict.

Discovery will be poor on its own. The corpus has 74 `=> ?x` arms against no `?match`, and people reach for the arm
values first. They will find it through M1b, so M1b must fire for owners-only block joins too (special case 8).
The risk is the `match ?r` confusion (surprise 1). Keep the forms, teach them in one table, and have M1b never
produce `?match ?r`.

## 5. Messages

| | clarity | note / better wording |
|---|---|---|
| M1 | 3/5 | Says "owns" of a view. Offers `?(J)` where a leaf is made, and drops `<d`. Use: `` `(a if c else b).name` may give `b.name`, which `b` owns: write `?(a if c else b).name` to view it or `+(…)` to clone it ``. With a made leaf, offer no `?`. For a `??`/`catch` owner fallback: `` write `catch <dflt` to move it or `catch +dflt` to clone it `` |
| M1b | 4/5 | Good ("may give"). Also use it for owners-only block joins. When the subject is `?r` and one leaf is an owner, offer `?dflt` on the leaf |
| M2 | 2/5 | "`fun g[T]` copies a `T`" does not say what is copied or where. Use: `` `o ?? d` copies a `T` out of a view, and a `T` may own a resource: write `?(o ?? d)` to keep a view, or require `[T: Copy]` ``. Put the local fix first, then the API change |
| M3 | 4/5 plain, 2/5 made | The plain-data copy fix is clear. "Bind the value to a name first" is wrong for a conditional leaf and impossible for a `catch`'s left leaf. For those, offer `+(J)` (or `catch <d` / `catch +d`, then `?m.name`) |
| M4 | 4/5 | Clear. "A handle is a shared owner" earns its place. No change |

## Recommendations (for the owner page)

1. Pick M1's fixes by leaf kind: no `?` fix when a leaf is made; offer `<d`/`+d` on a fallback owner. This fixes
   task 11's regression.
2. Settle task 3. My lean is `+` over a join applied leaf by leaf, with no clone of a made leaf. Otherwise offer
   `+(J)` and say it clones.
3. Add a row: a `Static` leaf joins as an established `?String` (tasks 9 and u_lit3).
4. M1b for owners-only block joins too. It never produces `?match ?r`.
5. Optional, each removing a special case: every literal static (`?0` allowed), and generic mixed joins typed `?T`
   instead of M2.
6. Outside items 2-4, for item 6: `+` of `(?R)?` gives `R?`.

---

## Round 2: the revised design (owner page and section 9)

I probed again on projection 70b3ff74a (`RIG_PROJECTION=1 RIG_SANITIZE=1`, through mete). The new probes are in
`usability-probes/r4/` (`w*.rig`), with output in `res5.txt` and `res6.txt`.

### R2.1 Re-scored tasks

| # | first try | revised design, first try | after one message |
|---|---|---|---|
| 1 | `n = counts.get(w) ?? 0` | ok | ok |
| 2 | `p = people.get(id) ?? guest` | M1 | ok: `?(…)`, and `+(…)` |
| 3 | `rec = cache.get(k) ?? load(k)` | M3 | ok: `+(cache.get(k) ?? load(k))`. **Fails if `R` has no clone** (below) |
| 4 | `print((cache.get(k) ?? load(k)).name)` | ok | ok |
| 5 | `w = a if … else local` | M1 | ok |
| 6 | block `if`, owners `a` and `b`, kept | M1 | ok with `?if …`. **The second fix, `+a`, fails**: `b` is still an owner leaf (w5) |
| 7 | `who = match r` / `p` / `dflt` | M1 | ok with `?match r`. **The second fix, `+dflt`, fails**: `p` is a for-use view, so the join keeps a view next to a made value (w4; `+p` and `+dflt` together work, w4b) |
| 8, 9, 10 | `u.nick ?? u.name`, `u.nick ?? "friend"`, `u.nick?` | ok | ok |
| 11 | `cfg = load(p) catch dflt` | M1 | ok: `catch <dflt` (v2) and `catch +dflt` (t10c) both compile today |
| 12 | `cfg = load(p) catch defaults()` | ok | ok |

**First try: 6/12, the same as round 1.** The revision changed messages, not acceptance. **After one message:
12/12 if the newcomer takes the first fix offered.** But three messages still offer a fix that does not compile:
- the clone fix for a block join with two or more owner leaves (task 6);
- the clone fix for a mixed block join (task 7);
- `+(…)` for a type with no clone (task 3 when `R` has a `drop` body).

### R2.2 Each message's fix, checked

| fix | today | under the design |
|---|---|---|
| M1 `?(a if c else b).name` / `+(…)…` | compile (a2; c2) | compile |
| M1 block `?match r` / `?if …` | parse error | compile (the soundness review's grammar build; q9 for an owned subject) |
| M1 block `+dflt` on the leaf | w4: incompatible types | **fails** when another leaf is a view that is not established (M3), and **fails** when another leaf is an owner (w5). Offer the clone on every owner and view leaf (`+p`, `+dflt`: w4b compiles), or offer only the `?` form |
| M1 with a made leaf, `catch <dflt` / `catch +dflt` | compile | compile |
| M1 on the leaf, `.missing => ?dflt` after `match ?r` | compiles (u06) | compiles |
| M3 `+(so ?? String("none"))` | compiles (w3) | compiles |
| M3 `+(cache.get(k) ?? load(k))` | rejected (t03b); twin `+(… ?? ?load(k))` compiles and clones the fresh record (u03fix) | compiles for a cloneable `R`; **fails for an `R` with no clone** |
| M4 `?(a.name if c else h.name)` | compiles (h1, h2) | compiles |

**No-clone types.** A value with a `drop` body has no clone, and neither does any value that holds one (w2, w7:
"`+x` cannot clone a `R`: … move it with `<x`, or pass a view of it"). Today's per-leaf message already leaves out
`+a` for such a type (w8). M1 and M3 must do the same. For task 3 with a no-clone `R`, M3 then has no one-name fix.
It should offer the `if cache.get(k) as c` / … / `else` / … form (t03e), which does not keep either value in one
name.

### R2.3 The two new rules

**"Every literal is static; a `Static` and an owned `String` meet as `?String`."**
- The owner's constraints hold. The literal becomes a constant in read-only data: no allocation, clone, move or
  write, and evaluation order is unchanged.
- **It breaks the "no new rejections" promise unless a typed place still wins.** Today a typed place turns a
  literal leaf into a `String`, and these are accepted:
  - `fun pick(t: String, c: Bool) -> String` / `t if c else "lit"` (w1c);
  - `label: String = <nick ?? "anon"` (w9);
  - `k: String = <t if c else "lit"` (w1b).
  Under a meet at `?String`, each becomes "expected `String`, got `?String`".
- Add one sentence: where an owned `String` is expected (a typed binding, a return type, an owning parameter or
  field), a literal leaf is made a `String` as today, and the meet applies only where no owned type is expected.
  Add w1b, w1c and w9 to PR B's no-new-rejections gate.
- Surprise (mild, consistent with QINT): `a = ?oi ?? 0` copies, while `a = ?(oi ?? 0)` now keeps a `?Int` view of
  `oi`. Both are accepted, and only the second refuses a later `oi = 5`. This is the same split as `p.age` vs
  `?p.age`, so it is teachable, but it belongs in the QINT table.

**"`+` over a join clones only a place or view leaf; a made leaf is taken."**
- The owner's constraints hold: fewer clones and allocations, no new move (a temporary only goes where it was going
  anyway), no write, and the same evaluation order (the lowering is `if (get) |v| clone(v) else load(k)`).
- **The page's caveat is wrong, in the design's favour.** "Visible only through a `drop` body" cannot happen: a
  type with a `drop` body, or one holding such a value, has no clone at all (w2, w7), so `+(a if c else mk())` on it
  is rejected before and after. No program output can see the elision; only allocation counts can. So it is not a
  behaviour change to accepted programs. The page's "one exception" can go, though the `+(` census stays as a
  check.
- **One inconsistency to remove:** `+mk()` on its own still clones (k1), while `+(a if c else mk())` takes the same
  made value. Make it one rule, "`+` of a made value takes it", in or out of a join. That is not observable either.

Neither rule is surprising in use. The literal rule needs the expected-type sentence before it is safe to promise
"no new rejections".

### R2.4 The owner page, read as the owner

**Accurate:** the rule (1-3), `?` before blocks, "a `?` views what follows it", costs, and rows 21-23, 26, 27,
29 and 30. **Inaccurate:**
1. The row `shown = u.nick ?? u.name`, today: the actual message is "type mismatch: expected `String`, got
   `?String`; … write `+u.name` to clone it" (t07b). It is not "says `u.nick` owns"; that text is row 27's case
   (t07c).
2. The row `n = u.nick?`, today: the actual message is "`u.nick` owns a `String?` … write `+u.nick` … or `?u.nick`"
   (t08). "A view cannot give up the resource inside it" is the message for `(?u.nick)?` (t08b).
3. The row `rec = …`, today: "clones both records" is wrong. The offered fix clones whichever record was chosen. The
   waste is cloning the freshly loaded one on a miss.
4. "Every change accepts programs rejected today": not true until the expected-type sentence for literals is in
   (w1b, w1c, w9).
5. "Every error's fix compiles": not yet true for the block clone fixes (w4, w5) or for `+(…)` on a no-clone type
   (w2c).
6. "One exception … visible only through a `drop` body": there is no such case (R2.3). Say instead: "no program can
   observe it; it saves a clone".

**Missing:**
- A numbered decision list with defaults, so the owner can answer "approve the defaults". Candidates:
  1. the rule and `?if`/`?match`/`?loop`;
  2. literals static, with the expected-type sentence;
  3. `+` of a made value takes it, everywhere;
  4. generic `T` without `Copy` joins as `?T` (a plain instance keeps a view where concrete code copies);
  5. `+` of `(?R)?` gives `R?`, under item 6.
- The generic `?T` trade itself, which is a visible semantic choice and appears only in the body (2.1, 9.6).

### Round 2 recommendations

1. Add the expected-type sentence for literal leaves, and put w1b, w1c and w9 in PR B's gate.
2. Choose M1's block clone fix by leaf kind: clone every non-established leaf, or offer only `?match`/`?if`. Add a
   test with two owner leaves and one with a view leaf beside an owner leaf.
3. Never offer `+` for a type with no clone (as today's w8 does). M3 for such a type offers the `if … as` form.
4. Make "`+` of a made value takes it" one rule, not one limited to joins. Drop the page's "exception" sentence.
5. Fix page rows 24, 25 and 28, and add the decision list.
