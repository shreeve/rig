# CORE panel, 0.7.4: "express intent once" (the intent analyst)

Answers OWNER-INPUT-1215.md and OWNER-INPUT-1215b.md. Every verdict below was run, not read off the spec.

Builds: origin/projection at 34ccc34f8 (8d24183be plus main), built with `mete run -t`; one binary, flag off is
main (NOTES: byte for byte), flag on is `RIG_PROJECTION=1`. 91 probe programs, `rig check`, `rig run` (debug), `rig emit`
(debug) on both arms; 31 `rig build --release` roots for the accepted pairs. Sources, scripts, every verdict and error
text: `intent-probes/` beside this file (`verdicts.txt`, `cmp.txt`, `cases/`). The conditional probes ran before the
builder's join rule: they show the build as it is.

Probe types: `obj Person` (`name: String`, `age: Int`), `obj Dept` (`manager: Person`), `fun first[T](xs: ?List[T]) -> ?T`.

## 1. The brief's examples, run

OK = accepted, runs, prints what it should. REJ = rejected; the first error is quoted.

### Sections 1-3

| case | main | projection |
|---|---|---|
| `print(p.name)`, `p` an owner | OK | OK |
| `name = ?p.name`, owner | OK | OK |
| `age = p.age` | OK | OK |
| `name = p.name`, owner | REJ: "`p.name` owns a `String`, which can't be copied by `=`: write `+p.name` to clone it or `?p.name` to view it" | same |
| §2 `report(p: ?Person)`: `name = p.name` | REJ, the same text | **OK** |
| `for p in ps` / `name = ?p.name` (`ps` an owner) | OK | OK |
| `for p in ?ps` / `name = p.name` | REJ: "`p.name` owns a `String` ... `?p.name` to view it" | **OK** |
| `for p in ?ps` / `name = ?p.name` | OK | OK |
| `for p in ps` / `name = p.name` | REJ (same text) | REJ (same text) |
| kept after the loop: `for p in ps` / `k = p.name` | REJ: "a view of `p.name` is kept here, so it is written `?p.name`" | same; offers no header fix |
| kept after the loop: `for p in ?ps` / `k = p.name` | REJ (same) | **OK** |
| `ps: ?List[Person]` parameter, `for p in ps` / `name = p.name` | REJ | **OK** |

So §3's two spellings are both accepted with the rule, and only the first on main (main's header `?` covers `p`, not a
new view of `p.name`). Zig of `for p in ?ps / name = p.name` (flag on) = `for p in ?ps / name = ?p.name` (main): same.

### Section 4: calls and chains

| spelling | `rs` an owner, main | owner, projection | `rs` a `?List` parameter, main | view, projection |
|---|---|---|---|---|
| `name = ?first(rs).name` | OK | OK | OK | OK |
| `name = first(?rs).name` | **REJ**: "... write `+first(?rs).name` to clone it or `?first(?rs).name` to view it" | OK | REJ (same) | OK |
| `name = first(rs).name` | REJ: "... write `+first(rs).name` ... or `?first(rs).name` to view it" | REJ (same text) | REJ | **OK** |
| `name = ?first(?rs).name` | OK | OK | OK | OK |
| `first(?departments).manager.name` | REJ | OK | REJ | OK |
| `?first(departments).manager.name` | OK | OK | OK | OK |
| `first(departments).manager.name` | REJ | REJ | REJ | **OK** |
| `d = first(?departments)` / `name = d.manager.name` | REJ | OK | | |
| `d = first(departments)` | REJ: "`first(departments)` keeps a view of `departments` while `d` lives; write `first(?departments)`" | same | | |

Same code, every accepted pair, debug emit and the `--release` root module, and the same output (`cmp.txt`, 20 pairs):
`first(?rs).name` (on) = `?first(rs).name` (main) = `?first(?rs).name` (main); `first(rs).name` with `rs` a view (on) =
`?first(rs).name` (main); `first(?departments).manager.name` (on) = `?first(departments).manager.name` (main) =
`?first(?departments).manager.name`; the split form; `report`'s bare (on) = its `?` (main); a `?@` method's bare
`@name` = `?@name`; a field of a handle-held object `r.name` / `r.hc` (on) = their `?` forms (main). Also `?` forms
flag on = flag off. No pair differed.

**The brief's questions.** (1) Both call spellings: accepted with the rule, same machine code. Main accepts only
`?first(rs).name` (and the double). (2) The third, `first(rs).name`: accepted when `rs` is a read view; rejected when it
is an owner. (3) The deep chain takes **one** `?` from an owner, at either end, and **none** from a read view.

Diagnostics today suggest the outer spelling for the chain (`?first(rs).name`) and the inner one for the split
(`first(?departments)`): two answers to one question. Recommend `first(?rs).name` as canonical (section 4).

### The conditional cases (OWNER-INPUT-1215b), before the join rule

`a`, `b` read views (`?Person` parameters) unless said; "join" marks the cases the builder's join rule must change.

| case | main | projection | join? |
|---|---|---|---|
| `print((a if c else b).name)` | OK | **REJ**: "cannot make a view of `a if c else b`: it may be `a`, a value a name holds, which a view of the branching value would copy; put the sigil on each branch: `?(?a if c else ?b).name`" | yes: a regression (engineer E1) |
| `print(ln((a if c else b).name))` | OK | REJ (same) | yes: regression |
| `name = ?(a if c else b).name` | REJ: "cannot make a view of `a if c else b` ..." | REJ (same) | yes |
| `name = (a if c else b).name` | REJ: "`a if c else b.name` owns a `String` ... or `?a if c else b.name` to view it" | REJ: "cannot make a view of ..." | yes |
| `x = a if c else b` / `name = x.name` | REJ | **OK** | no: works today |
| `print((o ?? d).name)`, `o: (?Person)?`, `d: ?Person` | OK | **REJ** (same message) | yes: regression |
| `name = (o ?? d).name`, `name = ?(o ?? d).name` | REJ | REJ | yes |
| `a`, `b` owners: `print((a if c else b).name)` | OK | OK | no |
| owners: `name = (a if c else b).name` | REJ: "... or `?a if c else b.name` to view it" (parentheses lost) | same | no (correct: needs a `?`) |
| owners: `name = ?(a if c else b).name` | REJ: "put the sigil on each branch: `?(?a if c else ?b).name`" | same | distribution (below) |
| owners: `name = (?a if c else ?b).name` | REJ: "... or `??a if c else ?b.name` to view it" | **OK** | no: works today |
| mixed (`a` view, `b` owner): print, keep, `?(...)` | REJ: "incompatible types `?Person` and `Person`" | same | typing (below) |
| mixed: `name = (a if c else ?b).name` | REJ | REJ: "cannot make a view of `a if c else ?b` ..." | yes |

Findings: (i) the E1 regression is real: three programs main accepts are rejected with the flag on, so "nothing main
accepts is rejected" is false today (the corpus has no branch of read views). (ii) Main prints a branch without its
parentheses in two messages, so its offered fix (`?a if c else b.name`, `??a if c else ?b.name`) is wrong code. (iii)
Main's own suggestion `?(?a if c else ?b).name` takes three marks for one intent.

## 2. Every `?` still required, classified

(a) memory safety, (b) needed to tell copy, view and move apart, (c) intent: inferable, but marks something, (d) redundant.

**No `?` is needed for memory safety.** Every verdict is the loan check's on the `?` twin (spec item 5); writing or
leaving out a `?` never makes an unsafe program safe. Safety comes from rules that hold in every spelling:
temporaries (`k = ?mk().name`: "a view of the temporary `mk()` outlives its statement"), a cell's contents (below), no
view outliving its owner (`fun nm(p: Person) -> ?String` / `p.name`: "a parameter taken by value belongs to this
function"), write-view exclusivity. None of them is a `?` rule.

| # | where a `?` is required | example | class | why; could the compiler infer it under §6? |
|---|---|---|---|---|
| 1 | keeping part of a local owner (corpus `path.own/ofld/obind/oif`) | `name = ?p.name` | c | Under §6 the bare form has one legal meaning: `<p.name` is legal but must be written (no implicit move), `+` likewise. Inference is cheap (any owner becomes a start). But the `?` is where a **new loan on a mutable owner** starts: `p` is frozen until `name`'s last use. Inferred, the error appears later at `p = ...`, on a line with no mark. Keep: "make consequences explicit". |
| 2 | keeping a whole owner | `k = ?rr` | b | Bare `rr` already moves where it leaves for good (`return rr`, last value), so a bare keep would mean move in one place and view in another. Main asks: "write `<rr` to move it, `+rr` to clone it, or `?rr` to view it". |
| 3 | keeping part of a write view, `@` of `!@` included (`path.wpar/wself/wpay/held/wfor`) | `k = ?w.name`; `k = (?@).nm()` | c | Inferable, same as 1. It freezes a write view: writes through `w` fail until the view's last use. The `!` was write intent; read intent is a second, different intent. |
| 4 | a header over an owner or write view, a name's part kept (B+; `hdr.own/...`, `bp.*`) | `for p in ps` / `k = ?p.name`, or `for p in ?ps` | c | Row 1 at one remove: the loan is on `ps`. Inferable (cheap). Not a view: nothing between `ps` and `p` says read. The `?` may stand on the header (once for the loop) or on the keep. |
| 5 | a call given an owner, its result kept (`path.ocall/opass`) | `first(?rs).name`, `?first(rs).name`, `d = first(?rs)` | c | Not a view: nothing at the call says read; the loan on `rs` hides in `first`'s signature. Inferable from the signature, cheap (Q1 already computes it), but then a reader must open `first` to learn that `rs` is frozen. Keep one `?`, either end. |
| 6 | a local handle or box as the root (Q3, `path.hnd/box`) | `s = *mk()` / `k = ?s.name` | c | A handle is a (shared) owner; as row 1. |
| 7 | a view of plain data | `a = ?p.age` | b | Bare copies; `?` asks for a view instead. Both are legal and differ only in cost, type (`?Int`), and what a cell's own calls show. Needed to say which. Rare. |
| 8 | a generic call given an owner's part | `id(?pp.name)` | c | As row 1: main and the rule say "`id` takes ownership of a `String` ... write `+pp.name`"; `T = ?String` needs the `?`. From a view, `id(p.name)` already infers `T = ?String` (on: OK, main: REJ). |
| 9 | a read view in an owned list, bound by a loop (E2) | `vs: List[?Person]` / `for v in vs` / `k = ?v.name` | **d** | `v` *is* a read view (its type), as `vs[0]` is: `k = vs[0].name` is accepted with the flag, `for v in vs` / `k = v.name` rejected on both. Fix: a name a header binds to a view-typed element starts a path. Cheap; Q2's own reasoning; owner agreed. |
| 10 | a Cell value reached through a read view | `r: ?CR`, `k = ?r.c` (`c: Cell[Int]`) | **d** | Flag on, `k = r.c` is rejected ("write `?r.c` to view it") while `?r.c` is accepted and runs. The spelling rule excludes the Cell; nothing about safety needs that (below). |
| 11 | a join of read views | `(a if c else b).name`, `(o ?? d).name` | **d** | The branch's value has type `?Person`; `x = a if c else b` / `x.name` is accepted and checked. Rule: a join is a read view when every incoming value is one (existing, or written `?`); its loans are every leaf's. Sound by the bind-then-project twin. In progress. |
| 12 | `?` outside a branch over owners | `?(a if c else b).name` rejected; `(?a if c else ?b).name` OK | **d** | One `?` already says read for both paths. Rule: a `?` on a branch distributes to its leaves (`?(a if c else b)` means `(?a if c else ?b)`); the twin is accepted with the flag. Cheap desugaring, sound by the twin. |
| 13 | mixed leaves, used only | `print((a if c else b).name)`, `b` an owner | (type error today) | Not a `?` rule: "incompatible types `?Person` and `Person`". A use may read `b` in place, so the join could type as `?Person` for the statement. A new typing rule, sound for uses; a keep then needs `?b` (row 1). Optional. |

Counts: (a) 0, (b) 2 (rows 2, 7), (c) 5 kinds (rows 1, 3, 4, 5, 6; row 8 is row 1 again), (d) 4 (rows 9-12), plus row 13,
a type error rather than a `?`. Declarations (`p: ?Person`, `?@`, a `?T` field) are where intent is expressed once;
they are not counted.

**Every (c), challenged.** All five are cheap to infer and stay sound: the loan check is unchanged, so no guarantee in §6
breaks. What inference loses is the one visible sign that something you own or may write is now frozen. The rule then
reads "keep anything bare", and CORE's principle ("creating a retained read view is explicit") goes; the error for a
later `p = ...` or `!w...` points back to a line with no mark. That is the "dangerous things explicit / make consequences
explicit" line. Recommendation: keep rows 1, 3-6 as the **one** `?` per ownership path.

**Cell, exactly.** Two separate rules. (1) Nothing reaches *inside* a cell, in any spelling: `print(r.hc[0])`,
`k = r.hc[0]`, `?r.hc[0]`, `+r.hc[0]` are all rejected on main and on: "cannot read or overwrite an element of a
`Cell[List[String]]` in place: its elements are handles, which would be copied out or released while the cell holds them".
A cell changes through its own calls even while read views of it exist, and from other tasks, so a place inside it could
be freed under any reader. This must stay, and it is not a `?` rule. (2) The projection's own exclusion of a `Cell`
value (`k = r.c`) is not needed: its twin `?r.c` is legal and checked the same. Drop it; keep rule 1. Handles and nesting
are fine today: `r.hc.len`, `k = r.hc` (a `*Cell` field), `r.name` through `x.h` (`h: *CR`) all match their `?` twins,
same Zig. E3's `r.hc[0]` cannot regress: rule 1 rejects it first.

## 3. Cognitive load

Sample: Trig `src/module/resolver.rig`, 29 lines: 969, 983-984, 991-994, 1095-1098, 1134-1137, 1143-1145, 1169-1176,
1194-1196 (`load_module_from_imports` and `load_module_from_target_export_or_import`). The `?` positions the rule makes
redundant were confirmed with `RIG_PROJECTION_STATS=1` on `rig check` of this file.

Lookups needed to place the *minimal* `?` (D: a declaration on another line; T: an intermediate expression's type; M:
a checker rule beyond "keep or use": B+, Q1, handles read through):

| site | main | rule |
|---|---|---|
| 983 `contents_of(?@data.package_json_info_cache, scope)` | D (`from cache`) | D, D (`!@` at line 969: in a `?@` method it is redundant) |
| 983 outer `?contents_of(...).fields.imports` | D (`imports` not plain), T (through `*Frozen`) | D (result `?PackageJson from cache`), T, M (Q1) |
| 992 `?name` | D (result owned: a use) | D |
| 993 `if matched as m` | M (B+: for use) | M |
| 994 five `?` arguments | D (result `Resolved?`: uses) | D |
| 1098 `target_string = ?target.string` | D (`string` not plain) | D (`target: ?JSONValue`) |
| 1136, 1144 `for ... in ?parts` | 0 | 0 |
| 1169 `for e in ?target.items` | M | D, M |
| 1170, 1174 `?e.key`, `?e.value` | D, T each | 0 (`e` from a view header) |
| 1194, 1195 header and `?item.value` | 0, D | D, 0 |
| **total** | **D 8, T 3, M 2 = 13** | **D 8, T 1, M 3 = 12** |

Marks: 16 `?` written; main requires 5 (983 inner and outer, 1098, 1170, 1174), the rule 1 (983 inner); the other 11
are optional in both. So the rule removes four of five required marks at equal lookup cost: it trades lookups of the
*value* (is it plain? what is the element type?) for lookups of the *root* (is it a view?), plus Q1. Two other costs:
a reader of `condition = e.key` must now find the types to know it is a view and not a copy (4 sites here); a parameter
changed from `?T` to `!T` or an owner turns each bare keep into an error at the keep (good messages, but churn). Writing
`?` on every keep stays legal and silent, so a writer who wants main's zero-lookup habit keeps it.

## 4. The owner's three sentences, and the recommendation

> Use a value without a mark. Write `?` to keep a read view. Once established, a read view flows naturally through
> subsequent reads.

Where they predict wrong:

| case | prediction | actual | fixable by a general rule? |
|---|---|---|---|
| joins of views, `(a if c else b).name`, `(o ?? d).name` | OK | REJ (and E1 rejects even the read) | yes: the join rule |
| `?(a if c else b).name` over owners | OK, one `?` | REJ: three marks | yes: `?` distributes to a branch's leaves |
| `for v in vs`, `vs: List[?R]` | OK | REJ | yes: a view-typed element starts (E2) |
| `k = r.c`, a Cell through a view | OK | REJ | yes: drop the Cell-value exclusion |
| mixed join used: `print((a if c else b).name)` | OK (a use) | type error | yes, a typing rule; keeps still need `?b` |
| `print(r.hc[0])`, inside a cell | OK (a use) | REJ in every spelling | **no: safety.** A cell's contents are reached only by its calls |
| `k = ?mk().name`; `-> ?String` of a by-value parameter | OK (a `?` keeps) | REJ | **no: safety.** No view outlives what it views |
| `n = p.n` with `p: ?P`, `n: Int` | a view flows | a copy | no, and harmless: "plain data is copied" |
| `!ps.push(...)` while a view of `ps` lives | silent | REJ | **no: safety.** Nothing changes what a read view sees |

So three sentences cover every `?` rule once the four fixable rows land, but not the safety rules, which never mention
`?`. The teachable set is five lines: the three, plus "Plain data is copied" and "No read view outlives what it views,
and nothing changes what it sees (except a cell's own calls)".

**"A kept read view has one `?` between it and its owner."** Exact for the build with two readings made explicit: a `?`
in a type counts (a `?T` parameter or field, `?@`), and more `?` are silent. It predicts rows 1-6 and Q1 (the `?` may stand
at either end). It is wrong today only where the four fixable gaps are, and for plain data (a copy, not a view). With a
call over two owners (`pick(?a, ?b).name`) it means one per owner, or one outside (`?pick(a, b).name`). **"Express read
intent once along each ownership path"** is the same rule as a principle, and the better CORE headline: it explains why
a write view needs its own `?` (its path carried write intent, not read), why a join needs one per owner leaf or one
over the join, and why a call given an owner needs one.

**Recommendation.** Yes, one coherent rule gives "express intent once": **a start is any value of a read view type, or
a place written with `?`; every read-only step from a start is a start** (field, index, slice, optional, payload, loop
element, a call whose viewed arguments are starts, a join whose every leaf is a start, a `?` over a branch distributing
to its leaves). Starts follow the value's type plus the written `?`, not syntactic kinds, which also answers engineer
E7: a written `?x` *is* a `?T` value. Unavoidable exceptions, each with its reason: (1) from an owner, write view or
handle, the first keep takes one `?` (a new loan on something you own or may write: a consequence made explicit); (2)
a whole owner keep chooses `<`, `+` or `?` (bare already moves at `return`); (3) plain data copies, `?` for a view of it;
(4) no place inside a cell (safety); (5) no `?` extends a lifetime (safety); (6) owner types expected take `+` (no
implicit clone).

Beyond what is built, each step and its soundness: (1) the join rule, which also fixes the E1 regression: sound, the twin
is bind-then-project; (2) `?` distributing over a branch: sound, its twin is accepted; (3) E2, header names bound to
view-typed elements: sound, Q2's twin `vs[0]`; (4) drop the Cell-value exclusion: sound, its twin is legal, interior ban
unchanged; (5) optional: mixed joins typed as a view for uses only. Also, not rules: canonical `first(?rs).name` (the `?`
sits where the loan begins, and survives a split into `d = first(?rs)` unchanged; same Zig as the outer form), and every
message for rows 1, 4, 5 offers only it (today: `?first(rs).name` for chains, `first(?rs)` for the split, `?p.name` with
no header fix for loops); main's message bug that drops a branch's parentheses. Cost: the built rule's +2.17% on Trig's
check still needs the one-pass build; these four steps add no second pass.
